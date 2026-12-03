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
LFA_CODEC_LOG="$LFA_CODEC_STATE_DIR/daemon.log"
LFA_CODEC_LIBEXEC="$PREFIX/libexec/lfa-codec"
LFA_CODEC_DAEMON="$LFA_CODEC_LIBEXEC/termux-va"
LFA_CODEC_SOCKET="${TMPDIR:-$PREFIX/tmp}/termux-va/termux-va.sock"
LFA_CODEC_DRIVER_NAME="lfa_codec"
LFA_CODEC_GUEST_DRIVER_DIR="/usr/local/lib/lfa-codec/dri"
LFA_CODEC_GUEST_ENV="/usr/local/lib/lfa-codec/env.sh"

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

lfa_codec_state_load() {
    LFA_CODEC_INSTANCE=""
    LFA_CODEC_USER=""
    LFA_CODEC_PID=""
    LFA_CODEC_INSTALLED=0
    [ -f "$LFA_CODEC_STATE" ] || return 1
    local _k _v
    while IFS='=' read -r _k _v; do
        case "$_k" in
            installed) LFA_CODEC_INSTALLED="$_v" ;;
            instance)  LFA_CODEC_INSTANCE="$_v" ;;
            user)      LFA_CODEC_USER="$_v" ;;
            pid)       LFA_CODEC_PID="$_v" ;;
        esac
    done < "$LFA_CODEC_STATE"
    [ "$LFA_CODEC_INSTALLED" = "1" ]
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
    lfa_codec_state_load || return 0
    [ -n "$LFA_CODEC_PID" ] || return 0
    kill -0 "$LFA_CODEC_PID" 2>/dev/null || return 0
    local _cmd
    _cmd="$(tr '\0' ' ' < "/proc/$LFA_CODEC_PID/cmdline" 2>/dev/null || true)"
    case "$_cmd" in
        *"$LFA_CODEC_DAEMON"*) printf '%s' "$LFA_CODEC_PID" ;;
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
    if declare -F lfa_appimage_user >/dev/null 2>&1 && [ -n "${LFA_CODEC_INSTANCE:-}" ]; then
        lfa_appimage_user "$LFA_CODEC_INSTANCE" 2>/dev/null || true
    fi
}

lfa_codec_guest_run() {  # $1 = user (empty = root), rest = command
    local _user="$1"; shift
    local _inst="${LFA_CODEC_INSTANCE:-${INSTANCE_NAME:-}}"
    local -a _args=(login)
    local _flags
    _flags="$(pd_login_flags 2>/dev/null || true)"
    if [ -n "$_flags" ]; then
        _args+=("$_flags")
    fi
    _args+=("$_inst")
    if [ -n "$_user" ]; then
        _args+=(--user "$_user")
    fi
    _args+=(--shared-tmp --)
    # shellcheck disable=SC2086  # pd_login_flags is a word list
    proot-distro "${_args[@]}" "$@"
}

