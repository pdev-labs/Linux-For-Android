#!/bin/bash
# Distributed C/C++ builds with Termux or guest distcc workers (`lfa distcc`).
#
# The local worker binds 127.0.0.1:3632 by default.  `--lan` is explicit
# opt-in to bind a LAN address and adds a private-address allowlist.  Manual
# peers or `lfa distcc discover` can add workers on the local network, and
# `lfa distcc env` exports DISTCC_HOSTS/DISTCC_FALLBACK for a build.
#
# Persistent configuration lives under $PREFIX/var/lib/lfa/distcc (override
# LFA_DISTCC_CONFIG_DIR); worker PIDs and logs live under
# $PREFIX/tmp/lfa-distcc (override LFA_DISTCC_DIR).  No package is installed
# automatically: install Termux's `distcc` package (or a guest's distcc and
# compiler) first.  Distcc requires matching compiler versions on clients and
# workers; `lfa distcc doctor` reports them and checks peer reachability.

LFA_DISTCC_DIR="${LFA_DISTCC_DIR:-$PREFIX/tmp/lfa-distcc}"
LFA_DISTCC_CONFIG_DIR="${LFA_DISTCC_CONFIG_DIR:-$PREFIX/var/lib/lfa/distcc}"
LFA_DISTCC_DEFAULT_PORT=3632
LFA_DISTCC_DEFAULT_JOBS=2
LFA_DISTCC_DEFAULT_COMPILER=cc

lfa_distcc_error() {
    echo "[!] $*" >&2
}

lfa_distcc_usage() {
    cat <<'DISTCCHELP'
Usage: lfa distcc <command> [options]

  status [--json]          show configuration, tools, workers and peers
  doctor [-i NAME]         check distcc/distccd/compiler versions, bind and
                           peer reachability (with -i also check that guest)
  enable|on [options]      save a cluster configuration and restart a running
                           worker with it (does not start a stopped worker):
                             --port PORT          distccd port (default 3632)
                             --jobs N             worker compiler jobs (default 2)
                             --compiler CMD       compiler name/path (default cc)
                             --peer HOST[:PORT]   add a manual worker (repeatable)
                             --fallback-local 0|1 allow local compile if all
                                                  peers fail (default 1)
                             --lan                opt in to LAN binding
                             --listen ADDR        bind address; loopback only
                                                  unless --lan is given
                             --allow CIDR         worker allowlist (repeatable,
                                                  with --lan; defaults to
                                                  127.0.0.1 plus private ranges)
  disable|off              stop managed workers and remove saved configuration
  clean                    stop managed workers and remove $PREFIX/tmp/lfa-distcc
  worker [status] [-i NAME] [--json]
  worker start|stop|restart [-i NAME] [--json]
                           manage the Termux worker (default) or a worker
                           inside instance NAME; uses saved configuration
  peers [list] [--json]    list configured manual peers
  peers add HOST[:PORT]    add a peer to the saved configuration
  peers remove HOST[:PORT] remove a peer from the saved configuration
  discover [--subnet A.B.C.0/24] [--port PORT] [--add] [--json]
                           probe private IPv4 LAN addresses for distccd;
                           --add appends responders to the peer list
  env [--json]             print shell exports for DISTCC_HOSTS,
                           DISTCC_FALLBACK and CC="distcc CMD"
  help | -h                show this help

The local worker command is:
  distccd --daemon --no-detach --log-stderr --listen ADDR --port PORT \
          --jobs N --allow CIDR...

Without --lan, ADDR is 127.0.0.1 and only loopback is allowed.  With --lan,
ADDR defaults to 0.0.0.0 and the allowlist defaults to loopback plus
192.168.0.0/16, 10.0.0.0/8 and 172.16.0.0/12; pass --allow to narrow it.
With -i NAME, the same command runs via proot-distro login inside the guest.

Install distcc in Termux with `pkg install distcc` and a compiler; install
distcc and the same compiler/version inside a guest for guest workers.
Worker start also ensures $PREFIX/lib/distcc/<compiler> is a symlink to the
configured compiler (the distccd masquerade allowlist), so no insecure TCP
mode is needed.
Peers are manual HOST[:PORT] entries or private IPv4 LAN discovery results.
`lfa distcc env` exports DISTCC_FALLBACK=1 by default so a failed
remote worker falls back to a local compile.  No packages are installed
automatically and LAN discovery never scans public addresses.
DISTCCHELP
}

lfa_distcc_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_distcc_have() {
    command -v "$1" >/dev/null 2>&1
}

lfa_distcc_valid_port() {
    case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

lfa_distcc_valid_jobs() {
    case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1 ] && [ "$1" -le 256 ]
}

lfa_distcc_valid_compiler() {
    case "${1:-}" in ''|*[!A-Za-z0-9._/+-]*) return 1 ;; esac
    case "${1:-}" in -*|*/) return 1 ;; esac
    return 0
}

lfa_distcc_valid_ipv4() {
    local _ip="${1:-}" _o _o2 _nodots
    local -a _parts=()
    case "$_ip" in ''|.*|*.|*..*|*[!0-9.]*) return 1 ;; esac
    _nodots="${_ip//./}"
    [ $(( ${#_ip} - ${#_nodots} )) -eq 3 ] || return 1
    IFS=. read -r -a _parts <<< "$_ip"
    [ "${#_parts[@]}" -eq 4 ] || return 1
    for _o in "${_parts[@]}"; do
        case "$_o" in ''|*[!0-9]*) return 1 ;; esac
        _o2="${_o#"${_o%%[!0]*}"}"
        [ -n "$_o2" ] || _o2=0
        [ "$_o2" -le 255 ] || return 1
    done
    return 0
}

lfa_distcc_valid_cidr() { # IPv4 or IPv4/prefix (prefix 1..32)
    local _v="${1:-}" _ip _p
    case "$_v" in
        */*) _ip="${_v%%/*}"; _p="${_v#*/}"
             lfa_distcc_valid_ipv4 "$_ip" || return 1
             case "$_p" in ''|*[!0-9]*) return 1 ;; esac
             [ "$_p" -ge 1 ] && [ "$_p" -le 32 ] ;;
        *) lfa_distcc_valid_ipv4 "$_v" ;;
    esac
}

lfa_distcc_private_ipv4() {
    lfa_distcc_valid_ipv4 "${1:-}" || return 1
    case "$1" in
        10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[0-1].*) return 0 ;;
        *) return 1 ;;
    esac
}

lfa_distcc_loopback_ipv4() {
    lfa_distcc_valid_ipv4 "${1:-}" || return 1
    case "$1" in
        127.*) return 0 ;;
        *) return 1 ;;
    esac
}

lfa_distcc_normalize_peer() { # raw default_port
    local _raw="${1:-}" _def="${2:-$LFA_DISTCC_DEFAULT_PORT}" _host _port
    case "$_raw" in
        *:*)
            _host="${_raw%%:*}"
            _port="${_raw#*:}"
            case "$_port" in *:*) return 1 ;; esac
            ;;
        *)
            _host="$_raw"
            _port="$_def"
            ;;
    esac
    [ -n "$_host" ] || return 1
    case "$_host" in *[!A-Za-z0-9._-]*) return 1 ;; esac
    case "$_host" in -*|.*|*..*) return 1 ;; esac
    lfa_distcc_valid_port "$_port" || return 1
    printf '%s:%s\n' "$_host" "$_port"
}

lfa_distcc_config_file() {
    printf '%s/config.conf\n' "$LFA_DISTCC_CONFIG_DIR"
}

lfa_distcc_config_reset() {
    LFA_DISTCC_CONFIGURED=0
    LFA_DISTCC_PORT="$LFA_DISTCC_DEFAULT_PORT"
    LFA_DISTCC_JOBS="$LFA_DISTCC_DEFAULT_JOBS"
    LFA_DISTCC_COMPILER="$LFA_DISTCC_DEFAULT_COMPILER"
    LFA_DISTCC_FALLBACK_LOCAL=1
    LFA_DISTCC_LAN=0
    LFA_DISTCC_LISTEN=127.0.0.1
    LFA_DISTCC_ALLOW=("127.0.0.1")
    LFA_DISTCC_PEERS=()
}

