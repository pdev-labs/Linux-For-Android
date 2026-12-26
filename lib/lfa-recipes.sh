#!/bin/bash
# Declarative environment recipes for Linux for Android (`lfa recipe`).
#
# A recipe is a small key/value file (format `lfa-recipe-v1`).  It is parsed
# line by line; it is never sourced or eval'd.  Built-in recipes are embedded
# below (trusted).  Local recipe files must be passed explicitly and their
# post-install hooks are skipped unless `--allow-hooks` is given.  Applying a
# recipe never installs a distro or changes its desktop/display settings; it
# installs the recipe's packages for the instance's package manager, writes
# its managed `/etc/profile.d/lfa-recipe-<name>.sh` environment file, and runs
# any approved hooks once (guarded by marker files inside the guest).
#
# Package names, env keys, service/port/volume tokens and recipe names are
# validated before anything is executed.  Package installation and profile
# writes are idempotent: running `apply` twice does not duplicate packages and
# rewrites an unchanged environment file only when its content changes.

LFA_RECIPE_FORMAT="lfa-recipe-v1"

lfa_recipe_error() {
    echo "[!] $*" >&2
}

lfa_recipe_usage() {
    cat <<'RECIPEHELP'
Linux for Android - declarative environment recipes

Usage: lfa recipe <command> [options]

  list (ls) [--json]       list built-in recipes
  show NAME [--json]       show one built-in recipe or FILE
  apply NAME|FILE [-i NAME] [--dry-run] [--allow-hooks] [--json]
                           idempotently apply packages, environment and
                           approved hooks to an installed instance
  export [-i NAME] [-o FILE] [--force]
                           write a recipe describing an installed instance
                           (default: stdout)
  validate FILE            validate a recipe file without applying it
  help                     show this help

Options:
  -i, --instance NAME      instance to apply to or export from (required
                           when several are installed)
      --dry-run            print the plan without changing anything
      --allow-hooks        allow post-install hooks from a local recipe file
      -o, --output FILE    output path for export (default: stdout)
      --force              overwrite an existing export output file
      --json               JSON output for list/show/apply

Recipe format (lfa-recipe-v1): key=value lines, "#" comments, and repeated
ENV=KEY=VALUE or HOOK=SHELL lines.  Known keys: FORMAT, NAME, TITLE,
DESCRIPTION, DISTRO, VERSION, DESKTOP, BACKEND, PACKAGES_APT,
PACKAGES_DNF, PACKAGES_ZYPPER, PACKAGES_PACMAN, PACKAGES_APK,
PACKAGES_XBPS, SERVICES, PORTS, VOLUMES, GPU, DISPLAY, ENV, HOOK.

Built-in recipes include minimal, python-dev, web-dev, office,
retro-gaming and code-server.  A recipe describes a recommended distro,
desktop/backend, package set, metadata and optional hooks; applying it to an
existing instance installs packages for that instance's package manager,
writes /etc/profile.d/lfa-recipe-<name>.sh, and runs hooks once.  Local
recipe hooks are skipped unless --allow-hooks is explicit; listing and
validating never execute anything.  Services, ports, volumes, GPU/display
fields are metadata (proot has no systemd); export records the instance's
distro, version, desktop/backend and installed dpkg packages, not inferred
environment or hooks.  Recipe files are not encrypted and package
installation needs network/package sources.
RECIPEHELP
}

lfa_recipe_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_recipe_builtin_names() {
    printf '%s\n' minimal python-dev web-dev office retro-gaming code-server
}

lfa_recipe_builtin_data() {  # $1 = built-in name
    case "${1:-}" in
        minimal)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=minimal
TITLE=Minimal terminal
DESCRIPTION=Small terminal toolset for a fresh CLI instance
DISTRO=any
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=bash coreutils nano
PACKAGES_DNF=bash coreutils nano
PACKAGES_ZYPPER=bash coreutils nano
PACKAGES_PACMAN=bash coreutils nano
PACKAGES_APK=bash coreutils nano
PACKAGES_XBPS=bash coreutils nano
GPU=off
DISPLAY=none
RECIPE
            ;;
        python-dev)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=python-dev
TITLE=Python development
DESCRIPTION=Python 3, pip, venv, git and build tools
DISTRO=any
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=python3 python3-pip python3-venv git build-essential
PACKAGES_DNF=python3 python3-pip git gcc make
PACKAGES_ZYPPER=python3 python3-pip git gcc make
PACKAGES_PACMAN=python python-pip git base-devel
PACKAGES_APK=python3 py3-pip git build-base
PACKAGES_XBPS=python3 python3-pip git base-devel
ENV=PYTHONUNBUFFERED=1
GPU=auto
DISPLAY=auto
RECIPE
            ;;
        web-dev)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=web-dev
TITLE=Web development
DESCRIPTION=Node.js, npm, git and curl for web projects
DISTRO=any
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=nodejs npm git curl
PACKAGES_DNF=nodejs npm git curl
PACKAGES_ZYPPER=nodejs npm git curl
PACKAGES_PACMAN=nodejs npm git curl
PACKAGES_APK=nodejs npm git curl
PACKAGES_XBPS=nodejs npm git curl
ENV=NODE_ENV=development
GPU=auto
DISPLAY=auto
RECIPE
            ;;
        office)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=office
