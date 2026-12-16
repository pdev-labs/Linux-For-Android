#!/bin/sh
# Rebuild the camera V4L2 preloads.
#
# The capture side is a normal glibc shared library for Linux guests.  The
# sink side is loaded into Termux's scrcpy, so it must be built against bionic.
# Run this on the matching host:
#
#   ./lib/build-camera-shim.sh                 # native host (glibc or Termux)
#   ./lib/build-camera-shim.sh aarch64-glibc   # cross/native glibc guest
#   ./lib/build-camera-shim.sh aarch64-bionic  # Termux clang
#
# The installer prefers lib/prebuilt when the compiler is unavailable.
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src="$here/lfa-camera-v4l2.c"
pump_src="$here/lfa-camera-pump.c"
out_dir="$here/prebuilt"
target=${1:-}

mkdir -p "$out_dir"

native_arch() {
    case "$(uname -m)" in
        aarch64|arm64) echo aarch64 ;;
        armv7l|armv8l) echo arm ;;
        x86_64|amd64) echo x86_64 ;;
        i?86) echo i386 ;;
        *) echo unknown ;;
    esac
}

if [ -z "$target" ]; then
    if [ -n "${TERMUX_VERSION:-}" ] || [ "$(uname -o 2>/dev/null)" = "Android" ]; then
        target="$(native_arch)-bionic"
    else
        target="$(native_arch)-glibc"
    fi
fi

arch=${target%-*}
libc=${target##*-}
out="$out_dir/lfa-camera-v4l2-$arch-$libc.so"
pump_out="$out_dir/lfa-camera-pump-$arch-$libc"

case "$libc" in
    glibc)
        if [ -n "${CC:-}" ]; then
            cc=$CC
        elif [ "$(uname -m)" = "$arch" ] || { [ "$arch" = "aarch64" ] && [ "$(uname -m)" = "arm64" ]; }; then
            cc=${CC:-cc}
        elif [ "$arch" = "aarch64" ] && command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
            cc=aarch64-linux-gnu-gcc
        elif command -v clang >/dev/null 2>&1; then
            cc=clang
        else
            echo "build-camera-shim: no compiler for $arch glibc" >&2
            exit 1
        fi
        "$cc" -std=c11 -shared -fPIC -O2 -Wl,-soname,liblfa-camera-v4l2.so \
            -o "$out" "$src"
        if [ -f "$pump_src" ]; then
            "$cc" -std=c11 -O2 -o "$pump_out" "$pump_src"
        fi ;;
    bionic)
        if command -v clang >/dev/null 2>&1; then
            cc=clang
        elif command -v cc >/dev/null 2>&1; then
            cc=cc
        else
            echo "build-camera-shim: no compiler for bionic" >&2
            exit 1
        fi
        "$cc" -shared -fPIC -O2 -o "$out" "$src"
        if [ -f "$pump_src" ]; then
            "$cc" -std=c11 -O2 -o "$pump_out" "$pump_src"
        fi ;;
    *)
        echo "build-camera-shim: libc must be glibc or bionic" >&2
        exit 2 ;;
esac

echo "built $out"
[ -x "$pump_out" ] && echo "built $pump_out"
exit 0
