#!/bin/bash
# lfa-shield.sh - per-instance guest path locks for Linux for Android.
#
# Each installed proot instance can keep a small host-side policy listing
# guest files/directories that must not be accessed from inside the guest.
# The policy is applied when LFA launches the instance: proot bindings overlay
# a host file the Termux app cannot read/write/execute on top of every known
# guest alias of the locked path.  No file is moved, copied or rewritten.
#
# Scope: this is a guest-only access guard.  Termux and other Android apps
# share the same app UID and can still read the underlying files; it is not
# encryption and not a security boundary against another process with the
# same UID.  Direct `proot-distro login` calls outside LFA do not receive
# LFA's bind flags.

LFA_SHIELD_FORMAT="lfa-shield-v1"
LFA_SHIELD_GUEST_ROOT="/var/lib/lfa/shield"

# Loaded policy state for one instance.
LS_ENABLED=1
LS_PATHS=()

lfa_shield_error() {
    echo "[!] $*" >&2
}

lfa_shield_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_shield_root() {
    printf '%s\n' "${LFA_SHIELD_ROOT:-$(lfa_shield_prefix)/var/lib/lfa/shield}"
}

lfa_shield_conf() {  # $1 = instance
    printf '%s/%s.conf\n' "$(lfa_shield_root)" "$1"
}

lfa_shield_valid_instance() {
    case "${1:-}" in
        ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
    return 0
}

lfa_shield_rootfs() {  # $1 = instance
    local _inst="$1" _p _f
    _p="$(lfa_shield_prefix)"
    if declare -F pd_rootfs >/dev/null 2>&1; then
        _f="$(pd_rootfs "$_inst" 2>/dev/null || true)"
        [ -n "$_f" ] && { printf '%s\n' "$_f"; return 0; }
    fi
    if [ -d "$_p/var/lib/proot-distro/containers/$_inst/rootfs" ]; then
        printf '%s\n' "$_p/var/lib/proot-distro/containers/$_inst/rootfs"
        return 0
    fi
    if [ -d "$_p/var/lib/proot-distro/installed-rootfs/$_inst" ]; then
        printf '%s\n' "$_p/var/lib/proot-distro/installed-rootfs/$_inst"
        return 0
    fi
    return 1
}

lfa_shield_pick_instance() {  # $1 = requested or empty; prints instance
    local _want="${1:-}" _inst _n=0 _one="" _i
    local -a _list=()
    if declare -F lfa_slots_cli_pick_instance >/dev/null 2>&1; then
        lfa_slots_cli_pick_instance "$_want"
        return $?
    fi
    mapfile -t _list < <(pd_instances 2>/dev/null || true)
    if [ "${#_list[@]}" -eq 0 ]; then
        lfa_shield_error "No distributions installed."
        return 1
    fi
    if [ -n "$_want" ]; then
        for _i in "${_list[@]}"; do
            if [ "$_i" = "$_want" ]; then printf '%s\n' "$_want"; return 0; fi
        done
        lfa_shield_error "No installed distribution named '$_want'."
        return 1
    fi
    if [ "${#_list[@]}" -eq 1 ]; then
        printf '%s\n' "${_list[0]}"
        return 0
    fi
    lfa_shield_error "Multiple distributions installed. Choose one with -i NAME:"
    printf '    %s\n' "${_list[@]}" >&2
    return 1
}

lfa_shield_shared_root() {
    local _p
    if [ -n "${LFA_SHIELD_SHARED_ROOT:-}" ]; then
        if [ -d "${LFA_SHIELD_SHARED_ROOT}" ]; then
            readlink -f "${LFA_SHIELD_SHARED_ROOT}" 2>/dev/null || printf '%s\n' "${LFA_SHIELD_SHARED_ROOT}"
            return 0
        fi
        printf '%s\n' "${LFA_SHIELD_SHARED_ROOT}"
        return 0
    fi
    for _p in "$HOME/storage/shared" /storage/emulated/0 /sdcard; do
        [ -d "$_p" ] || continue
        readlink -f "$_p" 2>/dev/null || printf '%s\n' "$_p"
        return 0
    done
    return 1
}

lfa_shield_normalize_path() {  # $1 = absolute guest path; prints normalized
    local _p="${1:-}" _part _out="" _i
    local -a _parts=()
    case "$_p" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$_p" in
        *$'\n'*|*$'\r'*|*$'\t'*|*[[:cntrl:]]*) return 1 ;;
    esac
    IFS='/' read -r -a _parts <<< "$_p" || true
    for _part in "${_parts[@]}"; do
        case "$_part" in
            ''|.) continue ;;
            ..) return 1 ;;
        esac
        _out="$_out/$_part"
    done
    [ -n "$_out" ] || return 1
    printf '%s\n' "$_out"
}

