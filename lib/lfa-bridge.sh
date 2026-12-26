#!/bin/bash
# lfa-bridge.sh - compatibility bridges for Android proot guests.
#
# proot inherits Android's /dev and /proc.  That is fine for simple shells,
# but tools that read /proc/self/root, /proc/thread-self, /proc/self/mounts,
# /proc/self/cgroup, or expect a normal /dev/shm get confused.  This module
# prepares a small per-session view and returns the proot-distro login flags
# that expose it.  Definitions only; sourcing this file does nothing.
#
# The companion preload (lib/lfa-bridge-node.c) rewrites the per-process
# links and opens the synthetic mount/cgroup files.  The static files below
# are bound over the real /proc entries for every process, including static
# binaries.

LFA_BRIDGE_SESSION_ROOT="${LFA_BRIDGE_SESSION_ROOT:-${PREFIX:-/data/data/com.termux/files/usr}/tmp/lfa-bridge}"
LFA_BRIDGE_PRELOAD_GUEST="/usr/local/lib/lfa-bridge-node.so"
# real-feel.sh writes zz-lfa-env.sh, which unsets LD_PRELOAD from Termux.
# The bridge hook must sort after it and re-add only the guest preload.
LFA_BRIDGE_PROFILE_GUEST="/etc/profile.d/zzz-lfa-bridge.sh"
LFA_BRIDGE_PROFILE_OLD="/etc/profile.d/zz-lfa-bridge.sh"

_lfa_bridge_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

_lfa_bridge_session() {  # $1 = instance
    printf '%s/%s\n' "$LFA_BRIDGE_SESSION_ROOT" "$1"
}

_lfa_bridge_disabled() {
    [ "${LFA_BRIDGE_ENABLE:-1}" = "0" ] && return 0
    [ -f "$(_lfa_bridge_prefix)/var/lib/lfa-bridge/disabled" ] && return 0
    return 1
}

_lfa_bridge_rootfs() {  # $1 = instance; print the guest rootfs
    local _p _inst="$1"
    _p="$(_lfa_bridge_prefix)"
    if declare -F pd_rootfs >/dev/null 2>&1; then
        pd_rootfs "$_inst" 2>/dev/null && return 0
    fi
    if [ -d "$_p/var/lib/proot-distro/containers/$_inst/rootfs" ]; then
        printf '%s\n' "$_p/var/lib/proot-distro/containers/$_inst/rootfs"
    else
        printf '%s\n' "$_p/var/lib/proot-distro/installed-rootfs/$_inst"
    fi
}

