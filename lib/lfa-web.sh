#!/bin/bash
# lfa web: share the running X display with browsers on the LAN.
#
# This file is sourced by install_linux.sh (CLI and lfa stop). It must
# not run anything at load time. The passcode is generated here, printed
# once, and passed to the Python server on stdin so it never appears in
# argv, the environment, the log, or the state file.

LFA_WEB_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if ! declare -F lfa_slots_load_default >/dev/null 2>&1; then
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$PREFIX/bin/lfa-slots.sh"
    elif [ -n "$LFA_WEB_SELF_DIR" ] && [ -f "$LFA_WEB_SELF_DIR/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$LFA_WEB_SELF_DIR/lfa-slots.sh"
    fi
fi

LFA_WEB_GO2RTC_VERSION="v1.9.15"
LFA_WEB_PORT="${LFA_WEB_PORT:-8765}"
LFA_WEB_WS_PORT="${LFA_WEB_WS_PORT:-8766}"

lfa_web_usage() {
    cat <<'EOF'
Linux for Android - web desktop

Usage: lfa web <command> [options]

  start (up, share)     share this instance's display with browsers on the LAN
  status (st)           show the share state for an instance
  stop (down)           stop the share
  doctor (check)        check ffmpeg, go2rtc, Python modules, and the LAN IP

Start options:
  -i, --instance NAME   instance label (default: last used, or the only one)
      --bind ADDR       LAN address to listen on (default: detected Wi-Fi IPv4)
      --port N          HTTPS/HTTP port (default: 8765)
      --ws-port N       input WebSocket port (default: 8766)
      --size WxH        output size (default: the display size)
      --fps N           frame rate (default: 30)
      --encoder NAME    auto, mediacodec, or x264 (default: auto)
      --transport NAME  auto, webcodecs, or webrtc (default: auto)
      --view-only       video only; ignore mouse and keyboard
      --http            plain HTTP instead of the self-signed HTTPS certificate
      --detach          leave the share running in the background
      --display DISPLAY X display to capture (default: the instance slot)
  -h, --help            show this help

The passcode is 8 letters and digits, printed once when the share starts.
It is never written to disk or to the log. Every viewer has full control
unless --view-only is used.

The default transport sends H.264 over a WebSocket and decodes it with
WebCodecs in the browser. It works on Android, where WebRTC's network
discovery is blocked by the platform. `--transport webrtc` uses go2rtc where
that path is available.
EOF
}

lfa_web_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_web_state_dir() {
    if [ -n "${LFA_WEB_STATE_DIR:-}" ]; then
        printf '%s\n' "$LFA_WEB_STATE_DIR"
    else
        printf '%s/var/lib/lfa-web\n' "$(lfa_web_prefix)"
    fi
}

lfa_web_conf_dir() {
    printf '%s/etc/lfa-web\n' "$(lfa_web_prefix)"
}

lfa_web_bin_dir() {
    printf '%s/lib/linux-for-android/bin\n' "$(lfa_web_prefix)"
}

lfa_web_state_file() {
    printf '%s/%s.json\n' "$(lfa_web_state_dir)" "$1"
}

lfa_web_pid_file() {
    printf '%s/%s.pid\n' "$(lfa_web_state_dir)" "$1"
}

lfa_web_log_file() {
    printf '%s/lfa-web-%s.log\n' "$(lfa_web_state_dir)" "$1"
}

# Instances come from proot-distro's v4 and legacy layouts. install_linux.sh
# already has pd_instances; lfa stop runs inside install_linux.sh; the fallback keeps
# this file usable on its own in tests.
lfa_web_instances() {
    if declare -F pd_instances >/dev/null 2>&1; then
        pd_instances
        return 0
    fi
    if declare -F lfa_instances >/dev/null 2>&1; then
        lfa_instances
        return 0
    fi
    local _base _d
    _base="$(lfa_web_prefix)/var/lib/proot-distro"
    {
        if [ -d "$_base/containers" ]; then
            for _d in "$_base/containers"/*; do
                [ -d "$_d" ] && basename "$_d"
            done
        fi
        for _d in "$_base/installed-rootfs"/*; do
            [ -d "$_d" ] || continue
            { [ -d "$_d/var" ] || [ -d "$_d/usr" ] || [ -d "$_d/bin" ]; } || continue
            basename "$_d"
        done
    } | awk '!seen[$0]++'
}

# Pick the instance to label this share. An explicit name must exist; with
# no name, the last used instance wins, then the only instance.
lfa_web_pick_instance() {
    local _want="${1:-}" _i _list _n
    _list="$(lfa_web_instances)"
    if [ -n "$_want" ]; then
        for _i in $_list; do
            [ "$_i" = "$_want" ] && { printf '%s\n' "$_want"; return 0; }
        done
        return 1
    fi
    if [ -r "$HOME/.config/linux-for-android/last-instance" ]; then
        _want="$(cat "$HOME/.config/linux-for-android/last-instance" 2>/dev/null || true)"
        for _i in $_list; do
            [ "$_i" = "$_want" ] && { printf '%s\n' "$_want"; return 0; }
        done
    fi
    _n="$(printf '%s\n' "$_list" | grep -c . 2>/dev/null || true)"
    if [ "$_n" = "1" ]; then
        printf '%s\n' "$_list"
        return 0
    fi
    return 1
}

# Resolve an instance's display from the slot file without leaking slot
# globals into the web process. Falls back to :1 when slots are unavailable.
lfa_web_slot_display() {
    local _inst="${1:-}" _d=":1"
    [ -n "$_inst" ] || { printf '%s\n' "$_d"; return 0; }
    if declare -F lfa_slots_load_default >/dev/null 2>&1; then
        _d="$( ( lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true; printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) )"
        [ -n "$_d" ] || _d=":1"
    fi
    printf '%s\n' "$_d"
}

# VNC starts Xtigervnc inside the guest with a guest-side Xauthority cookie
# (/home/<user>/.Xauthority). The Termux-side web server and ffmpeg run
# outside proot, so they need the rootfs path to that cookie to use the
# shared X11 socket in $PREFIX/tmp/.X11-unix.
lfa_web_instance_rootfs() {
    local _inst="${1:-}" _base _d
    [ -n "$_inst" ] || return 1
    _base="$(lfa_web_prefix)/var/lib/proot-distro"
    for _d in "$_base/containers/$_inst/rootfs" "$_base/installed-rootfs/$_inst"; do
        [ -d "$_d" ] && { printf '%s\n' "$_d"; return 0; }
    done
    return 1
}

lfa_web_xauthority() {
    local _inst="${1:-}" _rf _conf _user="" _f
    _rf="$(lfa_web_instance_rootfs "$_inst")" || return 1
    _conf="$_rf/etc/termux-linux-manager.conf"
    if [ -r "$_conf" ]; then
        _user="$(sed -n 's/^USER_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)"
    fi
    if [ -n "$_user" ]; then
        _f="$_rf/home/$_user/.Xauthority"
        if [ -r "$_f" ]; then printf '%s\n' "$_f"; return 0; fi
    fi
    for _f in "$_rf/root/.Xauthority" "$_rf"/home/*/.Xauthority; do
        [ -r "$_f" ] && { printf '%s\n' "$_f"; return 0; }
    done
    return 1
}

# Wi-Fi IPv4 address. Cellular interfaces are skipped on purpose: sharing a
# desktop over mobile data is not what this feature is for.
lfa_web_lan_ip() {
    local _ip=""
    if command -v ip >/dev/null 2>&1; then
        _ip="$(ip -4 -o addr show 2>/dev/null | awk '
            $2 !~ /^(lo|rmnet|ccmni|dummy|tun|tap|ppp)/ {
                split($4, a, "/"); print a[1]; exit
            }')"
    fi
    if [ -z "$_ip" ] && command -v ifconfig >/dev/null 2>&1; then
        _ip="$(ifconfig 2>/dev/null | awk '
            /^[A-Za-z0-9_.-]+:/ { iface=$1 }
            /inet (addr:)?[0-9]/ {
                if (iface !~ /^(lo|rmnet|ccmni|dummy|tun|tap|ppp)/) {
                    sub(/^addr:/, "", $2); print $2; exit
                }
            }')"
    fi
    if [ -z "$_ip" ] && command -v getprop >/dev/null 2>&1; then
        _ip="$(getprop dhcp.wlan0.ipaddress 2>/dev/null || true)"
    fi
    case "$_ip" in
        ''|127.*|0.0.0.0|::*|*[!0-9.]*) return 1 ;;
    esac
    printf '%s\n' "$_ip"
}

# Eight characters from uppercase letters and digits. 0/O and 1/I are left
# out so a code read from a screen is not mistyped. At least one letter and
# one digit are guaranteed. /dev/urandom keeps it unguessable.
lfa_web_passcode() {
    local _alpha="ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    local _code _byte _i _try
    for _try in 1 2 3 4 5 6 7 8 9 10; do
        _code=""
        for _i in 1 2 3 4 5 6 7 8; do
            _byte="$(od -An -N1 -tu1 /dev/urandom 2>/dev/null | tr -d ' \n' || true)"
            _byte="${_byte:-0}"
            _byte=$((10#$_byte))
            _code="${_code}${_alpha:$((_byte % ${#_alpha})):1}"
        done
        case "$_code" in
            *[0-9]*)
                case "$_code" in
                    *[A-Za-z]*) printf '%s\n' "$_code"; return 0 ;;
                esac ;;
        esac
    done
    return 1
}

lfa_web_arch() {
    case "$(uname -m 2>/dev/null)" in
        aarch64|arm64) printf 'arm64\n' ;;
        armv7l|armv8l|arm) printf 'arm\n' ;;
        armv6l) printf 'armv6\n' ;;
        x86_64|amd64) printf 'amd64\n' ;;
        i386|i486|i586|i686) printf 'i386\n' ;;
        *) return 1 ;;
    esac
}

