#!/bin/bash
# GPU acceleration helpers for `lfa gpu`.
#
# VirGL is the supported path: the guest sends OpenGL to
# virgl_test_server_android, which uses Android EGL/GLES and the phone GPU.
# This file only manages and verifies that path. It does not expose Vulkan,
# OpenCL, CUDA, or direct GPU device nodes to the container.
#
# Definitions only. Nothing runs when this file is sourced.

LFA_GPU_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo "")"
if ! declare -F lfa_slots_load_default >/dev/null 2>&1; then
    if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$PREFIX/bin/lfa-slots.sh"
    elif [ -n "$LFA_GPU_SELF_DIR" ] && [ -f "$LFA_GPU_SELF_DIR/lfa-slots.sh" ]; then
        # shellcheck source=/dev/null
        . "$LFA_GPU_SELF_DIR/lfa-slots.sh"
    fi
fi

lfa_gpu_slot_display() {  # $1 = instance -> display from slot (fallback :1)
    local _inst="${1:-}" _d=":1"
    if [ -n "$_inst" ] && declare -F lfa_slots_load_default >/dev/null 2>&1; then
        _d="$( ( lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true; printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) )"
        [ -n "$_d" ] || _d=":1"
    fi
    printf '%s\n' "$_d"
}

lfa_gpu_conf_get() {  # $1 = instance, $2 = config key
    local _name="$1" _key="$2" _conf _value=""
    _conf="$(pd_conf "$_name" 2>/dev/null || true)"
    [ -f "$_conf" ] || return 1
    _value="$(
        # Do not inherit a value from the caller's shell. select_installed_instance
        # sources one instance config into the parent, and that must not leak
        # into another instance that lacks the key.
        unset "$_key" 2>/dev/null || true
        # shellcheck disable=SC1090  # instance config path is computed
        . "$_conf" 2>/dev/null || true
        printf '%s' "${!_key:-}"
    )"
    printf '%s' "$_value"
}

lfa_gpu_conf_set() {  # $1 = instance, $2 = key, $3 = value
    local _name="$1" _key="$2" _value="$3" _conf
    _conf="$(pd_conf "$_name" 2>/dev/null || true)"
    [ -f "$_conf" ] || return 1
    if declare -F lfa_conf_set >/dev/null 2>&1; then
        lfa_conf_set "$_conf" "$_key" "$_value"
        return
    fi
    if grep -q "^${_key}=" "$_conf" 2>/dev/null; then
        sed -i "s|^${_key}=.*|${_key}=\"${_value}\"|" "$_conf"
    else
        printf '%s="%s"\n' "$_key" "$_value" >> "$_conf"
    fi
}

lfa_gpu_user_for() {  # $1 = instance
    local _name="$1" _u=""
    if declare -F lfa_appimage_user >/dev/null 2>&1; then
        _u="$(lfa_appimage_user "$_name" 2>/dev/null || true)"
    fi
    if [ -z "$_u" ] && declare -F lfa_codec_user_for >/dev/null 2>&1; then
        _u="$(lfa_codec_user_for "$_name" 2>/dev/null || true)"
    fi
    [ -n "$_u" ] || _u="user"
    printf '%s' "$_u"
}

lfa_gpu_guest_run() {  # $1 = instance, $2 = user, rest = command
    local _inst="$1" _user="$2"; shift 2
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
    _args+=(--shared-tmp -- "$@")
    proot-distro "${_args[@]}"
}

lfa_gpu_virgl_available() {
    command -v virgl_test_server_android >/dev/null 2>&1
}

lfa_gpu_server_running() {
    # lfa start launches the bare binary name. Do not match arbitrary paths:
    # a pgrep/pkill -f pattern can otherwise hit an editor or a test script.
    pgrep -f '^virgl_test_server' >/dev/null 2>&1
}

lfa_gpu_desktop_running() {  # $1 = instance
    if declare -F lfa_instance_session_running >/dev/null 2>&1; then
        lfa_instance_session_running "$1"
        return
    fi
    local _c _cmd
    for _c in /proc/[0-9]*/cmdline; do
        [ -r "$_c" ] || continue
        _cmd="$(tr '\0' ' ' < "$_c" 2>/dev/null)" || continue
        case "$_cmd" in
            *"/containers/$1/"*|*"/installed-rootfs/$1/"*)
                case "$_cmd" in
                    *startxfce4*|*startlxde*|*mate-session*|*gnome-shell*|*start-gnome-session*) return 0 ;;
                esac ;;
        esac
    done
    return 1
}