TITLE=Office desktop
DESCRIPTION=LibreOffice for an existing X11 or VNC desktop
DISTRO=any
VERSION=any
DESKTOP=xfce4
BACKEND=x11
PACKAGES_APT=libreoffice
PACKAGES_DNF=libreoffice
PACKAGES_ZYPPER=libreoffice
PACKAGES_PACMAN=libreoffice-fresh
PACKAGES_APK=libreoffice
PACKAGES_XBPS=libreoffice
GPU=auto
DISPLAY=auto
RECIPE
            ;;
        retro-gaming)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=retro-gaming
TITLE=Retro gaming
DESCRIPTION=RetroArch emulator frontend (add libretro cores separately)
DISTRO=any
VERSION=any
DESKTOP=xfce4
BACKEND=x11
PACKAGES_APT=retroarch
PACKAGES_DNF=retroarch
PACKAGES_ZYPPER=retroarch
PACKAGES_PACMAN=retroarch
PACKAGES_APK=retroarch
PACKAGES_XBPS=retroarch
GPU=auto
DISPLAY=auto
RECIPE
            ;;
        code-server)
            cat <<'RECIPE'
FORMAT=lfa-recipe-v1
NAME=code-server
TITLE=Code-server workspace
DESCRIPTION=Code-server prerequisites and official installer hook
DISTRO=debian
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=curl git ca-certificates
PACKAGES_DNF=curl git ca-certificates
PACKAGES_ZYPPER=curl git ca-certificates
PACKAGES_PACMAN=curl git ca-certificates
PACKAGES_APK=curl git ca-certificates
PACKAGES_XBPS=curl git ca-certificates
SERVICES=code-server
PORTS=8080
GPU=auto
DISPLAY=none
HOOK=command -v code-server >/dev/null 2>&1 || curl -fsSL https://code-server.dev/install.sh | sh
RECIPE
            ;;
        *) return 1 ;;
    esac
}

lfa_recipe_trim() {
    printf '%s' "${1:-}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

lfa_recipe_strip_quotes() {  # $1 = value
    local _v="${1:-}"
    case "$_v" in
        \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
        \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
    esac
    printf '%s' "$_v"
}

lfa_recipe_valid_token() {  # safe package/name token
    case "${1:-}" in
        ''|*[!A-Za-z0-9._+:-]*) return 1 ;;
    esac
    return 0
}

lfa_recipe_valid_name() {
    case "${1:-}" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
    [ "${#1}" -le 64 ] || return 1
    return 0
}

lfa_recipe_valid_env_key() {
    case "${1:-}" in
        ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) return 1 ;;
    esac
    return 0
}

# Parse a recipe from stdin into LR_* globals.  Never executes recipe text.
lfa_recipe_parse_stream() {  # $1 = error prefix/label
    local _label="${1:-recipe}" _lineno=0 _line _key _val _tok
    LR_NAME=""; LR_TITLE=""; LR_DESCRIPTION=""; LR_DISTRO=""; LR_VERSION=""
    LR_DESKTOP=""; LR_BACKEND=""; LR_GPU=""; LR_DISPLAY=""; LR_SERVICES=""
    LR_PORTS=""; LR_VOLUMES=""
    LR_PKG_APT=""; LR_PKG_DNF=""; LR_PKG_ZYPPER=""; LR_PKG_PACMAN=""
    LR_PKG_APK=""; LR_PKG_XBPS=""
    LR_ENV=(); LR_HOOK=()
    while IFS= read -r _line || [ -n "$_line" ]; do
        _lineno=$((_lineno + 1))
        _line="${_line%$'\r'}"
        _line="$(lfa_recipe_trim "$_line")"
        [ -z "$_line" ] && continue
        case "$_line" in \#*) continue ;; esac
        case "$_line" in
            *=*) ;;
            *) lfa_recipe_error "$_label: line $_lineno is not KEY=VALUE"; return 1 ;;
        esac
        _key="$(lfa_recipe_trim "${_line%%=*}")"
        _val="$(lfa_recipe_trim "${_line#*=}")"
        _val="$(lfa_recipe_strip_quotes "$_val")"
        case "$_key" in
            FORMAT)
                [ "$_val" = "$LFA_RECIPE_FORMAT" ] || { lfa_recipe_error "$_label: unsupported recipe format '$_val' (expected $LFA_RECIPE_FORMAT)"; return 1; }
                ;;
            NAME) LR_NAME="$_val" ;;
            TITLE) LR_TITLE="$_val" ;;
            DESCRIPTION) LR_DESCRIPTION="$_val" ;;
            DISTRO) LR_DISTRO="$_val" ;;
            VERSION) LR_VERSION="$_val" ;;
            DESKTOP) LR_DESKTOP="$_val" ;;
            BACKEND) LR_BACKEND="$_val" ;;
            GPU) LR_GPU="$_val" ;;
            DISPLAY) LR_DISPLAY="$_val" ;;
            SERVICES) LR_SERVICES="$_val" ;;
            PORTS) LR_PORTS="$_val" ;;
            VOLUMES) LR_VOLUMES="$_val" ;;
            PACKAGES_APT) LR_PKG_APT="$_val" ;;
            PACKAGES_DNF) LR_PKG_DNF="$_val" ;;
            PACKAGES_ZYPPER) LR_PKG_ZYPPER="$_val" ;;
            PACKAGES_PACMAN) LR_PKG_PACMAN="$_val" ;;
            PACKAGES_APK) LR_PKG_APK="$_val" ;;
            PACKAGES_XBPS) LR_PKG_XBPS="$_val" ;;
            ENV)
                case "$_val" in
                    *=*) ;;
                    *) lfa_recipe_error "$_label: line $_lineno ENV must be KEY=VALUE"; return 1 ;;
                esac
                case "$_val" in
                    *$'\n'*|*$'\r'*) lfa_recipe_error "$_label: line $_lineno ENV contains a newline"; return 1 ;;
                esac
                LR_ENV+=("$_val")
                ;;
            HOOK)
                [ -n "$_val" ] || { lfa_recipe_error "$_label: line $_lineno empty HOOK"; return 1; }
                LR_HOOK+=("$_val")
                ;;
            *) lfa_recipe_error "$_label: line $_lineno unknown recipe key '$_key'"; return 1 ;;
        esac
    done
    lfa_recipe_validate_parsed "$_label" || return 1
    return 0
}

