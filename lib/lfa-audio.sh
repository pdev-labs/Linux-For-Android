#!/bin/bash
# Low-latency Android audio output for `lfa audio`.
#
# Termux's PulseAudio package ships `module-aaudio-sink` (the Android AAudio
# native output path) and `module-sles-sink` (OpenSL ES) with a `latency`
# argument.  `lfa audio enable` loads a dedicated low-latency sink on the
# default or selected instance's PulseAudio server, switches that server's
# default sink to it, and saves the preference so the slot launcher re-applies
# it after a desktop/audio-server restart.  `disable` unloads only the
# recorded module and restores the saved default sink.
#
# Runtime state lives under $PREFIX/tmp/lfa-audio (override LFA_AUDIO_DIR);
# persistent preferences live under $PREFIX/var/lib/lfa/audio (override
# LFA_AUDIO_CONFIG_DIR).  No kernel/ALSA device, root, persistent package
# install or native binary is needed.  The existing PulseAudio TCP path stays
# the fallback whenever low-latency mode is disabled or AAudio is unavailable.

LFA_AUDIO_DIR="${LFA_AUDIO_DIR:-$PREFIX/tmp/lfa-audio}"
LFA_AUDIO_CONFIG_DIR="${LFA_AUDIO_CONFIG_DIR:-$PREFIX/var/lib/lfa/audio}"
LFA_AUDIO_SINK="lfa_lowlat"

lfa_audio_error() {
    echo "[!] $*" >&2
}

lfa_audio_usage() {
    cat <<'AUDIOHELP'
Usage: lfa audio <command> [options]

  status [-i NAME] [--json]
                           show the low-latency preference, server and sink
  doctor [-i NAME]         check pactl, PulseAudio and the latency modules
  enable|on [-i NAME] [--backend auto|aaudio|sles]
            [--latency-ms MS] [--rate HZ] [--pm 0|1|2] [--save-only]
                           load the low-latency sink (AAudio by default,
                           OpenSL ES fallback) and make it the default sink;
                           the preference is re-applied when the slot starts
  disable|off [-i NAME]    unload the recorded sink and restore the previous
                           default; removes the saved preference
  apply [-i NAME]          re-apply the saved preference to a running server
  benchmark [-i NAME] [--backend auto|aaudio|sles] [--latency-ms MS]
            [--rate HZ] [--pm 0|1|2] [--seconds N] [--json]
                           play silent PCM through a temporary low-latency
                           sink and report both the configured buffer and
                           the measured software path timing
  clean                    unload active sinks and remove $PREFIX/tmp/lfa-audio
  help | -h                show this help

How it works:
  module-aaudio-sink sink_name=lfa_lowlat latency=MS rate=HZ pm=PM
  # fallback when module-aaudio-sink is missing or fails:
  module-sles-sink sink_name=lfa_lowlat latency=MS rate=HZ

  pactl set-default-sink lfa_lowlat

With no -i, the target is the default PulseAudio server (honoring
PULSE_SERVER).  With -i NAME, the target is that instance's slot PulseAudio
server and its port; the preference is saved for future starts even if that
server is not running yet.  `lfa audio status` and `doctor` are read-only.

This is a userspace PulseAudio sink module backed by Android AAudio/OpenSL ES,
not a kernel/ALSA driver.  The benchmark measures the configured software
buffer and playback completion, not acoustic latency through a speaker or
headset, and it does not promise 20-40 ms end-to-end.  The guest keeps using
its PulseAudio connection; no package is installed persistently and the
microphone path is separate.
AUDIOHELP
}

lfa_audio_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_audio_have() {
    command -v "$1" >/dev/null 2>&1
}

lfa_audio_valid_backend() {
    case "${1:-}" in
        auto|aaudio|sles) return 0 ;;
        *) return 1 ;;
    esac
}

lfa_audio_validate_options() { # backend latency_ms rate pm
    local _backend="$1" _lat="$2" _rate="$3" _pm="$4"
    if ! lfa_audio_valid_backend "$_backend"; then
        lfa_audio_error "Audio backend must be auto, aaudio or sles."
        return 2
    fi
    case "$_lat" in ''|*[!0-9]*) lfa_audio_error "Latency must be a number of milliseconds (for example 20)."; return 2 ;; esac
    if [ "$_lat" -lt 1 ] || [ "$_lat" -gt 1000 ]; then
        lfa_audio_error "Latency must be between 1 and 1000 ms."
        return 2
    fi
    case "$_rate" in ''|*[!0-9]*) lfa_audio_error "Sample rate must be a number (for example 48000)."; return 2 ;; esac
    if [ "$_rate" -lt 8000 ] || [ "$_rate" -gt 192000 ]; then
        lfa_audio_error "Sample rate must be between 8000 and 192000 Hz."
        return 2
    fi
    case "$_pm" in ''|*[!0-9]*) lfa_audio_error "AAudio performance mode must be 0, 1 or 2."; return 2 ;; esac
    if [ "$_pm" -lt 0 ] || [ "$_pm" -gt 2 ]; then
        lfa_audio_error "AAudio performance mode must be 0, 1 or 2."
        return 2
    fi
    return 0
}

lfa_audio_instance_exists() {
    local _id="$1" _base
    [ -n "$_id" ] || return 1
    for _base in \
        "$PREFIX/var/lib/proot-distro/containers" \
        "$PREFIX/var/lib/proot-distro/installed-rootfs"; do
        if [ -d "$_base/$_id/rootfs" ] || [ -e "$_base/$_id/etc" ]; then
            return 0
        fi
    done
    return 1
}

lfa_audio_target_key() { # $1 instance (empty = default)
    if [ -n "${1:-}" ]; then
        printf 'instance-%s\n' "$1"
    else
        printf 'default\n'
    fi
}

lfa_audio_target_server() { # $1 instance (empty = default)
    local _inst="${1:-}"
    if [ -z "$_inst" ]; then
        printf '%s\n' "${PULSE_SERVER:-}"
        return 0
    fi
    if declare -F lfa_slots_load_default >/dev/null 2>&1; then
        lfa_slots_load_default "$_inst" >/dev/null 2>&1 || true
        printf '%s\n' "${LFA_SLOT_PULSE_SERVER:-127.0.0.1}"
    else
        printf '127.0.0.1\n'
    fi
}