_lfa_bridge_resolve() {  # $1 = rootfs, $2 = absolute guest path; print host path
    local _p="$1$2" _t _n=0
    while [ -L "$_p" ] && [ "$_n" -lt 8 ]; do
        _t="$(readlink "$_p" 2>/dev/null)" || break
        case "$_t" in
            /*) _p="$1$_t" ;;
            *)  _p="$(dirname "$_p")/$_t" ;;
        esac
        _n=$((_n + 1))
    done
    [ -r "$_p" ] && printf '%s\n' "$_p"
}

lfa_bridge_elf_arch() {  # $1 = rootfs; print aarch64, arm, x86_64, i386
    local _root="$1" _elf="" _rel _class _lo _hi _mach
    local -a _bytes=()
    # /bin/sh can be an absolute symlink (Alpine: /bin/sh -> /bin/busybox).
    # Resolve it inside the rootfs instead of letting the host follow it.
    for _rel in /bin/sh /usr/bin/sh /bin/bash /usr/bin/bash /bin/busybox /usr/bin/busybox; do
        _elf="$(_lfa_bridge_resolve "$_root" "$_rel")"
        [ -n "$_elf" ] || continue
        mapfile -t _bytes < <(od -An -tu1 -N20 "$_elf" 2>/dev/null | tr ' ' '\n' | sed '/^$/d' || true)
        if [ "${#_bytes[@]}" -ge 20 ] && [ "${_bytes[0]}" = 127 ] && \
           [ "${_bytes[1]}" = 69 ] && [ "${_bytes[2]}" = 76 ] && [ "${_bytes[3]}" = 70 ]; then
            break
        fi
        _elf=""
    done
    [ -n "$_elf" ] || { echo unknown; return 0; }
    _class="${_bytes[4]}"
    _lo="${_bytes[18]}"; _hi="${_bytes[19]}"
    _mach=$((_lo + _hi * 256))
    case "$_class:$_mach" in
        2:183) echo aarch64 ;;
        1:40) echo arm ;;
        2:62) echo x86_64 ;;
        1:3) echo i386 ;;
        *) echo unknown ;;
    esac
}

lfa_bridge_stage_preload() {  # $1 = rootfs; prints guest path when staged
    local _root="$1" _arch _src _dst _base
    [ -d "$_root/usr" ] || return 1
    _arch="$(lfa_bridge_elf_arch "$_root")"
    [ "$_arch" != unknown ] || return 1
    _dst="$_root$LFA_BRIDGE_PRELOAD_GUEST"
    _base="${LFA_DIR:-}"
    [ -n "$_base" ] || _base="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)"
    for _src in \
        "${LFA_BRIDGE_SHIM_SRC:-}" \
        "$_base/lib/prebuilt/lfa-bridge-node-$_arch.so" \
        "$(_lfa_bridge_prefix)/lib/linux-for-android/lib/prebuilt/lfa-bridge-node-$_arch.so" \
        "$(_lfa_bridge_prefix)/lib/linux-for-android/lib/lfa-bridge-node-$_arch.so"
    do
        [ -n "$_src" ] || continue
        [ -s "$_src" ] || continue
        if [ -s "$_dst" ] && [ "$_dst" -nt "$_src" ]; then
            printf '%s\n' "$LFA_BRIDGE_PRELOAD_GUEST"
            return 0
        fi
        mkdir -p "$(dirname "$_dst")" 2>/dev/null || return 1
        cp -f "$_src" "$_dst" 2>/dev/null || return 1
        chmod 644 "$_dst" 2>/dev/null || true
        printf '%s\n' "$LFA_BRIDGE_PRELOAD_GUEST"
        return 0
    done
    return 1
}

_lfa_bridge_gen_meminfo() {  # $1 = destination
    local _cap="${LFA_BRIDGE_RAM_MB:-0}"
    case "$_cap" in ''|*[!0-9]*) _cap=0 ;; esac
    awk -v cap="$_cap" '
        { line[NR] = $0; if ($1 == "MemTotal:") total = $2 }
        END {
            factor = 1
            if (cap > 0 && total > 0 && cap * 1024 < total)
                factor = (cap * 1024) / total
            for (i = 1; i <= NR; i++) {
                split(line[i], f, " ")
                key = f[1]
                if (key == "MemTotal:" || key == "MemFree:" || key == "MemAvailable:" ||
                    key == "Buffers:" || key == "Cached:" || key == "SReclaimable:" ||
                    key == "Shmem:" || key == "SwapCached:") {
                    if (factor < 1) printf "%s %d kB\n", key, int(f[2] * factor)
                    else print line[i]
                } else if (key == "SwapTotal:" || key == "SwapFree:") {
                    printf "%s 0 kB\n", key
                } else {
                    print line[i]
                }
            }
        }
    ' /proc/meminfo > "$1" 2>/dev/null || return 1
}

_lfa_bridge_gen_cpuinfo() {  # $1 = destination
    local _cpus="${LFA_BRIDGE_CPUS:-0}"
    case "$_cpus" in ''|*[!0-9]*) _cpus=0 ;; esac
    if [ "$_cpus" -gt 0 ]; then
        awk -v n="$_cpus" 'BEGIN { RS=""; ORS="\n\n" } NR <= n { print }' \
            /proc/cpuinfo > "$1" 2>/dev/null || return 1
    else
        cat /proc/cpuinfo > "$1" 2>/dev/null || return 1
    fi
}

_lfa_bridge_cpu_count() {
    local _n="${LFA_BRIDGE_CPUS:-0}"
    case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
    if [ "$_n" -le 0 ]; then
        _n="$(nproc 2>/dev/null || echo 1)"
        case "$_n" in ''|*[!0-9]*) _n=1 ;; esac
    fi
    [ "$_n" -ge 1 ] || _n=1
    printf '%s\n' "$_n"
}

_lfa_bridge_gen_stat() {  # $1 = destination
    local _n _i _now _out="$1"
    _n="$(_lfa_bridge_cpu_count)"
    _now="$(date +%s 2>/dev/null || echo 0)"
    {
        printf 'cpu  0 0 0 0 0 0 0 0 0 0\n'
        _i=0
        while [ "$_i" -lt "$_n" ]; do
            printf 'cpu%d 0 0 0 0 0 0 0 0 0 0\n' "$_i"
            _i=$((_i + 1))
        done
        printf 'intr 0\nctxt 0\nbtime %s\nprocesses 1\nprocs_running 1\nprocs_blocked 0\n' "$_now"
    } > "$_out" 2>/dev/null || return 1
}

_lfa_bridge_gen_mounts() {  # $1 = destination (mounts format)
    local _out="$1" _extra
    {
        printf 'rootfs / rootfs rw 0 0\n'
        printf 'proc /proc proc rw,nosuid,nodev,noexec,relatime 0 0\n'
        printf 'sysfs /sys sysfs rw,nosuid,nodev,noexec,relatime 0 0\n'
        printf 'devtmpfs /dev devtmpfs rw,nosuid,relatime 0 0\n'
        printf 'devpts /dev/pts devpts rw,nosuid,noexec,relatime 0 0\n'
        printf 'tmpfs /dev/shm tmpfs rw,nosuid,nodev 0 0\n'
        printf 'tmpfs /tmp tmpfs rw,nosuid,nodev 0 0\n'
        printf 'tmpfs /run tmpfs rw,nosuid,nodev 0 0\n'
        if [ -d /storage/emulated/0 ]; then
            printf 'none /storage/emulated/0 none rw,bind 0 0\n'
        fi
        # shellcheck disable=SC2086  # space-separated src:dst list
        for _extra in ${LFA_BRIDGE_EXTRA_BINDS:-}; do
            case "$_extra" in
                *:*) printf 'none %s none rw,bind 0 0\n' "${_extra#*:}" ;;
            esac
        done
    } > "$_out" 2>/dev/null || return 1
}

_lfa_bridge_gen_mountinfo() {  # $1 = destination (mountinfo format)
    local _out="$1" _extra _n=40
    {
        printf '36 1 0:32 / / rw,relatime - rootfs rootfs rw\n'
        printf '37 36 0:33 / /proc rw,nosuid,nodev,noexec,relatime - proc proc rw\n'
        printf '38 36 0:34 / /sys rw,nosuid,nodev,noexec,relatime - sysfs sysfs rw\n'
        printf '39 36 0:35 / /dev rw,nosuid,relatime - devtmpfs devtmpfs rw\n'
        printf '40 39 0:36 / /dev/pts rw,nosuid,noexec,relatime - devpts devpts rw\n'
        printf '41 36 0:37 / /dev/shm rw,nosuid,nodev - tmpfs tmpfs rw\n'
        printf '42 36 0:38 / /tmp rw,nosuid,nodev - tmpfs tmpfs rw\n'
        printf '43 36 0:39 / /run rw,nosuid,nodev - tmpfs tmpfs rw\n'
        if [ -d /storage/emulated/0 ]; then
            printf '44 36 0:40 / /storage/emulated/0 rw,bind - none none rw\n'
        fi
        # shellcheck disable=SC2086  # space-separated src:dst list
        for _extra in ${LFA_BRIDGE_EXTRA_BINDS:-}; do
            case "$_extra" in
                *:*) printf '%s 36 0:50 / %s rw,bind - none none rw\n' "$_n" "${_extra#*:}"; _n=$((_n + 1)) ;;
            esac
        done
    } > "$_out" 2>/dev/null || return 1
}

lfa_bridge_prepare() {  # $1 = instance, $2 = rootfs (optional)
    local _inst="${1:-}" _root="${2:-}" _s _now _start _up _boot _cpu _pre
    [ -n "$_inst" ] || return 2
    case "$_inst" in
        .|..|*[!A-Za-z0-9._-]*) return 2 ;;
    esac
    [ -n "$_root" ] || _root="$(_lfa_bridge_rootfs "$_inst")"
    [ -d "$_root" ] || return 1
    _s="$(_lfa_bridge_session "$_inst")"
    mkdir -p "$_s/shm" "$_s/runtime" 2>/dev/null || return 1
    # The guest sees the session through an explicit bind, so this works even
    # when the caller does not pass --shared-tmp.
    mkdir -p "$_root/tmp/lfa-bridge/$_inst" 2>/dev/null || true
    chmod 700 "$_s" 2>/dev/null || true
    chmod 1777 "$_s/shm" 2>/dev/null || true
    chmod 700 "$_s/runtime" 2>/dev/null || true
    _now="$(date +%s 2>/dev/null || echo 0)"
    _start="$(cat "$_s/start_epoch" 2>/dev/null || true)"
    case "$_start" in ''|*[!0-9]*) _start="$_now" ;; esac
    printf '%s\n' "$_start" > "$_s/start_epoch" 2>/dev/null || true
    _up=$((_now - _start)); [ "$_up" -ge 0 ] || _up=0
    printf '%s.00 0.00\n' "$_up" > "$_s/uptime" 2>/dev/null || true
    cat /proc/loadavg > "$_s/loadavg" 2>/dev/null || printf '0.00 0.00 0.00 1/1 1\n' > "$_s/loadavg"
    printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$_s/swaps" 2>/dev/null || true
    _boot="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    [ -n "$_boot" ] || _boot="00000000000000000000000000000000"
    printf '%s\n' "$_boot" > "$_s/boot_id" 2>/dev/null || true
    printf '%s\n' "$_inst" > "$_s/hostname" 2>/dev/null || true
    printf '0::/\n' > "$_s/cgroup" 2>/dev/null || true
    _lfa_bridge_gen_meminfo "$_s/meminfo" || return 1
    _lfa_bridge_gen_cpuinfo "$_s/cpuinfo" || return 1
    _lfa_bridge_gen_stat "$_s/stat" || return 1
    _lfa_bridge_gen_mounts "$_s/mounts" || return 1
    _lfa_bridge_gen_mountinfo "$_s/mountinfo" || return 1
    _cpu="$(_lfa_bridge_cpu_count)"
    _pre="$(lfa_bridge_stage_preload "$_root" 2>/dev/null || true)"
    {
        printf 'instance=%s\n' "$_inst"
        printf 'rootfs=%s\n' "$_root"
        printf 'cpus=%s\n' "$_cpu"
        printf 'fuse=%s\n' "$([ -r /dev/fuse ] && echo yes || echo no)"
        printf 'dri=%s\n' "$(ls /dev/dri/renderD* 2>/dev/null | head -n 1 || true)"
        printf 'shm=%s\n' "$_s/shm"
        printf 'preload=%s\n' "${_pre:-none}"
    } > "$_s/status" 2>/dev/null || true
    # proot-distro v5 drops LD_PRELOAD from -e, so login shells get it from
    # profile.d. Non-login desktop commands get the same exports via the
    # generated launchers (BRIDGE_ENV). Never write the hook without a shim:
    # on an architecture with no preload it would make every login warn about
    # a missing object file.
    if _lfa_bridge_disabled; then
        _lfa_bridge_disable_profile "$_root"
    elif [ -z "$_pre" ]; then
        _lfa_bridge_remove_profile "$_root"
    elif [ -d "$_root/etc/profile.d" ]; then
        rm -f "$_root$LFA_BRIDGE_PROFILE_OLD" 2>/dev/null || true
        cat > "$_root$LFA_BRIDGE_PROFILE_GUEST" <<EOF
# Generated by Linux for Android: guest /proc bridge.
# Sourced after zz-lfa-env.sh so the Termux LD_PRELOAD cleanup cannot drop it.
export LFA_BRIDGE_ENABLE=1
export LFA_BRIDGE_DIR=/tmp/lfa-bridge/$_inst
export LFA_BRIDGE_ROOTFS=$_root
export LFA_BRIDGE_INSTANCE=$_inst
case ":\${LD_PRELOAD:-}:" in
    *:$LFA_BRIDGE_PRELOAD_GUEST:*) ;;
    *) LD_PRELOAD="$LFA_BRIDGE_PRELOAD_GUEST\${LD_PRELOAD:+:\$LD_PRELOAD}"; export LD_PRELOAD ;;
esac
EOF
        chmod 644 "$_root$LFA_BRIDGE_PROFILE_GUEST" 2>/dev/null || true
    fi
    printf '%s\n' "$_s"
}

lfa_bridge_flags() {  # $1 = instance, $2 = rootfs (optional); print login flags
    local _inst="${1:-}" _root="${2:-}" _s _pair
    _lfa_bridge_disabled && return 0
    # v4 shell builds have a different login parser; keep them on their
    # existing /proc workarounds instead of risking an unknown -b form.
    if [ -f "$(_lfa_bridge_prefix)/bin/proot-distro" ] &&
       grep -q 'DISTRO_PLUGINS_DIR' "$(_lfa_bridge_prefix)/bin/proot-distro" 2>/dev/null; then
        return 0
    fi
    [ -n "$_inst" ] || return 0
    [ -n "$_root" ] || _root="$(_lfa_bridge_rootfs "$_inst")"
    [ -d "$_root" ] || return 0
    case "$_root" in
        "$(_lfa_bridge_prefix)"/var/lib/proot-distro/*) ;;
        *) return 0 ;;
    esac
    _s="$(lfa_bridge_prepare "$_inst" "$_root" 2>/dev/null)" || return 0
    [ -n "$_s" ] || return 0
    printf '%s\n%s\n' '-b' "$_s:/tmp/lfa-bridge/$_inst"
    for _pair in \
        "$_s/meminfo:/proc/meminfo" \
        "$_s/cpuinfo:/proc/cpuinfo" \
        "$_s/swaps:/proc/swaps" \
        "$_s/boot_id:/proc/sys/kernel/random/boot_id" \
        "$_s/hostname:/proc/sys/kernel/hostname"
    do
        [ -e "${_pair%%:*}" ] || continue
        printf '%s\n%s\n' '-b' "$_pair"
    done
    # proot-distro v5 already binds a per-container directory at /dev/shm
    # for every login (it does not need --shared-tmp). Binding ours too only
    # produces an overlap warning, so leave /dev/shm to proot-distro.
    if [ -r /dev/dri/renderD128 ]; then
        printf '%s\n%s\n' '-b' '/dev/dri:/dev/dri'
    fi
    printf '%s\n%s\n' '-e' "LFA_BRIDGE_ENABLE=1"
    printf '%s\n%s\n' '-e' "LFA_BRIDGE_DIR=/tmp/lfa-bridge/$_inst"
    printf '%s\n%s\n' '-e' "LFA_BRIDGE_ROOTFS=$_root"
    printf '%s\n%s\n' '-e' "LFA_BRIDGE_INSTANCE=$_inst"
    printf '%s\n%s\n' '-e' "XDG_RUNTIME_DIR=/tmp/lfa-bridge/$_inst/runtime"
    printf '%s\n%s\n' '-e' "TMPDIR=/tmp"
}

lfa_bridge_cleanup() {  # $1 = instance
    local _inst="${1:-}" _s
    [ -n "$_inst" ] || return 2
    case "$_inst" in
        .|..|*[!A-Za-z0-9._-]*) return 2 ;;
    esac
    _s="$(_lfa_bridge_session "$_inst")"
    case "$_s" in
        "$LFA_BRIDGE_SESSION_ROOT"/*) rm -rf "$_s" 2>/dev/null || return 1 ;;
        *) return 1 ;;
    esac
    return 0
}

_lfa_bridge_disable_profile() {  # $1 = rootfs
    local _pf_new="$1$LFA_BRIDGE_PROFILE_GUEST" _pf_old="$1$LFA_BRIDGE_PROFILE_OLD"
    rm -f "$_pf_old" 2>/dev/null || true
    [ -f "$_pf_new" ] || return 0
    cat > "$_pf_new" <<'EOF'
# Disabled by `lfa bridge off`. `lfa bridge on` restores this on the next
# login or `lfa bridge flags`.
export LFA_BRIDGE_ENABLE=0
EOF
    chmod 644 "$_pf_new" 2>/dev/null || true
}

lfa_bridge_status() {  # [instance]
    local _inst="${1:-}" _s _rf _preload _shm_mode _shm_free _shm_dir _dri _d _state="enabled"
    _rf=""
    _lfa_bridge_disabled && _state="disabled"
    if [ -n "$_inst" ]; then
        _rf="$(_lfa_bridge_rootfs "$_inst")"
        _s="$(_lfa_bridge_session "$_inst")"
        if [ -d "$_rf/etc" ] && ! _lfa_bridge_disabled; then
            lfa_bridge_prepare "$_inst" "$_rf" >/dev/null 2>&1 || true
        fi
        echo "Bridge: $_inst"
        echo "  state:    $_state"
        echo "  session:  $_s"
        echo "  rootfs:   $_rf"
        echo "  files:    $(ls -1 "$_s" 2>/dev/null | wc -l | tr -d ' ') session files"
        # proot-distro v5 bind-mounts its own per-container shm at /dev/shm.
        _shm_dir="$(_lfa_bridge_prefix)/var/lib/proot-distro/containers/$_inst/shm"
        [ -d "$_shm_dir" ] || _shm_dir="$_s/shm"
        _shm_mode="$(stat -c '%a' "$_shm_dir" 2>/dev/null || echo missing)"
        _shm_free="$(df -h "$_shm_dir" 2>/dev/null | awk 'NR==2 {print $4}')"
        echo "  shm:      mode $_shm_mode, ${_shm_free:-unknown} free"
        _preload=""
        [ -f "$_rf$LFA_BRIDGE_PRELOAD_GUEST" ] && _preload="staged"
        echo "  preload:  ${_preload:-not staged}"
    else
        echo "Bridge sessions:"
        echo "  state:    $_state"
        if [ -d "$LFA_BRIDGE_SESSION_ROOT" ]; then
            for _d in "$LFA_BRIDGE_SESSION_ROOT"/*; do
                [ -d "$_d" ] && echo "  ${_d##*/}"
            done
        fi
    fi
    if [ -r /dev/fuse ]; then echo "  fuse:     available"; else echo "  fuse:     no (AppImage extraction, squashfs extract)"; fi
    _dri="$(ls /dev/dri/renderD* 2>/dev/null | head -n 1 || true)"
    if [ -n "$_dri" ] && [ -r "$_dri" ]; then echo "  dri:      $_dri"; else echo "  dri:      no render node (VirGL/MediaCodec/llvmpipe)"; fi
}