lfa_recipe_validate_parsed() {  # $1 = label
    local _label="${1:-recipe}" _e _k _v _tok
    [ -n "$LR_NAME" ] || { lfa_recipe_error "$_label: missing NAME"; return 1; }
    lfa_recipe_valid_name "$LR_NAME" || { lfa_recipe_error "$_label: invalid recipe NAME '$LR_NAME'"; return 1; }
    case "${LR_DISTRO:-any}" in
        any|ubuntu|debian|kali|fedora|opensuse|archlinux|void|alpine) ;;
        *[!A-Za-z0-9._-]*|'') lfa_recipe_error "$_label: invalid DISTRO '$LR_DISTRO'"; return 1 ;;
    esac
    case "${LR_DESKTOP:-none}" in
        any|xfce4|lxde|mate|gnome|none) ;;
        *) lfa_recipe_error "$_label: invalid DESKTOP '$LR_DESKTOP' (xfce4, lxde, mate, gnome, none or any)"; return 1 ;;
    esac
    case "${LR_BACKEND:-none}" in
        any|x11|vnc|both|none) ;;
        *) lfa_recipe_error "$_label: invalid BACKEND '$LR_BACKEND'"; return 1 ;;
    esac
    case "${LR_GPU:-auto}" in
        auto|on|off) ;;
        *) lfa_recipe_error "$_label: invalid GPU '$LR_GPU' (auto, on or off)"; return 1 ;;
    esac
    case "${LR_DISPLAY:-auto}" in
        auto|x11|vnc|none) ;;
        *) lfa_recipe_error "$_label: invalid DISPLAY '$LR_DISPLAY'"; return 1 ;;
    esac
    for _v in "$LR_PKG_APT" "$LR_PKG_DNF" "$LR_PKG_ZYPPER" "$LR_PKG_PACMAN" "$LR_PKG_APK" "$LR_PKG_XBPS"; do
        for _tok in $_v; do
            lfa_recipe_valid_token "$_tok" || { lfa_recipe_error "$_label: invalid package token '$_tok'"; return 1; }
        done
    done
    for _e in ${LR_ENV[@]+"${LR_ENV[@]}"}; do
        _k="${_e%%=*}"; _v="${_e#*=}"
        lfa_recipe_valid_env_key "$_k" || { lfa_recipe_error "$_label: invalid ENV key '$_k'"; return 1; }
        case "$_v" in *$'\n'*|*$'\r'*) lfa_recipe_error "$_label: ENV value contains a newline"; return 1 ;; esac
    done
    for _v in $LR_SERVICES; do
        case "$_v" in
            *[!A-Za-z0-9_.:+@-]*) lfa_recipe_error "$_label: invalid SERVICES token '$_v'"; return 1 ;;
        esac
    done
    for _v in $LR_VOLUMES; do
        case "$_v" in
            *[!A-Za-z0-9_./:+@-]*) lfa_recipe_error "$_label: invalid VOLUMES token '$_v'"; return 1 ;;
        esac
    done
    for _v in $LR_PORTS; do
        case "$_v" in
            ''|*[!0-9:/-]*) lfa_recipe_error "$_label: invalid PORTS value '$_v'"; return 1 ;;
        esac
    done
    return 0
}

lfa_recipe_load_builtin() {  # $1 = name
    local _name="$1"
    lfa_recipe_builtin_names | grep -Fxq -- "$_name" || return 1
    lfa_recipe_parse_stream "built-in recipe $_name" < <(lfa_recipe_builtin_data "$_name")
}

lfa_recipe_load_file() {  # $1 = path
    local _file="$1"
    [ -r "$_file" ] || { lfa_recipe_error "Recipe file not readable: $_file"; return 1; }
    lfa_recipe_parse_stream "recipe file $_file" < "$_file"
}

lfa_recipe_resolve() {  # $1 = name or path; sets LR_SOURCE_KIND/LR_SOURCE/LR_TRUSTED
    local _arg="$1"
    LR_SOURCE_KIND=""; LR_SOURCE=""; LR_TRUSTED=0
    if [ -f "$_arg" ]; then
        lfa_recipe_load_file "$_arg" || return 1
        LR_SOURCE_KIND="file"; LR_SOURCE="$_arg"; LR_TRUSTED=0
        return 0
    fi
    if lfa_recipe_load_builtin "$_arg"; then
        LR_SOURCE_KIND="builtin"; LR_SOURCE="$_arg"; LR_TRUSTED=1
        return 0
    fi
    lfa_recipe_error "Unknown recipe or missing file: $_arg"
    return 1
}