lfa_gpu_require_conf() {  # $1 = instance
    local _conf
    _conf="$(pd_conf "$1" 2>/dev/null || true)"
    if [ ! -f "$_conf" ]; then
        echo "[!] No manager config for $1. Reinstall or repair the instance." >&2
        return 1
    fi
    return 0
}

lfa_gpu_instance_exists() {  # $1 = instance
    local _d
    while IFS= read -r _d; do
        [ "$_d" = "$1" ] && return 0
    done < <(pd_instances)
    return 1
}

lfa_gpu_guest_probe_output() {  # $1 = instance, $2 = user, $3 = NEED_VIRGL
    local _name="$1" _user="$2" _need="${3:-1}" _display
    _display="$(lfa_gpu_slot_display "$_name")"
    lfa_gpu_guest_run "$_name" "$_user" env DISPLAY="$_display" bash -lc '
        export DISPLAY="${DISPLAY:-:1}"
        if [ "$1" = "1" ]; then
            export GALLIUM_DRIVER=virpipe
            export MESA_GL_VERSION_OVERRIDE=4.0
        fi
        _run_t() {
            _secs="$1"; shift
            if command -v timeout >/dev/null 2>&1; then
                timeout "$_secs" "$@"
            else
                "$@"
            fi
        }
        _found=0
        # glxinfo -B can abort with BadMatch on X_GetImage under virpipe.
        # glxgears prints GL_RENDERER and GL_VERSION before its first frame.
        if command -v glxgears >/dev/null 2>&1; then
            _g="$(_run_t 2 glxgears -info 2>&1 || true)"
            printf "%s\n" "$_g"
            case "$_g" in
                *GL_RENDERER*|*GL_VERSION*) _found=1 ;;
            esac
        fi
        if [ "$_found" = "0" ] && command -v glxinfo >/dev/null 2>&1; then
            _run_t 5 glxinfo -B 2>&1 || true
            _found=1
        fi
        if [ "$_found" = "0" ] && command -v eglinfo >/dev/null 2>&1; then
            _run_t 5 eglinfo -B 2>&1 || true
            _found=1
        fi
        [ "$_found" = "1" ] || echo LFA_GPU_NO_TOOLS
    ' _ "$_need" 2>/dev/null
}

# Prefer the renderer line over a whole-output search. Mesa can print
# "failed to open virgl" and then use llvmpipe; the renderer line is the truth.
lfa_gpu_renderer_from_output() {  # $1 = raw probe output
    local _out="$1" _line=""
    _line="$(printf '%s\n' "$_out" | sed -n 's/^GL_RENDERER *= *//p; s/^OpenGL renderer string: *//p' | head -1)" || true
    case "$_line" in
        *virgl*|*VirGL*) printf 'virgl'; return ;;
        *llvmpipe*|*softpipe*|*swrast*) printf 'llvmpipe'; return ;;
    esac
    case "$_out" in
        *llvmpipe*|*softpipe*|*swrast*) printf 'llvmpipe' ;;
        *virgl*|*VirGL*) printf 'virgl' ;;
        *) printf 'unknown' ;;
    esac
}

lfa_gpu_version_from_output() {  # $1 = raw probe output
    printf '%s\n' "$1" | sed -n 's/^GL_VERSION *= *//p; s/^OpenGL version string: *//p; s/^OpenGL ES profile version string: *//p' | head -1 || true
}

lfa_gpu_probe_guest() {  # $1 = instance, $2 = user; prints renderer|version|status
    local _name="$1" _user="$2" _need _out _renderer="unknown" _version=""
    _need="$(lfa_gpu_conf_get "$_name" NEED_VIRGL 2>/dev/null || true)"
    [ -n "$_need" ] || _need="1"
    _out="$(lfa_gpu_guest_probe_output "$_name" "$_user" "$_need")" || true
    case "$_out" in
        *LFA_GPU_NO_TOOLS*) printf 'unknown||missing'; return 0 ;;
    esac
    _renderer="$(lfa_gpu_renderer_from_output "$_out")"
    _version="$(lfa_gpu_version_from_output "$_out")" || true
    printf '%s|%s|ok' "$_renderer" "$_version"
}

