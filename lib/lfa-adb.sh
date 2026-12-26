#!/bin/bash
# Android adb control for Linux-For-Android.
#
# Termux owns the adb server. Pair it with the phone's own Wireless
# debugging, then the real `adb` command in Termux and, opt-in, the real
# distro `adb` inside the guest can both drive the device. Nothing here
# wraps or filters adb; the point is that plain adb keeps working.
#
# Sourced by install_linux.sh and copied to $PREFIX/bin/lfa-adb.sh for the
# generated start-linux. It must stay safe to source: no work at load time.

LFA_ADB_DEFAULT_PORT=5037
LFA_ADB_GUEST_HOOK="/etc/profile.d/zzz-lfa-adb.sh"
LFA_ADB_GUEST_MARKER="/etc/lfa-adb-guest.conf"
LFA_ADB_OTG_INSTALL_URL="https://raw.githubusercontent.com/nohajc/termux-adb/v0.2.3/install.sh"

# The socket string follows the configured server port. Keep this a function:
# a non-default port must also reach the guest hook and every client.
lfa_adb_socket() {
    printf 'tcp:127.0.0.1:%s\n' "${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}"
}

lfa_adb_rootfs() {  # resolve a guest rootfs in the CLI and in launchers
    if declare -F pd_rootfs >/dev/null 2>&1; then
        pd_rootfs "$1"
    elif declare -F lfa_rootfs >/dev/null 2>&1; then
        lfa_rootfs "$1"
    else
        printf '%s\n' "$PREFIX/var/lib/proot-distro/installed-rootfs/$1"
    fi
}

lfa_adb_conf_path() {
    printf '%s\n' "${LFA_ADB_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/lfa/adb.conf}"
}

lfa_adb_conf_load() {
    ADB_ENABLED=0
    ADB_HOST="127.0.0.1"
    ADB_PORT=""
    ADB_SERIAL=""
    ADB_AUTOSTART=1
    ADB_SERVER_PORT="$LFA_ADB_DEFAULT_PORT"
    ADB_ENGINE="stock"
    ADB_OTG_AUTO=0
    local _f
    _f="$(lfa_adb_conf_path)"
    if [ -r "$_f" ]; then
        # shellcheck source=/dev/null
        . "$_f" 2>/dev/null || true
    fi
    # Only accept shapes this file writes.
    case "${ADB_HOST:-}" in
        *[!0-9a-fA-F:.]*|"") ADB_HOST="127.0.0.1" ;;
    esac
    case "${ADB_PORT:-}" in
        *[!0-9]*|"") ADB_PORT="" ;;
    esac
    case "${ADB_SERIAL:-}" in
        *[!0-9a-zA-Z:._-]*|"") ADB_SERIAL="" ;;
    esac
    case "${ADB_ENABLED:-0}" in 1) ;; *) ADB_ENABLED=0 ;; esac
    case "${ADB_AUTOSTART:-1}" in 0) ;; *) ADB_AUTOSTART=1 ;; esac
    case "${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}" in
        *[!0-9]*|"") ADB_SERVER_PORT="$LFA_ADB_DEFAULT_PORT" ;;
    esac
    [ "$ADB_SERVER_PORT" -ge 1 ] 2>/dev/null && [ "$ADB_SERVER_PORT" -le 65535 ] 2>/dev/null \
        || ADB_SERVER_PORT="$LFA_ADB_DEFAULT_PORT"
    case "${ADB_ENGINE:-stock}" in
        termux-adb) ADB_ENGINE="termux-adb" ;;
        *) ADB_ENGINE="stock" ;;
    esac
    case "${ADB_OTG_AUTO:-0}" in 1) ADB_OTG_AUTO=1 ;; *) ADB_OTG_AUTO=0 ;; esac
}

lfa_adb_conf_save() {
    local _f _d
    _f="$(lfa_adb_conf_path)"
    _d="$(dirname "$_f")"
    mkdir -p "$_d" || return 1
    chmod 700 "$_d" 2>/dev/null || true
    (
        umask 077
        cat > "$_f.tmp" <<EOF
# Linux for Android adb configuration. Keep this file 0600.
ADB_ENABLED="${ADB_ENABLED:-1}"
ADB_HOST="${ADB_HOST:-127.0.0.1}"
ADB_PORT="${ADB_PORT:-}"
ADB_SERIAL="${ADB_SERIAL:-}"
ADB_AUTOSTART="${ADB_AUTOSTART:-1}"
ADB_SERVER_PORT="${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}"
ADB_ENGINE="${ADB_ENGINE:-stock}"
ADB_OTG_AUTO="${ADB_OTG_AUTO:-0}"
EOF
    ) || return 1
    mv -f "$_f.tmp" "$_f" || return 1
    chmod 600 "$_f" 2>/dev/null || true
}

lfa_adb_have() { command -v adb >/dev/null 2>&1; }

lfa_adb_require() {
    if lfa_adb_have; then return 0; fi
    echo "[!] adb is not installed." >&2
    echo "    Install it with:  pkg install android-tools" >&2
    echo "    Then run:         lfa adb setup" >&2
    return 1
}

lfa_adb_ensure() {
    lfa_adb_have && return 0
    echo "[*] Installing android-tools (the real adb) ..."
    if command -v pkg >/dev/null 2>&1; then
        pkg install -y android-tools || return 1
    elif command -v apt-get >/dev/null 2>&1; then
        apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y android-tools || return 1
    else
        echo "[!] No Termux package manager found; install android-tools manually." >&2
        return 1
    fi
    lfa_adb_have
}

lfa_adb_host_ok() {
    case "${1:-}" in
        ""|*[!0-9a-zA-Z:._-]*) return 1 ;;
    esac
    return 0
}

lfa_adb_port_ok() {
    case "${1:-}" in
        ""|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

lfa_adb_code_ok() {
    case "${1:-}" in
        ??????) case "$1" in *[!0-9]*) return 1 ;; esac; return 0 ;;
        *) return 1 ;;
    esac
}

# ------------------------------------------------------------
# Engines and the server port.
#
# One server owns the port. `stock` is the android-tools adb; `termux-adb` is
# the optional USB-capable build that enumerates through termux-usb. Clients
# are always this same binary, so wireless keeps working either way.
# ------------------------------------------------------------
lfa_adb_engine_bin() {  # [engine]; print the client binary to use
    local _e="${1:-${ADB_ENGINE:-stock}}"
    if [ "$_e" = "termux-adb" ] && command -v termux-adb >/dev/null 2>&1; then
        printf 'termux-adb\n'
    else
        printf 'adb\n'
    fi
}

lfa_adb_otg_engine_ok() { command -v termux-adb >/dev/null 2>&1; }
lfa_adb_termux_usb_ok() { command -v termux-usb >/dev/null 2>&1; }

lfa_adb_exec() {  # $1 = binary, $2 = port, rest = adb args
    local _bin="$1" _port="$2"
    shift 2
    # A stray ADB_SERVER_SOCKET must not override the configured port.
    env -u ADB_SERVER_SOCKET ANDROID_ADB_SERVER_PORT="$_port" "$_bin" "$@"
}

lfa_adb_run() {  # run the selected adb client against the configured port
    local _bin _port
    _bin="$(lfa_adb_engine_bin)"
    _port="${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}"
    command -v "$_bin" >/dev/null 2>&1 || return 127
    if [ -n "${LFA_ADB_RUN_TIMEOUT:-}" ] && command -v timeout >/dev/null 2>&1; then
        timeout "$LFA_ADB_RUN_TIMEOUT" env -u ADB_SERVER_SOCKET ANDROID_ADB_SERVER_PORT="$_port" "$_bin" "$@"
    else
        lfa_adb_exec "$_bin" "$_port" "$@"
    fi
}

