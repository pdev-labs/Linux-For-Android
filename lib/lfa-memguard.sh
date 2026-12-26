#!/bin/bash
# Device memory guardian for Linux for Android (`lfa memguard`).
#
# Android has no swap and its low-memory killer can kill Termux (and every
# proot session with it) before a guest command notices.  This helper samples
# /proc/meminfo, classifies free memory as ok/low/critical, logs transitions,
# posts an Android notification when Termux:API is available, and can opt-in
# stop LFA headless servers when memory reaches the critical threshold.
#
# It never kills arbitrary processes and never changes Android LMK settings.
# State lives under $PREFIX/var/lib/lfa/memguard/ (mode 0700):
#   config    LOW_MB (0=auto), CRIT_MB (0=auto), INTERVAL, ACTION
#   state     latest sample (plain key=value, mode 0600)
#   guard.pid wrapper PID + /proc start time (mode 0600)
#   guard.log transition and relief history.
#
# LFA_MEMINFO_FILE overrides /proc/meminfo for tests and unusual layouts.

lfa_memguard_error() {
    echo "[!] $*" >&2
}

lfa_memguard_root() {
    printf '%s\n' "${LFA_MEMGUARD_ROOT:-$PREFIX/var/lib/lfa/memguard}"
}

lfa_memguard_config() { printf '%s/config\n' "$(lfa_memguard_root)"; }
lfa_memguard_state() { printf '%s/state\n' "$(lfa_memguard_root)"; }
lfa_memguard_pidfile() { printf '%s/guard.pid\n' "$(lfa_memguard_root)"; }
lfa_memguard_logfile() { printf '%s/guard.log\n' "$(lfa_memguard_root)"; }
lfa_memguard_meminfo() { printf '%s\n' "${LFA_MEMINFO_FILE:-/proc/meminfo}"; }

lfa_memguard_usage() {
    cat <<'MEMGUARDHELP'
Linux for Android - memory guardian

Usage: lfa memguard <command> [options]

  status [--json]          current memory level, thresholds and guard state
  check [--json] [--low-mb N] [--critical-mb N]
                           one-shot check; exit 0=ok, 1=low, 2=critical
  start [options]          start the background guardian
  stop                     stop the guardian (keeps config and history)
  disable                  stop and remove config/state/history
  logs [--follow]          show recent guardian transitions
  help                     show this help

Options for start:
  --low-mb N               low-memory threshold in MiB (default: auto 12%)
  --critical-mb N          critical threshold in MiB (default: auto 6%)
  --interval S             sample interval in seconds (default: 10)
  --action notify|stop-headless
                           critical action (default: notify; stop-headless
                           stops running LFA headless servers only)
  --restart                restart an already-running guardian

The auto thresholds scale with MemTotal (12% low, 6% critical, with minimums
of 256 MiB and 128 MiB).  Critical must be lower than low.  The guardian only
reads /proc/meminfo (no root, never changes Android LMK settings), logs transitions to
$PREFIX/var/lib/lfa/memguard/guard.log, and posts a notification through
Termux:API when available.  `--action stop-headless` is an explicit opt-in
relief action; it never kills desktops, shells or unrelated processes.
MEMGUARDHELP
}

lfa_memguard_read_mem() {
    local _f _out
    _f="$(lfa_memguard_meminfo)"
    [ -r "$_f" ] || return 1
    _out="$(awk '
        /^MemTotal:/ { t=$2 }
        /^MemAvailable:/ { a=$2; ha=1 }
        /^MemFree:/ { f=$2 }
        /^Buffers:/ { b=$2 }
        /^Cached:/ { c=$2 }
        /^SwapTotal:/ { st=$2 }
        /^SwapFree:/ { sf=$2 }
        END {
            if (!ha) a=f+b+c;
            printf "%d %d %d %d\n", int(t/1024), int(a/1024), int(st/1024), int(sf/1024);
        }' "$_f" 2>/dev/null)" || return 1
    case "$_out" in
        ''|*[!0-9\ ]*) return 1 ;;
    esac
    printf '%s\n' "$_out"
}

