#!/bin/bash
# Per-instance runtime slots for LFA.
#
# Each installed proot-distro instance gets a stable numeric slot under
# $PREFIX/var/lib/lfa/instances/<instance>.env.  The slot owns:
#   - an X display (:N)
#   - a VNC port (5900+N, so slot 1 keeps the old 5901 default)
#   - a PulseAudio TCP port (4712+N, slot 1 keeps the old 4713 default)
#   - a PulseAudio runtime directory (isolated per instance)
#   - an SSH port for the opt-in guest sshd (2200+N)
#   - a guest XDG_RUNTIME_DIR unique to the instance and configured user
#
# Allocation is serialized with an atomic mkdir lock.  Existing slots are
# stable; a new instance takes the lowest free slot.  A single installed
# instance therefore keeps the historical :1 / 5901 / 4713 defaults.
#
# The guest sshd is opt-in.  Its host keys, config, PID files and log live in
# $PREFIX/var/lib/lfa/instances/<instance>.ssh/ and are bound into the guest
# at /tmp/lfa-ssh only while the guest sshd starts.  It listens on 127.0.0.1
# by default; LAN exposure is an explicit choice.
#
# This file defines helpers only; nothing is allocated until a caller asks.

LFA_SLOTS_MAX_SLOT=63
LFA_SLOTS_VNC_BASE=5900
LFA_SLOTS_PULSE_BASE=4712
LFA_SLOTS_SSH_BASE=2200

lfa_slots_error() {
    echo "[!] $*" >&2
}

lfa_slots_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_slots_root() {
    if [ -n "${LFA_SLOTS_DIR:-}" ]; then
        printf '%s\n' "$LFA_SLOTS_DIR"
    else
        printf '%s/var/lib/lfa/instances\n' "$(lfa_slots_prefix)"
    fi
}

lfa_slots_valid_name() {
    case "${1:-}" in
        ''|[!A-Za-z0-9]*) return 1 ;;
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    return 0
}

lfa_slots_file() {
    local _root
    _root="$(lfa_slots_root)"
    printf '%s/%s.env\n' "$_root" "$1"
}

lfa_slots_instance_user() {  # $1 = instance; configured desktop user (default user)
    local _inst="$1" _prefix _conf="" _u=""
    _prefix="$(lfa_slots_prefix)"
    if [ -d "$_prefix/var/lib/proot-distro/containers/$_inst/rootfs" ]; then
        _conf="$_prefix/var/lib/proot-distro/containers/$_inst/rootfs/etc/termux-linux-manager.conf"
    elif [ -d "$_prefix/var/lib/proot-distro/installed-rootfs/$_inst" ]; then
        _conf="$_prefix/var/lib/proot-distro/installed-rootfs/$_inst/etc/termux-linux-manager.conf"
    fi
    if [ -r "$_conf" ]; then
        _u="$(sed -n 's/^USER_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)"
    fi
    case "$_u" in
        ''|*[!a-z0-9_-]*) _u="user" ;;
    esac
    printf '%s\n' "$_u"
}

lfa_slots_lock() {
    local _root _lock _tries=0 _pid="" _mtime _now
    _root="$(lfa_slots_root)"
    mkdir -p "$_root" 2>/dev/null || {
        lfa_slots_error "Could not create instance slot directory $_root."
        return 1
    }
    _lock="$_root/.lock"
    while ! mkdir "$_lock" 2>/dev/null; do
        if [ -r "$_lock/pid" ]; then
            _pid="$(cat "$_lock/pid" 2>/dev/null || true)"
            if [ -n "$_pid" ] && ! kill -0 "$_pid" 2>/dev/null; then
                rm -rf "$_lock" 2>/dev/null || true
                continue
            fi
        else
            _mtime="$(stat -c %Y "$_lock" 2>/dev/null || echo 0)"
            _now="$(date +%s 2>/dev/null || echo 0)"
            if [ "$_mtime" -gt 0 ] 2>/dev/null && [ $((_now - _mtime)) -gt 30 ]; then
                rm -rf "$_lock" 2>/dev/null || true
                continue
            fi
        fi
        _tries=$((_tries + 1))
        if [ "$_tries" -ge 100 ]; then
            lfa_slots_error "Instance slot lock timed out: $_lock"
            return 1
        fi
        sleep 0.1 2>/dev/null || sleep 1
    done
    printf '%s\n' "$$" > "$_lock/pid" 2>/dev/null || true
    LFA_SLOTS_LOCK_DIR="$_lock"
    return 0
}

