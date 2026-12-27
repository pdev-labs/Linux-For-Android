#!/bin/bash
# Scratch sessions for `lfa scratch` and `start-linux --scratch`.
#
# A scratch session is a temporary session tree under $PREFIX/tmp/lfa-scratch:
#   home    copy the guest user's home into a temporary directory and bind it
#           over the real home; system changes persist, home changes are
#           discarded on exit.
#   system  copy the whole rootfs into a temporary proot-distro container and
#           run that clone; both home and system changes are discarded.
#   fast    (experimental) hardlink-clone the rootfs and copy-up shared files
#           on write through an LD_PRELOAD shim in the clone.
#
# Every scratch session is isolated from /sdcard, /storage and /mnt by passing
# --isolated to proot-distro.  The tree is removed when the session exits or is
# stopped, unless --keep was requested; stale trees from crashed sessions are
# removed on the next start and by `lfa scratch clean`.

lfa_scratch_error() {
    echo "[!] $*" >&2
}

lfa_scratch_root() {
    printf '%s\n' "${LFA_SCRATCH_ROOT:-$PREFIX/tmp/lfa-scratch}"
}

lfa_scratch_containers_dir() {
    printf '%s\n' "${LFA_SCRATCH_CONTAINERS_DIR:-$PREFIX/var/lib/proot-distro/containers}"
}

lfa_scratch_legacy_dir() {
    printf '%s\n' "${LFA_SCRATCH_LEGACY_DIR:-$PREFIX/var/lib/proot-distro/installed-rootfs}"
}

lfa_scratch_margin_kb() {
    printf '%s\n' "${LFA_SCRATCH_MARGIN_KB:-102400}"
}

lfa_scratch_manifest_path() { # $1=id
    printf '%s/sessions/%s.conf\n' "$(lfa_scratch_root)" "$1"
}

lfa_scratch_rootfs() { # $1=instance
    local _inst="${1:-}" _c _l
    _c="$(lfa_scratch_containers_dir)/$_inst/rootfs"
    if [ -d "$_c" ]; then
        printf '%s\n' "$_c"
        return 0
    fi
    _l="$(lfa_scratch_legacy_dir)/$_inst"
    if [ -d "$_l" ]; then
        printf '%s\n' "$_l"
        return 0
    fi
    return 1
}