lfa_shield_reserved_path() {
    local _p="$1" _pfx
    _pfx="$(lfa_shield_prefix)"
    case "$_p" in
        /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/etc|/etc/*|/usr|/usr/*|\
        /bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib32|/lib32/*|\
        /lib64|/lib64/*|/run|/run/*|/tmp|/boot|/boot/*|\
        /var/lib/lfa|/var/lib/lfa/*)
            return 0 ;;
    esac
    [ "$_p" = "$_pfx" ] && return 0
    return 1
}

# Resolve symlinks component by component *inside* the guest rootfs.  Absolute
# symlinks are interpreted relative to the guest root, not the host's `/`.
lfa_shield_resolve_in_rootfs() {  # $1 = rootfs, $2 = normalized guest path
    local _root="$1" _path="$2" _cur="" _comp _host _target _t _i=0 _idx=0
    local -a _parts=() _tp=() _new=() _rest=()
    IFS='/' read -r -a _parts <<< "$_path" || true
    _new=()
    for _comp in "${_parts[@]}"; do
        [ -n "$_comp" ] && _new+=("$_comp")
    done
    _parts=("${_new[@]}")
    while [ "$_idx" -lt "${#_parts[@]}" ]; do
        [ "$_i" -lt 64 ] || return 1
        _i=$((_i + 1))
        _comp="${_parts[$_idx]}"
        _idx=$((_idx + 1))
        case "$_comp" in
            ''|.) continue ;;
            ..)
                _cur="${_cur%/*}"
                continue ;;
        esac
        _host="$_root$_cur/$_comp"
        if [ -L "$_host" ]; then
            _target="$(readlink "$_host" 2>/dev/null)" || return 1
            [ -n "$_target" ] || return 1
            _rest=()
            if [ "$_idx" -lt "${#_parts[@]}" ]; then
                _rest=("${_parts[@]:_idx}")
            fi
            _tp=()
            if [ "${_target#/}" != "$_target" ]; then
                IFS='/' read -r -a _tp <<< "${_target#/}" || true
                _cur=""
            else
                IFS='/' read -r -a _tp <<< "$_target" || true
            fi
            _new=()
            for _t in "${_tp[@]}"; do
                [ -n "$_t" ] && _new+=("$_t")
            done
            _parts=("${_new[@]}" "${_rest[@]}")
            _idx=0
        else
            _cur="$_cur/$_comp"
        fi
    done
    [ -n "$_cur" ] || return 1
    printf '%s\n' "$_cur"
}

# Known guest-visible host binds as src<TAB>dest.  This mirrors the normal
# proot-distro v5 layout plus LFA's shared storage aliases, and is used to
# mask every alias of a locked path instead of only the path the user typed.
lfa_shield_bindings() {  # $1 = rootfs
    local _root="$1" _pfx _home _shared _real
    _pfx="$(lfa_shield_prefix)"
    _home="${HOME:-}"
    if [ -d "$_pfx" ]; then
        _real="$(readlink -f "$_pfx" 2>/dev/null || printf '%s' "$_pfx")"
        printf '%s\t%s\n' "$_real" "$_pfx"
    fi
    if [ -n "$_home" ] && [ -d "$_home" ]; then
        _real="$(readlink -f "$_home" 2>/dev/null || printf '%s' "$_home")"
        printf '%s\t%s\n' "$_real" "$_home"
    fi
    if [ -d "$_pfx/tmp" ]; then
        _real="$(readlink -f "$_pfx/tmp" 2>/dev/null || printf '%s' "$_pfx/tmp")"
        printf '%s\t%s\n' "$_real" "/tmp"
    fi
    _shared="$(lfa_shield_shared_root 2>/dev/null || true)"
    if [ -n "$_shared" ] && [ -d "$_shared" ]; then
        printf '%s\t%s\n' "$_shared" "/sdcard"
        printf '%s\t%s\n' "$_shared" "/mnt/sdcard"
        printf '%s\t%s\n' "$_shared" "/storage/emulated/0"
        printf '%s\t%s\n' "$_shared" "/storage/self/primary"
    fi
    if [ -d /storage ]; then
        _real="$(readlink -f /storage 2>/dev/null || printf '/storage')"
        printf '%s\t%s\n' "$_real" "/storage"
    fi
    return 0
}

# Analyze a normalized guest path.  Prints canonical_guest<TAB>host_target<TAB>kind.
lfa_shield_analyze() {  # $1 = rootfs, $2 = normalized guest path
    local _root="$1" _guest="$2" _src _dst _match_src="" _match_dst="" _rel _host _canon _kind="rootfs"
    while IFS=$'\t' read -r _src _dst; do
        [ -n "$_src" ] && [ -n "$_dst" ] || continue
        case "$_guest" in
            "$_dst"|"$_dst"/*)
                if [ "${#_dst}" -gt "${#_match_dst}" ]; then
                    _match_dst="$_dst"
                    _match_src="$_src"
                fi ;;
        esac
    done < <(lfa_shield_bindings "$_root")
    if [ -n "$_match_dst" ]; then
        _kind="bind"
        _rel="${_guest#"$_match_dst"}"
        _rel="${_rel#/}"
        _host="$_match_src${_rel:+/$_rel}"
        if [ -e "$_host" ]; then
            _canon="$(readlink -f "$_host" 2>/dev/null || printf '%s' "$_host")"
        elif [ -L "$_host" ]; then
            _canon="$(readlink -f "$_host" 2>/dev/null || printf '%s' "$_host")"
        else
            printf '%s\t%s\t%s\n' "$_guest" "$_host" "$_kind"
            return 1
        fi
        case "$_canon" in
            "$_match_src"|"$_match_src"/*)
                _rel="${_canon#"$_match_src"}"
                _rel="${_rel#/}"
                _guest="${_match_dst}${_rel:+/$_rel}"
                _host="$_canon" ;;
            *)
                # A symlink inside a bind tree pointing outside it is refused:
                # its guest-visible path would not be deterministic.
                return 1 ;;
        esac
        printf '%s\t%s\t%s\n' "$_guest" "$_host" "$_kind"
        return 0
    fi
    _guest="$(lfa_shield_resolve_in_rootfs "$_root" "$_guest" 2>/dev/null)" || return 1
    [ -n "$_guest" ] || return 1
    _host="$_root$_guest"
    [ -e "$_host" ] || return 1
    printf '%s\t%s\t%s\n' "$_guest" "$_host" "$_kind"
    return 0
}

# Print every guest path through which host target *host* is reachable.
lfa_shield_host_aliases() {  # $1 = rootfs, $2 = host target
    local _root="$1" _host="$2" _src _dst _rel _seen=" "
    # Primary rootfs path, if the host target is inside the rootfs.
    case "$_host" in
        "$_root"/*)
            _rel="${_host#"$_root"}"
            [ -n "$_rel" ] && { printf '%s\n' "$_rel"; _seen="$_seen$_rel "; } ;;
    esac
    while IFS=$'\t' read -r _src _dst; do
        [ -n "$_src" ] && [ -n "$_dst" ] || continue
        case "$_host" in
            "$_src") _rel="" ;;
            "$_src"/*) _rel="${_host#"$_src"}" ;;
            *) continue ;;
        esac
        _rel="${_rel#/}"
        case "$_seen" in *" $_dst${_rel:+/$_rel} "*) continue ;; esac
        _seen="$_seen$_dst${_rel:+/$_rel} "
        printf '%s\n' "$_dst${_rel:+/$_rel}"
    done < <(lfa_shield_bindings "$_root")
}

lfa_shield_aliases() {  # $1 = rootfs, $2 = guest path; prints aliases one per line
    local _root="$1" _guest="$2" _canon _host _kind _line _seen=" "
    if ! IFS=$'\t' read -r _canon _host _kind < <(lfa_shield_analyze "$_root" "$_guest" 2>/dev/null); then
        return 1
    fi
    [ -n "$_host" ] || return 1
    _seen=" $_canon "
    printf '%s\n' "$_canon"
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        case "$_seen" in *" $_line "*) continue ;; esac
        _seen="$_seen$_line "
        printf '%s\n' "$_line"
    done < <(lfa_shield_host_aliases "$_root" "$_host")
    return 0
}

lfa_shield_mask_source_existing() {
    local _cand _root _fallback
    if [ -n "${LFA_SHIELD_MASK_SRC:-}" ] && [ -e "${LFA_SHIELD_MASK_SRC}" ]; then
        printf '%s\n' "${LFA_SHIELD_MASK_SRC}"
        return 0
    fi
    for _cand in /data/system/packages.xml /data/system/users/0.xml /proc/1/mem /proc/kcore; do
        if [ -f "$_cand" ] && [ ! -r "$_cand" ] && [ ! -w "$_cand" ] && [ ! -x "$_cand" ]; then
            printf '%s\n' "$_cand"
            return 0
        fi
    done
    _root="$(lfa_shield_root)"
    _fallback="$_root/mask"
    [ -e "$_fallback" ] && { printf '%s\n' "$_fallback"; return 0; }
    return 1
}

lfa_shield_mask_source() {
    local _root _fallback
    lfa_shield_mask_source_existing && return 0
    _root="$(lfa_shield_root)"
    _fallback="$_root/mask"
    mkdir -p "$_root" 2>/dev/null || return 1
    chmod 700 "$_root" 2>/dev/null || true
    [ -e "$_fallback" ] || : > "$_fallback" 2>/dev/null || return 1
    chmod 000 "$_fallback" 2>/dev/null || true
    printf '%s\n' "$_fallback"
    return 0
}

lfa_shield_mask_strong() {  # $1 = mask source
    local _root="${1:-}" _base
    _base="$(lfa_shield_root)"
    case "$_root" in
        "$_base"/*) return 1 ;;
    esac
    return 0
}

lfa_shield_load() {  # $1 = instance
    local _inst="$1" _file _line _key _val _lineno=0 _seen_fmt=0 _norm
    LS_ENABLED=0
    LS_PATHS=()
    lfa_shield_valid_instance "$_inst" || return 1
    _file="$(lfa_shield_conf "$_inst")"
    [ -e "$_file" ] || return 0
    [ -r "$_file" ] || { lfa_shield_error "Shield policy is not readable: $_file"; return 1; }
    while IFS= read -r _line || [ -n "$_line" ]; do
        _lineno=$((_lineno + 1))
        case "$_line" in
            ''|'#'*) continue ;;
        esac
        case "$_line" in
            *=*) ;;
            *) lfa_shield_error "Invalid shield policy line $_lineno"; return 1 ;;
        esac
        _key="${_line%%=*}"
        _val="${_line#*=}"
        case "$_key" in
            FORMAT)
                [ "$_val" = "$LFA_SHIELD_FORMAT" ] || { lfa_shield_error "Unsupported shield format '$_val'"; return 1; }
                _seen_fmt=1 ;;
            ENABLED)
                case "$_val" in 1) LS_ENABLED=1 ;; 0) LS_ENABLED=0 ;; *) lfa_shield_error "Invalid shield ENABLED value '$_val'"; return 1 ;; esac ;;
            PATH)
                [ -n "$_val" ] || { lfa_shield_error "Empty shield PATH at line $_lineno"; return 1; }
                case "$_val" in
                    *$'\n'*|*$'\r'*|*$'\t'*|*[[:cntrl:]]*) lfa_shield_error "Invalid control character in shield PATH"; return 1 ;;
                esac
                _norm="$(lfa_shield_normalize_path "$_val")" || { lfa_shield_error "Invalid shield PATH at line $_lineno"; return 1; }
                [ "$_norm" = "$_val" ] || { lfa_shield_error "Non-canonical shield PATH at line $_lineno"; return 1; }
                lfa_shield_reserved_path "$_norm" && { lfa_shield_error "Reserved shield PATH at line $_lineno"; return 1; }
                LS_PATHS+=("$_val") ;;
            *)
                lfa_shield_error "Unknown shield policy key '$_key' at line $_lineno"; return 1 ;;
        esac
    done < "$_file"
    [ "$_seen_fmt" = "1" ] || { lfa_shield_error "Shield policy is missing FORMAT"; return 1; }
    return 0
}

lfa_shield_write() {  # $1 = instance, $2 = enabled 0/1, rest = paths
    local _inst="$1" _en="${2:-1}" _dir _file _tmp _p
    shift 2 || true
    lfa_shield_valid_instance "$_inst" || return 1
    _dir="$(lfa_shield_root)"
    _file="$(lfa_shield_conf "$_inst")"
    mkdir -p "$_dir" 2>/dev/null || { lfa_shield_error "Could not create shield state directory."; return 1; }
    chmod 700 "$_dir" 2>/dev/null || true
    _tmp="$_file.tmp.$$"
    {
        printf 'FORMAT=%s\n' "$LFA_SHIELD_FORMAT"
        printf 'ENABLED=%s\n' "$_en"
        for _p in "$@"; do
            printf 'PATH=%s\n' "$_p"
        done
    } > "$_tmp" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; lfa_shield_error "Could not write shield policy."; return 1; }
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_file" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; lfa_shield_error "Could not install shield policy."; return 1; }
    return 0
}

lfa_shield_cleanup_guest() {  # $1 = rootfs, $2 = instance
    local _root="$1" _inst="$2" _dir _tmp
    [ -n "$_root" ] && [ -d "$_root" ] || return 0
    _dir="$_root$LFA_SHIELD_GUEST_ROOT/$_inst"
    case "$_dir" in
        "$_root"/var/lib/lfa/shield/*) ;;
        *) return 1 ;;
    esac
    rm -rf "$_dir" 2>/dev/null || true
    for _tmp in "$_dir".tmp.*; do
        [ -e "$_tmp" ] && rm -rf "$_tmp" 2>/dev/null || true
    done
    # Drop the internal parent when no instance helpers remain.
    rmdir "$(dirname "$_dir")" 2>/dev/null || true
    return 0
}

# Create safe bind-destination symlinks and print proot bind flags for an
# instance.  Called at launch time; read-only when the policy is off/empty.
lfa_shield_prepare() {  # $1 = instance, $2 = rootfs; prints --bind / source:dest lines
    local _inst="$1" _root="$2" _mask _helper_guest _helper_host _tmp _path _alias _link
    local _e=0 _a=0 _i
    local -a _flags=()
    lfa_shield_load "$_inst" || return 1
    if [ "$LS_ENABLED" != "1" ] || [ "${#LS_PATHS[@]}" -eq 0 ]; then
        lfa_shield_cleanup_guest "$_root" "$_inst"
        return 0
    fi
    [ -d "$_root" ] || return 0
    _mask="$(lfa_shield_mask_source)" || { lfa_shield_error "No host mask file available for lfa shield."; return 1; }
    _helper_guest="$LFA_SHIELD_GUEST_ROOT/$_inst"
    _helper_host="$_root$_helper_guest"
    _tmp=""
    for _path in "${LS_PATHS[@]}"; do
        _e=$((_e + 1))
        _a=0
        while IFS= read -r _alias; do
            [ -n "$_alias" ] || continue
            _a=$((_a + 1))
            case "$_alias" in
                *[[:space:]:]*)
                    if [ -z "$_tmp" ]; then
                        mkdir -p "$(dirname "$_helper_host")" 2>/dev/null || return 1
                        _tmp="$_helper_host.tmp.$$"
                        rm -rf "$_tmp" 2>/dev/null || true
                        mkdir -p "$_tmp" 2>/dev/null || return 1
                    fi
                    _link="$_tmp/e${_e}_a${_a}"
                    if ! ln -s "$_alias" "$_link" 2>/dev/null; then
                        rm -rf "$_tmp" 2>/dev/null || true
                        lfa_shield_error "Could not create shield bind alias for $_path."
                        return 1
                    fi
                    # Use the long form: legacy proot-distro 4.2 only
                    # accepts --bind, while modern builds accept both.
                    _flags+=("--bind" "$_mask:$_helper_guest/e${_e}_a${_a}")
                    ;;
                *)
                    _flags+=("--bind" "$_mask:$_alias")
                    ;;
            esac
        done < <(lfa_shield_aliases "$_root" "$_path" 2>/dev/null || true)
    done
    if [ -n "$_tmp" ]; then
        chmod 755 "$_tmp" 2>/dev/null || true
        rm -rf "$_helper_host" 2>/dev/null || true
        if ! mv "$_tmp" "$_helper_host" 2>/dev/null; then
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
    else
        rm -rf "$_helper_host" 2>/dev/null || true
    fi
    for ((_i = 0; _i < ${#_flags[@]}; _i += 2)); do
        printf '%s\n%s\n' "${_flags[$_i]}" "${_flags[$_i+1]}"
    done
    return 0
}

# Public launch hook: print proot-distro login flags (empty when inactive).
lfa_shield_flags() {  # $1 = instance, $2 = rootfs (optional)
    local _inst="${1:-${INSTANCE_NAME:-${CLI_INSTANCE:-}}}" _root="${2:-}"
    [ -n "$_inst" ] || return 0
    lfa_shield_valid_instance "$_inst" || return 0
    [ -n "$_root" ] || _root="$(lfa_shield_rootfs "$_inst" 2>/dev/null || true)"
    [ -d "$_root" ] || return 0
    lfa_shield_prepare "$_inst" "$_root" 2>/dev/null || true
    return 0
}

lfa_shield_busy() {  # $1 = instance
    local _inst="$1" _cmd _pid _first _name _self="$$"
    [ -n "${LFA_SHIELD_BUSY:-}" ] && [ "$LFA_SHIELD_BUSY" = "1" ] && return 0
    for _cmd in /proc/[0-9]*/cmdline; do
        _pid="${_cmd#/proc/}"; _pid="${_pid%/cmdline}"
        [ "$_pid" = "$_self" ] && continue
        [ -r "$_cmd" ] || continue
        _cmd="$(tr '\0' ' ' < "$_cmd" 2>/dev/null || true)"
        [ -n "$_cmd" ] || continue
        _first="${_cmd%% *}"
        _name="${_first##*/}"
        case "$_name" in
            proot|proot-distro|proot-distro.py|python|python3|python3.*) ;;
            *) continue ;;
        esac
        case "$_cmd" in
            *"/containers/$_inst/"*|*"/installed-rootfs/$_inst"*|*" $_inst "*|*" login $_inst "*)
                return 0 ;;
        esac
    done
    return 1
}