lfa_recipe_pick_instance() {  # $1 = requested or empty; prints instance
    local _want="${1:-}" _inst
    if declare -F lfa_slots_cli_pick_instance >/dev/null 2>&1; then
        lfa_slots_cli_pick_instance "$_want"
        return $?
    fi
    mapfile -t _list < <(pd_instances 2>/dev/null || true)
    if [ "${#_list[@]}" -eq 0 ]; then
        lfa_recipe_error "No distributions installed."
        return 1
    fi
    if [ -n "$_want" ]; then
        for _inst in "${_list[@]}"; do
            [ "$_inst" = "$_want" ] && { printf '%s\n' "$_want"; return 0; }
        done
        lfa_recipe_error "No installed distribution named '$_want'."
        return 1
    fi
    if [ "${#_list[@]}" -eq 1 ]; then
        printf '%s\n' "${_list[0]}"; return 0
    fi
    lfa_recipe_error "Multiple distributions installed. Choose one with -i NAME:"
    printf '    %s\n' "${_list[@]}" >&2
    return 1
}

lfa_recipe_detect_distro() {  # $1 = instance
    local _inst="$1" _rootfs _conf _d="" _osr _v
    _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    _conf="$_rootfs/etc/termux-linux-manager.conf"
    if [ -r "$_conf" ]; then
        _d="$(sed -n 's/^DISTRO="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)"
    fi
    if [ -z "$_d" ]; then
        _osr="$_rootfs/etc/os-release"
        if [ -r "$_osr" ]; then
            _v="$(sed -n 's/^ID=//p' "$_osr" 2>/dev/null | head -n 1 | tr -d '"'"'")"
            case "$_v" in alpine) _d=alpine ;; arch) _d=archlinux ;; opensuse*|sles|sled) _d=opensuse ;; void) _d=void ;; debian) _d=debian ;; ubuntu) _d=ubuntu ;; fedora) _d=fedora ;; kali) _d=kali ;; esac
        fi
    fi
    case "$_d" in
        ubuntu|debian|kali|fedora|opensuse|archlinux|void|alpine) printf '%s\n' "$_d" ;;
        *) printf '%s\n' "${_d:-unknown}" ;;
    esac
}

lfa_recipe_pm_for_distro() {
    case "${1:-}" in
        ubuntu|debian|kali) printf 'apt\n' ;;
        fedora) printf 'dnf\n' ;;
        opensuse) printf 'zypper\n' ;;
        archlinux) printf 'pacman\n' ;;
        void) printf 'xbps\n' ;;
        alpine) printf 'apk\n' ;;
        *) return 1 ;;
    esac
}

lfa_recipe_packages_for_pm() {
    case "${1:-}" in
        apt) printf '%s' "$LR_PKG_APT" ;;
        dnf) printf '%s' "$LR_PKG_DNF" ;;
        zypper) printf '%s' "$LR_PKG_ZYPPER" ;;
        pacman) printf '%s' "$LR_PKG_PACMAN" ;;
        apk) printf '%s' "$LR_PKG_APK" ;;
        xbps) printf '%s' "$LR_PKG_XBPS" ;;
        *) return 1 ;;
    esac
}

lfa_recipe_has_any_packages() {
    [ -n "$LR_PKG_APT$LR_PKG_DNF$LR_PKG_ZYPPER$LR_PKG_PACMAN$LR_PKG_APK$LR_PKG_XBPS" ]
}

lfa_recipe_install_cmd() {  # $1 = pm, $2 = package list
    case "$1" in
        apt) printf 'DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends %s' "$2" ;;
        dnf) printf 'dnf install -y %s' "$2" ;;
        zypper) printf 'zypper --non-interactive install -y %s' "$2" ;;
        pacman) printf 'pacman -S --noconfirm %s' "$2" ;;
        apk) printf 'apk add %s' "$2" ;;
        xbps) printf 'xbps-install -y %s' "$2" ;;
        *) return 1 ;;
    esac
}

lfa_recipe_unique_words() {
    printf '%s\n' "${1:-}" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | paste -sd' ' - 2>/dev/null || true
}

lfa_recipe_shell_env_escape() {  # $1 = value -> single-quoted fragment body
    printf '%s' "${1:-}" | sed "s/'/'\\\\''/g"
}

lfa_recipe_env_content() {  # $1 = recipe name; prints managed profile snippet
    local _name="$1" _e _k _v
    printf '# Managed by lfa recipe %s. Re-apply the recipe instead of editing.\n' "$_name"
    for _e in "${LR_ENV[@]}"; do
        _k="${_e%%=*}"; _v="${_e#*=}"
        printf "export %s='%s'\n" "$_k" "$(lfa_recipe_shell_env_escape "$_v")"
    done
}

# Atomically write the managed profile.d env file; prints changed|unchanged|would-change|skipped.
lfa_recipe_write_env() {  # $1 = rootfs, $2 = recipe name, $3 = dry_run 0/1
    local _rootfs="$1" _name="$2" _dry="${3:-0}" _dir _file _tmp
    [ "${#LR_ENV[@]}" -gt 0 ] || { printf 'skipped\n'; return 0; }
    _dir="$_rootfs/etc/profile.d"
    _file="$_dir/lfa-recipe-${_name}.sh"
    if [ -f "$_file" ] && cmp -s "$_file" <(lfa_recipe_env_content "$_name") 2>/dev/null; then
        printf 'unchanged\n'
        return 0
    fi
    if [ "$_dry" = "1" ]; then
        printf 'would-change\n'
        return 0
    fi
    mkdir -p "$_dir" 2>/dev/null || { lfa_recipe_error "Could not create $_dir"; return 1; }
    _tmp="$_file.tmp.$$"
    if ! lfa_recipe_env_content "$_name" > "$_tmp" 2>/dev/null; then
        rm -f "$_tmp" 2>/dev/null || true
        lfa_recipe_error "Could not write $_file"
        return 1
    fi
    chmod 644 "$_tmp" 2>/dev/null || true
    if mv -f "$_tmp" "$_file" 2>/dev/null; then
        printf 'changed\n'
        return 0
    fi
    rm -f "$_tmp" 2>/dev/null || true
    lfa_recipe_error "Could not install $_file"
    return 1
}

