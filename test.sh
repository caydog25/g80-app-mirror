#!/usr/bin/env bash
# test.sh — host tests for Mirror: the app headless against a fake engine (the Park rule, the messages,
# start/stop to the engine, CarPlay busy, BACK), then the root helper against a fake imirror (options,
# FIFO forwarding, the pairing record, a clean stop), then the car build. Exit 0 = all pass.
set -euo pipefail
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
G80_PLATFORM="${G80_PLATFORM:-$D/../g80-platform}"
export G80_PLATFORM
APP=mirror
B="$D/build/host/$APP"
fail() { echo "FAIL: $*" >&2; exit 1; }
exec 3<&-
"$D/build.sh" host >/dev/null
T="$B/t"; rm -rf "$T"; mkdir -p "$T"
pass=0
ok() { pass=$((pass + 1)); echo "  ok $*"; }

# a fake engine: logs its arguments and every line it gets, until stdin ends
cat > "$T/fake_engine.sh" <<'S'
#!/bin/sh
echo "args $*" >> "$FAKE_LOG"
while IFS= read -r l; do echo "line $l" >> "$FAKE_LOG"; done
echo "eof" >> "$FAKE_LOG"
S
chmod +x "$T/fake_engine.sh"

# run <name> <status> <phone 0|1> <carplay 0|1> <script lines...>
run() {
    local name=$1 status=$2 phone=$3 cp=$4; shift 4
    local R="$T/$name"; mkdir -p "$R/run" "$R/usb/1-1" "$R/data" "$R/app/g80apps/mirror"
    [ -n "$status" ] && printf '%s\n' "$status" > "$R/run/status"
    [ "$phone" = 1 ] && echo 05ac > "$R/usb/1-1/idVendor" || echo 0bda > "$R/usb/1-1/idVendor"
    if [ "$cp" = 1 ]; then echo $$ > "$R/cp.pid"; else echo 999999 > "$R/cp.pid"; fi
    printf '%s\n' "$@" > "$R/script.txt"
    FAKE_LOG="$R/engine.txt" MIRROR_ENGINE_CMD="$T/fake_engine.sh" MIRROR_RUN_DIR="$R/run" MIRROR_USB_ROOT="$R/usb" \
    MIRROR_CP_PID="$R/cp.pid" G80_HEADLESS="$R/out" G80_SCRIPT="$R/script.txt" G80_APP_DIR="$R/app/g80apps/mirror" \
    G80_DATA_DIR="$R/data" G80_LOG_DIR="$R/log" "$B/$APP" || fail "$name: app exit $?"
    sleep 0.2
}
lines() { grep -c "^line $2\$" "$T/$1/engine.txt" 2>/dev/null || true; }

echo "== app (headless)"
run notpark "" 1 0 "parked 0" "wait 1000" "expect-title Mirror works only in Park" "shot 00_not_in_park" "key back press"
[ ! -f "$T/notpark/engine.txt" ] || fail "not in P: the engine must not start"
tail -1 "$T/notpark/out/proto.txt" | grep -q '^back-unhandled' || fail "BACK must close the app"
ok "not in P: message, no engine, BACK closes"

run unknown "" 1 0 "wait 1000" "expect-title Mirror works only in Park" "shot 01_park_unknown" "quit"
[ ! -f "$T/unknown/engine.txt" ] || fail "park unknown: the engine must not start"
ok "park unknown: stays off"

run nophone "" 0 0 "parked 1" "wait 1000" "expect-title Plug in your iPhone" "shot 02_plug_in" "quit"
grep -q "^args g80mirror .*/g80apps/mirror .*/data 0 nokeep$" "$T/nophone/engine.txt" || fail "engine arguments: $(head -1 "$T/nophone/engine.txt")"
[ "$(lines nophone start)" = 1 ] || fail "in P: one start expected"
grep -q '^eof$' "$T/nophone/engine.txt" || fail "quit must end the engine's stdin"
ok "in P, no phone: engine started once, start sent, ended on quit"

run trust PAIRING_WAIT 1 0 "parked 1" "wait 1000" "expect-title Tap Trust on your iPhone" "shot 03_trust" "quit"
ok "pairing: Trust message"