lfa_gpu_any_enabled() {
    local _n _v
    while IFS= read -r _n; do
        [ -n "$_n" ] || continue
        _v="$(lfa_gpu_conf_get "$_n" NEED_VIRGL 2>/dev/null || true)"
        [ "${_v:-1}" = "0" ] || return 0
    done < <(pd_instances)
    return 1
}

lfa_gpu_resolve_targets() {  # $1 = 1 for --all
    LFA_GPU_TARGETS=()
    if [ "$1" = "1" ]; then
        mapfile -t LFA_GPU_TARGETS < <(pd_instances)
    else
        select_installed_instance || return 1
        [ -n "${INSTANCE_NAME:-}" ] || return 1
        LFA_GPU_TARGETS=("$INSTANCE_NAME")
    fi
    if [ ${#LFA_GPU_TARGETS[@]} -eq 0 ]; then
        echo "[!] No distributions are installed." >&2
        return 1
    fi
    return 0
}

lfa_gpu_set_one() {  # $1 = instance, $2 = 1/0
    local _name="$1" _value="$2" _backend _old
    LFA_GPU_SET_CHANGED=0
    lfa_gpu_require_conf "$_name" || return 1
    _backend="$(lfa_gpu_conf_get "$_name" SERVER 2>/dev/null || true)"
    if [ "$_value" = "1" ] && [ "$_backend" = "vnc" ]; then
        echo "[!] $_name uses VNC. GPU rendering needs Termux:X11." >&2
        echo "    Switch first: lfa switch x11 -i $_name" >&2
        return 1
    fi
    _old="$(lfa_gpu_conf_get "$_name" NEED_VIRGL 2>/dev/null || true)"
    [ -n "$_old" ] || _old="1"
    if [ "$_old" = "$_value" ]; then
        if [ "$_value" = "1" ]; then
            echo "[i] $_name already has VirGL enabled."
        else
            echo "[i] $_name already has VirGL disabled."
        fi
        return 0
    fi
    lfa_gpu_conf_set "$_name" NEED_VIRGL "$_value" || {
        echo "[!] Could not write NEED_VIRGL for $_name." >&2
        return 1
    }
    LFA_GPU_SET_CHANGED=1
    if [ "$_value" = "1" ]; then
        echo "[ok] VirGL enabled for $_name."
    else
        echo "[ok] VirGL disabled for $_name."
    fi
    return 0
}

lfa_gpu_any_desktop_running() {
    local _n
    for _n in "$@"; do
        lfa_gpu_desktop_running "$_n" && return 0
    done
    return 1
}

lfa_gpu_restart_targets() {  # $1 = ask|yes|no, rest = instances
    local _mode="$1"; shift
    local -a _running=()
    local _n _a _rc=0
    LFA_GPU_RESTARTED=0
    for _n in "$@"; do
        if lfa_gpu_desktop_running "$_n"; then
            _running+=("$_n")
        fi
    done
    [ ${#_running[@]} -gt 0 ] || return 0
    if [ "$_mode" = "no" ]; then
        for _n in "${_running[@]}"; do
            printf '  Change saved. Apply later with: lfa start --desktop -i %s --restart\n' "$_n"
        done
        return 0
    fi
    if [ "$_mode" = "ask" ]; then
        if [ -t 0 ] && [ "${LFA_NONINTERACTIVE:-0}" != "1" ]; then
            printf 'Restart the running desktop now to apply? [y/N] '
            _a=""
            read -r _a || true
            case "$_a" in
                y|Y|yes|YES) ;;
                *)
                    for _n in "${_running[@]}"; do
                        printf '  Change saved. Apply later with: lfa start --desktop -i %s --restart\n' "$_n"
                    done
                    return 0 ;;
            esac
        else
            for _n in "${_running[@]}"; do
                printf '  Change saved. Apply later with: lfa start --desktop -i %s --restart\n' "$_n"
            done
            return 0
        fi
    fi
    for _n in "${_running[@]}"; do
        if [ -x "$PREFIX/bin/lfa" ]; then
            echo "  Restarting $_n..."
            if "$PREFIX/bin/lfa" start -i "$_n" --desktop --restart --no-notice >/dev/null 2>&1; then
                LFA_GPU_RESTARTED=1
            else
                echo "[!] Restart failed for $_n. Run: lfa start --desktop -i $_n --restart" >&2
                _rc=1
            fi
        else
            echo "[!] $PREFIX/bin/lfa is missing; restart $_n manually." >&2
            _rc=1
        fi
    done
    return "$_rc"
}

lfa_gpu_status_one() {  # $1 = instance
    local _name="$1" _backend _need _pkg="missing" _server="stopped"
    local _desktop="stopped" _renderer="not probed" _verdict _probe _version _pstate=""
    local _video=""
    _backend="$(lfa_gpu_conf_get "$_name" SERVER 2>/dev/null || true)"
    [ -n "$_backend" ] || _backend="none"
    _need="$(lfa_gpu_conf_get "$_name" NEED_VIRGL 2>/dev/null || true)"
    [ -n "$_need" ] || _need="1"
    if lfa_gpu_virgl_available; then
        _pkg="installed"
    fi
    if lfa_gpu_server_running; then
        _server="running"
    fi
    if lfa_gpu_desktop_running "$_name"; then
        _desktop="running"
    fi
    if [ "$_backend" = "none" ]; then
        _renderer="not applicable"
    elif [ "$_need" = "0" ]; then
        _renderer="llvmpipe (VirGL disabled)"
    elif [ "$_backend" = "vnc" ]; then
        _renderer="software (VNC backend)"
    elif [ "$_desktop" = "running" ] && [ "$_server" = "running" ] && [ "$_pkg" = "installed" ]; then
        _probe="$(lfa_gpu_probe_guest "$_name" "$(lfa_gpu_user_for "$_name")")"
        _renderer="${_probe%%|*}"
        _version="$(printf '%s' "$_probe" | cut -d'|' -f2)"
        _pstate="$(printf '%s' "$_probe" | cut -d'|' -f3)"
        if [ -n "$_version" ]; then
            _renderer="$_renderer ($_version)"
        fi
    fi
    if [ "$_backend" = "none" ]; then
        _verdict="no desktop backend configured"
    elif [ "$_backend" = "vnc" ] && [ "$_need" != "0" ]; then
        _verdict="software (VNC cannot use VirGL)"
    elif [ "$_need" = "0" ]; then
        _verdict="software (VirGL disabled)"
    elif [ "$_pkg" != "installed" ]; then
        _verdict="GPU unavailable (virglrenderer-android missing)"
    elif [ "$_server" != "running" ]; then
        _verdict="GPU not active (server stopped)"
    elif [ "$_desktop" != "running" ]; then
        _verdict="GPU configured, desktop stopped"
    else
        case "$_renderer" in
            virgl*) _verdict="GPU rendering active" ;;
            llvmpipe*) _verdict="software fallback (llvmpipe)" ;;
            *)
                if [ "$_pstate" = "missing" ]; then
                    _verdict="GPU state unknown (install mesa-utils)"
                else
                    _verdict="GPU state unknown (probe failed)"
                fi ;;
        esac
    fi
    echo "  instance: $_name"
    echo "    display:  $(lfa_gpu_slot_display "$_name")"
    echo "    backend:  $_backend"
    echo "    config:   NEED_VIRGL=$_need"
    echo "    package:  $_pkg"
    echo "    server:   $_server"
    echo "    desktop:  $_desktop"
    echo "    renderer: $_renderer"
    if declare -F lfa_codec_status >/dev/null 2>&1; then
        # `status` exits nonzero when the codec is not enabled; that must not
        # abort the GPU report under `set -e` and `pipefail`.
        _video="$(lfa_codec_status -i "$_name" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" || true
        if [ -n "$_video" ]; then
            echo "    video:    $_video"
        fi
    fi
    echo "    verdict:  $_verdict"
}

