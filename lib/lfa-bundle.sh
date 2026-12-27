#!/bin/bash
# Portable LFA bundles (`lfa bundle`).
#
# A bundle is one .lfa-bundle.tar.gz holding:
#   manifest.json       format/version/instance metadata and SHA-256 values
#   rootfs.tar.gz       the instance rootfs (home, packages and guest configs)
#   lfa-config.tar.gz   optional LFA host-side display/headless preferences
#
# `create` builds the archive atomically with mode 0600 (it can contain home
# files and keys). `info` reads only the manifest; `verify` validates the
# archive member list, checksums and inner tar paths; `restore` verifies first,
# extracts into a new proot-distro container, and refuses to overwrite an
# existing instance unless --force is given. Host-side configs are restored
# without autostart/PID/log state, and headless autostart is forced off.

lfa_bundle_error() {
    echo "[!] $*" >&2
}

lfa_bundle_usage() {
    cat <<'BUNDLEHELP'
Linux for Android - portable instance bundles

Usage: lfa bundle <command> [options]

  create (make) [-i NAME] [-o FILE] [--no-state] [--force]
                           pack an installed instance into a portable bundle
                           (default output: ~/<instance>.lfa-bundle.tar.gz)
  info (inspect) FILE [--json]
                           show bundle manifest metadata without unpacking
  verify (check) FILE      validate members, checksums and inner tar paths
  restore (import) FILE [-i NAME] [--force] [--no-state]
                           verify and restore a bundle as a new instance
                           (or overwrite with --force; stops the target first)
  help                     show this help

Options:
  -i, --instance NAME      source instance for create, target name for restore
  -o, --output FILE        output bundle path for create
      --no-state           create/restore the rootfs only (skip LFA host
                           display/headless preferences)
      --force              overwrite an existing output file or target instance
      --json               print the manifest JSON in info

A bundle format is `lfa-bundle-v1` and contains manifest.json, rootfs.tar.gz
and lfa-config.tar.gz. Checksums are SHA-256 of the two inner archives. The
archive is created mode 0600 because the rootfs includes guest home files.
Restoring creates a new container, keeps display and headless preferences
(if present), never imports boot hooks or PID/log files, and forces headless
autostart off; slots are reallocated lazily on first use. Termux's own sshd
and unrelated instances are never modified.
BUNDLEHELP
}

lfa_bundle_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_bundle_file_sha() {
    sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

lfa_bundle_file_bytes() {
    wc -c < "$1" 2>/dev/null | tr -d ' \r\n'
}

lfa_bundle_manifest_get() { # $1 file, $2 string key
    sed -n "s/^[[:space:]]*\"$2\":[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$1" 2>/dev/null | head -n 1
}

lfa_bundle_manifest_get_raw() { # $1 file, $2 numeric/boolean key
    sed -n "s/^[[:space:]]*\"$2\":[[:space:]]*\\([^,]*\\),\{0,1\}$/\\1/p" "$1" 2>/dev/null | head -n 1
}

lfa_bundle_conf_get() { # $1 conf file, $2 key
    [ -r "$1" ] || return 0
    sed -n "s/^$2=\"\{0,1\}\\([^\"]*\\)\"\{0,1\}$/\\1/p" "$1" 2>/dev/null | tail -n 1
}

lfa_bundle_valid_name() {
    case "${1:-}" in
        ''|*[!A-Za-z0-9_.-]*) return 1 ;;
        [!A-Za-z0-9]*) return 1 ;;
    esac
    return 0
}

lfa_bundle_check_members() { # $1 bundle -> prints normalized members, rejects unknown/unsafe/duplicate
    local _file="$1" _lines _line _seen=" "
    _lines="$(tar -tzf "$_file" 2>/dev/null)" || return 1
    [ -n "$_lines" ] || return 1
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        _line="${_line#./}"
        case "$_line" in
            manifest.json|rootfs.tar.gz|lfa-config.tar.gz) ;;
            *) return 1 ;;
        esac
        case "$_seen" in
            *" $_line "*) return 1 ;;
        esac
        _seen="$_seen$_line "
        printf '%s\n' "$_line"
    done <<< "$_lines"
    return 0
}

