#!/bin/bash
# Headless background server sessions for `lfa headless`.
#
# A headless server keeps one proot-distro instance alive without starting a
# desktop, X server, VNC server or PulseAudio.  It is meant for long-running
# command-line services (a web server, a build daemon, a database) and pairs
# naturally with the opt-in per-instance guest sshd from lfa-slots.sh.
#
# State lives under $PREFIX/var/lib/lfa/headless/<instance>/ (mode 0700):
#   config      user, command, SSH/LAN preference, autostart flag (0600)
#   server.pid  wrapper PID and its /proc start time (0600)
#   server.log  stdout/stderr of the background login
#
# `lfa headless enable` writes a separate Termux:Boot hook
# (~/.termux/boot/lfa-headless-<instance>.sh); it does not modify the existing
# desktop boot script.  `stop` touches only this instance's server and its
# guest sshd.

lfa_headless_default_command() {
    printf '%s\n' 'exec sleep 2147483647'
}

lfa_headless_root() {
    printf '%s\n' "${LFA_HEADLESS_ROOT:-$PREFIX/var/lib/lfa/headless}"
}

lfa_headless_dir() {  # $1 = instance
    printf '%s/%s\n' "$(lfa_headless_root)" "$1"
}

lfa_headless_config() {  # $1 = instance
    printf '%s/config\n' "$(lfa_headless_dir "$1")"
}

lfa_headless_pidfile() {  # $1 = instance
    printf '%s/server.pid\n' "$(lfa_headless_dir "$1")"
}

lfa_headless_logfile() {  # $1 = instance
    printf '%s/server.log\n' "$(lfa_headless_dir "$1")"
}

lfa_headless_boot_hook() {  # $1 = instance
    printf '%s/.termux/boot/lfa-headless-%s.sh\n' "$HOME" "$1"
}

lfa_headless_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_headless_b64enc() {
    printf '%s' "${1:-}" | base64 | tr -d '\r\n'
}

lfa_headless_b64dec() {
    printf '%s' "${1:-}" | base64 -d 2>/dev/null || true
}

# Load config into LFA_HEADLESS_* globals.  Missing values fall back to the
# safe defaults: the instance's configured user, the keepalive command, no
# SSH and no autostart.
lfa_headless_config_load() {  # $1 = instance
    local _inst="$1" _cfg _k _v _cmd_b64="" _user=""
    LFA_HEADLESS_USER="$(lfa_slots_instance_user "$_inst" 2>/dev/null || echo user)"
    LFA_HEADLESS_ROOTFLAG=0
    LFA_HEADLESS_COMMAND="$(lfa_headless_default_command)"
    LFA_HEADLESS_SSH=0
    LFA_HEADLESS_LAN=0
    LFA_HEADLESS_AUTOSTART=0
    _cfg="$(lfa_headless_config "$_inst")"
    [ -r "$_cfg" ] || return 0
    while IFS='=' read -r _k _v; do
        case "$_k" in
            USER) _user="$_v" ;;
            ROOT) [ "$_v" = "1" ] && LFA_HEADLESS_ROOTFLAG=1 ;;
            COMMAND_B64) _cmd_b64="$_v" ;;
            SSH) [ "$_v" = "1" ] && LFA_HEADLESS_SSH=1 ;;
            LAN) [ "$_v" = "1" ] && LFA_HEADLESS_LAN=1 ;;
            AUTOSTART) [ "$_v" = "1" ] && LFA_HEADLESS_AUTOSTART=1 ;;
        esac
    done < "$_cfg"
    if [ -n "$_user" ]; then
        case "$_user" in
            *[!a-z0-9_-]*|'') ;;
            *) LFA_HEADLESS_USER="$_user" ;;
        esac
    fi
    if [ -n "$_cmd_b64" ]; then
        LFA_HEADLESS_COMMAND="$(lfa_headless_b64dec "$_cmd_b64")"
        [ -n "$LFA_HEADLESS_COMMAND" ] || LFA_HEADLESS_COMMAND="$(lfa_headless_default_command)"
    fi
    return 0
}