lfa_web_go2rtc_sha() {
    case "$1" in
        arm64) printf 'af416f22b21a24ab83b8d78642190b4932ae695b4e386853f11d1b0319781763\n' ;;
        arm) printf 'cbffe4075a004e2015fd9d7e324800ab7968b52f49e9ce803361879d5e246028\n' ;;
        armv6) printf '7dc73f47548fbe472fb6e90b01abe6c1eb50e0073b22bfc4bcf34feaabc6c88d\n' ;;
        amd64) printf '20b46c6910734cb05ecefb234066f36868ff19b42ba1418a7a32e13a3e035712\n' ;;
        i386) printf '3a4d74b7d6ba2a04c5c7e7c7ee6208f9060fd17dfcce5a0975d44b6621a85c1e\n' ;;
        *) return 1 ;;
    esac
}

lfa_web_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    else
        return 1
    fi
}

lfa_web_go2rtc_bin() {
    if [ -n "${LFA_WEB_GO2RTC:-}" ]; then
        printf '%s\n' "$LFA_WEB_GO2RTC"
    else
        printf '%s/go2rtc\n' "$(lfa_web_bin_dir)"
    fi
}

lfa_web_go2rtc_ensure() {
    local _bin _arch _want _got _tmp _url
    _bin="$(lfa_web_go2rtc_bin)"
    if [ -x "$_bin" ]; then
        return 0
    fi
    if [ -n "${LFA_WEB_GO2RTC:-}" ]; then
        echo "[!] go2rtc not found at $LFA_WEB_GO2RTC" >&2
        return 1
    fi
    _arch="$(lfa_web_arch)" || {
        echo "[!] Unsupported CPU for go2rtc." >&2
        return 1
    }
    _want="$(lfa_web_go2rtc_sha "$_arch")" || return 1
    if ! command -v curl >/dev/null 2>&1; then
        echo "[!] curl is needed to download go2rtc." >&2
        return 1
    fi
    mkdir -p "$(dirname "$_bin")" || return 1
    _tmp="$_bin.tmp.$$"
    _url="https://github.com/AlexxIT/go2rtc/releases/download/${LFA_WEB_GO2RTC_VERSION}/go2rtc_linux_${_arch}"
    echo "[*] Downloading go2rtc ${LFA_WEB_GO2RTC_VERSION} (${_arch})..." >&2
    if ! curl -fL --retry 2 --connect-timeout 15 -o "$_tmp" "$_url"; then
        rm -f "$_tmp" 2>/dev/null || true
        echo "[!] Could not download go2rtc." >&2
        return 1
    fi
    _got="$(lfa_web_sha256 "$_tmp" 2>/dev/null || true)"
    if [ "$_got" != "$_want" ]; then
        rm -f "$_tmp" 2>/dev/null || true
        echo "[!] go2rtc checksum mismatch (got ${_got:-none})." >&2
        return 1
    fi
    chmod 755 "$_tmp" || { rm -f "$_tmp" 2>/dev/null || true; return 1; }
    mv -f "$_tmp" "$_bin" || { rm -f "$_tmp" 2>/dev/null || true; return 1; }
}