# Speak the adb server handshake (host:version) without starting a server.
# Prints: closed | foreign | adb:<hex-version>
lfa_adb_probe() {  # [port]
    local _p="${1:-${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}}" _hdr _len _val
    exec 3<>"/dev/tcp/127.0.0.1/$_p" 2>/dev/null || { echo closed; return 0; }
    printf '000chost:version' >&3 2>/dev/null || { exec 3>&-; echo foreign; return 0; }
    _hdr=""
    IFS= read -r -t 2 -N 4 _hdr <&3 || true
    case "$_hdr" in
        OKAY|FAIL) ;;
        *) exec 3>&- 2>/dev/null || true; echo foreign; return 0 ;;
    esac
    _len=""
    IFS= read -r -t 2 -N 4 _len <&3 || true
    _val=""
    case "$_len" in
        [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
            IFS= read -r -t 2 -N "$((16#$_len))" _val <&3 || true ;;
    esac
    exec 3>&- 2>/dev/null || true
    case "$_val" in
        ''|*[!0-9a-fA-F]*) echo foreign ;;
        *) printf 'adb:%s\n' "$_val" ;;
    esac
}

lfa_adb_server_version() {  # decimal ADB_SERVER_VERSION, if an adb server runs
    local _p
    _p="$(lfa_adb_probe "${1:-${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}}")"
    case "$_p" in
        adb:*) _p="${_p#adb:}"; printf '%d\n' "$((16#$_p))" ;;
        *) return 1 ;;
    esac
}

lfa_adb_kill_server() {  # [port]
    local _p="${1:-${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}}" _bin
    _bin="$(lfa_adb_engine_bin)"
    command -v "$_bin" >/dev/null 2>&1 || return 0
    lfa_adb_exec "$_bin" "$_p" kill-server >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ "$(lfa_adb_probe "$_p")" = "closed" ] && return 0
        sleep 0.5
    done
    return 1
}

lfa_adb_start_server() {  # [engine]
    local _e="${1:-${ADB_ENGINE:-stock}}" _bin _p _probe
    _bin="$(lfa_adb_engine_bin "$_e")"
    _p="${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}"
    command -v "$_bin" >/dev/null 2>&1 || return 1
    lfa_adb_exec "$_bin" "$_p" start-server >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        _probe="$(lfa_adb_probe "$_p")"
        case "$_probe" in adb:*) return 0 ;; esac
        sleep 0.5
    done
    return 1
}

# Switch the engine that owns the configured port. Refuses to kill anything
# that is not an adb server; a foreign listener is reported, never touched.
lfa_adb_switch_engine() {  # $1 = stock|termux-adb
    local _want="${1:-stock}" _probe _bin
    _bin="$(lfa_adb_engine_bin "$_want")"
    command -v "$_bin" >/dev/null 2>&1 || {
        echo "[!] ${_want} is not installed; the server was left alone." >&2
        return 1
    }
    _probe="$(lfa_adb_probe)"
    case "$_probe" in
        foreign)
            echo "[!] Port ${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT} is held by a process that is not an adb server." >&2
            echo "    Nothing was killed. Move adb to another port: lfa adb port 5038" >&2
            return 3 ;;
        adb:*)
            echo "[*] Stopping the running adb server..."
            lfa_adb_kill_server || {
                echo "[!] The old server did not release the port." >&2
                return 1
            } ;;
    esac
    echo "[*] Starting the $_want adb server on port ${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}..."
    if lfa_adb_start_server "$_want"; then
        return 0
    fi
    echo "[!] The $_want server did not answer on the port." >&2
    if [ "$_want" != "stock" ]; then
        echo "    Falling back to the stock server." >&2
        lfa_adb_kill_server >/dev/null 2>&1 || true
        lfa_adb_start_server stock >/dev/null 2>&1 || true
    fi
    return 1
}

# A guarded export so a plain `adb` typed in Termux uses a non-default port.
lfa_adb_shell_hook() {
    local _rc="${HOME:-/nonexistent}/.bashrc" _port="${ADB_SERVER_PORT:-$LFA_ADB_DEFAULT_PORT}"
    [ -f "$_rc" ] || : > "$_rc" 2>/dev/null || return 0
    sed -i '/^# >>> lfa-adb-port >>>$/,/^# <<< lfa-adb-port <<<$/d' "$_rc" 2>/dev/null || true
    if [ "$_port" != "$LFA_ADB_DEFAULT_PORT" ]; then
        {
            printf '# >>> lfa-adb-port >>>\n'
            printf '# Generated by Linux for Android: adb server is not on 5037.\n'
            printf 'export ANDROID_ADB_SERVER_PORT=%s\n' "$_port"
            printf '# <<< lfa-adb-port <<<\n'
        } >> "$_rc" 2>/dev/null || true
    fi
}

lfa_adb_usb_list() {
    lfa_adb_termux_usb_ok || return 1
    termux-usb -l 2>/dev/null \
        | tr -d '\r' | tr -d '[]"' | tr ',' '\n' \
        | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
        | grep '^/dev/bus/usb/' || true
}

lfa_adb_state() {  # $1 = serial
    [ -n "${1:-}" ] || return 1
    lfa_adb_run -s "$1" get-state 2>/dev/null
}

lfa_adb_connect() {  # $1 = host, $2 = port, [$3 = quiet]
    local _host="${1:-127.0.0.1}" _port="${2:-}" _quiet="${3:-0}" _i
    local _tries="${LFA_ADB_CONNECT_TRIES:-10}"
    local LFA_ADB_RUN_TIMEOUT="${LFA_ADB_RUN_TIMEOUT:-8}"
    case "$_tries" in ''|*[!0-9]*|0) _tries=10 ;; esac
    lfa_adb_port_ok "$_port" || {
        echo "[!] Invalid port: ${_port:-empty}" >&2
        return 2
    }
    lfa_adb_require || return 1
    [ "$_quiet" = "1" ] || echo "[*] Connecting to $_host:$_port ..."
    lfa_adb_run connect "$_host:$_port" 2>&1 | sed 's/^/    /' || true
    for ((_i = 1; _i <= _tries; _i++)); do
        if [ "$(lfa_adb_state "$_host:$_port")" = "device" ]; then
            [ "$_quiet" = "1" ] || echo "[*] Connected: $_host:$_port"
            return 0
        fi
        [ "$_i" -lt "$_tries" ] && sleep 0.5
    done
    if [ "$(lfa_adb_state "$_host:$_port")" = "offline" ]; then
        echo "[!] $_host:$_port is paired but still offline." >&2
    else
        echo "[!] Could not connect to $_host:$_port." >&2
        echo "    Re-open Wireless debugging and check the port, then retry." >&2
    fi
    return 1
}

lfa_adb_mdns_port() {  # print the connect port from adb mdns, if any
    lfa_adb_have || return 1
    lfa_adb_run mdns services 2>/dev/null \
        | awk '/_adb-tls-connect/ {print $NF}' \
        | sed 's/.*://' | sed 's/[^0-9].*//' | head -n1 | grep -E '^[0-9]+$'
}

lfa_adb_serial() {
    local _cand _d
    lfa_adb_have || return 1
    lfa_adb_conf_load
    _cand=""
    [ -n "$ADB_PORT" ] && _cand="${ADB_HOST:-127.0.0.1}:$ADB_PORT"
    for _cand in "$ADB_SERIAL" "$_cand" "127.0.0.1:5555"; do
        [ -n "$_cand" ] || continue
        if [ "$(lfa_adb_state "$_cand")" = "device" ]; then
            printf '%s\n' "$_cand"
            return 0
        fi
    done
    _d="$(lfa_adb_run devices 2>/dev/null | awk 'NR>1 && $2=="device" && $1 !~ /^emulator-/ {print $1; exit}')"
    [ -n "$_d" ] || return 1
    printf '%s\n' "$_d"
}

lfa_adb_pair() {  # [--host H] [--port P] [--code C] [--connect-port CP]
    local _host="" _port="" _code="" _cport="" _mdns
    while [ $# -gt 0 ]; do
        case "$1" in
            --host)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _host="$2"; shift 2 ;;
            --port)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _port="$2"; shift 2 ;;
            --code)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _code="$2"; shift 2 ;;
            --connect-port)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _cport="$2"; shift 2 ;;
            -h|--help)
                cat <<'PAIRHELP'
