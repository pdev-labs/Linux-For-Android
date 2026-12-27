#!/bin/bash
# Full-instance snapshots and portable migration archives (`lfa snapshot`,
# `lfa migrate`).
#
# A snapshot is a full guest rootfs archive with a manifest and optional LFA
# host preferences. Snapshot archives live under
# $PREFIX/var/lib/lfa/snapshots/<instance>/<label>.lfa-snapshot.tar.gz
# (0700 directories, 0600 files). Migration archives use the same format and
# may be written anywhere (default ~/<instance>.lfa-migrate.tar.gz) to move an
# instance to another phone or restore it under a new name.
#
# Volatile host paths (/proc, /sys, /dev, /run, /tmp), package-listing/cache
# directories and common cache/log trees are excluded from the rootfs archive.
# Creation and restore refuse while the target instance appears to have a
# running proot session, headless server or guest sshd. Restoring an existing
# instance first saves a pre-restore snapshot so a bad restore can be undone.

LFA_SNAPSHOT_FORMAT="lfa-snapshot-v1"

lfa_snapshot_error() {
    echo "[!] $*" >&2
}

lfa_snapshot_usage() {
    cat <<'SNAPSHOTHELP'
Linux for Android - instance snapshots

Usage: lfa snapshot <command> [options]

  create (make) [-i NAME] [--label LABEL] [--no-state] [--force]
                           save a full rootfs snapshot of an installed instance
  list (ls) [-i NAME] [--json]
                           list local snapshots and their sizes
  verify (check) [-i NAME] LABEL
                           validate a snapshot manifest, checksums and paths
  restore (rollback) [-i NAME] [--no-state] [--no-pre-restore] LABEL
                           restore a snapshot over its instance; saves a
                           pre-restore snapshot first unless --no-pre-restore
  delete (rm) [-i NAME] LABEL
                           remove one local snapshot
  help                     show this help

Options:
  -i, --instance NAME      instance to operate on (required when several are
                           installed)
      --label LABEL        snapshot label (default: timestamp)
      --no-state           skip LFA display/headless preferences
      --force              overwrite an existing snapshot with --label
      --no-pre-restore     skip the automatic pre-restore snapshot
      --json               JSON output for list

Snapshots use the lfa-snapshot-v1 format (manifest.json, rootfs.tar.gz or
rootfs.tar.zst and lfa-config.tar.gz with SHA-256 checksums and validated
inner tar paths). They are full rootfs archives, not incremental backups.
Volatile paths
(/proc, /sys, /dev, /run, /tmp), package caches/lists and caches/logs are
excluded; the archive includes guest files, symlinks, modes and guest config.
LFA display/headless preferences are stored as host preferences with headless
autostart forced off; boot hooks, PID/log files, slot state and guest SSH host
keys are not included. Stop the instance before creating or restoring.
SNAPSHOTHELP
}

lfa_migrate_usage() {
    cat <<'MIGRATEHELP'
Linux for Android - migrate instances between phones

Usage: lfa migrate <command> [options]

  export (out) [-i NAME] [-o FILE] [--label LABEL] [--no-state] [--force]
                           create a portable instance archive
                           (default output: ~/<instance>.lfa-migrate.tar.gz)
  verify (check) FILE      validate a migration archive
  import (in) FILE [-i NAME] [--force] [--no-state] [--no-pre-restore]
                           verify and import into a new instance, or replace
                           an existing one with --force
  help                     show this help

Options:
  -i, --instance NAME      source instance for export, target for import
  -o, --output FILE        output archive for export
      --label LABEL        archive label (default: migration timestamp)
      --no-state           skip LFA display/headless preferences
      --force              overwrite an existing output or target instance
      --no-pre-restore     skip the pre-restore snapshot before replacing an
                           existing target with --force
      --json               accepted for compatibility (verify prints text)

Migration archives use `lfa-snapshot-v1` with `kind: migration`, manifest
checksums and inner tar path validation. Import creates the target container
rootfs and restores LFA display/headless preferences under the target name;
boot hooks, PID/log state, slot state and guest SSH keys are never imported.
MIGRATEHELP
}

lfa_snapshot_json_escape() {
    local _s="${1:-}"
    _s="${_s//\\/\\\\}"
    _s="${_s//\"/\\\"}"
    _s="${_s//$'\t'/ }"
    _s="${_s//$'\r'/ }"
    _s="${_s//$'\n'/ }"
    printf '%s' "$_s"
}

lfa_snapshot_file_sha() {
    local _sha="" _rest=""
    read -r _sha _rest < <(sha256sum "$1" 2>/dev/null) || true
    printf '%s\n' "$_sha"
}

lfa_snapshot_file_bytes() {
    local _b=""
    _b="$(stat -c %s "$1" 2>/dev/null || true)"
    case "$_b" in ''|*[!0-9]*) _b="" ;; esac
    printf '%s\n' "$_b"
}

lfa_snapshot_manifest_get() { # $1 file, $2 string key
    local _file="$1" _key="$2" _line _rest _val
    [ -r "$_file" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            *"\"$_key\":"*)
                _rest="${_line#*\"$_key\":}"
                while [ "${_rest# }" != "$_rest" ]; do _rest="${_rest# }"; done
                while [ "${_rest#$'\t'}" != "$_rest" ]; do _rest="${_rest#$'\t'}"; done
                case "$_rest" in
                    \"*\"*)
                        _rest="${_rest#\"}"
                        _val="${_rest%%\"*}"
                        printf '%s\n' "$_val"
                        return 0 ;;
                esac ;;
        esac
    done < "$_file"
    return 0
}

lfa_snapshot_manifest_get_raw() { # $1 file, $2 numeric/boolean key
    local _file="$1" _key="$2" _line _rest _val
    [ -r "$_file" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            *"\"$_key\":"*)
                _rest="${_line#*\"$_key\":}"
                while [ "${_rest# }" != "$_rest" ]; do _rest="${_rest# }"; done
                while [ "${_rest#$'\t'}" != "$_rest" ]; do _rest="${_rest#$'\t'}"; done
                _val="${_rest%%,*}"
                while [ "${_val% }" != "$_val" ]; do _val="${_val% }"; done
                while [ "${_val%$'\r'}" != "$_val" ]; do _val="${_val%$'\r'}"; done
                printf '%s\n' "$_val"
                return 0 ;;
        esac
    done < "$_file"
    return 0
}

lfa_snapshot_conf_get() { # $1 conf file, $2 key
    [ -r "$1" ] || return 0
    sed -n "s/^$2=\"\{0,1\}\\([^\"]*\\)\"\{0,1\}$/\\1/p" "$1" 2>/dev/null | tail -n 1
}

lfa_snapshot_valid_name() {
    case "${1:-}" in
        ''|*[!A-Za-z0-9_.-]*|[!A-Za-z0-9]*) return 1 ;;
    esac
    return 0
}

lfa_snapshot_valid_label() {
    local _l="${1:-}"
    case "$_l" in
        ''|*[!A-Za-z0-9_.-]*|[!A-Za-z0-9]*) return 1 ;;
    esac
    [ "${#_l}" -le 96 ] || return 1
    return 0
}

lfa_snapshot_root() {
    if [ -n "${LFA_SNAPSHOT_ROOT:-}" ]; then
        printf '%s\n' "$LFA_SNAPSHOT_ROOT"
    else
        printf '%s/var/lib/lfa/snapshots\n' "$PREFIX"
    fi
}

