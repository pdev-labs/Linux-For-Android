#!/bin/bash
# lfa-features.sh - feature center for Linux for Android (`lfa features`).
#
# A single read-only catalog of every LFA feature, grouped into services and
# switches, per-instance features, and tools/operations.  The default mode is
# a small ANSI TUI when stdin and stdout are terminals; --plain and --json
# provide stable script-friendly output.  Status reads local state files only:
# it never starts a daemon, opens a network connection, or logs into a guest.
# Enabling/disabling never duplicates state: after confirmation the TUI runs
# the canonical `lfa ...` command for that feature.

# Catalog row format:
#   id|name|category|scope|enable_spec|disable_spec|status_spec|detail
# Specs are command arguments after `lfa`; `%I` expands to `-i <instance>`,
# `%B` expands to the instance backend for autostart, and `-` means no
# enable/disable action exists for that feature (status-only rows).
lfa_features_catalog() {
    cat <<'FEATURES_CATALOG'
shield|Guest path shield|services|instance|shield on %I|shield off %I|shield status %I|Lock guest paths for new LFA-launched sessions through proot binds.
bridge|Guest /proc bridge|services|device|bridge on|bridge off|bridge status|Per-session /proc and /dev compatibility bridge for guests.
ssh|Guest SSH server|services|instance|ssh enable %I|ssh disable %I|ssh status %I|Opt-in guest sshd on the instance slot port.
headless|Headless server mode|services|instance|headless enable %I|headless disable %I|headless status %I|Background server without desktop, X11, VNC or PulseAudio.
serve|Phone-as-server mode|services|instance|serve enable %I|serve disable %I|serve status %I|Phone-as-server mode composing headless, guest SSH and web desktop.
web|Browser web desktop|services|instance|web start %I --detach|web stop %I|web status %I|Share the desktop with a browser on the LAN.
codec|Hardware video decode|services|instance|codec enable %I|codec disable %I|codec status %I|Hardware video decode with Android MediaCodec (VA-API).
gpu|GPU acceleration (VirGL)|services|instance|gpu on %I|gpu off %I|gpu status %I|VirGL GPU acceleration for the desktop.
audio|Low-latency audio|services|instance|audio enable %I|audio disable %I|audio status %I|Low-latency Android audio sink (AAudio/OpenSL ES).
mic|Android microphone|services|instance|microphone start %I|microphone stop %I|microphone status %I|Android microphone live source or recording fallback.
camera|Android camera bridge|services|instance|camera enable %I|camera disable %I|camera status %I|Android camera V4L2 bridge for guests.
usb_auto|USB session auto-detect|services|instance|usb auto on %I|usb auto off %I|usb auto status %I|Classify attached USB devices at session start.
adb|ADB integration|services|device|adb autostart on|adb autostart off|adb status|Wireless and wired ADB integration with start-linux autostart.
android|Termux:API bridge|services|device|-|-|android status|Termux:API bridge for battery, location, clipboard and notifications.
compat|Compatibility shims|services|instance|-|-|compat status %I|Compatibility shims for system tools (systemctl, bwrap, Vulkan, OpenCL).
storage|Android shared storage|services|instance|storage android enable %I|storage android disable %I|storage status %I|Expose Android shared storage in the guest.
display_watch|Display geometry watcher|services|instance|display watch on %I|display watch off %I|display watch status %I|Watch display geometry and apply the display profile automatically.
memguard|Memory guardian|services|device|memguard start|memguard disable|memguard status|Sample free RAM and warn or relieve critical memory pressure.
tailscale|Tailscale (experimental)|services|device|tailscale start|tailscale stop|tailscale status|Temporary userspace Tailscale spike and serve helper.
distcc|Distributed builds|services|device|distcc enable|distcc disable|distcc status|Distributed builds with Termux and guest workers.
notice|Startup notice|services|device|notice on|notice off|notice status|Startup notice shown by start-linux.
backend|Desktop backend|instance|instance|-|-|status %I|Desktop backend recorded for this instance (x11, vnc, both or none).
autostart|Desktop autostart|instance|instance|autostart %B %I|autostart none %I|status %I|Start this instance desktop automatically through Termux:Boot.
switch|Switch desktop backend|instance|instance|-|-|status %I|Change the desktop backend between X11, VNC or both.
display_profile|Display profile|instance|instance|-|-|display status %I|Display profile (phone, desktop or auto) and DPI for this instance.
recipes|Environment recipes|instance|instance|-|-|recipe list|Declarative environment recipes: list, show, apply and export.
slots|Instance slots|instance|instance|-|-|slots list|Stable per-instance display, VNC, PulseAudio and SSH slot mapping.
snapshots|Instance snapshots|instance|instance|-|-|snapshot list %I|Full instance snapshots with verification and rollback.
migrate|Instance migration|instance|instance|-|-|migrate --help|Portable migration archives between phones.
bundle|Portable bundles|instance|instance|-|-|bundle --help|Portable single-file instance bundles with checksum verification.
install|Install a distribution|tools|operation|-|-|install --help|Install a distribution without menus.
update|Update a distribution|tools|operation|-|-|update --help|Update packages in an installed distribution.
fix|Fix an instance|tools|operation|-|-|fix --help|Apply latest fixes to an existing distribution.
doctor|Doctor|tools|operation|-|-|doctor --help|Diagnose or repair an instance (read-only unless --fix).
scratch|Scratch sessions|tools|operation|-|-|scratch --help|Temporary scratch home or rootfs clone sessions.
appimage|AppImage runner|tools|operation|-|-|appimage --help|Extract and run AppImage files with desktop entries.
diagnostics|Support diagnostics|tools|operation|-|-|diagnostics --help|Write a redacted support bundle for bug reports.
menu|Manager menu|tools|operation|-|-|menu --help|Open the full interactive manager menu.
shell|Guest terminal|tools|operation|-|-|shell --help|Open a guest terminal as user or root.
start|Start desktop|tools|operation|-|-|start --help|Start the desktop for an instance.
stop|Stop desktop|tools|operation|-|-|stop --help|Stop the running desktop and its processes.
remove|Remove a distribution|tools|operation|-|-|remove --help|Delete an installed distribution and its LFA state.
version|Version|tools|operation|-|-|version|Print the LFA version.
check-update|Check for updates|tools|operation|-|-|check-update --help|Ask GitHub for a newer release and notify Android.
FEATURES_CATALOG
}

