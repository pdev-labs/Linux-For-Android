#!/bin/bash
# Phone-as-server mode for Linux for Android (`lfa serve`).
#
# Server mode is an orchestration layer over the per-instance resources that
# already exist:
#   - lfa-headless.sh  background keepalive login (no desktop/X11/VNC/Pulse)
#   - lfa-slots.sh     opt-in guest sshd on the instance's slot port (2200+N)
#   - lfa-web.sh       existing web-desktop share (needs a running display)
#   - Termux wake lock explicit `termux-wake-lock`/`termux-wake-unlock`
#
# There is no second copy of the configuration.  Headless settings live in
# `lfa headless` state, guest SSH keys/config in the slot state, and web share
# state in `lfa web` state.  The only serve-specific state is a small wake
# lock holder list under $PREFIX/var/lib/lfa/serve/wake.holders (mode 0600 in
# a 0700 directory), so stopping one served instance does not release a wake
# lock still requested by another holder or by `lfa serve wake on`.
#
# Defaults are loopback-only for SSH (`127.0.0.1`); `--lan` is an explicit
# opt-in bind to `0.0.0.0`.  Termux's own sshd on port 8022 is never changed.

lfa_serve_error() {
    echo "[!] $*" >&2
}

lfa_serve_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_serve_root() {
    printf '%s\n' "${LFA_SERVE_ROOT:-$(lfa_serve_prefix)/var/lib/lfa/serve}"
}

lfa_serve_wake_holders_file() {
    printf '%s/wake.holders\n' "$(lfa_serve_root)"
}

lfa_serve_usage() {
    cat <<'SERVEHELP'
Linux for Android - phone-as-server mode

Usage: lfa serve <command> [options]

  start (up) [options]     start a background keepalive server and its
                           opt-in guest sshd (loopback by default)
  stop (down)              stop the headless server, guest sshd and web share
  status (st) [--json]     show server, SSH, web, wake, battery and LAN state
  ssh [on|off|status]      enable/start (loopback default), disable, or show
                           the per-instance guest sshd
  web [on|off|status]      start (background), stop, or show the web-desktop
                           share; `on` accepts the `lfa web start` options
  pair [--qr] [--json]     print connection details and host-key fingerprint
                           for the guest sshd (QR needs qrencode)
  wake [on|off|status]     acquire, release or show the Termux wake lock
  enable [options]         start now and write the Termux:Boot server hook
  disable (off)            stop and remove server/SSH state and the boot hook
  logs [--follow]          show the headless, guest sshd and web logs
  help                     show this help

Options for start/enable/status/pair:
  -i, --instance NAME      distribution to use (required with several)
      --no-ssh             start the keepalive server without starting SSH
      --lan                bind the guest sshd to 0.0.0.0 (explicit opt-in;
                           requires SSH, which is on unless --no-ssh)
      --wake               hold a Termux wake lock while the server runs
      --root               run the guest keepalive command as root
      --user NAME          override the guest user for the keepalive command
      --command CMD        command run in the guest (e.g. a web service);
                           default is a keepalive login
      --restart            restart an already-running headless server
      --no-start           with enable: write the boot hook without starting
      --all                with stop/disable: act on every installed instance
      --json               machine-readable status
  -f, --follow             with logs: follow the headless log
      --qr                 with pair: render the SSH command as a QR code

Guest SSH uses the instance slot port (2201, 2202, ...), host keys and config
under $PREFIX/var/lib/lfa/instances/<instance>.ssh, and the guest user's
password or ~/.ssh/authorized_keys.  The pairing output includes the host-key
fingerprint; the QR carries only the connection command, not a password.  The
web desktop uses the
existing `lfa web` passcode (printed once, never stored); the web share
requires a running X display, and `serve start` itself starts no desktop,
X11, VNC or PulseAudio.  The wake lock is requested only when asked (--wake or
`lfa serve wake on`) and uses termux-wake-lock / termux-wake-unlock; the
battery and thermal hints are read-only from termux-battery-status.  The boot
hook is the headless hook ~/.termux/boot/lfa-headless-<instance>.sh.
Termux's sshd on 8022 and unrelated instances are never modified.
SERVEHELP
}

lfa_serve_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_serve_pick_instance() {
    local _want="${1:-}" _i _n
    local -a _list=()
    if declare -F lfa_slots_cli_pick_instance >/dev/null 2>&1; then
        lfa_slots_cli_pick_instance "$_want"
        return $?
    fi
    mapfile -t _list < <(pd_instances 2>/dev/null || true)
    if [ "${#_list[@]}" -eq 0 ]; then
        lfa_serve_error "No distributions installed."
        return 1
    fi
    if [ -n "$_want" ]; then
        for _i in "${_list[@]}"; do
            [ "$_i" = "$_want" ] && { printf '%s\n' "$_want"; return 0; }
        done
        lfa_serve_error "No installed distribution named '$_want'."
        return 1
    fi
    _n="${#_list[@]}"
    if [ "$_n" -eq 1 ]; then
        printf '%s\n' "${_list[0]}"
        return 0
    fi
    lfa_serve_error "Multiple distributions installed. Choose one with -i NAME:"
    printf '    %s\n' "${_list[@]}" >&2
    return 1
}

# ------------------------------------------------------------
# Termux wake lock with holder tracking
# ------------------------------------------------------------

lfa_serve_wake_holders_list() {
    local _f
    _f="$(lfa_serve_wake_holders_file)"
    [ -r "$_f" ] || return 0
    sed -n '/^[^#[:space:]][^[:space:]]*$/p' "$_f" 2>/dev/null
}

lfa_serve_wake_active() {
    [ -n "$(lfa_serve_wake_holders_list)" ]
}

lfa_serve_wake_has_holder() { # $1 token
    local _tok="$1" _line _f
    _f="$(lfa_serve_wake_holders_file)"
    [ -r "$_f" ] || return 1
    while IFS= read -r _line; do
        [ "$_line" = "$_tok" ] && return 0
    done < "$_f"
    return 1
}

lfa_serve_wake_holders_json() {
    local _first=1 _h _esc
    printf '['
    while IFS= read -r _h; do
        [ -n "$_h" ] || continue
        [ "$_first" = "1" ] || printf ','
        _esc="$(lfa_serve_json_escape "$_h")"
        printf '"%s"' "$_esc"
        _first=0
    done < <(lfa_serve_wake_holders_list)
    printf ']'
}

