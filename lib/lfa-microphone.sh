#!/bin/bash
# Android microphone bridge for `lfa microphone` (alias `lfa mic`).
#
# Two access paths are provided:
#
#   * Live source: `scrcpy --audio-source=mic` over a paired adb connection
#     records the phone microphone to a FIFO; ffmpeg decodes that stream to
#     raw PCM and a PulseAudio `module-pipe-source` exposes it as the source
#     `lfa_microphone` on the default or selected instance's PulseAudio server.
#
#   * Recording: `lfa microphone record` prefers the same live scrcpy stream
#     when adb/scrcpy/ffmpeg are paired and available, and falls back to the
#     Termux:API `termux-microphone-record` recorder (converted with ffmpeg)
#     when the live path is unavailable or requested with --termux-api.
#
# Everything runtime lives under $PREFIX/tmp/lfa-microphone (override
# LFA_MICROPHONE_DIR), shared into guests as /tmp/lfa-microphone.  No kernel
# ALSA/Pulse device, root, package, or Android VPN slot is needed; live audio
# still needs Wireless debugging paired with `lfa adb pair`.

LFA_MICROPHONE_DIR="${LFA_MICROPHONE_DIR:-$PREFIX/tmp/lfa-microphone}"
LFA_MICROPHONE_NAME="lfa_microphone"

lfa_microphone_error() {
    echo "[!] $*" >&2
}

lfa_microphone_usage() {
    cat <<'MICHELP'
Usage: lfa microphone <command> [options]   (alias: lfa mic)

  start [-i NAME] [--source SOURCE] [--rate HZ] [--channels 1|2]
        [--bit-rate BPS] [--buffer-ms MS]
                           start the live scrcpy -> ffmpeg -> PulseAudio source
                           after a ready `lfa adb` pairing; default source is
                           `mic` (other values: mic-unprocessed, mic-camcorder,
                           mic-voice-recognition, mic-voice-communication)
  stop [-i NAME]           stop the live pipeline and unload the source
  status [-i NAME] [--json]
                           show adb/scrcpy/ffmpeg/pactl/Termux:API and source
  doctor [-i NAME]         diagnose live prerequisites and fallback
  record [OUT] [--seconds N] [--source SOURCE] [--rate HZ] [--channels 1|2]
         [--scrcpy | --termux-api] [--json]
                           record the phone microphone to a file; prefers live
                           scrcpy, falls back to Termux:API when unpaired or
                           forced with --termux-api
  clean                    stop and remove $PREFIX/tmp/lfa-microphone
  help | -h                show this help

Live path:
  scrcpy --no-video --audio-source=mic --no-playback --require-audio
         --record=<fifo> --record-format=mkv
  ffmpeg -f matroska -i <fifo> -vn -f s16le -ar RATE -ac CHANNELS <pcm fifo>
  pactl load-module module-pipe-source source_name=lfa_microphone \
        file=<pcm fifo> format=s16le rate=RATE channels=CHANNELS

This exposes a normal PulseAudio source to guests (default source is switched
while running and restored on stop).  There is still no kernel microphone,
ALSA hw device or Android VpnService, and PulseAudio only works when slots'
PulseAudio server is running.  Live audio needs a paired adb device
(`lfa adb pair`), scrcpy and ffmpeg; `record` falls back to Termux:API
(`termux-microphone-record` + the Termux:API app) without adb.
MICHELP
}

lfa_microphone_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_microphone_have() {
    command -v "$1" >/dev/null 2>&1
}

lfa_microphone_state_file() {
    printf '%s/state.conf\n' "$LFA_MICROPHONE_DIR"
}

lfa_microphone_state_get() {
    local _k="$1" _f
    _f="$(lfa_microphone_state_file)"
    [ -r "$_f" ] || return 0
    sed -n "s/^${_k}=//p" "$_f" 2>/dev/null | tail -n 1
}

lfa_microphone_state_write() { # key value pairs
    local _f _tmp
    _f="$(lfa_microphone_state_file)"
    _tmp="$_f.tmp.$$"
    : > "$_tmp" 2>/dev/null || return 1
    while [ $# -ge 2 ]; do
        printf '%s=%s\n' "$1" "$2" >> "$_tmp"
        shift 2
    done
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_f" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; return 1; }
    return 0
}

lfa_microphone_proc_start() {
    local _p="$1" _s=""
    [ -r "/proc/$_p/stat" ] && _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $20}')"
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_microphone_proc_active() { # $1 pid
    local _p="$1" _st=""
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/stat" ]; then
        _st="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $1}')"
        case "$_st" in Z|X) return 1 ;; esac
    fi
    return 0
}

lfa_microphone_running_pid() {
    local _pf _pid="" _start="" _cur=""
    _pf="$LFA_MICROPHONE_DIR/source.pid"
    [ -r "$_pf" ] || return 1
    read -r _pid _start < "$_pf" 2>/dev/null || true
    lfa_microphone_proc_active "$_pid" || return 1
    if [ -n "$_start" ] && [ "$_start" != "0" ]; then
        _cur="$(lfa_microphone_proc_start "$_pid")"
        [ "$_cur" != "0" ] && [ "$_cur" != "$_start" ] && return 1
    fi
    printf '%s\n' "$_pid"
}