lfa_distcc_config_load() {
    local _cfg _k _v _norm _item _bad
    local -a _vals=() _next=()
    lfa_distcc_config_reset
    _cfg="$(lfa_distcc_config_file)"
    [ -r "$_cfg" ] || return 0
    LFA_DISTCC_CONFIGURED=1
    while IFS='=' read -r _k _v || [ -n "$_k" ]; do
        case "$_k" in ''|\#*) continue ;; esac
        case "$_k" in
            PORT) lfa_distcc_valid_port "$_v" && LFA_DISTCC_PORT="$_v" ;;
            JOBS) lfa_distcc_valid_jobs "$_v" && LFA_DISTCC_JOBS="$_v" ;;
            COMPILER) lfa_distcc_valid_compiler "$_v" && LFA_DISTCC_COMPILER="$_v" ;;
            FALLBACK_LOCAL) case "$_v" in 0|1) LFA_DISTCC_FALLBACK_LOCAL="$_v" ;; esac ;;
            LAN) case "$_v" in 0|1) LFA_DISTCC_LAN="$_v" ;; esac ;;
            LISTEN) lfa_distcc_valid_ipv4 "$_v" && LFA_DISTCC_LISTEN="$_v" ;;
            ALLOW)
                _bad=0; _next=()
                IFS=, read -r -a _vals <<< "$_v"
                for _item in ${_vals[@]+"${_vals[@]}"}; do
                    if lfa_distcc_valid_cidr "$_item"; then
                        _next+=("$_item")
                    else
                        _bad=1; break
                    fi
                done
                if [ "$_bad" = "0" ] && [ "${#_next[@]}" -gt 0 ]; then
                    LFA_DISTCC_ALLOW=("${_next[@]}")
                fi
                ;;
            PEERS)
                _bad=0; _next=()
                IFS=, read -r -a _vals <<< "$_v"
                for _item in ${_vals[@]+"${_vals[@]}"}; do
                    [ -n "$_item" ] || continue
                    if _norm="$(lfa_distcc_normalize_peer "$_item" "$LFA_DISTCC_PORT")"; then
                        _next+=("$_norm")
                    else
                        _bad=1; break
                    fi
                done
                if [ "$_bad" = "0" ]; then
                    LFA_DISTCC_PEERS=("${_next[@]}")
                fi
                ;;
        esac
    done < "$_cfg"
    return 0
}

lfa_distcc_config_save() {
    local _dir="$LFA_DISTCC_CONFIG_DIR" _cfg _tmp _allow_csv _peers_csv
    _cfg="$(lfa_distcc_config_file)"
    mkdir -p "$_dir" 2>/dev/null || {
        lfa_distcc_error "Could not create distcc config directory $_dir."
        return 1
    }
    chmod 700 "$_dir" 2>/dev/null || true
    _allow_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_ALLOW[*]}")"
    _peers_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_PEERS[*]}")"
    _tmp="$_cfg.tmp.$$"
    if ! (
        umask 077
        {
            printf '# LFA distcc cluster configuration (managed by lfa-distcc.sh)\n'
            printf 'ENABLED=1\n'
            printf 'PORT=%s\n' "$LFA_DISTCC_PORT"
            printf 'JOBS=%s\n' "$LFA_DISTCC_JOBS"
            printf 'COMPILER=%s\n' "$LFA_DISTCC_COMPILER"
            printf 'FALLBACK_LOCAL=%s\n' "$LFA_DISTCC_FALLBACK_LOCAL"
            printf 'LAN=%s\n' "$LFA_DISTCC_LAN"
            printf 'LISTEN=%s\n' "$LFA_DISTCC_LISTEN"
            printf 'ALLOW=%s\n' "$_allow_csv"
            printf 'PEERS=%s\n' "$_peers_csv"
        } > "$_tmp"
    ); then
        rm -f "$_tmp" 2>/dev/null || true
        lfa_distcc_error "Could not write distcc config $_tmp."
        return 1
    fi
    chmod 600 "$_tmp" 2>/dev/null || true
    if ! mv -f "$_tmp" "$_cfg" 2>/dev/null; then
        rm -f "$_tmp" 2>/dev/null || true
        lfa_distcc_error "Could not install distcc config $_cfg."
        return 1
    fi
    LFA_DISTCC_CONFIGURED=1
    return 0
}

lfa_distcc_cmd_path() { # command name or path; print executable path
    local _c="${1:-}"
    [ -n "$_c" ] || return 1
    case "$_c" in
        */*) [ -x "$_c" ] && printf '%s\n' "$_c" ;;
        *) command -v "$_c" 2>/dev/null | head -n 1 ;;
    esac
}

lfa_distcc_compiler_basename() {
    printf '%s\n' "${1##*/}"
}

lfa_distcc_masquerade_dir() {
    printf '%s/lib/distcc\n' "$PREFIX"
}

lfa_distcc_masquerade_link() { # compiler
    printf '%s/%s\n' "$(lfa_distcc_masquerade_dir)" "$(lfa_distcc_compiler_basename "$1")"
}

lfa_distcc_ensure_masquerade() { # compiler resolved_path
    local _compiler="$1" _resolved="$2" _name _dir _link
    _name="$(lfa_distcc_compiler_basename "$_compiler")"
    [ -n "$_name" ] || return 1
    _dir="$(lfa_distcc_masquerade_dir)"
    _link="$_dir/$_name"
    if [ -e "$_link" ]; then
        return 0
    fi
    if [ -L "$_link" ]; then
        rm -f "$_link" 2>/dev/null || true
    fi
    mkdir -p "$_dir" 2>/dev/null || {
        lfa_distcc_error "Could not create distccd masquerade directory $_dir."
        return 1
    }
    chmod 755 "$_dir" 2>/dev/null || true
    if ! ln -s "$_resolved" "$_link" 2>/dev/null; then
        lfa_distcc_error "Could not create distccd masquerade symlink $_link -> $_resolved."
        return 1
    fi
    return 0
}

lfa_distcc_first_line() { # command and args; first line of stdout
    local _out=""
    if lfa_distcc_have timeout; then
        _out="$(timeout 5 "$@" 2>/dev/null | head -n 1 || true)"
    else
        _out="$("$@" 2>/dev/null | head -n 1 || true)"
    fi
    printf '%s\n' "$_out"
}

lfa_distcc_instance_exists() {
    local _id="${1:-}" _base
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

lfa_distcc_instance_user() {
    local _inst="$1" _u=""
    if declare -F lfa_slots_instance_user >/dev/null 2>&1; then
        _u="$(lfa_slots_instance_user "$_inst" 2>/dev/null || true)"
    fi
    [ -n "$_u" ] || _u=user
    printf '%s\n' "$_u"
}

lfa_distcc_guest_pd_args() { # instance; prints one proot-distro login flag per line
    local _inst="$1" _line
    if declare -F pd_login_flags >/dev/null 2>&1; then
        while IFS= read -r _line; do
            [ -n "$_line" ] && printf '%s\n' "$_line"
        done < <(pd_login_flags "$_inst" 2>/dev/null || true)
    fi
}

lfa_distcc_guest_probe() { # instance compiler; print marker lines from inside guest
    local _inst="$1" _compiler="$2" _user _remote
    local -a _pd=(login) _fl=()
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        read -r -a _fl <<< "$_line"
        _pd+=("${_fl[@]}")
    done < <(lfa_distcc_guest_pd_args "$_inst")
    _user="$(lfa_distcc_instance_user "$_inst")"
    _pd+=("$_inst" --user "$_user" --shared-tmp --)
    _remote="$(cat <<EOF
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
printf 'LFA_DISTCC_PROBE=1\n'
_dc=\$(command -v distcc 2>/dev/null || true)
_dd=\$(command -v distccd 2>/dev/null || true)
_cc=\$(command -v '$_compiler' 2>/dev/null || true)
printf 'DISTCC=%s\n' "\$_dc"
printf 'DISTCCD=%s\n' "\$_dd"
printf 'COMPILER=%s\n' "\$_cc"
printf 'DISTCC_VERSION=%s\n' "\$("\$_dc" --version 2>/dev/null | head -n 1)"
printf 'DISTCCD_VERSION=%s\n' "\$("\$_dd" --version 2>/dev/null | head -n 1)"
printf 'COMPILER_VERSION=%s\n' "\$("\$_cc" --version 2>/dev/null | head -n 1)"
printf 'COMPILER_TARGET=%s\n' "\$("\$_cc" -dumpmachine 2>/dev/null | head -n 1)"
EOF
)"
    proot-distro "${_pd[@]}" sh -c "$_remote"
}

lfa_distcc_marker_value() { # output key
    printf '%s\n' "${1:-}" | sed -n "s/^${2}=//p" | tail -n 1
}

lfa_distcc_proc_start() { # pid; print /proc start time (or 0)
    local _p="${1:-}" _s=""
    if [ -r "/proc/$_p/stat" ]; then
        _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $20}')"
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_distcc_proc_pgid() { # pid; print process group id (or 0)
    local _p="${1:-}" _g=""
    if [ -r "/proc/$_p/stat" ]; then
        _g="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $3}')"
    fi
    case "$_g" in ''|*[!0-9]*) _g=0 ;; esac
    printf '%s\n' "$_g"
}