lfa_headless_config_save() {  # $1 = instance
    local _inst="$1" _dir _tmp
    _dir="$(lfa_headless_dir "$_inst")"
    mkdir -p "$_dir" 2>/dev/null || {
        echo "[!] Could not create headless state directory $_dir." >&2
        return 1
    }
    chmod 700 "$_dir" 2>/dev/null || true
    _tmp="$_dir/config.tmp.$$"
    {
        printf '# LFA headless server (managed by lfa-headless.sh)\n'
        printf 'USER=%s\n' "$LFA_HEADLESS_USER"
        printf 'ROOT=%s\n' "$LFA_HEADLESS_ROOTFLAG"
        printf 'COMMAND_B64=%s\n' "$(lfa_headless_b64enc "$LFA_HEADLESS_COMMAND")"
        printf 'SSH=%s\n' "$LFA_HEADLESS_SSH"
        printf 'LAN=%s\n' "$LFA_HEADLESS_LAN"
        printf 'AUTOSTART=%s\n' "$LFA_HEADLESS_AUTOSTART"
    } > "$_tmp" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        echo "[!] Could not write headless config $_tmp." >&2
        return 1
    }
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$(lfa_headless_config "$_inst")" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        echo "[!] Could not install headless config for $_inst." >&2
        return 1
    }
    return 0
}

lfa_headless_proc_start() {  # $1 = pid; print /proc start time (or 0)
    local _p="$1" _s=""
    if [ -r "/proc/$_p/stat" ]; then
        _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $20}')"
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_headless_pid_alive() {  # $1 = instance; print live wrapper PID
    local _inst="$1" _pf _pid="" _start="" _cur=""
    _pf="$(lfa_headless_pidfile "$_inst")"
    [ -r "$_pf" ] || return 1
    read -r _pid _start < "$_pf" 2>/dev/null || true
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_pid" 2>/dev/null || return 1
    # Also reject a zombie (kill -0 succeeds until it is reaped).
    if [ -r "/proc/$_pid/stat" ]; then
        case "$(sed 's/.*) //' "/proc/$_pid/stat" 2>/dev/null | awk '{print $1}')" in
            Z|X) return 1 ;;
        esac
    fi
    if [ -n "$_start" ] && [ "$_start" != "0" ]; then
        _cur="$(lfa_headless_proc_start "$_pid")"
        if [ "$_cur" != "0" ] && [ "$_cur" != "$_start" ]; then
            return 1
        fi
    fi
    printf '%s\n' "$_pid"
    return 0
}

lfa_headless_clear_stale_pid() {  # $1 = instance
    local _inst="$1" _pf
    _pf="$(lfa_headless_pidfile "$_inst")"
    if [ -e "$_pf" ] && ! lfa_headless_pid_alive "$_inst" >/dev/null 2>&1; then
        rm -f "$_pf" 2>/dev/null || true
    fi
}

lfa_headless_usage() {
    cat <<'HEADLESSHELP'
Linux for Android - headless background server

Usage: lfa headless <command> [options]

  start [options]          start the instance in the background with no
                           desktop, X11, VNC or PulseAudio
  stop                     stop this instance's headless session and its
                           guest sshd (config and boot hook are kept)
  status (st) [--json]     show running, SSH, autostart and state details
  list (ls)                show all installed instances' headless state
  enable [options]         start now and create a Termux:Boot hook
  disable                  stop and remove the state and boot hook
  logs [--follow]          show the tail of the background server log
  help                     show this help

Options:
  -i, --instance NAME      distribution to use (required with several)
      --command CMD        command to run in the guest (default: keepalive)
      --ssh                enable and start the per-instance guest sshd
      --lan                with --ssh, bind the guest sshd to 0.0.0.0
      --root               run the guest command as root (default: distro user)
      --user NAME          override the guest user
      --restart            stop an already-running session first
      --no-start           with enable: write the boot hook but do not start
      --json               JSON output for status/list
  -f, --follow             with logs: keep following the log

The default command is `exec sleep 2147483647`, which keeps the proot
session alive so tools can run inside it (use the guest sshd or another
command).  A custom command determines the server lifetime: when it exits the
headless session is stopped.  Settings are saved per instance under
$PREFIX/var/lib/lfa/headless/<name>/ (mode 0700, config mode 0600), and the
boot hook is ~/.termux/boot/lfa-headless-<name>.sh.  Termux's own sshd on
8022 is never changed.
HEADLESSHELP
}