Usage: lfa adb pair [--host H] [--port P] [--code C] [--connect-port CP]

Open Developer options > Wireless debugging > Pair device with pairing code.
The dialog shows a pairing port and a 6-digit code. The main Wireless
debugging screen shows the connect port (a different number).
PAIRHELP
                return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    lfa_adb_ensure || return 1
    lfa_adb_conf_load
    _host="${_host:-${ADB_HOST:-127.0.0.1}}"
    lfa_adb_host_ok "$_host" || { echo "[!] Invalid host: $_host" >&2; return 2; }
    if [ -z "$_port" ]; then
        if [ ! -t 0 ]; then
            echo "[!] Pass --port and --code when run non-interactively." >&2
            return 2
        fi
        read -r -p "Pairing port (from the pairing dialog): " _port || true
    fi
    if [ -z "$_code" ]; then
        if [ ! -t 0 ]; then
            echo "[!] Pass --port and --code when run non-interactively." >&2
            return 2
        fi
        read -r -s -p "Pairing code (6 digits, hidden): " _code || true
        echo ""
    fi
    lfa_adb_port_ok "$_port" || { echo "[!] Invalid pairing port: $_port" >&2; return 2; }
    lfa_adb_code_ok "$_code" || { echo "[!] The pairing code is six digits." >&2; return 2; }

    echo "[*] Pairing with $_host:$_port ..."
    if ! lfa_adb_run pair "$_host:$_port" "$_code"; then
        echo "[!] Pairing failed. Check the port and code, and keep the dialog open." >&2
        echo "    On the same phone, try: lfa adb pair --host <LAN IP> --port ..." >&2
        echo "    Some OEMs bind the pairing service to Wi-Fi only." >&2
        return 1
    fi
    unset _code

    if [ -z "$_cport" ]; then
        _cport="$(lfa_adb_mdns_port || true)"
    fi
    if [ -z "$_cport" ]; then
        if [ -t 0 ]; then
            read -r -p "Connect port (Wireless debugging screen): " _cport || true
        else
            echo "[!] Paired, but no connect port. Pass --connect-port on the next run." >&2
            echo "    Or run: adb connect 127.0.0.1:PORT" >&2
            return 1
        fi
    fi
    lfa_adb_port_ok "$_cport" || { echo "[!] Invalid connect port: $_cport" >&2; return 2; }
    if ! lfa_adb_connect "$_host" "$_cport"; then
        echo "[i] Pairing succeeded; the connect step failed. Re-open Wireless" >&2
        echo "    debugging and run: lfa adb connect $_host $_cport" >&2
        return 1
    fi
    ADB_ENABLED=1
    ADB_HOST="$_host"
    ADB_PORT="$_cport"
    ADB_SERIAL="$_host:$_cport"
    ADB_AUTOSTART="${ADB_AUTOSTART:-1}"
    lfa_adb_conf_save || return 1
    echo "[*] Saved. Plain 'adb' now works in Termux."
    echo "    For the desktop terminal: lfa adb guest on"
}

lfa_adb_status() {
    lfa_adb_conf_load
    local _s _state
    echo "Android adb control"
    if lfa_adb_have; then
        echo "  adb:        $(lfa_adb_run version 2>/dev/null | head -n1)"
    else
        echo "  adb:        missing (pkg install android-tools)"
    fi
    echo "  config:     $(lfa_adb_conf_path)"
    echo "  enabled:    $ADB_ENABLED"
    echo "  host:       $ADB_HOST"
    echo "  port:       ${ADB_PORT:-not saved}"
    echo "  autostart:  $ADB_AUTOSTART"
    echo "  engine:     $ADB_ENGINE (binary: $(lfa_adb_engine_bin))"
    echo "  server tag: tcp:127.0.0.1:$ADB_SERVER_PORT"
    echo "  wired auto: $ADB_OTG_AUTO (lfa adb otg on|off)"
    if ! lfa_adb_have; then
        echo "  server:     not checked"
        return 0
    fi
    _state="$(lfa_adb_server_version 2>/dev/null || true)"
    if [ -n "$_state" ]; then
        echo "  server:     running (1.0.$_state)"
    else
        echo "  server:     not running"
    fi
    if _s="$(lfa_adb_serial)"; then
        _state="$(lfa_adb_state "$_s" || true)"
        echo "  device:     $_s (${_state:-unknown})"
        if [ "$_state" = "device" ]; then
            echo "  android:    SDK $(lfa_adb_run -s "$_s" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')"
            echo "  shell uid:  $(lfa_adb_run -s "$_s" shell id 2>/dev/null | tr -d '\r' | head -n1)"
        fi
    else
        echo "  device:     none"
        echo "              Pair with: lfa adb pair"
    fi
    if lfa_adb_otg_engine_ok; then
        echo "  usb:        termux-adb $(lfa_adb_run version 2>/dev/null | sed -n 's/.*version //p' | head -n1) present"
    else
        echo "  usb:        termux-adb missing (lfa adb otg setup)"
    fi
    local _inst _root _n=0
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_adb_rootfs "$_inst")"
        if [ -f "$_root$LFA_ADB_GUEST_MARKER" ]; then
            echo "  guest adb:  $_inst"
            _n=$((_n + 1))
        fi
    done < <(pd_instances 2>/dev/null)
    [ "$_n" = "0" ] && echo "  guest adb:  off (run: lfa adb guest on)"
    return 0
}

lfa_adb_doctor() {
    local _fix="${1:-0}" _s _host _port _ok=0
    lfa_adb_conf_load
    echo "adb doctor"
    if ! lfa_adb_have; then
        echo "  [x] adb is missing"
        echo "      Run: pkg install android-tools"
        return 1
    fi
    echo "  [ok] $(lfa_adb_run version 2>/dev/null | head -n1)"
    echo "  [!] engine: $ADB_ENGINE, server tag tcp:127.0.0.1:$ADB_SERVER_PORT"
    local _probe
    _probe="$(lfa_adb_probe)"
    case "$_probe" in
        adb:*) echo "  [ok] adb server answers on port $ADB_SERVER_PORT (1.0.$((16#${_probe#adb:})))" ;;
        closed) echo "  [x] no adb server on port $ADB_SERVER_PORT"; _ok=1 ;;
        foreign)
            echo "  [x] port $ADB_SERVER_PORT is held by a non-adb process"
            echo "      Nothing is killed. Move adb:  lfa adb port 5038"
            _ok=1 ;;
    esac
    if [ "$ADB_OTG_AUTO" = "1" ]; then
        if lfa_adb_otg_engine_ok && lfa_adb_termux_usb_ok; then
            echo "  [ok] wired auto-search is on (termux-usb + termux-adb)"
        else
            echo "  [x] wired auto-search is on but termux-usb/termux-adb is missing"
            echo "      Run: lfa adb otg setup"
            _ok=1
        fi
    else
        echo "  [i] wired auto-search is off (lfa adb otg on)"
    fi
    _host="$ADB_HOST"; _port="$ADB_PORT"
    if [ -n "$_port" ]; then
        if (exec 3<>"/dev/tcp/$_host/$_port") 2>/dev/null; then
            echo "  [ok] $_host:$_port accepts TCP"
            exec 3>&- 2>/dev/null || true
        else
            echo "  [x] $_host:$_port is closed; Wireless debugging is probably off"
            _ok=1
        fi
    else
        echo "  [!] No port saved yet; run: lfa adb pair"
    fi
    if _s="$(lfa_adb_serial)"; then
        echo "  [ok] device $_s ($(lfa_adb_state "$_s"))"
        echo "       $(lfa_adb_run -s "$_s" shell id 2>/dev/null | tr -d '\r' | head -n1)"
    else
        echo "  [x] No device is connected"
        _ok=1
        if [ -n "$_port" ]; then
            echo "      Try: lfa adb connect $_host $_port"
        fi
        if [ "$ADB_ENGINE" != "termux-adb" ] && lfa_adb_usb_list 2>/dev/null | grep -q .; then
            echo "      A USB device is attached but the stock server cannot see it."
            echo "      Enable wired mode:  lfa adb otg on"
        fi
    fi
    local _inst _root _n=0
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_adb_rootfs "$_inst")"
        [ -f "$_root$LFA_ADB_GUEST_MARKER" ] || continue
        _n=$((_n + 1))
        if [ -x "$_root/usr/bin/adb" ] || [ -x "$_root/usr/local/bin/adb" ]; then
            echo "  [ok] guest $_inst has adb"
        else
            echo "  [x] guest $_inst is marked but has no adb binary"
            _ok=1
        fi
        if [ -f "$_root$LFA_ADB_GUEST_HOOK" ]; then
            echo "  [ok] guest $_inst profile hook present"
        else
            echo "  [x] guest $_inst profile hook missing (run: lfa adb guest on)"
            _ok=1
        fi
    done < <(pd_instances 2>/dev/null)
    [ "$_n" = "0" ] && echo "  [i] guest adb is off (run: lfa adb guest on)"
    if [ "$_fix" = "1" ]; then
        echo "[*] Fixing: restarting the $ADB_ENGINE server"
        if lfa_adb_switch_engine "$ADB_ENGINE"; then
            if [ -n "$_port" ]; then
                lfa_adb_connect "$_host" "$_port" 1 || true
            fi
        else
            _ok=1
        fi
    fi
    return "$_ok"
}