lfa_codec_guest_install_pkgs() {
    lfa_codec_guest_run "" bash -lc '
        set -e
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
    local _tmp="$PREFIX/tmp/lfa-codec-env.sh"
    cat > "$_tmp" <<EOF
# Written by lfa codec. Source this before a VA-API consumer.
export LIBVA_DRIVER_NAME=$LFA_CODEC_DRIVER_NAME
export LIBVA_DRIVERS_PATH=$LFA_CODEC_GUEST_DRIVER_DIR
export DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock
export DMD_WANT_SHM=1
export DISPLAY="\${DISPLAY:-:1}"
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
    lfa_codec_state_load || {
        echo "[!] The codec bridge is not installed. Run: lfa codec install" >&2
        return 1
    }
    local _pid
    _pid="$(lfa_codec_pid)"
    if [ -n "$_pid" ]; then
        echo "Codec daemon already running (pid $_pid)."
        return 0
    fi
    [ -x "$LFA_CODEC_DAEMON" ] || {
        echo "[!] Missing $LFA_CODEC_DAEMON. Re-run: lfa codec install" >&2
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
    local _pid _driver _sock="missing" _daemon="not installed"
    echo "Codec bridge"
    if ! lfa_codec_state_load; then
        echo "  status:   not installed"
        echo "  install:  lfa codec install -i NAME"
        return 1
    fi
    _pid="$(lfa_codec_pid)"
    if [ -n "$_pid" ]; then
        _daemon="running (pid $_pid)"
    elif [ -x "$LFA_CODEC_DAEMON" ]; then
        _daemon="installed, stopped"
    fi
    if [ -S "$LFA_CODEC_SOCKET" ]; then
        _sock="ok"
    fi
    _driver="$(lfa_codec_driver_path 2>/dev/null || true)"
    echo "  instance: ${LFA_CODEC_INSTANCE:-unknown}"
    echo "  user:     ${LFA_CODEC_USER:-unknown}"
    echo "  daemon:   $_daemon"
    echo "  socket:   $_sock ($LFA_CODEC_SOCKET)"
    if [ -n "$_driver" ] && [ -f "$_driver" ]; then
        echo "  driver:   installed ($_driver)"
    else
        echo "  driver:   missing"
    fi
    echo "  play:     lfa codec play FILE"
}

lfa_codec_doctor() {
    local _rc=0 _driver _rootfs _sdk _soc _dec=""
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
        echo "[!] codec bridge is not installed: lfa codec install -i NAME"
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
        echo "[!] guest driver is missing; re-run: lfa codec install"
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
    local _file="${1:-}" _hw _sw _user
    lfa_codec_state_load || {
        echo "[!] Install the bridge first: lfa codec install -i NAME" >&2
        return 1
    }
    lfa_codec_start >/dev/null || return 1
    _user="${LFA_CODEC_USER:-$(lfa_codec_guest_user)}"
    [ -n "$_user" ] || _user="user"
    if [ -z "$_file" ]; then
        echo "[*] Creating a small H.264 sample in the container..."
        _file="/tmp/lfa-codec-test.mp4"
        lfa_codec_guest_run "$_user" bash -lc '
            command -v ffmpeg >/dev/null 2>&1 || { echo "ffmpeg is missing" >&2; exit 1; }
            ffmpeg -hide_banner -loglevel error -y -f lavfi \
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
    _hw="$(lfa_codec_guest_run "$_user" bash -lc '
        . /usr/local/lib/lfa-codec/env.sh
        ffmpeg -hide_banner -loglevel error -hwaccel vaapi -vaapi_device :1 \
            -hwaccel_output_format vaapi -i "$1" \
            -vf hwdownload,format=nv12 -f md5 - 2>/dev/null
    ' _ "$_file" 2>/dev/null | sed -n 's/^MD5=//p' | tail -1)"
    _sw="$(lfa_codec_guest_run "$_user" bash -lc '
        ffmpeg -hide_banner -loglevel error -i "$1" -pix_fmt nv12 -f md5 - 2>/dev/null
    ' _ "$_file" 2>/dev/null | sed -n 's/^MD5=//p' | tail -1)"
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
    local _file="${1:-}"
    [ -n "$_file" ] || {
        echo "Usage: lfa codec play FILE [mpv options]" >&2
        return 2
    }
    shift || true
    lfa_codec_state_load || {
        echo "[!] Install the bridge first: lfa codec install -i NAME" >&2
        return 1
    }
    _file="$(lfa_codec_guest_file "$_file")" || {
        echo "[!] Could not copy the file into the shared /tmp." >&2
        return 1
    }
    lfa_codec_start >/dev/null || return 1
    local _user="${LFA_CODEC_USER:-}"
    [ -n "$_user" ] || _user="$(lfa_codec_guest_user)"
    [ -n "$_user" ] || _user="user"
    if ! lfa_codec_guest_run "$_user" sh -c 'command -v mpv >/dev/null 2>&1'; then
        echo "[!] mpv is not installed in the container. Install it first:"
        echo "    lfa shell -i $LFA_CODEC_INSTANCE --user"
        echo "    sudo apt install mpv"
        return 1
    fi
    lfa_codec_guest_run "$_user" bash -lc '
        . /usr/local/lib/lfa-codec/env.sh
        exec mpv --hwdec=vaapi-copy --vo=x11 "$@"
    ' _ "$_file" "$@"
}

lfa_codec_env() {
    lfa_codec_state_load || {
        echo "[!] Install the bridge first: lfa codec install -i NAME" >&2
        return 1
    }
    cat <<EOF
Run these inside the container (they are also in $LFA_CODEC_GUEST_ENV):

  export LIBVA_DRIVER_NAME=$LFA_CODEC_DRIVER_NAME
  export LIBVA_DRIVERS_PATH=$LFA_CODEC_GUEST_DRIVER_DIR
  export DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock
  export DMD_WANT_SHM=1
  export DISPLAY="\${DISPLAY:-:1}"
EOF
}

# shellcheck disable=SC2034  # CLI_INSTANCE is read by select_installed_instance
lfa_codec_install() {
    local _force=0 _no_start=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance) CLI_INSTANCE="${2:-}"; shift 2 ;;
            --force) _force=1; shift ;;
            --no-start) _no_start=1; shift ;;
            -h|--help) lfa_cli_codec --help; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    select_installed_instance || return 1
    [ -n "${INSTANCE_NAME:-}" ] || return 1
    local _src _user
    _src="$(lfa_codec_source_dir)"
    if [ ! -f "$_src/daemon/termux-va.c" ] || [ ! -f "$_src/vaapi/Makefile" ]; then
        echo "[!] codec sources are missing under $_src." >&2
        echo "    Re-run the installer or update the runtime copy." >&2
        return 1
    fi
    if [ "$_force" != "1" ] && lfa_codec_state_load && [ "$LFA_CODEC_INSTALLED" = "1" ]; then
        echo "The codec bridge is already installed for ${LFA_CODEC_INSTANCE:-$INSTANCE_NAME}."
        echo "Use --force to rebuild it."
        return 0
    fi
    command -v proot-distro >/dev/null 2>&1 || {
        echo "[!] proot-distro is not available." >&2
        return 1
    }
    LFA_CODEC_INSTANCE="$INSTANCE_NAME"
    _user="$(lfa_codec_guest_user)"
    [ -n "$_user" ] || _user="user"
    LFA_CODEC_USER="$_user"
    echo "Installing the codec bridge for $LFA_CODEC_INSTANCE (user $_user)."
    # A rebuild must not leave the old daemon serving the old binary.
    lfa_codec_stop >/dev/null 2>&1 || true
    lfa_codec_build_daemon "$_src" || return 1
    lfa_codec_guest_install_pkgs || {
        echo "[!] Could not install the container build packages." >&2
        return 1
    }
    lfa_codec_build_driver "$_src" || return 1
    lfa_codec_write_guest_env || return 1
    mkdir -p "$LFA_CODEC_STATE_DIR" || return 1
    {
        echo "installed=1"
        echo "instance=$LFA_CODEC_INSTANCE"
        echo "user=$_user"
        echo "pid="
        echo "driver=$LFA_CODEC_DRIVER_NAME"
    } > "$LFA_CODEC_STATE"
    if [ -f "$(dirname "$_src")/lib/lfa-codec.sh" ]; then
        cp -f "$(dirname "$_src")/lib/lfa-codec.sh" "$PREFIX/bin/lfa-codec.sh" 2>/dev/null || true
        chmod +x "$PREFIX/bin/lfa-codec.sh" 2>/dev/null || true
    fi
    lfa_codec_patch_launchers
    echo "[ok] Installed for $LFA_CODEC_INSTANCE."
    echo "     daemon: $LFA_CODEC_DAEMON"
    echo "     driver: $LFA_CODEC_GUEST_DRIVER_DIR/${LFA_CODEC_DRIVER_NAME}_drv_video.so"
    if [ "$_no_start" != "1" ]; then
        lfa_codec_start || true
    fi
    echo
    echo "Next:"
    echo "  lfa codec test"
    echo "  lfa codec play /path/to/video.mp4"
}