lfa_serve_wake_write() { # zero or more holder tokens; replaces the holder file
    local _root _f _tmp _tok
    _root="$(lfa_serve_root)"
    _f="$(lfa_serve_wake_holders_file)"
    if [ "$#" -eq 0 ]; then
        rm -f "$_f" 2>/dev/null || true
        return 0
    fi
    mkdir -p "$_root" 2>/dev/null || {
        lfa_serve_error "Could not create serve state directory $_root."
        return 1
    }
    chmod 700 "$_root" 2>/dev/null || true
    _tmp="$_f.tmp.$$"
    : > "$_tmp" 2>/dev/null || {
        lfa_serve_error "Could not write wake-lock state."
        return 1
    }
    chmod 600 "$_tmp" 2>/dev/null || true
    for _tok in "$@"; do
        [ -n "$_tok" ] || continue
        printf '%s\n' "$_tok" >> "$_tmp" 2>/dev/null || {
            rm -f "$_tmp" 2>/dev/null || true
            lfa_serve_error "Could not write wake-lock state."
            return 1
        }
    done
    mv -f "$_tmp" "$_f" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        lfa_serve_error "Could not install wake-lock state."
        return 1
    }
    return 0
}

lfa_serve_wake_add() { # $1 holder token
    local _tok="${1:-}" _cur _line _found=0 _was_active=0
    local -a _new=()
    case "$_tok" in
        ''|*[!A-Za-z0-9_.:-]*) lfa_serve_error "Invalid wake-lock holder token."; return 1 ;;
    esac
    _cur="$(lfa_serve_wake_holders_list)"
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        if [ "$_line" = "$_tok" ]; then
            _found=1
        fi
        _new+=("$_line")
    done <<< "$_cur"
    [ "$_found" = "1" ] && return 0
    [ -n "$_cur" ] && _was_active=1
    if [ "$_was_active" = "0" ]; then
        command -v termux-wake-lock >/dev/null 2>&1 || {
            lfa_serve_error "termux-wake-lock is not available. Install Termux:API/termux-tools."
            return 1
        }
        if ! termux-wake-lock >/dev/null 2>&1; then
            lfa_serve_error "termux-wake-lock failed."
            return 1
        fi
    fi
    _new+=("$_tok")
    if ! lfa_serve_wake_write "${_new[@]}"; then
        if [ "$_was_active" = "0" ] && command -v termux-wake-unlock >/dev/null 2>&1; then
            termux-wake-unlock >/dev/null 2>&1 || true
        fi
        return 1
    fi
    return 0
}

lfa_serve_wake_remove() { # $1 holder token
    local _tok="${1:-}" _f _line _matched=0
    local -a _new=()
    _f="$(lfa_serve_wake_holders_file)"
    [ -r "$_f" ] || return 0
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        if [ "$_line" = "$_tok" ]; then
            _matched=1
            continue
        fi
        _new+=("$_line")
    done < "$_f"
    [ "$_matched" = "1" ] || return 0
    if [ "${#_new[@]}" -eq 0 ]; then
        command -v termux-wake-unlock >/dev/null 2>&1 || {
            lfa_serve_error "termux-wake-unlock is not available; wake lock state kept."
            return 1
        }
        if ! termux-wake-unlock >/dev/null 2>&1; then
            lfa_serve_error "termux-wake-unlock failed."
            return 1
        fi
        lfa_serve_wake_write || return 1
    else
        lfa_serve_wake_write "${_new[@]}" || return 1
    fi
    return 0
}

lfa_serve_wake_off_all() {
    local _active=0
    lfa_serve_wake_active && _active=1
    if [ "$_active" = "1" ]; then
        command -v termux-wake-unlock >/dev/null 2>&1 || {
            lfa_serve_error "termux-wake-unlock is not available."
            return 1
        }
        if ! termux-wake-unlock >/dev/null 2>&1; then
            lfa_serve_error "termux-wake-unlock failed."
            return 1
        fi
    fi
    lfa_serve_wake_write || return 1
    return 0
}

# ------------------------------------------------------------
# Battery/thermal hint (read-only, best-effort, short timeout)
# ------------------------------------------------------------

lfa_serve_battery_reset() {
    # shellcheck disable=SC2034  # globals consumed by status rendering
    LFA_SERVE_BATTERY_LOADED=0
    # shellcheck disable=SC2034
    LFA_SERVE_BATTERY_PCT=""
    # shellcheck disable=SC2034
    LFA_SERVE_BATTERY_TEMP=""
    # shellcheck disable=SC2034
    LFA_SERVE_BATTERY_STATUS=""
    # shellcheck disable=SC2034
    LFA_SERVE_BATTERY_PLUGGED=""
}

