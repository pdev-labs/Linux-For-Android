#!/bin/bash
# Display profiles for `lfa display`.
#
# Switches a guest between a phone-sized profile and an external-monitor
# profile: Xft DPI, cursor size, XFCE xsettings/panel/fonts/WM theme, LXQt
# panel/font settings.  The guest helper is lib/lfa-display-guest.sh; this
# host side discovers the instance, copies the helper into shared /tmp and
# invokes it through proot-distro.  Auto mode watches RandR/X geometry inside
# the guest and re-applies when it changes.
#
# This is userspace desktop configuration, not a display-server feature: it
# cannot make DeX resize Termux:X11 if Android keeps the X screen fixed.  The
# manual profile command always works.

LFA_DISPLAY_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if [ -z "${LFA_DIR:-}" ] && [ -n "$LFA_DISPLAY_SELF_DIR" ] && [ -d "$LFA_DISPLAY_SELF_DIR/../lib" ]; then
    LFA_DIR="$(cd "$LFA_DISPLAY_SELF_DIR/.." && pwd)"
fi
LFA_DISPLAY_TMP="${LFA_DISPLAY_TMP:-$PREFIX/tmp/lfa-display}"
LFA_DISPLAY_GUEST_SRC="${LFA_DISPLAY_GUEST_SRC:-$LFA_DISPLAY_SELF_DIR/lfa-display-guest.sh}"
LFA_DISPLAY_HOST_CONF="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}"
LFA_DISPLAY_SCREEN="${LFA_DISPLAY_SCREEN:-}"
if ! declare -F lfa_slots_load_default >/dev/null 2>&1; then
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$PREFIX/bin/lfa-slots.sh"
    elif [ -n "$LFA_DISPLAY_SELF_DIR" ] && [ -f "$LFA_DISPLAY_SELF_DIR/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$LFA_DISPLAY_SELF_DIR/lfa-slots.sh"
    fi
fi

lfa_display_screen_for() {  # $1 = instance -> display (env override wins)
    local _inst="${1:-}" _d="${LFA_DISPLAY_SCREEN:-}" _s=""
    if [ -z "$_d" ] && [ -n "$_inst" ] && declare -F lfa_slots_load_default >/dev/null 2>&1; then
        _s="$( ( lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true; printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) )"
        [ -n "$_s" ] && _d="$_s"
    fi
    [ -n "$_d" ] || _d=":1"
    printf '%s\n' "$_d"
}

lfa_display_vnc_port_for() {  # $1 = instance; $2 = screen
    local _inst="${1:-}" _screen="${2:-:1}" _p=""
    if [ -n "$_inst" ] && declare -F lfa_slots_load_default >/dev/null 2>&1; then
        _p="$( ( lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true; printf '%s\n' "${LFA_SLOT_VNC_PORT:-}" ) )"
    fi
    if [ -z "$_p" ]; then
        case "$_screen" in
            :*[!0-9]*|:'') _p=5901 ;;
            :*) _p=$((5900 + ${_screen#:})) ;;
            *) _p=5901 ;;
        esac
    fi
    printf '%s\n' "$_p"
}

lfa_display_error() {
    echo "[!] $*" >&2
}

lfa_display_usage() {
    cat <<'DISPLAYHELP'
Usage: lfa display <command> [options]

  status [-i NAME] [--json]          configured profile, live geometry, watcher
  detect [-i NAME] [--json]          read the X display geometry and suggestion
  profile phone|desktop|auto|toggle [-i NAME] [--dpi N] [--json]
                                     update Xft.dpi, XFCE/LXQt panel scale,
                                     fonts, cursor and window theme
  apply [-i NAME] [--json]            re-apply the stored profile
  dpi N [-i NAME]                     force a DPI (72-384) and apply
  toggle [-i NAME]                    switch phone <-> desktop
  watch on|off|status [-i NAME]       geometry watcher for auto mode
  help | -h | --help                  show this help

How it works:
  The guest helper writes ~/.Xresources (Xft.dpi, Xcursor.size) and updates
  XFCE xsettings/xfwm4/xfce4-panel, or LXQt panel/environment settings when
  no XFCE session is present.  Existing non-LFA lines in ~/.Xresources are
  preserved; only the marked LFA block is replaced.

  Geometry comes from xdpyinfo/xrandr on the instance's DISPLAY (:1 for
  the first instance).  A 6-inch phone-sized X
  screen (for example 1280x720) suggests "phone"; a desktop-sized screen
  (1366x768 or larger) suggests "desktop".  Auto mode watches for changes
  every 2 seconds.  If Android/DeX keeps the X resolution fixed, switch
  manually with: lfa display profile desktop -i NAME

  -i NAME is optional when only one distribution is installed.
DISPLAYHELP
}