lfa_web_has_mediacodec() {
    local _enc
    command -v ffmpeg >/dev/null 2>&1 || return 1
    _enc="$(ffmpeg -hide_banner -encoders 2>/dev/null || true)"
    case "$_enc" in
        *h264_mediacodec*) return 0 ;;
    esac
    return 1
}

lfa_web_has_x264() {
    local _enc
    command -v ffmpeg >/dev/null 2>&1 || return 1
    _enc="$(ffmpeg -hide_banner -encoders 2>/dev/null || true)"
    case "$_enc" in
        *libx264*) return 0 ;;
    esac
    return 1
}

# FFmpeg exposes X11 capture as x11grab on most builds and xcbgrab on some.
# The rest of the code only needs a name; doctor checks that it is present.
lfa_web_grab_device() {
    local _devs
    if ! command -v ffmpeg >/dev/null 2>&1; then
        printf 'xcbgrab\n'
        return 0
    fi
    _devs="$(ffmpeg -hide_banner -devices 2>/dev/null || true)"
    case "$_devs" in
        *xcbgrab*) printf 'xcbgrab\n' ;;
        *x11grab*) printf 'x11grab\n' ;;
        *) printf 'xcbgrab\n' ;;
    esac
}

lfa_web_has_grab_device() {
    local _devs
    command -v ffmpeg >/dev/null 2>&1 || return 1
    _devs="$(ffmpeg -hide_banner -devices 2>/dev/null || true)"
    case "$_devs" in
        *xcbgrab*|*x11grab*) return 0 ;;
    esac
    return 1
}

# go2rtc runs on localhost only. The browser talks to it through the Python
# server, and the media goes straight over UDP to the LAN address.
lfa_web_go2rtc_config() {  # bind display size fps encoder path [device]
    local _bind="$1" _display="$2" _size="$3" _fps="$4" _enc="$5" _path="$6"
    local _device="${7:-$(lfa_web_grab_device)}"
    local _encflags _cmd _ff
    case "$_enc" in
        mediacodec)
            _encflags="-c:v h264_mediacodec -b:v 4M -g $_fps -bf 0" ;;
        x264)
            _encflags="-c:v libx264 -preset ultrafast -tune zerolatency -b:v 4M -g $_fps -bf 0 -pix_fmt yuv420p" ;;
        *)
            return 1 ;;
    esac
    # An absolute path keeps Go's os/exec from calling LookPath. Android's
    # seccomp filter kills faccessat2, which newer Go versions use there, so
    # a bare "ffmpeg" makes go2rtc die with SIGSYS on the first viewer.
    _ff="$(command -v ffmpeg 2>/dev/null || true)"
    [ -n "$_ff" ] || _ff="ffmpeg"
    _cmd="$_ff -hide_banner -loglevel warning -fflags nobuffer -flags low_delay -f $_device -framerate $_fps -video_size $_size -i $_display $_encflags -rtsp_transport tcp -f rtsp {output}"
    mkdir -p "$(dirname "$_path")" || return 1
    cat > "$_path" <<EOF
log:
  level: warn
api:
  listen: "127.0.0.1:1984"