lfa_audio_target_label() { # $1 instance (empty = default)
    if [ -n "${1:-}" ]; then
        printf 'instance %s\n' "$1"
    else
        printf 'default PulseAudio\n'
    fi
}

lfa_audio_config_file() { # $1 instance (empty = default)
    printf '%s/%s.conf\n' "$LFA_AUDIO_CONFIG_DIR" "$(lfa_audio_target_key "${1:-}")"
}

lfa_audio_state_file() { # $1 instance (empty = default)
    printf '%s/%s.conf\n' "$LFA_AUDIO_DIR" "$(lfa_audio_target_key "${1:-}")"
}

lfa_audio_log_file() { # $1 instance (empty = default)
    printf '%s/%s.log\n' "$LFA_AUDIO_DIR" "$(lfa_audio_target_key "${1:-}")"
}

lfa_audio_file_get() { # $1 file, $2 key
    local _f="$1" _k="$2"
    [ -r "$_f" ] || return 0
    sed -n "s/^${_k}=//p" "$_f" 2>/dev/null | tail -n 1
}

lfa_audio_conf_get() { # $1 instance, $2 key
    lfa_audio_file_get "$(lfa_audio_config_file "${1:-}")" "$2"
}

lfa_audio_state_get() { # $1 instance, $2 key
    lfa_audio_file_get "$(lfa_audio_state_file "${1:-}")" "$2"
}

lfa_audio_conf_write() { # instance backend latency rate pm
    local _inst="${1:-}" _backend="$2" _lat="$3" _rate="$4" _pm="$5"
    local _dir="$LFA_AUDIO_CONFIG_DIR" _f _tmp
    mkdir -p "$_dir" 2>/dev/null || {
        lfa_audio_error "Could not create low-latency config directory $_dir."
        return 1
    }
    chmod 700 "$_dir" 2>/dev/null || true
    _f="$(lfa_audio_config_file "$_inst")"
    _tmp="$_f.tmp.$$"
    {
        printf '# LFA low-latency audio preference (managed by lfa-audio.sh)\n'
        printf 'ENABLED=1\n'
        printf 'TARGET=%s\n' "${_inst:-default}"
        printf 'BACKEND=%s\n' "$_backend"
        printf 'LATENCY_MS=%s\n' "$_lat"
        printf 'RATE=%s\n' "$_rate"
        printf 'PM=%s\n' "$_pm"
    } > "$_tmp" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        lfa_audio_error "Could not write low-latency preference $_f."
        return 1
    }
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_f" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        lfa_audio_error "Could not install low-latency preference $_f."
        return 1
    }
    return 0
}

lfa_audio_state_write() { # instance module backend requested backend latency rate pm prev server label sink
    local _inst="${1:-}" _module="$2" _backend="$3" _req="$4" _lat="$5"
    local _rate="$6" _pm="$7" _prev="$8" _server="$9" _label="${10}" _sink="${11}"
    local _dir="$LFA_AUDIO_DIR" _f _tmp
    mkdir -p "$_dir" 2>/dev/null || return 1
    chmod 700 "$_dir" 2>/dev/null || true
    _f="$(lfa_audio_state_file "$_inst")"
    _tmp="$_f.tmp.$$"
    {
        printf '# LFA low-latency audio runtime state (managed by lfa-audio.sh)\n'
        printf 'RUNNING=1\n'
        printf 'TARGET=%s\n' "${_inst:-default}"
        printf 'SERVER=%s\n' "$_server"
        printf 'LABEL=%s\n' "$_label"
        printf 'MODULE_ID=%s\n' "$_module"
        printf 'SINK_NAME=%s\n' "$_sink"
        printf 'BACKEND=%s\n' "$_backend"
        printf 'REQUESTED_BACKEND=%s\n' "$_req"
        printf 'LATENCY_MS=%s\n' "$_lat"
        printf 'RATE=%s\n' "$_rate"
        printf 'PM=%s\n' "$_pm"
        printf 'PREV_DEFAULT=%s\n' "$_prev"
    } > "$_tmp" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_f" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }
    return 0
}

lfa_audio_pactl() { # $1 server (empty = default env); rest = pactl args
    local _srv="$1"
    shift
    if [ -n "$_srv" ]; then
        PULSE_SERVER="$_srv" pactl "$@"
    else
        pactl "$@"
    fi
}

lfa_audio_reachable() { # $1 server
    lfa_audio_have pactl || return 1
    lfa_audio_pactl "$1" info >/dev/null 2>&1
}

lfa_audio_module_path() { # $1 module name without .so
    local _name="$1" _p
    for _p in \
        "$PREFIX/lib/pulseaudio/modules/$_name.so" \
        "$PREFIX/lib/pulse/modules/$_name.so" \
        "$PREFIX/lib"/pulse-*/modules/"$_name.so"; do
        if [ -f "$_p" ]; then
            printf '%s\n' "$_p"
            return 0
        fi
    done
    return 1
}

lfa_audio_have_module() {
    lfa_audio_module_path "$1" >/dev/null 2>&1
}

lfa_audio_pipewire_available() {
    lfa_audio_have pipewire || lfa_audio_have pipewire-pulse || lfa_audio_have pw-cli
}

lfa_audio_pipewire_note() {
    if lfa_audio_pipewire_available; then
        printf 'installed (PulseAudio AAudio module path is still used)\n'
    else
        printf 'not installed (optional; PulseAudio AAudio path is used)\n'
    fi
}

lfa_audio_get_default_sink() { # $1 server
    local _srv="$1" _cur=""
    _cur="$(lfa_audio_pactl "$_srv" get-default-sink 2>/dev/null | tail -n 1 || true)"
    _cur="$(printf '%s' "$_cur" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ -z "$_cur" ]; then
        _cur="$(lfa_audio_pactl "$_srv" info 2>/dev/null | sed -n 's/^Default Sink:[[:space:]]*//p' | tail -n 1 || true)"
        _cur="$(printf '%s' "$_cur" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    fi
    printf '%s\n' "$_cur"
}

lfa_audio_module_present() { # $1 server, $2 module id
    local _srv="$1" _id="$2" _list
    [ -n "$_id" ] || return 1
    _list="$(lfa_audio_pactl "$_srv" list short modules 2>/dev/null || true)"
    [ -n "$_list" ] || return 1
    printf '%s\n' "$_list" | awk -v id="$_id" '$1 == id { found=1 } END { exit !found }'
}

