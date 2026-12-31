#!/bin/bash
# Desktop start, stop, and terminal shell runtime.
#
# Sourced by install_linux.sh. `lfa` always runs install_linux.sh; the
# `lfa start`, `lfa stop`, and `lfa shell` commands call these functions
# directly instead of generated launcher scripts.

# Shared proot-distro layout helpers.
#   v3 and earlier: installed-rootfs/<name>
#   v4 and later:   containers/<name>/rootfs
PD_BASE="$PREFIX/var/lib/proot-distro"
lfa_instances() {
    _d=""
    {
        if [ -d "$PD_BASE/containers" ]; then
            for _d in "$PD_BASE/containers"/*; do
                [ -d "$_d" ] && basename "$_d"
            done
        fi
        for _d in "$PD_BASE/installed-rootfs"/*; do
            [ -d "$_d" ] || continue
            { [ -d "$_d/var" ] || [ -d "$_d/usr" ] || [ -d "$_d/bin" ]; } || continue
            basename "$_d"
        done
    } | awk '!seen[$0]++'
    unset _d
}
lfa_rootfs() {
    if [ -d "$PD_BASE/containers/$1/rootfs" ]; then
        echo "$PD_BASE/containers/$1/rootfs"
    else
        echo "$PD_BASE/installed-rootfs/$1"
    fi
}
lfa_conf() {
    local r
    r="$(lfa_rootfs "$1")/etc/termux-linux-manager.conf"
    if [ -f "$r" ]; then
        echo "$r"
    else
        echo "$PD_BASE/installed-rootfs/$1/etc/termux-linux-manager.conf"
    fi
}
# Each instance owns a display :N from its slot (display :1 for the first
# instance). A dead X server leaves /tmp/.X11-unix/XN and /tmp/.XN-lock
# behind, and the next start then fails with "display :N is taken" (VNC) or
# talks to a dead socket (X11). Only a real X server counts: this script line
# itself mentions Xvnc, so a `pgrep -f` match is not proof that anything is
# running.
lfa_display_server_pid() {  # $1 = display number (default 1)
    local _dnum="${1:-1}"
    local _disp=":${_dnum}" pid lock="$PREFIX/tmp/.X${_dnum}-lock" c a0 _cmd
    # Is this argv[0] one of the X servers this script cares about?
    # Compare the basename:
    # inside proot the binary is exec'd with an absolute path, and the launcher
    # itself is a bash line that merely *mentions* Xvnc, so neither a bare
    # `pgrep -f Xvnc` nor an anchored `^Xvnc` is correct.
    lfa_is_x_server() {
        a0="${1%% *}"
        a0="${a0##*/}"
        case "$a0" in
            Xvnc|Xtigervnc|Xorg|X|termux-x11) return 0 ;;
        esac
        return 1
    }
    if [ -f "$lock" ]; then
        pid=$(tr -dc '0-9' < "$lock" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            c=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
            if lfa_is_x_server "$c"; then
                case " $c " in *" $_disp "*) echo "$pid"; return 0 ;; esac
            fi
        fi
    fi
    # No usable lock (or it points at something else): scan /proc directly.
    # pgrep -f is avoided on purpose - its pattern language differs between
    # procps and busybox builds, and the match must be on argv[0].
    # LFA_X1_PROC_ROOT exists so the test suite can hide a real desktop
    # session while it exercises these functions; production uses /proc.
    for c in "${LFA_X1_PROC_ROOT:-/proc}"/[0-9]*/cmdline; do
        [ -r "$c" ] || continue
        pid="${c%/*}"; pid="${pid##*/}"
        [ "$pid" = "$$" ] && continue
        _cmd=$(tr '\0' ' ' < "$c" 2>/dev/null) || continue
        [ -n "$_cmd" ] || continue
        lfa_is_x_server "$_cmd" || continue
        case " $_cmd " in *" $_disp "*) echo "$pid"; return 0 ;; esac
    done
    return 1
}
lfa_x1_server_pid() {
    lfa_display_server_pid "${1:-1}"
}
lfa_clear_stale_display() {  # $1 = display number (default 1)
    local _dnum="${1:-1}"
    lfa_display_server_pid "$_dnum" >/dev/null 2>&1 && return 0
    rm -f "$PREFIX/tmp/.X11-unix/X$_dnum" "$PREFIX/tmp/.X${_dnum}-lock" 2>/dev/null || true
}
lfa_clear_stale_x1() {
    lfa_clear_stale_display "${1:-1}"
}
# A display is a singleton per instance. Starting one backend while the other
# still owns :N makes the guest attach its desktop to the wrong X server: Xvnc
# then serves a display whose window manager dies with a GLX BadValue, or
# Termux:X11 shows only the root cursor. Free the display from the other
# backend first. Only the process holding :N is touched.
lfa_stop_termux_x11_display() {  # $1 = display number (default 1)
    local _dnum="${1:-1}"
    local _disp=":${_dnum}" _p
    for _p in $(pgrep -f "^termux-x11 .* ${_disp}( |\$)" 2>/dev/null); do
        kill "$_p" 2>/dev/null || true
    done
    sleep 1
    for _p in $(pgrep -f "^termux-x11 .* ${_disp}( |\$)" 2>/dev/null); do
        kill -9 "$_p" 2>/dev/null || true
    done
}
lfa_stop_termux_x11() {
    lfa_stop_termux_x11_display "${1:-1}"
}
lfa_stop_vnc_display() {  # $1 = display number (default 1)
    local _dnum="${1:-1}"
    local _disp=":${_dnum}" _inst _u _sd
    for _inst in $(lfa_instances); do
        _u="$(sed -n 's/^USER_NAME="\(.*\)"$/\1/p' "$(lfa_conf "$_inst")" 2>/dev/null | head -n 1)"
        [ -n "$_u" ] || _u=user
        _sd=":1"
        if declare -F lfa_slots_load >/dev/null 2>&1; then
            _sd="$( ( lfa_slots_load "$_inst" >/dev/null 2>&1 && printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) || printf ':1\n' )"
        fi
        [ "$_sd" = "$_disp" ] || continue
        # A wedged guest must not block the next backend from starting.
        local _sflags=""
        if declare -F lfa_shield_flags >/dev/null 2>&1; then
            _sflags="$(lfa_shield_flags "$_inst" 2>/dev/null || true)"
        fi
        # shellcheck disable=SC2086  # NO_SYSVIPC/_sflags are word lists
        if command -v timeout >/dev/null 2>&1; then
            timeout 15 proot-distro login ${NO_SYSVIPC:-} $_sflags "$_inst" --user "$_u" --shared-tmp -- \
                bash -c "vncserver -kill $_disp" >/dev/null 2>&1 || true
        else
            # shellcheck disable=SC2086
            proot-distro login ${NO_SYSVIPC:-} $_sflags "$_inst" --user "$_u" --shared-tmp -- \
                bash -c "vncserver -kill $_disp" >/dev/null 2>&1 || true
        fi
        rm -f "$PREFIX/tmp/lfa-vnc-$_inst.pid" 2>/dev/null || true
    done
    pkill -f "^/usr/bin/Xvnc ${_disp}( |\$)" 2>/dev/null || true
    pkill -f "^/usr/bin/Xtigervnc ${_disp}( |\$)" 2>/dev/null || true
    pkill -f "^/usr/bin/vncserver ${_disp}( |\$)" 2>/dev/null || true
    pkill -f "^/usr/bin/perl /usr/bin/vncserver ${_disp}( |\$)" 2>/dev/null || true
    sleep 1
}
lfa_free_display_for() {  # $1 = backend about to start (x11|vnc), $2 = display number
    local _backend="${1:-}" _dnum="${2:-1}"
    local _disp=":${_dnum}" _owner _cmd
    _owner="$(lfa_display_server_pid "$_dnum" 2>/dev/null || true)"
    if [ -n "$_owner" ]; then
        _cmd="$(tr '\0' ' ' < "/proc/$_owner/cmdline" 2>/dev/null)"
        case "$_backend" in
            x11)
                case "$_cmd" in
                    *Xvnc*|*Xtigervnc*)
                        echo "Stopping VNC on display $_disp so Termux:X11 can use it..."
                        lfa_stop_vnc_display "$_dnum" ;;
                esac ;;
            vnc)
                case "$_cmd" in
                    *termux-x11*)
                        echo "Stopping Termux:X11 on display $_disp so VNC can use it..."
                        lfa_stop_termux_x11_display "$_dnum" ;;
                esac ;;
        esac
    fi
    lfa_clear_stale_display "$_dnum"
}
# VirGL can be present but unusable. Some Android GPU drivers expose
# virgl_test_server_android while GLX context creation still fails; the
# window manager then dies with "Could not create GLX context" and the
# desktop has no decorations. Watch the session log, and retry once with
# software rendering, recording the choice in the instance config so later
# starts skip the broken path.
lfa_virgl_watch() {  # $1=instance $2=backend $3...=logs
    local _inst="$1" _backend="$2" _conf _f _i _found=0 _lock _old _dnum=1 _vport=5901 _disp
    shift 2
    [ "${NEED_VIRGL:-1}" = "1" ] || return 0
    if declare -F lfa_slots_load_default >/dev/null 2>&1; then
        lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
        _dnum="${LFA_SLOT_DISPLAY_NUM:-1}"
        _vport="${LFA_SLOT_VNC_PORT:-5901}"
    fi
    _disp=":${_dnum}"
    # A start can be repeated quickly (menu, scripts, tests). Only one
    # watcher per instance/backend may act, or two fallbacks can stop each
    # other's fresh session.
    _lock="$PREFIX/tmp/lfa-virgl-$_inst-$_backend.lock"
    if ! mkdir "$_lock" 2>/dev/null; then
        _old="$(cat "$_lock/pid" 2>/dev/null || true)"
        if [ -n "$_old" ] && kill -0 "$_old" 2>/dev/null; then return 0; fi
        rm -rf "$_lock" 2>/dev/null || true
        mkdir "$_lock" 2>/dev/null || return 0
    fi
    echo "$$" > "$_lock/pid" 2>/dev/null || true
    trap 'rm -rf "$_lock" 2>/dev/null || true' EXIT
    for _i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        sleep 1
        _found=0
        for _f in "$@"; do
            [ -f "$_f" ] || continue
            if grep -qiE 'failed to create drisw screen|Could not create GLX context' "$_f" 2>/dev/null; then
                _found=1
                break
            fi
        done
        [ "$_found" = "1" ] || continue
        # Do not undo a deliberate stop: only retry while the desktop is
        # still supposed to be up.
        if [ "$_backend" = "vnc" ]; then
            (exec 3<>/dev/tcp/127.0.0.1/"$_vport") 2>/dev/null || return 0
        else
            pgrep -f "^termux-x11 .* ${_disp}( |\$)" >/dev/null 2>&1 || return 0
        fi
        echo "[!] VirGL cannot create a GLX context; retrying $_inst with software rendering (llvmpipe)." >&2
        _conf="$(lfa_conf "$_inst")"
        sed -i 's/^NEED_VIRGL=.*/NEED_VIRGL="0"/' "$_conf" 2>/dev/null || true
        if grep -q '^NEED_VIRGL="0"' "$_conf" 2>/dev/null; then
            "$PREFIX/bin/lfa" stop -i "$_inst" >/dev/null 2>&1 || true
            nohup "$PREFIX/bin/lfa" start -i "$_inst" --backend "$_backend" --desktop >/dev/null 2>&1 &
            echo "[i] Restarted with llvmpipe. Re-enable VirGL from the installer if a driver update fixes it." >&2
        else
            echo "[!] Could not write NEED_VIRGL=0 to $_conf; not restarting." >&2
        fi
        return 0
    done
}
# A pidfile can outlive its process: after a reboot the recorded PID may
# belong to something completely unrelated. Verify the command line before
# signalling anything.
lfa_pid_matches() {   # $1 = pid, rest = patterns that must appear in cmdline
    local _pid="$1" _cmd _pat _kids _kid _kc
    shift
    [ -n "$_pid" ] || return 1
    kill -0 "$_pid" 2>/dev/null || return 1
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)"
    if [ -n "$_cmd" ]; then
        for _pat in "$@"; do
            case "$_cmd" in *"$_pat"*) return 0 ;; esac
        done
    fi
    # A background session launcher is a subshell of lfa start; the
    # managed proot/Xvnc process is its child. Match one level down so a
    # pidfile recorded from $! still identifies the session.
    _kids="$(pgrep -P "$_pid" 2>/dev/null || true)"
    for _kid in $_kids; do
        _kc="$(tr '\0' ' ' < "/proc/$_kid/cmdline" 2>/dev/null)" || continue
        [ -n "$_kc" ] || continue
        for _pat in "$@"; do
            case "$_kc" in *"$_pat"*) return 0 ;; esac
        done
    done
    return 1
}
# Is a real desktop session for this instance running? A terminal login also
# contains the instance path, so only a session command counts.
lfa_instance_session_running() {  # $1 = instance
    local _c _cmd
    for _c in /proc/[0-9]*/cmdline; do
        [ -r "$_c" ] || continue
        _cmd="$(tr '\0' ' ' < "$_c" 2>/dev/null)" || continue
        case "$_cmd" in
            *"/containers/$1/"*|*"/installed-rootfs/$1/"*)
                case "$_cmd" in
                    *startxfce4*|*startlxde*|*mate-session*|*gnome-shell*|*start-gnome-session*|*start-lfa-wayland*|*Hyprland*) return 0 ;;
                esac ;;
        esac
    done
    return 1
}