# Verify outer member names, manifest format and SHA-256 values by streaming
# inner archive contents (does not extract large archives to disk).
lfa_bundle_verify_file() { # $1 bundle
    local _file="$1" _members _tmp _manifest _fmt _instance _rootfs_file _cfg_file
    local _rootfs_sha _cfg_sha _got
    [ -f "$_file" ] || { lfa_bundle_error "Bundle not found: $_file"; return 1; }
    _members="$(lfa_bundle_check_members "$_file")" || {
        lfa_bundle_error "Invalid bundle member list (expected manifest.json, rootfs.tar.gz and lfa-config.tar.gz)."
        return 1
    }
    grep -Fxq 'manifest.json' <<< "$_members" || { lfa_bundle_error "Bundle is missing manifest.json."; return 1; }
    grep -Fxq 'rootfs.tar.gz' <<< "$_members" || { lfa_bundle_error "Bundle is missing rootfs.tar.gz."; return 1; }
    grep -Fxq 'lfa-config.tar.gz' <<< "$_members" || { lfa_bundle_error "Bundle is missing lfa-config.tar.gz."; return 1; }
    _tmp="${LFA_BUNDLE_TMP_ROOT:-$PREFIX/tmp}/lfa-bundle-verify.$$"
    rm -rf "$_tmp" 2>/dev/null || true
    mkdir -p "$_tmp" 2>/dev/null || { lfa_bundle_error "Could not create temporary directory."; return 1; }
    chmod 700 "$_tmp" 2>/dev/null || true
    if ! tar -xzf "$_file" -C "$_tmp" manifest.json 2>/dev/null; then
        lfa_bundle_error "Could not extract manifest.json."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _manifest="$_tmp/manifest.json"
    _fmt="$(lfa_bundle_manifest_get "$_manifest" format)"
    _instance="$(lfa_bundle_manifest_get "$_manifest" instance)"
    _rootfs_file="$(lfa_bundle_manifest_get "$_manifest" rootfs_file)"
    _cfg_file="$(lfa_bundle_manifest_get "$_manifest" config_file)"
    if [ "$_fmt" != "lfa-bundle-v1" ] || [ "$_rootfs_file" != "rootfs.tar.gz" ] || [ "$_cfg_file" != "lfa-config.tar.gz" ]; then
        lfa_bundle_error "Unsupported or malformed bundle manifest."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if ! lfa_bundle_valid_name "$_instance"; then
        lfa_bundle_error "Bundle manifest has an invalid instance name."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _rootfs_sha="$(lfa_bundle_manifest_get "$_manifest" rootfs_sha256)"
    _cfg_sha="$(lfa_bundle_manifest_get "$_manifest" config_sha256)"
    if [ -z "$_rootfs_sha" ] || [ -z "$_cfg_sha" ]; then
        lfa_bundle_error "Bundle manifest is missing checksums."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _got="$(tar -xOzf "$_file" rootfs.tar.gz 2>/dev/null | sha256sum | awk '{print $1}')"
    if [ "$_got" != "$_rootfs_sha" ]; then
        lfa_bundle_error "rootfs.tar.gz checksum mismatch."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    _got="$(tar -xOzf "$_file" lfa-config.tar.gz 2>/dev/null | sha256sum | awk '{print $1}')"
    if [ "$_got" != "$_cfg_sha" ]; then
        lfa_bundle_error "lfa-config.tar.gz checksum mismatch."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    # Validate inner tar path safety and readability without extracting.
    if ! tar -xOzf "$_file" rootfs.tar.gz 2>/dev/null | tar -tzf - 2>/dev/null | awk '
        BEGIN { bad=0; n=0 }
        { n++; if ($0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) bad=1 }
        END { if (bad || n == 0) exit 1 }
    '; then
        lfa_bundle_error "rootfs.tar.gz is unreadable or contains unsafe paths."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    if ! tar -xOzf "$_file" lfa-config.tar.gz 2>/dev/null | tar -tzf - 2>/dev/null | awk '
        BEGIN { bad=0; n=0 }
        { n++; if ($0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) bad=1 }
        END { if (bad || n == 0) exit 1 }
    '; then
        lfa_bundle_error "lfa-config.tar.gz is unreadable or contains unsafe paths."
        rm -rf "$_tmp" 2>/dev/null || true
        return 1
    fi
    rm -rf "$_tmp" 2>/dev/null || true
    return 0
}

