#!/bin/bash
# Cross-distro file sharing for Linux for Android.
#
# A single shared folder (default ~/lfa-shared) is mounted at /shared in
# every guest, and every *other* installed instance's root filesystem is
# mounted read-write at /distros/<name>. A file therefore only has to be
# stored once: it is visible from every distro, without copying it.
#
# Sharing is opt-in. `lfa share on` writes share.conf and the mounts appear
# on the next login (new terminal, or a restarted desktop). Nothing here
# touches a running session.
#
# proot has no read-only bind flag, so /distros/<name> is read-write. Writing
# to another distro's /etc really does change that distro; the docs say so.

# Keep this beside setup.conf and the other LFA state. Do not honour
# XDG_CONFIG_HOME here: the launchers, docs, and `lfa share status` all name
# ~/.config/linux-for-android/share.conf, and a split config made the CLI
# write one file while the launchers read another.
LFA_SHARE_CONF="${LFA_SHARE_CONF:-$HOME/.config/linux-for-android/share.conf}"
LFA_SHARE_DIR="${LFA_SHARE_DIR:-$HOME/lfa-shared}"

lfa_share_defaults() {
    SHARE_ENABLED=0
    SHARE_DISTROS=1
}

lfa_share_load() {
    lfa_share_defaults
    if [ -r "$LFA_SHARE_CONF" ]; then
        # shellcheck disable=SC1090  # path is computed above
        . "$LFA_SHARE_CONF" 2>/dev/null || true
    fi
    case "${SHARE_ENABLED:-0}" in
        1|on|yes|true|enabled) SHARE_ENABLED=1 ;;
        *) SHARE_ENABLED=0 ;;
    esac
    case "${SHARE_DISTROS:-1}" in
        0|off|no|false|disabled) SHARE_DISTROS=0 ;;
        *) SHARE_DISTROS=1 ;;
    esac
}

lfa_share_save() {
    local _dir _tmp
    _dir="$(dirname "$LFA_SHARE_CONF")"
    mkdir -p "$_dir" 2>/dev/null || {
        echo "[!] Could not create $_dir." >&2
        return 1
    }
    _tmp="$LFA_SHARE_CONF.$$"
    {
        echo "# Linux for Android cross-distro sharing. Keep this file 0600."
        echo "SHARE_ENABLED=\"$SHARE_ENABLED\""
        echo "SHARE_DISTROS=\"$SHARE_DISTROS\""
    } > "$_tmp" || return 1
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$LFA_SHARE_CONF" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        echo "[!] Could not write $LFA_SHARE_CONF." >&2
        return 1
    }
}

# proot-distro layout: v4+ uses containers/<name>/rootfs, v3 and the frozen
# repos use installed-rootfs/<name>. lfa-lib.sh provides these on a normal
# install; the fallbacks keep this module usable on its own (and in tests).
lfa_share_instances() {
    if declare -F lfa_instances >/dev/null 2>&1; then
        lfa_instances
        return 0
    fi
    local _base="${PD_BASE:-${PREFIX:-}/var/lib/proot-distro}" _d
    {
        if [ -d "$_base/containers" ]; then
            for _d in "$_base/containers"/*; do
                [ -d "$_d" ] && basename "$_d"
            done
        fi
        if [ -d "$_base/installed-rootfs" ]; then
            for _d in "$_base/installed-rootfs"/*; do
                [ -d "$_d" ] && basename "$_d"
            done
        fi
    } | awk '!seen[$0]++'
}

lfa_share_rootfs() {
    if declare -F lfa_rootfs >/dev/null 2>&1; then
        lfa_rootfs "$1"
        return 0
    fi
    local _base="${PD_BASE:-${PREFIX:-}/var/lib/proot-distro}"
    if [ -d "$_base/containers/$1/rootfs" ]; then
        printf '%s\n' "$_base/containers/$1/rootfs"
    else
        printf '%s\n' "$_base/installed-rootfs/$1"
    fi
}

lfa_share_is_instance() {
    [ -n "${1:-}" ] || return 1
    case "$1" in
        *:*|*/*|.*) return 1 ;;
    esac
    lfa_share_instances | grep -Fxq -- "$1"
}

