#!/bin/bash
# Android camera bridge for `lfa camera`.
#
# Two access paths are provided:
#
#   * `lfa camera info|photo|torch` uses Termux:API directly for still
#     pictures, camera metadata, and the LED torch.
#
#   * `lfa camera start|enable` starts scrcpy's camera source, decodes its
#     recording with ffmpeg, and publishes the frames through a userspace
#     V4L2 shim.  A guest sees a normal
#     /dev/video0 plus the sysfs entries udev expects, so applications that
#     read V4L2 (browsers, meeting clients, ffmpeg, GStreamer, OpenCV) can use
#     the phone camera without a kernel module.
#
# Android does not expose its cameras as kernel V4L2 nodes, and proot cannot
# create a real character device.  The shim is honest about that: it is a
# userspace device, not a kernel driver, and it uses MMAP streaming.

LFA_CAMERA_MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if [ -z "${LFA_DIR:-}" ] && [ -n "$LFA_CAMERA_MODULE_DIR" ] && [ -d "$LFA_CAMERA_MODULE_DIR/../lib/prebuilt" ]; then
    LFA_DIR="$(cd "$LFA_CAMERA_MODULE_DIR/.." && pwd)"
fi
LFA_CAMERA_DIR="${LFA_CAMERA_DIR:-$PREFIX/tmp/lfa-camera}"
LFA_CAMERA_SHM="${LFA_CAMERA_SHM:-$LFA_CAMERA_DIR/v4l2.shm}"
LFA_CAMERA_SYSFS="${LFA_CAMERA_FAKE_SYSFS:-$LFA_CAMERA_DIR/sysfs}"
LFA_CAMERA_FAKEDEV="${LFA_CAMERA_FAKE_DEV:-$LFA_CAMERA_DIR/fake-dev}"
LFA_CAMERA_PID="$LFA_CAMERA_DIR/server.pid"
LFA_CAMERA_LOG="$LFA_CAMERA_DIR/server.log"
LFA_CAMERA_CONF="$HOME/.config/linux-for-android/camera.conf"
LFA_CAMERA_PRELOAD="/usr/local/lib/liblfa-camera-v4l2.so"
LFA_CAMERA_MARKER="/usr/local/lib/liblfa-camera-v4l2.lfa"

