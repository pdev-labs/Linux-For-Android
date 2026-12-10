#!/bin/bash
# Make `adb exec-out` able to run commands as the Termux app uid with its
# supplementary groups on Android 7/8.
#
# Those kernels (CONFIG_ANDROID_PARANOID_NETWORK) only allow socket(AF_INET)
# to a process in the `inet` group, and `run-as` drops supplementary groups.
# The result is "socket (13: Permission denied)" and an empty apt index.
# Android 10 removed the check, so this script does nothing there.
#
# Prints the helper path on success. Callers export it as LFA_APPEXEC, which
# termux-exec.sh uses instead of `run-as`. Needs a userdebug image, where
# `adb root` works.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
API="${1:-0}"
ARCH="${2:-x86_64}"
OUT="${RUNNER_TEMP:-/tmp}/lfa-appexec"

case "$API" in
    ''|*[!0-9]*) exit 3 ;;
esac
[ "$API" -lt 29 ] || exit 3

_ndk="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-${ANDROID_NDK:-}}}"
if [ -z "$_ndk" ] || [ ! -d "$_ndk" ]; then
    _ndk="$(ls -d "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/ndk/* 2>/dev/null \
        | sort -V | tail -n1)"
fi
case "$ARCH" in
    x86_64)          _triple=x86_64-linux-android ;;
    x86)             _triple=i686-linux-android ;;
    arm64-v8a|arm64) _triple=aarch64-linux-android ;;
    armeabi-v7a|arm) _triple=armv7a-linux-androideabi ;;
    *)               _triple="" ;;
esac
_cc="${_ndk:-}/toolchains/llvm/prebuilt/linux-x86_64/bin/${_triple}${API}-clang"

_build_log="${RUNNER_TEMP:-/tmp}/lfa-appexec-build.log"
if [ -n "$_triple" ] && [ -x "$_cc" ] &&
   { "$_cc" -O2 -static -o "$OUT" "$HERE/lfa-appexec.c" >"$_build_log" 2>&1 ||
     "$_cc" -O2 -o "$OUT" "$HERE/lfa-appexec.c" >>"$_build_log" 2>&1; }; then
    :
else
    echo "::warning::Could not build lfa-appexec; the API $API bootstrap may lose network under run-as" >&2
    { echo "ndk=$_ndk"; echo "cc=$_cc"; tail -n 20 "$_build_log"; } >&2
    exit 1
fi

if ! adb root >/dev/null 2>&1; then
    echo "::warning::adb root is unavailable; the API $API bootstrap may lose network under run-as" >&2
    exit 1
fi
adb wait-for-device
printf '%s\n' "$OUT"