lfa_serve_battery_load() {
    local _out="" _raw
    [ "${LFA_SERVE_BATTERY_LOADED:-0}" = "1" ] && return 0
    LFA_SERVE_BATTERY_LOADED=1
    LFA_SERVE_BATTERY_PCT=""
    LFA_SERVE_BATTERY_TEMP=""
    LFA_SERVE_BATTERY_STATUS=""
    LFA_SERVE_BATTERY_PLUGGED=""
    command -v termux-battery-status >/dev/null 2>&1 || return 0
    if declare -F lfa_android_timeout >/dev/null 2>&1; then
        _raw="$(lfa_android_timeout 3 termux-battery-status 2>/dev/null || true)"
    elif command -v timeout >/dev/null 2>&1; then
        _raw="$(timeout 3 termux-battery-status 2>/dev/null || true)"
    else
        _raw="$(termux-battery-status 2>/dev/null || true)"
    fi
    [ -n "$_raw" ] || return 0
    _out="$(printf '%s' "$_raw" | tr '\r\n' '  ')"
    if [[ "$_out" =~ \"percentage\"[[:space:]]*:[[:space:]]*([0-9]+) ]]; then
        LFA_SERVE_BATTERY_PCT="${BASH_REMATCH[1]}"
    fi
    if [[ "$_out" =~ \"temperature\"[[:space:]]*:[[:space:]]*([0-9]+([.][0-9]+)?) ]]; then
        LFA_SERVE_BATTERY_TEMP="${BASH_REMATCH[1]}"
    fi
    if [[ "$_out" =~ \"status\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
        LFA_SERVE_BATTERY_STATUS="${BASH_REMATCH[1]}"
    fi
    if [[ "$_out" =~ \"plugged\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
        LFA_SERVE_BATTERY_PLUGGED="${BASH_REMATCH[1]}"
    fi
    return 0
}

lfa_serve_battery_charging() {
    case "${LFA_SERVE_BATTERY_PLUGGED:-}" in
        ''|UNPLUGGED|unplugged) ;;
        *) return 0 ;;
    esac
    case "${LFA_SERVE_BATTERY_STATUS:-}" in
        CHARGING|charging|FULL|full) return 0 ;;
    esac
    return 1
}

lfa_serve_battery_json_num() { # $1 raw numeric or empty -> JSON number/null
    case "${1:-}" in
        ''|*[!0-9.]*|*.*.*|.*|*.) printf 'null' ;;
        *) printf '%s' "$1" ;;
    esac
}

# ------------------------------------------------------------
# Status helpers
# ------------------------------------------------------------

lfa_serve_lan_ip() {
    if declare -F lfa_web_lan_ip >/dev/null 2>&1; then
        lfa_web_lan_ip 2>/dev/null && return 0
    fi
    local _ip=""
    if command -v ip >/dev/null 2>&1; then
        _ip="$(ip -4 -o addr show 2>/dev/null | awk '
            $2 !~ /^(lo|rmnet|ccmni|dummy|tun|tap|ppp)/ {
                split($4, a, "/"); print a[1]; exit
            }')"
    fi
    case "$_ip" in
        ''|127.*|0.0.0.0|*[!0-9.]*) return 1 ;;
    esac
    printf '%s\n' "$_ip"
}

lfa_serve_ssh_status_json() { # $1 instance
    local _inst="$1" _port=0 _bind="127.0.0.1" _user="" _enabled=0 _running=0 _pid=0 _dir=""
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    _port="${LFA_SLOT_SSH_PORT:-0}"
    _bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    _user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=1
    _dir="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    if _pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null)"; then
        _running=1
    else
        _pid=0
    fi
    printf '{"instance":"%s","enabled":%s,"running":%s,"pid":%s,"port":%s,"bind":"%s","user":"%s","lan":%s,"state_dir":"%s"}\n' \
        "$(lfa_serve_json_escape "$_inst")" \
        "$([ "$_enabled" = 1 ] && echo true || echo false)" \
        "$([ "$_running" = 1 ] && echo true || echo false)" \
        "$_pid" "$_port" "$(lfa_serve_json_escape "$_bind")" \
        "$(lfa_serve_json_escape "$_user")" \
        "$([ "$_bind" = "0.0.0.0" ] && echo true || echo false)" \
        "$(lfa_serve_json_escape "$_dir")"
}

lfa_serve_web_status_json() { # $1 instance
    local _inst="$1" _pid=0 _running=0 _url="" _enc="" _transport="" _viewers=0 _state
    _state="$(lfa_web_state_file "$_inst" 2>/dev/null || true)"
    if _pid="$(lfa_web_running_pid "$_inst" 2>/dev/null)"; then
        _running=1
        _url="$(lfa_web_state_get "$_state" url 2>/dev/null || true)"
        _enc="$(lfa_web_state_get "$_state" encoder 2>/dev/null || true)"
        _transport="$(lfa_web_state_get "$_state" transport 2>/dev/null || true)"
        _viewers="$(lfa_web_state_get "$_state" viewers 2>/dev/null || true)"
        case "$_viewers" in ''|*[!0-9]*) _viewers=0 ;; esac
    else
        _pid=0
    fi
    printf '{"instance":"%s","running":%s,"pid":%s,"url":"%s","encoder":"%s","transport":"%s","viewers":%s,"state_file":"%s"}\n' \
        "$(lfa_serve_json_escape "$_inst")" \
        "$([ "$_running" = 1 ] && echo true || echo false)" \
        "$_pid" "$(lfa_serve_json_escape "$_url")" \
        "$(lfa_serve_json_escape "$_enc")" \
        "$(lfa_serve_json_escape "$_transport")" \
        "$_viewers" "$(lfa_serve_json_escape "$_state")"
}

lfa_serve_wake_status_json() {
    local _lock=0 _unlock=0 _active=0
    command -v termux-wake-lock >/dev/null 2>&1 && _lock=1
    command -v termux-wake-unlock >/dev/null 2>&1 && _unlock=1
    lfa_serve_wake_active && _active=1
    printf '{"enabled":%s,"holders":%s,"lock_available":%s,"unlock_available":%s}\n' \
        "$([ "$_active" = 1 ] && echo true || echo false)" \
        "$(lfa_serve_wake_holders_json)" \
        "$([ "$_lock" = 1 ] && echo true || echo false)" \
        "$([ "$_unlock" = 1 ] && echo true || echo false)"
}

lfa_serve_status_json() { # $1 instance
    local _inst="$1" _hpid="" _hrun=false _hpid_num=0 _hauto=false _hook="" _hstate=""
    local _huser="" _hcmd="" _hroot=0 _ssh_port=0 _ssh_bind="127.0.0.1" _ssh_user=""
    local _ssh_en=0 _ssh_run=0 _ssh_pid_num=0 _ssh_dir=""
    local _web_run=0 _web_pid_num=0 _web_url="" _web_enc="" _web_tr="" _web_viewers=0 _web_state=""
    local _wake=0 _wake_avail=0 _pct="" _temp="" _bstat="" _plugged="" _lan=false
    lfa_serve_battery_load
    lfa_headless_config_load "$_inst" >/dev/null 2>&1 || true
    _huser="$LFA_HEADLESS_USER"
    _hcmd="$LFA_HEADLESS_COMMAND"
    _hroot="$LFA_HEADLESS_ROOTFLAG"
    _hstate="$(lfa_headless_dir "$_inst" 2>/dev/null || true)"
    _hook="$(lfa_headless_boot_hook "$_inst" 2>/dev/null || true)"
    if _hpid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null)"; then
        _hrun=true
        _hpid_num="$_hpid"
    fi
    [ -x "$_hook" ] && _hauto=true
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    _ssh_port="${LFA_SLOT_SSH_PORT:-0}"
    _ssh_bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    _ssh_user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    _ssh_dir="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    lfa_slots_ssh_enabled "$_inst" && _ssh_en=1
    if _ssh_pid_num="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null)"; then
        _ssh_run=1
    else
        _ssh_pid_num=0
    fi
    _web_state="$(lfa_web_state_file "$_inst" 2>/dev/null || true)"
    if _web_pid_num="$(lfa_web_running_pid "$_inst" 2>/dev/null)"; then
        _web_run=1
        _web_url="$(lfa_web_state_get "$_web_state" url 2>/dev/null || true)"
        _web_enc="$(lfa_web_state_get "$_web_state" encoder 2>/dev/null || true)"
        _web_tr="$(lfa_web_state_get "$_web_state" transport 2>/dev/null || true)"
        _web_viewers="$(lfa_web_state_get "$_web_state" viewers 2>/dev/null || true)"
        case "$_web_viewers" in ''|*[!0-9]*) _web_viewers=0 ;; esac
    else
        _web_pid_num=0
    fi
    lfa_serve_wake_active && _wake=1
    command -v termux-wake-lock >/dev/null 2>&1 && _wake_avail=1
    _pct="$LFA_SERVE_BATTERY_PCT"
    _temp="$LFA_SERVE_BATTERY_TEMP"
    _bstat="$LFA_SERVE_BATTERY_STATUS"
    _plugged="$LFA_SERVE_BATTERY_PLUGGED"
    if [ "$_ssh_en" = 1 ] && [ "$_ssh_bind" = "0.0.0.0" ]; then
        _lan=true
    elif [ "$_web_run" = 1 ]; then
        _lan=true
    fi
    printf '{"instance":"%s","headless_running":%s,"headless_pid":%s,"headless_state_dir":"%s","user":"%s","root":%s,"command":"%s","ssh_enabled":%s,"ssh_running":%s,"ssh_pid":%s,"ssh_port":%s,"ssh_bind":"%s","ssh_user":"%s","ssh_lan":%s,"ssh_state_dir":"%s","web_running":%s,"web_pid":%s,"web_url":"%s","web_encoder":"%s","web_transport":"%s","web_viewers":%s,"web_state_file":"%s","wake":%s,"wake_available":%s,"wake_holders":%s,"autostart":%s,"hook":"%s","battery_percentage":%s,"battery_temperature":%s,"battery_status":"%s","battery_plugged":"%s","charging":%s,"lan_exposed":%s}\n' \
        "$(lfa_serve_json_escape "$_inst")" \
        "$_hrun" "$_hpid_num" "$(lfa_serve_json_escape "$_hstate")" \
        "$(lfa_serve_json_escape "$([ "$_hroot" = 1 ] && echo root || echo "$_huser")")" \
        "$([ "$_hroot" = 1 ] && echo true || echo false)" \
        "$(lfa_serve_json_escape "$_hcmd")" \
        "$([ "$_ssh_en" = 1 ] && echo true || echo false)" \
        "$([ "$_ssh_run" = 1 ] && echo true || echo false)" \
        "$_ssh_pid_num" "$_ssh_port" \
        "$(lfa_serve_json_escape "$_ssh_bind")" \
        "$(lfa_serve_json_escape "$_ssh_user")" \
        "$([ "$_ssh_bind" = "0.0.0.0" ] && echo true || echo false)" \
        "$(lfa_serve_json_escape "$_ssh_dir")" \
        "$([ "$_web_run" = 1 ] && echo true || echo false)" \
        "$_web_pid_num" "$(lfa_serve_json_escape "$_web_url")" \
        "$(lfa_serve_json_escape "$_web_enc")" \
        "$(lfa_serve_json_escape "$_web_tr")" "$_web_viewers" \
        "$(lfa_serve_json_escape "$_web_state")" \
        "$([ "$_wake" = 1 ] && echo true || echo false)" \
        "$([ "$_wake_avail" = 1 ] && echo true || echo false)" \
        "$(lfa_serve_wake_holders_json)" \
        "$_hauto" "$(lfa_serve_json_escape "$_hook")" \
        "$(lfa_serve_battery_json_num "$_pct")" \
        "$(lfa_serve_battery_json_num "$_temp")" \
        "$(lfa_serve_json_escape "$_bstat")" \
        "$(lfa_serve_json_escape "$_plugged")" \
        "$(lfa_serve_battery_charging && echo true || echo false)" \
        "$_lan"
}