lfa_features_usage() {
    cat <<'FEATURES_HELP'
Usage: lfa features [options]

Browse, inspect and enable/disable every LFA feature from one place.

Modes:
  (default)              interactive TUI in a terminal; plain list when piped
  --plain                print the list with enable/disable/status commands
  --json, -j             print all features as a JSON array
  --tui                  force the interactive TUI (requires a TTY)
  -i, --instance NAME    target instance for per-instance features
  -h, --help, help       show this help

TUI keys:
  Up/Down or j/k, PgUp/PgDn, Home/End   move selection
  e / d / Space / Enter                 enable, disable or toggle
  / filter      c clear filter          i cycle instance
  r refresh     ? help                  q or Ctrl-C quit

The feature center is read-only until a toggle is confirmed. Enabling or
disabling delegates to the canonical `lfa ...` command shown in the prompt;
there is no duplicated state and no bulk enable/disable all. Status reads
local state files only: no daemon, network call or guest login. Per-instance
features use the selected instance (default: first installed; cycle with `i`
in the TUI). The TUI restores the cursor, alternate screen and terminal mode
on every exit path, including Ctrl-C and signals.

Groups:
  Services & switches: shield, bridge, ssh, headless, serve, web, codec, gpu,
    audio, mic, camera, usb auto, adb, android, compat, storage, display
    watch, memguard, tailscale, distcc, notice
  Per-instance: desktop backend, autostart, switch, display profile,
    recipes, slots, snapshots, migrate, bundle
  Tools & operations: install, update, fix, doctor, scratch, appimage,
    diagnostics, menu, shell, start, stop, remove, version, check-update
FEATURES_HELP
}

lfa_features_error() {
    echo "[!] $*" >&2
}

lfa_features_prefix() {
    printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
}

lfa_features_cat_title() {  # $1 = category key
    case "${1:-}" in
        services) echo "Services & switches" ;;
        instance) echo "Per-instance" ;;
        tools) echo "Tools & operations" ;;
        *) echo "${1:-}" ;;
    esac
}

lfa_features_instances() {
    local _p _d _n
    local -a _all=()
    _p="$(lfa_features_prefix)"
    for _d in "$_p/var/lib/proot-distro/containers"/*; do
        [ -d "$_d/rootfs" ] || continue
        _n="${_d##*/}"
        case "$_n" in ''|.|..|*[!A-Za-z0-9._-]*) continue ;; esac
        _all+=("$_n")
    done
    for _d in "$_p/var/lib/proot-distro/installed-rootfs"/*; do
        [ -d "$_d" ] || continue
        # Match pd_instances: legacy conf-only stubs are not real distros.
        { [ -d "$_d/var" ] || [ -d "$_d/usr" ] || [ -d "$_d/bin" ]; } || continue
        _n="${_d##*/}"
        case "$_n" in ''|.|..|*[!A-Za-z0-9._-]*) continue ;; esac
        _all+=("$_n")
    done
    [ "${#_all[@]}" -gt 0 ] || return 0
    printf '%s\n' "${_all[@]}" | LC_ALL=C sort -u
}

lfa_features_rootfs() {  # $1 = instance
    local _inst="${1:-}" _p
    case "$_inst" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac
    _p="$(lfa_features_prefix)"
    if [ -d "$_p/var/lib/proot-distro/containers/$_inst/rootfs" ]; then
        printf '%s\n' "$_p/var/lib/proot-distro/containers/$_inst/rootfs"
        return 0
    fi
    if [ -d "$_p/var/lib/proot-distro/installed-rootfs/$_inst" ] && \
       { [ -d "$_p/var/lib/proot-distro/installed-rootfs/$_inst/var" ] || \
         [ -d "$_p/var/lib/proot-distro/installed-rootfs/$_inst/usr" ] || \
         [ -d "$_p/var/lib/proot-distro/installed-rootfs/$_inst/bin" ]; }; then
        printf '%s\n' "$_p/var/lib/proot-distro/installed-rootfs/$_inst"
        return 0
    fi
    return 1
}

lfa_features_instance_conf() {  # $1 = instance
    local _rf
    _rf="$(lfa_features_rootfs "${1:-}")" || return 1
    printf '%s/etc/termux-linux-manager.conf\n' "$_rf"
}

lfa_features_conf_get() {  # $1 = file, $2 = key (plain key=value or KEY="value")
    local _f="${1:-}" _k="${2:-}" _line _val="" _found=""
    [ -n "$_f" ] && [ -r "$_f" ] && [ -n "$_k" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%$'\r'}"
        case "$_line" in
            "$_k="*)
                _val="${_line#*=}"
                case "$_val" in
                    \"*\")
                        _val="${_val#\"}"
                        _val="${_val%\"}" ;;
                esac
                _found="$_val" ;;
        esac
    done < "$_f"
    printf '%s' "$_found"
}

_lf_features_json_set() {  # $1 = destination variable, $2 = value
    local _s="${2:-}"
    _s="${_s//\\/\\\\}"
    _s="${_s//\"/\\\"}"
    _s="${_s//$'\t'/ }"
    _s="${_s//$'\r'/ }"
    _s="${_s//$'\n'/ }"
    printf -v "$1" '%s' "$_s"
}