lfa_shield_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_shield_is_prefix() {  # $1 = prefix, $2 = path; true if prefix covers path
    [ "$1" = "$2" ] && return 0
    case "$2" in
        "$1"/*) return 0 ;;
    esac
    return 1
}

lfa_shield_usage() {
    cat <<'SHIELDHELP'
Usage: lfa shield <command> [options]

  add | enable PATH        lock a guest file or folder for new LFA-launched sessions
  remove | disable PATH    unlock a previously locked path
  status | st              show policy, mask readiness and path existence
  list | ls                list locked paths for one instance
  on                       enable all saved paths
  off                      disable all saved paths (policy is preserved)
  help                     show this help

Options:
  -i, --instance NAME      distribution to use (required with several)
      --type NAME          path type (for example: file or folder; optional alias)
      --kind NAME          alias of --type
      --json               JSON output for status/list/add/remove/on/off
      --dry-run            show what would change without writing anything
      --force              allow locking a hard-linked file (unsafe caveat)

Examples:
  lfa shield add /home/user/Private -i ubuntu
  lfa shield add /sdcard/Downloads/Secret -i ubuntu
  lfa shield status -i ubuntu --json
  lfa shield off -i ubuntu
  lfa shield on -i ubuntu

Policy lives under $PREFIX/var/lib/lfa/shield/<instance>.conf (mode 0600).
Locked paths are blocked for new LFA-launched guest sessions by overlaying a
host mask the Termux app cannot access; files are not moved or encrypted.
Changes apply to new LFA-launched sessions only: restart running sessions
(terminals, desktops, headless servers and guest SSH) to apply them.  Hard links are refused unless
--force is given because another link can still reach the same inode.

Limits: this is a guest-only access guard.  Termux/Android apps run as the
same app UID and can still read the files, and direct `proot-distro login`
outside LFA does not receive the guard flags.  It is not encryption or a
same-UID security boundary.
SHIELDHELP
}

lfa_shield_parse_common() {  # sets LSI_INST LSI_JSON LSI_DRY LSI_FORCE LSI_PATH
    LSI_INST=""; LSI_JSON=0; LSI_DRY=0; LSI_FORCE=0; LSI_PATH=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                LSI_INST="$2"; shift 2 ;;
            --json|-j) LSI_JSON=1; shift ;;
            --dry-run) LSI_DRY=1; shift ;;
            --force) LSI_FORCE=1; shift ;;
            --type|--kind)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                shift 2 ;;
            -h|--help) return 3 ;;
            -*) echo "Unknown shield option: $1" >&2; return 2 ;;
            *)
                [ -z "$LSI_PATH" ] || { echo "Unexpected extra argument: $1" >&2; return 2; }
                LSI_PATH="$1"; shift ;;
        esac
    done
    return 0
}

lfa_shield_err_json() {
    printf '{"format":"%s","ok":false,"error":"%s"}\n' "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$1")"
}

lfa_shield_status_json() {  # $1 = instance
    local _inst="$1" _en="false" _mask _strong="false" _busy="false" _first=1 _p _host _kind _exists _nlink _a _afirst
    local _canon _guest _type
    [ "$LS_ENABLED" = "1" ] && _en="true"
    lfa_shield_busy "$_inst" && _busy="true"
    _mask="$(lfa_shield_mask_source_existing 2>/dev/null || true)"
    if [ -n "$_mask" ] && lfa_shield_mask_strong "$_mask"; then _strong="true"; fi
    printf '{"format":"%s","instance":"%s","enabled":%s,"busy":%s,"mask_source":"%s","mask_strong":%s,"paths":[' \
        "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$_en" "$_busy" \
        "$(lfa_shield_json_escape "$_mask")" "$_strong"
    for _p in "${LS_PATHS[@]}"; do
        _exists="false"; _type="missing"; _nlink=0; _canon="$_p"; _host=""
        if IFS=$'\t' read -r _canon _host _kind < <(lfa_shield_analyze "$(lfa_shield_rootfs "$_inst")" "$_p" 2>/dev/null); then
            if [ -e "$_host" ]; then
                _exists="true"
                if [ -d "$_host" ]; then
                    _type="dir"; _nlink=0
                else
                    _type="file"; _nlink="$(stat -c %h "$_host" 2>/dev/null || echo 0)"
                fi
            fi
        fi
        [ "$_first" = "1" ] || printf ','
        _first=0
        printf '{"path":"%s","canonical":"%s","exists":%s,"type":"%s","hardlinks":%s,"aliases":[' \
            "$(lfa_shield_json_escape "$_p")" "$(lfa_shield_json_escape "$_canon")" "$_exists" "$_type" "${_nlink:-0}"
        _afirst=1
        while IFS= read -r _a; do
            [ -n "$_a" ] || continue
            [ "$_afirst" = "1" ] || printf ','
            _afirst=0
            printf '"%s"' "$(lfa_shield_json_escape "$_a")"
        done < <(lfa_shield_aliases "$(lfa_shield_rootfs "$_inst")" "$_p" 2>/dev/null || true)
        printf ']}'
    done
    printf ']}\n'
}

lfa_shield_cmd_add() {
    local _rc=0
    lfa_shield_parse_common "$@" || _rc=$?
    if [ "$_rc" = "3" ]; then lfa_shield_usage; return 0; fi
    [ "$_rc" = "0" ] || return "$_rc"
    [ -n "$LSI_PATH" ] || { echo "Usage: lfa shield add PATH [-i NAME] [--dry-run]" >&2; return 2; }
    local _inst _root _norm _canon _host _kind _p _nlink _covered=0 _changed=0 _type _a_canon _a_host _a_kind
    local -a _paths=()
    _inst="$(lfa_shield_pick_instance "$LSI_INST")" || return 1
    local _policy_existed=0 _write_enabled
    [ -e "$(lfa_shield_conf "$_inst")" ] && _policy_existed=1
    lfa_shield_load "$_inst" || return 1
    _write_enabled="$LS_ENABLED"
    [ "$_policy_existed" = "0" ] && _write_enabled=1
    _root="$(lfa_shield_rootfs "$_inst")" || { lfa_shield_error "No rootfs found for $_inst."; return 1; }
    _norm="$(lfa_shield_normalize_path "$LSI_PATH")" || { lfa_shield_error "Path must be an absolute guest path without '..' or control characters."; return 1; }
    lfa_shield_reserved_path "$_norm" && { lfa_shield_error "Refusing to lock reserved system path: $_norm"; return 1; }
    if ! IFS=$'\t' read -r _canon _host _kind < <(lfa_shield_analyze "$_root" "$_norm" 2>/dev/null); then
        lfa_shield_error "Path does not exist in $_inst or points outside its guest mapping: $_norm"
        return 1
    fi
    [ -n "$_canon" ] && [ -n "$_host" ] || { lfa_shield_error "Path could not be resolved in $_inst: $_norm"; return 1; }
    lfa_shield_reserved_path "$_canon" && { lfa_shield_error "Refusing to lock reserved system path: $_canon"; return 1; }
    if ! [ -e "$_host" ]; then
        lfa_shield_error "Target no longer exists in $_inst: $_canon"
        return 1
    fi
    [ -d "$_host" ] && _type="folder" || _type="file"
    if [ "$_type" = "file" ]; then
        _nlink="$(stat -c %h "$_host" 2>/dev/null || echo 1)"
        if [ "${_nlink:-1}" -gt 1 ] 2>/dev/null && [ "$LSI_FORCE" != "1" ]; then
            lfa_shield_error "Refusing hard-linked file (nlink=$_nlink); another hard link can bypass path masking. Use --force to override: $_canon"
            return 1
        fi
    fi
    # Check existing entries and consolidate nested paths.
    for _p in "${LS_PATHS[@]}"; do
        if [ "$_p" = "$_canon" ]; then
            _covered=1
            continue
        fi
        if lfa_shield_is_prefix "$_p" "$_canon"; then
            _covered=1
            continue
        fi
    done
    if [ "$_covered" = "1" ]; then
        if [ "$LSI_JSON" = "1" ]; then
            printf '{"format":"%s","ok":true,"action":"none","instance":"%s","path":"%s","covered":true}\n' \
                "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$(lfa_shield_json_escape "$_canon")"
        else
            echo "[=] Already locked or covered by a parent: $_canon"
        fi
        return 0
    fi
    for _p in "${LS_PATHS[@]}"; do
        if lfa_shield_is_prefix "$_canon" "$_p"; then
            _changed=1
            continue
        fi
        _paths+=("$_p")
    done
    _paths+=("$_canon")
    if [ "$LSI_DRY" = "1" ]; then
        if [ "$LSI_JSON" = "1" ]; then
            printf '{"format":"%s","ok":true,"dry_run":true,"action":"add","instance":"%s","path":"%s"}\n' \
                "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$(lfa_shield_json_escape "$_canon")"
        else
            echo "[dry-run] would lock $_canon ($_type) in $_inst"
            echo "[dry-run] aliases: $(lfa_shield_aliases "$_root" "$_canon" 2>/dev/null | paste -sd' ' - 2>/dev/null || true)"
        fi
        return 0
    fi
    lfa_shield_write "$_inst" "$_write_enabled" "${_paths[@]}" || return 1
    lfa_shield_prepare "$_inst" "$_root" >/dev/null 2>&1 || true
    if [ "$LSI_JSON" = "1" ]; then
        printf '{"format":"%s","ok":true,"action":"add","instance":"%s","path":"%s","type":"%s"}\n' \
            "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$(lfa_shield_json_escape "$_canon")" "$_type"
    else
        echo "[*] Locked $_canon ($_type) in $_inst."
        [ "$_changed" = "1" ] && echo "    Replaced nested lock(s) covered by the new folder."
        echo "    Applies to new LFA-launched sessions; restart running sessions to apply."
    fi
    return 0
}

lfa_shield_cmd_remove() {
    local _rc=0
    lfa_shield_parse_common "$@" || _rc=$?
    if [ "$_rc" = "3" ]; then lfa_shield_usage; return 0; fi
    [ "$_rc" = "0" ] || return "$_rc"
    [ -n "$LSI_PATH" ] || { echo "Usage: lfa shield remove PATH [-i NAME] [--dry-run]" >&2; return 2; }
    local _inst _root _norm _canon _host _kind _p _found=0 _a_canon _a_host _a_kind
    local -a _paths=()
    _inst="$(lfa_shield_pick_instance "$LSI_INST")" || return 1
    lfa_shield_load "$_inst" || return 1
    _root="$(lfa_shield_rootfs "$_inst" 2>/dev/null || true)"
    _norm="$(lfa_shield_normalize_path "$LSI_PATH")" || { lfa_shield_error "Path must be an absolute guest path: $LSI_PATH"; return 1; }
    _canon="$_norm"
    if [ -n "$_root" ] && [ -d "$_root" ]; then
        if IFS=$'\t' read -r _a_canon _a_host _a_kind < <(lfa_shield_analyze "$_root" "$_norm" 2>/dev/null); then
            _canon="$_a_canon"
        fi
    fi
    for _p in "${LS_PATHS[@]}"; do
        if [ "$_p" = "$_canon" ] || [ "$_p" = "$_norm" ]; then
            _found=1
            continue
        fi
        _paths+=("$_p")
    done
    if [ "$_found" = "0" ]; then
        # Also accept a path that was stored in canonical form while the target
        # no longer exists by comparing normalized text directly.
        lfa_shield_error "Path is not locked in $_inst: $_canon"
        return 1
    fi
    if [ "$LSI_DRY" = "1" ]; then
        if [ "$LSI_JSON" = "1" ]; then
            printf '{"format":"%s","ok":true,"dry_run":true,"action":"remove","instance":"%s","path":"%s"}\n' \
                "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$(lfa_shield_json_escape "$_canon")"
        else
            echo "[dry-run] would unlock $_canon in $_inst"
        fi
        return 0
    fi
    lfa_shield_write "$_inst" "$LS_ENABLED" "${_paths[@]}" || return 1
    if [ "${#_paths[@]}" -gt 0 ] && [ "$LS_ENABLED" = "1" ] && [ -n "$_root" ]; then
        lfa_shield_prepare "$_inst" "$_root" >/dev/null 2>&1 || true
    elif [ -n "$_root" ]; then
        lfa_shield_cleanup_guest "$_root" "$_inst"
    fi
    if [ "$LSI_JSON" = "1" ]; then
        printf '{"format":"%s","ok":true,"action":"remove","instance":"%s","path":"%s"}\n' \
            "$LFA_SHIELD_FORMAT" "$(lfa_shield_json_escape "$_inst")" "$(lfa_shield_json_escape "$_canon")"
    else
        echo "[*] Unlocked $_canon in $_inst."
        echo "    Applies to new LFA-launched sessions; restart running sessions to apply."
    fi
    return 0
}

lfa_shield_cmd_toggle() {  # $1 = on|off, rest args
    local _onoff="$1"; shift
    local _json=0 _dry=0 _inst_arg=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst_arg="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            --dry-run) _dry=1; shift ;;
            -h|--help) lfa_shield_usage; return 0 ;;
            *) echo "Unknown shield option: $1" >&2; return 2 ;;
        esac
    done
    local _inst _root _en=1
    _inst="$(lfa_shield_pick_instance "$_inst_arg")" || return 1
    lfa_shield_load "$_inst" || return 1
    [ "$_onoff" = "on" ] && _en=1 || _en=0
    if [ "$_dry" = "1" ]; then
        if [ "$_json" = "1" ]; then
            printf '{"format":"%s","ok":true,"dry_run":true,"action":"%s","instance":"%s"}\n' \
                "$LFA_SHIELD_FORMAT" "$_onoff" "$(lfa_shield_json_escape "$_inst")"
        else
            echo "[dry-run] would turn shield $_onoff for $_inst (${#LS_PATHS[@]} saved path(s))"
        fi
        return 0
    fi
    lfa_shield_write "$_inst" "$_en" ${LS_PATHS[@]+"${LS_PATHS[@]}"} || return 1
    _root="$(lfa_shield_rootfs "$_inst" 2>/dev/null || true)"
    if [ "$_en" = "1" ] && [ -n "$_root" ] && [ "${#LS_PATHS[@]}" -gt 0 ]; then
        lfa_shield_prepare "$_inst" "$_root" >/dev/null 2>&1 || true
    elif [ -n "$_root" ]; then
        lfa_shield_cleanup_guest "$_root" "$_inst"
    fi
    if [ "$_json" = "1" ]; then
        printf '{"format":"%s","ok":true,"action":"%s","instance":"%s","enabled":%s,"paths":%s}\n' \
            "$LFA_SHIELD_FORMAT" "$_onoff" "$(lfa_shield_json_escape "$_inst")" \
            "$([ "$_en" = "1" ] && echo true || echo false)" "${#LS_PATHS[@]}"
    else
        if [ "$_en" = "1" ]; then
            echo "[*] Shield enabled for $_inst (${#LS_PATHS[@]} saved path(s))."
        else
            echo "[*] Shield disabled for $_inst; saved paths kept."
        fi
        echo "    Applies to new LFA-launched sessions; restart running sessions to apply."
    fi
    return 0
}


lfa_shield_status_with_opts() {  # $1 = inst arg, $2 = json, $3 = list
    local _inst_arg="$1" _json="$2" _is_list="$3" _inst
    _inst="$(lfa_shield_pick_instance "$_inst_arg")" || return 1
    lfa_shield_load "$_inst" || return 1
    if [ "$_is_list" = "1" ]; then
        if [ "$_json" = "1" ]; then
            local _first=1 _p
            printf '['
            for _p in "${LS_PATHS[@]}"; do
                [ "$_first" = "1" ] || printf ','
                _first=0
                printf '"%s"' "$(lfa_shield_json_escape "$_p")"
            done
            printf ']\n'
        else
            local _p
            for _p in "${LS_PATHS[@]}"; do printf '%s\n' "$_p"; done
        fi
        return 0
    fi
    if [ "$_json" = "1" ]; then
        lfa_shield_status_json "$_inst"
        return 0
    fi
    local _mask _strong="no" _busy="no" _p _canon _host _kind _type _nlink
    _mask="$(lfa_shield_mask_source_existing 2>/dev/null || true)"
    if [ -n "$_mask" ] && lfa_shield_mask_strong "$_mask"; then _strong="yes"; fi
    lfa_shield_busy "$_inst" && _busy="yes"
    echo "Shield: $_inst"
    echo "  enabled: $([ "$LS_ENABLED" = "1" ] && echo yes || echo no)"
    echo "  paths:   ${#LS_PATHS[@]}"
    echo "  mask:    ${_mask:-unavailable} (strong: $_strong)"
    [ "$_busy" = "yes" ] && echo "  running: yes (restart running sessions to apply changes)"
    if [ "${#LS_PATHS[@]}" -eq 0 ]; then
        echo "  No paths locked. Add one with: lfa shield add PATH -i $_inst"
    fi
    for _p in "${LS_PATHS[@]}"; do
        _canon="$_p"; _host=""; _kind=""; _type="missing"; _nlink=0
        if IFS=$'\t' read -r _canon _host _kind < <(lfa_shield_analyze "$(lfa_shield_rootfs "$_inst")" "$_p" 2>/dev/null); then
            if [ -e "$_host" ]; then
                if [ -d "$_host" ]; then
                    _type="dir"; _nlink=0
                else
                    _type="file"; _nlink="$(stat -c %h "$_host" 2>/dev/null || echo 0)"
                fi
            fi
        fi
        if [ "$_type" = "missing" ]; then
            echo "  $_p [missing]"
        else
            echo "  $_p [$_type, exists]"
            echo "    aliases: $(lfa_shield_aliases "$(lfa_shield_rootfs "$_inst")" "$_p" 2>/dev/null | paste -sd' ' - 2>/dev/null || true)"
            if [ "${_nlink:-0}" -gt 1 ] 2>/dev/null; then
                echo "    warning: file has $_nlink hard links; other links can bypass this path"
            fi
        fi
    done
    echo "  Applies to new LFA-launched sessions; restart running sessions to apply changes."
    return 0
}

# Override list/status dispatch cleanly (kept separate so list --json works).
lfa_shield_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        add|enable|en) lfa_shield_cmd_add "$@" ;;
        remove|disable|dis) lfa_shield_cmd_remove "$@" ;;
        list|ls)
            local _json=0 _inst_arg=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst_arg="$2"; shift 2 ;;
                    --json|-j) _json=1; shift ;;
                    -h|--help) lfa_shield_usage; return 0 ;;
                    *) echo "Unknown shield option: $1" >&2; return 2 ;;
                esac
            done
            lfa_shield_status_with_opts "$_inst_arg" "$_json" 1 ;;
        status|st)
            local _json=0 _inst_arg=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst_arg="$2"; shift 2 ;;
                    --json|-j) _json=1; shift ;;
                    -h|--help) lfa_shield_usage; return 0 ;;
                    *) echo "Unknown shield option: $1" >&2; return 2 ;;
                esac
            done
            lfa_shield_status_with_opts "$_inst_arg" "$_json" 0 ;;
        on) lfa_shield_cmd_toggle on "$@" ;;
        off) lfa_shield_cmd_toggle off "$@" ;;
        help|-h|--help) lfa_shield_usage ;;
        *) echo "Unknown shield command: $_sub" >&2; lfa_shield_usage >&2; return 2 ;;
    esac
}