lfa_serve_status_text() { # $1 instance
    local _inst="$1" _hpid="" _hook="" _hstate="" _huser="" _hcmd="" _hroot=0
    local _ssh_port=0 _ssh_bind="127.0.0.1" _ssh_user="" _ssh_en=0 _ssh_run=0 _ssh_pid=""
    local _ssh_dir="" _web_run=0 _web_pid="" _web_url="" _web_enc="" _web_tr="" _web_holders=""
    local _web_viewers=0 _web_state="" _wake=0 _wake_avail=0 _bad=0 _chg="" _temp_i=""
    lfa_serve_battery_load
    lfa_headless_config_load "$_inst" >/dev/null 2>&1 || true
    _huser="$LFA_HEADLESS_USER"
    _hcmd="$LFA_HEADLESS_COMMAND"
    _hroot="$LFA_HEADLESS_ROOTFLAG"
    _hstate="$(lfa_headless_dir "$_inst" 2>/dev/null || true)"
    _hook="$(lfa_headless_boot_hook "$_inst" 2>/dev/null || true)"
    _hpid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null || true)"
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    _ssh_port="${LFA_SLOT_SSH_PORT:-0}"
    _ssh_bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    _ssh_user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    _ssh_dir="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    lfa_slots_ssh_enabled "$_inst" && _ssh_en=1
    _ssh_pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    _web_state="$(lfa_web_state_file "$_inst" 2>/dev/null || true)"
    _web_pid="$(lfa_web_running_pid "$_inst" 2>/dev/null || true)"
    if [ -n "$_web_pid" ]; then
        _web_run=1
        _web_url="$(lfa_web_state_get "$_web_state" url 2>/dev/null || true)"
        _web_enc="$(lfa_web_state_get "$_web_state" encoder 2>/dev/null || true)"
        _web_tr="$(lfa_web_state_get "$_web_state" transport 2>/dev/null || true)"
        _web_viewers="$(lfa_web_state_get "$_web_state" viewers 2>/dev/null || true)"
        case "$_web_viewers" in ''|*[!0-9]*) _web_viewers=0 ;; esac
    fi
    lfa_serve_wake_active && _wake=1
    command -v termux-wake-lock >/dev/null 2>&1 && _wake_avail=1
    _web_holders="$(lfa_serve_wake_holders_list | tr '\n' ',' | sed 's/,$//; s/,/, /g')"

    echo "instance:      $_inst"
    if [ -n "$_hpid" ]; then
        echo "headless:      running (pid $_hpid)"
    else
        echo "headless:      stopped"
    fi
    echo "user:          $([ "$_hroot" = 1 ] && echo root || echo "$_huser")"
    echo "command:       $_hcmd"
    echo "headless dir:  $_hstate"
    if [ -x "$_hook" ]; then
        echo "autostart:     yes ($_hook)"
    else
        echo "autostart:     no"
    fi
    echo "guest sshd:    $([ "$_ssh_en" = 1 ] && echo enabled || echo disabled), $([ -n "$_ssh_pid" ] && echo "running (pid $_ssh_pid)" || echo stopped)"
    echo "ssh port:      $_ssh_port"
    echo "ssh bind:      $_ssh_bind"
    echo "ssh user:      $_ssh_user"
    echo "ssh state:     $_ssh_dir"
    if [ "$_web_run" = 1 ]; then
        echo "web desktop:   running (pid $_web_pid)"
        [ -n "$_web_url" ] && echo "web url:       $_web_url"
        [ -n "$_web_enc" ] && echo "web encoder:   $_web_enc"
        [ -n "$_web_tr" ] && echo "web transport: $_web_tr"
        echo "web viewers:   $_web_viewers"
    else
        echo "web desktop:   stopped"
    fi
    if [ "$_wake" = 1 ]; then
        echo "wake lock:     on (holders: ${_web_holders:-unknown})"
    else
        echo "wake lock:     off"
    fi
    echo "wake tool:     $([ "$_wake_avail" = 1 ] && echo available || echo unavailable)"
    if [ -n "$LFA_SERVE_BATTERY_PCT" ]; then
        echo "battery:       ${LFA_SERVE_BATTERY_PCT}% (${LFA_SERVE_BATTERY_STATUS:-unknown}, ${LFA_SERVE_BATTERY_PLUGGED:-unknown}, ${LFA_SERVE_BATTERY_TEMP:-unknown} C)"
    else
        echo "battery:       unavailable"
    fi
    if [ "$_ssh_en" = 1 ] && [ "$_ssh_bind" = "0.0.0.0" ]; then
        echo "lan exposure:  guest sshd on 0.0.0.0:$_ssh_port"
        lfa_serve_error "guest SSH is bound to 0.0.0.0; use it only on a trusted Wi-Fi and stop sharing when done."
        _bad=$((_bad + 1))
    elif [ "$_web_run" = 1 ]; then
        echo "lan exposure:  web desktop${_web_url:+ at $_web_url}"
        lfa_serve_error "web desktop is reachable on the LAN with its one-time passcode; stop it when done."
        _bad=$((_bad + 1))
    else
        echo "lan exposure:  none"
    fi
    if [ -n "$LFA_SERVE_BATTERY_PCT" ]; then
        if [ "$LFA_SERVE_BATTERY_PCT" -le 20 ] 2>/dev/null && ! lfa_serve_battery_charging; then
            lfa_serve_error "battery is low (${LFA_SERVE_BATTERY_PCT}%); plug in before a long server session."
            _bad=$((_bad + 1))
        fi
        _temp_i="${LFA_SERVE_BATTERY_TEMP%%.*}"
        case "$_temp_i" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$_temp_i" -ge 45 ] 2>/dev/null; then
                    lfa_serve_error "battery temperature is ${LFA_SERVE_BATTERY_TEMP} C; Android may throttle or stop background work."
                    _bad=$((_bad + 1))
                fi ;;
        esac
    fi
    [ "$_bad" -gt 0 ] || true
    return 0
}