lfa_snapshot_tmp_base() {
    printf '%s/lfa-snapshots\n' "${LFA_SNAPSHOT_TMP_ROOT:-$PREFIX/tmp}"
}

lfa_snapshot_dir() { # instance
    printf '%s/%s\n' "$(lfa_snapshot_root)" "$1"
}

lfa_snapshot_file() { # instance label
    printf '%s/%s.lfa-snapshot.tar.gz\n' "$(lfa_snapshot_dir "$1")" "$2"
}

lfa_snapshot_ensure_store() {
    local _root
    _root="$(lfa_snapshot_root)"
    mkdir -p "$_root" 2>/dev/null || {
        lfa_snapshot_error "Could not create snapshot directory $_root."
        return 1
    }
    chmod 700 "$_root" 2>/dev/null || true
    return 0
}

lfa_snapshot_ensure_instance_dir() { # instance
    local _dir
    lfa_snapshot_ensure_store || return 1
    _dir="$(lfa_snapshot_dir "$1")"
    mkdir -p "$_dir" 2>/dev/null || {
        lfa_snapshot_error "Could not create snapshot directory $_dir."
        return 1
    }
    chmod 700 "$_dir" 2>/dev/null || true
    return 0
}

lfa_snapshot_compression() {
    case "${LFA_SNAPSHOT_COMPRESSION:-}" in
        gzip|zstd) printf '%s\n' "$LFA_SNAPSHOT_COMPRESSION" ;;
        '')
            if command -v zstd >/dev/null 2>&1; then
                printf 'zstd\n'
            else
                printf 'gzip\n'
            fi ;;
        *) printf 'gzip\n' ;;
    esac
}

lfa_snapshot_rootfs_member() { # compression
    case "$1" in
        zstd) printf 'rootfs.tar.zst\n' ;;
        *) printf 'rootfs.tar.gz\n' ;;
    esac
}

lfa_snapshot_unique_label() { # instance base
    local _inst="$1" _base="$2" _dir _label _n=2
    _dir="$(lfa_snapshot_dir "$_inst")"
    _label="$_base"
    while [ -e "$_dir/$_label.lfa-snapshot.tar.gz" ]; do
        _label="${_base}-${_n}"
        _n=$((_n + 1))
    done
    printf '%s\n' "$_label"
}

lfa_snapshot_target_rootfs() { # instance
    local _inst="$1" _base _legacy
    _base="$(lfa_snapshot_root_prefix)/var/lib/proot-distro"
    if [ -d "$_base/containers/$_inst/rootfs" ]; then
        printf '%s\n' "$_base/containers/$_inst/rootfs"
    elif [ -d "$_base/installed-rootfs/$_inst" ]; then
        printf '%s\n' "$_base/installed-rootfs/$_inst"
    else
        printf '%s\n' "$_base/containers/$_inst/rootfs"
    fi
}

lfa_snapshot_root_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_snapshot_busy_reason() { # instance; print reason and return 0 when busy
    local _inst="$1" _c _pid _cmd _first _base _rootfs_pfx _legacy_pfx
    local -a _args=()
    if declare -F lfa_headless_pid_alive >/dev/null 2>&1 && \
       lfa_headless_pid_alive "$_inst" >/dev/null 2>&1; then
        printf 'headless server\n'
        return 0
    fi
    if declare -F lfa_slots_ssh_running_pid >/dev/null 2>&1 && \
       lfa_slots_ssh_running_pid "$_inst" >/dev/null 2>&1; then
        printf 'guest sshd\n'
        return 0
    fi
    _base="$(lfa_snapshot_root_prefix)/var/lib/proot-distro"
    _rootfs_pfx="$_base/containers/$_inst/"
    _legacy_pfx="$_base/installed-rootfs/$_inst/"
    for _c in /proc/[0-9]*/cmdline; do
        [ -r "$_c" ] || continue
        _pid="${_c#/proc/}"
        _pid="${_pid%/cmdline}"
        [ "$_pid" = "$$" ] && continue
        _args=()
        mapfile -d '' -t _args < "$_c" 2>/dev/null || true
        [ "${#_args[@]}" -gt 0 ] || continue
        _first="${_args[0]:-}"
        _cmd="${_args[*]}"
        # Match processes actually running inside the rootfs, or a proot /
        # proot-distro process whose arguments reference it. Do not match an
        # unrelated shell/editor whose command text merely mentions the path.
        case "$_cmd" in
            *"/containers/$_inst/"*|*"/installed-rootfs/$_inst/"*)
                case "$_cmd" in
                    *startxfce4*|*startlxde*|*mate-session*|*gnome-shell*|*start-gnome-session*)
                        printf 'desktop session\n'
                        return 0 ;;
                esac ;;
        esac
        case "$_first" in
            "$_rootfs_pfx"*|"$_legacy_pfx"*)
                printf 'running proot session\n'
                return 0 ;;
        esac
        case "$_first" in
            proot|*/proot|proot-distro|*/proot-distro)
                case "$_cmd" in
                    *"/containers/$_inst/"*|*"/installed-rootfs/$_inst/"*)
                        printf 'running proot session\n'
                        return 0 ;;
                esac ;;
        esac
    done
    return 1
}

lfa_snapshot_read_manifest() { # archive out_file
    local _arc="$1" _out="$2" _dir
    _dir="$(dirname "$_out")"
    mkdir -p "$_dir" 2>/dev/null || return 1
    tar -xOzf "$_arc" manifest.json 2>/dev/null > "$_out" || return 1
    [ -s "$_out" ]
}

lfa_snapshot_check_members() { # archive rootfs_member
    local _file="$1" _rootfile="$2" _lines _line _seen=" "
    _lines="$(tar -tzf "$_file" 2>/dev/null)" || return 1
    [ -n "$_lines" ] || return 1
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        case "$_line" in
            manifest.json|"$_rootfile"|lfa-config.tar.gz) ;;
            *) return 1 ;;
        esac
        case "$_seen" in
            *" $_line "*) return 1 ;;
        esac
        _seen="$_seen$_line "
    done <<< "$_lines"
    case "$_seen" in *" manifest.json "*) ;; *) return 1 ;; esac
    case "$_seen" in *" $_rootfile "*) ;; *) return 1 ;; esac
    case "$_seen" in *" lfa-config.tar.gz "*) ;; *) return 1 ;; esac
    return 0
}

lfa_snapshot_stream_sha() { # archive member
    local _sha="" _rest=""
    read -r _sha _rest < <(tar -xOzf "$1" "$2" 2>/dev/null | sha256sum) || true
    printf '%s\n' "$_sha"
}

