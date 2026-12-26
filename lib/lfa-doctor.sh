#!/bin/bash
# Self-healing doctor for Linux for Android (`lfa doctor`).
#
# Diagnosis is host-side and read-only: it inspects the instance config,
# dpkg database/status, rootfs paths and host display lock files without
# starting proot or touching the guest.  `--fix` applies safe host fixes and
# runs one guest repair script for package/dbus repairs; destructive repairs
# (purging an installed snapd / removing snap leftovers) require `--yes`.
# `--dry-run` prints the plan without changing anything.  `--json` keeps stdout
# machine-readable (guest output is logged, never printed).
#
# Checks: dpkg_state, statoverride_shim, snap_leftovers, dbus, stale_x_lock,
# home_ownership, desktop_missing, disk_space, apt_sources, half_configured.

LFA_DOCTOR_ID=()
LFA_DOCTOR_SEVERITY=()
LFA_DOCTOR_TITLE=()
LFA_DOCTOR_MESSAGE=()
LFA_DOCTOR_FIX=()
LFA_DOCTOR_METHOD=()
LFA_DOCTOR_FIXED=()
LFA_DOCTOR_ACTION=()
LFA_DOCTOR_HINT=()
LFA_DOCTOR_BAD_OWNERS=()
LFA_DOCTOR_DISTRO=""
LFA_DOCTOR_ROOTFS=""

lfa_doctor_error() {
    echo "[!] $*" >&2
}

lfa_doctor_usage() {
    cat <<'DOCTORHELP'
Linux for Android - doctor and self-healing checks

Usage: lfa doctor [options]

  (no command)             diagnose the selected instance and print checks
  --fix                    apply safe repairs (destructive repairs need --yes)
  --dry-run                show the plan without changing anything
  --json                   machine-readable report
  --yes                    confirm destructive fixes (e.g. purge installed snapd)
  -i, --instance NAME      instance to check (required when several installed)
  help                     show this help

Run `lfa support-bundle` (or `lfa diagnostics`) to collect a redacted
diagnostics archive with logs, configs and evidence.

Checks and severities:
  dpkg_state           broken/missing dpkg database (error; guest repair)
  half_configured      half-configured/unpacked/trigger-pending packages
  statoverride_shim    missing proot-safe dpkg-statoverride shim
  snap_leftovers       broken or installed snapd / snap directories
  dbus                 missing or unregistered D-Bus launch helper
  stale_x_lock         dead X display lock/socket for this slot
  home_ownership       files under the configured user's home with another owner
  desktop_missing      configured desktop/VNC component missing (manual)
  disk_space           low free space (<1 GB warning, <256 MB error; manual)
  apt_sources          EOL bullseye-security source needs archive.debian.org

Exit status is 0 when every check is ok/info (or all problems were fixed),
1 when an error or warning remains, and 2 for usage errors.

`--fix` applies host-side safe fixes (copy statoverride shim, remove a stale
dead X lock, rewrite the known EOL bullseye-security source, chown home files
back to the rootfs owner) and runs guest `dpkg --configure -a`/statoverride/
D-Bus repairs through proot-distro.  Purging an installed snapd or removing
snap directories is destructive and is skipped unless --yes is given.  Package
installation for missing desktop components and freeing disk space are manual
hints; nothing is uninstalled or downloaded automatically.  "--json" stdout
is pure JSON; diagnostics are host-side and never source guest files.
DOCTORHELP
}

lfa_doctor_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_doctor_pick_instance() {
    local _want="${1:-}" _i _n
    local -a _list=()
    if declare -F lfa_slots_cli_pick_instance >/dev/null 2>&1; then
        lfa_slots_cli_pick_instance "$_want"
        return $?
    fi
    mapfile -t _list < <(pd_instances 2>/dev/null || true)
    if [ "${#_list[@]}" -eq 0 ]; then
        lfa_doctor_error "No distributions installed."
        return 1
    fi
    if [ -n "$_want" ]; then
        for _i in "${_list[@]}"; do
            if [ "$_i" = "$_want" ]; then printf '%s\n' "$_want"; return 0; fi
        done
        lfa_doctor_error "No installed distribution named '$_want'."
        return 1
    fi
    _n="${#_list[@]}"
    if [ "$_n" -eq 1 ]; then
        printf '%s\n' "${_list[0]}"; return 0
    fi
    lfa_doctor_error "Multiple distributions installed. Choose one with -i NAME:"
    printf '    %s\n' "${_list[@]}" >&2
    return 1
}

lfa_doctor_conf_get() {  # $1 = conf file, $2 = key; prints unquoted value
    local _conf="$1" _key="$2" _k _v _last=""
    [ -r "$_conf" ] || return 0
    while IFS='=' read -r _k _v; do
        [ "$_k" = "$_key" ] || continue
        _v="${_v%$'\r'}"
        _v="${_v#\"}"; _v="${_v%\"}"
        _last="$_v"
    done < "$_conf"
    if [ -n "$_last" ]; then printf '%s\n' "$_last"; fi
    return 0
}

lfa_doctor_distro() {  # $1 = instance, $2 = rootfs
    local _inst="$1" _rootfs="$2" _d="" _v
    _d="$(lfa_doctor_conf_get "$_rootfs/etc/termux-linux-manager.conf" DISTRO)"
    if [ -z "$_d" ] && [ -r "$_rootfs/etc/os-release" ]; then
        _v="$(sed -n 's/^ID=//p' "$_rootfs/etc/os-release" 2>/dev/null | head -n 1 | tr -d '"'"'")"
        case "$_v" in
            alpine) _d=alpine ;; arch) _d=archlinux ;; opensuse*|sles|sled) _d=opensuse ;;
            void) _d=void ;; debian) _d=debian ;; ubuntu) _d=ubuntu ;; fedora) _d=fedora ;; kali) _d=kali ;;
            *) _d="$_v" ;;
        esac
    fi
    printf '%s\n' "${_d:-unknown}"
}