lfa_memguard_config_load() {
    local _cf _k _v
    LFA_MEMGUARD_CFG_LOW=0
    LFA_MEMGUARD_CFG_CRIT=0
    LFA_MEMGUARD_CFG_INTERVAL=10
    LFA_MEMGUARD_CFG_ACTION="notify"
    _cf="$(lfa_memguard_config)"
    [ -r "$_cf" ] || return 0
    while IFS='=' read -r _k _v; do
        case "$_k" in
            LOW_MB) case "$_v" in ''|*[!0-9]*) ;; *) LFA_MEMGUARD_CFG_LOW="$_v" ;; esac ;;
            CRIT_MB) case "$_v" in ''|*[!0-9]*) ;; *) LFA_MEMGUARD_CFG_CRIT="$_v" ;; esac ;;
            INTERVAL) case "$_v" in ''|*[!0-9.]*|.*|*..*) ;; *) [ "$_v" != "0" ] && LFA_MEMGUARD_CFG_INTERVAL="$_v" ;; esac ;;
            ACTION) case "$_v" in notify|stop-headless) LFA_MEMGUARD_CFG_ACTION="$_v" ;; esac ;;
        esac
    done < "$_cf"
    return 0
}

lfa_memguard_config_save() {
    local _root _tmp
    _root="$(lfa_memguard_root)"
    mkdir -p "$_root" 2>/dev/null || { lfa_memguard_error "Could not create $_root."; return 1; }
    chmod 700 "$_root" 2>/dev/null || true
    _tmp="$_root/config.tmp.$$"
    {
        printf '# LFA memory guardian (managed by lfa-memguard.sh)\n'
        printf 'LOW_MB=%s\n' "${LFA_MEMGUARD_CFG_LOW:-0}"
        printf 'CRIT_MB=%s\n' "${LFA_MEMGUARD_CFG_CRIT:-0}"
        printf 'INTERVAL=%s\n' "${LFA_MEMGUARD_CFG_INTERVAL:-10}"
        printf 'ACTION=%s\n' "${LFA_MEMGUARD_CFG_ACTION:-notify}"
    } > "$_tmp" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; return 1; }
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$(lfa_memguard_config)" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        lfa_memguard_error "Could not write guardian config."
        return 1
    }
    return 0
}

# $1=total_mb $2=low_override(0 auto) $3=crit_override(0 auto)
# prints "low_mb crit_mb"
lfa_memguard_thresholds() {
    local _total="${1:-0}" _low="${2:-0}" _crit="${3:-0}"
    case "$_total" in ''|*[!0-9]*) _total=0 ;; esac
    case "$_low" in ''|*[!0-9]*) _low=0 ;; esac
    case "$_crit" in ''|*[!0-9]*) _crit=0 ;; esac
    if [ "$_low" -le 0 ]; then
        _low=$(( _total * 12 / 100 ))
        [ "$_low" -lt 256 ] && _low=256
    fi
    if [ "$_crit" -le 0 ]; then
        _crit=$(( _total * 6 / 100 ))
        [ "$_crit" -lt 128 ] && _crit=128
    fi
    if [ "$_crit" -ge "$_low" ]; then
        _crit=$(( _low / 2 ))
        [ "$_crit" -lt 1 ] && _crit=1
    fi
    printf '%s %s\n' "$_low" "$_crit"
}