lfa_snapshot_safe_names() { # stdin: tar member names; exit 1 if unsafe/empty
    awk '
        BEGIN { bad=0; n=0 }
        {
            n++
            line=$0
            sub(/^\.\//, "", line)
            if (line ~ /^\// || line ~ /(^|\/)\.\.(\/|$)/) bad=1
        }
        END { if (bad || n == 0) exit 1 }
    '
}

lfa_snapshot_verify_file() { # archive [expected_kind]
    local _file="$1" _expect="${2:-}" _tmp _manifest _fmt _kind _inst _label
    local _comp _rootfile _cfgfile _rootsha _cfgsha _rootbytes _cfgbytes
    local _cfgincluded _created _got _disk_kib
    [ -f "$_file" ] || { lfa_snapshot_error "Archive not found: $_file"; return 1; }
    _tmp="$(lfa_snapshot_tmp_base)/verify.$$"
    rm -rf "$_tmp" 2>/dev/null || true
    mkdir -p "$_tmp" 2>/dev/null || { lfa_snapshot_error "Could not create temporary directory."; return 1; }
    chmod 700 "$_tmp" 2>/dev/null || true
    _manifest="$_tmp/manifest.json"
    if ! tar -xOzf "$_file" manifest.json 2>/dev/null > "$_manifest" || [ ! -s "$_manifest" ]; then
        lfa_snapshot_error "Could not read manifest.json from archive."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _fmt="$(lfa_snapshot_manifest_get "$_manifest" format)"
    _kind="$(lfa_snapshot_manifest_get "$_manifest" kind)"
    _inst="$(lfa_snapshot_manifest_get "$_manifest" instance)"
    _label="$(lfa_snapshot_manifest_get "$_manifest" label)"
    _comp="$(lfa_snapshot_manifest_get "$_manifest" compression)"
    _rootfile="$(lfa_snapshot_manifest_get "$_manifest" rootfs_file)"
    _cfgfile="$(lfa_snapshot_manifest_get "$_manifest" config_file)"
    _rootsha="$(lfa_snapshot_manifest_get "$_manifest" rootfs_sha256)"
    _cfgsha="$(lfa_snapshot_manifest_get "$_manifest" config_sha256)"
    _rootbytes="$(lfa_snapshot_manifest_get_raw "$_manifest" rootfs_bytes)"
    _cfgbytes="$(lfa_snapshot_manifest_get_raw "$_manifest" config_bytes)"
    _disk_kib="$(lfa_snapshot_manifest_get_raw "$_manifest" rootfs_disk_kib)"
    _cfgincluded="$(lfa_snapshot_manifest_get_raw "$_manifest" config_included)"
    _created="$(lfa_snapshot_manifest_get "$_manifest" created)"
    if [ "$_fmt" != "$LFA_SNAPSHOT_FORMAT" ]; then
        lfa_snapshot_error "Unsupported or malformed snapshot manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    case "$_kind" in
        snapshot|migration) ;;
        *) lfa_snapshot_error "Unsupported or malformed snapshot manifest."; rm -rf "$_tmp" 2>/dev/null || true; return 1 ;;
    esac
    if [ -n "$_expect" ] && [ "$_kind" != "$_expect" ]; then
        lfa_snapshot_error "Archive is not a $_expect archive (found kind '$_kind')."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if ! lfa_snapshot_valid_name "$_inst" || ! lfa_snapshot_valid_label "$_label" || [ -z "$_created" ]; then
        lfa_snapshot_error "Unsupported or malformed snapshot manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    case "$_comp" in
        gzip|zstd) ;;
        *) lfa_snapshot_error "Unsupported or malformed snapshot manifest."; rm -rf "$_tmp" 2>/dev/null || true; return 1 ;;
    esac
    if [ "$_rootfile" != "$(lfa_snapshot_rootfs_member "$_comp")" ] || [ "$_cfgfile" != "lfa-config.tar.gz" ]; then
        lfa_snapshot_error "Unsupported or malformed snapshot manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    case "$_rootsha" in ''|*[!0-9a-f]*) lfa_snapshot_error "Unsupported or malformed snapshot manifest."; rm -rf "$_tmp" 2>/dev/null || true; return 1 ;; esac
    case "$_cfgsha" in ''|*[!0-9a-f]*) lfa_snapshot_error "Unsupported or malformed snapshot manifest."; rm -rf "$_tmp" 2>/dev/null || true; return 1 ;; esac
    [ "${#_rootsha}" -eq 64 ] && [ "${#_cfgsha}" -eq 64 ] || {
        lfa_snapshot_error "Unsupported or malformed snapshot manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    }
    case "$_rootbytes" in ''|*[!0-9]*) _rootbytes=0 ;; esac
    case "$_cfgbytes" in ''|*[!0-9]*) _cfgbytes=0 ;; esac
    if [ "$_rootbytes" -le 0 ] || [ "$_cfgbytes" -le 0 ] || \
       { [ "$_cfgincluded" != "true" ] && [ "$_cfgincluded" != "false" ]; } || \
       [ -z "$_disk_kib" ]; then
        lfa_snapshot_error "Unsupported or malformed snapshot manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    case "$_disk_kib" in
        ''|*[!0-9]*) lfa_snapshot_error "Unsupported or malformed snapshot manifest."; rm -rf "$_tmp" 2>/dev/null || true; return 1 ;;
    esac
    if ! lfa_snapshot_check_members "$_file" "$_rootfile"; then
        lfa_snapshot_error "Invalid archive member list (expected manifest.json, $_rootfile and lfa-config.tar.gz)."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _got="$(lfa_snapshot_stream_sha "$_file" "$_rootfile")"
    if [ "$_got" != "$_rootsha" ]; then
        lfa_snapshot_error "$_rootfile checksum mismatch."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _got="$(lfa_snapshot_stream_sha "$_file" lfa-config.tar.gz)"
    if [ "$_got" != "$_cfgsha" ]; then
        lfa_snapshot_error "lfa-config.tar.gz checksum mismatch."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if [ "$_comp" = "zstd" ] && ! command -v zstd >/dev/null 2>&1; then
        lfa_snapshot_error "zstd is required to read zstd-compressed archives."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if [ "$_comp" = "zstd" ]; then
        if ! ( set -o pipefail; tar -xOzf "$_file" "$_rootfile" 2>/dev/null | zstd -d -q 2>/dev/null | tar -tf - 2>/dev/null | lfa_snapshot_safe_names ); then
            lfa_snapshot_error "rootfs archive is unreadable or contains unsafe paths."
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
    else
        if ! ( set -o pipefail; tar -xOzf "$_file" "$_rootfile" 2>/dev/null | tar -tzf - 2>/dev/null | lfa_snapshot_safe_names ); then
            lfa_snapshot_error "rootfs archive is unreadable or contains unsafe paths."
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
    fi
    if ! ( set -o pipefail; tar -xOzf "$_file" lfa-config.tar.gz 2>/dev/null | tar -tzf - 2>/dev/null | lfa_snapshot_safe_names ); then
        lfa_snapshot_error "lfa-config.tar.gz is unreadable or contains unsafe paths."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    rm -rf "$_tmp" 2>/dev/null || true
    return 0
}