lfa_microphone_pactl() { # $1 server (empty = default); rest = pactl args
    local _srv="$1"
    shift
    if [ -n "$_srv" ]; then
        PULSE_SERVER="$_srv" pactl "$@"
    else
        pactl "$@"
    fi
}

lfa_microphone_instance_exists() {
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

lfa_microphone_target_server() { # $1 instance (empty=default); prints PulseAudio server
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

lfa_microphone_target_label() {
    local _inst="${1:-}"
    if [ -n "$_inst" ]; then
        printf 'instance %s\n' "$_inst"
    else
        printf 'default PulseAudio\n'
    fi
}

lfa_microphone_adb_bin() {
    if [ -n "${LFA_MICROPHONE_ADB:-}" ] && [ -x "$LFA_MICROPHONE_ADB" ]; then
        printf '%s\n' "$LFA_MICROPHONE_ADB"
    elif [ -x "$PREFIX/bin/adb" ]; then
        printf '%s\n' "$PREFIX/bin/adb"
    elif lfa_microphone_have adb; then
        command -v adb
    else
        return 1
    fi
}

lfa_microphone_adb_device() {
    local _adb _serial
    _adb="$(lfa_microphone_adb_bin)" || return 1
    "$_adb" start-server >/dev/null 2>&1 || true
    _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
    if [ -z "$_serial" ] && declare -F lfa_adb_reconnect >/dev/null 2>&1; then
        lfa_adb_reconnect >/dev/null 2>&1 || true
        _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
    fi
    if [ -z "$_serial" ] && [ -r "$HOME/.config/lfa/adb.conf" ]; then
        local _host _port _serial_cfg
        _host="$(sed -n 's/^ADB_HOST="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" 2>/dev/null | tail -n1)"
        _port="$(sed -n 's/^ADB_PORT="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" 2>/dev/null | tail -n1)"
        _serial_cfg="$(sed -n 's/^ADB_SERIAL="\(.*\)"$/\1/p' "$HOME/.config/lfa/adb.conf" 2>/dev/null | tail -n1)"
        [ -n "$_host" ] || _host=127.0.0.1
        if [ -n "$_port" ]; then
            "$_adb" connect "$_host:$_port" >/dev/null 2>&1 || true
        elif [ -n "$_serial_cfg" ]; then
            "$_adb" connect "$_serial_cfg" >/dev/null 2>&1 || true
        fi
        _serial="$("$_adb" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
    fi
    [ -n "$_serial" ] || return 1
    printf '%s\n' "$_serial"
}

lfa_microphone_audio_source_ok() {
    case "${1:-}" in
        mic|mic-unprocessed|mic-camcorder|mic-voice-recognition|mic-voice-communication) return 0 ;;
        *) return 1 ;;
    esac
}

lfa_microphone_validate_common() { # source rate channels
    local _src="$1" _rate="$2" _ch="$3"
    if ! lfa_microphone_audio_source_ok "$_src"; then
        lfa_microphone_error "Microphone source must be mic, mic-unprocessed, mic-camcorder, mic-voice-recognition, or mic-voice-communication."
        return 2
    fi
    case "$_rate" in ''|*[!0-9]*) lfa_microphone_error "Sample rate must be a number (for example 48000)."; return 2 ;; esac
    if [ "$_rate" -lt 8000 ] || [ "$_rate" -gt 192000 ]; then
        lfa_microphone_error "Sample rate must be between 8000 and 192000 Hz."
        return 2
    fi
    case "$_ch" in 1|2) ;; *) lfa_microphone_error "Microphone channels must be 1 or 2."; return 2 ;; esac
    return 0
}

