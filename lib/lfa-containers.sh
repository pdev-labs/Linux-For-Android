#!/bin/bash
# Userspace container setup for `lfa containers`.
#
# proot cannot run Docker's daemon or provide kernel namespaces/cgroups, so
# this layer configures engines that work with the guest's userspace:
#
#   podman  rootless Podman with the vfs storage driver, crun, and
#           --cgroup-manager=disabled passed to crun. The wrapper adds the
#           proot-safe global flags before every command.
#   udocker udocker with its own state inside the home directory and the
#           PROOT_NO_SECCOMP=1 / PROOT_TMP_DIR workarounds pre-patched in the
#           wrapper and /etc/profile.d.
#
# Files are owned by LFA (each carries LFA_CONTAINERS_MARK) and recorded in
# var/lib/lfa-containers/manifest so `lfa containers disable` removes only
# what this feature wrote. Installed packages are left alone.

LFA_CONTAINERS_MARK="# LFA containers"
LFA_CONTAINERS_STATE_REL="var/lib/lfa-containers"

lfa_containers_usage() {
    cat <<'CONTAINERSHELP'
Usage: lfa containers <command> [options]

  setup | set [options]    configure Podman or udocker inside an instance
  status | st [-i NAME]    show installed engines, wrappers, and config
  doctor | doc [-i NAME]   check the setup; --fix configures missing pieces
  disable | dis [-i NAME]  remove LFA wrappers/config (keep packages)
  help | -h                show this help

setup options:
  -i, --instance NAME      distribution to configure (default: only one)
      --engine ENGINE      podman, udocker, or auto (default: auto)
      --install            install the engine in the guest first
      --dry-run            print the planned files/commands, change nothing

What setup writes (inside the chosen instance):
  /usr/local/bin/podman, /usr/local/bin/lfa-podman
  /usr/local/bin/udocker, /usr/local/bin/lfa-udocker
  /home/USER/.config/lfa-containers/{storage.conf,containers.conf}
  /home/USER/.config/lfa-containers/udocker.env
  /etc/profile.d/lfa-containers.sh

Podman uses storage driver vfs, runtime crun, disables cgroups and
pivot_root, and passes --cgroup-manager=disabled to crun. udocker runs
with UDOCKER_DIR/UDOCKER_TMPDIR, PROOT_NO_SECCOMP=1, and PROOT_TMP_DIR
set inside ~/.udocker.

Examples:
  lfa containers setup -i ubuntu --engine podman --install
  lfa containers setup -i ubuntu --engine udocker
  lfa containers status -i ubuntu
  lfa containers disable -i ubuntu

Limits: proot has no kernel namespaces or cgroups. This sets up userspace
container runtimes; it does not provide a Docker daemon, Docker socket, or
kernel-level isolation. If Podman reports a namespace error on a device,
use `--engine udocker` (which is designed for proot).
CONTAINERSHELP
}

lfa_containers_error() {
    echo "[!] $*" >&2
}

# Relative path of a user's home inside the guest rootfs.
lfa_containers_home_rel() {  # $1 = user
    if [ "${1:-}" = "root" ]; then
        printf 'root'
    else
        printf 'home/%s' "${1:-user}"
    fi
}

lfa_containers_home_guest() {  # $1 = user
    if [ "${1:-}" = "root" ]; then
        printf '/root'
    else
        printf '/home/%s' "${1:-user}"
    fi
}

lfa_containers_owned() {  # $1 = file
    [ ! -e "$1" ] || grep -qF "$LFA_CONTAINERS_MARK" "$1" 2>/dev/null
}

lfa_containers_write_file() {  # $1 = path, $2 = mode, stdin = content
    local _path="$1" _mode="${2:-644}" _tmp
    mkdir -p "$(dirname "$_path")" 2>/dev/null || return 1
    _tmp="${_path}.lfa-tmp.$$"
    if ! cat > "$_tmp"; then
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    fi
    chmod "$_mode" "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_path"
}