lfa_gpu_status() {
    local _all=0 _name
    local -a _list=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_gpu_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    echo "GPU acceleration"
    if [ -n "${CLI_INSTANCE:-}" ]; then
        if ! lfa_gpu_instance_exists "$CLI_INSTANCE"; then
            echo "No installed distribution named '$CLI_INSTANCE'." >&2
            return 1
        fi
        _list=("$CLI_INSTANCE")
    else
        mapfile -t _list < <(pd_instances)
    fi
    if [ ${#_list[@]} -eq 0 ]; then
        echo "  No distributions installed."
        return 1
    fi
    for _name in "${_list[@]}"; do
        lfa_gpu_status_one "$_name"
    done
    return 0
}

lfa_gpu_on() {
    local _all=0 _restart="ask" _name _rc=0 _usable=0 _backend
    local -a _targets=() _changed_targets=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            --restart)
                if [ "$_restart" = "no" ]; then
                    echo "--restart and --no-restart cannot be used together." >&2
                    return 2
                fi
                _restart="yes"; shift ;;
            --no-restart)
                if [ "$_restart" = "yes" ]; then
                    echo "--restart and --no-restart cannot be used together." >&2
                    return 2
                fi
                _restart="no"; shift ;;
            -h|--help) lfa_gpu_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    lfa_gpu_resolve_targets "$_all" || return 1
    _targets=("${LFA_GPU_TARGETS[@]}")
    for _name in "${_targets[@]}"; do
        _backend="$(lfa_gpu_conf_get "$_name" SERVER 2>/dev/null || true)"
        if [ "$_backend" = "vnc" ]; then
            echo "[!] $_name uses VNC. GPU rendering needs Termux:X11." >&2
            echo "    Switch first: lfa switch x11 -i $_name" >&2
            _rc=1
        else
            _usable=1
        fi
    done
    if [ "$_usable" = "0" ]; then
        return 1
    fi
    if ! lfa_gpu_virgl_available; then
        echo "[*] Installing virglrenderer-android..."
        if command -v pkg >/dev/null 2>&1; then
            pkg install -y virglrenderer-android || {
                echo "[!] Could not install virglrenderer-android." >&2
                return 1
            }
        else
            echo "[!] virglrenderer-android is missing. Install it in Termux:" >&2
            echo "    pkg install virglrenderer-android" >&2
            return 1
        fi
    fi
    for _name in "${_targets[@]}"; do
        _backend="$(lfa_gpu_conf_get "$_name" SERVER 2>/dev/null || true)"
        [ "$_backend" = "vnc" ] && continue
        LFA_GPU_SET_CHANGED=0
        if lfa_gpu_set_one "$_name" 1; then
            if [ "$LFA_GPU_SET_CHANGED" = "1" ]; then
                _changed_targets+=("$_name")
            fi
        else
            _rc=1
        fi
    done
    if [ ${#_changed_targets[@]} -gt 0 ]; then
        lfa_gpu_restart_targets "$_restart" "${_changed_targets[@]}" || _rc=1
    fi
    return "$_rc"
}

lfa_gpu_off() {
    local _all=0 _restart="ask" _name _rc=0
    local -a _targets=() _changed_targets=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            --restart)
                if [ "$_restart" = "no" ]; then
                    echo "--restart and --no-restart cannot be used together." >&2
                    return 2
                fi
                _restart="yes"; shift ;;
            --no-restart)
                if [ "$_restart" = "yes" ]; then
                    echo "--restart and --no-restart cannot be used together." >&2
                    return 2
                fi
                _restart="no"; shift ;;
            -h|--help) lfa_gpu_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    lfa_gpu_resolve_targets "$_all" || return 1
    _targets=("${LFA_GPU_TARGETS[@]}")
    for _name in "${_targets[@]}"; do
        LFA_GPU_SET_CHANGED=0
        if lfa_gpu_set_one "$_name" 0; then
            if [ "$LFA_GPU_SET_CHANGED" = "1" ]; then
                _changed_targets+=("$_name")
            fi
        else
            _rc=1
        fi
    done
    if [ ${#_changed_targets[@]} -gt 0 ]; then
        lfa_gpu_restart_targets "$_restart" "${_changed_targets[@]}" || _rc=1
    fi
    if ! lfa_gpu_any_enabled; then
        if [ "${LFA_GPU_RESTARTED:-0}" = "1" ] || ! lfa_gpu_any_desktop_running "${_targets[@]}"; then
            if lfa_gpu_server_running; then
                echo "  Stopping the VirGL server..."
                pkill -f '^virgl_test_server' 2>/dev/null || true
            fi
        fi
    fi
    return "$_rc"
}

lfa_gpu_test() {
    local _all=0 _name _rc=0 _user _out _renderer _version _need
    local -a _targets=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_gpu_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "${CLI_INSTANCE:-}" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    lfa_gpu_resolve_targets "$_all" || return 1
    _targets=("${LFA_GPU_TARGETS[@]}")
    echo "GPU test"
    for _name in "${_targets[@]}"; do
        echo "  instance: $_name"
        lfa_gpu_require_conf "$_name" || {
            _rc=1
            continue
        }
        if ! lfa_gpu_desktop_running "$_name"; then
            echo "[!] Desktop is not running. Start it: lfa start --desktop -i $_name" >&2
            _rc=1
            continue
        fi
        _user="$(lfa_gpu_user_for "$_name")"
        _need="$(lfa_gpu_conf_get "$_name" NEED_VIRGL 2>/dev/null || true)"
        [ -n "$_need" ] || _need="1"
        _out="$(lfa_gpu_guest_probe_output "$_name" "$_user" "$_need")" || true
        case "$_out" in
            *LFA_GPU_NO_TOOLS*)
                echo "[!] glxinfo/eglinfo/glxgears is missing in $_name." >&2
                echo "    Install mesa-utils (mesa-demos on Fedora/openSUSE)." >&2
                _rc=1
                continue ;;
        esac
        printf '%s\n' "$_out" | sed 's/^/    /'
        _renderer="$(lfa_gpu_renderer_from_output "$_out")"
        _version="$(lfa_gpu_version_from_output "$_out")" || true
        case "$_renderer" in
            virgl)
                echo "    result:   GPU rendering active${_version:+ ($_version)}" ;;
            llvmpipe)
                if [ "$_need" = "0" ]; then
                    echo "    result:   software fallback (llvmpipe, VirGL disabled)"
                else
                    echo "    result:   software fallback (llvmpipe), but VirGL is enabled"
                    _rc=1
                fi ;;
            *)
                echo "    result:   renderer not detected"
                _rc=1 ;;
        esac
    done
    return "$_rc"
}