lfa_bundle_show_info() { # $1 manifest, $2 json flag
    local _m="$1" _json="${2:-0}"
    if [ "$_json" = "1" ]; then
        cat "$_m"
        return 0
    fi
    echo "format:          $(lfa_bundle_manifest_get "$_m" format)"
    echo "lfa version:     $(lfa_bundle_manifest_get "$_m" lfa_version)"
    echo "instance:        $(lfa_bundle_manifest_get "$_m" instance)"
    echo "created:         $(lfa_bundle_manifest_get "$_m" created)"
    echo "distro:          $(lfa_bundle_manifest_get "$_m" distro)"
    echo "desktop:         $(lfa_bundle_manifest_get "$_m" desktop)"
    echo "backend:         $(lfa_bundle_manifest_get "$_m" backend)"
    echo "config included: $(lfa_bundle_manifest_get_raw "$_m" config_included)"
    echo "rootfs sha256:   $(lfa_bundle_manifest_get "$_m" rootfs_sha256)"
    echo "rootfs bytes:    $(lfa_bundle_manifest_get_raw "$_m" rootfs_bytes)"
    echo "config sha256:   $(lfa_bundle_manifest_get "$_m" config_sha256)"
    echo "config bytes:    $(lfa_bundle_manifest_get_raw "$_m" config_bytes)"
}