lfa_audio_load_module() { # $1 server, $2 module, $3 log, rest = module args; prints id
    local _srv="$1" _mod="$2" _log="$3" _out _id
    shift 3
    _out="$(lfa_audio_pactl "$_srv" load-module "$_mod" "$@" 2>>"$_log" || true)"
    _id="$(printf '%s\n' "$_out" | tail -n 1 | tr -d '[:space:]')"
    case "$_id" in
        ''|*[!0-9]*) return 1 ;;
    esac
    printf '%s\n' "$_id"
}

lfa_audio_load_selected() { # backend sink server latency rate pm log
    local _backend="$1" _sink="$2" _srv="$3" _lat="$4" _rate="$5" _pm="$6" _log="$7"
    local _id=""
    LFA_AUDIO_LOADED_BACKEND=""
    LFA_AUDIO_LOADED_MODULE=""
    case "$_backend" in
        aaudio)
            if ! lfa_audio_have_module module-aaudio-sink; then
                echo "module-aaudio-sink is not installed" >> "$_log" 2>/dev/null || true
                return 1
            fi
            _id="$(lfa_audio_load_module "$_srv" module-aaudio-sink "$_log" \
                "sink_name=$_sink" "latency=$_lat" "rate=$_rate" "pm=$_pm" || true)"
            [ -n "$_id" ] || return 1
            LFA_AUDIO_LOADED_BACKEND="aaudio"
            LFA_AUDIO_LOADED_MODULE="$_id"
            return 0
            ;;
        sles)
            if ! lfa_audio_have_module module-sles-sink; then
                echo "module-sles-sink is not installed" >> "$_log" 2>/dev/null || true
                return 1
            fi
            _id="$(lfa_audio_load_module "$_srv" module-sles-sink "$_log" \
                "sink_name=$_sink" "latency=$_lat" "rate=$_rate" || true)"
            [ -n "$_id" ] || return 1
            LFA_AUDIO_LOADED_BACKEND="sles"
            LFA_AUDIO_LOADED_MODULE="$_id"
            return 0
            ;;
        auto)
            if lfa_audio_have_module module-aaudio-sink; then
                _id="$(lfa_audio_load_module "$_srv" module-aaudio-sink "$_log" \
                    "sink_name=$_sink" "latency=$_lat" "rate=$_rate" "pm=$_pm" || true)"
                if [ -n "$_id" ]; then
                    LFA_AUDIO_LOADED_BACKEND="aaudio"
                    LFA_AUDIO_LOADED_MODULE="$_id"
                    return 0
                fi
                echo "AAudio sink module failed; trying OpenSL ES latency fallback" >> "$_log" 2>/dev/null || true
            else
                echo "AAudio sink module unavailable; trying OpenSL ES latency fallback" >> "$_log" 2>/dev/null || true
            fi
            if lfa_audio_have_module module-sles-sink; then
                _id="$(lfa_audio_load_module "$_srv" module-sles-sink "$_log" \
                    "sink_name=$_sink" "latency=$_lat" "rate=$_rate" || true)"
                if [ -n "$_id" ]; then
                    LFA_AUDIO_LOADED_BACKEND="sles"
                    LFA_AUDIO_LOADED_MODULE="$_id"
                    return 0
                fi
            fi
            return 1
            ;;
    esac
    return 1
}

lfa_audio_unload_active_target() { # $1 instance; unload state if present
    local _inst="${1:-}" _st _server _module _sink _prev _cur=""
    _st="$(lfa_audio_state_file "$_inst")"
    [ -r "$_st" ] || return 1
    _server="$(lfa_audio_file_get "$_st" SERVER)"
    _module="$(lfa_audio_file_get "$_st" MODULE_ID)"
    _sink="$(lfa_audio_file_get "$_st" SINK_NAME)"
    _prev="$(lfa_audio_file_get "$_st" PREV_DEFAULT)"
    if lfa_audio_have pactl; then
        if [ -n "$_module" ]; then
            lfa_audio_pactl "$_server" unload-module "$_module" >/dev/null 2>&1 || true
        fi
        if [ -n "$_prev" ] && [ -n "$_sink" ]; then
            _cur="$(lfa_audio_get_default_sink "$_server" || true)"
            if [ "$_cur" = "$_sink" ]; then
                lfa_audio_pactl "$_server" set-default-sink "$_prev" >/dev/null 2>&1 || true
            fi
        fi
    fi
    rm -f "$_st" 2>/dev/null || true
    LFA_AUDIO_UNLOAD_MODULE="$_module"
    LFA_AUDIO_UNLOAD_PREV="$_prev"
    return 0
}