lfa_adb_reconnect() {
    local _mdns
    lfa_adb_conf_load
    lfa_adb_require || return 1
    lfa_adb_run start-server >/dev/null 2>&1 || true
    if [ -n "$ADB_PORT" ] && lfa_adb_connect "$ADB_HOST" "$ADB_PORT" 1; then
        echo "[*] Reconnected to $ADB_HOST:$ADB_PORT"
        return 0
    fi
    _mdns="$(lfa_adb_mdns_port || true)"
    if [ -n "$_mdns" ]; then
        if lfa_adb_connect "$ADB_HOST" "$_mdns" 1; then
            ADB_ENABLED=1; ADB_PORT="$_mdns"; ADB_SERIAL="$ADB_HOST:$_mdns"
            lfa_adb_conf_save || true
            echo "[*] Reconnected to $ADB_HOST:$_mdns (discovered)"
            return 0
        fi
    fi
    echo "[!] No device. Open Developer options > Wireless debugging and" >&2
    echo "    keep the screen on, then run: lfa adb reconnect" >&2
    return 1
}

lfa_adb_disconnect() {
    lfa_adb_conf_load
    lfa_adb_require || return 1
    if [ -n "$ADB_SERIAL" ]; then
        lfa_adb_run disconnect "$ADB_SERIAL" 2>&1 | sed 's/^/    /' || true
    fi
    ADB_ENABLED=0
    lfa_adb_conf_save || true
    echo "[*] Disconnected. Pair again with: lfa adb pair"
}

lfa_adb_guest_pkg() {  # $1 = distro or rootfs family
    case "${1:-}" in
        ubuntu|debian|kali) echo "adb" ;;
        fedora|opensuse|archlinux|void|alpine) echo "android-tools" ;;
        custom)
            local _fam
            _fam="$(lfa_adb_guest_family "${2:-}" || true)"
            case "$_fam" in
                ubuntu|debian|kali) echo "adb" ;;
                fedora|opensuse|archlinux|void|alpine) echo "android-tools" ;;
                *) echo "" ;;
            esac ;;
        *) echo "" ;;
    esac
}

lfa_adb_guest_family() {  # $1 = rootfs; print a package family name
    local _root="${1:-}" _rel="" _id="" _like=""
    if [ -n "$_root" ] && [ -f "$_root/etc/os-release" ]; then
        # shellcheck disable=SC1090
        _rel="$(
            . "$_root/etc/os-release" 2>/dev/null || true
            printf '%s\n%s\n' "${ID:-}" "${ID_LIKE:-}"
        )"
        _id="$(printf '%s\n' "$_rel" | sed -n '1p')"
        _like="$(printf '%s\n' "$_rel" | sed -n '2p')"
    fi
    local _t
    for _t in $_id $_like; do
        case "$_t" in
            ubuntu|debian|kali) echo "$_t"; return 0 ;;
            fedora) echo fedora; return 0 ;;
            opensuse*|suse) echo opensuse; return 0 ;;
            arch*) echo archlinux; return 0 ;;
            void) echo void; return 0 ;;
            alpine) echo alpine; return 0 ;;
        esac
    done
    return 1
}

lfa_adb_guest_write_hooks() {  # $1 = rootfs, $2 = user
    local _root="$1" _user="$2" _home _rc _socket
    [ -n "$_root" ] && [ -d "$_root" ] || return 1
    _socket="$(lfa_adb_socket)"
    mkdir -p "$_root/etc/profile.d" 2>/dev/null || true
    if [ -d "$_root/etc/profile.d" ]; then
        cat > "$_root$LFA_ADB_GUEST_HOOK" <<EOF
# Generated by Linux for Android: real adb, Termux owns the server.
export ADB_SERVER_SOCKET=$_socket
EOF
        chmod 644 "$_root$LFA_ADB_GUEST_HOOK" 2>/dev/null || true
    fi
    [ -n "$_user" ] || _user="user"
    _home="$_root/home/$_user"
    mkdir -p "$_home" 2>/dev/null || return 1
    _rc="$_home/.bashrc"
    [ -f "$_rc" ] || : > "$_rc"
    # Drop an older block, then append the current one.
    sed -i '/^# >>> lfa-adb >>>$/,/^# <<< lfa-adb <<<$/d' "$_rc" 2>/dev/null || true
    {
        printf '# >>> lfa-adb >>>\n'
        printf '# Generated by Linux for Android: use the Termux adb server.\n'
        printf 'export ADB_SERVER_SOCKET=%s\n' "$_socket"
        printf '# <<< lfa-adb <<<\n'
    } >> "$_rc"
    chmod 644 "$_rc" 2>/dev/null || true
    printf 'ENABLED=1\nSERVER=%s\n' "$_socket" \
        > "$_root$LFA_ADB_GUEST_MARKER"
    chmod 644 "$_root$LFA_ADB_GUEST_MARKER" 2>/dev/null || true
    # Share the paired key so a guest-started server can authenticate too.
    if [ -f "$HOME/.android/adbkey" ] && [ -f "$HOME/.android/adbkey.pub" ]; then
        mkdir -p "$_home/.android" 2>/dev/null || true
        cp -f "$HOME/.android/adbkey" "$_home/.android/adbkey" 2>/dev/null || true
        cp -f "$HOME/.android/adbkey.pub" "$_home/.android/adbkey.pub" 2>/dev/null || true
        chmod 600 "$_home/.android/adbkey" 2>/dev/null || true
        chmod 644 "$_home/.android/adbkey.pub" 2>/dev/null || true
    fi
    return 0
}

lfa_adb_guest_remove_hooks() {  # $1 = rootfs, $2 = user
    local _root="$1" _user="${2:-user}" _home _rc
    rm -f "$_root$LFA_ADB_GUEST_HOOK" "$_root$LFA_ADB_GUEST_MARKER" 2>/dev/null || true
    _home="$_root/home/$_user"
    _rc="$_home/.bashrc"
    if [ -f "$_rc" ]; then
        sed -i '/^# >>> lfa-adb >>>$/,/^# <<< lfa-adb <<<$/d' "$_rc" 2>/dev/null || true
    fi
    rm -f "$_home/.android/adbkey" "$_home/.android/adbkey.pub" 2>/dev/null || true
    return 0
}