lfa_display_guest_path() {
    printf '%s/display-guest.sh\n' "$LFA_DISPLAY_TMP"
}

lfa_display_prepare_guest() {
    if [ ! -r "$LFA_DISPLAY_GUEST_SRC" ]; then
        lfa_display_error "Display guest helper is missing: $LFA_DISPLAY_GUEST_SRC"
        return 1
    fi
    mkdir -p "$LFA_DISPLAY_TMP" 2>/dev/null || {
        lfa_display_error "Could not create $LFA_DISPLAY_TMP"
        return 1
    }
    cp -f "$LFA_DISPLAY_GUEST_SRC" "$LFA_DISPLAY_TMP/display-guest.sh" || {
        lfa_display_error "Could not copy the display guest helper"
        return 1
    }
    chmod 755 "$LFA_DISPLAY_TMP/display-guest.sh" 2>/dev/null || true
}

lfa_display_instances() {
    if declare -F lfa_instances >/dev/null 2>&1; then
        lfa_instances
        return
    fi
    if [ -d "$PREFIX/var/lib/proot-distro/containers" ]; then
        for _d in "$PREFIX/var/lib/proot-distro/containers"/*; do
            [ -d "$_d/rootfs" ] && basename "$_d"
        done
    fi
    if [ -d "$PREFIX/var/lib/proot-distro/installed-rootfs" ]; then
        for _d in "$PREFIX/var/lib/proot-distro/installed-rootfs"/*; do
            [ -d "$_d" ] && basename "$_d"
        done
    fi
}

lfa_display_pick_instance() { # $1 = optional requested instance
    local _want="${1:-}" _i _last=""
    local -a _arr=()
    mapfile -t _arr < <(lfa_display_instances)
    if [ "${#_arr[@]}" -eq 0 ]; then
        lfa_display_error "No distributions installed."
        return 1
    fi
    if [ -n "$_want" ]; then
        for _i in "${_arr[@]}"; do
            if [ "$_i" = "$_want" ]; then printf '%s\n' "$_want"; return 0; fi
        done
        lfa_display_error "No installed distribution named '$_want'."
        return 1
    fi
    if [ "${#_arr[@]}" -eq 1 ]; then
        printf '%s\n' "${_arr[0]}"
        return 0
    fi
    _last="$(cat "$HOME/.config/linux-for-android/last-instance" 2>/dev/null || true)"
    if [ -n "$_last" ]; then
        for _i in "${_arr[@]}"; do
            if [ "$_i" = "$_last" ]; then printf '%s\n' "$_last"; return 0; fi
        done
    fi
    lfa_display_error "Several distributions are installed; pass -i NAME (one of: ${_arr[*]})."
    return 1
}

lfa_display_rootfs() { # $1 = instance
    if [ -d "$PREFIX/var/lib/proot-distro/containers/$1/rootfs" ]; then
        printf '%s\n' "$PREFIX/var/lib/proot-distro/containers/$1/rootfs"
    else
        printf '%s\n' "$PREFIX/var/lib/proot-distro/installed-rootfs/$1"
    fi
}

lfa_display_user() { # $1 = instance
    local _inst="$1" _root _u=""
    if declare -F lfa_appimage_user >/dev/null 2>&1; then
        _u="$(lfa_appimage_user "$_inst" 2>/dev/null || true)"
    fi
    if [ -z "$_u" ]; then
        _root="$(lfa_display_rootfs "$_inst")"
        _u="$(sed -n 's/^USER_NAME="\(.*\)"$/\1/p' "$_root/etc/termux-linux-manager.conf" 2>/dev/null | tail -n 1)"
    fi
    [ -n "$_u" ] || _u="user"
    printf '%s\n' "$_u"
}

lfa_display_guest_home() { # $1 = instance, $2 = user
    local _inst="$1" _user="$2" _root _home=""
    _root="$(lfa_display_rootfs "$_inst")"
    if [ -r "$_root/etc/passwd" ]; then
        _home="$(awk -F: -v u="$_user" '$1==u {print $6; exit}' "$_root/etc/passwd" 2>/dev/null || true)"
    fi
    if [ -z "$_home" ]; then
        if [ "$_user" = "root" ]; then _home="/root"; else _home="/home/$_user"; fi
    fi
    printf '%s\n' "$_home"
}

lfa_display_state_file() {
    printf '%s/%s.conf\n' "$LFA_DISPLAY_HOST_CONF" "$1"
}

lfa_display_state_get() { # $1=instance, $2=key
    local _f
    _f="$(lfa_display_state_file "$1")"
    [ -r "$_f" ] || return 1
    sed -n "s/^$2=//p" "$_f" 2>/dev/null | tail -n 1
}

lfa_display_state_set() { # $1=instance, $2=key, $3=value
    local _f
    _f="$(lfa_display_state_file "$1")"
    mkdir -p "$LFA_DISPLAY_HOST_CONF" 2>/dev/null || true
    if [ -f "$_f" ] && grep -q "^$2=" "$_f" 2>/dev/null; then
        sed -i "s|^$2=.*|$2=$3|" "$_f"
    else
        printf '%s=%s\n' "$2" "$3" >> "$_f"
    fi
}

lfa_display_pd_flags() { # $1=instance
    if declare -F pd_login_flags >/dev/null 2>&1; then
        pd_login_flags "$1" 2>/dev/null || true
    fi
}

lfa_display_login() { # $1=instance, rest = guest command
    local _inst="$1"; shift
    local _flags
    _flags="$(lfa_display_pd_flags "$_inst")"
    # shellcheck disable=SC2086  # pd_login_flags is a word list
    proot-distro login $_flags "$_inst" --user "$(lfa_display_user "$_inst")" --shared-tmp -- "$@"
}

lfa_display_call_guest() { # $1=instance, $2=action, $3=profile, $4=forced dpi, $5=json; output on stdout
    local _inst="$1" _action="$2" _profile="${3:-}" _forced="${4:-0}" _json="${5:-0}"
    local _user _home _guest _root _screen _LFA_DISPLAY_GUEST_FILE
    _root="$(lfa_display_rootfs "$_inst")"
    if [ ! -d "$_root" ]; then
        lfa_display_error "Rootfs missing for $_inst."
        return 1
    fi
    lfa_display_prepare_guest || return 1
    _user="$(lfa_display_user "$_inst")"
    _home="$(lfa_display_guest_home "$_inst" "$_user")"
    _screen="$(lfa_display_screen_for "$_inst")"
    _LFA_DISPLAY_GUEST_FILE="$(lfa_display_guest_path)"
    _guest="/tmp${_LFA_DISPLAY_GUEST_FILE#$PREFIX/tmp}"
    local _flags
    _flags="$(lfa_display_pd_flags "$_inst")"
    # shellcheck disable=SC2086  # pd_login_flags is a word list
    proot-distro login $_flags "$_inst" --user "$_user" --shared-tmp -- \
        env HOME="$_home" DISPLAY="$_screen" \
        LFA_DISPLAY_PROFILE="$_profile" LFA_DISPLAY_DPI="$_forced" \
        LFA_DISPLAY_JSON="$_json" \
        sh "$_guest" "$_action" "$_profile" "$_forced"
}

lfa_display_display_live() {  # optional $1 = instance
    local _inst="${1:-}" _screen _dnum _vnc
    _screen="$(lfa_display_screen_for "$_inst")"
    _dnum="${_screen#:}"
    _vnc="$(lfa_display_vnc_port_for "$_inst" "$_screen")"
    if [ -S "$PREFIX/tmp/.X11-unix/X$_dnum" ]; then
        return 0
    fi
    if (exec 3<>/dev/tcp/127.0.0.1/"$_vnc") 2>/dev/null; then
        return 0
    fi
    return 1
}

lfa_display_watch_pidfile() { printf '%s/watch-%s.pid\n' "$LFA_DISPLAY_TMP" "$1"; }
lfa_display_watch_log() { printf '%s/watch-%s.log\n' "$LFA_DISPLAY_TMP" "$1"; }

lfa_display_watch_pid() { # $1=instance
    local _pf _pid _cmd
    _pf="$(lfa_display_watch_pidfile "$1")"
    [ -r "$_pf" ] || return 1
    _pid="$(tr -dc '0-9' < "$_pf" 2>/dev/null | head -c 12)"
    [ -n "$_pid" ] || return 1
    kill -0 "$_pid" 2>/dev/null || return 1
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case "$_cmd" in
        *display-guest.sh*watch*) ;;
        *) return 1 ;;
    esac
    case "$_cmd" in
        *"$1"*) ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$_pid"
}

lfa_display_watch_stop() { # $1=instance
    local _pid _i
    if _pid="$(lfa_display_watch_pid "$1" 2>/dev/null)"; then
        kill -TERM -- "-$_pid" 2>/dev/null || kill -TERM "$_pid" 2>/dev/null || true
        _i=0
        while kill -0 "$_pid" 2>/dev/null && [ "$_i" -lt 40 ]; do
            sleep 0.1
            _i=$((_i + 1))
        done
        if kill -0 "$_pid" 2>/dev/null; then
            kill -KILL -- "-$_pid" 2>/dev/null || kill -KILL "$_pid" 2>/dev/null || true
        fi
        echo "Display watcher stopped (pid $_pid)."
    else
        echo "Display watcher is not running."
    fi
    rm -f "$(lfa_display_watch_pidfile "$1")" 2>/dev/null || true
}

lfa_display_watch_start() { # $1=instance
    local _inst="$1" _user _home _guest _runner _pidfile _pid _i _setsid _screen _LFA_DISPLAY_GUEST_FILE
    if _pid="$(lfa_display_watch_pid "$_inst" 2>/dev/null)"; then
        echo "Display watcher already running (pid $_pid)."
        return 0
    fi
    lfa_display_prepare_guest || return 1
    mkdir -p "$LFA_DISPLAY_TMP" 2>/dev/null || true
    _user="$(lfa_display_user "$_inst")"
    _home="$(lfa_display_guest_home "$_inst" "$_user")"
    _screen="$(lfa_display_screen_for "$_inst")"
    _LFA_DISPLAY_GUEST_FILE="$(lfa_display_guest_path)"
    _guest="/tmp${_LFA_DISPLAY_GUEST_FILE#$PREFIX/tmp}"
    _runner="$LFA_DISPLAY_TMP/watch-runner-$_inst.sh"
    _pidfile="$(lfa_display_watch_pidfile "$_inst")"
    rm -f "$_pidfile" 2>/dev/null || true
    cat > "$_runner" <<'WATCHRUNNER'
#!/bin/sh
# Generated by lfa display: record the session-leader PID, then run the
# watcher.  setsid may fork, so $! alone is not a reliable PID.
pidfile=$1
shift
echo "$$" > "$pidfile"
exec "$@"
WATCHRUNNER
    chmod 755 "$_runner" 2>/dev/null || true
    _setsid="$(command -v setsid 2>/dev/null || true)"
    # shellcheck disable=SC2046  # pd_login_flags is a word list
    if [ -n "$_setsid" ]; then
        "$_setsid" sh "$_runner" "$_pidfile" \
            proot-distro login $(lfa_display_pd_flags "$_inst") "$_inst" --user "$_user" --shared-tmp -- \
            env HOME="$_home" DISPLAY="$_screen" \
            sh "$_guest" watch "$_inst" >"$(lfa_display_watch_log "$_inst")" 2>&1 &
    else
        # shellcheck disable=SC2046  # pd_login_flags is a word list
        sh "$_runner" "$_pidfile" \
            proot-distro login $(lfa_display_pd_flags "$_inst") "$_inst" --user "$_user" --shared-tmp -- \
            env HOME="$_home" DISPLAY="$_screen" \
            sh "$_guest" watch "$_inst" >"$(lfa_display_watch_log "$_inst")" 2>&1 &
    fi
    _i=0
    while [ "$_i" -lt 30 ]; do
        if _pid="$(lfa_display_watch_pid "$_inst" 2>/dev/null)"; then
            echo "Display watcher started (pid $_pid, log $(lfa_display_watch_log "$_inst"))."
            return 0
        fi
        sleep 0.1
        _i=$((_i + 1))
    done
    lfa_display_error "Display watcher did not start. Read $(lfa_display_watch_log "$_inst")."
    rm -f "$_pidfile" 2>/dev/null || true
    return 1
}

lfa_display_parse_kv() { # $1=file, $2=key
    sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -n 1
}

lfa_display_apply_to() { # $1=instance, $2=profile, $3=forced dpi (empty/0 = auto), $4=watch flag (1/0)
    local _inst="$1" _profile="$2" _forced="${3:-0}" _watch="${4:-1}"
    local _out _rc _resolved _dpi _geom _eff _display
    case "$_profile" in
        phone|desktop|auto) ;;
        *) lfa_display_error "Profile must be phone, desktop, or auto."; return 2 ;;
    esac
    case "$_forced" in ''|*[!0-9]*) lfa_display_error "DPI must be a number 72-384."; return 2 ;; esac
    [ -n "$_forced" ] || _forced=0
    if [ "$_forced" -gt 0 ] && { [ "$_forced" -lt 72 ] || [ "$_forced" -gt 384 ]; }; then
        lfa_display_error "DPI must be between 72 and 384."
        return 2
    fi
    _out="$LFA_DISPLAY_TMP/apply-$_inst.out"
    mkdir -p "$LFA_DISPLAY_TMP" 2>/dev/null || true
    lfa_display_call_guest "$_inst" apply "$_profile" "$_forced" > "$_out" 2>&1
    _rc=$?
    cat "$_out"
    if [ "$_rc" != "0" ]; then
        lfa_display_error "Could not apply the display profile in $_inst."
        return 1
    fi
    _resolved="$(lfa_display_parse_kv "$_out" profile)"
    _dpi="$(lfa_display_parse_kv "$_out" dpi)"
    _geom="$(lfa_display_parse_kv "$_out" geometry)"
    [ -n "$_resolved" ] || _resolved="$_profile"
    lfa_display_state_set "$_inst" PROFILE "$_profile"
    lfa_display_state_set "$_inst" FORCED_DPI "$_forced"
    lfa_display_state_set "$_inst" RESOLVED "$_resolved"
    lfa_display_state_set "$_inst" DPI "$_dpi"
    lfa_display_state_set "$_inst" GEOMETRY "${_geom:-none}"
    lfa_display_state_set "$_inst" UPDATED "$(date +%s 2>/dev/null || echo 0)"
    if [ "$_profile" = "auto" ] && [ "$_watch" = "1" ]; then
        if lfa_display_display_live "$_inst"; then
            lfa_display_watch_start "$_inst" || true
        else
            _display="$(lfa_display_screen_for "$_inst")"
            echo "Display watcher not started: display $_display is not running."
            echo "  After the desktop starts: lfa display watch on -i $_inst"
        fi
    elif [ "$_profile" != "auto" ]; then
        lfa_display_watch_stop "$_inst" || true
    fi
    echo "Display profile for $_inst: $_profile (resolved $_resolved, DPI $_dpi, geometry ${_geom:-none})."
    return 0
}

lfa_display_status_out() { # $1=instance, $2=json flag
    local _inst="$1" _json="${2:-0}" _profile _forced _resolved _dpi _geom
    local _live _cur _sug _wpid _wstate _out _display
    _display="$(lfa_display_screen_for "$_inst")"
    _profile="$(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || true)"
    _forced="$(lfa_display_state_get "$_inst" FORCED_DPI 2>/dev/null || true)"
    _resolved="$(lfa_display_state_get "$_inst" RESOLVED 2>/dev/null || true)"
    _dpi="$(lfa_display_state_get "$_inst" DPI 2>/dev/null || true)"
    _geom="$(lfa_display_state_get "$_inst" GEOMETRY 2>/dev/null || true)"
    _out="$LFA_DISPLAY_TMP/status-$_inst.out"
    mkdir -p "$LFA_DISPLAY_TMP" 2>/dev/null || true
    if [ -d "$(lfa_display_rootfs "$_inst")" ]; then
        lfa_display_call_guest "$_inst" status "" 0 > "$_out" 2>/dev/null || true
    else
        : > "$_out"
    fi
    _live="$(lfa_display_parse_kv "$_out" geometry)"
    _cur="$(lfa_display_parse_kv "$_out" current_dpi)"
    _sug="$(lfa_display_parse_kv "$_out" suggested)"
    [ -n "$_profile" ] || _profile="unset"
    [ -n "$_resolved" ] || _resolved="$_profile"
    [ -n "$_dpi" ] || _dpi="0"
    if _wpid="$(lfa_display_watch_pid "$_inst" 2>/dev/null)"; then
        _wstate="running"
    else
        _wpid=""; _wstate="stopped"
    fi
    if [ "$_json" = "1" ]; then
        printf '{"instance":"%s","profile":"%s","resolved":"%s","dpi":%s,"forced_dpi":%s,"geometry":"%s","live_geometry":"%s","current_dpi":%s,"suggested":"%s","watcher":"%s","watcher_pid":%s,"display":"%s"}\n' \
            "$_inst" "$_profile" "$_resolved" "${_dpi:-0}" "${_forced:-0}" \
            "${_geom:-none}" "${_live:-none}" "${_cur:-0}" "${_sug:-}" \
            "$_wstate" "${_wpid:-0}" "$_display"
        return 0
    fi
    echo "Display profile for $_inst"
    echo "  configured: $(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || echo unset)"
    echo "  resolved:   $_resolved"
    echo "  dpi:        $_dpi"
    echo "  geometry:   ${_live:-none}${_geom:+ (last ${_geom})}"
    echo "  current dpi: ${_cur:-0}"
    if [ -n "$_sug" ]; then
        echo "  suggested:  $_sug"
    fi
    echo "  watcher:    $_wstate${_wpid:+ (pid $_wpid)}"
    echo "  display:    $_display"
}

lfa_display_startup_hook() { # $1 = instance, called from start-linux
    local _inst="${1:-}" _profile _forced _i=0 _display _dnum _vnc
    [ -n "$_inst" ] || return 0
    [ -r "$(lfa_display_state_file "$_inst")" ] || return 0
    _profile="$(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || true)"
    [ -n "$_profile" ] || return 0
    _forced="$(lfa_display_state_get "$_inst" FORCED_DPI 2>/dev/null || true)"
    [ -n "$_forced" ] || _forced=0
    # Give Termux:X11/VNC a moment to create the display socket.  Applying
    # while no display exists would fall back to the phone profile for auto.
    _display="$(lfa_display_screen_for "$_inst")"
    _dnum="${_display#:}"
    _vnc="$(lfa_display_vnc_port_for "$_inst" "$_display")"
    while [ ! -S "$PREFIX/tmp/.X11-unix/X$_dnum" ] && [ "$_i" -lt 30 ]; do
        (exec 3<>/dev/tcp/127.0.0.1/"$_vnc") 2>/dev/null && break
        sleep 0.5
        _i=$((_i + 1))
    done
    lfa_display_apply_to "$_inst" "$_profile" "$_forced" 1 >/dev/null 2>&1 || true
}

lfa_display_cmd() {
    local _sub="status" _inst="" _json=0 _profile="" _dpi="" _forced="" _action=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_display_usage; return 0 ;;
            --dpi)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _dpi="$2"; shift 2 ;;
            --profile)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _profile="$2"; shift 2 ;;
            help)
                if [ -z "$_action" ]; then _action="help"; shift; else
                    lfa_display_error "Unexpected argument: $1"; return 2
                fi ;;
            status|st|show|detect|profile|set|apply|watch|dpi)
                if [ -z "$_action" ]; then
                    _action="$1"; shift
                elif [ "$_action" = "watch" ] && [ "$1" = "status" ]; then
                    _profile="status"; shift
                else
                    lfa_display_error "Unexpected argument: $1"; return 2
                fi ;;
            toggle)
                if [ -z "$_action" ]; then
                    _action="toggle"; shift
                elif [ "$_action" = "profile" ] || [ "$_action" = "set" ]; then
                    _profile="toggle"; shift
                else
                    lfa_display_error "Unexpected argument: $1"; return 2
                fi ;;
            on|off|phone|desktop|auto)
                if [ "$_action" = "profile" ] || [ "$_action" = "set" ]; then
                    _profile="$1"; shift
                elif [ "$_action" = "watch" ]; then
                    _profile="$1"; shift
                else
                    lfa_display_error "Unexpected argument: $1"; return 2
                fi ;;
            [0-9]*)
                if [ "$_action" = "dpi" ]; then
                    _dpi="$1"; shift
                elif [ "$_action" = "profile" ] && [ -n "$_profile" ]; then
                    lfa_display_error "Unexpected number: $1"; return 2
                else
                    _profile="$1"; shift
                fi ;;
            *) lfa_display_error "Unknown display option: $1"; lfa_display_usage >&2; return 2 ;;
        esac
    done
    [ -n "$_action" ] || _action="status"
    [ "$_action" = "st" ] && _action="status"
    [ "$_action" = "show" ] && _action="status"
    [ "$_action" = "set" ] && _action="profile"
    [ "$_action" = "help" ] && { lfa_display_usage; return 0; }

    if [ "$_action" = "watch" ]; then
        _action="watch"; # handled below with _profile as on/off/status
    fi
    if ! _inst="$(lfa_display_pick_instance "$_inst")"; then return 1; fi

    case "$_action" in
        status)
            lfa_display_status_out "$_inst" "$_json" ;;
        detect)
            lfa_display_prepare_guest || return 1
            lfa_display_call_guest "$_inst" detect "" 0 "$_json" ;;
        profile)
            if [ -z "$_profile" ]; then
                lfa_display_error "Usage: lfa display profile phone|desktop|auto|toggle [-i NAME]"
                return 2
            fi
            if [ "$_profile" = "toggle" ]; then
                _cur="$(lfa_display_state_get "$_inst" RESOLVED 2>/dev/null || true)"
                if [ "$_cur" = "phone" ]; then _profile="desktop"; else _profile="phone"; fi
            fi
            lfa_display_apply_to "$_inst" "$_profile" "$_dpi" 1 ;;
        toggle)
            _cur="$(lfa_display_state_get "$_inst" RESOLVED 2>/dev/null || true)"
            if [ "$_cur" = "phone" ]; then _profile="desktop"; else _profile="phone"; fi
            lfa_display_apply_to "$_inst" "$_profile" "$_dpi" 1 ;;
        apply)
            _profile="$(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || true)"
            [ -n "$_profile" ] || _profile="auto"
            _forced="$(lfa_display_state_get "$_inst" FORCED_DPI 2>/dev/null || true)"
            [ -n "$_forced" ] || _forced=0
            lfa_display_apply_to "$_inst" "$_profile" "$_forced" 1 ;;
        dpi)
            case "$_dpi" in ''|*[!0-9]*) lfa_display_error "Usage: lfa display dpi N [-i NAME]"; return 2 ;; esac
            if [ "$_dpi" -lt 72 ] || [ "$_dpi" -gt 384 ]; then
                lfa_display_error "DPI must be between 72 and 384."
                return 2
            fi
            _profile="$(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || true)"
            [ -n "$_profile" ] || _profile="auto"
            lfa_display_apply_to "$_inst" "$_profile" "$_dpi" 1 ;;
        watch)
            case "$_profile" in
                on)
                    lfa_display_prepare_guest || return 1
                    _profile="$(lfa_display_state_get "$_inst" PROFILE 2>/dev/null || true)"
                    if [ -z "$_profile" ]; then
                        _forced="$(lfa_display_state_get "$_inst" FORCED_DPI 2>/dev/null || true)"
                        lfa_display_apply_to "$_inst" auto "${_forced:-0}" 1
                    elif [ "$_profile" = "auto" ]; then
                        lfa_display_watch_start "$_inst"
                    else
                        lfa_display_error "Watcher needs profile auto; current profile is $_profile."
                        return 1
                    fi ;;
                off|stop)
                    lfa_display_watch_stop "$_inst" ;;
                status|''|st)
                    if _wpid="$(lfa_display_watch_pid "$_inst" 2>/dev/null)"; then
                        echo "Display watcher: running (pid $_wpid)"
                    else
                        echo "Display watcher: stopped"
                    fi ;;
                *) lfa_display_error "Usage: lfa display watch on|off|status [-i NAME]"; return 2 ;;
            esac ;;
        *) lfa_display_error "Unknown display command: $_action"; return 2 ;;
    esac
}