lfa_microphone_start() {
    local _target="" _src="mic" _rate="48000" _ch="1" _bitrate="128000" _buffer="50"
    local _server="" _label="" _dir="$LFA_MICROPHONE_DIR" _micfifo _pcmfifo _runner _pidfile _grouped _log
    local _scrcpy _serial _module _prev_default="" _pid _i _rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            --source|--audio-source)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _src="$2"; shift 2 ;;
            --rate)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _rate="$2"; shift 2 ;;
            --channels)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _ch="$2"; shift 2 ;;
            --bit-rate|--bitrate)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _bitrate="$2"; shift 2 ;;
            --buffer-ms)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _buffer="$2"; shift 2 ;;
            -h|--help) lfa_microphone_usage; return 0 ;;
            *) lfa_microphone_error "Unknown start option: $1"; return 2 ;;
        esac
    done
    lfa_microphone_validate_common "$_src" "$_rate" "$_ch" || return 2
    case "$_bitrate" in ''|*[!0-9]*) lfa_microphone_error "Audio bit rate must be a number (for example 128000)."; return 2 ;; esac
    if [ "$_bitrate" -lt 6000 ] || [ "$_bitrate" -gt 510000 ]; then
        lfa_microphone_error "Audio bit rate must be between 6000 and 510000 bits/s."
        return 2
    fi
    case "$_buffer" in ''|*[!0-9]*) lfa_microphone_error "Audio buffer must be a number of milliseconds."; return 2 ;; esac
    if [ "$_buffer" -lt 5 ] || [ "$_buffer" -gt 2000 ]; then
        lfa_microphone_error "Audio buffer must be between 5 and 2000 ms."
        return 2
    fi
    if [ -n "$_target" ] && ! lfa_microphone_instance_exists "$_target"; then
        lfa_microphone_error "No installed instance named '$_target'."
        return 1
    fi
    if _pid="$(lfa_microphone_running_pid 2>/dev/null)"; then
        echo "Microphone source already running (pid $_pid)."
        return 0
    fi
    _scrcpy="$(command -v scrcpy 2>/dev/null || true)"
    if [ -z "$_scrcpy" ]; then
        lfa_microphone_error "scrcpy is not installed. In Termux run: pkg install scrcpy"
        lfa_microphone_error "For recording without adb/scrcpy use: lfa microphone record --termux-api"
        return 1
    fi
    if ! lfa_microphone_have ffmpeg; then
        lfa_microphone_error "ffmpeg is not installed. In Termux run: pkg install ffmpeg"
        return 1
    fi
    if ! lfa_microphone_have pactl; then
        lfa_microphone_error "pactl is not installed. In Termux run: pkg install pulseaudio"
        return 1
    fi
    if ! _serial="$(lfa_microphone_adb_device)"; then
        lfa_microphone_error "No paired adb device. Enable Wireless debugging and run: lfa adb pair"
        lfa_microphone_error "Live microphone needs adb/scrcpy pairing; for a file recording use: lfa microphone record"
        return 1
    fi
    _server="$(lfa_microphone_target_server "$_target")"
    _label="$(lfa_microphone_target_label "$_target")"
    if ! lfa_microphone_pactl "$_server" info >/dev/null 2>&1; then
        lfa_microphone_error "PulseAudio is not reachable on $_label${_server:+ (PULSE_SERVER=$_server)}."
        lfa_microphone_error "Start the desktop/instance audio server first (or run the LFA audio fixer)."
        return 1
    fi

    mkdir -p "$_dir" 2>/dev/null || { lfa_microphone_error "Cannot create $_dir"; return 1; }
    chmod 700 "$_dir" 2>/dev/null || true
    _micfifo="$_dir/mic.fifo"
    _pcmfifo="$_dir/pcm.fifo"
    _runner="$_dir/runner.sh"
    _pidfile="$_dir/source.pid"
    _grouped="$_dir/grouped"
    _log="$_dir/source.log"
    rm -f "$_micfifo" "$_pcmfifo" "$_runner" "$_pidfile" "$_grouped" "$(lfa_microphone_state_file)" 2>/dev/null || true
    : > "$_log" 2>/dev/null || true
    if ! mkfifo "$_micfifo" 2>/dev/null; then
        lfa_microphone_error "Could not create the microphone FIFO: $_micfifo"
        return 1
    fi
    cat > "$_runner" <<'LFA_MICROPHONE_RUNNER'
#!/bin/sh
# Generated by `lfa microphone start`; runtime state stays in the temp dir.
micfifo=$1; pcmfifo=$2; log=$3; rate=$4; channels=$5; scrcpy=$6
pidfile=$7; grouped=$8
shift 8
pgid=$(cut -d ' ' -f5 "/proc/$$/stat" 2>/dev/null || true)
st=$(sed 's/.*) //' "/proc/$$/stat" 2>/dev/null | awk '{print $20}')
[ -n "$st" ] || st=0
echo "$$ $st" > "$pidfile"
if [ -n "$pgid" ] && [ "$pgid" = "$$" ]; then
    echo "$$" > "$grouped"
else
    rm -f "$grouped" 2>/dev/null || true
fi
sp=0
fp=0
cleanup() {
    trap - TERM INT HUP
    [ "$fp" -gt 0 ] && kill "$fp" 2>/dev/null
    [ "$sp" -gt 0 ] && kill "$sp" 2>/dev/null
    rm -f "$pidfile" 2>/dev/null
    exit 0
}
trap cleanup TERM INT HUP
"$scrcpy" "$@" --record="$micfifo" >"$log" 2>&1 &
sp=$!
sleep 0.2
if ! kill -0 "$sp" 2>/dev/null; then
    wait "$sp" 2>/dev/null
    echo "microphone: scrcpy exited before opening the audio FIFO" >> "$log"
    rm -f "$pidfile" 2>/dev/null
    exit 1
fi
ffmpeg -hide_banner -loglevel warning -fflags nobuffer -f matroska -i "$micfifo" \
    -vn -f s16le -ar "$rate" -ac "$channels" "$pcmfifo" 2>>"$log" &
fp=$!
while kill -0 "$sp" 2>/dev/null; do
    if ! kill -0 "$fp" 2>/dev/null; then
        echo "microphone: ffmpeg exited" >> "$log"
        kill "$sp" 2>/dev/null
        wait "$sp" 2>/dev/null
        rm -f "$pidfile" 2>/dev/null
        exit 1
    fi
    sleep 0.2
done
i=0
while kill -0 "$fp" 2>/dev/null && [ "$i" -lt 10 ]; do
    sleep 0.2
    i=$((i + 1))
