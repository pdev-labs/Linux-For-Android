#!/bin/sh
# Rebuild the experimental fast-scratch copy-up preload.
#
# The library is loaded inside glibc guest distros through the scratch clone's
# /etc/ld.so.preload.  Build it for the guest architecture on a matching host:
#
#   ./lib/build-scratch-copyup.sh aarch64-glibc
#   ./lib/build-scratch-copyup.sh x86_64-glibc
#
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src="$here/lfa-scratch-copyup.c"
out_dir="$here/prebuilt"
target=${1:-}

if [ -z "$target" ]; then
    case "$(uname -m)" in
        aarch64|arm64) target="aarch64-glibc" ;;
        x86_64|amd64) target="x86_64-glibc" ;;
        *) echo "build-scratch-copyup: pass a target (aarch64-glibc|x86_64-glibc)" >&2; exit 2 ;;
    esac
fi

case "$target" in
    aarch64-glibc)
        cc=${CC:-aarch64-linux-gnu-gcc}
        out="$out_dir/lfa-scratch-copyup-aarch64-glibc.so" ;;
    x86_64-glibc)
        cc=${CC:-gcc}
        out="$out_dir/lfa-scratch-copyup-x86_64-glibc.so" ;;
    *)
        echo "build-scratch-copyup: unknown target: $target" >&2
        exit 2 ;;
esac

if ! command -v "$cc" >/dev/null 2>&1; then
    echo "build-scratch-copyup: compiler not found: $cc" >&2
    exit 1
fi

mkdir -p "$out_dir"
"$cc" -std=gnu11 -shared -fPIC -O2 -Wall -Wextra \
    -Wno-nonnull-compare -Wl,-soname,liblfa-copyup.so \
    -o "$out" "$src" -Wl,--no-as-needed -Wl,-l:libdl.so.2
echo "built $out"