lfa_bridge_doctor() {  # [instance]
    local _inst="${1:-}" _rf _userns _dri
    echo "Bridge doctor"
    echo "-------------"
    if [ -r /dev/fuse ]; then echo "[ok] /dev/fuse readable"; else echo "[i] /dev/fuse unavailable: use AppImage extraction, unsquashfs/rdsquashfs; sshfs/gocryptfs need FUSE"; fi
    _dri="$(ls /dev/dri/renderD* 2>/dev/null | head -n 1 || true)"
    if [ -n "$_dri" ] && [ -r "$_dri" ]; then echo "[ok] render node $_dri"; else echo "[i] no readable render node: VirGL for GL, MediaCodec for VA-API, lavapipe/pocl for Vulkan/OpenCL"; fi
    if [ -d /dev/shm ]; then echo "[ok] host /dev/shm present"; else echo "[i] host /dev/shm missing: bridge uses a per-session directory"; fi
    _userns="$(timeout 2 unshare -Ur true 2>&1 || true)"
    if [ -z "$_userns" ]; then echo "[ok] user namespaces available"; else echo "[i] user namespaces unavailable: PID/mount namespaces cannot be created"; fi
    echo "[i] cgroup (host): $(cat /proc/self/cgroup 2>/dev/null | head -n 1)"
    if [ -n "$_inst" ]; then
        _rf="$(_lfa_bridge_rootfs "$_inst")"
        [ -d "$_rf" ] && echo "[ok] rootfs: $_rf" || echo "[!] rootfs missing: $_rf"
        [ -f "$_rf$LFA_BRIDGE_PRELOAD_GUEST" ] && echo "[ok] preload staged" || echo "[i] preload not staged for $_inst"
    fi
}