# Evaluate current read-only state for one catalog row.
# Sets LF_ROW_ENABLED (1/0), LF_ROW_STATE and LF_ROW_DETAIL.
lfa_features_eval_row() {  # $1 = id, $2 = instance, $3 = catalog detail
    local _id="${1:-}" _inst="${2:-}" _p _root _conf _v _rf _file _pid _state _de _srv _da _asrv _target
    LF_EVAL_ENABLED=0
    LF_EVAL_STATE="disabled"
    LF_EVAL_DETAIL="${3:-}"
    _p="$(lfa_features_prefix)"

    case "$_id" in
        install|update|fix|doctor|scratch|appimage|diagnostics|menu|shell|start|stop|remove|version|check-update)
            LF_EVAL_ENABLED=1
            LF_EVAL_STATE="available"
            return 0
            ;;
    esac

    # Per-instance rows need a selected instance; report that honestly.
    if [ -z "$_inst" ]; then
        case "$_id" in
            shield|ssh|headless|serve|web|codec|gpu|audio|mic|camera|usb_auto|storage|compat|display_watch|backend|autostart|switch|display_profile|recipes|slots|snapshots|migrate|bundle)
                LF_EVAL_ENABLED=0
                LF_EVAL_STATE="no-instance"
                return 0
                ;;
        esac
    fi

    case "$_id" in
        shield)
            _root="${LFA_SHIELD_ROOT:-$_p/var/lib/lfa/shield}"
            _v="$(lfa_features_conf_get "$_root/$_inst.conf" ENABLED)"
            if [ "$_v" = "1" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        bridge)
            if [ -e "$_p/var/lib/lfa-bridge/disabled" ]; then
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            else
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            fi
            ;;
        ssh)
            _file="${LFA_SLOTS_DIR:-$_p/var/lib/lfa/instances}/$_inst.ssh/sshd_config"
            if [ -s "$_file" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        headless)
            _conf="${LFA_HEADLESS_ROOT:-$_p/var/lib/lfa/headless}/$_inst/config"
            _file="$HOME/.termux/boot/lfa-headless-$_inst.sh"
            if [ -f "$_conf" ] || [ -x "$_file" ]; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            LF_EVAL_DETAIL+=" [boot_hook=$([ -x "$_file" ] && echo yes || echo no)]"
            ;;
        serve)
            _file="$HOME/.termux/boot/lfa-headless-$_inst.sh"
            _state=0
            if [ -x "$_file" ]; then
                [ -s "${LFA_SLOTS_DIR:-$_p/var/lib/lfa/instances}/$_inst.ssh/sshd_config" ] && _state=1
                [ -f "${LFA_WEB_STATE_DIR:-$_p/var/lib/lfa-web}/$_inst.json" ] && _state=1
                grep -qF "serve:$_inst" "${LFA_SERVE_ROOT:-$_p/var/lib/lfa/serve}/wake.holders" 2>/dev/null && _state=1
            fi
            if [ "$_state" = "1" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        web)
            _file="${LFA_WEB_STATE_DIR:-$_p/var/lib/lfa-web}/$_inst.json"
            if [ -f "$_file" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        codec)
            _file="${LFA_CODEC_STATE_DIR:-$_p/var/lib/lfa-codec}/instances/$_inst"
            if [ -f "$_file" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        gpu)
            _conf="$(lfa_features_instance_conf "$_inst" 2>/dev/null || true)"
            _v="$(lfa_features_conf_get "$_conf" NEED_VIRGL)"
            if [ "$_v" = "1" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        audio)
            _conf="${LFA_AUDIO_CONFIG_DIR:-$_p/var/lib/lfa/audio}/instance-$_inst.conf"
            _v="$(lfa_features_conf_get "$_conf" ENABLED)"
            if [ "$_v" = "1" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        mic)
            _conf="${LFA_MICROPHONE_DIR:-$_p/tmp/lfa-microphone}/state.conf"
            if [ -r "$_conf" ]; then
                _target="$(lfa_features_conf_get "$_conf" TARGET)"
                if [ "$_target" = "$_inst" ]; then
                    LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
                else
                    LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
                fi
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        camera)
            _rf="$(lfa_features_rootfs "$_inst" 2>/dev/null || true)"
            if [ -n "$_rf" ] && [ -r "$_rf/etc/ld.so.preload" ] && \
               grep -qxF '/usr/local/lib/liblfa-camera-v4l2.so' "$_rf/etc/ld.so.preload" 2>/dev/null; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        usb_auto)
            _conf="${LFA_USB_CONF:-$HOME/.config/linux-for-android/usb.conf}"
            _v="$(lfa_features_conf_get "$_conf" USB_TYPE_MODE)"
            case "$_v" in
                session|on|1) LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled" ;;
                *) LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled" ;;
            esac
            ;;
        adb)
            _conf="${LFA_ADB_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/lfa/adb.conf}"
            _v="$(lfa_features_conf_get "$_conf" ADB_AUTOSTART)"
            [ -n "$_v" ] || _v=1
            if [ "$_v" = "0" ]; then LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; else LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; fi
            ;;
        android)
            _conf="$HOME/.config/linux-for-android/android.conf"
            if [ -r "$_conf" ] && grep -Eq '^(battery|location|clipboard|notifications|open|share)="?1"?[[:space:]]*$' "$_conf" 2>/dev/null; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        compat)
            _conf="$HOME/.config/linux-for-android/compat.conf"
            if [ -r "$_conf" ] && grep -Eq '^(systemctl|logind|upower|snap|bwrap|vulkan|opencl)="?1"?[[:space:]]*$' "$_conf" 2>/dev/null; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        storage)
            _conf="$(lfa_features_instance_conf "$_inst" 2>/dev/null || true)"
            _v="$(lfa_features_conf_get "$_conf" STORAGE_ANDROID)"
            [ -n "$_v" ] || _v=1
            if [ "$_v" = "0" ]; then LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; else LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; fi
            LF_EVAL_DETAIL+=" [termux_storage=$([ -d "$HOME/storage" ] && echo present || echo missing)]"
            ;;
        display_watch)
            _rf="${LFA_DISPLAY_TMP:-$_p/tmp/lfa-display}/watch-$_inst.pid"
            _pid=""
            [ -r "$_rf" ] && _pid="$(cat "$_rf" 2>/dev/null || true)"
            case "$_pid" in ''|*[!0-9]*) _pid="" ;; esac
            if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        memguard)
            _root="${LFA_MEMGUARD_ROOT:-$_p/var/lib/lfa/memguard}"
            if [ -f "$_root/config" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            _pid=""
            [ -r "$_root/guard.pid" ] && read -r _pid _ < "$_root/guard.pid" 2>/dev/null || true
            case "$_pid" in ''|*[!0-9]*) _pid="" ;; esac
            if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then _state=yes; else _state=no; fi
            LF_EVAL_DETAIL+=" [running=$_state]"
            ;;
        tailscale)
            _root="${LFA_TAILSCALE_ROOT:-$_p/tmp/lfa-tailscale-test}"
            if [ -x "$_root/bin/tailscale" ] && grep -q '"ready": true' "$_root/spike-report.json" 2>/dev/null; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            ;;
        distcc)
            _conf="${LFA_DISTCC_CONFIG_DIR:-$_p/var/lib/lfa/distcc}/config.conf"
            if [ -f "$_conf" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            ;;
        notice)
            _conf="$HOME/.config/linux-for-android/preferences.conf"
            _v="$(lfa_features_conf_get "$_conf" START_NOTICE)"
            [ -n "$_v" ] || _v=1
            if [ "$_v" = "0" ]; then LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; else LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"; fi
            ;;
        backend|switch)
            _conf="$(lfa_features_instance_conf "$_inst" 2>/dev/null || true)"
            _srv="$(lfa_features_conf_get "$_conf" SERVER)"
            _de="$(lfa_features_conf_get "$_conf" DE)"
            [ -n "$_srv" ] || _srv="none"
            [ -n "$_de" ] || _de="none"
            case "$_srv" in
                x11|vnc|both) LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled" ;;
                *) LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled" ;;
            esac
            LF_EVAL_DETAIL+=" [backend=$_srv desktop=$_de]"
            ;;
        autostart)
            _conf="$(lfa_features_instance_conf "$_inst" 2>/dev/null || true)"
            _da="$(lfa_features_conf_get "$_conf" DO_AUTOSTART)"
            _asrv="$(lfa_features_conf_get "$_conf" AUTOSTART_SERVER)"
            [ -n "$_asrv" ] || _asrv="none"
            if [ "$_da" = "1" ] && [ "$_asrv" != "none" ]; then
                LF_EVAL_ENABLED=1; LF_EVAL_STATE="enabled"
            else
                LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"
            fi
            LF_EVAL_DETAIL+=" [autostart=$_asrv]"
            ;;
        display_profile)
            _conf="${LFA_DISPLAY_HOST_CONF:-$HOME/.config/linux-for-android/display}/$_inst.conf"
            _v="$(lfa_features_conf_get "$_conf" PROFILE)"
            if [ -n "$_v" ]; then LF_EVAL_ENABLED=1; LF_EVAL_STATE="configured"; else LF_EVAL_ENABLED=0; LF_EVAL_STATE="disabled"; fi
            LF_EVAL_DETAIL+=" [profile=${_v:-unset}]"
            ;;
        recipes|slots|snapshots|migrate|bundle)
            LF_EVAL_ENABLED=1
            LF_EVAL_STATE="available"
            ;;
        *)
            LF_EVAL_ENABLED=1
            LF_EVAL_STATE="available"
            ;;
    esac
    return 0
}