done
kill "$fp" 2>/dev/null
wait "$sp" 2>/dev/null
wait "$fp" 2>/dev/null
rm -f "$pidfile" 2>/dev/null
exit 1
LFA_MICROPHONE_RUNNER
    chmod 755 "$_runner" 2>/dev/null || true

    # module-pipe-source creates the PCM FIFO itself, so it must not exist yet.
    _module="$(lfa_microphone_pactl "$_server" load-module module-pipe-source \
        "source_name=$LFA_MICROPHONE_NAME" "file=$_pcmfifo" format=s16le \
        "rate=$_rate" "channels=$_ch" 2>>"$_log" || true)"
    _module="$(printf '%s' "$_module" | tr -cd '0-9')"
    if [ -z "$_module" ]; then
        lfa_microphone_error "Could not load the PulseAudio pipe source on $_label."
        tail -n 8 "$_log" >&2 2>/dev/null || true
        rm -f "$_micfifo" "$_pcmfifo" "$_runner" "$_pidfile" "$_grouped" 2>/dev/null || true
        return 1
    fi
    _prev_default="$(lfa_microphone_pactl "$_server" get-default-source 2>/dev/null || true)"
    lfa_microphone_pactl "$_server" set-default-source "$LFA_MICROPHONE_NAME" >/dev/null 2>&1 || true

    if lfa_microphone_have setsid; then
        setsid sh "$_runner" "$_micfifo" "$_pcmfifo" "$_log" "$_rate" "$_ch" \
            "$_scrcpy" "$_pidfile" "$_grouped" \
            --serial "$_serial" --no-video --audio-source="$_src" --no-playback \
            --require-audio --audio-bit-rate="$_bitrate" --audio-buffer="$_buffer" \
            --record-format=mkv >/dev/null 2>&1 &
    else
        sh "$_runner" "$_micfifo" "$_pcmfifo" "$_log" "$_rate" "$_ch" \
            "$_scrcpy" "$_pidfile" "$_grouped" \
            --serial "$_serial" --no-video --audio-source="$_src" --no-playback \
            --require-audio --audio-bit-rate="$_bitrate" --audio-buffer="$_buffer" \
            --record-format=mkv >/dev/null 2>&1 &
    fi
    _i=0
    while [ ! -s "$_pidfile" ] && [ "$_i" -lt 50 ]; do
        sleep 0.05
        _i=$((_i + 1))
    done
    # Let the runner verify scrcpy survived its initial startup before we
    # declare the source ready.
    sleep 0.5
    if ! _pid="$(lfa_microphone_running_pid 2>/dev/null)"; then
        lfa_microphone_error "Microphone pipeline did not start."
        tail -n 8 "$_log" >&2 2>/dev/null || true
        lfa_microphone_pactl "$_server" unload-module "$_module" >/dev/null 2>&1 || true
        if [ -n "$_prev_default" ]; then
            lfa_microphone_pactl "$_server" set-default-source "$_prev_default" >/dev/null 2>&1 || true
        fi
        rm -f "$_micfifo" "$_pcmfifo" "$_runner" "$_pidfile" "$_grouped" 2>/dev/null || true
        return 1
    fi
    lfa_microphone_state_write \
        TARGET "$_target" \
        SERVER "$_server" \
        MODULE_ID "$_module" \
        SOURCE_NAME "$LFA_MICROPHONE_NAME" \
        PREV_DEFAULT "$_prev_default" \
        RATE "$_rate" \
        CHANNELS "$_ch" \
        AUDIO_SOURCE "$_src" \
        BITRATE "$_bitrate" \
        BUFFER "$_buffer" \
        LABEL "$_label" || {
        lfa_microphone_error "Could not save microphone state."
        return 1
    }
    echo "Microphone source started (pid $_pid, module $_module, source $LFA_MICROPHONE_NAME on $_label)."
    echo "Stream: $_src, $_rate Hz, $_ch channel(s), bit rate $_bitrate, buffer ${_buffer} ms."
    echo "Guests: choose PulseAudio source '$LFA_MICROPHONE_NAME' (set as default while running)."
    return 0
}