lfa_camera_usage() {
    cat <<'CAMERAHELP'
Usage: lfa camera <command> [options]

  info | list [--json] [-c ID]       list cameras and largest JPEG size
  photo [OUT] [-c ID] [--open] [--json]
                                     capture a still JPEG through Termux:API
  torch [on|off|toggle|status]       control the LED torch

  start [--camera back|front|ID] [--size WxH] [--fps N] [--torch]
                                     start the /dev/video0 camera stream
  stop                               stop the camera stream
  status [-i NAME] [--json]          show adb, scrcpy, shim, server, guests
  doctor [-i NAME]                   diagnose the camera stack

  enable | en [-i NAME] [--no-start] [--camera back|front|ID] [--size WxH]
                                     install the guest V4L2 shim and start
  disable | dis [-i NAME] [--stop]   remove the guest shim (and stop server)
  serve start|stop|status            aliases for start, stop, status

  help | -h                          show this help

How applications see the camera:
  /dev/video0                       V4L2 capture, YUYV/NV12/YUV420/RGB
  /sys/class/video4linux/video0     name, index, dev, uevent for udev

The stream comes from `scrcpy --video-source=camera --record=FIFO`; ffmpeg
decodes it to raw YUV420P and a small pump publishes frames in shared memory.
(Termux's scrcpy is built without --v4l2-sink, so --record is the live path.)  The guest shim is loaded via
/etc/ld.so.preload; restart applications after `enable`.  There is still no
kernel /dev/video* node, no v4l2loopback module, and no raw camera sensor
access: this is a userspace V4L2 device for normal camera consumers.

The stream needs a paired adb connection to the phone itself (Wireless
debugging, `lfa adb pair`), `scrcpy`, and `ffmpeg`.  `lfa camera doctor`
checks all three.  Still photos and torch work without adb.
CAMERAHELP
}

lfa_camera_error() {
    echo "[!] $*" >&2
}

lfa_camera_have() {
    command -v "$1" >/dev/null 2>&1
}

lfa_camera_timeout() {  # seconds command...
    local _s="$1"; shift
    if lfa_camera_have timeout; then
        timeout "$_s" "$@"
    else
        "$@"
    fi
}

lfa_camera_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_camera_guest_path() {  # $1 = host path
    local _p="${1:-}" _base="$PREFIX/tmp"
    case "$_p" in
        "$_base"/*) printf '/tmp/%s\n' "${_p#"$_base"/}" ;;
        *) printf '%s\n' "$_p" ;;
    esac
}

lfa_camera_state_get() {
    [ -r "$LFA_CAMERA_CONF" ] || return 1
    sed -n "s/^${1}=\"\\(.*\\)\"$/\\1/p" "$LFA_CAMERA_CONF" 2>/dev/null | tail -n1
}

lfa_camera_state_set() {
    local _k="$1" _v="$2"
    mkdir -p "$(dirname "$LFA_CAMERA_CONF")" 2>/dev/null || true
    if grep -q "^${_k}=" "$LFA_CAMERA_CONF" 2>/dev/null; then
        sed -i "s|^${_k}=.*|${_k}=\"${_v}\"|" "$LFA_CAMERA_CONF"
    else
        printf '%s="%s"\n' "$_k" "$_v" >> "$LFA_CAMERA_CONF"
    fi
}

lfa_camera_instances() {
    if declare -F lfa_instances >/dev/null 2>&1; then
        lfa_instances
        return
    fi
    {
        ls -1 "$PREFIX/var/lib/proot-distro/containers" 2>/dev/null || true
        ls -1 "$PREFIX/var/lib/proot-distro/installed-rootfs" 2>/dev/null || true
    } | sort -u
}

lfa_camera_rootfs() {  # $1 = instance
    local _id="$1" _base
    if declare -F pd_rootfs >/dev/null 2>&1; then
        pd_rootfs "$_id" 2>/dev/null && return 0
    fi
    for _base in \
        "$PREFIX/var/lib/proot-distro/containers" \
        "$PREFIX/var/lib/proot-distro/installed-rootfs"; do
        if [ -d "$_base/$_id/rootfs" ]; then
            printf '%s\n' "$_base/$_id/rootfs"
            return 0
        fi
        if [ -d "$_base/$_id" ] && [ -e "$_base/$_id/etc" ]; then
            printf '%s\n' "$_base/$_id"
            return 0
        fi
    done
    return 1
}

lfa_camera_arch() {  # $1 = rootfs
    local _root="$1" _d
    for _d in "$_root"/lib/*-linux-gnu* "$_root"/usr/lib/*-linux-gnu*; do
        [ -e "$_d" ] || continue
        case "$_d" in
            *aarch64*) echo aarch64; return 0 ;;
            *x86_64*) echo x86_64; return 0 ;;
            *arm-linux*) echo arm; return 0 ;;
            *i386*) echo i386; return 0 ;;
        esac
    done
    case "$(uname -m)" in
        aarch64|arm64) echo aarch64 ;;
        armv7l|armv8l) echo arm ;;
        x86_64|amd64) echo x86_64 ;;
        *) uname -m ;;
    esac
}

lfa_camera_tree_prepare() {
    mkdir -p "$LFA_CAMERA_DIR" "$LFA_CAMERA_SYSFS/video0" \
        "$LFA_CAMERA_SYSFS/devices/lfa-camera/video0" \
        "$LFA_CAMERA_SYSFS/dev-char/81:0" \
        "$LFA_CAMERA_FAKEDEV" 2>/dev/null || {
        lfa_camera_error "Cannot create $LFA_CAMERA_DIR"
        return 1
    }

    printf 'Android Camera (LFA)\n' > "$LFA_CAMERA_SYSFS/video0/name"
    printf '0\n' > "$LFA_CAMERA_SYSFS/video0/index"
    printf '81:0\n' > "$LFA_CAMERA_SYSFS/video0/dev"
    {
        printf 'MAJOR=81\n'
        printf 'MINOR=0\n'
        printf 'DEVNAME=video0\n'
        printf 'DEVTYPE=video4linux\n'
    } > "$LFA_CAMERA_SYSFS/video0/uevent"

    cp -f "$LFA_CAMERA_SYSFS/video0/name" \
        "$LFA_CAMERA_SYSFS/devices/lfa-camera/video0/name" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/index" \
        "$LFA_CAMERA_SYSFS/devices/lfa-camera/video0/index" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/dev" \
        "$LFA_CAMERA_SYSFS/devices/lfa-camera/video0/dev" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/uevent" \
        "$LFA_CAMERA_SYSFS/devices/lfa-camera/video0/uevent" 2>/dev/null || true

    cp -f "$LFA_CAMERA_SYSFS/video0/name" \
        "$LFA_CAMERA_SYSFS/dev-char/81:0/name" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/index" \
        "$LFA_CAMERA_SYSFS/dev-char/81:0/index" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/dev" \
        "$LFA_CAMERA_SYSFS/dev-char/81:0/dev" 2>/dev/null || true
    cp -f "$LFA_CAMERA_SYSFS/video0/uevent" \
        "$LFA_CAMERA_SYSFS/dev-char/81:0/uevent" 2>/dev/null || true

    # readdir("/dev") is served from this directory.  The entries are names
    # only; opens of /dev/null and friends still go to the real Android /dev.
    : > "$LFA_CAMERA_FAKEDEV/video0"
    for _n in null zero full random urandom tty ptmx shm mqueue binder ashmem \
              bus dri snd input usb-ffs dma_heap kgsl ion ttyUSB0; do
        ln -sfn "/dev/$_n" "$LFA_CAMERA_FAKEDEV/$_n" 2>/dev/null || true
    done
    ln -sfn /proc/self/fd "$LFA_CAMERA_FAKEDEV/fd" 2>/dev/null || true
    ln -sfn /dev/pts "$LFA_CAMERA_FAKEDEV/pts" 2>/dev/null || true
    ln -sfn /proc/self/fd/0 "$LFA_CAMERA_FAKEDEV/stdin" 2>/dev/null || true
    ln -sfn /proc/self/fd/1 "$LFA_CAMERA_FAKEDEV/stdout" 2>/dev/null || true
    ln -sfn /proc/self/fd/2 "$LFA_CAMERA_FAKEDEV/stderr" 2>/dev/null || true
    return 0
}

lfa_camera_host_libc() {
    if [ -n "${TERMUX_VERSION:-}" ] || [ "$(uname -o 2>/dev/null)" = "Android" ]; then
        echo bionic
    else
        echo glibc
    fi
}

lfa_camera_sink_so() {
    local _libc _arch _src="$PREFIX/bin/lfa-camera-v4l2.c"
    local _so _pre
    _libc="$(lfa_camera_host_libc)"
    _arch="$(uname -m)"
    case "$_arch" in
        arm64) _arch=aarch64 ;;
        amd64) _arch=x86_64 ;;
    esac
    _so="$PREFIX/bin/lfa-camera-v4l2-$_libc.so"
    _pre="$LFA_DIR/lib/prebuilt/lfa-camera-v4l2-$_arch-$_libc.so"
    if [ -n "${LFA_CAMERA_SINK_SO:-}" ] && [ -s "$LFA_CAMERA_SINK_SO" ]; then
        printf '%s\n' "$LFA_CAMERA_SINK_SO"
        return 0
    fi
    if [ ! -f "$_src" ] && [ -f "$LFA_DIR/lib/lfa-camera-v4l2.c" ]; then
        _src="$LFA_DIR/lib/lfa-camera-v4l2.c"
    fi
    if [ -s "$_so" ] && { [ ! -f "$_src" ] || [ "$_so" -nt "$_src" ]; }; then
        printf '%s\n' "$_so"
        return 0
    fi
    if [ -f "$_src" ] && lfa_camera_have clang; then
        mkdir -p "$PREFIX/bin" 2>/dev/null || true
        if clang -shared -fPIC -O2 -o "$_so" "$_src" >/dev/null 2>&1; then
            printf '%s\n' "$_so"
            return 0
        fi
    fi
    if [ -s "$_pre" ]; then
        mkdir -p "$PREFIX/bin" 2>/dev/null || true
        cp -f "$_pre" "$_so" 2>/dev/null || true
        if [ -s "$_so" ]; then
            printf '%s\n' "$_so"
            return 0
        fi
    fi
    lfa_camera_error "Camera V4L2 shim is not available (need clang or lib/prebuilt)."
    return 1
}

lfa_camera_pump_bin() {
    # The pump turns ffmpeg's raw YUV stream into the shared frame ring.  It
    # is a tiny standalone binary; Termux's scrcpy cannot write V4L2 itself,
    # so this is the piece that makes --record -> /dev/video0 work.
    local _src="$PREFIX/bin/lfa-camera-pump.c" _bin="$PREFIX/bin/lfa-camera-pump"
    local _arch _pre
    _arch="$(uname -m)"
    case "$_arch" in
        arm64) _arch=aarch64 ;;
        amd64) _arch=x86_64 ;;
    esac
    _pre="$LFA_DIR/lib/prebuilt/lfa-camera-pump-$_arch-$(lfa_camera_host_libc)"
    if [ -n "${LFA_CAMERA_PUMP:-}" ] && [ -x "$LFA_CAMERA_PUMP" ]; then
        printf '%s\n' "$LFA_CAMERA_PUMP"
        return 0
    fi
    if [ ! -f "$_src" ] && [ -f "$LFA_DIR/lib/lfa-camera-pump.c" ]; then
        _src="$LFA_DIR/lib/lfa-camera-pump.c"
    fi
    if [ -x "$_bin" ] && { [ ! -f "$_src" ] || [ "$_bin" -nt "$_src" ]; }; then
        printf '%s\n' "$_bin"
        return 0
    fi
    if [ -f "$_src" ] && lfa_camera_have clang; then
        mkdir -p "$PREFIX/bin" 2>/dev/null || true
        if clang -O2 -o "$_bin" "$_src" >/dev/null 2>&1; then
            printf '%s\n' "$_bin"
            return 0
        fi
    fi
    if [ -x "$_pre" ]; then
        mkdir -p "$PREFIX/bin" 2>/dev/null || true
        cp -f "$_pre" "$_bin" 2>/dev/null || true
        chmod 755 "$_bin" 2>/dev/null || true
        if [ -x "$_bin" ]; then
            printf '%s\n' "$_bin"
            return 0
        fi
    fi
    lfa_camera_error "Camera frame pump is not available (need clang or lib/prebuilt)."
    return 1
}

lfa_camera_guest_so() {  # $1 = instance, $2 = rootfs
    local _id="$1" _root="$2" _arch _pre _dst="/usr/local/lib/liblfa-camera-v4l2.so"
    local _marker="$LFA_CAMERA_MARKER"
    local _tmp="$PREFIX/tmp/lfa-camera/lfa-camera-v4l2.c"

    if [ -e "$_root$_dst" ] && [ ! -e "$_root$_marker" ]; then
        lfa_camera_error "Keeping existing non-LFA file: $_dst"
        return 1
    fi

    if [ -n "${LFA_CAMERA_GUEST_SO:-}" ] && [ -s "$LFA_CAMERA_GUEST_SO" ]; then
        mkdir -p "$_root/usr/local/lib" 2>/dev/null || true
        cp -f "$LFA_CAMERA_GUEST_SO" "$_root$_dst" || return 1
        chmod 755 "$_root$_dst" 2>/dev/null || true
        printf 'lfa-camera-v4l2 %s\n' "$LFA_VERSION" > "$_root$_marker"
        return 0
    fi

    _arch="$(lfa_camera_arch "$_root")"
    _pre="$LFA_DIR/lib/prebuilt/lfa-camera-v4l2-$_arch-glibc.so"
    mkdir -p "$_root/usr/local/lib" 2>/dev/null || true
    if [ -s "$_pre" ]; then
        cp -f "$_pre" "$_root$_dst" || return 1
    else
        # Fall back to the guest compiler.  Shared /tmp is available because
        # every LFA login uses --shared-tmp.
        mkdir -p "$PREFIX/tmp/lfa-camera" 2>/dev/null || true
        cp -f "$LFA_DIR/lib/lfa-camera-v4l2.c" "$_tmp" 2>/dev/null || true
        # shellcheck disable=SC2046  # pd_login_flags is a word list
        if ! proot-distro login $(pd_login_flags "$_id" 2>/dev/null || true) "$_id" --shared-tmp -- sh -c \
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; command -v gcc >/dev/null 2>&1 && gcc -shared -fPIC -O2 -o /usr/local/lib/liblfa-camera-v4l2.so /tmp/lfa-camera/lfa-camera-v4l2.c" \
            >/dev/null 2>&1; then
            lfa_camera_error "No prebuilt camera shim for $_arch and gcc is missing in $_id."
            return 1
        fi
    fi
    chmod 755 "$_root$_dst" 2>/dev/null || true
    printf 'lfa-camera-v4l2 %s\n' "$LFA_VERSION" > "$_root$_marker"
    return 0
}

lfa_camera_preload_add() {  # $1 = rootfs
    local _root="$1" _file="$1/etc/ld.so.preload"
    mkdir -p "$_root/etc" 2>/dev/null || true
    touch "$_file" 2>/dev/null || return 1
    if ! grep -qxF "$LFA_CAMERA_PRELOAD" "$_file" 2>/dev/null; then
        printf '%s\n' "$LFA_CAMERA_PRELOAD" >> "$_file"
    fi
    return 0
}

lfa_camera_preload_remove() {  # $1 = rootfs
    local _root="$1" _file="$1/etc/ld.so.preload" _tmp
    [ -f "$_file" ] || return 0
    grep -qxF "$LFA_CAMERA_PRELOAD" "$_file" 2>/dev/null || return 0
    _tmp="$_file.lfa-tmp.$$"
    grep -vxF "$LFA_CAMERA_PRELOAD" "$_file" > "$_tmp" 2>/dev/null || true
    if [ -s "$_tmp" ]; then
        mv -f "$_tmp" "$_file"
    else
        rm -f "$_tmp" "$_file" 2>/dev/null || true
    fi
    return 0
}

lfa_camera_preload_has() {  # $1 = rootfs
    [ -r "$1/etc/ld.so.preload" ] && \
        grep -qxF "$LFA_CAMERA_PRELOAD" "$1/etc/ld.so.preload" 2>/dev/null
}

lfa_camera_server_pid() {
    local _pid
    [ -r "$LFA_CAMERA_PID" ] || return 1
    _pid="$(tr -dc '0-9' < "$LFA_CAMERA_PID" 2>/dev/null | head -c 12)"
    case "$_pid" in ''|0) return 1 ;; esac
    kill -0 "$_pid" 2>/dev/null || return 1
    printf '%s\n' "$_pid"
}

lfa_camera_server_running() {
    lfa_camera_server_pid >/dev/null 2>&1
}

lfa_camera_shm_values() {
    local _f="$LFA_CAMERA_SHM"
    [ -s "$_f" ] || return 1
    # magic, width, height, fps numerator, fps denominator, sequence, active
    od -An -tu4 -j 0 -N 4 "$_f" 2>/dev/null | tr -d ' \n'
    printf ' '
    od -An -tu4 -j 8 -N 8 "$_f" 2>/dev/null | tr -s ' ' | tr -d '\n'
    printf ' '
    od -An -tu4 -j 40 -N 8 "$_f" 2>/dev/null | tr -s ' ' | tr -d '\n'
    printf ' '
    od -An -tu4 -j 48 -N 8 "$_f" 2>/dev/null | tr -s ' ' | tr -d '\n'
    printf '\n'
}

lfa_camera_adb_bin() {
    if [ -x "$PREFIX/bin/adb" ]; then
        printf '%s\n' "$PREFIX/bin/adb"
    elif lfa_camera_have adb; then
        command -v adb
    else
        return 1
    fi
}

lfa_camera_adb_device() {
    local _adb _serial
    _adb="$(lfa_camera_adb_bin)" || return 1
    "$_adb" start-server >/dev/null 2>&1 || true
    _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
    if [ -z "$_serial" ] && declare -F lfa_adb_reconnect >/dev/null 2>&1; then
        lfa_adb_reconnect >/dev/null 2>&1 || true
        _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
    fi
    if [ -z "$_serial" ]; then
        local _host _port _serial_cfg
        if [ -r "$HOME/.config/lfa/adb.conf" ]; then
            _host="$(sed -n 's/^ADB_HOST="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" | tail -n1)"
            _port="$(sed -n 's/^ADB_PORT="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" | tail -n1)"
            _serial_cfg="$(sed -n 's/^ADB_SERIAL="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" | tail -n1)"
            [ -n "$_host" ] || _host=127.0.0.1
            if [ -n "$_port" ]; then
                "$_adb" connect "$_host:$_port" >/dev/null 2>&1 || true
            elif [ -n "$_serial_cfg" ]; then
                "$_adb" connect "$_serial_cfg" >/dev/null 2>&1 || true
            fi
            _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
        fi
    fi
    [ -n "$_serial" ] || return 1
    printf '%s\n' "$_serial"
}

lfa_camera_stop() {
    local _pid _i _grouped=0
    # Tell readers to stop waiting even if the pipeline dies before the pump
    # can clear the flag gracefully.  active is at byte offset 52.
    if [ -s "$LFA_CAMERA_SHM" ]; then
        printf '\000\000\000\000' | dd of="$LFA_CAMERA_SHM" bs=1 seek=52 \
            conv=notrunc count=4 2>/dev/null || true
    fi
    [ -f "$LFA_CAMERA_DIR/grouped" ] && _grouped=1
    if _pid="$(lfa_camera_server_pid 2>/dev/null)"; then
        if [ "$_grouped" = "1" ]; then
            kill -TERM -- "-$_pid" 2>/dev/null || kill -TERM "$_pid" 2>/dev/null || true
        else
            kill -TERM "$_pid" 2>/dev/null || true
        fi
        _i=0
        while kill -0 "$_pid" 2>/dev/null && [ "$_i" -lt 50 ]; do
            sleep 0.1
            _i=$((_i + 1))
        done
        if kill -0 "$_pid" 2>/dev/null; then
            if [ "$_grouped" = "1" ]; then
                kill -KILL -- "-$_pid" 2>/dev/null || kill -KILL "$_pid" 2>/dev/null || true
            else
                kill -KILL "$_pid" 2>/dev/null || true
            fi
        fi
        echo "Camera server stopped (pid $_pid)."
    else
        echo "Camera server is not running."
    fi
    rm -f "$LFA_CAMERA_PID" "$LFA_CAMERA_SHM" "$LFA_CAMERA_DIR/stream.fifo" \
        "$LFA_CAMERA_DIR/grouped" 2>/dev/null || true
    return 0
}

lfa_camera_start() {
    local _camera="back" _size="1280x720" _fps="30" _torch=0
    local _adb _serial _scrcpy _pump _pid _i _magic _seq _logtail
    local _camarg _torcharg="" _w _h _fifo _run _rc

    while [ $# -gt 0 ]; do
        case "$1" in
            -c|--camera)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _camera="$2"; shift 2 ;;
            -s|--size)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _size="$2"; shift 2 ;;
            --fps)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _fps="$2"; shift 2 ;;
            --torch) _torch=1; shift ;;
            -h|--help) lfa_camera_usage; return 0 ;;
            *) lfa_camera_error "Unknown start option: $1"; return 2 ;;
        esac
    done
    case "$_size" in
        [0-9]*x[0-9]*) ;;
        *) lfa_camera_error "Camera size must look like 1280x720."; return 2 ;;
    esac
    _w="${_size%x*}"
    _h="${_size#*x}"
    case "$_w$_h" in
        ''|*[!0-9]*) lfa_camera_error "Camera size must look like 1280x720."; return 2 ;;
    esac
    if [ $((_w % 2)) -ne 0 ] || [ $((_h % 2)) -ne 0 ]; then
        lfa_camera_error "Camera width and height must be even."
        return 2
    fi
    case "$_fps" in
        ''|*[!0-9]*) lfa_camera_error "Camera fps must be a number."; return 2 ;;
    esac
    if lfa_camera_server_running; then
        _pid="$(lfa_camera_server_pid)"
        echo "Camera server already running (pid $_pid)."
        return 0
    fi
    lfa_camera_tree_prepare || return 1

    _scrcpy="$(command -v scrcpy 2>/dev/null || true)"
    if [ -z "$_scrcpy" ]; then
        lfa_camera_error "scrcpy is not installed. In Termux run: pkg install scrcpy"
        return 1
    fi
    if ! lfa_camera_have ffmpeg; then
        lfa_camera_error "ffmpeg is not installed. In Termux run: pkg install ffmpeg"
        return 1
    fi
    _pump="$(lfa_camera_pump_bin)" || return 1
    if ! _serial="$(lfa_camera_adb_device)"; then
        lfa_camera_error "No adb device. Enable Wireless debugging and pair once: lfa adb pair"
        lfa_camera_error "Then retry: lfa camera start"
        return 1
    fi

    case "$_camera" in
        back|rear) _camarg="--camera-facing=back" ;;
        front|selfie) _camarg="--camera-facing=front" ;;
        external) _camarg="--camera-facing=external" ;;
        ''|*[!0-9]*) lfa_camera_error "Camera must be back, front, external, or an id from 'lfa camera info'."; return 2 ;;
        *) _camarg="--camera-id=$_camera" ;;
    esac
    [ "$_torch" = "1" ] && _torcharg="--camera-torch"

    mkdir -p "$LFA_CAMERA_DIR" 2>/dev/null || true
    rm -f "$LFA_CAMERA_SHM" "$LFA_CAMERA_PID" "$LFA_CAMERA_DIR/grouped" 2>/dev/null || true
    : > "$LFA_CAMERA_LOG" 2>/dev/null || true

    # Termux's scrcpy is built without --v4l2-sink.  The supported path is
    # scrcpy --record into a FIFO, ffmpeg decodes to raw YUV420P, and the
    # pump publishes frames in the shared ring.  --no-window avoids SDL and
    # lets this run over plain SSH; --no-control keeps it headless.
    _fifo="$LFA_CAMERA_DIR/stream.fifo"
    _run="$LFA_CAMERA_DIR/pipeline.sh"
    rm -f "$_fifo" 2>/dev/null || true
    if ! mkfifo "$_fifo" 2>/dev/null; then
        lfa_camera_error "Could not create the camera FIFO: $_fifo"
        return 1
    fi
    cat > "$_run" <<'LFA_CAMERA_RUNNER'
#!/bin/sh
# Generated by `lfa camera start`.  State stays in the caller's arguments so
# the script carries no configuration of its own.
fifo=$1; log=$2; shm=$3; w=$4; h=$5; fps=$6; pump=$7; scrcpy=$8
pidfile=$9; grouped=${10}
shift 10
# Record the real runner PID: setsid may fork, so the PID returned by the
# shell can be a short-lived parent.  The session leader is also our process
# group, which lets stop terminate scrcpy, ffmpeg, and the pump together.
pgid=$(cut -d ' ' -f5 "/proc/$$/stat" 2>/dev/null || true)
echo "$$" > "$pidfile"
if [ -n "$pgid" ] && [ "$pgid" = "$$" ]; then
    echo "$$" > "$grouped"
else
    rm -f "$grouped" 2>/dev/null || true
fi
sp=0
pp=0
cleanup() {
    trap - TERM INT HUP
    [ "$pp" -gt 0 ] && kill "$pp" 2>/dev/null
    [ "$sp" -gt 0 ] && kill "$sp" 2>/dev/null
    exit 0
}
trap cleanup TERM INT HUP
"$scrcpy" "$@" --record="$fifo" >"$log" 2>&1 &
sp=$!
# ffmpeg reads scrcpy's Matroska stream and writes exact-size YUV420P.
ffmpeg -hide_banner -loglevel warning -fflags nobuffer -f matroska -i "$fifo" \
    -an -vf "scale=$w:$h" -pix_fmt yuv420p -f rawvideo - 2>>"$log" | \
    "$pump" --width "$w" --height "$h" --fps "$fps" --shm "$shm" 2>>"$log" &
pp=$!
# Wait for the pump: it only exits when ffmpeg sees EOF or fails.
wait "$pp"
kill "$sp" 2>/dev/null
wait "$sp" 2>/dev/null
exit 0
LFA_CAMERA_RUNNER
    chmod 755 "$_run" 2>/dev/null || true

    if lfa_camera_have setsid; then
        setsid sh "$_run" "$_fifo" "$LFA_CAMERA_LOG" "$LFA_CAMERA_SHM" \
            "$_w" "$_h" "$_fps" "$_pump" "$_scrcpy" \
            "$LFA_CAMERA_PID" "$LFA_CAMERA_DIR/grouped" \
            --serial "$_serial" --video-source=camera "$_camarg" \
            --camera-size="$_size" --camera-fps="$_fps" $_torcharg \
            --record-format=mkv --no-window --no-audio --no-control \
            >/dev/null 2>&1 &
    else
        sh "$_run" "$_fifo" "$LFA_CAMERA_LOG" "$LFA_CAMERA_SHM" \
            "$_w" "$_h" "$_fps" "$_pump" "$_scrcpy" \
            "$LFA_CAMERA_PID" "$LFA_CAMERA_DIR/grouped" \
            --serial "$_serial" --video-source=camera "$_camarg" \
            --camera-size="$_size" --camera-fps="$_fps" $_torcharg \
            --record-format=mkv --no-window --no-audio --no-control \
            >/dev/null 2>&1 &
    fi
    _i=0
    while [ ! -s "$LFA_CAMERA_PID" ] && [ "$_i" -lt 40 ]; do
        sleep 0.05
        _i=$((_i + 1))
    done
    _pid="$(lfa_camera_server_pid 2>/dev/null || true)"

    _i=0
    while [ "$_i" -lt 160 ]; do
        if [ -s "$LFA_CAMERA_SHM" ]; then
            _magic="$(od -An -tx4 -N4 "$LFA_CAMERA_SHM" 2>/dev/null | tr -d ' \n')"
            _seq="$(od -An -tu4 -j 48 -N4 "$LFA_CAMERA_SHM" 2>/dev/null | tr -d ' \n')"
            if [ "$_magic" = "4c464156" ] && [ "${_seq:-0}" -gt 0 ] 2>/dev/null; then
                break
            fi
        fi
        if [ -n "$_pid" ] && ! kill -0 "$_pid" 2>/dev/null; then
            break
        fi
        sleep 0.25
        _i=$((_i + 1))
    done
    _magic=""
    _seq=0
    if [ -s "$LFA_CAMERA_SHM" ]; then
        _magic="$(od -An -tx4 -N4 "$LFA_CAMERA_SHM" 2>/dev/null | tr -d ' \n')"
        _seq="$(od -An -tu4 -j 48 -N4 "$LFA_CAMERA_SHM" 2>/dev/null | tr -d ' \n')"
    fi
    if [ "$_magic" != "4c464156" ] || [ "${_seq:-0}" -le 0 ] 2>/dev/null; then
        _logtail="$(tail -n 8 "$LFA_CAMERA_LOG" 2>/dev/null | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
        lfa_camera_error "Camera server did not publish frames."
        [ -n "$_logtail" ] && lfa_camera_error "pipeline: $_logtail"
        lfa_camera_stop >/dev/null 2>&1 || true
        return 1
    fi
    lfa_camera_state_set CAMERA_ID "$_camera"
    lfa_camera_state_set CAMERA_SIZE "$_size"
    lfa_camera_state_set CAMERA_FPS "$_fps"
    echo "Camera server started (pid $_pid, camera $_camera, $_size @ ${_fps}fps)."
    echo "Guest device: /dev/video0 (shared frames: $LFA_CAMERA_SHM)"
    return 0
}

lfa_camera_status() {
    local _json=0 _inst="" _root _enabled _pid _vals _list=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) _json=1; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            *) lfa_camera_error "Unknown status option: $1"; return 2 ;;
        esac
    done

    if [ "$_json" = "1" ]; then
        local _running=false _seq=0 _w=0 _h=0 _fps=0
        lfa_camera_server_running && _running=true
        if [ "$_running" = "true" ] && [ -s "$LFA_CAMERA_SHM" ]; then
            _vals="$(lfa_camera_shm_values 2>/dev/null || true)"
            _w="$(printf '%s' "$_vals" | awk '{print $2}')"
            _h="$(printf '%s' "$_vals" | awk '{print $3}')"
            _fps="$(printf '%s' "$_vals" | awk '{print $4}')"
            _seq="$(printf '%s' "$_vals" | awk '{print $6}')"
        fi
        printf '{"running":%s,"device":"/dev/video0","shm":"%s","width":%s,"height":%s,"fps":%s,"sequence":%s}\n' \
            "$_running" "$(lfa_camera_json_escape "$LFA_CAMERA_SHM")" \
            "${_w:-0}" "${_h:-0}" "${_fps:-0}" "${_seq:-0}"
        return 0
    fi

    echo "Android camera"
    echo "  camera-info:      $(lfa_camera_have termux-camera-info && echo available || echo missing)"
    echo "  camera-photo:     $(lfa_camera_have termux-camera-photo && echo available || echo missing)"
    echo "  torch:            $(lfa_camera_have termux-torch && echo available || echo missing)"
    echo "  scrcpy:           $(command -v scrcpy 2>/dev/null || echo missing)"
    echo "  ffmpeg:           $(command -v ffmpeg 2>/dev/null || echo missing)"
    echo "  frame pump:       $(lfa_camera_pump_bin 2>/dev/null || echo missing)"
    echo "  adb device:       $(lfa_camera_adb_device 2>/dev/null || echo none)"
    echo "  v4l2 shim:        $([ -n "$(lfa_camera_sink_so 2>/dev/null)" ] && echo available || echo missing)"
    if _pid="$(lfa_camera_server_pid 2>/dev/null)"; then
        echo "  camera server:    running (pid $_pid)"
    else
        echo "  camera server:    stopped"
    fi
    echo "  shared frames:    $LFA_CAMERA_SHM"
    echo "  fake sysfs:       $LFA_CAMERA_SYSFS"
    if lfa_camera_server_running && [ -s "$LFA_CAMERA_SHM" ]; then
        _vals="$(lfa_camera_shm_values 2>/dev/null || true)"
        echo "  stream:           $(printf '%s' "$_vals" | awk '{printf "%sx%s @ %s fps, seq %s", $2, $3, $4, $6}')"
    elif lfa_camera_server_running; then
        echo "  stream:           waiting for the first frame"
    else
        echo "  stream:           no frames (server stopped)"
    fi
    echo "  guest device:     /dev/video0 (V4L2 userspace shim)"
    echo "  honest limit:     userspace V4L2; no kernel /dev/video* node"

    if [ -n "$_inst" ]; then
        if _root="$(lfa_camera_rootfs "$_inst")"; then
            if lfa_camera_preload_has "$_root"; then
                echo "  guest $_inst:      enabled ($LFA_CAMERA_PRELOAD)"
            else
                echo "  guest $_inst:      not enabled (lfa camera enable -i $_inst)"
            fi
        else
            echo "  guest $_inst:      not installed"
        fi
    else
        _list=""
        for _i in $(lfa_camera_instances); do
            _root="$(lfa_camera_rootfs "$_i" 2>/dev/null || true)"
            [ -n "$_root" ] || continue
            if lfa_camera_preload_has "$_root"; then
                _list="$_list $_i"
            fi
        done
        echo "  enabled guests:   ${_list:-none}"
    fi
    return 0
}

lfa_camera_doctor() {
    local _rc=0 _inst="" _root _pump
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            *) lfa_camera_error "Unknown doctor option: $1"; return 2 ;;
        esac
    done
    echo "Camera doctor"
    if lfa_camera_have termux-camera-info; then
        echo "  [ok] termux-api client is installed"
    else
        echo "  [!]  termux-api client missing: pkg install termux-api"; _rc=1
    fi
    if command -v scrcpy >/dev/null 2>&1; then
        echo "  [ok] scrcpy: $(command -v scrcpy)"
    else
        echo "  [!]  scrcpy missing: pkg install scrcpy"; _rc=1
    fi
    if command -v ffmpeg >/dev/null 2>&1; then
        echo "  [ok] ffmpeg: $(command -v ffmpeg)"
    else
        echo "  [!]  ffmpeg missing: pkg install ffmpeg"; _rc=1
    fi
    if _pump="$(lfa_camera_pump_bin 2>/dev/null)"; then
        echo "  [ok] frame pump: $_pump"
    else
        echo "  [!]  frame pump missing (clang and lib/prebuilt)"; _rc=1
    fi
    if lfa_camera_sink_so >/dev/null 2>&1; then
        echo "  [ok] V4L2 shim can be built"
    else
        echo "  [!]  V4L2 shim missing (clang and lib/prebuilt)"; _rc=1
    fi
    if _serial="$(lfa_camera_adb_device 2>/dev/null)"; then
        echo "  [ok] adb device: $_serial"
    else
        echo "  [!]  no adb device: enable Wireless debugging and run lfa adb pair"; _rc=1
    fi
    if lfa_camera_server_running; then
        echo "  [ok] camera server: pid $(lfa_camera_server_pid)"
    else
        echo "  [i]  camera server is stopped: lfa camera start"
    fi
    if [ -n "$_inst" ]; then
        if _root="$(lfa_camera_rootfs "$_inst")"; then
            if lfa_camera_preload_has "$_root"; then
                echo "  [ok] $_inst loads $LFA_CAMERA_PRELOAD"
            else
                echo "  [!]  $_inst has no LFA camera preload: lfa camera enable -i $_inst"; _rc=1
            fi
        else
            echo "  [!]  no such instance: $_inst"; _rc=1
        fi
    fi
    return "$_rc"
}

lfa_camera_enable() {
    local _inst="" _start=1 _root _pass=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --no-start) _start=0; shift ;;
            -c|--camera|--size|-s|--fps)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _pass+=("$1" "$2"); shift 2 ;;
            --torch) _pass+=("$1"); shift ;;
            -h|--help) lfa_camera_usage; return 0 ;;
            *) lfa_camera_error "Unknown enable option: $1"; return 2 ;;
        esac
    done
    if [ -z "$_inst" ]; then
        lfa_camera_error "Usage: lfa camera enable -i NAME [--no-start]"
        return 2
    fi
    if ! _root="$(lfa_camera_rootfs "$_inst")"; then
        lfa_camera_error "No installed instance named '$_inst'."
        return 1
    fi
    lfa_camera_tree_prepare || return 1
    if ! lfa_camera_guest_so "$_inst" "$_root"; then
        return 1
    fi
    if ! lfa_camera_preload_add "$_root"; then
        lfa_camera_error "Could not update $_root/etc/ld.so.preload"
        return 1
    fi
    echo "Guest camera shim installed in $_inst: $LFA_CAMERA_PRELOAD"
    echo "Sysfs view: /sys/class/video4linux/video0"
    if [ "$_start" = "1" ]; then
        lfa_camera_start "${_pass[@]}" || return 1
    else
        echo "Start the stream with: lfa camera start"
    fi
    echo "Restart camera applications in $_inst so they load the shim."
    return 0
}

lfa_camera_disable() {
    local _inst="" _do_stop=0 _root _dst="/usr/local/lib/liblfa-camera-v4l2.so"
    local _marker="$LFA_CAMERA_MARKER" _removed="no"
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --stop) _do_stop=1; shift ;;
            -h|--help) lfa_camera_usage; return 0 ;;
            *) lfa_camera_error "Unknown disable option: $1"; return 2 ;;
        esac
    done
    if [ -z "$_inst" ]; then
        lfa_camera_error "Usage: lfa camera disable -i NAME [--stop]"
        return 2
    fi
    if ! _root="$(lfa_camera_rootfs "$_inst")"; then
        lfa_camera_error "No installed instance named '$_inst'."
        return 1
    fi
    lfa_camera_preload_remove "$_root"
    if [ -e "$_root$_marker" ]; then
        rm -f "$_root$_dst" "$_root$_marker" 2>/dev/null || true
        _removed="yes"
    elif [ -e "$_root$_dst" ]; then
        echo "Keeping existing non-LFA file: $_dst"
    fi
    if [ "$_do_stop" = "1" ]; then
        lfa_camera_stop
    fi
    echo "Camera bridge disabled (guest shim removed: $_removed)."
    return 0
}

lfa_camera_info_json() {
    lfa_camera_have termux-camera-info || {
        lfa_camera_error "termux-camera-info is not installed. In Termux run: pkg install termux-api"
        return 1
    }
    local _out
    _out="$(lfa_camera_timeout 12 termux-camera-info 2>/dev/null || true)"
    [ -n "$_out" ] || {
        lfa_camera_error "termux-camera-info returned no data (is the Termux:API app installed and awake?)"
        return 1
    }
    printf '%s\n' "$_out"
}

lfa_camera_info_text() {  # $1 = optional id filter; JSON on stdin
    local _json _want="${1:-}"
    _json="$(cat)"
    if lfa_camera_have python3; then
        printf '%s' "$_json" | python3 -c '
import json, sys
want = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
for cam in data:
    cid = str(cam.get("id", ""))
    if want and cid != want:
        continue
    facing = cam.get("facing") or "unknown"
    sizes = cam.get("jpeg_output_sizes") or []
    best = None
    for size in sizes:
        try:
            w, h = int(size.get("width", 0)), int(size.get("height", 0))
        except Exception:
            continue
        if w > 0 and h > 0 and (best is None or w * h > best[0] * best[1]):
            best = (w, h)
    size = "%dx%d" % best if best else "unknown"
    print("camera %s: %s, max JPEG %s" % (cid, facing, size))
' "$_want"
        return $?
    fi
    printf '%s\n' "$_json" | awk -v want="${_want}" '
    function flush() {
        if (id != "") {
            if (want == "" || id == want)
                printf "camera %s: %s, max JPEG %s\n", id,
                    (facing == "" ? "unknown" : facing),
                    (maxw == "" ? "unknown" : (maxw "x" maxh))
        }
        id = ""; facing = ""; maxw = ""; maxh = ""; maxarea = 0
        in_sizes = 0; width_seen = 0; curw = 0; curh = 0
    }
    /"id"[[:space:]]*:[[:space:]]*"/ {
        flush(); line = $0
        sub(/^.*"id"[[:space:]]*:[[:space:]]*"/, "", line); sub(/".*$/, "", line); id = line; next
    }
    /"facing"[[:space:]]*:[[:space:]]*"/ {
        line = $0; sub(/^.*"facing"[[:space:]]*:[[:space:]]*"/, "", line)
        sub(/".*$/, "", line); facing = line; next
    }
    /"jpeg_output_sizes"[[:space:]]*:/ { in_sizes = 1; width_seen = 0; next }
    in_sizes && (/"width"[[:space:]]*:/ || /"height"[[:space:]]*:/) {
        line = $0
        if (match(line, /"width"[[:space:]]*:[[:space:]]*[0-9]+/)) {
            wpart = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", wpart)
            curw = wpart + 0; width_seen = 1
        }
        if (match(line, /"height"[[:space:]]*:[[:space:]]*[0-9]+/)) {
            hpart = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", hpart)
            if (width_seen) {
                curh = hpart + 0; area = curw * curh
                if (area > maxarea) { maxarea = area; maxw = curw; maxh = curh }
                width_seen = 0
            }
        }
        next
    }
    in_sizes && /"(focal_lengths|auto_exposure_modes|physical_size|capabilities)"[[:space:]]*:/ {
        in_sizes = 0; width_seen = 0; next
    }
    END { flush() }
    '
}

lfa_camera_info() {
    local _json=0 _cam="" _payload _text _count
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) _json=1; shift ;;
            -c|--camera)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _cam="$2"; shift 2 ;;
            -h|--help) lfa_camera_usage; return 0 ;;
            *) lfa_camera_error "Unknown info option: $1"; return 2 ;;
        esac
    done
    _payload="$(lfa_camera_info_json)" || return 1
    if [ "$_json" = "1" ] && [ -z "$_cam" ]; then
        printf '%s\n' "$_payload"
        return 0
    fi
    _text="$(printf '%s\n' "$_payload" | lfa_camera_info_text "$_cam")"
    [ -n "$_text" ] || {
        if [ -n "$_cam" ]; then
            lfa_camera_error "No camera with id '$_cam'."
        else
            lfa_camera_error "No cameras were reported in the Termux:API response."
        fi
        return 1
    }
    if [ -n "$_cam" ]; then
        printf '%s\n' "$_text"
        return 0
    fi
    _count="$(printf '%s\n' "$_text" | wc -l | tr -d ' ')"
    echo "Android cameras ($_count)"
    printf '%s\n' "$_text" | sed 's/^camera /  camera /'
}

lfa_camera_capture() {  # $1 = camera id, $2 = output path
    local _cam="${1:-0}" _out="$2" _tmp _log _rc=0 _msg
    lfa_camera_have termux-camera-photo || {
        lfa_camera_error "termux-camera-photo is not installed. In Termux run: pkg install termux-api"
        return 1
    }
    case "$_cam" in
        ''|*[!A-Za-z0-9_.-]*) lfa_camera_error "Invalid camera id: $_cam"; return 2 ;;
    esac
    mkdir -p "$(dirname "$_out")" 2>/dev/null || {
        lfa_camera_error "Cannot create output directory for $_out"
        return 1
    }
    _tmp="${_out}.lfa-tmp.$$"
    rm -f "$_tmp" 2>/dev/null || true
    _log="$(lfa_camera_timeout 45 termux-camera-photo -c "$_cam" "$_tmp" 2>&1)"; _rc=$?
    if [ "$_rc" -ne 0 ] || [ ! -s "$_tmp" ]; then
        rm -f "$_tmp" 2>/dev/null || true
        _msg="$(printf '%s' "$_log" | tr '\r\n' '  ' | sed 's/[[:space:]]*$//')"
        if [ "$_rc" -eq 124 ] || [ "$_rc" -eq 137 ]; then
            lfa_camera_error "Camera capture timed out on camera $_cam."
        elif [ -n "$_msg" ]; then
            lfa_camera_error "Camera capture failed: $_msg"
        else
            lfa_camera_error "Camera capture failed on camera $_cam (no image was written)."
        fi
        return 1
    fi
    mv -f "$_tmp" "$_out" || {
        rm -f "$_tmp" 2>/dev/null || true
        lfa_camera_error "Could not write $_out"
        return 1
    }
    return 0
}

lfa_camera_photo() {
    local _cam="0" _out="" _json=0 _open=0 _bytes _sha _guest
    while [ $# -gt 0 ]; do
        case "$1" in
            -c|--camera)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _cam="$2"; shift 2 ;;
            --json) _json=1; shift ;;
            --open) _open=1; shift ;;
            -h|--help) lfa_camera_usage; return 0 ;;
            -*) lfa_camera_error "Unknown photo option: $1"; return 2 ;;
            *) _out="$1"; shift ;;
        esac
    done
    if [ -z "$_out" ]; then
        _out="$LFA_CAMERA_DIR/photo-$_cam-$(date +%Y%m%d-%H%M%S).jpg"
    fi
    lfa_camera_capture "$_cam" "$_out" || return 1
    _bytes="$(wc -c < "$_out" 2>/dev/null | tr -d ' ')"
    _sha="$(sha256sum "$_out" 2>/dev/null | awk '{print $1}')"
    [ -n "$_sha" ] || _sha="$(openssl dgst -sha256 "$_out" 2>/dev/null | awk '{print $NF}')"
    _guest="$(lfa_camera_guest_path "$_out")"
    if [ "$_json" = "1" ]; then
        printf '{"camera":"%s","path":"%s","guest_path":"%s","bytes":%s,"sha256":"%s"}\n' \
            "$(lfa_camera_json_escape "$_cam")" "$(lfa_camera_json_escape "$_out")" \
            "$(lfa_camera_json_escape "$_guest")" "${_bytes:-0}" "${_sha:-}"
    else
        echo "Saved: $_out (${_bytes:-0} bytes)"
        [ "$_guest" != "$_out" ] && echo "Guest: $_guest"
    fi
    if [ "$_open" = "1" ] && lfa_camera_have termux-open; then
        termux-open "$_out" >/dev/null 2>&1 || true
    fi
    return 0
}

lfa_camera_torch() {
    local _want="${1:-status}" _cur _apply
    if [ "$_want" = "status" ]; then
        if ! lfa_camera_have termux-torch; then
            echo "torch: unavailable (termux-torch is missing)"
            return 1
        fi
        _cur="$(lfa_camera_state_get TORCH_STATE 2>/dev/null || true)"
        echo "torch: ${_cur:-unknown} (last command through LFA)"
        return 0
    fi
    case "$_want" in
        on|off|toggle) ;;
        *) lfa_camera_error "Usage: lfa camera torch on|off|toggle|status"; return 2 ;;
    esac
    lfa_camera_have termux-torch || {
        lfa_camera_error "termux-torch is not installed. In Termux run: pkg install termux-api"
        return 1
    }
    _cur="$(lfa_camera_state_get TORCH_STATE 2>/dev/null || true)"
    if [ "$_want" = "toggle" ]; then
        if [ "$_cur" = "on" ]; then _apply=off; else _apply=on; fi
    else
        _apply="$_want"
    fi
    if ! lfa_camera_timeout 8 termux-torch "$_apply" >/dev/null 2>&1; then
        lfa_camera_error "termux-torch $_apply failed."
        return 1
    fi
    lfa_camera_state_set TORCH_STATE "$_apply"
    echo "Torch: $_apply"
}

lfa_camera_serve() {
    local _action="${1:-status}"
    [ $# -gt 0 ] && shift
    case "$_action" in
        start) lfa_camera_start "$@" ;;
        stop) lfa_camera_stop ;;
        status) lfa_camera_status "$@" ;;
        *) lfa_camera_error "Usage: lfa camera serve start|stop|status"; return 2 ;;
    esac
}

lfa_camera_cmd() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        info|list) lfa_camera_info "$@" ;;
        photo|shot|capture) lfa_camera_photo "$@" ;;
        torch) lfa_camera_torch "$@" ;;
        start) lfa_camera_start "$@" ;;
        stop) lfa_camera_stop ;;
        status|doctor)
            if [ "$_sub" = "doctor" ]; then lfa_camera_doctor "$@"; else lfa_camera_status "$@"; fi ;;
        enable|en) lfa_camera_enable "$@" ;;
        disable|dis) lfa_camera_disable "$@" ;;
        serve) lfa_camera_serve "$@" ;;
        help|-h|--help) lfa_camera_usage ;;
        *) lfa_camera_error "Unknown camera command: $_sub"; lfa_camera_usage >&2; return 2 ;;
    esac
}