lfa_headless_start_instance() {  # $1 = instance; uses saved config
    local _inst="$1" _flags_str="" _line _pid="" _start="" _i=0
    local -a _args=(login) _fl=()
    lfa_headless_config_load "$_inst"
    lfa_headless_clear_stale_pid "$_inst"
    _pid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        echo "[i] Headless server is already running for $_inst (pid $_pid)."
        if [ "$LFA_HEADLESS_SSH" = "1" ] && ! lfa_slots_ssh_running_pid "$_inst" >/dev/null 2>&1; then
            local _lanflag=""
            [ "$LFA_HEADLESS_LAN" = "1" ] && _lanflag=1
            lfa_slots_ssh_ensure "$_inst" "$_lanflag" || return 1
            lfa_slots_ssh_start "$_inst" || return 1
        fi
        return 0
    fi
    lfa_slots_load "$_inst" || return 1
    if [ "$LFA_HEADLESS_SSH" = "1" ]; then
        local _lanflag=""
        if [ "$LFA_HEADLESS_LAN" = "1" ]; then
            _lanflag=1
        elif lfa_slots_ssh_enabled "$_inst"; then
            _lanflag=""
        else
            _lanflag=0
        fi
        lfa_slots_ssh_ensure "$_inst" "$_lanflag" || return 1
        if [ "$(lfa_slots_ssh_bind "$_inst")" = "0.0.0.0" ]; then
            LFA_HEADLESS_LAN=1
        else
            LFA_HEADLESS_LAN=0
        fi
        lfa_headless_config_save "$_inst" || return 1
        if ! lfa_slots_ssh_running_pid "$_inst" >/dev/null 2>&1; then
            lfa_slots_ssh_start "$_inst" || return 1
        fi
    fi

    mkdir -p "$(lfa_headless_dir "$_inst")" 2>/dev/null || {
        echo "[!] Could not create headless state directory for $_inst." >&2
        return 1
    }
    chmod 700 "$(lfa_headless_dir "$_inst")" 2>/dev/null || true
    if declare -F pd_login_flags >/dev/null 2>&1; then
        _flags_str="$(pd_login_flags "$_inst" 2>/dev/null || true)"
        while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            read -r -a _fl <<< "$_line"
            _args+=("${_fl[@]}")
        done <<< "$_flags_str"
    fi
    local _user="$LFA_HEADLESS_USER"
    if [ "$LFA_HEADLESS_ROOTFLAG" = "1" ]; then
        _user="root"
    fi
    _args+=("$_inst" --user "$_user" --shared-tmp -- bash -lc "$LFA_HEADLESS_COMMAND")
    : > "$(lfa_headless_logfile "$_inst")" 2>/dev/null || true
    nohup proot-distro "${_args[@]}" >"$(lfa_headless_logfile "$_inst")" 2>&1 </dev/null &
    _pid=$!
    _i=0
    while [ "$_i" -lt 10 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        kill -0 "$_pid" 2>/dev/null || break
        _i=$((_i + 1))
    done
    if ! kill -0 "$_pid" 2>/dev/null; then
        echo "[!] Headless server for $_inst exited immediately. Log:" >&2
        tail -n 20 "$(lfa_headless_logfile "$_inst")" >&2 2>/dev/null || true
        rm -f "$(lfa_headless_pidfile "$_inst")" 2>/dev/null || true
        return 1
    fi
    _start="$(lfa_headless_proc_start "$_pid")"
    ( umask 077; printf '%s %s\n' "$_pid" "${_start:-0}" > "$(lfa_headless_pidfile "$_inst")" ) 2>/dev/null || true
    chmod 600 "$(lfa_headless_pidfile "$_inst")" 2>/dev/null || true
    echo "[ok] Headless server started for $_inst (pid $_pid, user $_user)."
    if [ "$LFA_HEADLESS_SSH" = "1" ]; then
        echo "     Guest sshd is on slot port $LFA_SLOT_SSH_PORT (bind $(lfa_slots_ssh_bind "$_inst"))."
    fi
    echo "     Log: $(lfa_headless_logfile "$_inst")"
}

lfa_headless_descendants() {  # $1 = pid; print descendant PIDs recursively
    local _p="$1" _kid
    while IFS= read -r _kid; do
        [ -n "$_kid" ] || continue
        printf '%s\n' "$_kid"
        lfa_headless_descendants "$_kid"
    done < <(pgrep -P "$_p" 2>/dev/null || true)
}

lfa_headless_stop_instance() {  # $1 = instance; stop server and its guest sshd
    local _inst="$1" _pid="" _i=0 _p _alive
    local -a _tree=()
    _pid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        # The guest command is a child of the proot process. Signal the
        # whole small tree: killing only proot leaves the guest process
        # orphaned while it still holds the container lock and session
        # file, which blocks later restores and backups.
        while IFS= read -r _p; do
            [ -n "$_p" ] && _tree+=("$_p")
        done < <(lfa_headless_descendants "$_pid")
        if [ "${#_tree[@]}" -gt 0 ]; then
            kill "${_tree[@]}" 2>/dev/null || true
        fi
        kill "$_pid" 2>/dev/null || true
        while [ "$_i" -lt 30 ]; do
            _alive=0
            for _p in "${_tree[@]}" "$_pid"; do
                kill -0 "$_p" 2>/dev/null && _alive=1
            done
            [ "$_alive" = "0" ] && break
            sleep 0.1 2>/dev/null || sleep 1
            _i=$((_i + 1))
        done
        for _p in "${_tree[@]}"; do
            if kill -0 "$_p" 2>/dev/null; then
                kill -9 "$_p" 2>/dev/null || true
            fi
        done
        if kill -0 "$_pid" 2>/dev/null; then
            kill -9 "$_pid" 2>/dev/null || true
        fi
        rm -f "$(lfa_headless_pidfile "$_inst")" 2>/dev/null || true
        echo "[ok] Headless server stopped for $_inst."
    else
        rm -f "$(lfa_headless_pidfile "$_inst")" 2>/dev/null || true
        echo "[i] Headless server is not running for $_inst."
    fi
    # Stop only this instance's guest sshd wrapper and listener; never touch
    # Termux's own sshd on 8022.
    if declare -F lfa_slots_ssh_stop >/dev/null 2>&1; then
        lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
    fi
}

lfa_headless_status_text() {  # $1 = instance
    local _inst="$1" _pid="" _ssh_pid="" _enabled=0 _boot="no"
    lfa_headless_config_load "$_inst"
    _pid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null || true)"
    _ssh_pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=1
    lfa_slots_load_default "$_inst"
    [ -x "$(lfa_headless_boot_hook "$_inst")" ] && _boot="yes"
    echo "instance:      $_inst"
    echo "running:       $([ -n "$_pid" ] && echo "yes (pid $_pid)" || echo no)"
    echo "user:          $([ "$LFA_HEADLESS_ROOTFLAG" = "1" ] && echo root || echo "$LFA_HEADLESS_USER")"
    echo "command:       $LFA_HEADLESS_COMMAND"
    echo "guest sshd:    enabled=$([ "$_enabled" = "1" ] && echo yes || echo no) running=$([ -n "$_ssh_pid" ] && echo "yes (pid $_ssh_pid)" || echo no)"
    echo "ssh port:      $LFA_SLOT_SSH_PORT"
    echo "ssh bind:      $(lfa_slots_ssh_bind "$_inst")"
    echo "autostart:     $_boot"
    echo "state dir:     $(lfa_headless_dir "$_inst")"
    echo "log:           $(lfa_headless_logfile "$_inst")"
}