lfa_slots_unlock() {
    if [ -n "${LFA_SLOTS_LOCK_DIR:-}" ]; then
        rm -rf "$LFA_SLOTS_LOCK_DIR" 2>/dev/null || true
        LFA_SLOTS_LOCK_DIR=""
    fi
}

lfa_slots_state_slot() {  # $1 = state file; print numeric SLOT or empty
    local _f="$1" _s=""
    [ -r "$_f" ] || return 0
    _s="$(sed -n 's/^SLOT=//p' "$_f" 2>/dev/null | tail -n 1)"
    case "$_s" in
        ''|*[!0-9]*) return 0 ;;
    esac
    if [ "$_s" -ge 1 ] 2>/dev/null && [ "$_s" -le "$LFA_SLOTS_MAX_SLOT" ] 2>/dev/null; then
        printf '%s\n' "$_s"
    fi
}

lfa_slots_ensure() {  # $1 = instance; allocate/refresh state file and print its path
    local _inst="$1" _root _file _slot="" _other _used _cand _prefix _user
    lfa_slots_valid_name "$_inst" || {
        lfa_slots_error "Invalid instance name for slot allocation: $_inst"
        return 1
    }
    _root="$(lfa_slots_root)"
    _file="$(lfa_slots_file "$_inst")"
    lfa_slots_lock || return 1
    _slot="$(lfa_slots_state_slot "$_file")"
    if [ -n "$_slot" ]; then
        for _other in "$_root"/*.env; do
            [ -f "$_other" ] || continue
            [ "$_other" = "$_file" ] && continue
            if [ "$(lfa_slots_state_slot "$_other")" = "$_slot" ]; then
                _slot=""
                break
            fi
        done
    fi
    if [ -z "$_slot" ]; then
        _cand=1
        while [ "$_cand" -le "$LFA_SLOTS_MAX_SLOT" ]; do
            _used=0
            for _other in "$_root"/*.env; do
                [ -f "$_other" ] || continue
                [ "$_other" = "$_file" ] && continue
                if [ "$(lfa_slots_state_slot "$_other")" = "$_cand" ]; then
                    _used=1
                    break
                fi
            done
            if [ "$_used" = "0" ]; then
                _slot="$_cand"
                break
            fi
            _cand=$((_cand + 1))
        done
    fi
    if [ -z "$_slot" ]; then
        lfa_slots_unlock
        lfa_slots_error "No free instance slot (max $LFA_SLOTS_MAX_SLOT)."
        return 1
    fi
    _prefix="$(lfa_slots_prefix)"
    _user="$(lfa_slots_instance_user "$_inst")"
    {
        printf '# LFA instance slot (managed by lfa-slots.sh)\n'
        printf 'SLOT=%s\n' "$_slot"
        printf 'INSTANCE=%s\n' "$_inst"
        printf 'DISPLAY=:%s\n' "$_slot"
        printf 'DISPLAY_NUM=%s\n' "$_slot"
        printf 'VNC_PORT=%s\n' "$((LFA_SLOTS_VNC_BASE + _slot))"
        printf 'PULSE_PORT=%s\n' "$((LFA_SLOTS_PULSE_BASE + _slot))"
        printf 'SSH_PORT=%s\n' "$((LFA_SLOTS_SSH_BASE + _slot))"
        printf 'XDG_RUNTIME_DIR=/tmp/xdg-%s-%s\n' "$_user" "$_inst"
        printf 'PULSE_RUNTIME_PATH=%s/tmp/lfa-pulse-%s\n' "$_prefix" "$_inst"
    } > "$_file.tmp.$$" 2>/dev/null || {
        rm -f "$_file.tmp.$$" 2>/dev/null || true
        lfa_slots_unlock
        lfa_slots_error "Could not write instance slot $_file."
        return 1
    }
    chmod 600 "$_file.tmp.$$" 2>/dev/null || true
    if ! mv -f "$_file.tmp.$$" "$_file" 2>/dev/null; then
        rm -f "$_file.tmp.$$" 2>/dev/null || true
        lfa_slots_unlock
        lfa_slots_error "Could not install instance slot $_file."
        return 1
    fi
    lfa_slots_unlock
    printf '%s\n' "$_file"
    return 0
}

lfa_slots_load() {  # $1 = instance; allocate/read slot and set LFA_SLOT_* globals
    local _inst="${1:-}" _file _k _v
    lfa_slots_valid_name "$_inst" || {
        lfa_slots_error "Invalid instance name: $_inst"
        return 1
    }
    _file="$(lfa_slots_ensure "$_inst")" || return 1
    # shellcheck disable=SC2034  # globals consumed by callers
    LFA_SLOT_FILE="$_file"
    # shellcheck disable=SC2034  # globals consumed by callers
    LFA_SLOT_INSTANCE="$_inst"
    LFA_SLOT_SLOT=""
    LFA_SLOT_DISPLAY=""
    LFA_SLOT_DISPLAY_NUM=""
    LFA_SLOT_VNC_PORT=""
    LFA_SLOT_PULSE_PORT=""
    LFA_SLOT_SSH_PORT=""
    LFA_SLOT_XDG_RUNTIME_DIR=""
    LFA_SLOT_PULSE_RUNTIME_PATH=""
    while IFS='=' read -r _k _v; do
        case "$_k" in
            SLOT) LFA_SLOT_SLOT="$_v" ;;
            DISPLAY) LFA_SLOT_DISPLAY="$_v" ;;
            DISPLAY_NUM) LFA_SLOT_DISPLAY_NUM="$_v" ;;
            VNC_PORT) LFA_SLOT_VNC_PORT="$_v" ;;
            PULSE_PORT) LFA_SLOT_PULSE_PORT="$_v" ;;
            SSH_PORT) LFA_SLOT_SSH_PORT="$_v" ;;
            XDG_RUNTIME_DIR) LFA_SLOT_XDG_RUNTIME_DIR="$_v" ;;
            PULSE_RUNTIME_PATH) LFA_SLOT_PULSE_RUNTIME_PATH="$_v" ;;
        esac
    done < "$_file"
    case "$LFA_SLOT_SLOT" in ''|*[!0-9]*) lfa_slots_error "Corrupt instance slot file: $_file"; return 1 ;; esac
    LFA_SLOT_PULSE_SERVER="127.0.0.1"
    if [ "$LFA_SLOT_PULSE_PORT" != "4713" ]; then
        LFA_SLOT_PULSE_SERVER="127.0.0.1:$LFA_SLOT_PULSE_PORT"
    fi
    return 0
}

# Best-effort load used by runtime features.  On a damaged or read-only slot
# directory it falls back to the historical single-instance values instead of
# taking the whole launcher down.
lfa_slots_load_default() {
    local _inst="${1:-}" _user
    _inst="${_inst:-instance}"
    if lfa_slots_load "$_inst" 2>/dev/null; then
        return 0
    fi
    _user="$(lfa_slots_instance_user "$_inst")"
    # shellcheck disable=SC2034  # fallback globals consumed by callers
    {
        LFA_SLOT_FILE="$(lfa_slots_file "$_inst")"
        LFA_SLOT_INSTANCE="$_inst"
        LFA_SLOT_SLOT=1
        LFA_SLOT_DISPLAY=":1"
        LFA_SLOT_DISPLAY_NUM=1
        LFA_SLOT_VNC_PORT=5901
        LFA_SLOT_PULSE_PORT=4713
        LFA_SLOT_SSH_PORT=2201
        LFA_SLOT_PULSE_SERVER="127.0.0.1"
        LFA_SLOT_XDG_RUNTIME_DIR="/tmp/xdg-$_user-$_inst"
    }
    LFA_SLOT_PULSE_RUNTIME_PATH="$(lfa_slots_prefix)/tmp/lfa-pulse-$_inst"
    return 0
}

lfa_slots_remove() {  # $1 = instance; remove slot state and PulseAudio runtime dir
    local _inst="${1:-}" _file _root _run=""
    lfa_slots_valid_name "$_inst" || return 0
    _root="$(lfa_slots_root)"
    _file="$(lfa_slots_file "$_inst")"
    lfa_slots_ssh_disable "$_inst" >/dev/null 2>&1 || true
    lfa_slots_lock || return 1
    if [ -r "$_file" ]; then
        _run="$(sed -n 's/^PULSE_RUNTIME_PATH=//p' "$_file" 2>/dev/null | tail -n 1)"
    fi
    rm -f "$_file" 2>/dev/null || true
    lfa_slots_unlock
    if [ -n "$_run" ]; then
        case "$_run" in
            */tmp/lfa-pulse-*) rm -rf "$_run" 2>/dev/null || true ;;
        esac
    fi
    return 0
}

