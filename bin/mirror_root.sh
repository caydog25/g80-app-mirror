#!/bin/bash
# Mirror app root helper
#
#   mirror_root.sh g80mirror <app-dir> <data-dir> <video-xid> keep|nokeep
#
# bin/mirror (meego) copies this file to /tmp/AppUpgrade with the factory sudoers' `sudo -n /bin/cp` and
# runs it with `sudo -n /tmp/AppUpgrade ...`, the root route the CarPlay app also uses (g80-platform spec 70
# section 10 item 7; the two apps share /tmp/g80carplay_route.lock). It frees the updater's name at once:
# "keep" = the unit had the map card's update program staged there and bin/mirror put it aside in
# /tmp/g80mirror_staged_AppUpgrade; it goes back first, so the car's own Update still finds it.
#
# It copies imirror into RAM (/tmp/g80mirror), runs it in its continuous mode (it waits for "start"), and
# forwards the app's lines from stdin to imirror's control FIFO:
#   start   capture the iPhone's screen (imirror: 0x52 mode switch, pairing, lockdown TLS, CMIO stream)
#   stop    stop capturing, hand the phone back to the car (0x52 wIndex 0)
#   hide    the picture is not on the screen: decoder ended, the phone stays held
#   show    the picture again: decoder on, a fresh picture asked of the phone
#   quit / end of stdin (the app closed or died): stop, end imirror, save the pairing record, exit
# The picture goes to bin/mirror_sink.sh <video-xid> (the app's picture window). Nothing is written to the
# unit's flash: RAM (/tmp/g80mirror) and the card's Documents/mirror (logs, the pairing record).
# MIRROR_RUN_BASE, MIRROR_ROUTE, MIRROR_ROUTE_KEEP: host tests only (sudo drops them on the car).
ROUTE=${MIRROR_ROUTE:-/tmp/AppUpgrade}; ROUTE_KEEP=${MIRROR_ROUTE_KEEP:-/tmp/g80mirror_staged_AppUpgrade}
if [ "$0" = "$ROUTE" ]; then
    if [ "$5" = keep ] && [ -f "$ROUTE_KEEP" ]; then mv -f "$ROUTE_KEEP" "$ROUTE" || rm -f "$ROUTE"
    else rm -f "$ROUTE" "$ROUTE_KEEP"; fi
fi
PATH=/sbin:/bin:/usr/sbin:/usr/bin
export LANG=C LC_ALL=C
BASE=${MIRROR_RUN_BASE:-/tmp/g80mirror}

say() { echo "$(date '+%H:%M:%S') root: $*"; }

if [ "$1" != g80mirror ] || [ $# -ne 5 ]; then echo "usage: mirror_root.sh g80mirror <app> <data> <xid> keep|nokeep" >&2; exit 2; fi
APP=$2; DATA=$3; XID=$4
case "$APP" in */g80apps/mirror) ;; *) echo "not the Mirror app folder: $APP" >&2; exit 2 ;; esac
case "$XID" in ''|*[!0-9]*) echo "bad window id" >&2; exit 2 ;; esac
[ -f "$APP/bin/imirror" ] || { echo "no imirror in $APP/bin" >&2; exit 2; }

# one engine at a time: an older one (the app crashed and was opened again) is ended first
if [ -f "$BASE/engine.pid" ]; then
    old=$(cat "$BASE/engine.pid" 2>/dev/null)
    case "$old" in ''|*[!0-9]*) ;; *)
        if kill -0 "$old" 2>/dev/null && [ "$old" != $$ ]; then
            say "ending the older engine $old"
            kill -TERM "$old" 2>/dev/null
            for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$old" 2>/dev/null || break; sleep 0.3; done
            kill -KILL "$old" 2>/dev/null
        fi ;;
    esac
fi
mkdir -p "$BASE" || exit 3
chmod 755 "$BASE"
echo $$ > "$BASE/engine.pid"
pkill -TERM -x imirror 2>/dev/null