# ------------------------------------------------------------
# SSH actions
# ------------------------------------------------------------

lfa_serve_ssh_on() { # $1 instance, $2 lan 0/1
    local _inst="$1" _lan="${2:-0}" _lanflag=0 _desired="127.0.0.1"
    local _port _user _enabled=0 _bind _was_running=""
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    _port="${LFA_SLOT_SSH_PORT:-2201}"
    _user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=1
    _bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    if [ "$_lan" = "1" ]; then
        _lanflag=1
        _desired="0.0.0.0"
    fi
    _was_running="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    if [ -n "$_was_running" ] && [ "$_bind" != "$_desired" ]; then
        lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
        _was_running=""
    fi
    if [ -n "$_was_running" ]; then
        echo "[ok] Guest sshd is already running for $_inst on port $_port (bind $_bind)."
    else
        if [ "$_enabled" != "1" ] || [ "$_bind" != "$_desired" ]; then
            lfa_slots_ssh_ensure "$_inst" "$_lanflag" || {
                lfa_serve_error "Could not configure the guest sshd for $_inst."
                return 1
            }
            if ! lfa_slots_ssh_start "$_inst"; then
                lfa_serve_error "Could not start the guest sshd for $_inst on port $_port."
                return 1
            fi
            _bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo "$_desired")"
            echo "[ok] Guest sshd started for $_inst on port $_port (bind $_bind)."
        else
            if ! lfa_slots_ssh_start "$_inst"; then
                lfa_serve_error "Could not start the guest sshd for $_inst on port $_port."
                return 1
            fi
            echo "[ok] Guest sshd started for $_inst on port $_port (bind $_bind)."
        fi
    fi
    echo "     From this phone: ssh -p $_port $_user@127.0.0.1"
    if [ "$_bind" = "0.0.0.0" ]; then
        local _ip
        _ip="$(lfa_serve_lan_ip 2>/dev/null || true)"
        echo "[!] LAN exposure: guest sshd is bound to 0.0.0.0:$_port."
        echo "     From the LAN: ssh -p $_port $_user@${_ip:-<phone-LAN-IP>}"
        echo "     Disable or return to loopback with: lfa serve ssh off -i $_inst && lfa serve ssh on -i $_inst"
    fi
    return 0
}

lfa_serve_ssh_off() { # $1 instance
    local _inst="$1"
    lfa_slots_ssh_disable "$_inst" >/dev/null 2>&1 || {
        lfa_serve_error "Could not disable the guest sshd for $_inst."
        return 1
    }
    echo "[ok] Guest sshd disabled for $_inst (stopped; config, keys and PID files removed)."
    return 0
}

lfa_serve_ssh_text() { # $1 instance
    local _inst="$1" _port=0 _bind="127.0.0.1" _user="" _enabled=0 _pid="" _dir=""
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    _port="${LFA_SLOT_SSH_PORT:-0}"
    _bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    _user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    _dir="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=1
    _pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    echo "instance:   $_inst"
    echo "guest sshd: $([ "$_enabled" = 1 ] && echo enabled || echo disabled)"
    echo "running:    $([ -n "$_pid" ] && echo "yes (pid $_pid)" || echo no)"
    echo "port:       $_port"
    echo "bind:       $_bind"
    echo "user:       $_user"
    echo "state dir:  $_dir"
    if [ "$_enabled" = 1 ]; then
        echo "connect:    ssh -p $_port $_user@$([ "$_bind" = "0.0.0.0" ] && lfa_serve_lan_ip 2>/dev/null || echo 127.0.0.1)"
    else
        echo "enable:     lfa serve ssh on -i $_inst"
    fi
    if [ "$_bind" = "0.0.0.0" ]; then
        lfa_serve_error "SSH is bound to 0.0.0.0 (LAN exposed); stop with lfa serve ssh off -i $_inst."
    fi
    return 0
}

lfa_serve_ssh_cmd() {
    local _action="status" _inst="" _lan=0 _json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            on|enable|start|up) _action="on"; shift ;;
            off|disable|stop|down) _action="off"; shift ;;
            status|st) _action="status"; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --lan) _lan=1; shift ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve ssh option: $1"; return 2 ;;
        esac
    done
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    case "$_action" in
        on) lfa_serve_ssh_on "$_inst" "$_lan" ;;
        off) lfa_serve_ssh_off "$_inst" ;;
        status)
            if [ "$_json" = 1 ]; then
                lfa_serve_ssh_status_json "$_inst"
            else
                lfa_serve_ssh_text "$_inst"
            fi ;;
        *) lfa_serve_error "Unknown serve ssh action: $_action"; return 2 ;;
    esac
}

# ------------------------------------------------------------
# Web desktop share actions
# ------------------------------------------------------------