lfa_recipe_write_guest_script() {  # $1 = path, $2 = pm, $3 = pkgs, $4 = run hooks 0/1
    local _path="$1" _pm="$2" _pkgs="$3" _hooks="${4:-0}" _cmd _i=0 _h _name="$LR_NAME"
    local _dir="/var/lib/lfa/recipes/$_name"
    {
        printf '#!/bin/bash\n'
        printf '# Staged by lfa recipe %s. Removed from host /tmp after the run.\n' "$_name"
        printf 'set -e\n'
        if [ -n "$_pkgs" ]; then
            _cmd="$(lfa_recipe_install_cmd "$_pm" "$_pkgs")" || return 1
            printf '%s\n' "$_cmd"
        fi
        if [ "$_hooks" = "1" ]; then
            _i=0
            for _h in "${LR_HOOK[@]}"; do
                _i=$((_i + 1))
                printf 'if [ ! -e %s/hook-%s.done ]; then\n' "$_dir" "$_i"
                printf '    %s\n' "$_h"
                printf '    mkdir -p %s\n' "$_dir"
                printf '    : > %s/hook-%s.done\n' "$_dir" "$_i"
                printf 'fi\n'
            done
        fi
    } > "$_path" 2>/dev/null || return 1
    chmod 700 "$_path" 2>/dev/null || true
    return 0
}

lfa_recipe_cmd_list() {
    local _json=0 _name
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_recipe_usage; return 0 ;;
            *) echo "Unknown recipe list option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_json" = "1" ]; then
        printf '[\n'
        local _first=1
        for _name in $(lfa_recipe_builtin_names); do
            lfa_recipe_parse_stream "built-in recipe $_name" < <(lfa_recipe_builtin_data "$_name") || return 1
            [ "$_first" = "1" ] || printf ',\n'
            _first=0
            printf '  {"name":"%s","title":"%s","description":"%s","distro":"%s","version":"%s","desktop":"%s","backend":"%s","builtin":true}' \
                "$(lfa_recipe_json_escape "$LR_NAME")" "$(lfa_recipe_json_escape "$LR_TITLE")" \
                "$(lfa_recipe_json_escape "$LR_DESCRIPTION")" "$(lfa_recipe_json_escape "${LR_DISTRO:-any}")" \
                "$(lfa_recipe_json_escape "${LR_VERSION:-any}")" "$(lfa_recipe_json_escape "${LR_DESKTOP:-none}")" \
                "$(lfa_recipe_json_escape "${LR_BACKEND:-none}")"
        done
        printf '\n]\n'
        return 0
    fi
    echo "Built-in recipes:"
    for _name in $(lfa_recipe_builtin_names); do
        lfa_recipe_parse_stream "built-in recipe $_name" < <(lfa_recipe_builtin_data "$_name") || return 1
        printf '  %-14s %s\n' "$LR_NAME" "$LR_TITLE"
    done
    echo "Use 'lfa recipe show NAME' for details or 'lfa recipe apply NAME -i INSTANCE'."
}