run unlock UNLOCK_PHONE 1 0 "parked 1" "wait 1000" "expect-title Unlock your iPhone" "quit"
ok "locked phone: unlock message"

run stream "STREAMING 1280x720" 1 0 "parked 1" "wait 1000" "expect-title showing your iPhone" "shot 04_streaming" \
    "parked 0" "wait 1000" "expect-title Mirror works only in Park" "parked 1" "wait 1000" "expect-title showing your iPhone" "quit"
[ "$(lines stream start)" = 1 ] || fail "streaming: one start expected ($(lines stream start) starts)"
[ "$(lines stream stop)" = 0 ] || fail "leaving P must not hand the phone back (stop)"
[ "$(lines stream hide)" = 1 ] && [ "$(lines stream show)" = 1 ] || fail "leaving P: hide, back in P: show"
grep -q "picture 1280x720 -> window 1114x626 at 83,0" "$T/stream/data/mirror.log" || fail "1280x720 must fit 1114x626 at 83,0 (log: $(grep picture "$T/stream/data/mirror.log" | head -2))"
ok "streaming: picture shown, out of P hidden (phone kept), back in P shown, 16:9 fit"

run portrait "STREAMING 1320x2868" 1 0 "parked 1" "wait 1000" "expect-title showing your iPhone" "quit"
grep -q "picture 1320x2868 -> window 288x626 at 496,0" "$T/portrait/data/mirror.log" || fail "portrait fit: $(grep picture "$T/portrait/data/mirror.log")"
ok "portrait picture fits the height, centred"

run bg "STREAMING 1280x720" 1 0 "parked 1" "wait 1000" "bg" "fg" "wait 1000" "quit"
[ "$(lines bg hide)" = 1 ] && [ "$(lines bg show)" = 1 ] && [ "$(lines bg start)" = 1 ] && [ "$(lines bg stop)" = 0 ] \
    || fail "bg must hide, fg show, the phone kept"
ok "another screen in front: hidden (phone kept); back: shown"

run square "STREAMING 1280x1280" 1 0 "parked 1" "wait 1000" "expect-title showing your iPhone" "quit"
grep -q "picture 1280x1280 -> window 1280x1280 at 0,-326" "$T/square/data/mirror.log" || fail "turned iPhone (square): band must fill the width ($(grep picture "$T/square/data/mirror.log"))"
ok "turned iPhone (square picture): the wide band fills the screen"

run turned "STREAMING 590x1280 rot=3" 1 0 "parked 1" "wait 1000" "expect-title showing your iPhone" "quit"
grep -q "picture 1280x590 -> window 1280x590 at 0,18" "$T/turned/data/mirror.log" || fail "sideways picture (rot=3): must fill the width ($(grep picture "$T/turned/data/mirror.log"))"
ok "sideways picture (rot=3): shown turned, filling the width"