lfa_doctor_add() {  # id severity title message fix method hint
    local _n="${#LFA_DOCTOR_ID[@]}"
    LFA_DOCTOR_ID[$_n]="$1"
    LFA_DOCTOR_SEVERITY[$_n]="$2"
    LFA_DOCTOR_TITLE[$_n]="$3"
    LFA_DOCTOR_MESSAGE[$_n]="$4"
    LFA_DOCTOR_FIX[$_n]="$5"
    LFA_DOCTOR_METHOD[$_n]="$6"
    LFA_DOCTOR_HINT[$_n]="${7:-}"
    LFA_DOCTOR_FIXED[$_n]=0
    LFA_DOCTOR_ACTION[$_n]="none"
}

lfa_doctor_status_packages() {  # $1 = status file; prints package<TAB>status
    [ -r "$1" ] || return 0
    awk '
        /^Package: / {
            if (pkg != "") print pkg "\t" st;
            pkg=$2; st="";
            next
        }
        /^Status: / { st=substr($0, 9); next }
        END { if (pkg != "") print pkg "\t" st }
    ' "$1" 2>/dev/null
}

lfa_doctor_pkg_status() {  # $1 = status file, $2 = package; prints Status
    lfa_doctor_status_packages "$1" | awk -F '\t' -v p="$2" '$1 == p { print $2; exit }'
}

lfa_doctor_has_dpkg_pkg() {  # $1 = status file, $2 = package
    local _st
    _st="$(lfa_doctor_pkg_status "$1" "$2")"
    case "$_st" in *" ok installed") return 0 ;; *) return 1 ;; esac
}

lfa_doctor_pm_hint() {  # $1 = distro, $2 = packages; prints package install command
    case "${1:-}" in
        ubuntu|debian|kali) printf 'proot-distro login INSTANCE -- apt-get install -y %s' "$2" ;;
        fedora) printf 'proot-distro login INSTANCE -- dnf install -y %s' "$2" ;;
        opensuse) printf 'proot-distro login INSTANCE -- zypper --non-interactive install -y %s' "$2" ;;
        archlinux) printf 'proot-distro login INSTANCE -- pacman -S --noconfirm %s' "$2" ;;
        void) printf 'proot-distro login INSTANCE -- xbps-install -y %s' "$2" ;;
        alpine) printf 'proot-distro login INSTANCE -- apk add %s' "$2" ;;
        *) printf 'install these packages inside INSTANCE with its package manager: %s' "$2" ;;
    esac
}

lfa_doctor_check_dpkg_state() {  # $1 = rootfs
    local _rootfs="$1"
    local _status="$_rootfs/var/lib/dpkg/status"
    if [ ! -d "$_rootfs/var/lib/dpkg" ]; then
        lfa_doctor_add dpkg_state info "dpkg state" "not a dpkg-based distro; dpkg package checks skipped" none none ""
        return 0
    fi
    if [ ! -r "$_status" ]; then
        lfa_doctor_add dpkg_state error "dpkg state" "dpkg status database is missing or unreadable ($_status)" safe guest "run: lfa doctor --fix"
        return 0
    fi
    if [ -s "$_status" ] && ! grep -q '^Package: ' "$_status" 2>/dev/null; then
        lfa_doctor_add dpkg_state error "dpkg state" "dpkg status database has no package records (corrupt)" safe guest "run: lfa doctor --fix"
        return 0
    fi
    if grep -q '^Status:.*reinstreq' "$_status" 2>/dev/null; then
        lfa_doctor_add dpkg_state error "dpkg state" "dpkg database has reinstreq packages that need reinstallation" safe guest "run: lfa doctor --fix"
        return 0
    fi
    lfa_doctor_add dpkg_state ok "dpkg state" "dpkg status database is readable and consistent" none none ""
}

lfa_doctor_check_half_configured() {  # $1 = rootfs
    local _rootfs="$1"
    local _status="$_rootfs/var/lib/dpkg/status" _pkg _st _count=0 _names="" _first=""
    if [ ! -d "$_rootfs/var/lib/dpkg" ]; then
        lfa_doctor_add half_configured info "half-configured packages" "not a dpkg-based distro; skipped" none none ""
        return 0
    fi
    [ -r "$_status" ] || { lfa_doctor_add half_configured error "half-configured packages" "cannot read dpkg status database" safe guest "run: lfa doctor --fix"; return 0; }
    while IFS=$'\t' read -r _pkg _st; do
        [ -n "$_pkg" ] || continue
        case "$_st" in
            *" ok installed"|*" ok config-files"|*" ok not-installed") continue ;;
        esac
        _count=$((_count + 1))
        if [ "$_count" -le 5 ]; then _names="${_names:+$_names, }$_pkg"; fi
        if [ -z "$_first" ]; then _first="$_pkg ($_st)"; fi
    done < <(lfa_doctor_status_packages "$_status")
    if [ "$_count" -gt 0 ]; then
        if [ "$_count" -gt 5 ]; then _names="${_names}, ..."; fi
        lfa_doctor_add half_configured error "half-configured packages" "$_count package(s) not cleanly installed: ${_names}" safe guest "run: lfa doctor --fix (dpkg --configure -a)"
    else
        lfa_doctor_add half_configured ok "half-configured packages" "no half-configured or pending packages" none none ""
    fi
}