lfa_slots_pulse_start() {  # $1 = instance; start its isolated PulseAudio server
    local _inst="${1:-}" _run _port _rc=0
    if [ -z "${LFA_SLOT_INSTANCE:-}" ] || [ "$LFA_SLOT_INSTANCE" != "$_inst" ]; then
        lfa_slots_load "$_inst" || return 1
    fi
    command -v pulseaudio >/dev/null 2>&1 || return 127
    _run="$LFA_SLOT_PULSE_RUNTIME_PATH"
    _port="$LFA_SLOT_PULSE_PORT"
    mkdir -p "$_run" 2>/dev/null || return 1
    chmod 700 "$_run" 2>/dev/null || true
    if [ -s "$_run/pid" ] && PULSE_RUNTIME_PATH="$_run" pulseaudio --check >/dev/null 2>&1; then
        if declare -F lfa_audio_autostart >/dev/null 2>&1; then
            lfa_audio_autostart "$_inst" >/dev/null 2>&1 || true
        fi
        return 0
    fi
    # Migrate from older LFA versions that used PulseAudio's default runtime
    # path and port.  Only slot 1 owns the default TCP port.
    if [ "$_port" = "4713" ]; then
        pulseaudio -k >/dev/null 2>&1 || true
        sleep 0.2 2>/dev/null || true
    fi
    PULSE_RUNTIME_PATH="$_run" pulseaudio --start \
        --load="module-native-protocol-tcp port=$_port auth-ip-acl=127.0.0.1 auth-anonymous=1" \
        --exit-idle-time=-1 || _rc=$?
    if [ "$_rc" -eq 0 ] && declare -F lfa_audio_autostart >/dev/null 2>&1; then
        lfa_audio_autostart "$_inst" >/dev/null 2>&1 || true
    fi
    return "$_rc"
}