# the program into RAM: pulling the card never pulls a running file away
for f in imirror mirror_sink.sh mirror_bench.sh; do
    cp "$APP/bin/$f" "$BASE/$f.new" && chmod 755 "$BASE/$f.new" && mv -f "$BASE/$f.new" "$BASE/$f" \
        || { echo "copy of $f failed (/tmp full?)" >&2; exit 3; }
done

# options: data/config.txt, a Documents/mirror/config.txt copy wins (only safe characters are taken)
OPTS="-M 4 -E -Z"; SIZE=1280x720; SAMPLE=0; BENCH=auto
for c in "$APP/data/config.txt" "$DATA/config.txt"; do
    [ -f "$c" ] || continue
    v=$(sed -n 's/^MIRROR_OPTS=//p' "$c" | tr -d '\r' | tail -1)
    case "$v" in *[!-A-Za-z0-9\ ]*) ;; ?*) OPTS=$v ;; esac
    v=$(sed -n 's/^MIRROR_SIZE=//p' "$c" | tr -d '\r' | tail -1)
    case "$v" in [0-9]*x[0-9]*) case "$v" in *[!0-9x]*) ;; *) SIZE=$v ;; esac ;; esac
    v=$(sed -n 's/^MIRROR_SAMPLE=//p' "$c" | tr -d '\r' | tail -1)
    case "$v" in 0|1) SAMPLE=$v ;; esac
    v=$(sed -n 's/^MIRROR_BENCH=//p' "$c" | tr -d '\r' | tail -1)
    case "$v" in 0|1|auto) BENCH=$v ;; esac
done
W=${SIZE%x*}; H=${SIZE#*x}

# the pairing record lives on the card and is worked on in RAM (the card's FAT cannot keep 0600 files)
mkdir -p "$BASE/lockdown" && chmod 700 "$BASE/lockdown"
mkdir -p "$DATA/lockdown" 2>/dev/null
cp -f "$DATA"/lockdown/* "$BASE/lockdown/" 2>/dev/null
chmod 600 "$BASE"/lockdown/* 2>/dev/null
save_pairing() {
    for f in "$BASE"/lockdown/*; do
        [ -f "$f" ] || continue
        cmp -s "$f" "$DATA/lockdown/${f##*/}" 2>/dev/null || cp -f "$f" "$DATA/lockdown/" 2>/dev/null
    done
    sync
}

# CarPlay's boot prewarmer keeps the video decoder busy out of sight: its own release signal lets it go
if [ -d /tmp/g80carplay_warm ] && [ ! -e /tmp/g80carplay_warm/release ]; then
    : > /tmp/g80carplay_warm/release && say "asked CarPlay's prewarmer to release the decoder"
fi

export DISPLAY=${DISPLAY:-:0}
[ -z "$XAUTHORITY" ] && [ -f /home/meego/.Xauthority ] && export XAUTHORITY=/home/meego/.Xauthority

LOG="$DATA/imirror.log"
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 1048576 ]; then mv -f "$LOG" "$LOG.old"; fi
FIFO=$BASE/ctl.fifo
STATUS=$BASE/status
rm -f "$FIFO"
mkfifo -m 600 "$FIFO" || exit 3
: > "$STATUS"; chmod 644 "$STATUS"
rm -f "$BASE"/sample_n "$BASE"/gst_has "$BASE"/va_bad "$BASE"/turn_best
SINKLOG=$DATA/sink.log
if [ -f "$SINKLOG" ] && [ "$(wc -c < "$SINKLOG")" -gt 262144 ]; then mv -f "$SINKLOG" "$SINKLOG.old"; fi
# How fast this car decodes and turns a sideways picture: measured once (or again with MIRROR_BENCH=1),
# before the phone is taken; the app shows TESTING meanwhile. The winner is kept on the card.
if [ "$BENCH" = 1 ] || { [ "$BENCH" = auto ] && [ ! -s "$DATA/turn_best" ]; }; then
    if [ -r "$APP/data/bench.h264" ]; then
        echo TESTING > "$STATUS"
        say "speed test of the turned-picture decoders"
        rm -f "$DATA/turn_best"
        sh "$BASE/mirror_bench.sh" "$APP/data/bench.h264" "$DATA/video-speed.txt" "$DATA/turn_best" < /dev/null
        say "speed test done: $(cat "$DATA/turn_best" 2>/dev/null || echo none)"
        : > "$STATUS"
    fi