lfa_snapshot_archive_create() { # kind instance outfile label no_state
    local _kind="$1" _inst="$2" _outfile="$3" _label="$4" _no_state="${5:-0}"
    local _rootfs _conf _cf _distro _desktop _backend _now _comp _rootfile
    local _tmp _tbase _outdir _outtmp _avail _tmp_avail _root_kb _have_cfg=0 _dconf="" _hconf=""
    local -a _ex=()
    _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    if [ -z "$_rootfs" ] || [ ! -d "$_rootfs" ]; then
        lfa_snapshot_error "Rootfs not found for '$_inst'."
        return 1
    fi
    if [ ! -e "$_rootfs" ] || [ ! -r "$_rootfs" ]; then
        lfa_snapshot_error "Rootfs is not readable for '$_inst'."
        return 1
    fi
    _outdir="$(dirname "$_outfile")"
    mkdir -p "$_outdir" 2>/dev/null || {
        lfa_snapshot_error "Could not create output directory $_outdir."
        return 1
    }
    _root_kb="$(du -sk "$_rootfs" 2>/dev/null || true)"
    _root_kb="${_root_kb%%[!0-9]*}"
    case "$_root_kb" in ''|*[!0-9]*) _root_kb=0 ;; esac
    _tbase="$(lfa_snapshot_tmp_base)"
    mkdir -p "$_tbase" 2>/dev/null || {
        lfa_snapshot_error "Could not create snapshot temp directory."
        return 1
    }
    chmod 700 "$_tbase" 2>/dev/null || true
    if [ "${LFA_SNAPSHOT_SKIP_SPACE_CHECK:-0}" != "1" ]; then
        _tmp_avail="$(df -Pk "$_tbase" 2>/dev/null | awk 'NR==2 {print $4}')"
        _avail="$(df -Pk "$_outdir" 2>/dev/null | awk 'NR==2 {print $4}')"
        case "$_tmp_avail" in ''|*[!0-9]*) _tmp_avail=0 ;; esac
        case "$_avail" in ''|*[!0-9]*) _avail=0 ;; esac
        if [ "$_root_kb" -gt 0 ] && { [ "$_tmp_avail" -lt "$_root_kb" ] || [ "$_avail" -lt "$_root_kb" ]; }; then
            lfa_snapshot_error "Not enough free space for a full snapshot (need about ${_root_kb} KiB in the temp and output filesystems)."
            return 1
        fi
    fi
    _tmp="$_tbase/create.$$"
    rm -rf "$_tmp" 2>/dev/null || true
    mkdir -p "$_tmp/cfg/display" 2>/dev/null || {
        lfa_snapshot_error "Could not create snapshot staging directory."
        return 1
    }
    chmod 700 "$_tmp" "$_tmp/cfg" "$_tmp/cfg/display" 2>/dev/null || true
    if [ "$_no_state" != "1" ]; then
        if declare -F lfa_display_state_file >/dev/null 2>&1; then
            _dconf="$(lfa_display_state_file "$_inst")"
        else
            _dconf="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}/$_inst.conf"
        fi
        if [ -r "$_dconf" ]; then
            cp -f "$_dconf" "$_tmp/cfg/display/$_inst.conf" 2>/dev/null && \
                chmod 600 "$_tmp/cfg/display/$_inst.conf" 2>/dev/null && _have_cfg=1
        fi
        if declare -F lfa_headless_config >/dev/null 2>&1; then
            _hconf="$(lfa_headless_config "$_inst")"
        else
            _hconf="${LFA_HEADLESS_ROOT:-$PREFIX/var/lib/lfa/headless}/$_inst/config"
        fi
        if [ -r "$_hconf" ]; then
            sed 's/^AUTOSTART=.*/AUTOSTART=0/' "$_hconf" > "$_tmp/cfg/headless.conf" 2>/dev/null && \
                chmod 600 "$_tmp/cfg/headless.conf" 2>/dev/null && _have_cfg=1
        fi
    fi
    if ! tar -czf "$_tmp/lfa-config.tar.gz" -C "$_tmp/cfg" . 2>/dev/null; then
        lfa_snapshot_error "Could not archive LFA preferences."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _comp="$(lfa_snapshot_compression)"
    _rootfile="$(lfa_snapshot_rootfs_member "$_comp")"
    _ex=(
        '--exclude=./proc/*' '--exclude=./sys/*' '--exclude=./dev/*'
        '--exclude=./run/*' '--exclude=./tmp/*'
        '--exclude=./var/cache/apt/*' '--exclude=./var/lib/apt/lists/*'
        '--exclude=./var/log/*' '--exclude=./root/.cache/*'
        '--exclude=./home/*/.cache/*'
    )
    if [ "$_comp" = "zstd" ]; then
        if ! command -v zstd >/dev/null 2>&1; then
            lfa_snapshot_error "zstd is selected but not installed."
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
        if ! ( set -o pipefail; tar -cf - --ignore-failed-read -C "$_rootfs" "${_ex[@]}" . 2>/dev/null | zstd -1 -T1 -q > "$_tmp/$_rootfile" ); then
            lfa_snapshot_error "Could not archive the rootfs for $_inst."
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
    else
        if ! tar -czf "$_tmp/$_rootfile" --ignore-failed-read -C "$_rootfs" "${_ex[@]}" . 2>/dev/null; then
            lfa_snapshot_error "Could not archive the rootfs for $_inst."
            rm -rf "$_tmp" 2>/dev/null || true
            return 1
        fi
    fi
    _conf="$(pd_conf "$_inst" 2>/dev/null || true)"
    _distro="$(lfa_snapshot_conf_get "$_conf" DISTRO)"; [ -n "$_distro" ] || _distro="unknown"
    _desktop="$(lfa_snapshot_conf_get "$_conf" DE)"; [ -n "$_desktop" ] || _desktop="none"
    _backend="$(lfa_snapshot_conf_get "$_conf" SERVER)"; [ -n "$_backend" ] || _backend="none"
    _now="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || date)"
    cat > "$_tmp/manifest.json" <<MANIFEST
{
  "format": "$LFA_SNAPSHOT_FORMAT",
  "kind": "$(lfa_snapshot_json_escape "$_kind")",
  "lfa_version": "$(lfa_snapshot_json_escape "$LFA_VERSION")",
  "instance": "$(lfa_snapshot_json_escape "$_inst")",
  "label": "$(lfa_snapshot_json_escape "$_label")",
  "distro": "$(lfa_snapshot_json_escape "$_distro")",
  "desktop": "$(lfa_snapshot_json_escape "$_desktop")",
  "backend": "$(lfa_snapshot_json_escape "$_backend")",
  "created": "$(lfa_snapshot_json_escape "$_now")",
  "compression": "$(lfa_snapshot_json_escape "$_comp")",
  "config_included": $([ "$_have_cfg" = "1" ] && echo true || echo false),
  "rootfs_file": "$(lfa_snapshot_json_escape "$_rootfile")",
  "rootfs_sha256": "$(lfa_snapshot_file_sha "$_tmp/$_rootfile")",
  "rootfs_bytes": $(lfa_snapshot_file_bytes "$_tmp/$_rootfile"),
  "rootfs_disk_kib": $_root_kb,
  "config_file": "lfa-config.tar.gz",
  "config_sha256": "$(lfa_snapshot_file_sha "$_tmp/lfa-config.tar.gz")",
  "config_bytes": $(lfa_snapshot_file_bytes "$_tmp/lfa-config.tar.gz"),
  "excluded": "proc,sys,dev,run,tmp,var/cache/apt,var/lib/apt/lists,var/log,root/.cache,home/*/.cache"
}
MANIFEST
    chmod 600 "$_tmp/manifest.json" 2>/dev/null || true
    _outtmp="${_outfile}.tmp.$$"
    rm -f "$_outtmp" 2>/dev/null || true
    if ! ( umask 077; tar -czf "$_outtmp" -C "$_tmp" manifest.json "$_rootfile" lfa-config.tar.gz ) 2>/dev/null; then
        lfa_snapshot_error "Could not write archive: $_outfile"
        rm -f "$_outtmp" 2>/dev/null || true
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    chmod 600 "$_outtmp" 2>/dev/null || true
    if ! mv -f "$_outtmp" "$_outfile" 2>/dev/null; then
        lfa_snapshot_error "Could not move archive into place: $_outfile"
        rm -f "$_outtmp" 2>/dev/null || true
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    rm -rf "$_tmp" 2>/dev/null || true
    LFA_SNAPSHOT_LAST_DISTRO="$_distro"
    LFA_SNAPSHOT_LAST_DESKTOP="$_desktop"
    LFA_SNAPSHOT_LAST_BACKEND="$_backend"
    LFA_SNAPSHOT_LAST_COMPRESSION="$_comp"
    LFA_SNAPSHOT_LAST_HAVE_CFG="$_have_cfg"
    return 0
}

