#!/bin/bash
# Drive one CI scenario inside a booted Android emulator.
#
# Environment (set by the workflow):
#   SCENARIO_API, SCENARIO_ARCH, SCENARIO_TARGET
#   SCENARIO_DISTRO, SCENARIO_DESKTOP, SCENARIO_BACKEND, SCENARIO_KIND
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
API="${SCENARIO_API:-33}"
ARCH="${SCENARIO_ARCH:-x86_64}"
DISTRO="${SCENARIO_DISTRO:-debian}"
DESKTOP="${SCENARIO_DESKTOP:-xfce4}"
BACKEND="${SCENARIO_BACKEND:-vnc}"
KIND="${SCENARIO_KIND:-install}"
INSTANCE="${SCENARIO_INSTANCE:-ci-$DISTRO}"
VNC_PASSWORD="${LFA_VNC_PASSWORD:-lfaci}"
KEY="${RUNNER_TEMP:-/tmp}/termux-ssh/id_ed25519"
SSH=(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
     -o ConnectTimeout=15 -o ServerAliveInterval=15 -i "$KEY" -p 8022 termux@127.0.0.1)

log() { printf '\n[scenario] %s\n' "$*"; }

# The emulator can be "booted" before its resolver works, and 8.8.8.8 is
# blocked on some hosted runners. Give DNS time before Termux starts.
for _dns_try in $(seq 1 30); do
    _dns_out="$(timeout 15 adb shell ping -c 1 -W 2 packages.termux.dev 2>&1 || true)"
    case "$_dns_out" in
        *"unknown host"*|*"No address associated"*|*"Network is unreachable"*|"") ;;
        *) log "Emulator DNS is ready (attempt $_dns_try)"; break ;;
    esac
    if [ "$_dns_try" = 6 ] || [ "$_dns_try" = 18 ]; then
        log "Reinitialising emulator networking (attempt $_dns_try)"
        adb shell 'svc wifi disable' >/dev/null 2>&1 || true
        sleep 2
        adb shell 'svc wifi enable' >/dev/null 2>&1 || true
    fi
    sleep 10
done
case "${_dns_out:-}" in
    *"unknown host"*|*"No address associated"*|*"Network is unreachable"*)
        echo "::warning::Emulator DNS is still failing; the Termux bootstrap will retry" ;;
esac

# Android 7/8 need the app uid with its `inet` group to open sockets; see
# enable-appexec.sh. Android 10 removed the kernel check. Must run before the
# `adb reverse` below, because `adb root` restarts adbd and drops mappings.
if [ "$API" -lt 29 ] && [ "${SCENARIO_TARGET:-google_apis}" != "google_apis_playstore" ]; then
    if _appexec="$(bash "$HERE/enable-appexec.sh" "$API" "$ARCH")"; then
        export LFA_APPEXEC="$_appexec"
        log "Root adbd enabled so Termux keeps the inet group on API $API"
    fi
fi

# Host-side proxy: some images never resolve names inside apps, while the
# host resolver works. Reach it through `adb reverse` on the device loopback:
# 10.0.2.2 depends on the emulator's user-mode network, which is exactly what
# is broken on these images.
PROXY_PORT=8899
export LFA_CI_HTTP_PROXY="http://127.0.0.1:$PROXY_PORT"
python3 "$HERE/http-proxy.py" --port "$PROXY_PORT" \
    > "${RUNNER_TEMP:-/tmp}/lfa-proxy.log" 2>&1 &
PROXY_PID=$!
trap 'kill "$PROXY_PID" 2>/dev/null || true' EXIT
for _proxy_try in $(seq 1 20); do
    (exec 3<>"/dev/tcp/127.0.0.1/$PROXY_PORT") 2>/dev/null && break
    sleep 1
done
adb reverse --remove "tcp:$PROXY_PORT" >/dev/null 2>&1 || true
if adb reverse "tcp:$PROXY_PORT" "tcp:$PROXY_PORT" >/dev/null 2>&1; then
    log "Proxy reachable through adb reverse on 127.0.0.1:$PROXY_PORT"
else
    echo "::warning::adb reverse failed; falling back to the emulator host alias"
    export LFA_CI_HTTP_PROXY="http://10.0.2.2:$PROXY_PORT"
fi

export TERMUX_API_LEVEL="$API" TERMUX_ARCH="$ARCH"
log "Preparing emulator: API $API, $ARCH, $DISTRO/$DESKTOP/$BACKEND, kind=$KIND"
bash "$HERE/install-termux.sh" || { log "Termux install failed"; exit 1; }
bash "$HERE/install-termux-x11.sh" || { log "Termux:X11 install failed"; exit 1; }
bash "$HERE/start-termux-ssh.sh" || { log "Termux SSH setup failed"; exit 1; }