lfa_recipe_cmd_show() {
    local _json=0 _arg=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_recipe_usage; return 0 ;;
            -*) echo "Unknown recipe show option: $1" >&2; return 2 ;;
            *) [ -z "$_arg" ] || { echo "Usage: lfa recipe show NAME|FILE [--json]" >&2; return 2; }; _arg="$1"; shift ;;
        esac
    done
    [ -n "$_arg" ] || { echo "Usage: lfa recipe show NAME|FILE [--json]" >&2; return 2; }
    lfa_recipe_resolve "$_arg" || return 1
    if [ "$_json" = "1" ]; then
        printf '{"name":"%s","title":"%s","description":"%s","distro":"%s","version":"%s","desktop":"%s","backend":"%s","gpu":"%s","display":"%s","services":"%s","ports":"%s","volumes":"%s","packages_apt":"%s","packages_dnf":"%s","packages_zypper":"%s","packages_pacman":"%s","packages_apk":"%s","packages_xbps":"%s","env":[' \
            "$(lfa_recipe_json_escape "$LR_NAME")" "$(lfa_recipe_json_escape "$LR_TITLE")" \
            "$(lfa_recipe_json_escape "$LR_DESCRIPTION")" "$(lfa_recipe_json_escape "${LR_DISTRO:-any}")" \
            "$(lfa_recipe_json_escape "${LR_VERSION:-any}")" "$(lfa_recipe_json_escape "${LR_DESKTOP:-none}")" \
            "$(lfa_recipe_json_escape "${LR_BACKEND:-none}")" "$(lfa_recipe_json_escape "${LR_GPU:-auto}")" \
            "$(lfa_recipe_json_escape "${LR_DISPLAY:-auto}")" "$(lfa_recipe_json_escape "$LR_SERVICES")" \
            "$(lfa_recipe_json_escape "$LR_PORTS")" "$(lfa_recipe_json_escape "$LR_VOLUMES")" \
            "$(lfa_recipe_json_escape "$LR_PKG_APT")" "$(lfa_recipe_json_escape "$LR_PKG_DNF")" \
            "$(lfa_recipe_json_escape "$LR_PKG_ZYPPER")" "$(lfa_recipe_json_escape "$LR_PKG_PACMAN")" \
            "$(lfa_recipe_json_escape "$LR_PKG_APK")" "$(lfa_recipe_json_escape "$LR_PKG_XBPS")"
        local _i=0 _e _first=1
        for _e in ${LR_ENV[@]+"${LR_ENV[@]}"}; do
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '"%s"' "$(lfa_recipe_json_escape "$_e")"
        done
        printf '],"hooks":%s,"builtin":%s,"source":"%s"}\n' "${#LR_HOOK[@]}" \
            "$([ "$LR_TRUSTED" = "1" ] && echo true || echo false)" "$(lfa_recipe_json_escape "$LR_SOURCE")"
        return 0
    fi
    echo "Recipe: ${LR_NAME} ($LR_SOURCE_KIND: $LR_SOURCE)"
    [ -n "$LR_TITLE" ] && echo "Title: $LR_TITLE"
    [ -n "$LR_DESCRIPTION" ] && echo "Description: $LR_DESCRIPTION"
    echo "Distro: ${LR_DISTRO:-any} (version ${LR_VERSION:-any})"
    echo "Desktop: ${LR_DESKTOP:-none} (backend ${LR_BACKEND:-none})"
    echo "GPU: ${LR_GPU:-auto}; display: ${LR_DISPLAY:-auto}"
    [ -n "$LR_PKG_APT" ] && echo "Packages (apt): $LR_PKG_APT"
    [ -n "$LR_PKG_DNF" ] && echo "Packages (dnf): $LR_PKG_DNF"
    [ -n "$LR_PKG_ZYPPER" ] && echo "Packages (zypper): $LR_PKG_ZYPPER"
    [ -n "$LR_PKG_PACMAN" ] && echo "Packages (pacman): $LR_PKG_PACMAN"
    [ -n "$LR_PKG_APK" ] && echo "Packages (apk): $LR_PKG_APK"
    [ -n "$LR_PKG_XBPS" ] && echo "Packages (xbps): $LR_PKG_XBPS"
    [ -n "$LR_SERVICES" ] && echo "Services: $LR_SERVICES"
    [ -n "$LR_PORTS" ] && echo "Ports: $LR_PORTS"
    [ -n "$LR_VOLUMES" ] && echo "Volumes: $LR_VOLUMES"
    if [ "${#LR_ENV[@]}" -gt 0 ]; then
        echo "Environment:"
        local _e _h _i=0
        for _e in "${LR_ENV[@]}"; do echo "  $_e"; done
    else
        local _h _i=0
    fi
    echo "Hooks: ${#LR_HOOK[@]}"
    for _h in ${LR_HOOK[@]+"${LR_HOOK[@]}"}; do
        _i=$((_i + 1))
        echo "  $_i. $_h"
    done
    [ "$LR_TRUSTED" = "0" ] && echo "Note: local recipe - hooks require --allow-hooks when applying."
    return 0
}

lfa_recipe_cmd_validate() {
    local _file="" _json=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j) _json=1; shift ;;
            -h|--help) lfa_recipe_usage; return 0 ;;
            -*) echo "Unknown recipe validate option: $1" >&2; return 2 ;;
            *) [ -z "$_file" ] || { echo "Usage: lfa recipe validate FILE" >&2; return 2; }; _file="$1"; shift ;;
        esac
    done
    [ -n "$_file" ] || { echo "Usage: lfa recipe validate FILE" >&2; return 2; }
    lfa_recipe_load_file "$_file" || return 1
    if [ "$_json" = "1" ]; then
        printf '{"valid":true,"file":"%s","name":"%s","packages_any":%s,"hooks":%s}\n' \
            "$(lfa_recipe_json_escape "$_file")" "$(lfa_recipe_json_escape "$LR_NAME")" \
            "$(lfa_recipe_has_any_packages && echo true || echo false)" "${#LR_HOOK[@]}"
    else
        echo "[ok] Recipe is valid: $LR_NAME ($_file)"
    fi
    return 0
}