rtsp:
  listen: "127.0.0.1:8554"
webrtc:
  listen: ":8555"
  candidates:
    - "$_bind:8555"
streams:
  screen: "exec:$_cmd"
EOF
}

# Returns 0 when the display answers, 1 when a probe tool exists but cannot
# connect, and 2 when no probe tool is available (caller falls back to sockets).
lfa_web_probe_display() {  # display [xauthority]
    local _disp="$1" _xauth="${2:-}"
    (
        [ -n "$_xauth" ] && export XAUTHORITY="$_xauth"
        export DISPLAY="$_disp"
        if command -v xdpyinfo >/dev/null 2>&1; then
            xdpyinfo >/dev/null 2>&1
            exit $?
        fi
        if command -v python3 >/dev/null 2>&1 && python3 -c 'import Xlib' >/dev/null 2>&1; then
            python3 -c 'from Xlib import display; display.Display()' >/dev/null 2>&1
            exit $?
        fi
        exit 2
    )
}

lfa_web_display_ok() {  # display, e.g. :1 [instance]
    local _disp="${1:-:1}" _inst="${2:-}"
    local _d="${_disp#:}" _sock _xauth="" _rc
    if [ "${LFA_WEB_SKIP_DISPLAY:-0}" = "1" ]; then
        return 0
    fi
    [ -n "$_inst" ] && _xauth="$(lfa_web_xauthority "$_inst" 2>/dev/null || true)"
    # A socket file can survive a killed server. Probe the display first so a
    # stale socket does not send ffmpeg at a dead display. VNC opens its port
    # slightly before the guest Xauthority cookie is ready, so retry briefly
    # when an instance Xauthority is available.
    lfa_web_probe_display "$_disp" "$_xauth"
    _rc=$?
    if [ "$_rc" != "0" ] && [ "$_rc" = "1" ] && [ -n "$_xauth" ]; then
        local _try=0
        while [ "$_try" -lt 10 ]; do
            sleep 0.2 2>/dev/null || break
            lfa_web_probe_display "$_disp" "$_xauth"
            _rc=$?
            [ "$_rc" = "0" ] && break
            _try=$((_try + 1))
        done
    fi
    if [ "$_rc" = "0" ]; then return 0; fi
    if [ "$_rc" = "1" ]; then return 1; fi
    for _sock in "$(lfa_web_prefix)/tmp/.X11-unix/X$_d" "/tmp/.X11-unix/X$_d"; do
        [ -S "$_sock" ] && return 0
    done
    if pgrep -f "^termux-x11 .* ${_disp}( |$)" >/dev/null 2>&1; then
        return 0
    fi
    if pgrep -f "^[^ ]*X(vnc|tigervnc) ${_disp}( |$)" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

lfa_web_screen_size() {  # display [instance] -> WxH, empty when unreadable
    local _disp="${1:-:1}" _inst="${2:-}" _out="" _xauth=""
    [ -n "$_inst" ] && _xauth="$(lfa_web_xauthority "$_inst" 2>/dev/null || true)"
    _out="$(
        [ -n "$_xauth" ] && export XAUTHORITY="$_xauth"
        export DISPLAY="$_disp"
        if command -v xdpyinfo >/dev/null 2>&1; then
            xdpyinfo 2>/dev/null | awk '/dimensions:/ {print $2; exit}'
        elif command -v python3 >/dev/null 2>&1; then
            python3 - <<'PY' 2>/dev/null
try:
    from Xlib import display

    screen = display.Display().screen()
    print("%dx%d" % (screen.width_in_pixels, screen.height_in_pixels))
except Exception:
    pass
PY
        fi
    )"
    case "$_out" in
        [0-9]*x[0-9]*) printf '%s\n' "$_out" ;;
    esac
}

lfa_web_state_get() {  # file key
    local _file="$1" _key="$2"
    [ -f "$_file" ] || return 1
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$_file" "$_key" <<'PY' 2>/dev/null
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)
value = data.get(sys.argv[2])
if value is None:
    sys.exit(1)
if isinstance(value, bool):
    print("1" if value else "0")
else:
    print(value)
PY
    else
        sed -n "s/.*\"$_key\": *\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" "$_file" | head -n 1
    fi
}

lfa_web_pid_alive() {
    case "${1:-}" in
        ''|0|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$1" 2>/dev/null
}

lfa_web_pid_is_server() {  # pid
    local _cmd
    case "${1:-}" in
        ''|0|*[!0-9]*) return 1 ;;
    esac
    _cmd="$( { tr '\0' ' ' < "/proc/$1/cmdline"; } 2>/dev/null || true)"
    case "$_cmd" in
        *server.py*|*lfa-web-server*) return 0 ;;
    esac
    return 1
}

# A hard-killed server cannot stop its go2rtc child. The state file keeps the
# child pid so stop and the next start can clean it up.
lfa_web_kill_orphan_go2rtc() {  # statefile
    local _gpid _cmd
    [ -f "$1" ] || return 0
    _gpid="$(lfa_web_state_get "$1" go2rtc_pid 2>/dev/null || true)"
    lfa_web_pid_alive "$_gpid" || return 0
    _cmd="$( { tr '\0' ' ' < "/proc/$_gpid/cmdline"; } 2>/dev/null || true)"
    case "$_cmd" in
        *go2rtc*) kill -TERM "$_gpid" 2>/dev/null || true ;;
    esac
}