lfa_distcc_proc_sid() { # pid; print session id (or 0)
    local _p="${1:-}" _s=""
    if [ -r "/proc/$_p/stat" ]; then
        _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $4}')"
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_distcc_session_live_pids() { # sid; print non-zombie pids in that session
    local _sid="${1:-}"
    [ -n "$_sid" ] && [ "$_sid" != "0" ] || return 0
    awk -v want="$_sid" '{
        line=$0
        sub(/^.*\) /, "", line)
        n=split(line, f, " ")
        if (n >= 4 && f[4] == want && f[1] != "Z" && f[1] != "X") {
            file=FILENAME
            sub(/^\/proc\//, "", file)
            sub(/\/stat$/, "", file)
            print file
        }
    }' /proc/[0-9]*/stat 2>/dev/null
}

lfa_distcc_worker_key() { # instance (empty = termux)
    if [ -n "${1:-}" ]; then
        printf 'guest-%s\n' "$1"
    else
        printf 'termux\n'
    fi
}

lfa_distcc_worker_label() {
    if [ -n "${1:-}" ]; then
        printf 'guest %s\n' "$1"
    else
        printf 'termux\n'
    fi
}

lfa_distcc_worker_pidfile() {
    printf '%s/worker-%s.pid\n' "$LFA_DISTCC_DIR" "$(lfa_distcc_worker_key "${1:-}")"
}

lfa_distcc_worker_logfile() {
    printf '%s/worker-%s.log\n' "$LFA_DISTCC_DIR" "$(lfa_distcc_worker_key "${1:-}")"
}

lfa_distcc_worker_pid_alive() { # instance empty/name; print live PID
    local _inst="${1:-}" _pf _pid="" _start="" _cur="" _cmd="" _state=""
    _pf="$(lfa_distcc_worker_pidfile "$_inst")"
    [ -r "$_pf" ] || return 1
    read -r _pid _start < "$_pf" 2>/dev/null || true
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_pid" 2>/dev/null || return 1
    if [ -r "/proc/$_pid/stat" ]; then
        _state="$(sed 's/.*) //' "/proc/$_pid/stat" 2>/dev/null | awk '{print $1}')"
        case "$_state" in Z|X) return 1 ;; esac
    fi
    if [ -n "$_start" ] && [ "$_start" != "0" ]; then
        _cur="$(lfa_distcc_proc_start "$_pid")"
        if [ "$_cur" != "0" ] && [ "$_cur" != "$_start" ]; then
            return 1
        fi
    fi
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case "$_cmd" in *distccd*) ;; *) return 1 ;; esac
    if [ -n "$_inst" ]; then
        case "$_cmd" in *"$_inst"*) ;; *) return 1 ;; esac
    fi
    printf '%s\n' "$_pid"
}

lfa_distcc_probe_host() { # host port; TCP connect with short timeout
    local _host="$1" _port="$2"
    if lfa_distcc_have nc; then
        if lfa_distcc_have timeout; then
            timeout 2 nc -z -w 1 "$_host" "$_port" >/dev/null 2>&1
        else
            nc -z -w 1 "$_host" "$_port" >/dev/null 2>&1
        fi
    else
        if lfa_distcc_have timeout; then
            timeout 2 bash -c 'exec 3<>/dev/tcp/"$1"/"$2"' _ "$_host" "$_port" >/dev/null 2>&1
        else
            bash -c 'exec 3<>/dev/tcp/"$1"/"$2"' _ "$_host" "$_port" >/dev/null 2>&1
        fi
    fi
}

lfa_distcc_live_targets() { # print "termux" or "guest:NAME" for live workers
    local _f _inst
    if lfa_distcc_worker_pid_alive "" >/dev/null 2>&1; then
        printf 'termux\n'
    fi
    for _f in "$LFA_DISTCC_DIR"/worker-guest-*.pid; do
        [ -e "$_f" ] || continue
        _inst="${_f##*/worker-guest-}"
        _inst="${_inst%.pid}"
        [ -n "$_inst" ] || continue
        if lfa_distcc_worker_pid_alive "$_inst" >/dev/null 2>&1; then
            printf 'guest:%s\n' "$_inst"
        fi
    done
}

lfa_distcc_worker_stop_target() { # instance empty/name
    local _inst="${1:-}" _label _pf _pid="" _i=0 _pgid="" _sid="" _mode=pid
    local -a _pids=()
    _label="$(lfa_distcc_worker_label "$_inst")"
    _pf="$(lfa_distcc_worker_pidfile "$_inst")"
    _pid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
    if [ -z "$_pid" ]; then
        rm -f "$_pf" 2>/dev/null || true
        echo "Distcc worker is not running for $_label."
        return 0
    fi
    _sid="$(lfa_distcc_proc_sid "$_pid")"
    _pgid="$(lfa_distcc_proc_pgid "$_pid")"
    if [ "$_sid" = "$_pid" ]; then
        _mode=session
        mapfile -t _pids < <(lfa_distcc_session_live_pids "$_sid")
        [ "${#_pids[@]}" -gt 0 ] && kill -TERM "${_pids[@]}" 2>/dev/null || true
    elif [ "$_pgid" = "$_pid" ]; then
        _mode=group
        kill -TERM -- "-$_pgid" 2>/dev/null || true
    else
        _mode=pid
        kill "$_pid" 2>/dev/null || true
    fi
    while [ "$_i" -lt 30 ]; do
        case "$_mode" in
            session)
                mapfile -t _pids < <(lfa_distcc_session_live_pids "$_sid")
                [ "${#_pids[@]}" -eq 0 ] && break
                ;;
            group)
                kill -0 -- "-$_pgid" 2>/dev/null || break
                ;;
            *)
                kill -0 "$_pid" 2>/dev/null || break
                ;;
        esac
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    case "$_mode" in
        session)
            mapfile -t _pids < <(lfa_distcc_session_live_pids "$_sid")
            [ "${#_pids[@]}" -gt 0 ] && kill -KILL "${_pids[@]}" 2>/dev/null || true
            ;;
        group)
            if kill -0 -- "-$_pgid" 2>/dev/null; then
                kill -KILL -- "-$_pgid" 2>/dev/null || true
            fi
            ;;
        *)
            if kill -0 "$_pid" 2>/dev/null; then
                kill -9 "$_pid" 2>/dev/null || true
            fi
            ;;
    esac
    rm -f "$_pf" 2>/dev/null || true
    echo "Distcc worker stopped for $_label (pid $_pid)."
    return 0
}

lfa_distcc_worker_start_target() { # instance empty/name
    local _inst="${1:-}" _label _pf _log _pid _start _i=0 _distccd _log_tail _line _probe_out=""
    local -a _worker_args=() _allow_args=() _pd=(login) _fl=() _launch=()
    if lfa_distcc_have setsid; then
        _launch=(setsid)
    fi
    lfa_distcc_config_load
    _label="$(lfa_distcc_worker_label "$_inst")"
    _pf="$(lfa_distcc_worker_pidfile "$_inst")"
    _log="$(lfa_distcc_worker_logfile "$_inst")"
    _pid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        echo "Distcc worker is already running for $_label (pid $_pid)."
        return 0
    fi
    rm -f "$_pf" 2>/dev/null || true
    if [ -n "$_inst" ] && ! lfa_distcc_instance_exists "$_inst"; then
        lfa_distcc_error "No installed instance named '$_inst'."
        return 1
    fi
    mkdir -p "$LFA_DISTCC_DIR" 2>/dev/null || {
        lfa_distcc_error "Could not create distcc runtime directory $LFA_DISTCC_DIR."
        return 1
    }
    chmod 700 "$LFA_DISTCC_DIR" 2>/dev/null || true
    _allow_args=()
    local _a
    for _a in ${LFA_DISTCC_ALLOW[@]+"${LFA_DISTCC_ALLOW[@]}"}; do
        [ -n "$_a" ] || continue
        _allow_args+=(--allow "$_a")
    done
    _worker_args=(--daemon --no-detach --log-stderr --listen "$LFA_DISTCC_LISTEN" --port "$LFA_DISTCC_PORT" \
        --jobs "$LFA_DISTCC_JOBS" "${_allow_args[@]}")
    local _cc_resolved
    _cc_resolved="$(lfa_distcc_cmd_path "$LFA_DISTCC_COMPILER" 2>/dev/null || true)"
    if [ -z "$_cc_resolved" ]; then
        lfa_distcc_error "Compiler '$LFA_DISTCC_COMPILER' is not installed. Pass --compiler CMD or install a compiler."
        return 1
    fi
    lfa_distcc_ensure_masquerade "$LFA_DISTCC_COMPILER" "$_cc_resolved" || return 1
    if [ -z "$_inst" ]; then
        _distccd="$(lfa_distcc_cmd_path distccd 2>/dev/null || true)"
        if [ -z "$_distccd" ]; then
            lfa_distcc_error "distccd is not installed. In Termux run: pkg install distcc"
            return 1
        fi
        : > "$_log" 2>/dev/null || true
        chmod 600 "$_log" 2>/dev/null || true
        if [ "${#_launch[@]}" -gt 0 ]; then
            nohup "${_launch[@]}" "$_distccd" "${_worker_args[@]}" > "$_log" 2>&1 </dev/null &
        else
            nohup "$_distccd" "${_worker_args[@]}" > "$_log" 2>&1 </dev/null &
        fi
        _pid=$!
    else
        if ! lfa_distcc_have proot-distro; then
            lfa_distcc_error "proot-distro is not installed; cannot start a guest distcc worker."
            return 1
        fi
        while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            read -r -a _fl <<< "$_line"
            _pd+=("${_fl[@]}")
        done < <(lfa_distcc_guest_pd_args "$_inst")
        _pd+=("$_inst" --user "$(lfa_distcc_instance_user "$_inst")" --shared-tmp --)
        _probe_out="$(proot-distro "${_pd[@]}" sh -c 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; command -v distccd' 2>/dev/null || true)"
        case "$_probe_out" in
            *distccd*) ;;
            *)
                lfa_distcc_error "distccd is not installed inside guest '$_inst'. Install distcc and a matching compiler inside the guest."
                return 1
                ;;
        esac
        : > "$_log" 2>/dev/null || true
        chmod 600 "$_log" 2>/dev/null || true
        if [ "${#_launch[@]}" -gt 0 ]; then
            nohup "${_launch[@]}" proot-distro "${_pd[@]}" sh -c 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; exec distccd "$@"' sh "${_worker_args[@]}" > "$_log" 2>&1 </dev/null &
        else
            nohup proot-distro "${_pd[@]}" sh -c 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; exec distccd "$@"' sh "${_worker_args[@]}" > "$_log" 2>&1 </dev/null &
        fi
        _pid=$!
    fi
    _i=0
    while [ "$_i" -lt 5 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        kill -0 "$_pid" 2>/dev/null || break
        _i=$((_i + 1))
    done
    if ! kill -0 "$_pid" 2>/dev/null; then
        _log_tail="$(tail -n 20 "$_log" 2>/dev/null || true)"
        lfa_distcc_error "Distcc worker for $_label exited immediately.${_log_tail:+ Log: $_log_tail}"
        echo "     Log file: $_log" >&2
        rm -f "$_pf" 2>/dev/null || true
        return 1
    fi
    _start="$(lfa_distcc_proc_start "$_pid")"
    ( umask 077; printf '%s %s\n' "$_pid" "${_start:-0}" > "$_pf" ) 2>/dev/null || true
    chmod 600 "$_pf" 2>/dev/null || true
    local _allow_csv
    _allow_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_ALLOW[*]}")"
    echo "Distcc worker started for $_label (pid $_pid, bind $LFA_DISTCC_LISTEN:$LFA_DISTCC_PORT, jobs $LFA_DISTCC_JOBS, allow $_allow_csv)."
    echo "     Log: $_log"
    return 0
}