lfa_slots_pulse_stop() {  # $1 = instance; stop only this instance's PulseAudio server
    local _inst="${1:-}" _file _run="" _port=""
    lfa_slots_valid_name "$_inst" || return 0
    _file="$(lfa_slots_file "$_inst")"
    if [ -n "${LFA_SLOT_INSTANCE:-}" ] && [ "$LFA_SLOT_INSTANCE" = "$_inst" ]; then
        _run="$LFA_SLOT_PULSE_RUNTIME_PATH"
        _port="$LFA_SLOT_PULSE_PORT"
    elif [ -r "$_file" ]; then
        _run="$(sed -n 's/^PULSE_RUNTIME_PATH=//p' "$_file" 2>/dev/null | tail -n 1)"
        _port="$(sed -n 's/^PULSE_PORT=//p' "$_file" 2>/dev/null | tail -n 1)"
    fi
    if [ -z "$_run" ]; then
        _run="$(lfa_slots_prefix)/tmp/lfa-pulse-$_inst"
    fi
    if command -v pulseaudio >/dev/null 2>&1; then
        if [ -d "$_run" ]; then
            PULSE_RUNTIME_PATH="$_run" pulseaudio -k >/dev/null 2>&1 || true
        fi
        if [ "$_port" = "4713" ]; then
            pulseaudio -k >/dev/null 2>&1 || true
        fi
    fi
    rm -rf "$_run" 2>/dev/null || true
    if declare -F lfa_audio_pulse_stopped >/dev/null 2>&1; then
        lfa_audio_pulse_stopped "$_inst" >/dev/null 2>&1 || true
    fi
    return 0
}