# Storage policy for a guest session. Both categories default to on, which
# keeps proot-distro's normal /storage and /sdcard binds. When either one is
# disabled the session becomes --isolated and LFA adds only the binds the
# user kept, so the disabled category cannot leak through /storage.
lfa_storage_args() {  # $1 = instance; prints proot-distro login arguments
    local _inst="${1:-}" _conf="" _root="" _android=1 _external=1
    local _shared="" _vol _id _spec _guest _ifs
    if declare -F pd_conf >/dev/null 2>&1; then
        _conf="$(pd_conf "$_inst" 2>/dev/null || true)"
        _root="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    else
        _conf="$(lfa_conf "$_inst" 2>/dev/null || true)"
        _root="$(lfa_rootfs "$_inst" 2>/dev/null || true)"
    fi
    if [ -f "$_conf" ]; then
        # shellcheck disable=SC1090
        _android="$( . "$_conf" 2>/dev/null; printf '%s' "${STORAGE_ANDROID:-1}" )"
        # shellcheck disable=SC1090
        _external="$( . "$_conf" 2>/dev/null; printf '%s' "${STORAGE_EXTERNAL:-1}" )"
    fi
    case "$_android" in 0|no|off|false|disabled) _android=0 ;; *) _android=1 ;; esac
    case "$_external" in 0|no|off|false|disabled) _external=0 ;; *) _external=1 ;; esac

    _lfa_storage_emit() {  # $1 = host:guest
        _guest="${1##*:}"
        [ -n "$_root" ] && mkdir -p "$_root$_guest" 2>/dev/null || true
        printf '%s\n' "--bind" "$1"
    }

    if [ "$_android" = "1" ] && [ "$_external" = "1" ]; then
        if [ -n "${LFA_STORAGE_BIND:-}" ]; then
            _ifs="$IFS"; IFS=';'
            for _spec in $LFA_STORAGE_BIND; do
                [ -n "$_spec" ] && _lfa_storage_emit "$_spec"
            done
            IFS="$_ifs"
        fi
        return 0
    fi

    printf '%s\n' "--isolated"
    if [ "$_android" = "1" ]; then
        for _shared in /storage/self/primary /storage/emulated/0 /sdcard; do
            [ -d "$_shared" ] && break
            _shared=""
        done
        if [ -n "$_shared" ]; then
            _lfa_storage_emit "$_shared:/sdcard"
            _lfa_storage_emit "$_shared:/storage/emulated/0"
        fi
    fi
    if [ "$_external" = "1" ]; then
        if [ -n "${LFA_STORAGE_BIND:-}" ]; then
            _ifs="$IFS"; IFS=';'
            for _spec in $LFA_STORAGE_BIND; do
                [ -n "$_spec" ] && _lfa_storage_emit "$_spec"
            done
            IFS="$_ifs"
        else
            for _vol in /storage/*; do
                _id="${_vol##*/}"
                case "$_id" in emulated|self|sdcard0) continue ;; esac
                [ -d "$_vol" ] || continue
                _lfa_storage_emit "$_vol:/media/$_id"
            done
        fi
    fi
}

lfa_start_usage() {
    cat <<'USAGE'
Usage: lfa start [options]

  Start the desktop, a terminal, or another start-menu task. Without
  --desktop, an interactive run shows the start menu.

  -i, --instance NAME   start a specific distro
  -b, --backend NAME    x11 or vnc
  -x, --x11             shortcut for --backend x11
  -v, --vnc             shortcut for --backend vnc
      --desktop         start the desktop without the start menu
  -r, --restart         stop a running desktop, then start a fresh one
      --scratch         fast scratch session: temporary home copy only
      --scratch=system  safe scratch session: full rootfs clone
      --fast            with --scratch=system: experimental hardlink/copy-up
      --keep            keep the scratch tree after exit for inspection
      --no-notice       hide the lfa start notice for this run
  -h, --help            show this help
USAGE
}

lfa_stop_usage() {
    echo "Usage: lfa stop [-i NAME|--all]"
}

lfa_shell_usage() {
    echo "Usage: lfa shell [-i NAME] [-r|--root|-u|--user]"
}