lfa_distcc_worker_json_entry() { # instance empty/name
    local _inst="${1:-}" _label _pid=""
    if [ -n "$_inst" ]; then _label="guest:$_inst"; else _label="termux"; fi
    _pid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        printf '{"target":"%s","running":true,"pid":%s}' "$(lfa_distcc_json_escape "$_label")" "$_pid"
    else
        printf '{"target":"%s","running":false,"pid":0}' "$(lfa_distcc_json_escape "$_label")"
    fi
}

lfa_distcc_peers_json() {
    local _p _out=""
    for _p in ${LFA_DISTCC_PEERS[@]+"${LFA_DISTCC_PEERS[@]}"}; do
        _out+="\"$(lfa_distcc_json_escape "$_p")\","
    done
    _out="${_out%,}"
    printf '[%s]' "$_out"
}

lfa_distcc_allow_json() {
    local _a _out=""
    for _a in ${LFA_DISTCC_ALLOW[@]+"${LFA_DISTCC_ALLOW[@]}"}; do
        _out+="\"$(lfa_distcc_json_escape "$_a")\","
    done
    _out="${_out%,}"
    printf '[%s]' "$_out"
}

lfa_distcc_hosts_string() {
    local _p _hosts="127.0.0.1:$LFA_DISTCC_PORT"
    for _p in ${LFA_DISTCC_PEERS[@]+"${LFA_DISTCC_PEERS[@]}"}; do
        [ -n "$_p" ] || continue
        _hosts+=" $_p"
    done
    printf '%s\n' "$_hosts"
}

lfa_distcc_status() {
    local _json=0 _cfg _dc_path _dd_path _cc_path _dc_v="" _dd_v="" _cc_v="" _cc_t=""
    local _allow_csv _peers_line _bind_line _fallback_text _targets_json="" _targets_text=""
    local _t _inst _wpid _key _f
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown status option: $1"; return 2 ;;
        esac
    done
    lfa_distcc_config_load
    _cfg="$(lfa_distcc_config_file)"
    _dc_path="$(lfa_distcc_cmd_path distcc 2>/dev/null || true)"
    _dd_path="$(lfa_distcc_cmd_path distccd 2>/dev/null || true)"
    _cc_path="$(lfa_distcc_cmd_path "$LFA_DISTCC_COMPILER" 2>/dev/null || true)"
    [ -n "$_dc_path" ] && _dc_v="$(lfa_distcc_first_line "$_dc_path" --version)"
    [ -n "$_dd_path" ] && _dd_v="$(lfa_distcc_first_line "$_dd_path" --version)"
    if [ -n "$_cc_path" ]; then
        _cc_v="$(lfa_distcc_first_line "$_cc_path" --version)"
        _cc_t="$(lfa_distcc_first_line "$_cc_path" -dumpmachine)"
    fi
    _allow_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_ALLOW[*]}")"
    _peers_line="$(IFS=,; printf '%s' "${LFA_DISTCC_PEERS[*]}")"
    [ -n "$_peers_line" ] || _peers_line="none"
    if [ "$LFA_DISTCC_LAN" = "1" ]; then
        _bind_line="$LFA_DISTCC_LISTEN (LAN opt-in; allow $_allow_csv)"
    else
        _bind_line="$LFA_DISTCC_LISTEN (loopback only)"
    fi
    if [ "$LFA_DISTCC_FALLBACK_LOCAL" = "1" ]; then
        _fallback_text="on (DISTCC_FALLBACK=1)"
    else
        _fallback_text="off (DISTCC_FALLBACK=0)"
    fi
    if [ "$_json" = "1" ]; then
        _targets_json="$(lfa_distcc_worker_json_entry "")"
        for _f in "$LFA_DISTCC_DIR"/worker-guest-*.pid; do
            [ -e "$_f" ] || continue
            _inst="${_f##*/worker-guest-}"
            _inst="${_inst%.pid}"
            [ -n "$_inst" ] || continue
            _targets_json+=",$(lfa_distcc_worker_json_entry "$_inst")"
        done
        printf '{"configured":%s,"port":%s,"jobs":%s,"compiler":"%s","fallback_local":%s,"lan":%s,"listen":"%s","allow":%s,"peers":%s,"distcc_hosts":"%s","workers":[%s],"tools":{"distcc":%s,"distccd":%s,"compiler":%s,"distcc_version":"%s","distccd_version":"%s","compiler_version":"%s","compiler_target":"%s"},"config_file":"%s","dir":"%s","honest_limit":"%s"}\n' \
            "$([ "$LFA_DISTCC_CONFIGURED" = "1" ] && echo true || echo false)" \
            "$LFA_DISTCC_PORT" "$LFA_DISTCC_JOBS" "$(lfa_distcc_json_escape "$LFA_DISTCC_COMPILER")" \
            "$([ "$LFA_DISTCC_FALLBACK_LOCAL" = "1" ] && echo true || echo false)" \
            "$([ "$LFA_DISTCC_LAN" = "1" ] && echo true || echo false)" \
            "$(lfa_distcc_json_escape "$LFA_DISTCC_LISTEN")" \
            "$(lfa_distcc_allow_json)" \
            "$(lfa_distcc_peers_json)" \
            "$(lfa_distcc_json_escape "$(lfa_distcc_hosts_string)")" \
            "$_targets_json" \
            "$([ -n "$_dc_path" ] && echo true || echo false)" \
            "$([ -n "$_dd_path" ] && echo true || echo false)" \
            "$([ -n "$_cc_path" ] && echo true || echo false)" \
            "$(lfa_distcc_json_escape "$_dc_v")" \
            "$(lfa_distcc_json_escape "$_dd_v")" \
            "$(lfa_distcc_json_escape "$_cc_v")" \
            "$(lfa_distcc_json_escape "$_cc_t")" \
            "$(lfa_distcc_json_escape "$_cfg")" \
            "$(lfa_distcc_json_escape "$LFA_DISTCC_DIR")" \
            'LAN binding is opt-in and discovery scans private IPv4 only; client and worker compilers must match; no package is installed automatically'
        return 0
    fi
    echo "Distcc cluster"
    if [ "$LFA_DISTCC_CONFIGURED" = "1" ]; then
        echo "  config:           configured ($_cfg)"
    else
        echo "  config:           not configured (defaults; run lfa distcc enable)"
    fi
    echo "  port:             $LFA_DISTCC_PORT"
    echo "  jobs:             $LFA_DISTCC_JOBS"
    if [ -n "$_cc_path" ]; then
        echo "  compiler:         $LFA_DISTCC_COMPILER (available: $_cc_v${_cc_t:+; target $_cc_t})"
    else
        echo "  compiler:         $LFA_DISTCC_COMPILER (missing)"
    fi
    echo "  local fallback:   $_fallback_text"
    echo "  bind:             $_bind_line"
    echo "  peers:            $_peers_line"
    if [ -n "$_dc_path" ]; then
        echo "  distcc:           available ($_dc_path${_dc_v:+; $_dc_v})"
    else
        echo "  distcc:           missing (in Termux run: pkg install distcc)"
    fi
    if [ -n "$_dd_path" ]; then
        echo "  distccd:          available ($_dd_path${_dd_v:+; $_dd_v})"
    else
        echo "  distccd:          missing (in Termux run: pkg install distcc)"
    fi
    _t="termux"
    _wpid="$(lfa_distcc_worker_pid_alive "" 2>/dev/null || true)"
    if [ -n "$_wpid" ]; then
        echo "  worker $_t:    running (pid $_wpid)"
    else
        echo "  worker $_t:    stopped"
    fi
    for _f in "$LFA_DISTCC_DIR"/worker-guest-*.pid; do
        [ -e "$_f" ] || continue
        _inst="${_f##*/worker-guest-}"
        _inst="${_inst%.pid}"
        [ -n "$_inst" ] || continue
        _key="guest $_inst"
        _wpid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
        if [ -n "$_wpid" ]; then
            echo "  worker $_key: running (pid $_wpid)"
        else
            echo "  worker $_key: stopped (stale state)"
        fi
    done
    echo "  env:              eval \"\$(lfa distcc env)\""
    echo "  config file:      $_cfg"
    echo "  runtime dir:      $LFA_DISTCC_DIR"
    echo "  honest limit:     LAN binding is opt-in and discovery scans private IPv4 only; client and worker compilers must match; no package is installed automatically"
    return 0
}