lfa_bundle_cmd() {
    local _sub="" _inst="" _out="" _no_state=0 _force=0 _json=0 _file=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -o|--output)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _out="$2"; shift 2 ;;
            --no-state) _no_state=1; shift ;;
            --force|-f) _force=1; shift ;;
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_bundle_usage; return 0 ;;
            --) shift; break ;;
            -*) echo "Unknown bundle option: $1" >&2; return 2 ;;
            *)
                if [ -z "$_sub" ]; then _sub="$1"; shift
                elif [ -z "$_file" ]; then _file="$1"; shift
                else echo "Unexpected bundle argument: $1" >&2; return 2
                fi ;;
        esac
    done
    [ -n "$_sub" ] || _sub="help"
    case "$_sub" in
        make|pack|export) _sub=create ;; in|inspect) _sub=info ;;
        check|verify-file) _sub=verify ;; import|load) _sub=restore ;;
    esac
    case "$_sub" in
        help) lfa_bundle_usage; return 0 ;;
        create)
            _inst="$(lfa_slots_cli_pick_instance "$_inst")" || return 1
            local _rootfs _cf _tmp _outfile _cfgdir _have_cfg=0 _now _distro _desktop _backend
            _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
            if [ -z "$_rootfs" ] || [ ! -d "$_rootfs" ]; then
                lfa_bundle_error "Rootfs not found for '$_inst'."
                return 1
            fi
            _outfile="${_out:-$HOME/${_inst}.lfa-bundle.tar.gz}"
            if [ -e "$_outfile" ] && [ "$_force" != "1" ]; then
                lfa_bundle_error "Output exists: $_outfile (use --force to overwrite)."
                return 1
            fi
            mkdir -p "$(dirname "$_outfile")" 2>/dev/null || { lfa_bundle_error "Could not create output directory."; return 1; }
            _tmp="${LFA_BUNDLE_TMP_ROOT:-$PREFIX/tmp}/lfa-bundle-create.$$"
            rm -rf "$_tmp" 2>/dev/null || true
            mkdir -p "$_tmp/cfg/display" 2>/dev/null || { lfa_bundle_error "Could not create bundle staging directory."; return 1; }
            chmod 700 "$_tmp" "$_tmp/cfg" "$_tmp/cfg/display" 2>/dev/null || true
            echo "[*] Packing rootfs for $_inst..."
            if ! tar -czf "$_tmp/rootfs.tar.gz" --ignore-failed-read -C "$_rootfs" . 2>/dev/null; then
                lfa_bundle_error "Could not archive the rootfs for $_inst."
                rm -rf "$_tmp" 2>/dev/null || true
                return 1
            fi
            if [ "$_no_state" != "1" ]; then
                local _dconf="" _hconf=""
                if declare -F lfa_display_state_file >/dev/null 2>&1; then
                    _dconf="$(lfa_display_state_file "$_inst")"
                else
                    _dconf="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}/$_inst.conf"
                fi
                if [ -r "$_dconf" ]; then
                    cp -f "$_dconf" "$_tmp/cfg/display/$_inst.conf" 2>/dev/null && chmod 600 "$_tmp/cfg/display/$_inst.conf" 2>/dev/null && _have_cfg=1
                fi
                if declare -F lfa_headless_config >/dev/null 2>&1; then
                    _hconf="$(lfa_headless_config "$_inst")"
                else
                    _hconf="${LFA_HEADLESS_ROOT:-$PREFIX/var/lib/lfa/headless}/$_inst/config"
                fi
                if [ -r "$_hconf" ]; then
                    sed 's/^AUTOSTART=.*/AUTOSTART=0/' "$_hconf" > "$_tmp/cfg/headless.conf" 2>/dev/null && chmod 600 "$_tmp/cfg/headless.conf" 2>/dev/null && _have_cfg=1
                fi
            fi
            tar -czf "$_tmp/lfa-config.tar.gz" -C "$_tmp/cfg" . 2>/dev/null || {
                lfa_bundle_error "Could not archive LFA preferences."
                rm -rf "$_tmp" 2>/dev/null || true
                return 1
            }
            _cf="$(pd_conf "$_inst" 2>/dev/null || true)"
            _distro="$(lfa_bundle_conf_get "$_cf" DISTRO)"; [ -n "$_distro" ] || _distro="unknown"
            _desktop="$(lfa_bundle_conf_get "$_cf" DE)"; [ -n "$_desktop" ] || _desktop="none"
            _backend="$(lfa_bundle_conf_get "$_cf" SERVER)"; [ -n "$_backend" ] || _backend="none"
            _now="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || date)"
            cat > "$_tmp/manifest.json" <<MANIFEST
{
  "format": "lfa-bundle-v1",
  "lfa_version": "$(lfa_bundle_json_escape "$LFA_VERSION")",
  "instance": "$(lfa_bundle_json_escape "$_inst")",
  "distro": "$(lfa_bundle_json_escape "$_distro")",
  "desktop": "$(lfa_bundle_json_escape "$_desktop")",
  "backend": "$(lfa_bundle_json_escape "$_backend")",
  "created": "$(lfa_bundle_json_escape "$_now")",
  "config_included": $([ "$_have_cfg" = "1" ] && echo true || echo false),
  "rootfs_file": "rootfs.tar.gz",
  "rootfs_sha256": "$(lfa_bundle_file_sha "$_tmp/rootfs.tar.gz")",
  "rootfs_bytes": $(lfa_bundle_file_bytes "$_tmp/rootfs.tar.gz"),
  "config_file": "lfa-config.tar.gz",
  "config_sha256": "$(lfa_bundle_file_sha "$_tmp/lfa-config.tar.gz")",
  "config_bytes": $(lfa_bundle_file_bytes "$_tmp/lfa-config.tar.gz")
}
MANIFEST
            chmod 600 "$_tmp/manifest.json" 2>/dev/null || true
            local _tmpout="$_outfile.tmp.$$"
            rm -f "$_tmpout" 2>/dev/null || true
            if ! ( umask 077; tar -czf "$_tmpout" -C "$_tmp" manifest.json rootfs.tar.gz lfa-config.tar.gz ) 2>/dev/null; then
                lfa_bundle_error "Could not write bundle archive."
                rm -f "$_tmpout" 2>/dev/null || true
                rm -rf "$_tmp" 2>/dev/null || true
                return 1
            fi
            chmod 600 "$_tmpout" 2>/dev/null || true
            mv -f "$_tmpout" "$_outfile" 2>/dev/null || {
                lfa_bundle_error "Could not move bundle into place: $_outfile"
                rm -f "$_tmpout" 2>/dev/null || true
                rm -rf "$_tmp" 2>/dev/null || true
                return 1
            }
            rm -rf "$_tmp" 2>/dev/null || true
            echo "[ok] Bundle created: $_outfile"
            echo "     Instance: $_inst ($_distro, desktop $_desktop, backend $_backend)"
            if [ "$_have_cfg" = "1" ]; then
                echo "     Includes LFA display/headless preferences."
            else
                echo "     No LFA host preferences included."
            fi
            ;;
        info)
            [ -n "$_file" ] || { echo "Usage: lfa bundle info FILE" >&2; return 2; }
            [ -f "$_file" ] || { lfa_bundle_error "Bundle not found: $_file"; return 1; }
            lfa_bundle_check_members "$_file" >/dev/null 2>&1 || {
                lfa_bundle_error "Invalid bundle member list."
                return 1
            }
            local _tmpinfo="${LFA_BUNDLE_TMP_ROOT:-$PREFIX/tmp}/lfa-bundle-info.$$"
            rm -rf "$_tmpinfo" 2>/dev/null || true
            mkdir -p "$_tmpinfo" 2>/dev/null || { lfa_bundle_error "Could not create temporary directory."; return 1; }
            if ! tar -xzf "$_file" -C "$_tmpinfo" manifest.json 2>/dev/null; then
                lfa_bundle_error "Could not extract manifest.json."
                rm -rf "$_tmpinfo" 2>/dev/null || true
                return 1
            fi
            if [ "$(lfa_bundle_manifest_get "$_tmpinfo/manifest.json" format)" != "lfa-bundle-v1" ]; then
                lfa_bundle_error "Unsupported or malformed bundle manifest."
                rm -rf "$_tmpinfo" 2>/dev/null || true
                return 1
            fi
            lfa_bundle_show_info "$_tmpinfo/manifest.json" "$_json"
            rm -rf "$_tmpinfo" 2>/dev/null || true
            ;;
        verify)
            [ -n "$_file" ] || { echo "Usage: lfa bundle verify FILE" >&2; return 2; }
            lfa_bundle_verify_file "$_file" || return 1
            echo "[ok] Bundle verified: $_file"
            ;;
        restore)
            [ -n "$_file" ] || { echo "Usage: lfa bundle restore FILE" >&2; return 2; }
            lfa_bundle_verify_file "$_file" || return 1
            local _tmpres="${LFA_BUNDLE_TMP_ROOT:-$PREFIX/tmp}/lfa-bundle-restore.$$"
            rm -rf "$_tmpres" 2>/dev/null || true
            mkdir -p "$_tmpres" 2>/dev/null || { lfa_bundle_error "Could not create temporary directory."; return 1; }
            chmod 700 "$_tmpres" 2>/dev/null || true
            if ! tar -xzf "$_file" -C "$_tmpres" manifest.json rootfs.tar.gz lfa-config.tar.gz 2>/dev/null; then
                lfa_bundle_error "Could not unpack bundle."
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            fi
            local _manifest="$_tmpres/manifest.json" _src_inst _target _old_inst
            _src_inst="$(lfa_bundle_manifest_get "$_manifest" instance)"
            _target="${_inst:-$_src_inst}"
            if ! lfa_bundle_valid_name "$_target"; then
                lfa_bundle_error "Invalid target instance name: $_target"
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            fi
            local _newdir="$PREFIX/var/lib/proot-distro/containers/$_target"
            local _oldlegacy="$PREFIX/var/lib/proot-distro/installed-rootfs/$_target"
            if { [ -e "$_newdir" ] || [ -e "$_oldlegacy" ]; } && [ "$_force" != "1" ]; then
                lfa_bundle_error "Instance '$_target' already exists (use --force to replace it)."
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            fi
            local -a _backups=()
            if [ "$_force" = "1" ]; then
                if command -v proot-distro >/dev/null 2>&1; then
                    proot-distro kill "$_target" >/dev/null 2>&1 || true
                fi
                if declare -F lfa_headless_remove >/dev/null 2>&1; then
                    lfa_headless_remove "$_target" >/dev/null 2>&1 || true
                fi
                if declare -F lfa_slots_remove >/dev/null 2>&1; then
                    lfa_slots_remove "$_target" >/dev/null 2>&1 || true
                fi
                local _b
                if [ -e "$_newdir" ]; then
                    _b="${_newdir}.lfa-bundle-old.$$"
                    rm -rf "$_b" 2>/dev/null || true
                    if ! mv "$_newdir" "$_b"; then
                        lfa_bundle_error "Could not move existing container aside."
                        rm -rf "$_tmpres" 2>/dev/null || true
                        return 1
                    fi
                    _backups+=("$_b|$_newdir")
                fi
                if [ -e "$_oldlegacy" ]; then
                    _b="${_oldlegacy}.lfa-bundle-old.$$"
                    rm -rf "$_b" 2>/dev/null || true
                    if ! mv "$_oldlegacy" "$_b"; then
                        lfa_bundle_error "Could not move existing legacy container aside."
                        if [ "${#_backups[@]}" -gt 0 ]; then
                            local _pair="${_backups[0]}" _src _dst
                            _src="${_pair%%|*}"
                            _dst="${_pair#*|}"
                            mv "$_src" "$_dst" 2>/dev/null || true
                        fi
                        rm -rf "$_tmpres" 2>/dev/null || true
                        return 1
                    fi
                    _backups+=("$_b|$_oldlegacy")
                fi
            fi
            mkdir -p "$_newdir/rootfs" 2>/dev/null || {
                lfa_bundle_error "Could not create container directory for $_target."
                local _pair0
                for _pair0 in ${_backups[@]+"${_backups[@]}"}; do
                    mv "${_pair0%%|*}" "${_pair0#*|}" 2>/dev/null || true
                done
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            }
            chmod 755 "$_newdir" "$_newdir/rootfs" 2>/dev/null || true
            # Validate inner rootfs paths before extracting into the real tree.
            if ! tar -tzf "$_tmpres/rootfs.tar.gz" 2>/dev/null | awk '
                BEGIN { bad=0; n=0 }
                { n++; if ($0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) bad=1 }
                END { if (bad || n == 0) exit 1 }
            '; then
                lfa_bundle_error "Refusing unsafe or unreadable rootfs archive."
                rm -rf "$_newdir" 2>/dev/null || true
                local _pairv
                for _pairv in ${_backups[@]+"${_backups[@]}"}; do
                    mv "${_pairv%%|*}" "${_pairv#*|}" 2>/dev/null || true
                done
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            fi
            if ! tar -xzf "$_tmpres/rootfs.tar.gz" -C "$_newdir/rootfs" --no-same-owner --preserve-permissions 2>/dev/null; then
                lfa_bundle_error "Could not extract rootfs for $_target."
                rm -rf "$_newdir" 2>/dev/null || true
                local _pair2
                for _pair2 in ${_backups[@]+"${_backups[@]}"}; do
                    mv "${_pair2%%|*}" "${_pair2#*|}" 2>/dev/null || true
                done
                rm -rf "$_tmpres" 2>/dev/null || true
                return 1
            fi
            # Recreate volatile directories skipped because a legacy image
            # made mount-point placeholders (notably /dev) unreadable.
            local _vd
            for _vd in proc sys dev run; do
                if [ ! -e "$_newdir/rootfs/$_vd" ]; then
                    mkdir -p "$_newdir/rootfs/$_vd" 2>/dev/null || true
                    chmod 755 "$_newdir/rootfs/$_vd" 2>/dev/null || true
                fi
            done
            if [ ! -e "$_newdir/rootfs/tmp" ]; then
                mkdir -p "$_newdir/rootfs/tmp" 2>/dev/null || true
                chmod 1777 "$_newdir/rootfs/tmp" 2>/dev/null || true
            fi
            # Inner LFA preferences are optional and never include boot hooks.
            local _cfgstage="$_tmpres/cfg"
            mkdir -p "$_cfgstage" 2>/dev/null || true
            tar -xzf "$_tmpres/lfa-config.tar.gz" -C "$_cfgstage" 2>/dev/null || true
            if [ "$_no_state" != "1" ]; then
                local _dconf_dst _dconf_src _hconf_dst _hconf_src
                if declare -F lfa_display_state_file >/dev/null 2>&1; then
                    _dconf_dst="$(lfa_display_state_file "$_target")"
                else
                    _dconf_dst="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}/$_target.conf"
                fi
                _dconf_src="$_cfgstage/display/$_src_inst.conf"
                [ -r "$_dconf_src" ] || _dconf_src="$(ls "$_cfgstage/display"/*.conf 2>/dev/null | head -n 1 || true)"
                if [ -n "$_dconf_src" ] && [ -r "$_dconf_src" ]; then
                    if [ ! -e "$_dconf_dst" ] || [ "$_force" = "1" ]; then
                        mkdir -p "$(dirname "$_dconf_dst")" 2>/dev/null || true
                        chmod 700 "$(dirname "$_dconf_dst")" 2>/dev/null || true
                        cp -f "$_dconf_src" "$_dconf_dst" 2>/dev/null && chmod 600 "$_dconf_dst" 2>/dev/null || true
                    fi
                fi
                if declare -F lfa_headless_config >/dev/null 2>&1; then
                    _hconf_dst="$(lfa_headless_config "$_target")"
                else
                    _hconf_dst="${LFA_HEADLESS_ROOT:-$PREFIX/var/lib/lfa/headless}/$_target/config"
                fi
                _hconf_src="$_cfgstage/headless.conf"
                if [ -r "$_hconf_src" ] && { [ ! -e "$_hconf_dst" ] || [ "$_force" = "1" ]; }; then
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
            fi
            local _pair3
            for _pair3 in ${_backups[@]+"${_backups[@]}"}; do
                rm -rf "${_pair3%%|*}" 2>/dev/null || true
            done
            rm -rf "$_tmpres" 2>/dev/null || true
            echo "[ok] Bundle restored as $_target."
            echo "     Rootfs: $PREFIX/var/lib/proot-distro/containers/$_target/rootfs"
            echo "     Guest settings and packages came from the bundle; slots allocate on first use."
            ;;
        *) echo "Unknown bundle command: $_sub" >&2; lfa_bundle_usage >&2; return 2 ;;
    esac
}