lfa_serve_web_text() { # $1 instance
    local _inst="$1" _state _pid="" _url="" _enc="" _tr="" _viewers="" _started=""
    _state="$(lfa_web_state_file "$_inst" 2>/dev/null || true)"
    _pid="$(lfa_web_running_pid "$_inst" 2>/dev/null || true)"
    if [ -z "$_pid" ]; then
        echo "[i] $_inst: web desktop is not running."
        return 0
    fi
    _url="$(lfa_web_state_get "$_state" url 2>/dev/null || true)"
    _enc="$(lfa_web_state_get "$_state" encoder 2>/dev/null || true)"
    _tr="$(lfa_web_state_get "$_state" transport 2>/dev/null || true)"
    _viewers="$(lfa_web_state_get "$_state" viewers 2>/dev/null || true)"
    _started="$(lfa_web_state_get "$_state" started 2>/dev/null || true)"
    echo "instance:   $_inst"
    echo "web:        running (pid $_pid)"
    [ -n "$_url" ] && echo "url:        $_url"
    [ -n "$_enc" ] && echo "encoder:    $_enc"
    [ -n "$_tr" ] && echo "transport:  $_tr"
    echo "viewers:    ${_viewers:-0}"
    [ -n "$_started" ] && echo "started:    $_started"
    echo "passcode:   hidden (printed once when started; never stored)"
    lfa_serve_error "web desktop is reachable on the LAN; stop with lfa serve web off -i $_inst."
    return 0
}

lfa_serve_web_cmd() {
    local _action="status" _inst="" _json=0
    local -a _web_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            on|enable|start|up) _action="on"; shift ;;
            off|disable|stop|down) _action="off"; shift ;;
            status|st) _action="status"; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *)
                if [ "$_action" = "on" ]; then
                    _web_args+=("$1")
                    shift
                else
                    lfa_serve_error "Unknown serve web option: $1"
                    return 2
                fi ;;
        esac
    done
    if [ "$_action" = "on" ] && [ "$_json" = 1 ]; then
        lfa_serve_error "--json is only supported by serve web status."
        return 2
    fi
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    case "$_action" in
        on)
            local _rc=0
            lfa_web_start -i "$_inst" --detach "${_web_args[@]}" || _rc=$?
            if [ "$_rc" != 0 ]; then
                return "$_rc"
            fi
            echo ""
            echo "[!] Web desktop is reachable on the LAN with its one-time passcode."
            echo "    The passcode is printed above and not stored; stop with: lfa serve web off -i $_inst"
            ;;
        off)
            lfa_web_stop -i "$_inst"
            ;;
        status)
            if [ "$_json" = 1 ]; then
                lfa_serve_web_status_json "$_inst"
            else
                lfa_serve_web_text "$_inst"
            fi ;;
        *) lfa_serve_error "Unknown serve web action: $_action"; return 2 ;;
    esac
}

# ------------------------------------------------------------
# Wake lock commands
# ------------------------------------------------------------

lfa_serve_wake_text() {
    local _enabled=0 _lock=0 _unlock=0 _holders=""
    lfa_serve_wake_active && _enabled=1
    command -v termux-wake-lock >/dev/null 2>&1 && _lock=1
    command -v termux-wake-unlock >/dev/null 2>&1 && _unlock=1
    _holders="$(lfa_serve_wake_holders_list | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
    echo "wake lock:  $([ "$_enabled" = 1 ] && echo on || echo off)"
    echo "holders:    ${_holders:-none}"
    echo "wake tool:  $([ "$_lock" = 1 ] && echo available || echo unavailable)"
    echo "unlock tool: $([ "$_unlock" = 1 ] && echo available || echo unavailable)"
}

lfa_serve_wake_cmd() {
    local _action="status" _json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            on|enable|start|up) _action="on"; shift ;;
            off|disable|stop|down) _action="off"; shift ;;
            status|st) _action="status"; shift ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve wake option: $1"; return 2 ;;
        esac
    done
    case "$_action" in
        on)
            if lfa_serve_wake_add manual; then
                echo "[ok] Wake lock acquired by lfa serve. Release with: lfa serve wake off"
            else
                return 1
            fi ;;
        off)
            local _had=0
            lfa_serve_wake_active && _had=1
            if lfa_serve_wake_off_all; then
                if [ "$_had" = 1 ]; then
                    echo "[ok] Wake lock released."
                else
                    echo "[i] Wake lock was not held by lfa serve."
                fi
            else
                return 1
            fi ;;
        status)
            if [ "$_json" = 1 ]; then
                lfa_serve_wake_status_json
            else
                lfa_serve_wake_text
            fi ;;
        *) lfa_serve_error "Unknown serve wake action: $_action"; return 2 ;;
    esac
}

# ------------------------------------------------------------
# Start / enable / stop / disable
# ------------------------------------------------------------

lfa_serve_config_apply() { # $1 inst, $2 ssh 0/1, $3 lan 0/1, $4 root 0/1, $5 user, $6 has_cmd, $7 command
    local _inst="$1" _ssh="$2" _lan="$3" _root="$4" _user="$5" _has_cmd="$6" _cmd="$7"
    lfa_headless_config_load "$_inst" >/dev/null 2>&1 || true
    if [ "$_ssh" = "1" ]; then
        # shellcheck disable=SC2034  # globals consumed by headless helpers
        LFA_HEADLESS_SSH=1
        if [ "$_lan" = "1" ]; then
            # shellcheck disable=SC2034
            LFA_HEADLESS_LAN=1
        else
            # shellcheck disable=SC2034
            LFA_HEADLESS_LAN=0
        fi
    else
        # shellcheck disable=SC2034
        LFA_HEADLESS_SSH=0
        # shellcheck disable=SC2034
        LFA_HEADLESS_LAN=0
    fi
    # Serve defaults are explicit each time: without --root the configured
    # guest user is used again, even if a previous run requested root.
    if [ "$_root" = "1" ]; then
        # shellcheck disable=SC2034
        LFA_HEADLESS_ROOTFLAG=1
    else
        # shellcheck disable=SC2034
        LFA_HEADLESS_ROOTFLAG=0
    fi
    if [ -n "$_user" ]; then
        # shellcheck disable=SC2034
        LFA_HEADLESS_USER="$_user"
        # shellcheck disable=SC2034
        LFA_HEADLESS_ROOTFLAG=0
    fi
    if [ "$_has_cmd" = "1" ]; then
        # shellcheck disable=SC2034
        LFA_HEADLESS_COMMAND="$_cmd"
    fi
    lfa_headless_config_save "$_inst"
}

lfa_serve_start_common() { # $1 enable 0/1, rest options parsed in caller via globals? no; see below
    lfa_headless_cmd start "$@"
}