lfa_session_start() {
    set +e
    set +o pipefail
    # Scratch session helper (temporary home/rootfs).
    if [ -f "$PREFIX/bin/lfa-scratch.sh" ]; then
        . "$PREFIX/bin/lfa-scratch.sh"
    fi

    # Per-instance runtime slots (display, VNC, Pulse, XDG, SSH).
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        . "$PREFIX/bin/lfa-slots.sh"
    fi

    # Low-latency audio preference, re-applied after the slot PulseAudio starts.
    if [ -f "$PREFIX/bin/lfa-audio.sh" ]; then
        . "$PREFIX/bin/lfa-audio.sh"
    fi

    # The USB auto wrapper re-execs this launcher once; defer one-time helpers
    # until that second pass so the adb connect wait is not paid twice.
    _LFA_START_READY=1
    if [ "${LFA_USB_AUTO_DONE:-}" != "1" ] && [ -x "$PREFIX/bin/lfa-usb-auto" ]; then
        _LFA_START_READY=0
    fi

    # Start the MediaCodec daemon before the desktop when the bridge is installed.
    if [ "$_LFA_START_READY" = "1" ] && [ -f "$PREFIX/bin/lfa-codec.sh" ]; then
        . "$PREFIX/bin/lfa-codec.sh"
        lfa_codec_autostart 2>/dev/null || true
    fi

    # Keep the adb server and wireless connection alive with the desktop when
    # the user enabled it. Silent: a missing adb must not block the desktop.
    if [ "$_LFA_START_READY" = "1" ] && [ -f "$PREFIX/bin/lfa-adb.sh" ]; then
        . "$PREFIX/bin/lfa-adb.sh"
        lfa_adb_autostart 2>/dev/null || true
    fi


    # Non-interactive entry used by Termux:Boot and the new CLI.
    DESKTOP_ONLY=0
    NO_NOTICE=0
    RESTART_SESSION=0
    SCRATCH_MODE=""
    SCRATCH_FAST=0
    SCRATCH_KEEP=0
    EXPLICIT_INSTANCE=0
    PRESELECT_INSTANCE=""
    PRESELECT_SERVER=""
    LFA_ORIG_ARGS=("$@")
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; exit 2; }
                PRESELECT_INSTANCE="$2"; EXPLICIT_INSTANCE=1; shift 2 ;;
            -b|--backend|--server)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; exit 2; }
                PRESELECT_SERVER="$2"; shift 2 ;;
            -x|--x11) PRESELECT_SERVER="x11"; shift ;;
            -v|--vnc) PRESELECT_SERVER="vnc"; shift ;;
            --desktop) DESKTOP_ONLY=1; shift ;;
            -r|--restart) RESTART_SESSION=1; shift ;;
            --scratch) SCRATCH_MODE="home"; shift ;;
            --scratch=*) SCRATCH_MODE="${1#*=}"; shift ;;
            --fast) SCRATCH_FAST=1; shift ;;
            --keep) SCRATCH_KEEP=1; shift ;;
            --no-notice) NO_NOTICE=1; shift ;;
            -h|--help) lfa_start_usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; lfa_start_usage >&2; exit 2 ;;
        esac
    done
    if [ -n "$PRESELECT_SERVER" ]; then
        case "$PRESELECT_SERVER" in
            x11|vnc) ;;
            *) echo "Backend must be x11 or vnc." >&2; exit 2 ;;
        esac
    fi
    case "$SCRATCH_MODE" in
        ''|home|system) ;;
        fast) echo "Use --scratch=system --fast for fast scratch mode." >&2; exit 2 ;;
        *) echo "Unknown scratch mode: $SCRATCH_MODE (use --scratch or --scratch=system)." >&2; exit 2 ;;
    esac
    if [ "$SCRATCH_FAST" = "1" ] && [ "$SCRATCH_MODE" != "system" ]; then
        echo "--fast requires --scratch=system." >&2
        exit 2
    fi
    if [ "$SCRATCH_KEEP" = "1" ] && [ -z "$SCRATCH_MODE" ]; then
        echo "--keep requires --scratch or --scratch=system." >&2
        exit 2
    fi

    # Startup notice, shown on interactive runs. It goes to stderr so scripts
    # that parse lfa start output are unaffected.
    NOTICE_FILE="$HOME/.config/linux-for-android/preferences.conf"
    START_NOTICE=1
    if [ -r "$NOTICE_FILE" ]; then
        # shellcheck source=/dev/null
        . "$NOTICE_FILE" 2>/dev/null || true
    fi
    if [ "$DESKTOP_ONLY" != "1" ] && [ "$NO_NOTICE" != "1" ] && \
       [ "${LFA_NO_NOTICE:-0}" != "1" ] && [ "${START_NOTICE:-1}" != "0" ] && \
       [ -t 0 ] && [ -t 1 ]; then
        printf '%s\n' "" >&2
        printf '  [i] lfa is the command for every Linux-for-Android action.\n' >&2
        printf '\n' >&2
        printf '      For daily use:\n' >&2
        printf '        lfa start          open the start menu\n' >&2
        printf '        lfa start --desktop  start the desktop directly\n' >&2
        printf '        lfa shell          open a terminal\n' >&2
        printf '        lfa stop           stop the desktop\n' >&2
        printf '        lfa menu           open the full manager menu\n' >&2
        printf '        lfa help           list all commands\n' >&2
        printf '\n' >&2
        printf '      Disable this notice: lfa notice off\n' >&2
        printf '\n' >&2
    fi

    # Prefer the last instance for the one-command desktop shortcut.
    LAST_INSTANCE_FILE="$HOME/.config/linux-for-android/last-instance"
    if [ -z "$PRESELECT_INSTANCE" ] && [ -r "$LAST_INSTANCE_FILE" ]; then
        PRESELECT_INSTANCE="$(cat "$LAST_INSTANCE_FILE" 2>/dev/null || true)"
    fi

    mapfile -t DISTROS < <(lfa_instances)
    if [ -n "$PRESELECT_INSTANCE" ]; then
        _ok=0
        for _d in "${DISTROS[@]}"; do [ "$_d" = "$PRESELECT_INSTANCE" ] && _ok=1; done
        if [ "$_ok" != "1" ]; then
            if [ "$EXPLICIT_INSTANCE" = "1" ]; then
                echo "No installed distribution named '$PRESELECT_INSTANCE'." >&2
                exit 1
            fi
            PRESELECT_INSTANCE=""
        fi
    fi
    if [ ${#DISTROS[@]} -eq 0 ]; then
        echo "No distributions installed. Please run install_linux.sh first."
        exit 1
    elif [ -n "$PRESELECT_INSTANCE" ]; then
        DISTRO="$PRESELECT_INSTANCE"
    elif [ ${#DISTROS[@]} -eq 1 ]; then
        DISTRO=${DISTROS[0]}
    else
        echo "Multiple distributions found. Please choose one to start:"
        for i in "${!DISTROS[@]}"; do
            echo "$((i+1))) ${DISTROS[$i]}"
        done
        read -p "Select a distro [1-${#DISTROS[@]}]: " choice
        if [[ ! "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#DISTROS[@]}" ]; then
            echo "Invalid selection."
            exit 1
        fi
        idx=$((choice-1))
        DISTRO=${DISTROS[$idx]}
    fi

    mkdir -p "$(dirname "$LAST_INSTANCE_FILE")" 2>/dev/null || true
    printf '%s\n' "$DISTRO" > "$LAST_INSTANCE_FILE" 2>/dev/null || true

    CONF_FILE="$(lfa_conf "$DISTRO")"
    INSTANCE_NAME="$DISTRO"
    if [ -f "$CONF_FILE" ]; then
        # shellcheck source=/dev/null
        source "$CONF_FILE"
    else
        DE="none"
        SERVER="none"
    fi
    # The conf stores the BASE distro name in $DISTRO; restore the instance
    # (directory) name or every login targets a non-installed alias.
    DISTRO="$INSTANCE_NAME"
    X11_USER="${USER_NAME:-${LINUX_USER:-user}}"

    # Per-instance runtime slot. The first instance keeps :1, 5901, 4713 and
    # 2201; other instances get their own display, ports and runtime dirs.
    if declare -F lfa_slots_load_default >/dev/null 2>&1; then
        lfa_slots_load_default "$DISTRO" 2>/dev/null || true
    else
        LFA_SLOT_DISPLAY=":1"
        LFA_SLOT_DISPLAY_NUM=1
        LFA_SLOT_VNC_PORT=5901
        LFA_SLOT_PULSE_PORT=4713
        LFA_SLOT_SSH_PORT=2201
        LFA_SLOT_PULSE_SERVER="127.0.0.1"
        LFA_SLOT_XDG_RUNTIME_DIR="/tmp/xdg-$X11_USER-$DISTRO"
        LFA_SLOT_PULSE_RUNTIME_PATH="$PREFIX/tmp/lfa-pulse-$DISTRO"
    fi
    _slot_display="$LFA_SLOT_DISPLAY"
    _slot_dnum="$LFA_SLOT_DISPLAY_NUM"
    _slot_vncport="$LFA_SLOT_VNC_PORT"
    _slot_pulse_server="$LFA_SLOT_PULSE_SERVER"
    _slot_xdg="$LFA_SLOT_XDG_RUNTIME_DIR"

    # Old proot (frozen Android 5 repos) has no --sysvipc, but proot-distro
    # login passes it by default -> opt out when the combination requires it.
    NO_SYSVIPC=""
    if ! proot --help 2>&1 | grep -q "sysvipc"; then
        if [ -f "$PREFIX/bin/proot-distro" ] && grep -q "no-sysvipc" "$PREFIX/bin/proot-distro" 2>/dev/null; then
            NO_SYSVIPC="--no-sysvipc"
        fi
    fi

    # USB auto mode: `lfa usb enable` is enough. When it is on, lfa-usb-auto
    # prepares the device view and re-runs this launcher with the bindings
    # exported; without a device it just runs the launcher.
    if [ "${LFA_USB_AUTO_DONE:-}" != "1" ] && [ -x "$PREFIX/bin/lfa-usb-auto" ]; then
        exec "$PREFIX/bin/lfa-usb-auto" -- "$PREFIX/bin/lfa" start "${LFA_ORIG_ARGS[@]}"
    fi
    USB_BIND=()
    SCRATCH_BIND=()
    [ -n "${LFA_USB_BIND:-}" ] && USB_BIND+=(--bind "$LFA_USB_BIND")
    if [ -n "${LFA_USB_DEVBIND:-}" ]; then
        _ub_ifs="$IFS"; IFS=';'
        for _ub in $LFA_USB_DEVBIND; do [ -n "$_ub" ] && USB_BIND+=(--bind "$_ub"); done
        IFS="$_ub_ifs"; unset _ub_ifs _ub
    fi
    if [ -z "$SCRATCH_MODE" ] && declare -F lfa_storage_args >/dev/null 2>&1; then
        _storage_args=()
        mapfile -t _storage_args < <(lfa_storage_args "$DISTRO")
        [ "${#_storage_args[@]}" -gt 0 ] && USB_BIND+=("${_storage_args[@]}")
        unset _storage_args
    fi
    # Cross-distro files, when the user ran `lfa share on`. Nothing is mounted
    # until then; the module is silent when sharing is off.
    if [ -f "$PREFIX/bin/lfa-share.sh" ]; then
        . "$PREFIX/bin/lfa-share.sh"
        _share_args=()
        mapfile -t _share_args < <(lfa_share_args "$DISTRO")
        [ "${#_share_args[@]}" -gt 0 ] && USB_BIND+=("${_share_args[@]}")
        unset _share_args
    fi
    USB_WRAP=""
    if [ -n "${LFA_USB_PRELOAD:-}" ] && [ -n "${LFA_USB_MAP:-}" ]; then
        USB_WRAP="export LD_PRELOAD=$LFA_USB_PRELOAD; export LFA_USB_MAP=$LFA_USB_MAP; "
    fi

    # /proc bridge: static binds plus an env wrapper after the `--` separator.
    # proot-distro v5 drops LD_PRELOAD from -e, so the wrapper is set on the
    # guest command itself.
    BRIDGE_BIND=()
    BRIDGE_ENV=()
    if [ -f "$PREFIX/bin/lfa-bridge.sh" ]; then
        . "$PREFIX/bin/lfa-bridge.sh"
        while IFS= read -r _bf; do [ -n "$_bf" ] && BRIDGE_BIND+=("$_bf"); done \
            < <(lfa_bridge_flags "$INSTANCE_NAME" "$(lfa_rootfs "$INSTANCE_NAME")")
        _brf="$(lfa_rootfs "$INSTANCE_NAME")"
        if [ -f "$_brf$LFA_BRIDGE_PRELOAD_GUEST" ]; then
            BRIDGE_ENV=(env "LD_PRELOAD=$LFA_BRIDGE_PRELOAD_GUEST" \
                "LFA_BRIDGE_ENABLE=1" \
                "LFA_BRIDGE_DIR=/tmp/lfa-bridge/$INSTANCE_NAME" \
                "LFA_BRIDGE_ROOTFS=$_brf" \
                "LFA_BRIDGE_INSTANCE=$INSTANCE_NAME")
        fi
        unset _brf
    fi

    SHIELD_BIND=()
    if [ -f "$PREFIX/bin/lfa-shield.sh" ]; then
        . "$PREFIX/bin/lfa-shield.sh"
        while IFS= read -r _sf; do [ -n "$_sf" ] && SHIELD_BIND+=("$_sf"); done \
            < <(lfa_shield_flags "$INSTANCE_NAME" "$(lfa_rootfs "$INSTANCE_NAME")")
    fi

    pd_login() {
        local -a _args=("$@") _out=() _seen=0 _added=0 _a
        for _a in "${_args[@]}"; do
            if [ "$_seen" = "1" ]; then
                if [ "$_added" = "0" ] && [ ${#BRIDGE_ENV[@]} -gt 0 ]; then
                    _out+=("${BRIDGE_ENV[@]}")
                    _added=1
                fi
                _out+=("$_a")
            else
                _out+=("$_a")
                [ "$_a" = "--" ] && _seen=1
            fi
        done
        proot-distro login "${SCRATCH_BIND[@]}" "${BRIDGE_BIND[@]}" "${USB_BIND[@]}" "${SHIELD_BIND[@]}" "${_out[@]}"
    }

    # Start-menu actions that are not a login: stop the running desktop, or hand
    # over to the full manager menu (install, update, backup, repair).
    stop_menu_session() {
        if [ -x "$PREFIX/bin/lfa" ]; then
            "$PREFIX/bin/lfa" stop -i "$DISTRO"
        else
            echo "lfa is missing; re-run install_linux.sh." >&2
        fi
        exit 0
    }
    open_manager_menu() {
        if [ -x "$PREFIX/bin/lfa" ]; then
            exec "$PREFIX/bin/lfa" menu
        elif [ -f "$PREFIX/lib/linux-for-android/install_linux.sh" ]; then
            exec bash "$PREFIX/lib/linux-for-android/install_linux.sh" --menu
        else
            echo "Manager runtime is missing; re-run install_linux.sh." >&2
            exit 1
        fi
    }

    # GUI installs can boot the full desktop or drop straight to a shell.
    # CLI-only installs go directly to a root terminal.
    LAST_SERVER_FILE="$HOME/.config/linux-for-android/last-server-$INSTANCE_NAME"
    LAST_SERVER=""
    if [ -r "$LAST_SERVER_FILE" ]; then
        LAST_SERVER="$(cat "$LAST_SERVER_FILE" 2>/dev/null || true)"
    fi
    case "$LAST_SERVER" in x11|vnc) ;; *) LAST_SERVER="" ;; esac
    SERVER_MODE="$SERVER"

    MODE="desktop"
    if [ "$DESKTOP_ONLY" = "1" ]; then
        if [ -n "$PRESELECT_SERVER" ]; then
            case "$SERVER:$PRESELECT_SERVER" in
                both:x11|x11:x11|both:vnc|vnc:vnc) SERVER="$PRESELECT_SERVER" ;;
                *)
                    echo "Requested backend '$PRESELECT_SERVER' is not installed for $INSTANCE_NAME." >&2
                    exit 1
                    ;;
            esac
        elif [ "$SERVER" = "both" ]; then
            if [ -n "$LAST_SERVER" ]; then
                SERVER="$LAST_SERVER"
            elif [ -t 0 ]; then
                echo ""
                echo "Desktop available: $DE via Termux:X11 or VNC."
                echo "1) Full desktop with Termux:X11"
                echo "2) Full desktop with VNC"
                read -p "Select [1-2]: " MODE_CHOICE
                case "$MODE_CHOICE" in
                    1) SERVER="x11" ;;
                    2) SERVER="vnc" ;;
                    *) echo "Invalid selection." >&2; exit 1 ;;
                esac
            else
                echo "Both backends are installed but no default is remembered." >&2
                echo "Run: lfa start --x11   or   lfa start --vnc" >&2
                exit 1
            fi
        elif [ "$SERVER" != "x11" ] && [ "$SERVER" != "vnc" ]; then
            echo "No desktop is installed for $INSTANCE_NAME." >&2
            exit 1
        fi
    else
    MODE="desktop"
    if [ -n "$PRESELECT_SERVER" ]; then
        case "$SERVER:$PRESELECT_SERVER" in
            both:x11|x11:x11|both:vnc|vnc:vnc) SERVER="$PRESELECT_SERVER" ;;
            *)
                echo "Requested backend '$PRESELECT_SERVER' is not installed for $INSTANCE_NAME."
                exit 1
                ;;
        esac
    elif [ "$SERVER" = "both" ]; then
        echo ""
        echo "Desktop available: $DE via Termux:X11 or VNC."
        echo "1) Full desktop with Termux:X11"
        echo "2) Full desktop with VNC"
        echo "3) Root terminal only (no display/audio servers)"
        echo "4) User terminal only (no display/audio servers)"
        echo "5) Stop the running desktop"
        echo "6) Manager menu (install, update, backup)"
        echo "7) Quit"
        if [ -n "$LAST_SERVER" ]; then
            if [ "$LAST_SERVER" = "x11" ]; then
                _last_choice="1"
                _last_label="Termux:X11"
            else
                _last_choice="2"
                _last_label="VNC"
            fi
            read -p "Select [1-7] (default: $_last_label): " MODE_CHOICE
            [ -z "$MODE_CHOICE" ] && MODE_CHOICE="$_last_choice"
        else
            read -p "Select [1-7]: " MODE_CHOICE
        fi
        case "$MODE_CHOICE" in
            1) SERVER="x11" ;;
            2) SERVER="vnc" ;;
            3) MODE="root" ;;
            4) MODE="user" ;;
            5) stop_menu_session ;;
            6) open_manager_menu ;;
            7|q|Q|quit|exit) exit 0 ;;
            *)
                echo "Invalid selection."
                exit 1
                ;;
        esac
    elif [ "$SERVER" == "x11" ] || [ "$SERVER" == "vnc" ]; then
        echo ""
        echo "Desktop available: $DE via $SERVER."
        echo "1) Start full desktop (default)"
        echo "2) Root terminal only (no display/audio servers)"
        echo "3) User terminal only (no display/audio servers)"
        echo "4) Stop the running desktop"
        echo "5) Manager menu (install, update, backup)"
        echo "6) Quit"
        read -p "Select [1-6]: " MODE_CHOICE
        case "$MODE_CHOICE" in
            ""|1) ;;
            2) MODE="root" ;;
            3) MODE="user" ;;
            4) stop_menu_session ;;
            5) open_manager_menu ;;
            6|q|Q|quit|exit) exit 0 ;;
            *)
                echo "Invalid selection."
                exit 1
                ;;
        esac
    else
        echo ""
        echo "No desktop installed (CLI only)."
        echo "1) Root terminal (default, admin)"
        echo "2) User terminal ('$X11_USER' account)"
        echo "3) Manager menu (install, update, backup)"
        echo "4) Quit"
        read -p "Select [1-4]: " MODE_CHOICE
        case "$MODE_CHOICE" in
            ""|1) MODE="root" ;;
            2) MODE="user" ;;
            3) open_manager_menu ;;
            4|q|Q|quit|exit) exit 0 ;;
            *)
                echo "Invalid selection."
                exit 1
                ;;
        esac
    fi

    fi

    if [ "$SERVER_MODE" = "both" ] && [ "$MODE" == "desktop" ]; then
        mkdir -p "$(dirname "$LAST_SERVER_FILE")" 2>/dev/null || true
        printf '%s\n' "$SERVER" > "$LAST_SERVER_FILE" 2>/dev/null || true
    fi

    # One advisory notice per run when starting a desktop on Android < 8.
    if [ "$MODE" = "desktop" ] && [ "${LFA_OLD_ANDROID_WARNED:-0}" != "1" ]; then
        _lfa_sdk="$(getprop ro.build.version.sdk 2>/dev/null | tr -cd '0-9')"
        if [ -n "$_lfa_sdk" ] && [ "$_lfa_sdk" -gt 0 ] && [ "$_lfa_sdk" -lt 26 ]; then
            LFA_OLD_ANDROID_WARNED=1
            export LFA_OLD_ANDROID_WARNED
            if [ "$SERVER" = "x11" ] || [ "$SERVER" = "both" ]; then
                echo "[!] Older Android detected (SDK $_lfa_sdk): Termux:X11 needs Android 8+ and may fail." >&2
                echo "    Trying it as configured. Recommended here: VNC." >&2
                echo "    Switch with: lfa switch vnc -i $DISTRO" >&2
            else
                echo "[!] Older Android detected (SDK $_lfa_sdk): recommended here is VNC with software rendering." >&2
                echo "    You can try Termux:X11/Both or VirGL, but they may fail on this device." >&2
            fi
        fi
    fi

    LOGIN_INSTANCE="$DISTRO"
    LOGIN_ROOTFS="$(lfa_rootfs "$DISTRO")"
    if [ -n "$SCRATCH_MODE" ]; then
        if ! declare -F lfa_scratch_prepare >/dev/null 2>&1; then
            echo "Scratch helper is missing; re-run the installer or lfa fix." >&2
            exit 1
        fi
        if declare -F lfa_scratch_active_for_instance >/dev/null 2>&1 && \
           lfa_scratch_active_for_instance "$DISTRO"; then
            if [ "$RESTART_SESSION" = "1" ]; then
                lfa_scratch_stop_instance "$DISTRO" || true
            else
                echo "A scratch session for $DISTRO is already running."
                echo "  stop it: lfa stop -i $DISTRO"
                echo "  clean:   lfa scratch clean --force"
                exit 0
            fi
        fi
        _scratch_user="$X11_USER"
        [ "$MODE" = "root" ] && _scratch_user="root"
        _scratch_mode="$SCRATCH_MODE"
        [ "$SCRATCH_FAST" = "1" ] && _scratch_mode="fast"
        if ! lfa_scratch_prepare "$DISTRO" "$_scratch_user" "$_scratch_mode" "$SCRATCH_KEEP"; then
            exit 1
        fi
        LOGIN_INSTANCE="$LFA_SCRATCH_LOGIN_INSTANCE"
        LOGIN_ROOTFS="$LFA_SCRATCH_ROOTFS"
        SCRATCH_BIND=("${LFA_SCRATCH_BIND[@]}")
        # shellcheck disable=SC2034  # read by lfa_scratch_shell_exit
        LFA_SCRATCH_OWNER="shell"
        trap 'lfa_scratch_shell_exit' EXIT INT TERM HUP
    fi

    if [ "$MODE" == "root" ]; then
        pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --shared-tmp -- /bin/bash -l
        exit 0
    elif [ "$MODE" == "user" ]; then
        pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- /bin/bash -l
        exit 0
    fi

    # Never start a second session on display :1. Two xfce4-session processes
    # fight for the window manager, and the desktop that loses leaves only the
    # root cross cursor. Replace a broken session with --restart.
    if lfa_instance_session_running "$DISTRO"; then
        if [ "$RESTART_SESSION" = "1" ]; then
            echo "Restarting the desktop for $DISTRO..."
            "$PREFIX/bin/lfa" stop -i "$DISTRO" >/dev/null 2>&1 || true
        else
            echo "A desktop for $DISTRO is already running on display $_slot_display."
            echo "  stop it:    lfa stop -i $DISTRO"
            echo "  restart it: lfa start --desktop -i $DISTRO --restart"
            exit 0
        fi
    fi

    echo "Starting PulseAudio..."
    if command -v pulseaudio >/dev/null 2>&1; then
        if ! declare -F lfa_slots_pulse_start >/dev/null 2>&1 || ! lfa_slots_pulse_start "$DISTRO"; then
            echo "[!] PulseAudio not available on this device, continuing without audio."
        fi
    else
        echo "[!] pulseaudio not installed, skipping audio (legacy device OK)."
    fi
    if [ -z "$SCRATCH_MODE" ] && declare -F lfa_slots_ssh_autostart >/dev/null 2>&1; then
        lfa_slots_ssh_autostart "$DISTRO" >/dev/null 2>&1 || true
    fi

    echo "Starting VirGL Server..."
    VIRGL_ENV=""
    if command -v virgl_test_server_android >/dev/null 2>&1 && [ "${NEED_VIRGL:-1}" = "1" ]; then
        nohup virgl_test_server_android >/dev/null 2>&1 &
        VIRGL_ENV="export GALLIUM_DRIVER=virpipe; export MESA_GL_VERSION_OVERRIDE=4.0;"
    elif [ "${NEED_VIRGL:-1}" != "1" ]; then
        echo "[*] Hardware acceleration disabled by setup choice."
    else
        echo "[!] virgl_test_server_android not found, continuing with software rendering."
    fi

    if [ "$SERVER" == "x11" ]; then
        # Termux:X11 needs Android 8 (SDK 26), but an explicit config is
        # still attempted after the warning above. If the packages cannot be
        # installed, report the failure and point back to VNC.
        # An install that chose VNC never pulled the X11 packages. Switching the
        # distro to X11 later (re-install / menu 12) used to dead-end here.
        if ! command -v termux-x11 >/dev/null 2>&1; then
            _x11log="$PREFIX/tmp/lfa-x11-install.log"
            echo "Termux:X11 is not installed yet - installing it now..."
            echo "  (log: $_x11log)"
            { pkg install -y x11-repo && pkg install -y termux-x11-nightly; } \
                >> "$_x11log" 2>&1 || true
        fi
        if ! command -v termux-x11 >/dev/null 2>&1; then
            echo "ERROR: Termux:X11 could not be installed."
            echo "Read the log:  tail -n 20 \"$PREFIX/tmp/lfa-x11-install.log\""
            echo "Common cause: the Termux mirror is mid-sync. Retry with:"
            echo "  pkg update && pkg install x11-repo && pkg install termux-x11-nightly"
            echo "or switch this distro to VNC: lfa switch vnc -i $DISTRO"
            exit 1
        fi
        echo "Starting Termux:X11..."
        # Every distro shares $PREFIX/tmp. A dead D-Bus or X socket left by a
        # previous session makes the new desktop reuse a dead bus ("Unable to
        # contact settings server"). Clear this user's per-session state first.
        rm -rf "$PREFIX/tmp/xdg-$X11_USER-$DISTRO" "$PREFIX$_slot_xdg" "$PREFIX/tmp/xdg-$X11_USER" 2>/dev/null || true
        rm -f "$PREFIX"/tmp/dbus-* 2>/dev/null || true
        rm -rf "$(lfa_rootfs "$DISTRO")/home/$X11_USER/.dbus/session-bus" 2>/dev/null || true
        # /tmp is shared with the guest. Pre-create the ICE socket directory as
        # root-owned 1777; the unprivileged desktop user cannot create it.
        mkdir -p "$PREFIX/tmp/.X11-unix" "$PREFIX/tmp/.ICE-unix" 2>/dev/null || true
        chmod 1777 "$PREFIX/tmp/.X11-unix" "$PREFIX/tmp/.ICE-unix" 2>/dev/null || true
        # A dead VNC server can leave /tmp/.X11-unix/X1 + /tmp/.X1-lock behind (all
        # distros share /tmp). Termux:X11 then refuses to start and clients talk to
        # a dead socket. Drop them only when no real X server holds display :1.
        # A live VNC server on :1 is stopped: only one backend can own the display.
        lfa_free_display_for x11 "$_slot_dnum"
        nohup termux-x11 "$_slot_display" >/dev/null 2>&1 &
        # Wait for the socket instead of guessing: slow devices need longer,
        # fast ones should not be delayed.
        for _i in $(seq 1 15); do
            [ -S "$PREFIX/tmp/.X11-unix/X$_slot_dnum" ] && break
            sleep 1
        done
        # XDG_RUNTIME_DIR is required by xfce4-session/dbus; without it the
        # session dies instantly and Termux:X11 shows only the root 'X' cursor.
        # Session output goes to ~/start-linux-session.log so failures are
        # visible instead of hidden.
        echo "Starting $DISTRO desktop as '$X11_USER' (session log: ~/start-linux-session.log)..."
        if [ "$DE" == "xfce4" ]; then
            ( pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- bash -c "${USB_WRAP}mkdir -p /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; export XDG_RUNTIME_DIR=$_slot_xdg; mkdir -p \"\$XDG_RUNTIME_DIR\"; chmod 700 \"\$XDG_RUNTIME_DIR\"; export LANG=\${LANG:-C.UTF-8}; export PULSE_SERVER=$_slot_pulse_server; export DISPLAY=$_slot_display; export XCURSOR_THEME=Adwaita; export XCURSOR_SIZE=24; $VIRGL_ENV if command -v dbus-run-session >/dev/null 2>&1; then dbus-run-session -- startxfce4 > \$HOME/start-linux-session.log 2>&1; elif command -v dbus-launch >/dev/null 2>&1; then dbus-launch --exit-with-session startxfce4 > \$HOME/start-linux-session.log 2>&1; else startxfce4 > \$HOME/start-linux-session.log 2>&1; fi" ) >/dev/null 2>&1 &
        elif [ "$DE" == "lxde" ]; then
            ( pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- bash -c "${USB_WRAP}mkdir -p /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; export XDG_RUNTIME_DIR=$_slot_xdg; mkdir -p \"\$XDG_RUNTIME_DIR\"; chmod 700 \"\$XDG_RUNTIME_DIR\"; export LANG=\${LANG:-C.UTF-8}; export PULSE_SERVER=$_slot_pulse_server; export DISPLAY=$_slot_display; export XCURSOR_THEME=Adwaita; export XCURSOR_SIZE=24; $VIRGL_ENV if command -v dbus-run-session >/dev/null 2>&1; then dbus-run-session -- startlxde > \$HOME/start-linux-session.log 2>&1; elif command -v dbus-launch >/dev/null 2>&1; then dbus-launch --exit-with-session startlxde > \$HOME/start-linux-session.log 2>&1; else startlxde > \$HOME/start-linux-session.log 2>&1; fi" ) >/dev/null 2>&1 &
        elif [ "$DE" == "mate" ]; then
            ( pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- bash -c "${USB_WRAP}mkdir -p /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; export XDG_RUNTIME_DIR=$_slot_xdg; mkdir -p \"\$XDG_RUNTIME_DIR\"; chmod 700 \"\$XDG_RUNTIME_DIR\"; export LANG=\${LANG:-C.UTF-8}; export PULSE_SERVER=$_slot_pulse_server; export DISPLAY=$_slot_display; export XCURSOR_THEME=Adwaita; export XCURSOR_SIZE=24; $VIRGL_ENV if command -v dbus-run-session >/dev/null 2>&1; then dbus-run-session -- mate-session > \$HOME/start-linux-session.log 2>&1; elif command -v dbus-launch >/dev/null 2>&1; then dbus-launch --exit-with-session mate-session > \$HOME/start-linux-session.log 2>&1; else mate-session > \$HOME/start-linux-session.log 2>&1; fi" ) >/dev/null 2>&1 &
        elif [ "$DE" == "gnome" ]; then
            # Experimental: gnome-session is skipped (no systemd/logind in proot);
            # start-gnome-session runs lfa-set-wallpaper then `gnome-shell --x11`.
            ( pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- bash -c "${USB_WRAP}mkdir -p /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; export XDG_RUNTIME_DIR=$_slot_xdg; mkdir -p \"\$XDG_RUNTIME_DIR\"; chmod 700 \"\$XDG_RUNTIME_DIR\"; export PULSE_SERVER=$_slot_pulse_server; export DISPLAY=$_slot_display; export XCURSOR_THEME=Adwaita; export XCURSOR_SIZE=24; $VIRGL_ENV if command -v dbus-run-session >/dev/null 2>&1; then dbus-run-session -- /usr/local/bin/start-gnome-session > \$HOME/start-linux-session.log 2>&1; else /usr/local/bin/start-gnome-session > \$HOME/start-linux-session.log 2>&1; fi" ) >/dev/null 2>&1 &
        fi
        SESSION_PID=$!
        if [ -n "$SCRATCH_MODE" ] && [ -n "${SESSION_PID:-}" ]; then
            lfa_scratch_detach_monitor "$SESSION_PID"
        fi
        echo "If the screen stays on the X cursor, the desktop failed to start:"
        echo "  cat ~/start-linux-session.log   (inside the distro) for the reason."
        (
            lfa_virgl_watch "$DISTRO" x11 \
                "$LOGIN_ROOTFS/home/$X11_USER/start-linux-session.log"
        ) &
    elif [ "$SERVER" == "vnc" ]; then
        echo "Starting VNC Server..."
        if [ -z "$RESOLUTION" ]; then RESOLUTION="1280x720"; fi
        VNC_PIDFILE="$PREFIX/tmp/lfa-vnc-$DISTRO.pid"
        VNC_LOG="$PREFIX/tmp/lfa-vnc-$DISTRO.log"
        if [ -f "$VNC_PIDFILE" ] && lfa_pid_matches "$(cat "$VNC_PIDFILE" 2>/dev/null)" "proot-distro" "proot"; then
            echo "VNC server is already running on port $_slot_vncport."
        else
            # This instance's VNC port belongs to its display. If something else
            # already serves it, starting here would "succeed" by connecting to
            # that server and then claim a desktop this instance does not own.
            if (exec 3<>/dev/tcp/127.0.0.1/"$_slot_vncport") 2>/dev/null; then
                echo "ERROR: port $_slot_vncport is already used by another VNC server." >&2
                echo "Stop the instance that owns it (lfa slots list, then lfa stop -i NAME)." >&2
                exit 1
            fi
            # Free this slot's display from a live Termux:X11 session; VNC cannot share it.
            lfa_free_display_for vnc "$_slot_dnum"
            # proot-distro uses --kill-on-exit: a daemonised Xvnc dies as soon as
            # the login command returns. Keep the login session alive in the
            # background so the VNC server (and its desktop) persists.
            VNC_SES="startxfce4"
            [ "$DE" = "lxde" ] && VNC_SES="startlxde"
            [ "$DE" = "mate" ] && VNC_SES="mate-session"
            [ "$DE" = "gnome" ] && VNC_SES="/usr/local/bin/start-gnome-session"
            ( pd_login $NO_SYSVIPC "$LOGIN_INSTANCE" --user "$X11_USER" --shared-tmp -- bash -c "${USB_WRAP}export PULSE_SERVER=$_slot_pulse_server; mkdir -p \$HOME/.vnc \$HOME/.config/tigervnc; echo geometry=$RESOLUTION > \$HOME/.vnc/config; echo geometry=$RESOLUTION > \$HOME/.config/tigervnc/config; if command -v vncserver >/dev/null 2>&1; then $VIRGL_ENV vncserver $_slot_display; rc=\$?; [ \$rc -eq 0 ] || exit \$rc; else $VIRGL_ENV Xvnc $_slot_display -geometry $RESOLUTION -depth 24 -rfbauth \$HOME/.config/tigervnc/passwd -SecurityTypes VncAuth > \$HOME/.vnc-xvnc.log 2>&1 & sleep 2; export XCURSOR_THEME=Adwaita; export XCURSOR_SIZE=24; DISPLAY=$_slot_display dbus-run-session -- $VNC_SES > \$HOME/start-linux-session.log 2>&1; fi; exec sleep 2147483647" > "$VNC_LOG" 2>&1 ) >/dev/null 2>&1 &
            SESSION_PID=$!
            echo $! > "$VNC_PIDFILE"
            printf 'Waiting for VNC on port %s' "$_slot_vncport"
            for _i in $(seq 1 20); do
                if (exec 3<>/dev/tcp/127.0.0.1/"$_slot_vncport") 2>/dev/null; then
                    echo " - ready."
                    break
                fi
                printf '.'
                sleep 1
            done
            if (exec 3<>/dev/tcp/127.0.0.1/"$_slot_vncport") 2>/dev/null; then
                echo "VNC server started on port $_slot_vncport (log: $VNC_LOG)."
                if [ -n "$SCRATCH_MODE" ] && [ -n "${SESSION_PID:-}" ]; then
                    lfa_scratch_detach_monitor "$SESSION_PID"
                fi
                (
                    lfa_virgl_watch "$DISTRO" vnc "$VNC_LOG" \
                        "$LOGIN_ROOTFS/home/$VNC_USER"/.vnc/*.log
                ) &
            else
                echo " (not listening)"
                echo "ERROR: VNC server did not start. Read $VNC_LOG" >&2
                exit 1
            fi
        fi
    fi

    # Apply the saved lfa display profile once the X/VNC display is up.
    if [ -z "$SCRATCH_MODE" ] && [ -f "$PREFIX/bin/lfa-display.sh" ] && [ -r "$HOME/.config/linux-for-android/display/$DISTRO.conf" ]; then
        (
            . "$PREFIX/bin/lfa-display.sh"
            lfa_display_startup_hook "$DISTRO"
        ) >/dev/null 2>&1 &
    fi
    return 0
}

lfa_session_stop() {
    set +e
    set +o pipefail
    if [ -f "$PREFIX/bin/lfa-scratch.sh" ]; then
        . "$PREFIX/bin/lfa-scratch.sh"
    fi
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        . "$PREFIX/bin/lfa-slots.sh"
    fi
    if [ -f "$PREFIX/bin/lfa-audio.sh" ]; then
        . "$PREFIX/bin/lfa-audio.sh"
    fi
    if [ -f "$PREFIX/bin/lfa-bridge.sh" ]; then
        . "$PREFIX/bin/lfa-bridge.sh"
    fi
    if [ -f "$PREFIX/bin/lfa-shield.sh" ]; then
        . "$PREFIX/bin/lfa-shield.sh"
    fi
    EXPLICIT_INSTANCE=0
    PRESELECT_INSTANCE=""
    STOP_ALL=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; exit 2; }
                PRESELECT_INSTANCE="$2"; EXPLICIT_INSTANCE=1; shift 2 ;;
            --all) STOP_ALL=1; shift ;;
            -h|--help) lfa_stop_usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; exit 2 ;;
        esac
    done
    if [ "$STOP_ALL" = "1" ]; then
        while IFS= read -r _si; do
            [ -n "$_si" ] || continue
            if [ -x "$PREFIX/bin/lfa" ]; then
                "$PREFIX/bin/lfa" stop -i "$_si" >/dev/null 2>&1 || true
            else
                ( lfa_session_stop -i "$_si" >/dev/null 2>&1 ) || true
            fi
        done < <(lfa_instances)
        echo "All desktop sessions stopped."
        exit 0
    fi
    if [ -z "$PRESELECT_INSTANCE" ] && [ -r "$HOME/.config/linux-for-android/last-instance" ]; then
        PRESELECT_INSTANCE="$(cat "$HOME/.config/linux-for-android/last-instance" 2>/dev/null || true)"
    fi
    mapfile -t DISTROS < <(lfa_instances)
    if [ -n "$PRESELECT_INSTANCE" ]; then
        _ok=0
        for _d in "${DISTROS[@]}"; do [ "$_d" = "$PRESELECT_INSTANCE" ] && _ok=1; done
        if [ "$_ok" != "1" ]; then
            if [ "$EXPLICIT_INSTANCE" = "1" ]; then
                echo "No installed distribution named '$PRESELECT_INSTANCE'." >&2
                exit 1
            fi
            PRESELECT_INSTANCE=""
        fi
    fi
    if [ ${#DISTROS[@]} -eq 0 ]; then
        echo "No distributions installed."
        exit 1
    elif [ -n "$PRESELECT_INSTANCE" ]; then
        DISTRO="$PRESELECT_INSTANCE"
    elif [ ${#DISTROS[@]} -eq 1 ]; then
        DISTRO=${DISTROS[0]}
    else
        echo "Multiple distributions found. Which one do you want to stop?"
        for i in "${!DISTROS[@]}"; do
            echo "$((i+1))) ${DISTROS[$i]}"
        done
        read -p "Select a distro [1-${#DISTROS[@]}]: " choice
        if [[ ! "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#DISTROS[@]}" ]; then
            echo "Invalid selection."
            exit 1
        fi
        idx=$((choice-1))
        DISTRO=${DISTROS[$idx]}
    fi

    CONF_FILE="$(lfa_conf "$DISTRO")"
    INSTANCE_NAME="$DISTRO"
    if [ -f "$CONF_FILE" ]; then
        # shellcheck source=/dev/null
        source "$CONF_FILE"
    else
        SERVER="none"
    fi
    DISTRO="$INSTANCE_NAME"
    VNC_USER="${USER_NAME:-${LINUX_USER:-user}}"

    # Per-instance runtime slot (same allocation as lfa start).
    if declare -F lfa_slots_load_default >/dev/null 2>&1; then
        lfa_slots_load_default "$DISTRO" 2>/dev/null || true
    else
        LFA_SLOT_DISPLAY=":1"
        LFA_SLOT_DISPLAY_NUM=1
        LFA_SLOT_VNC_PORT=5901
        LFA_SLOT_PULSE_PORT=4713
        LFA_SLOT_SSH_PORT=2201
        LFA_SLOT_PULSE_SERVER="127.0.0.1"
        LFA_SLOT_XDG_RUNTIME_DIR="/tmp/xdg-$VNC_USER-$DISTRO"
        LFA_SLOT_PULSE_RUNTIME_PATH="$PREFIX/tmp/lfa-pulse-$DISTRO"
        : "$LFA_SLOT_PULSE_PORT" "$LFA_SLOT_SSH_PORT" "$LFA_SLOT_PULSE_RUNTIME_PATH"
    fi
    _slot_display="$LFA_SLOT_DISPLAY"
    _slot_dnum="$LFA_SLOT_DISPLAY_NUM"
    _slot_vncport="$LFA_SLOT_VNC_PORT"

    NO_SYSVIPC=""
    if ! proot --help 2>&1 | grep -q "sysvipc"; then
        if [ -f "$PREFIX/bin/proot-distro" ] && grep -q "no-sysvipc" "$PREFIX/bin/proot-distro" 2>/dev/null; then
            NO_SYSVIPC="--no-sysvipc"
        fi
    fi

    echo "Stopping PulseAudio..."
    if command -v pulseaudio >/dev/null 2>&1; then
        if declare -F lfa_slots_pulse_stop >/dev/null 2>&1; then
            lfa_slots_pulse_stop "$DISTRO" >/dev/null 2>&1 || true
        else
            pulseaudio -k 2>/dev/null || true
        fi
    fi
    if declare -F lfa_slots_ssh_stop >/dev/null 2>&1; then
        lfa_slots_ssh_stop "$DISTRO" >/dev/null 2>&1 || true
    fi

    echo "Stopping VirGL Server..."
    if command -v virgl_test_server_android >/dev/null 2>&1; then
        pkill -f "^virgl_test_server" 2>/dev/null || true
    fi

    if [ "$SERVER" = "x11" ] || [ "$SERVER" = "both" ]; then
        echo "Stopping Termux:X11..."
        # Match the display owned by this session, not every Termux:X11 the
        # user may have started (this script manages display :1 only).
        for _p in $(pgrep -f "^termux-x11 .* $_slot_display( |\$)" 2>/dev/null); do
            kill "$_p" 2>/dev/null || true
        done
        # The guest desktop is its own proot process. Killing the X server alone
        # leaves xfce4-session behind; the next start then has two session
        # managers on :1, no window manager, and only the root cross cursor.
        # Match /proc/<pid>/cwd so an orphaned session (its proot wrapper died
        # with the terminal) is still found and stopped.
        lfa_kill_guest_session() {
            local _pid _cmd _cwd _round _dir
            for _round in 1 2 3; do
                for _dir in /proc/[0-9]*; do
                    _pid=${_dir#/proc/}
                    [ -r "$_dir/cmdline" ] || continue
                    _cmd="$(tr '\0' ' ' < "$_dir/cmdline" 2>/dev/null)" || continue
                    case "$_cmd" in
                        *xfce4-session*|*xfwm4*|*xfdesktop*|*xfce4-panel*|*xfce4-power-manager*|*xfsettingsd*|*tumblerd*|*light-locker*|*startxfce4*|*startlxde*|*mate-session*|*start-gnome-session*|*gpg-agent*|*gpg-connect-agent*|*gnome-keyring*) ;;
                        *) continue ;;
                    esac
                    _cwd="$(readlink "$_dir/cwd" 2>/dev/null)"
                    case "$_cwd" in
                        "$PREFIX/var/lib/proot-distro/containers/$DISTRO"/*|"$PREFIX/var/lib/proot-distro/installed-rootfs/$DISTRO"/*) ;;
                        *) continue ;;
                    esac
                    if [ "$_round" = "1" ]; then
                        kill "$_pid" 2>/dev/null || true
                    else
                        kill -9 "$_pid" 2>/dev/null || true
                    fi
                done
                [ "$_round" = "1" ] && sleep 2
            done
        }
        lfa_kill_guest_session
    fi
    if [ "$SERVER" = "vnc" ] || [ "$SERVER" = "both" ]; then
        echo "Stopping VNC Server..."
        # Ask the guest to stop its own server first. Killing the proot wrapper
        # before this leaves vncserver's perl parent alive with a defunct Xvnc
        # child, and it can no longer find its PID file.
        # shellcheck disable=SC2046  # lfa_shield_flags is a word list
        proot-distro login $NO_SYSVIPC $(lfa_shield_flags "$DISTRO" 2>/dev/null || true) $DISTRO --user "$VNC_USER" --shared-tmp -- bash -c "vncserver -kill $_slot_display" 2>/dev/null || true
        VNC_PIDFILE="$PREFIX/tmp/lfa-vnc-$DISTRO.pid"
        if [ -f "$VNC_PIDFILE" ]; then
            VNC_PID="$(cat "$VNC_PIDFILE" 2>/dev/null || true)"
            if [ -n "$VNC_PID" ]; then
                if lfa_pid_matches "$VNC_PID" "proot-distro" "proot" "Xvnc"; then
                    # The pidfile can point at the background lfa start
                    # subshell; its proot child is what holds the guest.
                    # Collect the tree first, otherwise TERM to the shell
                    # orphans proot and the session lingers.
                    _vnc_tree="$VNC_PID"
                    for _kid in $(pgrep -P "$VNC_PID" 2>/dev/null || true); do
                        _vnc_tree="$_vnc_tree $_kid"
                        for _grand in $(pgrep -P "$_kid" 2>/dev/null || true); do
                            _vnc_tree="$_vnc_tree $_grand"
                        done
                    done
                    # shellcheck disable=SC2086  # whitespace-separated pid list
                    kill $_vnc_tree 2>/dev/null || true
                    for _i in 1 2 3 4 5; do
                        _vnc_alive=0
                        for _vp in $_vnc_tree; do
                            kill -0 "$_vp" 2>/dev/null && _vnc_alive=1
                        done
                        [ "$_vnc_alive" = "0" ] && break
                        sleep 1
                    done
                    for _vp in $_vnc_tree; do
                        if kill -0 "$_vp" 2>/dev/null; then
                            pkill -9 -P "$_vp" 2>/dev/null || true
                            kill -9 "$_vp" 2>/dev/null || true
                        fi
                    done
                else
                    echo "  (stale pidfile: PID $VNC_PID is not the managed VNC session, ignored)"
                fi
            fi
            rm -f "$VNC_PIDFILE"
        fi
        # TigerVNC before 1.10 has no -kill (it prints usage and exits), and its
        # Xvnc can reparent to init and survive the proot wrapper. Stop the
        # managed display directly as a fallback.
        # Anchor on argv[0]: an unanchored -f pattern also matches the shell
        # command that invoked lfa stop and kills the caller.
        pkill -f "^/usr/bin/Xvnc $_slot_display( |\$)" 2>/dev/null || true
        pkill -f "^/usr/bin/Xtigervnc $_slot_display( |\$)" 2>/dev/null || true
        pkill -f "^/usr/bin/vncserver $_slot_display( |\$)" 2>/dev/null || true
        pkill -f "^/usr/bin/perl /usr/bin/vncserver $_slot_display( |\$)" 2>/dev/null || true
    fi

    # Hand display :1 back. A killed X server does not always remove its socket or
    # lock file, and the next start (either back end) then fails with
    # "display :1 is taken".
    if [ -f "$PREFIX/bin/lfa-web.sh" ]; then
        . "$PREFIX/bin/lfa-web.sh"
        lfa_web_stop_one "$DISTRO" 1 2>/dev/null || true
    fi
    if [ -f "$PREFIX/bin/lfa-codec.sh" ]; then
        . "$PREFIX/bin/lfa-codec.sh"
        lfa_codec_stop >/dev/null 2>&1 || true
    fi
    if declare -F lfa_bridge_cleanup >/dev/null 2>&1; then
        lfa_bridge_cleanup "$DISTRO" 2>/dev/null || true
    fi
    if declare -F lfa_scratch_stop_instance >/dev/null 2>&1; then
        lfa_scratch_stop_instance "$DISTRO" 2>/dev/null || true
    fi
    sleep 2
    if declare -F lfa_clear_stale_display >/dev/null 2>&1; then
        lfa_clear_stale_display "$_slot_dnum"
    else
        lfa_clear_stale_x1
    fi
    return 0
}

lfa_session_shell() {
    set +e
    set +o pipefail
    local -a _LFA_SHELL_ORIG=("$@")
    # USB auto mode: `lfa usb enable` is enough. When it is on, lfa-usb-auto
    # prepares the device view and re-runs lfa shell with the bindings
    # exported; without a device it just runs the shell.
    if [ "${LFA_USB_AUTO_DONE:-}" != "1" ] && [ -x "$PREFIX/bin/lfa-usb-auto" ]; then
        exec "$PREFIX/bin/lfa-usb-auto" -- "$PREFIX/bin/lfa" shell "${_LFA_SHELL_ORIG[@]}"
    fi
    USB_BIND=()
    [ -n "${LFA_USB_BIND:-}" ] && USB_BIND+=(--bind "$LFA_USB_BIND")
    if [ -n "${LFA_USB_DEVBIND:-}" ]; then
        _ub_ifs="$IFS"; IFS=';'
        for _ub in $LFA_USB_DEVBIND; do [ -n "$_ub" ] && USB_BIND+=(--bind "$_ub"); done
        IFS="$_ub_ifs"; unset _ub_ifs _ub
    fi
    USB_WRAP=""
    if [ -n "${LFA_USB_PRELOAD:-}" ] && [ -n "${LFA_USB_MAP:-}" ]; then
        USB_WRAP="export LD_PRELOAD=$LFA_USB_PRELOAD; export LFA_USB_MAP=$LFA_USB_MAP; "
    fi

    TERM_MODE="user"
    EXPLICIT_INSTANCE=0
    PRESELECT_INSTANCE=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; exit 2; }
                PRESELECT_INSTANCE="$2"; EXPLICIT_INSTANCE=1; shift 2 ;;
            -r|--root) TERM_MODE="root"; shift ;;
            -u|--user) TERM_MODE="user"; shift ;;
            -h|--help) lfa_shell_usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; exit 2 ;;
        esac
    done

    if [ -z "$PRESELECT_INSTANCE" ] && [ -r "$HOME/.config/linux-for-android/last-instance" ]; then
        PRESELECT_INSTANCE="$(cat "$HOME/.config/linux-for-android/last-instance" 2>/dev/null || true)"
    fi

    mapfile -t DISTROS < <(lfa_instances)
    if [ -n "$PRESELECT_INSTANCE" ]; then
        _ok=0
        for _d in "${DISTROS[@]}"; do [ "$_d" = "$PRESELECT_INSTANCE" ] && _ok=1; done
        if [ "$_ok" != "1" ]; then
            if [ "$EXPLICIT_INSTANCE" = "1" ]; then
                echo "No installed distribution named '$PRESELECT_INSTANCE'." >&2
                exit 1
            fi
            PRESELECT_INSTANCE=""
        fi
    fi
    if [ ${#DISTROS[@]} -eq 0 ]; then
        echo "No distributions installed. Please run install_linux.sh first."
        exit 1
    elif [ -n "$PRESELECT_INSTANCE" ]; then
        DISTRO="$PRESELECT_INSTANCE"
    elif [ ${#DISTROS[@]} -eq 1 ]; then
        DISTRO=${DISTROS[0]}
    else
        echo "Multiple distributions found. Open a terminal in which one?"
        for i in "${!DISTROS[@]}"; do
            echo "$((i+1))) ${DISTROS[$i]}"
        done
        read -p "Select a distro [1-${#DISTROS[@]}]: " choice
        if [[ ! "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#DISTROS[@]}" ]; then
            echo "Invalid selection."
            exit 1
        fi
        idx=$((choice-1))
        DISTRO=${DISTROS[$idx]}
    fi

    mkdir -p "$HOME/.config/linux-for-android" 2>/dev/null || true
    printf '%s\n' "$DISTRO" > "$HOME/.config/linux-for-android/last-instance" 2>/dev/null || true

    CONF_FILE="$(lfa_conf "$DISTRO")"
    INSTANCE_NAME="$DISTRO"
    if [ -f "$CONF_FILE" ]; then
        # shellcheck source=/dev/null
        source "$CONF_FILE"
    fi
    DISTRO="$INSTANCE_NAME"
    TERM_USER="${USER_NAME:-${LINUX_USER:-user}}"

    BRIDGE_BIND=()
    BRIDGE_ENV=()
    if [ -f "$PREFIX/bin/lfa-bridge.sh" ]; then
        . "$PREFIX/bin/lfa-bridge.sh"
        while IFS= read -r _bf; do [ -n "$_bf" ] && BRIDGE_BIND+=("$_bf"); done \
            < <(lfa_bridge_flags "$INSTANCE_NAME" "$(lfa_rootfs "$INSTANCE_NAME")")
        _brf="$(lfa_rootfs "$INSTANCE_NAME")"
        if [ -f "$_brf$LFA_BRIDGE_PRELOAD_GUEST" ]; then
            BRIDGE_ENV=(env "LD_PRELOAD=$LFA_BRIDGE_PRELOAD_GUEST" \
                "LFA_BRIDGE_ENABLE=1" \
                "LFA_BRIDGE_DIR=/tmp/lfa-bridge/$INSTANCE_NAME" \
                "LFA_BRIDGE_ROOTFS=$_brf" \
                "LFA_BRIDGE_INSTANCE=$INSTANCE_NAME")
        fi
        unset _brf
    fi

    SHIELD_BIND=()
    if [ -f "$PREFIX/bin/lfa-shield.sh" ]; then
        . "$PREFIX/bin/lfa-shield.sh"
        while IFS= read -r _sf; do [ -n "$_sf" ] && SHIELD_BIND+=("$_sf"); done \
            < <(lfa_shield_flags "$INSTANCE_NAME" "$(lfa_rootfs "$INSTANCE_NAME")")
    fi

    NO_SYSVIPC=""
    if ! proot --help 2>&1 | grep -q "sysvipc"; then
        if [ -f "$PREFIX/bin/proot-distro" ] && grep -q "no-sysvipc" "$PREFIX/bin/proot-distro" 2>/dev/null; then
            NO_SYSVIPC="--no-sysvipc"
        fi
    fi

    TERM_CHOICE=1
    [ "$TERM_MODE" = "user" ] && TERM_CHOICE=2
    if declare -F lfa_storage_args >/dev/null 2>&1; then
        _storage_args=()
        mapfile -t _storage_args < <(lfa_storage_args "$DISTRO")
        [ "${#_storage_args[@]}" -gt 0 ] && USB_BIND+=("${_storage_args[@]}")
        unset _storage_args
    fi
    # Cross-distro files, when the user ran `lfa share on`. Nothing is mounted
    # until then; the module is silent when sharing is off.
    if [ -f "$PREFIX/bin/lfa-share.sh" ]; then
        . "$PREFIX/bin/lfa-share.sh"
        _share_args=()
        mapfile -t _share_args < <(lfa_share_args "$DISTRO")
        [ "${#_share_args[@]}" -gt 0 ] && USB_BIND+=("${_share_args[@]}")
        unset _share_args
    fi
    if [ "$TERM_CHOICE" == "2" ]; then
        if [ -n "$USB_WRAP" ]; then
            proot-distro login "${BRIDGE_BIND[@]}" $NO_SYSVIPC "${USB_BIND[@]}" "${SHIELD_BIND[@]}" $DISTRO --user "$TERM_USER" --shared-tmp -- "${BRIDGE_ENV[@]}" bash -c "${USB_WRAP}exec /bin/bash -l"
        else
            proot-distro login "${BRIDGE_BIND[@]}" $NO_SYSVIPC "${USB_BIND[@]}" "${SHIELD_BIND[@]}" $DISTRO --user "$TERM_USER" --shared-tmp -- "${BRIDGE_ENV[@]}" /bin/bash -l
        fi
    else
        if [ -n "$USB_WRAP" ]; then
            proot-distro login "${BRIDGE_BIND[@]}" $NO_SYSVIPC "${USB_BIND[@]}" "${SHIELD_BIND[@]}" $DISTRO --shared-tmp -- "${BRIDGE_ENV[@]}" bash -c "${USB_WRAP}exec /bin/bash -l"
        else
            proot-distro login "${BRIDGE_BIND[@]}" $NO_SYSVIPC "${USB_BIND[@]}" "${SHIELD_BIND[@]}" $DISTRO --shared-tmp -- "${BRIDGE_ENV[@]}" /bin/bash -l
        fi
    fi
    return $?
}