# Print the backend token for the autostart enable command.
lfa_features_backend_token() {  # $1 = instance
    local _conf _srv _asrv
    _conf="$(lfa_features_instance_conf "${1:-}" 2>/dev/null || true)"
    _asrv="$(lfa_features_conf_get "$_conf" AUTOSTART_SERVER)"
    case "$_asrv" in x11|vnc) printf '%s\n' "$_asrv"; return 0 ;; esac
    _srv="$(lfa_features_conf_get "$_conf" SERVER)"
    case "$_srv" in
        x11) printf '%s\n' "x11" ;;
        vnc|both) printf '%s\n' "vnc" ;;
        *) return 1 ;;
    esac
}

# Build an argv array and display string from a catalog command spec.
# Sets LF_CMD_ARGS (array) and LF_CMD ("lfa ..." or empty when no command).
lfa_features_build_cmd() {  # $1 = spec, $2 = instance
    local _spec="${1:-}" _inst="${2:-}" _tok _tokval
    local -a _toks=()
    LF_CMD_ARGS=()
    LF_CMD=""
    [ -n "$_spec" ] && [ "$_spec" != "-" ] || return 0
    read -r -a _toks <<< "$_spec"
    for _tok in "${_toks[@]}"; do
        case "$_tok" in
            %I)
                if [ -n "$_inst" ]; then LF_CMD_ARGS+=(-i "$_inst"); fi
                ;;
            %B)
                _tokval="$(lfa_features_backend_token "$_inst" 2>/dev/null || true)"
                if [ -z "$_tokval" ]; then LF_CMD_ARGS=(); return 0; fi
                LF_CMD_ARGS+=("$_tokval")
                ;;
            *)
                LF_CMD_ARGS+=("$_tok")
                ;;
        esac
    done
    [ "${#LF_CMD_ARGS[@]}" -gt 0 ] || return 0
    LF_CMD="lfa"
    for _tok in "${LF_CMD_ARGS[@]}"; do LF_CMD+=" $_tok"; done
    return 0
}

lfa_features_lfa_bin() {
    if [ -n "${LFA_FEATURES_LFA:-}" ]; then
        printf '%s\n' "$LFA_FEATURES_LFA"
        return 0
    fi
    if [ -x "$(lfa_features_prefix)/bin/lfa" ]; then
        printf '%s\n' "$(lfa_features_prefix)/bin/lfa"
        return 0
    fi
    if command -v lfa >/dev/null 2>&1; then
        command -v lfa
        return 0
    fi
    return 1
}

lfa_features_render_plain() {  # uses LF_INSTANCE
    local _line _id _name _cat _scope _en _dis _st _detail _prev="" _title
    while IFS='|' read -r _id _name _cat _scope _en _dis _st _detail; do
        [ -n "$_id" ] || continue
        if [ "$_cat" != "$_prev" ]; then
            _title="$(lfa_features_cat_title "$_cat")"
            echo ""
            echo "$_title"
            echo "------------------------------------------------------------"
            _prev="$_cat"
        fi
        lfa_features_eval_row "$_id" "$LF_INSTANCE" "$_detail"
        lfa_features_build_cmd "$_en" "$LF_INSTANCE"; local _encmd="$LF_CMD"
        lfa_features_build_cmd "$_dis" "$LF_INSTANCE"; local _discmd="$LF_CMD"
        lfa_features_build_cmd "$_st" "$LF_INSTANCE"; local _stcmd="$LF_CMD"
        printf '  [%-11s] %-16s %s\n' "$LF_EVAL_STATE" "$_id" "$_name"
        printf '      detail:  %s\n' "$LF_EVAL_DETAIL"
        printf '      enable:  %s\n' "${_encmd:-(none)}"
        printf '      disable: %s\n' "${_discmd:-(none)}"
        printf '      status:  %s\n' "${_stcmd:-(none)}"
    done < <(lfa_features_catalog)
}

lfa_features_render_json() {  # uses LF_INSTANCE
    local _line _id _name _cat _scope _en _dis _st _detail _prev="" _first=1 _inst _enabled
    local _j_id _j_name _j_cat _j_scope _j_inst _j_state _j_detail _j_en _j_dis _j_st
    printf '['
    while IFS='|' read -r _id _name _cat _scope _en _dis _st _detail; do
        [ -n "$_id" ] || continue
        lfa_features_eval_row "$_id" "$LF_INSTANCE" "$_detail"
        lfa_features_build_cmd "$_en" "$LF_INSTANCE"; local _encmd="$LF_CMD"
        lfa_features_build_cmd "$_dis" "$LF_INSTANCE"; local _discmd="$LF_CMD"
        lfa_features_build_cmd "$_st" "$LF_INSTANCE"; local _stcmd="$LF_CMD"
        if [ "$_scope" = "instance" ]; then _inst="$LF_INSTANCE"; else _inst=""; fi
        if [ "$LF_EVAL_ENABLED" = "1" ]; then _enabled=true; else _enabled=false; fi
        _lf_features_json_set _j_id "$_id"
        _lf_features_json_set _j_name "$_name"
        _lf_features_json_set _j_cat "$_cat"
        _lf_features_json_set _j_scope "$_scope"
        _lf_features_json_set _j_inst "$_inst"
        _lf_features_json_set _j_state "$LF_EVAL_STATE"
        _lf_features_json_set _j_detail "$LF_EVAL_DETAIL"
        _lf_features_json_set _j_en "$_encmd"
        _lf_features_json_set _j_dis "$_discmd"
        _lf_features_json_set _j_st "$_stcmd"
        [ "$_first" = "1" ] || printf ','
        _first=0
        printf '{"id":"%s","name":"%s","category":"%s","scope":"%s","instance":"%s","enabled":%s,"state":"%s","detail":"%s","enable_command":"%s","disable_command":"%s","status_command":"%s"}' \
            "$_j_id" "$_j_name" "$_j_cat" "$_j_scope" "$_j_inst" "$_enabled" \
            "$_j_state" "$_j_detail" "$_j_en" "$_j_dis" "$_j_st"
    done < <(lfa_features_catalog)
    printf ']\n'
}