lfa_microphone_stop() {
    local _target="" _state _pid _module="" _server="" _source_name="" _prev="" _active_target="" _label=""
    local _grouped=0 _i=0 _cur="" _removed=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_microphone_usage; return 0 ;;
            *) lfa_microphone_error "Unknown stop option: $1"; return 2 ;;
        esac
    done
    _state="$(lfa_microphone_state_file)"
    if [ ! -r "$_state" ]; then
        echo "Microphone source is not running."
        rm -f "$LFA_MICROPHONE_DIR/source.pid" "$LFA_MICROPHONE_DIR/grouped" 2>/dev/null || true
        return 0
    fi
    _module="$(lfa_microphone_state_get MODULE_ID)"
    _server="$(lfa_microphone_state_get SERVER)"
    _source_name="$(lfa_microphone_state_get SOURCE_NAME)"
    _prev="$(lfa_microphone_state_get PREV_DEFAULT)"
    _active_target="$(lfa_microphone_state_get TARGET)"
    _label="$(lfa_microphone_state_get LABEL)"
    if [ -n "$_target" ] && [ "$_target" != "$_active_target" ]; then
        lfa_microphone_error "Active microphone target is '${_active_target:-default}', not '$_target'."
        return 1
    fi
    if [ -f "$LFA_MICROPHONE_DIR/grouped" ]; then _grouped=1; fi
    if _pid="$(lfa_microphone_running_pid 2>/dev/null)"; then
        if [ "$_grouped" = "1" ]; then
            kill -TERM -- "-$_pid" 2>/dev/null || kill -TERM "$_pid" 2>/dev/null || true
        else
            kill -TERM "$_pid" 2>/dev/null || true
        fi
        _i=0
        while lfa_microphone_proc_active "$_pid" && [ "$_i" -lt 50 ]; do
            sleep 0.1
            _i=$((_i + 1))
        done
        if lfa_microphone_proc_active "$_pid"; then
            if [ "$_grouped" = "1" ]; then
                kill -KILL -- "-$_pid" 2>/dev/null || kill -KILL "$_pid" 2>/dev/null || true
            else
                kill -KILL "$_pid" 2>/dev/null || true
            fi
        fi
        _removed=1
    fi
    if [ -n "$_module" ] && lfa_microphone_have pactl; then
        lfa_microphone_pactl "$_server" unload-module "$_module" >/dev/null 2>&1 || true
    fi
    if [ -n "$_prev" ] && [ -n "$_source_name" ] && lfa_microphone_have pactl; then
        _cur="$(lfa_microphone_pactl "$_server" get-default-source 2>/dev/null || true)"
        if [ "$_cur" = "$_source_name" ]; then
            lfa_microphone_pactl "$_server" set-default-source "$_prev" >/dev/null 2>&1 || true
        fi
    fi
    rm -f "$_state" "$LFA_MICROPHONE_DIR/source.pid" "$LFA_MICROPHONE_DIR/grouped" \
        "$LFA_MICROPHONE_DIR/mic.fifo" "$LFA_MICROPHONE_DIR/pcm.fifo" \
        "$LFA_MICROPHONE_DIR/runner.sh" 2>/dev/null || true
    if [ "$_removed" = "1" ]; then
        echo "Microphone source stopped (pid $_pid, module ${_module:-none}, target ${_active_target:-default})."
    else
        echo "Microphone source stopped (module ${_module:-none}, target ${_active_target:-default})."
    fi
    return 0
}

lfa_microphone_status() {
    local _json=0 _target="" _server _label _pid="" _state _active_target=""
    local _module _source_name _rate="0" _channels="0" _audio_source="" _adb=""
    local _state_server="" _state_label=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) _json=1; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_microphone_usage; return 0 ;;
            *) lfa_microphone_error "Unknown status option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_microphone_instance_exists "$_target"; then
        lfa_microphone_error "No installed instance named '$_target'."
        return 1
    fi
    _server="$(lfa_microphone_target_server "$_target")"
    _label="$(lfa_microphone_target_label "$_target")"
    if _pid="$(lfa_microphone_running_pid 2>/dev/null)"; then :; else _pid=""; fi
    _adb="$(lfa_microphone_adb_device 2>/dev/null || true)"
    _source_name="$LFA_MICROPHONE_NAME"
    if [ -r "$(lfa_microphone_state_file)" ]; then
        _active_target="$(lfa_microphone_state_get TARGET)"
        _module="$(lfa_microphone_state_get MODULE_ID)"
        _rate="$(lfa_microphone_state_get RATE)"
        _channels="$(lfa_microphone_state_get CHANNELS)"
        _audio_source="$(lfa_microphone_state_get AUDIO_SOURCE)"
        _source_name="$(lfa_microphone_state_get SOURCE_NAME)"
        _state_server="$(lfa_microphone_state_get SERVER)"
        _state_label="$(lfa_microphone_state_get LABEL)"
        [ -n "$_source_name" ] || _source_name="$LFA_MICROPHONE_NAME"
        [ -n "$_rate" ] || _rate=0
        [ -n "$_channels" ] || _channels=0
        # With no -i filter, report the active pipeline's own server/label.
        if [ -z "$_target" ]; then
            _server="$_state_server"
            [ -n "$_state_label" ] && _label="$_state_label"
        fi
    else
        _module=""
    fi
    if [ "$_json" = "1" ]; then
        printf '{"running":%s,"pid":%s,"target":"%s","pulse_server":"%s","label":"%s","module_id":"%s","source_name":"%s","rate":%s,"channels":%s,"audio_source":"%s","scrcpy":%s,"ffmpeg":%s,"pactl":%s,"termux_api":%s,"adb_device":"%s","dir":"%s"}\n' \
            "$([ -n "$_pid" ] && echo true || echo false)" "${_pid:-0}" \
            "$(lfa_microphone_json_escape "$_active_target")" \
            "$(lfa_microphone_json_escape "$_server")" \
            "$(lfa_microphone_json_escape "$_label")" \
            "$(lfa_microphone_json_escape "$_module")" \
            "$(lfa_microphone_json_escape "$_source_name")" \
            "${_rate:-0}" "${_channels:-0}" \
            "$(lfa_microphone_json_escape "$_audio_source")" \
            "$(lfa_microphone_have scrcpy && echo true || echo false)" \
            "$(lfa_microphone_have ffmpeg && echo true || echo false)" \
            "$(lfa_microphone_have pactl && echo true || echo false)" \
            "$(lfa_microphone_have termux-microphone-record && echo true || echo false)" \
            "$(lfa_microphone_json_escape "$_adb")" \
            "$(lfa_microphone_json_escape "$LFA_MICROPHONE_DIR")"
        return 0
    fi
    echo "Android microphone"
    echo "  scrcpy:           $(command -v scrcpy 2>/dev/null || echo missing)"
    echo "  ffmpeg:           $(command -v ffmpeg 2>/dev/null || echo missing)"
    echo "  pactl:            $(command -v pactl 2>/dev/null || echo missing)"
    echo "  PulseAudio:       $_label${_server:+ (PULSE_SERVER=$_server)}"
    echo "  adb device:       ${_adb:-none (pair with: lfa adb pair)}"
    echo "  Termux:API:       $(lfa_microphone_have termux-microphone-record && echo available || echo missing)"
    if [ -n "$_pid" ]; then
        echo "  live source:      running (pid $_pid)"
        echo "  target:           ${_active_target:-default} ($(lfa_microphone_state_get LABEL 2>/dev/null || echo default))"
        echo "  module:           ${_module:-unknown}"
        echo "  source name:      ${_source_name:-$LFA_MICROPHONE_NAME}"
        echo "  stream:           ${_audio_source:-mic}, ${_rate:-0} Hz, ${_channels:-0} channel(s)"
    else
        echo "  live source:      stopped"
        if [ -n "$_module" ]; then
            echo "  module:           $_module (stale state; run lfa microphone stop)"
        else
            echo "  module:           not loaded"
        fi
    fi
    echo "  temp dir:         $LFA_MICROPHONE_DIR"
    echo "  guest view:       /tmp/lfa-microphone (shared tmp)"
    echo "  honest limit:     userspace PulseAudio source; no kernel/ALSA mic device"
    return 0
}

