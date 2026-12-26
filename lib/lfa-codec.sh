#!/bin/bash
# Hardware video decode for the Linux container (`lfa codec`).
#
# Two pieces are installed:
#   * a Termux-side daemon that drives Android MediaCodec through the NDK
#   * a libva driver inside the guest that speaks to that daemon over the
#     shared /tmp directory
#
# Definitions only. Nothing runs when this file is sourced.

LFA_CODEC_STATE_DIR="${LFA_CODEC_STATE_DIR:-$PREFIX/var/lib/lfa-codec}"
LFA_CODEC_STATE="$LFA_CODEC_STATE_DIR/state"
LFA_CODEC_INSTANCES_DIR="$LFA_CODEC_STATE_DIR/instances"
LFA_CODEC_LOG="$LFA_CODEC_STATE_DIR/daemon.log"
LFA_CODEC_LIBEXEC="$PREFIX/libexec/lfa-codec"
LFA_CODEC_DAEMON="$LFA_CODEC_LIBEXEC/termux-va"
LFA_CODEC_SOCKET="${TMPDIR:-$PREFIX/tmp}/termux-va/termux-va.sock"
LFA_CODEC_DRIVER_NAME="lfa_codec"
LFA_CODEC_GUEST_DRIVER_DIR="/usr/local/lib/lfa-codec/dri"
LFA_CODEC_GUEST_ENV="/usr/local/lib/lfa-codec/env.sh"