lfa_recipe_cmd_apply() {
    local _arg="" _inst="" _dry=0 _json=0 _allow_hooks=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            --dry-run) _dry=1; shift ;;
            --json|-j) _json=1; shift ;;
            --allow-hooks) _allow_hooks=1; shift ;;
            -h|--help) lfa_recipe_usage; return 0 ;;
            -*) echo "Unknown recipe apply option: $1" >&2; return 2 ;;
            *) [ -z "$_arg" ] || { echo "Usage: lfa recipe apply NAME|FILE [-i NAME]" >&2; return 2; }; _arg="$1"; shift ;;
        esac
    done
    [ -n "$_arg" ] || { echo "Usage: lfa recipe apply NAME|FILE [-i NAME]" >&2; return 2; }
    lfa_recipe_resolve "$_arg" || return 1
    _inst="$(lfa_recipe_pick_instance "$_inst")" || return 1
    local _rootfs _distro _pm="" _pkgs="" _cmd="" _env_file _env_result="skipped" _has_pkgs=0
    _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    [ -d "$_rootfs" ] || { lfa_recipe_error "Instance '$_inst' rootfs not found."; return 1; }
    _distro="$(lfa_recipe_detect_distro "$_inst")"
    if _pm="$(lfa_recipe_pm_for_distro "$_distro" 2>/dev/null)"; then
        _pkgs="$(lfa_recipe_unique_words "$(lfa_recipe_packages_for_pm "$_pm")")"
    else
        _pm="unknown"
    fi
    if lfa_recipe_has_any_packages; then _has_pkgs=1; fi
    if [ "$_has_pkgs" = "1" ] && [ -z "$_pkgs" ]; then
        lfa_recipe_error "Recipe '${LR_NAME}' has no packages for package manager '${_pm}' (distro $_distro)."
        return 1
    fi
    if [ -n "$LR_DISTRO" ] && [ "$LR_DISTRO" != "any" ] && [ "$LR_DISTRO" != "$_distro" ]; then
        if [ "$(lfa_recipe_pm_for_distro "$LR_DISTRO" 2>/dev/null || true)" != "$_pm" ]; then
            echo "[i] Recipe '${LR_NAME}' recommends ${LR_DISTRO}${LR_VERSION:+ $LR_VERSION}; applying packages to $_distro ($_pm)." >&2
        fi
    fi
    if [ -n "$_pkgs" ]; then
        _cmd="$(lfa_recipe_install_cmd "$_pm" "$_pkgs")" || { lfa_recipe_error "No install command for package manager '$_pm'."; return 1; }
    fi
    local _run_hooks=0 _hooks_skipped_untrusted=0
    if [ "${#LR_HOOK[@]}" -gt 0 ]; then
        if [ "$LR_TRUSTED" = "1" ] || [ "$_allow_hooks" = "1" ]; then
            _run_hooks=1
        else
            _hooks_skipped_untrusted=1
            echo "[!] Skipping ${#LR_HOOK[@]} post-install hook(s) from local recipe (use --allow-hooks to run)." >&2
        fi
    fi
    _env_file="/etc/profile.d/lfa-recipe-${LR_NAME}.sh"
    _env_result="$(lfa_recipe_write_env "$_rootfs" "$LR_NAME" "$_dry")" || return 1
    local _guest_needed=0
    if [ -n "$_pkgs" ] || [ "$_run_hooks" = "1" ]; then _guest_needed=1; fi
    local _script="" _rc=0 _script_host=""
    if [ "$_dry" = "1" ]; then
        :
    elif [ "$_guest_needed" = "1" ]; then
        _script_host="${PREFIX:-/data/data/com.termux/files/usr}/tmp/lfa-recipe-${LR_NAME}.sh"
        _script="/tmp/lfa-recipe-${LR_NAME}.sh"
        if ! lfa_recipe_write_guest_script "$_script_host" "$_pm" "$_pkgs" "$_run_hooks"; then
            lfa_recipe_error "Could not stage recipe script $_script_host"
            return 1
        fi
        if ! command -v proot-distro >/dev/null 2>&1; then
            rm -f "$_script_host" 2>/dev/null || true
            lfa_recipe_error "proot-distro is not installed; cannot apply packages/hooks."
            return 1
        fi
        local _log="${PREFIX:-/data/data/com.termux/files/usr}/tmp/lfa-recipe-${LR_NAME}.log"
        # shellcheck disable=SC2046  # flag list, not one argument
        if proot-distro login $(pd_login_flags "$_inst") "$_inst" --shared-tmp -- bash "$_script" > "$_log" 2>&1; then
            _rc=0
        else
            _rc=$?
        fi
        rm -f "$_script_host" 2>/dev/null || true
        if [ "$_rc" != "0" ]; then
            lfa_recipe_error "Recipe '${LR_NAME}' failed inside $_inst (exit $_rc; log: $_log)."
            return "$_rc"
        fi
        rm -f "$_log" 2>/dev/null || true
    fi
    local _hooks_run=0
    if [ "$_dry" = "1" ]; then
        _hooks_run=0
    elif [ "$_run_hooks" = "1" ]; then
        _hooks_run="${#LR_HOOK[@]}"
    fi
    if [ "$_json" = "1" ]; then
        local _pkg_json="" _p _first=1
        for _p in $_pkgs; do
            [ "$_first" = "1" ] || _pkg_json="$_pkg_json,"
            _first=0
            _pkg_json="$_pkg_json\"$(lfa_recipe_json_escape "$_p")\""
        done
        printf '{"instance":"%s","recipe":"%s","distro":"%s","dry_run":%s,"package_manager":"%s","packages":[%s],"package_command":"%s","env_file":"%s","env_result":"%s","hooks_total":%s,"hooks_run":%s,"hooks_skipped_untrusted":%s}\n' \
            "$(lfa_recipe_json_escape "$_inst")" "$(lfa_recipe_json_escape "$LR_NAME")" \
            "$(lfa_recipe_json_escape "$_distro")" "$([ "$_dry" = "1" ] && echo true || echo false)" \
            "$(lfa_recipe_json_escape "$_pm")" "$_pkg_json" "$(lfa_recipe_json_escape "$_cmd")" \
            "$(lfa_recipe_json_escape "$_env_file")" "$(lfa_recipe_json_escape "$_env_result")" \
            "${#LR_HOOK[@]}" "$_hooks_run" "$([ "$_hooks_skipped_untrusted" = "1" ] && echo true || echo false)"
        return 0
    fi
    echo "[*] Applying recipe ${LR_NAME} to ${_inst} (${_distro}${_pm:+ / $_pm})..."
    [ -n "$_cmd" ] && echo "    command: $_cmd"
    if [ "${#LR_ENV[@]}" -gt 0 ]; then
        echo "    env: $_env_file ($_env_result)"
    fi
    if [ "${#LR_HOOK[@]}" -gt 0 ]; then
        if [ "$_hooks_skipped_untrusted" = "1" ]; then
            echo "    hooks: ${#LR_HOOK[@]} skipped (local recipe; --allow-hooks required)"
        elif [ "$_dry" = "1" ]; then
            echo "    hooks: ${#LR_HOOK[@]} would run once (guarded by guest markers)"
        else
            echo "    hooks: ${#LR_HOOK[@]} run once (guarded by guest markers)"
        fi
    fi
    if [ "$_dry" = "1" ]; then
        [ -n "$_cmd" ] && echo "[dry-run] would run: $_cmd"
        [ "$_guest_needed" = "1" ] && echo "[dry-run] would run inside $_inst via proot-distro login."
        echo "[dry-run] Recipe ${LR_NAME} was not applied."
    else
        echo "[ok] Recipe ${LR_NAME} applied to ${_inst}."
    fi
    return 0
}