# evaluates current memory; sets LFA_MEMGUARD_EVAL_* globals and returns
# 0 ok, 1 low, 2 critical (or 3 when memory cannot be read).
lfa_memguard_eval() {  # $1 optional low override, $2 optional crit override
    local _mem _total _avail _st _sf _thr _low _crit
    _mem="$(lfa_memguard_read_mem 2>/dev/null || true)"
    [ -n "$_mem" ] || return 3
    read -r _total _avail _st _sf <<< "$_mem"
    _thr="$(lfa_memguard_thresholds "$_total" "${1:-0}" "${2:-0}")"
    read -r _low _crit <<< "$_thr"
    # shellcheck disable=SC2034  # consumed by callers
    LFA_MEMGUARD_EVAL_TOTAL="$_total"
    LFA_MEMGUARD_EVAL_AVAIL="$_avail"
    LFA_MEMGUARD_EVAL_SWAP_TOTAL="$_st"
    LFA_MEMGUARD_EVAL_SWAP_FREE="$_sf"
    LFA_MEMGUARD_EVAL_LOW="$_low"
    LFA_MEMGUARD_EVAL_CRIT="$_crit"
    if [ "$_avail" -le "$_crit" ]; then
        LFA_MEMGUARD_EVAL_LEVEL="critical"
        return 2
    elif [ "$_avail" -le "$_low" ]; then
        LFA_MEMGUARD_EVAL_LEVEL="low"
        return 1
    fi
    LFA_MEMGUARD_EVAL_LEVEL="ok"
    return 0
}

lfa_memguard_proc_start() {
    local _p="$1" _s=""
    [ -r "/proc/$_p/stat" ] && _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $20}')"
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_memguard_pid_alive() {
    local _pf _pid="" _start="" _cur=""
    _pf="$(lfa_memguard_pidfile)"
    [ -r "$_pf" ] || return 1
    read -r _pid _start < "$_pf" 2>/dev/null || true
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_pid" 2>/dev/null || return 1
    if [ -r "/proc/$_pid/stat" ]; then
        case "$(sed 's/.*) //' "/proc/$_pid/stat" 2>/dev/null | awk '{print $1}')" in
            Z|X) return 1 ;;
        esac
    fi
    if [ -n "$_start" ] && [ "$_start" != "0" ]; then
        _cur="$(lfa_memguard_proc_start "$_pid")"
        [ "$_cur" != "0" ] && [ "$_cur" != "$_start" ] && return 1
    fi
    printf '%s\n' "$_pid"
    return 0
}

lfa_memguard_state_get() {
    local _sf _v=""
    _sf="$(lfa_memguard_state)"
    [ -r "$_sf" ] || return 0
    _v="$(sed -n "s/^${1}=//p" "$_sf" 2>/dev/null | tail -n 1)"
    printf '%s\n' "$_v"
}

lfa_memguard_state_write() {  # level avail total low crit st sf
    local _root _sf _tmp _ts
    _root="$(lfa_memguard_root)"
    _sf="$(lfa_memguard_state)"
    _tmp="$_root/state.tmp.$$"
    _ts="$(date +%Y-%m-%dT%H:%M:%S)"
    (
        umask 077
        printf 'TIME=%s\nLEVEL=%s\nAVAIL_MB=%s\nTOTAL_MB=%s\nLOW_MB=%s\nCRIT_MB=%s\nSWAP_TOTAL_MB=%s\nSWAP_FREE_MB=%s\nPID=%s\n' \
            "$_ts" "$1" "$2" "$3" "$4" "$5" "${6:-0}" "${7:-0}" "$$" > "$_tmp"
    ) 2>/dev/null || return 1
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_sf" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; return 1; }
    return 0
}

lfa_memguard_relieve_headless() {
    local _i
    declare -F lfa_headless_pid_alive >/dev/null 2>&1 || return 0
    declare -F lfa_headless_stop_instance >/dev/null 2>&1 || return 0
    while IFS= read -r _i; do
        [ -n "$_i" ] || continue
        if lfa_headless_pid_alive "$_i" >/dev/null 2>&1; then
            lfa_headless_stop_instance "$_i" >/dev/null 2>&1 || true
            echo "relieved-instance=$_i"
        fi
    done < <(pd_instances 2>/dev/null || true)
    return 0
}