lfa_bridge_ps() {  # [instance]; host-side filtered process list
    local _inst="${1:-}" _rf _pid _root _cwd _comm _ppid
    [ -n "$_inst" ] || { echo "Usage: lfa bridge ps INSTANCE" >&2; return 2; }
    _rf="$(_lfa_bridge_rootfs "$_inst")"
    [ -d "$_rf" ] || { echo "No rootfs for $_inst." >&2; return 1; }
    printf '%-8s %-8s %s\n' PID PPID COMMAND
    for _pid in /proc/[0-9]*; do
        _pid="${_pid#/proc/}"
        _root="$(readlink "/proc/$_pid/root" 2>/dev/null || true)"
        _cwd="$(readlink "/proc/$_pid/cwd" 2>/dev/null || true)"
        # shellcheck disable=SC2254  # the rootfs path is literal, not a glob
        case "$_root:$_cwd" in
            "$_rf"*|*":$_rf"*) ;;
            *) continue ;;
        esac
        _ppid="$(awk '/^PPid:/ {print $2}' "/proc/$_pid/status" 2>/dev/null)"
        _comm="$(cat "/proc/$_pid/comm" 2>/dev/null)"
        printf '%-8s %-8s %s\n' "$_pid" "${_ppid:-?}" "${_comm:-?}"
    done
}