lfa_doctor_check_statoverride() {  # $1 = rootfs
    local _rootfs="$1"
    local _shim="$_rootfs/usr/local/bin/dpkg-statoverride"
    if [ ! -d "$_rootfs/var/lib/dpkg" ]; then
        lfa_doctor_add statoverride_shim info "statoverride shim" "not a dpkg-based distro; skipped" none none ""
        return 0
    fi
    if [ -x "$_shim" ] && grep -q 'proot-safe dpkg-statoverride' "$_shim" 2>/dev/null; then
        lfa_doctor_add statoverride_shim ok "statoverride shim" "proot-safe dpkg-statoverride shim is installed" none none ""
    else
        lfa_doctor_add statoverride_shim error "statoverride shim" "proot-safe /usr/local/bin/dpkg-statoverride shim is missing" safe host "run: lfa doctor --fix"
    fi
}

lfa_doctor_check_snap() {  # $1 = rootfs, $2 = status file
    local _rootfs="$1" _status="$2" _st="" _leftovers=0
    if [ -r "$_status" ]; then _st="$(lfa_doctor_pkg_status "$_status" snapd)"; fi
    if [ -d "$_rootfs/snap" ] || [ -e "$_rootfs/var/lib/snapd" ]; then _leftovers=1; fi
    case "$_st" in
        "") 
            if [ "$_leftovers" = "1" ]; then
                lfa_doctor_add snap_leftovers warning "snap leftovers" "snap directories exist without a snapd package (/snap or /var/lib/snapd)" destructive guest "removes snap directories; requires --yes"
            else
                lfa_doctor_add snap_leftovers ok "snap leftovers" "no snapd package or snap directories" none none ""
            fi
            ;;
        "install ok installed")
            lfa_doctor_add snap_leftovers warning "snap leftovers" "snapd is installed; snaps cannot run inside proot" destructive guest "purging snapd requires --yes; re-run with --fix --yes"
            ;;
        *)
            lfa_doctor_add snap_leftovers error "snap leftovers" "snapd is broken/half-installed ($_st)" safe guest "run: lfa doctor --fix (purges broken snapd and pins it off)"
            ;;
    esac
}

lfa_doctor_check_dbus() {  # $1 = rootfs, $2 = status file
    local _rootfs="$1" _status="$2" _found=0 _pkg _st _p _helper="" _row_ok=0 _mode="" _mode_ok=0
    if [ ! -d "$_rootfs/var/lib/dpkg" ]; then
        lfa_doctor_add dbus info "D-Bus" "not a dpkg-based distro; skipped" none none ""
        return 0
    fi
    [ -r "$_status" ] || { lfa_doctor_add dbus info "D-Bus" "dpkg status unreadable; skipped" none none ""; return 0; }
    while IFS=$'\t' read -r _pkg _st; do
        case "$_pkg" in
            dbus|dbus-daemon|dbus-system-bus-common|dbus-x11)
                case "$_st" in *" ok installed") _found=1 ;; esac
                ;;
        esac
    done < <(lfa_doctor_status_packages "$_status")
    if [ "$_found" = "0" ]; then
        lfa_doctor_add dbus info "D-Bus" "D-Bus packages are not installed (not required for CLI sessions)" none none ""
        return 0
    fi
    for _p in usr/lib/dbus-1.0/dbus-daemon-launch-helper usr/libexec/dbus-daemon-launch-helper; do
        if [ -e "$_rootfs/$_p" ]; then _helper="$_p"; break; fi
    done
    if [ -z "$_helper" ]; then
        lfa_doctor_add dbus error "D-Bus" "dbus is installed but the launch helper is missing" manual none "reconfigure/reinstall dbus inside the guest (dpkg --configure -a)"
        return 0
    fi
    if [ -r "$_rootfs/var/lib/dpkg/statoverride" ] && grep -q 'dbus-daemon-launch-helper' "$_rootfs/var/lib/dpkg/statoverride" 2>/dev/null; then
        _row_ok=1
    fi
    _mode="$(stat -c '%a' "$_rootfs/$_helper" 2>/dev/null || true)"
    case "$_mode" in 4755|4754) _mode_ok=1 ;; esac
    if [ "$_row_ok" = "1" ] || [ "$_mode_ok" = "1" ]; then
        lfa_doctor_add dbus ok "D-Bus" "D-Bus launch helper is registered for messagebus" none none ""
    else
        lfa_doctor_add dbus error "D-Bus" "D-Bus helper is not registered setuid/messagebus (missing statoverride row)" safe guest "run: lfa doctor --fix (registers root messagebus 4754)"
    fi
}

lfa_doctor_check_x_lock() {  # $1 = instance
    local _inst="$1" _num=1 _slot_root _sf _v _lock _pid
    _slot_root="${LFA_SLOTS_DIR:-${PREFIX:-/data/data/com.termux/files/usr}/var/lib/lfa/instances}"
    _sf="$_slot_root/$_inst.env"
    if [ -r "$_sf" ]; then
        _v="$(sed -n 's/^DISPLAY_NUM=//p' "$_sf" 2>/dev/null | tail -n 1 | tr -dc '0-9' || true)"
        if [ -n "$_v" ]; then _num="$_v"; fi
    fi
    _lock="${PREFIX:-/data/data/com.termux/files/usr}/tmp/.X${_num}-lock"
    if [ -f "$_lock" ]; then
        _pid="$(tr -dc '0-9' < "$_lock" 2>/dev/null || true)"
        if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
            lfa_doctor_add stale_x_lock ok "stale X lock" "display :$_num lock is held by live pid $_pid" none none ""
        else
            lfa_doctor_add stale_x_lock error "stale X lock" "display :$_num lock is stale (dead pid '${_pid:-empty}': $_lock)" safe host "removes stale lock/socket"
        fi
    else
        lfa_doctor_add stale_x_lock ok "stale X lock" "no stale display :$_num lock" none none ""
    fi
}