lfa_containers_manifest_add() {  # $1 = rootfs, $2 = relative path
    local _rf="$1" _rel="$2" _mf
    case "$_rel" in ''|/*|*..*) return 1 ;; esac
    _mf="$_rf/$LFA_CONTAINERS_STATE_REL/manifest"
    mkdir -p "$_rf/$LFA_CONTAINERS_STATE_REL" 2>/dev/null || return 1
    if [ ! -f "$_mf" ]; then
        printf '%s\n' "$LFA_CONTAINERS_MARK manifest" > "$_mf" 2>/dev/null || return 1
    fi
    grep -Fxq -- "$_rel" "$_mf" 2>/dev/null || printf '%s\n' "$_rel" >> "$_mf" 2>/dev/null || return 1
}

lfa_containers_state_write() {  # $1 = rootfs, $2 = engine, $3 = instance
    local _rf="$1"
    local _dir="$_rf/var/lib/lfa-containers"
    mkdir -p "$_dir" 2>/dev/null || return 1
    {
        printf '%s state\n' "$LFA_CONTAINERS_MARK"
        printf 'ENGINE="%s"\n' "${2:-}"
        printf 'INSTANCE="%s"\n' "${3:-}"
        printf 'CONFIGURED_AT="%s"\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
    } > "$_dir/state.conf" 2>/dev/null || return 1
    lfa_containers_manifest_add "$_rf" "var/lib/lfa-containers/state.conf" || true
}

lfa_containers_state_get() {  # $1 = rootfs, $2 = key
    local _f="$1/var/lib/lfa-containers/state.conf"
    [ -r "$_f" ] || return 0
    sed -n "s/^${2}=\"\\(.*\\)\"$/\\1/p" "$_f" 2>/dev/null | tail -n1
}

lfa_containers_find_podman() {  # $1 = rootfs; prints guest path
    local _rf="$1" _rel
    for _rel in usr/bin/podman bin/podman; do
        if [ -x "$_rf/$_rel" ] && ! grep -qF "$LFA_CONTAINERS_MARK" "$_rf/$_rel" 2>/dev/null; then
            printf '/%s\n' "$_rel"
            return 0
        fi
    done
    return 1
}

lfa_containers_find_crun() {  # $1 = rootfs; prints guest path
    local _rf="$1" _rel
    for _rel in usr/bin/crun bin/crun usr/local/bin/crun; do
        if [ -x "$_rf/$_rel" ] && ! grep -qF "$LFA_CONTAINERS_MARK" "$_rf/$_rel" 2>/dev/null; then
            printf '/%s\n' "$_rel"
            return 0
        fi
    done
    return 1
}

lfa_containers_find_udocker() {  # $1 = rootfs, $2 = user; prints guest path
    local _rf="$1" _home_rel _rel
    _home_rel="$(lfa_containers_home_rel "${2:-user}")"
    for _rel in "$_home_rel/.local/bin/udocker" usr/bin/udocker bin/udocker; do
        if [ -x "$_rf/$_rel" ] && ! grep -qF "$LFA_CONTAINERS_MARK" "$_rf/$_rel" 2>/dev/null; then
            printf '/%s\n' "$_rel"
            return 0
        fi
    done
    return 1
}

lfa_containers_pick_engine() {  # $1 = requested, $2 = rootfs, $3 = user
    local _want="${1:-auto}" _rf="$2" _user="$3"
    case "$_want" in
        podman|udocker) printf '%s\n' "$_want"; return 0 ;;
        auto) ;;
        *) return 1 ;;
    esac
    if lfa_containers_find_podman "$_rf" >/dev/null 2>&1; then
        printf 'podman\n'
    elif lfa_containers_find_udocker "$_rf" "$_user" >/dev/null 2>&1; then
        printf 'udocker\n'
    elif lfa_containers_find_crun "$_rf" >/dev/null 2>&1; then
        printf 'podman\n'
    else
        printf 'podman\n'
    fi
}

lfa_containers_emit_podman_wrapper() {
    cat <<'PODMANWRAP'
#!/bin/sh
# LFA containers wrapper: Podman with proot-safe flags.
_real=""
for _p in /usr/bin/podman /bin/podman; do
    if [ -x "$_p" ]; then
        _real="$_p"
        break
    fi
done
if [ -z "$_real" ]; then
    echo "lfa: podman is not installed. In Termux run: lfa containers setup -i <instance> --install" >&2
    exit 127
fi
: "${CONTAINERS_STORAGE_CONF:=$HOME/.config/lfa-containers/storage.conf}"
: "${CONTAINERS_CONF:=$HOME/.config/lfa-containers/containers.conf}"
: "${XDG_RUNTIME_DIR:=$HOME/.local/run}"
export CONTAINERS_STORAGE_CONF CONTAINERS_CONF XDG_RUNTIME_DIR
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
case "${1:-}" in
    --version|-v|help|-h|--help)
        exec "$_real" "$@"
        ;;
esac
exec "$_real" --storage-driver=vfs --cgroup-manager=cgroupfs \
    --events-backend=file --runtime=crun \
    --runtime-flag cgroup-manager=disabled "$@"
PODMANWRAP
}

lfa_containers_emit_udocker_wrapper() {
    cat <<'UDOCKERWRAP'
#!/bin/sh
# LFA containers wrapper: udocker with proot-safe environment variables.
_real=""
for _p in /usr/bin/udocker /bin/udocker "$HOME/.local/bin/udocker"; do
    if [ -x "$_p" ]; then
        _real="$_p"
        break
    fi
done
if [ -z "$_real" ]; then
    echo "lfa: udocker is not installed. In Termux run: lfa containers setup -i <instance> --engine udocker --install" >&2
    exit 127
fi
: "${UDOCKER_DIR:=$HOME/.udocker}"
: "${UDOCKER_TMPDIR:=$UDOCKER_DIR/tmp}"
: "${PROOT_NO_SECCOMP:=1}"
: "${PROOT_TMP_DIR:=$UDOCKER_TMPDIR/proot}"
export UDOCKER_DIR UDOCKER_TMPDIR PROOT_NO_SECCOMP PROOT_TMP_DIR
mkdir -p "$UDOCKER_DIR" "$UDOCKER_TMPDIR" "$PROOT_TMP_DIR" 2>/dev/null || true
exec "$_real" "$@"
UDOCKERWRAP
}

lfa_containers_emit_profile() {
    cat <<'PROFILE'
# LFA containers: user paths and proot-safe environment for container tools.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) PATH="$HOME/.local/bin:$PATH"; export PATH ;;
esac
: "${CONTAINERS_STORAGE_CONF:=$HOME/.config/lfa-containers/storage.conf}"
: "${CONTAINERS_CONF:=$HOME/.config/lfa-containers/containers.conf}"
export CONTAINERS_STORAGE_CONF CONTAINERS_CONF
: "${UDOCKER_DIR:=$HOME/.udocker}"
: "${UDOCKER_TMPDIR:=$UDOCKER_DIR/tmp}"
: "${PROOT_NO_SECCOMP:=1}"
: "${PROOT_TMP_DIR:=$UDOCKER_TMPDIR/proot}"
export UDOCKER_DIR UDOCKER_TMPDIR PROOT_NO_SECCOMP PROOT_TMP_DIR
mkdir -p "$UDOCKER_TMPDIR" "$PROOT_TMP_DIR" 2>/dev/null || true
PROFILE
}

lfa_containers_emit_storage_conf() {  # $1 = guest home
    printf '%s\n' \
        "$LFA_CONTAINERS_MARK: rootless Podman storage under proot (vfs, no overlayfs)" \
        "[storage]" \
        'driver = "vfs"' \
        "runroot = \"$1/.local/share/containers/runroot\"" \
        "graphroot = \"$1/.local/share/containers/storage\"" \
        "[storage.options]" \
        'ignore_chown_errors = "true"'
}

lfa_containers_emit_containers_conf() {
    printf '%s\n' \
        "$LFA_CONTAINERS_MARK: crun with cgroups disabled for proot" \
        "[containers]" \
        'cgroups = "disabled"' \
        "[engine]" \
        'runtime = "crun"' \
        'cgroup_manager = "cgroupfs"' \
        'no_pivot_root = true' \
        'events_logger = "file"'
}

lfa_containers_emit_udocker_env() {
    cat <<'UDOCKERENV'
# LFA containers: udocker environment patched for proot.
UDOCKER_DIR="$HOME/.udocker"
UDOCKER_TMPDIR="$HOME/.udocker/tmp"
PROOT_NO_SECCOMP=1
PROOT_TMP_DIR="$HOME/.udocker/tmp/proot"
export UDOCKER_DIR UDOCKER_TMPDIR PROOT_NO_SECCOMP PROOT_TMP_DIR
UDOCKERENV
}

lfa_containers_install_podman_cmd() {  # $1 = rootfs
    local _rf="$1"
    if [ -x "$_rf/usr/bin/apt-get" ] || [ -x "$_rf/bin/apt-get" ]; then
        printf 'apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y podman crun'
    elif [ -x "$_rf/sbin/apk" ] || [ -x "$_rf/usr/bin/apk" ]; then
        printf 'apk add --no-cache podman crun'
    elif [ -x "$_rf/usr/bin/dnf" ] || [ -x "$_rf/bin/dnf" ]; then
        printf 'dnf install -y podman crun'
    elif [ -x "$_rf/usr/bin/zypper" ] || [ -x "$_rf/bin/zypper" ]; then
        printf 'zypper --non-interactive install podman crun'
    elif [ -x "$_rf/usr/bin/pacman" ]; then
        printf 'pacman -Sy --noconfirm podman crun'
    elif [ -x "$_rf/usr/bin/xbps-install" ]; then
        printf 'xbps-install -Sy podman crun'
    else
        return 1
    fi
}

lfa_containers_install_cmd() {  # $1 = engine, $2 = rootfs, $3 = user
    local _engine="$1" _rf="$2" _user="$3"
    case "$_engine" in
        podman) lfa_containers_install_podman_cmd "$_rf" ;;
        udocker)
            printf '%s' 'python3 -m pip --version >/dev/null 2>&1 || { echo "lfa: python3/pip is missing; install python3-pip first." >&2; exit 127; }; python3 -m pip install --user --upgrade udocker 2>/dev/null || python3 -m pip install --user --break-system-packages --upgrade udocker' ;;
        *) return 1 ;;
    esac
}

lfa_containers_run_install() {  # $1 = instance, $2 = engine, $3 = rootfs, $4 = user
    local _inst="$1" _engine="$2" _rf="$3" _user="$4" _cmd _rc=0
    _cmd="$(lfa_containers_install_cmd "$_engine" "$_rf" "$_user")" || {
        lfa_containers_error "No supported package manager found in $_inst for $_engine."
        return 1
    }
    _cmd="PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; $_cmd"
    echo "[*] Installing $_engine in $_inst..."
    if [ "$_engine" = "podman" ]; then
        # Package installation needs the guest root account. The login flags
        # are a word list (pd_login_flags), so do not quote the expansion.
        # shellcheck disable=SC2046
        proot-distro login $(pd_login_flags "$_inst") "$_inst" -- \
            /bin/sh -c "$_cmd" || _rc=$?
    else
        # pip --user must run as the desktop user so the entry point lands in
        # that user's ~/.local/bin.
        # shellcheck disable=SC2046
        proot-distro login $(pd_login_flags "$_inst") "$_inst" --user "$_user" \
            --shared-tmp -- /bin/sh -c "$_cmd" || _rc=$?
    fi
    if [ "$_rc" -ne 0 ]; then
        lfa_containers_error "Installing $_engine failed (exit $_rc); configuring files anyway."
        return "$_rc"
    fi
    return 0
}

lfa_containers_write_owned() {  # $1 = rootfs, $2 = guest relative path, $3 = mode
    local _rf="$1" _rel="$2" _mode="${3:-644}"
    local _f="$_rf/$_rel" _rc=0 _tmp
    _tmp="$(mktemp "${TMPDIR:-/tmp}/lfa-containers.XXXXXX")" || return 1
    if ! cat > "$_tmp"; then
        rm -f "$_tmp"
        return 1
    fi
    if ! lfa_containers_owned "$_f"; then
        _rc=0
        lfa_containers_error "Keeping existing non-LFA file: /$_rel"
        rm -f "$_tmp"
        return 2
    fi
    mkdir -p "$(dirname "$_f")" 2>/dev/null || { rm -f "$_tmp"; return 1; }
    chmod "$_mode" "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_f" || { rm -f "$_tmp"; return 1; }
    lfa_containers_manifest_add "$_rf" "$_rel" || return 1
    return 0
}

# Returns 0 when written, 2 when an unowned file was kept, 1 on I/O error.
lfa_containers_put() {  # $1 = rootfs, $2 = rel, $3 = mode, $4 = emitter function
    local _rf="$1" _rel="$2" _mode="$3" _fn="$4"
    if ! lfa_containers_owned "$_rf/$_rel"; then
        lfa_containers_error "Keeping existing non-LFA file: /$_rel"
        return 2
    fi
    "$_fn" | lfa_containers_write_owned "$_rf" "$_rel" "$_mode"
}

# Same as lfa_containers_put, but keeping an existing non-LFA file is not an
# error: setup finishes the rest of the configuration and reports the conflict.
lfa_containers_put_ok() {
    local _rc=0
    lfa_containers_put "$@" || _rc=$?
    [ "$_rc" = "0" ] || [ "$_rc" = "2" ] && return 0
    return 1
}

lfa_containers_write_text() {  # $1 = rootfs, $2 = rel, $3 = mode, $4 = text
    local _rf="$1" _rel="$2" _mode="$3" _text="$4"
    if ! lfa_containers_owned "$_rf/$_rel"; then
        lfa_containers_error "Keeping existing non-LFA file: /$_rel"
        return 2
    fi
    printf '%s\n' "$_text" | lfa_containers_write_owned "$_rf" "$_rel" "$_mode"
}

lfa_containers_write_text_ok() {
    local _rc=0
    lfa_containers_write_text "$@" || _rc=$?
    [ "$_rc" = "0" ] || [ "$_rc" = "2" ] && return 0
    return 1
}

lfa_containers_write_podman() {  # $1 = rootfs, $2 = user, $3 = dry
    local _rf="$1" _user="$2" _dry="${3:-0}" _home_rel _home_guest _rc=0
    local _rel _mode _fn
    _home_rel="$(lfa_containers_home_rel "$_user")"
    _home_guest="$(lfa_containers_home_guest "$_user")"
    if [ "$_dry" = "1" ]; then
        echo "[dry-run] would write /usr/local/bin/lfa-podman and /usr/local/bin/podman"
        echo "[dry-run] would write $_home_guest/.config/lfa-containers/storage.conf (driver=vfs)"
        echo "[dry-run] would write $_home_guest/.config/lfa-containers/containers.conf (runtime=crun, cgroups=disabled, no_pivot_root)"
        echo "[dry-run] wrapper flags: --storage-driver=vfs --cgroup-manager=cgroupfs --events-backend=file --runtime=crun --runtime-flag cgroup-manager=disabled"
        return 0
    fi
    lfa_containers_put_ok "$_rf" "usr/local/bin/lfa-podman" 755 \
        lfa_containers_emit_podman_wrapper || _rc=1
    lfa_containers_put_ok "$_rf" "usr/local/bin/podman" 755 \
        lfa_containers_emit_podman_wrapper || _rc=1
    lfa_containers_write_text_ok "$_rf" \
        "$_home_rel/.config/lfa-containers/storage.conf" 644 \
        "$(lfa_containers_emit_storage_conf "$_home_guest")" || _rc=1
    lfa_containers_write_text_ok "$_rf" \
        "$_home_rel/.config/lfa-containers/containers.conf" 644 \
        "$(lfa_containers_emit_containers_conf)" || _rc=1
    mkdir -p "$_rf/$_home_rel/.local/share/containers/storage" \
             "$_rf/$_home_rel/.local/share/containers/runroot" 2>/dev/null || true
    return "$_rc"
}

lfa_containers_write_udocker() {  # $1 = rootfs, $2 = user, $3 = dry
    local _rf="$1" _user="$2" _dry="${3:-0}" _home_rel _home_guest _rc=0
    _home_rel="$(lfa_containers_home_rel "$_user")"
    _home_guest="$(lfa_containers_home_guest "$_user")"
    if [ "$_dry" = "1" ]; then
        echo "[dry-run] would write /usr/local/bin/lfa-udocker and /usr/local/bin/udocker"
        echo "[dry-run] would write $_home_guest/.config/lfa-containers/udocker.env"
        echo "[dry-run] env: UDOCKER_DIR=$_home_guest/.udocker UDOCKER_TMPDIR=\$UDOCKER_DIR/tmp PROOT_NO_SECCOMP=1 PROOT_TMP_DIR=\$UDOCKER_TMPDIR/proot"
        return 0
    fi
    lfa_containers_put_ok "$_rf" "usr/local/bin/lfa-udocker" 755 \
        lfa_containers_emit_udocker_wrapper || _rc=1
    lfa_containers_put_ok "$_rf" "usr/local/bin/udocker" 755 \
        lfa_containers_emit_udocker_wrapper || _rc=1
    lfa_containers_put_ok "$_rf" "$_home_rel/.config/lfa-containers/udocker.env" 644 \
        lfa_containers_emit_udocker_env || _rc=1
    mkdir -p "$_rf/$_home_rel/.udocker/tmp/proot" 2>/dev/null || true
    return "$_rc"
}

lfa_containers_write_profile() {  # $1 = rootfs
    lfa_containers_put_ok "$1" "etc/profile.d/lfa-containers.sh" 644 \
        lfa_containers_emit_profile
}

lfa_containers_status() {
    local _inst="" _rf _user _home_rel _home_guest _engine
    local _podman _crun _udocker _state _pconfig _uconfig _profile _wrapper
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_containers_usage; return 0 ;;
            *) lfa_containers_error "Unknown option: $1"; return 2 ;;
        esac
    done
    CLI_INSTANCE="$_inst"
    require_proot_distro || return 1
    if [ -z "$(pd_instances 2>/dev/null)" ]; then
        lfa_containers_error "No distributions installed."
        return 1
    fi
    select_installed_instance || return 1
    _inst="$INSTANCE_NAME"
    _rf="$(pd_rootfs "$_inst")"
    _user="$(lfa_appimage_user "$_inst")"
    _home_rel="$(lfa_containers_home_rel "$_user")"
    _home_guest="$(lfa_containers_home_guest "$_user")"
    _podman="$(lfa_containers_find_podman "$_rf" 2>/dev/null || true)"
    _crun="$(lfa_containers_find_crun "$_rf" 2>/dev/null || true)"
    _udocker="$(lfa_containers_find_udocker "$_rf" "$_user" 2>/dev/null || true)"
    _state="$(lfa_containers_state_get "$_rf" ENGINE)"
    _pconfig="$_rf/$_home_rel/.config/lfa-containers/storage.conf"
    _uconfig="$_rf/$_home_rel/.config/lfa-containers/udocker.env"
    _profile="$_rf/etc/profile.d/lfa-containers.sh"
    echo "Containers for $_inst"
    echo "  user:       $_user"
    if [ -n "$_podman" ]; then
        echo "  podman:     installed ($_podman)"
    else
        echo "  podman:     not installed"
    fi
    if [ -n "$_crun" ]; then
        echo "  crun:       installed ($_crun)"
    else
        echo "  crun:       not installed"
    fi
    if [ -n "$_udocker" ]; then
        echo "  udocker:    installed ($_udocker)"
    else
        echo "  udocker:    not installed"
    fi
    if [ -n "$_state" ]; then
        echo "  engine:     $_state (configured)"
    else
        echo "  engine:     none (run: lfa containers setup -i $_inst)"
    fi
    for _wrapper in usr/local/bin/podman usr/local/bin/lfa-podman \
                    usr/local/bin/udocker usr/local/bin/lfa-udocker; do
        if [ -f "$_rf/$_wrapper" ] && grep -qF "$LFA_CONTAINERS_MARK" "$_rf/$_wrapper" 2>/dev/null; then
            echo "  wrapper:    /$_wrapper (LFA)"
        fi
    done
    if [ -f "$_pconfig" ] && grep -qF "$LFA_CONTAINERS_MARK" "$_pconfig" 2>/dev/null; then
        echo "  podman:     config $_home_guest/.config/lfa-containers/storage.conf (vfs, crun)"
    fi
    if [ -f "$_uconfig" ] && grep -qF "$LFA_CONTAINERS_MARK" "$_uconfig" 2>/dev/null; then
        echo "  udocker:    env $_home_guest/.config/lfa-containers/udocker.env"
    fi
    if [ -f "$_profile" ] && grep -qF "$LFA_CONTAINERS_MARK" "$_profile" 2>/dev/null; then
        echo "  profile:    /etc/profile.d/lfa-containers.sh"
    fi
    echo "  limit:      no kernel namespaces/cgroups; userspace OCI runtimes only"
    if [ -z "$_state" ]; then
        echo "  next:       lfa containers setup -i $_inst --engine podman --install"
    elif [ "$_state" = "podman" ] && [ -z "$_crun" ]; then
        echo "  next:       install crun: lfa containers setup -i $_inst --engine podman --install"
    fi
    return 0
}

lfa_containers_setup() {
    local _inst="" _engine="auto" _install=0 _dry=0 _rf _user _resolved _rc=0
    local _home_rel _home_guest _install_cmd
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --engine)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _engine="$2"; shift 2 ;;
            --engine=*) _engine="${1#*=}"; shift ;;
            --install) _install=1; shift ;;
            --dry-run|--dry) _dry=1; shift ;;
            -h|--help) lfa_containers_usage; return 0 ;;
            *) lfa_containers_error "Unknown option: $1"; return 2 ;;
        esac
    done
    case "$_engine" in
        podman|udocker|auto) ;;
        *) lfa_containers_error "Unknown engine '$_engine' (use podman, udocker, or auto)."; return 2 ;;
    esac
    CLI_INSTANCE="$_inst"
    require_proot_distro || return 1
    if [ -z "$(pd_instances 2>/dev/null)" ]; then
        lfa_containers_error "No distributions installed."
        return 1
    fi
    select_installed_instance || return 1
    _inst="$INSTANCE_NAME"
    _rf="$(pd_rootfs "$_inst")"
    [ -d "$_rf" ] || { lfa_containers_error "Rootfs missing for $_inst."; return 1; }
    _user="$(lfa_appimage_user "$_inst")"
    _home_rel="$(lfa_containers_home_rel "$_user")"
    _home_guest="$(lfa_containers_home_guest "$_user")"
    _resolved="$(lfa_containers_pick_engine "$_engine" "$_rf" "$_user")" || {
        lfa_containers_error "Could not choose an engine."; return 2
    }
    if [ "$_install" = "1" ]; then
        _install_cmd="$(lfa_containers_install_cmd "$_resolved" "$_rf" "$_user" 2>/dev/null || true)"
        if [ -z "$_install_cmd" ]; then
            lfa_containers_error "No supported package manager or installer found in $_inst for $_resolved."
            return 1
        fi
        if [ "$_dry" = "1" ]; then
            echo "[dry-run] would install $_resolved in $_inst:"
            echo "          $_install_cmd"
        else
            lfa_containers_run_install "$_inst" "$_resolved" "$_rf" "$_user" || _rc=$?
        fi
    fi
    if [ "$_dry" = "1" ]; then
        echo "[dry-run] containers setup for $_inst: engine=$_resolved, user=$_user"
        if [ "$_resolved" = "podman" ]; then
            lfa_containers_write_podman "$_rf" "$_user" 1 || _rc=1
        else
            lfa_containers_write_udocker "$_rf" "$_user" 1 || _rc=1
        fi
        echo "[dry-run] would write /etc/profile.d/lfa-containers.sh"
        echo "[dry-run] no files were changed"
        return "$_rc"
    fi
    if [ "$_resolved" = "podman" ]; then
        lfa_containers_write_podman "$_rf" "$_user" 0 || _rc=$?
    else
        lfa_containers_write_udocker "$_rf" "$_user" 0 || _rc=$?
    fi
    lfa_containers_write_profile "$_rf" || _rc=$?
    lfa_containers_state_write "$_rf" "$_resolved" "$_inst" || _rc=$?
    [ "$_rc" = "0" ] || lfa_containers_error "Some files could not be written; run 'lfa containers status -i $_inst'."
    echo "[*] Containers configured for $_inst ($_resolved, user $_user)"
    if [ "$_resolved" = "podman" ]; then
        echo "    config:     $_home_guest/.config/lfa-containers/storage.conf (driver=vfs)"
        echo "    engine:     $_home_guest/.config/lfa-containers/containers.conf (runtime=crun, cgroups=disabled, no_pivot_root)"
        echo "    wrappers:   /usr/local/bin/podman, /usr/local/bin/lfa-podman"
        echo "    flags:      --storage-driver=vfs --cgroup-manager=cgroupfs --runtime=crun --runtime-flag cgroup-manager=disabled"
        echo "    use inside $_inst:  podman pull alpine && podman run --rm -it alpine sh"
        echo "    note:       proot has no namespaces/cgroups; if Podman reports a namespace error, use:"
        echo "                lfa containers setup -i $_inst --engine udocker --install"
    else
        echo "    env:        $_home_guest/.config/lfa-containers/udocker.env"
        echo "    wrappers:   /usr/local/bin/udocker, /usr/local/bin/lfa-udocker"
        echo "    patched:    UDOCKER_DIR, UDOCKER_TMPDIR, PROOT_NO_SECCOMP=1, PROOT_TMP_DIR"
        echo "    use inside $_inst:  udocker pull alpine && udocker run alpine sh"
        echo "    first run:  udocker install   (downloads its proot runtime)"
    fi
    echo "    profile:    /etc/profile.d/lfa-containers.sh"
    return "$_rc"
}

lfa_containers_disable() {
    local _inst="" _rf _rel _f _removed=0 _mf _all
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_containers_usage; return 0 ;;
            *) lfa_containers_error "Unknown option: $1"; return 2 ;;
        esac
    done
    # shellcheck disable=SC2034  # read by select_installed_instance (sourced)
    CLI_INSTANCE="$_inst"
    require_proot_distro || return 1
    if [ -z "$(pd_instances 2>/dev/null)" ]; then
        lfa_containers_error "No distributions installed."
        return 1
    fi
    select_installed_instance || return 1
    _inst="$INSTANCE_NAME"
    _rf="$(pd_rootfs "$_inst")"
    _mf="$_rf/$LFA_CONTAINERS_STATE_REL/manifest"
    if [ ! -f "$_mf" ]; then
        echo "[*] No LFA containers files are configured for $_inst."
        return 0
    fi
    while IFS= read -r _rel; do
        case "$_rel" in ''|'#'*|/*|*..*) continue ;; esac
        _f="$_rf/$_rel"
        if [ -f "$_f" ] && grep -qF "$LFA_CONTAINERS_MARK" "$_f" 2>/dev/null; then
            rm -f "$_f" && _removed=$((_removed + 1))
        fi
    done < "$_mf"
    rm -rf "${_rf:?}/$LFA_CONTAINERS_STATE_REL" 2>/dev/null || true
    echo "[*] Removed $_removed LFA containers file(s) from $_inst."
    echo "    Engine packages and per-user container data were left in place."
    return 0
}

lfa_containers_doctor() {
    local _fix=0 _inst="" _engine="auto"
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --fix) _fix=1; shift ;;
            --engine)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _engine="$2"; shift 2 ;;
            -h|--help) lfa_containers_usage; return 0 ;;
            *) lfa_containers_error "Unknown option: $1"; return 2 ;;
        esac
    done
    if [ "$_fix" = "1" ]; then
        lfa_containers_setup -i "$_inst" --engine "$_engine"
        return $?
    fi
    lfa_containers_status -i "$_inst"
    return $?
}

lfa_containers_cmd() {
    local _sub="${1:-status}"
    [ $# -gt 0 ] && shift || true
    case "$_sub" in
        setup|set|configure|en|enable) lfa_containers_setup "$@" ;;
        status|st|show) lfa_containers_status "$@" ;;
        disable|dis|off) lfa_containers_disable "$@" ;;
        doctor|doc) lfa_containers_doctor "$@" ;;
        help|-h|--help) lfa_containers_usage ;;
        *) echo "Unknown containers command: $_sub" >&2; lfa_containers_usage >&2; return 2 ;;
    esac
}