# ---------------- Interactive TUI ----------------
LF_TUI_ACTIVE=0
LF_TUI_STTY=""
LF_TUI_TMPFILE=""
LF_TUI_SEL=0
LF_TUI_OFFSET=0
LF_TUI_FILTER=""
LF_TUI_FILTER_PROMPT=0
LF_TUI_MSG=""
LF_TUI_HELP=0
LF_TUI_CONFIRM=""
LF_TUI_LINES=24
LF_TUI_COLS=80
LF_TUI_KEY=""
LF_INSTANCE=""

_lf_tui_cleanup() {
    local _rc=$?
    trap - EXIT INT TERM HUP QUIT
    if [ "${LF_TUI_ACTIVE:-0}" = "1" ]; then
        printf '\033[?25h\033[?1049l' 2>/dev/null || true
        if [ -n "${LF_TUI_STTY:-}" ]; then
            stty "$LF_TUI_STTY" 2>/dev/null || true
        fi
    fi
    if [ -n "${LF_TUI_TMPFILE:-}" ]; then
        rm -f "$LF_TUI_TMPFILE" 2>/dev/null || true
        LF_TUI_TMPFILE=""
    fi
    LF_TUI_ACTIVE=0
    return "$_rc"
}

_lf_tui_size() {
    local _sz _l _c
    LF_TUI_LINES=24
    LF_TUI_COLS=80
    if [ -t 1 ]; then
        _sz="$(stty size 2>/dev/null || true)"
        case "$_sz" in
            *' '*)
                _l="${_sz%% *}"
                _c="${_sz##* }"
                case "$_l" in ''|*[!0-9]*) _l=0 ;; esac
                case "$_c" in ''|*[!0-9]*) _c=0 ;; esac
                [ "$_l" -ge 10 ] 2>/dev/null && LF_TUI_LINES="$_l"
                # shellcheck disable=SC2034  # TUI layout state
                [ "$_c" -ge 40 ] 2>/dev/null && LF_TUI_COLS="$_c"
                ;;
        esac
    fi
}

_lf_tui_read_key() {
    local _c="" _c1="" _c2="" _c3=""
    LF_TUI_KEY=""
    IFS= read -rsn1 -d '' _c || { LF_TUI_KEY="eof"; return 1; }
    case "$_c" in
        $'\033')
            if ! IFS= read -rsn1 -d '' -t 0.05 _c1; then LF_TUI_KEY="esc"; return 0; fi
            case "$_c1" in
                '['|'O')
                    if ! IFS= read -rsn1 -d '' -t 0.05 _c2; then LF_TUI_KEY="esc"; return 0; fi
                    case "$_c2" in
                        A) LF_TUI_KEY="up" ;;
                        B) LF_TUI_KEY="down" ;;
                        C) LF_TUI_KEY="right" ;;
                        D) LF_TUI_KEY="left" ;;
                        H) LF_TUI_KEY="home" ;;
                        F) LF_TUI_KEY="end" ;;
                        '1'|'4'|'5'|'6'|'7'|'8')
                            if IFS= read -rsn1 -d '' -t 0.05 _c3 && [ "$_c3" = "~" ]; then
                                case "$_c2" in
                                    1|7) LF_TUI_KEY="home" ;;
                                    4|8) LF_TUI_KEY="end" ;;
                                    5) LF_TUI_KEY="pageup" ;;
                                    6) LF_TUI_KEY="pagedown" ;;
                                    *) LF_TUI_KEY="unknown" ;;
                                esac
                            else
                                LF_TUI_KEY="unknown"
                            fi ;;
                        *) LF_TUI_KEY="unknown" ;;
                    esac ;;
                *) LF_TUI_KEY="esc" ;;
            esac ;;
        $'\n'|$'\r'|'') LF_TUI_KEY="enter" ;;
        $'\177'|$'\010') LF_TUI_KEY="backspace" ;;
        $'\003') LF_TUI_KEY="ctrl-c" ;;
        *) LF_TUI_KEY="$_c" ;;
    esac
    return 0
}

# Row arrays for the full catalog and the current filtered view.
LF_ROW_IDS=()
LF_ROW_NAMES=()
LF_ROW_CATS=()
LF_ROW_SCOPES=()
LF_ROW_DETAILS=()
LF_ROW_ENS=()
LF_ROW_DISS=()
LF_ROW_STS=()
LF_ROW_STATE=()
LF_ROW_ENABLED=()
LF_ROW_ENCMD=()
LF_ROW_DISCMD=()
LF_ROW_STCMD=()
LF_ROW_VIEW=()

_lf_tui_refresh_rows() {
    local _line _id _name _cat _scope _en _dis _st _detail
    LF_ROW_IDS=(); LF_ROW_NAMES=(); LF_ROW_CATS=(); LF_ROW_SCOPES=()
    LF_ROW_DETAILS=(); LF_ROW_ENS=(); LF_ROW_DISS=(); LF_ROW_STS=()
    LF_ROW_STATE=(); LF_ROW_ENABLED=(); LF_ROW_ENCMD=(); LF_ROW_DISCMD=(); LF_ROW_STCMD=()
    while IFS='|' read -r _id _name _cat _scope _en _dis _st _detail; do
        [ -n "$_id" ] || continue
        LF_ROW_IDS+=("$_id")
        LF_ROW_NAMES+=("$_name")
        LF_ROW_CATS+=("$_cat")
        LF_ROW_SCOPES+=("$_scope")
        LF_ROW_ENS+=("$_en")
        LF_ROW_DISS+=("$_dis")
        LF_ROW_STS+=("$_st")
        lfa_features_eval_row "$_id" "$LF_INSTANCE" "$_detail"
        LF_ROW_DETAILS+=("$LF_EVAL_DETAIL")
        LF_ROW_STATE+=("$LF_EVAL_STATE")
        LF_ROW_ENABLED+=("$LF_EVAL_ENABLED")
        lfa_features_build_cmd "$_en" "$LF_INSTANCE"; LF_ROW_ENCMD+=("$LF_CMD")
        lfa_features_build_cmd "$_dis" "$LF_INSTANCE"; LF_ROW_DISCMD+=("$LF_CMD")
        lfa_features_build_cmd "$_st" "$LF_INSTANCE"; LF_ROW_STCMD+=("$LF_CMD")
    done < <(lfa_features_catalog)
    _lf_tui_build_view
}