lfa_slots_knob() {  # internal helper for tests: print a state field
    local _inst="$1" _key="$2" _file
    _file="$(lfa_slots_file "$_inst")"
    [ -r "$_file" ] || return 1
    sed -n "s/^${_key}=//p" "$_file" 2>/dev/null | tail -n 1
}

# ------------------------------------------------------------
# Opt-in per-instance guest sshd
# ------------------------------------------------------------

lfa_slots_ssh_dir() {
    printf '%s/%s.ssh\n' "$(lfa_slots_root)" "$1"
}

lfa_slots_ssh_config() {
    printf '%s/sshd_config\n' "$(lfa_slots_ssh_dir "$1")"
}

lfa_slots_ssh_enabled() {
    [ -s "$(lfa_slots_ssh_config "${1:-}")" ]
}

lfa_slots_ssh_bind() {  # prints listen address from config (default 127.0.0.1)
    local _cfg _addr=""
    _cfg="$(lfa_slots_ssh_config "$1")"
    [ -r "$_cfg" ] || { printf '127.0.0.1\n'; return 0; }
    _addr="$(sed -n 's/^ListenAddress[[:space:]]*//p' "$_cfg" 2>/dev/null | tail -n 1)"
    [ -n "$_addr" ] || _addr="127.0.0.1"
    printf '%s\n' "$_addr"
}

lfa_slots_ssh_guest_run() {  # $1 = instance, $2 = ssh dir, rest = command
    local _inst="$1" _dir="$2" _flags_str="" _line
    shift 2
    local -a _args=(login) _flags=()
    if declare -F pd_login_flags >/dev/null 2>&1; then
        _flags_str="$(pd_login_flags "$_inst" 2>/dev/null || true)"
        while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            read -r -a _flags <<< "$_line"
            _args+=("${_flags[@]}")
        done <<< "$_flags_str"
    fi
    mkdir -p "$(lfa_slots_prefix)/tmp/lfa-ssh" 2>/dev/null || true
    _args+=(--bind "$_dir:/tmp/lfa-ssh" "$_inst" --user root --shared-tmp --)
    proot-distro "${_args[@]}" "$@"
}

lfa_slots_ssh_install_guest() {  # $1 = instance, $2 = ssh dir
    lfa_slots_ssh_guest_run "$1" "$2" sh -c '
        set -e
        # proot-distro appends Termux bin to PATH; keep guest detection on
        # guest tools only (otherwise Alpine/Fedora see Termux apt-get).
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -y >/dev/null 2>&1 || true
            DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y openssh-server
        elif command -v zypper >/dev/null 2>&1; then
            zypper --non-interactive install openssh-server
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy --noconfirm openssh
        elif command -v xbps-install >/dev/null 2>&1; then
            xbps-install -Sy openssh
        elif command -v apk >/dev/null 2>&1; then
            apk add openssh
        else
            echo "lfa ssh: no supported package manager in $1" >&2
            exit 1
        fi
    ' sh "$1"
}

lfa_slots_ssh_write_config() {  # $1 = instance, $2 = ssh dir, $3 = lan 0/1, $4 = port
    local _inst="$1" _dir="$2" _lan="${3:-0}" _port="$4" _addr="127.0.0.1"
    [ "$_lan" = "1" ] && _addr="0.0.0.0"
    mkdir -p "$_dir" 2>/dev/null || return 1
    chmod 700 "$_dir" 2>/dev/null || true
    cat > "$_dir/sshd_config" <<EOF
# LFA per-instance guest sshd ($_inst). Managed by lfa-slots.sh.
Port $_port
ListenAddress $_addr
HostKey /tmp/lfa-ssh/ssh_host_ed25519_key
PidFile /tmp/lfa-ssh/sshd.pid
AuthorizedKeysFile .ssh/authorized_keys
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
UsePAM no
PrintMotd no
Subsystem sftp internal-sftp
EOF
    chmod 600 "$_dir/sshd_config" 2>/dev/null || true
}

