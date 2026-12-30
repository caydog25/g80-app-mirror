#!/bin/sh
# Mirror speed test (as root, once, before the phone is taken): how fast can this car decode and turn a
# sideways phone picture? Each chain decodes data/bench.h264 (300 frames, 590x1280, recorded from an iPhone
# on YouTube) as fast as it can into a fakesink.
#   mirror_bench.sh <clip> <report> <best-file>
# The fastest working chain is written to <best-file> (va, sw or swlow) for mirror_sink.sh.
CLIP=$1; OUT=$2; BEST=$3
[ -r "$CLIP" ] || exit 1
up() { cut -d' ' -f1 /proc/uptime | tr -d .; }     # centiseconds
export LIBVA_DRIVER_NAME=${LIBVA_DRIVER_NAME:-emgd}
FLIP="videoflip method=counterclockwise"
echo "=== $(date) Mirror speed test: $CLIP (300 frames 590x1280)" >> "$OUT"
best=; bestfps=0; full=; fullfps=0
run() {    # <name> <chain>
    rm -f /tmp/g80mirror_bench.res
    # shellcheck disable=SC2086
    ( t0=$(up); gst-launch-0.10 -q filesrc location="$CLIP" ! h264parse ! $2 ! fakesink sync=false > /tmp/g80mirror_bench.log 2>&1 &
      g=$!; echo $g > /tmp/g80mirror_bench.pid; wait $g
      echo "$? $(( $(up) - t0 ))" > /tmp/g80mirror_bench.res ) &
    p=$!; w=0
    while [ ! -e /tmp/g80mirror_bench.res ] && [ $w -lt 40 ]; do sleep 1; w=$((w + 1)); done
    if [ -e /tmp/g80mirror_bench.res ]; then read -r rc t < /tmp/g80mirror_bench.res; else
        kill "$(cat /tmp/g80mirror_bench.pid)" 2>/dev/null; rc=timeout; t=4000; fi   # only our own test
    wait $p 2>/dev/null
    [ "${t:-0}" -gt 0 ] 2>/dev/null || t=1
    fps=0; [ "$rc" = 0 ] && fps=$(( 30000 / t ))
    echo "$1: rc=$rc time=${t}cs fps=$fps   [$2]" >> "$OUT"
    [ "$rc" = 0 ] || tail -3 /tmp/g80mirror_bench.log | sed 's/^/    /' >> "$OUT"
}
pick() {   # <name> <fps>
    [ "$2" -gt "$bestfps" ] && { best=$1; bestfps=$2; }
    case $1 in va|vacsp|sw) [ "$2" -gt "$fullfps" ] && { full=$1; fullfps=$2; } ;; esac
}
O=""; gst-inspect-0.10 ffdec_h264 2>/dev/null | grep -q max-threads && O="max-threads=2"
if gst-inspect-0.10 vaapidecode > /dev/null 2>&1 && gst-inspect-0.10 vaapidownload > /dev/null 2>&1; then
    run va-noflip "vaapidecode ! vaapidownload"
    run va "vaapidecode ! vaapidownload ! $FLIP"; pick va $fps
    run vacsp "vaapidecode ! vaapidownload ! ffmpegcolorspace ! $FLIP"; pick vacsp $fps
fi
run sw-noflip "ffdec_h264 $O"
run sw "ffdec_h264 $O ! $FLIP"; pick sw $fps
run swlow "ffdec_h264 $O lowres=1 ! $FLIP"; pick swlow $fps
run swlow-noflip "ffdec_h264 $O lowres=1"
# full size unless half size is much faster and full size is poor
choice=$full
if [ -z "$choice" ] || { [ "$fullfps" -lt 20 ] && [ "$best" = swlow ] && [ $((bestfps * 2)) -gt $((fullfps * 3)) ]; }; then choice=$best; fi
[ -n "$choice" ] && echo "$choice" > "$BEST"
echo "chosen for turned pictures: ${choice:-none}" >> "$OUT"
rm -f /tmp/g80mirror_bench.log /tmp/g80mirror_bench.res /tmp/g80mirror_bench.pid