lfa_headless_status_json() {  # $1 = instance
    local _inst="$1" _pid="" _ssh_pid="" _enabled=false _ssh_running=false _ssh_bind _boot=false _cmd _run=false
    lfa_headless_config_load "$_inst"
    _pid="$(lfa_headless_pid_alive "$_inst" 2>/dev/null || true)"
    _ssh_pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
    lfa_slots_ssh_enabled "$_inst" && _enabled=true
    [ -n "$_ssh_pid" ] && _ssh_running=true
    [ -n "$_pid" ] && _run=true
    lfa_slots_load_default "$_inst"
    _ssh_bind="$(lfa_slots_ssh_bind "$_inst")"
    [ -x "$(lfa_headless_boot_hook "$_inst")" ] && _boot=true
    _cmd="$(lfa_headless_json_escape "$LFA_HEADLESS_COMMAND")"
    printf '{"instance":"%s","running":%s,"pid":%s,"user":"%s","command":"%s","ssh_enabled":%s,"ssh_running":%s,"ssh_port":%s,"ssh_bind":"%s","autostart":%s,"state_dir":"%s","log":"%s"}\n' \
        "$_inst" "$_run" "${_pid:-0}" \
        "$([ "$LFA_HEADLESS_ROOTFLAG" = "1" ] && echo root || echo "$LFA_HEADLESS_USER")" \
        "$_cmd" "$_enabled" "$_ssh_running" "$LFA_SLOT_SSH_PORT" "$_ssh_bind" \
        "$_boot" "$(lfa_headless_dir "$_inst")" "$(lfa_headless_logfile "$_inst")"
}