LFA_CODEC_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if ! declare -F lfa_slots_load_default >/dev/null 2>&1; then
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$PREFIX/bin/lfa-slots.sh"
    elif [ -n "$LFA_CODEC_SELF_DIR" ] && [ -f "$LFA_CODEC_SELF_DIR/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$LFA_CODEC_SELF_DIR/lfa-slots.sh"
    fi
fi

# Resolve the instance's display through the slot allocator in a subshell so
# callers do not inherit LFA_SLOT_* globals. Falls back to :1 without slots.
lfa_codec_slot_display() {
    local _inst="${1:-${LFA_CODEC_INSTANCE:-}}" _d=":1"
    if [ -n "$_inst" ] && declare -F lfa_slots_load_default >/dev/null 2>&1; then
        _d="$( ( lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true; printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) )"
        [ -n "$_d" ] || _d=":1"
    fi
    printf '%s\n' "$_d"
}

lfa_codec_source_dir() {
    if [ -d "${LFA_DIR:-}/codec" ]; then
        printf '%s' "$LFA_DIR/codec"
    elif [ -d "${LFA_RUNTIME:-}/codec" ]; then
        printf '%s' "$LFA_RUNTIME/codec"
    else
        printf '%s' "${LFA_DIR:-$PWD}/codec"
    fi
}

# Turn a path the caller can see into a path the container can see. URLs and
# paths that the guest already mounts are passed through; a Termux-local file
# is copied into the shared /tmp.
lfa_codec_guest_file() {
    local _file="$1"
    case "$_file" in
        http://*|https://*|rtsp://*|rtmp://*|ftp://*)
            printf '%s' "$_file"; return 0 ;;
        /sdcard/*|/storage/*|/media/*|/tmp/*)
            printf '%s' "$_file"; return 0 ;;
    esac
    if [ -f "$_file" ]; then
        mkdir -p "$PREFIX/tmp/lfa-codec-media" 2>/dev/null || return 1
        cp -f "$_file" "$PREFIX/tmp/lfa-codec-media/" 2>/dev/null || return 1
        printf '/tmp/lfa-codec-media/%s' "$(basename "$_file")"
        return 0
    fi
    printf '%s' "$_file"
}

lfa_codec_instances() {
    local _f
    [ -d "$LFA_CODEC_INSTANCES_DIR" ] || return 0
    for _f in "$LFA_CODEC_INSTANCES_DIR"/*; do
        [ -f "$_f" ] || continue
        basename "$_f"
    done
}

lfa_codec_instance_file() {
    printf '%s/%s' "$LFA_CODEC_INSTANCES_DIR" "$1"
}

lfa_codec_instance_enabled() {
    [ -n "${1:-}" ] && [ -f "$(lfa_codec_instance_file "$1")" ]
}

lfa_codec_user_for() {  # $1 = instance
    local _name="$1" _u="" _conf
    if declare -F lfa_appimage_user >/dev/null 2>&1; then
        _u="$(lfa_appimage_user "$_name" 2>/dev/null || true)"
    fi
    if [ -z "$_u" ] && declare -F pd_conf >/dev/null 2>&1; then
        _conf="$(pd_conf "$_name" 2>/dev/null || true)"
        if [ -f "$_conf" ]; then
            # shellcheck disable=SC1090
            _u="$( . "$_conf" 2>/dev/null; printf '%s' "${USER_NAME:-${SETUP_USER:-}}" )"
        fi
    fi
    [ -n "$_u" ] || _u="user"
    printf '%s' "$_u"
}

lfa_codec_instance_save() {  # $1 = instance, $2 = user
    local _name="$1" _user="$2" _file
    mkdir -p "$LFA_CODEC_INSTANCES_DIR" 2>/dev/null || return 1
    _file="$(lfa_codec_instance_file "$_name")"
    {
        printf 'instance=%s\n' "$_name"
        printf 'user=%s\n' "$_user"
        printf 'driver=%s\n' "$LFA_CODEC_DRIVER_NAME"
    } > "$_file" || return 1
}

lfa_codec_instance_load() {  # $1 = instance
    local _name="$1" _file _k _v
    _file="$(lfa_codec_instance_file "$_name")"
    [ -f "$_file" ] || return 1
    LFA_CODEC_INSTANCE="$_name"
    LFA_CODEC_USER=""
    while IFS='=' read -r _k _v; do
        [ "$_k" = "user" ] && LFA_CODEC_USER="$_v"
    done < "$_file"
    [ -n "$LFA_CODEC_USER" ] || LFA_CODEC_USER="$(lfa_codec_user_for "$_name")"
    return 0
}

# Older installs kept one instance in the global state file. Move it to the
# per-instance directory once, so --all and multiple instances work.
lfa_codec_migrate_instance() {
    local _name="$LFA_CODEC_INSTANCE" _user="$LFA_CODEC_USER" _tmp
    [ -n "$_name" ] || return 0
    if ! lfa_codec_instance_enabled "$_name"; then
        lfa_codec_instance_save "$_name" "${_user:-$(lfa_codec_user_for "$_name")}" || return 0
    fi
    # Keep only the daemon pid in the global file.
    _tmp="$LFA_CODEC_STATE.tmp.$$"
    grep -Ev '^(installed|instance|user)=' "$LFA_CODEC_STATE" > "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$LFA_CODEC_STATE" 2>/dev/null || true
}

lfa_codec_state_load() {
    LFA_CODEC_INSTANCE=""
    LFA_CODEC_USER=""
    LFA_CODEC_PID=""
    LFA_CODEC_INSTALLED=0
    local _k _v
    if [ -f "$LFA_CODEC_STATE" ]; then
        while IFS='=' read -r _k _v; do
            case "$_k" in
                installed) LFA_CODEC_INSTALLED="$_v" ;;
                instance)  LFA_CODEC_INSTANCE="$_v" ;;
                user)      LFA_CODEC_USER="$_v" ;;
                pid)       LFA_CODEC_PID="$_v" ;;
            esac
        done < "$LFA_CODEC_STATE"
        if [ "$LFA_CODEC_INSTALLED" = "1" ] && [ -n "$LFA_CODEC_INSTANCE" ]; then
            lfa_codec_migrate_instance
        fi
    fi
    if [ -n "$(lfa_codec_instances)" ]; then
        LFA_CODEC_INSTALLED=1
        return 0
    fi
    return 1
}

# Resolve the instance a player command should use. -i wins; otherwise the
# only enabled instance is used and multiple ones must be disambiguated.
lfa_codec_pick_instance() {
    local -a _list=()
    if [ -n "${CLI_INSTANCE:-}" ]; then
        lfa_codec_instance_load "$CLI_INSTANCE" || {
            echo "[!] '$CLI_INSTANCE' is not enabled." >&2
            echo "    Run: lfa codec enable -i $CLI_INSTANCE" >&2
            return 1
        }
        return 0
    fi
    mapfile -t _list < <(lfa_codec_instances)
    if [ ${#_list[@]} -eq 0 ]; then
        echo "[!] The codec bridge is not enabled." >&2
        echo "    Run: lfa codec enable -i NAME" >&2
        return 1
    fi
    if [ ${#_list[@]} -gt 1 ]; then
        echo "[!] Multiple instances are enabled. Choose one with -i NAME:" >&2
        printf '    %s\n' "${_list[@]}" >&2
        return 1
    fi
    lfa_codec_instance_load "${_list[0]}"
}

lfa_codec_state_set() {  # $1 = key, $2 = value
    local _key="$1" _value="$2" _tmp
    mkdir -p "$LFA_CODEC_STATE_DIR" 2>/dev/null || return 1
    _tmp="$LFA_CODEC_STATE.tmp.$$"
    if [ -f "$LFA_CODEC_STATE" ]; then
        grep -v "^${_key}=" "$LFA_CODEC_STATE" > "$_tmp" 2>/dev/null || true
    else
        : > "$_tmp"
    fi
    printf '%s=%s\n' "$_key" "$_value" >> "$_tmp"
    mv -f "$_tmp" "$LFA_CODEC_STATE" 2>/dev/null || return 1
}

lfa_codec_pid() {
    local _saved_inst="${LFA_CODEC_INSTANCE:-}" _saved_user="${LFA_CODEC_USER:-}" _pid
    lfa_codec_state_load || return 0
    _pid="$LFA_CODEC_PID"
    # state_load refreshes the legacy global state; keep an instance selected
    # by pick_instance for the caller (status/doctor/test/play/run).
    if [ -n "$_saved_inst" ]; then
        LFA_CODEC_INSTANCE="$_saved_inst"
        LFA_CODEC_USER="$_saved_user"
    fi
    [ -n "$_pid" ] || return 0
    kill -0 "$_pid" 2>/dev/null || return 0
    local _cmd
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case "$_cmd" in
        *"$LFA_CODEC_DAEMON"*) printf '%s' "$_pid" ;;
    esac
}

lfa_codec_running() {
    [ -n "$(lfa_codec_pid)" ]
}

lfa_codec_installed() {
    lfa_codec_state_load || return 1
    [ -x "$LFA_CODEC_DAEMON" ] || return 1
    [ -S "$LFA_CODEC_SOCKET" ] || return 1
    return 0
}

lfa_codec_guest_user() {
    if [ -n "${LFA_CODEC_INSTANCE:-}" ]; then
        lfa_codec_user_for "$LFA_CODEC_INSTANCE"
    fi
}

lfa_codec_guest_run() {  # $1 = user (empty = root), rest = command
    local _user="$1"; shift
    local _inst="${LFA_CODEC_INSTANCE:-${INSTANCE_NAME:-}}"
    local -a _args=(login) _flags=()
    local _line
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        read -r -a _flags <<< "$_line"
        _args+=("${_flags[@]}")
    done < <(pd_login_flags 2>/dev/null || true)
    _args+=("$_inst")
    if [ -n "$_user" ]; then
        _args+=(--user "$_user")
    fi
    _args+=(--shared-tmp --)
    proot-distro "${_args[@]}" "$@"
}

lfa_codec_guest_install_pkgs() {
    lfa_codec_guest_run "" bash -lc '
        set -e
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
        if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            # A desktop update or a previous install may still hold the apt
            # lock for a few seconds.
            _i=0
            while [ "$_i" -lt 3 ]; do
                if apt-get update -qq; then break; fi
                _i=$((_i + 1)); sleep 3
            done
            [ "$_i" -lt 3 ] || { echo "lfa codec: apt update is locked" >&2; exit 1; }
            _i=0
            while [ "$_i" -lt 3 ]; do
                if apt-get install -y -qq build-essential pkg-config libva-dev libdrm-dev python3; then break; fi
                _i=$((_i + 1)); sleep 3
            done
            [ "$_i" -lt 3 ] || { echo "lfa codec: apt is still locked" >&2; exit 1; }
            apt-get install -y -qq ffmpeg >/dev/null 2>&1 || true
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y gcc gcc-c++ make pkgconf-pkg-config libva-devel libdrm-devel python3
            dnf install -y ffmpeg >/dev/null 2>&1 || true
        elif command -v zypper >/dev/null 2>&1; then
            zypper --non-interactive install gcc make pkg-config libva-devel libdrm-devel python3
            zypper --non-interactive install ffmpeg >/dev/null 2>&1 || true
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy --noconfirm base-devel pkgconf libva libdrm python
            pacman -S --noconfirm ffmpeg >/dev/null 2>&1 || true
        elif command -v xbps-install >/dev/null 2>&1; then
            xbps-install -Sy base-devel pkg-config libva-devel libdrm-devel python3
            xbps-install -Sy ffmpeg >/dev/null 2>&1 || true
        elif command -v apk >/dev/null 2>&1; then
            apk add build-base pkgconf libva-dev libdrm-dev python3
            apk add ffmpeg >/dev/null 2>&1 || true
        else
            echo "lfa codec: no supported package manager in the container." >&2
            exit 1
        fi
    '
}

lfa_codec_write_guest_env() {
    local _tmp="$PREFIX/tmp/lfa-codec-env.sh" _display
    _display="$(lfa_codec_slot_display "${LFA_CODEC_INSTANCE:-}")"
    cat > "$_tmp" <<EOF
# Written by lfa codec. Source this before a VA-API consumer.
export LIBVA_DRIVER_NAME=$LFA_CODEC_DRIVER_NAME
export LIBVA_DRIVERS_PATH=$LFA_CODEC_GUEST_DRIVER_DIR
export DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock
export DMD_WANT_SHM=1
export DISPLAY="\${DISPLAY:-$_display}"
EOF
    lfa_codec_guest_run "" mkdir -p "$(dirname "$LFA_CODEC_GUEST_ENV")"
    lfa_codec_guest_run "" cp /tmp/lfa-codec-env.sh "$LFA_CODEC_GUEST_ENV"
    rm -f "$_tmp"
}

lfa_codec_build_daemon() {
    local _src="$1" _make _cc
    _make="$(command -v make 2>/dev/null || true)"
    _cc="$(command -v clang 2>/dev/null || true)"
    if [ -z "$_make" ] || [ -z "$_cc" ]; then
        echo "[*] Installing Termux build tools (clang, make)..."
        pkg install -y clang make || {
            echo "[!] Could not install clang/make." >&2
            return 1
        }
        _make="$(command -v make 2>/dev/null || true)"
        _cc="$(command -v clang 2>/dev/null || true)"
    fi
    [ -n "$_make" ] && [ -n "$_cc" ] || {
        echo "[!] clang and make are required to build the daemon." >&2
        return 1
    }
    echo "[*] Building the MediaCodec daemon..."
    "$_make" -C "$_src/daemon" clean >/dev/null 2>&1 || true
    "$_make" -C "$_src/daemon" CC="$_cc" BINDIR="$LFA_CODEC_LIBEXEC" install || return 1
    [ -x "$LFA_CODEC_DAEMON" ] || {
        echo "[!] The daemon was not installed at $LFA_CODEC_DAEMON." >&2
        return 1
    }
}

lfa_codec_build_driver() {
    local _src="$1" _stage="$PREFIX/tmp/lfa-codec-build"
    echo "[*] Building the VA-API driver in $LFA_CODEC_INSTANCE..."
    rm -rf "$_stage"
    mkdir -p "$_stage" || return 1
    cp -R "$_src/vaapi" "$_stage/vaapi" || return 1
    lfa_codec_guest_run "" bash -lc '
        set -e
        cd /tmp/lfa-codec-build/vaapi
        make clean >/dev/null 2>&1 || true
        make gen
        make -j2
        make install
    ' || {
        echo "[!] The VA-API driver failed to build." >&2
        return 1
    }
}

lfa_codec_driver_path() {
    local _rootfs
    _rootfs="$(pd_rootfs "${LFA_CODEC_INSTANCE:-}" 2>/dev/null || true)"
    [ -n "$_rootfs" ] || return 1
    printf '%s%s/%s_drv_video.so' "$_rootfs" "$LFA_CODEC_GUEST_DRIVER_DIR" "$LFA_CODEC_DRIVER_NAME"
}

lfa_codec_start() {
    local _saved_inst="${LFA_CODEC_INSTANCE:-}" _saved_user="${LFA_CODEC_USER:-}"
    lfa_codec_state_load || {
        echo "[!] The codec bridge is not enabled. Run: lfa codec enable -i NAME" >&2
        return 1
    }
    if [ -n "$_saved_inst" ]; then
        LFA_CODEC_INSTANCE="$_saved_inst"
        LFA_CODEC_USER="$_saved_user"
    fi
    local _pid
    _pid="$(lfa_codec_pid)"
    if [ -n "$_pid" ]; then
        echo "Codec daemon already running (pid $_pid)."
        return 0
    fi
    [ -x "$LFA_CODEC_DAEMON" ] || {
        echo "[!] Missing $LFA_CODEC_DAEMON. Re-run: lfa codec enable -i NAME" >&2
        return 1
    }
    mkdir -p "$LFA_CODEC_STATE_DIR" || return 1
    : > "$LFA_CODEC_LOG" 2>/dev/null || true
    nohup "$LFA_CODEC_DAEMON" >> "$LFA_CODEC_LOG" 2>&1 &
    _pid=$!
    lfa_codec_state_set pid "$_pid" 2>/dev/null || true
    local _i=0
    while [ "$_i" -lt 50 ]; do
        if [ -S "$LFA_CODEC_SOCKET" ]; then
            break
        fi
        kill -0 "$_pid" 2>/dev/null || break
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    if [ -S "$LFA_CODEC_SOCKET" ] && kill -0 "$_pid" 2>/dev/null; then
        echo "Codec daemon started (pid $_pid)."
        echo "Socket: $LFA_CODEC_SOCKET"
        return 0
    fi
    echo "[!] The codec daemon did not start." >&2
    tail -5 "$LFA_CODEC_LOG" 2>/dev/null >&2 || true
    return 1
}

lfa_codec_stop() {
    local _pid
    _pid="$(lfa_codec_pid)"
    if [ -z "$_pid" ]; then
        echo "Codec daemon is not running."
        lfa_codec_state_set pid "" 2>/dev/null || true
        return 0
    fi
    echo "Stopping codec daemon (pid $_pid)..."
    kill "$_pid" 2>/dev/null || true
    local _i=0
    while [ "$_i" -lt 30 ] && kill -0 "$_pid" 2>/dev/null; do
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    if kill -0 "$_pid" 2>/dev/null; then
        kill -9 "$_pid" 2>/dev/null || true
    fi
    lfa_codec_state_set pid "" 2>/dev/null || true
    echo "Codec daemon stopped."
}

lfa_codec_autostart() {
    lfa_codec_state_load || return 0
    [ "$LFA_CODEC_INSTALLED" = "1" ] || return 0
    if lfa_codec_running; then
        return 0
    fi
    lfa_codec_start >/dev/null 2>&1 || true
}

# Existing installs have start-linux/stop-linux generated by an older LFA.
# Add the hooks once so the daemon follows the desktop without a reinstall.
lfa_codec_patch_launchers() {
    local _start="$PREFIX/bin/start-linux" _stop="$PREFIX/bin/stop-linux"
    if [ -f "$_stop" ] && ! grep -q 'lfa_codec_stop' "$_stop" 2>/dev/null; then
        cat >> "$_stop" <<'EOF'

# Stop the MediaCodec daemon if the codec bridge is installed.
if [ -f "$PREFIX/bin/lfa-codec.sh" ]; then
    . "$PREFIX/bin/lfa-codec.sh"
    lfa_codec_stop >/dev/null 2>&1 || true
fi
EOF
    fi
    if [ -f "$_start" ] && ! grep -q 'lfa_codec_autostart' "$_start" 2>/dev/null; then
        awk -v p="$PREFIX" '
            BEGIN { done = 0 }
            /^usage\(\) \{/ && !done {
                print "# Start the MediaCodec daemon if the codec bridge is installed."
                print "if [ -f \"" p "/bin/lfa-codec.sh\" ]; then"
                print "    . \"" p "/bin/lfa-codec.sh\""
                print "    lfa_codec_autostart 2>/dev/null || true"
                print "fi"
                print ""
                done = 1
            }
            { print }
        ' "$_start" > "$_start.tmp" && mv "$_start.tmp" "$_start"
        chmod +x "$_start" 2>/dev/null || true
    fi
}

lfa_codec_status() {
    local _pid _driver _name _user _reason="" _state _rc=0
    local _probe=0 _daemon_ok=0 _sock_ok=0 _inst_total=0 _inst_ok=0
    local -a _list=() _testargs=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) shift ;;
            --probe|--test) _probe=1; shift ;;
            -h|--help) lfa_codec_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    echo "Codec bridge"
    if ! lfa_codec_state_load; then
        echo "  state:    not enabled"
        echo "  enable:   lfa codec enable -i NAME"
        return 1
    fi
    _pid="$(lfa_codec_pid)"
    [ -n "$_pid" ] && _daemon_ok=1
    [ -S "$LFA_CODEC_SOCKET" ] && _sock_ok=1
    if [ "$_daemon_ok" = "1" ]; then
        echo "  daemon:   running (pid $_pid)"
    else
        echo "  daemon:   stopped"
        _reason="daemon is stopped; "
        _rc=1
    fi
    if [ "$_sock_ok" = "1" ]; then
        echo "  socket:   ok ($LFA_CODEC_SOCKET)"
    else
        echo "  socket:   missing ($LFA_CODEC_SOCKET)"
        _reason="${_reason}socket is missing; "
        _rc=1
    fi
    if [ -n "${CLI_INSTANCE:-}" ]; then
        _list=("$CLI_INSTANCE")
    else
        mapfile -t _list < <(lfa_codec_instances)
    fi
    for _name in "${_list[@]}"; do
        _inst_total=$((_inst_total + 1))
        if ! lfa_codec_instance_enabled "$_name"; then
            echo "  instance: $_name (not enabled)"
            _reason="${_reason}$_name is not enabled; "
            _rc=1
            continue
        fi
        lfa_codec_instance_load "$_name" || continue
        _user="${LFA_CODEC_USER:-unknown}"
        _driver="$(lfa_codec_driver_path 2>/dev/null || true)"
        if [ -n "$_driver" ] && [ -f "$_driver" ]; then
            echo "  instance: $_name (user $_user, driver installed)"
            _inst_ok=$((_inst_ok + 1))
        else
            echo "  instance: $_name (user $_user, driver missing)"
            _reason="${_reason}driver is missing for $_name; "
            _rc=1
        fi
    done
    if [ "$_inst_total" = "0" ]; then
        _reason="${_reason}no instance is enabled; "
        _rc=1
    fi
    if [ "$_rc" = "0" ]; then
        _state="enabled and working"
    elif [ "$_daemon_ok" = "0" ] && [ "$_sock_ok" = "0" ] && [ "$_inst_ok" = "$_inst_total" ]; then
        _state="enabled, daemon stopped"
    else
        _state="enabled, not working"
    fi
    if [ "$_probe" = "1" ]; then
        if [ "${#_list[@]}" -gt 1 ] && [ -z "${CLI_INSTANCE:-}" ]; then
            echo "  probe:    skipped (choose one with -i NAME)"
        else
            echo "  probe:    decoding a sample..."
            if [ -n "${CLI_INSTANCE:-}" ]; then
                _testargs=(-i "$CLI_INSTANCE")
            fi
            if lfa_codec_test "${_testargs[@]}"; then
                _state="enabled and working (decode test passed)"
                _rc=0
                _reason=""
            else
                _state="enabled, not working (decode test failed)"
                _rc=1
            fi
        fi
    fi
    echo "  state:    $_state"
    if [ -n "$_reason" ]; then
        echo "  reason:   ${_reason%; }"
    fi
    echo "  play:     lfa codec play FILE [-i NAME]"
    return "$_rc"
}

lfa_codec_doctor() {
    local _rc=0 _driver _rootfs _sdk _soc _dec=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) shift ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    _sdk="$(getprop ro.build.version.sdk 2>/dev/null || true)"
    _soc="$(getprop ro.soc.model 2>/dev/null || getprop ro.hardware 2>/dev/null || true)"
    echo "Android:  SDK ${_sdk:-unknown}, ${_soc:-unknown}"
    if command -v ffmpeg >/dev/null 2>&1; then
        _dec="$(ffmpeg -hide_banner -decoders 2>/dev/null | grep -E 'h264_mediacodec|hevc_mediacodec' || true)"
    fi
    if [ -n "$_dec" ]; then
        echo "[ok] Termux ffmpeg exposes the MediaCodec decoders"
    else
        echo "[!] Termux ffmpeg does not list h264_mediacodec; reinstall ffmpeg"
        _rc=1
    fi
    if command -v clang >/dev/null 2>&1 && command -v make >/dev/null 2>&1; then
        echo "[ok] clang and make are available for the daemon build"
    else
        echo "[!] clang/make missing: pkg install clang make"
        _rc=1
    fi
    if ! lfa_codec_state_load; then
        echo "[!] codec bridge is not enabled: lfa codec enable -i NAME"
        return 1
    fi
    if ! lfa_codec_pick_instance; then
        return 1
    fi
    if [ -x "$LFA_CODEC_DAEMON" ]; then
        echo "[ok] daemon binary: $LFA_CODEC_DAEMON"
    else
        echo "[!] daemon binary is missing"
        _rc=1
    fi
    if [ -n "$(lfa_codec_pid)" ]; then
        echo "[ok] daemon is running"
    else
        echo "[!] daemon is stopped: lfa codec start"
        _rc=1
    fi
    if [ -S "$LFA_CODEC_SOCKET" ]; then
        echo "[ok] socket: $LFA_CODEC_SOCKET"
    else
        echo "[!] socket is missing; the guest cannot reach the daemon"
        _rc=1
    fi
    _driver="$(lfa_codec_driver_path 2>/dev/null || true)"
    if [ -n "$_driver" ] && [ -f "$_driver" ]; then
        echo "[ok] guest driver: $_driver"
    else
        echo "[!] guest driver is missing; re-run: lfa codec enable -i $LFA_CODEC_INSTANCE"
        _rc=1
    fi
    _rootfs="$(pd_rootfs "$LFA_CODEC_INSTANCE" 2>/dev/null || true)"
    if [ -n "$_rootfs" ] && \
       [ -n "$(find "$_rootfs/usr" -name 'libva.so.2' -print -quit 2>/dev/null)" ]; then
        echo "[ok] libva is installed in the container"
    else
        echo "[!] libva2 is missing in the container"
        _rc=1
    fi
    if [ -w /dev/dri/renderD128 ] 2>/dev/null; then
        echo "[ok] /dev/dri/renderD128 is writable; dmabuf export may work"
    else
        echo "[i] /dev/dri/renderD128 is not available; players use vaapi-copy"
        echo "    (Chromium and Firefox need dmabuf export, so they stay on software decode)"
    fi
    return "$_rc"
}

lfa_codec_test() {
    local _file="" _hw _sw _user _display
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            -h|--help) lfa_codec_usage; return 0 ;;
            *) _file="$1"; shift ;;
        esac
    done
    lfa_codec_state_load || {
        echo "[!] Enable the bridge first: lfa codec enable -i NAME" >&2
        return 1
    }
    lfa_codec_pick_instance || return 1
    lfa_codec_start >/dev/null || return 1
    _display="$(lfa_codec_slot_display "${LFA_CODEC_INSTANCE:-}")"
    _user="${LFA_CODEC_USER:-$(lfa_codec_guest_user)}"
    [ -n "$_user" ] || _user="user"
    if [ -z "$_file" ]; then
        echo "[*] Creating a small H.264 sample in the container..."
        _file="/tmp/lfa-codec-test.mp4"
        lfa_codec_guest_run "$_user" env DISPLAY="$_display" bash -lc '
            command -v ffmpeg >/dev/null 2>&1 || { echo "ffmpeg is missing" >&2; exit 1; }
            ffmpeg -nostdin -hide_banner -loglevel error -y -f lavfi \
                -i testsrc2=size=320x240:rate=30 -t 1 \
                -c:v libx264 -preset ultrafast -pix_fmt yuv420p "$1"
        ' _ "$_file" || {
            echo "[!] Could not create the sample. Install ffmpeg with libx264," >&2
            echo "    or pass an existing file: lfa codec test FILE" >&2
            return 1
        }
    else
        _file="$(lfa_codec_guest_file "$_file")" || return 1
    fi
    echo "[*] Decoding with the MediaCodec bridge..."
    # A failed hardware decode must fall through to the diagnostic below
    # instead of aborting the assignment under set -e/pipefail.
    _hw="$(lfa_codec_guest_run "$_user" env DISPLAY="$_display" bash -lc '
        . /usr/local/lib/lfa-codec/env.sh
        ffmpeg -nostdin -hide_banner -loglevel error -hwaccel vaapi -vaapi_device "$DISPLAY" \
            -hwaccel_output_format vaapi -i "$1" \
            -vf hwdownload,format=nv12 -f md5 - 2>/dev/null
    ' _ "$_file" 2>/dev/null | sed -n 's/^MD5=//p' | tail -1)" || true
    _sw="$(lfa_codec_guest_run "$_user" env DISPLAY="$_display" bash -lc '
        ffmpeg -nostdin -hide_banner -loglevel error -i "$1" -pix_fmt nv12 -f md5 - 2>/dev/null
    ' _ "$_file" 2>/dev/null | sed -n 's/^MD5=//p' | tail -1)" || true
    if [ -z "$_hw" ] || [ -z "$_sw" ]; then
        echo "[!] Decode test failed. Check that the desktop is running and try:"
        echo "    lfa codec doctor"
        return 1
    fi
    echo "  hardware: $_hw"
    echo "  software: $_sw"
    if [ "$_hw" = "$_sw" ]; then
        echo "[ok] Hardware decode matches software decode."
        return 0
    fi
    echo "[!] Hardware and software output differ."
    return 1
}

lfa_codec_play() {
    local _file="" _user _display
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            -h|--help) lfa_codec_usage; return 0 ;;
            *) break ;;
        esac
    done
    _file="${1:-}"
    [ -n "$_file" ] || {
        echo "Usage: lfa codec play [-i NAME] FILE [mpv options]" >&2
        return 2
    }
    shift || true
    lfa_codec_state_load || {
        echo "[!] Enable the bridge first: lfa codec enable -i NAME" >&2
        return 1
    }
    lfa_codec_pick_instance || return 1
    _file="$(lfa_codec_guest_file "$_file")" || {
        echo "[!] Could not copy the file into the shared /tmp." >&2
        return 1
    }
    lfa_codec_start >/dev/null || return 1
    _user="${LFA_CODEC_USER:-}"
    [ -n "$_user" ] || _user="$(lfa_codec_guest_user)"
    [ -n "$_user" ] || _user="user"
    if ! lfa_codec_guest_run "$_user" sh -c 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; command -v mpv >/dev/null 2>&1'; then
        echo "[!] mpv is not installed in the container. Install it first:"
        echo "    lfa shell -i $LFA_CODEC_INSTANCE --user"
        echo "    sudo apt install mpv"
        return 1
    fi
    _display="$(lfa_codec_slot_display "${LFA_CODEC_INSTANCE:-}")"
    lfa_codec_guest_run "$_user" env DISPLAY="$_display" bash -lc '
        . /usr/local/lib/lfa-codec/env.sh
        exec mpv --hwdec=vaapi-copy --vo=x11 "$@"
    ' _ "$_file" "$@"
}

lfa_codec_env() {
    local _display
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            -h|--help) lfa_codec_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    lfa_codec_state_load || {
        echo "[!] Enable the bridge first: lfa codec enable -i NAME" >&2
        return 1
    }
    lfa_codec_pick_instance || return 1
    _display="$(lfa_codec_slot_display "${LFA_CODEC_INSTANCE:-}")"
    cat <<EOF
Run these inside the container (they are also in $LFA_CODEC_GUEST_ENV):

  export LIBVA_DRIVER_NAME=$LFA_CODEC_DRIVER_NAME
  export LIBVA_DRIVERS_PATH=$LFA_CODEC_GUEST_DRIVER_DIR
  export DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock
  export DMD_WANT_SHM=1
  export DISPLAY="\${DISPLAY:-$_display}"
EOF
}

lfa_codec_enable_one() {  # $1 = instance, $2 = user, $3 = source dir, $4 = force
    local _name="$1" _user="$2" _src="$3" _force="$4" _rootfs
    LFA_CODEC_INSTANCE="$_name"
    LFA_CODEC_USER="$_user"
    if [ "$_force" != "1" ] && lfa_codec_instance_enabled "$_name"; then
        local _drv
        _drv="$(lfa_codec_driver_path 2>/dev/null || true)"
        if [ -n "$_drv" ] && [ -f "$_drv" ]; then
            echo "[i] $_name is already enabled (use --force to rebuild)."
            return 0
        fi
    fi
    _rootfs="$(pd_rootfs "$_name" 2>/dev/null || true)"
    if [ -z "$_rootfs" ] || [ ! -x "$_rootfs/bin/sh" ]; then
        echo "[!] $_name has no usable rootfs; skipping." >&2
        return 1
    fi
    echo "[*] Enabling the codec bridge for $_name (user $_user)."
    lfa_codec_guest_install_pkgs || {
        echo "[!] Could not install the container build packages for $_name." >&2
        return 1
    }
    lfa_codec_build_driver "$_src" || return 1
    lfa_codec_write_guest_env || return 1
    lfa_codec_instance_save "$_name" "$_user" || return 1
    echo "[ok] Enabled for $_name."
    echo "     driver: $LFA_CODEC_GUEST_DRIVER_DIR/${LFA_CODEC_DRIVER_NAME}_drv_video.so"
    return 0
}

# shellcheck disable=SC2034  # CLI_INSTANCE is read by select_installed_instance
lfa_codec_enable() {
    local _force=0 _no_start=0 _all=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            --force) _force=1; shift ;;
            --no-start) _no_start=1; shift ;;
            -h|--help) lfa_cli_codec --help; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    local _src _name _user _rc=0 _ok=0
    local -a _targets=()
    _src="$(lfa_codec_source_dir)"
    if [ ! -f "$_src/daemon/termux-va.c" ] || [ ! -f "$_src/vaapi/Makefile" ]; then
        echo "[!] codec sources are missing under $_src." >&2
        echo "    Re-run the installer or update the runtime copy." >&2
        return 1
    fi
    command -v proot-distro >/dev/null 2>&1 || {
        echo "[!] proot-distro is not available." >&2
        return 1
    }
    if [ "$_all" = "1" ]; then
        mapfile -t _targets < <(pd_instances)
        if [ ${#_targets[@]} -eq 0 ]; then
            echo "[!] No distributions are installed." >&2
            return 1
        fi
    else
        select_installed_instance || return 1
        [ -n "${INSTANCE_NAME:-}" ] || return 1
        _targets=("$INSTANCE_NAME")
    fi
    # One daemon serves every instance, so build it once.
    if [ "$_force" = "1" ] || [ ! -x "$LFA_CODEC_DAEMON" ]; then
        lfa_codec_stop >/dev/null 2>&1 || true
        lfa_codec_build_daemon "$_src" || return 1
    fi
    mkdir -p "$LFA_CODEC_STATE_DIR" || return 1
    for _name in "${_targets[@]}"; do
        _user="$(lfa_codec_user_for "$_name")"
        if lfa_codec_enable_one "$_name" "$_user" "$_src" "$_force"; then
            _ok=$((_ok + 1))
        else
            _rc=1
        fi
    done
    if [ -f "$(dirname "$_src")/lib/lfa-codec.sh" ]; then
        cp -f "$(dirname "$_src")/lib/lfa-codec.sh" "$PREFIX/bin/lfa-codec.sh" 2>/dev/null || true
        chmod +x "$PREFIX/bin/lfa-codec.sh" 2>/dev/null || true
    fi
    lfa_codec_patch_launchers
    if [ "$_no_start" != "1" ] && [ "$_ok" -gt 0 ]; then
        lfa_codec_start || _rc=1
    fi
    echo
    if [ "$_ok" -gt 0 ]; then
        echo "Next:"
        echo "  lfa codec test"
        echo "  lfa codec play /path/to/video.mp4"
    fi
    return "$_rc"
}

lfa_codec_disable_one() {  # $1 = instance
    local _name="$1" _rootfs _dir
    _rootfs="$(pd_rootfs "$_name" 2>/dev/null || true)"
    if [ -n "$_rootfs" ]; then
        _dir="$_rootfs$LFA_CODEC_GUEST_DRIVER_DIR"
        rm -f "$_dir/${LFA_CODEC_DRIVER_NAME}_drv_video.so" 2>/dev/null || true
        rmdir "$_dir" 2>/dev/null || true
        rm -f "$_rootfs$LFA_CODEC_GUEST_ENV" 2>/dev/null || true
        rmdir "$(dirname "$_rootfs$LFA_CODEC_GUEST_ENV")" 2>/dev/null || true
    fi
    rm -f "$(lfa_codec_instance_file "$_name")" 2>/dev/null || true
    echo "Disabled the codec bridge for $_name."
}

lfa_codec_disable() {
    local _all=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_codec_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    # Pull a legacy single-instance state into the per-instance directory.
    lfa_codec_state_load >/dev/null 2>&1 || true
    local -a _targets=()
    if [ "$_all" = "1" ]; then
        mapfile -t _targets < <(lfa_codec_instances)
        if [ ${#_targets[@]} -eq 0 ]; then
            echo "No instances are enabled."
            return 0
        fi
    else
        local _name
        if [ -n "${CLI_INSTANCE:-}" ]; then
            _name="$CLI_INSTANCE"
        else
            mapfile -t _targets < <(lfa_codec_instances)
            if [ ${#_targets[@]} -eq 0 ]; then
                echo "No instances are enabled."
                return 0
            fi
            if [ ${#_targets[@]} -gt 1 ]; then
                echo "Multiple instances are enabled. Choose one with -i NAME:" >&2
                printf '    %s\n' "${_targets[@]}" >&2
                return 1
            fi
            _name="${_targets[0]}"
        fi
        lfa_codec_instance_enabled "$_name" || {
            echo "[!] '$_name' is not enabled." >&2
            return 1
        }
        _targets=("$_name")
    fi
    local _n
    for _n in "${_targets[@]}"; do
        lfa_codec_disable_one "$_n"
    done
    if [ -z "$(lfa_codec_instances)" ]; then
        lfa_codec_stop >/dev/null 2>&1 || true
    fi
    return 0
}

lfa_codec_usage() {
    cat <<'HELP'
Hardware video decode with Android MediaCodec

Usage: lfa codec <command> [options]

  enable [--all | -i NAME] [--force] [--no-start]
                                   build the daemon and driver for one instance
                                   or for every installed instance
  disable [--all | -i NAME]        remove the driver from one or all instances
  status [-i NAME] [--probe]       show whether the bridge is enabled and working;
                                   --probe also decodes a sample
  start                            start the MediaCodec daemon
  stop                             stop the MediaCodec daemon
  doctor [-i NAME]                 check the whole bridge
  test [-i NAME] [FILE]            decode a file (or a small sample) and compare
                                   the hardware result with software decode
  play [-i NAME] FILE [mpv options]
                                   play a file with mpv --hwdec=vaapi-copy
  env [-i NAME]                    print the environment for the container
  run [-i NAME] -- COMMAND...      run a command in the container with that
                                   environment

Options:
  -i, --instance NAME              select the distribution (default: the only one)
  --all                            every installed distribution (enable/disable)

Examples:
  lfa codec enable -i ubuntu
  lfa codec enable --all
  lfa codec doctor
  lfa codec play ~/Videos/sample.mp4
  lfa codec run -- ffmpeg -hwaccel vaapi -vaapi_device "$DISPLAY" -i in.mp4 -f null -

Notes:
  FILE may be a path in the container, a URL, or a file in Termux. A
  Termux-local file is copied into the shared /tmp before playback.
  H.264, HEVC, VP9, and VP8 decode are supported. The bridge copies frames
  through the CPU, so use vaapi-copy players (mpv, ffmpeg). Chromium and
  Firefox need dmabuf export, which the container usually cannot provide.
HELP
}

lfa_cli_codec() {
    local _cmd="${1:-help}"
    [ $# -gt 0 ] && shift || true
    case "$_cmd" in
        enable|install) lfa_codec_enable "$@" ;;
        disable|uninstall) lfa_codec_disable "$@" ;;
        status|st) lfa_codec_status "$@" ;;
        start|up) lfa_codec_start ;;
        stop|down) lfa_codec_stop ;;
        doctor|check) lfa_codec_doctor "$@" ;;
        test) lfa_codec_test "$@" ;;
        play) lfa_codec_play "$@" ;;
        env) lfa_codec_env "$@" ;;
        run)
            while [ $# -gt 0 ]; do
                case "$1" in
                    -i|--instance)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        CLI_INSTANCE="$2"; shift 2 ;;
                    --) shift; break ;;
                    *) break ;;
                esac
            done
            [ $# -gt 0 ] || { echo "Usage: lfa codec run [-i NAME] -- COMMAND..." >&2; return 2; }
            lfa_codec_state_load || {
                echo "[!] Enable the bridge first: lfa codec enable -i NAME" >&2
                return 1
            }
            lfa_codec_pick_instance || return 1
            lfa_codec_start >/dev/null || return 1
            local _user="${LFA_CODEC_USER:-}" _display
            [ -n "$_user" ] || _user="$(lfa_codec_guest_user)"
            [ -n "$_user" ] || _user="user"
            _display="$(lfa_codec_slot_display "${LFA_CODEC_INSTANCE:-}")"
            lfa_codec_guest_run "$_user" env DISPLAY="$_display" bash -lc '
                . /usr/local/lib/lfa-codec/env.sh
                exec "$@"
            ' _ "$@" ;;
        help|-h|--help) lfa_codec_usage ;;
        *) echo "Unknown codec command: $_cmd" >&2; lfa_codec_usage >&2; return 2 ;;
    esac
}