_lf_tui_build_view() {
    local _i _hay _needle _cat
    LF_ROW_VIEW=()
    _needle="${LF_TUI_FILTER,,}"
    for ((_i = 0; _i < ${#LF_ROW_IDS[@]}; _i++)); do
        if [ -n "$_needle" ]; then
            _cat="${LF_ROW_CATS[$_i]}"
            _hay="${LF_ROW_IDS[$_i]} ${LF_ROW_NAMES[$_i]} $_cat ${LF_ROW_STATE[$_i]} ${LF_ROW_DETAILS[$_i]}"
            _hay="${_hay,,}"
            case "$_hay" in
                *"$_needle"*) ;;
                *) continue ;;
            esac
        fi
        LF_ROW_VIEW+=("$_i")
    done
    if [ "${#LF_ROW_VIEW[@]}" -eq 0 ]; then
        LF_TUI_SEL=0
        LF_TUI_OFFSET=0
        return 0
    fi
    if [ "$LF_TUI_SEL" -ge "${#LF_ROW_VIEW[@]}" ]; then LF_TUI_SEL=$(( ${#LF_ROW_VIEW[@]} - 1 )); fi
    [ "$LF_TUI_SEL" -ge 0 ] || LF_TUI_SEL=0
    local _body=$(( LF_TUI_LINES - 13 ))
    [ "$_body" -ge 3 ] || _body=3
    if [ "$LF_TUI_SEL" -lt "$LF_TUI_OFFSET" ]; then LF_TUI_OFFSET="$LF_TUI_SEL"; fi
    if [ "$LF_TUI_SEL" -ge $(( LF_TUI_OFFSET + _body )) ]; then LF_TUI_OFFSET=$(( LF_TUI_SEL - _body + 1 )); fi
    [ "$LF_TUI_OFFSET" -ge 0 ] || LF_TUI_OFFSET=0
}

_lf_tui_current_row() {
    local _n="${#LF_ROW_VIEW[@]}"
    [ "$_n" -gt 0 ] || return 1
    [ "$LF_TUI_SEL" -ge 0 ] && [ "$LF_TUI_SEL" -lt "$_n" ] || return 1
    printf '%s\n' "${LF_ROW_VIEW[$LF_TUI_SEL]}"
}

_lf_tui_render() {
    local _body _i _idx _id _name _cat _state _enabled _mark _detail _encmd _discmd _stcmd
    local _n_inst=0 _inst_pos=0 _cur_cat="" _line_no=0 _hint
    local -a _insts=()
    mapfile -t _insts < <(lfa_features_instances)
    _n_inst="${#_insts[@]}"
    for ((_i = 0; _i < _n_inst; _i++)); do
        if [ "${_insts[$_i]}" = "$LF_INSTANCE" ]; then _inst_pos=$(( _i + 1 )); fi
    done
    printf '\033[H\033[2J'
    printf '\033[1mLFA features\033[0m'
    if [ -n "$LF_INSTANCE" ]; then
        printf '  instance: %s (%s/%s)' "$LF_INSTANCE" "$_inst_pos" "$_n_inst"
    else
        printf '  instance: none'
    fi
    if [ -n "$LF_TUI_FILTER" ]; then printf '  filter: %s' "$LF_TUI_FILTER"; fi
    printf '\n'
    printf '%-36s %s\n' "State / id" "Feature"
    printf '%s\n' "----------------------------------------------------------------------"
    _body=$(( LF_TUI_LINES - 13 ))
    [ "$_body" -ge 3 ] || _body=3
    if [ "${#LF_ROW_VIEW[@]}" -eq 0 ]; then
        printf '  (no features match the filter)\n'
    else
        for ((_i = LF_TUI_OFFSET; _i < LF_TUI_OFFSET + _body && _i < ${#LF_ROW_VIEW[@]}; _i++)); do
            _idx="${LF_ROW_VIEW[$_i]}"
            _id="${LF_ROW_IDS[$_idx]}"
            _name="${LF_ROW_NAMES[$_idx]}"
            _cat="${LF_ROW_CATS[$_idx]}"
            _state="${LF_ROW_STATE[$_idx]}"
            if [ "$_i" = "$LF_TUI_SEL" ]; then _mark=">"; else _mark=" "; fi
            if [ "$_cat" != "$_cur_cat" ]; then
                printf '  [%s]\n' "$(lfa_features_cat_title "$_cat")"
                _cur_cat="$_cat"
            fi
            printf '%s [%-11s] %-15s %s\n' "$_mark" "$_state" "$_id" "$_name"
        done
    fi
    printf '%s\n' "----------------------------------------------------------------------"
    if [ "${#LF_ROW_VIEW[@]}" -gt 0 ]; then
        _idx="$(_lf_tui_current_row || true)"
        if [ -n "$_idx" ]; then
            _id="${LF_ROW_IDS[$_idx]}"
            _state="${LF_ROW_STATE[$_idx]}"
            _detail="${LF_ROW_DETAILS[$_idx]}"
            _encmd="${LF_ROW_ENCMD[$_idx]}"
            _discmd="${LF_ROW_DISCMD[$_idx]}"
            _stcmd="${LF_ROW_STCMD[$_idx]}"
            printf '\033[1m%s\033[0m (%s)  %s\n' "$_id" "$_state" "$_detail"
            printf '  enable:  %s\n' "${_encmd:-(no direct toggle)}"
            printf '  disable: %s\n' "${_discmd:-(no direct toggle)}"
            printf '  status:  %s\n' "${_stcmd:-(none)}"
        fi
    else
        printf '\n\n\n'
    fi
    if [ "$LF_TUI_FILTER_PROMPT" = "1" ]; then
        printf '\033[1mFilter: %s_\033[0m\n' "$LF_TUI_FILTER"
    elif [ -n "$LF_TUI_CONFIRM" ]; then
        printf '\033[1mConfirm: run $ %s  [y/N]\033[0m\n' "$LF_TUI_CONFIRM"
    elif [ -n "$LF_TUI_MSG" ]; then
        printf '%s\n' "$LF_TUI_MSG"
    else
        printf 'Keys: arrows or j/k move, PgUp/PgDn, Home/End | e enable, d disable, Space/Enter toggle\n'
        printf '      / filter, c clear filter, i instance, r refresh, ? help, q or Ctrl-C quit\n'
    fi
    return 0
}

_lf_tui_help() {
    printf '\033[H\033[2J'
    cat <<'FEATURES_TUI_HELP'
LFA features - keys
  Up/Down or j/k       move selection
  PgUp/PgDn            move one page
  Home/End             jump to first/last feature
  e                    enable the selected feature (asks to confirm)
  d                    disable the selected feature (asks to confirm)
  Space or Enter       toggle the selected feature (asks to confirm)
  /                    filter features by id, name, state or detail
  c                    clear the current filter
  i                    cycle the selected per-instance target
  r                    refresh all status from disk
  ?                    show this help (any key closes it)
  q or Ctrl-C          quit and restore the terminal

Toggles run the canonical `lfa ...` command shown in the confirm prompt.
Status-only features and operations have no direct enable/disable toggle.
Nothing is changed until you answer y to the confirmation.
FEATURES_TUI_HELP
    printf '\nPress any key to return...'
    _lf_tui_read_key || true
    LF_TUI_HELP=0
}

_lf_tui_select_row() {  # $1 = id; sets LF_TUI_SEL to matching view index
    local _want="${1:-}" _i _idx
    for ((_i = 0; _i < ${#LF_ROW_VIEW[@]}; _i++)); do
        _idx="${LF_ROW_VIEW[$_i]}"
        if [ "${LF_ROW_IDS[$_idx]}" = "$_want" ]; then LF_TUI_SEL="$_i"; return 0; fi
    done
    return 1
}

_lf_tui_filter_mode() {
    local _buf="" _old="${LF_TUI_FILTER}" _k
    LF_TUI_FILTER_PROMPT=1
    LF_TUI_FILTER=""
    while :; do
        LF_TUI_FILTER="$_buf"
        # Filtering only changes the view; status files did not change, so do
        # not re-evaluate the whole catalog on every keystroke.
        _lf_tui_build_view
        _lf_tui_render
        _lf_tui_read_key || break
        _k="$LF_TUI_KEY"
        case "$_k" in
            enter)
                LF_TUI_FILTER_PROMPT=0
                LF_TUI_SEL=0
                LF_TUI_OFFSET=0
                return 0 ;;
            esc|ctrl-c)
                LF_TUI_FILTER="$_old"
                LF_TUI_FILTER_PROMPT=0
                return 0 ;;
            backspace)
                if [ -n "$_buf" ]; then _buf="${_buf%?}"; fi ;;
            *)
                if [ "${#_k}" = "1" ]; then
                    case "$_k" in [[:print:]]) _buf+="$_k" ;; esac
                fi ;;
        esac
    done
    LF_TUI_FILTER_PROMPT=0
}

_lf_tui_message() {
    LF_TUI_MSG="${1:-}"
}

_lf_tui_execute_row() {  # $1 = mode enable|disable, $2 = row idx, $3 = label
    local _mode="${1:-}" _idx="${2:-}" _label="${3:-${1:-} toggle}" _spec _cmd _lfa _rc _out _last _summary _tmpdir
    local -a _args=()
    if [ "$_mode" = "enable" ]; then
        _spec="${LF_ROW_ENS[$_idx]}"
    else
        _spec="${LF_ROW_DISS[$_idx]}"
    fi
    lfa_features_build_cmd "$_spec" "$LF_INSTANCE"
    _cmd="$LF_CMD"
    if [ -z "$_cmd" ] || [ "${#LF_CMD_ARGS[@]}" -eq 0 ]; then
        LF_TUI_CONFIRM=""
        LF_TUI_MSG="No direct ${_label} for ${LF_ROW_IDS[$_idx]}; status: ${LF_ROW_STCMD[$_idx]:-(none)}"
        return 0
    fi
    LF_TUI_CONFIRM="$_cmd"
    _lf_tui_render
    _lf_tui_read_key || { LF_TUI_CONFIRM=""; return 0; }
    case "$LF_TUI_KEY" in
        y|Y) ;;
        *)
            LF_TUI_CONFIRM=""
            LF_TUI_MSG="Cancelled: $ $_cmd"
            return 0
            ;;
    esac
    LF_TUI_CONFIRM=""
    _args=("${LF_CMD_ARGS[@]}")
    _lfa="$(lfa_features_lfa_bin 2>/dev/null || true)"
    if [ -z "$_lfa" ]; then
        LF_TUI_MSG="Cannot run command (lfa binary not found). Run manually: $ $_cmd"
        return 0
    fi
    _out="${TMPDIR:-$(lfa_features_prefix)/tmp}/lfa-features-$$.out"
    _tmpdir="${_out%/*}"
    if [ ! -d "$_tmpdir" ]; then
        mkdir -p "$_tmpdir" 2>/dev/null || _out="/tmp/lfa-features-$$.out"
    fi
    LF_TUI_TMPFILE="$_out"
    # Guard the call so a failed toggle shows its error in the TUI instead
    # of exiting it under set -e, and detach stdin so a delegated command
    # cannot block on an invisible prompt while the terminal is in raw mode.
    if LFA_NONINTERACTIVE=1 "$_lfa" "${_args[@]}" < /dev/null > "$_out" 2>&1; then
        _rc=0
    else
        _rc=$?
    fi
    _last="$(tail -n 1 "$_out" 2>/dev/null | tr -d '\r' | tr -cd '\40-\176' || true)"
    [ "${#_last}" -gt 100 ] && _last="${_last:0:100}"
    # Keep the useful lines (URL, one-time passcode, warnings) instead of
    # only the final line, so enabling web detach does not lose the passcode.
    _summary="$(sed -n 's/^[[:space:]]*\(URL:.*\|Passcode:.*\|Running in the background.*\|\[!\].*\|\[ok\].*\)$/\1/p' "$_out" 2>/dev/null | tr '\n' ' ' | tr -d '\r' | tr -cd '\40-\176' || true)"
    _summary="${_summary% }"
    [ -n "$_summary" ] && _last="$_summary"
    [ "${#_last}" -gt 300 ] && _last="${_last:0:300}"
    rm -f "$_out" 2>/dev/null || true
    LF_TUI_TMPFILE=""
    if [ "$_rc" = "0" ]; then
        LF_TUI_MSG="Ran: $ $_cmd (exit 0)${_last:+ - $_last}"
    else
        LF_TUI_MSG="Command failed: $ $_cmd (exit $_rc)${_last:+ - $_last}"
    fi
    return 0
}

_lf_tui_toggle() {  # $1 = e|d|toggle
    local _how="${1:-toggle}" _idx _enabled _mode _label
    _idx="$(_lf_tui_current_row || true)"
    if [ -z "$_idx" ]; then
        _lf_tui_message "No feature selected."
        return 0
    fi
    _enabled="${LF_ROW_ENABLED[$_idx]}"
    case "$_how" in
        e|E) _mode="enable"; _label="enable toggle" ;;
        d|D) _mode="disable"; _label="disable toggle" ;;
        *)
            if [ "$_enabled" = "1" ]; then _mode="disable"; else _mode="enable"; fi
            _label="toggle" ;;
    esac
    _lf_tui_execute_row "$_mode" "$_idx" "$_label"
    _lf_tui_refresh_rows
    return 0
}