lfa_codec_usage() {
    cat <<'HELP'
Hardware video decode with Android MediaCodec

Usage: lfa codec <command> [options]

  install [--force] [--no-start]   build and install the daemon and VA-API driver
  status                           show daemon, socket, and driver state
  start                            start the MediaCodec daemon
  stop                             stop the MediaCodec daemon
  doctor                           check the whole bridge
  test [FILE]                      decode a file (or a small sample) and compare
                                   the hardware result with software decode
  play FILE [mpv options]          play a file with mpv --hwdec=vaapi-copy
  env                              print the environment for the container
  run -- COMMAND...                run a command in the container with that
                                   environment

Options:
  -i, --instance NAME              select the distribution (default: the only one)

Examples:
  lfa codec install -i ubuntu
  lfa codec doctor
  lfa codec play ~/Videos/sample.mp4
  lfa codec run -- ffmpeg -hwaccel vaapi -vaapi_device :1 -i in.mp4 -f null -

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
        install) lfa_codec_install "$@" ;;
        status|st) lfa_codec_status ;;
        start|up) lfa_codec_start ;;
        stop|down) lfa_codec_stop ;;
        doctor|check) lfa_codec_doctor ;;
        test) lfa_codec_test "$@" ;;
        play) lfa_codec_play "$@" ;;
        env) lfa_codec_env ;;
        run)
            if [ "${1:-}" = "--" ]; then
                shift
            fi
            [ $# -gt 0 ] || { echo "Usage: lfa codec run -- COMMAND..." >&2; return 2; }
            lfa_codec_state_load || { echo "[!] Install the bridge first." >&2; return 1; }
            lfa_codec_start >/dev/null || return 1
            local _user="${LFA_CODEC_USER:-}"
            [ -n "$_user" ] || _user="$(lfa_codec_guest_user)"
            [ -n "$_user" ] || _user="user"
            lfa_codec_guest_run "$_user" bash -lc '
                . /usr/local/lib/lfa-codec/env.sh
                exec "$@"
            ' _ "$@" ;;
        help|-h|--help) lfa_codec_usage ;;
        *) echo "Unknown codec command: $_cmd" >&2; lfa_codec_usage >&2; return 2 ;;
    esac
}