# the sink picks its chain from what the car has (stand-in gst-inspect / gst-launch)
SK="$T/sink"; mkdir -p "$SK/bin" "$SK/run"; cp "$D/bin/mirror_sink.sh" "$SK/run/"
sink_case() {   # <present elements> <turn> <expect in the gst-launch line> [<gst rc>]
    rm -f "$SK/run/gst_has" "$SK/run/va_bad" "$SK/launch" "$SK/log"
    printf '#!/bin/sh\nfor e in %s; do [ "$1" = "$e" ] && exit 0; done\nexit 1\n' "$1" > "$SK/bin/gst-inspect-0.10"
    printf '#!/bin/sh\necho "$*" > %s/launch\ncat > /dev/null\nexit %s\n' "$SK" "${4:-0}" > "$SK/bin/gst-launch-0.10"
    chmod +x "$SK/bin/"*
    echo data | PATH="$SK/bin:$PATH" sh "$SK/run/mirror_sink.sh" 77 "$SK/log" - "$2" || true
    grep -q -- "$3" "$SK/launch" || fail "sink [$1] turn $2: expected '$3' in: $(cat "$SK/launch")"
}
sink_case "MixVideoSink videoflip xvimagesink vaapidecode vaapidownload ffdec_h264" 0 "MixVideoSink sync=false WID=77"
sink_case "MixVideoSink videoflip xvimagesink vaapidecode vaapidownload ffdec_h264" 3 "vaapidecode ! vaapidownload ! videoflip method=counterclockwise ! xvimagesink"
sink_case "MixVideoSink videoflip xvimagesink ffdec_h264" 1 "ffdec_h264 ! videoflip method=clockwise ! xvimagesink"
sink_case "MixVideoSink xvimagesink ffdec_h264" 3 "MixVideoSink sync=false WID=77"
grep -q "no videoflip" "$SK/log" || fail "sink without videoflip must say so"
sink_case "MixVideoSink videoflip xvimagesink vaapidecode vaapidownload ffdec_h264" 3 "vaapidecode" 1
[ -e "$SK/run/va_bad" ] || fail "a failing vaapi chain must be marked"
echo data | PATH="$SK/bin:$PATH" sh "$SK/run/mirror_sink.sh" 77 "$SK/log" - 3 || true
grep -q "ffdec_h264" "$SK/launch" || fail "after a vaapi failure the next turned sink must be software"
ok "sink: hardware upright; turned via vaapi, else software, else as sent; a failing vaapi chain is dropped"
rm -f "$SK/run/va_bad"; echo swlow > "$SK/run/turn_best"
sink_case "MixVideoSink videoflip xvimagesink vaapidecode vaapidownload ffdec_h264" 3 "ffdec_h264 lowres=1 ! videoflip"
grep -q "queue" "$SK/launch" && fail "turned sink must not buffer (no queue): $(cat "$SK/launch")"
rm -f "$SK/run/turn_best"
ok "sink: follows the speed test's choice, and keeps no buffer"

# the speed test: stand-in decoders that take longer the more they do
BT="$T/bench"; mkdir -p "$BT/bin"
printf '#!/bin/sh\ncase "$1" in vaapidecode|vaapidownload) exit 0 ;; ffdec_h264) echo max-threads; exit 0 ;; esac\nexit 1\n' > "$BT/bin/gst-inspect-0.10"
cat > "$BT/bin/gst-launch-0.10" <<'S'
#!/bin/sh
case "$*" in
  *vaapidownload\ !\ ffmpegcolorspace*) sleep 0.5 ;; *vaapidownload\ !\ videoflip*) sleep 0.4 ;; *vaapidownload*) sleep 0.3 ;;
  *lowres=1\ !\ videoflip*) sleep 0.5 ;; *lowres=1*) sleep 0.4 ;; *videoflip*) sleep 0.9 ;; *) sleep 0.7 ;;
esac
S
chmod +x "$BT/bin/"*; echo clip > "$BT/clip.h264"
PATH="$BT/bin:$PATH" sh "$D/bin/mirror_bench.sh" "$BT/clip.h264" "$BT/report.txt" "$BT/best"
[ "$(cat "$BT/best" 2>/dev/null)" = va ] || fail "speed test must choose va: $(cat "$BT/report.txt")"
grep -q "^sw: rc=0" "$BT/report.txt" && grep -q "^vacsp: rc=0" "$BT/report.txt" || fail "speed test report: $(cat "$BT/report.txt")"
ok "speed test: times every chain, keeps the fastest full-size one"

run carplay "" 1 1 "parked 1" "wait 1000" "expect-title CarPlay is using your iPhone" "shot 05_carplay" "quit"
[ ! -f "$T/carplay/engine.txt" ] || fail "CarPlay running: the engine must not start"
ok "CarPlay running: hands off, says how to stop it"

run nopic "" 1 0 "parked 1" "wait 31000" "expect-title No picture from the iPhone yet" "shot 06_no_picture" "quit"
ok "no picture after 30 s: restart-the-iPhone advice"