lfa_memguard_monitor() {
    local _prev="init" _interval _action _low_ov _crit_ov _rc _mem _total _avail _st _sf
    local _thr _low _crit _level _ts _message _notify
    lfa_memguard_config_load
    _interval="$LFA_MEMGUARD_CFG_INTERVAL"
    _action="$LFA_MEMGUARD_CFG_ACTION"
    _low_ov="$LFA_MEMGUARD_CFG_LOW"
    _crit_ov="$LFA_MEMGUARD_CFG_CRIT"
    trap 'exit 0' TERM INT
    # Keep the state directory available for the whole lifetime.
    mkdir -p "$(lfa_memguard_root)" 2>/dev/null || true
    chmod 700 "$(lfa_memguard_root)" 2>/dev/null || true
    while :; do
        _mem="$(lfa_memguard_read_mem 2>/dev/null || true)"
        if [ -n "$_mem" ]; then
            read -r _total _avail _st _sf <<< "$_mem"
            _thr="$(lfa_memguard_thresholds "$_total" "$_low_ov" "$_crit_ov")"
            read -r _low _crit <<< "$_thr"
            _rc=0
            if [ "$_avail" -le "$_crit" ]; then
                _level="critical"; _rc=2
            elif [ "$_avail" -le "$_low" ]; then
                _level="low"; _rc=1
            else
                _level="ok"; _rc=0
            fi
            _ts="$(date +%Y-%m-%dT%H:%M:%S)"
            lfa_memguard_state_write "$_level" "$_avail" "$_total" "$_low" "$_crit" "$_st" "$_sf" || true
            if [ "$_prev" = "init" ] || [ "$_level" != "$_prev" ]; then
                echo "[$_ts] LEVEL=$_level avail=${_avail}MB total=${_total}MB low=${_low}MB critical=${_crit}MB"
                _notify=0
                case "$_level" in
                    critical)
                        _message="Critical memory: ${_avail} MB available (threshold ${_crit} MB). Close heavy apps or stop unused sessions."
                        _notify=1 ;;
                    low)
                        _message="Low memory: ${_avail} MB available (threshold ${_low} MB). Save work and close unused apps."
                        _notify=1 ;;
                    ok)
                        if [ "$_prev" = "low" ] || [ "$_prev" = "critical" ]; then
                            _message="Memory recovered: ${_avail} MB available."
                            _notify=1
                        fi ;;
                esac
                if [ "$_notify" = "1" ] && declare -F lfa_notify_android >/dev/null 2>&1; then
                    lfa_notify_android "Linux for Android memory guard" "$_message" "lfa-memguard" >/dev/null 2>&1 || true
                fi
                if [ "$_level" = "critical" ] && [ "$_action" = "stop-headless" ]; then
                    lfa_memguard_relieve_headless || true
                fi
                _prev="$_level"
            fi
        fi
        sleep "$_interval" 2>/dev/null || sleep 10
    done
}