lfa_headless_cmd() {
    local _sub="" _inst="" _json=0 _opt_ssh=0 _opt_lan=0 _opt_root=0 _opt_user="" _opt_command="" _has_command=0
    local _restart=0 _no_start=0 _follow=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance|--user|--command|-c)
                if [ $# -lt 2 ]; then
                    echo "[!] Missing value for $1." >&2
                    return 2
                fi
                case "$1" in
                    -i|--instance) _inst="$2" ;;
                    --user) _opt_user="$2" ;;
                    --command|-c) _opt_command="$2"; _has_command=1 ;;
                esac
                shift 2 ;;
            --json|-j) _json=1; shift ;;
            --ssh) _opt_ssh=1; shift ;;
            --lan) _opt_lan=1; shift ;;
            --root) _opt_root=1; shift ;;
            --restart) _restart=1; shift ;;
            --no-start) _no_start=1; shift ;;
            --follow|-f) _follow=1; shift ;;
            -h|--help) lfa_headless_usage; return 0 ;;
            --) shift; break ;;
            -*) echo "Unknown headless option: $1" >&2; return 2 ;;
            *)
                if [ -z "$_sub" ]; then _sub="$1"; shift
                else echo "Unexpected headless argument: $1" >&2; return 2
                fi ;;
        esac
    done
    [ -n "$_sub" ] || _sub="status"
    case "$_sub" in
        st) _sub=status ;; ls) _sub=list ;; up) _sub=start ;; down) _sub=stop ;;
        en) _sub=enable ;; off|rm|remove) _sub=disable ;; log) _sub=logs ;;
    esac
    if [ -n "$_opt_user" ] && ! printf '%s' "$_opt_user" | grep -Eq '^[a-z_][a-z0-9_-]*$'; then
        echo "Invalid guest user: $_opt_user" >&2
        return 2
    fi
    case "$_sub" in
        help) lfa_headless_usage; return 0 ;;
        status|list)
            if [ -n "$_inst" ]; then
                _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
                if [ "$_json" = "1" ]; then lfa_headless_status_json "$_inst"; else lfa_headless_status_text "$_inst"; fi
                return 0
            fi
            local -a _list=()
            mapfile -t _list < <(pd_instances 2>/dev/null || true)
            if [ "${#_list[@]}" -eq 0 ]; then
                [ "$_json" = "1" ] && echo '[]' || echo "No distributions installed."
                return 0
            fi
            if [ "$_json" = "1" ]; then
                printf '['
                local _first=1 _i
                for _i in "${_list[@]}"; do
                    [ -n "$_i" ] || continue
                    [ "$_first" = "1" ] || printf ','
                    lfa_headless_status_json "$_i"
                    _first=0
                done
                printf ']\n'
            else
                local _i
                for _i in "${_list[@]}"; do
                    [ -n "$_i" ] || continue
                    echo "--- $_i ---"
                    lfa_headless_status_text "$_i"
                done
            fi
            ;;
        start|enable)
            _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
            lfa_slots_load_default "$_inst"
            lfa_headless_config_load "$_inst"
            if [ "$_opt_ssh" = "1" ]; then LFA_HEADLESS_SSH=1; fi
            if [ "$_opt_lan" = "1" ]; then LFA_HEADLESS_LAN=1; fi
            if [ "$_opt_lan" = "1" ] && [ "$LFA_HEADLESS_SSH" != "1" ]; then
                echo "[!] --lan requires --ssh (or an enabled guest sshd)." >&2
                return 2
            fi
            if [ "$_opt_root" = "1" ]; then LFA_HEADLESS_ROOTFLAG=1; fi
            if [ -n "$_opt_user" ]; then LFA_HEADLESS_USER="$_opt_user"; LFA_HEADLESS_ROOTFLAG=0; fi
            if [ "$_has_command" = "1" ]; then
                [ -n "$_opt_command" ] || { echo "[!] --command needs a non-empty command." >&2; return 2; }
                LFA_HEADLESS_COMMAND="$_opt_command"
            fi
            if [ "$_sub" = "enable" ]; then LFA_HEADLESS_AUTOSTART=1; fi
            lfa_headless_config_save "$_inst" || return 1
            if [ "$_sub" = "enable" ]; then
                mkdir -p "$HOME/.termux/boot" 2>/dev/null || true
                cat > "$(lfa_headless_boot_hook "$_inst")" <<BOOT