# The pid is trusted only when it is alive and still looks like our server:
# after a reboot a recycled pid must not be signalled.
lfa_web_running_pid() {  # instance
    local _state _pid
    _state="$(lfa_web_state_file "$1")"
    [ -f "$_state" ] || return 1
    _pid="$(lfa_web_state_get "$_state" pid 2>/dev/null || true)"
    lfa_web_pid_alive "$_pid" || return 1
    lfa_web_pid_is_server "$_pid" || return 1
    printf '%s\n' "$_pid"
}

lfa_web_stop_one() {  # instance [quiet]
    local _inst="$1" _quiet="${2:-0}" _pid _i
    _pid="$(lfa_web_running_pid "$_inst" 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        kill -TERM "$_pid" 2>/dev/null || true
        for _i in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$_pid" 2>/dev/null || break
            sleep 0.2
        done
        if kill -0 "$_pid" 2>/dev/null; then
            kill -KILL "$_pid" 2>/dev/null || true
        fi
        [ "$_quiet" = "1" ] || printf '%s: web desktop stopped.\n' "$_inst"
    else
        [ "$_quiet" = "1" ] || printf '%s: web desktop is not running.\n' "$_inst"
    fi
    lfa_web_kill_orphan_go2rtc "$(lfa_web_state_file "$_inst")"
    rm -f "$(lfa_web_state_file "$_inst")" "$(lfa_web_pid_file "$_inst")" 2>/dev/null || true
}

lfa_web_make_cert() {  # ip -> prints the certificate path
    local _ip="$1" _dir _cert _key _stamp
    _dir="$(lfa_web_conf_dir)"
    _cert="$_dir/cert.pem"
    _key="$_dir/key.pem"
    _stamp="$_dir/ip"
    mkdir -p "$_dir" || return 1
    if [ -s "$_cert" ] && [ -s "$_key" ] && [ "$(cat "$_stamp" 2>/dev/null || true)" = "$_ip" ]; then
        printf '%s\n' "$_cert"
        return 0
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        return 1
    fi
    if ! openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$_key" -out "$_cert" -days 365 \
        -subj "/CN=$_ip" -addext "subjectAltName=IP:$_ip" \
        >/dev/null 2>&1; then
        rm -f "$_cert" "$_key" 2>/dev/null || true
        return 1
    fi
    chmod 600 "$_key" 2>/dev/null || true
    printf '%s\n' "$_ip" > "$_stamp" 2>/dev/null || true
    printf '%s\n' "$_cert"
}

lfa_web_doctor() {
    local _rc=0 _bind="" _py _ff _go _arch _x _inst="" _grab _display
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance|--bind)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                if [ "$1" = "--bind" ]; then
                    _bind="$2"
                else
                    _inst="$2"
                fi
                shift 2 ;;
            -h|--help) lfa_web_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    case "$_bind" in
        ''|*[!0-9.]*)
            if [ -n "$_bind" ]; then
                echo "[!] --bind must be an IPv4 address." >&2
                return 2
            fi ;;
    esac
    echo "Linux for Android - web desktop preflight"
    echo "-----------------------------------------"

    if command -v python3 >/dev/null 2>&1; then
        echo "[ok] python3: $(python3 --version 2>&1)"
    else
        echo "[!] python3 is missing. Run: pkg install python"
        _rc=1
    fi

    if command -v python3 >/dev/null 2>&1; then
        _py="$(python3 -c 'import websockets; print(websockets.__version__)' 2>/dev/null || true)"
        if [ -n "$_py" ]; then
            echo "[ok] websockets: $_py"
        else
            echo "[!] Python module websockets is missing. Run: pip install websockets"
            _rc=1
        fi
        if python3 -c 'import Xlib' >/dev/null 2>&1; then
            echo "[ok] python-xlib: input injection available"
        else
            echo "[!] python-xlib is missing; the share will be view-only. Run: pkg install python-xlib"
        fi
    fi

    if command -v ffmpeg >/dev/null 2>&1; then
        _ff="$(ffmpeg -hide_banner -version 2>/dev/null | head -n 1)"
        echo "[ok] ffmpeg: ${_ff:-present}"
        _grab="$(lfa_web_grab_device)"
        if lfa_web_has_grab_device; then
            echo "[ok] ffmpeg $_grab: display capture available"
        else
            echo "[!] ffmpeg has no X11 capture device (x11grab or xcbgrab)."
            echo "    Reinstall the Termux ffmpeg package."
            _rc=1
        fi
        if lfa_web_has_mediacodec; then
            echo "[ok] ffmpeg h264_mediacodec: hardware encoding available"
        elif lfa_web_has_x264; then
            echo "[!] h264_mediacodec is missing; libx264 software encoding will be used"
        else
            echo "[!] ffmpeg has no H.264 encoder."
            _rc=1
        fi
    else
        echo "[!] ffmpeg is missing. Run: pkg install ffmpeg"
        _rc=1
    fi

    _arch="$(lfa_web_arch 2>/dev/null || true)"
    if [ -n "$_arch" ]; then
        echo "[ok] CPU: $_arch"
    else
        echo "[i] No pinned go2rtc build for this CPU; WebCodecs still works."
    fi

    _go="$(lfa_web_go2rtc_bin)"
    if [ -x "$_go" ]; then
        echo "[ok] go2rtc (optional WebRTC): $_go"
    else
        echo "[i] go2rtc is not installed; the default WebCodecs transport does not need it."
    fi
    echo "[ok] transport: WebCodecs over WebSocket (default)"

    _x="$(lfa_web_pick_instance "${_inst:-${LFA_WEB_INSTANCE:-}}" 2>/dev/null || true)"
    if [ -n "$_x" ]; then
        echo "[ok] instance: $_x"
    else
        echo "[!] No single instance found. Pass -i NAME."
        _rc=1
    fi
    _display="${LFA_WEB_DISPLAY:-}"
    if [ -z "$_display" ]; then
        _display="$(lfa_web_slot_display "$_x")"
    fi
    if lfa_web_display_ok "$_display" "${_x:-}"; then
        echo "[ok] display $_display: running"
    else
        echo "[!] display $_display is not running. Start the desktop first."
        _rc=1
    fi

    if [ -n "$_bind" ]; then
        echo "[ok] bind address: $_bind"
    else
        _bind="$(lfa_web_lan_ip 2>/dev/null || true)"
        if [ -n "$_bind" ]; then
            echo "[ok] LAN address: $_bind"
        else
            echo "[!] No Wi-Fi IPv4 address found. Use --bind ADDR."
            _rc=1
        fi
    fi

    if command -v openssl >/dev/null 2>&1; then
        echo "[ok] openssl: HTTPS certificate available"
    else
        echo "[!] openssl is missing; --http will be used."
    fi

    if [ "$_rc" = "0" ]; then
        echo "-----------------------------------------"
        echo "Ready. Run: lfa web start -i ${_x:-NAME}"
    fi
    return "$_rc"
}