lfa_microphone_doctor() {
    local _target="" _server _label _rc=0 _scrcpy _adb _serial
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _target="$2"; shift 2 ;;
            -h|--help) lfa_microphone_usage; return 0 ;;
            *) lfa_microphone_error "Unknown doctor option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_target" ] && ! lfa_microphone_instance_exists "$_target"; then
        lfa_microphone_error "No installed instance named '$_target'."
        return 1
    fi
    echo "Microphone doctor"
    _scrcpy="$(command -v scrcpy 2>/dev/null || true)"
    if [ -n "$_scrcpy" ]; then
        echo "  [ok] scrcpy: $_scrcpy"
    else
        echo "  [!]  scrcpy missing: pkg install scrcpy"; _rc=1
    fi
    if lfa_microphone_have ffmpeg; then
        echo "  [ok] ffmpeg: $(command -v ffmpeg)"
    else
        echo "  [!]  ffmpeg missing: pkg install ffmpeg"; _rc=1
    fi
    if lfa_microphone_have pactl; then
        echo "  [ok] pactl: $(command -v pactl)"
    else
        echo "  [!]  pactl missing: pkg install pulseaudio"; _rc=1
    fi
    _server="$(lfa_microphone_target_server "$_target")"
    _label="$(lfa_microphone_target_label "$_target")"
    if lfa_microphone_have pactl && lfa_microphone_pactl "$_server" info >/dev/null 2>&1; then
        echo "  [ok] PulseAudio: reachable on $_label${_server:+ (PULSE_SERVER=$_server)}"
    else
        echo "  [!]  PulseAudio not reachable on $_label; start the desktop/audio server"; _rc=1
    fi
    if _adb="$(lfa_microphone_adb_bin 2>/dev/null)"; then
        if _serial="$(lfa_microphone_adb_device 2>/dev/null)"; then
            echo "  [ok] adb device: $_serial"
        else
            echo "  [!]  no paired adb device: enable Wireless debugging and run lfa adb pair"; _rc=1
        fi
    else
        echo "  [!]  adb missing: enable Wireless debugging and run lfa adb setup/pair"; _rc=1
    fi
    if lfa_microphone_have termux-microphone-record; then
        echo "  [ok] Termux:API fallback: $(command -v termux-microphone-record)"
    else
        echo "  [i]  Termux:API fallback missing: pkg install termux-api (needed for record without adb)"
    fi
    if [ -w "$(dirname "$LFA_MICROPHONE_DIR")" ] || [ -w "$LFA_MICROPHONE_DIR" ]; then
        echo "  [ok] temp dir parent writable: $LFA_MICROPHONE_DIR"
    else
        echo "  [!]  cannot write under $(dirname "$LFA_MICROPHONE_DIR")"; _rc=1
    fi
    return "$_rc"
}

lfa_microphone_sha256() {
    if lfa_microphone_have sha256sum; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif lfa_microphone_have shasum; then
        shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    else
        return 1
    fi
}

