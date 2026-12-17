#!/bin/sh
# Rebuild the experimental fast-scratch hardlink clone helper.
#
# It runs on the Termux host (bionic), so build with Termux clang on-device:
#
#   ./lib/build-scratch-clone.sh            # native Termux (bionic)
#   ./lib/build-scratch-clone.sh host       # native host (tests)
#
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src="$here/lfa-scratch-clone.c"
out_dir="$here/prebuilt"
mode=${1:-}
arch=""
case "$(uname -m)" in
    aarch64|arm64) arch="aarch64" ;;
    x86_64|amd64) arch="x86_64" ;;
    *) echo "build-scratch-clone: unsupported host arch: $(uname -m)" >&2; exit 2 ;;
esac

if [ "$mode" = "host" ]; then
    cc=${CC:-cc}
    out="$out_dir/lfa-scratch-clone-$arch-host"
else
    cc=${CC:-clang}
    out="$out_dir/lfa-scratch-clone-$arch-bionic"
fi
if ! command -v "$cc" >/dev/null 2>&1; then
    echo "build-scratch-clone: compiler not found: $cc" >&2
    exit 1
fi
mkdir -p "$out_dir"
"$cc" -std=gnu11 -O2 -Wall -Wextra -o "$out" "$src"
echo "built $out"