lfa_doctor_check_ownership() {  # $1 = rootfs
    local _rootfs="$1" _user _home _baseline _owner _count=0 _first="" _path
    LFA_DOCTOR_BAD_OWNERS=()
    _user="$(lfa_doctor_conf_get "$_rootfs/etc/termux-linux-manager.conf" USER_NAME)"
    case "$_user" in ''|*[!a-z0-9_-]*) _user="user" ;; esac
    _home="$_rootfs/home/$_user"
    if [ ! -d "$_home" ]; then
        lfa_doctor_add home_ownership info "home ownership" "guest home /home/$_user not present; skipped" none none ""
        return 0
    fi
    _baseline="$(stat -c '%u:%g' "$_rootfs" 2>/dev/null || true)"
    if [ -z "$_baseline" ]; then
        lfa_doctor_add home_ownership info "home ownership" "could not read rootfs owner; skipped" none none ""
        return 0
    fi
    while IFS= read -r -d '' _path; do
        _owner="$(stat -c '%u:%g' "$_path" 2>/dev/null || true)"
        [ -n "$_owner" ] || continue
        if [ "$_owner" = "$_baseline" ]; then continue; fi
        _count=$((_count + 1))
        LFA_DOCTOR_BAD_OWNERS+=("$_path")
        if [ -z "$_first" ]; then _first="$_path ($_owner != $_baseline)"; fi
    done < <(find "$_home" -maxdepth 2 -print0 2>/dev/null)
    if [ "$_count" -gt 0 ]; then
        lfa_doctor_add home_ownership error "home ownership" "$_count path(s) under /home/$_user have a different owner (first: $_first)" safe host "chown to rootfs owner $_baseline"
    else
        lfa_doctor_add home_ownership ok "home ownership" "files under /home/$_user match the rootfs owner" none none ""
    fi
}

lfa_doctor_check_desktop() {  # $1 = rootfs, $2 = distro, $3 = instance
    local _rootfs="$1" _distro="$2" _inst="$3" _de="" _srv="" _missing="" _hint_pkgs=""
    _de="$(lfa_doctor_conf_get "$_rootfs/etc/termux-linux-manager.conf" DE)"
    _srv="$(lfa_doctor_conf_get "$_rootfs/etc/termux-linux-manager.conf" SERVER)"
    _de="${_de:-none}"; _srv="${_srv:-none}"
    if [ "$_de" = "none" ]; then
        lfa_doctor_add desktop_missing info "desktop components" "CLI-only instance (no desktop components required)" none none ""
        return 0
    fi
    case "$_de" in
        xfce4) [ -e "$_rootfs/usr/bin/xfce4-session" ] || [ -L "$_rootfs/usr/bin/xfce4-session" ] || { _missing="$_missing xfce4-session"; _hint_pkgs="$_hint_pkgs xfce4-session"; } ;;
        lxde) [ -e "$_rootfs/usr/bin/startlxde" ] || [ -L "$_rootfs/usr/bin/startlxde" ] || { _missing="$_missing lxde"; _hint_pkgs="$_hint_pkgs lxde"; } ;;
        mate) [ -e "$_rootfs/usr/bin/mate-session" ] || [ -L "$_rootfs/usr/bin/mate-session" ] || { _missing="$_missing mate-session"; _hint_pkgs="$_hint_pkgs mate-session"; } ;;
        gnome)
            [ -e "$_rootfs/usr/bin/gnome-shell" ] || [ -L "$_rootfs/usr/bin/gnome-shell" ] || { _missing="$_missing gnome-shell"; _hint_pkgs="$_hint_pkgs gnome-shell"; }
            [ -e "$_rootfs/usr/bin/dconf" ] || [ -L "$_rootfs/usr/bin/dconf" ] || { _missing="$_missing dconf-cli"; _hint_pkgs="$_hint_pkgs dconf-cli"; }
            ;;
        *) _missing="" ;;
    esac
    case "$_srv" in
        vnc|both)
            if [ ! -e "$_rootfs/usr/bin/vncserver" ] && [ ! -L "$_rootfs/usr/bin/vncserver" ] && \
               [ ! -e "$_rootfs/usr/bin/Xvnc" ] && [ ! -L "$_rootfs/usr/bin/Xvnc" ]; then
                _missing="$_missing tigervnc"
                _hint_pkgs="$_hint_pkgs tigervnc"
            fi
            ;;
    esac
    if [ -n "$_missing" ]; then
        local _hint
        _hint="$(lfa_doctor_pm_hint "$_distro" "${_hint_pkgs# }")"
        _hint="${_hint/INSTANCE/$_inst}"
        lfa_doctor_add desktop_missing error "desktop components" "configured ${_de}/${_srv} is missing:${_missing}" manual none "$_hint"
    else
        lfa_doctor_add desktop_missing ok "desktop components" "configured ${_de}/${_srv} components are present" none none ""
    fi
}

lfa_doctor_check_disk() {
    local _kb _mb
    _kb="$(df -Pk "$PREFIX" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
    case "$_kb" in ''|*[!0-9]*) lfa_doctor_add disk_space info "disk space" "free space unavailable" none none ""; return 0 ;; esac
    _mb=$((_kb / 1024))
    if [ "$_kb" -lt 262144 ]; then
        lfa_doctor_add disk_space error "disk space" "low disk space: ${_mb} MB free (<256 MB)" manual none "free space: pkg clean; delete unused backups/snapshots"
    elif [ "$_kb" -lt 1048576 ]; then
        lfa_doctor_add disk_space warning "disk space" "low disk space: ${_mb} MB free (<1 GB)" manual none "free space: pkg clean; delete unused backups/snapshots"
    else
        lfa_doctor_add disk_space ok "disk space" "${_mb} MB free" none none ""
    fi
}