lfa_adb_guest_pkg_run() {  # $1 = family, rest = command words
    local _fam="$1"
    shift
    [ "$#" -gt 0 ] || return 0
    [ -n "${INSTANCE_NAME:-}" ] || return 1
    case "$_fam" in
        ubuntu|debian|kali)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- apt-get "$@" ;;
        fedora)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- dnf "$@" ;;
        opensuse)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- zypper "$@" ;;
        archlinux)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- pacman "$@" ;;
        void)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- xbps-install "$@" ;;
        alpine)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- apk "$@" ;;
        *) return 1 ;;
    esac
}

lfa_adb_guest_install() {  # $1 = family, $2 = package
    local _fam="$1" _pkg="$2"
    case "$_fam" in
        ubuntu|debian|kali)
            lfa_adb_guest_pkg_run "$_fam" update -y >/dev/null 2>&1 || true
            lfa_adb_guest_pkg_run "$_fam" install -y "$_pkg" ;;
        fedora)
            lfa_adb_guest_pkg_run "$_fam" makecache >/dev/null 2>&1 || true
            lfa_adb_guest_pkg_run "$_fam" install -y "$_pkg" ;;
        opensuse)
            lfa_adb_guest_pkg_run "$_fam" refresh >/dev/null 2>&1 || true
            lfa_adb_guest_pkg_run "$_fam" install -y "$_pkg" ;;
        archlinux)
            lfa_adb_guest_pkg_run "$_fam" -Sy --noconfirm "$_pkg" ;;
        void)
            lfa_adb_guest_pkg_run "$_fam" -S >/dev/null 2>&1 || true
            lfa_adb_guest_pkg_run "$_fam" -y "$_pkg" ;;
        alpine)
            lfa_adb_guest_pkg_run "$_fam" update >/dev/null 2>&1 || true
            lfa_adb_guest_pkg_run "$_fam" add "$_pkg" ;;
        *) return 1 ;;
    esac
}

lfa_adb_guest_remove() {  # $1 = family, $2 = package
    local _fam="$1" _pkg="$2"
    case "$_fam" in
        ubuntu|debian|kali) lfa_adb_guest_pkg_run "$_fam" remove -y "$_pkg" ;;
        fedora)             lfa_adb_guest_pkg_run "$_fam" remove -y "$_pkg" ;;
        opensuse)           lfa_adb_guest_pkg_run "$_fam" remove -y "$_pkg" ;;
        archlinux)          lfa_adb_guest_pkg_run "$_fam" -R --noconfirm "$_pkg" ;;
        void)
            # shellcheck disable=SC2046
            proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- xbps-remove -y -R "$_pkg" ;;
        alpine)             lfa_adb_guest_pkg_run "$_fam" del "$_pkg" ;;
        *) return 1 ;;
    esac
}

lfa_adb_guest_client_version() {  # print the guest adb's 1.0.NN, if runnable
    [ -n "${INSTANCE_NAME:-}" ] || return 1
    [ -d "$(lfa_adb_rootfs "$INSTANCE_NAME")" ] || return 1
    # shellcheck disable=SC2046
    proot-distro login $(pd_login_flags) "$INSTANCE_NAME" -- adb version 2>/dev/null \
        | sed -n 's/.*version 1\.0\.\([0-9][0-9]*\).*/\1/p' | head -n1
}

lfa_adb_guest_on() {
    lfa_adb_ensure || return 1
    require_proot_distro || return 1
    select_installed_instance || return 1
    [ -n "$INSTANCE_NAME" ] || return 1
    local _root _pkg _user _fam _ver _sver
    _root="$(lfa_adb_rootfs "$INSTANCE_NAME")"
    [ -d "$_root" ] || { echo "[!] Missing rootfs for $INSTANCE_NAME." >&2; return 1; }
    _user="${USER_NAME:-${LINUX_USER:-user}}"
    _fam="$(lfa_adb_guest_family "$_root" || true)"
    [ -n "$_fam" ] || _fam="${DISTRO:-}"
    _pkg="$(lfa_adb_guest_pkg "${DISTRO:-}" "$_root")"
    [ -n "$_pkg" ] || _pkg="$(lfa_adb_guest_pkg "$_fam" "$_root")"
    if [ -z "$_pkg" ]; then
        echo "[!] No known adb package for ${DISTRO:-this distro}." >&2
        echo "    Install one manually inside the guest, then rerun this command." >&2
        return 1
    fi
    if [ -x "$_root/usr/bin/adb" ] || [ -x "$_root/usr/local/bin/adb" ]; then
        echo "[*] $_pkg is already installed in $INSTANCE_NAME."
    else
        echo "[*] Installing $_pkg in $INSTANCE_NAME ..."
        if ! lfa_adb_guest_install "$_fam" "$_pkg"; then
            echo "[!] Could not install $_pkg." >&2
            return 1
        fi
    fi
    if [ ! -x "$_root/usr/bin/adb" ] && [ ! -x "$_root/usr/local/bin/adb" ]; then
        echo "[!] $_pkg installed but no adb binary appeared; check the guest." >&2
        return 1
    fi
    # The client compares its ADB server version to the server's and kills a
    # mismatch. adb 1.0.40 and older would kill the newer Termux server, so
    # verify before handing the guest the socket. An unreadable version (a
    # custom root that cannot run it here) is left to the user.
    _ver="$(lfa_adb_guest_client_version || true)"
    _sver="$(lfa_adb_server_version || true)"
    _sver="${_sver:-41}"
    if [ -n "$_ver" ] && [ "$_ver" -lt "$_sver" ] 2>/dev/null; then
        if [ "${LFA_ADB_ALLOW_OLD_CLIENT:-0}" != "1" ]; then
            echo "[!] The guest adb reports 1.0.$_ver; Termux's server is 1.0.$_sver." >&2
            echo "    An older client kills the newer server instead of using it." >&2
            echo "    Update adb in $INSTANCE_NAME, or set LFA_ADB_ALLOW_OLD_CLIENT=1" >&2
            echo "    to connect it anyway." >&2
            return 1
        fi
        echo "[!] Using the older guest adb (1.0.$_ver) because" >&2
        echo "    LFA_ADB_ALLOW_OLD_CLIENT=1 is set; expect it to restart the server." >&2
    fi
    echo "[i] The guest will use the Termux adb server and share its key." >&2
    echo "    Commands run as the Android shell user (uid 2000), not root." >&2
    # Generate the Termux key now if this is the first adb run, so the copy
    # below is the real key rather than nothing.
    lfa_adb_run start-server >/dev/null 2>&1 || true
    lfa_adb_guest_write_hooks "$_root" "$_user" || return 1
    lfa_adb_conf_load
    ADB_ENABLED=1
    ADB_AUTOSTART=1
    lfa_adb_conf_save || true
    echo "[*] Guest adb is on for $INSTANCE_NAME ($_pkg)."
    echo "    Open a new desktop terminal, or run inside it:"
    echo "      export ADB_SERVER_SOCKET=$(lfa_adb_socket)"
    echo "      adb devices"
    echo "    The Termux side must stay paired: lfa adb status"
    lfa_adb_autostart || true
}

lfa_adb_guest_off() {
    local _purge="${1:-0}"
    require_proot_distro || return 1
    select_installed_instance || return 1
    [ -n "$INSTANCE_NAME" ] || return 1
    local _root _user _pkg _fam
    _root="$(lfa_adb_rootfs "$INSTANCE_NAME")"
    _user="${USER_NAME:-${LINUX_USER:-user}}"
    if [ "$_purge" = "1" ]; then
        if [ "${UI_TTY:-0}" != "1" ] && [ "${LFA_ASSUME_YES:-0}" != "1" ]; then
            echo "[!] --purge removes the adb package from $INSTANCE_NAME." >&2
            echo "    Re-run interactively, or with LFA_ASSUME_YES=1 if you mean it." >&2
            return 2
        fi
        if ! ui_confirm "Remove the adb package from $INSTANCE_NAME too?" n; then
            echo "[*] Kept the package; removing the hooks only."
            _purge=0
        fi
    fi
    lfa_adb_guest_remove_hooks "$_root" "$_user"
    echo "[*] Guest adb hooks removed from $INSTANCE_NAME."
    if [ "$_purge" = "1" ]; then
        _pkg="$(lfa_adb_guest_pkg "${DISTRO:-}" "$_root")"
        _fam="$(lfa_adb_guest_family "$_root" || true)"
        [ -n "$_pkg" ] || _pkg="$(lfa_adb_guest_pkg "$_fam" "$_root")"
        [ -n "$_fam" ] || _fam="${DISTRO:-}"
        if [ -n "$_pkg" ]; then
            echo "[*] Removing $_pkg from $INSTANCE_NAME ..."
            lfa_adb_guest_remove "$_fam" "$_pkg" || true
        fi
    else
        echo "    The installed adb package is left in place (add --purge to remove it)."
    fi
    echo "    adb in Termux is unaffected."
}