lfa_slots_ssh_ensure() {  # $1 = instance, $2 = lan 0/1 (default keep/0)
    local _inst="${1:-}" _lan="${2:-}" _dir _port _bind="127.0.0.1"
    lfa_slots_valid_name "$_inst" || {
        lfa_slots_error "Invalid instance name for ssh: $_inst"
        return 1
    }
    lfa_slots_load "$_inst" || return 1
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    _port="$LFA_SLOT_SSH_PORT"
    if [ -z "$_lan" ]; then
        if [ "$(lfa_slots_ssh_bind "$_inst")" = "0.0.0.0" ]; then _lan=1; else _lan=0; fi
    fi
    mkdir -p "$_dir" 2>/dev/null || {
        lfa_slots_error "Could not create SSH state directory $_dir."
        return 1
    }
    chmod 700 "$_dir" 2>/dev/null || true
    # Look only at the guest's system paths. Termux's own sshd is reachable
    # inside proot at $PREFIX/bin/sshd, and running that as the guest server
    # would use Termux's filesystem and configuration instead of the guest's.
    if ! lfa_slots_ssh_guest_run "$_inst" "$_dir" sh -c \
        'for _p in /usr/sbin/sshd /usr/bin/sshd /usr/local/sbin/sshd; do [ -x "$_p" ] && exit 0; done; exit 1'; then
        echo "[*] Installing openssh-server in $_inst..."
        lfa_slots_ssh_install_guest "$_inst" "$_dir" || {
            lfa_slots_error "Could not install openssh-server in $_inst."
            return 1
        }
        if ! lfa_slots_ssh_guest_run "$_inst" "$_dir" sh -c \
            'for _p in /usr/sbin/sshd /usr/bin/sshd /usr/local/sbin/sshd; do [ -x "$_p" ] && exit 0; done; exit 1'; then
            lfa_slots_error "openssh-server did not install an sshd binary in $_inst."
            return 1
        fi
    fi
    if [ ! -s "$_dir/ssh_host_ed25519_key" ]; then
        if command -v ssh-keygen >/dev/null 2>&1; then
            ssh-keygen -q -t ed25519 -N "" -f "$_dir/ssh_host_ed25519_key" >/dev/null 2>&1 || true
        fi
        if [ ! -s "$_dir/ssh_host_ed25519_key" ]; then
            lfa_slots_ssh_guest_run "$_inst" "$_dir" sh -c \
                'for _k in /usr/bin/ssh-keygen /usr/sbin/ssh-keygen; do [ -x "$_k" ] && { "$_k" -q -t ed25519 -N "" -f /tmp/lfa-ssh/ssh_host_ed25519_key; exit $?; }; done; exit 1' >/dev/null 2>&1 || true
        fi
        if [ ! -s "$_dir/ssh_host_ed25519_key" ]; then
            lfa_slots_error "Could not create the guest SSH host key in $_dir."
            return 1
        fi
    fi
    chmod 600 "$_dir/ssh_host_ed25519_key" 2>/dev/null || true
    [ -f "$_dir/ssh_host_ed25519_key.pub" ] && chmod 644 "$_dir/ssh_host_ed25519_key.pub" 2>/dev/null || true
    lfa_slots_ssh_write_config "$_inst" "$_dir" "$_lan" "$_port" || {
        lfa_slots_error "Could not write the sshd config for $_inst."
        return 1
    }
    # shellcheck disable=SC2034  # globals consumed by callers
    LFA_SSH_BIND="$(lfa_slots_ssh_bind "$_inst")"
    # shellcheck disable=SC2034  # globals consumed by callers
    LFA_SSH_PORT="$_port"
    # shellcheck disable=SC2034  # globals consumed by callers
    LFA_SSH_DIR="$_dir"
    return 0
}

lfa_slots_pid_not_zombie() {  # $1 = pid; true when alive and not a zombie
    local _p="$1" _st
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/stat" ]; then
        _st="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $1}')"
        case "$_st" in Z|X) return 1 ;; esac
    fi
    return 0
}

lfa_slots_ssh_running_pid() {  # $1 = instance; print wrapper PID when alive
    local _inst="${1:-}" _dir _pf _pid _cmd
    lfa_slots_valid_name "$_inst" || return 1
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    _pf="$_dir/wrapper.pid"
    [ -r "$_pf" ] || return 1
    _pid="$(cat "$_pf" 2>/dev/null || true)"
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    lfa_slots_pid_not_zombie "$_pid" || return 1
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case "$_cmd" in
        *"$_inst"*) ;;
        *) return 1 ;;
    esac
    case "$_cmd" in
        *proot*|*sshd*) printf '%s\n' "$_pid"; return 0 ;;
    esac
    return 1
}