lfa_bridge_cmd() {
    local _sub="${1:-status}" _p _r _inst="" _want_help=0
    [ $# -gt 0 ] && shift || true
    # INSTANCE is positional per the usage text, but accept -i/--instance
    # too so it matches the rest of the lfa commands.
    case "${1:-}" in
        -i|--instance)
            _inst="${2:-}"
            [ -n "$_inst" ] || { echo "Option $1 needs an instance name." >&2; return 2; }
            shift 2 ;;
        -h|--help)
            _want_help=1
            shift ;;
        *) _inst="${1:-}"; [ $# -gt 0 ] && shift || true ;;
    esac
    if [ "$_want_help" = "1" ] || [ "$_sub" = "-h" ] || [ "$_sub" = "--help" ]; then
        _sub=help
        _inst=""
    fi
    case "$_sub" in
        st|status) lfa_bridge_status "$_inst" ;;
        check|doctor) lfa_bridge_doctor "$_inst" ;;
        flags)
            [ -n "$_inst" ] || { echo "Usage: lfa bridge flags INSTANCE" >&2; return 2; }
            lfa_bridge_flags "$_inst" "$(_lfa_bridge_rootfs "$_inst")" ;;
        on)
            mkdir -p "$(_lfa_bridge_prefix)/var/lib/lfa-bridge" 2>/dev/null || return 1
            rm -f "$(_lfa_bridge_prefix)/var/lib/lfa-bridge/disabled" 2>/dev/null || true
            echo "Bridge enabled." ;;
        off)
            mkdir -p "$(_lfa_bridge_prefix)/var/lib/lfa-bridge" 2>/dev/null || return 1
            : > "$(_lfa_bridge_prefix)/var/lib/lfa-bridge/disabled"
            # Login shells get the preload from profile.d, so off must
            # neutralize the hook too, not just the launcher flags.
            _p="$(_lfa_bridge_prefix)"
            for _r in "$_p"/var/lib/proot-distro/containers/*/rootfs \
                      "$_p"/var/lib/proot-distro/installed-rootfs/*; do
                [ -d "$_r/etc" ] || continue
                _lfa_bridge_disable_profile "$_r"
            done
            echo "Bridge disabled." ;;
        clean|cleanup)
            [ -n "$_inst" ] || { echo "Usage: lfa bridge clean INSTANCE" >&2; return 2; }
            lfa_bridge_cleanup "$_inst" && echo "Bridge session removed for $_inst." ;;
        ps) lfa_bridge_ps "$_inst" ;;
        help|-h|--help)
            cat <<'EOF'
Usage: lfa bridge COMMAND [INSTANCE]

  status | st      show the session bridge and host device capabilities
  doctor | check   explain what can and cannot be bridged
  flags INSTANCE   print the proot-distro login flags
  on | off         enable or disable the bridge for new sessions
  clean INSTANCE   remove a session directory
  ps INSTANCE      list guest processes from the host

The bridge gives guests a per-session /dev/shm, synthetic /proc/self/mounts,
/proc/self/cgroup, and fixes /proc/thread-self and /proc/self/root through a
preload. FUSE and render nodes are not faked: AppImage uses extraction, GPU
work uses VirGL/MediaCodec/llvmpipe/lavapipe.
EOF
            ;;
        *) echo "Unknown bridge command: $_sub" >&2; lfa_bridge_cmd help >&2; return 2 ;;
    esac
}