# Print proot-distro login arguments for one guest. $1 = instance being
# entered; that instance is never mounted into itself.
lfa_share_args() {
    local _current="${1:-}" _root _inst _src _dst
    lfa_share_load
    [ "$SHARE_ENABLED" = "1" ] || return 0
    [ -n "$_current" ] || return 0
    _root="$(lfa_share_rootfs "$_current" 2>/dev/null || true)"
    [ -n "$_root" ] && [ -d "$_root" ] || return 0

    mkdir -p "$LFA_SHARE_DIR" 2>/dev/null || true
    mkdir -p "$_root/shared" 2>/dev/null || true
    printf '%s\n' "--bind" "$LFA_SHARE_DIR:/shared"

    [ "$SHARE_DISTROS" = "1" ] || return 0
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        [ "$_inst" = "$_current" ] && continue
        case "$_inst" in
            *:*|*/*|.*) continue ;;
        esac
        _src="$(lfa_share_rootfs "$_inst" 2>/dev/null || true)"
        [ -n "$_src" ] && [ -d "$_src" ] || continue
        _dst="/distros/$_inst"
        mkdir -p "$_root$_dst" 2>/dev/null || true
        printf '%s\n' "--bind" "$_src:$_dst"
    done < <(lfa_share_instances)
}

# File managers only look in $HOME, so add a Shared shortcut inside each
# guest home (never replace a real directory). Removed again on `off`.
lfa_share_sync_links() {
    lfa_share_load
    local _inst _root _home
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_share_rootfs "$_inst" 2>/dev/null || true)"
        [ -n "$_root" ] && [ -d "$_root" ] || continue
        for _home in "$_root"/home/* "$_root/root"; do
            [ -d "$_home" ] || continue
            if [ "$SHARE_ENABLED" = "1" ]; then
                if [ -L "$_home/Shared" ]; then
                    ln -sfn /shared "$_home/Shared" 2>/dev/null || true
                elif [ ! -e "$_home/Shared" ]; then
                    ln -s /shared "$_home/Shared" 2>/dev/null || true
                fi
            elif [ -L "$_home/Shared" ] && \
                 [ "$(readlink "$_home/Shared" 2>/dev/null || true)" = "/shared" ]; then
                rm -f "$_home/Shared" 2>/dev/null || true
            fi
        done
    done < <(lfa_share_instances)
}

lfa_share_on() {
    lfa_share_load
    SHARE_ENABLED=1
    if ! mkdir -p "$LFA_SHARE_DIR" 2>/dev/null; then
        echo "[!] Could not create $LFA_SHARE_DIR." >&2
        return 1
    fi
    lfa_share_save || return 1
    lfa_share_sync_links
    echo "[*] Sharing is on."
    echo "    Shared folder: $LFA_SHARE_DIR -> /shared"
    if [ "$SHARE_DISTROS" = "1" ]; then
        echo "    Other distros: /distros/<name>"
    fi
    echo "    Open a new terminal, or restart the desktop, to apply:"
    echo "      lfa shell"
    echo "      lfa start --desktop -i <name> --restart"
}

lfa_share_off() {
    lfa_share_load
    SHARE_ENABLED=0
    lfa_share_save || return 1
    lfa_share_sync_links
    echo "[*] Sharing is off."
    echo "    New sessions will not mount /shared or /distros."
    echo "    Files in $LFA_SHARE_DIR are kept."
}

lfa_share_distros() {
    lfa_share_load
    case "${1:-status}" in
        on|enable|1)
            SHARE_DISTROS=1
            lfa_share_save || return 1
            echo "[*] Other distributions will appear under /distros/." ;;
        off|disable|0)
            SHARE_DISTROS=0
            lfa_share_save || return 1
            echo "[*] Only /shared is mounted; /distros/ is disabled." ;;
        st|status|"")
            if [ "$SHARE_DISTROS" = "1" ]; then
                echo "distros: on  (/distros/<name>)"
            else
                echo "distros: off"
            fi ;;
        *) echo "Usage: lfa share distros on|off|status" >&2; return 2 ;;
    esac
}

lfa_share_status() {
    lfa_share_load
    local _n=0 _inst
    while IFS= read -r _inst; do
        [ -n "$_inst" ] && _n=$((_n + 1))
    done < <(lfa_share_instances)
    echo "File sharing between distros"
    if [ "$SHARE_ENABLED" = "1" ]; then
        echo "  state:    on"
    else
        echo "  state:    off (run: lfa share on)"
    fi
    if [ -d "$LFA_SHARE_DIR" ]; then
        echo "  shared:   $LFA_SHARE_DIR -> /shared"
    else
        echo "  shared:   $LFA_SHARE_DIR (not created yet)"
    fi
    if [ "$SHARE_DISTROS" = "1" ]; then
        echo "  distros:  on  (/distros/<name>, $_n installed)"
    else
        echo "  distros:  off"
    fi
    echo "  config:   $LFA_SHARE_CONF"
    if [ "$SHARE_ENABLED" = "1" ]; then
        echo "  Mounts apply to new sessions; restart a running desktop."
    else
        echo "  Nothing is mounted. Enable with: lfa share on"
    fi
}

lfa_share_list() {
    lfa_share_load
    local _inst _root _other=0 _sizes=0
    [ "${1:-}" = "--size" ] && _sizes=1
    echo "Shared folder:"
    if [ -d "$LFA_SHARE_DIR" ]; then
        echo "  $LFA_SHARE_DIR  ->  /shared"
    else
        echo "  $LFA_SHARE_DIR  (not created)"
    fi
    echo "Distributions:"
    while IFS= read -r _inst; do
        [ -n "$_inst" ] || continue
        _root="$(lfa_share_rootfs "$_inst" 2>/dev/null || true)"
        if [ -d "$_root" ]; then
            _other=$((_other + 1))
            if [ "$_sizes" = "1" ]; then
                printf '  %-24s -> /distros/%s  (%s)\n' "$_inst" "$_inst" \
                    "$(du -sh "$_root" 2>/dev/null | cut -f1)"
            else
                printf '  %-24s -> /distros/%s\n' "$_inst" "$_inst"
            fi
        else
            printf '  %-24s (missing rootfs)\n' "$_inst"
        fi
    done < <(lfa_share_instances)
    [ "$_other" -gt 0 ] || echo "  none installed"
    if [ "$_other" -gt 0 ]; then
        echo "  Each instance sees the others; it never mounts itself."
    fi
    if [ "$SHARE_DISTROS" != "1" ]; then
        echo "  /distros is disabled; run: lfa share distros on"
    fi
    [ "$SHARE_ENABLED" = "1" ] || echo "Sharing is off; run: lfa share on"
}

lfa_share_path() {
    local _name="${1:-}"
    lfa_share_load
    if [ -z "$_name" ]; then
        printf '%s\n' "$LFA_SHARE_DIR"
        return 0
    fi
    if ! lfa_share_is_instance "$_name"; then
        echo "[!] No installed distribution named '$_name'." >&2
        return 1
    fi
    lfa_share_rootfs "$_name"
}

lfa_share_usage() {
    cat <<'SHAREHELP'
Usage: lfa share <command>

  status | st              show whether sharing is on and where files are
  on | off                 enable/disable the mounts for new sessions
  distros on|off|status    include other distros under /distros/<name>
  list | ls [--size]       shared path and every instance's guest path
  path [NAME]              print the shared folder, or one instance's rootfs
  help                     show this help

When sharing is on, every guest sees:
  /shared          <- ~/lfa-shared (one folder for all distros)
  /distros/<name>  <- the root filesystem of every other installed instance

Files are not copied, so a change in one place is visible everywhere.
Mounts apply to new sessions: open a new terminal or restart the desktop.

proot has no read-only bind mode, so /distros/<name> is read-write.
Editing another distro's system files changes that distro.
SHAREHELP
}

lfa_share_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        st) _sub=status ;;
        ls) _sub=list ;;
        enable|yes) _sub=on ;;
        disable|no) _sub=off ;;
        d) _sub=distros ;;
        p) _sub=path ;;
    esac
    case "$_sub" in
        status) lfa_share_status ;;
        on) lfa_share_on ;;
        off) lfa_share_off ;;
        distros|distro) lfa_share_distros "$@" ;;
        list) lfa_share_list "$@" ;;
        path) lfa_share_path "$@" ;;
        help|-h|--help) lfa_share_usage ;;
        *) echo "Unknown share command: $_sub" >&2; lfa_share_usage >&2; return 2 ;;
    esac
}