lfa_audio_apply_core() { # instance backend latency rate pm server label log
    local _inst="${1:-}" _req="$2" _lat="$3" _rate="$4" _pm="$5"
    local _srv="$6" _label="$7" _log="$8"
    local _st _sreq="" _slat="" _srate="" _spm="" _smod="" _sbackend="" _sink="$LFA_AUDIO_SINK"
    local _old_prev="" _prev="" _module="" _actual=""
    mkdir -p "$LFA_AUDIO_DIR" 2>/dev/null || {
        lfa_audio_error "Could not create runtime directory $LFA_AUDIO_DIR."
        return 1
    }
    chmod 700 "$LFA_AUDIO_DIR" 2>/dev/null || true
    : >> "$_log" 2>/dev/null || true
    _st="$(lfa_audio_state_file "$_inst")"
    if [ -r "$_st" ]; then
        _sreq="$(lfa_audio_file_get "$_st" REQUESTED_BACKEND)"
        _slat="$(lfa_audio_file_get "$_st" LATENCY_MS)"
        _srate="$(lfa_audio_file_get "$_st" RATE)"
        _spm="$(lfa_audio_file_get "$_st" PM)"
        _smod="$(lfa_audio_file_get "$_st" MODULE_ID)"
        _sbackend="$(lfa_audio_file_get "$_st" BACKEND)"
        _old_prev="$(lfa_audio_file_get "$_st" PREV_DEFAULT)"
        if [ "$(lfa_audio_file_get "$_st" RUNNING)" = "1" ] && \
           [ "$_sreq" = "$_req" ] && [ "$_slat" = "$_lat" ] && \
           [ "$_srate" = "$_rate" ] && [ "$_spm" = "$_pm" ] && \
           lfa_audio_module_present "$_srv" "$_smod"; then
            echo "Low-latency audio already active on $_label (sink $_sink, module $_smod, backend $_sbackend)."
            return 0
        fi
        if ! lfa_audio_unload_active_target "$_inst"; then
            rm -f "$_st" 2>/dev/null || true
        fi
    fi
    # PulseAudio's device-restore can make a newly loaded sink with the same
    # name the default again. Remember the old default before loading the
    # replacement rather than reading our own sink back as the previous one.
    if [ -n "$_old_prev" ] && [ "$_old_prev" != "$_sink" ]; then
        _prev="$_old_prev"
    else
        _prev="$(lfa_audio_get_default_sink "$_srv" || true)"
        [ "$_prev" = "$_sink" ] && _prev=""
    fi
    lfa_audio_load_selected "$_req" "$_sink" "$_srv" "$_lat" "$_rate" "$_pm" "$_log" || {
        lfa_audio_error "Could not load a low-latency audio sink on $_label. See $_log"
        tail -n 8 "$_log" >&2 2>/dev/null || true
        return 1
    }
    _actual="$LFA_AUDIO_LOADED_BACKEND"
    _module="$LFA_AUDIO_LOADED_MODULE"
    if ! lfa_audio_pactl "$_srv" set-default-sink "$_sink" >/dev/null 2>&1; then
        lfa_audio_pactl "$_srv" unload-module "$_module" >/dev/null 2>&1 || true
        lfa_audio_error "Could not switch the default sink to $_sink on $_label."
        return 1
    fi
    if ! lfa_audio_state_write "$_inst" "$_module" "$_actual" "$_req" \
        "$_lat" "$_rate" "$_pm" "$_prev" "$_srv" "$_label" "$_sink"; then
        lfa_audio_pactl "$_srv" unload-module "$_module" >/dev/null 2>&1 || true
        if [ -n "$_prev" ]; then
            lfa_audio_pactl "$_srv" set-default-sink "$_prev" >/dev/null 2>&1 || true
        fi
        lfa_audio_error "Could not save low-latency audio state."
        return 1
    fi
    echo "Low-latency audio enabled on $_label: sink $_sink (module $_module, backend $_actual, fixed latency ${_lat} ms, rate ${_rate} Hz, pm ${_pm})."
    if [ "$_req" = "auto" ] && [ "$_actual" = "sles" ]; then
        echo "[i] AAudio was unavailable or failed; using the OpenSL ES latency sink fallback."
    fi
    if [ -n "$_prev" ]; then
        echo "Default sink $_sink set (was $_prev); restored on disable."
    else
        echo "Default sink $_sink set; restored on disable."
    fi
    return 0
}

lfa_audio_check_preference() { # instance; validate saved preference exists and print nothing on success
    local _inst="${1:-}" _cfg _backend _lat _rate _pm
    _cfg="$(lfa_audio_config_file "$_inst")"
    [ -r "$_cfg" ] || return 1
    [ "$(lfa_audio_file_get "$_cfg" ENABLED)" = "1" ] || return 1
    _backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
    _lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
    _rate="$(lfa_audio_file_get "$_cfg" RATE)"
    _pm="$(lfa_audio_file_get "$_cfg" PM)"
    lfa_audio_validate_options "${_backend:-auto}" "${_lat:-20}" "${_rate:-48000}" "${_pm:-1}" 2>/dev/null || return 1
    return 0
}

lfa_audio_enable() {
    local _target="" _backend="auto" _lat="20" _rate="48000" _pm="1" _save_only=0
    local _server _label _log _cfg _aa _sles _old_backend="" _old_lat="" _old_rate="" _old_pm="" _oldcfg=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { lfa_audio_error "Missing value for $1."; return 2; }
                _target="$2"; shift 2 ;;
            --backend|--latency-ms|--latency|--rate|--pm)
                [ $# -ge 2 ] || { lfa_audio_error "Missing value for $1."; return 2; }
                case "$1" in
                    --backend) _backend="$2" ;;
                    --latency-ms|--latency) _lat="$2" ;;
                    --rate) _rate="$2" ;;
                    --pm) _pm="$2" ;;
                esac
                shift 2 ;;
            --save-only|--no-apply) _save_only=1; shift ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown enable option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    lfa_audio_validate_options "$_backend" "$_lat" "$_rate" "$_pm" || return 2
    if ! lfa_audio_have pactl; then
        lfa_audio_error "pactl is not installed. In Termux run: pkg install pulseaudio"
        return 1
    fi
    _aa="$(lfa_audio_module_path module-aaudio-sink 2>/dev/null || true)"
    _sles="$(lfa_audio_module_path module-sles-sink 2>/dev/null || true)"
    case "$_backend" in
        aaudio)
            if [ -z "$_aa" ]; then
                lfa_audio_error "module-aaudio-sink is not installed (update the Termux pulseaudio package)."
                return 1
            fi
            ;;
        sles)
            if [ -z "$_sles" ]; then
                lfa_audio_error "module-sles-sink is not installed (update the Termux pulseaudio package)."
                return 1
            fi
            ;;
        auto)
            if [ -z "$_aa" ] && [ -z "$_sles" ]; then
                lfa_audio_error "No low-latency PulseAudio sink module is installed (module-aaudio-sink or module-sles-sink)."
                return 1
            fi
            ;;
    esac
    _server="$(lfa_audio_target_server "$_target")"
    _label="$(lfa_audio_target_label "$_target")"
    _cfg="$(lfa_audio_config_file "$_target")"
    _log="$(lfa_audio_log_file "$_target")"
    # Keep the previous preference so a failed apply does not destroy a
    # working setup or leave the user with no saved backend.
    if [ -f "$_cfg" ]; then
        _old_backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
        _old_lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
        _old_rate="$(lfa_audio_file_get "$_cfg" RATE)"
        _old_pm="$(lfa_audio_file_get "$_cfg" PM)"
        _oldcfg="$_cfg.lfa-old.$$"
        cp -p "$_cfg" "$_oldcfg" 2>/dev/null || _oldcfg=""
    fi
    if ! lfa_audio_conf_write "$_target" "$_backend" "$_lat" "$_rate" "$_pm"; then
        [ -n "$_oldcfg" ] && rm -f "$_oldcfg" 2>/dev/null
        return 1
    fi
    if [ "$_save_only" = "1" ]; then
        [ -n "$_oldcfg" ] && rm -f "$_oldcfg" 2>/dev/null
        echo "Low-latency audio preference saved for $_label (not applied: --save-only)."
        echo "Preference: $_cfg"
        return 0
    fi
    if ! lfa_audio_reachable "$_server"; then
        [ -n "$_oldcfg" ] && rm -f "$_oldcfg" 2>/dev/null
        echo "[i] PulseAudio is not reachable on $_label${_server:+ (PULSE_SERVER=$_server)}; low-latency preference saved and will apply when the server starts."
        return 0
    fi
    if ! lfa_audio_apply_core "$_target" "$_backend" "$_lat" "$_rate" "$_pm" "$_server" "$_label" "$_log"; then
        if [ -n "$_oldcfg" ] && [ -f "$_oldcfg" ]; then
            mv -f "$_oldcfg" "$_cfg" 2>/dev/null || cp -p "$_oldcfg" "$_cfg" 2>/dev/null || true
            rm -f "$_oldcfg" 2>/dev/null || true
            # The failed apply may have already unloaded the old active
            # sink; try to re-apply the previous working preference.
            if [ -n "$_old_backend" ]; then
                lfa_audio_apply_core "$_target" "$_old_backend" "${_old_lat:-20}" \
                    "${_old_rate:-48000}" "${_old_pm:-1}" "$_server" "$_label" "$_log" \
                    >/dev/null 2>&1 || true
            fi
        else
            rm -f "$_cfg" 2>/dev/null || true
        fi
        return 1
    fi
    [ -n "$_oldcfg" ] && rm -f "$_oldcfg" 2>/dev/null
    return 0
}