echo "== root helper (fake imirror)"
R="$T/root"; A="$R/card/g80apps/mirror"; mkdir -p "$A/bin" "$A/data" "$R/data/lockdown" "$R/base"
cp "$D/bin/mirror_root.sh" "$D/bin/mirror_sink.sh" "$D/bin/mirror_bench.sh" "$A/bin/"
cp "$D/data/config.txt" "$A/data/"
printf 'MIRROR_OPTS=-M 4 -E\nMIRROR_SIZE=1920x1080\n' > "$R/data/config.txt"
echo "secret" > "$R/data/lockdown/host.plist"
cat > "$A/bin/imirror" <<'S'
#!/bin/sh
# fake imirror: records its options, follows the FIFO, writes a pairing record, ends on TERM
echo "argv $*" >> "$FAKE_IM"
while [ $# -gt 0 ]; do case "$1" in -P) F=$2; shift ;; -L) L=$2; shift ;; -S) S=$2; shift ;; esac; shift; done
trap 'echo term >> "$FAKE_IM"; exit 0' TERM
echo IDLE > "$S"
echo pairing > "$L/phone.plist"
exec 4<> "$F"
while read -r c <&4; do echo "fifo $c" >> "$FAKE_IM"; done
S
chmod +x "$A/bin/imirror"
( echo start; sleep 0.5; echo stop; sleep 0.5; echo quit ) | FAKE_IM="$R/im.txt" MIRROR_RUN_BASE="$R/base" \
    bash "$A/bin/mirror_root.sh" g80mirror "$A" "$R/data" 12345 nokeep > "$R/root.txt" 2>&1 || fail "root helper exit $? ($(cat "$R/root.txt"))"
grep -q -- "-W 1920 -H 1080 -M 4 -E -V $R/base/mirror_sink.sh 12345 $R/data/sink.log" "$R/im.txt" || fail "imirror options: $(cat "$R/im.txt")"
grep -q "^fifo start$" "$R/im.txt" && grep -q "^fifo stop$" "$R/im.txt" || fail "FIFO forwarding: $(cat "$R/im.txt")"
grep -q "^term$" "$R/im.txt" || fail "quit must end imirror"
[ -f "$R/base/lockdown/host.plist" ] || fail "pairing record not brought into RAM"
[ "$(cat "$R/data/lockdown/phone.plist" 2>/dev/null)" = pairing ] || fail "new pairing record not saved to the card"
[ ! -e "$R/base/engine.pid" ] || fail "engine.pid left behind"
ok "root helper: options (card copy wins), start/stop forwarded, pairing kept, clean end"

( sleep 0.3 ) | FAKE_IM="$R/im2.txt" MIRROR_RUN_BASE="$R/base" bash "$A/bin/mirror_root.sh" g80mirror "$R/elsewhere" "$R/data" 1 nokeep \
    > "$R/root2.txt" 2>&1 && fail "a folder that is not g80apps/mirror must be refused"
( sleep 0.3 ) | FAKE_IM="$R/im3.txt" MIRROR_RUN_BASE="$R/base" bash "$A/bin/mirror_root.sh" g80mirror "$A" "$R/data" '1;x' nokeep \
    > "$R/root3.txt" 2>&1 && fail "a bad window id must be refused"
printf 'MIRROR_OPTS=-M 4; rm -rf /\n' > "$R/data/config.txt"
( sleep 0.3; echo quit ) | FAKE_IM="$R/im4.txt" MIRROR_RUN_BASE="$R/base" bash "$A/bin/mirror_root.sh" g80mirror "$A" "$R/data" 7 nokeep > "$R/root4.txt" 2>&1
grep -q -- "-M 4 -E -Z -V" "$R/im4.txt" || fail "unsafe MIRROR_OPTS must be ignored: $(cat "$R/im4.txt")"
ok "root helper refuses a wrong folder, a bad window id and unsafe options"

# the map card's staged update: put back ("keep"), or a stale copy dropped ("nokeep")
RT="$R/route"; mkdir -p "$RT"
cp "$A/bin/mirror_root.sh" "$RT/AppUpgrade"; echo "CARD UPDATE" > "$RT/keep"
( echo quit ) | FAKE_IM="$R/im5.txt" MIRROR_RUN_BASE="$R/base" MIRROR_ROUTE="$RT/AppUpgrade" MIRROR_ROUTE_KEEP="$RT/keep" \
    bash "$RT/AppUpgrade" g80mirror "$A" "$R/data" 7 keep > "$R/root5.txt" 2>&1
[ "$(cat "$RT/AppUpgrade" 2>/dev/null)" = "CARD UPDATE" ] && [ ! -e "$RT/keep" ] || fail "keep: the staged update must go back to the route"
cp "$A/bin/mirror_root.sh" "$RT/AppUpgrade"; echo "OLD" > "$RT/keep"
( echo quit ) | FAKE_IM="$R/im6.txt" MIRROR_RUN_BASE="$R/base" MIRROR_ROUTE="$RT/AppUpgrade" MIRROR_ROUTE_KEEP="$RT/keep" \
    bash "$RT/AppUpgrade" g80mirror "$A" "$R/data" 7 nokeep > "$R/root6.txt" 2>&1
[ ! -e "$RT/AppUpgrade" ] && [ ! -e "$RT/keep" ] || fail "nokeep: route and any stale copy must be gone"
ok "root helper puts the map card's staged update back (and drops a stale copy)"

echo "== the whole start through the route (a stand-in sudo, the map card's update staged there)"
for staged in yes no; do
    F="$T/full_$staged"; mkdir -p "$F/route" "$F/run" "$F/data" "$F/usb/1-1"; echo 05ac > "$F/usb/1-1/idVendor"
    printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@"\n' > "$F/sudo"; chmod +x "$F/sudo"
    [ $staged = yes ] && { head -c 60000 /dev/urandom > "$F/route/AppUpgrade"; chmod 644 "$F/route/AppUpgrade"; cp "$F/route/AppUpgrade" "$F/card_update"; }
    printf '%s\n' "parked 1" "wait 2000" "quit" > "$F/script.txt"
    FAKE_IM="$F/im.txt" MIRROR_SUDO="$F/sudo" MIRROR_ROUTE="$F/route/AppUpgrade" MIRROR_ROUTE_KEEP="$F/route/keep" \
    MIRROR_ROUTE_LOCK="$F/route/lock" MIRROR_RUN_BASE="$F/run" MIRROR_RUN_DIR="$F/run" MIRROR_USB_ROOT="$F/usb" \
    MIRROR_CP_PID="$F/none.pid" G80_HEADLESS="$F/out" G80_SCRIPT="$F/script.txt" G80_APP_DIR="$A" \
    G80_DATA_DIR="$F/data" G80_LOG_DIR="$F/log" "$B/$APP" || fail "full start ($staged): app exit $?"
    sleep 1
    grep -q "engine pid" "$F/data/mirror.log" || fail "full start ($staged): no engine ($(tail -3 "$F/data/mirror.log"))"
    grep -q "^fifo start$" "$F/im.txt" 2>/dev/null || fail "full start ($staged): imirror never got start ($(cat "$F/data/engine.log"))"
    if [ $staged = yes ]; then
        cmp -s "$F/route/AppUpgrade" "$F/card_update" || fail "the staged card update must be back at the route"
    else
        [ ! -e "$F/route/AppUpgrade" ] || fail "nothing was staged: the route must be empty afterwards"
    fi
    [ ! -e "$F/route/keep" ] || fail "the set-aside copy must be gone"
done
ok "whole start through the route: helper copied, run, staged update put back"

bash -n "$D/bin/mirror_root.sh" && sh -n "$D/bin/mirror_sink.sh" || fail "shell syntax"
ok "shell syntax"

echo "== target build (links against the car's libraries)"
"$D/build.sh" target
for f in bin/mirror bin/imirror bin/mirror_root.sh bin/mirror_sink.sh data/config.txt data/icon.png app.json LICENSE-imirror.txt; do
    [ -f "$D/build/$APP/$f" ] || fail "build/$APP/$f missing"
done
file "$D/build/$APP/bin/imirror" | grep -q "ELF 32-bit LSB.*Intel 80386" || fail "imirror is not i386"
ok "car build complete"
echo "PASS ($pass checks)"