lfa_adb_guest_status() {
    local _inst _root _n=0 _user
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_adb_rootfs "$_inst")"
        if [ -f "$_root$LFA_ADB_GUEST_MARKER" ]; then
            _n=$((_n + 1))
            _user="$(sed -n 's/^USER_NAME="\(.*\)"/\1/p' "$(pd_conf "$_inst" 2>/dev/null)" 2>/dev/null | head -n1)"
            printf '  %-14s on' "$_inst"
            if [ -x "$_root/usr/bin/adb" ] || [ -x "$_root/usr/local/bin/adb" ]; then
                printf '  (adb installed)\n'
            else
                printf '  (adb binary missing)\n'
            fi
            [ -n "$_user" ] && printf '  %-14s user %s\n' "" "$_user"
        else
            printf '  %-14s off\n' "$_inst"
        fi
    done < <(pd_instances 2>/dev/null)
    [ "$_n" = "0" ] && echo "  guest adb is off. Enable with: lfa adb guest on"
    return 0
}

lfa_adb_autostart() {
    local _want _started=0
    lfa_adb_conf_load
    [ "$ADB_ENABLED" = "1" ] || return 0
    [ "$ADB_AUTOSTART" = "1" ] || return 0
    lfa_adb_have || return 0
    _want="$ADB_ENGINE"
    if [ "$ADB_OTG_AUTO" = "1" ] && lfa_adb_termux_usb_ok && lfa_adb_otg_engine_ok; then
        _want="termux-adb"
    fi
    [ "$_want" = "termux-adb" ] && ! lfa_adb_otg_engine_ok && _want="stock"
    case "$(lfa_adb_probe)" in
        foreign) return 0 ;;  # never fight a foreign listener at boot
        closed) lfa_adb_start_server "$_want" >/dev/null 2>&1 && _started=1 ;;
    esac
    # Keep the saved engine honest if auto-search chose a different one.
    if [ "$_started" = "1" ] && [ "$_want" != "$ADB_ENGINE" ]; then
        ADB_ENGINE="$_want"
        lfa_adb_conf_save || true
    fi
    if [ -n "$ADB_PORT" ]; then
        # Best effort at session start: do not delay the desktop for a
        # saved wireless port that is no longer reachable.
        LFA_ADB_CONNECT_TRIES="${LFA_ADB_AUTOSTART_TRIES:-1}" \
            lfa_adb_connect "$ADB_HOST" "$ADB_PORT" 1 >/dev/null 2>&1 || true
    fi
    return 0
}

# ------------------------------------------------------------
# Wired USB (OTG) through termux-usb.
# ------------------------------------------------------------
lfa_adb_usb_host_feature() {
    if ! command -v pm >/dev/null 2>&1; then
        echo unknown
        return 0
    fi
    case "$(timeout 5 pm list features 2>/dev/null || true)" in
        *android.hardware.usb.host*) echo yes ;;
        '') echo unknown ;;
        *) echo "not advertised" ;;
    esac
}

lfa_adb_otg_status() {
    local _d _probe
    lfa_adb_conf_load
    _probe="$(lfa_adb_probe)"
    echo "Wired adb (USB OTG)"
    echo "  auto-search: $ADB_OTG_AUTO"
    echo "  engine:      $ADB_ENGINE (binary: $(lfa_adb_engine_bin))"
    case "$_probe" in
        adb:*) echo "  server:      port $ADB_SERVER_PORT, 1.0.$((16#${_probe#adb:}))" ;;
        closed) echo "  server:      nothing on port $ADB_SERVER_PORT" ;;
        foreign) echo "  server:      port $ADB_SERVER_PORT is held by a non-adb process" ;;
    esac
    echo "  usb host:    $(lfa_adb_usb_host_feature)"
    if lfa_adb_termux_usb_ok; then
        echo "  termux-usb:  $(command -v termux-usb)"
    else
        echo "  termux-usb:  missing (pkg install termux-api + Termux:API app)"
    fi
    if lfa_adb_otg_engine_ok; then
        echo "  termux-adb:  $(lfa_adb_run version 2>/dev/null | sed -n 's/.*version //p' | head -n1)"
    else
        echo "  termux-adb:  missing (lfa adb otg setup)"
    fi
    echo "  usb devices:"
    _d="$(lfa_adb_usb_list 2>/dev/null || true)"
    if [ -n "$_d" ]; then
        printf '%s\n' "$_d" | sed 's/^/    /'
    else
        echo "    none attached (or Termux:API has no permission yet)"
    fi
    echo "  adb devices:"
    lfa_adb_run devices 2>/dev/null | sed 's/^/    /' || echo "    adb server not running"
    if [ "$ADB_OTG_AUTO" = "0" ]; then
        echo "  Enable with: lfa adb otg on"
    elif [ "$ADB_ENGINE" != "termux-adb" ]; then
        echo "  [!] auto-search is on but the stock server is active; run: lfa adb otg doctor --fix"
    fi
    return 0
}

lfa_adb_otg_setup() {
    local _install=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --install) _install=1; shift ;;
            -h|--help)
                cat <<'OTGHELP'
Usage: lfa adb otg setup [--install]

Wired OTG needs Termux:API (termux-usb) and the USB-capable adb build
`termux-adb` (MIT, from github.com/nohajc/termux-adb). Use Termux and
Termux:API from F-Droid; Play builds are outdated.

Without --install this only checks and prints the commands. With --install
it downloads the pinned installer, shows the URL, and asks for a literal
"yes" before running anything.
OTGHELP
                return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    lfa_adb_conf_load
    echo "Wired adb setup"
    echo "  usb host:    $(lfa_adb_usb_host_feature)"
    if lfa_adb_termux_usb_ok; then
        echo "  [ok] termux-usb: $(command -v termux-usb)"
    else
        echo "  [x] termux-usb is missing"
        echo "      pkg install termux-api"
        echo "      Also install the Termux:API app from F-Droid."
    fi
    if lfa_adb_otg_engine_ok; then
        echo "  [ok] termux-adb: $(lfa_adb_run version 2>/dev/null | head -n1)"
        echo ""
        echo "Enable wired auto-search with: lfa adb otg on"
        return 0
    fi
    echo "  [x] termux-adb is not installed"
    echo ""
    echo "  Official pinned installer (review it first):"
    echo "    $LFA_ADB_OTG_INSTALL_URL"
    echo "  Commands:"
    echo "    curl -fsSL $LFA_ADB_OTG_INSTALL_URL -o $PREFIX/tmp/termux-adb-install.sh"
    echo "    bash $PREFIX/tmp/termux-adb-install.sh"
    echo "    pkg install -y termux-adb"
    echo ""
    if [ "$_install" != "1" ]; then
        echo "  Nothing was installed. Add --install to do this after a typed yes."
        return 0
    fi
    if [ ! -t 0 ]; then
        echo "[!] --install needs an interactive terminal for the typed yes." >&2
        return 2
    fi
    echo "  This runs third-party code and adds its apt repository."
    printf '  Type "yes" to install termux-adb: '
    local _ans=""
    IFS= read -r _ans || true
    if [ "$_ans" != "yes" ]; then
        echo "[*] Not installing."
        return 2
    fi
    local _tmp="$PREFIX/tmp/lfa-termux-adb-install.$$.sh" _rc=0
    echo "[*] Downloading $LFA_ADB_OTG_INSTALL_URL"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$LFA_ADB_OTG_INSTALL_URL" -o "$_tmp" || _rc=1
    elif command -v wget >/dev/null 2>&1; then
        wget -q "$LFA_ADB_OTG_INSTALL_URL" -O "$_tmp" || _rc=1
    else
        echo "[!] curl or wget is required." >&2
        _rc=1
    fi
    if [ "$_rc" = "0" ] && { [ ! -s "$_tmp" ] || ! grep -q 'termux-adb' "$_tmp" 2>/dev/null; }; then
        echo "[!] The downloaded installer does not look like termux-adb." >&2
        _rc=1
    fi
    if [ "$_rc" = "0" ]; then
        bash "$_tmp" || _rc=$?
    fi
    rm -f "$_tmp" 2>/dev/null || true
    if [ "$_rc" != "0" ]; then
        echo "[!] termux-adb install failed." >&2
        return 1
    fi
    if command -v pkg >/dev/null 2>&1; then
        pkg install -y termux-adb || true
    fi
    if lfa_adb_otg_engine_ok; then
        echo "[*] Installed: $(lfa_adb_run version 2>/dev/null | head -n1)"
        echo "    Next: lfa adb otg on"
        return 0
    fi
    echo "[!] The installer finished but termux-adb is not on PATH." >&2
    return 1
}