lfa_memguard_cmd() {
    local _sub="" _json=0 _follow=0 _restart=0
    local _low="" _crit="" _interval="" _action=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            --follow|-f) _follow=1; shift ;;
            --restart) _restart=1; shift ;;
            --low-mb)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _low="$2"; shift 2 ;;
            --critical-mb|--crit-mb)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _crit="$2"; shift 2 ;;
            --interval)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _interval="$2"; shift 2 ;;
            --action)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _action="$2"; shift 2 ;;
            -h|--help) lfa_memguard_usage; return 0 ;;
            --) shift; break ;;
            -*) echo "Unknown memguard option: $1" >&2; return 2 ;;
            *)
                if [ -z "$_sub" ]; then _sub="$1"; shift
                else echo "Unexpected memguard argument: $1" >&2; return 2
                fi ;;
        esac
    done
    [ -n "$_sub" ] || _sub="status"
    case "$_sub" in
        st) _sub=status ;; chk) _sub=check ;; log) _sub=logs ;;
        off|rm|remove) _sub=disable ;;
    esac
    # Validate numeric options once for commands that use them.
    if [ -n "$_low" ]; then
        case "$_low" in ''|*[!0-9]*) echo "Invalid --low-mb: $_low" >&2; return 2 ;; esac
        [ "$_low" -gt 0 ] || { echo "Invalid --low-mb: must be greater than 0." >&2; return 2; }
    fi
    if [ -n "$_crit" ]; then
        case "$_crit" in ''|*[!0-9]*) echo "Invalid --critical-mb: $_crit" >&2; return 2 ;; esac
        [ "$_crit" -gt 0 ] || { echo "Invalid --critical-mb: must be greater than 0." >&2; return 2; }
    fi
    if [ -n "$_interval" ]; then
        case "$_interval" in ''|*[!0-9.]*|.*|*..*|*.) echo "Invalid --interval: $_interval" >&2; return 2 ;; esac
        [ "$_interval" != "0" ] || { echo "Invalid --interval: must be greater than 0." >&2; return 2; }
    fi

    lfa_memguard_config_load
    local _cfg_low="$LFA_MEMGUARD_CFG_LOW" _cfg_crit="$LFA_MEMGUARD_CFG_CRIT"
    local _cfg_interval="$LFA_MEMGUARD_CFG_INTERVAL" _cfg_action="$LFA_MEMGUARD_CFG_ACTION"

    case "$_sub" in
        help) lfa_memguard_usage ;;
        __monitor)
            lfa_memguard_monitor
            ;;
        check)
            local _ol="${_low:-$_cfg_low}" _oc="${_crit:-$_cfg_crit}" _rc=0 _lvl _thr
            if [ -n "$_low" ] && [ -n "$_crit" ] && [ "$_crit" -ge "$_low" ]; then
                echo "[!] --critical-mb must be lower than --low-mb." >&2
                return 2
            fi
            lfa_memguard_eval "$_ol" "$_oc" || _rc=$?
            if [ "$_rc" = "3" ]; then
                lfa_memguard_error "Could not read $(lfa_memguard_meminfo)."
                return 2
            fi
            if [ "$_json" = "1" ]; then
                printf '{"level":"%s","available_mb":%s,"total_mb":%s,"low_mb":%s,"critical_mb":%s,"swap_total_mb":%s,"swap_free_mb":%s}\n' \
                    "$LFA_MEMGUARD_EVAL_LEVEL" "$LFA_MEMGUARD_EVAL_AVAIL" "$LFA_MEMGUARD_EVAL_TOTAL" \
                    "$LFA_MEMGUARD_EVAL_LOW" "$LFA_MEMGUARD_EVAL_CRIT" \
                    "$LFA_MEMGUARD_EVAL_SWAP_TOTAL" "$LFA_MEMGUARD_EVAL_SWAP_FREE"
            else
                printf 'level=%s available_mb=%s total_mb=%s low_mb=%s critical_mb=%s\n' \
                    "$LFA_MEMGUARD_EVAL_LEVEL" "$LFA_MEMGUARD_EVAL_AVAIL" "$LFA_MEMGUARD_EVAL_TOTAL" \
                    "$LFA_MEMGUARD_EVAL_LOW" "$LFA_MEMGUARD_EVAL_CRIT"
            fi
            return "$_rc"
            ;;
        status)
            local _pid="" _rc=0 _st_time _st_level _st_avail
            _pid="$(lfa_memguard_pid_alive 2>/dev/null || true)"
            if [ -z "$_pid" ] && [ -e "$(lfa_memguard_pidfile)" ]; then
                rm -f "$(lfa_memguard_pidfile)" 2>/dev/null || true
            fi
            lfa_memguard_eval "$_cfg_low" "$_cfg_crit" || _rc=$?
            if [ "$_rc" = "3" ]; then
                lfa_memguard_error "Could not read $(lfa_memguard_meminfo)."
                return 2
            fi
            _st_time="$(lfa_memguard_state_get TIME)"
            _st_level="$(lfa_memguard_state_get LEVEL)"
            _st_avail="$(lfa_memguard_state_get AVAIL_MB)"
            if [ "$_json" = "1" ]; then
                printf '{"running":%s,"pid":%s,"level":"%s","available_mb":%s,"total_mb":%s,"low_mb":%s,"critical_mb":%s,"swap_total_mb":%s,"swap_free_mb":%s,"action":"%s","interval":"%s","low_override_mb":%s,"critical_override_mb":%s,"last_time":"%s","last_level":"%s","last_available_mb":%s,"state_dir":"%s","log":"%s"}\n' \
                    "$([ -n "$_pid" ] && echo true || echo false)" "${_pid:-0}" \
                    "$LFA_MEMGUARD_EVAL_LEVEL" "$LFA_MEMGUARD_EVAL_AVAIL" "$LFA_MEMGUARD_EVAL_TOTAL" \
                    "$LFA_MEMGUARD_EVAL_LOW" "$LFA_MEMGUARD_EVAL_CRIT" \
                    "$LFA_MEMGUARD_EVAL_SWAP_TOTAL" "$LFA_MEMGUARD_EVAL_SWAP_FREE" \
                    "$_cfg_action" "$_cfg_interval" "$_cfg_low" "$_cfg_crit" \
                    "$_st_time" "$_st_level" "${_st_avail:-0}" \
                    "$(lfa_memguard_root)" "$(lfa_memguard_logfile)"
            else
                echo "guard:          $([ -n "$_pid" ] && echo "running (pid $_pid)" || echo stopped)"
                echo "level:          $LFA_MEMGUARD_EVAL_LEVEL"
                echo "available:      $LFA_MEMGUARD_EVAL_AVAIL MB (total $LFA_MEMGUARD_EVAL_TOTAL MB)"
                echo "thresholds:     low $LFA_MEMGUARD_EVAL_LOW MB, critical $LFA_MEMGUARD_EVAL_CRIT MB"
                echo "swap:           $LFA_MEMGUARD_EVAL_SWAP_FREE MB free / $LFA_MEMGUARD_EVAL_SWAP_TOTAL MB"
                echo "sampling:       every ${_cfg_interval}s; critical action $_cfg_action"
                echo "last sample:    ${_st_time:-none} ${_st_level:-} ${_st_avail:+(${_st_avail} MB)}"
                echo "state dir:      $(lfa_memguard_root)"
                echo "log:            $(lfa_memguard_logfile)"
            fi
            ;;
        start)
            local _new_low="$_cfg_low" _new_crit="$_cfg_crit" _new_int="$_cfg_interval" _new_act="$_cfg_action"
            [ -n "$_low" ] && _new_low="$_low"
            [ -n "$_crit" ] && _new_crit="$_crit"
            [ -n "$_interval" ] && _new_int="$_interval"
            [ -n "$_action" ] && _new_act="$_action"
            case "$_new_act" in notify|stop-headless) ;; *) echo "Invalid --action: $_new_act (use notify or stop-headless)." >&2; return 2 ;; esac
            if [ "$_new_low" != "0" ] && [ "$_new_crit" != "0" ] && [ "$_new_crit" -ge "$_new_low" ]; then
                echo "[!] --critical-mb must be lower than --low-mb." >&2
                return 2
            fi
            LFA_MEMGUARD_CFG_LOW="$_new_low"
            LFA_MEMGUARD_CFG_CRIT="$_new_crit"
            LFA_MEMGUARD_CFG_INTERVAL="$_new_int"
            LFA_MEMGUARD_CFG_ACTION="$_new_act"
            local _oldpid
            _oldpid="$(lfa_memguard_pid_alive 2>/dev/null || true)"
            if [ -n "$_oldpid" ] && [ "$_restart" != "1" ]; then
                lfa_memguard_config_save || return 1
                echo "[i] Memory guardian is already running (pid $_oldpid)."
                return 0
            fi
            if [ -n "$_oldpid" ] && [ "$_restart" = "1" ]; then
                kill "$_oldpid" 2>/dev/null || true
                local _wi=0
                while [ "$_wi" -lt 20 ] && kill -0 "$_oldpid" 2>/dev/null; do sleep 0.1 2>/dev/null || sleep 1; _wi=$((_wi + 1)); done
                kill -9 "$_oldpid" 2>/dev/null || true
                rm -f "$(lfa_memguard_pidfile)" 2>/dev/null || true
            fi
            lfa_memguard_config_save || return 1
            local _root _log _pid _start _self
            _root="$(lfa_memguard_root)"
            _log="$(lfa_memguard_logfile)"
            _self="${LFA_SELF:-$0}"
            nohup bash "$_self" --cli memguard __monitor >> "$_log" 2>&1 </dev/null &
            _pid=$!
            local _i=0
            while [ "$_i" -lt 5 ]; do
                sleep 0.1 2>/dev/null || sleep 1
                kill -0 "$_pid" 2>/dev/null || break
                _i=$((_i + 1))
            done
            if ! kill -0 "$_pid" 2>/dev/null; then
                lfa_memguard_error "Memory guardian exited immediately. Log:"
                tail -n 20 "$_log" >&2 2>/dev/null || true
                rm -f "$(lfa_memguard_pidfile)" 2>/dev/null || true
                return 1
            fi
            _start="$(lfa_memguard_proc_start "$_pid")"
            ( umask 077; printf '%s %s\n' "$_pid" "${_start:-0}" > "$(lfa_memguard_pidfile)" ) 2>/dev/null || true
            chmod 600 "$(lfa_memguard_pidfile)" 2>/dev/null || true
            echo "[ok] Memory guardian started (pid $_pid, interval ${_new_int}s, action $_new_act)."
            echo "     Log: $_log"
            ;;
        stop)
            local _pid _i=0
            _pid="$(lfa_memguard_pid_alive 2>/dev/null || true)"
            if [ -n "$_pid" ]; then
                kill "$_pid" 2>/dev/null || true
                while [ "$_i" -lt 25 ]; do
                    kill -0 "$_pid" 2>/dev/null || break
                    sleep 0.1 2>/dev/null || sleep 1
                    _i=$((_i + 1))
                done
                kill -9 "$_pid" 2>/dev/null || true
                rm -f "$(lfa_memguard_pidfile)" 2>/dev/null || true
                echo "[ok] Memory guardian stopped."
            else
                rm -f "$(lfa_memguard_pidfile)" 2>/dev/null || true
                echo "[i] Memory guardian is not running."
            fi
            ;;
        disable)
            local _pid
            _pid="$(lfa_memguard_pid_alive 2>/dev/null || true)"
            if [ -n "$_pid" ]; then
                kill "$_pid" 2>/dev/null || true
                sleep 0.2 2>/dev/null || sleep 1
                kill -9 "$_pid" 2>/dev/null || true
            fi
            rm -rf "$(lfa_memguard_root)" 2>/dev/null || true
            echo "[ok] Memory guardian disabled (config, state and log removed)."
            ;;
        logs)
            local _log
            _log="$(lfa_memguard_logfile)"
            [ -f "$_log" ] || { echo "[i] No memory guardian log yet."; return 0; }
            if [ "$_follow" = "1" ]; then exec tail -n 50 -f "$_log"; fi
            tail -n 50 "$_log"
            ;;
        *) echo "Unknown memguard command: $_sub" >&2; lfa_memguard_usage >&2; return 2 ;;
    esac
}
