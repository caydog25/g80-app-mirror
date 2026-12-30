#!/bin/sh
# Mirror picture sink: H.264 (Annex B) from imirror on stdin, shown in the app's picture window.
#   mirror_sink.sh <video-xid> <log> [<sample-dir>|-] [<turn>]
# imirror starts this (as root, from RAM) when the stream starts, its size changes or the phone turns; it
# adds <turn>, the quarter-turns clockwise that make the picture upright (0, 1 or 3).
#   turn 0: the car's video chip decodes straight into our window (MIX, as the CarPlay app does).
#   turn 1/3: MIX cannot turn a picture, so a GStreamer chain decodes to memory, turns it (videoflip) and
#     shows it with xvimagesink; the app moves that window into its own. Which decoder: the one the speed
#     test chose ($D/turn_best: va, vacsp, sw or swlow), else hardware (vaapidecode + vaapidownload) when it
#     has not failed here, else software (ffdec_h264). No big queue: a slow decoder must hold the pipe, so
#     imirror stops asking the phone for frames and the phone skips them (live, not seconds behind).
#     Without videoflip/xvimagesink the picture is shown as sent (sideways), and sink.log says why.
# With a sample dir (MIRROR_SAMPLE=1) the first 30 MB of each of the first 4 sinks is kept there as
# sample_<n>.h264 (tee + one reader of a FIFO).
XID=$1; LOG=${2:-/dev/null}; SDIR=${3:--}; TURN=${4:-0}
case "$XID" in ''|*[!0-9]*) exit 2 ;; esac
case "$TURN" in 1|3) ;; *) TURN=0 ;; esac
D=$(dirname "$0")
say() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }
has() {                                     # element present? (cached per engine run in $D/gst_has)
    c=$(sed -n "s/^$1=//p" "$D/gst_has" 2>/dev/null | tail -1)
    if [ -z "$c" ]; then
        if gst-inspect-0.10 "$1" > /dev/null 2>&1; then c=1; else c=0; fi
        echo "$1=$c" >> "$D/gst_has"
    fi
    [ "$c" = 1 ]
}
GST="h264parse ! video/x-h264,stream-format=byte-stream,alignment=au ! MixVideoDecoderH264 ! MixVideoSink sync=false WID=$XID"
KIND=mix
if [ "$TURN" != 0 ]; then
    if [ "$TURN" = 1 ]; then M=clockwise; else M=counterclockwise; fi
    OUT="videoflip method=$M ! xvimagesink sync=false qos=false force-aspect-ratio=true"
    PICK=$(cat "$D/turn_best" 2>/dev/null)
    [ -e "$D/va_bad" ] && case "$PICK" in va*) PICK=sw ;; esac
    O=""; [ "$(sed -n 's/^ffdec_threads=//p' "$D/gst_has" 2>/dev/null | tail -1)" = 1 ] && O="max-threads=2"
    if [ -z "$(sed -n 's/^ffdec_threads=//p' "$D/gst_has" 2>/dev/null)" ]; then
        if gst-inspect-0.10 ffdec_h264 2>/dev/null | grep -q max-threads; then O="max-threads=2"; echo ffdec_threads=1 >> "$D/gst_has"
        else echo ffdec_threads=0 >> "$D/gst_has"; fi
    fi
    if [ -z "$PICK" ]; then
        if has vaapidecode && has vaapidownload && [ ! -e "$D/va_bad" ]; then PICK=va; else PICK=sw; fi
    fi
    export LIBVA_DRIVER_NAME=${LIBVA_DRIVER_NAME:-emgd}
    if ! has videoflip || ! has xvimagesink; then
        say "turn $TURN: no videoflip/xvimagesink on this car -> picture shown as sent"
    elif [ "$PICK" = va ]; then
        GST="h264parse ! vaapidecode ! vaapidownload ! $OUT"; KIND=va
    elif [ "$PICK" = vacsp ]; then
        GST="h264parse ! vaapidecode ! vaapidownload ! ffmpegcolorspace ! $OUT"; KIND=vacsp
    elif has ffdec_h264; then
        L=""; [ "$PICK" = swlow ] && L="lowres=1"
        GST="h264parse ! ffdec_h264 $O $L ! $OUT"; KIND=$PICK
    else
        say "turn $TURN: no vaapidecode/ffdec_h264 -> picture shown as sent"
    fi
fi
say "sink start window $XID turn $TURN ($KIND)"
T0=$(date +%s)
N=$(cat "$D/sample_n" 2>/dev/null); N=${N:-0}
if [ "$SDIR" != - ] && [ -d "$SDIR" ] && [ "$N" -lt 4 ]; then
    N=$((N + 1)); echo $N > "$D/sample_n"
    F=$D/tee.$$; rm -f "$F"; mkfifo "$F"
    ( head -c 30000000 > "$SDIR/sample_$N.h264"; exec cat > /dev/null ) < "$F" &
    say "sample $N -> $SDIR/sample_$N.h264"
    # shellcheck disable=SC2086
    tee "$F" | gst-launch-0.10 fdsrc fd=0 blocksize=16384 ! $GST >> "$LOG" 2>&1
    rc=$?
    rm -f "$F"
else
    # shellcheck disable=SC2086
    gst-launch-0.10 fdsrc fd=0 blocksize=16384 ! $GST >> "$LOG" 2>&1
    rc=$?
fi
# a hardware chain that fails at once is not tried again in this engine run (the next sink is software)
case "$KIND" in va*) VA=1 ;; *) VA=0 ;; esac
if [ "$VA" = 1 ] && [ "$rc" != 0 ] && [ $(( $(date +%s) - T0 )) -lt 5 ]; then
    : > "$D/va_bad"; say "vaapi chain failed at once (rc=$rc) -> software next time"
fi
say "sink ended rc=$rc ($KIND)"
exit $rc