lfa_adb_otg_on() {
    lfa_adb_conf_load
    if ! lfa_adb_otg_engine_ok; then
        echo "[!] termux-adb is not installed." >&2
        echo "    Run: lfa adb otg setup --install" >&2
        return 1
    fi
    if ! lfa_adb_termux_usb_ok; then
        echo "[!] termux-usb is missing; wired USB cannot be enumerated." >&2
        echo "    pkg install termux-api, then install the Termux:API app." >&2
        return 1
    fi
    case "$(lfa_adb_usb_host_feature)" in
        no|"not advertised")
            echo "[!] This device does not advertise USB host support; trying anyway." >&2 ;;
    esac
    local _old_engine="$ADB_ENGINE"
    ADB_ENGINE="termux-adb"
    if ! lfa_adb_switch_engine termux-adb; then
        ADB_ENGINE="$_old_engine"
        echo "[!] Wired mode was not enabled; engine left as $ADB_ENGINE." >&2
        return 1
    fi
    ADB_OTG_AUTO=1
    ADB_ENABLED=1
    lfa_adb_conf_save || true
    if [ -n "$ADB_PORT" ]; then
        lfa_adb_connect "$ADB_HOST" "$ADB_PORT" 1 >/dev/null 2>&1 || true
    fi
    echo "[*] Wired auto-search is on. Plug the target in now."
    echo "    Accept the USB permission dialog here and the RSA prompt on the target."
    echo "    Devices appear on their own; no adb command is needed."
    echo "    The guest desktop sees them too after: lfa adb guest on"
}

lfa_adb_otg_off() {
    lfa_adb_conf_load
    local _old="$ADB_ENGINE"
    ADB_ENGINE="stock"
    if [ "$_old" = "termux-adb" ]; then
        lfa_adb_switch_engine stock || {
            echo "[!] Could not switch back to the stock server." >&2
            ADB_ENGINE="$_old"
            return 1
        }
    fi
    ADB_OTG_AUTO=0
    lfa_adb_conf_save || true
    if [ -n "$ADB_PORT" ]; then
        lfa_adb_connect "$ADB_HOST" "$ADB_PORT" 1 >/dev/null 2>&1 || true
    fi
    echo "[*] Wired auto-search is off; the stock adb server is active."
}

lfa_adb_port_cmd() {  # [PORT]
    local _new="${1:-}" _old _inst _root _user
    lfa_adb_conf_load
    if [ -z "$_new" ]; then
        echo "adb server port: $ADB_SERVER_PORT"
        echo "  listener: $(lfa_adb_probe)"
        echo "  change:   lfa adb port 5038"
        return 0
    fi
    lfa_adb_port_ok "$_new" || { echo "[!] Invalid port: $_new" >&2; return 2; }
    if [ "$_new" = "$ADB_SERVER_PORT" ]; then
        echo "[*] adb server is already on port $ADB_SERVER_PORT."
        return 0
    fi
    # Refuse a busy target before stopping the working server.
    case "$(lfa_adb_probe "$_new")" in
        foreign)
            echo "[!] Port $_new is held by a process that is not an adb server." >&2
            echo "    Nothing was changed. Pick another port." >&2
            return 3 ;;
        adb:*)
            echo "[!] Port $_new already has an adb server." >&2
            echo "    Nothing was changed. Pick another port." >&2
            return 3 ;;
    esac
    _old="$ADB_SERVER_PORT"
    echo "[*] Moving the adb server from $_old to $_new..."
    lfa_adb_kill_server "$_old" >/dev/null 2>&1 || true
    ADB_SERVER_PORT="$_new"
    lfa_adb_conf_save || return 1
    lfa_adb_shell_hook
    # Existing guest hooks must follow the new port.
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_adb_rootfs "$_inst")"
        [ -f "$_root$LFA_ADB_GUEST_MARKER" ] || continue
        _user="$(sed -n 's/^USER_NAME="\(.*\)"/\1/p' "$(pd_conf "$_inst" 2>/dev/null)" 2>/dev/null | head -n1)"
        lfa_adb_guest_write_hooks "$_root" "$_user" || true
    done < <(pd_instances 2>/dev/null)
    if ! lfa_adb_switch_engine "$ADB_ENGINE"; then
        echo "[!] Port $ADB_SERVER_PORT is saved, but the server did not start." >&2
        echo "    Run: lfa adb doctor --fix" >&2
        return 1
    fi
    if [ -n "$ADB_PORT" ]; then
        lfa_adb_connect "$ADB_HOST" "$ADB_PORT" 1 >/dev/null 2>&1 || true
    fi
    echo "[*] adb now uses port $ADB_SERVER_PORT."
    echo "    Plain 'adb' in a new Termux shell follows this port."
}

lfa_adb_devices() {  # real adb devices, tagged [usb] or [wireless]
    lfa_adb_conf_load
    lfa_adb_require || return 1
    local _out
    _out="$(lfa_adb_run devices "$@" 2>&1)" || { printf '%s\n' "$_out"; return 1; }
    printf '%s\n' "$_out" | awk '
        /^List of devices attached/ || NF == 0 { print; next }
        $2 ~ /^(device|offline|unauthorized|authorizing|recovery|sideload|bootloader|connecting)$/ {
            print $0 "  " ($1 ~ /:/ ? "[wireless]" : "[usb]")
            next
        }
        { print }
    '
}

lfa_adb_menu() {
    while true; do
        if ! ui_select "Android adb control" "1" \
            "1|Pair / connect|Wireless debugging, no PC needed" \
            "2|Status|adb, device, guest hook, wired" \
            "3|Reconnect|stored port, then mDNS discovery" \
            "4|Wired USB (OTG)|automatic device search over a cable" \
            "5|Guest adb|use real adb inside the desktop" \
            "6|Doctor|diagnose wireless, wired, and the guest" \
            "7|Back|return to the manager"; then
            return 0
        fi
        case "$UI_SELECTED" in
            1) lfa_adb_pair ;;
            2) lfa_adb_status ;;
            3) lfa_adb_reconnect ;;
            4)
                if ! ui_select "Wired USB (OTG)" "1" \
                    "1|Enable auto-search|termux-usb + termux-adb (opt-in)" \
                    "2|Disable auto-search|back to the stock wireless server" \
                    "3|Status|USB devices, engine, permission hints" \
                    "4|Setup|check or install termux-adb" \
                    "5|Back|return"; then
                    continue
                fi
                case "$UI_SELECTED" in
                    1) lfa_adb_otg_on ;;
                    2) lfa_adb_otg_off ;;
                    3) lfa_adb_otg_status ;;
                    4) lfa_adb_otg_setup ;;
                esac ;;
            5)
                if ! ui_select "Guest adb" "1" \
                    "1|Enable|install adb in the guest and use the Termux server" \
                    "2|Disable|remove the hooks" \
                    "3|Status|show every instance" \
                    "4|Back|return"; then
                    continue
                fi
                case "$UI_SELECTED" in
                    1) lfa_adb_guest_on ;;
                    2) lfa_adb_guest_off ;;
                    3) lfa_adb_guest_status ;;
                esac ;;
            6) lfa_adb_doctor ;;
            7) return 0 ;;
        esac
        ui_pause
    done
}