lfa_audio_apply() {
    local _target="" _server _label _log _cfg _backend _lat _rate _pm
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown apply option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    _label="$(lfa_audio_target_label "$_target")"
    if ! lfa_audio_check_preference "$_target"; then
        lfa_audio_error "Low-latency audio is not enabled for $_label; run: lfa audio enable"
        return 1
    fi
    _cfg="$(lfa_audio_config_file "$_target")"
    _backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
    _lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
    _rate="$(lfa_audio_file_get "$_cfg" RATE)"
    _pm="$(lfa_audio_file_get "$_cfg" PM)"
    _backend="${_backend:-auto}"; _lat="${_lat:-20}"; _rate="${_rate:-48000}"; _pm="${_pm:-1}"
    if ! lfa_audio_have pactl; then
        lfa_audio_error "pactl is not installed. In Termux run: pkg install pulseaudio"
        return 1
    fi
    _server="$(lfa_audio_target_server "$_target")"
    if ! lfa_audio_reachable "$_server"; then
        lfa_audio_error "PulseAudio is not reachable on $_label${_server:+ (PULSE_SERVER=$_server)}."
        return 1
    fi
    _log="$(lfa_audio_log_file "$_target")"
    lfa_audio_apply_core "$_target" "$_backend" "$_lat" "$_rate" "$_pm" "$_server" "$_label" "$_log"
}

lfa_audio_disable() {
    local _target="" _label _cfg _had_cfg=0 _had_state=0 _state
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown disable option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    _label="$(lfa_audio_target_label "$_target")"
    _cfg="$(lfa_audio_config_file "$_target")"
    _state="$(lfa_audio_state_file "$_target")"
    [ -r "$_cfg" ] && _had_cfg=1
    [ -r "$_state" ] && _had_state=1
    if [ "$_had_state" = "1" ]; then
        lfa_audio_unload_active_target "$_target" || true
    fi
    rm -f "$_cfg" 2>/dev/null || true
    if [ "$_had_state" = "1" ]; then
        if [ -n "${LFA_AUDIO_UNLOAD_MODULE:-}" ]; then
            echo "Low-latency audio disabled on $_label (unloaded module ${LFA_AUDIO_UNLOAD_MODULE}, restored ${LFA_AUDIO_UNLOAD_PREV:-previous default})."
        else
            echo "Low-latency audio disabled on $_label."
        fi
    elif [ "$_had_cfg" = "1" ]; then
        echo "Low-latency audio disabled on $_label (preference removed; nothing was active)."
    else
        echo "Low-latency audio is not enabled for $_label."
    fi
    return 0
}