lfa_web_start() {
    local _inst="" _bind="" _port="$LFA_WEB_PORT" _wsport="$LFA_WEB_WS_PORT"
    local _size="auto" _fps="30" _encoder="auto" _view_only=0 _http=0
    local _transport="auto"
    local _detach=0 _display="" _code _cert _key _scheme _pid _i _ready=0 _rc=0
    local _statefile _pidfile _log _server _webroot _cfg _py _grab _ffmpeg _desc _xauth=""
    local -a _args=()

    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance|--bind|--port|--ws-port|--size|--fps|--encoder|--transport|--display)
                if [ $# -lt 2 ]; then
                    echo "[!] Missing value for $1." >&2
                    return 2
                fi
                case "$1" in
                    -i|--instance) _inst="$2" ;;
                    --bind) _bind="$2" ;;
                    --port) _port="$2" ;;
                    --ws-port) _wsport="$2" ;;
                    --size) _size="$2" ;;
                    --fps) _fps="$2" ;;
                    --encoder) _encoder="$2" ;;
                    --transport) _transport="$2" ;;
                    --display) _display="$2" ;;
                esac
                shift 2 ;;
            --view-only) _view_only=1; shift ;;
            --http) _http=1; shift ;;
            --detach) _detach=1; shift ;;
            -h|--help) lfa_web_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done

    case "$_port" in ''|*[!0-9]*) echo "[!] --port must be a number." >&2; return 2 ;; esac
    case "$_wsport" in ''|*[!0-9]*) echo "[!] --ws-port must be a number." >&2; return 2 ;; esac
    [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] || { echo "[!] --port is out of range." >&2; return 2; }
    [ "$_wsport" -ge 1 ] && [ "$_wsport" -le 65535 ] || { echo "[!] --ws-port is out of range." >&2; return 2; }
    [ "$_port" != "$_wsport" ] || { echo "[!] --port and --ws-port must differ." >&2; return 2; }
    case "$_port:$_wsport" in
        *:1984|*:8554|*:8555|1984:*|8554:*|8555:*)
            echo "[!] Ports 1984, 8554, and 8555 are reserved for go2rtc." >&2
            return 2 ;;
    esac
    case "$_fps" in ''|*[!0-9]*) echo "[!] --fps must be a number." >&2; return 2 ;; esac
    [ "$_fps" -ge 1 ] && [ "$_fps" -le 60 ] || { echo "[!] --fps must be 1-60." >&2; return 2; }
    case "$_size" in
        auto) ;;
        *[!0-9x]*|x*|*x) echo "[!] --size must look like 1280x720 or be auto." >&2; return 2 ;;
    esac
    case "$_encoder" in auto|mediacodec|x264) ;; *) echo "[!] --encoder must be auto, mediacodec, or x264." >&2; return 2 ;; esac
    case "$_transport" in auto|webcodecs|webrtc) ;; *) echo "[!] --transport must be auto, webcodecs, or webrtc." >&2; return 2 ;; esac

    if ! _inst="$(lfa_web_pick_instance "$_inst")"; then
        echo "[!] Pick an instance with -i NAME (lfa list)." >&2
        return 1
    fi
    if [ -z "$_display" ]; then
        _display="$(lfa_web_slot_display "$_inst")"
    fi

    if _pid="$(lfa_web_running_pid "$_inst" 2>/dev/null || true)" && [ -n "$_pid" ]; then
        echo "[!] $_inst already has a web desktop (pid $_pid)." >&2
        echo "    Stop it with: lfa web stop -i $_inst" >&2
        return 1
    fi
    lfa_web_kill_orphan_go2rtc "$(lfa_web_state_file "$_inst")"
    rm -f "$(lfa_web_state_file "$_inst")" "$(lfa_web_pid_file "$_inst")" 2>/dev/null || true

    command -v python3 >/dev/null 2>&1 || { echo "[!] python3 is missing. Run: pkg install python" >&2; return 1; }
    command -v ffmpeg >/dev/null 2>&1 || { echo "[!] ffmpeg is missing. Run: pkg install ffmpeg" >&2; return 1; }
    _ffmpeg="$(command -v ffmpeg)"
    if ! python3 -c 'import websockets' >/dev/null 2>&1; then
        echo "[!] Python module websockets is missing. Run: pip install websockets" >&2
        return 1
    fi
    _xauth="$(lfa_web_xauthority "$_inst" 2>/dev/null || true)"
    if ! lfa_web_display_ok "$_display" "$_inst"; then
        echo "[!] Display $_display is not running. Start the desktop first." >&2
        return 1
    fi

    if [ "$_encoder" = "auto" ]; then
        if lfa_web_has_mediacodec; then
            _encoder="mediacodec"
        else
            _encoder="x264"
        fi
    fi

    _grab="$(lfa_web_grab_device)"
    if ! lfa_web_has_grab_device; then
        echo "[!] ffmpeg has no X11 capture device ($_grab). Reinstall the Termux ffmpeg package." >&2
        return 1
    fi

    [ "$_transport" = "auto" ] && _transport="webcodecs"

    if [ -z "$_bind" ]; then
        if ! _bind="$(lfa_web_lan_ip)"; then
            echo "[!] No Wi-Fi IPv4 address found. Use --bind ADDR." >&2
            return 1
        fi
    fi
    case "$_bind" in
        ''|*[!0-9.]*) echo "[!] --bind must be an IPv4 address." >&2; return 2 ;;
    esac

    if [ "$_http" = "0" ]; then
        if _cert="$(lfa_web_make_cert "$_bind")"; then
            _key="$(lfa_web_conf_dir)/key.pem"
        else
            echo "[!] Could not create the HTTPS certificate; falling back to HTTP." >&2
            _http=1
        fi
    fi
    if [ "$_http" = "1" ]; then
        _scheme="http"
        _cert=""
        _key=""
    else
        _scheme="https"
    fi

    if ! _code="$(lfa_web_passcode)"; then
        echo "[!] Could not generate a passcode." >&2
        return 1
    fi

    if [ "$_transport" = "webrtc" ]; then
        if [ "$_size" = "auto" ]; then
            _size="$(lfa_web_screen_size "$_display" "$_inst" || true)"
            [ -n "$_size" ] || _size="1280x720"
        fi
        if ! lfa_web_go2rtc_ensure; then
            return 1
        fi
    fi

    _server="${LFA_WEB_SERVER:-}"
    if [ -z "$_server" ]; then
        if [ -n "${LFA_DIR:-}" ] && [ -f "$LFA_DIR/web/server.py" ]; then
            _server="$LFA_DIR/web/server.py"
        elif [ -f "$(lfa_web_prefix)/lib/linux-for-android/web/server.py" ]; then
            _server="$(lfa_web_prefix)/lib/linux-for-android/web/server.py"
        else
            echo "[!] web/server.py is missing. Re-run install_linux.sh or menu 12." >&2
            return 1
        fi
    fi
    _webroot="$(dirname "$_server")"

    mkdir -p "$(lfa_web_state_dir)" || return 1
    _statefile="$(lfa_web_state_file "$_inst")"
    _pidfile="$(lfa_web_pid_file "$_inst")"
    _log="$(lfa_web_log_file "$_inst")"
    : > "$_log" 2>/dev/null || true

    if [ "$_transport" = "webrtc" ]; then
        _cfg="$(lfa_web_state_dir)/$_inst.go2rtc.yaml"
        if ! lfa_web_go2rtc_config "$_bind" "$_display" "$_size" "$_fps" "$_encoder" "$_cfg" "$_grab"; then
            echo "[!] Could not write the go2rtc config." >&2
            return 1
        fi
    fi

    _args=(--bind "$_bind" --port "$_port" --ws-port "$_wsport"
        --display "$_display" --size "$_size"
        --fps "$_fps" --encoder "$_encoder" --transport "$_transport"
        --ffmpeg "$_ffmpeg" --grab "$_grab" --web-root "$_webroot"
        --instance "$_inst" --pidfile "$_pidfile" --statefile "$_statefile")
    if [ "$_transport" = "webrtc" ]; then
        _args+=(--go2rtc "$(lfa_web_go2rtc_bin)" --go2rtc-config "$_cfg")
    fi
    [ "$_view_only" = "1" ] && _args+=(--view-only)
    [ -n "$_cert" ] && _args+=(--cert "$_cert" --key "$_key")

    _py="${LFA_WEB_PYTHON:-python3}"
    if [ -n "$_xauth" ]; then
        printf '%s\n' "$_code" | XAUTHORITY="$_xauth" nohup "$_py" "$_server" "${_args[@]}" \
            >"$_log" 2>&1 &
    else
        printf '%s\n' "$_code" | nohup "$_py" "$_server" "${_args[@]}" \
            >"$_log" 2>&1 &
    fi
    _pid=$!

    for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 \
              21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 \
              41 42 43 44 45 46 47 48 49 50; do
        kill -0 "$_pid" 2>/dev/null || break
        if command -v curl >/dev/null 2>&1; then
            if curl -fsSk --max-time 1 "$_scheme://$_bind:$_port/health" >/dev/null 2>&1; then
                _ready=1
                break
            fi
        else
            _ready=1
            break
        fi
        sleep 0.2
    done

    if [ "$_ready" != "1" ]; then
        echo "[!] The web desktop did not start." >&2
        sed -n '1,20p' "$_log" 2>/dev/null >&2 || true
        kill -TERM "$_pid" 2>/dev/null || true
        rm -f "$_pidfile" "$_statefile" 2>/dev/null || true
        return 1
    fi

    echo "Linux for Android - web desktop"
    echo "Instance: $_inst"
    echo "URL:      $_scheme://$_bind:$_port"
    echo "Passcode: $_code"
    _desc="$_size"
    [ "$_desc" = "auto" ] && _desc="native"
    if [ "$_encoder" = "mediacodec" ]; then
        echo "Encoder:  h264_mediacodec (hardware, ${_desc}@${_fps})"
    else
        echo "Encoder:  libx264 ultrafast (${_desc}@${_fps})"
    fi
    if [ "$_transport" = "webcodecs" ]; then
        echo "Transport: H.264 over WebSocket (WebCodecs)"
    else
        echo "Transport: WebRTC via go2rtc"
    fi
    if [ "$_view_only" = "1" ]; then
        echo "Control:  view only"
    else
        echo "Control:  mouse and keyboard"
    fi
    if [ "$_http" = "1" ]; then
        echo "TLS:      off (--http)"
    else
        echo "TLS:      self-signed certificate"
    fi
    echo "Viewers:  0"
    echo ""

    if [ "$_detach" = "1" ]; then
        echo "Running in the background. Stop with: lfa web stop -i $_inst"
        return 0
    fi

    echo "Press Ctrl-C to stop."
    if wait "$_pid"; then
        _rc=0
    else
        _rc=$?
    fi
    rm -f "$_pidfile" "$_statefile" 2>/dev/null || true
    if [ "$_rc" != "0" ] && [ "$_rc" != "130" ] && [ "$_rc" != "143" ]; then
        echo "[!] The web desktop exited with status $_rc." >&2
        tail -n 20 "$_log" 2>/dev/null >&2 || true
    else
        echo "Web desktop stopped."
    fi
    return 0
}