lfa_scratch_instances() {
    if declare -F lfa_instances >/dev/null 2>&1; then
        lfa_instances
        return 0
    fi
    local _d _base
    _base="$(lfa_scratch_containers_dir)"
    for _d in "$_base"/*; do
        [ -d "$_d/rootfs" ] && basename "$_d"
    done
    _base="$(lfa_scratch_legacy_dir)"
    for _d in "$_base"/*; do
        [ -d "$_d" ] && basename "$_d"
    done
}

lfa_scratch_user_home() { # $1=rootfs, $2=user
    local _rootfs="$1" _user="$2" _home=""
    if [ -r "$_rootfs/etc/passwd" ]; then
        _home="$(awk -F: -v u="$_user" '$1==u {print $6; exit}' "$_rootfs/etc/passwd" 2>/dev/null || true)"
    fi
    if [ -z "$_home" ]; then
        if [ "$_user" = "root" ]; then _home="/root"; else _home="/home/$_user"; fi
    fi
    printf '%s\n' "$_home"
}

lfa_scratch_size_kb() { # $1=path
    local _n=""
    if [ -e "$1" ]; then
        _n="$(du -sk "$1" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
    fi
    case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
    printf '%s\n' "$_n"
}

lfa_scratch_clone_helper() {
    local _arch _d _dir
    if [ -n "${LFA_SCRATCH_CLONE_HELPER:-}" ]; then
        [ -x "$LFA_SCRATCH_CLONE_HELPER" ] && { printf '%s\n' "$LFA_SCRATCH_CLONE_HELPER"; return 0; }
        return 1
    fi
    case "$(uname -m 2>/dev/null || echo unknown)" in
        aarch64|arm64) _arch="aarch64" ;;
        armv7l|armv8l|arm) _arch="arm" ;;
        x86_64|amd64) _arch="x86_64" ;;
        *) _arch="unknown" ;;
    esac
    _dir="$(dirname "${BASH_SOURCE[0]}")"
    for _d in "$_dir/prebuilt/lfa-scratch-clone-$_arch-bionic" \
              "$PREFIX/bin/lfa-scratch-clone-$_arch-bionic" \
              "$PREFIX/lib/linux-for-android/lib/prebuilt/lfa-scratch-clone-$_arch-bionic"; do
        [ -n "$_d" ] && [ -x "$_d" ] && { printf '%s\n' "$_d"; return 0; }
    done
    return 1
}

lfa_scratch_copyup_source() {
    local _arch _cand _dir
    if [ -n "${LFA_SCRATCH_COPYUP_SO:-}" ]; then
        [ -f "$LFA_SCRATCH_COPYUP_SO" ] && { printf '%s\n' "$LFA_SCRATCH_COPYUP_SO"; return 0; }
        return 1
    fi
    case "$(uname -m 2>/dev/null || echo unknown)" in
        aarch64|arm64) _arch="aarch64" ;;
        armv7l|armv8l|arm) _arch="arm" ;;
        x86_64|amd64) _arch="x86_64" ;;
        *) _arch="unknown" ;;
    esac
    _dir="$(dirname "${BASH_SOURCE[0]}")"
    for _cand in "$_dir/prebuilt/lfa-scratch-copyup-$_arch-glibc.so" \
                 "$PREFIX/bin/lfa-scratch-copyup-$_arch-glibc.so" \
                 "$PREFIX/lib/linux-for-android/lib/prebuilt/lfa-scratch-copyup-$_arch-glibc.so"; do
        [ -n "$_cand" ] && [ -f "$_cand" ] && { printf '%s\n' "$_cand"; return 0; }
    done
    return 1
}

lfa_scratch_install_copyup() { # $1=clone rootfs, $2=shim .so
    local _rootfs="$1" _so="$2" _dst _pre _tmp _nl
    _dst="$_rootfs/usr/local/lib/liblfa-copyup.so"
    _pre="$_rootfs/etc/ld.so.preload"
    _tmp="$_rootfs/etc/.lfa-copyup.preload.$$"
    mkdir -p "$_rootfs/usr/local/lib" "$_rootfs/etc" 2>/dev/null || return 1
    rm -f "$_dst" 2>/dev/null || true
    cp -f "$_so" "$_dst" 2>/dev/null || return 1
    chmod 755 "$_dst" 2>/dev/null || true
    : > "$_tmp" 2>/dev/null || return 1
    if [ -f "$_pre" ]; then
        grep -vF '/usr/local/lib/liblfa-copyup.so' "$_pre" >> "$_tmp" 2>/dev/null || true
        _nl="$(tail -c 1 "$_tmp" 2>/dev/null | wc -l || true)"
        if [ -s "$_tmp" ] && [ "${_nl:-0}" = "0" ]; then
            printf '\n' >> "$_tmp" 2>/dev/null || true
        fi
    fi
    printf '%s\n' '/usr/local/lib/liblfa-copyup.so' >> "$_tmp" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }
    chmod 644 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_pre" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }
    return 0
}

lfa_scratch_clone_rootfs() { # $1=src rootfs, $2=dest rootfs, $3=copy|link
    local _src="$1" _dst="$2" _how="${3:-copy}" _helper
    [ -d "$_src" ] || return 1
    if [ "$_how" = "link" ]; then
        if ! _helper="$(lfa_scratch_clone_helper)"; then
            lfa_scratch_error "Fast scratch clone helper (lfa-scratch-clone) is missing."
            return 1
        fi
        "$_helper" "$_src" "$_dst"
        return $?
    fi
    # A container rootfs can contain empty mode-000 placeholder files and
    # directories (Android mount points and linker config). cp -a/tar cannot
    # read them, so stream the tree with tar, skip those placeholders, and
    # recreate them as-is.
    local _p _rel _mode _mt _i
    local -a _skip_rel=() _skip_mode=() _skip_mt=() _tar_ex=()
    mkdir -p "$_dst" 2>/dev/null || return 1
    if command -v tar >/dev/null 2>&1; then
        while IFS= read -r -d '' _p; do
            _rel="${_p#"$_src"/}"
            [ -n "$_rel" ] || continue
            _skip_rel+=("$_rel")
            _skip_mode+=("$(stat -c '%a' "$_p" 2>/dev/null || echo 0)")
            _skip_mt+=("$(stat -c '%Y' "$_p" 2>/dev/null || true)")
            _tar_ex+=("--exclude=./$_rel")
        done < <(find "$_src" \( \( -type d \( ! -readable -o ! -executable \) \) -o \( ! -type d ! -type l ! -readable \) \) -print0 2>/dev/null)
        if ! ( set -o pipefail; tar -C "$_src" -cf - --anchored ${_tar_ex[@]+"${_tar_ex[@]}"} . 2>/dev/null | tar -C "$_dst" -xpf - 2>/dev/null ); then
            return 1
        fi
        for _i in "${!_skip_rel[@]}"; do
            if [ -d "$_src/${_skip_rel[$_i]}" ]; then
                mkdir -p "$_dst/${_skip_rel[$_i]}" 2>/dev/null || return 1
            else
                mkdir -p "$(dirname "$_dst/${_skip_rel[$_i]}")" 2>/dev/null || return 1
                : > "$_dst/${_skip_rel[$_i]}" 2>/dev/null || return 1
            fi
            chmod "${_skip_mode[$_i]}" "$_dst/${_skip_rel[$_i]}" 2>/dev/null || return 1
            if [ -n "${_skip_mt[$_i]}" ]; then
                touch -d "@${_skip_mt[$_i]}" "$_dst/${_skip_rel[$_i]}" 2>/dev/null || true
            fi
        done
        return 0
    fi
    cp -a "$_src" "$_dst" 2>/dev/null
}

lfa_scratch_check_space() { # $1=need_kb, $2=existing directory
    local _need="${1:-0}" _dir="${2:-}" _avail=""
    mkdir -p "$_dir" 2>/dev/null || true
    _avail="$(df -Pk "$_dir" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
    case "$_avail" in
        ''|*[!0-9]*)
            lfa_scratch_error "Could not read free space for $_dir."
            return 1 ;;
    esac
    if [ "$_avail" -lt "$_need" ]; then
        lfa_scratch_error "Not enough free space for scratch in $_dir: need $((_need / 1024)) MB, have $((_avail / 1024)) MB."
        return 1
    fi
    return 0
}

lfa_scratch_manifest_get() { # $1=file, $2=key
    sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -n 1 || true
}

lfa_scratch_manifest_set() { # $1=id, $2=key, $3=value
    local _f
    _f="$(lfa_scratch_manifest_path "$1")"
    [ -f "$_f" ] || return 1
    if grep -q "^$2=" "$_f" 2>/dev/null; then
        sed -i "s|^$2=.*|$2=$3|" "$_f"
    else
        printf '%s=%s\n' "$2" "$3" >> "$_f"
    fi
}

lfa_scratch_load() { # $1=id; sets LS_* variables from the manifest
    local _f _v
    _f="$(lfa_scratch_manifest_path "$1")"
    [ -r "$_f" ] || return 1
    LS_ID="$1"
    LS_INSTANCE="$(lfa_scratch_manifest_get "$_f" INSTANCE)"
    LS_MODE="$(lfa_scratch_manifest_get "$_f" MODE)"
    LS_TREE="$(lfa_scratch_manifest_get "$_f" TREE)"
    LS_PID="$(lfa_scratch_manifest_get "$_f" PID)"
    LS_KEEP="$(lfa_scratch_manifest_get "$_f" KEEP)"
    LS_CREATED="$(lfa_scratch_manifest_get "$_f" CREATED)"
    [ -n "$LS_KEEP" ] || LS_KEEP=0
    return 0
}

lfa_scratch_pid_alive() { # $1=pid
    case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$1" 2>/dev/null
}

lfa_scratch_active() { # $1=id
    lfa_scratch_load "$1" || return 1
    lfa_scratch_pid_alive "${LS_PID:-}"
}

lfa_scratch_active_for_instance() { # $1=instance; returns 0 if an active session exists
    local _root _m _id
    _root="$(lfa_scratch_root)"
    for _m in "$_root"/sessions/*.conf; do
        [ -f "$_m" ] || continue
        _id="$(basename "$_m" .conf)"
        lfa_scratch_load "$_id" || continue
        [ "${LS_INSTANCE:-}" = "${1:-}" ] || continue
        lfa_scratch_pid_alive "${LS_PID:-}" && return 0
    done
    return 1
}

lfa_scratch_write_manifest() {
    local _f _tmp
    _f="$(lfa_scratch_manifest_path "$LFA_SCRATCH_ID")"
    _tmp="$_f.tmp.$$"
    mkdir -p "$(dirname "$_f")" 2>/dev/null || true
    {
        printf 'ID=%s\n' "$LFA_SCRATCH_ID"
        printf 'INSTANCE=%s\n' "$LFA_SCRATCH_INSTANCE"
        printf 'MODE=%s\n' "$LFA_SCRATCH_MODE"
        printf 'USER=%s\n' "$LFA_SCRATCH_USER"
        printf 'TREE=%s\n' "$LFA_SCRATCH_TREE"
        printf 'CONTAINER=%s\n' "$LFA_SCRATCH_LOGIN_INSTANCE"
        printf 'ROOTFS=%s\n' "$LFA_SCRATCH_ROOTFS"
        printf 'HOME_HOST=%s\n' "${LFA_SCRATCH_HOST_HOME:-}"
        printf 'HOME_GUEST=%s\n' "$LFA_SCRATCH_GUEST_HOME"
        printf 'PID=%s\n' "$LFA_SCRATCH_PID"
        printf 'MONITOR_PID=\n'
        printf 'KEEP=%s\n' "${LFA_SCRATCH_KEEP:-0}"
        printf 'CREATED=%s\n' "$LFA_SCRATCH_CREATED"
        printf 'PRELOAD=%s\n' "${LFA_SCRATCH_PRELOAD_GUEST:-}"
    } > "$_tmp" && mv -f "$_tmp" "$_f"
}

lfa_scratch_destroy() { # $1=id, $2=force (1 removes even --keep)
    local _id="$1" _force="${2:-0}" _f _tree _keep
    _f="$(lfa_scratch_manifest_path "$_id")"
    [ -f "$_f" ] || return 0
    lfa_scratch_load "$_id" || return 1
    _tree="${LS_TREE:-}"
    _keep="${LS_KEEP:-0}"
    if [ "$_keep" = "1" ] && [ "$_force" != "1" ]; then
        echo "Scratch session $_id kept at ${_tree:-unknown}."
        return 0
    fi
    if [ -n "$_tree" ] && [ -e "$_tree" ]; then
        rm -rf -- "$_tree" 2>/dev/null || true
        if [ -e "$_tree" ]; then
            chmod -R u+rwX "$_tree" 2>/dev/null || true
            rm -rf -- "$_tree" 2>/dev/null || true
        fi
        if [ -e "$_tree" ]; then
            lfa_scratch_error "Could not remove scratch tree $_tree."
            return 1
        fi
    fi
    rm -f "$_f" 2>/dev/null || true
    echo "Scratch session $_id removed."
    return 0
}

lfa_scratch_clean_stale() {
    local _root _sessions _m _id _d _cid
    _root="$(lfa_scratch_root)"
    _sessions="$_root/sessions"
    if [ -d "$_sessions" ]; then
        for _m in "$_sessions"/*.conf; do
            [ -f "$_m" ] || continue
            _id="$(basename "$_m" .conf)"
            if lfa_scratch_active "$_id"; then
                continue
            fi
            lfa_scratch_load "$_id" || continue
            # A kept tree survives automatic cleanup until `lfa scratch clean`.
            [ "${LS_KEEP:-0}" = "1" ] && continue
            # The recorded launcher PID may be gone while its proot/vnc child
            # still holds the tree. Sweep anything tied to the tree first.
            lfa_scratch_kill_pid "${LS_PID:-}" "${LS_TREE:-}" "${LS_INSTANCE:-}" || true
            lfa_scratch_destroy "$_id" 1 >/dev/null 2>&1 || true
        done
    fi
    # Orphan trees left by an interrupted copy (manifest not yet written).
    if [ -d "$_root/trees" ]; then
        for _d in "$_root"/trees/*; do
            [ -e "$_d" ] || continue
            _id="$(basename "$_d")"
            [ -f "$_sessions/$_id.conf" ] || rm -rf -- "$_d" 2>/dev/null || true
        done
    fi
    # Orphan system clones carry our marker file.
    for _d in "$(lfa_scratch_containers_dir)"/lfa-scratch-*; do
        [ -d "$_d" ] || continue
        [ -f "$_d/.lfa-scratch" ] || continue
        _cid="$(basename "$_d")"
        _id="${_cid#lfa-scratch-}"
        [ -f "$_sessions/$_id.conf" ] || rm -rf -- "$_d" 2>/dev/null || true
    done
    return 0
}

lfa_scratch_prepare() { # $1=instance, $2=user, $3=mode (home|system|fast), $4=keep (0|1)
    local _inst="${1:-}" _user="${2:-}" _mode="${3:-home}" _keep="${4:-0}"
    local _root _base_rootfs _guest_home _src_home _id _tree _parent _need _size _base_dir _login _rootfs _meta _copyup="" _helper=""
    case "$_mode" in
        home|system|fast) ;;
        *) lfa_scratch_error "Unknown scratch mode: $_mode"; return 2 ;;
    esac
    if [ -z "$_inst" ]; then
        lfa_scratch_error "No distribution instance given."
        return 1
    fi
    if ! _base_rootfs="$(lfa_scratch_rootfs "$_inst")"; then
        lfa_scratch_error "Rootfs missing for $_inst."
        return 1
    fi
    if [ -z "$_user" ]; then
        _user="user"
    fi
    _guest_home="$(lfa_scratch_user_home "$_base_rootfs" "$_user")"
    _root="$(lfa_scratch_root)"
    if ! mkdir -p "$_root/sessions" "$_root/trees" 2>/dev/null; then
        lfa_scratch_error "Could not create scratch directory $_root."
        return 1
    fi
    lfa_scratch_clean_stale
    _id="s$(date +%s 2>/dev/null || echo 0)-$$-$RANDOM"
    while [ -e "$_root/sessions/$_id.conf" ]; do
        _id="${_id}x"
    done

    if [ "$_mode" = "home" ]; then
        _src_home="${_base_rootfs}${_guest_home}"
        _tree="$_root/trees/$_id"
        _parent="$_root/trees"
        _size="$(lfa_scratch_size_kb "$_src_home")"
        _need=$((_size + $(lfa_scratch_margin_kb)))
        if ! lfa_scratch_check_space "$_need" "$_parent"; then
            return 1
        fi
        mkdir -p "$_tree/home" 2>/dev/null || {
            lfa_scratch_error "Could not create scratch home $_tree/home."
            return 1
        }
        if [ -d "$_src_home" ]; then
            if ! cp -a "$_src_home/." "$_tree/home/" 2>/dev/null; then
                rm -rf -- "$_tree" 2>/dev/null || true
                lfa_scratch_error "Could not copy home from $_src_home."
                return 1
            fi
        fi
        _login="$_inst"
        _rootfs="$_base_rootfs"
        LFA_SCRATCH_BIND=(--isolated --bind "$_tree/home:$_guest_home")
    else
        _tree="$(lfa_scratch_containers_dir)/lfa-scratch-$_id"
        _parent="$(lfa_scratch_containers_dir)"
        mkdir -p "$_parent" 2>/dev/null || {
            lfa_scratch_error "Could not create $_parent."
            return 1
        }
        if [ "$_mode" = "fast" ]; then
            if ! _copyup="$(lfa_scratch_copyup_source)"; then
                lfa_scratch_error "Fast scratch mode needs the copy-up shim (lfa-scratch-copyup) for this architecture; use --scratch=system."
                return 1
            fi
            if ! _helper="$(lfa_scratch_clone_helper)"; then
                lfa_scratch_error "Fast scratch clone helper (lfa-scratch-clone) is missing; use --scratch=system."
                return 1
            fi
            if ! "$_helper" --probe "$_parent" >/dev/null; then
                lfa_scratch_error "Fast scratch mode requires working hardlinks in $_parent; use --scratch=system."
                return 1
            fi
            # Hardlinks share data blocks, so the clone needs mainly directory
            # metadata space; copy-ups consume space later as files change.
            _need="$(lfa_scratch_margin_kb)"
        else
            _size="$(lfa_scratch_size_kb "$_base_rootfs")"
            _need=$((_size + $(lfa_scratch_margin_kb)))
        fi
        if ! lfa_scratch_check_space "$_need" "$_parent"; then
            return 1
        fi
        if ! mkdir -p "$_tree" 2>/dev/null; then
            lfa_scratch_error "Could not create scratch container $_tree."
            return 1
        fi
        printf 'lfa scratch %s\n' "$_id" > "$_tree/.lfa-scratch" 2>/dev/null || true
        if [ "$_mode" = "fast" ]; then
            if ! lfa_scratch_clone_rootfs "$_base_rootfs" "$_tree/rootfs" link; then
                rm -rf -- "$_tree" 2>/dev/null || true
                lfa_scratch_error "Could not hardlink-clone rootfs into $_tree/rootfs."
                return 1
            fi
            if ! lfa_scratch_install_copyup "$_tree/rootfs" "$_copyup"; then
                rm -rf -- "$_tree" 2>/dev/null || true
                lfa_scratch_error "Could not install the fast copy-up shim into the clone."
                return 1
            fi
        elif ! lfa_scratch_clone_rootfs "$_base_rootfs" "$_tree/rootfs"; then
            rm -rf -- "$_tree" 2>/dev/null || true
            lfa_scratch_error "Could not clone rootfs into $_tree/rootfs."
            return 1
        fi
        _base_dir="$(dirname "$_base_rootfs")"
        for _meta in manifest.json shm sysdata; do
            if [ -e "$_base_dir/$_meta" ]; then
                cp -a "$_base_dir/$_meta" "$_tree/$_meta" 2>/dev/null || true
            fi
        done
        _login="lfa-scratch-$_id"
        _rootfs="$_tree/rootfs"
        # shellcheck disable=SC2034  # consumed by the launcher template
        LFA_SCRATCH_BIND=(--isolated)
    fi

    LFA_SCRATCH_ID="$_id"
    LFA_SCRATCH_INSTANCE="$_inst"
    LFA_SCRATCH_MODE="$_mode"
    LFA_SCRATCH_USER="$_user"
    LFA_SCRATCH_TREE="$_tree"
    LFA_SCRATCH_LOGIN_INSTANCE="$_login"
    LFA_SCRATCH_ROOTFS="$_rootfs"
    LFA_SCRATCH_GUEST_HOME="$_guest_home"
    if [ "$_mode" = "home" ]; then
        LFA_SCRATCH_HOST_HOME="$_tree/home"
    else
        LFA_SCRATCH_HOST_HOME="$_rootfs$_guest_home"
    fi
    LFA_SCRATCH_PID="$$"
    LFA_SCRATCH_KEEP="$_keep"
    LFA_SCRATCH_CREATED="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo unknown)"
    LFA_SCRATCH_PRELOAD_GUEST=""
    [ "$_mode" = "fast" ] && LFA_SCRATCH_PRELOAD_GUEST="/usr/local/lib/liblfa-copyup.so"
    if ! lfa_scratch_write_manifest; then
        lfa_scratch_error "Could not write the scratch manifest."
        rm -rf -- "$_tree" 2>/dev/null || true
        return 1
    fi
    echo "Scratch session $LFA_SCRATCH_ID ($LFA_SCRATCH_MODE) ready for $_inst."
    echo "  tree:    $_tree"
    if [ "$_keep" = "1" ]; then
        echo "  keep:    tree will stay after exit until lfa scratch clean"
    fi
    return 0
}

lfa_scratch_cleanup_current() {
    local _id="${LFA_SCRATCH_ID:-}"
    [ -n "$_id" ] || return 0
    [ "${LFA_SCRATCH_OWNER:-shell}" = "monitor" ] && return 0
    LFA_SCRATCH_ID=""
    lfa_scratch_destroy "$_id" 0 || true
}

lfa_scratch_shell_exit() {
    local _rc=$?
    lfa_scratch_cleanup_current
    exit "$_rc"
}

lfa_scratch_monitor() { # $1=id, $2=session pid
    local _id="$1" _pid="$2" _tree="" _inst=""
    while lfa_scratch_pid_alive "$_pid"; do
        sleep 1
    done
    if lfa_scratch_load "$_id"; then
        _tree="${LS_TREE:-}"
        _inst="${LS_INSTANCE:-}"
    fi
    lfa_scratch_kill_pid "$_pid" "$_tree" "$_inst" || true
    lfa_scratch_destroy "$_id" 0 >/dev/null 2>&1 || true
}

lfa_scratch_detach_monitor() { # $1=session pid; called by start-linux after launching desktop
    local _pid="${1:-}" _monpid
    if [ -z "${LFA_SCRATCH_ID:-}" ] || [ -z "$_pid" ]; then
        return 0
    fi
    lfa_scratch_manifest_set "$LFA_SCRATCH_ID" PID "$_pid" 2>/dev/null || true
    ( lfa_scratch_monitor "$LFA_SCRATCH_ID" "$_pid" ) >/dev/null 2>&1 &
    _monpid=$!
    lfa_scratch_manifest_set "$LFA_SCRATCH_ID" MONITOR_PID "$_monpid" 2>/dev/null || true
    LFA_SCRATCH_OWNER="monitor"
    trap - EXIT INT TERM HUP
    LFA_SCRATCH_ID=""
}

lfa_scratch_kill_pid() { # $1=pid, $2=optional tree, $3=optional instance; graceful then force
    local _pid="${1:-}" _tree="${2:-}" _inst="${3:-}" _i _cmd _p _cwd
    local _disp="" _dnum="" _vpidfile _vpid=""
    local -a _targets=()
    _sk_add_target() {
        local _n="$1" _t
        case "$_n" in ''|*[!0-9]*) return 0 ;; esac
        [ "$_n" = "$$" ] && return 0
        for _t in "${_targets[@]}"; do
            [ "$_t" = "$_n" ] && return 0
        done
        _targets+=("$_n")
    }

    # The recorded PID is the launcher/shell for the session. Include it only
    # when its command line is something we launched (the tests use a fake
    # sleep process carrying a matching argv marker).
    if lfa_scratch_pid_alive "$_pid"; then
        _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
        case "$_cmd" in
            *start-linux*|*terminal-linux*|*lfa-scratch*|*proot*|*"lfa scratch"*)
                _sk_add_target "$_pid" ;;
        esac
    fi

    # Also find proot/guest processes still tied to this session's tree path.
    # The proot bind/rootfs arguments contain the tree even after the launcher
    # exited (e.g. after a desktop session daemonised).
    if [ -n "$_tree" ]; then
        for _p in /proc/[0-9]*; do
            _p="${_p#/proc/}"
            [ "$_p" = "$$" ] && continue
            if [ -r "/proc/$_p/cmdline" ]; then
                _cmd="$(tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null || true)"
                case " $_cmd " in
                    *" $_tree/"*|*" $_tree "*)
                        _sk_add_target "$_p"; continue ;;
                esac
            fi
            _cwd="$(readlink "/proc/$_p/cwd" 2>/dev/null || true)"
            case "$_cwd" in
                "$_tree"|"$_tree"/*) _sk_add_target "$_p" ;;
            esac
        done
    fi

    # Include descendants (proot's sleep child, launcher subshells).
    local _q _cur _k
    _q="${_targets[*]:-}"
    while [ -n "$_q" ]; do
        set -- $_q
        _cur="$1"; shift
        _q="$*"
        for _k in $(pgrep -P "$_cur" 2>/dev/null || true); do
            _sk_add_target "$_k"
            _q="$_q $_k"
        done
    done

    local _had_targets=0
    [ "${#_targets[@]}" -gt 0 ] && _had_targets=1
    if [ "${#_targets[@]}" -gt 0 ]; then
        kill -TERM "${_targets[@]}" 2>/dev/null || true
        _i=0
        while [ "$_i" -lt 20 ]; do
            local _alive=0
            for _p in "${_targets[@]}"; do
                kill -0 "$_p" 2>/dev/null && _alive=1
            done
            [ "$_alive" = "0" ] && break
            sleep 0.1
            _i=$((_i + 1))
        done
        for _p in "${_targets[@]}"; do
            kill -KILL "$_p" 2>/dev/null || true
        done
        sleep 0.1
    fi

    # A VNC session daemonises Xtigervnc/vncserver out of the proot wrapper,
    # so killing the wrapper/PID tree alone leaves them serving the display.
    if [ -n "$_inst" ]; then
        _vpidfile="$PREFIX/tmp/lfa-vnc-$_inst.pid"
        if [ -r "$_vpidfile" ]; then
            _vpid="$(cat "$_vpidfile" 2>/dev/null || true)"
        fi
        if [ -n "$_vpid" ] && [ "$_vpid" = "$_pid" ]; then
            rm -f "$_vpidfile" 2>/dev/null || true
            if declare -F lfa_slots_load >/dev/null 2>&1; then
                _disp="$( ( lfa_slots_load "$_inst" >/dev/null 2>&1 && printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) || printf ':1\n' )"
            else
                _disp=":1"
            fi
            _dnum="${_disp#:}"
            if declare -F lfa_stop_vnc_display >/dev/null 2>&1; then
                lfa_stop_vnc_display "$_dnum" >/dev/null 2>&1 || true
            else
                pkill -f "^/usr/bin/Xvnc ${_disp}( |\$)" 2>/dev/null || true
                pkill -f "^/usr/bin/Xtigervnc ${_disp}( |\$)" 2>/dev/null || true
                pkill -f "^/usr/bin/vncserver ${_disp}( |\$)" 2>/dev/null || true
                pkill -f "^/usr/bin/perl /usr/bin/vncserver ${_disp}( |\$)" 2>/dev/null || true
            fi
            if declare -F lfa_clear_stale_display >/dev/null 2>&1; then
                lfa_clear_stale_display "$_dnum" 2>/dev/null || true
            fi
        fi
        # Termux:X11 (x11 scratch): stop the instance's display server if it
        # still runs; the guest desktop exits when its X connection closes.
        if [ "$_had_targets" = "1" ] && [ -z "$_vpid" ] && declare -F lfa_slots_load >/dev/null 2>&1; then
            _disp="$( ( lfa_slots_load "$_inst" >/dev/null 2>&1 && printf '%s\n' "${LFA_SLOT_DISPLAY:-:1}" ) || true )"
            if [ -n "$_disp" ]; then
                for _p in $(pgrep -f "^termux-x11 .* ${_disp}( |\$)" 2>/dev/null || true); do
                    kill -TERM "$_p" 2>/dev/null || true
                done
                sleep 0.2
                for _p in $(pgrep -f "^termux-x11 .* ${_disp}( |\$)" 2>/dev/null || true); do
                    kill -KILL "$_p" 2>/dev/null || true
                done
                if declare -F lfa_clear_stale_display >/dev/null 2>&1; then
                    lfa_clear_stale_display "${_disp#:}" 2>/dev/null || true
                fi
            fi
        fi
    fi
}

lfa_scratch_stop_instance() { # $1=instance; stop active scratch sessions for a stop-linux call
    local _inst="${1:-}" _root _m _id _tree _pid
    _root="$(lfa_scratch_root)"
    for _m in "$_root"/sessions/*.conf; do
        [ -f "$_m" ] || continue
        _id="$(basename "$_m" .conf)"
        lfa_scratch_load "$_id" || continue
        [ "${LS_INSTANCE:-}" = "$_inst" ] || continue
        _pid="${LS_PID:-}"
        _tree="${LS_TREE:-}"
        lfa_scratch_kill_pid "$_pid" "$_tree" "$_inst" || true
        lfa_scratch_destroy "$_id" 0 || true
    done
}

lfa_scratch_json_escape() {
    local _s="${1:-}"
    _s="${_s//\\/\\\\}"
    _s="${_s//\"/\\\"}"
    _s="${_s//$'\t'/ }"
    _s="${_s//$'\r'/ }"
    _s="${_s//$'\n'/ }"
    printf '%s' "$_s"
}

lfa_scratch_usage() {
    cat <<'SCRATCHHELP'
Usage: lfa scratch <command> [options]

  start [--mode home|system|fast] [-i NAME] [--keep]
        [--x11|--vnc|--restart] [--no-notice]
        Start a scratch desktop session through start-linux.
  list [-i NAME] [--json]
        List active, kept, and stale scratch sessions.
  clean [--all] [--force] [--json]
        Remove inactive stale/kept sessions. --force also stops and removes
        active sessions.
  help | -h | --help
        Show this help.

Modes:
  home    Fast: temporary copy of the guest home; system changes persist.
  system  Safe: full rootfs clone in a temporary proot-distro container;
          both home and system changes are discarded.
  fast    Experimental hardlink clone + LD_PRELOAD copy-up shim (glibc aarch64/x86_64).

Scratch sessions are isolated from /sdcard, /storage and /mnt.  Trees are
removed on exit, logout, Ctrl-C, or stop-linux, unless --keep is given.  Stale
trees from crashed sessions are cleaned on the next scratch start.  Use
`lfa scratch start --mode system --keep` when you want to inspect a tree; it
remains until `lfa scratch clean`.
SCRATCHHELP
}

lfa_scratch_cmd() {
    local _sub="${1:-list}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        help|-h|--help|h) lfa_scratch_usage; return 0 ;;
        ls|l) _sub="list" ;;
        st|start) _sub="start" ;;
        clean|rm|prune) _sub="clean" ;;
        list) ;;
        *) lfa_scratch_error "Unknown scratch command: $_sub"; lfa_scratch_usage >&2; return 2 ;;
    esac

    case "$_sub" in
        start)
            local _mode="home" _inst="" _keep=0 _rest=()
            while [ $# -gt 0 ]; do
                case "$1" in
                    --mode)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        _mode="$2"; shift 2 ;;
                    --mode=*) _mode="${1#*=}"; shift ;;
                    -i|--instance)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        _inst="$2"; shift 2 ;;
                    --keep) _keep=1; shift ;;
                    -b|--backend|--server)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        _rest+=("$1" "$2"); shift 2 ;;
                    --x11|--vnc|--restart|--no-notice) _rest+=("$1"); shift ;;
                    -h|--help) lfa_scratch_usage; return 0 ;;
                    *) lfa_scratch_error "Unknown scratch start option: $1"; return 2 ;;
                esac
            done
            case "$_mode" in
                home|system|fast) ;;
                *) lfa_scratch_error "Scratch mode must be home, system, or fast."; return 2 ;;
            esac
            local -a _sargs=(--desktop)
            [ -n "$_inst" ] && _sargs+=(-i "$_inst")
            if [ "$_mode" = "system" ]; then
                _sargs+=(--scratch=system)
            elif [ "$_mode" = "fast" ]; then
                _sargs+=(--scratch=system --fast)
            else
                _sargs+=(--scratch)
            fi
            [ "$_keep" = "1" ] && _sargs+=(--keep)
            if [ "${#_rest[@]}" -gt 0 ]; then
                _sargs+=("${_rest[@]}")
            fi
            if [ -x "$PREFIX/bin/start-linux" ]; then
                exec "$PREFIX/bin/start-linux" "${_sargs[@]}"
            fi
            lfa_scratch_error "start-linux is missing; run: lfa fix -i ${_inst:-NAME}"
            return 1
            ;;
        list)
            local _filter="" _json=0 _root _m _id _active _state _n=0 _first=1 _size
            while [ $# -gt 0 ]; do
                case "$1" in
                    -i|--instance)
                        [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                        _filter="$2"; shift 2 ;;
                    --json|-j) _json=1; shift ;;
                    -h|--help) lfa_scratch_usage; return 0 ;;
                    *) lfa_scratch_error "Unknown scratch list option: $1"; return 2 ;;
                esac
            done
            _root="$(lfa_scratch_root)"
            if [ "$_json" = "1" ]; then
                printf '['
            else
                echo "Scratch sessions:"
            fi
            for _m in "$_root"/sessions/*.conf; do
                [ -f "$_m" ] || continue
                _id="$(basename "$_m" .conf)"
                lfa_scratch_load "$_id" || continue
                [ -z "$_filter" ] || [ "${LS_INSTANCE:-}" = "$_filter" ] || continue
                _active=0
                lfa_scratch_pid_alive "${LS_PID:-}" && _active=1
                if [ "$_active" = "1" ]; then
                    _state="active"
                elif [ "${LS_KEEP:-0}" = "1" ]; then
                    _state="kept"
                else
                    _state="stale"
                fi
                _size=""
                [ -e "${LS_TREE:-}" ] && _size="$(du -sh "${LS_TREE}" 2>/dev/null | awk '{print $1}' || true)"
                _n=$((_n + 1))
                if [ "$_json" = "1" ]; then
                    [ "$_first" = "1" ] || printf ','
                    _first=0
                    printf '{"id":"%s","mode":"%s","instance":"%s","state":"%s","active":%s,"kept":%s,"pid":%s,"tree":"%s","size":"%s","created":"%s"}' \
                        "$(lfa_scratch_json_escape "${LS_ID:-$_id}")" \
                        "$(lfa_scratch_json_escape "${LS_MODE:-}")" \
                        "$(lfa_scratch_json_escape "${LS_INSTANCE:-}")" \
                        "$_state" \
                        "$([ "$_active" = "1" ] && echo true || echo false)" \
                        "$([ "${LS_KEEP:-0}" = "1" ] && echo true || echo false)" \
                        "${LS_PID:-0}" \
                        "$(lfa_scratch_json_escape "${LS_TREE:-}")" \
                        "$(lfa_scratch_json_escape "$_size")" \
                        "$(lfa_scratch_json_escape "${LS_CREATED:-}")"
                else
                    printf '  %-24s %-7s %-14s %-7s pid=%s %s %s\n' \
                        "${LS_ID:-$_id}" "${LS_MODE:-}" "${LS_INSTANCE:-}" "$_state" \
                        "${LS_PID:-0}" "${_size:-?}" "${LS_TREE:-}"
                fi
            done
            if [ "$_json" = "1" ]; then
                printf ']\n'
            elif [ "$_n" = "0" ]; then
                echo "  (none)"
            fi
            ;;
        clean)
            local _all=0 _force=0 _json=0 _root _m _id _active _removed=0 _first=1 _out
            while [ $# -gt 0 ]; do
                case "$1" in
                    --all) _all=1; _force=1; shift ;;
                    --force|-f) _force=1; shift ;;
                    --json|-j) _json=1; shift ;;
                    -h|--help) lfa_scratch_usage; return 0 ;;
                    *) lfa_scratch_error "Unknown scratch clean option: $1"; return 2 ;;
                esac
            done
            _root="$(lfa_scratch_root)"
            [ "$_json" = "1" ] && printf '{'
            for _m in "$_root"/sessions/*.conf; do
                [ -f "$_m" ] || continue
                _id="$(basename "$_m" .conf)"
                lfa_scratch_load "$_id" || continue
                _active=0
                lfa_scratch_pid_alive "${LS_PID:-}" && _active=1
                if [ "$_active" = "1" ] && [ "$_force" != "1" ]; then
                    [ "$_json" = "0" ] && echo "Skipping active scratch session $_id (use --force to stop and remove)."
                    continue
                fi
                if [ "$_force" = "1" ]; then
                    lfa_scratch_kill_pid "${LS_PID:-}" "${LS_TREE:-}" "${LS_INSTANCE:-}"
                fi
                _out="$(lfa_scratch_destroy "$_id" 1 2>&1)" || {
                    lfa_scratch_error "$_out"
                    return 1
                }
                _removed=$((_removed + 1))
                if [ "$_json" = "1" ]; then
                    [ "$_first" = "1" ] || printf ','
                    _first=0
                    printf '"%s":"removed"' "$(lfa_scratch_json_escape "$_id")"
                else
                    echo "$_out"
                fi
            done
            # Clean orphan trees/clones too.
            lfa_scratch_clean_stale
            if [ "$_json" = "1" ]; then
                printf '}\n'
            elif [ "$_removed" = "0" ]; then
                echo "No stale scratch sessions to clean."
            fi
            ;;
    esac
}