lfa_audio_status() {
    local _json=0 _target="" _server _label _reachable=0 _pactl=0
    local _aa_path="" _sles_path="" _pipewire=0
    local _cfg _state _configured=0 _backend="" _lat="0" _rate="0" _pm="0"
    local _state_exists=0 _running=0 _active_backend="" _module="" _sink="" _prev="" _stale=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) _json=1; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown status option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    _server="$(lfa_audio_target_server "$_target")"
    _label="$(lfa_audio_target_label "$_target")"
    lfa_audio_have pactl && _pactl=1
    if [ "$_pactl" = "1" ] && lfa_audio_reachable "$_server"; then _reachable=1; fi
    _aa_path="$(lfa_audio_module_path module-aaudio-sink 2>/dev/null || true)"
    _sles_path="$(lfa_audio_module_path module-sles-sink 2>/dev/null || true)"
    lfa_audio_pipewire_available && _pipewire=1
    _cfg="$(lfa_audio_config_file "$_target")"
    if [ -r "$_cfg" ] && [ "$(lfa_audio_file_get "$_cfg" ENABLED)" = "1" ]; then
        _configured=1
        _backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
        _lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
        _rate="$(lfa_audio_file_get "$_cfg" RATE)"
        _pm="$(lfa_audio_file_get "$_cfg" PM)"
        _backend="${_backend:-auto}"; _lat="${_lat:-20}"; _rate="${_rate:-48000}"; _pm="${_pm:-1}"
    fi
    _state="$(lfa_audio_state_file "$_target")"
    if [ -r "$_state" ]; then
        _state_exists=1
        _active_backend="$(lfa_audio_file_get "$_state" BACKEND)"
        _module="$(lfa_audio_file_get "$_state" MODULE_ID)"
        _sink="$(lfa_audio_file_get "$_state" SINK_NAME)"
        _prev="$(lfa_audio_file_get "$_state" PREV_DEFAULT)"
        if [ "$_reachable" = "1" ] && [ "$(lfa_audio_file_get "$_state" RUNNING)" = "1" ] && \
           lfa_audio_module_present "$_server" "$_module"; then
            _running=1
        else
            _stale=1
        fi
    fi
    if [ "$_json" = "1" ]; then
        printf '{"target":"%s","label":"%s","pulse_server":"%s","configured":%s,"backend":"%s","latency_ms":%s,"rate":%s,"pm":%s,"running":%s,"stale_state":%s,"active_backend":"%s","module_id":"%s","sink_name":"%s","previous_default":"%s","reachable":%s,"pactl":%s,"aaudio_module":%s,"sles_module":%s,"pipewire":%s,"config_file":"%s","state_file":"%s","dir":"%s","honest_limit":"software buffer latency only; acoustic latency not measured"}\n' \
            "$(lfa_audio_json_escape "${_target:-default}")" \
            "$(lfa_audio_json_escape "$_label")" \
            "$(lfa_audio_json_escape "$_server")" \
            "$([ "$_configured" = "1" ] && echo true || echo false)" \
            "$(lfa_audio_json_escape "$_backend")" \
            "${_lat:-0}" "${_rate:-0}" "${_pm:-0}" \
            "$([ "$_running" = "1" ] && echo true || echo false)" \
            "$([ "$_stale" = "1" ] && echo true || echo false)" \
            "$(lfa_audio_json_escape "$([ "$_running" = "1" ] && echo "$_active_backend")")" \
            "$(lfa_audio_json_escape "$([ "$_running" = "1" ] && echo "$_module")")" \
            "$(lfa_audio_json_escape "$([ "$_running" = "1" ] && echo "$_sink")")" \
            "$(lfa_audio_json_escape "$([ "$_running" = "1" ] && echo "$_prev")")" \
            "$([ "$_reachable" = "1" ] && echo true || echo false)" \
            "$([ "$_pactl" = "1" ] && echo true || echo false)" \
            "$([ -n "$_aa_path" ] && echo true || echo false)" \
            "$([ -n "$_sles_path" ] && echo true || echo false)" \
            "$([ "$_pipewire" = "1" ] && echo true || echo false)" \
            "$(lfa_audio_json_escape "$_cfg")" \
            "$(lfa_audio_json_escape "$_state")" \
            "$(lfa_audio_json_escape "$LFA_AUDIO_DIR")"
        return 0
    fi
    echo "Low-latency audio"
    echo "  target:           $_label${_server:+ (PULSE_SERVER=$_server)}"
    echo "  pactl:            $(command -v pactl 2>/dev/null || echo missing)"
    if [ "$_reachable" = "1" ]; then
        echo "  PulseAudio:       reachable"
    else
        echo "  PulseAudio:       unreachable"
    fi
    echo "  AAudio module:    $([ -n "$_aa_path" ] && echo "available ($_aa_path)" || echo missing)"
    echo "  SLES module:      $([ -n "$_sles_path" ] && echo "available ($_sles_path)" || echo missing)"
    echo "  PipeWire:         $(lfa_audio_pipewire_note)"
    if [ "$_configured" = "1" ]; then
        echo "  preference:       enabled (backend $_backend, latency $_lat ms, rate $_rate Hz, pm $_pm)"
    else
        echo "  preference:       not configured"
    fi
    if [ "$_running" = "1" ]; then
        echo "  active sink:      ${_sink:-$LFA_AUDIO_SINK} (module $_module, backend $_active_backend, previous default ${_prev:-unknown})"
    elif [ "$_state_exists" = "1" ]; then
        echo "  active sink:      stale state (server unreachable or module gone; run lfa audio apply or disable)"
    else
        echo "  active sink:      not applied"
    fi
    echo "  runtime dir:      $LFA_AUDIO_DIR"
    echo "  config file:      $_cfg"
    echo "  guest use:        desktop/guest output through this server's default sink"
    echo "  honest limit:     software buffer latency only; acoustic latency not measured"
    return 0
}

lfa_audio_doctor() {
    local _target="" _server _label _rc=0 _aa_path="" _sles_path="" _def=""
    local _pref_backend="auto" _configured=0 _cfg _state _module=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown doctor option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    _server="$(lfa_audio_target_server "$_target")"
    _label="$(lfa_audio_target_label "$_target")"
    echo "Audio latency doctor"
    if lfa_audio_have pactl; then
        echo "  [ok] pactl: $(command -v pactl)"
    else
        echo "  [!]  pactl missing: pkg install pulseaudio"
        _rc=1
    fi
    if lfa_audio_reachable "$_server"; then
        echo "  [ok] PulseAudio: reachable on $_label${_server:+ (PULSE_SERVER=$_server)}"
        _def="$(lfa_audio_get_default_sink "$_server" || true)"
        [ -n "$_def" ] && echo "  [ok] default sink: $_def"
    else
        echo "  [!]  PulseAudio: not reachable on $_label${_server:+ (PULSE_SERVER=$_server)}"
        _rc=1
    fi
    _aa_path="$(lfa_audio_module_path module-aaudio-sink 2>/dev/null || true)"
    _sles_path="$(lfa_audio_module_path module-sles-sink 2>/dev/null || true)"
    if [ -n "$_aa_path" ]; then
        echo "  [ok] module-aaudio-sink: $_aa_path"
    else
        echo "  [!]  module-aaudio-sink missing"
    fi
    if [ -n "$_sles_path" ]; then
        echo "  [ok] module-sles-sink: $_sles_path"
    else
        echo "  [!]  module-sles-sink missing"
    fi
    echo "  [i]  PipeWire: $(lfa_audio_pipewire_note)"
    _cfg="$(lfa_audio_config_file "$_target")"
    if lfa_audio_check_preference "$_target"; then
        _configured=1
        _pref_backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
        _pref_backend="${_pref_backend:-auto}"
        echo "  [ok] low-latency preference: enabled (backend $_pref_backend, latency $(lfa_audio_file_get "$_cfg" LATENCY_MS) ms)"
    else
        echo "  [i]  low-latency preference: not configured"
    fi
    if [ -z "$_aa_path" ] && [ -z "$_sles_path" ]; then
        _rc=1
    fi
    if [ "$_pref_backend" = "aaudio" ] && [ -z "$_aa_path" ]; then
        _rc=1
    fi
    if [ "$_pref_backend" = "sles" ] && [ -z "$_sles_path" ]; then
        _rc=1
    fi
    _state="$(lfa_audio_state_file "$_target")"
    if [ -r "$_state" ] && lfa_audio_reachable "$_server"; then
        _module="$(lfa_audio_file_get "$_state" MODULE_ID)"
        if lfa_audio_module_present "$_server" "$_module"; then
            echo "  [ok] active sink: $(lfa_audio_file_get "$_state" SINK_NAME) (module $_module, backend $(lfa_audio_file_get "$_state" BACKEND))"
        else
            echo "  [i]  active sink: stale state (run lfa audio apply or disable)"
        fi
    elif [ "$_configured" = "1" ]; then
        echo "  [i]  active sink: saved preference will apply when the target server starts"
    fi
    echo "  [i]  honest limit: software buffer latency only; acoustic latency not measured"
    return "$_rc"
}