lfa_slots_ssh_is_guest_sshd() {  # $1 = instance, $2 = pid
    local _inst="${1:-}" _pid="$2" _dir _cmd
    lfa_slots_valid_name "$_inst" || return 1
    lfa_slots_pid_not_zombie "$_pid" || return 1
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case "$_cmd" in
        *sshd*) ;;
        *) return 1 ;;
    esac
    case "$_cmd" in
        *"/tmp/lfa-ssh/sshd_config"*|*"$_dir"*) return 0 ;;
    esac
    return 1
}

lfa_slots_ssh_start() {  # $1 = instance, $2 = optional lan flag
    local _inst="${1:-}" _lan="${2:-}" _dir _port _cfg _wpid _i _ready=0 _pid _log _flags_str="" _line
    local -a _args=(login) _flags=()
    lfa_slots_valid_name "$_inst" || {
        lfa_slots_error "Invalid instance name for ssh: $_inst"
        return 1
    }
    if ! lfa_slots_ssh_enabled "$_inst"; then
        lfa_slots_ssh_ensure "$_inst" "$_lan" || return 1
    elif [ -n "$_lan" ]; then
        case "$_lan" in
            0|1)
                if { [ "$_lan" = "1" ] && [ "$(lfa_slots_ssh_bind "$_inst")" != "0.0.0.0" ]; } || \
                   { [ "$_lan" = "0" ] && [ "$(lfa_slots_ssh_bind "$_inst")" = "0.0.0.0" ]; }; then
                    lfa_slots_ssh_ensure "$_inst" "$_lan" || return 1
                fi ;;
        esac
    fi
    if _wpid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null)"; then
        return 0
    fi
    if ! lfa_slots_load "$_inst" 2>/dev/null; then
        lfa_slots_load_default "$_inst"
    fi
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    _port="$LFA_SLOT_SSH_PORT"
    _cfg="$_dir/sshd_config"
    _log="$_dir/sshd.log"
    rm -f "$_dir/wrapper.pid" "$_dir/sshd.pid" 2>/dev/null || true
    if (exec 3<>/dev/tcp/127.0.0.1/"$_port") 2>/dev/null; then
        lfa_slots_error "Port $_port for $_inst is already in use by another process."
        return 1
    fi
    : > "$_log" 2>/dev/null || true
    if declare -F pd_login_flags >/dev/null 2>&1; then
        _flags_str="$(pd_login_flags "$_inst" 2>/dev/null || true)"
        while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            read -r -a _flags <<< "$_line"
            _args+=("${_flags[@]}")
        done <<< "$_flags_str"
    fi
    mkdir -p "$(lfa_slots_prefix)/tmp/lfa-ssh" 2>/dev/null || true
    _args+=(--bind "$_dir:/tmp/lfa-ssh" "$_inst" --user root --shared-tmp -- \
        bash -c 'mkdir -p /run/sshd /var/run/sshd 2>/dev/null || true; chmod 0755 /run/sshd /var/run/sshd 2>/dev/null || true; for _sshd in /usr/sbin/sshd /usr/bin/sshd /usr/local/sbin/sshd; do [ -x "$_sshd" ] && exec "$_sshd" -D -e -f /tmp/lfa-ssh/sshd_config; done; echo "lfa ssh: guest sshd binary not found in /usr/sbin, /usr/bin or /usr/local/sbin" >&2; exit 127')
    # Launch proot-distro directly (not through a shell function) so $! is the
    # proot process we track in wrapper.pid and can stop reliably.
    proot-distro "${_args[@]}" > "$_log" 2>&1 &
    _pid=$!
    printf '%s\n' "$_pid" > "$_dir/wrapper.pid" 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 60 ]; do
        kill -0 "$_pid" 2>/dev/null || break
        if (exec 3<>/dev/tcp/127.0.0.1/"$_port") 2>/dev/null; then
            _ready=1
            break
        fi
        sleep 0.2 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    if [ "$_ready" != "1" ]; then
        lfa_slots_error "Guest sshd for $_inst did not start on port $_port."
        tail -n 5 "$_log" 2>/dev/null >&2 || true
        lfa_slots_ssh_stop "$_inst" >/dev/null 2>&1 || true
        rm -f "$_dir/sshd.pid" 2>/dev/null || true
        return 1
    fi
    return 0
}