log "Pushing the repository"
tar --exclude=.git --exclude=.test-tmp --exclude='*.log' -czf "${RUNNER_TEMP:-/tmp}/lfa-repo.tar.gz" -C "$ROOT" .
scp -q -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "$KEY" -P 8022 \
    "${RUNNER_TEMP:-/tmp}/lfa-repo.tar.gz" termux@127.0.0.1:lfa-repo.tar.gz || {
    log "Could not copy the repository over SSH"; exit 1;
}
"${SSH[@]}" 'rm -rf ~/lfa && mkdir -p ~/lfa && tar -xzf ~/lfa-repo.tar.gz -C ~/lfa && rm -f ~/lfa-repo.tar.gz' || {
    log "Could not unpack the repository"; exit 1;
}

log "Running tests/termux-e2e.sh"
# Headless emulators have no usable host GPU: virpipe starts but aborts the
# session with "lost connection to rendering server". Test software rendering.
set +e
"${SSH[@]}" "cd ~/lfa && \
    http_proxy='$LFA_CI_HTTP_PROXY' https_proxy='$LFA_CI_HTTP_PROXY' \
    HTTP_PROXY='$LFA_CI_HTTP_PROXY' HTTPS_PROXY='$LFA_CI_HTTP_PROXY' \
    all_proxy='$LFA_CI_HTTP_PROXY' ALL_PROXY='$LFA_CI_HTTP_PROXY' \
    LFA_E2E_DISTRO='$DISTRO' \
    LFA_E2E_DESKTOP='$DESKTOP' \
    LFA_E2E_BACKEND='$BACKEND' \
    LFA_E2E_SCENARIO='$KIND' \
    LFA_E2E_INSTANCE='$INSTANCE' \
    LFA_VNC_PASSWORD='$VNC_PASSWORD' \
    LFA_E2E_DIAGNOSTICS=1 \
    NEED_VIRGL=0 \
    bash tests/termux-e2e.sh"
E2E_RC=$?
set -e

if [ "$BACKEND" = "vnc" ] || [ "$BACKEND" = "both" ]; then
    if [ "$E2E_RC" = "0" ] || [ "${LFA_CI_PROBE_ON_FAILURE:-0}" = "1" ]; then
        log "Starting VNC for the framebuffer probe"
        set +e
        # --restart: the scenario just stopped its own desktop, but on slow
        # guests a session wrapper can still be visible in /proc for a moment
        # and a plain start would refuse ("already running on display :1").
        "${SSH[@]}" "cd ~/lfa && LFA_VNC_PASSWORD='$VNC_PASSWORD' bash install_linux.sh --cli start -i '$INSTANCE' --vnc --restart"
        adb forward --remove tcp:5901 >/dev/null 2>&1 || true
        adb forward tcp:5901 tcp:5901
        # Authenticate with the key actually stored in the guest. Guessing the
        # password has produced misleading "authentication failed" results.
        # Both ~/.vnc/passwd and ~/.config/tigervnc/passwd can exist; try each.
        _pw_b64_list="$("${SSH[@]}" 'for f in $(find "$PREFIX/var/lib/proot-distro" \( -path "*/.vnc/passwd" -o -path "*/.config/tigervnc/passwd" \) -type f 2>/dev/null); do printf "%s " "$(base64 -w0 "$f")"; done' 2>/dev/null || true)"
        _probe_args=()
        for _pw_b64 in $_pw_b64_list; do
            _k="$(printf '%s' "$_pw_b64" | base64 -d 2>/dev/null \
                | openssl enc -d -des-ecb -K 23526b06234e5807 -nopad \
                    -provider legacy -provider default 2>/dev/null \
                | od -An -tx1 | tr -d ' \n')"
            [ "${#_k}" = 16 ] && _probe_args+=(--key "$_k")
        done
        if [ ${#_probe_args[@]} -gt 0 ]; then
            log "Trying the stored VNC keys from the guest"
            python3 "$HERE/vnc-probe.py" "${_probe_args[@]}" --wait 90
        else
            log "Guest VNC password file unreadable; using the supplied password"
            python3 "$HERE/vnc-probe.py" --password "$VNC_PASSWORD" --wait 90
        fi
        PROBE_RC=$?
        adb forward --remove tcp:5901 >/dev/null 2>&1 || true
        "${SSH[@]}" "cd ~/lfa && bash install_linux.sh --cli stop -i '$INSTANCE'" >/dev/null 2>&1 || true
        set -e
        if [ "$PROBE_RC" != "0" ]; then
            log "VNC framebuffer probe failed"
            E2E_RC=1
        fi
    fi
fi

log "Collecting artifacts"
bash "$HERE/collect-artifacts.sh" "${RUNNER_TEMP:-/tmp}/lfa-artifacts" || true

log "Scenario result: $E2E_RC"
exit "$E2E_RC"