_lf_tui_cycle_instance() {
    local _i _n _pos=-1
    local -a _insts=()
    mapfile -t _insts < <(lfa_features_instances)
    _n="${#_insts[@]}"
    if [ "$_n" -eq 0 ]; then
        LF_TUI_MSG="No distributions installed; per-instance features show no-instance."
        return 0
    fi
    for ((_i = 0; _i < _n; _i++)); do
        if [ "${_insts[$_i]}" = "${LF_TUI_PREV_INST:-}" ]; then _pos="$_i"; fi
    done
    if [ "$_pos" -ge 0 ]; then
        LF_INSTANCE="${_insts[$(( (_pos + 1) % _n ))]}"
    else
        LF_INSTANCE="${_insts[0]}"
    fi
    LF_TUI_MSG="Instance: $LF_INSTANCE"
    _lf_tui_refresh_rows
}

lfa_features_tui() {
    local _pid _idx _key _enabled _msg _saved_filter _stty
    _lf_tui_size
    if ! lfa_features_lfa_bin >/dev/null 2>&1; then
        : # actions will explain if no lfa binary is available
    fi
    LF_TUI_STTY="$(stty -g 2>/dev/null || true)"
    LF_TUI_SEL=0
    LF_TUI_OFFSET=0
    LF_TUI_FILTER=""
    LF_TUI_MSG=""
    LF_TUI_CONFIRM=""
    # shellcheck disable=SC2034  # TUI overlay state
    LF_TUI_HELP=0
    LF_TUI_ACTIVE=1
    printf '\033[?1049h\033[?25l'
    stty -echo -icanon min 1 time 0 -isig 2>/dev/null || true
    trap '_lf_tui_cleanup' EXIT
    trap '_lf_tui_cleanup; exit 130' INT
    trap '_lf_tui_cleanup; exit 143' TERM
    trap '_lf_tui_cleanup; exit 129' HUP
    trap '_lf_tui_cleanup; exit 131' QUIT
    _lf_tui_refresh_rows
    while :; do
        _lf_tui_render
        if ! _lf_tui_read_key; then break; fi
        _key="$LF_TUI_KEY"
        case "$_key" in
            q|Q|ctrl-c)
                if [ "$_key" = "ctrl-c" ]; then
                    _lf_tui_cleanup
                    return 130
                fi
                break ;;
            eof) break ;;
            up|k|K)
                if [ "$LF_TUI_SEL" -gt 0 ]; then LF_TUI_SEL=$((LF_TUI_SEL - 1)); fi
                LF_TUI_MSG="" ;;
            down|j|J)
                if [ "$LF_TUI_SEL" -lt $(( ${#LF_ROW_VIEW[@]} - 1 )) ]; then LF_TUI_SEL=$((LF_TUI_SEL + 1)); fi
                LF_TUI_MSG="" ;;
            pageup)
                LF_TUI_SEL=$(( LF_TUI_SEL - (LF_TUI_LINES - 13) ))
                [ "$LF_TUI_SEL" -ge 0 ] || LF_TUI_SEL=0
                LF_TUI_MSG="" ;;
            pagedown)
                LF_TUI_SEL=$(( LF_TUI_SEL + (LF_TUI_LINES - 13) ))
                if [ "${#LF_ROW_VIEW[@]}" -gt 0 ] && [ "$LF_TUI_SEL" -ge "${#LF_ROW_VIEW[@]}" ]; then
                    LF_TUI_SEL=$(( ${#LF_ROW_VIEW[@]} - 1 ))
                fi
                [ "$LF_TUI_SEL" -ge 0 ] || LF_TUI_SEL=0
                LF_TUI_MSG="" ;;
            home)
                LF_TUI_SEL=0; LF_TUI_MSG="" ;;
            end)
                if [ "${#LF_ROW_VIEW[@]}" -gt 0 ]; then LF_TUI_SEL=$(( ${#LF_ROW_VIEW[@]} - 1 )); fi
                LF_TUI_MSG="" ;;
            e|E) _lf_tui_toggle e ;;
            d|D) _lf_tui_toggle d ;;
            " "|enter) _lf_tui_toggle toggle ;;
            '/')
                _lf_tui_filter_mode
                LF_TUI_MSG="" ;;
            c|C)
                LF_TUI_FILTER=""
                LF_TUI_SEL=0
                LF_TUI_OFFSET=0
                _lf_tui_build_view
                LF_TUI_MSG="Filter cleared." ;;
            i|I)
                LF_TUI_PREV_INST="$LF_INSTANCE"
                _lf_tui_cycle_instance
                LF_TUI_PREV_INST="" ;;
            r|R)
                LF_TUI_MSG="Status refreshed (read-only)."
                _lf_tui_refresh_rows ;;
            '?')
                _lf_tui_help ;;
            *)
                LF_TUI_MSG="" ;;
        esac
        if [ "${#LF_ROW_VIEW[@]}" -gt 0 ]; then
            if [ "$LF_TUI_SEL" -lt 0 ]; then LF_TUI_SEL=0; fi
            if [ "$LF_TUI_SEL" -ge "${#LF_ROW_VIEW[@]}" ]; then LF_TUI_SEL=$(( ${#LF_ROW_VIEW[@]} - 1 )); fi
        fi
        _lf_tui_build_view
    done
    _lf_tui_cleanup
    return 0
}

lfa_features_cmd() {
    local _inst="" _want_inst="" _fmt="" _json=0 _plain=0 _tui=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help|help|usage)
                lfa_features_usage
                return 0 ;;
            --json|-j)
                _json=1; _fmt=json; shift ;;
            --plain|--list)
                _plain=1; _fmt=plain; shift ;;
            --tui|--interactive)
                _tui=1; _fmt=tui; shift ;;
            -i|--instance)
                [ $# -ge 2 ] || { lfa_features_error "Option $1 needs an instance name."; return 2; }
                _want_inst="${2:-}"; shift 2 ;;
            --instance=*)
                _want_inst="${1#*=}"; shift ;;
            -i*)
                _want_inst="${1#-i}"; shift ;;
            *)
                lfa_features_error "Unknown option or command: $1"
                lfa_features_usage >&2
                return 2 ;;
        esac
    done
    if [ "$_json" = "1" ] && [ "$_plain" = "1" ]; then
        lfa_features_error "--json and --plain cannot be combined."
        return 2
    fi
    if [ "$_tui" = "1" ] && { [ "$_json" = "1" ] || [ "$_plain" = "1" ]; }; then
        lfa_features_error "--tui cannot be combined with --json or --plain."
        return 2
    fi
    local -a _list=()
    mapfile -t _list < <(lfa_features_instances)
    if [ -n "$_want_inst" ]; then
        case "$_want_inst" in
            ''|.|..|*[!A-Za-z0-9._-]*)
                lfa_features_error "No installed distribution named '$_want_inst'."
                return 1 ;;
        esac
        local _found=0 _one
        for _one in ${_list[@]+"${_list[@]}"}; do
            if [ "$_one" = "$_want_inst" ]; then _found=1; break; fi
        done
        if [ "$_found" != "1" ]; then
            lfa_features_error "No installed distribution named '$_want_inst'."
            return 1
        fi
        LF_INSTANCE="$_want_inst"
    else
        if [ "${#_list[@]}" -gt 0 ]; then LF_INSTANCE="${_list[0]}"; else LF_INSTANCE=""; fi
    fi
    case "$_fmt" in
        json)
            lfa_features_render_json
            return 0 ;;
        plain)
            lfa_features_render_plain
            return 0 ;;
        tui)
            if [ ! -t 0 ] || [ ! -t 1 ]; then
                lfa_features_error "lfa features --tui needs an interactive terminal (stdin and stdout must be TTYs)."
                return 2
            fi
            lfa_features_tui
            return $? ;;
        "")
            if [ -t 0 ] && [ -t 1 ]; then
                lfa_features_tui
                return $?
            fi
            lfa_features_render_plain
            return 0 ;;
    esac
    return 0
}