lfa_slots_ssh_descendants() {  # $1 = pid; print descendant PIDs recursively
    local _p="$1" _kid
    while IFS= read -r _kid; do
        [ -n "$_kid" ] || continue
        printf '%s\n' "$_kid"
        lfa_slots_ssh_descendants "$_kid"
    done < <(pgrep -P "$_p" 2>/dev/null || true)
}

lfa_slots_ssh_stop() {  # $1 = instance; stop only this instance's guest sshd
    local _inst="${1:-}" _dir _pf _pid _i _p
    local -a _tree=()
    lfa_slots_valid_name "$_inst" || return 0
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    _pf="$_dir/wrapper.pid"
    if [ -r "$_pf" ]; then
        # Validate the recorded PID (alive, not a zombie, still this
        # instance's proot/sshd wrapper) before signalling. A stale pidfile
        # can point at a recycled PID belonging to an unrelated process.
        _pid="$(lfa_slots_ssh_running_pid "$_inst" 2>/dev/null || true)"
        if [ -n "$_pid" ]; then
            while IFS= read -r _p; do
                [ -n "$_p" ] && _tree+=("$_p")
            done < <(lfa_slots_ssh_descendants "$_pid")
            if [ "${#_tree[@]}" -gt 0 ]; then
                kill -TERM "${_tree[@]}" 2>/dev/null || true
            fi
            kill -TERM "$_pid" 2>/dev/null || true
            _i=0
            while [ "$_i" -lt 25 ] && lfa_slots_pid_not_zombie "$_pid"; do
                sleep 0.2 2>/dev/null || sleep 1
                _i=$((_i + 1))
            done
            for _p in "${_tree[@]}"; do
                if lfa_slots_pid_not_zombie "$_p"; then
                    kill -KILL "$_p" 2>/dev/null || true
                fi
            done
            if lfa_slots_pid_not_zombie "$_pid"; then
                pkill -9 -P "$_pid" 2>/dev/null || true
                kill -KILL "$_pid" 2>/dev/null || true
            fi
        fi
        rm -f "$_pf" 2>/dev/null || true
    fi
    _pf="$_dir/sshd.pid"
    if [ -r "$_pf" ]; then
        _pid="$(cat "$_pf" 2>/dev/null || true)"
        case "$_pid" in
            ''|*[!0-9]*) ;;
            *)
                if lfa_slots_ssh_is_guest_sshd "$_inst" "$_pid"; then
                    kill -TERM "$_pid" 2>/dev/null || true
                    _i=0
                    while [ "$_i" -lt 5 ] && lfa_slots_pid_not_zombie "$_pid"; do
                        sleep 0.2 2>/dev/null || sleep 1
                        _i=$((_i + 1))
                    done
                    if lfa_slots_pid_not_zombie "$_pid"; then
                        kill -KILL "$_pid" 2>/dev/null || true
                    fi
                fi ;;
        esac
        rm -f "$_pf" 2>/dev/null || true
    fi
    return 0
}

lfa_slots_ssh_disable() {  # $1 = instance; stop and remove guest sshd state
    local _inst="${1:-}" _dir
    lfa_slots_valid_name "$_inst" || return 0
    lfa_slots_ssh_stop "$_inst" 2>/dev/null || true
    _dir="$(lfa_slots_ssh_dir "$_inst")"
    rm -rf "$_dir" 2>/dev/null || true
    return 0
}

lfa_slots_ssh_autostart() {  # $1 = instance; start if enabled (opt-in)
    local _inst="${1:-}"
    lfa_slots_ssh_enabled "$_inst" || return 0
    lfa_slots_ssh_running_pid "$_inst" >/dev/null 2>&1 && return 0
    lfa_slots_ssh_start "$_inst" >/dev/null 2>&1
}
