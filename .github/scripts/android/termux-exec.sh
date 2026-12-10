#!/bin/bash
# Run a script inside the Termux app context, without opening a terminal.
#
# Requires the Termux *debug* APK, because `run-as com.termux` only works for
# a debuggable package. This is the bootstrap path; the rest of the CI uses
# SSH over adb forward, which is easier to quote and to keep alive.
#
# Usage: termux-exec.sh SCRIPT [args...]
set -euo pipefail

script="${1:?usage: termux-exec.sh SCRIPT [args...]}"
[ -f "$script" ] || { echo "No such script: $script" >&2; exit 2; }
shift

command -v adb >/dev/null 2>&1 || { echo "adb is required" >&2; exit 2; }

pkg="com.termux"
home="/data/data/$pkg/files/home"
prefix="/data/data/$pkg/files/usr"
remote="/data/local/tmp/lfa-termux-exec.sh"

# Push the script and run it by path. Piping it into `bash -s` through
# `adb exec-out` made the recent platform-tools hand bash a tty: it came up
# as an interactive prompt and waited until the job timed out.
# `run-as` can read /data/local/tmp; world-readable is enough.
adb push "$script" "$remote" >/dev/null 2>&1 || {
    echo "Could not push $script to the emulator" >&2
    exit 1
}

rc=0
# When the harness runs the forward proxy, hand its URL to Termux. The guest
# resolver on some emulator images never works, but the proxy runs on the
# host where DNS does.
proxy_env=()
if [ -n "${LFA_CI_HTTP_PROXY:-}" ]; then
    proxy_env=(
        http_proxy="$LFA_CI_HTTP_PROXY"
        https_proxy="$LFA_CI_HTTP_PROXY"
        HTTP_PROXY="$LFA_CI_HTTP_PROXY"
        HTTPS_PROXY="$LFA_CI_HTTP_PROXY"
        all_proxy="$LFA_CI_HTTP_PROXY"
        ALL_PROXY="$LFA_CI_HTTP_PROXY"
    )
fi

# Android 7/8 kernels only let a process open AF_INET sockets when it is in
# the `inet` group; `run-as` drops supplementary groups. run-scenario.sh
# builds a tiny helper and switches adbd to root on those images, so re-enter
# the app uid with the group set restored.
appexec=()
if [ -n "${LFA_APPEXEC:-}" ] && [ -x "$LFA_APPEXEC" ]; then
    # No `head` here: with pipefail a short reader can SIGPIPE the pipeline
    # and, under `set -e`, abort the bootstrap.
    app_uid="$(adb shell dumpsys package "$pkg" 2>/dev/null \
        | tr -d '\r' | sed -n 's/.*userId=\([0-9]*\).*/\1/p' || true)"
    app_uid="${app_uid%%$'\n'*}"
    if [ -n "$app_uid" ] &&
       adb push "$LFA_APPEXEC" /data/local/tmp/lfa-appexec >/dev/null 2>&1; then
        adb shell chmod 755 /data/local/tmp/lfa-appexec >/dev/null 2>&1 || true
        appexec=(/data/local/tmp/lfa-appexec "$app_uid" "$app_uid" \
                 "$app_uid,3003,9997" --)
    fi
fi

if [ "${#appexec[@]}" -gt 0 ]; then
    timeout 1800 adb exec-out env \
        HOME="$home" \
        PREFIX="$prefix" \
        TMPDIR="$prefix/tmp" \
        PATH="$prefix/bin:/system/bin:/system/xbin" \
        LD_LIBRARY_PATH="$prefix/lib" \
        TERM=dumb \
        LANG=C.UTF-8 \
        "${proxy_env[@]}" \
        "${appexec[@]}" "$prefix/bin/bash" "$remote" "$@" || rc=$?
else
    timeout 1800 adb exec-out run-as "$pkg" env \
        HOME="$home" \
        PREFIX="$prefix" \
        TMPDIR="$prefix/tmp" \
        PATH="$prefix/bin:/system/bin:/system/xbin" \
        LD_LIBRARY_PATH="$prefix/lib" \
        TERM=dumb \
        LANG=C.UTF-8 \
        "${proxy_env[@]}" \
        "$prefix/bin/bash" "$remote" "$@" || rc=$?
fi

adb shell rm -f "$remote" >/dev/null 2>&1 || true
exit "$rc"
