#!/usr/bin/env bash
# build_imirror.sh — rebuild bin/imirror for the head unit (i386, glibc 2.13) in a Debian wheezy chroot.
# Linux only, run as root. The result is byte-identical to the committed bin/imirror (see SHA256SUMS).
set -euo pipefail
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="${WHEEZY:-/var/tmp/g80-wheezy}"
MIRROR="${DEBIAN_MIRROR:-https://archive.debian.org/debian}"
[ "$(id -u)" = 0 ] || { echo "run as root (debootstrap and chroot)" >&2; exit 1; }
if [ ! -f "$W/.bootstrapped" ]; then
    # wheezy's signing keys have expired, hence --no-check-gpg; https protects the download instead
    debootstrap --arch=i386 --no-check-gpg --variant=minbase --include=gcc,libc6-dev,binutils wheezy "$W" "$MIRROR"
    touch "$W/.bootstrapped"
fi
mkdir -p "$W/work"
[ -f "$W/work/mbedtls-2.28.8.tar.gz" ] || curl -fsSL https://github.com/Mbed-TLS/mbedtls/archive/refs/tags/v2.28.8.tar.gz -o "$W/work/mbedtls-2.28.8.tar.gz"
install -m 644 "$D"/*.c "$W/work/"
install -m 755 "$D/imirror-compile.sh" "$W/work/"
chroot "$W" /bin/bash /work/imirror-compile.sh
install -m 755 "$W/work/imirror-i386" "$D/../bin/imirror"
sha256sum "$D/../bin/imirror"
cat "$D/SHA256SUMS"