lfa_web_status() {
    local _inst="" _pid _state _url _enc _transport _viewers _started _uptime _now
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_web_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if ! _inst="$(lfa_web_pick_instance "$_inst")"; then
        echo "[!] Pick an instance with -i NAME (lfa list)." >&2
        return 1
    fi
    _state="$(lfa_web_state_file "$_inst")"
    _pid="$(lfa_web_running_pid "$_inst" 2>/dev/null || true)"
    if [ -z "$_pid" ]; then
        # A hard-killed server cannot stop its go2rtc child; clean it up
        # before discarding the state that records its PID.
        lfa_web_kill_orphan_go2rtc "$_state"
        rm -f "$_state" "$(lfa_web_pid_file "$_inst")" 2>/dev/null || true
        printf '%s: web desktop is not running.\n' "$_inst"
        return 0
    fi
    _url="$(lfa_web_state_get "$_state" url 2>/dev/null || true)"
    _enc="$(lfa_web_state_get "$_state" encoder 2>/dev/null || true)"
    _transport="$(lfa_web_state_get "$_state" transport 2>/dev/null || true)"
    _viewers="$(lfa_web_state_get "$_state" viewers 2>/dev/null || true)"
    _started="$(lfa_web_state_get "$_state" started 2>/dev/null || true)"
    _uptime=""
    if [ -n "$_started" ]; then
        _now="$(date +%s 2>/dev/null || echo 0)"
        case "$_started" in ''|*[!0-9]*) _started="" ;; esac
        if [ -n "$_started" ] && [ "$_now" -ge "$_started" ] 2>/dev/null; then
            _uptime=$(( _now - _started ))
            _uptime="$(printf '%02d:%02d:%02d' $((_uptime/3600)) $(((_uptime%3600)/60)) $((_uptime%60)))"
        fi
    fi
    printf '%s: web desktop running (pid %s)\n' "$_inst" "$_pid"
    [ -n "$_url" ] && printf '  URL:      %s\n' "$_url"
    [ -n "$_enc" ] && printf '  Encoder:  %s\n' "$_enc"
    [ -n "$_transport" ] && printf '  Transport: %s\n' "$_transport"
    printf '  Viewers:  %s\n' "${_viewers:-0}"
    [ -n "$_uptime" ] && printf '  Uptime:   %s\n' "$_uptime"
    printf '  Passcode: hidden (printed when started)\n'
    return 0
}

lfa_web_stop() {
    local _inst="" _all=0 _i
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_web_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ]; then
        [ -z "$_inst" ] || { echo "[!] --all and -i cannot be used together." >&2; return 2; }
        for _i in $(lfa_web_instances); do
            lfa_web_stop_one "$_i"
        done
        return 0
    fi
    if ! _inst="$(lfa_web_pick_instance "$_inst")"; then
        echo "[!] Pick an instance with -i NAME (lfa list)." >&2
        return 1
    fi
    lfa_web_stop_one "$_inst"
}

lfa_cli_web() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        start|up|share) lfa_web_start "$@" ;;
        stop|down) lfa_web_stop "$@" ;;
        status|st) lfa_web_status "$@" ;;
        doctor|check|preflight) lfa_web_doctor "$@" ;;
        help|-h|--help) lfa_web_usage ;;
        *) echo "Unknown web command: $_sub" >&2; lfa_web_usage >&2; return 2 ;;
    esac
}