lfa_audio_benchmark() {
    local _target="" _backend="" _lat="" _rate="" _pm="" _seconds="1" _json=0
    local _server _label _log _sink _module="" _actual="" _raw
    local _t0 _t1 _wall_ms _rc=0 _conf_us="" _list _bytes
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance|--backend|--latency-ms|--latency|--rate|--pm|--seconds)
                if [ $# -lt 2 ]; then
                    lfa_audio_error "Missing value for $1."
                    return 2
                fi
                case "$1" in
                    -i|--instance) _target="$2" ;;
                    --backend) _backend="$2" ;;
                    --latency-ms|--latency) _lat="$2" ;;
                    --rate) _rate="$2" ;;
                    --pm) _pm="$2" ;;
                    --seconds) _seconds="$2" ;;
                esac
                shift 2 ;;
            --json) _json=1; shift ;;
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown benchmark option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_audio_instance_exists "$_target"; then
        lfa_audio_error "No installed instance named '$_target'."
        return 1
    fi
    if lfa_audio_check_preference "$_target"; then
        local _cfg
        _cfg="$(lfa_audio_config_file "$_target")"
        [ -n "$_backend" ] || _backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
        [ -n "$_lat" ] || _lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
        [ -n "$_rate" ] || _rate="$(lfa_audio_file_get "$_cfg" RATE)"
        [ -n "$_pm" ] || _pm="$(lfa_audio_file_get "$_cfg" PM)"
    fi
    _backend="${_backend:-auto}"; _lat="${_lat:-20}"
    _rate="${_rate:-48000}"; _pm="${_pm:-1}"
    lfa_audio_validate_options "$_backend" "$_lat" "$_rate" "$_pm" || return 2
    case "$_seconds" in ''|*[!0-9]*) lfa_audio_error "Benchmark seconds must be a whole number (1-30)."; return 2 ;; esac
    if [ "$_seconds" -lt 1 ] || [ "$_seconds" -gt 30 ]; then
        lfa_audio_error "Benchmark seconds must be between 1 and 30."
        return 2
    fi
    if ! lfa_audio_have pactl; then
        lfa_audio_error "pactl is not installed. In Termux run: pkg install pulseaudio"
        return 1
    fi
    if ! lfa_audio_have paplay; then
        lfa_audio_error "paplay is not installed. In Termux run: pkg install pulseaudio"
        return 1
    fi
    _server="$(lfa_audio_target_server "$_target")"
    _label="$(lfa_audio_target_label "$_target")"
    if ! lfa_audio_reachable "$_server"; then
        lfa_audio_error "PulseAudio is not reachable on $_label${_server:+ (PULSE_SERVER=$_server)}."
        return 1
    fi
    mkdir -p "$LFA_AUDIO_DIR" 2>/dev/null || {
        lfa_audio_error "Could not create runtime directory $LFA_AUDIO_DIR."
        return 1
    }
    chmod 700 "$LFA_AUDIO_DIR" 2>/dev/null || true
    _log="$(lfa_audio_log_file "$_target")"
    : >> "$_log" 2>/dev/null || true
    _sink="lfa_audio_bench_$$"
    _raw="$LFA_AUDIO_DIR/bench-$$.raw"
    if ! lfa_audio_load_selected "$_backend" "$_sink" "$_server" "$_lat" "$_rate" "$_pm" "$_log"; then
        lfa_audio_error "Could not load the benchmark sink on $_label. See $_log"
        tail -n 8 "$_log" >&2 2>/dev/null || true
        rm -f "$_raw" "$_log".tmp.* 2>/dev/null || true
        return 1
    fi
    _module="$LFA_AUDIO_LOADED_MODULE"
    _actual="$LFA_AUDIO_LOADED_BACKEND"
    _bytes=$((_rate * 2 * 2 * _seconds))
    if ! head -c "$_bytes" /dev/zero > "$_raw" 2>/dev/null; then
        lfa_audio_pactl "$_server" unload-module "$_module" >/dev/null 2>&1 || true
        rm -f "$_raw" 2>/dev/null || true
        lfa_audio_error "Could not create silent PCM for the benchmark."
        return 1
    fi
    _t0="$(date +%s%N 2>/dev/null || echo 0)"
    _rc=0
    if [ -n "$_server" ]; then
        if lfa_audio_have timeout; then
            PULSE_SERVER="$_server" timeout 30 paplay --raw --format=s16le \
                --rate="$_rate" --channels=2 --device="$_sink" "$_raw" >/dev/null 2>>"$_log" || _rc=$?
        else
            PULSE_SERVER="$_server" paplay --raw --format=s16le \
                --rate="$_rate" --channels=2 --device="$_sink" "$_raw" >/dev/null 2>>"$_log" || _rc=$?
        fi
    else
        if lfa_audio_have timeout; then
            timeout 30 paplay --raw --format=s16le \
                --rate="$_rate" --channels=2 --device="$_sink" "$_raw" >/dev/null 2>>"$_log" || _rc=$?
        else
            paplay --raw --format=s16le \
                --rate="$_rate" --channels=2 --device="$_sink" "$_raw" >/dev/null 2>>"$_log" || _rc=$?
        fi
    fi
    _t1="$(date +%s%N 2>/dev/null || echo 0)"
    _list="$(lfa_audio_pactl "$_server" list sinks 2>/dev/null || true)"
    _conf_us="$(printf '%s\n' "$_list" | awk -v s="$_sink" '
        /^[[:space:]]*Name:[[:space:]]*/ { cur=$2 }
        cur == s && /configured/ {
            for (i = 1; i <= NF; i++) if ($i == "configured") { print $(i + 1); exit }
        }')"
    case "$_conf_us" in ''|*[!0-9]*) _conf_us=0 ;; esac
    _wall_ms=0
    case "$_t0$_t1" in
        *[!0-9]*|'') _wall_ms=0 ;;
        *) [ "$_t1" -ge "$_t0" ] && _wall_ms=$(( (_t1 - _t0) / 1000000 )) ;;
    esac
    lfa_audio_pactl "$_server" unload-module "$_module" >/dev/null 2>&1 || true
    rm -f "$_raw" 2>/dev/null || true
    if [ "$_rc" != "0" ]; then
        lfa_audio_error "Benchmark playback failed on $_label (exit $_rc). See $_log"
        tail -n 8 "$_log" >&2 2>/dev/null || true
        return 1
    fi
    if [ "$_json" = "1" ]; then
        printf '{"target":"%s","label":"%s","pulse_server":"%s","requested_backend":"%s","backend":"%s","fallback":%s,"module_id":"%s","sink_name":"%s","requested_latency_ms":%s,"configured_latency_us":%s,"rate":%s,"channels":2,"seconds":%s,"silence_bytes":%s,"wall_ms":%s,"playback_ok":true,"honest_limit":"software buffer path and playback completion only; acoustic latency not measured"}\n' \
            "$(lfa_audio_json_escape "${_target:-default}")" \
            "$(lfa_audio_json_escape "$_label")" \
            "$(lfa_audio_json_escape "$_server")" \
            "$(lfa_audio_json_escape "$_backend")" \
            "$(lfa_audio_json_escape "$_actual")" \
            "$([ "$_backend" = "auto" ] && [ "$_actual" = "sles" ] && echo true || echo false)" \
            "$(lfa_audio_json_escape "$_module")" \
            "$(lfa_audio_json_escape "$_sink")" \
            "$_lat" "$_conf_us" "$_rate" "$_seconds" "$_bytes" "$_wall_ms"
        return 0
    fi
    echo "Low-latency audio benchmark"
    echo "  target:           $_label${_server:+ (PULSE_SERVER=$_server)}"
    if [ "$_actual" = "$_backend" ] || [ "$_backend" != "auto" ]; then
        echo "  backend:          $_actual"
    else
        echo "  backend:          $_actual (requested $_backend; fallback)"
    fi
    echo "  sink:             $_sink (module $_module, unloaded)"
    echo "  fixed latency:    configured $_conf_us usec"
    echo "  stream:           $_rate Hz, 2 channels, s16le, ${_seconds} s ($_bytes bytes of silence)"
    echo "  wall time:        ${_wall_ms} ms"
    echo "  playback:         ok"
    echo "  honest limit:     software buffer path and playback completion only; acoustic latency not measured"
    return 0
}