lfa_gpu_usage() {
    cat <<'HELP'
GPU acceleration for the desktop (VirGL)

Usage: lfa gpu <command> [options]

  status [-i NAME] [--all]   show whether GPU rendering is enabled and working
  on [-i NAME] [--all]       enable VirGL for one instance or all of them
  off [-i NAME] [--all]      force software rendering (llvmpipe)
  test [-i NAME] [--all]     run the guest renderer probe
  compute <status|test>      experimental Vulkan compute over Venus

Options:
  -i, --instance NAME        select the distribution
  --all                      every installed distribution (status/on/off/test)
  --restart                  on/off: restart a running desktop without asking
  --no-restart               on/off: save the change and leave the desktop running
  -h, --help                 show this help

Examples:
  lfa gpu status
  lfa gpu on -i ubuntu
  lfa gpu off --all --no-restart
  lfa gpu test -i ubuntu
  lfa gpu compute status -i ubuntu
  lfa gpu compute test -i ubuntu --iterations 100

Notes:
  VirGL uses the phone GPU for OpenGL drawing through Android EGL/GLES.
  It does not expose a stable Vulkan, OpenCL, CUDA, or vendor compute runtime
  to the container. Use Termux:X11, not VNC, for the accelerated desktop.
  `lfa gpu compute` is an experimental Vulkan compute probe over Venus.
  Video decode is separate: see `lfa codec`.
HELP
}

lfa_cli_gpu() {
    local _cmd="${1:-help}"
    if [ $# -gt 0 ]; then
        shift
    fi
    case "$_cmd" in
        status|st) lfa_gpu_status "$@" ;;
        on|enable) lfa_gpu_on "$@" ;;
        off|disable) lfa_gpu_off "$@" ;;
        test|check) lfa_gpu_test "$@" ;;
        compute)
            if ! declare -F lfa_gpu_compute_status >/dev/null 2>&1; then
                echo "GPU compute is not available in this build (lib/lfa-gpu-compute.sh missing)." >&2
                return 1
            fi
            local _sub="${1:-help}"
            [ $# -gt 0 ] && shift || true
            case "$_sub" in
                status|st) lfa_gpu_compute_status "$@" ;;
                test|check) lfa_gpu_compute_test "$@" ;;
                help|-h|--help) lfa_gpu_compute_usage ;;
                *) echo "Unknown compute command: $_sub" >&2; lfa_gpu_compute_usage >&2; return 2 ;;
            esac ;;
        help|-h|--help) lfa_gpu_usage ;;
        *) echo "Unknown gpu command: $_cmd" >&2; lfa_gpu_usage >&2; return 2 ;;
    esac
}