lfa_recipe_cmd_export() {
    local _inst="" _out="" _force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -o|--output)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _out="$2"; shift 2 ;;
            -f|--force) _force=1; shift ;;
            -h|--help) lfa_recipe_usage; return 0 ;;
            *) echo "Unknown recipe export option: $1" >&2; return 2 ;;
        esac
    done
    _inst="$(lfa_recipe_pick_instance "$_inst")" || return 1
    local _rootfs _conf _distro _ver="any" _de="none" _srv="none" _gpu="auto" _pkgs="" _pm="" _p
    _rootfs="$(pd_rootfs "$_inst" 2>/dev/null || true)"
    [ -d "$_rootfs" ] || { lfa_recipe_error "Instance '$_inst' rootfs not found."; return 1; }
    _conf="$_rootfs/etc/termux-linux-manager.conf"
    _distro="$(lfa_recipe_detect_distro "$_inst")"
    if [ -r "$_rootfs/etc/os-release" ]; then
        _ver="$(sed -n 's/^VERSION_ID=//p' "$_rootfs/etc/os-release" 2>/dev/null | head -n 1 | tr -d '"'"'")"
        [ -n "$_ver" ] || _ver="any"
    fi
    if [ -r "$_conf" ]; then
        _de="$(sed -n 's/^DE="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)"
        _srv="$(sed -n 's/^SERVER="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)"
        case "$(sed -n 's/^NEED_VIRGL="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$_conf" 2>/dev/null | tail -n 1)" in
            0) _gpu="off" ;;
            1) _gpu="on" ;;
        esac
    fi
    _de="${_de:-none}"; _srv="${_srv:-none}"
    case "$_de" in xfce4|lxde|mate|gnome|none) ;; *) _de="none" ;; esac
    case "$_srv" in x11|vnc|both|none) ;; *) _srv="none" ;; esac
    case "$_distro" in ubuntu|debian|kali) _pm="apt" ;; fedora) _pm="dnf" ;; opensuse) _pm="zypper" ;; archlinux) _pm="pacman" ;; alpine) _pm="apk" ;; void) _pm="xbps" ;; esac
    if [ "$_pm" = "apt" ] && [ -r "$_rootfs/var/lib/dpkg/status" ]; then
        _pkgs="$(awk '
            /^Package: / { pkg=$2 }
            /^Status: install ok installed$/ { if (pkg != "") print pkg }
        ' "$_rootfs/var/lib/dpkg/status" 2>/dev/null | LC_ALL=C sort -u | paste -sd' ' - 2>/dev/null || true)"
    fi
    local _text
    _text="$(cat <<EOF
# LFA recipe ($LFA_RECIPE_FORMAT)
# Exported from installed instance $_inst
FORMAT=$LFA_RECIPE_FORMAT
NAME=export-$_inst
TITLE=Exported recipe for $_inst
DESCRIPTION=Exported from installed instance $_inst
DISTRO=$_distro
VERSION=$_ver
DESKTOP=$_de
BACKEND=$_srv
GPU=$_gpu
EOF
)"
    case "$_pm" in
        apt) _text="$_text
PACKAGES_APT=$_pkgs" ;;
        dnf) _text="$_text
PACKAGES_DNF=$_pkgs" ;;
        zypper) _text="$_text
PACKAGES_ZYPPER=$_pkgs" ;;
        pacman) _text="$_text
PACKAGES_PACMAN=$_pkgs" ;;
        apk) _text="$_text
PACKAGES_APK=$_pkgs" ;;
        xbps) _text="$_text
PACKAGES_XBPS=$_pkgs" ;;
    esac
    if [ -z "$_out" ]; then
        printf '%s\n' "$_text"
        return 0
    fi
    if [ -e "$_out" ] && [ "$_force" != "1" ]; then
        lfa_recipe_error "Output exists: $_out (use --force to overwrite)."
        return 1
    fi
    if printf '%s\n' "$_text" > "$_out" 2>/dev/null; then
        chmod 600 "$_out" 2>/dev/null || true
        echo "[ok] Recipe exported to $_out"
        return 0
    fi
    lfa_recipe_error "Could not write $_out"
    return 1
}

lfa_recipe_cmd() {
    local _sub="${1:-help}"
    [ $# -gt 0 ] && shift
    case "$_sub" in
        list|ls) lfa_recipe_cmd_list "$@" ;;
        show) lfa_recipe_cmd_show "$@" ;;
        apply) lfa_recipe_cmd_apply "$@" ;;
        export) lfa_recipe_cmd_export "$@" ;;
        validate|check) lfa_recipe_cmd_validate "$@" ;;
        help|-h|--help) lfa_recipe_usage ;;
        *) echo "Unknown recipe command: $_sub" >&2; lfa_recipe_usage >&2; return 2 ;;
    esac
}