#!/bin/bash
# Generated by Linux-for-Android headless server.
termux-wake-lock 2>/dev/null || true
sleep 5
nohup "$PREFIX/bin/lfa" headless start -i "$_inst" >/dev/null 2>&1 &
BOOT
                chmod 700 "$(lfa_headless_boot_hook "$_inst")" 2>/dev/null || true
                if [ "$_no_start" = "1" ]; then
                    echo "[ok] Headless boot hook enabled for $_inst (not started yet)."
                    return 0
                fi
            fi
            if [ "$_restart" = "1" ]; then
                lfa_headless_stop_instance "$_inst" >/dev/null 2>&1 || true
            fi
            lfa_headless_start_instance "$_inst" || return 1
            if [ "$_sub" = "enable" ]; then
                echo "[ok] Headless boot hook enabled for $_inst: $(lfa_headless_boot_hook "$_inst")"
            fi
            ;;
        stop)
            _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
            lfa_headless_stop_instance "$_inst"
            ;;
        disable)
            _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
            lfa_headless_stop_instance "$_inst" >/dev/null 2>&1 || true
            rm -f "$(lfa_headless_boot_hook "$_inst")" 2>/dev/null || true
            rm -rf "$(lfa_headless_dir "$_inst")" 2>/dev/null || true
            echo "[ok] Headless server disabled for $_inst (state and boot hook removed)."
            ;;
        logs)
            _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
            local _log
            _log="$(lfa_headless_logfile "$_inst")"
            if [ ! -f "$_log" ]; then
                echo "[i] No headless log for $_inst yet."
                return 0
            fi
            if [ "$_follow" = "1" ]; then
                exec tail -n 50 -f "$_log"
            fi
            tail -n 50 "$_log"
            ;;
        *) echo "Unknown headless command: $_sub" >&2; lfa_headless_usage >&2; return 2 ;;
    esac
}

# Used by uninstall: stop everything owned by the instance and remove state.
lfa_headless_remove() {  # $1 = instance
    local _inst="${1:-}"
    [ -n "$_inst" ] || return 0
    # Stop the whole wrapper/proot/guest tree, not just the wrapper: killing
    # only proot leaves the guest command alive holding the container lock.
    lfa_headless_stop_instance "$_inst" >/dev/null 2>&1 || true
    if declare -F lfa_slots_ssh_stop >/dev/null 2>&1; then
        lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
    fi
    rm -f "$(lfa_headless_boot_hook "$_inst")" 2>/dev/null || true
    rm -rf "$(lfa_headless_dir "$_inst")" 2>/dev/null || true
    return 0
}