lfa_distcc_doctor() {
    local _inst="" _dc_path _dd_path _cc_path _dc_v="" _dd_v="" _cc_v="" _cc_t=""
    local _rc=0 _cfg _allow_csv _bind_line _wpid
    local _g_out="" _g_dc="" _g_dd="" _g_cc="" _g_dcv="" _g_ddv="" _g_ccv="" _g_cct=""
    local _p _p_host _p_port _probe
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown doctor option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_inst" ] && ! lfa_distcc_instance_exists "$_inst"; then
        lfa_distcc_error "No installed instance named '$_inst'."
        return 1
    fi
    lfa_distcc_config_load
    _cfg="$(lfa_distcc_config_file)"
    _allow_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_ALLOW[*]}")"
    echo "Distcc doctor"
    _dc_path="$(lfa_distcc_cmd_path distcc 2>/dev/null || true)"
    _dd_path="$(lfa_distcc_cmd_path distccd 2>/dev/null || true)"
    _cc_path="$(lfa_distcc_cmd_path "$LFA_DISTCC_COMPILER" 2>/dev/null || true)"
    if [ -n "$_dc_path" ]; then
        _dc_v="$(lfa_distcc_first_line "$_dc_path" --version)"
        echo "  [ok] distcc: $_dc_path (${_dc_v:-no version output})"
    else
        echo "  [!]  distcc missing (in Termux run: pkg install distcc)"
        _rc=1
    fi
    if [ -n "$_dd_path" ]; then
        _dd_v="$(lfa_distcc_first_line "$_dd_path" --version)"
        echo "  [ok] distccd: $_dd_path (${_dd_v:-no version output})"
    else
        echo "  [!]  distccd missing (in Termux run: pkg install distcc)"
        _rc=1
    fi
    if [ -n "$_cc_path" ]; then
        _cc_v="$(lfa_distcc_first_line "$_cc_path" --version)"
        _cc_t="$(lfa_distcc_first_line "$_cc_path" -dumpmachine)"
        echo "  [ok] compiler $LFA_DISTCC_COMPILER: $_cc_path (${_cc_v:-no version output}${_cc_t:+; target $_cc_t})"
        local _mask_link
        _mask_link="$(lfa_distcc_masquerade_link "$LFA_DISTCC_COMPILER")"
        if [ -e "$_mask_link" ] || [ -L "$_mask_link" ]; then
            echo "  [ok] distccd masquerade: $_mask_link"
        else
            echo "  [i]  distccd masquerade: $_mask_link missing (worker start creates it; or run distcc's update-distcc-symlinks)"
        fi
    else
        echo "  [!]  compiler $LFA_DISTCC_COMPILER missing (pass --compiler CMD to lfa distcc enable or install a compiler)"
        _rc=1
    fi
    if [ "$LFA_DISTCC_CONFIGURED" = "1" ]; then
        echo "  [ok] configuration: $_cfg"
    else
        echo "  [i]  configuration: not configured (defaults; run lfa distcc enable)"
    fi
    if [ "$LFA_DISTCC_LAN" = "1" ] && [ -n "$LFA_DISTCC_LISTEN" ]; then
        if lfa_distcc_loopback_ipv4 "$LFA_DISTCC_LISTEN"; then
            echo "  [!]  unsafe configuration: LAN=1 but listen $LFA_DISTCC_LISTEN is loopback"
            _rc=1
        elif [ -z "$_allow_csv" ]; then
            echo "  [!]  unsafe configuration: LAN binding with an empty allowlist"
            _rc=1
        else
            echo "  [ok] bind: $LFA_DISTCC_LISTEN (LAN opt-in; allow $_allow_csv)"
        fi
    else
        if lfa_distcc_loopback_ipv4 "$LFA_DISTCC_LISTEN"; then
            echo "  [ok] bind: $LFA_DISTCC_LISTEN (loopback only; LAN requires --lan)"
        else
            echo "  [!]  unsafe configuration: non-loopback listen $LFA_DISTCC_LISTEN without --lan opt-in"
            _rc=1
        fi
    fi
    if [ -n "$_inst" ]; then
        _wpid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
        if [ -n "$_wpid" ]; then
            echo "  [i]  worker guest $_inst: running (pid $_wpid)"
        else
            echo "  [i]  worker guest $_inst: stopped"
        fi
        if ! lfa_distcc_have proot-distro; then
            echo "  [!]  proot-distro missing; cannot check guest $_inst"
            _rc=1
        else
            if _g_out="$(lfa_distcc_guest_probe "$_inst" "$LFA_DISTCC_COMPILER" 2>/dev/null)"; then
                :
            else
                _g_out=""
            fi
            _g_dc="$(lfa_distcc_marker_value "$_g_out" DISTCC)"
            _g_dd="$(lfa_distcc_marker_value "$_g_out" DISTCCD)"
            _g_cc="$(lfa_distcc_marker_value "$_g_out" COMPILER)"
            _g_dcv="$(lfa_distcc_marker_value "$_g_out" DISTCC_VERSION)"
            _g_ddv="$(lfa_distcc_marker_value "$_g_out" DISTCCD_VERSION)"
            _g_ccv="$(lfa_distcc_marker_value "$_g_out" COMPILER_VERSION)"
            _g_cct="$(lfa_distcc_marker_value "$_g_out" COMPILER_TARGET)"
            if [ -n "$_g_dc" ]; then
                echo "  [ok] guest $_inst distcc: $_g_dc (${_g_dcv:-no version output})"
            else
                echo "  [!]  guest $_inst distcc missing (install distcc inside the guest)"
                _rc=1
            fi
            if [ -n "$_g_dd" ]; then
                echo "  [ok] guest $_inst distccd: $_g_dd (${_g_ddv:-no version output})"
            else
                echo "  [!]  guest $_inst distccd missing (install distcc inside the guest)"
                _rc=1
            fi
            if [ -n "$_g_cc" ]; then
                echo "  [ok] guest $_inst compiler $LFA_DISTCC_COMPILER: $_g_cc (${_g_ccv:-no version output}${_g_cct:+; target $_g_cct})"
            else
                echo "  [!]  guest $_inst compiler $LFA_DISTCC_COMPILER missing (install a matching compiler inside the guest)"
                _rc=1
            fi
            if [ -n "$_cc_v" ] && [ -n "$_g_ccv" ] && [ "$_cc_v" != "$_g_ccv" ]; then
                echo "  [!]  compiler version mismatch: Termux '$_cc_v' vs guest $_inst '$_g_ccv' (distcc requires matching compilers)"
                _rc=1
            fi
            if [ -n "$_cc_t" ] && [ -n "$_g_cct" ] && [ "$_cc_t" != "$_g_cct" ]; then
                echo "  [!]  compiler target mismatch: Termux '$_cc_t' vs guest $_inst '$_g_cct' (distcc requires matching targets)"
                _rc=1
            fi
        fi
    else
        _wpid="$(lfa_distcc_worker_pid_alive "" 2>/dev/null || true)"
        if [ -n "$_wpid" ]; then
            echo "  [i]  worker termux: running (pid $_wpid)"
        else
            echo "  [i]  worker termux: stopped"
        fi
    fi
    if [ "${#LFA_DISTCC_PEERS[@]}" -eq 0 ]; then
        echo "  [i]  peers: none configured (local worker and fallback only)"
    else
        for _p in "${LFA_DISTCC_PEERS[@]}"; do
            _p_host="${_p%%:*}"
            _p_port="${_p##*:}"
            if lfa_distcc_probe_host "$_p_host" "$_p_port"; then
                echo "  [ok] peer $_p reachable"
            else
                echo "  [!]  peer $_p unreachable (check distccd --lan/--allow or the peer address)"
                _rc=1
            fi
        done
    fi
    return "$_rc"
}

