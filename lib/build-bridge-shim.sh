#!/bin/sh
# Rebuild the prebuilt /proc compatibility preload.
#
# lib/lfa-bridge-node.c is freestanding: -nostdlib means no DT_NEEDED entries,
# and the few libc symbols it uses (syscall, dlsym, fdopen, environ,
# __errno_location) resolve from whichever glibc/musl/bionic loads it.  One
# build per CPU architecture is therefore enough.
#
#   ./lib/build-bridge-shim.sh            # host architecture
#   ./lib/build-bridge-shim.sh aarch64    # cross or native aarch64
#
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src="$here/lfa-bridge-node.c"
out_dir="$here/prebuilt"
arch=${1:-}

if [ -z "$arch" ]; then
    case "$(uname -m)" in
        aarch64|arm64) arch=aarch64 ;;
        armv7l|armv8l) arch=arm ;;
        x86_64|amd64) arch=x86_64 ;;
        i?86) arch=i386 ;;
        *) echo "build-bridge-shim: unknown host architecture" >&2; exit 1 ;;
    esac
fi

cc=""
target=""
case "$arch" in
    aarch64)
        if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
            cc=aarch64-linux-gnu-gcc
        elif command -v clang >/dev/null 2>&1; then
            cc=clang; target="--target=aarch64-linux-gnu"
        elif [ "$(uname -m)" = "aarch64" ]; then
            cc=${CC:-cc}
        fi ;;
    arm)
        if command -v arm-linux-gnueabihf-gcc >/dev/null 2>&1; then
            cc=arm-linux-gnueabihf-gcc
        elif command -v clang >/dev/null 2>&1; then
            cc=clang; target="--target=armv7a-linux-gnueabihf"
        fi ;;
    x86_64)
        if command -v x86_64-linux-gnu-gcc >/dev/null 2>&1; then
            cc=x86_64-linux-gnu-gcc
        elif command -v clang >/dev/null 2>&1; then
            cc=clang; target="--target=x86_64-linux-gnu"
        elif [ "$(uname -m)" = "x86_64" ]; then
            cc=${CC:-cc}
        fi ;;
    i386)
        if command -v i686-linux-gnu-gcc >/dev/null 2>&1; then
            cc=i686-linux-gnu-gcc
        elif command -v clang >/dev/null 2>&1; then
            cc=clang; target="--target=i686-linux-gnu"
        fi ;;
    *)
        echo "build-bridge-shim: unknown architecture '$arch'" >&2; exit 1 ;;
esac

if [ -z "$cc" ]; then
    echo "build-bridge-shim: no compiler for $arch" >&2
    exit 1
fi

mkdir -p "$out_dir"
# shellcheck disable=SC2086  # the target flag is optional
"$cc" $target -shared -fPIC -nostdlib -fno-builtin -O2 -fno-stack-protector \
    -Wl,-soname,liblfa-bridge-node.so \
    -o "$out_dir/lfa-bridge-node-$arch.so" "$src"

echo "built $out_dir/lfa-bridge-node-$arch.so"