lfa_audio_clean() {
    local _dir="$LFA_AUDIO_DIR" _f _base _inst
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) lfa_audio_usage; return 0 ;;
            *) lfa_audio_error "Unknown clean option: $1"; return 2 ;;
        esac
    done
    if [ -d "$_dir" ]; then
        for _f in "$_dir"/*.conf; do
            [ -f "$_f" ] || continue
            _base="${_f##*/}"
            case "$_base" in
                default.conf) _inst="" ;;
                instance-*.conf) _inst="${_base#instance-}"; _inst="${_inst%.conf}" ;;
                *) continue ;;
            esac
            lfa_audio_unload_active_target "$_inst" >/dev/null 2>&1 || true
        done
        rm -rf "$_dir" 2>/dev/null || true
    fi
    echo "Audio latency runtime removed: $_dir"
    return 0
}

# Called by the slot launcher after that instance's PulseAudio server starts.
# Silent; failures are recorded in the target log and never block a desktop.
lfa_audio_autostart() { # $1 instance (empty or "default" = default server)
    local _inst="${1:-}" _server _label _log _cfg _backend _lat _rate _pm _i=0
    [ "$_inst" = "default" ] && _inst=""
    lfa_audio_check_preference "$_inst" || return 0
    lfa_audio_have pactl || return 0
    _cfg="$(lfa_audio_config_file "$_inst")"
    _backend="$(lfa_audio_file_get "$_cfg" BACKEND)"
    _lat="$(lfa_audio_file_get "$_cfg" LATENCY_MS)"
    _rate="$(lfa_audio_file_get "$_cfg" RATE)"
    _pm="$(lfa_audio_file_get "$_cfg" PM)"
    _backend="${_backend:-auto}"; _lat="${_lat:-20}"; _rate="${_rate:-48000}"; _pm="${_pm:-1}"
    _server="$(lfa_audio_target_server "$_inst")"
    while [ "$_i" -lt 20 ] && ! lfa_audio_reachable "$_server"; do
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    lfa_audio_reachable "$_server" || return 0
    _label="$(lfa_audio_target_label "$_inst")"
    mkdir -p "$LFA_AUDIO_DIR" 2>/dev/null || return 0
    chmod 700 "$LFA_AUDIO_DIR" 2>/dev/null || true
    _log="$(lfa_audio_log_file "$_inst")"
    : >> "$_log" 2>/dev/null || true
    lfa_audio_apply_core "$_inst" "$_backend" "$_lat" "$_rate" "$_pm" \
        "$_server" "$_label" "$_log" >>"$_log" 2>&1 || true
    return 0
}

# Called after a slot PulseAudio server stops so a fresh start applies cleanly.
lfa_audio_pulse_stopped() { # $1 instance
    local _inst="${1:-}"
    [ -n "$_inst" ] || return 0
    rm -f "$(lfa_audio_state_file "$_inst")" 2>/dev/null || true
    return 0
}

lfa_audio_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        status) lfa_audio_status "$@" ;;
        doctor) lfa_audio_doctor "$@" ;;
        enable|on) lfa_audio_enable "$@" ;;
        disable|off) lfa_audio_disable "$@" ;;
        apply) lfa_audio_apply "$@" ;;
        benchmark|bench) lfa_audio_benchmark "$@" ;;
        clean) lfa_audio_clean "$@" ;;
        help|-h|--help) lfa_audio_usage ;;
        *) lfa_audio_error "Unknown audio command: $_sub"; lfa_audio_usage >&2; return 2 ;;
    esac
}