lfa_snapshot_restore_prefs() { # archive source_instance target_instance no_state
    local _arc="$1" _src_inst="$2" _target="$3" _no_state="${4:-0}"
    local _tmp _dconf_dst _dconf_src _hconf_dst _hconf_src
    [ "$_no_state" = "1" ] && return 0
    _tmp="$(lfa_snapshot_tmp_base)/prefs.$$"
    rm -rf "$_tmp" 2>/dev/null || true
    mkdir -p "$_tmp/cfg" 2>/dev/null || {
        lfa_snapshot_error "Could not create preferences staging directory."
        return 1
    }
    chmod 700 "$_tmp" "$_tmp/cfg" 2>/dev/null || true
    if ! ( set -o pipefail; tar -xOzf "$_arc" lfa-config.tar.gz 2>/dev/null | tar -xzf - -C "$_tmp/cfg" 2>/dev/null ); then
        lfa_snapshot_error "Could not extract LFA preferences from archive."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if declare -F lfa_display_state_file >/dev/null 2>&1; then
        _dconf_dst="$(lfa_display_state_file "$_target")"
    else
        _dconf_dst="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}/$_target.conf"
    fi
    _dconf_src="$_tmp/cfg/display/$_src_inst.conf"
    [ -r "$_dconf_src" ] || _dconf_src="$(ls "$_tmp/cfg/display"/*.conf 2>/dev/null | head -n 1 || true)"
    if [ -n "$_dconf_src" ] && [ -r "$_dconf_src" ]; then
        mkdir -p "$(dirname "$_dconf_dst")" 2>/dev/null || true
        chmod 700 "$(dirname "$_dconf_dst")" 2>/dev/null || true
        cp -f "$_dconf_src" "$_dconf_dst" 2>/dev/null && \
            chmod 600 "$_dconf_dst" 2>/dev/null || true
    fi
    if declare -F lfa_headless_config >/dev/null 2>&1; then
        _hconf_dst="$(lfa_headless_config "$_target")"
    else
        _hconf_dst="${LFA_HEADLESS_ROOT:-$PREFIX/var/lib/lfa/headless}/$_target/config"
    fi
    _hconf_src="$_tmp/cfg/headless.conf"
    if [ -r "$_hconf_src" ]; then
        mkdir -p "$(dirname "$_hconf_dst")" 2>/dev/null || true
        chmod 700 "$(dirname "$_hconf_dst")" 2>/dev/null || true
        sed 's/^AUTOSTART=.*/AUTOSTART=0/' "$_hconf_src" > "$_hconf_dst.tmp.$$" 2>/dev/null || true
        if [ -s "$_hconf_dst.tmp.$$" ]; then
            chmod 600 "$_hconf_dst.tmp.$$" 2>/dev/null || true
            mv -f "$_hconf_dst.tmp.$$" "$_hconf_dst" 2>/dev/null || rm -f "$_hconf_dst.tmp.$$" 2>/dev/null || true
        else
            rm -f "$_hconf_dst.tmp.$$" 2>/dev/null || true
        fi
    fi
    rm -rf "$_tmp" 2>/dev/null || true
    return 0
}

lfa_snapshot_replace_rootfs() { # archive compression rootfs_member target_rootfs
    local _arc="$1" _comp="$2" _rootfile="$3" _target="$4"
    local _parent _backup _had=0 _ok=0
    _parent="$(dirname "$_target")"
    mkdir -p "$_parent" 2>/dev/null || {
        lfa_snapshot_error "Could not create container directory $_parent."
        return 1
    }
    _backup="${_target}.lfa-snapshot-old.$$"
    rm -rf "$_backup" 2>/dev/null || true
    if [ -e "$_target" ]; then
        if ! mv "$_target" "$_backup" 2>/dev/null; then
            lfa_snapshot_error "Could not move existing rootfs aside: $_target"
            return 1
        fi
        _had=1
    fi
    mkdir -p "$_target" 2>/dev/null || {
        lfa_snapshot_error "Could not create new rootfs directory: $_target"
        [ "$_had" = "1" ] && mv "$_backup" "$_target" 2>/dev/null || true
        return 1
    }
    chmod 755 "$_target" 2>/dev/null || true
    if [ "$_comp" = "zstd" ]; then
        if ( set -o pipefail; tar -xOzf "$_arc" "$_rootfile" 2>/dev/null | zstd -d -q 2>/dev/null | tar -xf - -C "$_target" --no-same-owner --preserve-permissions 2>/dev/null ); then
            _ok=1
        fi
    else
        if ( set -o pipefail; tar -xOzf "$_arc" "$_rootfile" 2>/dev/null | tar -xzf - -C "$_target" --no-same-owner --preserve-permissions 2>/dev/null ); then
            _ok=1
        fi
    fi
    if [ "$_ok" != "1" ]; then
        lfa_snapshot_error "Could not extract rootfs archive into $_target."
        rm -rf "$_target" 2>/dev/null || true
        if [ "$_had" = "1" ]; then
            mv "$_backup" "$_target" 2>/dev/null || true
        fi
        return 1
    fi
    # Unreadable mount-point placeholders (some legacy Debian rootfs images
    # ship /dev as mode 000) are skipped by tar; recreate the standard
    # volatile directories so the restored guest can boot.
    local _d
    for _d in proc sys dev run; do
        if [ ! -e "$_target/$_d" ]; then
            mkdir -p "$_target/$_d" 2>/dev/null || true
            chmod 755 "$_target/$_d" 2>/dev/null || true
        fi
    done
    if [ ! -e "$_target/tmp" ]; then
        mkdir -p "$_target/tmp" 2>/dev/null || true
        chmod 1777 "$_target/tmp" 2>/dev/null || true
    fi
    if [ "$_had" = "1" ]; then
        rm -rf "$_backup" 2>/dev/null || true
    fi
    return 0
}

lfa_snapshot_check_target_space() { # target_rootfs disk_kib
    local _target="$1" _need="$2" _p _avail
    case "$_need" in ''|*[!0-9]*) _need=0 ;; esac
    [ "$_need" -gt 0 ] || return 0
    [ "${LFA_SNAPSHOT_SKIP_SPACE_CHECK:-0}" = "1" ] && return 0
    _p="$(dirname "$_target")"
    while [ -n "$_p" ] && [ ! -d "$_p" ] && [ "$_p" != "/" ]; do
        _p="$(dirname "$_p")"
    done
    [ -d "$_p" ] || _p="/"
    _avail="$(df -Pk "$_p" 2>/dev/null | awk 'NR==2 {print $4}')"
    case "$_avail" in ''|*[!0-9]*) _avail=0 ;; esac
    if [ "$_avail" -lt "$_need" ]; then
        lfa_snapshot_error "Not enough free space to extract rootfs (need about ${_need} KiB on the target filesystem, ${_avail} KiB available)."
        return 1
    fi
    return 0
}