lfa_distcc_enable() {
    local _port="$LFA_DISTCC_DEFAULT_PORT" _jobs="$LFA_DISTCC_DEFAULT_JOBS"
    local _compiler="$LFA_DISTCC_DEFAULT_COMPILER" _fallback=1 _lan=0
    local _listen="" _listen_set=0 _raw _peer _allow _norm _seen _found _item
    local _allow_csv _peers_line _lan_eff _cfg _backup _had_cfg=0
    local -a _raw_peers=() _raw_allows=() _peers=() _allows=() _targets=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --port)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _port="$2"; shift 2 ;;
            --jobs)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _jobs="$2"; shift 2 ;;
            --compiler)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _compiler="$2"; shift 2 ;;
            --peer)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _raw_peers+=("$2"); shift 2 ;;
            --fallback-local)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _fallback="$2"; shift 2 ;;
            --lan) _lan=1; shift ;;
            --listen)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _listen="$2"; _listen_set=1; shift 2 ;;
            --allow)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _raw_allows+=("$2"); shift 2 ;;
            --fallback-local=*) _fallback="${1#*=}"; shift ;;
            --lan=*) case "${1#*=}" in 1|yes|on) _lan=1 ;; 0|no|off) _lan=0 ;; *) lfa_distcc_error "--lan takes no value or 0/1."; return 2 ;; esac; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown enable option: $1"; return 2 ;;
        esac
    done
    if ! lfa_distcc_valid_port "$_port"; then
        lfa_distcc_error "Port must be a number between 1 and 65535."
        return 2
    fi
    if ! lfa_distcc_valid_jobs "$_jobs"; then
        lfa_distcc_error "Jobs must be a number between 1 and 256."
        return 2
    fi
    if ! lfa_distcc_valid_compiler "$_compiler"; then
        lfa_distcc_error "Compiler must be a name or path without spaces or shell metacharacters."
        return 2
    fi
    case "$_fallback" in
        0|1|yes|no|on|off) ;;
        *) lfa_distcc_error "--fallback-local must be 0 or 1."; return 2 ;;
    esac
    case "$_fallback" in
        0|no|off) _fallback=0 ;;
        *) _fallback=1 ;;
    esac
    if [ "$_listen_set" = "1" ]; then
        if ! lfa_distcc_valid_ipv4 "$_listen"; then
            lfa_distcc_error "Listen address must be a valid IPv4 address."
            return 2
        fi
        if ! lfa_distcc_loopback_ipv4 "$_listen" && [ "$_lan" != "1" ]; then
            lfa_distcc_error "Binding $_listen exposes distccd on the LAN; pass --lan explicitly to opt in."
            return 2
        fi
    else
        if [ "$_lan" = "1" ]; then _listen="0.0.0.0"; else _listen="127.0.0.1"; fi
    fi
    _lan_eff=0
    if ! lfa_distcc_loopback_ipv4 "$_listen"; then _lan_eff=1; fi
    if [ "${#_raw_allows[@]}" -gt 0 ] && [ "$_lan_eff" != "1" ]; then
        lfa_distcc_error "--allow is only valid with --lan or a non-loopback --listen address."
        return 2
    fi
    _allows=()
    for _allow in ${_raw_allows[@]+"${_raw_allows[@]}"}; do
        if ! lfa_distcc_valid_cidr "$_allow"; then
            lfa_distcc_error "Invalid allow entry '$_allow'; use an IPv4 address or CIDR (for example 192.168.1.0/24)."
            return 2
        fi
        _seen=0
        for _item in ${_allows[@]+"${_allows[@]}"}; do
            [ "$_item" = "$_allow" ] && _seen=1 && break
        done
        [ "$_seen" = "1" ] || _allows+=("$_allow")
    done
    if [ "$_lan_eff" = "1" ]; then
        if [ "${#_allows[@]}" -eq 0 ]; then
            _allows=(127.0.0.1 192.168.0.0/16 10.0.0.0/8 172.16.0.0/12)
        else
            _found=0
            for _item in "${_allows[@]}"; do [ "$_item" = "127.0.0.1" ] && _found=1; done
            [ "$_found" = "1" ] || _allows=(127.0.0.1 "${_allows[@]}")
        fi
    else
        _allows=(127.0.0.1)
    fi
    _peers=()
    for _raw in ${_raw_peers[@]+"${_raw_peers[@]}"}; do
        if ! _norm="$(lfa_distcc_normalize_peer "$_raw" "$_port")"; then
            lfa_distcc_error "Invalid peer '$_raw'; use HOST or HOST:PORT with an optional port 1-65535."
            return 2
        fi
        _seen=0
        for _item in ${_peers[@]+"${_peers[@]}"}; do
            [ "$_item" = "$_norm" ] && _seen=1 && break
        done
        [ "$_seen" = "1" ] || _peers+=("$_norm")
    done
    LFA_DISTCC_PORT="$_port"
    LFA_DISTCC_JOBS="$_jobs"
    LFA_DISTCC_COMPILER="$_compiler"
    LFA_DISTCC_FALLBACK_LOCAL="$_fallback"
    LFA_DISTCC_LAN="$_lan_eff"
    LFA_DISTCC_LISTEN="$_listen"
    LFA_DISTCC_ALLOW=("${_allows[@]}")
    LFA_DISTCC_PEERS=("${_peers[@]}")
    while IFS= read -r _item; do
        [ -n "$_item" ] && _targets+=("$_item")
    done < <(lfa_distcc_live_targets)
    _cfg="$(lfa_distcc_config_file)"
    _backup="$LFA_DISTCC_CONFIG_DIR/.prev.$$"
    if [ "${#_targets[@]}" -gt 0 ] && [ -r "$_cfg" ]; then
        mkdir -p "$LFA_DISTCC_CONFIG_DIR" 2>/dev/null || true
        if cp -f "$_cfg" "$_backup" 2>/dev/null; then _had_cfg=1; fi
    fi
    if ! lfa_distcc_config_save; then
        rm -f "$_backup" 2>/dev/null || true
        return 1
    fi
    if [ "${#_targets[@]}" -gt 0 ]; then
        local _t _tinst _failed=0
        for _t in "${_targets[@]}"; do
            if [ "$_t" = "termux" ]; then
                lfa_distcc_worker_stop_target "" >/dev/null 2>&1 || true
            else
                _tinst="${_t#guest:}"
                lfa_distcc_worker_stop_target "$_tinst" >/dev/null 2>&1 || true
            fi
        done
        for _t in "${_targets[@]}"; do
            if [ "$_t" = "termux" ]; then
                if ! lfa_distcc_worker_start_target ""; then _failed=1; break; fi
            else
                _tinst="${_t#guest:}"
                if ! lfa_distcc_worker_start_target "$_tinst"; then _failed=1; break; fi
            fi
        done
        if [ "$_failed" = "1" ]; then
            for _t in "${_targets[@]}"; do
                if [ "$_t" = "termux" ]; then
                    lfa_distcc_worker_stop_target "" >/dev/null 2>&1 || true
                else
                    _tinst="${_t#guest:}"
                    lfa_distcc_worker_stop_target "$_tinst" >/dev/null 2>&1 || true
                fi
            done
            if [ "$_had_cfg" = "1" ]; then
                mv -f "$_backup" "$_cfg" 2>/dev/null || true
            else
                rm -f "$_cfg" "$_backup" 2>/dev/null || true
            fi
            lfa_distcc_config_load
            for _t in "${_targets[@]}"; do
                if [ "$_t" = "termux" ]; then
                    lfa_distcc_worker_start_target "" >/dev/null 2>&1 || true
                else
                    _tinst="${_t#guest:}"
                    lfa_distcc_worker_start_target "$_tinst" >/dev/null 2>&1 || true
                fi
            done
            lfa_distcc_error "Could not restart the running distcc worker with the new configuration; previous configuration restored."
            return 1
        fi
        rm -f "$_backup" 2>/dev/null || true
    fi
    _allow_csv="$(IFS=,; printf '%s' "${LFA_DISTCC_ALLOW[*]}")"
    _peers_line="$(IFS=,; printf '%s' "${LFA_DISTCC_PEERS[*]}")"
    [ -n "$_peers_line" ] || _peers_line="none"
    echo "Distcc cluster enabled: port $LFA_DISTCC_PORT, jobs $LFA_DISTCC_JOBS, compiler $LFA_DISTCC_COMPILER, local fallback $([ "$LFA_DISTCC_FALLBACK_LOCAL" = "1" ] && echo on || echo off)."
    if [ "$LFA_DISTCC_LAN" = "1" ]; then
        echo "  bind: $LFA_DISTCC_LISTEN (LAN opt-in; allow $_allow_csv)"
    else
        echo "  bind: $LFA_DISTCC_LISTEN (loopback only)"
    fi
    echo "  peers: $_peers_line"
    echo "  Use: eval \"\$(lfa distcc env)\""
    return 0
}