lfa_doctor_check_apt_sources() {  # $1 = rootfs
    local _rootfs="$1" _f _files="" _bad=0 _first=""
    if [ ! -d "$_rootfs/var/lib/dpkg" ]; then
        lfa_doctor_add apt_sources info "APT sources" "not a dpkg-based distro; skipped" none none ""
        return 0
    fi
    if [ -e "$_rootfs/etc/apt/sources.list" ]; then _files="$_rootfs/etc/apt/sources.list"; fi
    for _f in "$_rootfs"/etc/apt/sources.list.d/*.list; do
        [ -e "$_f" ] || continue
        _files="${_files:+$_files
}$_f"
    done
    if [ -z "$_files" ]; then
        if [ -d "$_rootfs/etc/apt/sources.list.d" ] && ls "$_rootfs"/etc/apt/sources.list.d/*.sources >/dev/null 2>&1; then
            lfa_doctor_add apt_sources ok "APT sources" "APT source files present and no known EOL entry" none none ""
        else
            lfa_doctor_add apt_sources info "APT sources" "no APT source files found" none none ""
        fi
        return 0
    fi
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        if grep -qE 'deb (http|https)://deb\.debian\.org/debian-security bullseye-security ' "$_f" 2>/dev/null; then
            _bad=$((_bad + 1))
            if [ -z "$_first" ]; then _first="$_f"; fi
        fi
    done <<< "$_files"
    if [ "$_bad" -gt 0 ]; then
        lfa_doctor_add apt_sources error "APT sources" "EOL bullseye-security source still points at deb.debian.org ($_first)" safe host "rewrites to archive.debian.org/debian-security bullseye-security/updates"
    else
        lfa_doctor_add apt_sources ok "APT sources" "APT sources have no known EOL bullseye-security entry" none none ""
    fi
}

lfa_doctor_collect() {  # $1 = instance, $2 = rootfs
    local _inst="$1" _rootfs="$2" _status="$_2/var/lib/dpkg/status" _distro
    LFA_DOCTOR_ID=(); LFA_DOCTOR_SEVERITY=(); LFA_DOCTOR_TITLE=()
    LFA_DOCTOR_MESSAGE=(); LFA_DOCTOR_FIX=(); LFA_DOCTOR_METHOD=()
    LFA_DOCTOR_FIXED=(); LFA_DOCTOR_ACTION=(); LFA_DOCTOR_HINT=()
    LFA_DOCTOR_BAD_OWNERS=()
    _status="$_rootfs/var/lib/dpkg/status"
    _distro="$(lfa_doctor_distro "$_inst" "$_rootfs")"
    LFA_DOCTOR_DISTRO="$_distro"
    LFA_DOCTOR_ROOTFS="$_rootfs"
    lfa_doctor_check_dpkg_state "$_rootfs"
    lfa_doctor_check_half_configured "$_rootfs"
    lfa_doctor_check_statoverride "$_rootfs"
    lfa_doctor_check_snap "$_rootfs" "$_status"
    lfa_doctor_check_dbus "$_rootfs" "$_status"
    lfa_doctor_check_x_lock "$_inst"
    lfa_doctor_check_ownership "$_rootfs"
    lfa_doctor_check_desktop "$_rootfs" "$_distro" "$_inst"
    lfa_doctor_check_disk
    lfa_doctor_check_apt_sources "$_rootfs"
}

lfa_doctor_guest_fix_script_content() {  # $1 = purge snapd 0/1
    local _purge="${1:-0}"
    cat <<'EOFDOCTOR' | sed "s|__LFA_PURGE_SNAPD__|$_purge|"
#!/bin/bash
# Staged by lfa-doctor.sh; removed from host /tmp after the run.
export DEBIAN_FRONTEND=noninteractive
LFA_PURGE_SNAPD=__LFA_PURGE_SNAPD__
echo " -> Sanitising dpkg statoverride rows with missing users/groups..."
if [ -f /var/lib/dpkg/statoverride ]; then
    : > /var/lib/dpkg/statoverride.lfa
    while read -r u g m p; do
        [ -n "$u" ] || continue
        [ -n "$p" ] || continue
        if ! { getent passwd "$u" >/dev/null 2>&1 || grep -q "^$u:" /etc/passwd; }; then continue; fi
        if ! { getent group "$g" >/dev/null 2>&1 || grep -q "^$g:" /etc/group; }; then continue; fi
        printf '%s %s %s %s\n' "$u" "$g" "$m" "$p" >> /var/lib/dpkg/statoverride.lfa
    done < /var/lib/dpkg/statoverride
    cat /var/lib/dpkg/statoverride.lfa > /var/lib/dpkg/statoverride
    rm -f /var/lib/dpkg/statoverride.lfa
fi
mkdir -p /etc/apt/apt.conf.d /etc/apt/preferences.d /usr/sbin
printf '%s\n' 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99-proot-no-sandbox
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d
rm -f /var/lib/dpkg/statoverride-new /var/lib/dpkg/statoverride-old
if command -v dpkg-query >/dev/null 2>&1; then
    _snap_state="$(dpkg-query -W -f='${Status}' snapd 2>/dev/null || true)"
    case "$_snap_state" in
        "install ok installed")
            if [ "$LFA_PURGE_SNAPD" = "1" ]; then
                echo " -> Purging snapd and snap directories (confirmed destructive fix)..."
                dpkg --purge --force-all snapd >/dev/null 2>&1 || true
                printf 'Package: snapd\nPin: release *\nPin-Priority: -1\n' > /etc/apt/preferences.d/99-proot-no-snap
                rm -rf /snap /var/lib/snapd
            fi
            ;;
        "")
            if [ "$LFA_PURGE_SNAPD" = "1" ]; then
                echo " -> Removing snap leftovers (confirmed destructive fix)..."
                printf 'Package: snapd\nPin: release *\nPin-Priority: -1\n' > /etc/apt/preferences.d/99-proot-no-snap
                rm -rf /snap /var/lib/snapd
            fi
            ;;
        *)
            echo " -> Purging broken snapd ($_snap_state)..."
            dpkg --purge --force-all snapd >/dev/null 2>&1 || true
            printf 'Package: snapd\nPin: release *\nPin-Priority: -1\n' > /etc/apt/preferences.d/99-proot-no-snap
            rm -rf /snap /var/lib/snapd
            ;;
    esac
fi
echo " -> Configuring half-configured packages..."
dpkg --configure -a || true
echo " -> Registering D-Bus launch helper statoverride..."
if dpkg -s dbus-system-bus-common >/dev/null 2>&1 || dpkg -s dbus >/dev/null 2>&1; then
    if getent group messagebus >/dev/null 2>&1; then
        if [ -x /usr/local/bin/dpkg-statoverride ]; then
            /usr/local/bin/dpkg-statoverride --update --add root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper >/dev/null 2>&1 || true
        elif command -v dpkg-statoverride >/dev/null 2>&1; then
            dpkg-statoverride --update --add root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper >/dev/null 2>&1 || true
        fi
    fi
fi
echo " -> Doctor guest repair finished."
EOFDOCTOR
    return 0
}

lfa_doctor_fix_host() {  # $1 = index
    local _i="$1" _id="${LFA_DOCTOR_ID[$1]}"
    case "$_id" in
        statoverride_shim)
            local _src="$LFA_DIR/lib/dpkg-statoverride.sh"
            [ -r "$_src" ] || _src="${PREFIX:-/data/data/com.termux/files/usr}/lib/linux-for-android/lib/dpkg-statoverride.sh"
            if [ ! -r "$_src" ]; then
                LFA_DOCTOR_ACTION[$_i]="failed"
                return 1
            fi
            mkdir -p "$LFA_DOCTOR_ROOTFS/usr/local/bin" 2>/dev/null || { LFA_DOCTOR_ACTION[$_i]="failed"; return 1; }
            if cp -f "$_src" "$LFA_DOCTOR_ROOTFS/usr/local/bin/dpkg-statoverride" 2>/dev/null && \
               chmod 755 "$LFA_DOCTOR_ROOTFS/usr/local/bin/dpkg-statoverride" 2>/dev/null; then
                LFA_DOCTOR_FIXED[$_i]=1; LFA_DOCTOR_ACTION[$_i]="applied"; return 0
            fi
            LFA_DOCTOR_ACTION[$_i]="failed"; return 1
            ;;
        stale_x_lock)
            local _root="${PREFIX:-/data/data/com.termux/files/usr}"
            local _num=1 _slot_root _sf _v _lock _sock _pid
            _slot_root="${LFA_SLOTS_DIR:-$_root/var/lib/lfa/instances}"
            _sf="$_slot_root/${LFA_DOCTOR_ID_INSTANCE:-}.env"
            if [ -r "$_sf" ]; then
                _v="$(sed -n 's/^DISPLAY_NUM=//p' "$_sf" 2>/dev/null | tail -n 1 | tr -dc '0-9' || true)"
                if [ -n "$_v" ]; then _num="$_v"; fi
            fi
            _lock="$_root/tmp/.X${_num}-lock"; _sock="$_root/tmp/.X11-unix/X${_num}"
            _pid="$(tr -dc '0-9' < "$_lock" 2>/dev/null || true)"
            if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
                LFA_DOCTOR_ACTION[$_i]="failed"
                return 1
            fi
            rm -f "$_lock" "$_sock" 2>/dev/null || { LFA_DOCTOR_ACTION[$_i]="failed"; return 1; }
            LFA_DOCTOR_FIXED[$_i]=1; LFA_DOCTOR_ACTION[$_i]="applied"
            return 0
            ;;
        apt_sources)
            local _rootfs="$LFA_DOCTOR_ROOTFS" _f _fixed=0
            local _files=""
            if [ -e "$_rootfs/etc/apt/sources.list" ]; then _files="$_rootfs/etc/apt/sources.list"; fi
            for _f in "$_rootfs"/etc/apt/sources.list.d/*.list; do
                [ -e "$_f" ] || continue
                _files="${_files:+$_files
}$_f"
            done
            while IFS= read -r _f; do
                [ -n "$_f" ] || continue
                if grep -qE 'deb (http|https)://deb\.debian\.org/debian-security bullseye-security ' "$_f" 2>/dev/null; then
                    if sed -i -e 's|deb http://deb.debian.org/debian-security bullseye-security |deb http://archive.debian.org/debian-security bullseye-security/updates |g' \
                              -e 's|deb https://deb.debian.org/debian-security bullseye-security |deb https://archive.debian.org/debian-security bullseye-security/updates |g' "$_f" 2>/dev/null; then
                        _fixed=1
                    fi
                fi
            done <<< "$_files"
            if [ "$_fixed" = "1" ]; then LFA_DOCTOR_FIXED[$_i]=1; LFA_DOCTOR_ACTION[$_i]="applied"; return 0; fi
            LFA_DOCTOR_ACTION[$_i]="failed"; return 1
            ;;
        home_ownership)
            local _p _baseline _ok=1
            _baseline="$(stat -c '%u:%g' "$LFA_DOCTOR_ROOTFS" 2>/dev/null || true)"
            [ -n "$_baseline" ] || { LFA_DOCTOR_ACTION[$_i]="failed"; return 1; }
            for _p in ${LFA_DOCTOR_BAD_OWNERS[@]+"${LFA_DOCTOR_BAD_OWNERS[@]}"}; do
                chown "$_baseline" "$_p" 2>/dev/null || _ok=0
            done
            if [ "$_ok" = "1" ]; then LFA_DOCTOR_FIXED[$_i]=1; LFA_DOCTOR_ACTION[$_i]="applied"; return 0; fi
            LFA_DOCTOR_ACTION[$_i]="failed"; return 1
            ;;
    esac
    LFA_DOCTOR_ACTION[$_i]="failed"
    return 1
}

lfa_doctor_run_guest_fix() {  # $1 = instance, $2 = purge snapd 0/1
    local _inst="$1" _purge="${2:-0}" _root="${PREFIX:-/data/data/com.termux/files/usr}"
    local _host_script="$_root/tmp/lfa-doctor-fix.sh" _log="$_root/tmp/lfa-doctor-fix.log" _rc=0
    if ! command -v proot-distro >/dev/null 2>&1; then
        return 1
    fi
    mkdir -p "$_root/tmp" 2>/dev/null || return 1
    if ! lfa_doctor_guest_fix_script_content "$_purge" > "$_host_script" 2>/dev/null; then
        rm -f "$_host_script" 2>/dev/null || true
        return 1
    fi
    chmod 700 "$_host_script" 2>/dev/null || true
    # shellcheck disable=SC2046  # flag list, not one argument
    if proot-distro login $(pd_login_flags "$_inst") "$_inst" --shared-tmp -- bash /tmp/lfa-doctor-fix.sh > "$_log" 2>&1; then
        _rc=0
    else
        _rc=$?
    fi
    rm -f "$_host_script" 2>/dev/null || true
    if [ "$_rc" = "0" ]; then
        rm -f "$_log" 2>/dev/null || true
        return 0
    fi
    return 1
}

lfa_doctor_fix_all() {  # $1 = instance, $2 = dry_run 0/1, $3 = yes 0/1
    local _inst="$1" _dry="${2:-0}" _yes="${3:-0}" _n="${#LFA_DOCTOR_ID[@]}" _i _id _sev _fix _method
    local _need_guest=0 _guest_indices=() _purge=0
    LFA_DOCTOR_ID_INSTANCE="$_inst"
    for ((_i=0; _i<_n; _i++)); do
        _id="${LFA_DOCTOR_ID[$_i]}"; _sev="${LFA_DOCTOR_SEVERITY[$_i]}"
        _fix="${LFA_DOCTOR_FIX[$_i]}"; _method="${LFA_DOCTOR_METHOD[$_i]}"
        case "$_sev" in warning|error) ;; *) continue ;; esac
        case "$_fix" in
            safe)
                if [ "$_dry" = "1" ]; then
                    LFA_DOCTOR_ACTION[$_i]="planned"
                elif [ "$_method" = "host" ]; then
                    lfa_doctor_fix_host "$_i" || true
                elif [ "$_method" = "guest" ]; then
                    _need_guest=1
                    _guest_indices+=("$_i")
                fi
                ;;
            destructive)
                if [ "$_dry" = "1" ]; then
                    LFA_DOCTOR_ACTION[$_i]="planned"
                elif [ "$_yes" = "1" ]; then
                    _need_guest=1
                    _guest_indices+=("$_i")
                    _purge=1
                else
                    LFA_DOCTOR_ACTION[$_i]="skipped"
                fi
                ;;
            manual)
                LFA_DOCTOR_ACTION[$_i]="manual"
                ;;
            *) LFA_DOCTOR_ACTION[$_i]="none" ;;
        esac
    done
    if [ "$_need_guest" = "1" ] && [ "$_dry" = "0" ]; then
        if lfa_doctor_run_guest_fix "$_inst" "$_purge"; then
            local _j
            for _j in "${_guest_indices[@]}"; do
                LFA_DOCTOR_FIXED[$_j]=1
                LFA_DOCTOR_ACTION[$_j]="applied"
            done
        else
            local _j
            for _j in "${_guest_indices[@]}"; do
                LFA_DOCTOR_ACTION[$_j]="failed"
            done
        fi
    fi
    return 0
}

lfa_doctor_summary_counts() {  # sets LFA_DOCTOR_COUNT_OK etc.
    local _n="${#LFA_DOCTOR_ID[@]}" _i _sev
    LFA_DOCTOR_COUNT_OK=0; LFA_DOCTOR_COUNT_INFO=0
    LFA_DOCTOR_COUNT_WARN=0; LFA_DOCTOR_COUNT_ERROR=0
    LFA_DOCTOR_COUNT_FIXED=0; LFA_DOCTOR_COUNT_REMAINING=0
    for ((_i=0; _i<_n; _i++)); do
        _sev="${LFA_DOCTOR_SEVERITY[$_i]}"
        case "$_sev" in
            ok) LFA_DOCTOR_COUNT_OK=$((LFA_DOCTOR_COUNT_OK + 1)) ;;
            info) LFA_DOCTOR_COUNT_INFO=$((LFA_DOCTOR_COUNT_INFO + 1)) ;;
            warning) LFA_DOCTOR_COUNT_WARN=$((LFA_DOCTOR_COUNT_WARN + 1)) ;;
            error) LFA_DOCTOR_COUNT_ERROR=$((LFA_DOCTOR_COUNT_ERROR + 1)) ;;
        esac
        if [ "${LFA_DOCTOR_FIXED[$_i]}" = "1" ]; then
            LFA_DOCTOR_COUNT_FIXED=$((LFA_DOCTOR_COUNT_FIXED + 1))
        elif [ "$_sev" = "warning" ] || [ "$_sev" = "error" ]; then
            LFA_DOCTOR_COUNT_REMAINING=$((LFA_DOCTOR_COUNT_REMAINING + 1))
        fi
    done
}

lfa_doctor_print_text() {  # $1 = instance, $2 = fix_mode 0/1, $3 = dry_run 0/1
    local _inst="$1" _fix_mode="${2:-0}" _dry="${3:-0}" _n="${#LFA_DOCTOR_ID[@]}" _i _sev _tag _suffix _hint
    echo "Linux for Android doctor: ${_inst} (${LFA_DOCTOR_DISTRO})"
    echo "rootfs: ${LFA_DOCTOR_ROOTFS}"
    if [ "$_dry" = "1" ]; then echo "mode:   dry-run (no changes made)"; fi
    echo ""
    for ((_i=0; _i<_n; _i++)); do
        _sev="${LFA_DOCTOR_SEVERITY[$_i]}"
        case "$_sev" in
            ok) _tag="[ok]" ;;
            info) _tag="[info]" ;;
            warning) _tag="[warn]" ;;
            error) _tag="[error]" ;;
            *) _tag="[?]" ;;
        esac
        _suffix=""
        case "${LFA_DOCTOR_ACTION[$_i]}" in
            applied) _suffix=" [fixed]" ;;
            planned) _suffix=" [would fix]" ;;
            skipped) _suffix=" [skipped: requires --yes]" ;;
            manual) _suffix=" [manual fix]" ;;
            failed) _suffix=" [fix failed]" ;;
        esac
        printf '%-7s %-20s %s%s\n' "$_tag" "${LFA_DOCTOR_ID[$_i]}:" "${LFA_DOCTOR_MESSAGE[$_i]}" "$_suffix"
        _hint="${LFA_DOCTOR_HINT[$_i]}"
        if [ -n "$_hint" ] && [ "${LFA_DOCTOR_ACTION[$_i]}" != "applied" ] && [ "${LFA_DOCTOR_ACTION[$_i]}" != "planned" ]; then
            echo "        hint: $_hint"
        fi
    done
    lfa_doctor_summary_counts
    echo ""
    echo "Doctor result: ${LFA_DOCTOR_COUNT_OK} ok, ${LFA_DOCTOR_COUNT_INFO} info, ${LFA_DOCTOR_COUNT_WARN} warning, ${LFA_DOCTOR_COUNT_ERROR} error; fixed ${LFA_DOCTOR_COUNT_FIXED}, remaining ${LFA_DOCTOR_COUNT_REMAINING}."
    if [ "$_fix_mode" = "1" ] && [ "$_dry" = "0" ] && [ "$LFA_DOCTOR_COUNT_REMAINING" = "0" ]; then
        echo "Repair complete."
    fi
    :
}

lfa_doctor_print_json() {  # $1 = instance, $2 = fix_mode 0/1, $3 = dry_run 0/1
    local _inst="$1" _fix_mode="${2:-0}" _dry="${3:-0}" _n="${#LFA_DOCTOR_ID[@]}" _i _first=1 _sev
    lfa_doctor_summary_counts
    printf '{"instance":"%s","distro":"%s","rootfs":"%s","fix":%s,"dry_run":%s,"ok":%s,"summary":{"ok":%s,"info":%s,"warning":%s,"error":%s,"fixed":%s,"remaining":%s},"checks":[' \
        "$(lfa_doctor_json_escape "$_inst")" "$(lfa_doctor_json_escape "$LFA_DOCTOR_DISTRO")" \
        "$(lfa_doctor_json_escape "$LFA_DOCTOR_ROOTFS")" \
        "$([ "$_fix_mode" = "1" ] && echo true || echo false)" \
        "$([ "$_dry" = "1" ] && echo true || echo false)" \
        "$([ "$LFA_DOCTOR_COUNT_REMAINING" = "0" ] && echo true || echo false)" \
        "${LFA_DOCTOR_COUNT_OK:-0}" "${LFA_DOCTOR_COUNT_INFO:-0}" "${LFA_DOCTOR_COUNT_WARN:-0}" \
        "${LFA_DOCTOR_COUNT_ERROR:-0}" "${LFA_DOCTOR_COUNT_FIXED:-0}" "${LFA_DOCTOR_COUNT_REMAINING:-0}"
    for ((_i=0; _i<_n; _i++)); do
        [ "$_first" = "1" ] || printf ','
        _first=0
        _sev="${LFA_DOCTOR_SEVERITY[$_i]}"
        printf '{"id":"%s","severity":"%s","title":"%s","message":"%s","fix":"%s","fixed":%s,"action":"%s","hint":"%s"}' \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_ID[$_i]}")" "$(lfa_doctor_json_escape "$_sev")" \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_TITLE[$_i]}")" \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_MESSAGE[$_i]}")" \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_FIX[$_i]}")" \
            "$([ "${LFA_DOCTOR_FIXED[$_i]}" = "1" ] && echo true || echo false)" \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_ACTION[$_i]}")" \
            "$(lfa_doctor_json_escape "${LFA_DOCTOR_HINT[$_i]}")"
    done
    printf ']}\n'
}

lfa_doctor_cmd() {
    local _inst="" _fix=0 _dry=0 _json=0 _yes=0 _arg
    while [ $# -gt 0 ]; do
        _arg="$1"
        case "$_arg" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --fix) _fix=1; shift ;;
            --dry-run) _dry=1; shift ;;
            --json|-j) _json=1; shift ;;
            --yes|-y) _yes=1; shift ;;
            help|-h|--help) lfa_doctor_usage; return 0 ;;
            *) echo "Unknown doctor option: $_arg" >&2; lfa_doctor_usage >&2; return 2 ;;
        esac
    done
    _inst="$(lfa_doctor_pick_instance "$_inst")" || return 1
    local _rootfs
    _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    if [ ! -d "$_rootfs" ]; then
        lfa_doctor_error "Instance '$_inst' rootfs not found."
        return 1
    fi
    lfa_doctor_collect "$_inst" "$_rootfs"
    if [ "$_fix" = "1" ]; then
        lfa_doctor_fix_all "$_inst" "$_dry" "$_yes"
    fi
    if [ "$_json" = "1" ]; then
        lfa_doctor_print_json "$_inst" "$_fix" "$_dry"
    else
        lfa_doctor_print_text "$_inst" "$_fix" "$_dry"
    fi
    lfa_doctor_summary_counts
    [ "$LFA_DOCTOR_COUNT_REMAINING" = "0" ]
}