lfa_serve_start_cmd() {
    local _enable="${1:-0}" _inst="" _json=0 _lan=0 _wake=0 _no_ssh=0 _root=0 _user=""
    local _command="" _has_command=0 _restart=0 _no_start=0
    shift || true
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            --lan) _lan=1; shift ;;
            --wake) _wake=1; shift ;;
            --no-ssh) _no_ssh=1; shift ;;
            --root) _root=1; shift ;;
            --user)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _user="$2"; shift 2 ;;
            --command|-c)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _command="$2"; _has_command=1; shift 2 ;;
            --restart) _restart=1; shift ;;
            --no-start) _no_start=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            --) shift; break ;;
            *) lfa_serve_error "Unknown serve option: $1"; return 2 ;;
        esac
    done
    if [ "$_json" = 1 ]; then
        lfa_serve_error "--json is only supported by serve status/ssh status/web status/wake status."
        return 2
    fi
    if [ -n "$_user" ] && ! printf '%s' "$_user" | grep -Eq '^[a-z_][a-z0-9_-]*$'; then
        lfa_serve_error "Invalid guest user: $_user"
        return 2
    fi
    if [ "$_has_command" = 1 ] && [ -z "$_command" ]; then
        lfa_serve_error "--command needs a non-empty command."
        return 2
    fi
    if [ "$_lan" = 1 ] && [ "$_no_ssh" = 1 ]; then
        lfa_serve_error "--lan requires SSH (do not combine it with --no-ssh)."
        return 2
    fi
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    local _ssh=1
    [ "$_no_ssh" = 1 ] && _ssh=0
    lfa_serve_config_apply "$_inst" "$_ssh" "$_lan" "$_root" "$_user" "$_has_command" "$_command" || return 1
    if [ "$_no_ssh" = 1 ]; then
        lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
    else
        # Serve SSH defaults to loopback on every start unless --lan is passed,
        # even when the slot previously held a LAN-bound config.
        if ! lfa_slots_ssh_ensure "$_inst" "$_lan"; then
            lfa_serve_error "Could not configure the guest sshd for $_inst."
            return 1
        fi
    fi
    local _wake_held=0 _hook=""
    if [ "$_wake" = 1 ] && { [ "$_enable" != "1" ] || [ "$_no_start" != "1" ]; }; then
        if ! command -v termux-wake-lock >/dev/null 2>&1; then
            lfa_serve_error "termux-wake-lock is not available. Install Termux:API/termux-tools."
            return 1
        fi
        lfa_serve_wake_add "serve:$_inst" || return 1
        _wake_held=1
    fi
    local -a _args=(-i "$_inst")
    [ "$_restart" = 1 ] && _args+=(--restart)
    if [ "$_enable" = "1" ]; then
        [ "$_no_start" = 1 ] && _args+=(--no-start)
        if ! lfa_headless_cmd enable "${_args[@]}"; then
            [ "$_wake_held" = 1 ] && lfa_serve_wake_remove "serve:$_inst" >/dev/null 2>&1 || true
            return 1
        fi
        _hook="$(lfa_headless_boot_hook "$_inst" 2>/dev/null || true)"
        echo "[ok] Server mode enabled for $_inst (headless keepalive + SSH=$([ "$_ssh" = 1 ] && echo on || echo off), boot hook: $_hook)."
    else
        if ! lfa_headless_cmd start "${_args[@]}"; then
            [ "$_wake_held" = 1 ] && lfa_serve_wake_remove "serve:$_inst" >/dev/null 2>&1 || true
            return 1
        fi
        echo "[ok] Server mode started for $_inst."
    fi
    if [ "$_ssh" = 1 ]; then
        lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
        echo "     Guest sshd port ${LFA_SLOT_SSH_PORT:-2201}, bind $(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)."
        echo "     Pairing details: lfa serve pair -i $_inst"
    fi
    if [ "$_lan" = 1 ]; then
        lfa_serve_error "LAN exposure: guest sshd is bound to 0.0.0.0; use it only on a trusted network."
    fi
    if [ "$_wake_held" = 1 ]; then
        echo "     Wake lock held by lfa serve (release with: lfa serve wake off, or stop this instance)."
    elif [ "$_wake" = 1 ]; then
        echo "     Boot hook requests the wake lock at boot."
    fi
    return 0
}

lfa_serve_stop_one() { # $1 inst, $2 disable 0/1
    local _inst="$1" _disable="${2:-0}"
    lfa_headless_stop_instance "$_inst" >/dev/null 2>&1 || true
    lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
    if declare -F lfa_web_stop_one >/dev/null 2>&1; then
        lfa_web_stop_one "$_inst" 1 >/dev/null 2>&1 || true
    fi
    lfa_serve_wake_remove "serve:$_inst" >/dev/null 2>&1 || true
    if [ "$_disable" = "1" ]; then
        lfa_headless_remove "$_inst" >/dev/null 2>&1 || true
        lfa_slots_ssh_disable "$_inst" >/dev/null 2>&1 || true
        rm -rf "$(lfa_serve_dir_for_instance "$_inst")" 2>/dev/null || true
        echo "[ok] Server mode disabled for $_inst (services stopped; SSH config/keys, headless state and boot hook removed)."
    else
        echo "[ok] Server mode stopped for $_inst (headless server, guest sshd, web share and serve wake holder stopped; SSH config and boot hook kept)."
    fi
}

lfa_serve_dir_for_instance() { # reserved for future per-instance state; kept derived from the shared root
    printf '%s/%s\n' "$(lfa_serve_root)" "$1"
}

lfa_serve_stop_cmd() { # $1 disable 0/1, rest args
    local _disable="${1:-0}" _inst="" _all=0
    shift || true
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve stop option: $1"; return 2 ;;
        esac
    done
    if [ "$_all" = 1 ]; then
        [ -z "$_inst" ] || { lfa_serve_error "--all and -i cannot be used together."; return 2; }
        local -a _list=()
        mapfile -t _list < <(pd_instances 2>/dev/null || true)
        if [ "${#_list[@]}" -eq 0 ]; then
            echo "[i] No distributions installed."
            return 0
        fi
        local _i
        for _i in "${_list[@]}"; do
            [ -n "$_i" ] || continue
            lfa_serve_stop_one "$_i" "$_disable"
        done
        return 0
    fi
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    lfa_serve_stop_one "$_inst" "$_disable"
    return 0
}

# ------------------------------------------------------------
# Pairing information and QR (connection details only, no secret)
# ------------------------------------------------------------