fi
v=$(cat "$DATA/turn_best" 2>/dev/null)
case "$v" in va|vacsp|sw|swlow) echo "$v" > "$BASE/turn_best" ;; esac
# What this car's GStreamer has for turning a picture (written once per boot, in the background)
if [ ! -e /tmp/g80mirror_diag2_done ]; then
    : > /tmp/g80mirror_diag2_done
    ( {
        echo "=== $(date) Mirror video report"
        for e in MixVideoSink MixVideoDecoderH264 vaapidecode vaapidownload vaapisink ffdec_h264 videoflip xvimagesink ximagesink ffmpegcolorspace videoscale; do
            if gst-inspect-0.10 "$e" > /tmp/g80mirror_diag_e 2>&1; then
                echo "--- $e: present"
                case $e in vaapi*) cat /tmp/g80mirror_diag_e | head -220 ;;
                    *) sed -n '/Element Properties/,$p' /tmp/g80mirror_diag_e | head -60 ;; esac
            else
                echo "--- $e: missing"
            fi
        done
        echo "--- all video elements"
        gst-inspect-0.10 2>/dev/null | grep -iE 'mix|vaapi|flip|rotat|xv|ximage|ffdec|h264|video' | head -60
        echo "--- plugins"; ls /usr/lib/gstreamer-0.10 2>&1 | head -80
        echo "--- va / mix libs"; ls /usr/lib 2>/dev/null | grep -iE 'libva|mix|emgd|psb' | head -30
        if command -v xvinfo > /dev/null 2>&1; then echo "--- xvinfo"; xvinfo 2>&1 | head -80; fi
        rm -f /tmp/g80mirror_diag_e
      } > "$DATA/video-report.txt" 2>&1 ) < /dev/null &
fi
SDIR=-
if [ "$SAMPLE" = 1 ]; then SDIR=$DATA; rm -f "$DATA"/sample_*.h264; fi
say "imirror $OPTS size ${W}x${H} window $XID"
echo "=== $(date) Mirror engine: imirror -u $OPTS -W $W -H $H" >> "$LOG"
# shellcheck disable=SC2086
"$BASE/imirror" -u -P "$FIFO" -S "$STATUS" -L "$BASE/lockdown" -W "$W" -H "$H" $OPTS \
    -V "$BASE/mirror_sink.sh $XID $SINKLOG $SDIR" >> "$LOG" 2>&1 < /dev/null &
IM=$!
say "imirror pid $IM"

stop_all() {
    trap '' TERM INT HUP
    kill -0 "$IM" 2>/dev/null && echo stop > "$FIFO"
    sleep 0.3
    kill -TERM "$IM" 2>/dev/null
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$IM" 2>/dev/null || break; sleep 0.2; done
    kill -0 "$IM" 2>/dev/null && { say "imirror did not end: KILL"; kill -KILL "$IM" 2>/dev/null; }
    wait "$IM" 2>/dev/null
    save_pairing
    rm -f "$FIFO" "$BASE/engine.pid"
    echo IDLE > "$STATUS"
    say "stopped"
    exit 0
}
trap stop_all TERM INT HUP

while IFS= read -r line; do
    case "$line" in
        start|stop|hide|show) kill -0 "$IM" 2>/dev/null || { say "imirror is gone"; break; }
                    echo "$line" > "$FIFO"; say "$line"
                    [ "$line" = stop ] && save_pairing ;;
        quit) break ;;
    esac
done
stop_all