lfa_snapshot_pre_restore() { # instance reason prefix
    local _inst="$1" _reason="${2:-restore}" _prefix="${3:-pre-restore}" _label _file
    lfa_snapshot_ensure_instance_dir "$_inst" || return 1
    _label="$(lfa_snapshot_unique_label "$_inst" "${_prefix}-$(date +%Y%m%d-%H%M%S)")"
    _file="$(lfa_snapshot_file "$_inst" "$_label")"
    if ! lfa_snapshot_archive_create snapshot "$_inst" "$_file" "$_label" 0; then
        lfa_snapshot_error "Could not create pre-$_reason snapshot for $_inst; operation aborted."
        return 1
    fi
    printf '%s\n' "$_label"
    return 0
}

lfa_snapshot_create_cmd() {
    local _inst="" _label="" _no_state=0 _force=0 _label_set=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --label)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _label="$2"; _label_set=1; shift 2 ;;
            --no-state) _no_state=1; shift ;;
            --force|-f) _force=1; shift ;;
            -h|--help) lfa_snapshot_usage; return 0 ;;
            *) echo "Unknown snapshot option: $1" >&2; return 2 ;;
        esac
    done
    _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
    local _busy _file
    if _busy="$(lfa_snapshot_busy_reason "$_inst")"; then
        lfa_snapshot_error "Instance '$_inst' is in use ($_busy); stop it before creating a snapshot."
        return 1
    fi
    lfa_snapshot_ensure_instance_dir "$_inst" || return 1
    if [ "$_label_set" = "1" ]; then
        lfa_snapshot_valid_label "$_label" || {
            lfa_snapshot_error "Invalid snapshot label: $_label"
            return 1
        }
        _file="$(lfa_snapshot_file "$_inst" "$_label")"
        if [ -e "$_file" ] && [ "$_force" != "1" ]; then
            lfa_snapshot_error "Snapshot already exists: $_file (use --force to overwrite)."
            return 1
        fi
    else
        _label="$(lfa_snapshot_unique_label "$_inst" "$(date +%Y%m%d-%H%M%S)")"
        _file="$(lfa_snapshot_file "$_inst" "$_label")"
    fi
    if ! lfa_snapshot_archive_create snapshot "$_inst" "$_file" "$_label" "$_no_state"; then
        return 1
    fi
    echo "[ok] Snapshot created: $_file"
    echo "     Instance: $_inst (${LFA_SNAPSHOT_LAST_DISTRO}, desktop ${LFA_SNAPSHOT_LAST_DESKTOP}, backend ${LFA_SNAPSHOT_LAST_BACKEND})"
    echo "     Label: $_label, compression: ${LFA_SNAPSHOT_LAST_COMPRESSION}"
    if [ "${LFA_SNAPSHOT_LAST_HAVE_CFG:-0}" = "1" ]; then
        echo "     Includes LFA display/headless preferences."
    else
        echo "     No LFA host preferences included."
    fi
    return 0
}