lfa_serve_pair_cmd() {
    local _inst="" _json=0 _qr=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            --qr) _qr=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve pair option: $1"; return 2 ;;
        esac
    done
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
    local _port="${LFA_SLOT_SSH_PORT:-2201}" _bind _user _enabled=0 _running=0 _pid="" _dir _host="" _lan=0 _fp="" _cmd _uri _note=""
    _bind="$(lfa_slots_ssh_bind "$_inst" 2>/dev/null || echo 127.0.0.1)"
    _user="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=1
    _pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    [ -n "$_pid" ] && _running=1
    _dir="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    if [ "$_enabled" != "1" ]; then
        lfa_serve_error "Guest sshd is not enabled for $_inst. Run: lfa serve ssh on -i $_inst"
        return 1
    fi
    if [ "$_bind" = "0.0.0.0" ]; then
        _lan=1
        _host="$(lfa_serve_lan_ip 2>/dev/null || true)"
        _host="${_host:-<phone-LAN-IP>}"
        _note="LAN exposed (0.0.0.0); use on a trusted network"
    else
        _host="127.0.0.1"
        _note="loopback only; enable --lan with lfa serve ssh on -i $_inst --lan for other devices"
    fi
    if [ -s "$_dir/ssh_host_ed25519_key.pub" ] && command -v ssh-keygen >/dev/null 2>&1; then
        _fp="$(ssh-keygen -lf "$_dir/ssh_host_ed25519_key.pub" 2>/dev/null | awk '{print $2}' | head -n1 || true)"
    fi
    if [ -z "$_fp" ] && [ -s "$_dir/ssh_host_ed25519_key" ] && command -v ssh-keygen >/dev/null 2>&1; then
        _fp="$(ssh-keygen -lf "$_dir/ssh_host_ed25519_key" 2>/dev/null | awk '{print $2}' | head -n1 || true)"
    fi
    _cmd="ssh -p $_port $_user@$_host"
    _uri="ssh://$_user@$_host:$_port"
    if [ "$_json" = 1 ]; then
        printf '{"instance":"%s","enabled":true,"running":%s,"pid":%s,"host":"%s","port":%s,"bind":"%s","user":"%s","lan":%s,"fingerprint":"%s","command":"%s","uri":"%s","note":"%s"}\n' \
            "$(lfa_serve_json_escape "$_inst")" \
            "$([ "$_running" = 1 ] && echo true || echo false)" \
            "${_pid:-0}" "$(lfa_serve_json_escape "$_host")" "$_port" \
            "$(lfa_serve_json_escape "$_bind")" \
            "$(lfa_serve_json_escape "$_user")" \
            "$([ "$_lan" = 1 ] && echo true || echo false)" \
            "$(lfa_serve_json_escape "$_fp")" \
            "$(lfa_serve_json_escape "$_cmd")" \
            "$(lfa_serve_json_escape "$_uri")" \
            "$(lfa_serve_json_escape "$_note")"
        return 0
    fi
    echo "instance:    $_inst"
    echo "host:        $_host"
    echo "port:        $_port"
    echo "user:        $_user"
    echo "bind:        $_bind"
    echo "fingerprint: ${_fp:-unavailable}"
    echo "command:     $_cmd"
    echo "uri:         $_uri"
    echo "auth:        guest password or ~/.ssh/authorized_keys (the QR is not a password)"
    echo "note:        $_note"
    if [ "$_running" != 1 ]; then
        lfa_serve_error "Guest sshd is enabled but not running. Start it with: lfa serve ssh on -i $_inst"
    fi
    if [ "$_lan" = 1 ]; then
        lfa_serve_error "LAN exposure: guest sshd listens on all interfaces. Disable it when done: lfa serve ssh off -i $_inst"
    fi
    if [ "$_qr" = 1 ]; then
        if command -v qrencode >/dev/null 2>&1; then
            qrencode -t ANSIUTF8 "$_cmd" 2>/dev/null || lfa_serve_error "qrencode could not render the QR code."
        else
            lfa_serve_error "qrencode is not installed. Run: pkg install qrencode (or copy the command above)."
        fi
    fi
    return 0
}

# ------------------------------------------------------------
# Logs
# ------------------------------------------------------------

lfa_serve_logs_cmd() {
    local _inst="" _follow=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --follow|-f) _follow=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve logs option: $1"; return 2 ;;
        esac
    done
    _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
    local _hlog _slog _wlog _d
    _hlog="$(lfa_headless_logfile "$_inst" 2>/dev/null || true)"
    _d="$(lfa_slots_ssh_dir "$_inst" 2>/dev/null || true)"
    _slog="$_d/sshd.log"
    _wlog="$(lfa_web_log_file "$_inst" 2>/dev/null || true)"
    echo "=== headless ($_inst): $_hlog ==="
    if [ -f "$_hlog" ]; then
        if [ "$_follow" = 1 ]; then
            tail -n 50 -f "$_hlog"
            return 0
        fi
        tail -n 50 "$_hlog"
    else
        echo "(no headless log yet)"
    fi
    echo ""
    echo "=== guest sshd ($_inst): $_slog ==="
    if [ -f "$_slog" ]; then tail -n 20 "$_slog"; else echo "(no guest sshd log yet)"; fi
    echo ""
    echo "=== web desktop ($_inst): $_wlog ==="
    if [ -f "$_wlog" ]; then tail -n 20 "$_wlog"; else echo "(no web desktop log yet)"; fi
    return 0
}

# ------------------------------------------------------------
# Top-level command
# ------------------------------------------------------------

lfa_serve_status_cmd() {
    local _inst="" _json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_serve_usage; return 0 ;;
            *) lfa_serve_error "Unknown serve status option: $1"; return 2 ;;
        esac
    done
    lfa_serve_battery_reset
    if [ -n "$_inst" ]; then
        _inst="$(lfa_serve_pick_instance "$_inst")" || return 1
        if [ "$_json" = 1 ]; then lfa_serve_status_json "$_inst"; else lfa_serve_status_text "$_inst"; fi
        return 0
    fi
    local -a _list=()
    mapfile -t _list < <(pd_instances 2>/dev/null || true)
    local _i _first=1 _n=0
    for _i in "${_list[@]}"; do [ -n "$_i" ] && _n=$((_n + 1)); done
    if [ "$_n" -eq 0 ]; then
        if [ "$_json" = 1 ]; then echo '[]'; else echo "No distributions installed."; fi
        return 0
    fi
    if [ "$_json" = 1 ]; then
        printf '['
        for _i in "${_list[@]}"; do
            [ -n "$_i" ] || continue
            [ "$_first" = 1 ] || printf ','
            lfa_serve_status_json "$_i"
            _first=0
        done
        printf ']\n'
    else
        for _i in "${_list[@]}"; do
            [ -n "$_i" ] || continue
            [ "$_first" = 1 ] || echo "--- $_i ---"
            lfa_serve_status_text "$_i"
            _first=0
            [ "$_n" -gt 1 ] || true
        done
    fi
    return 0
}

lfa_serve_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        st) _sub=status ;; up) _sub=start ;; down) _sub=stop ;; off) _sub=disable ;;
        help|-h|--help) lfa_serve_usage; return 0 ;;
    esac
    case "$_sub" in
        start) lfa_serve_start_cmd 0 "$@" ;;
        enable) lfa_serve_start_cmd 1 "$@" ;;
        stop) lfa_serve_stop_cmd 0 "$@" ;;
        disable) lfa_serve_stop_cmd 1 "$@" ;;
        status) lfa_serve_status_cmd "$@" ;;
        ssh) lfa_serve_ssh_cmd "$@" ;;
        web) lfa_serve_web_cmd "$@" ;;
        pair) lfa_serve_pair_cmd "$@" ;;
        wake) lfa_serve_wake_cmd "$@" ;;
        logs) lfa_serve_logs_cmd "$@" ;;
        *) lfa_serve_error "Unknown serve command: $_sub"; lfa_serve_usage >&2; return 2 ;;
    esac
}