lfa_microphone_record_scrcpy() { # out serial scrcpy seconds source rate channels
    local _out="$1" _serial="$2" _scrcpy="$3" _secs="$4" _src="$5" _rate="$6" _ch="$7"
    local _tmp _log _pid _i _limit _rc=0 _outdir
    _outdir="$LFA_MICROPHONE_DIR"
    _tmp="$_outdir/record-live-$$.mkv"
    _log="$_outdir/record.log"
    rm -f "$_tmp" 2>/dev/null || true
    : > "$_log" 2>/dev/null || true
    "$_scrcpy" --serial "$_serial" --no-video --audio-source="$_src" --no-playback \
        --require-audio --audio-bit-rate=128000 --audio-buffer=50 \
        --record="$_tmp" --record-format=mkv >"$_log" 2>&1 &
    _pid=$!
    _limit=$((_secs * 10))
    _i=0
    while lfa_microphone_proc_active "$_pid" && [ "$_i" -lt "$_limit" ]; do
        sleep 0.1
        _i=$((_i + 1))
    done
    if lfa_microphone_proc_active "$_pid"; then
        kill -INT "$_pid" 2>/dev/null || true
        _i=0
        while lfa_microphone_proc_active "$_pid" && [ "$_i" -lt 30 ]; do
            sleep 0.1
            _i=$((_i + 1))
        done
        if lfa_microphone_proc_active "$_pid"; then
            kill -KILL "$_pid" 2>/dev/null || true
        fi
    fi
    wait "$_pid" 2>/dev/null || _rc=$?
    if [ ! -s "$_tmp" ]; then
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    fi
    if ! ffmpeg -hide_banner -loglevel error -y -i "$_tmp" -vn -ar "$_rate" -ac "$_ch" \
        "$_out" >>"$_log" 2>&1; then
        rm -f "$_tmp" "$_out" 2>/dev/null || true
        return 1
    fi
    [ -s "$_out" ] || { rm -f "$_tmp" "$_out" 2>/dev/null || true; return 1; }
    rm -f "$_tmp" 2>/dev/null || true
    return 0
}

lfa_microphone_record_termux() { # out seconds rate channels
    local _out="$1" _secs="$2" _rate="$3" _ch="$4"
    local _raw _log _i _limit _info
    _raw="$LFA_MICROPHONE_DIR/record-api-$$.m4a"
    _log="$LFA_MICROPHONE_DIR/record-api.log"
    rm -f "$_raw" 2>/dev/null || true
    : > "$_log" 2>/dev/null || true
    if ! termux-microphone-record -f "$_raw" -l "$_secs" -e aac -b 128 -r "$_rate" -c "$_ch" \
        >"$_log" 2>&1; then
        rm -f "$_raw" 2>/dev/null || true
        return 1
    fi
    _limit=$((_secs * 10 + 50))
    _i=0
    while [ "$_i" -lt "$_limit" ]; do
        _info="$(termux-microphone-record -i 2>/dev/null || true)"
        if [ -s "$_raw" ] && printf '%s' "$_info" | grep -q '"isRecording"[[:space:]]*:[[:space:]]*false'; then
            break
        fi
        if [ -s "$_raw" ] && [ -z "$_info" ]; then
            break
        fi
        sleep 0.1
        _i=$((_i + 1))
    done
    if [ ! -s "$_raw" ]; then
        rm -f "$_raw" 2>/dev/null || true
        return 1
    fi
    case "$_out" in
        *.m4a|*.aac|*.3gp|*.mp4)
            mv -f "$_raw" "$_out" 2>/dev/null || { rm -f "$_raw" 2>/dev/null || true; return 1; }
            ;;
        *)
            if ! lfa_microphone_have ffmpeg; then
                lfa_microphone_error "ffmpeg is required to convert the Termux:API recording to $_out."
                lfa_microphone_error "Use an .m4a output or install ffmpeg: pkg install ffmpeg"
                rm -f "$_raw" 2>/dev/null || true
                return 1
            fi
            if ! ffmpeg -hide_banner -loglevel error -y -i "$_raw" -ar "$_rate" -ac "$_ch" \
                "$_out" >>"$_log" 2>&1; then
                rm -f "$_raw" "$_out" 2>/dev/null || true
                return 1
            fi
            rm -f "$_raw" 2>/dev/null || true
            ;;
    esac
    [ -s "$_out" ] || return 1
    return 0
}