lfa_adb_usage() {
    cat <<'HELP'
Usage: lfa adb COMMAND

  setup                     install adb, then pair in one guided pass
  pair [options]            pair with Wireless debugging (port + 6-digit code)
      --host HOST           default 127.0.0.1
      --port PORT           pairing port from the dialog
      --code CODE           six-digit pairing code
      --connect-port PORT   port from the main Wireless debugging screen
  connect [HOST] [PORT]     connect to a saved or given port
  reconnect                 retry the saved port, then discover it with mDNS
  disconnect                drop the connection and clear the saved port
  shell [COMMAND]           run the real adb shell on the saved device
  shell -s SERIAL [COMMAND] run on a specific wired or wireless device
  repl [-s SERIAL]          interactive adb shell
  devices [-l]              real `adb devices`; wired and wireless together
  status                    adb, engine, devices, ports, guest, wired state
  doctor [--fix]            diagnose; --fix restarts the selected engine
  guest on|off|status       real adb inside the Linux desktop (opt-in)
      --purge               guest off: also remove the adb package
  otg on|off|auto|status    wired USB: automatic search via termux-usb
  otg setup [--install]     check, or install termux-adb after a typed yes
  otg doctor [--fix]        wired diagnostics (same as doctor, USB detail)
  port [PORT]               move the adb server off a busy 5037, persisted
  autostart on|off          start/connect adb with start-linux
  menu                      interactive adb menu

Plain `adb` is the real thing: in Termux after setup, and inside the guest
after `lfa adb guest on`. It runs as the Android shell user (uid 2000), not
root. Wireless debugging needs Android 11+. On older Android, run
`adb tcpip 5555` once from a PC over USB. Wired OTG uses Termux:API's
termux-usb; when auto-search is on, a plugged target appears on its own
after you accept the USB permission and the target's RSA prompt.
HELP
}

lfa_adb_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        st) _sub=status ;;
        pa|p) _sub=pair ;;
        con|co) _sub=connect ;;
        rc) _sub=reconnect ;;
        dis|dc) _sub=disconnect ;;
        doc|d) _sub=doctor ;;
        gu|g) _sub=guest ;;
        au|a) _sub=autostart ;;
        dev|dv) _sub=devices ;;
        sh) _sub=shell ;;
        r) _sub=repl ;;
        help|-h|--help) lfa_adb_usage; return 0 ;;
    esac
    case "$_sub" in
        setup)
            lfa_adb_ensure || return 1
            lfa_adb_conf_load
            if lfa_adb_have && [ -n "$ADB_SERIAL" ] && [ "$(lfa_adb_state "$ADB_SERIAL")" = "device" ]; then
                echo "[*] Already connected: $ADB_SERIAL"
                echo "    Plain 'adb' works in Termux."
                return 0
            fi
            lfa_adb_pair "$@" ;;
        pair) lfa_adb_pair "$@" ;;
        connect)
            local _h="${1:-}" _p="${2:-}"
            lfa_adb_conf_load
            _h="${_h:-${ADB_HOST:-127.0.0.1}}"
            lfa_adb_host_ok "$_h" || { echo "[!] Invalid host: $_h" >&2; return 2; }
            _p="${_p:-$ADB_PORT}"
            [ -n "$_p" ] || { echo "Usage: lfa adb connect [HOST] [PORT]" >&2; return 2; }
            lfa_adb_connect "$_h" "$_p" || return 1
            ADB_ENABLED=1; ADB_HOST="$_h"; ADB_PORT="$_p"; ADB_SERIAL="$_h:$_p"
            lfa_adb_conf_save || true ;;
        reconnect) lfa_adb_reconnect ;;
        disconnect) lfa_adb_disconnect ;;
        shell|devices)
            local _s="" _args=()
            lfa_adb_conf_load
            lfa_adb_require || return 1
            if [ "$_sub" = "shell" ] && { [ "${1:-}" = "-s" ] || [ "${1:-}" = "--serial" ]; }; then
                _s="${2:-}"
                lfa_adb_host_ok "$_s" || { echo "[!] Invalid serial: $_s" >&2; return 2; }
                shift 2
            fi
            if [ "$_sub" = "devices" ]; then
                lfa_adb_devices "$@"
                return $?
            fi
            [ -n "$_s" ] || _s="$(lfa_adb_serial)" || {
                echo "[!] No device. Pair with: lfa adb pair" >&2
                echo "    Wired target: lfa adb otg on" >&2
                return 1
            }
            lfa_adb_run -s "$_s" shell "$@" ;;
        repl)
            local _s=""
            lfa_adb_conf_load
            lfa_adb_require || return 1
            if [ "${1:-}" = "-s" ] || [ "${1:-}" = "--serial" ]; then
                _s="${2:-}"
                lfa_adb_host_ok "$_s" || { echo "[!] Invalid serial: $_s" >&2; return 2; }
            fi
            [ -n "$_s" ] || _s="$(lfa_adb_serial)" || {
                echo "[!] No device. Pair with: lfa adb pair" >&2
                echo "    Wired target: lfa adb otg on" >&2
                return 1
            }
            lfa_adb_run -s "$_s" shell ;;
        status) lfa_adb_status ;;
        doctor)
            local _fix=0
            [ "${1:-}" = "--fix" ] && _fix=1
            lfa_adb_doctor "$_fix" ;;
        otg)
            local _what="${1:-status}"
            shift || true
            case "$_what" in
                on|enable|auto)
                    case "${1:-on}" in
                        off|disable|0) lfa_adb_otg_off ;;
                        *) lfa_adb_otg_on ;;
                    esac ;;
                off|disable) lfa_adb_otg_off ;;
                setup|install) lfa_adb_otg_setup "$@" ;;
                status|st) lfa_adb_otg_status ;;
                doctor)
                    local _ofix=0
                    [ "${1:-}" = "--fix" ] && _ofix=1
                    lfa_adb_doctor "$_ofix" ;;
                *) echo "Usage: lfa adb otg on|off|auto on|off|status|setup|doctor" >&2; return 2 ;;
            esac ;;
        port)
            lfa_adb_port_cmd "${1:-}" ;;
        guest)
            local _what="${1:-status}" _purge=0
            shift || true
            while [ $# -gt 0 ]; do
                case "$1" in
                    --purge) _purge=1; shift ;;
                    -i|--instance)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        CLI_INSTANCE="$2"; shift 2 ;;
                    *) echo "Unknown option: $1" >&2; return 2 ;;
                esac
            done
            CLI_INSTANCE="${CLI_INSTANCE:-}"
            case "$_what" in
                on|enable) lfa_adb_guest_on "$_purge" ;;
                off|disable) lfa_adb_guest_off "$_purge" ;;
                status|st) lfa_adb_guest_status ;;
                *) echo "Usage: lfa adb guest on|off|status [-i NAME] [--purge]" >&2; return 2 ;;
            esac ;;
        autostart)
            local _v="${1:-}" _set
            case "$_v" in
                on) _set=1 ;;
                off) _set=0 ;;
                *) echo "Usage: lfa adb autostart on|off" >&2; return 2 ;;
            esac
            lfa_adb_conf_load
            ADB_AUTOSTART="$_set"
            lfa_adb_conf_save || return 1
            echo "[*] adb autostart: $_v" ;;
        menu) lfa_adb_menu ;;
        *) echo "Unknown adb command: $_sub" >&2; lfa_adb_usage >&2; return 2 ;;
    esac
}