lfa_distcc_disable() {
    local _t _tinst
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown disable option: $1"; return 2 ;;
        esac
    done
    while IFS= read -r _t; do
        [ -n "$_t" ] || continue
        if [ "$_t" = "termux" ]; then
            lfa_distcc_worker_stop_target "" || true
        else
            _tinst="${_t#guest:}"
            lfa_distcc_worker_stop_target "$_tinst" || true
        fi
    done < <(lfa_distcc_live_targets)
    rm -f "$(lfa_distcc_config_file)" 2>/dev/null || true
    echo "Distcc cluster disabled (saved configuration removed; runtime logs kept under $LFA_DISTCC_DIR)."
    return 0
}

lfa_distcc_clean() {
    local _t _tinst
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown clean option: $1"; return 2 ;;
        esac
    done
    case "$LFA_DISTCC_DIR" in
        ""|"/"|"$PREFIX"|"$HOME")
            lfa_distcc_error "Refusing to remove unsafe distcc runtime path '$LFA_DISTCC_DIR'."
            return 1
            ;;
    esac
    while IFS= read -r _t; do
        [ -n "$_t" ] || continue
        if [ "$_t" = "termux" ]; then
            lfa_distcc_worker_stop_target "" || true
        else
            _tinst="${_t#guest:}"
            lfa_distcc_worker_stop_target "$_tinst" || true
        fi
    done < <(lfa_distcc_live_targets)
    if [ -d "$LFA_DISTCC_DIR" ]; then
        rm -rf -- "$LFA_DISTCC_DIR" 2>/dev/null || {
            lfa_distcc_error "Could not remove distcc runtime directory $LFA_DISTCC_DIR."
            return 1
        }
    fi
    echo "Distcc runtime removed: $LFA_DISTCC_DIR"
    return 0
}

lfa_distcc_worker() {
    local _inst="" _action="status" _json=0 _t _tinst _pid _entry _out="" _key
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            start|stop|restart|status) _action="$1"; shift ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown worker option: $1"; return 2 ;;
        esac
    done
    if [ -n "$_inst" ] && ! lfa_distcc_instance_exists "$_inst"; then
        lfa_distcc_error "No installed instance named '$_inst'."
        return 1
    fi
    case "$_action" in
        start)
            if [ "$_json" = "1" ]; then
                lfa_distcc_worker_start_target "$_inst" >/dev/null || return 1
                lfa_distcc_worker_json_entry "$_inst"; printf '\n'
            else
                lfa_distcc_worker_start_target "$_inst"
            fi
            ;;
        stop)
            if [ "$_json" = "1" ]; then
                lfa_distcc_worker_stop_target "$_inst" >/dev/null || return 1
                lfa_distcc_worker_json_entry "$_inst"; printf '\n'
            else
                lfa_distcc_worker_stop_target "$_inst"
            fi
            ;;
        restart)
            lfa_distcc_worker_stop_target "$_inst" >/dev/null 2>&1 || true
            if [ "$_json" = "1" ]; then
                lfa_distcc_worker_start_target "$_inst" >/dev/null || return 1
                lfa_distcc_worker_json_entry "$_inst"; printf '\n'
            else
                lfa_distcc_worker_start_target "$_inst"
            fi
            ;;
        status)
            if [ "$_json" = "1" ]; then
                if [ -n "$_inst" ]; then
                    printf '[%s]\n' "$(lfa_distcc_worker_json_entry "$_inst")"
                else
                    _out="$(lfa_distcc_worker_json_entry "")"
                    local _f
                    for _f in "$LFA_DISTCC_DIR"/worker-guest-*.pid; do
                        [ -e "$_f" ] || continue
                        _key="${_f##*/worker-guest-}"
                        _key="${_key%.pid}"
                        [ -n "$_key" ] || continue
                        _out+=",$(lfa_distcc_worker_json_entry "$_key")"
                    done
                    printf '[%s]\n' "$_out"
                fi
            else
                if [ -n "$_inst" ]; then
                    _pid="$(lfa_distcc_worker_pid_alive "$_inst" 2>/dev/null || true)"
                    if [ -n "$_pid" ]; then
                        echo "Distcc worker running for guest $_inst (pid $_pid)."
                    else
                        echo "Distcc worker stopped for guest $_inst."
                    fi
                else
                    _pid="$(lfa_distcc_worker_pid_alive "" 2>/dev/null || true)"
                    if [ -n "$_pid" ]; then
                        echo "Distcc worker running for termux (pid $_pid)."
                    else
                        echo "Distcc worker stopped for termux."
                    fi
                    local _f
                    for _f in "$LFA_DISTCC_DIR"/worker-guest-*.pid; do
                        [ -e "$_f" ] || continue
                        _key="${_f##*/worker-guest-}"
                        _key="${_key%.pid}"
                        [ -n "$_key" ] || continue
                        _pid="$(lfa_distcc_worker_pid_alive "$_key" 2>/dev/null || true)"
                        if [ -n "$_pid" ]; then
                            echo "Distcc worker running for guest $_key (pid $_pid)."
                        else
                            echo "Distcc worker stopped for guest $_key (stale state)."
                        fi
                    done
                fi
            fi
            ;;
    esac
    return 0
}

lfa_distcc_peers() {
    local _action="list" _raw="" _json=0 _peer _item _found _p _new
    local -a _next=()
    while [ $# -gt 0 ]; do
        case "$1" in
            list) _action=list; shift ;;
            add|remove)
                _action="$1"; shift
                if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
                    _raw="$1"; shift
                fi
                ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown peers option: $1"; return 2 ;;
        esac
    done
    lfa_distcc_config_load
    if [ "$_action" = "list" ]; then
        if [ "$_json" = "1" ]; then
            lfa_distcc_peers_json; printf '\n'
        elif [ "${#LFA_DISTCC_PEERS[@]}" -eq 0 ]; then
            echo "No distcc peers configured."
        else
            for _p in "${LFA_DISTCC_PEERS[@]}"; do echo "$_p"; done
        fi
        return 0
    fi
    if [ -z "$_raw" ]; then
        lfa_distcc_error "Usage: lfa distcc peers $([ "$_action" = "add" ] && echo add || echo remove) HOST[:PORT]"
        return 2
    fi
    if ! _peer="$(lfa_distcc_normalize_peer "$_raw" "$LFA_DISTCC_PORT")"; then
        lfa_distcc_error "Invalid peer '$_raw'; use HOST or HOST:PORT with an optional port 1-65535."
        return 2
    fi
    if [ "$_action" = "add" ]; then
        for _item in ${LFA_DISTCC_PEERS[@]+"${LFA_DISTCC_PEERS[@]}"}; do
            if [ "$_item" = "$_peer" ]; then
                echo "Peer $_peer is already configured."
                return 0
            fi
        done
        LFA_DISTCC_PEERS+=("$_peer")
        lfa_distcc_config_save || return 1
        echo "Added distcc peer $_peer."
        return 0
    fi
    _found=0
    for _item in ${LFA_DISTCC_PEERS[@]+"${LFA_DISTCC_PEERS[@]}"}; do
        if [ "$_item" = "$_peer" ]; then
            _found=1
        else
            _next+=("$_item")
        fi
    done
    if [ "$_found" = "0" ]; then
        echo "Peer $_peer was not configured."
        return 0
    fi
    LFA_DISTCC_PEERS=("${_next[@]}")
    lfa_distcc_config_save || return 1
    echo "Removed distcc peer $_peer."
    return 0
}

lfa_distcc_ip_to_int() {
    local _ip="$1" _a _b _c _d
    IFS=. read -r _a _b _c _d <<< "$_ip"
    printf '%d\n' "$(( (10#$_a << 24) + (10#$_b << 16) + (10#$_c << 8) + 10#$_d ))"
}