lfa_snapshot_list_cmd() {
    local _inst="" _json=0 _mf _file _inst_dir _d _line
    local -a _files=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_snapshot_usage; return 0 ;;
            *) echo "Unknown snapshot option: $1" >&2; return 2 ;;
        esac
    done
    if [ -n "$_inst" ]; then
        lfa_snapshot_valid_name "$_inst" || { lfa_snapshot_error "Invalid instance name: $_inst"; return 1; }
        _inst_dir="$(lfa_snapshot_dir "$_inst")"
        if [ -d "$_inst_dir" ]; then
            for _file in "$_inst_dir"/*.lfa-snapshot.tar.gz; do
                [ -f "$_file" ] && _files+=("$_file")
            done
        fi
    else
        for _d in "$(lfa_snapshot_root)"/*; do
            [ -d "$_d" ] || continue
            for _file in "$_d"/*.lfa-snapshot.tar.gz; do
                [ -f "$_file" ] && _files+=("$_file")
            done
        done
    fi
    _mf="$(lfa_snapshot_tmp_base)/list.$$.manifest"
    if [ "$_json" = "1" ]; then
        local _first=1 _bytes _fmt _kind _pinst _label _created _comp _cincl _distro _desktop _backend _lfaver
        printf '['
        for _file in ${_files[@]+"${_files[@]}"}; do
            if ! lfa_snapshot_read_manifest "$_file" "$_mf"; then
                lfa_snapshot_error "Could not read manifest from $_file."
                rm -f "$_mf" 2>/dev/null || true
                return 1
            fi
            _bytes="$(stat -c %s "$_file" 2>/dev/null || true)"
            _fmt="$(lfa_snapshot_manifest_get "$_mf" format)"
            _kind="$(lfa_snapshot_manifest_get "$_mf" kind)"
            _pinst="$(lfa_snapshot_manifest_get "$_mf" instance)"
            _label="$(lfa_snapshot_manifest_get "$_mf" label)"
            _created="$(lfa_snapshot_manifest_get "$_mf" created)"
            _comp="$(lfa_snapshot_manifest_get "$_mf" compression)"
            _cincl="$(lfa_snapshot_manifest_get_raw "$_mf" config_included)"
            _distro="$(lfa_snapshot_manifest_get "$_mf" distro)"
            _desktop="$(lfa_snapshot_manifest_get "$_mf" desktop)"
            _backend="$(lfa_snapshot_manifest_get "$_mf" backend)"
            _lfaver="$(lfa_snapshot_manifest_get "$_mf" lfa_version)"
            case "$_cincl" in true) _cincl=true ;; *) _cincl=false ;; esac
            [ "$_first" = "1" ] || printf ','
            printf '{"instance":"%s","label":"%s","file":"%s","format":"%s","kind":"%s","created":"%s","bytes":%s,"compression":"%s","config_included":%s,"distro":"%s","desktop":"%s","backend":"%s","lfa_version":"%s"}' \
                "$(lfa_snapshot_json_escape "$_pinst")" "$(lfa_snapshot_json_escape "$_label")" \
                "$(lfa_snapshot_json_escape "$_file")" "$(lfa_snapshot_json_escape "$_fmt")" \
                "$(lfa_snapshot_json_escape "$_kind")" "$(lfa_snapshot_json_escape "$_created")" \
                "${_bytes:-0}" "$(lfa_snapshot_json_escape "$_comp")" "$_cincl" \
                "$(lfa_snapshot_json_escape "$_distro")" "$(lfa_snapshot_json_escape "$_desktop")" \
                "$(lfa_snapshot_json_escape "$_backend")" "$(lfa_snapshot_json_escape "$_lfaver")"
            _first=0
        done
        printf ']\n'
        rm -f "$_mf" 2>/dev/null || true
        return 0
    fi
    if [ "${#_files[@]}" -eq 0 ]; then
        echo "No snapshots found."
        rm -f "$_mf" 2>/dev/null || true
        return 0
    fi
    echo "SNAPSHOTS"
    printf '%-16s %-28s %-20s %-10s %-5s %s\n' "INSTANCE" "LABEL" "CREATED" "SIZE" "COMP" "FILE"
    for _file in "${_files[@]}"; do
        if ! lfa_snapshot_read_manifest "$_file" "$_mf"; then
            echo "  (invalid manifest: $_file)" >&2
            continue
        fi
        _line="$(printf '%s|%s|%s|%s|%s' \
            "$(lfa_snapshot_manifest_get "$_mf" instance)" \
            "$(lfa_snapshot_manifest_get "$_mf" label)" \
            "$(lfa_snapshot_manifest_get "$_mf" created)" \
            "$(stat -c %s "$_file" 2>/dev/null || true)" \
            "$(lfa_snapshot_manifest_get "$_mf" compression)")"
        IFS='|' read -r _inst _label _created _bytes _comp <<< "$_line"
        printf '%-16s %-28s %-20s %-10s %-5s %s\n' "$_inst" "$_label" "$_created" "${_bytes:-0}" "${_comp:-gzip}" "$_file"
    done
    rm -f "$_mf" 2>/dev/null || true
    return 0
}

lfa_snapshot_resolve_inst_label() { # requested_inst label; prints inst
    local _inst="$1" _label="$2" _picked
    if [ -n "$_inst" ]; then
        lfa_snapshot_valid_name "$_inst" || { lfa_snapshot_error "Invalid instance name: $_inst"; return 1; }
        printf '%s\n' "$_inst"
        return 0
    fi
    _picked="$(lfa_slots_cli_pick_instance "" 2>/dev/null)" || return 1
    lfa_snapshot_valid_name "$_label" || { lfa_snapshot_error "Invalid snapshot label: $_label"; return 1; }
    printf '%s\n' "$_picked"
}

lfa_snapshot_verify_cmd() {
    local _inst="" _label=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_snapshot_usage; return 0 ;;
            -*) echo "Unknown snapshot option: $1" >&2; return 2 ;;
            *) if [ -z "$_label" ]; then _label="$1"; shift; else echo "Unexpected snapshot argument: $1" >&2; return 2; fi ;;
        esac
    done
    [ -n "$_label" ] || { echo "Usage: lfa snapshot verify [-i NAME] LABEL" >&2; return 2; }
    lfa_snapshot_valid_label "$_label" || { lfa_snapshot_error "Invalid snapshot label: $_label"; return 1; }
    _inst="$(lfa_snapshot_resolve_inst_label "$_inst" "$_label")" || return 1
    local _file
    _file="$(lfa_snapshot_file "$_inst" "$_label")"
    [ -f "$_file" ] || { lfa_snapshot_error "Snapshot not found: $_inst/$_label."; return 1; }
    lfa_snapshot_verify_file "$_file" snapshot || return 1
    echo "[ok] Snapshot verified: $_file"
    return 0
}

lfa_snapshot_restore_cmd() {
    local _inst="" _label="" _no_state=0 _no_pre=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --no-state) _no_state=1; shift ;;
            --no-pre-restore) _no_pre=1; shift ;;
            -h|--help) lfa_snapshot_usage; return 0 ;;
            -*) echo "Unknown snapshot option: $1" >&2; return 2 ;;
            *) if [ -z "$_label" ]; then _label="$1"; shift; else echo "Unexpected snapshot argument: $1" >&2; return 2; fi ;;
        esac
    done
    [ -n "$_label" ] || { echo "Usage: lfa snapshot restore [-i NAME] LABEL" >&2; return 2; }
    lfa_snapshot_valid_label "$_label" || { lfa_snapshot_error "Invalid snapshot label: $_label"; return 1; }
    _inst="$(lfa_snapshot_resolve_inst_label "$_inst" "$_label")" || return 1
    local _file _busy _mf _comp _rootfile _src_inst _pre_label="" _target _target_rootfs _disk_kib
    _file="$(lfa_snapshot_file "$_inst" "$_label")"
    [ -f "$_file" ] || { lfa_snapshot_error "Snapshot not found: $_inst/$_label."; return 1; }
    lfa_snapshot_verify_file "$_file" snapshot || return 1
    if _busy="$(lfa_snapshot_busy_reason "$_inst")"; then
        lfa_snapshot_error "Instance '$_inst' is in use ($_busy); stop it before restoring a snapshot."
        return 1
    fi
    _mf="$(lfa_snapshot_tmp_base)/restore.$$.manifest"
    if ! lfa_snapshot_read_manifest "$_file" "$_mf"; then
        lfa_snapshot_error "Could not read manifest.json from archive."
        return 1
    fi
    _comp="$(lfa_snapshot_manifest_get "$_mf" compression)"
    _rootfile="$(lfa_snapshot_manifest_get "$_mf" rootfs_file)"
    _src_inst="$(lfa_snapshot_manifest_get "$_mf" instance)"
    _disk_kib="$(lfa_snapshot_manifest_get_raw "$_mf" rootfs_disk_kib)"
    _target="$_inst"
    _target_rootfs="$(lfa_snapshot_target_rootfs "$_target")"
    if [ -e "$_target_rootfs" ] && [ "$_no_pre" != "1" ]; then
        _pre_label="$(lfa_snapshot_pre_restore "$_target" restore pre-restore)" || {
            rm -f "$_mf" 2>/dev/null || true
            return 1
        }
    fi
    if ! lfa_snapshot_check_target_space "$_target_rootfs" "$_disk_kib"; then
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    if ! lfa_snapshot_replace_rootfs "$_file" "$_comp" "$_rootfile" "$_target_rootfs"; then
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    if ! lfa_snapshot_restore_prefs "$_file" "$_src_inst" "$_target" "$_no_state"; then
        lfa_snapshot_error "Rootfs restored, but LFA preferences could not be restored."
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    rm -f "$_mf" 2>/dev/null || true
    echo "[ok] Snapshot restored for $_target: $_label."
    echo "     Rootfs: $_target_rootfs"
    if [ -n "$_pre_label" ]; then
        echo "     Pre-restore snapshot: $_pre_label"
    elif [ "$_no_pre" = "1" ]; then
        echo "     Pre-restore snapshot: skipped (--no-pre-restore)"
    else
        echo "     Pre-restore snapshot: not needed (no existing rootfs)"
    fi
    return 0
}

lfa_snapshot_delete_cmd() {
    local _inst="" _label="" _file
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_snapshot_usage; return 0 ;;
            -*) echo "Unknown snapshot option: $1" >&2; return 2 ;;
            *) if [ -z "$_label" ]; then _label="$1"; shift; else echo "Unexpected snapshot argument: $1" >&2; return 2; fi ;;
        esac
    done
    [ -n "$_label" ] || { echo "Usage: lfa snapshot delete [-i NAME] LABEL" >&2; return 2; }
    lfa_snapshot_valid_label "$_label" || { lfa_snapshot_error "Invalid snapshot label: $_label"; return 1; }
    _inst="$(lfa_snapshot_resolve_inst_label "$_inst" "$_label")" || return 1
    _file="$(lfa_snapshot_file "$_inst" "$_label")"
    [ -f "$_file" ] || { lfa_snapshot_error "Snapshot not found: $_inst/$_label."; return 1; }
    rm -f "$_file" 2>/dev/null || { lfa_snapshot_error "Could not delete snapshot: $_file"; return 1; }
    rmdir "$(lfa_snapshot_dir "$_inst")" 2>/dev/null || true
    echo "[ok] Snapshot deleted: $_inst/$_label."
    return 0
}

lfa_snapshot_cmd() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        create|make) lfa_snapshot_create_cmd "$@" ;;
        list|ls) lfa_snapshot_list_cmd "$@" ;;
        verify|check) lfa_snapshot_verify_cmd "$@" ;;
        restore|rollback) lfa_snapshot_restore_cmd "$@" ;;
        delete|rm) lfa_snapshot_delete_cmd "$@" ;;
        help|-h|--help) lfa_snapshot_usage ;;
        *) echo "Unknown snapshot command: $_sub" >&2; lfa_snapshot_usage >&2; return 2 ;;
    esac
}

lfa_migrate_export_cmd() {
    local _inst="" _out="" _label="" _label_set=0 _no_state=0 _force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -o|--out|--output)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _out="$2"; shift 2 ;;
            --label)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _label="$2"; _label_set=1; shift 2 ;;
            --no-state) _no_state=1; shift ;;
            --force|-f) _force=1; shift ;;
            -h|--help) lfa_migrate_usage; return 0 ;;
            *) echo "Unknown migrate option: $1" >&2; return 2 ;;
        esac
    done
    _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
    local _busy _outfile
    if _busy="$(lfa_snapshot_busy_reason "$_inst")"; then
        lfa_snapshot_error "Instance '$_inst' is in use ($_busy); stop it before exporting."
        return 1
    fi
    if [ "$_label_set" = "1" ]; then
        lfa_snapshot_valid_label "$_label" || { lfa_snapshot_error "Invalid archive label: $_label"; return 1; }
    else
        _label="migration-$(date +%Y%m%d-%H%M%S)"
    fi
    _outfile="${_out:-$HOME/${_inst}.lfa-migrate.tar.gz}"
    if [ -e "$_outfile" ] && [ "$_force" != "1" ]; then
        lfa_snapshot_error "Output exists: $_outfile (use --force to overwrite)."
        return 1
    fi
    if ! lfa_snapshot_archive_create migration "$_inst" "$_outfile" "$_label" "$_no_state"; then
        return 1
    fi
    echo "[ok] Migration archive created: $_outfile"
    echo "     Instance: $_inst (${LFA_SNAPSHOT_LAST_DISTRO}, desktop ${LFA_SNAPSHOT_LAST_DESKTOP}, backend ${LFA_SNAPSHOT_LAST_BACKEND})"
    echo "     Label: $_label, compression: ${LFA_SNAPSHOT_LAST_COMPRESSION}"
    if [ "${LFA_SNAPSHOT_LAST_HAVE_CFG:-0}" = "1" ]; then
        echo "     Includes LFA display/headless preferences."
    else
        echo "     No LFA host preferences included."
    fi
    return 0
}

lfa_migrate_verify_cmd() {
    local _file="" _json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_migrate_usage; return 0 ;;
            -*) echo "Unknown migrate option: $1" >&2; return 2 ;;
            *) if [ -z "$_file" ]; then _file="$1"; shift; else echo "Unexpected migrate argument: $1" >&2; return 2; fi ;;
        esac
    done
    : "$_json"
    [ -n "$_file" ] || { echo "Usage: lfa migrate verify FILE" >&2; return 2; }
    lfa_snapshot_verify_file "$_file" migration || return 1
    echo "[ok] Migration archive verified: $_file"
    return 0
}

lfa_migrate_import_cmd() {
    local _inst="" _file="" _force=0 _no_state=0 _no_pre=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --force|-f) _force=1; shift ;;
            --no-state) _no_state=1; shift ;;
            --no-pre-restore) _no_pre=1; shift ;;
            -h|--help) lfa_migrate_usage; return 0 ;;
            -*) echo "Unknown migrate option: $1" >&2; return 2 ;;
            *) if [ -z "$_file" ]; then _file="$1"; shift; else echo "Unexpected migrate argument: $1" >&2; return 2; fi ;;
        esac
    done
    [ -n "$_file" ] || { echo "Usage: lfa migrate import FILE [-i NAME]" >&2; return 2; }
    lfa_snapshot_verify_file "$_file" migration || return 1
    local _mf _src_inst _label _comp _rootfile _target _target_rootfs _busy _pre_label="" _had=0 _disk_kib
    _mf="$(lfa_snapshot_tmp_base)/import.$$.manifest"
    if ! lfa_snapshot_read_manifest "$_file" "$_mf"; then
        lfa_snapshot_error "Could not read manifest.json from archive."
        return 1
    fi
    _src_inst="$(lfa_snapshot_manifest_get "$_mf" instance)"
    _label="$(lfa_snapshot_manifest_get "$_mf" label)"
    _comp="$(lfa_snapshot_manifest_get "$_mf" compression)"
    _rootfile="$(lfa_snapshot_manifest_get "$_mf" rootfs_file)"
    _disk_kib="$(lfa_snapshot_manifest_get_raw "$_mf" rootfs_disk_kib)"
    _target="${_inst:-$_src_inst}"
    lfa_snapshot_valid_name "$_target" || {
        lfa_snapshot_error "Invalid target instance name: $_target"
        rm -f "$_mf" 2>/dev/null || true
        return 1
    }
    _target_rootfs="$(lfa_snapshot_target_rootfs "$_target")"
    if [ -e "$_target_rootfs" ]; then
        _had=1
        if [ "$_force" != "1" ]; then
            lfa_snapshot_error "Instance '$_target' already exists (use --force to replace it)."
            rm -f "$_mf" 2>/dev/null || true
            return 1
        fi
    fi
    if [ "$_had" = "1" ] || [ "$(pd_instances 2>/dev/null | grep -Fx -- "$_target" || true)" = "$_target" ]; then
        if _busy="$(lfa_snapshot_busy_reason "$_target")"; then
            lfa_snapshot_error "Instance '$_target' is in use ($_busy); stop it before importing."
            rm -f "$_mf" 2>/dev/null || true
            return 1
        fi
    fi
    if [ "$_had" = "1" ] && [ "$_no_pre" != "1" ]; then
        _pre_label="$(lfa_snapshot_pre_restore "$_target" import pre-restore)" || {
            rm -f "$_mf" 2>/dev/null || true
            return 1
        }
    fi
    if ! lfa_snapshot_check_target_space "$_target_rootfs" "$_disk_kib"; then
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    if ! lfa_snapshot_replace_rootfs "$_file" "$_comp" "$_rootfile" "$_target_rootfs"; then
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    if [ "$_had" = "1" ]; then
        if declare -F lfa_slots_remove >/dev/null 2>&1; then
            lfa_slots_remove "$_target" >/dev/null 2>&1 || true
        fi
        if declare -F lfa_headless_remove >/dev/null 2>&1; then
            lfa_headless_remove "$_target" >/dev/null 2>&1 || true
        fi
    fi
    if ! lfa_snapshot_restore_prefs "$_file" "$_src_inst" "$_target" "$_no_state"; then
        lfa_snapshot_error "Rootfs imported, but LFA preferences could not be restored."
        rm -f "$_mf" 2>/dev/null || true
        return 1
    fi
    rm -f "$_mf" 2>/dev/null || true
    echo "[ok] Migration imported as $_target."
    echo "     Rootfs: $_target_rootfs"
    echo "     Source archive: $_label (instance $_src_inst)"
    if [ -n "$_pre_label" ]; then
        echo "     Pre-restore snapshot: $_pre_label"
    fi
    return 0
}

lfa_migrate_cmd() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        export|out) lfa_migrate_export_cmd "$@" ;;
        verify|check) lfa_migrate_verify_cmd "$@" ;;
        import|in) lfa_migrate_import_cmd "$@" ;;
        help|-h|--help) lfa_migrate_usage ;;
        *) echo "Unknown migrate command: $_sub" >&2; lfa_migrate_usage >&2; return 2 ;;
    esac
}