lfa_microphone_record() {
    local _out="" _secs="5" _src="mic" _rate="48000" _ch="1" _json=0
    local _force_fallback=0 _no_fallback=0 _method="" _dir="$LFA_MICROPHONE_DIR"
    local _scrcpy _serial _bytes _sha _tmp_out
    while [ $# -gt 0 ]; do
        case "$1" in
            --seconds|-l)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _secs="$2"; shift 2 ;;
            --source|--audio-source)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _src="$2"; shift 2 ;;
            --rate)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _rate="$2"; shift 2 ;;
            --channels)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _ch="$2"; shift 2 ;;
            --termux-api) _force_fallback=1; shift ;;
            --scrcpy|--no-fallback) _no_fallback=1; shift ;;
            --json) _json=1; shift ;;
            -h|--help) lfa_microphone_usage; return 0 ;;
            --) shift; if [ $# -gt 0 ]; then _out="$1"; shift; fi; [ $# -eq 0 ] || { lfa_microphone_error "Too many output paths."; return 2; } ;;
            -*) lfa_microphone_error "Unknown record option: $1"; return 2 ;;
            *) if [ -z "$_out" ]; then _out="$1"; shift; else lfa_microphone_error "Too many output paths."; return 2; fi ;;
        esac
    done
    if [ "$_force_fallback" = "1" ] && [ "$_no_fallback" = "1" ]; then
        lfa_microphone_error "--termux-api and --scrcpy/--no-fallback cannot be combined."
        return 2
    fi
    case "$_secs" in ''|*[!0-9]*) lfa_microphone_error "Record seconds must be a number."; return 2 ;; esac
    if [ "$_secs" -lt 1 ] || [ "$_secs" -gt 3600 ]; then
        lfa_microphone_error "Record seconds must be between 1 and 3600."
        return 2
    fi
    lfa_microphone_validate_common "$_src" "$_rate" "$_ch" || return 2
    mkdir -p "$_dir" 2>/dev/null || { lfa_microphone_error "Cannot create $_dir"; return 1; }
    chmod 700 "$_dir" 2>/dev/null || true
    if [ -z "$_out" ]; then
        _out="$_dir/record-$(date +%Y%m%d-%H%M%S 2>/dev/null || date +%s).wav"
        if [ -e "$_out" ]; then _out="$_dir/record-$(date +%Y%m%d-%H%M%S)-$$.wav"; fi
    fi
    mkdir -p "$(dirname "$_out")" 2>/dev/null || true

    if [ "$_force_fallback" = "0" ]; then
        _scrcpy="$(command -v scrcpy 2>/dev/null || true)"
        if [ -n "$_scrcpy" ] && lfa_microphone_have ffmpeg && _serial="$(lfa_microphone_adb_device 2>/dev/null)"; then
            if lfa_microphone_record_scrcpy "$_out" "$_serial" "$_scrcpy" "$_secs" "$_src" "$_rate" "$_ch"; then
                _method="scrcpy"
            fi
        fi
        if [ -z "$_method" ] && [ "$_no_fallback" = "1" ]; then
            lfa_microphone_error "Live scrcpy microphone recording failed or is unavailable."
            lfa_microphone_error "It needs a paired adb device, scrcpy and ffmpeg; pair with: lfa adb pair"
            return 1
        fi
    fi
    if [ -z "$_method" ]; then
        if ! lfa_microphone_have termux-microphone-record; then
            lfa_microphone_error "termux-microphone-record is not installed. In Termux run: pkg install termux-api"
            lfa_microphone_error "Install the Termux:API app too, or pair adb/scrcpy for the live path."
            return 1
        fi
        if ! lfa_microphone_record_termux "$_out" "$_secs" "$_rate" "$_ch"; then
            lfa_microphone_error "Termux:API microphone recording failed."
            tail -n 6 "$_dir/record-api.log" >&2 2>/dev/null || true
            return 1
        fi
        _method="termux-api"
    fi
    if [ ! -s "$_out" ]; then
        lfa_microphone_error "Microphone recording did not produce $_out."
        return 1
    fi
    _bytes="$(wc -c < "$_out" 2>/dev/null | tr -d ' \n')"
    _sha="$(lfa_microphone_sha256 "$_out" 2>/dev/null || true)"
    if [ "$_json" = "1" ]; then
        printf '{"path":"%s","bytes":%s,"sha256":"%s","method":"%s","seconds":%s,"rate":%s,"channels":%s,"audio_source":"%s"}\n' \
            "$(lfa_microphone_json_escape "$_out")" "${_bytes:-0}" "$(lfa_microphone_json_escape "$_sha")" \
            "$(lfa_microphone_json_escape "$_method")" "$_secs" "$_rate" "$_ch" \
            "$(lfa_microphone_json_escape "$_src")"
    else
        echo "Saved: $_out (${_bytes:-0} bytes, method $_method, source $_src, ${_secs}s)"
    fi
    return 0
}

lfa_microphone_cmd() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        start|up) lfa_microphone_start "$@" ;;
        stop|down) lfa_microphone_stop "$@" ;;
        status|st|serve)
            if [ "$_sub" = "serve" ]; then
                local _a="${1:-status}"
                [ $# -gt 0 ] && shift
                case "$_a" in
                    start|stop|status) ;;
                    *) lfa_microphone_error "Usage: lfa microphone serve start|stop|status"; return 2 ;;
                esac
                lfa_microphone_cmd "$_a" "$@"
            else
                lfa_microphone_status "$@"
            fi ;;
        doctor|check) lfa_microphone_doctor "$@" ;;
        record|rec) lfa_microphone_record "$@" ;;
        clean)
            lfa_microphone_stop >/dev/null 2>&1 || true
            rm -rf "$LFA_MICROPHONE_DIR" 2>/dev/null || true
            echo "Microphone temp dir removed: $LFA_MICROPHONE_DIR" ;;
        help|-h|--help) lfa_microphone_usage ;;
        *) lfa_microphone_error "Unknown microphone command: $_sub"; lfa_microphone_usage >&2; return 2 ;;
    esac
}