lfa_distcc_cidr_hosts() { # private IPv4/prefix 24..30; print usable host addresses
    local _cidr="$1" _ip="${1%%/*}" _prefix="${1#*/}" _ipint _mask _net _bcast _i
    _ipint="$(lfa_distcc_ip_to_int "$_ip")"
    _mask=$(( (0xFFFFFFFF << (32 - _prefix)) & 0xFFFFFFFF ))
    _net=$(( _ipint & _mask ))
    _bcast=$(( _net | (0xFFFFFFFF ^ _mask) ))
    _i=$((_net + 1))
    while [ "$_i" -lt "$_bcast" ]; do
        printf '%d.%d.%d.%d\n' \
            "$(( (_i >> 24) & 255 ))" "$(( (_i >> 16) & 255 ))" \
            "$(( (_i >> 8) & 255 ))" "$(( _i & 255 ))"
        _i=$((_i + 1))
    done
}

lfa_distcc_detect_subnets() {
    local _line _addr _ip _a _b _c _wd
    if lfa_distcc_have ip; then
        while IFS= read -r _line; do
            _addr=""
            for _wd in $_line; do
                if [ "$_wd" = "inet" ]; then
                    _addr="${_line#*" inet "}"
                    _addr="${_addr%% *}"
                    break
                fi
            done
            _ip="${_addr%%/*}"
            case "$_ip" in ''|127.*) continue ;; esac
            lfa_distcc_private_ipv4 "$_ip" || continue
            IFS=. read -r _a _b _c _ <<< "$_ip"
            printf '%s.%s.%s.0/24\n' "$_a" "$_b" "$_c"
        done < <(ip -4 -o addr show 2>/dev/null || true)
    elif lfa_distcc_have ifconfig; then
        while IFS= read -r _ip; do
            case "$_ip" in ''|127.*) continue ;; esac
            lfa_distcc_private_ipv4 "$_ip" || continue
            IFS=. read -r _a _b _c _ <<< "$_ip"
            printf '%s.%s.%s.0/24\n' "$_a" "$_b" "$_c"
        done < <(ifconfig 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p; s/.*inet \([0-9.]*\).*/\1/p' || true)
    fi
}

lfa_distcc_discover() {
    local _subnet="" _port="" _add=0 _json=0 _json_out="" _hits _sub _ip _n _found_count=0
    local _line _peer _item _changed=0 _added_count=0 _bp
    local -a _subnets=() _found=() _pids=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --subnet)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _subnet="$2"; shift 2 ;;
            --port)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _port="$2"; shift 2 ;;
            --add) _add=1; shift ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown discover option: $1"; return 2 ;;
        esac
    done
    lfa_distcc_config_load
    [ -n "$_port" ] || _port="$LFA_DISTCC_PORT"
    if ! lfa_distcc_valid_port "$_port"; then
        lfa_distcc_error "Port must be a number between 1 and 65535."
        return 2
    fi
    if [ -n "$_subnet" ]; then
        case "$_subnet" in
            */*) ;;
            *) lfa_distcc_error "Subnet must be a private IPv4 CIDR such as 192.168.1.0/24."; return 2 ;;
        esac
        local _sip="${_subnet%%/*}" _sprefix="${_subnet#*/}"
        if ! lfa_distcc_valid_ipv4 "$_sip"; then
            lfa_distcc_error "Invalid subnet address '$_subnet'."
            return 2
        fi
        case "$_sprefix" in ''|*[!0-9]*) lfa_distcc_error "Subnet prefix must be between 24 and 30."; return 2 ;; esac
        if [ "$_sprefix" -lt 24 ] || [ "$_sprefix" -gt 30 ]; then
            lfa_distcc_error "Subnet prefix must be between 24 and 30 (a /24 or narrower scan)."
            return 2
        fi
        if ! lfa_distcc_private_ipv4 "$_sip"; then
            lfa_distcc_error "Subnet must be a private IPv4 range (10/8, 172.16/12 or 192.168/16)."
            return 2
        fi
        _subnets=("$_subnet")
    else
        while IFS= read -r _sub; do
            [ -n "$_sub" ] && _subnets+=("$_sub")
        done < <(lfa_distcc_detect_subnets | sort -u)
        if [ "${#_subnets[@]}" -eq 0 ]; then
            lfa_distcc_error "Could not detect a private IPv4 LAN; pass --subnet A.B.C.0/24."
            return 1
        fi
    fi
    _hits="$(mktemp "${TMPDIR:-/tmp}/lfa-distcc-discover.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_hits" ]; then
        lfa_distcc_error "Could not create a temporary discovery file."
        return 1
    fi
    _n=0
    for _sub in "${_subnets[@]}"; do
        while IFS= read -r _ip; do
            ( lfa_distcc_probe_host "$_ip" "$_port" && printf '%s:%s\n' "$_ip" "$_port" >> "$_hits" ) &
            _pids+=("$!")
            _n=$((_n + 1))
            if [ "$_n" -ge 16 ]; then
                for _bp in "${_pids[@]}"; do wait "$_bp" 2>/dev/null || true; done
                _pids=()
                _n=0
            fi
        done < <(lfa_distcc_cidr_hosts "$_sub")
    done
    for _bp in ${_pids[@]+"${_pids[@]}"}; do wait "$_bp" 2>/dev/null || true; done
    while IFS= read -r _line; do
        [ -n "$_line" ] && _found+=("$_line")
    done < <(sort -u "$_hits" 2>/dev/null || true)
    rm -f "$_hits" 2>/dev/null || true
    if [ "$_add" = "1" ] && [ "${#_found[@]}" -gt 0 ]; then
        for _peer in "${_found[@]}"; do
            local _exists=0
            for _item in ${LFA_DISTCC_PEERS[@]+"${LFA_DISTCC_PEERS[@]}"}; do
                [ "$_item" = "$_peer" ] && _exists=1 && break
            done
            if [ "$_exists" = "0" ]; then
                LFA_DISTCC_PEERS+=("$_peer")
                _changed=1
                _added_count=$((_added_count + 1))
            fi
        done
        if [ "$_changed" = "1" ]; then
            lfa_distcc_config_save || return 1
        fi
    fi
    if [ "$_json" = "1" ]; then
        for _peer in ${_found[@]+"${_found[@]}"}; do
            _json_out+="\"$(lfa_distcc_json_escape "$_peer")\","
        done
        _json_out="${_json_out%,}"
        local _sq=""
        for _sub in "${_subnets[@]}"; do _sq+="\"$(lfa_distcc_json_escape "$_sub")\","; done
        _sq="${_sq%,}"
        printf '{"subnets":[%s],"port":%s,"found":[%s],"added":%s}\n' "$_sq" "$_port" "$_json_out" "$([ "$_add" = "1" ] && echo true || echo false)"
        return 0
    fi
    if [ "${#_found[@]}" -eq 0 ]; then
        echo "No distcc workers found on ${_subnets[*]} port $_port."
    else
        _found_count="${#_found[@]}"
        for _peer in "${_found[@]}"; do echo "$_peer"; done
        if [ "$_add" = "1" ]; then
            echo "Added $_added_count discovered peer(s) to the saved configuration (found $_found_count)."
        fi
    fi
    return 0
}

lfa_distcc_env() {
    local _json=0 _hosts _cc
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_distcc_usage; return 0 ;;
            *) lfa_distcc_error "Unknown env option: $1"; return 2 ;;
        esac
    done
    lfa_distcc_config_load
    _hosts="$(lfa_distcc_hosts_string)"
    _cc="distcc $LFA_DISTCC_COMPILER"
    if [ "$_json" = "1" ]; then
        printf '{"distcc_hosts":"%s","fallback_local":%s,"cc":"%s","compiler":"%s","port":%s}\n' \
            "$(lfa_distcc_json_escape "$_hosts")" \
            "$([ "$LFA_DISTCC_FALLBACK_LOCAL" = "1" ] && echo true || echo false)" \
            "$(lfa_distcc_json_escape "$_cc")" \
            "$(lfa_distcc_json_escape "$LFA_DISTCC_COMPILER")" \
            "$LFA_DISTCC_PORT"
        return 0
    fi
    printf "export DISTCC_HOSTS='%s'\n" "$_hosts"
    printf 'export DISTCC_FALLBACK=%s\n' "$LFA_DISTCC_FALLBACK_LOCAL"
    printf "export CC='%s'\n" "$_cc"
    return 0
}

lfa_distcc_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        status|st) lfa_distcc_status "$@" ;;
        doctor) lfa_distcc_doctor "$@" ;;
        enable|on) lfa_distcc_enable "$@" ;;
        disable|off) lfa_distcc_disable "$@" ;;
        clean) lfa_distcc_clean "$@" ;;
        worker|workers) lfa_distcc_worker "$@" ;;
        peers|peer) lfa_distcc_peers "$@" ;;
        discover) lfa_distcc_discover "$@" ;;
        env) lfa_distcc_env "$@" ;;
        help|-h|--help) lfa_distcc_usage ;;
        *) lfa_distcc_error "Unknown distcc command: $_sub"; lfa_distcc_usage >&2; return 2 ;;
    esac
}
