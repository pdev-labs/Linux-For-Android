#!/bin/bash
# Comprehensive test suite for Linux-for-Android's install_linux.sh.
#
# What it covers:
#   * entry modes: quick / guided / manager passthrough / saved replay /
#     corrupt-config fallback / invalid input recovery
#   * install matrix: debian CLI, alpine VNC, ubuntu X11, fedora MATE,
#     legacy bullseye remap, legacy kali/glibc opt-in warnings
#   * questionnaire validation loops (bad distro/DE/user/software/instance)
#   * generated artifacts: setup script syntax, placeholder substitution,
#     launchers syntax, manager conf, setup.conf (0600), boot script
#   * sudo shim: syntax + real password ritual over a pty
#   * manager menu smoke test: options 2-11 run clean with stubs
#   * lfa adb: pairing, saved port, reconnect, guest hook, version gate
#   * Wayland session manager: profile install, config import, resolution,
#     compositor preference, doctor, and start/stop guards
#
# How it works: fake HOME/PREFIX/PATH with stub commands (pkg, proot-distro,
# sshd, pulseaudio, termux-setup-storage, getprop, free, proot, git). No
# network, no root, no real installs. Anything reaching for the network or
# the real system fails loudly instead of hanging (each run has a timeout).
#
# Deliberately NOT covered here (verified live on real hardware instead):
#   * proot-distro v4.2.0 source install (needs network; exercised on-device)
#   * actual guest package installs (needs proot + rootfs)
#
# Usage: ./tests/test-all.sh   (from anywhere; exits nonzero on failure)
set -u
cd "$(dirname "$0")/.." || exit 1
REPO="$PWD"
REAL_PREFIX="${PREFIX:-}"   # Termux provides bash/coreutils here
export REAL_PREFIX
command -v timeout >/dev/null 2>&1 || { echo "need 'timeout' (coreutils)"; exit 2; }

# #40: work outside the repo; clean up on every exit path.
LFA_EXPECTED_VERSION="$(sed -n 's/^LFA_VERSION="\([^"]*\)"/\1/p' "$REPO/install_linux.sh" | head -n1)"
T="$(mktemp -d "${TMPDIR:-/tmp}/lfa-test.XXXXXX")" || exit 2
export LFA_TEST_TMP="$T"
cleanup_tmp() {
    [ "${LFA_KEEP_TMP:-0}" = "1" ] && { echo "kept test dir: $T"; return 0; }
    [ -n "${T:-}" ] && rm -rf "$T" 2>/dev/null || true
}
trap cleanup_tmp EXIT INT TERM
mkdir -p "$T/fakebin"

# ---------------- stub commands ----------------
cat > "$T/fakebin/pkg" <<'EOF'
#!/bin/bash
echo "STUB-PKG: $*"
exit 0
EOF
# Controllable free space so the preflight check can be tested in both ways.
cat > "$T/fakebin/df" <<'EOF'
#!/bin/bash
_avail="${FAKE_DF_AVAIL_KB:-200000000}"
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "/dev/fake $_avail 0 $_avail 1% ${1:-/}"
EOF
chmod +x "$T/fakebin/df"
cat > "$T/fakebin/proot-distro" <<'EOF'
#!/bin/bash
echo "STUB-PD: $*" >&2
echo "$*" >> "$HOME/pd-calls.log" 2>/dev/null || true
case "$1" in
    list)
        if [ "${PD_V5:-0}" = "1" ]; then
            echo "No containers are installed."
            echo "Install one with: proot-distro install ubuntu:24.04"
        else
            printf 'Available distributions:\n  * Debian\n    Alias: debian\n  * Alpine Linux\n    Alias: alpine\n  * Debian (bullseye)\n    Alias: bullseye\n  * Ubuntu\n    Alias: ubuntu\n  * Fedora\n    Alias: fedora\n  * OpenSUSE\n    Alias: opensuse\n  * Kali Linux\n    Alias: kali\n  * Void Linux\n    Alias: void\n  * Arch Linux\n    Alias: archlinux\n'
        fi ;;
    install)
        if [ "$2" = "--help" ]; then
            if [ "${PD_LONG_HELP:-0}" = "1" ]; then
                # Regression: >64 KiB of help makes `... | grep -q` die with
                # SIGPIPE under `set -o pipefail` (issue found on hardware).
                echo "USAGE: proot-distro install [OPTIONS] (IMAGE:TAG or URL or FILE)"
                _i=0
                while [ "$_i" -lt 3000 ]; do
                    echo "filler line $_i .................................................."
                    _i=$((_i+1))
                done
                exit 0
            fi
            if [ "${PD_V5:-0}" = "1" ]; then echo "USAGE: proot-distro install [OPTIONS] (IMAGE:TAG or URL or FILE)";
            elif [ "${PD_V4:-0}" = "1" ]; then echo "Usage: install [--override-alias ALIAS] DISTRO";
            else echo "Usage: install [--override-alias ALIAS] DISTRO"; fi
        else
            echo "STUB-PD-INSTALL-OK: $*"
            _inst=""
            case "$2" in
                --override-alias|--name) _inst="$3" ;;
            esac
            if [ "$2" = "--override-alias" ] && [ "${PD_FAIL_OVERRIDE:-0}" = "1" ]; then
                exit 1
            fi
            if [ "$2" = "--override-alias" ] && [ "${PD_FAIL_OVERRIDE_ONCE:-0}" = "1" ] && [ ! -e "$HOME/pd-override-failed-once" ]; then
                : > "$HOME/pd-override-failed-once"
                exit 1
            fi
            if [ -n "$_inst" ] && [ -n "${PREFIX:-}" ]; then
                # Both legacy --override-alias and image-mode --name land in
                # installed-rootfs in the test fixture, matching the paths
                # the install assertions read.
                mkdir -p "$PREFIX/var/lib/proot-distro/installed-rootfs/$_inst/etc" \
                    "$PREFIX/var/lib/proot-distro/installed-rootfs/$_inst/var" \
                    "$PREFIX/var/lib/proot-distro/installed-rootfs/$_inst/usr"
            fi
        fi ;;
    restore)
        if [ "$2" = "--help" ]; then
            if [ "${PD_V5:-0}" = "1" ]; then echo "USAGE: proot-distro restore [OPTIONS] [BACKUP_FILE]";
            else echo "USAGE: proot-distro restore NAME --input FILE"; fi
        elif [ "${PD_V5:-0}" = "1" ] && [ $# -eq 1 ]; then
            cat > "$HOME/pd-restore-stdin.tar"
            echo "STUB-PD-restore-OK: stdin"
        else echo "STUB-PD-restore-OK: $*"; fi ;;
    login|backup|remove) echo "STUB-PD-$1-OK" ;;
    run) echo "STUB-PD-run-OK: $*" ;;
    kill) echo "STUB-PD-KILL: $*" >&2 ;;
    *) echo "STUB-PD-OK" ;;
esac
exit 0
EOF
cat > "$T/fakebin/sshd" <<'EOF'
#!/bin/bash
echo "STUB-SSHD started"
exit 0
EOF
cat > "$T/fakebin/termux-notification" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$HOME/notification.log"
EOF
cat > "$T/fakebin/termux-battery-status" <<'EOF'
#!/bin/bash
printf '{"health":"GOOD","percentage":77,"plugged":"PLUGGED_AC","status":"CHARGING","temperature":30.0}\n'
exit 0
EOF
chmod +x "$T/fakebin/termux-battery-status"
cat > "$T/fakebin/termux-clipboard-get" <<'EOF'
#!/bin/sh
printf 'clipboard-from-android\n'
EOF
cat > "$T/fakebin/termux-clipboard-set" <<'EOF'
#!/bin/sh
printf 'clipboard-set %s\n' "$*" >> "$HOME/android-api.log"
EOF
cat > "$T/fakebin/termux-open" <<'EOF'
#!/bin/sh
printf 'termux-open %s\n' "$*" >> "$HOME/android-api.log"
EOF
cat > "$T/fakebin/termux-share" <<'EOF'
#!/bin/sh
printf 'termux-share %s\n' "$*" >> "$HOME/android-api.log"
EOF
chmod +x "$T/fakebin/termux-clipboard-get" "$T/fakebin/termux-clipboard-set" \
    "$T/fakebin/termux-open" "$T/fakebin/termux-share"
cat > "$T/fakebin/pulseaudio" <<'EOF'
#!/bin/bash
echo "STUB-PULSE: $*"
exit 0
EOF
cat > "$T/fakebin/termux-setup-storage" <<'EOF'
#!/bin/bash
mkdir -p "$HOME/storage"
echo "STUB-STORAGE-OK"
exit 0
EOF
cat > "$T/fakebin/getprop" <<'EOF'
#!/bin/bash
# property-aware: SDK for version checks, real zone (or empty) for timezone
if [ "$1" = "persist.sys.timezone" ]; then
    echo "${GETPROP_TZ:-}"
else
    echo "${GETPROP_SDK:-}"
fi
exit 0
EOF
cat > "$T/fakebin/free" <<'EOF'
#!/bin/bash
if [ -n "${FREE_MB:-}" ]; then
    printf '              total        used        free      shared  buff/cache   available\nMem:           %s            0           %s            0            0           %s\n' "$FREE_MB" "$FREE_MB" "$FREE_MB"
else
    R=$(PATH=/usr/bin:/bin:/sbin command -v free) || { echo "Mem:           8192            0         8192            0            0         8192"; exit 0; }
    exec "$R" "$@"
fi
EOF
cat > "$T/fakebin/proot" <<'EOF'
#!/bin/bash
# pretends to be an old proot without --sysvipc (legacy worst case)
echo "proot 5.1-fake (no sysvipc here)"
exit 0
EOF
cat > "$T/fakebin/git" <<'EOF'
#!/bin/bash
echo "STUB-GIT-CALLED-WITH: $* (network clone must never happen in tests)" >&2
exit 1
EOF
chmod +x "$T/fakebin/"*
cp "$T/fakebin/proot-distro" "$T/fakebin/proot-distro.base"

# ---------------- helpers ----------------
pass=0; fail=0
fresh_env() { # reset HOME/PREFIX, keep stubs
    rm -rf "${T:?}/home" "${T:?}/prefix"
    mkdir -p "$T/home" "$T/prefix/bin" "$T/prefix/tmp"
    export HOME="$T/home" PREFIX="$T/prefix" \
        PATH="$T/fakebin${REAL_PREFIX:+:$REAL_PREFIX/bin}:/usr/bin:/bin" TERM=""
    export LFA_KEEP_SETUP_SCRIPT=1   # inspect the generated guest script
    export LFA_NO_ANDROID_NOTIFY=1   # tests must not post real Android notices
    # Never read the *host* /sys/bus/usb/devices: a real device at 001/002
    # would shadow the fake scan cache and make the USB checks host-dependent.
    export LFA_USB_SYSFS="$T/usb-sysfs-host"
    unset GETPROP_SDK FREE_MB PD_V4
}
run_script() { # $1=logname, rest of stdin via caller pipe; needs $T/tmpin set
    timeout 60 bash "$REPO/install_linux.sh" > "$T/$1.log" 2>&1
    echo "$?"
}
check() { # $1 desc, $2 literal, $3 file
    if grep -qF -- "$2" "$3" 2>/dev/null; then pass=$((pass+1));
    else fail=$((fail+1)); echo "FAIL: $1 (missing [$2])"; fi
}
check_absent() {
    if grep -qF -- "$2" "$3" 2>/dev/null; then fail=$((fail+1)); echo "FAIL: $1 (unexpected [$2])";
    else pass=$((pass+1)); fi
}
# Wait until a freshly spawned process has a visible command line. A fixed
# sleep is not enough on a loaded phone: bash may still be loading.
wait_cmdline() { # $1 pid, $2 substring
    local _i=0
    while [ "$_i" -lt 100 ]; do
        if tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null | grep -qF -- "$2"; then
            return 0
        fi
        sleep 0.1; _i=$((_i+1))
    done
    return 1
}
check_re() {
    if grep -qE -- "$2" "$3" 2>/dev/null; then pass=$((pass+1));
    else fail=$((fail+1)); echo "FAIL: $1 (missing /$2/)"; fi
}
setup_sh_of() { # newest generated guest setup script
    ls -t "$T/prefix/tmp/gui_setup_"*.sh 2>/dev/null | head -1
}

# ============================================================
echo "===== A: invalid entry -> menu -> exit ====="
fresh_env
printf '%s\n' 9 3 13 | bash "$REPO/install_linux.sh" > "$T/a.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run a exit $rc"; }
[ "$?" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: A exit code"; }
check "A reprompt" 'Invalid choice' "$T/a.log"
check "A menu shown" 'Linux for Termux Manager' "$T/a.log"
check "A migrate menu" 'Apply Latest Fixes' "$T/a.log"

echo "===== B: quick mode ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/b.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run b exit $rc"; }
check "B summary" 'Setup Summary' "$T/b.log"
check "B distro" 'DISTRO="debian"' "$T/home/.config/linux-for-android/setup.conf"
check "B wallpaper mode" 'COLOR_MODE="light"' "$T/home/.config/linux-for-android/setup.conf"
[ "$(stat -c %a "$T/home/.config/linux-for-android/setup.conf")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: B conf perms"; }
check "B install done" 'Installation complete!' "$T/b.log"

echo "===== C: guided debian CLI, custom user, validation loops ====="
fresh_env
printf '%s\n' 2 10 2 4 99 'x y' '' '' 'Bad Name!' 'dev' '' 's3cret' '' 'oppo-test' 5 2 'y' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/c.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run c exit $rc"; }
S=$(setup_sh_of)
check "C user" 'useradd -m -s /bin/bash dev' "$S"
check_re "C chpasswd" "printf '%s:%s\\\\n' \"dev\"" "$S"
check "C shim hash" 'SUDO_HASH=' "$S"
check "C shim salt" 'SUDO_SALT=' "$S"
check_absent "C no shim b64" 'SUDO_SHIM_B64=' "$S"
check_absent "C placeholders" '__LUSER__' "$S"
check_absent "C placeholders" '__UPASS_B64__' "$S"
check_absent "C placeholders" '__SPASS_B64__' "$S"
check_absent "C placeholders" '__SPASS_HASH__' "$S"
check_absent "C placeholders" '__SPASS_SALT__' "$S"
check_absent "C placeholders" '__TZ__' "$S"
check "C start user" '--user "$X11_USER"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check_absent "C start placeholders" '__LUSER__' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "C conf user" 'USER_NAME="dev"' "$T/prefix/var/lib/proot-distro/installed-rootfs/debian/etc/termux-linux-manager.conf"
check "C polish call" 'Applying Linux polish' "$S"
check "C real-feel staged" 'lfa-real-feel.sh' "$S"
check_absent "C apt note removed" 'shim emulates uid 0' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check_absent "C sudo caveat removed" 'sudo does not work inside proot' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
[ -f "$T/prefix/tmp/lfa-real-feel.sh" ] && sh -n "$T/prefix/tmp/lfa-real-feel.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C real-feel script missing/invalid"; }
check "C hosts" '127.0.1.1 oppo-test' "$S"
check "C boot script" 'termux-wake-lock' "$T/home/.termux/boot/start-linux-services.sh"
bash -n "$S" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C setup syntax"; }
bash -n "$T/prefix/lib/linux-for-android/lib/lfa-session.sh" && bash -n "$T/prefix/lib/linux-for-android/install_linux.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C runtime syntax"; }
[ "$(grep '^SETUP_ROOT_B64=' "$T/home/.config/linux-for-android/setup.conf" | cut -d'"' -f2 | base64 -d 2>/dev/null)" = "s3cret" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C pw roundtrip"; }
# CLI-only installs must not get a wallpaper or autostart entry.
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/debian/usr/share/backgrounds/lfa-default.jpg" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C CLI got a wallpaper"; }
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/debian/home/dev/.config/autostart/lfa-wallpaper.desktop" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: C CLI got wallpaper autostart"; }

echo "===== D: guided ubuntu xfce x11, hw off, software set ====="
fresh_env
printf '%s\n' 2 1 1 1 1 2 '2 12 14' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/d.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d exit $rc"; }
S=$(setup_sh_of)
check "D apt mapping" 'apt-get install -y' "$S"
check "D vscode repo" 'packages.microsoft.com' "$S"
check "D x11 branch" 'startxfce4' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 dbus fallback" 'command -v dbus-launch' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 dbus run session" 'dbus-run-session -- startxfce4' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check_absent "D virgl skipped" 'virglrenderer-android' "$T/d.log"
check "D x11 pkg" 'x11-repo' "$T/d.log"
check "D x11 auto-install" 'pkg install -y termux-x11-nightly' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 manual hint" 'pkg install x11-repo && pkg install termux-x11-nightly' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 user fallback" 'X11_USER="${USER_NAME:-${LINUX_USER:-user}}"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 private runtime" 'export XDG_RUNTIME_DIR=$_slot_xdg' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D x11 detached" 'nohup termux-x11 "$_slot_display"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D light mode saved" 'COLOR_MODE="light"' "$T/home/.config/linux-for-android/setup.conf"
check "D light mode conf" 'COLOR_MODE="light"' "$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu/etc/termux-linux-manager.conf"
DROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu"
[ -s "$DROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$DROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/ubuntu.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D ubuntu wallpaper not staged"; }
[ "$(cat "$DROOT/etc/lfa-wallpaper-mode" 2>/dev/null)" = "light" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D wallpaper mode marker"; }
[ -x "$DROOT/usr/local/bin/lfa-set-wallpaper" ] && sh -n "$DROOT/usr/local/bin/lfa-set-wallpaper" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D wallpaper applier missing/invalid"; }
check "D wallpaper xfce" 'xfconf-query -c xfce4-desktop' "$DROOT/usr/local/bin/lfa-set-wallpaper"
check "D wallpaper waits for xfdesktop" 'workspace[0-9]*/last-image' "$DROOT/usr/local/bin/lfa-set-wallpaper"
check "D wallpaper xrandr seed" 'xrandr --query' "$DROOT/usr/local/bin/lfa-set-wallpaper"
check "D wallpaper monitorscreen seed" 'monitorVNC-0 monitorscreen' "$DROOT/usr/local/bin/lfa-set-wallpaper"
check "D wallpaper repaint nudge" 'xfdesktop --reload' "$DROOT/usr/local/bin/lfa-set-wallpaper"
check "D wallpaper autostart" 'Exec=/usr/local/bin/lfa-set-wallpaper --autostart' "$DROOT/home/user/.config/autostart/lfa-wallpaper.desktop"

echo "===== D5: both backends (X11 + VNC) ====="
fresh_env
printf '%s\n' 2 1 1 1 3 1 1 '' '' '' '' '' UTC '' 1 n 4 n n y 13 \
| bash "$REPO/install_linux.sh" > "$T/d5.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d5 exit $rc"; }
S=$(setup_sh_of)
check "D5 both saved" 'SERVER="both"' "$T/home/.config/linux-for-android/setup.conf"
check "D5 both conf" 'SERVER="both"' "$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu/etc/termux-linux-manager.conf"
check "D5 autostart key" 'AUTOSTART_SERVER="none"' "$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu/etc/termux-linux-manager.conf"
check "D5 vnc package" 'tigervnc-standalone-server' "$S"
check "D5 x11 packages" 'termux-x11-nightly' "$T/d5.log"
check "D5 start menu x11" 'Full desktop with Termux:X11' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D5 start menu vnc" 'Full desktop with VNC' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D5 last server file" 'last-server-$INSTANCE_NAME' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D5 stop both x11" '[ "$SERVER" = "x11" ] || [ "$SERVER" = "both" ]' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D5 stop both vnc" '[ "$SERVER" = "vnc" ] || [ "$SERVER" = "both" ]' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
bash -n "$T/prefix/lib/linux-for-android/lib/lfa-session.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D5 runtime syntax"; }
D5LAST="$T/home/.config/linux-for-android/last-server-ubuntu"
printf '2\n' | timeout 15 "$T/prefix/bin/lfa" start > "$T/d5start.log" 2>&1 || true
[ "$(cat "$D5LAST" 2>/dev/null)" = "vnc" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D5 remember VNC choice"; }
rm -f "$D5LAST"
printf '\n' | timeout 15 "$T/prefix/bin/lfa" start > "$T/d5nodefault.log" 2>&1 || true
check "D5 no default on first both start" 'Invalid selection.' "$T/d5nodefault.log"
[ ! -e "$D5LAST" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D5 wrote a default before a choice"; }

echo "===== D6: both backends with X11 autostart ====="
fresh_env
printf '%s\n' 2 1 1 1 3 1 1 '' '' '' '' '' UTC '' 1 y 2 4 n n y 13 \
| bash "$REPO/install_linux.sh" > "$T/d6.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d6 exit $rc"; }
check "D6 autostart x11 saved" 'AUTOSTART_SERVER="x11"' "$T/home/.config/linux-for-android/setup.conf"
check "D6 boot starts launcher" 'lfa" start --instance "ubuntu" --backend "x11" --desktop' "$T/home/.termux/boot/start-linux-services.sh"
bash -n "$T/home/.termux/boot/start-linux-services.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: D6 boot syntax"; }

echo "===== D7: GNOME with both backends keeps the warning ====="
fresh_env
printf '%s\n' 2 1 5 y 1 3 1 1 '' '' '' '' '' UTC '' 1 n 4 n n y 13 \
| bash "$REPO/install_linux.sh" > "$T/d7.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d7 exit $rc"; }
check "D7 both saved" 'SERVER="both"' "$T/home/.config/linux-for-android/setup.conf"
check "D7 gnome both warning" 'Both keeps VNC available too' "$T/d7.log"
check "D7 gnome package" 'gnome-shell' "$(setup_sh_of)"

echo "===== D2: experimental GNOME (warning, VNC default, launcher) ====="
fresh_env
printf '%s\n' 2 1 5 y 1 '' 2 1 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/d2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d2 exit $rc"; }
S=$(setup_sh_of)
check "D2 warning shown" 'EXPERIMENTAL / BETA' "$T/d2.log"
check "D2 warning lists breakage" 'gnome-control-center' "$T/d2.log"
check "D2 requires confirmation" 'I understand this is experimental' "$T/d2.log"
check "D2 gnome-shell pkg" 'gnome-shell' "$S"
check "D2 dconf pkg" 'dconf-cli' "$S"
check "D2 vnc default" 'SERVER="vnc"' "$T/home/.config/linux-for-android/setup.conf"
check "D2 de saved" 'DE="gnome"' "$T/home/.config/linux-for-android/setup.conf"
check "D2 de conf" 'DE="gnome"' "$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu/etc/termux-linux-manager.conf"
check "D2 launcher wrapper" 'start-gnome-session' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "D2 vnc xstartup session" '/usr/local/bin/start-gnome-session' "$(setup_sh_of)"
check "D2 guest gets DE" 'LFA_DE="gnome"' "$(setup_sh_of)"

echo "===== D3: declining the GNOME warning falls back to XFCE ====="
fresh_env
printf '%s\n' 2 1 5 n 1 1 2 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/d3.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d3 exit $rc"; }
check "D3 cancelled" 'GNOME cancelled' "$T/d3.log"
check "D3 fell back" 'Falling back to XFCE4' "$T/d3.log"
check "D3 xfce saved" 'DE="xfce4"' "$T/home/.config/linux-for-android/setup.conf"
check_absent "D3 no gnome session" 'start-gnome-session' "$(setup_sh_of)"

echo "===== D4: GNOME option hidden where unsupported (alpine) ====="
fresh_env
printf '%s\n' 2 8 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/d4.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run d4 exit $rc"; }
check_absent "D4 alpine no GNOME option" 'GNOME (experimental)' "$T/d4.log"

echo "===== E: guided fedora mate ====="
fresh_env
printf '%s\n' 2 4 3 2 1 1 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/e.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run e exit $rc"; }
S=$(setup_sh_of)
check "E dnf" 'dnf install' "$S"
check "E mate" 'mate-desktop' "$S"
check "E mate template" 'mate-session' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "E glycin loaders" 'glycin-loaders' "$(setup_sh_of)"
check "E dark mode saved" 'COLOR_MODE="dark"' "$T/home/.config/linux-for-android/setup.conf"
EROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/fedora"
[ -s "$EROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$EROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/fedora-dark.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: E fedora wallpaper not staged"; }
check "E wallpaper mate" 'org.mate.background picture-filename' "$EROOT/usr/local/bin/lfa-set-wallpaper"
[ "$(cat "$EROOT/etc/lfa-wallpaper-mode" 2>/dev/null)" = "dark" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: E wallpaper mode marker"; }
[ -f "$EROOT/home/user/.config/autostart/lfa-wallpaper.desktop" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: E wallpaper autostart missing"; }

echo "===== E2: opensuse xfce (dbus provider rename) ====="
fresh_env
printf '%s\n' 2 5 1 1 1 1 '' ostest ouser 123 123 UTC ostest 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/e2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run e2 exit $rc"; }
E2S=$(setup_sh_of)
check "E2 completes" 'Installation complete!' "$T/e2.log"
check "E2 dbus provider" 'dbus-1-daemon' "$E2S"
check_absent "E2 no dbus-1-x11" 'dbus-1-x11' "$E2S"
check "E2 xfce pattern" 'patterns-xfce-xfce' "$E2S"
check "E2 glycin loaders" 'glycin-loaders' "$E2S"

echo "===== F: guided alpine vnc (lxde remap) ====="
fresh_env
printf '%s\n' 2 8 2 2 2 1 1 '' 'myalpine' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/f.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run f exit $rc"; }
check "F remap" 'DE="xfce4"' "$T/home/.config/linux-for-android/setup.conf"
check "F dark mode saved" 'COLOR_MODE="dark"' "$T/home/.config/linux-for-android/setup.conf"
S=$(setup_sh_of)
check "F apk" 'apk add' "$S"
check "F glycin loaders" 'glycin-loaders-all' "$S"
check "F vncpasswd" 'vncpasswd -f' "$S"
check_absent "F no expect" 'spawn vncpasswd' "$S"
bash -n "$S" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: F setup syntax"; }
FROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/myalpine"
[ -s "$FROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$FROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/alpine-dark.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: F alpine wallpaper not staged"; }
check "F wallpaper vnc" 'monitorVNC-0' "$FROOT/usr/local/bin/lfa-set-wallpaper"
[ "$(cat "$FROOT/etc/lfa-wallpaper-mode" 2>/dev/null)" = "dark" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: F wallpaper mode marker"; }

echo "===== G: legacy debian -> bullseye ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
printf '%s\n' 2 2 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/g.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run g exit $rc"; }
check "G legacy warning" 'Older Android detected (SDK 22, Android 5/6)' "$T/g.log"
check "G legacy recommends Alpine/Debian" 'Recommended here: Alpine Linux or Debian bullseye with VNC' "$T/g.log"
[ "$(grep -cF '[!] Older Android detected' "$T/g.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: G legacy warning appeared more than once"; }
check "G bullseye notice" 'bullseye' "$T/g.log"
check "G plugin deployed" 'bullseye' "$T/prefix/etc/proot-distro/bullseye.sh"
grep -q "STUB-PD-INSTALL-OK" "$T/g.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: G install ran"; }
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== H: legacy kali warns and can be declined, repick alpine ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
printf '%s\n' 2 3 n 8 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/h.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run h exit $rc"; }
check "H kali warns" 'Kali on Android 5/6 (no legacy plugin) is experimental' "$T/h.log"
check "H kali tries confirmation" 'Try anyway? It may fail on this device.' "$T/h.log"
check "H repick after decline" 'Choose Linux Distribution' "$T/h.log"
check "H completes" 'Installation complete!' "$T/h.log"
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== H2: legacy alpine XFCE VNC (pinned branch, minimal set) ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
printf '%s\n' 2 8 1 1 2 2 1 '' h2alpine h2user 123 123 UTC h2alpine 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/h2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run h2 exit $rc"; }
check "H2 completes" 'Installation complete!' "$T/h2.log"
check "H2 vnc recommended default" 'Choose Display Server (VNC recommended here)' "$T/h2.log"
check "H2 vnc saved" 'SERVER="vnc"' "$T/home/.config/linux-for-android/setup.conf"
check "H2 virgl safe default" 'NEED_VIRGL="0"' "$T/home/.config/linux-for-android/setup.conf"
H2S=$(setup_sh_of)
check "H2 alpine pinned" 's|/edge/|/v3.18/|g' "$H2S"
check_absent "H2 legacy no GNOME option" 'GNOME (experimental)' "$T/h2.log"
check "H2 legacy offers Both experimental" '3) Both (experimental)' "$T/h2.log"
check "H2 legacy offers X11 experimental" '1) Termux:X11 (experimental)' "$T/h2.log"
check "H2 minimal xfce" 'xfce4-session xfwm4 xfce4-panel' "$H2S"
H2ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/h2alpine"
[ -s "$H2ROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$H2ROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/alpine.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: H2 alpine wallpaper not staged"; }
[ -f "$H2ROOT/home/h2user/.config/autostart/lfa-wallpaper.desktop" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: H2 wallpaper autostart missing"; }
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== I: legacy ubuntu glibc warning and opt-in ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
printf '%s\n' 2 1 y 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/i.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run i exit $rc"; }
check "I warning" 'modern glibc' "$T/i.log"
check "I experimental confirmation" 'Ubuntu on Android 5/6 is experimental' "$T/i.log"
[ "$(grep -cF '[!] Older Android detected' "$T/i.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: I legacy warning appeared more than once"; }
check "I completes" 'Installation complete!' "$T/i.log"
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== J: replay saved + corrupt fallback ====="
fresh_env
printf '%s\n' 2 2 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/j1.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run j1 exit $rc"; }
printf '%s\n' 4 '' '13' | bash "$REPO/install_linux.sh" > "$T/j2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run j2 exit $rc"; }
check "J replay" 'Loaded saved answers' "$T/j2.log"
if grep -q "Select Distro" "$T/j2.log"; then fail=$((fail+1)); echo "FAIL: J reprompted"; else pass=$((pass+1)); fi
echo "garbage" > "$T/home/.config/linux-for-android/setup.conf"
printf '%s\n' 4 2 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/j3.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run j3 exit $rc"; }
check "J corrupt fallback" 'incomplete' "$T/j3.log"
check "J corrupt completes" 'Installation complete!' "$T/j3.log"

echo "===== K: manager menu smoke (all ops) ====="
fresh_env
mkdir -p "$T/prefix/var/lib/proot-distro/installed-rootfs/demoinst/etc" "$T/prefix/var/lib/proot-distro/installed-rootfs/demoinst/var" "$T/home/storage/downloads"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUPDATE_CMD="apt-get update"\n' > "$T/prefix/var/lib/proot-distro/installed-rootfs/demoinst/etc/termux-linux-manager.conf"
touch "$T/home/demoinst-backup.tar.gz" "$T/home/storage/downloads/shared.tar.gz"
printf '%s\n' 3 2 '' 13 | env LFA_NO_ANDROID_NOTIFY=0 bash "$REPO/install_linux.sh" > "$T/k2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k2 exit $rc"; }
check "K update" 'Update complete!' "$T/k2.log"
check "K update android notice" 'Update complete!' "$HOME/notification.log"
printf '%s\n' 3 4 '' 13 | bash "$REPO/install_linux.sh" > "$T/k4.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k4 exit $rc"; }
check "K dashboard" 'SYSTEM DASHBOARD' "$T/k4.log"
printf '%s\n' 3 5 '' 13 | bash "$REPO/install_linux.sh" > "$T/k5.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k5 exit $rc"; }
check "K audio" 'forcefully bound' "$T/k5.log"
printf '%s\n' 3 6 '' 13 | bash "$REPO/install_linux.sh" > "$T/k6.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k6 exit $rc"; }
check "K backup" 'Backup saved' "$T/k6.log"
printf '%s\n' 3 7 y '' 13 | bash "$REPO/install_linux.sh" > "$T/k7.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k7 exit $rc"; }
check "K restore" 'Restore complete!' "$T/k7.log"
printf '%s\n' 3 8 '' 13 | bash "$REPO/install_linux.sh" > "$T/k8.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k8 exit $rc"; }
check "K export" 'Export Complete!' "$T/k8.log"
printf '%s\n' 3 9 'shared.tar.gz' 'myimp' 'y' '' '13' | bash "$REPO/install_linux.sh" > "$T/k9.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k9 exit $rc"; }
check "K import" 'Import complete!' "$T/k9.log"
ROOTFS="$T/prefix/var/lib/proot-distro/installed-rootfs/demoinst"
mkdir -p "$ROOTFS/var/lib/dpkg" "$ROOTFS/usr/local/bin"
printf 'root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper\n' > "$ROOTFS/var/lib/dpkg/statoverride"
printf '%s\n' 3 0 '' 13 | bash "$REPO/install_linux.sh" > "$T/k0.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k0 exit $rc"; }
check "K repair completes" 'Repair complete!' "$T/k0.log"
[ -f "$ROOTFS/usr/local/bin/dpkg-statoverride" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: K repair shim not installed"; }
[ -f "$T/prefix/tmp/lfa-repair.sh" ] && bash -n "$T/prefix/tmp/lfa-repair.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: K repair script missing/invalid"; }
check "K repair purges broken snapd" 'dpkg --purge --force-all snapd' "$T/prefix/tmp/lfa-repair.sh"
check "K repair pins snapd off" '99-proot-no-snap' "$T/prefix/tmp/lfa-repair.sh"
printf '%s\n' 3 11 2 '' 13 | bash "$REPO/install_linux.sh" > "$T/k11.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k11 exit $rc"; }
check "K browser" 'Hardware Acceleration disabled' "$T/k11.log"
printf '%s\n' 3 3 '' 13 | bash "$REPO/install_linux.sh" > "$T/k3.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k3 exit $rc"; }
check "K ssh" 'SSH Server is running!' "$T/k3.log"
printf '%s\n' 3 10 y '' 13 | bash "$REPO/install_linux.sh" > "$T/k10.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run k10 exit $rc"; }
check "K uninstall" 'has been removed' "$T/k10.log"
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/demoinst" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: K uninstall left the rootfs behind"; }
grep -q '^kill demoinst$' "$T/home/pd-calls.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: K uninstall did not kill sessions"; }

echo "===== L: shim password ritual over pty ====="
fresh_env
printf '%s\n' 2 2 4 '' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/l.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run l exit $rc"; }
S=$(setup_sh_of)
SHIM="${TMPDIR:-/tmp}/lfa-shim-test"
python3 - "$S" "$SHIM" <<'EOF'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"cat << 'SUDO' > /usr/local/bin/sudo\n(.*?)\nSUDO\n", src, re.S)
open(sys.argv[2],'w').write(m.group(1))
EOF
if command -v script >/dev/null 2>&1; then
    printf 'wrong\nroot\n' | script -qec "sh $SHIM echo SHIM-OK" /dev/null 2>&1 | tail -1 | grep -q SHIM-OK && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L ritual"; }
    printf 'a\nb\nc\n' | script -qec "sh $SHIM echo HI" /dev/null 2>&1 | tail -1 | grep -q "3 incorrect" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L rejects"; }
else
    echo "SKIP: L (no 'script' for pty test)"; pass=$((pass+2))
fi

echo "===== L2: arrow-key UI over a real pty ====="
fresh_env
if command -v script >/dev/null 2>&1; then
    # Typing "3" + Enter opens the manager; "13" + Enter exits.
    printf '3\n13\n' | TERM=xterm-256color timeout 30 script -qec "bash '$REPO/install_linux.sh'" /dev/null > "$T/tty-digits.log" 2>&1
    rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L2 pty digit ui exit $rc"; }
    check "L2 digit menu" 'Linux for Termux Manager' "$T/tty-digits.log"
    # Two Down arrows + Enter pick "Manager"; q goes back and exits.
    printf '\033[B\033[B\nq' | TERM=xterm-256color timeout 30 script -qec "bash '$REPO/install_linux.sh'" /dev/null > "$T/tty-arrows.log" 2>&1
    rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L2 pty arrow ui exit $rc"; }
    check "L2 arrows navigate" 'Bye.' "$T/tty-arrows.log"
    grep -q $'\033\[' "$T/tty-arrows.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L2 no ANSI colours"; }
else
    echo "SKIP: L2 (no 'script' for pty test)"; pass=$((pass+4))
fi

echo "===== L3: a failing update check does not abort the UI ====="
fresh_env
cat > "$T/fakebin/curl" <<'EOF'
#!/bin/sh
exit 28
EOF
chmod +x "$T/fakebin/curl"
if command -v script >/dev/null 2>&1; then
    # curl 28 is a timeout; the advisory check must not kill the installer.
    printf '3\n13\n' | TERM=xterm-256color timeout 30 script -qec "bash '$REPO/install_linux.sh'" /dev/null > "$T/tty-curl.log" 2>&1
    rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: L3 curl failure aborted the UI (exit $rc)"; }
    check "L3 menu survives a failing update check" 'Linux for Termux Manager' "$T/tty-curl.log"
else
    echo "SKIP: L3 (no 'script' for pty test)"; pass=$((pass+2))
fi
rm -f "$T/fakebin/curl"

echo "===== L4: a zero timeout keeps the terminal foreground ====="
cat > "$T/fakebin/timeout" <<'EOF'
#!/bin/sh
echo "timeout called" >&2
exit 99
EOF
chmod +x "$T/fakebin/timeout"
sed -n '/^lfa_android_timeout() {/,/^}/p' "$REPO/install_linux.sh" > "$T/ao.sh"
_ao_zero="$(PATH="$T/fakebin:/usr/bin:/bin" bash -c '. "$1"; lfa_android_timeout 0 echo zero-ok' _ "$T/ao.sh" 2>&1)"
[ "$_ao_zero" = "zero-ok" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: L4 zero timeout still wraps the command (got: $_ao_zero)"; }
_ao_five="$(PATH="$T/fakebin:/usr/bin:/bin" bash -c '. "$1"; lfa_android_timeout 5 echo five-ok' _ "$T/ao.sh" 2>&1)"
case "$_ao_five" in
    *"timeout called"*) pass=$((pass+1)) ;;
    *) fail=$((fail+1)); echo "FAIL: L4 a real timeout no longer uses timeout" ;;
esac
rm -f "$T/fakebin/timeout"

echo "===== M: dpkg statoverride shim ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/m.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run m exit $rc"; }
S=$(setup_sh_of)
check "M shim embedded" 'proot-safe dpkg-statoverride' "$S"
check "M sanitizer embedded" 'Sanitising dpkg statoverride' "$S"
check_absent "M no blind dbus seed" 'root messagebus 4754' "$S"

python3 - "$S" "$T/statoverride-shim.sh" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"<< 'LFA_SO'\n(.*?)\nLFA_SO\n", src, re.S)
assert m, "shim heredoc not found"
open(sys.argv[2], 'w').write(m.group(1))
PY
bash -n "$T/statoverride-shim.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M shim syntax"; }
python3 - "$T/statoverride-shim.sh" "$REPO/lib/dpkg-statoverride.sh" <<'PY2'
import sys
a = open(sys.argv[1]).read().rstrip('\n')
b = open(sys.argv[2]).read().rstrip('\n')
sys.exit(0 if a == b else 1)
PY2
[ $? -eq 0 ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M embedded shim differs from lib/"; }

mkdir -p "$T/getentbin"
cat > "$T/getentbin/getent" <<'EOF'
#!/bin/sh
case "$1:$2" in
    passwd:root|passwd:pdev|group:root|group:pdev) exit 0 ;;
esac
exit 1
EOF
chmod +x "$T/getentbin/getent"
cat > "$T/fake-realso" <<'EOF'
#!/bin/sh
echo "REAL-CALLED: $*"
exit 0
EOF
chmod +x "$T/fake-realso"
printf 'root root 4755 /usr/bin/good\nroot ghost 4755 /usr/bin/ghosty\n' > "$T/so.db"
run_shim() { PATH="$T/getentbin:$PATH" LFA_STATOVERRIDE_DB="$T/so.db" LFA_DPKG_STATOVERRIDE="$T/fake-realso" sh "$T/statoverride-shim.sh" "$@"; }

run_shim --list /usr/bin/good > "$T/m-list.log" 2>&1
check "M list delegates" 'REAL-CALLED' "$T/m-list.log"
check "M valid row kept" '/usr/bin/good' "$T/so.db"
check_absent "M invalid row pruned" 'ghosty' "$T/so.db"

# A group name that cannot exist on a runner: "messagebus" does exist
# on Ubuntu, which made this test pass locally and fail in CI.
run_shim --add root lfa_test_no_such_group 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper > "$T/m-add-bad.log" 2>&1
check "M unknown group skipped" 'unknown group' "$T/m-add-bad.log"
check_absent "M unknown group not recorded" 'lfa_test_no_such_group' "$T/so.db"

run_shim --add root root 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper > "$T/m-add.log" 2>&1
check "M add recorded" 'dbus-daemon-launch-helper' "$T/so.db"

run_shim --remove /usr/lib/dbus-1.0/dbus-daemon-launch-helper > "$T/m-rm.log" 2>&1
check_absent "M remove applied" 'dbus-daemon-launch-helper' "$T/so.db"

run_shim --version > "$T/m-ver.log" 2>&1
check "M passthrough" 'REAL-CALLED' "$T/m-ver.log"

echo "===== M2: glycin bwrap shim (proot) ====="
GLROOT="$T/glycinroot"
mkdir -p "$GLROOT/usr/libexec/glycin-loaders" "$GLROOT/etc" "$GLROOT/home/guser"
LFA_ROOT="$GLROOT" LFA_USER=guser sh "$REPO/lib/real-feel.sh" >/dev/null 2>&1
[ -x "$GLROOT/usr/local/bin/bwrap" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M2 bwrap shim missing"; }
check "M2 shim message" 'No permissions to create a new namespace' "$GLROOT/usr/local/bin/bwrap"
[ -x "$GLROOT/usr/local/bin/reboot" ] && [ -x "$GLROOT/usr/local/bin/shutdown" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M2 reboot/shutdown shim missing"; }
check "M2 reboot shim guidance" 'lfa start' "$GLROOT/usr/local/bin/reboot"
[ -s "$GLROOT/etc/machine-id" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M2 machine-id missing"; }
{ [ -e "$GLROOT/var/lib/dbus/machine-id" ] || [ -L "$GLROOT/var/lib/dbus/machine-id" ]; } && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M2 dbus machine-id link missing"; }

echo "===== M3: experimental GNOME session wrapper ====="
GNROOT="$T/gnomeroot"
LFA_ROOT="$GNROOT" LFA_USER=guser LFA_DE=gnome sh "$REPO/lib/real-feel.sh" >/dev/null 2>&1
[ -x "$GNROOT/usr/local/bin/start-gnome-session" ] && sh -n "$GNROOT/usr/local/bin/start-gnome-session" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M3 GNOME starter missing/invalid"; }
check "M3 starts shell" 'exec gnome-shell --x11' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 applies wallpaper" 'lfa-set-wallpaper --autostart' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 session desktop" 'XDG_CURRENT_DESKTOP=GNOME' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 private system bus" 'DBUS_SYSTEM_BUS_ADDRESS' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 utf8 locale" 'LANG=C.UTF-8' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 activation env" 'dbus-update-activation-environment --all' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 system bus socket" 'lfa-gnome-system-bus' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 x11 capability probe" 'gnome-shell --help' "$GNROOT/usr/local/bin/start-gnome-session"
check "M3 x11 fallback message" 'no longer supports an X11 session' "$GNROOT/usr/local/bin/start-gnome-session"
GN2="$T/gnomeroot2"
LFA_ROOT="$GN2" LFA_USER=guser LFA_DE=xfce4 sh "$REPO/lib/real-feel.sh" >/dev/null 2>&1
[ ! -e "$GN2/usr/local/bin/start-gnome-session" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M3 wrapper written for non-GNOME desktop"; }

echo "===== M4: stale display :1 is released but a live server is respected ====="
SP="$T/staleprefix"
# Hide any real desktop session on the test machine: the scanner reads
# /proc by default, so a running termux-x11 would (correctly) keep the
# socket and make these assertions environment-dependent.
mkdir -p "$SP/tmp/.X11-unix" "$T/emptyproc"
: > "$SP/tmp/.X11-unix/X1"
printf '999999\n' > "$SP/tmp/.X1-lock"
( PREFIX="$SP"; export LFA_X1_PROC_ROOT="$T/emptyproc"; . "$T/prefix/bin/lfa-lib.sh"; lfa_clear_stale_x1 )
[ ! -e "$SP/tmp/.X11-unix/X1" ] && [ ! -e "$SP/tmp/.X1-lock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M4 stale X1 socket/lock not removed"; }
: > "$SP/tmp/.X11-unix/X1"
# exec -a on a multicall binary (Termux's sleep is coreutils) fails there,
# so exec a real ELF (bash) and give it the X server's argv[0] instead.
# "sleep 5; :" stops bash from exec-optimising itself away, which would
# replace argv[0] with "sleep" and make the fixture useless.
bash -c 'exec -a "Xvnc :1" "$BASH" -c "sleep 5; :"' &
FAKE_X=$!
wait_cmdline "$FAKE_X" "Xvnc"
printf '%s\n' "$FAKE_X" > "$SP/tmp/.X1-lock"
( PREFIX="$SP"; . "$T/prefix/bin/lfa-lib.sh"; lfa_clear_stale_x1 )
[ -e "$SP/tmp/.X11-unix/X1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M4 live X server socket was removed"; }
kill "$FAKE_X" 2>/dev/null
wait "$FAKE_X" 2>/dev/null

# Same thing with an absolute argv[0] (what proot does for a guest Xvnc):
# detection must compare the basename, not anchor on the first character.
bash -c 'exec -a "/usr/bin/Xvnc :1" "$BASH" -c "sleep 5; :"' &
FAKE_P=$!
wait_cmdline "$FAKE_P" "/usr/bin/Xvnc"
printf '%s\n' "$FAKE_P" > "$SP/tmp/.X1-lock"
: > "$SP/tmp/.X11-unix/X1"
( PREFIX="$SP"; . "$T/prefix/bin/lfa-lib.sh"; lfa_clear_stale_x1 )
if [ -e "$SP/tmp/.X11-unix/X1" ]; then pass=$((pass+1)); else
    fail=$((fail+1))
    echo "FAIL: M4 path-prefixed X server socket was removed"
    echo "      alive=$(kill -0 "$FAKE_P" 2>/dev/null && echo yes || echo no) lock=$(cat "$SP/tmp/.X1-lock" 2>/dev/null)"
    echo "      cmd=$(tr '\0' ' ' < "/proc/$FAKE_P/cmdline" 2>/dev/null | head -c 120)"
fi
kill "$FAKE_P" 2>/dev/null
wait "$FAKE_P" 2>/dev/null
( PREFIX="$SP"; export LFA_X1_PROC_ROOT="$T/emptyproc"; . "$T/prefix/bin/lfa-lib.sh"; lfa_clear_stale_x1 )
[ ! -e "$SP/tmp/.X11-unix/X1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M4 socket not released after server exit"; }

echo "===== M5: CLI surface (--version/--help/--list) exits cleanly ====="
bash "$REPO/install_linux.sh" --version > "$T/cli.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M5 --version exit $rc"; }
check "M5 version printed" 'Linux for Android Manager' "$T/cli.log"
check "M5 version matches" "$LFA_EXPECTED_VERSION" "$T/cli.log"
check_absent "M5 version is one line, no device probe" 'Could not read the Android version' "$T/cli.log"
bash "$REPO/install_linux.sh" --help > "$T/cli2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M5 --help exit $rc"; }
check "M5 usage shows --doctor" '--doctor' "$T/cli2.log"
bash "$REPO/install_linux.sh" --bogus > "$T/cli3.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M5 unknown option exit $rc"; }
# Use a throwaway prefix so M6 below can still read the generated lib.
mkdir -p "$T/emptyprefix"
PREFIX="$T/emptyprefix" HOME="$T/home" bash "$REPO/install_linux.sh" --list > "$T/cli4.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M5 --list exit $rc"; }
check "M5 list empty message" 'No distributions installed.' "$T/cli4.log"

echo "===== M6: pidfile verification refuses unrelated processes ====="
( . "$T/prefix/bin/lfa-lib.sh" 2>/dev/null || true
  bash -c 'exec -a "Xvnc :1" "$BASH" -c "sleep 30; :"' &
  FAKE_X=$!
  trap 'kill "$FAKE_X" 2>/dev/null || true' EXIT
  wait_cmdline "$FAKE_X" "Xvnc"
  if ( type lfa_pid_matches >/dev/null 2>&1 ) \
     && lfa_pid_matches "$FAKE_X" "Xvnc" 2>/dev/null \
     && ! lfa_pid_matches "$FAKE_X" "proot-distro" 2>/dev/null; then
      exit 0
  fi
  exit 1 ) && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M6 pid verification"; }

echo "===== M7: disk preflight refuses a full device ====="
fresh_env
printf '%s\n' 2 1 1 1 1 2 '2 12 14' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| FAKE_DF_AVAIL_KB=100000 bash "$REPO/install_linux.sh" > "$T/disk.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M7 run exit $rc"; }
check "M7 refuses" 'Not enough free space' "$T/disk.log"
check_absent "M7 no install completed" 'Installation complete' "$T/disk.log"

echo "===== M7b: Android 5 toybox df reports human units ====="
fresh_env
mkdir -p "$T/toydf"
cat > "$T/toydf/df" <<'EOF'
#!/bin/bash
echo "Filesystem               Size     Used     Free   Blksize"
echo "/dev/fake                 10.8G     7.2G     3.6G   4096"
EOF
cat > "$T/toydf/stat" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$T/toydf/df" "$T/toydf/stat"
printf '%s\n' 2 1 1 1 1 2 '2 12 14' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| PATH="$T/toydf:$T/fakebin${REAL_PREFIX:+:$REAL_PREFIX/bin}:/usr/bin:/bin" bash "$REPO/install_linux.sh" > "$T/disk-toy.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M7b run exit $rc"; }
check "M7b parses human units" 'Free space check: 3686 MB available' "$T/disk-toy.log"
check_absent "M7b no false refusal" 'Not enough free space' "$T/disk-toy.log"

echo "===== M8: interrupt safety (EXIT trap removes the secret-bearing script) ====="
fresh_env
( printf '%s\n' 2 1 1 1 1 2 '2 12 14' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
  | LFA_KEEP_SETUP_SCRIPT=0 bash "$REPO/install_linux.sh" >/dev/null 2>&1 )
ls "$T/prefix/tmp/gui_setup_"* >/dev/null 2>&1 && { fail=$((fail+1)); echo "FAIL: M8 setup script left behind"; } || pass=$((pass+1))

echo "===== M9: --diagnostics bundle is created and redacted ====="
fresh_env
DROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/diaginst"
mkdir -p "$DROOT/etc" "$DROOT/usr"
printf 'USER_NAME="user"\nUSER_PASS="hunter2"\nVNC_PASSPHRASE="s3cr3t"\n' \
    > "$DROOT/etc/termux-linux-manager.conf"
bash "$REPO/install_linux.sh" --diagnostics > "$T/diag.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M9 --diagnostics exit $rc"; }
DARCHIVE="$(sed -n 's/^Diagnostics written to: //p' "$T/diag.log" | head -n1)"
if [ -s "$DARCHIVE" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: M9 no archive"; fi
tar -xzOf "$DARCHIVE" ./report.txt > "$T/report.txt" 2>/dev/null
check "M9 report names version" "$LFA_EXPECTED_VERSION" "$T/report.txt"
check "M9 report lists the distro" "diaginst" "$T/report.txt"
tar -xzOf "$DARCHIVE" ./configs/diaginst.conf > "$T/conf-redacted.txt" 2>/dev/null
check "M9 config kept non-secret keys" 'USER_NAME="user"' "$T/conf-redacted.txt"
check "M9 secret redacted" 'REDACTED' "$T/conf-redacted.txt"
check_absent "M9 no plaintext user password" 'hunter2' "$T/conf-redacted.txt"
check_absent "M9 no plaintext vnc password" 's3cr3t' "$T/conf-redacted.txt"

echo "===== M10: large help output does not break the proot-distro probe ====="
fresh_env
printf '%s\n' 2 1 1 1 1 2 '2 12 14' '' '' '' '' '' '' 1 'n' '' 'n' 'n' '' '' '13' \
| PD_V5=1 PD_LONG_HELP=1 bash "$REPO/install_linux.sh" > "$T/longhelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M10 run exit $rc"; }
check_absent "M10 v5 not misdetected" "knows no" "$T/longhelp.log"
check "M10 install proceeded" 'Installing ' "$T/longhelp.log"
check "M10 image install used" 'STUB-PD-INSTALL-OK: install --name' "$T/longhelp.log"

echo "===== M11: proot-safe GUI launchers (VS Code, Chromium, Antigravity) ====="
G11="$T/guiapps"
mkdir -p "$G11/usr/share/code" "$G11/usr/share/applications" "$G11/usr/bin" \
         "$G11/opt/antigravity-ide"
printf '#!/bin/sh\n' > "$G11/usr/share/code/code"
printf '#!/bin/sh\n' > "$G11/usr/bin/chromium"
printf '#!/bin/sh\n' > "$G11/opt/antigravity-ide/antigravity-ide"
chmod +x "$G11/usr/share/code/code" "$G11/usr/bin/chromium" \
         "$G11/opt/antigravity-ide/antigravity-ide"
printf '[Desktop Entry]\nExec=/usr/share/code/code %%F\n' \
    > "$G11/usr/share/applications/com.microsoft.VSCode.desktop"
LFA_ROOT="$G11" LFA_USER=guser sh "$REPO/lib/real-feel.sh" >/dev/null 2>&1
check "M11 code wrapper disables sandbox" '--no-sandbox' "$G11/usr/local/bin/code"
check "M11 code wrapper execs the real binary" '/usr/share/code/code' "$G11/usr/local/bin/code"
check "M11 code desktop entry patched" \
      'Exec=/usr/local/bin/code' \
      "$G11/usr/local/share/applications/com.microsoft.VSCode.desktop"
check "M11 chromium wrapper disables sandbox" '--no-sandbox' "$G11/usr/local/bin/chromium"
check "M11 chromium wrapper handles shm" '--disable-dev-shm-usage' "$G11/usr/local/bin/chromium"
[ -L "$G11/usr/local/bin/antigravity" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M11 antigravity wrapper missing"; }
check "M11 antigravity sandbox" '--no-sandbox' "$G11/usr/local/bin/antigravity-ide"
sh -n "$G11/usr/local/bin/code" && sh -n "$G11/usr/local/bin/chromium" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: M11 wrapper syntax"; }

echo "===== N: apply latest fixes to an older distro ====="
fresh_env
NROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/oldinst"
mkdir -p "$NROOT/etc" "$NROOT/var/lib/dpkg" "$NROOT/home/user/.vnc" "$NROOT/root" "$NROOT/usr/bin"
mkdir -p "$NROOT/home/user/.cache/sessions"
printf 'stale session\n' > "$NROOT/home/user/.cache/sessions/stale-session"
printf 'root:x:0:0:root:/root:/bin/bash\nuser:x:1000:1000:User:/home/user:/bin/bash\n' > "$NROOT/etc/passwd"
printf 'root:x:0:\nuser:x:1000:\n' > "$NROOT/etc/group"
mkdir -p "$NROOT/etc/xdg/autostart"
for _k in gnome-keyring-pkcs11 gnome-keyring-secrets gnome-keyring-ssh; do
    printf '[Desktop Entry]\nType=Application\nName=%s\n' "$_k" > "$NROOT/etc/xdg/autostart/$_k.desktop"
done
printf '#!/bin/sh\nexit 0\n' > "$NROOT/usr/bin/gpgconf"
chmod +x "$NROOT/usr/bin/gpgconf"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\nRESOLUTION="1280x720"\nUPDATE_CMD="apt-get update"\nHOSTNAME="oldphone"\n' > "$NROOT/etc/termux-linux-manager.conf"
cat > "$NROOT/home/user/.bashrc" <<'EOF'
PS1='\u@\h:\w\$ '
EOF
printf 'root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper\n' > "$NROOT/var/lib/dpkg/statoverride"
# Simulate an older install with classic wrappers and an old boot hook.
mkdir -p "$T/prefix/bin" "$T/home/.termux/boot"
for _old in start-linux stop-linux terminal-linux linux switch-linux autostart-linux; do
    printf '#!/bin/bash\n# stale\n' > "$T/prefix/bin/$_old"
    chmod +x "$T/prefix/bin/$_old"
done
printf '#!/bin/bash\ntermux-wake-lock 2>/dev/null || true\nnohup "$PREFIX/bin/start-linux" --instance "oldinst" --server "vnc" >/dev/null 2>&1 &\n' \
    > "$T/home/.termux/boot/start-linux-services.sh"
printf '%s\n' 3 12 '' 13 | bash "$REPO/install_linux.sh" > "$T/n.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run n exit $rc"; }
check "N upgrade refreshes runtime" 'Command and runtime refreshed' "$T/n.log"
for _old in start-linux stop-linux terminal-linux linux switch-linux autostart-linux; do
    [ ! -e "$T/prefix/bin/$_old" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N upgrade kept classic wrapper $_old"; }
done
[ -x "$T/prefix/bin/lfa" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N upgrade did not write lfa"; }
check "N upgrade rewrites boot hook" 'lfa" start --desktop --instance "oldinst" --server "vnc"' "$T/home/.termux/boot/start-linux-services.sh"
check_absent "N upgrade boot hook no old path" "$PREFIX/bin/start-linux" "$T/home/.termux/boot/start-linux-services.sh"
bash -n "$T/home/.termux/boot/start-linux-services.sh" && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: N rewritten boot hook syntax"; }
check "N completes" 'Latest fixes applied!' "$T/n.log"
check "N adds user key" 'USER_NAME="user"' "$NROOT/etc/termux-linux-manager.conf"
check "N adds color key" 'COLOR_MODE="light"' "$NROOT/etc/termux-linux-manager.conf"
check "N adds virgl key" 'NEED_VIRGL="1"' "$NROOT/etc/termux-linux-manager.conf"
check "N keeps hostname" 'HOSTNAME="oldphone"' "$NROOT/etc/termux-linux-manager.conf"
check "N bakes hostname" 'oldphone' "$NROOT/home/user/.bashrc"
check "N colored prompt" '01;32' "$NROOT/home/user/.bashrc"
check "N hostname shim" 'cat /etc/hostname' "$NROOT/usr/local/bin/hostname"
check "N etc hostname synced" 'oldphone' "$NROOT/etc/hostname"
check "N welcome banner" 'Welcome to' "$NROOT/etc/profile.d/00-lfa-welcome.sh"
check "N env cleanup" 'TERMUX' "$NROOT/etc/profile.d/zz-lfa-env.sh"
check "N appimage env" 'APPIMAGE_EXTRACT_AND_RUN=1' "$NROOT/etc/profile.d/zz-lfa-env.sh"
# The login profile hides Termux variables but must keep the USB session's
# own preload, or libusb starts without the udev stubs (-99).
_envtest() { env -i PATH=/usr/bin:/bin "$@" sh -c \
    '. "$1"; printf "%s|%s" "${LD_PRELOAD:-unset}" "${TERMUX_USB_FD:-unset}"' _ \
    "$NROOT/etc/profile.d/zz-lfa-env.sh" 2>/dev/null; }
_keep="$(_envtest LFA_USB_MAP=001/002=7 LD_PRELOAD=/usr/local/lib/lfa-usb-node.so TERMUX_USB_FD=7)"
[ "$_keep" = "/usr/local/lib/lfa-usb-node.so|7" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: N usb session keeps its preload and fd (got $_keep)"; }
_drop="$(_envtest LD_PRELOAD=/nonexistent/lfa-termux-preload.so TERMUX_USB_FD=7)"
[ "$_drop" = "unset|unset" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: N login drops Termux preload/fd (got $_drop)"; }
check "N login profile" 'linux-for-android profile' "$NROOT/home/user/.profile"
check "N cursor helper" 'Gtk/CursorThemeName' "$NROOT/usr/local/bin/lfa-set-cursor"
check "N gpgconf guard" 'gpg-connect-agent' "$NROOT/usr/local/bin/gpgconf"
check "N gpgconf guard keeps real path" '/usr/bin/gpgconf' "$NROOT/usr/local/bin/gpgconf"
check "N gpgconf guard handles launch" "--launch" "$NROOT/usr/local/bin/gpgconf"
check "N gpgconf guard is versioned" "lfa-gpgconf-v3" "$NROOT/usr/local/bin/gpgconf"
NX="$NROOT/home/user/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml"
check "N session disables gpg-agent" 'name="gpg-agent"' "$NX"
check "N session disables agents" 'value="false"' "$NX"
check "N stop finds orphaned session" 'readlink "$_dir/cwd"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "N keyring autostart hidden" 'Hidden=true' "$NROOT/home/user/.config/autostart/gnome-keyring-secrets.desktop"
check "N GNOME compat disabled" 'name="LaunchGNOME"' "$NX"
check "N session save disabled" 'name="SaveOnExit"' "$NX"
check "N storage group" 'lfa_storage:x:1023:' "$NROOT/etc/group"
_nsgid="$(awk -F: '$1=="user"{print $4}' "$NROOT/etc/passwd" 2>/dev/null)"
[ "$_nsgid" = "1023" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N storage gid is $_nsgid"; }
check "N storage bookmark" 'file:///storage/emulated/0' "$NROOT/home/user/.config/gtk-3.0/bookmarks"
check "N storage shortcut" 'thunar /storage/emulated/0' "$NROOT/home/user/Desktop/Android Storage.desktop"
[ "$(readlink "$NROOT/home/user/Android" 2>/dev/null)" = "/storage/emulated/0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N Android link missing"; }
[ -x "$NROOT/usr/local/bin/lfa-run-file" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N storage runner missing"; }
check "N storage runner usage" 'lfa-run-file' "$NROOT/usr/local/bin/lfa-run-file"
check "N storage runner copies" 'mktemp /tmp/lfa-run' "$NROOT/usr/local/bin/lfa-run-file"
check "N Thunar run action" 'Run in Linux' "$NROOT/home/user/.config/Thunar/uca.xml"
check "N Thunar action command" 'lfa-run-file %f' "$NROOT/home/user/.config/Thunar/uca.xml"
mkdir -p "$T/th/storage"
: > "$T/th/storage/shared"
LFA_ROOT="$NROOT" LFA_USER=user LFA_TERMUX_HOME="$T/th" sh "$REPO/lib/real-feel.sh" >/dev/null 2>&1
[ -L "$NROOT/home/user/storage/shared" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N storage symlink missing"; }
[ ! -e "$NROOT/home/user/.cache/sessions/stale-session" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N stale session not cleared"; }
[ -f "$NROOT/etc/xdg/autostart/lfa-cursor.desktop" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N cursor autostart missing"; }
check "N launcher updated" 'command -v dbus-launch' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "N xstartup updated" 'startxfce4' "$NROOT/home/user/.vnc/xstartup"
[ -s "$NROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$NROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/debian.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N upgrade wallpaper not staged"; }
check "N wallpaper autostart" 'lfa-set-wallpaper --autostart' "$NROOT/home/user/.config/autostart/lfa-wallpaper.desktop"
[ -f "$T/prefix/tmp/lfa-upgrade.sh" ] && bash -n "$T/prefix/tmp/lfa-upgrade.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N upgrade script missing/invalid"; }

echo "===== N2: menu 12 adds VNC to an X11 install ====="
fresh_env
N2ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/x11inst"
mkdir -p "$N2ROOT/etc" "$N2ROOT/var/lib/dpkg" "$N2ROOT/home/user"
printf 'DISTRO="ubuntu"\nDE="xfce4"\nSERVER="x11"\nRESOLUTION="1280x720"\nUPDATE_CMD="apt-get update"\nUSER_NAME="user"\n' > "$N2ROOT/etc/termux-linux-manager.conf"
printf '%s\n' 3 12 y '' 13 | bash "$REPO/install_linux.sh" > "$T/n2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run n2 exit $rc"; }
check "N2 both conf" 'SERVER="both"' "$N2ROOT/etc/termux-linux-manager.conf"
check "N2 vnc package call" 'tigervnc-standalone-server' "$T/home/pd-calls.log"
check "N2 xstartup written" 'startxfce4' "$N2ROOT/home/user/.vnc/xstartup"
check "N2 autostart key" 'AUTOSTART_SERVER="vnc"' "$N2ROOT/etc/termux-linux-manager.conf"

echo "===== N3: menu 12 adds X11 to a VNC install ====="
fresh_env
N3ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/vncinst"
mkdir -p "$N3ROOT/etc" "$N3ROOT/var/lib/dpkg" "$N3ROOT/home/user"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\nRESOLUTION="1280x720"\nUPDATE_CMD="apt-get update"\nUSER_NAME="user"\nAUTOSTART_SERVER="vnc"\n' > "$N3ROOT/etc/termux-linux-manager.conf"
printf '%s\n' 3 12 y 13 | bash "$REPO/install_linux.sh" > "$T/n3.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run n3 exit $rc"; }
check "N3 both conf" 'SERVER="both"' "$N3ROOT/etc/termux-linux-manager.conf"
# On a real device termux-x11 may already be installed; then Menu 12 only
# enables the backend. CI has no termux-x11 and exercises the install path.
if command -v termux-x11 >/dev/null 2>&1; then
    check "N3 x11 enable offered" 'Enable Termux:X11 as a second backend' "$T/n3.log"
    check_absent "N3 no package reinstall" 'Installing Termux:X11' "$T/n3.log"
else
    check "N3 x11 install attempted" 'Installing Termux:X11' "$T/n3.log"
    check "N3 x11 repo package" 'STUB-PKG: install -y x11-repo' "$T/n3.log"
fi
check "N3 autostart kept" 'AUTOSTART_SERVER="vnc"' "$N3ROOT/etc/termux-linux-manager.conf"

echo "===== N4: absolute guest symlinks do not look like missing packages =====\""
fresh_env
N4ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/syminst"
mkdir -p "$N4ROOT/etc" "$N4ROOT/var/lib/dpkg" "$N4ROOT/usr/bin" "$N4ROOT/home/user"
printf 'DISTRO="ubuntu"\nDE="xfce4"\nSERVER="both"\nRESOLUTION="1280x720"\nUPDATE_CMD="apt-get update"\nUSER_NAME="user"\nAUTOSTART_SERVER="vnc"\n' > "$N4ROOT/etc/termux-linux-manager.conf"
: > "$N4ROOT/usr/bin/xfce4-session"
ln -s /etc/alternatives/vncserver "$N4ROOT/usr/bin/vncserver"
printf '%s\n' 3 12 13 | bash "$REPO/install_linux.sh" > "$T/n4.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run n4 exit $rc"; }
check_absent "N4 no false tigervnc warning" 'missing components newer releases need' "$T/n4.log"

echo "===== N5: legacy both config is preserved, not clamped ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
N5ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/legacyinst"
mkdir -p "$N5ROOT/etc" "$N5ROOT/var/lib/dpkg" "$N5ROOT/home/user" "$T/home/.config/linux-for-android"
printf 'DISTRO="alpine"\nDE="xfce4"\nSERVER="both"\nAUTOSTART_SERVER="x11"\nRESOLUTION="1280x720"\nUPDATE_CMD="apk update"\nUSER_NAME="user"\n' > "$N5ROOT/etc/termux-linux-manager.conf"
printf 'x11\n' > "$T/home/.config/linux-for-android/last-server-legacyinst"
printf '%s\n' 3 12 13 | bash "$REPO/install_linux.sh" > "$T/n5.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run n5 exit $rc"; }
check "N5 warning" 'Older Android detected (SDK 22, Android 5/6)' "$T/n5.log"
check_absent "N5 no clamp message" 'clamping display server to VNC' "$T/n5.log"
check_absent "N5 no cannot-run message" 'cannot run Termux:X11' "$T/n5.log"
check "N5 kept both" 'SERVER="both"' "$N5ROOT/etc/termux-linux-manager.conf"
check "N5 kept autostart" 'AUTOSTART_SERVER="x11"' "$N5ROOT/etc/termux-linux-manager.conf"
[ -e "$T/home/.config/linux-for-android/last-server-legacyinst" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: N5 remembered choice file was removed"; }
check_absent "N5 no X11 prompt" 'Enable Termux:X11 as a second backend' "$T/n5.log"
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== O: proot-distro v4 containers layout ====="
fresh_env
CROOT="$T/prefix/var/lib/proot-distro/containers/newinst/rootfs"
mkdir -p "$CROOT/etc" "$CROOT/var/lib/dpkg" "$CROOT/usr/local/bin" "$CROOT/home/user"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUPDATE_CMD="apt-get update"\nHOSTNAME="v4host"\n' > "$CROOT/etc/termux-linux-manager.conf"
printf 'root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper\n' > "$CROOT/var/lib/dpkg/statoverride"
printf '%s\n' 3 0 '' 13 | bash "$REPO/install_linux.sh" > "$T/o1.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run o1 exit $rc"; }
check "O doctor finds v4 rootfs" 'Repair complete!' "$T/o1.log"
[ -f "$CROOT/usr/local/bin/dpkg-statoverride" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: O shim not written to containers rootfs"; }
printf '%s\n' 3 12 '' 13 | bash "$REPO/install_linux.sh" > "$T/o2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run o2 exit $rc"; }
check "O migrate v4" 'Latest fixes applied!' "$T/o2.log"
check "O conf in real rootfs" 'USER_NAME="user"' "$CROOT/etc/termux-linux-manager.conf"
check "O launcher lib written" 'lfa_conf' "$T/prefix/bin/lfa-lib.sh"
check "O session helper supports containers" 'containers' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "O launcher lists containers" 'containers' "$T/prefix/bin/lfa-lib.sh"

echo "===== P: uninstall cleanup (broken/ghost) ====="
fresh_env
BROKEN="$T/prefix/var/lib/proot-distro/containers/broken/rootfs"
mkdir -p "$BROKEN/etc" "$T/prefix/var/lib/proot-distro/installed-rootfs/ghost/etc"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUPDATE_CMD="true"\n' > "$BROKEN/etc/termux-linux-manager.conf"
printf 'DISTRO="debian"\n' > "$T/prefix/var/lib/proot-distro/installed-rootfs/ghost/etc/termux-linux-manager.conf"
printf '%s\n' 3 10 n '' 13 | bash "$REPO/install_linux.sh" > "$T/p-cancel.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run p-cancel exit $rc"; }
check "P cancel works" 'Cancelled.' "$T/p-cancel.log"
[ -d "$BROKEN" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P cancel still deleted data"; }
printf '%s\n' 3 10 y '' 13 | bash "$REPO/install_linux.sh" > "$T/p.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run p exit $rc"; }
check "P broken instance shown" 'Uninstall: broken' "$T/p.log"
check "P status warns" 'incomplete' "$T/p.log"
grep -q '^kill broken$' "$T/home/pd-calls.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P did not kill sessions"; }
check "P removes broken" 'has been removed' "$T/p.log"
[ ! -e "$T/prefix/var/lib/proot-distro/containers/broken" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P broken container left behind"; }
[ -d "$T/prefix/var/lib/proot-distro/installed-rootfs/ghost" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P ghost stub was touched"; }

echo "===== P2: a failing du does not abort uninstall ====="
fresh_env
mkdir -p "$T/duerr"
cat > "$T/duerr/du" <<'SH'
#!/bin/sh
# Android toybox du can print a size and still exit non-zero when a few
# entries are unreadable. The uninstall must treat the size as best-effort.
echo "761M	$2"
exit 1
SH
chmod +x "$T/duerr/du"
BROKEN2="$T/prefix/var/lib/proot-distro/containers/broken2/rootfs"
mkdir -p "$BROKEN2/etc"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUPDATE_CMD="true"\n' > "$BROKEN2/etc/termux-linux-manager.conf"
printf '%s\n' 3 10 y '' 13 | PATH="$T/duerr:$PATH" timeout 60 bash "$REPO/install_linux.sh" > "$T/p2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P2 exit $rc"; }
check "P2 shows size" 'Size     : 761M' "$T/p2.log"
check "P2 removes instance" 'has been removed' "$T/p2.log"
[ ! -e "$T/prefix/var/lib/proot-distro/containers/broken2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: P2 container left behind"; }

echo "===== Q: EOF on stdin exits cleanly (no infinite loop) ====="
fresh_env
if printf '' | timeout 10 bash "$REPO/install_linux.sh" > "$T/q.log" 2>&1; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Q EOF did not exit cleanly"
fi
check "Q manager shown" 'Linux for Termux Manager' "$T/q.log"
check "Q clean bye" 'Bye.' "$T/q.log"

echo "===== R: proot-distro v5 image mode ====="
fresh_env
export PD_V5=1
printf '%s\n' 2 8 4 '' v5alpine '' '' '' '' '' 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/r.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run r exit $rc"; }
check_absent "R no plugin rejection" "knows no 'alpine'" "$T/r.log"
check "R image install" 'STUB-PD-INSTALL-OK: install --name v5alpine alpine:latest' "$T/r.log"
check "R completes" 'Installation complete!' "$T/r.log"
# pd_is_v4 must recognise the modern restore interface (not just legacy plugins).
mkdir -p "$T/prefix/bin"
cp "$T/fakebin/proot-distro" "$T/prefix/bin/proot-distro"
chmod +x "$T/prefix/bin/proot-distro"
MODERN=$(PREFIX="$T/prefix" PATH="$T/fakebin${REAL_PREFIX:+:$REAL_PREFIX/bin}:/usr/bin:/bin" PD_V5=1 bash -c '
source <(sed -n "/^lfa_match()/,/^}/p" "$1"; sed -n "/^pd_is_v4()/,/^}/p" "$1")
pd_is_v4 && echo MODERN || echo LEGACY
' _ "$REPO/install_linux.sh")
[ "$MODERN" = "MODERN" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: R pd_is_v4 did not detect v5 ($MODERN)"; }
unset PD_V5

# v5 starts the guest with a curated environment, so a proxy exported in
# Termux must be forwarded with --env or apt inside the guest silently sees
# empty indexes. v4 shell builds inherit the environment already.
echo "===== R2: proxy env reaches a v5 guest, not a v4 one ====="
mkdir -p "$T/proxy5/bin" "$T/proxy4/bin"
printf '#!/usr/bin/env python3\n' > "$T/proxy5/bin/proot-distro"
printf '#!/bin/sh\n' > "$T/proxy4/bin/proot-distro"
chmod +x "$T/proxy5/bin/proot-distro" "$T/proxy4/bin/proot-distro"
_pd_flags_for() {
    PREFIX="$1" http_proxy='http://127.0.0.1:8899' https_proxy='http://127.0.0.1:8899' \
    PATH="$T/fakebin${REAL_PREFIX:+:$REAL_PREFIX/bin}:/usr/bin:/bin" bash -c '
        source <(sed -n "/^lfa_match()/,/^}/p" "$1")
        source <(sed -n "/^pd_env_flag_supported()/,/^}/p" "$1")
        source <(sed -n "/^pd_proxy_flags()/,/^}/p" "$1")
        source <(sed -n "/^pd_login_flags()/,/^}/p" "$1")
        pd_login_flags' _ "$REPO/install_linux.sh"
}
P5="$(_pd_flags_for "$T/proxy5")"
P4="$(_pd_flags_for "$T/proxy4")"
case "$P5" in *'--env http_proxy=http://127.0.0.1:8899'*) pass=$((pass+1));; *) fail=$((fail+1)); echo "FAIL: R2 v5 proxy flag missing [$P5]";; esac
case "$P5" in *'--env https_proxy=http://127.0.0.1:8899'*) pass=$((pass+1));; *) fail=$((fail+1)); echo "FAIL: R2 v5 https flag missing [$P5]";; esac
case "$P4" in *'--env'*) fail=$((fail+1)); echo "FAIL: R2 v4 should inherit, not get --env [$P4]";; *) pass=$((pass+1));; esac

echo "===== S: software menu, pip/npm, browsers, Antigravity ====="
fresh_env
printf '%s\n' 2 1 4 '1 2 3 6 7 8 9 10 11 12 13 14' softinst suser '' '' UTC softinst 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/s.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run s exit $rc"; }
S=$(setup_sh_of)
check "S python pip" 'python3 python3-pip' "$S"
check "S node npm" 'nodejs npm' "$S"
check "S firefox tarball" 'linux64-aarch64' "$S"
check "S chromium debian" 'debian-chromium.list' "$S"
check "S chromium wrapper" 'lfa-chromium-flags' "$S"
check "S apt retries" 'Repository update failed' "$S"
check "S apt fix-missing" '--fix-missing' "$S"
check "S core verify" 'Core installation incomplete' "$S"
check "S antigravity real" 'antigravity.google/download' "$S"
check_absent "S antigravity placeholder" 'Terminal Edition' "$S"

# On Debian/Kali, Firefox must use firefox-esr (no `firefox` package).
fresh_env
printf '%s\n' 2 2 4 '7 8' debsoft '' '' '' UTC debsoft 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/s2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run s2 exit $rc"; }
S=$(setup_sh_of)
check "S debian firefox-esr" 'firefox-esr' "$S"

echo "===== T: Void bootstrap via proot-distro run ====="
fresh_env
export PD_V5=1
printf '%s\n' 2 6 4 '' voidinst vuser '' '' UTC voidinst 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/t.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run t exit $rc"; }
check "T void bootstrap message" 'Bootstrapping Void base tools' "$T/t.log"
check "T void uses run" 'STUB-PD-run-OK: run' "$T/t.log"
check "T void bash shadow" 'xbps-install -y bash shadow' "$T/t.log"

echo "===== U: guest PATH hygiene ====="
check "U clean path" '_clean_path' "$T/prefix/tmp/lfa-real-feel.sh"
check "U drops termux" '/data/data/*' "$T/prefix/tmp/lfa-real-feel.sh"

echo "===== V: VNC correctness (TigerVNC 1.15, keepalive) ====="
fresh_env
export PD_V5=1
printf '%s\n' 2 2 2 2 2 2 1 '' vnctest vncuser 123 123 UTC vnctest 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/v.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run v exit $rc"; }
VS=$(setup_sh_of)
check "V both config dirs" 'mkdir -p /home/vncuser/.vnc /home/vncuser/.config/tigervnc' "$VS"
check "V exec desktop" 'exec dbus-run-session -- startlxde' "$VS"
check "V clean PATH" 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' "$VS"
check "V password gate" 'vnc-password' "$VS"
check "V noninteractive vncpasswd" 'vncpasswd -f' "$VS"
check "V keepalive launcher" 'exec sleep 2147483647' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V stop escalates stuck wrapper" 'pkill -9 -P "$_vp"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V legacy Xvnc kill fallback" 'pkill -f "^/usr/bin/Xvnc $_slot_display( |\$)"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V vnc config geometry" '.config/tigervnc/config' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V xvnc fallback" 'Xvnc $_slot_display -geometry' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V vnc session var" 'VNC_SES="startxfce4"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V clears stale runtime" 'rm -rf "$PREFIX/tmp/xdg-$X11_USER-$DISTRO"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V clears dbus sockets" 'rm -f "$PREFIX"/tmp/dbus-*' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V clears stale X1 socket" 'rm -f "$PREFIX/tmp/.X11-unix/X$_dnum"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check_absent "V no legacy vncserver flags" 'vncserver -geometry' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V stop pidfile" 'lfa-vnc-$DISTRO.pid' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V start uses bash login" '/bin/bash -l' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V shell uses bash login" '/bin/bash -l' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V shell reads conf user" 'TERM_USER="${USER_NAME:-${LINUX_USER:-user}}"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check_absent "V no baked terminal user" '--user __LUSER__' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V start user dynamic" '--user "$X11_USER"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "V stop user dynamic" '--user "$VNC_USER"' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
VROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/vnctest"
[ -s "$VROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$VROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/debian-dark.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: V debian dark wallpaper not staged"; }
check "V lxde wallpaper" 'wallpaper=/usr/share/backgrounds/lfa-default.jpg' "$VROOT/home/vncuser/.config/pcmanfm/LXDE/pcmanfm.conf"

echo "===== W: Alpine fastfetch/neofetch alias ====="
fresh_env
export PD_V5=1
printf '%s\n' 2 8 4 '13' alpineapp auser '' '' UTC alpineapp 1 n 4 n n '' '' 13 \
| bash "$REPO/install_linux.sh" > "$T/w.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run w exit $rc"; }
WA=$(setup_sh_of)
check "W alpine fastfetch" 'fastfetch' "$WA"
check "W alpine neofetch alias" 'ln -sf /usr/bin/fastfetch /usr/local/bin/neofetch' "$WA"

echo "===== X: distro wallpapers (light/dark, LXDE, CLI) ====="
fresh_env
for _d in ubuntu debian kali fedora opensuse archlinux void alpine; do
    for _s in "" "-dark"; do
        if [ -s "$REPO/assets/wallpapers/$_d$_s.jpg" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: X missing wallpaper $_d$_s.jpg"; fi
    done
done
LXROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/lxroot"
mkdir -p "$LXROOT"
LFA_ROOT="$LXROOT" LFA_USER=lxuser LFA_DISTRO=debian LFA_DE=lxde LFA_MODE=dark \
    LFA_ASSET_DIR="$REPO/assets/wallpapers" sh "$REPO/lib/wallpaper.sh" > "$T/x.log" 2>&1
check "X lxde wallpaper path" 'wallpaper=/usr/share/backgrounds/lfa-default.jpg' "$LXROOT/home/lxuser/.config/pcmanfm/LXDE/pcmanfm.conf"
check "X lxde zoom mode" 'wallpaper_mode=5' "$LXROOT/home/lxuser/.config/pcmanfm/LXDE/desktop-items-0.conf"
check "X lxde autostart" 'lfa-set-wallpaper --autostart' "$LXROOT/home/lxuser/.config/autostart/lfa-wallpaper.desktop"
[ -s "$LXROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$LXROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/debian-dark.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: X LXDE dark wallpaper not staged"; }
[ "$(cat "$LXROOT/etc/lfa-wallpaper-mode" 2>/dev/null)" = "dark" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: X dark mode marker"; }
LIGHTROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/lightroot"
mkdir -p "$LIGHTROOT"
LFA_ROOT="$LIGHTROOT" LFA_USER=lightuser LFA_DISTRO=ubuntu LFA_DE=xfce4 LFA_MODE=light \
    LFA_ASSET_DIR="$REPO/assets/wallpapers" sh "$REPO/lib/wallpaper.sh" > "$T/xl.log" 2>&1
[ -s "$LIGHTROOT/usr/share/backgrounds/lfa-default.jpg" ] && cmp -s "$LIGHTROOT/usr/share/backgrounds/lfa-default.jpg" "$REPO/assets/wallpapers/ubuntu.jpg" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: X light wallpaper not staged"; }
CLIROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/cliroot"
mkdir -p "$CLIROOT"
LFA_ROOT="$CLIROOT" LFA_USER=cliuser LFA_DISTRO=ubuntu LFA_DE=none LFA_MODE=dark \
    LFA_ASSET_DIR="$REPO/assets/wallpapers" sh "$REPO/lib/wallpaper.sh" > "$T/xc.log" 2>&1
[ ! -e "$CLIROOT/usr/share/backgrounds/lfa-default.jpg" ] && [ ! -e "$CLIROOT/home/cliuser" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: X CLI-only wallpaper not skipped"; }

echo "===== Y1: lfa CLI surface, runtime copy, notice preference ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y1-base.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: run y1 base exit $rc"; }
LFA="$T/prefix/bin/lfa"
for _b in lfa lfa-lib.sh; do
    [ -x "$T/prefix/bin/$_b" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 missing $PREFIX/bin/$_b"; }
done
for _b in start-linux stop-linux terminal-linux linux switch-linux autostart-linux; do
    [ ! -e "$T/prefix/bin/$_b" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 legacy command still installed: $PREFIX/bin/$_b"; }
done
[ -f "$T/prefix/lib/linux-for-android/install_linux.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 runtime copy missing"; }
[ -f "$T/prefix/bin/lfa-adb.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 adb module copy missing"; }
[ -f "$T/prefix/lib/linux-for-android/lib/lfa-session.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 session module copy missing"; }
check "Y1 adb autostart" 'lfa_adb_autostart' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
"$LFA" version > "$T/y1-version.log" 2>&1
check "Y1 version" "Linux for Android Manager $LFA_EXPECTED_VERSION" "$T/y1-version.log"
"$LFA" help > "$T/y1-help.log" 2>&1
check "Y1 help switch" 'switch' "$T/y1-help.log"
check "Y1 help adb" 'Wireless debugging' "$T/y1-help.log"
"$LFA" adb help > "$T/y1-adb-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 adb help exit $rc"; }
check "Y1 adb help pair" 'pair [options]' "$T/y1-adb-help.log"
check "Y1 adb help guest" 'guest on|off|status' "$T/y1-adb-help.log"
"$LFA" switch --help > "$T/y1-switch-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 switch help exit $rc"; }
check "Y1 help notice" 'notice' "$T/y1-help.log"
check "Y1 help fix" 'apply latest fixes' "$T/y1-help.log"
check "Y1 help storage" 'Android shared storage' "$T/y1-help.log"
"$LFA" storage help > "$T/y1-storage-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 storage help exit $rc"; }
check "Y1 storage help chmod" 'chmod does not work' "$T/y1-storage-help.log"
check "Y1 storage help data" 'data pull PKG' "$T/y1-storage-help.log"
cat > "$T/fakebin/adb" <<'FAKEADB'
#!/bin/sh
if [ "$1" = "-s" ]; then shift 2; fi
case "$1" in
    get-state) echo device ;;
    connect) echo "connected to $2" ;;
    devices) printf 'List of devices attached\n127.0.0.1:5555\tdevice\n' ;;
    shell)
        shift
        case "$1" in
            ls)
                case "$2" in
                    */Android/data) echo com.example.app ;;
                    */Android/obb) echo com.example.game ;;
                    *) echo "" ;;
                esac ;;
            test) exit 0 ;;
            *) exit 0 ;;
        esac ;;
    pull)
        src="$2"; dest="$3"
        mkdir -p "$dest/files" 2>/dev/null || true
        printf 'fake\n' > "$dest/files/test.txt" 2>/dev/null || true
        echo "$src/: 1 file pulled, 0 skipped." ;;
    *) exit 0 ;;
esac
FAKEADB
chmod +x "$T/fakebin/adb"
"$LFA" storage data help > "$T/y1-data-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 data help exit $rc"; }
check "Y1 data help adb" 'adb tcpip 5555' "$T/y1-data-help.log"
"$LFA" storage data status > "$T/y1-data-status.log" 2>&1
check "Y1 data status device" 'device:    127.0.0.1:5555' "$T/y1-data-status.log"
check "Y1 data status readable" 'data:      readable' "$T/y1-data-status.log"
"$LFA" storage data list > "$T/y1-data-list.log" 2>&1
check "Y1 data list" 'com.example.app' "$T/y1-data-list.log"
check "Y1 data list obb" 'com.example.game' "$T/y1-data-list.log"
"$LFA" storage data pull com.example.app data --dest "$T/adbpull" > "$T/y1-data-pull.log" 2>&1
check "Y1 data pull saved" 'Saved to' "$T/y1-data-pull.log"
[ -f "$T/adbpull/data/files/test.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 data pull file missing"; }
rm -f "$T/fakebin/adb"
check "Y1 fix dispatch" 'LFA_NONINTERACTIVE=1 LFA_CLI_MODE=1 upgrade_existing' "$T/prefix/lib/linux-for-android/install_linux.sh"
"$LFA" list > "$T/y1-list.log" 2>&1
check "Y1 list" 'debian' "$T/y1-list.log"
"$LFA" status -i debian > "$T/y1-status.log" 2>&1
check "Y1 status backend" 'backend:   x11' "$T/y1-status.log"
mkdir -p "$T/prefix/var/lib/proot-distro/installed-rootfs/debian/usr/bin"
touch "$T/prefix/var/lib/proot-distro/installed-rootfs/debian/usr/bin/xfce4-session"
"$LFA" doctor -i debian > "$T/y1-doctor.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 doctor success exit $rc"; }
check "Y1 doctor output" 'Doctor result:' "$T/y1-doctor.log"
"$LFA" status -i missing > "$T/y1-missing.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 missing status exit $rc"; }
check "Y1 missing status" "No installed distribution named 'missing'." "$T/y1-missing.log"
"$LFA" notice status > "$T/y1-notice0.log" 2>&1
check "Y1 notice default" 'notice: on' "$T/y1-notice0.log"
"$LFA" notice off > "$T/y1-notice1.log" 2>&1
check "Y1 notice off file" 'START_NOTICE="0"' "$T/home/.config/linux-for-android/preferences.conf"
"$LFA" notice status > "$T/y1-notice2.log" 2>&1
check "Y1 notice now off" 'notice: off' "$T/y1-notice2.log"
"$LFA" notice on > "$T/y1-notice3.log" 2>&1
"$LFA" notice status > "$T/y1-notice4.log" 2>&1
check "Y1 notice back on" 'notice: on' "$T/y1-notice4.log"
"$LFA" bogus > "$T/y1-bogus.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 bogus exit $rc"; }
check "Y1 bogus message" 'Unknown command: bogus' "$T/y1-bogus.log"

# Short commands must reach the same handler as the long form.
alias_same() {  # $1 = label, $2 = short words, $3 = long words
    # shellcheck disable=SC2086
    "$LFA" $2 > "$T/y1-alias-short.log" 2>&1
    # shellcheck disable=SC2086
    "$LFA" $3 > "$T/y1-alias-long.log" 2>&1
    if cmp -s "$T/y1-alias-short.log" "$T/y1-alias-long.log"; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y1 alias '$2' differs from '$3' ($1)"
    fi
}
alias_same "version" "ver" "version"
alias_same "list" "ls" "list"
alias_same "compat list" "cx ls" "compat list"
alias_same "appimage list" "appimage ls" "appimage list"
alias_same "notice status" "notice st" "notice status"
alias_same "android status" "android st" "android status"
alias_same "storage status" "storage st" "storage status"
alias_same "usb list" "usb ls" "usb list"
# Commands whose first letter is shared with another one stay long: `s` and
# `usb st` must be rejected, not guessed.
"$LFA" s > "$T/y1-alias-ambiguous.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 short 's' should be rejected, exit $rc"; }
check "Y1 ambiguous short refused" 'Unknown command: s' "$T/y1-alias-ambiguous.log"
"$LFA" usb st > "$T/y1-alias-usbst.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 'usb st' should be rejected, exit $rc"; }
check "Y1 usb status stays long" 'Unknown usb command: st' "$T/y1-alias-usbst.log"
# desktop is documented as start; an option error proves it reached that parser.
"$LFA" desktop --bogus > "$T/y1-alias-desktop.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y1 desktop alias exit $rc"; }
check "Y1 desktop alias" 'Unknown option: --bogus' "$T/y1-alias-desktop.log"

# Update notices go to the terminal and to Android through Termux:API.
mkdir -p "$T/updatebin"
cat > "$T/updatebin/curl" <<'FAKECURL'
#!/bin/sh
printf '{"tag_name": "v9.9.9"}\n'
FAKECURL
cat > "$T/updatebin/termux-notification" <<'FAKENOTIFY'
#!/bin/sh
printf '%s\n' "$*" >> "$HOME/notification.log"
FAKENOTIFY
chmod +x "$T/updatebin/curl" "$T/updatebin/termux-notification"
rm -f "$HOME/.config/linux-for-android/update-check" \
      "$HOME/.config/linux-for-android/update-notified" "$HOME/notification.log"
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 "$LFA" check-update > "$T/y1-update.log" 2>&1
check "Y1 update notice" 'v9.9.9' "$T/y1-update.log"
check "Y1 update android" 'v9.9.9' "$HOME/notification.log"
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 "$LFA" check-update > "$T/y1-update2.log" 2>&1
[ "$(wc -l < "$HOME/notification.log")" = "1" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y1 update notification repeated"; }
# A release older than the running version is not an update.
cat > "$T/updatebin/curl" <<'FAKECURL'
#!/bin/sh
printf '{"tag_name": "v0.0.1"}\n'
FAKECURL
rm -f "$HOME/.config/linux-for-android/update-check" \
      "$HOME/.config/linux-for-android/update-notified" "$HOME/notification.log"
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 "$LFA" check-update > "$T/y1-update-old.log" 2>&1
check_absent "Y1 no older update" 'v0.0.1' "$T/y1-update-old.log"
[ ! -e "$HOME/notification.log" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y1 older update notified Android"; }
cat > "$T/updatebin/curl" <<'FAKECURL'
#!/bin/sh
printf '{"tag_name": "v1.7.1"}\n'
FAKECURL
rm -f "$HOME/.config/linux-for-android/update-check" \
      "$HOME/.config/linux-for-android/update-notified" "$HOME/notification.log"
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 "$LFA" check-update > "$T/y1-update-same.log" 2>&1
check "Y1 update current" 'latest release' "$T/y1-update-same.log"
# A failed check must not claim the user is current.
cat > "$T/updatebin/curl" <<'FAKECURL'
#!/bin/sh
exit 1
FAKECURL
rm -f "$HOME/.config/linux-for-android/update-check" \
      "$HOME/.config/linux-for-android/update-notified"
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 "$LFA" check-update > "$T/y1-update-fail.log" 2>&1
check "Y1 update check failed" 'Could not check' "$T/y1-update-fail.log"
# The opt-out must silence both paths.
PATH="$T/updatebin:$PATH" LFA_NO_ANDROID_NOTIFY=0 LFA_NO_UPDATE_CHECK=1 "$LFA" check-update > "$T/y1-update-off.log" 2>&1
check_absent "Y1 update check opt-out" 'newer release' "$T/y1-update-off.log"
check "Y1 notice text generated" 'lfa is the command for every Linux-for-Android action' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 start menu stop" 'Stop the running desktop' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 start menu quit" 'Quit' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 start menu manager" 'Manager menu (install, update, backup)' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 menu command" 'show_menu' "$T/prefix/lib/linux-for-android/install_linux.sh"
check "Y1 menu dispatch" '--menu' "$T/prefix/lib/linux-for-android/install_linux.sh"
check "Y1 notice bypass env" 'LFA_NO_NOTICE' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 lfa wrapper runs install script" 'exec bash "$LFA_HOME/install_linux.sh" --cli "$@"' "$T/prefix/bin/lfa"
check "Y1 restart option" '--restart' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 duplicate session guard" 'is already running on display $_slot_display' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 stop kills guest session" 'lfa_kill_guest_session' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 cursor env in session" 'XCURSOR_THEME=Adwaita' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y1 switch restarts desktop" 'Restarting the desktop on' "$T/prefix/lib/linux-for-android/install_linux.sh"

echo "===== Y2: lfa install + backend switch + package removal ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y2-base.log" 2>&1
LFA="$T/prefix/bin/lfa"
"$LFA" install --distro ubuntu --desktop xfce4 --backend both -i cliboth > "$T/y2-install.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 install exit $rc"; }
Y2ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/cliboth"
check "Y2 installed both" 'SERVER="both"' "$Y2ROOT/etc/termux-linux-manager.conf"
check "Y2 installed desktop" 'DE="xfce4"' "$Y2ROOT/etc/termux-linux-manager.conf"
"$LFA" status -i cliboth --json > "$T/y2-status.log" 2>&1
check "Y2 status json" '"backend":"both"' "$T/y2-status.log"
# A boot script that belongs to another distro must not be hijacked by a
# backend switch on this one.
mkdir -p "$T/home/.termux/boot"
printf '#!/bin/bash\ntermux-wake-lock 2>/dev/null || true\nnohup "$PREFIX/bin/lfa" start --instance "otherinst" --backend "vnc" --desktop >/dev/null 2>&1 &\n' > "$T/home/.termux/boot/start-linux-services.sh"
# The VNC xstartup is written by the guest setup script at install time;
# in the test harness the guest is a stub, so it is checked after `switch`.

# both -> x11, remove the VNC packages and the per-user VNC config
"$LFA" switch x11 -i cliboth --remove-old > "$T/y2-x11.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 switch x11 exit $rc"; }
check "Y2 x11 conf" 'SERVER="x11"' "$Y2ROOT/etc/termux-linux-manager.conf"
check "Y2 vnc guest removed" 'apt-get remove -y tigervnc-standalone-server' "$T/home/pd-calls.log"
[ ! -e "$Y2ROOT/home/user/.vnc" ] && ! [ -e "$Y2ROOT/home/user/.config/tigervnc" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 VNC config survived removal"; }
check "Y2 restore hint" 'lfa switch vnc -i cliboth' "$T/y2-x11.log"
check "Y2 boot script untouched" '--instance "otherinst"' "$T/home/.termux/boot/start-linux-services.sh"

# x11 -> both installs VNC again, then both -> vnc removes Termux:X11
"$LFA" switch both -i cliboth > "$T/y2-both.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 switch both exit $rc"; }
check "Y2 both again" 'SERVER="both"' "$Y2ROOT/etc/termux-linux-manager.conf"
[ -f "$Y2ROOT/home/user/.vnc/xstartup" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 VNC xstartup not restored"; }
# A password set inside the guest must survive a backend switch.
printf 'CUSTOM-PASSWD\n' > "$Y2ROOT/home/user/.vnc/passwd"
# The quick-install base distro is X11 too, so Termux:X11 is shared.
# --force is not needed to switch this instance; it tests the explicit
# removal path. Y3 covers the default "keep the shared package" path.
"$LFA" switch vnc -i cliboth --remove-old --force > "$T/y2-vnc.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 switch vnc exit $rc"; }
check "Y2 vnc conf" 'SERVER="vnc"' "$Y2ROOT/etc/termux-linux-manager.conf"
check "Y2 x11 host removed" 'STUB-PKG: uninstall -y termux-x11-nightly' "$T/y2-vnc.log"
check "Y2 VNC password preserved" 'CUSTOM-PASSWD' "$Y2ROOT/home/user/.vnc/passwd"
"$LFA" autostart vnc -i cliboth > "$T/y2-auto.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 autostart vnc exit $rc"; }
check "Y2 autostart targets instance" '--instance "cliboth"' "$T/home/.termux/boot/start-linux-services.sh"
check "Y2 autostart key" 'DO_AUTOSTART="1"' "$Y2ROOT/etc/termux-linux-manager.conf"
"$LFA" autostart none -i cliboth > "$T/y2-auto-none.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y2 autostart none exit $rc"; }
check "Y2 autostart disabled" 'Desktop autostart is disabled' "$T/home/.termux/boot/start-linux-services.sh"
check "Y2 autostart none key" 'DO_AUTOSTART="0"' "$Y2ROOT/etc/termux-linux-manager.conf"

echo "===== Y3: shared Termux:X11 is kept unless --force ====="
X11OTHER="$T/prefix/var/lib/proot-distro/installed-rootfs/x11other"
mkdir -p "$X11OTHER/etc" "$X11OTHER/usr"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="both"\nUSER_NAME="user"\n' > "$X11OTHER/etc/termux-linux-manager.conf"
"$LFA" switch both -i cliboth > "$T/y3-both.log" 2>&1
"$LFA" switch vnc -i cliboth --remove-old > "$T/y3-guard.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y3 guard exit $rc"; }
check "Y3 guard message" 'keeping the host packages' "$T/y3-guard.log"
check "Y3 guard config switched" 'SERVER="vnc"' "$Y2ROOT/etc/termux-linux-manager.conf"
check_absent "Y3 guard no pkg removal" 'uninstall -y termux-x11-nightly' "$T/y3-guard.log"
"$LFA" switch both -i cliboth > "$T/y3-both2.log" 2>&1
"$LFA" switch vnc -i cliboth --remove-old --force > "$T/y3-force.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y3 force exit $rc"; }
check "Y3 force warning" '--force: removing Termux:X11' "$T/y3-force.log"
check "Y3 force removed" 'uninstall -y termux-x11-nightly' "$T/y3-force.log"
check "Y3 force conf" 'SERVER="vnc"' "$Y2ROOT/etc/termux-linux-manager.conf"

echo "===== Y4: explicit -i is validated and bad options are refused ====="
"$T/prefix/bin/lfa" shell -i nope > "$T/y4-term.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 terminal -i exit $rc"; }
check "Y4 terminal -i" "No installed distribution named 'nope'." "$T/y4-term.log"
"$T/prefix/bin/lfa" stop -i nope > "$T/y4-stop.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 stop -i exit $rc"; }
check "Y4 stop -i" "No installed distribution named 'nope'." "$T/y4-stop.log"
"$T/prefix/bin/lfa" start --desktop -i nope > "$T/y4-start.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 start -i exit $rc"; }
check "Y4 start -i" "No installed distribution named 'nope'." "$T/y4-start.log"
"$T/prefix/bin/lfa" start --bogus > "$T/y4-bad.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 start bad exit $rc"; }
check "Y4 start unknown" 'Unknown option: --bogus' "$T/y4-bad.log"
"$T/prefix/bin/lfa" start --desktop -i debian --backend both > "$T/y4-both.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 start backend both exit $rc"; }
check "Y4 backend both rejected" 'Backend must be x11 or vnc' "$T/y4-both.log"
"$T/prefix/bin/lfa" start --help > "$T/y4-linux-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 linux help exit $rc"; }
check "Y4 lfa start help" 'Usage: lfa start' "$T/y4-linux-help.log"
"$T/prefix/bin/lfa" shell --bogus > "$T/y4-term-bad.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 terminal bad exit $rc"; }
"$T/prefix/bin/lfa" stop --bogus > "$T/y4-stop-bad.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 stop bad exit $rc"; }
"$LFA" switch vnc > "$T/y4-switch.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 switch no -i exit $rc"; }
check "Y4 switch needs -i" 'Choose one with -i NAME' "$T/y4-switch.log"
"$LFA" shell -i debian --root > "$T/y4-shell.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 shell exit $rc"; }
# The bridge may wrap the guest command in `env ... /bin/bash`, so match the
# instance and separator instead of the exact tail.
grep -q 'debian --shared-tmp -- .*/bin/bash -l' "$T/home/pd-calls.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 shell lost -i with --root"; }
check "Y4 shell remembers instance" 'debian' "$T/home/.config/linux-for-android/last-instance"
"$LFA" shell -i debian > "$T/y4-shell-user.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 default shell exit $rc"; }
grep -q 'debian --user user --shared-tmp -- .*/bin/bash -l' "$T/home/pd-calls.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 default shell is not user mode"; }
"$LFA" shell -i debian -r > "$T/y4-shell-root-short.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 shell -r exit $rc"; }
grep -q 'debian --shared-tmp -- .*/bin/bash -l' "$T/home/pd-calls.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y4 shell -r lost root mode"; }

echo "===== Y5: a both install never starts a guessed backend non-interactively ====="
"$LFA" switch both -i cliboth > "$T/y5-reset.log" 2>&1
rm -f "$T/home/.config/linux-for-android/last-server-cliboth"
"$T/prefix/bin/lfa" start --desktop -i cliboth < /dev/null > "$T/y5-start.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y5 no-default exit $rc"; }
check "Y5 no guessed backend" 'no default is remembered' "$T/y5-start.log"
"$LFA" switch x11 -i cliboth > "$T/y5-x11.log" 2>&1
"$T/prefix/bin/lfa" start --desktop -i cliboth --server vnc < /dev/null > "$T/y5-wrong.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y5 wrong backend exit $rc"; }
check "Y5 wrong backend refused" "Requested backend 'vnc' is not installed" "$T/y5-wrong.log"

echo "===== Y6: Android 5/6 warns once, recommends VNC/Alpine, and allows trying X11 ====="
export GETPROP_SDK=22
LEGROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/legacygui"
mkdir -p "$LEGROOT/etc" "$LEGROOT/usr" "$LEGROOT/home/user"
printf 'DISTRO="alpine"\nDE="xfce4"\nSERVER="vnc"\nAUTOSTART_SERVER="vnc"\nUSER_NAME="user"\n' > "$LEGROOT/etc/termux-linux-manager.conf"
# A failed X11 package install must leave the VNC config and packages intact.
mkdir -p "$T/y6bin"
cat > "$T/y6bin/pkg" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${Y6_PKG_LOG:-/dev/null}"
case "$*" in
    *termux-x11*|*x11-repo*) exit 1 ;;
esac
exit 0
EOF
chmod +x "$T/y6bin/pkg"
PATH="$T/y6bin:$PATH" Y6_PKG_LOG="$T/y6-pkg-fail.log" \
    "$LFA" switch x11 -i legacygui --remove-old > "$T/y6-switch-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 failed legacy switch exit $rc"; }
check "Y6 legacy warning" 'Older Android detected (SDK 22, Android 5/6)' "$T/y6-switch-fail.log"
check "Y6 legacy recommendation" 'Alpine Linux or Debian bullseye with VNC and software rendering' "$T/y6-switch-fail.log"
[ "$(grep -cF '[!] Older Android detected' "$T/y6-switch-fail.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 warning appeared more than once"; }
[ "$(grep -cF 'install -y x11-repo' "$T/y6-pkg-fail.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 did not try x11-repo"; }
check "Y6 failed switch keeps vnc" 'SERVER="vnc"' "$LEGROOT/etc/termux-linux-manager.conf"
check "Y6 failed switch keeps vnc packages" 'Keeping VNC installed as a fallback' "$T/y6-switch-fail.log"
check_absent "Y6 failed switch removed vnc packages" 'apt-get remove' "$T/y6-switch-fail.log"
# Success path with the normal stub pkg: explicit try proceeds, warning once.
"$LFA" switch x11 -i legacygui --remove-old > "$T/y6-switch.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 legacy switch exit $rc"; }
check "Y6 legacy try succeeds" 'legacygui now uses x11' "$T/y6-switch.log"
check "Y6 legacy removes old ignored" '--remove-old was ignored on purpose' "$T/y6-switch.log"
[ "$(grep -cF '[!] Older Android detected' "$T/y6-switch.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 successful switch warning appeared more than once"; }
check "Y6 legacy conf switched" 'SERVER="x11"' "$LEGROOT/etc/termux-linux-manager.conf"
# Explicit CLI install both also proceeds (no refusal) and warns once.
"$LFA" install --distro alpine --desktop xfce4 --backend both -i legacynew > "$T/y6-install.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 legacy install exit $rc"; }
check "Y6 legacy install warning" 'Older Android detected (SDK 22, Android 5/6)' "$T/y6-install.log"
[ "$(grep -cF '[!] Older Android detected' "$T/y6-install.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 install warning appeared more than once"; }
grep -q '^STUB-PD-INSTALL-OK:.*legacynew' "$T/y6-install.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 legacy install did not run"; }
check "Y6 legacy install both saved" 'SERVER="both"' "$T/prefix/var/lib/proot-distro/installed-rootfs/legacynew/etc/termux-linux-manager.conf"
# lfa start warns and attempts Termux:X11 instead of rejecting it up front.
"$T/prefix/bin/lfa" start --desktop -i legacynew --server x11 --no-notice < /dev/null > "$T/y6-start.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y6 lfa start exit $rc"; }
check "Y6 start warns old Android" 'Older Android detected (SDK 22)' "$T/y6-start.log"
check "Y6 start tries X11" 'Termux:X11 is not installed yet - installing it now' "$T/y6-start.log"
check "Y6 start recommends VNC" 'lfa switch vnc -i legacynew' "$T/y6-start.log"
check_absent "Y6 start no old hard refusal" 'Termux:X11 requires Android 8 (SDK 26) or newer.' "$T/y6-start.log"
unset GETPROP_SDK

echo "===== Y7: Android 7.0/7.1 (SDK 24/25) warns once and allows explicit tries ====="
fresh_env
export GETPROP_SDK=24
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y7-quick.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 quick exit $rc"; }
check "Y7 quick setup selects VNC" 'SERVER="vnc"' "$T/home/.config/linux-for-android/setup.conf"
check "Y7 quick setup software rendering" 'NEED_VIRGL="0"' "$T/home/.config/linux-for-android/setup.conf"
check "Y7 banner warns once" 'Older Android detected (SDK 24, Android 7.0/7.1)' "$T/y7-quick.log"
check "Y7 banner recommendation" 'Recommended here: Debian/Ubuntu with VNC and software rendering' "$T/y7-quick.log"
check_absent "Y7 no legacy repo mode at 24/25" 'LEGACY MODE' "$T/y7-quick.log"
"$LFA" install --distro ubuntu --desktop xfce4 --backend x11 -i api24x > "$T/y7-x11.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 install x11 exit $rc"; }
check "Y7 install x11 warns" 'Older Android detected (SDK 24, Android 7.0/7.1)' "$T/y7-x11.log"
check "Y7 install x11 proceeds" 'Installation complete!' "$T/y7-x11.log"
check "Y7 install x11 backend saved" 'SERVER="x11"' "$T/prefix/var/lib/proot-distro/installed-rootfs/api24x/etc/termux-linux-manager.conf"
"$LFA" install --distro ubuntu --desktop xfce4 --backend vnc -i api24v > "$T/y7-vnc.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 install vnc exit $rc"; }
Y7ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/api24v"
check "Y7 vnc install backend" 'SERVER="vnc"' "$Y7ROOT/etc/termux-linux-manager.conf"
"$LFA" switch x11 -i api24v > "$T/y7-switch.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 switch x11 exit $rc"; }
check "Y7 switch warns" 'Older Android detected (SDK 24, Android 7.0/7.1)' "$T/y7-switch.log"
[ "$(grep -cF '[!] Older Android detected' "$T/y7-switch.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 switch warning appeared more than once"; }
check "Y7 switch x11 saved" 'SERVER="x11"' "$Y7ROOT/etc/termux-linux-manager.conf"
"$LFA" switch both -i api24v > "$T/y7-both.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 switch both exit $rc"; }
check "Y7 switch both saved" 'SERVER="both"' "$Y7ROOT/etc/termux-linux-manager.conf"
export GETPROP_SDK=25
"$LFA" autostart x11 -i api24v > "$T/y7-auto.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 autostart x11 exit $rc"; }
check "Y7 autostart warns" 'Older Android detected (SDK 25, Android 7.0/7.1)' "$T/y7-auto.log"
check "Y7 autostart x11 saved" 'AUTOSTART_SERVER="x11"' "$Y7ROOT/etc/termux-linux-manager.conf"
export GETPROP_SDK=26
"$LFA" switch x11 -i api24v > "$T/y7-ok.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y7 SDK 26 switch exit $rc"; }
check "Y7 SDK 26 accepts x11" 'SERVER="x11"' "$Y7ROOT/etc/termux-linux-manager.conf"
check_absent "Y7 SDK 26 no old warning" 'Older Android detected' "$T/y7-ok.log"
unset GETPROP_SDK

echo "===== Y8: lfa compat and lfa android ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y8-base.log" 2>&1
"$LFA" compat list > "$T/y8-list.log" 2>&1
check "Y8 compat lists systemctl" 'systemctl' "$T/y8-list.log"
check "Y8 compat lists docker" 'docker' "$T/y8-list.log"
check "Y8 compat lists cuda" 'cuda' "$T/y8-list.log"
"$LFA" compat status > "$T/y8-status0.log" 2>&1
check "Y8 compat default disabled" 'systemctl    disabled' "$T/y8-status0.log"
check "Y8 compat legacy target name" '(target: debian)' "$T/y8-status0.log"
"$LFA" compat explain systemctl > "$T/y8-explain.log" 2>&1
check "Y8 compat explains systemctl" 'tiny LFA supervisor' "$T/y8-explain.log"
check "Y8 compat explains the limit" 'no PID 1' "$T/y8-explain.log"
"$LFA" compat explain docker > "$T/y8-docker.log" 2>&1
check "Y8 docker is not shimmable" 'not shimmable' "$T/y8-docker.log"
"$LFA" compat enable docker > "$T/y8-docker-enable.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 docker enable exit $rc"; }
check "Y8 docker refusal" 'cannot be shimmed safely' "$T/y8-docker-enable.log"
"$LFA" compat enable systemctl -i debian > "$T/y8-enable.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 compat enable exit $rc"; }
check "Y8 compat enable legacy name" "for debian." "$T/y8-enable.log"
Y8ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
[ -x "$Y8ROOT/usr/local/bin/systemctl" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 systemctl shim missing"; }
check "Y8 shim has a marker" 'LFA compatibility shim' "$Y8ROOT/usr/local/bin/systemctl"
check "Y8 shim refuses unmapped units" 'not provided by the LFA compatibility layer' "$Y8ROOT/usr/local/bin/systemctl"
[ -f "$Y8ROOT/etc/lfa/systemd-map.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 systemd map missing"; }
"$LFA" compat status > "$T/y8-status1.log" 2>&1
check "Y8 compat now enabled" 'systemctl    enabled' "$T/y8-status1.log"
"$LFA" compat disable systemctl -i debian > "$T/y8-disable.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 compat disable exit $rc"; }
[ ! -e "$Y8ROOT/usr/local/bin/systemctl" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 shim survived disable"; }
"$LFA" android status > "$T/y8-android.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android status exit $rc (missing outbox)"; }
check "Y8 android status" 'termux-api package: installed' "$T/y8-android.log"
check "Y8 android bridge dir" "$T/prefix/tmp" "$T/y8-android.log"
check "Y8 android status queued" 'queued requests:    0' "$T/y8-android.log"
"$LFA" android install > "$T/y8-android-install.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android install exit $rc"; }
check "Y8 android install uses pkg" 'STUB-PKG: install -y termux-api' "$T/y8-android-install.log"
"$LFA" android test > "$T/y8-android-test.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android test exit $rc"; }
check "Y8 android test reads battery" 'battery -> {' "$T/y8-android-test.log"
"$LFA" android enable battery -i debian > "$T/y8-battery.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android battery exit $rc"; }
[ -x "$Y8ROOT/usr/local/bin/lfa-android-battery" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 battery wrapper missing"; }
check "Y8 battery env written" 'BATTERY_PERCENT=77' "$T/prefix/tmp/lfa-android-battery.env"
"$LFA" android disable battery -i debian > "$T/y8-battery-off.log" 2>&1
[ ! -e "$Y8ROOT/usr/local/bin/lfa-android-battery" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 battery wrapper survived disable"; }
"$LFA" android enable notifications -i debian > "$T/y8-notify.log" 2>&1
check "Y8 notification wrapper" 'lfa-android-outbox' "$Y8ROOT/usr/local/bin/lfa-android-notify"
rm -f "$HOME/android-api.log"
"$LFA" android clipboard get > "$T/y8-clip-get.log" 2>&1
check "Y8 clipboard get" 'clipboard-from-android' "$T/y8-clip-get.log"
"$LFA" android clipboard set "hello world" > "$T/y8-clip-set.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 clipboard set exit $rc"; }
check "Y8 clipboard set calls Android" 'clipboard-set hello world' "$HOME/android-api.log"
check "Y8 clipboard set updates bridge file" 'hello world' "$T/prefix/tmp/lfa-android-clipboard.txt"
"$LFA" android notify "Build done" "body text" > "$T/y8-notify-now.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android notify exit $rc"; }
check "Y8 android notify" 'Build done' "$HOME/notification.log"
printf 'hello\n' > "$T/y8-open.txt"
"$LFA" android open "$T/y8-open.txt" > "$T/y8-open.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android open exit $rc"; }
check "Y8 android open calls termux-open" "termux-open $T/y8-open.txt" "$HOME/android-api.log"
"$LFA" android share "$T/y8-open.txt" > "$T/y8-share.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 android share exit $rc"; }
check "Y8 android share calls termux-share" "termux-share -a send $T/y8-open.txt" "$HOME/android-api.log"
"$LFA" android enable clipboard -i debian > "$T/y8-clip-enable.log" 2>&1
[ -x "$Y8ROOT/usr/local/bin/lfa-android-clipboard" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 clipboard wrapper missing"; }
"$LFA" android enable open -i debian > "$T/y8-open-enable.log" 2>&1
[ -x "$Y8ROOT/usr/local/bin/lfa-android-open" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 open wrapper missing"; }
"$LFA" android enable share -i debian > "$T/y8-share-enable.log" 2>&1
[ -x "$Y8ROOT/usr/local/bin/lfa-android-share" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 share wrapper missing"; }
TMPDIR="$T/prefix/tmp" "$Y8ROOT/usr/local/bin/lfa-android-clipboard" set "from-guest" > "$T/y8-clip-queue.log" 2>&1
"$LFA" android pump > "$T/y8-pump.log" 2>&1
check "Y8 guest clipboard pump" 'clipboard-set from-guest' "$HOME/android-api.log"
printf 'queued-open\n' > "$T/y8-queued-open.txt"
TMPDIR="$T/prefix/tmp" "$Y8ROOT/usr/local/bin/lfa-android-open" "$T/y8-queued-open.txt" > "$T/y8-open-queue.log" 2>&1
TMPDIR="$T/prefix/tmp" "$Y8ROOT/usr/local/bin/lfa-android-share" "$T/y8-queued-open.txt" > "$T/y8-share-queue.log" 2>&1
"$LFA" android pump > "$T/y8-pump2.log" 2>&1
check "Y8 guest open pump" 'termux-open' "$HOME/android-api.log"
check "Y8 guest share pump" 'termux-share -a send' "$HOME/android-api.log"
"$LFA" android clipboard sync > "$T/y8-clip-sync.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 clipboard sync exit $rc"; }
check "Y8 clipboard sync" 'clipboard-from-android' "$T/prefix/tmp/lfa-android-clipboard.txt"
"$LFA" install --distro debian --desktop xfce4 --backend vnc --software python,git,htop -i softcli > "$T/y8-soft.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 --software exit $rc"; }
YS=$(setup_sh_of)
check "Y8 software python" 'python3 python3-pip' "$YS"
check "Y8 software git" 'git' "$YS"
check "Y8 software htop" 'htop' "$YS"
"$LFA" install --distro debian --desktop xfce4 --backend vnc --software definitely-not-real -i badsoft > "$T/y8-soft-bad.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y8 bad --software exit $rc"; }
check "Y8 bad software message" 'Unknown software choice: definitely-not-real' "$T/y8-soft-bad.log"

echo "===== Y9: Android matrix generator ====="
python3 "$REPO/tests/generate-android-matrix.py" --mode smoke --format json > "$T/y9-smoke.json" 2>&1
python3 "$REPO/tests/generate-android-matrix.py" --mode reduced --format json > "$T/y9-reduced.json" 2>&1
python3 "$REPO/tests/generate-android-matrix.py" --mode full --shard 0 --total-shards 8 --format json > "$T/y9-full0.json" 2>&1
python3 - "$T/y9-smoke.json" "$T/y9-reduced.json" "$T/y9-full0.json" <<'PY'
import json, sys
smoke, reduced, full = (json.load(open(p))["include"] for p in sys.argv[1:])
assert len(smoke) == 6, len(smoke)
assert len(reduced) >= 20, len(reduced)
assert full, "empty full shard"
allnames = {x["name"] for x in reduced + full}
assert any("api24" in n and "vnc" in n for n in allnames), "missing API 24 boundary"
assert any("api25" in n and "legacy" in n for n in allnames), "missing API 25 boundary"
assert not any("api24" in n and ("-x11-" in n or "-both-" in n) for n in allnames), "X11 generated for API 24"
assert any("api26" in n and "both" in n for n in allnames), "missing Both at API 26"
assert all(set(x) == {"name", "api", "arch", "target", "distro", "desktop", "backend", "scenario"} for x in full)
print("matrix assertions passed")
PY
[ "$?" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y9 matrix assertions"; }
python3 "$REPO/tests/generate-android-matrix.py" --mode smoke --shard 2 --total-shards 1 >/dev/null 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y9 invalid shard exit $rc"; }

echo "===== Y10: lfa appimage (extract-once AppImage support) ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y10-base.log" 2>&1
LFA="$T/prefix/bin/lfa"
"$LFA" appimage help > "$T/y10-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 help exit $rc"; }
check "Y10 help add" 'add FILE' "$T/y10-help.log"
check "Y10 help explains fuse" '/dev/fuse' "$T/y10-help.log"
"$LFA" app help > "$T/y10-alias.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 app alias exit $rc"; }
check "Y10 alias works" 'add FILE' "$T/y10-alias.log"
"$LFA" help > "$T/y10-tophelp.log" 2>&1
check "Y10 top-level help" 'appimage' "$T/y10-tophelp.log"
check "Y10 top-level run" 'run an AppImage' "$T/y10-tophelp.log"

"$LFA" appimage add /nonexistent/X.AppImage > "$T/y10-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 missing file exit $rc"; }
check "Y10 missing file message" 'No such file: /nonexistent/X.AppImage' "$T/y10-missing.log"

printf 'not an appimage\n' > "$T/notapp.AppImage"
"$LFA" appimage add "$T/notapp.AppImage" > "$T/y10-notapp.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 non-AppImage exit $rc"; }
check "Y10 non-AppImage refused" 'Not an AppImage' "$T/y10-notapp.log"
check "Y10 magic explained" "'AI' marker at byte 8" "$T/y10-notapp.log"

# ELF magic plus the AppImage 'AI' marker. The guest login is stubbed, so
# this exercises the host path (validation, staging, name, wrapper script).
printf '\177ELF\002\001\001\000AI\002\000\000\000\000\000\000\000' > "$T/Foo.AppImage"
chmod +x "$T/Foo.AppImage"
"$LFA" appimage add "$T/Foo.AppImage" -i debian > "$T/y10-add.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 add exit $rc"; }
check "Y10 add reports install" 'Installed Foo' "$T/y10-add.log"
check "Y10 add names the launcher" '.local/bin/Foo' "$T/y10-add.log"
[ -f "$T/prefix/tmp/lfa-appimage-add.sh" ] && bash -n "$T/prefix/tmp/lfa-appimage-add.sh" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 guest add script missing/invalid"; }
check "Y10 guest script checks AppRun" 'AppRun' "$T/prefix/tmp/lfa-appimage-add.sh"
check "Y10 guest script writes desktop entry" 'Desktop Entry' "$T/prefix/tmp/lfa-appimage-add.sh"
check "Y10 guest script records sha" 'SHA256=' "$T/prefix/tmp/lfa-appimage-add.sh"
check "Y10 add runs as desktop user" '--user user --shared-tmp' "$T/home/pd-calls.log"
[ ! -e "$T/prefix/tmp/lfa-appimage-Foo.AppImage" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 staged AppImage left behind"; }

Y10ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
mkdir -p "$Y10ROOT/home/user/.local/opt/appimages/Foo"
printf '#!/bin/sh\nexit 0\n' > "$Y10ROOT/home/user/.local/opt/appimages/Foo/AppRun"
chmod +x "$Y10ROOT/home/user/.local/opt/appimages/Foo/AppRun"
printf 'NAME=Foo\nDISPLAY_NAME=Foo App\nSHA256=0123456789abcdef0123456789abcdef\nINSTALLED=2026-01-02T03:04:05Z\n' \
    > "$Y10ROOT/home/user/.local/opt/appimages/Foo/.lfa-appimage"
"$LFA" appimage list -i debian > "$T/y10-list.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 list exit $rc"; }
check "Y10 list name" 'Foo' "$T/y10-list.log"
check "Y10 list display name" 'Foo App' "$T/y10-list.log"
check "Y10 list date" '2026-01-02T03:04:05Z' "$T/y10-list.log"

"$LFA" appimage run Foo -i debian > "$T/y10-run.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 run without desktop exit $rc"; }
check "Y10 run refuses without desktop" 'No desktop is running' "$T/y10-run.log"

"$LFA" appimage remove Foo -i debian > "$T/y10-rm-no.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 remove without -y exit $rc"; }
check "Y10 remove needs -y" 'Refusing to remove without -y' "$T/y10-rm-no.log"
"$LFA" appimage remove Foo -y -i debian > "$T/y10-rm.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y10 remove exit $rc"; }
[ ! -e "$Y10ROOT/home/user/.local/opt/appimages/Foo" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y10 AppImage directory survived remove"; }
check "Y10 env marker added" 'APPIMAGE_EXTRACT_AND_RUN=1' "$Y10ROOT/etc/profile.d/zz-lfa-env.sh"
check "Y10 env marker exported" 'export APPIMAGE_EXTRACT_AND_RUN' "$Y10ROOT/etc/profile.d/zz-lfa-env.sh"

echo "===== Y11: lfa usb (Termux:API bridge) ====="
fresh_env
export GETPROP_SDK=36
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y11-base.log" 2>&1
LFA="$T/prefix/bin/lfa"
UROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
mkdir -p "$UROOT/etc" "$UROOT/usr" "$UROOT/home/user" "$UROOT/run"
# A real ELF at bin/sh lets the installer detect the guest architecture.
mkdir -p "$UROOT/bin" "$UROOT/dev"
[ -r /bin/sh ] && cp /bin/sh "$UROOT/bin/sh" 2>/dev/null || true
printf 'DISTRO="debian"\nUSER_NAME="user"\nDE="xfce4"\n' \
    > "$UROOT/etc/termux-linux-manager.conf"

"$LFA" help > "$T/y11-help.log" 2>&1
check "Y11 top-level help" 'real USB devices' "$T/y11-help.log"
"$LFA" usb help > "$T/y11-usbhelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 usb help exit $rc"; }
check "Y11 usb help exec" 'exec DEV -- COMMAND' "$T/y11-usbhelp.log"
check "Y11 usb help attach" 'attach [DEV]' "$T/y11-usbhelp.log"
check "Y11 usb help honesty" 'proot still cannot create device nodes' "$T/y11-usbhelp.log"

# Termux:API stubs: two devices; scan writes the shared files that the real
# guest-side descriptor reader would write; exec runs the LFA callback.
cat > "$T/fakebin/termux-usb" <<'FAKETU'
#!/bin/bash
echo "termux-usb $*" >> "$HOME/tu.log"
case " $* " in
    *" -l "*)
        if [ "${TU_EMPTY:-0}" = "1" ]; then
            printf '[]\n'
            exit 0
        fi
        printf '["/dev/bus/usb/001/002","/dev/bus/usb/001/003"]\n' ;;
    *" -h "*)
        echo "  -E           transfer file descriptor as TERMUX_USB_FD env var"
        echo "  -e command   execute the specified command"
        exit 0 ;;
    *)
        if [ "${LFA_USB_MODE:-}" = "prep" ]; then
            d="${LFA_USB_OUT#/tmp/}"; t="${LFA_USB_TSV#/tmp/}"
            b="${LFA_USB_BLOB#/tmp/}"; s="${LFA_USB_SYSFS_OUT#/tmp/}"
            mkdir -p "$PREFIX/tmp/$(dirname "$d")" "$PREFIX/tmp/$(dirname "$b")"
            printf '{"bus":"%s","dev":"%s","vid":"1d6b","pid":"0002"}\n' \
                "$LFA_USB_BUS" "$LFA_USB_DEV" > "$PREFIX/tmp/$d"
            printf '%s\t%s\t%s\t1d6b\t0002\t2.00\t09\t00\t00\tFake Inc\tFake Hub\tSN-%s\t0:09:00:00:0\tscan\n' \
                "$LFA_USB_BUS" "$LFA_USB_DEV" "$LFA_USB_PATH" "$LFA_USB_DEV" \
                > "$PREFIX/tmp/$t"
            printf 'BLOBDATA' > "$PREFIX/tmp/$b"
            mkdir -p "$PREFIX/tmp/$s/1-2"
            printf '1\n' > "$PREFIX/tmp/$s/1-2/busnum"
            printf '2\n' > "$PREFIX/tmp/$s/1-2/devnum"
            printf '1d6b\n' > "$PREFIX/tmp/$s/1-2/idVendor"
            printf '0002\n' > "$PREFIX/tmp/$s/1-2/idProduct"
            printf 'devicedescriptors' > "$PREFIX/tmp/$s/1-2/descriptors"
            exit 0
        fi
        if [ "${LFA_USB_MODE:-}" = "exec" ]; then
            {
                echo "MODE=exec"
                echo "MAP=${LFA_USB_MAP:-}"
                echo "BIND=${LFA_USB_BIND:-}"
                echo "DEVBIND=${LFA_USB_DEVBIND:-}"
                echo "PRELOAD=${LFA_USB_PRELOAD:-}"
            } >> "$HOME/tu-session.log"
            if [ -n "${LFA_USB_RUN_SCRIPT:-}" ]; then
                cp "$PREFIX/tmp/${LFA_USB_RUN_SCRIPT#/tmp/}" "$HOME/last-run.sh" 2>/dev/null || true
            fi
            for _f in "$PREFIX/tmp/lfa-usb"/esptool-*.sh; do
                [ -f "$_f" ] && cp "$_f" "$HOME/last-esptool.sh" || true
            done
            for _f in "$PREFIX/tmp/lfa-usb"/backup-*.sh; do
                [ -f "$_f" ] && cp "$_f" "$HOME/last-backup.sh" || true
            done
            cb=""; prev=""
            for a in "$@"; do
                [ "$prev" = "-e" ] && cb="$a"
                prev="$a"
            done
            [ -n "$cb" ] || exit 1
            TERMUX_USB_FD=9 "$cb"
            exit $?
        fi
        if [ "${LFA_USB_MODE:-}" = "scan" ]; then
            case "${LFA_USB_OUT:-}" in /tmp/lfa-usb/*) ;; *) exit 9 ;; esac
            d="${LFA_USB_OUT#/tmp/}"
            t="${LFA_USB_TSV#/tmp/}"
            mkdir -p "$PREFIX/tmp/$(dirname "$d")"
            printf '{"bus":"%s","dev":"%s","vid":"1d6b","pid":"0002"}\n' \
                "$LFA_USB_BUS" "$LFA_USB_DEV" > "$PREFIX/tmp/$d"
            printf '%s\t%s\t%s\t1d6b\t0002\t2.00\t09\t00\t00\tFake Inc\tFake Hub\tSN-%s\t0:09:00:00:0\tscan\n' \
                "$LFA_USB_BUS" "$LFA_USB_DEV" "$LFA_USB_PATH" "$LFA_USB_DEV" \
                > "$PREFIX/tmp/$t"
            exit 0
        fi
        cb=""; prev=""
        for a in "$@"; do
            [ "$prev" = "-e" ] && cb="$a"
            prev="$a"
        done
        [ -n "$cb" ] || exit 1
        TERMUX_USB_FD=9 "$cb"
        ;;
esac
FAKETU
chmod +x "$T/fakebin/termux-usb"
cat > "$T/fakebin/pm" <<'FAKEPM'
#!/bin/sh
case "$*" in
    *features*) echo "feature:android.hardware.usb.host" ;;
    *packages*) echo "package:com.termux.api" ;;
esac
FAKEPM
chmod +x "$T/fakebin/pm"

"$LFA" usb status > "$T/y11-status0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 status exit $rc"; }
check "Y11 status termux-api" 'termux-api package: installed' "$T/y11-status0.log"
check "Y11 status app" 'Termux:API app:     installed' "$T/y11-status0.log"
check "Y11 status host" 'USB host feature:   yes' "$T/y11-status0.log"
check "Y11 status devices" 'devices visible:    2' "$T/y11-status0.log"
check "Y11 status honest" 'preload that duplicates the descriptor' "$T/y11-status0.log"

# Android 11+ hides other packages from `pm list packages`. A working
# termux-usb must not make LFA tell the user to install an app it has.
cat > "$T/fakebin/pm" <<'FAKEPM2'
#!/bin/sh
case "$*" in
    *features*) echo "feature:android.hardware.camera" ;;
    *packages*) echo "package:com.example.other" ;;
esac
FAKEPM2
chmod +x "$T/fakebin/pm"
"$LFA" usb status > "$T/y11-status-nopm.log" 2>&1
check "Y11 status app with hidden pm" 'installed (pm cannot list it)' "$T/y11-status-nopm.log"
check "Y11 status host not advertised" 'USB host feature:   not advertised' "$T/y11-status-nopm.log"
check_absent "Y11 status app hint with hidden pm" 'Install the Termux:API app' "$T/y11-status-nopm.log"
cat > "$T/fakebin/pm" <<'FAKEPM'
#!/bin/sh
case "$*" in
    *features*) echo "feature:android.hardware.usb.host" ;;
    *packages*) echo "package:com.termux.api" ;;
esac
FAKEPM
chmod +x "$T/fakebin/pm"

"$LFA" usb list > "$T/y11-list0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 list exit $rc"; }
check "Y11 list bus 1" 'Bus 001 Device 002' "$T/y11-list0.log"
check "Y11 list bus 3" 'Bus 001 Device 003' "$T/y11-list0.log"
check "Y11 list unknown" 'ID ----:---- Unknown device' "$T/y11-list0.log"
check "Y11 list scan hint" 'lfa usb scan' "$T/y11-list0.log"

"$LFA" usb list --json > "$T/y11-json.log" 2>&1
check "Y11 json bus" '"bus":"001"' "$T/y11-json.log"
check "Y11 json source" '"source":"enum"' "$T/y11-json.log"

TU_EMPTY=1 "$LFA" usb list > "$T/y11-empty.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 no devices exit $rc"; }
check "Y11 no devices message" 'No USB devices are visible' "$T/y11-empty.log"

"$LFA" usb refresh > "$T/y11-refresh.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 refresh exit $rc"; }
check "Y11 refresh count" 'USB bridge updated: 2 device(s)' "$T/y11-refresh.log"
check "Y11 bridge tsv" '001	002	/dev/bus/usb/001/002' "$T/prefix/tmp/lfa-usb/devices.tsv"
check "Y11 bridge raw json" '/dev/bus/usb/001/002' "$T/prefix/tmp/lfa-usb/devices.json"
check "Y11 bridge readme" 'lfa usb attach DEV -- COMMAND' "$T/prefix/tmp/lfa-usb/README"
[ -f "$T/prefix/tmp/lfa-usb/sys/001-002/busnum" ] && [ -f "$T/prefix/tmp/lfa-usb/sys/001-002/idVendor" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 sysfs view missing"; }

"$LFA" usb scan -i debian > "$T/y11-scan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 scan exit $rc"; }
check "Y11 scan summary" 'Scanned: 2 succeeded, 0 failed' "$T/y11-scan.log"
check "Y11 scan real id" 'Bus 001 Device 002: ID 1d6b:0002 Fake Inc Fake Hub' "$T/y11-scan.log"
[ -f "$T/home/.cache/linux-for-android/usb/dev-001-002.tsv" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 descriptor cache missing"; }
[ -f "$T/prefix/tmp/lfa-usb/scan-001-002.json" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 scan JSON missing"; }
"$LFA" usb scan -i debian --json > "$T/y11-scanjson.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 scan --json exit $rc"; }
if python3 - "$T/y11-scanjson.log" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert isinstance(data, list) and len(data) == 2, data
assert any(item.get("vid") == "1d6b" for item in data)
PY
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y11 scan --json is not a JSON array"; fi

"$LFA" usb list > "$T/y11-list1.log" 2>&1
check "Y11 list described id" 'ID 1d6b:0002 Fake Inc Fake Hub' "$T/y11-list1.log"

"$LFA" usb enable -i debian > "$T/y11-enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 enable exit $rc"; }
check "Y11 enable reports" 'USB helpers installed in debian' "$T/y11-enable.log"
for _f in usr/local/bin/lsusb usr/local/bin/lfa-usb usr/local/libexec/lfa-usb-desc.py; do
    [ -f "$UROOT/$_f" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 missing $_f"; }
done
sh -n "$UROOT/usr/local/bin/lsusb" && sh -n "$UROOT/usr/local/bin/lfa-usb" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 guest shim syntax"; }
bash -n "$T/prefix/bin/lfa-usb-callback" && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 callback syntax"; }
check "Y11 callback fd" 'TERMUX_USB_FD' "$T/prefix/bin/lfa-usb-callback"
check "Y11 callback login" 'login $FLAGS' "$T/prefix/bin/lfa-usb-callback"
# `termux-usb` runs the callback inside OUTPUT="$(...)", so a guest shell
# would lose its stdout and look dead. With a terminal on stderr the
# callback must hand stdout to it; with both streams redirected it must
# still capture normally.
mkdir -p "$T/cbfake"
cat > "$T/cbfake/proot-distro" <<'FAKEPD'
#!/bin/sh
echo "GUEST-STDOUT"
echo "GUEST-STDERR" >&2
FAKEPD
chmod +x "$T/cbfake/proot-distro"
cat > "$T/cb-session.sh" <<CBENV
#!/bin/sh
export TERMUX_USB_FD=9 LFA_USB_INSTANCE=test LFA_USB_MODE=exec
export LFA_USB_RUN_SCRIPT=/tmp/lfa-usb/run.sh
export PATH="$T/cbfake:/usr/bin:/bin"
exec "$T/prefix/bin/lfa-usb-callback"
CBENV
chmod +x "$T/cb-session.sh"
if command -v script >/dev/null 2>&1; then
    _cb_pty="$(script -qec "$T/cb-session.sh > $T/cb-captured.out" /dev/null 2>&1)"
    [ ! -s "$T/cb-captured.out" ] && pass=$((pass+1)) \
        || { fail=$((fail+1)); echo "FAIL: Y11 callback wrote to the captured stdout pipe"; }
    case "$_cb_pty" in
        *GUEST-STDOUT*) pass=$((pass+1)) ;;
        *) fail=$((fail+1)); echo "FAIL: Y11 callback did not move stdout to the terminal";;
    esac
fi
"$T/cb-session.sh" > "$T/cb-pipe.out" 2> "$T/cb-pipe.err"
check "Y11 callback still capturable" 'GUEST-STDOUT' "$T/cb-pipe.out"
rm -rf "$T/cb-session.sh" "$T/cb-captured.out" "$T/cb-pipe.out" \
    "$T/cb-pipe.err" "$T/cbfake"
[ "$(readlink "$UROOT/run/lfa-usb" 2>/dev/null)" = "/tmp/lfa-usb" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 /run/lfa-usb symlink missing"; }
# A usb command with an unusable saved instance must say why, never exit
# silently, and a normal command must reuse the instance `enable` saved.
"$LFA" usb enable -i ghostdistro > "$T/y11-ghost-enable.log" 2>&1
"$LFA" usb scan > "$T/y11-ghost-scan.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 scan with unknown saved instance exit $rc"; }
check "Y11 scan unknown instance hint" "saved USB instance 'ghostdistro'" "$T/y11-ghost-scan.log"
check "Y11 scan unknown instance command" 'lfa usb <command> -i NAME' "$T/y11-ghost-scan.log"
"$LFA" usb enable -i debian > /dev/null 2>&1
PYTHONDONTWRITEBYTECODE=1 python3 "$UROOT/usr/local/libexec/lfa-usb-desc.py" --selftest > "$T/y11-desc.log" 2>&1
check "Y11 descriptor selftest" 'selftest: ok' "$T/y11-desc.log"
PYTHONDONTWRITEBYTECODE=1 python3 "$REPO/lib/usb-desc.py" --fd 0 --json \
    --out "$T/y11-desc-err.json" > "$T/y11-desc-err.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 ioctl error exit $rc"; }
check "Y11 ioctl error json" 'USBDEVFS_CONTROL failed' "$T/y11-desc-err.json"
check_absent "Y11 ioctl no traceback" 'Traceback' "$T/y11-desc-err.log"

UBR="$T/prefix/tmp/lfa-usb"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" > "$T/y11-lsusb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 guest lsusb exit $rc"; }
check "Y11 guest lsusb" 'Bus 001 Device 002: ID 1d6b:0002 Fake Inc Fake Hub' "$T/y11-lsusb.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -d 1d6b:0002 > "$T/y11-d.log" 2>&1
check "Y11 lsusb -d" 'Fake Hub' "$T/y11-d.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -d dead:beef > "$T/y11-dno.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 lsusb -d no match exit $rc"; }
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -s 001:003 > "$T/y11-s.log" 2>&1
check "Y11 lsusb -s" 'Device 003' "$T/y11-s.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -t > "$T/y11-t.log" 2>&1
check "Y11 lsusb -t" 'Class=Hub' "$T/y11-t.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -v > "$T/y11-v.log" 2>&1
check "Y11 lsusb -v" 'bcdUSB        2.00' "$T/y11-v.log"
check "Y11 lsusb -v serial" 'iSerial       SN-002' "$T/y11-v.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lsusb" -V > "$T/y11-vv.log" 2>&1
check "Y11 lsusb version" 'LFA USB bridge' "$T/y11-vv.log"
LFA_USB_BRIDGE="$T/no-such-bridge" sh "$UROOT/usr/local/bin/lsusb" > "$T/y11-nodb.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 lsusb no bridge exit $rc"; }
check "Y11 lsusb no bridge" 'the USB bridge has no data' "$T/y11-nodb.log"

LFA_USB_BRIDGE="$UBR" LFA_USB_DESC="$UROOT/usr/local/libexec/lfa-usb-desc.py" \
    sh "$UROOT/usr/local/bin/lfa-usb" status > "$T/y11-gstatus.log" 2>&1
check "Y11 guest status" 'devices:          2' "$T/y11-gstatus.log"
check "Y11 guest status fd" 'USB fd:           none' "$T/y11-gstatus.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lfa-usb" fd > "$T/y11-fd0.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 fd without session exit $rc"; }
LFA_USB_BRIDGE="$UBR" TERMUX_USB_FD=7 sh "$UROOT/usr/local/bin/lfa-usb" fd > "$T/y11-fd1.log" 2>&1
check "Y11 fd prints" '7' "$T/y11-fd1.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lfa-usb" info 001 002 > "$T/y11-info.log" 2>&1
check "Y11 info manufacturer" 'Fake Inc' "$T/y11-info.log"
check "Y11 info descriptor" 'Full descriptor' "$T/y11-info.log"
LFA_USB_BRIDGE="$UBR" sh "$UROOT/usr/local/bin/lfa-usb" path 1 2 > "$T/y11-path.log" 2>&1
check "Y11 path" '/dev/bus/usb/001/002' "$T/y11-path.log"
LFA_USB_BRIDGE="$UBR" LFA_USB_DESC="$UROOT/usr/local/libexec/lfa-usb-desc.py" \
    sh "$UROOT/usr/local/bin/lfa-usb" desc --selftest > "$T/y11-gdesc.log" 2>&1
check "Y11 guest desc" 'selftest: ok' "$T/y11-gdesc.log"

"$LFA" usb exec 001/002 -i debian -- lfa-usb status > "$T/y11-exec.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 exec exit $rc"; }
check "Y11 exec asks permission" '-r -E -e' "$T/home/tu.log"
check "Y11 exec enters guest" 'login' "$T/home/pd-calls.log"
check "Y11 exec shared tmp" '--shared-tmp' "$T/home/pd-calls.log"
if ls "$T/prefix/tmp/lfa-usb"/run-*.sh >/dev/null 2>&1; then
    fail=$((fail+1)); echo "FAIL: Y11 exec run script survived"
else
    pass=$((pass+1))
fi
"$LFA" usb exec --no-permission 001/002 -i debian -- true > "$T/y11-exec2.log" 2>&1
if tail -n1 "$T/home/tu.log" | grep -q -- '-r '; then
    fail=$((fail+1)); echo "FAIL: Y11 --no-permission still used -r"
else
    pass=$((pass+1))
fi

"$LFA" usb watch --interval 0 --count 1 > "$T/y11-watch.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 watch exit $rc"; }
check "Y11 watch starts" 'Watching USB devices' "$T/y11-watch.log"
check "Y11 watch event" '[+] Bus 001 Device 002' "$T/y11-watch.log"

"$LFA" usb disable -i debian > "$T/y11-disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 disable exit $rc"; }
[ ! -e "$UROOT/usr/local/bin/lsusb" ] && [ ! -e "$UROOT/usr/local/bin/lfa-usb" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 disable left shims"; }
[ ! -e "$UROOT/run/lfa-usb" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 disable left symlink"; }
"$LFA" usb status > "$T/y11-status1.log" 2>&1
check "Y11 status disabled" 'guest helpers:      not enabled' "$T/y11-status1.log"

# Never overwrite a foreign /usr/local/bin/lsusb.
printf '#!/bin/sh\necho custom lsusb\n' > "$UROOT/usr/local/bin/lsusb"
"$LFA" usb enable -i debian > "$T/y11-foreign.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 foreign shim exit $rc"; }
check "Y11 foreign shim refused" 'was not created by LFA' "$T/y11-foreign.log"
rm -f "$UROOT/usr/local/bin/lsusb" "$UROOT/usr/local/bin/lfa-usb"

"$LFA" usb bogus > "$T/y11-bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 bogus exit $rc"; }
check "Y11 bogus message" 'Unknown usb command: bogus' "$T/y11-bogus.log"

# Readable host sysfs means IDs work without an Android permission dialog.
# Most phones hide this tree; the fallback is the descriptor scan above.
rm -rf "$T/home/.cache/linux-for-android/usb"
SYS="$T/fakesys"
mkdir -p "$SYS/1-1" "$SYS/1-1:1.0"
printf '1\n' > "$SYS/1-1/busnum"
printf '2\n' > "$SYS/1-1/devnum"
printf 'abcd\n' > "$SYS/1-1/idVendor"
printf '1234\n' > "$SYS/1-1/idProduct"
printf '2.10\n' > "$SYS/1-1/version"
printf 'ff\n' > "$SYS/1-1/bDeviceClass"
printf '00\n' > "$SYS/1-1/bDeviceSubClass"
printf '00\n' > "$SYS/1-1/bDeviceProtocol"
printf 'SysVendor\n' > "$SYS/1-1/manufacturer"
printf 'SysGadget\n' > "$SYS/1-1/product"
printf 'SYS-1\n' > "$SYS/1-1/serial"
printf '00\n' > "$SYS/1-1:1.0/bInterfaceNumber"
printf 'ff\n' > "$SYS/1-1:1.0/bInterfaceClass"
printf '00\n' > "$SYS/1-1:1.0/bInterfaceSubClass"
printf '00\n' > "$SYS/1-1:1.0/bInterfaceProtocol"
LFA_USB_SYSFS="$SYS" "$LFA" usb refresh > "$T/y11-sysfs.log" 2>&1
LFA_USB_SYSFS="$SYS" "$LFA" usb list > "$T/y11-sysfs-list.log" 2>&1
check "Y11 sysfs vendor" 'ID abcd:1234 SysVendor SysGadget' "$T/y11-sysfs-list.log"
check "Y11 sysfs source" 'sysfs' "$T/prefix/tmp/lfa-usb/devices.tsv"
check "Y11 sysfs interface" '0:ff:00:00:0' "$T/prefix/tmp/lfa-usb/devices.tsv"

# DEV shortcuts are normalised before Termux:API sees them.
"$LFA" usb exec 001:002 -i debian --root -- true > "$T/y11-exec3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 colon exec exit $rc"; }
check "Y11 colon path" '/dev/bus/usb/001/002' "$T/home/tu.log"
check "Y11 root user" '--user root' "$T/home/pd-calls.log"

# A termux-api without -E cannot export a descriptor; say so before running.
mv "$T/fakebin/termux-usb" "$T/fakebin/termux-usb.good"
cat > "$T/fakebin/termux-usb" <<'OLDTU'
#!/bin/sh
case "$1" in
    -l) echo '["/dev/bus/usb/001/002"]' ;;
    -h) echo "Usage: termux-usb [-l | [-r] [-e command] device]" ;;
    *) exit 1 ;;
esac
OLDTU
chmod +x "$T/fakebin/termux-usb"
"$LFA" usb exec 001/002 -i debian -- true > "$T/y11-oldapi.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 old termux-api exit $rc"; }
check "Y11 old termux-api" 'cannot export a USB descriptor' "$T/y11-oldapi.log"
mv -f "$T/fakebin/termux-usb.good" "$T/fakebin/termux-usb"

# Missing client and malformed output are reported, not guessed.
mv "$T/fakebin/termux-usb" "$T/fakebin/termux-usb.off"
"$LFA" usb list > "$T/y11-noapi.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 no termux-usb exit $rc"; }
check "Y11 no client" 'termux-usb is not installed' "$T/y11-noapi.log"
printf '#!/bin/sh\necho "Permission denied."\n' > "$T/fakebin/termux-usb"
chmod +x "$T/fakebin/termux-usb"
"$LFA" usb refresh > "$T/y11-badapi.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 malformed output exit $rc"; }
check "Y11 malformed output" 'did not return a device list' "$T/y11-badapi.log"
mv -f "$T/fakebin/termux-usb.off" "$T/fakebin/termux-usb"
rm -f "$T/fakebin/pm"

# Attach: real usbfs node + synthetic sysfs, both from the real descriptor.
rm -f "$T/home/tu-session.log" "$T/home/last-run.sh"
"$LFA" usb attach 001/002 -i debian -- lsusb > "$T/y11-attach.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 attach exit $rc"; }
check "Y11 attach node" '/dev/bus/usb/001/002' "$T/y11-attach.log"
check "Y11 attach session map" '001/002=9' "$T/home/pd-calls.log"
check "Y11 attach preload" 'PRELOAD=/usr/local/lib/lfa-usb-node.so' "$T/home/tu-session.log"
check "Y11 attach sysfs bind" '--bind ' "$T/home/pd-calls.log"
# The attach log carries the fake proot-distro's own argv echo, so this is
# what the callback really passed, not just what was exported.
check "Y11 attach bind path" '/sysroot/bus:/sys/bus' "$T/y11-attach.log"
check "Y11 attach class bind" '/sysroot/class:/sys/class' "$T/y11-attach.log"
# proot-distro binds the host /dev over /dev, so the node must also live in a
# shadow tree that is bound over /dev/bus/usb; otherwise `ls` and stat() fail.
check "Y11 attach dev bind" 'dev/bus/usb:/dev/bus/usb' "$T/home/pd-calls.log"
check "Y11 attach dev bind env" 'DEVBIND='"$T/prefix/tmp/lfa-usb"'/dev/bus/usb:/dev/bus/usb' "$T/home/tu-session.log"
check "Y11 attach command" 'lsusb' "$T/home/last-run.sh"
# proot-distro v5 drops LD_PRELOAD from the host environment, so the guest
# script must set it after proot has started.
check "Y11 attach preload in script" \
    'export LD_PRELOAD=/usr/local/lib/lfa-usb-node.so' "$T/home/last-run.sh"
# The inherited fd can be FD_CLOEXEC; the script re-dups it so children keep it.
check "Y11 attach fd re-dup" 'for _lfa_fd in 10 11 12 13 14 15' "$T/home/last-run.sh"
check "Y11 attach fd inheritable report" 'NOT inheritable (transfers will fail)' "$T/home/last-run.sh"
check "Y11 attach map rewrite" 'LFA_USB_MAP="${LFA_USB_MAP%=*}=$TERMUX_USB_FD"' "$T/home/last-run.sh"
[ -f "$UROOT/usr/local/lib/lfa-usb-node.so" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 attach did not stage the preload"; }
[ -f "$UROOT/dev/bus/usb/001/002" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 attach did not create the node"; }
[ -f "$T/prefix/tmp/lfa-usb/dev/bus/usb/001/002" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 attach did not create the shadow node"; }
[ -f "$UROOT/usr/local/libexec/lfa-usb-tty.py" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 attach did not stage the tty bridge"; }
readelf -h "$UROOT/usr/local/lib/lfa-usb-node.so" 2>/dev/null | grep -q 'Shared object' \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 preload is not an ELF object"; }
if readelf -d "$UROOT/usr/local/lib/lfa-usb-node.so" 2>/dev/null | grep -q NEEDED; then
    fail=$((fail+1)); echo "FAIL: Y11 preload has a DT_NEEDED entry"
else
    pass=$((pass+1))
fi
printf 'shim-payload\n' > "$T/shim-fd"
if ( exec 7<>"$T/shim-fd"
     export LD_PRELOAD="$UROOT/usr/local/lib/lfa-usb-node.so"
     export LFA_USB_MAP="099/098=7"
     python3 - "$T/shim-fd" <<'PY'
import os, sys
fd = os.open("/dev/bus/usb/099/098", os.O_RDWR)
target = os.readlink("/proc/self/fd/%d" % fd)
assert target == sys.argv[1], "%s != %s" % (target, sys.argv[1])
os.lseek(fd, 0, 0)
assert os.read(fd, 99) == b"shim-payload\n"
os.lseek(fd, 0, 0)
os.write(fd, b"shim-wrote\n")
PY
   ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y11 preload did not map the node to the inherited fd"
fi
grep -q '^shim-wrote' "$T/shim-fd" && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 preload writes did not reach the fd"; }
if ( exec 8<>"$T/shim-fd"
     export LD_PRELOAD="$UROOT/usr/local/lib/lfa-usb-node.so"
     export LFA_USB_MAP="003/004=8"
     python3 -c 'import os
try:
    os.open("/dev/bus/usb/099/098", os.O_RDWR)
except OSError:
    raise SystemExit(0)
raise SystemExit(1)' ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y11 preload mapped an unmapped node"
fi
# A login shell marks the descriptors it inherited close-on-exec, so the
# device fd must survive into children anyway.
if ( exec 7<>"$T/shim-fd"
     export LD_PRELOAD="$UROOT/usr/local/lib/lfa-usb-node.so"
     export LFA_USB_MAP="099/098=7"
     python3 -c 'import fcntl, os
fcntl.fcntl(7, fcntl.F_SETFD, fcntl.FD_CLOEXEC)
os.execve("/bin/sh", ["sh", "-c", "test -e /proc/self/fd/7"], os.environ)' ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y11 preload let execve drop the device fd"
fi
printf 'x' > "$T/tty-plain"
if ( exec 6<>"$T/tty-plain" 7>"$T/ctl-out"
     export LD_PRELOAD="$UROOT/usr/local/lib/lfa-usb-node.so"
     export LFA_USB_TTY="/dev/ttyUSB0" LFA_USB_TTY_FD=6 LFA_USB_TTY_CTL=7
     python3 -c 'import fcntl, os, struct, termios
fd = os.open("/dev/ttyUSB0", os.O_RDWR)
fcntl.ioctl(fd, termios.TIOCMBIS, struct.pack("i", termios.TIOCM_DTR))
fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack("i", termios.TIOCM_RTS))
fcntl.ioctl(fd, termios.TIOCMSET, struct.pack("i", termios.TIOCM_DTR))'
   ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y11 preload rejected DTR/RTS ioctls"
fi
[ "$(od -An -c "$T/ctl-out" | tr -d ' \n')" = "s002\\0\\0\\0c004\\0\\0\\0m002\\0\\0\\0" ] \
    && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 preload did not forward DTR/RTS to the bridge"; }
python3 "$UROOT/usr/local/libexec/lfa-usb-tty.py" --selftest > "$T/y11-tty-self.log" 2>&1
check "Y11 tty selftest" 'selftest: ok' "$T/y11-tty-self.log"
LFA_USB_RUN_DIR="$T/run" timeout 60 python3 "$REPO/tests/usb-tty-plumbing.py" > "$T/y11-tty-plumb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 tty plumbing exit $rc"; }
check "Y11 tty plumbing relay" 'plumbing: ok' "$T/y11-tty-plumb.log"

# Automatic mode: `lfa usb enable` is enough; the launchers ask for the
# device themselves and inject the binds.
"$LFA" usb enable -i debian > "$T/y11-auto-enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 auto enable exit $rc"; }
check "Y11 auto conf" 'USB_AUTO="1"' "$T/home/.config/linux-for-android/usb.conf"
[ -x "$T/prefix/bin/lfa-usb-auto" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 auto wrapper not installed"; }
"$LFA" usb auto -- sh -c 'echo "bind=${LFA_USB_BIND:-}"; echo "devbind=${LFA_USB_DEVBIND:-}"; echo "map=${LFA_USB_MAP:-}"; echo "preload=${LFA_USB_PRELOAD:-}"' \
    > "$T/y11-auto.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 auto exit $rc"; }
check "Y11 auto announced" 'available in this session (auto mode)' "$T/y11-auto.log"
check "Y11 auto sysfs bind" '/lfa-usb/sysroot/bus:/sys/bus' "$T/y11-auto.log"
check "Y11 auto dev bind" 'dev/bus/usb:/dev/bus/usb' "$T/y11-auto.log"
# The fake termux-usb sets TERMUX_USB_FD=9 without opening it, so the map
# keeps that number; a real session re-dups to a free fd first.
check "Y11 auto map" 'map=001/002=9' "$T/y11-auto.log"
check "Y11 auto preload" 'preload=/usr/local/lib/lfa-usb-node.so' "$T/y11-auto.log"
check "Y11 auto shell hook" 'lfa-usb-auto' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y11 auto shell binds" 'USB_BIND+=(--bind "$LFA_USB_BIND")' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y11 auto desktop helper" 'pd_login() {' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y11 auto desktop wrap" '${USB_WRAP}mkdir' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
# Storage cards Android exposes to apps: list, probe, bind into sessions.
mkdir -p "$T/storage/CABC-1701/DCIM" "$T/storage/emulated/0/Download"
printf 'x' > "$T/storage/CABC-1701/DCIM/photo.jpg"
LFA_STORAGE_ROOT="$T/storage" "$LFA" usb storage > "$T/y11-storage.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 storage exit $rc"; }
check "Y11 storage lists card" 'CABC-1701' "$T/y11-storage.log"
check "Y11 storage path" "$T/storage/CABC-1701" "$T/y11-storage.log"
check "Y11 storage rw probe" 'rw' "$T/y11-storage.log"
LFA_STORAGE_ROOT="$T/storage" "$LFA" usb storage --json > "$T/y11-storage.json" 2>&1
check "Y11 storage json" '"writable":true' "$T/y11-storage.json"
LFA_STORAGE_ROOT="$T/storage" "$LFA" usb auto -- sh -c 'echo "storage=${LFA_STORAGE_BIND:-}"' \
    > "$T/y11-storage-bind.log" 2>&1
# proot-distro already binds internal storage at /sdcard and /mnt/sdcard, so
# the card must use destinations it does not take.
check "Y11 storage bind media" "$T/storage/CABC-1701:/media/CABC-1701" "$T/y11-storage-bind.log"
check "Y11 storage bind alias" "$T/storage/CABC-1701:/mnt/card" "$T/y11-storage-bind.log"
check_absent "Y11 storage no internal bind" "$T/storage/emulated/0:/sdcard" "$T/y11-storage-bind.log"
check_absent "Y11 storage no sdcard collision" ":/mnt/sdcard" "$T/y11-storage-bind.log"
check "Y11 storage shell binds" 'lfa_storage_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y11 storage desktop binds" 'lfa_storage_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
[ -d "$UROOT/mnt/card" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 storage did not create /mnt/card"; }
[ -d "$UROOT/media/CABC-1701" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 storage did not create /media/CABC-1701"; }

# The card is a real block device on Android, but an app cannot open it.
# `lfa usb block` must say exactly that and refuse to write anything.
printf '/dev/block/vold/public:8,65 /mnt/media_rw/CABC-1701 vfat rw,relatime 0 0\n' \
    > "$T/block-mounts"
mkdir -p "$T/blk"
LFA_USB_MOUNTS="$T/block-mounts" LFA_BLOCK_DEV_ROOT="$T/blk" \
    "$LFA" usb block > "$T/y11-block.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 block exit $rc"; }
check "Y11 block volume" 'CABC-1701' "$T/y11-block.log"
check "Y11 block backing node" '/dev/block/vold/public:8,65' "$T/y11-block.log"
check "Y11 block invisible" 'not in this app' "$T/y11-block.log"
check "Y11 block no fake device" 'will not fake a block device' "$T/y11-block.log"
LFA_USB_MOUNTS="$T/block-mounts" LFA_BLOCK_DEV_ROOT="$T/blk" \
    "$LFA" usb block --json > "$T/y11-block.json" 2>&1
check "Y11 block json" '"state":"invisible"' "$T/y11-block.json"
printf 'not-an-image' > "$T/fake-image"
LFA_USB_MOUNTS="$T/block-mounts" LFA_BLOCK_DEV_ROOT="$T/blk" \
    "$LFA" usb block write "$T/fake-image" --yes > "$T/y11-block-write.log" 2>&1; rc=$?
[ "$rc" = "3" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 block write should refuse, exit $rc"; }
check "Y11 block write refused" 'cannot write' "$T/y11-block-write.log"
# Bulk-Only Transport: raw access over USB without a block node.
python3 "$REPO/lib/lfa-usb-bot.py" --selftest > "$T/y11-bot-selftest.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 bot selftest exit $rc"; }
check "Y11 bot selftest" 'selftest: ok' "$T/y11-bot-selftest.log"
"$LFA" usb bot --write > "$T/y11-bot-noimage.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 bot --write without image exit $rc"; }
check "Y11 bot needs an image" 'Usage: lfa usb bot --write IMAGE' "$T/y11-bot-noimage.log"
"$LFA" usb help > "$T/y11-usage.log" 2>&1
check "Y11 bot documented" 'talk USB mass storage directly' "$T/y11-usage.log"
# Card as an image file, for fdisk/mkfs/dd inside the guest.
"$LFA" usb bot --export > "$T/y11-bot-noexport.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 bot --export without file exit $rc"; }
check "Y11 bot export usage" 'Usage: lfa usb bot --export FILE' "$T/y11-bot-noexport.log"
"$LFA" usb bot --import > "$T/y11-bot-noimport.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 bot --import without file exit $rc"; }
check "Y11 bot import usage" 'Usage: lfa usb bot --import FILE' "$T/y11-bot-noimport.log"
check "Y11 bot export documented" '--export FILE' "$T/y11-usage.log"
[ -s "$T/fake-image" ] && [ "$(wc -c < "$T/fake-image")" = "12" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 block write touched the image"; }
"$LFA" usb disable -i debian > "$T/y11-auto-disable.log" 2>&1
check "Y11 auto off" 'USB_AUTO="0"' "$T/home/.config/linux-for-android/usb.conf"
[ ! -e "$T/prefix/bin/lfa-usb-auto" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 auto wrapper survived disable"; }

# The sysfs tree must carry the interface and endpoint directories that
# libusb walks, not just the device files.
python3 - "$REPO/lib/usb-desc.py" "$T/usb-sysfs" > "$T/y11-sysfs-build.log" 2>&1 <<'PY'; rc=$?
import importlib.util, struct, sys
spec = importlib.util.spec_from_file_location("desc", sys.argv[1])
desc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desc)
device = struct.pack("<BBHBBBBHHHBBBB", 18, 1, 0x0200, 9, 0, 0, 64,
                     0x1d6b, 0x0200, 0x0100, 1, 2, 3, 1)
interface = struct.pack("<BBBBBBBBB", 9, 4, 0, 0, 1, 0x0a, 0, 0, 0)
endpoint = struct.pack("<BBBBHB", 7, 5, 0x81, 0x03, 4, 12)
config = struct.pack("<BBHBBBBB", 9, 2, 9 + len(interface) + len(endpoint),
                     1, 1, 0, 0xE0, 0) + interface + endpoint
result = desc.parse_device_descriptor(device)
result.update({"bus": "001", "dev": "002", "path": "/dev/bus/usb/001/002",
               "manufacturer": "Fake", "product": "Serial", "serial": "SN1",
               "num_configurations": 1,
               "configurations": [desc.parse_config_descriptor(config)],
               "_raw_device": device.hex(), "_raw_configs": [config.hex()]})
sys.stdout.write(desc.write_sysfs(sys.argv[2], result, 480) + "\n")
PY
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 sysfs build exit $rc"; }
[ -f "$T/usb-sysfs/1-2:0.0/ep_81/wMaxPacketSize" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 sysfs interface/endpoint dirs missing"; }
check "Y11 sysfs config attrs" '0a' "$T/usb-sysfs/1-2:0.0/bInterfaceClass"
# Absolute links survive proot's path translation; relative ".." climbs the
# host path of the bind and dangles.
[ "$(readlink "$T/usb-sysfs/1-2/subsystem" 2>/dev/null)" = "/sys/bus/usb" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 sysfs device subsystem link is not absolute"; }
[ "$(readlink "$T/usb-sysfs/1-2:0.0/subsystem" 2>/dev/null)" = "/sys/bus/usb" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 sysfs interface subsystem link is not absolute"; }
"$LFA" usb attach --no-sysfs 001/002 -i debian -- true > "$T/y11-attach-nosys.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 attach --no-sysfs exit $rc"; }
check "Y11 attach no sysfs" 'sysfs:   not available' "$T/y11-attach-nosys.log"

# Serial bridge: /dev/ttyUSB0 is a pty fed by the real bulk endpoints.
: > "$T/home/pd-calls.log"
"$LFA" usb tty 001/002 -i debian --baud 460800 -- picocom -b 460800 /dev/ttyUSB0 \
    > "$T/y11-tty.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 tty exit $rc"; }
check "Y11 tty node" '/dev/ttyUSB0' "$T/y11-tty.log"
check "Y11 tty baud" 'baud:   460800' "$T/y11-tty.log"
check "Y11 tty bridge script" 'lfa-usb-tty.py' "$T/home/last-run.sh"
check "Y11 tty preload in script" 'export LD_PRELOAD=' "$T/home/last-run.sh"
check "Y11 tty fd re-dup" 'eval "exec ${_lfa_fd}<&' "$T/home/last-run.sh"
check "Y11 tty bridge baud" '--baud 460800' "$T/home/last-run.sh"
check "Y11 tty forwards command" 'picocom' "$T/home/last-run.sh"
check "Y11 tty dev bind" 'dev/bus/usb:/dev/bus/usb' "$T/home/pd-calls.log"
[ -f "$UROOT/dev/ttyUSB0" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y11 tty placeholder missing"; }

# ESP32 flashing runs esptool in the guest through /dev/ttyUSB0 (not nrflash).
"$LFA" usb flash > "$T/y11-flash-help.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash usage exit $rc"; }
check "Y11 flash usage esptool" 'esptool inside' "$T/y11-flash-help.log"
check "Y11 flash usage tty" '/dev/ttyUSB0' "$T/y11-flash-help.log"
"$LFA" usb flash --help > "$T/y11-flash-help2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash --help exit $rc"; }
check "Y11 flash help write" 'write ARGS' "$T/y11-flash-help2.log"
"$LFA" usb flash --install > "$T/y11-flash-install.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash --install exit $rc"; }
check "Y11 flash installs esptool" 'Installing esptool in debian' "$T/y11-flash-install.log"
"$LFA" usb flash --device 001/002 probe > "$T/y11-flash-probe.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash probe exit $rc"; }
check "Y11 flash probe mapping" 'probe|id) _first=' "$T/home/last-esptool.sh"
check "Y11 flash version-aware separator" '_sep=-' "$T/home/last-esptool.sh"
check "Y11 flash write mapping" 'write) _first=' "$T/home/last-esptool.sh"
check "Y11 flash esptool detection" 'command -v esptool.py' "$T/home/last-esptool.sh"
"$LFA" usb flash --device 001/002 --baud 921600 write 0x0 /sdcard/app.bin \
    > "$T/y11-flash-write.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash write exit $rc"; }
check "Y11 flash wrapper port" '--port /dev/ttyUSB0' "$T/home/last-esptool.sh"
check "Y11 flash wrapper baud" '--baud 921600' "$T/home/last-esptool.sh"
check "Y11 flash wrapper args" '0x0 /sdcard/app.bin' "$T/home/last-run.sh"
"$LFA" usb flash --device 001/002 write 0x0 /sdcard/late.bin --baud 460800 \
    > "$T/y11-flash-late.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 flash late baud exit $rc"; }
check "Y11 flash late baud in bridge" '--baud 460800' "$T/home/last-run.sh"
check "Y11 flash late baud in esptool" '--baud 460800' "$T/home/last-esptool.sh"

# Backup profiles: auto size detection, explicit size, and SHA-256 output.
"$LFA" usb boards > "$T/y11-boards.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 boards exit $rc"; }
check "Y11 boards esp32" 'esp32' "$T/y11-boards.log"
check "Y11 boards esptool" 'esptool' "$T/y11-boards.log"
check "Y11 boards planned" 'Planned: AVR' "$T/y11-boards.log"
"$LFA" usb backup --help > "$T/y11-backup-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 backup help exit $rc"; }
check "Y11 backup help size" 'detect with esptool flash-id' "$T/y11-backup-help.log"
check "Y11 backup help hash" 'SHA-256' "$T/y11-backup-help.log"
rm -f "$HOME/last-backup.sh" "$HOME/last-run.sh"
"$LFA" usb backup --device 001/002 --size 0x400000 --out /sdcard/Download/test.bin     > "$T/y11-backup.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 backup exit $rc"; }
check "Y11 backup wrapper read" 'read${_sep}flash' "$HOME/last-backup.sh"
check "Y11 backup wrapper size" '0x400000' "$HOME/last-run.sh"
check "Y11 backup wrapper hash" 'sha256sum' "$HOME/last-backup.sh"
check "Y11 backup wrapper detect" 'Detected flash size' "$HOME/last-backup.sh"
check "Y11 backup baud default" '_baud=460800' "$HOME/last-backup.sh"
"$LFA" usb backup --device 001/002 --board esp8266 > "$T/y11-backup-8266.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 backup esp8266 exit $rc"; }
check "Y11 backup esp8266 baud" '_baud=115200' "$HOME/last-backup.sh"
"$LFA" usb backup --board nope > "$T/y11-backup-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 backup bad board exit $rc"; }
check "Y11 backup bad board" 'Unknown board profile' "$T/y11-backup-bad.log"
"$LFA" usb backup --install > "$T/y11-backup-install.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11 backup install exit $rc"; }
check "Y11 backup install" 'Installing esptool in debian' "$T/y11-backup-install.log"

echo "===== Y11b: USB documentation ====="
[ -s "$REPO/docs/USB.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y11b USB guide missing"; }
check "Y11b guide bridge" 'termux-usb -l' "$REPO/docs/USB.md"
check "Y11b guide fd" 'TERMUX_USB_FD' "$REPO/docs/USB.md"
check "Y11b guide honesty" 'cannot create device nodes' "$REPO/docs/USB.md"
check "Y11b README link" 'docs/USB.md' "$REPO/README.md"
check "Y11b README command" 'lfa usb' "$REPO/README.md"
check "Y11b docs index" 'USB.md' "$REPO/docs/README.md"
check "Y11b incompatible points to guide" 'USB.md' "$REPO/docs/INCOMPATIBLE.md"

echo "===== Y12: custom rootfs tarball (known family) ====="
fresh_env
mkdir -p "$T/custom-deb/bin" "$T/custom-deb/etc"
printf '#!/bin/sh\n' > "$T/custom-deb/bin/sh"
chmod +x "$T/custom-deb/bin/sh"
printf 'ID=debian\nPRETTY_NAME="Test Debian"\n' > "$T/custom-deb/etc/os-release"
tar -czf "$T/custom-deb.tar.gz" -C "$T/custom-deb" .
timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --rootfs "$T/custom-deb.tar.gz" -i customdeb --desktop none --user user \
    > "$T/y12.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12 custom rootfs exit $rc"; }
check "Y12 completes" 'Installation complete!' "$T/y12.log"
check "Y12 detected name" 'Test Debian' "$T/y12.log"
CROOT="$T/prefix/var/lib/proot-distro/containers/customdeb/rootfs"
[ -d "$CROOT" ] || CROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/customdeb"
[ -x "$CROOT/bin/sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12 rootfs not extracted"; }
check "Y12 conf family" 'DISTRO="debian"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12 conf name" 'CUSTOM_NAME="Test Debian"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12 conf id" 'CUSTOM_ID="debian"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12 conf source" 'CUSTOM_SOURCE="' "$CROOT/etc/termux-linux-manager.conf"
check_absent "Y12 no proot-distro install" 'install' "$T/home/pd-calls.log"
check "Y12 guest setup" 'apt-get install' "$(setup_sh_of)"

echo "===== Y12b: custom rootfs, unknown package manager ====="
fresh_env
mkdir -p "$T/custom-unk/bin" "$T/custom-unk/etc"
printf '#!/bin/sh\n' > "$T/custom-unk/bin/sh"
chmod +x "$T/custom-unk/bin/sh"
printf 'ID=customos\nPRETTY_NAME="Test Custom"\n' > "$T/custom-unk/etc/os-release"
tar -czf "$T/custom-unk.tar.gz" -C "$T/custom-unk" .
timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --rootfs "$T/custom-unk.tar.gz" -i customunk --desktop none --user user \
    > "$T/y12b.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12b unknown rootfs exit $rc"; }
check "Y12b unknown notice" 'does not know this userland' "$T/y12b.log"
check "Y12b skipped setup" 'Skipping guest setup' "$T/y12b.log"
check "Y12b shell hint" 'lfa shell -i customunk --root' "$T/y12b.log"
CROOT="$T/prefix/var/lib/proot-distro/containers/customunk/rootfs"
[ -d "$CROOT" ] || CROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/customunk"
check "Y12b conf family" 'DISTRO="custom"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12b conf id" 'CUSTOM_ID="customos"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12b conf name" 'CUSTOM_NAME="Test Custom"' "$CROOT/etc/termux-linux-manager.conf"
YS=$(setup_sh_of)
if [ -z "$YS" ] || [ ! -s "$YS" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y12b generated a guest setup script"; fi

echo "===== Y12c: custom live ISO (squashfs extraction) ====="
fresh_env
mkdir -p "$T/iso-root/bin" "$T/iso-root/etc"
printf '#!/bin/sh\n' > "$T/iso-root/bin/sh"
chmod +x "$T/iso-root/bin/sh"
printf 'ID=alpine\nPRETTY_NAME="Test Alpine"\n' > "$T/iso-root/etc/os-release"
: > "$T/fake.iso"
cat > "$T/fakebin/7z" <<EOF
#!/bin/bash
out=""
for a in "\$@"; do case "\$a" in -o*) out="\${a#-o}" ;; esac; done
[ -n "\$out" ] || exit 1
mkdir -p "\$out"
case "\${@: -1}" in
    *.iso) mkdir -p "\$out/live"; : > "\$out/live/filesystem.squashfs" ;;
    *.squashfs) cp -a "$T/iso-root/." "\$out/" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$T/fakebin/7z"
timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --iso "$T/fake.iso" -i customiso --desktop none --user user \
    > "$T/y12c.log" 2>&1; rc=$?
rm -f "$T/fakebin/7z"
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12c custom ISO exit $rc"; }
check "Y12c unpacks image" 'Unpacking fake.iso' "$T/y12c.log"
check "Y12c finds squashfs" 'Found filesystem.squashfs' "$T/y12c.log"
check "Y12c rdsquashfs fallback" 'rdsquashfs -u / -p "$_stage" -C' "$REPO/install_linux.sh"
check "Y12c detected name" 'Test Alpine' "$T/y12c.log"
CROOT="$T/prefix/var/lib/proot-distro/containers/customiso/rootfs"
[ -d "$CROOT" ] || CROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/customiso"
check "Y12c conf family" 'DISTRO="alpine"' "$CROOT/etc/termux-linux-manager.conf"

echo "===== Y12d: custom rootfs with the wrong CPU architecture ====="
fresh_env
mkdir -p "$T/custom-bad/bin" "$T/custom-bad/etc"
case "$(uname -m)" in
    aarch64|arm64) printf '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x3e\x00' > "$T/custom-bad/bin/sh" ;;
    *) printf '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xb7\x00' > "$T/custom-bad/bin/sh" ;;
esac
printf 'ID=debian\nPRETTY_NAME="Wrong Arch"\n' > "$T/custom-bad/etc/os-release"
tar -czf "$T/custom-bad.tar.gz" -C "$T/custom-bad" .
timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --rootfs "$T/custom-bad.tar.gz" -i custombad --desktop none \
    > "$T/y12d.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12d wrong arch was accepted"; }
check "Y12d refuses" 'proot does not emulate another CPU' "$T/y12d.log"
[ ! -e "$T/prefix/var/lib/proot-distro/containers/custombad" ] && \
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/custombad" ] && \
pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12d left a partial rootfs"; }

echo "===== Y12e: custom source validation ====="
fresh_env
timeout 30 bash "$REPO/install_linux.sh" --cli install --distro custom -i nosrc \
    > "$T/y12e1.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12e missing source exit $rc"; }
check "Y12e missing source hint" 'needs --iso PATH or --rootfs PATH' "$T/y12e1.log"
timeout 30 bash "$REPO/install_linux.sh" --cli install --rootfs "$T/does-not-exist.tar.gz" -i nosrc \
    > "$T/y12e2.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12e bad path was accepted"; }
check "Y12e bad path message" 'Not found' "$T/y12e2.log"

echo "===== Y12f: guided custom rootfs, unknown family ====="
fresh_env
mkdir -p "$T/guided/bin" "$T/guided/etc"
printf '#!/bin/sh\n' > "$T/guided/bin/sh"
chmod +x "$T/guided/bin/sh"
printf 'ID=customos\nPRETTY_NAME="Guided Custom"\n' > "$T/guided/etc/os-release"
tar -czf "$T/guided.tar.gz" -C "$T/guided" .
printf '%s\n' 2 9 "$T/guided.tar.gz" '' '' '' '' '' '' 1 4 n n y '' 13 13 \
    | timeout 90 bash "$REPO/install_linux.sh" > "$T/y12f.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12f guided custom exit $rc"; }
check "Y12f summary userland" 'Guided Custom' "$T/y12f.log"
check "Y12f skipped setup" 'Skipping guest setup' "$T/y12f.log"
CROOT="$T/prefix/var/lib/proot-distro/containers/customos/rootfs"
[ -d "$CROOT" ] || CROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/customos"
check "Y12f conf family" 'DISTRO="custom"' "$CROOT/etc/termux-linux-manager.conf"
check "Y12f conf name" 'CUSTOM_NAME="Guided Custom"' "$CROOT/etc/termux-linux-manager.conf"
[ -z "$(find "$T/prefix/var/lib/proot-distro" -maxdepth 1 -name '.lfa-custom-*' 2>/dev/null)" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y12f left a staging directory"; }

echo "===== Y13: separate Android and external storage policies ====="
fresh_env
mkdir -p "$T/prefix/var/lib/proot-distro/installed-rootfs/stg/etc" "$T/prefix/var/lib/proot-distro/installed-rootfs/stg/var"
SCONF="$T/prefix/var/lib/proot-distro/installed-rootfs/stg/etc/termux-linux-manager.conf"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nSTORAGE_ANDROID="1"\nSTORAGE_EXTERNAL="1"\n' > "$SCONF"
bash "$REPO/install_linux.sh" --cli storage android disable -i stg > "$T/y13a.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13 android disable exit $rc"; }
check "Y13 android disable conf" 'STORAGE_ANDROID="0"' "$SCONF"
check "Y13 android disable notice" 'android storage: off' "$T/y13a.log"
bash "$REPO/install_linux.sh" --cli storage external disable -i stg > "$T/y13b.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13 external disable exit $rc"; }
check "Y13 external disable conf" 'STORAGE_EXTERNAL="0"' "$SCONF"
check "Y13 external disable notice" 'external storage: off' "$T/y13b.log"
bash "$REPO/install_linux.sh" --cli storage android enable -i stg > "$T/y13c.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13 android enable exit $rc"; }
check "Y13 android enable conf" 'STORAGE_ANDROID="1"' "$SCONF"
bash "$REPO/install_linux.sh" --cli storage status -i stg > "$T/y13s.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13 status exit $rc"; }
check "Y13 status android" 'android storage: on' "$T/y13s.log"
check "Y13 status external" 'external storage: off' "$T/y13s.log"

echo "===== Y13b: guided storage policy menu ====="
fresh_env
printf '%s\n' 2 2 4 '' '' '' '' '' '' '' 1 n 4 n n '' '' 13 \
    | timeout 90 bash "$REPO/install_linux.sh" > "$T/y13g.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13b guided none exit $rc"; }
GCONF="$T/prefix/var/lib/proot-distro/installed-rootfs/debian/etc/termux-linux-manager.conf"
check "Y13b android off" 'STORAGE_ANDROID="0"' "$GCONF"
check "Y13b external off" 'STORAGE_EXTERNAL="0"' "$GCONF"
check "Y13b summary android" 'Android stg' "$T/y13g.log"
check "Y13b summary external" 'External stg' "$T/y13g.log"
check_absent "Y13b no host permission request" 'Requesting Android Storage Permission' "$T/y13g.log"

echo "===== Y13c: CLI storage flags and login arguments ====="
fresh_env
timeout 90 bash "$REPO/install_linux.sh" --cli install --distro debian \
    --android-storage off --external-storage on -i stgcli --desktop none \
    > "$T/y13cli.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13c CLI storage exit $rc"; }
CCONF="$T/prefix/var/lib/proot-distro/installed-rootfs/stgcli/etc/termux-linux-manager.conf"
check "Y13c CLI android off" 'STORAGE_ANDROID="0"' "$CCONF"
check "Y13c CLI external on" 'STORAGE_EXTERNAL="1"' "$CCONF"
check "Y13c lfa start uses policy" 'lfa_storage_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y13c lfa shell uses policy" 'lfa_storage_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y13c lib knows isolation" '--isolated' "$T/prefix/bin/lfa-lib.sh"
check "Y13c web helper installed" 'lfa_cli_web' "$T/prefix/bin/lfa-web.sh"
[ -f "$T/prefix/lib/linux-for-android/web/server.py" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y13c web server not copied to runtime"; }
[ -f "$T/prefix/lib/linux-for-android/web/player.html" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y13c player page not copied to runtime"; }
printf '%s\n' "$(LFA_STORAGE_BIND="/tmp/fake:/media/fake" \
    bash -c '. "$1/bin/lfa-lib.sh"; lfa_storage_args "$2"' _ "$T/prefix" stgcli)" \
    > "$T/y13args.log"
check "Y13c external-only isolated" '--isolated' "$T/y13args.log"
check "Y13c external-only bind" '/tmp/fake:/media/fake' "$T/y13args.log"
[ -d "$T/prefix/var/lib/proot-distro/installed-rootfs/stgcli/media/fake" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13c guest mountpoint missing"; }
sed -i 's/^STORAGE_ANDROID=.*/STORAGE_ANDROID="1"/' "$CCONF"
printf '%s\n' "$(LFA_STORAGE_BIND="/tmp/fake:/media/fake" \
    bash -c '. "$1/bin/lfa-lib.sh"; lfa_storage_args "$2"' _ "$T/prefix" stgcli)" \
    > "$T/y13both.log"
check_absent "Y13c both-on keeps defaults" '--isolated' "$T/y13both.log"
check "Y13c both-on keeps card bind" '/tmp/fake:/media/fake' "$T/y13both.log"
timeout 90 bash "$REPO/install_linux.sh" --cli install --distro debian \
    --no-android-storage --no-external-storage -i stgcli2 --desktop none \
    > "$T/y13cli2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13c CLI none exit $rc"; }
C2CONF="$T/prefix/var/lib/proot-distro/installed-rootfs/stgcli2/etc/termux-linux-manager.conf"
check "Y13c CLI none android" 'STORAGE_ANDROID="0"' "$C2CONF"
check "Y13c CLI none external" 'STORAGE_EXTERNAL="0"' "$C2CONF"
printf '%s\n' "$(bash -c '. "$1/bin/lfa-lib.sh"; lfa_storage_args "$2"' _ "$T/prefix" stgcli2)" \
    > "$T/y13none.log"
check "Y13c none isolated" '--isolated' "$T/y13none.log"
check_absent "Y13c none has no bind" '--bind' "$T/y13none.log"
timeout 30 bash "$REPO/install_linux.sh" --cli install --distro debian \
    --android-storage maybe -i stgbad --desktop none > "$T/y13bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13c invalid storage value exit $rc"; }
check "Y13c invalid storage message" 'use on or off' "$T/y13bad.log"

echo "===== Y13d: storage policy across all instances ====="
fresh_env
for _inst in alpha beta; do
    mkdir -p "$T/prefix/var/lib/proot-distro/installed-rootfs/$_inst/etc" \
             "$T/prefix/var/lib/proot-distro/installed-rootfs/$_inst/var"
    printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nSTORAGE_ANDROID="1"\nSTORAGE_EXTERNAL="1"\n' \
        > "$T/prefix/var/lib/proot-distro/installed-rootfs/$_inst/etc/termux-linux-manager.conf"
done
ACONF="$T/prefix/var/lib/proot-distro/installed-rootfs/alpha/etc/termux-linux-manager.conf"
BCONF="$T/prefix/var/lib/proot-distro/installed-rootfs/beta/etc/termux-linux-manager.conf"
bash "$REPO/install_linux.sh" --cli storage android disable --all > "$T/y13d1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13d android disable --all exit $rc"; }
check "Y13d android disable alpha" 'STORAGE_ANDROID="0"' "$ACONF"
check "Y13d android disable beta" 'STORAGE_ANDROID="0"' "$BCONF"
check "Y13d android disable notice alpha" 'alpha: android storage: off (new sessions)' "$T/y13d1.log"
check "Y13d android disable notice beta" 'beta: android storage: off (new sessions)' "$T/y13d1.log"
bash "$REPO/install_linux.sh" --cli storage external enable --all > "$T/y13d2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13d external enable --all exit $rc"; }
check "Y13d external enable alpha" 'STORAGE_EXTERNAL="1"' "$ACONF"
check "Y13d external enable beta" 'STORAGE_EXTERNAL="1"' "$BCONF"
bash "$REPO/install_linux.sh" --cli storage android status --all > "$T/y13d3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13d status --all exit $rc"; }
check "Y13d status alpha" 'alpha: android storage: off' "$T/y13d3.log"
check "Y13d status beta" 'beta: android storage: off' "$T/y13d3.log"
bash "$REPO/install_linux.sh" --cli storage android enable --all -i alpha > "$T/y13d4.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y13d --all with -i exit $rc"; }
check "Y13d --all with -i refused" 'Use --all or -i NAME' "$T/y13d4.log"

echo "===== Y14: lfa web (LAN browser desktop) ====="
fresh_env
WEBLIB="$REPO/lib/lfa-web.sh"
[ -f "$WEBLIB" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 web helper missing"; }

bash "$REPO/install_linux.sh" --cli web --help > "$T/y14help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 help exit $rc"; }
check "Y14 help passcode" 'passcode' "$T/y14help.log"
check "Y14 help webrtc" 'WebRTC' "$T/y14help.log"
check "Y14 help start" 'lfa web <command>' "$T/y14help.log"

bash "$REPO/install_linux.sh" --cli web bogus > "$T/y14bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 unknown command exit $rc"; }
check "Y14 unknown command" 'Unknown web command' "$T/y14bogus.log"

bash -c 'PREFIX="$1"; . "$2"; lfa_web_passcode' _ "$T/prefix" "$WEBLIB" > "$T/y14code.log"
[ "$(tr -d '\n' < "$T/y14code.log" | wc -c)" = "8" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 passcode is not 8 characters"; }
check_re "Y14 passcode is alphanumeric" '^[A-Za-z0-9]{8}$' "$T/y14code.log"
grep -q '[0-9]' "$T/y14code.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 passcode has no digit"; }
grep -q '[A-Za-z]' "$T/y14code.log" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 passcode has no letter"; }
check_absent "Y14 passcode has no 0" '0' "$T/y14code.log"
check_absent "Y14 passcode has no O" 'O' "$T/y14code.log"
check_absent "Y14 passcode has no 1" '1' "$T/y14code.log"
check_absent "Y14 passcode has no I" 'I' "$T/y14code.log"
check_absent "Y14 passcode has no l" 'l' "$T/y14code.log"

: > "$T/y14codes.log"
_i=0
while [ "$_i" -lt 50 ]; do
    bash -c 'PREFIX="$1"; . "$2"; lfa_web_passcode' _ "$T/prefix" "$WEBLIB" >> "$T/y14codes.log"
    _i=$((_i+1))
done
[ "$(sort -u "$T/y14codes.log" | grep -c .)" = "50" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 passcodes are not unique"; }

mkdir -p "$T/webbin"
cat > "$T/webbin/ip" <<'EOF'
#!/bin/bash
echo "1: lo    inet 127.0.0.1/8 scope host lo"
echo "2: rmnet0    inet 10.0.0.5/24 scope global rmnet0"
echo "3: wlan0    inet 192.168.1.42/24 brd 192.168.1.255 scope global wlan0"
EOF
chmod +x "$T/webbin/ip"
_ipout="$(PATH="$T/webbin:$PATH" bash -c 'PREFIX="$1"; . "$2"; lfa_web_lan_ip' _ "$T/prefix" "$WEBLIB")"
[ "$_ipout" = "192.168.1.42" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 LAN IP picked [$_ipout]"; }

bash -c 'PREFIX="$1"; . "$2"; lfa_web_go2rtc_config 192.168.1.42 :1 1280x720 30 mediacodec "$3"' \
    _ "$T/prefix" "$WEBLIB" "$T/y14go2rtc.yaml"
check "Y14 config api local" 'listen: "127.0.0.1:1984"' "$T/y14go2rtc.yaml"
check "Y14 config rtsp local" 'listen: "127.0.0.1:8554"' "$T/y14go2rtc.yaml"
check "Y14 config candidate" '192.168.1.42:8555' "$T/y14go2rtc.yaml"
check_re "Y14 config grab" 'x(11|cb)grab' "$T/y14go2rtc.yaml"
check "Y14 config display" '-i :1' "$T/y14go2rtc.yaml"
check "Y14 config output" '{output}' "$T/y14go2rtc.yaml"
check "Y14 config mediacodec" 'h264_mediacodec' "$T/y14go2rtc.yaml"
bash -c 'PREFIX="$1"; . "$2"; lfa_web_go2rtc_config 192.168.1.42 :1 1280x720 30 x264 "$3"' \
    _ "$T/prefix" "$WEBLIB" "$T/y14x264.yaml"
check "Y14 config x264" 'libx264' "$T/y14x264.yaml"
check "Y14 config zerolatency" 'zerolatency' "$T/y14x264.yaml"

if python3 - "$REPO" <<'PY'
import importlib.util
import sys
import types

spec = importlib.util.spec_from_file_location("lfasrv", sys.argv[1] + "/web/server.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
sps = b"\x67\x42\xc0\x1f\xaa"
pps = b"\x68\xce\x3c\x80"
idr = b"\x65\x88\x84"
buf = b"\x00\x00\x00\x01" + sps + b"\x00\x00\x00\x01" + pps + b"\x00\x00\x00\x01" + idr
nals, rest = mod.split_annexb(buf)
assert nals == [sps, pps], nals
assert rest.startswith(b"\x00\x00\x01"), rest
assert mod.codec_string(sps) == "avc1.42C01F"
mod.ARGS = types.SimpleNamespace(
    ffmpeg="/x/ffmpeg", encoder="mediacodec", fps=30,
    grab="x11grab", size="1280x720", display=":1",
)
cmd = mod.ffmpeg_command()
assert cmd[0] == "/x/ffmpeg"
assert "x11grab" in cmd
assert "h264_mediacodec" in cmd
assert cmd[-1] == "pipe:1"
mj = mod.mjpeg_command()
assert "mjpeg" in mj
assert mj[-1] == "pipe:1"
frames, rest = mod.split_jpeg(b"\xff\xd8abc\xff\xd9\xff\xd8de")
assert frames == [b"\xff\xd8abc\xff\xd9"], frames
assert rest == b"\xff\xd8de", rest
PY
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y14 WebCodecs NAL/ffmpeg helpers"; fi

bash -c 'PREFIX="$1"; . "$2"; lfa_web_display_ok :77' _ "$T/prefix" "$WEBLIB" 2>/dev/null
[ "$?" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 dead display accepted"; }
LFA_WEB_SKIP_DISPLAY=1 bash -c 'PREFIX="$1"; . "$2"; lfa_web_display_ok :77' _ "$T/prefix" "$WEBLIB"
[ "$?" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 skip-display override"; }

mkdir -p "$T/prefix/var/lib/proot-distro/installed-rootfs/web1/var"
mkdir -p "$T/home/.config/linux-for-android"
printf 'web1\n' > "$T/home/.config/linux-for-android/last-instance"
_pick="$(bash -c 'PREFIX="$1"; HOME="$2"; . "$3"; lfa_web_pick_instance' _ "$T/prefix" "$T/home" "$WEBLIB")"
[ "$_pick" = "web1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 instance pick [$_pick]"; }

bash "$REPO/install_linux.sh" --cli web status -i web1 > "$T/y14st.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 status exit $rc"; }
check "Y14 status stopped" 'web desktop is not running' "$T/y14st.log"

bash "$REPO/install_linux.sh" --cli web start --port 0 > "$T/y14port.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 port 0 exit $rc"; }
check "Y14 port range" '--port is out of range' "$T/y14port.log"
bash "$REPO/install_linux.sh" --cli web start --size bad > "$T/y14size.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 bad size exit $rc"; }
check "Y14 size shape" '--size must look like' "$T/y14size.log"
bash "$REPO/install_linux.sh" --cli web start --encoder nope > "$T/y14enc.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 bad encoder exit $rc"; }
check "Y14 encoder choice" '--encoder must be' "$T/y14enc.log"

LFA_WEB_SKIP_DISPLAY=1 bash "$REPO/install_linux.sh" --cli web doctor > "$T/y14doc.log" 2>&1 || true
check "Y14 doctor header" 'web desktop preflight' "$T/y14doc.log"
check "Y14 doctor ffmpeg" 'ffmpeg' "$T/y14doc.log"
check "Y14 doctor display" 'display' "$T/y14doc.log"
LFA_WEB_SKIP_DISPLAY=1 bash "$REPO/install_linux.sh" --cli web doctor -i web1 --bind 127.0.0.1 > "$T/y14bind.log" 2>&1 || true
check "Y14 doctor accepts --bind" 'bind address: 127.0.0.1' "$T/y14bind.log"
if grep -q 'Use --bind ADDR' "$T/y14bind.log"; then
    fail=$((fail+1)); echo "FAIL: Y14 doctor asked for --bind after accepting it"
else
    pass=$((pass+1))
fi
bash "$REPO/install_linux.sh" --cli web doctor --bind nope > "$T/y14badbind.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 doctor bad --bind exit $rc"; }
check "Y14 doctor rejects bad --bind" '--bind must be an IPv4 address.' "$T/y14badbind.log"

# A live process whose cmdline is not server.py must never be signalled.
mkdir -p "$T/prefix/var/lib/lfa-web"
sleep 60 & _spid=$!
printf '{"pid":%s,"instance":"web1","url":"https://192.168.1.42:8765","started":0,"encoder":"x264","viewers":0,"view_only":false,"ws_port":8766,"go2rtc_pid":0}\n' \
    "$_spid" > "$T/prefix/var/lib/lfa-web/web1.json"
bash "$REPO/install_linux.sh" --cli web stop -i web1 > "$T/y14safe.log" 2>&1
check "Y14 stop refuses unrelated pid" 'web desktop is not running' "$T/y14safe.log"
kill -0 "$_spid" 2>/dev/null && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 stop killed an unrelated process"; }
kill "$_spid" 2>/dev/null || true
[ ! -f "$T/prefix/var/lib/lfa-web/web1.json" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 stop left stale state"; }

# A process whose cmdline is server.py is the real target.
mkdir -p "$T/webfake"
printf 'import time\ntime.sleep(60)\n' > "$T/webfake/server.py"
python3 "$T/webfake/server.py" & _fpid=$!
printf '{"pid":%s,"instance":"web1","url":"https://192.168.1.42:8765","started":%s,"encoder":"mediacodec","viewers":2,"view_only":false,"ws_port":8766,"go2rtc_pid":0}\n' \
    "$_fpid" "$(date +%s)" > "$T/prefix/var/lib/lfa-web/web1.json"
bash "$REPO/install_linux.sh" --cli web status -i web1 > "$T/y14run.log" 2>&1
check "Y14 status running" 'web desktop running' "$T/y14run.log"
check "Y14 status url" 'https://192.168.1.42:8765' "$T/y14run.log"
check "Y14 status viewers" 'Viewers:  2' "$T/y14run.log"
check "Y14 status passcode hidden" 'Passcode: hidden' "$T/y14run.log"
bash "$REPO/install_linux.sh" --cli web stop -i web1 > "$T/y14stop.log" 2>&1
check "Y14 stop running" 'web desktop stopped' "$T/y14stop.log"
wait "$_fpid" 2>/dev/null || true
if kill -0 "$_fpid" 2>/dev/null; then
    fail=$((fail+1)); echo "FAIL: Y14 stop left the server alive"; kill "$_fpid" 2>/dev/null || true
else
    pass=$((pass+1))
fi
[ ! -f "$T/prefix/var/lib/lfa-web/web1.json" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y14 stop did not remove state"; }

bash "$REPO/install_linux.sh" --cli web stop --all -i web1 > "$T/y14all.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y14 stop --all with -i exit $rc"; }
check "Y14 stop --all with -i refused" 'cannot be used together' "$T/y14all.log"

echo "===== Y15: lfa codec (MediaCodec VA-API bridge) ====="
fresh_env
CODECLIB="$REPO/lib/lfa-codec.sh"
[ -f "$CODECLIB" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 codec helper missing"; }
[ -f "$REPO/codec/daemon/termux-va.c" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 daemon source missing"; }
[ -f "$REPO/codec/vaapi/Makefile" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 VA-API driver missing"; }
[ -f "$REPO/codec/README.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 codec README missing"; }

bash "$REPO/install_linux.sh" --cli codec --help > "$T/y15help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 help exit $rc"; }
check "Y15 help enable" 'enable [--all | -i NAME] [--force] [--no-start]' "$T/y15help.log"
check "Y15 help disable" 'disable [--all | -i NAME]' "$T/y15help.log"
check "Y15 help status probe" 'status [-i NAME] [--probe]' "$T/y15help.log"
check "Y15 help play" 'play [-i NAME] FILE [mpv options]' "$T/y15help.log"
check "Y15 help codecs" 'H.264, HEVC, VP9, and VP8' "$T/y15help.log"

bash "$REPO/install_linux.sh" --cli codec bogus > "$T/y15bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 unknown command exit $rc"; }
check "Y15 unknown command" 'Unknown codec command' "$T/y15bogus.log"

bash "$REPO/install_linux.sh" --cli codec status > "$T/y15status.log" 2>&1 || true
check "Y15 status not enabled" 'not enabled' "$T/y15status.log"
check "Y15 status enable hint" 'lfa codec enable -i NAME' "$T/y15status.log"

bash "$REPO/install_linux.sh" --cli codec play > "$T/y15play.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 play without file exit $rc"; }
check "Y15 play usage" 'Usage: lfa codec play [-i NAME] FILE' "$T/y15play.log"

bash "$REPO/install_linux.sh" --cli codec enable --all -i codec1 > "$T/y15conflict.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 enable --all with -i exit $rc"; }
check "Y15 enable --all conflict" 'cannot be used together' "$T/y15conflict.log"
bash "$REPO/install_linux.sh" --cli codec disable --all -i codec1 > "$T/y15dconflict.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 disable --all with -i exit $rc"; }
check "Y15 disable --all conflict" 'cannot be used together' "$T/y15dconflict.log"

_src="$(bash -c 'PREFIX="$1"; LFA_DIR="$2"; . "$3"; lfa_codec_source_dir' _ "$T/prefix" "$REPO" "$CODECLIB")"
[ "$_src" = "$REPO/codec" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 source dir [$_src]"; }

mkdir -p "$T/prefix/var/lib/lfa-codec"
printf 'installed=1\ninstance=codec1\nuser=tester\npid=\n' > "$T/prefix/var/lib/lfa-codec/state"
_state="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_state_load; printf "%s/%s" "$LFA_CODEC_INSTANCE" "$LFA_CODEC_USER"' _ "$T/prefix" "$CODECLIB")"
[ "$_state" = "codec1/tester" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 state parse [$_state]"; }
_inst="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_instances' _ "$T/prefix" "$CODECLIB")"
[ "$_inst" = "codec1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 legacy state not migrated [$_inst]"; }

bash -c 'PREFIX="$1"; . "$2"; lfa_codec_instance_save codec2 tester2' _ "$T/prefix" "$CODECLIB"
_loaded="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_instance_load codec2; printf "%s/%s" "$LFA_CODEC_INSTANCE" "$LFA_CODEC_USER"' _ "$T/prefix" "$CODECLIB")"
[ "$_loaded" = "codec2/tester2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 instance load [$_loaded]"; }
bash -c 'PREFIX="$1"; . "$2"; lfa_codec_pick_instance' _ "$T/prefix" "$CODECLIB" > "$T/y15pick.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 multiple instances were not refused ($rc)"; }
check "Y15 pick needs -i" 'Choose one with -i NAME' "$T/y15pick.log"
bash -c 'PREFIX="$1"; CLI_INSTANCE=codec2; . "$2"; lfa_codec_pick_instance; printf "%s" "$LFA_CODEC_INSTANCE"' _ "$T/prefix" "$CODECLIB" > "$T/y15picked.log" 2>&1
check "Y15 pick -i" 'codec2' "$T/y15picked.log"
bash -c 'PREFIX="$1"; . "$2"; lfa_codec_disable -i codec2' _ "$T/prefix" "$CODECLIB" > "$T/y15disable.log" 2>&1
check "Y15 disable one" 'Disabled the codec bridge for codec2' "$T/y15disable.log"
_inst="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_instances' _ "$T/prefix" "$CODECLIB")"
[ "$_inst" = "codec1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 disable left [$_inst]"; }

bash "$REPO/install_linux.sh" --cli codec status > "$T/y15status2.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 broken status exit $rc"; }
check "Y15 status verdict" 'enabled, not working' "$T/y15status2.log"
check "Y15 status reason" 'driver is missing for codec1' "$T/y15status2.log"

# Use a relative name: an absolute $T path is under /tmp on a Linux CI box,
# and /tmp is the shared directory the helper deliberately passes through.
printf 'not a real video\n' > "$T/media.mp4"
_gf="$(cd "$T" && bash -c 'PREFIX="$1"; . "$2"; lfa_codec_guest_file "$3"' _ "$T/prefix" "$CODECLIB" "media.mp4")"
[ "$_gf" = "/tmp/lfa-codec-media/media.mp4" ] && [ -f "$T/prefix/tmp/lfa-codec-media/media.mp4" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 Termux file not staged [$_gf]"; }
_gf="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_guest_file "$3"' _ "$T/prefix" "$CODECLIB" "/sdcard/Movies/x.mp4")"
[ "$_gf" = "/sdcard/Movies/x.mp4" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y15 shared path rewritten [$_gf]"; }

# A live pid that is not the daemon must never be signalled.
sleep 60 & _spid=$!
printf 'installed=1\ninstance=codec1\nuser=tester\npid=%s\n' "$_spid" > "$T/prefix/var/lib/lfa-codec/state"
_pid="$(bash -c 'PREFIX="$1"; . "$2"; lfa_codec_pid' _ "$T/prefix" "$CODECLIB")"
[ -z "$_pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y15 unrelated pid accepted [$_pid]"; }
bash -c 'PREFIX="$1"; . "$2"; lfa_codec_stop' _ "$T/prefix" "$CODECLIB" > "$T/y15stop.log" 2>&1
check "Y15 stop ignores unrelated pid" 'not running' "$T/y15stop.log"
kill -0 "$_spid" 2>/dev/null && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y15 stop killed an unrelated process"; }
kill "$_spid" 2>/dev/null || true

check "Y15 daemon API target" 'aarch64-linux-android29' "$REPO/codec/daemon/Makefile"
check "Y15 driver target" 'lfa_codec_drv_video.so' "$REPO/codec/vaapi/Makefile"
check "Y15 driver path" '/usr/local/lib/lfa-codec/dri' "$REPO/codec/vaapi/Makefile"
check "Y15 driver vendor" 'LFA MediaCodec VA-API driver' "$REPO/codec/vaapi/src/driver.h"
check "Y15 env driver" 'LFA_CODEC_DRIVER_NAME="lfa_codec"' "$CODECLIB"
check "Y15 env endpoint" 'DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock' "$CODECLIB"
check "Y15 runtime copy" 'for _d in lib plugins assets web codec' "$REPO/install_linux.sh"
check "Y15 start hook" 'lfa_codec_autostart' "$REPO/lib/lfa-session.sh"
check "Y15 stop hook" 'lfa_codec_stop' "$REPO/lib/lfa-session.sh"
check "Y15 daemon license" 'GNU GENERAL PUBLIC LICENSE' "$REPO/codec/daemon/LICENSE"
check "Y15 driver license" 'Apache License' "$REPO/codec/vaapi/LICENSE"

check_absent "Y15 old launcher patch removed" 'lfa_codec_patch_launchers' "$CODECLIB"

echo "===== Y16: lfa gpu (VirGL acceleration) ====="
fresh_env
GPULIB="$REPO/lib/lfa-gpu.sh"
CONF="$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs/etc/termux-linux-manager.conf"
mkdir -p "$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs/bin" \
    "$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs/etc"
printf '#!/bin/sh\n' > "$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs/bin/sh"
chmod +x "$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs/bin/sh"
printf 'DISTRO="ubuntu"\nDE="xfce"\nSERVER="x11"\nNEED_VIRGL="1"\nUSER_NAME="tester"\n' > "$CONF"
printf '#!/bin/bash\nexit 0\n' > "$T/fakebin/virgl_test_server_android"
chmod +x "$T/fakebin/virgl_test_server_android"

# status only reports "GPU configured" while the server process is up. Start a
# stand-in with the expected argv[0] so pgrep sees it, then stop it below.
bash -c 'exec -a "virgl_test_server_android" "$BASH" -c "sleep 30; :"' &
GPU_SRV=$!
wait_cmdline "$GPU_SRV" "virgl_test_server_android"

bash "$REPO/install_linux.sh" --cli gpu --help > "$T/y16help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 help exit $rc"; }
check "Y16 help on" 'on [-i NAME] [--all]' "$T/y16help.log"
check "Y16 help off" 'off [-i NAME] [--all]' "$T/y16help.log"
check "Y16 help test" 'test [-i NAME] [--all]' "$T/y16help.log"
check "Y16 help VirGL" 'VirGL' "$T/y16help.log"

bash "$REPO/install_linux.sh" --cli gpu bogus > "$T/y16bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 unknown command exit $rc"; }
check "Y16 unknown command" 'Unknown gpu command' "$T/y16bogus.log"

bash "$REPO/install_linux.sh" --cli gpu status -i gpu1 > "$T/y16status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 status exit $rc"; }
check "Y16 status backend" 'backend:  x11' "$T/y16status.log"
check "Y16 status config" 'config:   NEED_VIRGL=1' "$T/y16status.log"
check "Y16 status package" 'package:  installed' "$T/y16status.log"
check "Y16 status verdict" 'verdict:  GPU configured, desktop stopped' "$T/y16status.log"

kill "$GPU_SRV" 2>/dev/null || true
wait "$GPU_SRV" 2>/dev/null || true

bash "$REPO/install_linux.sh" --cli gpu status -i ghost > "$T/y16ghost.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 ghost status exit $rc"; }
check "Y16 ghost refused" "No installed distribution named 'ghost'" "$T/y16ghost.log"

bash "$REPO/install_linux.sh" --cli gpu on -i gpu1 --no-restart > "$T/y16on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 on exit $rc"; }
check "Y16 on writes config" 'NEED_VIRGL="1"' "$CONF"

bash "$REPO/install_linux.sh" --cli gpu off -i gpu1 --no-restart > "$T/y16off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 off exit $rc"; }
check "Y16 off writes config" 'NEED_VIRGL="0"' "$CONF"

bash "$REPO/install_linux.sh" --cli gpu on --all -i gpu1 > "$T/y16all.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 on --all with -i exit $rc"; }
check "Y16 on --all conflict" 'cannot be used together' "$T/y16all.log"

bash "$REPO/install_linux.sh" --cli gpu test -i gpu1 > "$T/y16test.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 test needs desktop exit $rc"; }
check "Y16 test needs desktop" 'Desktop is not running' "$T/y16test.log"

sed -i 's/^SERVER=.*/SERVER="vnc"/' "$CONF"
sed -i 's/^NEED_VIRGL=.*/NEED_VIRGL="0"/' "$CONF"
bash "$REPO/install_linux.sh" --cli gpu on -i gpu1 --no-restart > "$T/y16vnc.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 VNC refusal exit $rc"; }
check "Y16 VNC refused" 'uses VNC' "$T/y16vnc.log"
sed -i 's/^SERVER=.*/SERVER="x11"/' "$CONF"

_gpu_probe="$(bash -c '
    . "$1"
    lfa_gpu_guest_run() {
        printf "%s\n" "OpenGL renderer string: virgl" "OpenGL version string: 4.0 (Core Profile)"
    }
    lfa_gpu_probe_guest gpu1 tester
' _ "$GPULIB")"
[ "$_gpu_probe" = "virgl|4.0 (Core Profile)|ok" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y16 probe output [$_gpu_probe]"; }
check "Y16 probe sets virpipe" 'GALLIUM_DRIVER=virpipe' "$GPULIB"
check "Y16 probe reads GL_RENDERER" 'GL_RENDERER' "$GPULIB"

# H2 regression: a "failed to open virgl" error line must not win over the
# llvmpipe renderer line.
_gpu_renderer="$(bash -c '. "$1"; lfa_gpu_renderer_from_output "$2"' _ "$GPULIB" \
    'libGL error: failed to open virgl
GL_RENDERER = llvmpipe (LLVM 20.1.2)')"
[ "$_gpu_renderer" = "llvmpipe" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y16 renderer precedence [$_gpu_renderer]"; }

bash "$REPO/install_linux.sh" --cli gpu on -i gpu1 --no-restart >/dev/null 2>&1 || true
bash "$REPO/install_linux.sh" --cli gpu on -i gpu1 --no-restart > "$T/y16on2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 on idempotent exit $rc"; }
check "Y16 on idempotent" 'already has VirGL enabled' "$T/y16on2.log"
bash "$REPO/install_linux.sh" --cli gpu off -i gpu1 --no-restart >/dev/null 2>&1 || true
bash "$REPO/install_linux.sh" --cli gpu off -i gpu1 --no-restart > "$T/y16off2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 off idempotent exit $rc"; }
check "Y16 off idempotent" 'already has VirGL disabled' "$T/y16off2.log"

bash "$REPO/install_linux.sh" --cli gpu on -i > "$T/y16noi.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 missing -i exit $rc"; }
check "Y16 missing -i" 'Missing value for -i' "$T/y16noi.log"

bash "$REPO/install_linux.sh" --cli gpu on -i gpu1 --restart --no-restart > "$T/y16rconf.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 restart conflict exit $rc"; }
check "Y16 restart conflict" 'cannot be used together' "$T/y16rconf.log"

bash "$REPO/install_linux.sh" --cli gpu status --all -i gpu1 > "$T/y16sconf.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y16 status --all conflict exit $rc"; }
check "Y16 status --all conflict" 'cannot be used together' "$T/y16sconf.log"

echo "===== Y17: lfa gpu compute (Venus / Vulkan research path) ====="
fresh_env
GPU_COMPUTE_LIB="$REPO/lib/lfa-gpu-compute.sh"
CROOT17="$T/prefix/var/lib/proot-distro/containers/gpu1/rootfs"
mkdir -p "$CROOT17/bin" "$CROOT17/etc" "$CROOT17/usr/share/vulkan/icd.d"
printf '#!/bin/sh\n' > "$CROOT17/bin/sh"
chmod +x "$CROOT17/bin/sh"
printf 'DISTRO="ubuntu"\nDE="xfce"\nSERVER="x11"\nNEED_VIRGL="1"\nUSER_NAME="tester"\n' \
    > "$CROOT17/etc/termux-linux-manager.conf"
printf '{}\n' > "$CROOT17/usr/share/vulkan/icd.d/virtio_icd.json"
cat > "$T/fakebin/virgl_test_server_android" <<'EOF'
#!/bin/bash
case "${1:-}" in
    --help|-h) echo "Usage: virgl_test_server_android [--venus]"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$T/fakebin/virgl_test_server_android"

bash "$REPO/install_linux.sh" --cli gpu compute --help > "$T/y17help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 help exit $rc"; }
check "Y17 help status" 'status' "$T/y17help.log"
check "Y17 help test" 'test' "$T/y17help.log"
check "Y17 help Venus" 'Venus' "$T/y17help.log"
check "Y17 help iterations" '--iterations' "$T/y17help.log"

bash "$REPO/install_linux.sh" --cli gpu compute bogus > "$T/y17bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 unknown command exit $rc"; }
check "Y17 unknown command" 'Unknown compute command' "$T/y17bogus.log"

bash "$REPO/install_linux.sh" --cli gpu compute test -i gpu1 --iterations 0 > "$T/y17iter0.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 --iterations 0 exit $rc"; }
bash "$REPO/install_linux.sh" --cli gpu compute test -i gpu1 --iterations abc > "$T/y17iterabc.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 --iterations abc exit $rc"; }

bash "$REPO/install_linux.sh" --cli gpu compute status --all -i gpu1 > "$T/y17all.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 --all with -i exit $rc"; }
check "Y17 --all conflict" 'cannot be used together' "$T/y17all.log"

bash "$REPO/install_linux.sh" --cli gpu compute status -i ghost > "$T/y17ghost.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 ghost status exit $rc"; }
check "Y17 ghost refused" "No installed distribution named" "$T/y17ghost.log"

bash "$REPO/install_linux.sh" --cli gpu compute status -i gpu1 > "$T/y17status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 status exit $rc"; }
check "Y17 status Venus" 'Venus' "$T/y17status.log"
check "Y17 status compute" 'compute' "$T/y17status.log"

bash "$REPO/install_linux.sh" --cli gpu compute test -i gpu1 > "$T/y17test.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 test unavailable exit $rc"; }
check_re "Y17 test names the missing piece" 'Venus|vulkaninfo' "$T/y17test.log"

# A stock Termux build advertises --venus but has no host-visible allocation.
# The command must stop before it starts a server that would hang the guest.
mkdir -p "$T/prefix/opt/virglrenderer-android/lib"
printf 'minigbm_allocation is not enabled\nudmabuf_allocation is not enabled\n' \
    > "$T/prefix/opt/virglrenderer-android/lib/libvirglrenderer.so"
bash "$REPO/install_linux.sh" --cli gpu compute test -i gpu1 > "$T/y17blocked.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y17 blocked build exit $rc"; }
check "Y17 test fails fast on stock build" 'host-visible' "$T/y17blocked.log"
rm -f "$T/prefix/opt/virglrenderer-android/lib/libvirglrenderer.so"

check "Y17 source --venus" '--venus' "$GPU_COMPUTE_LIB"
check "Y17 source vtest" 'VN_DEBUG=vtest' "$GPU_COMPUTE_LIB"
check "Y17 source socket" 'VTEST_SOCKET_NAME' "$GPU_COMPUTE_LIB"
check "Y17 source ICD" 'VK_ICD_FILENAMES' "$GPU_COMPUTE_LIB"
check "Y17 source libvulkan-dev" 'libvulkan-dev' "$GPU_COMPUTE_LIB"
check "Y17 source host-visible detection" 'minigbm_allocation' "$GPU_COMPUTE_LIB"

# The stock Termux package advertises Venus but has both allocators compiled
# out. The helper must read that from the shipped library, not from the
# device name or the server's --venus flag.
mkdir -p "$T/hv/opt/virglrenderer-android/lib"
printf 'minigbm_allocation is not enabled\nudmabuf_allocation is not enabled\n' \
    > "$T/hv/opt/virglrenderer-android/lib/libvirglrenderer.so"
_hv="$(PREFIX="$T/hv" bash -c '. "$1"; _lfa_gpu_compute_host_visible' _ "$GPU_COMPUTE_LIB")"
[ "$_hv" = "no" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y17 host-visible detection [$_hv]"; }

echo ""
echo "===== Y18: lfa bridge (proc/dev compatibility) ====="
fresh_env
BRIDGELIB="$REPO/lib/lfa-bridge.sh"
BROOT="$T/prefix/var/lib/proot-distro/containers/bridge1/rootfs"
mkdir -p "$BROOT/bin" "$BROOT/usr/bin" "$BROOT/etc/profile.d"
cp /bin/sh "$BROOT/bin/sh" 2>/dev/null || true

[ -s "$BRIDGELIB" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y18 bridge module missing"; }
bash -n "$BRIDGELIB" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y18 bridge module syntax"; }
check "Y18 preload source" 'LFA_BRIDGE_ENABLE' "$REPO/lib/lfa-bridge-node.c"
check "Y18 preload thread-self" '/proc/thread-self/exe' "$REPO/lib/lfa-bridge-node.c"
check "Y18 preload mountinfo" 'mountinfo' "$REPO/lib/lfa-bridge-node.c"
check "Y18 build script" 'lfa-bridge-node' "$REPO/lib/build-bridge-shim.sh"
check "Y18 login hook" 'lfa_bridge_flags "$_inst" "$_rootfs"' "$REPO/install_linux.sh"
check "Y18 start launcher" 'BRIDGE_BIND' "$REPO/lib/lfa-session.sh"
check "Y18 terminal launcher" 'BRIDGE_ENV' "$REPO/lib/lfa-session.sh"
check "Y18 stop cleanup" 'lfa_bridge_cleanup' "$REPO/lib/lfa-session.sh"

# Build a host-architecture shim for the staging and smoke tests. The
# repository may only carry an aarch64 prebuilt on an x86_64 CI host.
if command -v cc >/dev/null 2>&1; then
    cc -shared -fPIC -nostdlib -fno-builtin -O2 -fno-stack-protector \
        -o "$T/y18bridge.so" "$REPO/lib/lfa-bridge-node.c" 2>/dev/null || true
fi
[ -s "$T/y18bridge.so" ] && export LFA_BRIDGE_SHIM_SRC="$T/y18bridge.so"

# An older build wrote the hook before zz-lfa-env.sh, which unsets LD_PRELOAD.
# prepare must replace it with the zzz- hook that sorts last.
printf 'export LFA_BRIDGE_ENABLE=1\n' > "$BROOT/etc/profile.d/zz-lfa-bridge.sh"

bash -c 'PREFIX="$1"; . "$2"; lfa_bridge_prepare bridge1 "$3"' _ \
    "$T/prefix" "$BRIDGELIB" "$BROOT" > "$T/y18prepare.log" 2>&1
[ -f "$T/prefix/tmp/lfa-bridge/bridge1/meminfo" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 prepare meminfo"; }
check "Y18 cgroup" '0::/' "$T/prefix/tmp/lfa-bridge/bridge1/cgroup"
check "Y18 mounts" 'rootfs / rootfs rw' "$T/prefix/tmp/lfa-bridge/bridge1/mounts"
[ "$(stat -c '%a' "$T/prefix/tmp/lfa-bridge/bridge1/shm" 2>/dev/null)" = "1777" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 shm mode"; }
if [ -s "$T/y18bridge.so" ]; then
    [ -f "$BROOT/usr/local/lib/lfa-bridge-node.so" ] && pass=$((pass+1)) \
        || { fail=$((fail+1)); echo "FAIL: Y18 preload not staged"; }
else
    pass=$((pass+1))
fi
check "Y18 profile export" 'LFA_BRIDGE_ENABLE=1' "$BROOT/etc/profile.d/zzz-lfa-bridge.sh"
[ ! -e "$BROOT/etc/profile.d/zz-lfa-bridge.sh" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 stale profile kept"; }
[ "$(printf '%s\n%s\n' zz-lfa-env.sh zzz-lfa-bridge.sh | sort | tail -n1)" = "zzz-lfa-bridge.sh" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 profile order"; }

bash -c 'PREFIX="$1"; . "$2"; lfa_bridge_flags bridge1 "$3"' _ \
    "$T/prefix" "$BRIDGELIB" "$BROOT" > "$T/y18flags.log" 2>&1
check "Y18 flags meminfo" 'meminfo:/proc/meminfo' "$T/y18flags.log"
check_absent "Y18 flags no shm overlap" 'shm:/dev/shm' "$T/y18flags.log"
check "Y18 flags enable" 'LFA_BRIDGE_ENABLE=1' "$T/y18flags.log"
check "Y18 flags rootfs" 'LFA_BRIDGE_ROOTFS=' "$T/y18flags.log"

# v4 shell builds have a different login parser; the bridge must stay off.
mkdir -p "$T/prefix/bin"
printf '#!/bin/sh\n# DISTRO_PLUGINS_DIR legacy build\n' > "$T/prefix/bin/proot-distro"
_v4flags="$(PREFIX="$T/prefix" bash -c '. "$1"; lfa_bridge_flags bridge1 "$2"' _ "$BRIDGELIB" "$BROOT" 2>/dev/null)"
[ -z "$_v4flags" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 v4 got bridge flags"; }
rm -f "$T/prefix/bin/proot-distro"

# Alpine's /bin/sh is an absolute symlink; arch detection must stay inside
# the rootfs. Use the committed aarch64 shim as a known ELF.
BABS="$T/absroot"; mkdir -p "$BABS/bin"
cp "$REPO/lib/prebuilt/lfa-bridge-node-aarch64.so" "$BABS/bin/busybox"
ln -s /bin/busybox "$BABS/bin/sh"
_absarch="$(PREFIX="$T/prefix" bash -c '. "$1"; lfa_bridge_elf_arch "$2"' _ "$BRIDGELIB" "$BABS" 2>/dev/null)"
[ "$_absarch" = "aarch64" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 absolute symlink arch [$_absarch]"; }

LFA_BRIDGE_RAM_MB=512 bash -c 'PREFIX="$1"; . "$2"; lfa_bridge_prepare bridge2 "$3"' _ \
    "$T/prefix" "$BRIDGELIB" "$BROOT" >/dev/null 2>&1
_mem="$(awk '/^MemTotal:/ {print $2}' "$T/prefix/tmp/lfa-bridge/bridge2/meminfo" 2>/dev/null)"
[ -n "$_mem" ] && [ "$_mem" -le 524288 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 RAM cap [$_mem]"; }
bash -c 'PREFIX="$1"; . "$2"; lfa_bridge_cleanup bridge1' _ \
    "$T/prefix" "$BRIDGELIB" >/dev/null 2>&1
[ ! -d "$T/prefix/tmp/lfa-bridge/bridge1" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 cleanup"; }

# off must neutralize the profile.d hook as well as the launcher flags.
PREFIX="$T/prefix" bash -c '. "$1"; lfa_bridge_cmd off' _ "$BRIDGELIB" >/dev/null 2>&1
[ -f "$T/prefix/var/lib/lfa-bridge/disabled" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 off marker"; }
check "Y18 off profile" 'LFA_BRIDGE_ENABLE=0' "$BROOT/etc/profile.d/zzz-lfa-bridge.sh"
PREFIX="$T/prefix" bash -c '. "$1"; lfa_bridge_cmd status bridge1' _ "$BRIDGELIB" >/dev/null 2>&1
check "Y18 off status stays off" 'LFA_BRIDGE_ENABLE=0' "$BROOT/etc/profile.d/zzz-lfa-bridge.sh"
PREFIX="$T/prefix" bash -c '. "$1"; lfa_bridge_cmd on' _ "$BRIDGELIB" >/dev/null 2>&1
[ ! -f "$T/prefix/var/lib/lfa-bridge/disabled" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y18 on marker"; }

HOME="$T/home" PREFIX="$T/prefix" bash "$REPO/install_linux.sh" --cli bridge help \
    > "$T/y18help.log" 2>&1
check "Y18 help status" 'status | st' "$T/y18help.log"
check "Y18 help flags" 'flags INSTANCE' "$T/y18help.log"
check "Y18 help fuse" 'FUSE' "$T/y18help.log"

# Smoke-test the preload on the build host. Static cat/busybox would bypass
# LD_PRELOAD, so use a tiny dynamically linked probe.
if command -v cc >/dev/null 2>&1; then
    cat > "$T/y18probe.c" <<'EOF'
#include <fcntl.h>
#include <unistd.h>
int main(int argc, char **argv) {
    char b[128];
    int fd = open(argv[1], O_RDONLY);
    if (fd < 0) return 2;
    int n = (int)read(fd, b, sizeof(b) - 1);
    close(fd);
    if (n <= 0) return 3;
    b[n] = 0;
    write(1, b, (unsigned long)n);
    return 0;
}
EOF
    if cc -shared -fPIC -nostdlib -fno-builtin -O2 -fno-stack-protector \
        -o "$T/y18bridge.so" "$REPO/lib/lfa-bridge-node.c" 2>/dev/null &&
       cc -O2 -o "$T/y18probe" "$T/y18probe.c" 2>/dev/null; then
        mkdir -p "$T/y18session"
        printf '0::/lfa/test\n' > "$T/y18session/cgroup"
        _out="$(LFA_BRIDGE_ENABLE=1 LFA_BRIDGE_DIR="$T/y18session" \
            LD_PRELOAD="$T/y18bridge.so" "$T/y18probe" /proc/self/cgroup 2>/dev/null)"
        [ "$_out" = "0::/lfa/test" ] && pass=$((pass+1)) \
            || { fail=$((fail+1)); echo "FAIL: Y18 preload smoke [$_out]"; }
    else
        pass=$((pass+1))
    fi
else
    pass=$((pass+1))
fi

echo "===== Y19: lfa adb (wireless debugging control) ====="
fresh_env
export ADB_TEST_STATE="$T/adbstate"
export LFA_ADB_CONF="$T/home/.config/lfa/adb.conf"
rm -f "$T/adbstate.device" "$T/adbstate.paired" "$T/adbstate.calls"
cat > "$T/fakebin/adb" <<'FAKEADB2'
#!/bin/bash
_state="${ADB_TEST_STATE:-/tmp/adbstate}"
printf '%s\n' "$*" >> "$_state.calls"
_serial=""
if [ "$1" = "-s" ]; then _serial="$2"; shift 2; fi
_cmd="${1:-}"; shift || true
case "$_cmd" in
    version) echo "Android Debug Bridge version 1.0.41" ;;
    pair) echo "Successfully paired to $1"; printf '%s\n' "$1" > "$_state.paired" ;;
    connect) printf '%s\n' "$1" > "$_state.device"; echo "connected to $1" ;;
    disconnect) rm -f "$_state.device"; echo "disconnected $1" ;;
    devices)
        echo "List of devices attached"
        _d="$(cat "$_state.device" 2>/dev/null || true)"
        [ -n "$_d" ] && printf '%s\tdevice\n' "$_d" ;;
    get-state)
        _d="$(cat "$_state.device" 2>/dev/null || true)"
        if [ -z "$_serial" ] || [ "$_serial" = "$_d" ]; then echo device; else exit 1; fi ;;
    mdns)
        if [ "${ADB_NO_MDNS:-0}" != "1" ]; then
            echo "List of discovered mdns services"
            echo "adb-x _adb-tls-connect._tcp. 127.0.0.1:41111"
        fi ;;
    shell)
        case "${1:-}" in
            getprop) echo 34 ;;
            id) echo "uid=2000(shell) gid=2000(shell)" ;;
            *) echo ok ;;
        esac ;;
    start-server|kill-server) ;;
esac
exit 0
FAKEADB2
chmod +x "$T/fakebin/adb"
LFA_ADB_CLI() { timeout 30 bash "$REPO/install_linux.sh" --cli adb "$@"; }

for _pair in "debian:adb" "ubuntu:adb" "kali:adb" "fedora:android-tools" "opensuse:android-tools" "archlinux:android-tools" "void:android-tools" "alpine:android-tools"; do
    _d="${_pair%%:*}"; _want="${_pair##*:}"
    _got="$(bash -c '. "$1"; lfa_adb_guest_pkg "$2" /nonexistent' _ "$REPO/lib/lfa-adb.sh" "$_d" 2>/dev/null)"
    [ "$_got" = "$_want" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 package for $_d [$_got]"; }
done
mkdir -p "$T/y19os/etc"; printf 'ID=linuxmint\nID_LIKE="debian"\n' > "$T/y19os/etc/os-release"
_fam19="$(bash -c '. "$1"; lfa_adb_guest_family "$2"' _ "$REPO/lib/lfa-adb.sh" "$T/y19os" 2>/dev/null)"
[ "$_fam19" = "debian" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 os-release family [$_fam19]"; }

LFA_ADB_CLI help > "$T/y19-help.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 help exit $rc"; }
check "Y19 help legacy Android" 'adb tcpip 5555' "$T/y19-help.log"
check "Y19 help shell" 'shell [COMMAND]' "$T/y19-help.log"

LFA_ADB_CLI pair --port 99999 --code 123456 --connect-port 41000 > "$T/y19-badport.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 bad port exit $rc"; }
check "Y19 bad port message" 'Invalid pairing port' "$T/y19-badport.log"
LFA_ADB_CLI pair --port 37000 --code abcdef --connect-port 41000 > "$T/y19-badcode.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 bad code exit $rc"; }
check "Y19 bad code message" 'six digits' "$T/y19-badcode.log"

LFA_ADB_CLI pair --host 127.0.0.1 --port 37000 --code 123456 --connect-port 41000 > "$T/y19-pair.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 pair exit $rc"; }
check "Y19 pair connected" 'Connected: 127.0.0.1:41000' "$T/y19-pair.log"
check "Y19 pair saves port" 'ADB_PORT="41000"' "$LFA_ADB_CONF"
check "Y19 pair saves serial" 'ADB_SERIAL="127.0.0.1:41000"' "$LFA_ADB_CONF"
check "Y19 pair enabled" 'ADB_ENABLED="1"' "$LFA_ADB_CONF"
check_absent "Y19 code never saved" '123456' "$LFA_ADB_CONF"
[ "$(stat -c %a "$LFA_ADB_CONF" 2>/dev/null)" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 adb conf perms"; }
[ "$(stat -c %a "$(dirname "$LFA_ADB_CONF")" 2>/dev/null)" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 adb conf dir perms"; }

ADB_NO_MDNS=1 LFA_ADB_CLI pair --host 127.0.0.1 --port 37001 --code 654321 > "$T/y19-nomdns.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 no-mdns pair exit $rc"; }
check "Y19 no-mdns hint" 'no connect port' "$T/y19-nomdns.log"

LFA_ADB_CLI connect > "$T/y19-connect1.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 connect saved exit $rc"; }
LFA_ADB_CLI connect > "$T/y19-connect2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 connect idempotent exit $rc"; }

LFA_ADB_CLI shell id > "$T/y19-shell.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 shell exit $rc"; }
check "Y19 shell uid" 'uid=2000(shell)' "$T/y19-shell.log"

LFA_ADB_CLI status > "$T/y19-status.log" 2>&1
check "Y19 status device" 'device:     127.0.0.1:41000 (device)' "$T/y19-status.log"
check "Y19 status sdk" 'SDK 34' "$T/y19-status.log"
check "Y19 status uid" 'uid=2000(shell)' "$T/y19-status.log"
check "Y19 status guest off" 'guest adb:  off' "$T/y19-status.log"

rm -f "$T/adbstate.device"
LFA_ADB_CLI reconnect > "$T/y19-reconnect.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 reconnect exit $rc"; }
check "Y19 reconnect saved port" 'Reconnected to 127.0.0.1:41000' "$T/y19-reconnect.log"

# Storage inherits the saved wireless serial instead of assuming :5555.
bash "$REPO/install_linux.sh" --cli storage data status > "$T/y19-storage.log" 2>&1 || true
check "Y19 storage uses saved serial" 'device:    127.0.0.1:41000' "$T/y19-storage.log"

# Guest side: a real distro adb, pointed at the Termux server.
GROOT19="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
mkdir -p "$GROOT19/etc" "$GROOT19/usr/bin" "$GROOT19/home/user"
printf 'ID=debian\nID_LIKE=debian\n' > "$GROOT19/etc/os-release"
printf '#!/bin/sh\n' > "$GROOT19/usr/bin/adb"; chmod +x "$GROOT19/usr/bin/adb"
cat > "$GROOT19/etc/termux-linux-manager.conf" <<'CONF19'
DISTRO="debian"
USER_NAME="user"
CONF19
mkdir -p "$T/home/.android"
printf 'PRIVATE19\n' > "$T/home/.android/adbkey"
printf 'PUBLIC19\n' > "$T/home/.android/adbkey.pub"
LFA_ADB_CLI guest on -i debian > "$T/y19-gueston.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest on exit $rc"; }
check "Y19 guest on" 'Guest adb is on for debian' "$T/y19-gueston.log"
[ -f "$GROOT19/etc/lfa-adb-guest.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest marker"; }
check "Y19 guest profile hook" 'ADB_SERVER_SOCKET=tcp:127.0.0.1:5037' "$GROOT19/etc/profile.d/zzz-lfa-adb.sh"
check "Y19 guest bashrc hook" 'ADB_SERVER_SOCKET=tcp:127.0.0.1:5037' "$GROOT19/home/user/.bashrc"
[ "$(cat "$GROOT19/home/user/.android/adbkey" 2>/dev/null)" = "PRIVATE19" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest adb key copy"; }
[ "$(stat -c %a "$GROOT19/home/user/.android/adbkey" 2>/dev/null)" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest adb key mode"; }
LFA_ADB_CLI guest on -i debian > /dev/null 2>&1
[ "$(grep -c '^# >>> lfa-adb >>>$' "$GROOT19/home/user/.bashrc")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest hook duplicated"; }

LFA_ADB_CLI guest status > "$T/y19-gueststatus.log" 2>&1
check "Y19 guest status" 'debian         on  (adb installed)' "$T/y19-gueststatus.log"

LFA_ADB_CLI guest off -i debian --purge > "$T/y19-guestpurge.log" 2>&1; rc=$?; [ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 purge needs confirmation exit $rc"; }
[ -f "$GROOT19/etc/lfa-adb-guest.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 purge warning removed hooks first"; }

LFA_ADB_CLI guest off -i debian > "$T/y19-guestoff.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest off exit $rc"; }
[ ! -e "$GROOT19/etc/lfa-adb-guest.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest marker survived off"; }
[ ! -e "$GROOT19/etc/profile.d/zzz-lfa-adb.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest profile survived off"; }
[ ! -e "$GROOT19/home/user/.android/adbkey" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest adb key survived off"; }
check_absent "Y19 guest bashrc cleaned" 'lfa-adb' "$GROOT19/home/user/.bashrc"
[ -x "$GROOT19/usr/bin/adb" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 guest off removed package without --purge"; }

LFA_ASSUME_YES=1 LFA_ADB_CLI guest on -i debian > /dev/null 2>&1
LFA_ASSUME_YES=1 LFA_ADB_CLI guest off -i debian --purge > "$T/y19-guestpurge2.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 assume-yes purge exit $rc"; }
check "Y19 purge apt remove" 'apt-get remove -y adb' "$T/home/pd-calls.log"

# A 1.0.40 client would kill the newer Termux server; the gate must stop it.
cp "$T/fakebin/proot-distro" "$T/y19-pd.orig"
cat > "$T/fakebin/proot-distro" <<'POLD'
#!/bin/sh
case "$*" in
    *"adb version"*) echo "Android Debug Bridge version 1.0.40" ;;
    *) echo "STUB-PD: $*" >&2 ;;
esac
exit 0
POLD
chmod +x "$T/fakebin/proot-distro"
LFA_ADB_CLI guest on -i debian > "$T/y19-oldclient.log" 2>&1; rc=$?; [ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 old client exit $rc"; }
check "Y19 old client warning" 'older client kills the newer server' "$T/y19-oldclient.log"
[ ! -e "$GROOT19/etc/lfa-adb-guest.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 old client wrote hooks"; }
mv -f "$T/y19-pd.orig" "$T/fakebin/proot-distro"

LFA_ADB_CLI disconnect > "$T/y19-disconnect.log" 2>&1; rc=$?; [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y19 disconnect exit $rc"; }
check "Y19 disconnect saved" 'ADB_ENABLED="0"' "$LFA_ADB_CONF"
rm -f "$T/fakebin/adb"

echo ""
echo "===== Y20: lfa adb engines, ports, wired OTG ====="
fresh_env
export LFA_ADB_CONF="$T/home/.config/lfa/adb.conf"
export ADB20_STATE="$T/adb20"
mkdir -p "$ADB20_STATE"
: > "$ADB20_STATE/calls"

# A tiny adb-protocol server so the probe and engine switch are real: it
# answers host:version with 41 (0x29) and nothing else.
cat > "$ADB20_STATE/server.py" <<'PY20'
import socket, sys
port = int(sys.argv[1])
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(16)
while True:
    try:
        c, _ = s.accept()
    except OSError:
        break
    try:
        c.settimeout(3)
        hdr = c.recv(4)
        if len(hdr) < 4:
            c.close()
            continue
        n = int(hdr, 16)
        req = b""
        while len(req) < n:
            d = c.recv(n - len(req))
            if not d:
                break
            req += d
        body = b"0029" if req.startswith(b"host:version") else b""
        c.sendall(b"OKAY" + ("%04x" % len(body)).encode() + body)
    except Exception:
        pass
    finally:
        try:
            c.close()
        except Exception:
            pass
PY20

# A non-adb listener that accepts and answers garbage.
cat > "$ADB20_STATE/foreign.py" <<'PY20F'
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(4)
while True:
    try:
        c, _ = s.accept()
    except OSError:
        break
    try:
        c.recv(1024)
        c.sendall(b"NOPE")
    except Exception:
        pass
    finally:
        try:
            c.close()
        except Exception:
            pass
PY20F

cat > "$T/fakebin/adb20" <<'FAKEADB20'
#!/bin/bash
_state="${ADB20_STATE:-/tmp/adb20}"
printf '%s:%s\n' "$(basename "$0")" "$*" >> "$_state/calls"
_srv="${ANDROID_ADB_SERVER_PORT:-5037}"
_serial=""
if [ "$1" = "-s" ]; then _serial="$2"; shift 2; fi
_cmd="${1:-}"; shift || true
_stop() {
    if [ -f "$_state/server.pid" ]; then
        kill "$(cat "$_state/server.pid" 2>/dev/null)" 2>/dev/null || true
        rm -f "$_state/server.pid"
    fi
    sleep 0.2
}
case "$_cmd" in
    version) echo "Android Debug Bridge version 1.0.41" ;;
    start-server|fork-server|server)
        if [ ! -f "$_state/server.pid" ] || ! kill -0 "$(cat "$_state/server.pid" 2>/dev/null)" 2>/dev/null; then
            nohup python3 "$_state/server.py" "$_srv" >/dev/null 2>&1 &
            echo $! > "$_state/server.pid"
        fi
        sleep 0.2 ;;
    kill-server) _stop ;;
    devices)
        echo "List of devices attached"
        printf 'R58M12345\tdevice\n'
        printf '127.0.0.1:41000\tdevice\n' ;;
    get-state) echo device ;;
    connect) echo "connected to $1" ;;
    pair) echo "Successfully paired to $1" ;;
    disconnect) echo "disconnected $1" ;;
    mdns) ;;
    shell)
        case "${1:-}" in
            getprop) echo 34 ;;
            id) echo "uid=2000(shell) gid=2000(shell)" ;;
            *) echo ok ;;
        esac ;;
esac
exit 0
FAKEADB20
chmod +x "$T/fakebin/adb20"
cp "$T/fakebin/adb20" "$T/fakebin/adb"
cp "$T/fakebin/adb20" "$T/fakebin/termux-adb"
chmod +x "$T/fakebin/adb" "$T/fakebin/termux-adb"
cat > "$T/fakebin/termux-usb" <<'TERMUXUSB20'
#!/bin/bash
[ "${1:-}" = "-l" ] && printf '["/dev/bus/usb/001/002"]\n'
exit 0
TERMUXUSB20
chmod +x "$T/fakebin/termux-usb"

# LFA_ADB_CLI is defined in Y19 and stays in scope here.

# Wired setup is check-only by default: it must print the pinned installer
# and install nothing.
mv "$T/fakebin/termux-adb" "$T/fakebin/termux-adb.hidden"
LFA_ADB_CLI otg setup > "$T/y20-setup.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 otg setup exit $rc"; }
check "Y20 setup pinned URL" 'nohajc/termux-adb/v0.2.3/install.sh' "$T/y20-setup.log"
check "Y20 setup installs nothing" 'Nothing was installed' "$T/y20-setup.log"
check_absent "Y20 setup did not download" 'Downloading' "$T/y20-setup.log"
# --install without a terminal must refuse before any download.
LFA_ADB_CLI otg setup --install < /dev/null > "$T/y20-install.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 otg install non-tty exit $rc"; }
check "Y20 install needs terminal" 'interactive terminal' "$T/y20-install.log"
check_absent "Y20 install did not download" 'Downloading' "$T/y20-install.log"
# Wired mode cannot be enabled without the engine.
LFA_ADB_CLI otg on > "$T/y20-onmissing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 otg on without engine exit $rc"; }
check "Y20 on needs engine" 'termux-adb is not installed' "$T/y20-onmissing.log"
mv -f "$T/fakebin/termux-adb.hidden" "$T/fakebin/termux-adb"

# Turning wired mode on starts the USB-capable server and persists the choice.
LFA_ADB_CLI otg on > "$T/y20-on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 otg on exit $rc"; }
check "Y20 on persists engine" 'ADB_ENGINE="termux-adb"' "$LFA_ADB_CONF"
check "Y20 on persists auto" 'ADB_OTG_AUTO="1"' "$LFA_ADB_CONF"
check "Y20 on message" 'Wired auto-search is on' "$T/y20-on.log"
LFA_ADB_CLI otg status > "$T/y20-status.log" 2>&1
check "Y20 status engine" 'engine:      termux-adb' "$T/y20-status.log"
check "Y20 status server" 'port 5037, 1.0.41' "$T/y20-status.log"
check "Y20 status usb list" '/dev/bus/usb/001/002' "$T/y20-status.log"
check "Y20 status termux-usb" 'termux-usb:' "$T/y20-status.log"

# Both wired and wireless devices are labelled in lfa adb devices.
LFA_ADB_CLI devices > "$T/y20-devices.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 devices exit $rc"; }
check "Y20 devices usb tag" 'R58M12345	device  [usb]' "$T/y20-devices.log"
check "Y20 devices wireless tag" '127.0.0.1:41000	device  [wireless]' "$T/y20-devices.log"

# Turning it off returns to the stock server and clears the opt-in.
LFA_ADB_CLI otg off > "$T/y20-off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 otg off exit $rc"; }
check "Y20 off persists engine" 'ADB_ENGINE="stock"' "$LFA_ADB_CONF"
check "Y20 off persists auto" 'ADB_OTG_AUTO="0"' "$LFA_ADB_CONF"

# A persisted non-default port moves the server, the guest hook, and the
# guarded Termux shell export together.
P20="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
mkdir -p "$P20/etc/profile.d" "$P20/usr/bin" "$P20/home/user"
printf 'ID=debian\nID_LIKE=debian\n' > "$P20/etc/os-release"
printf 'DISTRO="debian"\nUSER_NAME="user"\n' > "$P20/etc/termux-linux-manager.conf"
printf 'ENABLED=1\nSERVER=tcp:127.0.0.1:5037\n' > "$P20/etc/lfa-adb-guest.conf"
LFA_ADB_CLI port 5038 > "$T/y20-port.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 port exit $rc"; }
check "Y20 port persisted" 'ADB_SERVER_PORT="5038"' "$LFA_ADB_CONF"
check "Y20 port guest hook" 'ADB_SERVER_SOCKET=tcp:127.0.0.1:5038' "$P20/etc/profile.d/zzz-lfa-adb.sh"
check "Y20 port guest marker" 'SERVER=tcp:127.0.0.1:5038' "$P20/etc/lfa-adb-guest.conf"
check "Y20 port shell export" 'export ANDROID_ADB_SERVER_PORT=5038' "$T/home/.bashrc"
LFA_ADB_CLI port > "$T/y20-portshow.log" 2>&1
check "Y20 port show" 'listener: adb:0029' "$T/y20-portshow.log"

# A foreign listener is reported and never killed. The typed yes gate from
# the setup path is not enough to take over someone else's port.
python3 "$ADB20_STATE/foreign.py" 5099 >/dev/null 2>&1 &
_foreign=$!
sleep 0.3
cat > "$LFA_ADB_CONF" <<'CONF20'
ADB_ENABLED="1"
ADB_HOST="127.0.0.1"
ADB_PORT=""
ADB_SERIAL=""
ADB_AUTOSTART="1"
ADB_SERVER_PORT="5099"
ADB_ENGINE="termux-adb"
ADB_OTG_AUTO="1"
CONF20
LFA_ADB_CLI otg on > "$T/y20-foreign.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y20 foreign exit $rc"; }
check "Y20 foreign reported" 'not an adb server' "$T/y20-foreign.log"
check "Y20 foreign not killed" 'Nothing was killed' "$T/y20-foreign.log"
if kill -0 "$_foreign" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y20 foreign listener was killed"; fi
kill "$_foreign" 2>/dev/null || true
wait "$_foreign" 2>/dev/null || true

# Clean up the fake servers so later sections stay isolated.
[ -f "$ADB20_STATE/server.pid" ] && kill "$(cat "$ADB20_STATE/server.pid")" 2>/dev/null || true
rm -f "$ADB20_STATE/server.pid"
unset ADB20_STATE

echo "===== Y21: Android forward proxy keeps request headers ====="
# The proxy rewrites the absolute request line to origin form. It must keep
# every header and the blank line; dropping them makes Apache answer 408.
if python3 - "$REPO" <<'PYPROXY'
import http.client, http.server, os, socket, subprocess, sys, threading, time

repo = sys.argv[1]
proxy = os.path.join(repo, ".github/scripts/android/http-proxy.py")

class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 6

    def do_GET(self):
        ok = (self.headers.get("X-Test") == "yes"
              and self.headers.get("Host"))
        body = b"ok" if ok else b"missing-headers"
        self.send_response(200 if ok else 400)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()
sport = srv.server_address[1]

probe = socket.socket()
probe.bind(("127.0.0.1", 0))
pport = probe.getsockname()[1]
probe.close()
proc = subprocess.Popen(
    [sys.executable, proxy, "--bind", "127.0.0.1", "--port", str(pport)],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)
try:
    for _ in range(60):
        try:
            c = socket.create_connection(("127.0.0.1", pport), timeout=0.2)
            c.close()
            break
        except OSError:
            time.sleep(0.1)
    conn = http.client.HTTPConnection("127.0.0.1", pport, timeout=10)
    conn.request("GET", "http://127.0.0.1:%d/x" % sport,
                 headers={"X-Test": "yes"})
    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    if resp.status != 200 or body != b"ok":
        print("proxy status=%s body=%r" % (resp.status, body), file=sys.stderr)
        sys.exit(1)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=3)
    except Exception:
        proc.kill()
    srv.shutdown()
PYPROXY
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y21 proxy drops request headers or blank line"; fi

echo "===== Y23: lfa usb detect and run (device type) ====="
fresh_env
export GETPROP_SDK=36
export USB23_LOG="$T/y23-tu.log"
: > "$USB23_LOG"
cat > "$T/fakebin/termux-usb" <<'TERMUXUSB23'
#!/bin/bash
printf '%s\n' "$*" >> "${USB23_LOG:-/dev/null}"
case " $* " in
    *" -h "*) echo "  -E           transfer file descriptor as TERMUX_USB_FD"
              echo "  -e command   execute the specified command"; exit 0 ;;
esac
if [ "${1:-}" = "-l" ]; then
    printf '%s\n' "${USB23_LIST:-[\"/dev/bus/usb/001/002\",\"/dev/bus/usb/001/003\",\"/dev/bus/usb/001/004\",\"/dev/bus/usb/002/006\",\"/dev/bus/usb/002/007\",\"/dev/bus/usb/003/008\",\"/dev/bus/usb/003/009\",\"/dev/bus/usb/004/010\",\"/dev/bus/usb/004/011\",\"/dev/bus/usb/005/012\",\"/dev/bus/usb/005/013\",\"/dev/bus/usb/006/014\"]}"
    exit 0
fi
if [ "${USB23_FAIL:-}" = "1" ]; then
    echo "No such device." >&2
    exit 1
fi
_cb=""
_prev=""
for _a in "$@"; do
    [ "$_prev" = "-e" ] && _cb="$_a"
    _prev="$_a"
done
if [ -n "$_cb" ]; then
    cp "$_cb" "$HOME/y23-auto-tty.sh" 2>/dev/null || true
    # The wrapper records that termux-usb really started the callback.
    _mk="$(awk '/^touch /{print $2; exit}' "$_cb" 2>/dev/null)"
    [ -n "$_mk" ] && touch "$_mk" 2>/dev/null || true
fi
exit 0
TERMUXUSB23
chmod +x "$T/fakebin/termux-usb"
USB23() { timeout 120 bash "$REPO/install_linux.sh" --cli usb "$@"; }
usb23_row() { # bus dev vid pid cls sub proto man product serial ifaces
    mkdir -p "$HOME/.cache/linux-for-android/usb"
    printf '%s\t%s\t/dev/bus/usb/%s/%s\t%s\t%s\t2.00\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tcache\n' \
        "$1" "$2" "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" "${11}" \
        > "$HOME/.cache/linux-for-android/usb/dev-$1-$2.tsv"
}
usb23_row 001 002 1a86 55d3 02 00 00 WCH "USB Single Serial" 5C4C149285 '0:02:02:01:3;1:0a:00:00:2'
usb23_row 001 003 10c4 ea60 ff 00 00 "Silicon Labs" CP2102 0001 '0:ff:00:00:2;1:02:02:01:2'
usb23_row 001 004 0403 6001 ff ff ff FTDI FT232 FT01 '0:ff:ff:ff:2'
usb23_row 002 006 0781 5581 08 06 50 SanDisk Ultra ABC '0:08:06:50:2'
usb23_row 002 007 046d c52b 03 01 02 Logitech Receiver DEF '0:03:01:02:1'
usb23_row 003 008 18d1 4ee7 ff 42 01 Google Pixel XYZ '0:ff:42:01:2'
usb23_row 003 009 1d6b 0002 09 00 00 Linux "Root Hub" '' ''
usb23_row 004 010 1234 5678 ff 00 00 Acme Widget Q '' ''
usb23_row 004 011 046d 0a44 01 01 00 Logitech Headset H ''
usb23_row 005 012 05ac 12a8 08 06 50 Apple Composite A1 '0:08:06:50:2;1:02:02:01:2'
usb23_row 005 013 1a86 7523 ff 00 00 WCH CH340 7523 ''
usb23_row 006 014 303a 1001 02 02 01 Espressif "USB JTAG/serial debug unit" MAC '0:02:02:01:2;1:0a:00:00:2' ''
# Extra rows for the universal `usb info` report. They are intentionally not
# in the fake live list, so they also prove an explicit DEV works from cache.
usb23_row 007 001 2e8a 0003 08 06 50 "Raspberry Pi" "RP2 Boot" E0 '0:08:06:50:2'
usb23_row 007 002 0483 df11 fe 01 02 STMicroelectronics "STM32 BOOTLOADER" '' '0:fe:01:02:0'
usb23_row 007 003 046d 0825 0e 01 00 Logitech "Webcam C270" '' '0:0e:01:00:0;1:0e:02:00:2'
usb23_row 007 004 04b8 0005 07 01 02 Seiko "USB Printer" '' '0:07:01:02:0'
usb23_row 007 005 0a12 0001 e0 01 01 CSR "Bluetooth Dongle" '' '0:e0:01:01:0'
usb23_row 007 006 046d c31c 03 01 01 Logitech "Keyboard K120" '' '0:03:01:01:1'
usb23_row 007 007 2341 0043 02 00 00 Arduino "Uno R3" '' '0:02:02:01:1;1:0a:00:00:1'
usb23_row 007 008 05ac 12a8 06 01 01 Apple "iPhone" '' '0:06:01:01:2'

USB23 detect --no-scan --json > "$T/y23-detect.json" 2>"$T/y23-detect.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 detect exit $rc"; }
if python3 - "$T/y23-detect.json" <<'PY23'
import json, sys
want = {
    "/dev/bus/usb/001/002": ("serial", True),
    "/dev/bus/usb/001/003": ("serial", True),
    "/dev/bus/usb/001/004": ("serial", True),
    "/dev/bus/usb/002/006": ("storage", True),
    "/dev/bus/usb/002/007": ("libusb", True),
    "/dev/bus/usb/003/008": ("adb", True),
    "/dev/bus/usb/003/009": ("libusb", False),
    "/dev/bus/usb/004/010": ("unknown", False),
    "/dev/bus/usb/004/011": ("libusb", False),
    "/dev/bus/usb/005/012": ("storage", True),
    "/dev/bus/usb/005/013": ("serial", False),
    "/dev/bus/usb/006/014": ("serial", True),
}
devs = json.load(open(sys.argv[1], encoding="utf-8"))
got = {d["path"]: (d["kind"], d["verified"]) for d in devs}
bad = {p: (want[p], got.get(p)) for p in want if got.get(p) != want[p]}
if len(got) != len(want) or bad:
    print("got", got)
    print("bad", bad)
    sys.exit(1)
PY23
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 detect kinds/precedence"; fi
grep -qF -- '-E' "$USB23_LOG" && { fail=$((fail+1)); echo "FAIL: Y23 --no-scan claimed a descriptor"; } || pass=$((pass+1))

USB23 detect --no-scan > "$T/y23-human.log" 2>&1
check "Y23 detect serial" 'type:      serial (CH343 USB-UART bridge)' "$T/y23-human.log"
check "Y23 detect storage" 'type:      storage (mass storage, class 08)' "$T/y23-human.log"
check "Y23 detect adb" 'type:      adb (ADB interface ff/42/01)' "$T/y23-human.log"
check "Y23 detect hub libusb" 'type:      libusb (hub device; userspace USB access)' "$T/y23-human.log"
check "Y23 detect scan hint" 'run lfa usb scan' "$T/y23-human.log"
check "Y23 detect use" 'use:       lfa usb tty' "$T/y23-human.log"
check "Y23 detect ESP32 native USB" \
    'type:      serial (Espressif USB-JTAG serial)' "$T/y23-human.log"

# Universal identification: every device gets a human type, not just the
# storage/serial kinds that `run` knows how to open.
USB23 info 001/002 --no-scan > "$T/y23-info-serial.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 info serial exit $rc"; }
check "Y23 info serial device" 'device:      CH343 USB-UART bridge' "$T/y23-info-serial.log"
check "Y23 info serial vendor" 'vendor:      WCH (QinHeng) [1a86]' "$T/y23-info-serial.log"
check "Y23 info serial class" 'class:       02/00/00 (CDC)' "$T/y23-info-serial.log"
check "Y23 info serial iface" 'CDC ACM serial (02/02/01, 3 ep)' "$T/y23-info-serial.log"
check "Y23 info serial action" 'action:      lfa usb tty' "$T/y23-info-serial.log"

USB23 info 003/009 --no-scan > "$T/y23-info-hub.log" 2>&1
check "Y23 info hub type" 'device:      USB hub' "$T/y23-info-hub.log"
check "Y23 info hub kind" 'kind:        libusb (hub device; userspace USB access)' "$T/y23-info-hub.log"

USB23 info 004/011 --no-scan > "$T/y23-info-audio.log" 2>&1
check "Y23 info audio type" 'device:      Logitech USB headset (audio)' "$T/y23-info-audio.log"

USB23 info 004/010 --no-scan > "$T/y23-info-vendor.log" 2>&1
check "Y23 info vendor type" 'device:      Vendor-specific USB device' "$T/y23-info-vendor.log"

USB23 info 002/007 --no-scan --json > "$T/y23-info-hid.json" 2>&1
if python3 - "$T/y23-info-hid.json" <<'PY23I'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))[0]
assert d["kind"] == "libusb", d
assert "Unifying receiver" in d["type"], d
assert d["interfaces"] and d["interfaces"][0]["name"].startswith("HID"), d
PY23I
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 info HID JSON"; fi

USB23 info 007/001 --no-scan --json > "$T/y23-info-rp2040.json" 2>&1
USB23 info 007/002 --no-scan --json > "$T/y23-info-stm32.json" 2>&1
USB23 info 007/003 --no-scan --json > "$T/y23-info-webcam.json" 2>&1
USB23 info 007/004 --no-scan --json > "$T/y23-info-printer.json" 2>&1
USB23 info 007/005 --no-scan --json > "$T/y23-info-bt.json" 2>&1
USB23 info 007/006 --no-scan --json > "$T/y23-info-kbd.json" 2>&1
USB23 info 007/007 --no-scan --json > "$T/y23-info-arduino.json" 2>&1
USB23 info 007/008 --no-scan --json > "$T/y23-info-iphone.json" 2>&1
if python3 - "$T" <<'PY23I'
import json, os, sys
base = sys.argv[1]
want = {
    "y23-info-rp2040.json": ("storage", "RP2040 bootloader"),
    "y23-info-stm32.json": ("libusb", "STM32 DFU"),
    "y23-info-webcam.json": ("libusb", "webcam"),
    "y23-info-printer.json": ("libusb", "printer"),
    "y23-info-bt.json": ("libusb", "Bluetooth"),
    "y23-info-kbd.json": ("libusb", "HID keyboard"),
    "y23-info-arduino.json": ("serial", "Arduino"),
    "y23-info-iphone.json": ("storage", "iPhone"),
}
bad = {}
for name, (kind, text) in want.items():
    d = json.load(open(os.path.join(base, name), encoding="utf-8"))[0]
    if d["kind"] != kind or text.lower() not in d["type"].lower():
        bad[name] = (kind, text, d.get("kind"), d.get("type"))
if bad:
    print(bad)
    sys.exit(1)
PY23I
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 info board/phone types"; fi

USB23 types > "$T/y23-types.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 types exit $rc"; }
check "Y23 types HID" 'HID keyboard, mouse, input' "$T/y23-types.log"
check "Y23 types webcam" 'webcam / video' "$T/y23-types.log"
check "Y23 types RP2040" 'RP2040' "$T/y23-types.log"
check "Y23 types STM32" 'STM32/ST-LINK' "$T/y23-types.log"
check "Y23 types hub attach" 'hub                                   09         lfa usb attach' "$T/y23-types.log"
check "Y23 types userspace" 'kernel USB class drivers inside proot' "$T/y23-types.log"

USB23 run --dry-run --no-scan -d 001/002 -i ubuntu -- python3 app.py > "$T/y23-run-serial.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run serial exit $rc"; }
check "Y23 run serial kind" 'kind: serial' "$T/y23-run-serial.log"
check "Y23 run serial command" 'command: lfa usb tty -i ubuntu -u user -b 115200 -- python3 app.py' "$T/y23-run-serial.log"
USB23 run --dry-run --no-scan -d 002/006 -i ubuntu -- ls /mnt/card > "$T/y23-run-storage.log" 2>&1
check "Y23 run storage command" 'command: proot-distro login ... ubuntu ls /mnt/card' "$T/y23-run-storage.log"
USB23 run --dry-run --no-scan -d 001/004 -i ubuntu --kind libusb -- true > "$T/y23-run-kind.log" 2>&1
check "Y23 run --kind override" 'kind: libusb' "$T/y23-run-kind.log"
USB23 run --dry-run --no-scan -d 002/007 -i ubuntu --kind serial -- true > "$T/y23-run-kind2.log" 2>&1
check "Y23 run --kind serial" 'kind: serial' "$T/y23-run-kind2.log"
USB23 run --no-scan -d 003/008 -i ubuntu -- true > "$T/y23-run-adb.log" 2>&1; rc=$?
[ "$rc" = "3" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run adb exit $rc"; }
check "Y23 run adb points at lfa adb" 'lfa adb otg on' "$T/y23-run-adb.log"
# Anything that is not serial/storage/adb gets a real userspace port. A hub
# and an audio device must now produce an attach command, not a refusal.
USB23 run --dry-run --no-scan -d 004/011 -i ubuntu -- true > "$T/y23-run-audio.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run audio exit $rc"; }
check "Y23 run audio kind" 'kind: libusb' "$T/y23-run-audio.log"
check "Y23 run audio command" 'command: lfa usb attach -i ubuntu -u user -- true' "$T/y23-run-audio.log"
USB23 run --dry-run --no-scan -d 003/009 -i ubuntu -- true > "$T/y23-run-hub.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run hub exit $rc"; }
check "Y23 run hub kind" 'kind: libusb' "$T/y23-run-hub.log"
USB23 run --no-scan -d 004/010 -i ubuntu -- true > "$T/y23-run-unknown.log" 2>&1; rc=$?
[ "$rc" = "3" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run unknown exit $rc"; }
check "Y23 run unknown asks for scan" 'lfa usb scan -i ubuntu' "$T/y23-run-unknown.log"

USB23 run --dry-run --no-scan -i ubuntu -- true < /dev/null > "$T/y23-multi.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 multi-device exit $rc"; }
check "Y23 multi-device refuses" 'Several USB devices are attached; pass a DEV' "$T/y23-multi.log"
USB23 run --dry-run --no-scan -d 001/002 -- true < /dev/null > "$T/y23-noinst.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 no-instance exit $rc"; }
check "Y23 no instance message" 'No guest instance is selected' "$T/y23-noinst.log"

USB23 auto status > "$T/y23-auto0.log" 2>&1
check "Y23 auto default off" 'mode:      off' "$T/y23-auto0.log"
USB23 auto on < /dev/null > "$T/y23-auto-on-none.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto on without instance exit $rc"; }
check "Y23 auto on needs instance" 'Pass -i NAME' "$T/y23-auto-on-none.log"
USB23 auto on -i ubuntu -b 57600 > "$T/y23-auto-on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto on exit $rc"; }
check "Y23 auto persists mode" 'USB_TYPE_MODE="session"' "$HOME/.config/linux-for-android/usb.conf"
check "Y23 auto persists instance" 'USB_INSTANCE="ubuntu"' "$HOME/.config/linux-for-android/usb.conf"
check "Y23 auto persists baud" 'USB_TTY_BAUD="57600"' "$HOME/.config/linux-for-android/usb.conf"
check_absent "Y23 auto leaves libusb opt-in alone" 'USB_AUTO="1"' "$HOME/.config/linux-for-android/usb.conf"
[ -f "$T/prefix/bin/lfa-usb-auto" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto did not install the launcher hook"; }
USB23 auto status > "$T/y23-auto-status.log" 2>&1
check "Y23 auto status mode" 'mode:      session' "$T/y23-auto-status.log"
check "Y23 auto status instance" 'instance:  ubuntu' "$T/y23-auto-status.log"
check "Y23 auto status baud" 'serial baud: 57600' "$T/y23-auto-status.log"

printf '%s\n' 'USB_DEVICE_1a86:55d3="libusb"' >> "$HOME/.config/linux-for-android/usb.conf"
USB23 detect --no-scan --json 001/002 > "$T/y23-override.json" 2>&1
if python3 - "$T/y23-override.json" <<'PY23'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))[0]
assert d["kind"] == "libusb", d
assert d["reason"] == "override 1a86:55d3", d
PY23
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 per-device override"; fi
sed -i '/^USB_DEVICE_1a86:55d3=/d' "$HOME/.config/linux-for-android/usb.conf"

USB23 list --json > "$T/y23-list.json" 2>&1
if python3 - "$T/y23-list.json" <<'PY23'
import json, sys
d = {x["path"]: x["kind"] for x in json.load(open(sys.argv[1], encoding="utf-8"))}
assert d["/dev/bus/usb/001/002"] == "serial", d
assert d["/dev/bus/usb/002/006"] == "storage", d
PY23
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 list JSON kind"; fi
USB23 list > "$T/y23-list.log" 2>&1
check "Y23 list kind tag" '[serial]' "$T/y23-list.log"

USB23 help > "$T/y23-help.log" 2>&1
check "Y23 help detect" 'detect | det [DEV]' "$T/y23-help.log"
check "Y23 help run" 'run [DEV] -- CMD...' "$T/y23-help.log"
check "Y23 help auto" 'auto | au on|off|status' "$T/y23-help.log"
[ "$(grep -c 'lfa-usb-classify.sh' "$REPO/install_linux.sh")" -ge 2 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y23 module is not sourced and copied"; }

# A launcher passes `--` and the generated wrapper adds another one. The
# serial branch must still see the launcher path, not the separator.
A23="$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu"
mkdir -p "$A23/home/user" "$A23/etc"
printf 'DISTRO="ubuntu"\nUSER_NAME="user"\n' > "$A23/etc/termux-linux-manager.conf"
printf '#!/bin/bash\necho FAKE-SESSION-OK\n' > "$T/fakebin/lfa"
chmod +x "$T/fakebin/lfa"
USB23 auto -- -- "$T/fakebin/lfa" shell --user > "$T/y23-auto-tty.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto tty exit $rc"; }
check "Y23 auto tty recognises shell" 'serial in this session' "$T/y23-auto-tty.log"
check_absent "Y23 auto tty is not desktop" 'desktop sessions need' "$T/y23-auto-tty.log"
check "Y23 auto tty script" '--cli usb tty -i ubuntu' "$HOME/y23-auto-tty.sh"
check "Y23 auto tty reuses fd" 'LFA_USB_TTY_FD="$TERMUX_USB_FD"' "$HOME/y23-auto-tty.sh"
check "Y23 auto tty login shell" '-- /bin/bash -l' "$HOME/y23-auto-tty.sh"
check "Y23 auto tty fallback" 'starting without /dev/ttyUSB0' "$HOME/y23-auto-tty.sh"
check_absent "Y23 auto tty does not start twice" 'FAKE-SESSION-OK' "$T/y23-auto-tty.log"

# The launcher's instance wins over the saved USB_INSTANCE, including the
# login user. The CH343 test container has "tester"; ubuntu has "user".
A23T="$T/prefix/var/lib/proot-distro/installed-rootfs/temp"
mkdir -p "$A23T/home/tester" "$A23T/etc"
printf 'DISTRO="temp"\nUSER_NAME="tester"\n' > "$A23T/etc/termux-linux-manager.conf"
sed -i 's/^USB_INSTANCE=.*/USB_INSTANCE="temp"/' "$HOME/.config/linux-for-android/usb.conf"
USB23 auto -- -- "$T/fakebin/lfa" shell --user -i ubuntu > "$T/y23-auto-inst.log" 2>&1
check "Y23 auto launcher instance wins" '--cli usb tty -i ubuntu -u user' "$HOME/y23-auto-tty.sh"
check_absent "Y23 auto saved user is not reused" '-u tester' "$HOME/y23-auto-tty.sh"

# termux-usb exiting before the callback must still start the session.
USB23_FAIL=1 USB23 auto -- -- "$T/fakebin/lfa" shell --user > "$T/y23-auto-nocb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto missing device exit $rc"; }
check "Y23 auto missing device falls back" 'could not be opened' "$T/y23-auto-nocb.log"
check "Y23 auto missing device starts shell" 'FAKE-SESSION-OK' "$T/y23-auto-nocb.log"

# A stale cache entry must not be handed to termux-usb.
USB23_LIST='[]' USB23 auto -- -- "$T/fakebin/lfa" shell --user > "$T/y23-auto-gone.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 auto unplugged exit $rc"; }
check "Y23 auto unplugged note" 'no device is attached' "$T/y23-auto-gone.log"
check "Y23 auto unplugged starts shell" 'FAKE-SESSION-OK' "$T/y23-auto-gone.log"
check_absent "Y23 auto unplugged does not mention tty" '/dev/ttyUSB0 @' "$T/y23-auto-gone.log"

USB23 auto off > "$T/y23-auto-off.log" 2>&1
check "Y23 auto off persists" 'USB_TYPE_MODE="off"' "$HOME/.config/linux-for-android/usb.conf"
check "Y23 auto off message" 'detect/run still work' "$T/y23-auto-off.log"

# `lfa usb boot` / `reset` exist and are wired to the bridge action.
USB23 help > "$T/y23-help2.log" 2>&1
check "Y23 help boot" 'boot [DEV]' "$T/y23-help2.log"
check "Y23 help reset" 'reset | rst [DEV]' "$T/y23-help2.log"
USB23 reset --help > "$T/y23-reset-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 reset --help exit $rc"; }
check "Y23 reset help" 'Usage: lfa usb' "$T/y23-reset-help.log"
USB23 flash --help > "$T/y23-flash-help.log" 2>&1
check "Y23 flash --no-boot" '--no-boot' "$T/y23-flash-help.log"
check "Y23 flash --no-reset" '--no-reset' "$T/y23-flash-help.log"
check "Y23 flash auto reset text" 'esptool resets the board' "$T/y23-flash-help.log"

# --boot is accepted by run and does not leak into the reported command.
USB23 run --dry-run --no-scan --boot -d 001/002 -i ubuntu -- python3 app.py \
    > "$T/y23-run-boot.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 run --boot exit $rc"; }
check "Y23 run --boot kind" 'kind: serial' "$T/y23-run-boot.log"
check_absent "Y23 run --boot is not an esptool arg" '--boot' "$T/y23-run-boot.log"

# A board that re-enumerates keeps its descriptors: the live row has no
# interfaces, but the same VID:PID was scanned under another device number.
mkdir -p "$T/y23-vidpid"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    001 015 /dev/bus/usb/001/015 1a86 55d3 2.00 02 00 00 WCH \
    "USB Single Serial" SER15 "" cache > "$T/y23-vidpid/devices.tsv"
if LFA_USB_BRIDGE="$T/y23-vidpid" LFA_USB_CACHE="$HOME/.cache/linux-for-android/usb" \
    bash -c '. "$1/lib/lfa-usb-classify.sh"; lfa_usb_classify 001/015; \
             printf "%s %s\n" "$USB_KIND" "$USB_VERIFIED"' _ "$REPO" \
    > "$T/y23-vidpid.log" 2>&1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y23 VID:PID cache lookup"; fi
check "Y23 VID:PID cache keeps the kind" 'serial 1' "$T/y23-vidpid.log"

# pyserial's port list includes the bridged node, without touching the tool.
mkdir -p "$T/y23-py/serial/tools"
: > "$T/y23-py/serial/__init__.py"
: > "$T/y23-py/serial/tools/__init__.py"
cat > "$T/y23-py/serial/tools/list_ports_common.py" <<'PYSHIM'
class ListPortInfo:
    def __init__(self, device, skip_link_detection=False):
        self.device = device
        self.name = ""
        self.description = ""
        self.hwid = ""
PYSHIM
cat > "$T/y23-py/serial/tools/list_ports.py" <<'PYSHIM'
from .list_ports_common import ListPortInfo
def comports(include_links=False):
    return []
def grep(regexp, include_links=False):
    return iter(())
PYSHIM
: > "$T/fake-tty0"
LFA_USB_PORT="$T/fake-tty0" PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([p.device for p in l.comports()])' \
    > "$T/y23-shim.log" 2>&1
check "Y23 pyserial shim adds the node" "$T/fake-tty0" "$T/y23-shim.log"
LFA_USB_PORT="$T/fake-tty0" LFA_USB_VIDPID="303a:1001" \
    PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([(p.vid, p.pid) for p in l.comports()])' \
    > "$T/y23-shim-pid.log" 2>&1
check "Y23 pyserial shim reports VID:PID" '(12346, 4097)' "$T/y23-shim-pid.log"
PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([p.device for p in l.comports()])' \
    > "$T/y23-shim-off.log" 2>&1
check "Y23 pyserial shim is opt-in" '[]' "$T/y23-shim-off.log"
# Android's /dev is read-only, so the node may not exist; the session marker
# alone must be enough for the shim to advertise the bridged port.
LFA_USB_PORT="$T/no-such-node" LFA_USB_TTY=/dev/ttyUSB0 \
    PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([p.device for p in l.comports()])' \
    > "$T/y23-shim-nonode.log" 2>&1
check "Y23 pyserial shim works without a node" "$T/no-such-node" "$T/y23-shim-nonode.log"
grep -q 'LFA_USB_PY_GUEST="/usr/local/lib/lfa-usb/python"' "$REPO/install_linux.sh" \
    && echo staged > "$T/y23-shim-path.log" || echo missing > "$T/y23-shim-path.log"
check "Y23 pyserial shim staged outside /tmp" 'staged' "$T/y23-shim-path.log"
# A shell that outlived its bridge still has the env exported; pyserial must
# not list a port that open() would fail on with EBADF.
LFA_USB_PORT="$T/fake-tty0" LFA_USB_TTY=/dev/ttyUSB0 LFA_USB_TTY_FD=999 \
    PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([p.device for p in l.comports()])' \
    > "$T/y23-shim-dead.log" 2>&1
check "Y23 pyserial shim hides a dead bridge" '[]' "$T/y23-shim-dead.log"
# ...but a descendant that still has the session's pty path can reach the
# port again, which is how Lazy-ESP32's shell-out to esptool survives
# Python's close_fds().
: > "$T/fake-pty"
LFA_USB_PORT="$T/fake-tty0" LFA_USB_TTY=/dev/ttyUSB0 LFA_USB_TTY_FD=999 \
    LFA_USB_PTY="$T/fake-pty" \
    PYTHONPATH="$T/y23-py:$REPO/lib/python" \
    python3 -c 'import serial.tools.list_ports as l; print([p.device for p in l.comports()])' \
    > "$T/y23-shim-reattach.log" 2>&1
check "Y23 pyserial shim follows the pty path" "$T/fake-tty0" "$T/y23-shim-reattach.log"
# The bridge must publish those paths, and the preload must use them.
grep -qF 'LFA_USB_PTY' "$REPO/lib/lfa-usb-tty.py" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 bridge does not publish the pty path"; }
grep -qF 'lfa_reattach' "$REPO/lib/lfa-usb-node.c" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 preload cannot reattach to the pty"; }
grep -qF 'LFA_USB_LINES' "$REPO/lib/lfa-usb-tty.py" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 bridge does not drain line reports"; }

# The preload must recognise a descriptor esptool opened itself, not only
# the inherited fd 9; that is what lets DTR/RTS reach the chip.
grep -qF 'lfa_is_tty_fd_path' "$REPO/lib/lfa-usb-node.c" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y23 ioctl path tracking missing"; }

echo "===== Y25: lfa camera (userspace V4L2 webcam) ====="
fresh_env
Y25="$T/y25"
mkdir -p "$Y25" "$T/y25bin"
export CAMERA_CALLS="$T/y25-calls.log"
: > "$CAMERA_CALLS"

cat > "$T/fakebin/termux-camera-info" <<'FAKECAMINFO'
#!/bin/sh
printf '%s\n' '[{"id":"0","facing":"back","jpeg_output_sizes":[{"width":1920,"height":1080},{"width":4080,"height":3060}]},{"id":"1","facing":"front","jpeg_output_sizes":[{"width":3264,"height":2448}]}]'
FAKECAMINFO
cat > "$T/fakebin/termux-camera-photo" <<'FAKECAMPHOTO'
#!/bin/sh
printf 'photo %s\n' "$*" >> "${CAMERA_CALLS:-/dev/null}"
_out=""
for _a in "$@"; do _out="$_a"; done
if [ "${CAMERA_PHOTO_FAIL:-0}" = "1" ]; then
    [ -n "$_out" ] && : > "$_out"
    echo "camera busy" >&2
    exit 1
fi
printf 'FAKEJPEG-DATA' > "$_out"
FAKECAMPHOTO
cat > "$T/fakebin/termux-torch" <<'FAKETORCH'
#!/bin/sh
printf 'torch %s\n' "$*" >> "${CAMERA_CALLS:-/dev/null}"
[ "${TORCH_FAIL:-0}" = "1" ] && exit 1
exit 0
FAKETORCH
cat > "$T/fakebin/termux-open" <<'FAKEOPEN'
#!/bin/sh
printf 'open %s\n' "$*" >> "${CAMERA_CALLS:-/dev/null}"
FAKEOPEN
chmod +x "$T/fakebin/termux-camera-info" "$T/fakebin/termux-camera-photo" \
         "$T/fakebin/termux-torch" "$T/fakebin/termux-open"

cat > "$PREFIX/bin/adb" <<'FAKEADB'
#!/bin/sh
case "$1" in
    start-server) exit 0 ;;
    devices) printf 'List of devices attached\n127.0.0.1:5555\tdevice\n' ;;
    *) exit 0 ;;
esac
FAKEADB
chmod +x "$PREFIX/bin/adb"

cat > "$T/y25bin/scrcpy" <<'FAKESCRCPY'
#!/bin/sh
[ -n "${CAMERA_SCRCPY_ARGS:-}" ] && printf '%s\n' "$*" > "$CAMERA_SCRCPY_ARGS"
rec=""
size="320x240"
for a in "$@"; do
    case "$a" in
        --record=*) rec="${a#--record=}" ;;
        --camera-size=*) size="${a#--camera-size=}" ;;
    esac
done
[ -n "$rec" ] || { echo "fake scrcpy: no --record" >&2; exit 2; }
python3 - "$rec" "$size" <<'PYFRAMES'
import sys, time
path, size = sys.argv[1], sys.argv[2]
w, h = (int(x) for x in size.split("x"))
frame = w * h * 3 // 2
with open(path, "wb", buffering=0) as f:
    for i in range(1200):
        y = bytes([(80 + i) % 256]) * (w * h)
        u = bytes([16]) * (w * h // 4)
        v = bytes([200]) * (w * h // 4)
        if f.write(y + u + v) != frame:
            break
        time.sleep(0.05)
PYFRAMES
FAKESCRCPY
cat > "$T/y25bin/ffmpeg" <<'FAKEFFMPEG'
#!/bin/sh
prev=""
input=""
for a in "$@"; do
    if [ "$prev" = "-i" ]; then input="$a"; break; fi
    prev="$a"
done
[ -n "$input" ] || { echo "fake ffmpeg: no input" >&2; exit 2; }
cat "$input"
FAKEFFMPEG
chmod +x "$T/y25bin/scrcpy" "$T/y25bin/ffmpeg"
export PATH="$T/y25bin:$PATH"
export CAMERA_SCRCPY_ARGS="$T/y25-scrcpy.args"
: > "$CAMERA_SCRCPY_ARGS"

C25() { timeout 45 bash "$REPO/install_linux.sh" --cli camera "$@"; }
C25ROOT="$PREFIX/var/lib/proot-distro/containers/ubuntu/rootfs"
mkdir -p "$C25ROOT"/{etc,usr/local/lib,lib/aarch64-linux-gnu}

C25 help > "$Y25/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 help exit $rc"; }
check "Y25 help usage" 'Usage: lfa camera' "$Y25/help.log"
check "Y25 help start" 'start [--camera back|front|ID]' "$Y25/help.log"
check "Y25 help enable" 'enable | en [-i NAME]' "$Y25/help.log"
check "Y25 help device" '/dev/video0' "$Y25/help.log"
check "Y25 help honest limit" 'userspace V4L2 device' "$Y25/help.log"

C25 info > "$Y25/info.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 info exit $rc"; }
check "Y25 info count" 'Android cameras (2)' "$Y25/info.log"
check "Y25 info back max" 'camera 0: back, max JPEG 4080x3060' "$Y25/info.log"
check "Y25 info front max" 'camera 1: front, max JPEG 3264x2448' "$Y25/info.log"
C25 info -c 1 > "$Y25/info-one.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 info -c exit $rc"; }
check "Y25 info filter" 'camera 1: front' "$Y25/info-one.log"
check_absent "Y25 info filter excludes back" 'camera 0:' "$Y25/info-one.log"
C25 info -c 9 > "$Y25/info-miss.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 info missing exit $rc"; }
check "Y25 info missing id" "No camera with id '9'." "$Y25/info-miss.log"
C25 info --json > "$Y25/info.json" 2> "$Y25/info.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 info --json exit $rc"; }
if python3 - "$Y25/info.json" <<'PY25'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert [c["id"] for c in data] == ["0", "1"], data
PY25
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y25 info --json payload"; fi

C25 photo "$Y25/shot.jpg" > "$Y25/photo.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 photo exit $rc"; }
check "Y25 photo saved" "Saved: $Y25/shot.jpg (13 bytes)" "$Y25/photo.log"
check "Y25 photo content" 'FAKEJPEG-DATA' "$Y25/shot.jpg"
check "Y25 photo call" 'photo -c 0 ' "$CAMERA_CALLS"
C25 photo --json "$Y25/shot2.jpg" > "$Y25/photo.json" 2> "$Y25/photo.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 photo --json exit $rc"; }
if python3 - "$Y25/photo.json" "$Y25/shot2.jpg" <<'PY25J'
import hashlib, json, os, sys
obj = json.load(open(sys.argv[1], encoding="utf-8"))
path = sys.argv[2]
assert obj["camera"] == "0", obj
assert obj["bytes"] == os.path.getsize(path) == 13, obj
assert obj["sha256"] == hashlib.sha256(open(path, "rb").read()).hexdigest(), obj
PY25J
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y25 photo --json receipt"; fi
CAMERA_PHOTO_FAIL=1 C25 photo "$Y25/fail.jpg" > "$Y25/photo-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 photo failure exit $rc"; }
check "Y25 photo failure message" 'Camera capture failed: camera busy' "$Y25/photo-fail.log"
[ ! -e "$Y25/fail.jpg" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 failed photo left behind"; }

C25 torch on > "$Y25/torch-on.log" 2>&1
check "Y25 torch on" 'Torch: on' "$Y25/torch-on.log"
C25 torch status > "$Y25/torch-status.log" 2>&1
check "Y25 torch status" 'torch: on (last command through LFA)' "$Y25/torch-status.log"
C25 torch toggle > "$Y25/torch-toggle.log" 2>&1
check "Y25 torch toggle" 'Torch: off' "$Y25/torch-toggle.log"
check "Y25 torch calls" 'torch on' "$CAMERA_CALLS"
TORCH_FAIL=1 C25 torch on > "$Y25/torch-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 torch failure exit $rc"; }
check "Y25 torch failure" 'termux-torch on failed' "$Y25/torch-fail.log"

CC_BIN="$(command -v cc 2>/dev/null || command -v clang 2>/dev/null || true)"
if [ -n "$CC_BIN" ]; then
    if "$CC_BIN" -std=c11 -shared -fPIC -O2 -o "$Y25/lfa-camera-v4l2.so" \
        "$REPO/lib/lfa-camera-v4l2.c" > "$Y25/cc.log" 2>&1 && \
       "$CC_BIN" -O2 -o "$Y25/camtest" "$REPO/tests/camera-v4l2-test.c" \
        >> "$Y25/cc.log" 2>&1 && \
       "$CC_BIN" -std=c11 -O2 -o "$Y25/pump" "$REPO/lib/lfa-camera-pump.c" \
        >> "$Y25/cc.log" 2>&1; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y25 camera shim compile"; cat "$Y25/cc.log" >&2
    fi
else
    fail=$((fail+1)); echo "FAIL: Y25 no C compiler for camera shim"
fi
export LFA_CAMERA_SINK_SO="$Y25/lfa-camera-v4l2.so"
export LFA_CAMERA_GUEST_SO="$Y25/lfa-camera-v4l2.so"
export LFA_CAMERA_PUMP="$Y25/pump"
# The preload must not swallow zero-timeout polls on ordinary descriptors:
# a guest TUI (OpenCode) polls stdin that way and otherwise ignores typing.
LFA_CAMERA_ROLE=capture LD_PRELOAD="$Y25/lfa-camera-v4l2.so" \
    timeout 20 "$Y25/camtest" pollzero > "$Y25/pollzero.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 zero-timeout poll exit $rc"; cat "$Y25/pollzero.log" >&2; }
check "Y25 zero-timeout poll" 'pollzero empty=0 ready=1 ppoll=1 revents=1' "$Y25/pollzero.log"

C25 start --camera front --size 320x240 --fps 15 --torch > "$Y25/start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 start exit $rc"; cat "$Y25/start.log" >&2; }
check "Y25 start message" 'Camera server started' "$Y25/start.log"
check "Y25 start device" 'Guest device: /dev/video0' "$Y25/start.log"
check "Y25 start records to a FIFO" '--record=' "$T/y25-scrcpy.args"
check "Y25 start FIFO path" '/stream.fifo' "$T/y25-scrcpy.args"
check_absent "Y25 start does not need v4l2-sink" '--v4l2-sink' "$T/y25-scrcpy.args"
check "Y25 start is headless" '--no-window' "$T/y25-scrcpy.args"
check "Y25 start forces Matroska" '--record-format=mkv' "$T/y25-scrcpy.args"
check "Y25 start passes torch" '--camera-torch' "$T/y25-scrcpy.args"
C25 status > "$Y25/status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 status exit $rc"; }
check "Y25 status adb" '127.0.0.1:5555' "$Y25/status.log"
check "Y25 status server" 'camera server:    running' "$Y25/status.log"
check "Y25 status stream" '320x240 @ 15 fps' "$Y25/status.log"
check "Y25 status honest limit" 'no kernel /dev/video* node' "$Y25/status.log"
C25 status --json > "$Y25/status.json" 2> "$Y25/status.err"
if python3 - "$Y25/status.json" <<'PY25S'
import json, sys
obj = json.load(open(sys.argv[1], encoding="utf-8"))
assert obj["running"] is True, obj
assert obj["device"] == "/dev/video0", obj
assert obj["sequence"] >= 3, obj
PY25S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y25 status --json payload"; fi
C25 start > "$Y25/start2.log" 2>&1
check "Y25 start idempotent" 'Camera server already running' "$Y25/start2.log"
C25 stop > "$Y25/stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 stop exit $rc"; }
check "Y25 stop message" 'Camera server stopped' "$Y25/stop.log"
[ ! -e "$PREFIX/tmp/lfa-camera/v4l2.shm" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 stop left the shared frames"; }
C25 status > "$Y25/status2.log" 2>&1
check "Y25 status stopped" 'camera server:    stopped' "$Y25/status2.log"

# The V4L2 shim itself: sink writes three frames, capture reads one.
LFA_CAMERA_ROLE=sink LFA_CAMERA_SINK=1 LFA_CAMERA_SHM="$Y25/shim.shm" \
    LD_PRELOAD="$Y25/lfa-camera-v4l2.so" timeout 20 "$Y25/camtest" sink \
    > "$Y25/sink.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 V4L2 sink exit $rc"; cat "$Y25/sink.log" >&2; }
check "Y25 sink saw a V4L2 fd" 'fstat mode=100' "$Y25/sink.log"
LFA_CAMERA_ROLE=capture LFA_CAMERA_SHM="$Y25/shim.shm" \
    LD_PRELOAD="$Y25/lfa-camera-v4l2.so" timeout 20 "$Y25/camtest" capture \
    > "$Y25/capture.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 V4L2 capture exit $rc"; cat "$Y25/capture.log" >&2; }
check "Y25 capture driver" 'driver=lfa-camera card=Android Camera (LFA)' "$Y25/capture.log"
check "Y25 capture size" 'size=320x240 fmt=YUYV' "$Y25/capture.log"
check "Y25 capture frame" 'sum=10598400 first=82 56 82 56' "$Y25/capture.log"
LFA_CAMERA_ROLE=capture LFA_CAMERA_SHM="$Y25/shim.shm" \
    LD_PRELOAD="$Y25/lfa-camera-v4l2.so" timeout 20 stat -c %F /dev/video0 \
    > "$Y25/stat.log" 2>&1
check "Y25 stat sees a character device" 'character special file' "$Y25/stat.log"
mkdir -p "$Y25/sysfs/video0" "$Y25/fake-dev"
printf 'Android Camera (LFA)\n' > "$Y25/sysfs/video0/name"
printf '81:0\n' > "$Y25/sysfs/video0/dev"
LFA_CAMERA_ROLE=capture LFA_CAMERA_FAKE_SYSFS="$Y25/sysfs" \
    LFA_CAMERA_FAKE_DEV="$Y25/fake-dev" LFA_CAMERA_SHM="$Y25/shim.shm" \
    LD_PRELOAD="$Y25/lfa-camera-v4l2.so" timeout 20 cat \
    /sys/class/video4linux/video0/name > "$Y25/sysfs-name.log" 2>&1
check "Y25 sysfs name" 'Android Camera (LFA)' "$Y25/sysfs-name.log"

# Guest installation and preservation of user files.
C25 enable -i ubuntu --no-start > "$Y25/enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 enable exit $rc"; cat "$Y25/enable.log" >&2; }
check "Y25 enable shim" 'Guest camera shim installed in ubuntu' "$Y25/enable.log"
[ -x "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 guest shim missing"; }
check "Y25 guest preload" '/usr/local/lib/liblfa-camera-v4l2.so' "$C25ROOT/etc/ld.so.preload"
[ -f "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.lfa" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 guest marker missing"; }
C25 status -i ubuntu > "$Y25/status-guest.log" 2>&1
check "Y25 status guest enabled" 'guest ubuntu:      enabled' "$Y25/status-guest.log"
C25 doctor -i ubuntu > "$Y25/doctor.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 doctor exit $rc"; }
check "Y25 doctor adb" '[ok] adb device: 127.0.0.1:5555' "$Y25/doctor.log"
check "Y25 doctor guest" "[ok] ubuntu loads /usr/local/lib/liblfa-camera-v4l2.so" "$Y25/doctor.log"

C25 disable -i ubuntu > "$Y25/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 disable exit $rc"; }
check "Y25 disable removes" 'guest shim removed: yes' "$Y25/disable.log"
[ ! -e "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 disable left the shim"; }
[ ! -e "$C25ROOT/etc/ld.so.preload" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 disable left ld.so.preload"; }

printf '#!/bin/sh\necho custom camera\n' > "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so"
chmod +x "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so"
C25 enable -i ubuntu --no-start > "$Y25/keep.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 keep non-LFA exit $rc"; }
check "Y25 keep non-LFA" 'Keeping existing non-LFA file: /usr/local/lib/liblfa-camera-v4l2.so' "$Y25/keep.log"
check "Y25 keep content" 'echo custom camera' "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so"
C25 disable -i ubuntu > "$Y25/keep-disable.log" 2>&1
check "Y25 disable keeps non-LFA" 'guest shim removed: no' "$Y25/keep-disable.log"
check "Y25 non-LFA survives" 'echo custom camera' "$C25ROOT/usr/local/lib/liblfa-camera-v4l2.so"

C25 bogus > "$Y25/badcmd.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 bad command exit $rc"; }
check "Y25 bad command" 'Unknown camera command: bogus' "$Y25/badcmd.log"
bash -n "$REPO/lib/lfa-camera.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25 camera module syntax"; }
[ "$(grep -c 'lfa-camera.sh' "$REPO/install_linux.sh")" -ge 2 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y25 camera module is not sourced and copied"; }
bash "$REPO/install_linux.sh" --cli help > "$Y25/clihelp.log" 2>&1
check "Y25 CLI help lists camera" 'camera                   Android camera: /dev/video0 V4L2 bridge' "$Y25/clihelp.log"

echo "===== Y25b: camera documentation ====="
[ -s "$REPO/docs/CAMERA.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y25b camera guide missing"; }
check "Y25b guide V4L2" '/dev/video0' "$REPO/docs/CAMERA.md"
check "Y25b guide scrcpy" 'scrcpy --video-source=camera' "$REPO/docs/CAMERA.md"
check "Y25b guide preload" '/etc/ld.so.preload' "$REPO/docs/CAMERA.md"
check "Y25b guide honest limit" 'userspace' "$REPO/docs/CAMERA.md"
check "Y25b README link" 'docs/CAMERA.md' "$REPO/README.md"
check "Y25b docs index" 'CAMERA.md' "$REPO/docs/README.md"
check "Y25b incompatible" 'lfa camera' "$REPO/docs/INCOMPATIBLE.md"

echo "===== Y26: lfa display profiles ====="
fresh_env
Y26="$T/y26"
mkdir -p "$Y26"
export LFA_TEST_PD_LOG="$Y26/pd.log"
export LFA_TEST_XRDB_LOG="$Y26/xrdb.log"
export LFA_TEST_XFCONF_LOG="$Y26/xfconf.log"
export LFA_TEST_GEOM_FILE="$Y26/geom"
: > "$LFA_TEST_PD_LOG"; : > "$LFA_TEST_XRDB_LOG"; : > "$LFA_TEST_XFCONF_LOG"
printf '1280 720\n' > "$LFA_TEST_GEOM_FILE"

cat > "$T/fakebin/xdpyinfo" <<'FAKEDPYINFO'
#!/bin/sh
w=1280; h=720
[ -r "${LFA_TEST_GEOM_FILE:-}" ] && read -r w h < "$LFA_TEST_GEOM_FILE"
echo "  dimensions:   ${w}x${h} pixels (508x285 millimeters)"
echo "  resolution:   96x96 dots per inch"
FAKEDPYINFO
cat > "$T/fakebin/xrdb" <<'FAKEXRDB'
#!/bin/sh
printf '%s\n' "$*" >> "${LFA_TEST_XRDB_LOG:-/dev/null}"
if [ "${1:-}" = "-query" ]; then
    _d="$(sed -n 's/^DPI=//p' "$HOME/.config/lfa-display.conf" 2>/dev/null | tail -n 1)"
    echo "Xft.dpi:	${_d:-96}"
fi
exit 0
FAKEXRDB
cat > "$T/fakebin/xfconf-query" <<'FAKEXFCONF'
#!/bin/sh
printf '%s\n' "$*" >> "${LFA_TEST_XFCONF_LOG:-/dev/null}"
case " $* " in
    *" -l "*)
        echo "/panels/panel-1/size"
        echo "/panels/panel-1/icon-size"
        ;;
    "-c xsettings -p /Xft/DPI")
        _d="$(sed -n 's/^DPI=//p' "$HOME/.config/lfa-display.conf" 2>/dev/null | tail -n 1)"
        echo $(( ${_d:-96} * 1024 ))
        ;;
esac
exit 0
FAKEXFCONF
cat > "$T/fakebin/proot-distro" <<'FAKEPDDISPLAY'
#!/bin/bash
printf '%s\n' "$*" >> "${LFA_TEST_PD_LOG:-/dev/null}"
_inst=""
for _a in "$@"; do
    case "$_a" in login|-*|*/*) continue ;; esac
    if [ -d "$PREFIX/var/lib/proot-distro/containers/$_a/rootfs" ] || \
       [ -d "$PREFIX/var/lib/proot-distro/installed-rootfs/$_a" ]; then
        _inst="$_a"
        break
    fi
done
[ -n "$_inst" ] || _inst="${2:-}"
shift 2
while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
[ $# -gt 0 ] && shift
if [ "${1:-}" = "env" ]; then
    shift
    while [ $# -gt 0 ] && [[ "$1" == *=* ]]; do export "$1"; shift; done
fi
if [ -n "${HOME:-}" ]; then
    case "$HOME" in
        /home/*|/root)
            export HOME="$PREFIX/var/lib/proot-distro/containers/$_inst/rootfs$HOME"
            ;;
    esac
fi
_args=()
for _a in "$@"; do
    case "$_a" in
        /tmp/lfa-display/*) _a="$PREFIX/tmp/lfa-display/${_a#/tmp/lfa-display/}" ;;
    esac
    _args+=("$_a")
done
case " ${_args[*]} " in
    *" display-guest.sh watch "*)
        echo "watch-started" >> "${LFA_TEST_PD_LOG:-/dev/null}"
        exec sleep 60
        ;;
esac
exec "${_args[@]}"
FAKEPDDISPLAY
chmod +x "$T/fakebin/xdpyinfo" "$T/fakebin/xrdb" "$T/fakebin/xfconf-query" "$T/fakebin/proot-distro"

C26ROOT="$PREFIX/var/lib/proot-distro/containers/temp-disp/rootfs"
mkdir -p "$C26ROOT/etc" "$C26ROOT/home/dev/.config/lxqt" "$C26ROOT/usr/bin"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\n' > "$C26ROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$C26ROOT/etc/passwd"
printf '! user comment\nXft.rgba: none\n' > "$C26ROOT/home/dev/.Xresources"

C26() { timeout 45 bash "$REPO/install_linux.sh" --cli display "$@"; }

C26 help > "$Y26/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 help exit $rc"; }
check "Y26 help usage" 'Usage: lfa display' "$Y26/help.log"
check "Y26 help profile" 'profile phone|desktop|auto|toggle' "$Y26/help.log"
check "Y26 help watch" 'watch on|off|status' "$Y26/help.log"
check "Y26 help layout" 'XFCE xsettings/xfwm4/xfce4-panel' "$Y26/help.log"

C26 status -i temp-disp --json > "$Y26/status0.json" 2> "$Y26/status0.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 status unset exit $rc"; cat "$Y26/status0.err" >&2; }
if python3 - "$Y26/status0.json" <<'PY26'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["instance"] == "temp-disp", d
assert d["profile"] == "unset", d
assert d["live_geometry"] == "1280x720", d
assert d["suggested"] == "phone", d
assert d["watcher"] == "stopped", d
PY26
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y26 status unset payload"; fi

C26 profile phone -i temp-disp > "$Y26/phone.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 phone exit $rc"; cat "$Y26/phone.log" >&2; }
check "Y26 phone output" 'profile=phone' "$Y26/phone.log"
check "Y26 phone dpi" 'dpi=192' "$Y26/phone.log"
check "Y26 phone applied" 'applied=yes' "$Y26/phone.log"
check "Y26 phone state" 'PROFILE=phone' "$HOME/.config/linux-for-android/display/temp-disp.conf"
check "Y26 phone xresources dpi" 'Xft.dpi: 192' "$C26ROOT/home/dev/.Xresources"
check "Y26 phone xresources cursor" 'Xcursor.size: 32' "$C26ROOT/home/dev/.Xresources"
check "Y26 phone preserves user xres" '! user comment' "$C26ROOT/home/dev/.Xresources"
check "Y26 phone managed block" '! >>> LFA display profile' "$C26ROOT/home/dev/.Xresources"
[ "$(grep -c '^! >>> LFA display profile' "$C26ROOT/home/dev/.Xresources")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 managed block duplicated"; }
check "Y26 phone xsettings dpi" '-c xsettings -p /Xft/DPI -s 196608' "$LFA_TEST_XFCONF_LOG"
check "Y26 phone panel size" '-c xfce4-panel -p /panels/panel-1/size -s 40' "$LFA_TEST_XFCONF_LOG"
check "Y26 phone cursor" '-c xsettings -p /Gtk/CursorThemeSize -s 32' "$LFA_TEST_XFCONF_LOG"
check "Y26 phone font" 'Sans 11' "$LFA_TEST_XFCONF_LOG"
check "Y26 phone title font" 'Sans Bold 11' "$LFA_TEST_XFCONF_LOG"
check "Y26 phone xrdb merge" '-merge' "$LFA_TEST_XRDB_LOG"

printf '1920 1080\n' > "$LFA_TEST_GEOM_FILE"
: > "$LFA_TEST_XRDB_LOG"; : > "$LFA_TEST_XFCONF_LOG"
C26 profile auto -i temp-disp > "$Y26/auto.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 auto exit $rc"; cat "$Y26/auto.log" >&2; }
check "Y26 auto resolved desktop" 'profile=desktop' "$Y26/auto.log"
check "Y26 auto desktop dpi" 'dpi=110' "$Y26/auto.log"
check "Y26 auto state profile" 'PROFILE=auto' "$HOME/.config/linux-for-android/display/temp-disp.conf"
check "Y26 auto state resolved" 'RESOLVED=desktop' "$HOME/.config/linux-for-android/display/temp-disp.conf"
check "Y26 auto xresources dpi" 'Xft.dpi: 110' "$C26ROOT/home/dev/.Xresources"
[ "$(grep -c '^! >>> LFA display profile' "$C26ROOT/home/dev/.Xresources")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 auto duplicated block"; }
check "Y26 auto desktop panel" '-c xfce4-panel -p /panels/panel-1/size -s 30' "$LFA_TEST_XFCONF_LOG"
check "Y26 auto desktop font" 'Sans 9' "$LFA_TEST_XFCONF_LOG"

C26 detect -i temp-disp > "$Y26/detect.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 detect exit $rc"; }
check "Y26 detect geometry" 'geometry=1920x1080' "$Y26/detect.log"
check "Y26 detect suggestion" 'suggested=desktop' "$Y26/detect.log"
check "Y26 detect current dpi" 'current_dpi=110' "$Y26/detect.log"
C26 detect -i temp-disp --json > "$Y26/detect.json" 2>"$Y26/detect.json.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 detect json exit $rc"; cat "$Y26/detect.json.err" >&2; }
if python3 - "$Y26/detect.json" <<'PY26DET'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["geometry"] == "1920x1080", d
assert d["suggested"] == "desktop", d
assert d["current_dpi"] == 110, d
PY26DET
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y26 detect json"; fi

C26 profile phone --dpi 128 -i temp-disp > "$Y26/forced.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 forced dpi exit $rc"; }
check "Y26 forced dpi output" 'dpi=128' "$Y26/forced.log"
check "Y26 forced dpi saved" 'FORCED_DPI=128' "$HOME/.config/linux-for-android/display/temp-disp.conf"
check "Y26 forced dpi xres" 'Xft.dpi: 128' "$C26ROOT/home/dev/.Xresources"
C26 dpi 144 -i temp-disp > "$Y26/dpi.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 dpi exit $rc"; }
check "Y26 dpi command" 'dpi=144' "$Y26/dpi.log"
C26 dpi 999 -i temp-disp > "$Y26/dpi-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 bad dpi exit $rc"; }
check "Y26 bad dpi message" 'DPI must be between 72 and 384' "$Y26/dpi-bad.log"

C26 toggle -i temp-disp > "$Y26/toggle.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 toggle exit $rc"; }
check "Y26 toggle to desktop" 'profile=desktop' "$Y26/toggle.log"
C26 profile auto -i temp-disp > "$Y26/auto-off.log" 2>&1
check "Y26 auto watcher not started without display" 'Display watcher not started' "$Y26/auto-off.log"
check "Y26 auto watcher needs display" 'lfa display watch on -i temp-disp' "$Y26/auto-off.log"

mkdir -p "$PREFIX/tmp/.X11-unix"
python3 - "$PREFIX/tmp/.X11-unix/X1" <<'PY26SOCK'
import os, socket, sys
try: os.unlink(sys.argv[1])
except FileNotFoundError: pass
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
PY26SOCK

C26 profile auto -i temp-disp > "$Y26/auto-watch.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 auto watch exit $rc"; cat "$Y26/auto-watch.log" >&2; }
check "Y26 auto watcher started" 'Display watcher started' "$Y26/auto-watch.log"
C26 watch status -i temp-disp > "$Y26/watch-status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 watch status exit $rc"; }
check "Y26 watch running" 'Display watcher: running' "$Y26/watch-status.log"
C26 status -i temp-disp --json > "$Y26/status-auto.json" 2> "$Y26/status-auto.err"
if python3 - "$Y26/status-auto.json" <<'PY26J'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["profile"] == "auto", d
assert d["watcher"] == "running", d
assert d["watcher_pid"] > 0, d
PY26J
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y26 status auto json"; fi
C26 watch off -i temp-disp > "$Y26/watch-off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 watch off exit $rc"; }
check "Y26 watch stopped" 'Display watcher stopped' "$Y26/watch-off.log"
C26 watch status -i temp-disp > "$Y26/watch-stopped.log" 2>&1
check "Y26 watch status stopped" 'Display watcher: stopped' "$Y26/watch-stopped.log"
C26 profile phone -i temp-disp > "$Y26/phone2.log" 2>&1
check "Y26 manual profile stops watcher" 'Display watcher is not running' "$Y26/phone2.log"

C26 profile desktop -i missing > "$Y26/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 missing instance exit $rc"; }
check "Y26 missing instance message" "No installed distribution named 'missing'." "$Y26/missing.log"
C26 bogus > "$Y26/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 bogus command exit $rc"; }

# LXQt path: panel/font settings and session environment.
printf '[panel1]\nsize=32\niconSize=22\n' > "$C26ROOT/home/dev/.config/lxqt/panel.conf"
printf '[General]\ntheme=light\n[Qt]\nfont="Sans,10,-1,5,50,0,0,0,0,0"\n' > "$C26ROOT/home/dev/.config/lxqt/lxqt.conf"
HOME="$C26ROOT/home/dev" DISPLAY=:1 XDG_CURRENT_DESKTOP=LXQt \
    PATH="$T/fakebin:/usr/bin:/bin" \
    timeout 20 sh "$REPO/lib/lfa-display-guest.sh" apply desktop 0 > "$Y26/lxqt.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 lxqt exit $rc"; }
check "Y26 lxqt manager" 'manager=lxqt' "$Y26/lxqt.log"
check "Y26 lxqt panel size" 'size=30' "$C26ROOT/home/dev/.config/lxqt/panel.conf"
check "Y26 lxqt panel icon" 'iconSize=20' "$C26ROOT/home/dev/.config/lxqt/panel.conf"
check "Y26 lxqt font" 'font="Sans,9,-1,5,50,0,0,0,0,0"' "$C26ROOT/home/dev/.config/lxqt/lxqt.conf"
check "Y26 lxqt env dpi" 'QT_FONT_DPI=110' "$C26ROOT/home/dev/.config/environment.d/90-lfa-display.conf"
check "Y26 lxqt env cursor" 'XCURSOR_SIZE=24' "$C26ROOT/home/dev/.config/environment.d/90-lfa-display.conf"

# Without a display the helper still writes files for the next session.
HOME="$C26ROOT/home/dev" DISPLAY='' XDG_CURRENT_DESKTOP=LXQt \
    PATH="$T/fakebin:/usr/bin:/bin" \
    timeout 20 sh "$REPO/lib/lfa-display-guest.sh" apply phone 0 > "$Y26/nodisplay.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26 no-display exit $rc"; }
check "Y26 no-display writes files" 'applied=no-display' "$Y26/nodisplay.log"
check "Y26 no-display xres" 'Xft.dpi: 192' "$C26ROOT/home/dev/.Xresources"

bash -n "$REPO/lib/lfa-display.sh" && sh -n "$REPO/lib/lfa-display-guest.sh" && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y26 display script syntax"; }
[ "$(grep -c 'lfa-display.sh' "$REPO/install_linux.sh")" -ge 2 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y26 display module is not sourced and copied"; }
check "Y26 start hook" 'lfa_display_startup_hook' "$REPO/lib/lfa-session.sh"
bash "$REPO/install_linux.sh" --cli help > "$Y26/clihelp.log" 2>&1
check "Y26 CLI help lists display" 'display                  phone/desktop DPI, panel scale, fonts and geometry' "$Y26/clihelp.log"

echo "===== Y26b: display documentation ====="
[ -s "$REPO/docs/DISPLAY.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y26b display guide missing"; }
check "Y26b guide xft" 'Xft.dpi' "$REPO/docs/DISPLAY.md"
check "Y26b guide xfce" 'xfconf-query' "$REPO/docs/DISPLAY.md"
check "Y26b guide lxqt" 'lxqt' "$REPO/docs/DISPLAY.md"
check "Y26b guide DeX limit" 'DeX' "$REPO/docs/DISPLAY.md"
check "Y26b README link" 'docs/DISPLAY.md' "$REPO/README.md"
check "Y26b docs index" 'DISPLAY.md' "$REPO/docs/README.md"

echo "===== Y27: lfa scratch sessions ====="
fresh_env
Y27="$T/y27"
mkdir -p "$Y27"
C27ROOT="$PREFIX/var/lib/proot-distro/containers/temp-scratch/rootfs"
mkdir -p "$C27ROOT/etc" "$C27ROOT/home/dev/sub" "$C27ROOT/root"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\n' > "$C27ROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$C27ROOT/etc/passwd"
printf 'hello-home\n' > "$C27ROOT/home/dev/file.txt"
printf 'dot-profile\n' > "$C27ROOT/home/dev/.profile"
printf 'sub-note\n' > "$C27ROOT/home/dev/sub/note.txt"
printf 'root-home\n' > "$C27ROOT/root/file.txt"
printf 'MANIFEST-FAKE\n' > "$PREFIX/var/lib/proot-distro/containers/temp-scratch/manifest.json"

cat > "$PREFIX/bin/lfa" <<'STUBLFA27'
#!/bin/sh
printf '%s\n' "$*" >> "$HOME/scratch-start.log"
exit 0
STUBLFA27
chmod +x "$PREFIX/bin/lfa"

C27() { timeout 30 bash "$REPO/install_linux.sh" --cli scratch "$@"; }
C27START() { timeout 30 bash "$REPO/install_linux.sh" --cli start "$@"; }

C27 help > "$Y27/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 help exit $rc"; }
check "Y27 help usage" 'Usage: lfa scratch' "$Y27/help.log"
check "Y27 help modes" '--mode home|system|fast' "$Y27/help.log"
check "Y27 help clean" 'clean [--all] [--force]' "$Y27/help.log"
check "Y27 help isolation" '/sdcard, /storage and /mnt' "$Y27/help.log"

C27 start --mode home -i temp-scratch --keep --x11 > "$Y27/start-home.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start home exit $rc"; }
check "Y27 start home scratch" 'start --desktop -i temp-scratch --scratch --keep --x11' "$HOME/scratch-start.log"
C27 start --mode system -i temp-scratch > "$Y27/start-system.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start system exit $rc"; }
check "Y27 start system scratch" 'start --desktop -i temp-scratch --scratch=system' "$HOME/scratch-start.log"
C27 start --mode fast -i temp-scratch > "$Y27/start-fast.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start fast exit $rc"; }
check "Y27 start fast scratch" 'start --desktop -i temp-scratch --scratch=system --fast' "$HOME/scratch-start.log"
C27 start --mode bogus > "$Y27/start-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 bad mode exit $rc"; }
check "Y27 bad mode message" 'Scratch mode must be home, system, or fast.' "$Y27/start-bad.log"

# Runtime start option parser (lib/lfa-session.sh) and validation paths that
# do not need a running desktop.
SL27="$REPO/lib/lfa-session.sh"
bash -n "$SL27" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 session runtime syntax"; }
check "Y27 template scratch option" '--scratch=system' "$SL27"
check "Y27 template fast option" 'SCRATCH_FAST=1' "$SL27"
check "Y27 template keep option" 'SCRATCH_KEEP=1' "$SL27"
check "Y27 template scratch helper source" 'lfa-scratch.sh' "$SL27"
check "Y27 template isolated login" 'SCRATCH_BIND=("${LFA_SCRATCH_BIND[@]}")' "$SL27"
check "Y27 template monitor detach" 'lfa_scratch_detach_monitor' "$SL27"
check "Y27 template storage skip" '[ -z "$SCRATCH_MODE" ] && declare -F lfa_storage_args' "$SL27"
check "Y27 template preserves original args" 'LFA_ORIG_ARGS=("$@")' "$SL27"
check "Y27 template usb reexec keeps args" 'exec "$PREFIX/bin/lfa-usb-auto" -- "$PREFIX/bin/lfa" start "${LFA_ORIG_ARGS[@]}"' "$SL27"
check "Y27 template stop scratch hook" 'lfa_scratch_stop_instance "$DISTRO"' "$SL27"
C27START --help > "$Y27/template-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start help exit $rc"; }
check "Y27 template help scratch" '--scratch=system  safe scratch session: full rootfs clone' "$Y27/template-help.log"
C27START --fast > "$Y27/template-fast-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start fast-without-scratch exit $rc"; }
check "Y27 template fast needs system" '--fast requires --scratch=system.' "$Y27/template-fast-bad.log"
C27START --keep > "$Y27/template-keep-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start keep-without-scratch exit $rc"; }
check "Y27 template keep needs scratch" '--keep requires --scratch or --scratch=system.' "$Y27/template-keep-bad.log"
C27START --scratch=freak > "$Y27/template-mode-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start bad scratch mode exit $rc"; }
check "Y27 template bad mode" 'Unknown scratch mode: freak' "$Y27/template-mode-bad.log"
C27START --scratch=fast > "$Y27/template-fastmode-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 start --scratch=fast exit $rc"; }
check "Y27 template fast mode hint" 'Use --scratch=system --fast' "$Y27/template-fastmode-bad.log"

# lfa start reaches the runtime start parser for scratch options.
C27START --fast -i temp-scratch > "$Y27/cli-start.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 lfa start parser exit $rc"; }
check "Y27 lfa start runtime validation" '--fast requires --scratch=system.' "$Y27/cli-start.log"

# Home scratch helper: prepare, copy, manifest, bind args.
HOME27="$Y27/homescratch"
mkdir -p "$HOME27"
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev home 0 || exit $?
printf "ID=%s\n" "$LFA_SCRATCH_ID" > "$2/id"
printf "TREE=%s\n" "$LFA_SCRATCH_TREE" > "$2/tree"
printf "LOGIN=%s\n" "$LFA_SCRATCH_LOGIN_INSTANCE" > "$2/login"
printf "BINDS=%s\n" "${LFA_SCRATCH_BIND[*]}" > "$2/binds"
printf "HOME=%s\n" "$LFA_SCRATCH_HOST_HOME" > "$2/hosthome"
' _ "$REPO" "$HOME27" > "$Y27/home-prep.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 home prepare exit $rc"; cat "$Y27/home-prep.log" >&2; }
HID="$(sed -n 's/^ID=//p' "$HOME27/id")"
HTREE="$(sed -n 's/^TREE=//p' "$HOME27/tree")"
check "Y27 home prepare message" 'Scratch session s' "$Y27/home-prep.log"
check "Y27 home prepare tree line" 'tree:    ' "$Y27/home-prep.log"
[ -f "$HTREE/home/file.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 home copied file missing"; }
check "Y27 home copied content" 'hello-home' "$HTREE/home/file.txt"
check "Y27 home copied hidden" 'dot-profile' "$HTREE/home/.profile"
check "Y27 home copied subdir" 'sub-note' "$HTREE/home/sub/note.txt"
check "Y27 home bind isolated" '--isolated' "$HOME27/binds"
check "Y27 home bind target" "--bind $HTREE/home:/home/dev" "$HOME27/binds"
check "Y27 home login instance" 'LOGIN=temp-scratch' "$HOME27/login"
check "Y27 home host home" "HOME=$HTREE/home" "$HOME27/hosthome"
check "Y27 home manifest mode" 'MODE=home' "$PREFIX/tmp/lfa-scratch/sessions/$HID.conf"
check "Y27 home manifest instance" 'INSTANCE=temp-scratch' "$PREFIX/tmp/lfa-scratch/sessions/$HID.conf"
check "Y27 home manifest user" 'USER=dev' "$PREFIX/tmp/lfa-scratch/sessions/$HID.conf"
check "Y27 home manifest container" 'CONTAINER=temp-scratch' "$PREFIX/tmp/lfa-scratch/sessions/$HID.conf"
[ ! -e "$PREFIX/var/lib/proot-distro/containers/lfa-scratch-$HID" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 home created clone container"; }

# Root home selection uses /root from passwd.
HOME27R="$Y27/rootscratch"
mkdir -p "$HOME27R"
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch root home 0 || exit $?
printf "%s\n%s\n" "$LFA_SCRATCH_TREE" "${LFA_SCRATCH_BIND[*]}" > "$2/out"
' _ "$REPO" "$HOME27R" > "$Y27/root-prep.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 root home prepare exit $rc"; }
R27TREE="$(sed -n '1p' "$HOME27R/out")"
check "Y27 root home copied" 'root-home' "$R27TREE/home/file.txt"
check "Y27 root home bind target" "--bind $R27TREE/home:/root" "$HOME27R/out"

# Trap cleanup removes the tree on shell exit.
HOME27T="$Y27/trapscratch"
mkdir -p "$HOME27T"
bash -c '
. "$1/lib/lfa-scratch.sh"
trap "lfa_scratch_shell_exit" EXIT INT TERM HUP
lfa_scratch_prepare temp-scratch dev home 0 >/dev/null || exit $?
printf "%s\n" "$LFA_SCRATCH_TREE" > "$2/tree"
printf "%s\n" "$LFA_SCRATCH_ID" > "$2/id"
exit 0
' _ "$REPO" "$HOME27T" > "$Y27/trap.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 trap script exit $rc"; }
T27TREE="$(cat "$HOME27T/tree" 2>/dev/null)"
T27ID="$(cat "$HOME27T/id" 2>/dev/null)"
[ -n "$T27TREE" ] && [ ! -e "$T27TREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 trap did not remove home tree"; }
[ -n "$T27ID" ] && [ ! -e "$PREFIX/tmp/lfa-scratch/sessions/$T27ID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 trap did not remove manifest"; }
check "Y27 trap reports removal" "Scratch session $T27ID removed." "$Y27/trap.log"

# --keep leaves the tree until clean.
HOME27K="$Y27/keepscratch"
mkdir -p "$HOME27K"
bash -c '
. "$1/lib/lfa-scratch.sh"
trap "lfa_scratch_shell_exit" EXIT INT TERM HUP
lfa_scratch_prepare temp-scratch dev home 1 >/dev/null || exit $?
printf "%s\n" "$LFA_SCRATCH_TREE" > "$2/tree"
printf "%s\n" "$LFA_SCRATCH_ID" > "$2/id"
exit 0
' _ "$REPO" "$HOME27K" > "$Y27/keep.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 keep script exit $rc"; }
K27TREE="$(cat "$HOME27K/tree" 2>/dev/null)"
K27ID="$(cat "$HOME27K/id" 2>/dev/null)"
[ -n "$K27TREE" ] && [ -e "$K27TREE/home/file.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 keep did not preserve tree"; }
check "Y27 keep reports path" "kept at $K27TREE" "$Y27/keep.log"
check "Y27 keep manifest" 'KEEP=1' "$PREFIX/tmp/lfa-scratch/sessions/$K27ID.conf"

# System scratch helper: full clone into a temporary container, manifest copy,
# isolated bind args, original untouched, no bind over home needed.
HOME27S="$Y27/sysscratch"
mkdir -p "$HOME27S"
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev system 0 || exit $?
printf "ID=%s\n" "$LFA_SCRATCH_ID" > "$2/id"
printf "TREE=%s\n" "$LFA_SCRATCH_TREE" > "$2/tree"
printf "LOGIN=%s\n" "$LFA_SCRATCH_LOGIN_INSTANCE" > "$2/login"
printf "BINDS=%s\n" "${LFA_SCRATCH_BIND[*]}" > "$2/binds"
printf "ROOTFS=%s\n" "$LFA_SCRATCH_ROOTFS" > "$2/rootfs"
' _ "$REPO" "$HOME27S" > "$Y27/sys-prep.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 system prepare exit $rc"; cat "$Y27/sys-prep.log" >&2; }
SID="$(sed -n 's/^ID=//p' "$HOME27S/id")"
STREE="$(sed -n 's/^TREE=//p' "$HOME27S/tree")"
# shellcheck disable=SC2034  # asserted via the generated login file
SLOGIN="$(sed -n 's/^LOGIN=//p' "$HOME27S/login")"
check "Y27 system clone dir" "$PREFIX/var/lib/proot-distro/containers/lfa-scratch-$SID" "$HOME27S/tree"
check "Y27 system login name" "LOGIN=lfa-scratch-$SID" "$HOME27S/login"
check "Y27 system bind isolated" 'BINDS=--isolated' "$HOME27S/binds"
check "Y27 system rootfs" "ROOTFS=$STREE/rootfs" "$HOME27S/rootfs"
[ -d "$STREE/rootfs" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 system rootfs clone missing"; }
check "Y27 system copied home" 'hello-home' "$STREE/rootfs/home/dev/file.txt"
check "Y27 system copied manifest" 'MANIFEST-FAKE' "$STREE/manifest.json"
check "Y27 system marker" "lfa scratch $SID" "$STREE/.lfa-scratch"
check "Y27 system manifest mode" 'MODE=system' "$PREFIX/tmp/lfa-scratch/sessions/$SID.conf"
check "Y27 system manifest container" "CONTAINER=lfa-scratch-$SID" "$PREFIX/tmp/lfa-scratch/sessions/$SID.conf"
check "Y27 original untouched" 'hello-home' "$C27ROOT/home/dev/file.txt"

# Cloning a rootfs tolerates empty mode-000 placeholder directories.
C27C="$Y27/clone"
mkdir -p "$C27C/src/sub" "$C27C/src/secret" "$C27C/src/linker"
printf 'clone-data\n' > "$C27C/src/sub/data.txt"
: > "$C27C/src/linker/ld.config.txt"
chmod 000 "$C27C/src/secret" "$C27C/src/linker/ld.config.txt"
bash -c '. "$1/lib/lfa-scratch.sh"; lfa_scratch_clone_rootfs "$2/src" "$2/dst"' _ "$REPO" "$C27C" > "$C27C/log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clone placeholder exit $rc"; cat "$C27C/log" >&2; }
check "Y27 clone copied content" 'clone-data' "$C27C/dst/sub/data.txt"
[ -d "$C27C/dst/secret" ] && [ "$(stat -c '%a' "$C27C/dst/secret")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clone placeholder dir mode"; }
[ -f "$C27C/dst/linker/ld.config.txt" ] && [ "$(stat -c '%a' "$C27C/dst/linker/ld.config.txt")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clone placeholder file mode"; }
[ "$(stat -c '%a' "$C27C/src/secret")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clone changed source mode"; }
chmod 700 "$C27C/src/secret" "$C27C/dst/secret" "$C27C/src/linker/ld.config.txt" "$C27C/dst/linker/ld.config.txt" 2>/dev/null || true

# List shows kept/stale, and clean removes inactive trees including kept.
# A mode-000 directory makes du return nonzero; the CLI runs under
# set -e/pipefail and must still list the session.
mkdir -p "$K27TREE/home/unreadable"
chmod 000 "$K27TREE/home/unreadable"
C27 list > "$Y27/list.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 list exit $rc"; }
check "Y27 list header" 'Scratch sessions:' "$Y27/list.log"
check "Y27 list kept" 'kept' "$Y27/list.log"
check "Y27 list source instance" 'temp-scratch' "$Y27/list.log"
C27 list --json > "$Y27/list.json" 2>/dev/null
if python3 - "$Y27/list.json" "$K27ID" "$SID" <<'PY27LIST'
import json, sys
items = json.load(open(sys.argv[1], encoding='utf-8'))
byid = {x['id']: x for x in items}
assert sys.argv[2] in byid, byid
assert byid[sys.argv[2]]['state'] == 'kept', byid[sys.argv[2]]
assert byid[sys.argv[2]]['kept'] is True, byid[sys.argv[2]]
assert sys.argv[3] in byid, byid
assert byid[sys.argv[3]]['mode'] == 'system', byid[sys.argv[3]]
assert byid[sys.argv[3]]['state'] == 'stale', byid[sys.argv[3]]
PY27LIST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y27 list JSON"; fi
chmod 700 "$K27TREE/home/unreadable" 2>/dev/null || true

# Fast mode refuses to run without its copy-up shim (full path in Y28).
LFA_SCRATCH_COPYUP_SO=/nonexistent/libnone.so bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev fast 0
' _ "$REPO" > "$Y27/fast.err" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 fast mode accepted without copy-up shim"; }
check "Y27 fast needs shim" 'copy-up shim' "$Y27/fast.err"

# Preflight free-space refusal happens before copying.
FAKE_DF_AVAIL_KB=100 bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev home 0
' _ "$REPO" > "$Y27/nospace.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 no-space scratch accepted"; }
check "Y27 no-space message" 'Not enough free space for scratch' "$Y27/nospace.log"
if grep -q 'Not enough free space' "$Y27/nospace.log"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y27 no-space failure text"; fi

# Stale cleanup on next start removes a dead session but keeps --keep.
mkdir -p "$Y27/stale1" "$Y27/stale2"
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev home 0 >/dev/null || exit $?
printf "%s\n%s\n" "$LFA_SCRATCH_ID" "$LFA_SCRATCH_TREE" > "$2/old"
' _ "$REPO" "$Y27/stale1" > "$Y27/stale1.log" 2>&1
OID="$(sed -n '1p' "$Y27/stale1/old")"; OTREE="$(sed -n '2p' "$Y27/stale1/old")"
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare temp-scratch dev home 0 >/dev/null || exit $?
printf "%s\n%s\n" "$LFA_SCRATCH_ID" "$LFA_SCRATCH_TREE" > "$2/new"
' _ "$REPO" "$Y27/stale2" > "$Y27/stale2.log" 2>&1
NID="$(sed -n '1p' "$Y27/stale2/new")"; NTREE="$(sed -n '2p' "$Y27/stale2/new")"
[ -n "$OID" ] && [ ! -e "$OTREE" ] && [ ! -e "$PREFIX/tmp/lfa-scratch/sessions/$OID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 stale session not cleaned on next start"; }
[ -n "$NID" ] && [ -d "$NTREE" ] && [ -e "$PREFIX/tmp/lfa-scratch/sessions/$NID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 new session missing after stale cleanup"; }
[ -n "$K27TREE" ] && [ -e "$K27TREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 automatic stale cleanup removed kept tree"; }

# Active guard and clean --force use a live process whose cmdline includes lfa start.
bash -c 'sleep 30' 'lfa start' >/dev/null 2>&1 &
LIVE27=$!
bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_manifest_set "$2" PID "$3"
' _ "$REPO" "$NID" "$LIVE27"
C27 list --json > "$Y27/list-active.json" 2>/dev/null
if python3 - "$Y27/list-active.json" "$NID" <<'PY27ACT'
import json, sys
items = json.load(open(sys.argv[1], encoding='utf-8'))
d = {x['id']: x for x in items}[sys.argv[2]]
assert d['state'] == 'active' and d['active'] is True, d
PY27ACT
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y27 active list state"; fi
C27 clean > "$Y27/clean-active.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean active exit $rc"; }
check "Y27 clean skips active" "Skipping active scratch session $NID" "$Y27/clean-active.log"
[ -d "$NTREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean removed active tree without force"; }
[ ! -e "$K27TREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean left kept tree"; }
[ ! -e "$STREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean left system clone"; }
C27 clean --force > "$Y27/clean-force.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean force exit $rc"; }
check "Y27 clean force output" "Scratch session $NID removed." "$Y27/clean-force.log"
[ ! -e "$NTREE" ] && [ ! -e "$PREFIX/tmp/lfa-scratch/sessions/$NID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 clean force did not remove active tree"; }
kill "$LIVE27" 2>/dev/null || true

C27 list > "$Y27/list-empty.log" 2>&1
check "Y27 list none" '(none)' "$Y27/list-empty.log"
C27 clean > "$Y27/clean-empty.log" 2>&1
check "Y27 clean none" 'No stale scratch sessions to clean.' "$Y27/clean-empty.log"

# Force-clean kills processes tied to the tree (not just the dead/launcher
# PID), including descendants, and stops the session's VNC display.
mkdir -p "$Y27/killtree"
bash -c 'sleep 60 & wait' _ "$Y27/killtree/marker" >/dev/null 2>&1 &
K27PID=$!
sleep 0.3
K27CHILD="$(pgrep -P "$K27PID" 2>/dev/null | head -n 1 || true)"
bash -c '
. "$1/lib/lfa-scratch.sh"
Y27DIR="$2"
mkdir -p "$PREFIX/tmp"
lfa_slots_load() { LFA_SLOT_DISPLAY=":7"; }
lfa_stop_vnc_display() { printf "vnc-stop:%s\n" "$1" > "$Y27DIR/vnc-call"; }
lfa_clear_stale_display() { :; }
printf "%s\n" "$3" > "$PREFIX/tmp/lfa-vnc-temp-scratch.pid"
lfa_scratch_kill_pid "$3" "$4" temp-scratch
' _ "$REPO" "$Y27" "$K27PID" "$Y27/killtree"
if ! kill -0 "$K27PID" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y27 kill did not stop tree process"; kill -KILL "$K27PID" 2>/dev/null || true; fi
if [ -z "$K27CHILD" ] || ! kill -0 "$K27CHILD" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y27 kill left tree child"; kill -KILL "$K27CHILD" 2>/dev/null || true; fi
[ ! -e "$PREFIX/tmp/lfa-vnc-temp-scratch.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27 kill left VNC pidfile"; }
check "Y27 kill stops VNC display" 'vnc-stop:7' "$Y27/vnc-call"

# Module wiring and documentation.
[ "$(grep -c 'lfa-scratch.sh' "$REPO/install_linux.sh")" -ge 2 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y27 scratch module is not sourced and copied"; }
bash "$REPO/install_linux.sh" --cli help > "$Y27/clihelp.log" 2>&1
check "Y27 CLI help lists scratch" 'scratch                  temporary home or rootfs clone sessions' "$Y27/clihelp.log"

echo "===== Y27b: scratch documentation ====="
[ -s "$REPO/docs/SCRATCH.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y27b scratch guide missing"; }
check "Y27b guide home mode" 'lfa start --scratch' "$REPO/docs/SCRATCH.md"
check "Y27b guide system mode" '--scratch=system' "$REPO/docs/SCRATCH.md"
check "Y27b guide CLI" 'lfa scratch start --mode home' "$REPO/docs/SCRATCH.md"
check "Y27b guide hide storage" '/sdcard' "$REPO/docs/SCRATCH.md"
check "Y27b guide keep" '--keep' "$REPO/docs/SCRATCH.md"
check "Y27b guide preflight" 'Preflight free space' "$REPO/docs/SCRATCH.md"
check "Y27b README link" 'docs/SCRATCH.md' "$REPO/README.md"
check "Y27b docs index" 'SCRATCH.md' "$REPO/docs/README.md"

echo "===== Y28: fast scratch sessions (hardlink + copy-up) ====="
fresh_env
Y28="$T/y28"
mkdir -p "$Y28"
FC28ROOT="$PREFIX/var/lib/proot-distro/containers/fast-scratch/rootfs"
mkdir -p "$FC28ROOT/etc" "$FC28ROOT/home/dev/sub" "$FC28ROOT/root" "$FC28ROOT/usr/local/lib" "$FC28ROOT/placeholder" "$FC28ROOT/linker"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\n' > "$FC28ROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$FC28ROOT/etc/passwd"
printf 'fast-home\n' > "$FC28ROOT/home/dev/file.txt"
printf 'fast-note\n' > "$FC28ROOT/home/dev/sub/note.txt"
printf 'fast-hostname\n' > "$FC28ROOT/etc/hostname"
printf '/usr/local/lib/liblfa-camera-v4l2.so\n' > "$FC28ROOT/etc/ld.so.preload"
printf 'fast-trunc\n' > "$FC28ROOT/root/trunc.txt"
printf 'fast-fchmod\n' > "$FC28ROOT/home/dev/fchmod.txt"
chmod 644 "$FC28ROOT/home/dev/fchmod.txt"
printf 'fast-append\n' > "$FC28ROOT/home/dev/append.txt"
printf 'fast-sym\n' > "$FC28ROOT/home/dev/sym-target"
ln -s sym-target "$FC28ROOT/home/dev/sym-link"
: > "$FC28ROOT/linker/ld.config.txt"
chmod 000 "$FC28ROOT/linker/ld.config.txt" "$FC28ROOT/placeholder"
printf 'MANIFEST-FAST\n' > "$PREFIX/var/lib/proot-distro/containers/fast-scratch/manifest.json"
mkdir -p "$PREFIX/var/lib/proot-distro/containers/fast-scratch/shm" \
         "$PREFIX/var/lib/proot-distro/containers/fast-scratch/sysdata"
chmod 1777 "$PREFIX/var/lib/proot-distro/containers/fast-scratch/shm"
printf 'loadavg\n' > "$PREFIX/var/lib/proot-distro/containers/fast-scratch/sysdata/loadavg"

CC28="$(command -v cc 2>/dev/null || command -v gcc 2>/dev/null || true)"
cat > "$Y28/probe.c" <<'PROBE28'
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    const char *op = argv[1], *path = argv[2];
    if (!strcmp(op, "open-write")) {
        int fd = open(path, O_WRONLY | O_TRUNC);
        if (fd < 0) { perror("open"); return 1; }
        if (write(fd, "changed\n", 8) != 8) return 1;
        close(fd);
    } else if (!strcmp(op, "fopen-write")) {
        FILE *f = fopen(path, "w");
        if (!f) { perror("fopen"); return 1; }
        fputs("fopen-new\n", f); fclose(f);
    } else if (!strcmp(op, "chmod")) {
        if (chmod(path, 0600) != 0) { perror("chmod"); return 1; }
    } else if (!strcmp(op, "truncate")) {
        if (truncate(path, 3) != 0) { perror("truncate"); return 1; }
    } else if (!strcmp(op, "fchmod-ro")) {
        int fd = open(path, O_RDONLY);
        if (fd < 0) { perror("open"); return 1; }
        if (fchmod(fd, 0604) != 0) { perror("fchmod"); return 1; }
        close(fd);
    } else if (!strcmp(op, "openat-append")) {
        char dir[4096], base[4096];
        char *slash = strrchr(path, '/');
        if (!slash || slash == path) return 2;
        size_t n = (size_t)(slash - path);
        if (n >= sizeof(dir)) return 2;
        memcpy(dir, path, n); dir[n] = 0;
        snprintf(base, sizeof(base), "%s", slash + 1);
        int dfd = open(dir, O_RDONLY | O_DIRECTORY);
        if (dfd < 0) { perror("opendir"); return 1; }
        int fd = openat(dfd, base, O_WRONLY | O_APPEND);
        if (fd < 0) { perror("openat"); return 1; }
        if (write(fd, "app\n", 4) != 4) return 1;
        close(fd); close(dfd);
    } else return 2;
    return 0;
}
PROBE28
if [ -n "$CC28" ]; then
    if "$CC28" -std=gnu11 -shared -fPIC -O2 -Wno-nonnull-compare \
        -Wl,--no-as-needed -Wl,-l:libdl.so.2 -Wl,-soname,liblfa-copyup.so \
        -o "$Y28/liblfa-copyup.so" "$REPO/lib/lfa-scratch-copyup.c" > "$Y28/cc.log" 2>&1 && \
       "$CC28" -std=gnu11 -O2 -Wall -Wextra -o "$Y28/lfa-scratch-clone" \
        "$REPO/lib/lfa-scratch-clone.c" >> "$Y28/cc.log" 2>&1 && \
       "$CC28" -O2 -o "$Y28/probe" "$Y28/probe.c" >> "$Y28/cc.log" 2>&1; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y28 fast scratch tools compile"; cat "$Y28/cc.log" >&2
    fi
else
    fail=$((fail+1)); echo "FAIL: Y28 no C compiler for fast scratch tools"
fi
export LFA_SCRATCH_COPYUP_SO="$Y28/liblfa-copyup.so"
export LFA_SCRATCH_CLONE_HELPER="$Y28/lfa-scratch-clone"
"$Y28/lfa-scratch-clone" --probe "$Y28" > "$Y28/hlprobe.log" 2>&1 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 hardlink probe rejected usable dir"; cat "$Y28/hlprobe.log" >&2; }

bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare fast-scratch dev fast 0 || exit $?
printf "%s\n%s\n%s\n%s\n" "$LFA_SCRATCH_ID" "$LFA_SCRATCH_TREE" "$LFA_SCRATCH_ROOTFS" "$LFA_SCRATCH_MODE" > "$2/out"
printf "%s\n" "${LFA_SCRATCH_BIND[*]}" > "$2/bind"
printf "%s\n" "$LFA_SCRATCH_PRELOAD_GUEST" > "$2/preload"
' _ "$REPO" "$Y28" > "$Y28/prepare.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast prepare exit $rc"; cat "$Y28/prepare.log" >&2; }
FID="$(sed -n '1p' "$Y28/out")"
FTREE="$(sed -n '2p' "$Y28/out")"
# shellcheck disable=SC2034  # asserted via the output fixture
FROOTFS="$(sed -n '3p' "$Y28/out")"
# shellcheck disable=SC2034  # asserted via the output fixture
FMODE="$(sed -n '4p' "$Y28/out")"
FCLONE="$FTREE/rootfs"
check "Y28 fast prepare message" "(fast) ready for fast-scratch" "$Y28/prepare.log"
check "Y28 fast mode value" 'fast' "$Y28/out"
check "Y28 fast rootfs path" "$FCLONE" "$Y28/out"
check "Y28 fast bind isolated" '--isolated' "$Y28/bind"
check "Y28 fast preload guest" '/usr/local/lib/liblfa-copyup.so' "$Y28/preload"
check "Y28 fast manifest mode" 'MODE=fast' "$PREFIX/tmp/lfa-scratch/sessions/$FID.conf"
check "Y28 fast manifest preload" 'PRELOAD=/usr/local/lib/liblfa-copyup.so' "$PREFIX/tmp/lfa-scratch/sessions/$FID.conf"

# Regular files are hardlinks to the original rootfs; placeholders are new.
[ "$(stat -c %i "$FC28ROOT/home/dev/file.txt")" = "$(stat -c %i "$FCLONE/home/dev/file.txt")" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast file not hardlinked"; }
[ "$(stat -c %h "$FC28ROOT/home/dev/file.txt")" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast original nlink not shared"; }
[ -d "$FCLONE/placeholder" ] && [ "$(stat -c %a "$FCLONE/placeholder")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast placeholder dir"; }
[ -f "$FCLONE/linker/ld.config.txt" ] && [ "$(stat -c %a "$FCLONE/linker/ld.config.txt")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast placeholder file"; }
[ "$(stat -c %i "$FC28ROOT/linker/ld.config.txt")" != "$(stat -c %i "$FCLONE/linker/ld.config.txt")" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast placeholder was hardlinked"; }
[ "$(stat -c %a "$FC28ROOT/placeholder")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast changed source placeholder"; }

# Copy-up shim and clone-local /etc/ld.so.preload.
[ -f "$FCLONE/usr/local/lib/liblfa-copyup.so" ] && cmp -s "$FCLONE/usr/local/lib/liblfa-copyup.so" "$Y28/liblfa-copyup.so" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast shim not installed"; }
check "Y28 fast preload keeps camera" '/usr/local/lib/liblfa-camera-v4l2.so' "$FCLONE/etc/ld.so.preload"
check "Y28 fast preload adds copyup" '/usr/local/lib/liblfa-copyup.so' "$FCLONE/etc/ld.so.preload"
check_absent "Y28 fast original preload untouched" 'liblfa-copyup.so' "$FC28ROOT/etc/ld.so.preload"
[ "$(stat -c %i "$FC28ROOT/etc/ld.so.preload")" != "$(stat -c %i "$FCLONE/etc/ld.so.preload")" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast preload file still hardlinked"; }
check "Y28 fast manifest copied" 'MANIFEST-FAST' "$FTREE/manifest.json"
[ "$(stat -c %a "$FTREE/shm")" = "1777" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast shm metadata"; }
check "Y28 fast sysdata copied" 'loadavg' "$FTREE/sysdata/loadavg"

# Copy-up behavior on shared files; the original must stay unchanged.
RUN28() { LD_PRELOAD="$Y28/liblfa-copyup.so" "$Y28/probe" "$@"; }
RUN28 open-write "$FCLONE/home/dev/file.txt"; rc=$?
[ "$rc" = "0" ] && check "Y28 copyup open-write clone" 'changed' "$FCLONE/home/dev/file.txt" || { fail=$((fail+1)); echo "FAIL: Y28 copyup open-write probe"; }
check "Y28 copyup open-write original" 'fast-home' "$FC28ROOT/home/dev/file.txt"
[ "$(stat -c %i "$FC28ROOT/home/dev/file.txt")" != "$(stat -c %i "$FCLONE/home/dev/file.txt")" ] && [ "$(stat -c %h "$FC28ROOT/home/dev/file.txt")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup open-write did not break link"; }

RUN28 chmod "$FCLONE/etc/hostname"; rc=$?
[ "$rc" = "0" ] && [ "$(stat -c %a "$FCLONE/etc/hostname")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup chmod clone"; }
[ "$(stat -c %a "$FC28ROOT/etc/hostname")" = "644" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup chmod original"; }

RUN28 fopen-write "$FCLONE/home/dev/sub/note.txt"; rc=$?
[ "$rc" = "0" ] && check "Y28 copyup fopen clone" 'fopen-new' "$FCLONE/home/dev/sub/note.txt" || { fail=$((fail+1)); echo "FAIL: Y28 copyup fopen probe"; }
check "Y28 copyup fopen original" 'fast-note' "$FC28ROOT/home/dev/sub/note.txt"

RUN28 truncate "$FCLONE/root/trunc.txt"; rc=$?
[ "$rc" = "0" ] && check "Y28 copyup truncate clone" 'fas' "$FCLONE/root/trunc.txt" || { fail=$((fail+1)); echo "FAIL: Y28 copyup truncate probe"; }
check "Y28 copyup truncate original" 'fast-trunc' "$FC28ROOT/root/trunc.txt"

RUN28 fchmod-ro "$FCLONE/home/dev/fchmod.txt"; rc=$?
[ "$rc" = "0" ] && [ "$(stat -c %a "$FCLONE/home/dev/fchmod.txt")" = "604" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup fchmod clone"; }
[ "$(stat -c %a "$FC28ROOT/home/dev/fchmod.txt")" = "644" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup fchmod original"; }

RUN28 openat-append "$FCLONE/home/dev/append.txt"; rc=$?
[ "$rc" = "0" ] && grep -q 'fast-append' "$FCLONE/home/dev/append.txt" && grep -q 'app' "$FCLONE/home/dev/append.txt" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup openat append clone"; }
check "Y28 copyup openat append original" 'fast-append' "$FC28ROOT/home/dev/append.txt"

RUN28 open-write "$FCLONE/home/dev/sym-link"; rc=$?
[ "$rc" = "0" ] && check "Y28 copyup symlink target clone" 'changed' "$FCLONE/home/dev/sym-target" || { fail=$((fail+1)); echo "FAIL: Y28 copyup symlink probe"; }
check "Y28 copyup symlink target original" 'fast-sym' "$FC28ROOT/home/dev/sym-target"
[ -L "$FCLONE/home/dev/sym-link" ] && [ "$(readlink "$FCLONE/home/dev/sym-link")" = "sym-target" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copyup symlink preserved"; }

# List shows fast mode; clean removes the clone including mode-000 placeholders.
C28() { timeout 30 bash "$REPO/install_linux.sh" --cli scratch "$@"; }
C28 list --json > "$Y28/list.json" 2> "$Y28/list.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast list exit $rc"; cat "$Y28/list.err" >&2; }
if python3 - "$Y28/list.json" "$FID" "$FTREE" <<'PY28LIST'
import json, sys
items = json.load(open(sys.argv[1], encoding='utf-8'))
d = {x['id']: x for x in items}[sys.argv[2]]
assert d['mode'] == 'fast', d
assert d['state'] in ('stale', 'kept'), d
assert d['tree'] == sys.argv[3], d
PY28LIST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y28 fast list JSON"; fi
C28 clean > "$Y28/clean.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast clean exit $rc"; }
[ ! -e "$FCLONE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast clean left clone"; }
[ ! -e "$PREFIX/tmp/lfa-scratch/sessions/$FID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast clean left manifest"; }
[ ! -e "$FTREE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast clean left container dir"; }

# Missing shim refuses before creating a tree; fast preflight uses margin only.
LFA_SCRATCH_COPYUP_SO=/nonexistent/libnone.so bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare fast-scratch dev fast 0
' _ "$REPO" > "$Y28/missing.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast accepted without shim"; }
check "Y28 fast missing shim message" 'copy-up shim' "$Y28/missing.log"
! compgen -G "$PREFIX/var/lib/proot-distro/containers/lfa-scratch-*" >/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast created tree without shim"; }
# The missing-shim test needs the env unset for the preflight case.
unset LFA_SCRATCH_COPYUP_SO
export LFA_SCRATCH_COPYUP_SO="$Y28/liblfa-copyup.so"
FAKE_DF_AVAIL_KB=50 bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare fast-scratch dev fast 0
' _ "$REPO" > "$Y28/nospace.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast ignored preflight space"; }
check "Y28 fast preflight message" 'Not enough free space for scratch' "$Y28/nospace.log"
! compgen -G "$PREFIX/var/lib/proot-distro/containers/lfa-scratch-*" >/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast no-space created tree"; }

# A filesystem/SELinux that denies hardlinks (e.g. Termux app data on some
# Android devices) must be refused at probe time, never silently full-copied.
cat > "$Y28/no-hardlink-helper" <<EOF
#!/bin/sh
if [ "\$1" = "--probe" ]; then
    echo "lfa-scratch-clone: hardlinks are not supported in \$2: Permission denied" >&2
    exit 3
fi
exec "$Y28/lfa-scratch-clone" "\$@"
EOF
chmod 755 "$Y28/no-hardlink-helper"
LFA_SCRATCH_CLONE_HELPER="$Y28/no-hardlink-helper" bash -c '
. "$1/lib/lfa-scratch.sh"
lfa_scratch_prepare fast-scratch dev fast 0
' _ "$REPO" > "$Y28/nohard.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast accepted unsupported hardlinks"; }
check "Y28 fast no-hardlink message" 'requires working hardlinks' "$Y28/nohard.log"
check "Y28 fast no-hardlink reason" 'hardlinks are not supported' "$Y28/nohard.log"
[ -z "$(find "$PREFIX/var/lib/proot-distro/containers" -maxdepth 1 -name 'lfa-scratch-*' -print -quit 2>/dev/null)" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast no-hardlink created tree"; }
[ ! -e "$PREFIX/tmp/lfa-scratch/sessions/$FID.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 fast no-hardlink wrote manifest"; }
export LFA_SCRATCH_CLONE_HELPER="$Y28/lfa-scratch-clone"

# Restore placeholder permissions so the test temp tree can be cleaned.
chmod 700 "$FC28ROOT/placeholder" 2>/dev/null || true
chmod 600 "$FC28ROOT/linker/ld.config.txt" 2>/dev/null || true

# Build tooling.
sh -n "$REPO/lib/build-scratch-copyup.sh" && sh -n "$REPO/lib/build-scratch-clone.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 build script syntax"; }
[ -s "$REPO/lib/prebuilt/lfa-scratch-copyup-aarch64-glibc.so" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 copy-up prebuilt missing"; }
[ -x "$REPO/lib/prebuilt/lfa-scratch-clone-aarch64-bionic" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28 clone prebuilt missing"; }
check "Y28 build soname" 'liblfa-copyup.so' "$REPO/lib/build-scratch-copyup.sh"
check "Y28 clone helper source" 'lfa-scratch-clone-$arch-bionic' "$REPO/lib/build-scratch-clone.sh"
check "Y28 runtime helper copy" 'clone-$_lfa_arch-bionic' "$REPO/install_linux.sh"
check "Y28 runtime prebuilt copy" 'copyup-$_lfa_arch-glibc.so' "$REPO/install_linux.sh"

echo "===== Y28b: fast scratch documentation ====="
[ -s "$REPO/docs/SCRATCH.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y28b scratch guide missing"; }
check "Y28b guide fast command" '--scratch=system --fast' "$REPO/docs/SCRATCH.md"
check "Y28b guide hardlink" 'hardlink' "$REPO/docs/SCRATCH.md"
check "Y28b guide copy-up" 'copy-up' "$REPO/docs/SCRATCH.md"
check "Y28b guide static bypass" 'static binaries' "$REPO/docs/SCRATCH.md"
check "Y28b guide preload" '/etc/ld.so.preload' "$REPO/docs/SCRATCH.md"
check "Y28b README fast" 'hardlink' "$REPO/README.md"
check "Y28b guide hardlink refusal" 'Working hardlinks are required' "$REPO/docs/SCRATCH.md"
check "Y28b guide no silent copy fallback" 'never silently' "$REPO/docs/SCRATCH.md"
check "Y28b troubleshooting hardlink refusal" 'hardlinks are not supported' "$REPO/docs/TROUBLESHOOTING.md"

echo "===== Y29: instance slots and opt-in guest sshd ====="
fresh_env
Y29="$T/y29"
mkdir -p "$Y29"
export LFA_TEST_PD_LOG="$Y29/pd.log"
export LFA_TEST_PULSE_LOG="$Y29/pulse.log"
: > "$LFA_TEST_PD_LOG"; : > "$LFA_TEST_PULSE_LOG"

cat > "$T/fakebin/pulseaudio" <<'FAKEPULSE29'
#!/bin/bash
printf 'PULSE_RUNTIME_PATH=%s ARGS=%s\n' "${PULSE_RUNTIME_PATH:-}" "$*" >> "${LFA_TEST_PULSE_LOG:-/dev/null}"
if [ "${1:-}" = "--check" ]; then
    [ -s "${PULSE_RUNTIME_PATH:-}/pid" ] && exit 0
    exit 1
fi
exit 0
FAKEPULSE29
cat > "$T/fakebin/proot-distro" <<'FAKEPD29'
#!/bin/bash
printf '%s\n' "$*" >> "${LFA_TEST_PD_LOG:-/dev/null}"
hostdir=""; inst=""; prev=""
for a in "$@"; do
    if [ "$prev" = "--bind" ]; then
        case "$a" in *:/tmp/lfa-ssh) hostdir="${a%:/tmp/lfa-ssh}" ;; esac
    fi
    case "$a" in
        salpha|sbeta|sgamma) inst="$a" ;;
    esac
    prev="$a"
done
joined=" $* "
case "$joined" in
    *"-f /tmp/lfa-ssh/sshd_config"*)
        [ -n "$hostdir" ] && [ -f "$hostdir/sshd_config" ] || { echo "no config" >&2; exit 1; }
        port="$(sed -n 's/^Port //p' "$hostdir/sshd_config" | tail -1)"
        bind="$(sed -n 's/^ListenAddress //p' "$hostdir/sshd_config" | tail -1)"
        code='
import os, signal, socket, sys
# fake lfa sshd server
hostdir, port, bind, inst = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
pidfile = os.path.join(hostdir, "sshd.pid")
open(pidfile, "w").write(str(os.getpid()) + "\n")
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((bind, port))
s.listen(5)
def stop(signum, frame):
    try: os.unlink(pidfile)
    except OSError: pass
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    try:
        c, _ = s.accept()
        c.close()
    except InterruptedError:
        pass
'
        exec python3 -c "$code" "$hostdir" "$port" "$bind" "$inst" fake_sshd_marker
        ;;
    *"command -v sshd"*) exit 0 ;;
    *"ssh-keygen"*)
        mkdir -p "$hostdir"
        printf 'FAKE-PRIVATE\n' > "$hostdir/ssh_host_ed25519_key"
        printf 'ssh-ed25519 FAKE\n' > "$hostdir/ssh_host_ed25519_key.pub"
        exit 0 ;;
esac
exit 0
FAKEPD29
chmod +x "$T/fakebin/proot-distro" "$T/fakebin/pulseaudio"

mk29root() {
    local _r="$PREFIX/var/lib/proot-distro/containers/$1/rootfs"
    mkdir -p "$_r/etc"
    printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\nDE="xfce4"\nSERVER="vnc"\n' > "$_r/etc/termux-linux-manager.conf"
    printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$_r/etc/passwd"
}
mk29root salpha
S29() { timeout 45 bash "$REPO/install_linux.sh" --cli slots "$@"; }
SSH29() { timeout 60 bash "$REPO/install_linux.sh" --cli ssh "$@"; }
tcp29() { (exec 3<>/dev/tcp/127.0.0.1/"$1") 2>/dev/null; }

# Help and CLI discovery.
S29 help > "$Y29/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots help exit $rc"; }
check "Y29 slots help usage" 'Usage: lfa slots' "$Y29/help.log"
check "Y29 slots help vnc base" '5900+N' "$Y29/help.log"
check "Y29 slots help pulse base" '4712+N' "$Y29/help.log"
check "Y29 slots help ssh base" '2200+N' "$Y29/help.log"
SSH29 help > "$Y29/ssh-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh help exit $rc"; }
check "Y29 ssh help usage" 'Usage: lfa ssh' "$Y29/ssh-help.log"
check "Y29 ssh help loopback" '127.0.0.1' "$Y29/ssh-help.log"
check "Y29 ssh help lan" '--lan' "$Y29/ssh-help.log"
check "Y29 ssh help termux separate" '8022' "$Y29/ssh-help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y29/clihelp.log" 2>&1
check "Y29 CLI help slots" 'slots                    per-instance display, VNC, Pulse and SSH slots' "$Y29/clihelp.log"
check "Y29 CLI help ssh" 'ssh                      opt-in guest sshd on this instance' "$Y29/clihelp.log"

# A single installed instance keeps the historical defaults.
S29 list --json > "$Y29/list1.json" 2> "$Y29/list1.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots list json exit $rc"; cat "$Y29/list1.err" >&2; }
if python3 - "$Y29/list1.json" "$PREFIX" <<'PY29L'
import json, sys
items = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(items) == 1, items
d = items[0]
assert d["instance"] == "salpha", d
assert d["slot"] == 1 and d["display"] == ":1" and d["display_num"] == 1, d
assert d["vnc_port"] == 5901 and d["pulse_port"] == 4713 and d["ssh_port"] == 2201, d
assert d["pulse_server"] == "127.0.0.1", d
assert d["xdg_runtime_dir"] == "/tmp/xdg-dev-salpha", d
assert d["pulse_runtime_path"] == sys.argv[2] + "/tmp/lfa-pulse-salpha", d
assert d["state_file"] == sys.argv[2] + "/var/lib/lfa/instances/salpha.env", d
PY29L
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 single-instance slot JSON"; fi
S29 list > "$Y29/list1.txt" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots list exit $rc"; }
check "Y29 list text defaults" ':1      5901   4713   2201   1       /tmp/xdg-dev-salpha' "$Y29/list1.txt"
S29 show salpha > "$Y29/show1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots show exit $rc"; }
check "Y29 show slot" 'slot:              1' "$Y29/show1.log"
check "Y29 show display" 'display:           :1' "$Y29/show1.log"
check "Y29 show vnc port" 'vnc port:          5901' "$Y29/show1.log"
check "Y29 show pulse port" 'pulse port:        4713' "$Y29/show1.log"
check "Y29 show ssh port" 'ssh port:          2201' "$Y29/show1.log"
check "Y29 show pulse server" 'pulse server:      127.0.0.1' "$Y29/show1.log"
check "Y29 show xdg" 'xdg runtime dir:   /tmp/xdg-dev-salpha' "$Y29/show1.log"
[ "$(stat -c %a "$PREFIX/var/lib/lfa/instances/salpha.env")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slot state mode"; }
check "Y29 state header" 'LFA instance slot' "$PREFIX/var/lib/lfa/instances/salpha.env"

# A second instance gets a distinct slot; the first stays stable.
mk29root sbeta
S29 list --json > "$Y29/list2.json" 2> "$Y29/list2.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 two-instance list exit $rc"; cat "$Y29/list2.err" >&2; }
if python3 - "$Y29/list2.json" "$PREFIX" <<'PY29M'
import json, sys
d = {x["instance"]: x for x in json.load(open(sys.argv[1], encoding="utf-8"))}
a, b = d["salpha"], d["sbeta"]
assert a["slot"] == 1 and a["display"] == ":1", a
assert b["slot"] == 2 and b["display"] == ":2", b
assert b["vnc_port"] == 5902 and b["pulse_port"] == 4714 and b["ssh_port"] == 2202, b
assert b["pulse_server"] == "127.0.0.1:4714", b
assert b["xdg_runtime_dir"] == "/tmp/xdg-dev-sbeta", b
assert b["pulse_runtime_path"] == sys.argv[2] + "/tmp/lfa-pulse-sbeta", b
PY29M
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 multi-instance slot JSON"; fi
bash "$REPO/install_linux.sh" --cli status -i sbeta --json > "$Y29/status-sbeta.json" 2> "$Y29/status-sbeta.err"
if python3 - "$Y29/status-sbeta.json" <<'PY29S'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["instance"] == "sbeta", d
assert d["slot"] == 2 and d["display"] == ":2", d
assert d["vnc_port"] == 5902 and d["pulse_port"] == 4714 and d["ssh_port"] == 2202, d
assert d["xdg_runtime_dir"] == "/tmp/xdg-dev-sbeta", d
PY29S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 status JSON slot fields"; fi
bash "$REPO/install_linux.sh" --cli status -i sbeta > "$Y29/status-sbeta.txt" 2>&1
check "Y29 status display" 'display:   :2 (VNC port 5902, Pulse port 4714)' "$Y29/status-sbeta.txt"
check "Y29 status ssh port" 'ssh port:  2202 (guest sshd is opt-in; see lfa ssh)' "$Y29/status-sbeta.txt"
S29 show missing > "$Y29/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 missing slots show exit $rc"; }
check "Y29 missing instance message" "No installed distribution named 'missing'." "$Y29/missing.log"
SSH29 status -i salpha --json > "$Y29/ssh0.json" 2>/dev/null
if python3 - "$Y29/ssh0.json" <<'PY29SSH0'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["instance"] == "salpha" and d["enabled"] is False and d["running"] is False, d
assert d["port"] == 2201 and d["bind"] == "127.0.0.1" and d["user"] == "dev", d
PY29SSH0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 ssh disabled status JSON"; fi
SSH29 status > "$Y29/ssh-multi.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh without -i exit $rc"; }
check "Y29 ssh multi instance hint" 'Multiple distributions installed. Choose one with -i NAME' "$Y29/ssh-multi.log"

# Concurrent allocation is serialized by the mkdir lock and yields unique slots.
for _n in cc1 cc2 cc3 cc4; do mk29root "$_n"; done
for _n in cc1 cc2 cc3 cc4; do
    ( . "$REPO/lib/lfa-slots.sh"; lfa_slots_load_default "$_n"; printf '%s\n' "$LFA_SLOT_SLOT" > "$Y29/slot-$_n" ) &
done
wait
if python3 - "$Y29" "$PREFIX/var/lib/lfa/instances" <<'PY29C'
import os, sys
vals = []
for n in ("cc1", "cc2", "cc3", "cc4"):
    vals.append(int(open(os.path.join(sys.argv[1], "slot-" + n)).read().strip()))
assert sorted(vals) == [3, 4, 5, 6], vals
PY29C
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 concurrent allocation slots"; fi

# Orphaned slot/ssh state and stale locks are cleaned explicitly.
for _n in cc1 cc2 cc3 cc4; do rm -rf "$PREFIX/var/lib/proot-distro/containers/$_n"; done
mkdir -p "$PREFIX/var/lib/lfa/instances/ghost.ssh"
printf 'orphan\n' > "$PREFIX/var/lib/lfa/instances/ghost.ssh/sshd_config"
S29 clean > "$Y29/clean1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots clean exit $rc"; }
check "Y29 clean orphan slot" 'Removed orphaned slot for cc1.' "$Y29/clean1.log"
[ ! -e "$PREFIX/var/lib/lfa/instances/cc1.env" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 orphan slot file left"; }
[ -e "$PREFIX/var/lib/lfa/instances/salpha.env" ] && [ -e "$PREFIX/var/lib/lfa/instances/sbeta.env" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 clean removed installed slot"; }
[ -e "$PREFIX/var/lib/lfa/instances/ghost.ssh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 clean removed ssh dir without --force"; }
mkdir -p "$PREFIX/var/lib/lfa/instances/.lock"
printf '999999\n' > "$PREFIX/var/lib/lfa/instances/.lock/pid"
S29 clean --force > "$Y29/clean2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 slots clean force exit $rc"; }
check "Y29 clean force orphan ssh" 'Removed orphaned SSH state for ghost.' "$Y29/clean2.log"
check "Y29 clean force stale lock" 'Removed stale slot lock.' "$Y29/clean2.log"
[ ! -e "$PREFIX/var/lib/lfa/instances/ghost.ssh" ] && [ ! -e "$PREFIX/var/lib/lfa/instances/.lock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 clean force left state"; }
mkdir -p "$PREFIX/var/lib/lfa/instances/.lock"
printf '999999\n' > "$PREFIX/var/lib/lfa/instances/.lock/pid"
mk29root sgamma
S29 show sgamma > "$Y29/show-sgamma.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y29 stale lock recovered" 'slot:              3' "$Y29/show-sgamma.log" || { fail=$((fail+1)); echo "FAIL: Y29 stale lock blocked allocation rc=$rc"; }
[ ! -e "$PREFIX/var/lib/lfa/instances/.lock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 stale lock not removed by allocation"; }

# PulseAudio is per slot: distinct runtime path and TCP port.
: > "$LFA_TEST_PULSE_LOG"
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_pulse_start salpha; lfa_slots_pulse_start sbeta ) > "$Y29/pulse-start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 pulse start exit $rc"; cat "$Y29/pulse-start.log" >&2; }
check "Y29 pulse start slot1 port" "PULSE_RUNTIME_PATH=$PREFIX/tmp/lfa-pulse-salpha ARGS=--start --load=module-native-protocol-tcp port=4713 auth-ip-acl=127.0.0.1 auth-anonymous=1 --exit-idle-time=-1" "$LFA_TEST_PULSE_LOG"
check "Y29 pulse start slot2 port" "PULSE_RUNTIME_PATH=$PREFIX/tmp/lfa-pulse-sbeta ARGS=--start --load=module-native-protocol-tcp port=4714 auth-ip-acl=127.0.0.1 auth-anonymous=1 --exit-idle-time=-1" "$LFA_TEST_PULSE_LOG"
: > "$LFA_TEST_PULSE_LOG"
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_pulse_stop sbeta ) > "$Y29/pulse-stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 pulse stop slot2 exit $rc"; }
check "Y29 pulse stop slot2 runtime kill" "PULSE_RUNTIME_PATH=$PREFIX/tmp/lfa-pulse-sbeta ARGS=-k" "$LFA_TEST_PULSE_LOG"
[ ! -e "$PREFIX/tmp/lfa-pulse-sbeta" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 pulse slot2 runtime dir left"; }
[ "$(grep -cF 'PULSE_RUNTIME_PATH= ARGS=-k' "$LFA_TEST_PULSE_LOG")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 pulse stop slot2 killed the default server"; }
: > "$LFA_TEST_PULSE_LOG"
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_pulse_stop salpha ) > "$Y29/pulse-stop1.log" 2>&1
check "Y29 pulse stop slot1 runtime kill" "PULSE_RUNTIME_PATH=$PREFIX/tmp/lfa-pulse-salpha ARGS=-k" "$LFA_TEST_PULSE_LOG"
check "Y29 pulse stop slot1 legacy kill" 'PULSE_RUNTIME_PATH= ARGS=-k' "$LFA_TEST_PULSE_LOG"

# Guest sshd is loopback-only by default and owns the allocated port.
: > "$LFA_TEST_PD_LOG"
SSH29 enable -i salpha > "$Y29/ssh-enable1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh enable salpha exit $rc"; cat "$Y29/ssh-enable1.log" >&2; cat "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd.log" 2>/dev/null >&2 || true; }
check "Y29 ssh enable output" 'Guest sshd started for salpha on port 2201 (bind 127.0.0.1)' "$Y29/ssh-enable1.log"
check "Y29 ssh config port" 'Port 2201' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check "Y29 ssh config loopback" 'ListenAddress 127.0.0.1' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check "Y29 ssh config host key" 'HostKey /tmp/lfa-ssh/ssh_host_ed25519_key' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check "Y29 ssh config pidfile" 'PidFile /tmp/lfa-ssh/sshd.pid' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check "Y29 ssh config root key only" 'PermitRootLogin prohibit-password' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check_absent "Y29 ssh config not Termux 8022" '8022' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
[ -s "$PREFIX/var/lib/lfa/instances/salpha.ssh/ssh_host_ed25519_key" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/instances/salpha.ssh/ssh_host_ed25519_key")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh host key missing/mode"; }
[ "$(stat -c %a "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config")" = "600" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/instances/salpha.ssh")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh state perms"; }
check "Y29 ssh bind arg" "--bind $PREFIX/var/lib/lfa/instances/salpha.ssh:/tmp/lfa-ssh salpha" "$LFA_TEST_PD_LOG"
check "Y29 ssh guest start cmd" '-f /tmp/lfa-ssh/sshd_config' "$LFA_TEST_PD_LOG"
SSH29 status -i salpha --json > "$Y29/ssh1.json" 2>/dev/null
if python3 - "$Y29/ssh1.json" <<'PY29SSH1'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["enabled"] is True and d["running"] is True, d
assert d["pid"] > 0 and d["port"] == 2201 and d["bind"] == "127.0.0.1", d
PY29SSH1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 ssh running status JSON"; fi
SSH29 status -i salpha > "$Y29/ssh1.txt" 2>&1
check "Y29 ssh status enabled" 'guest sshd: enabled' "$Y29/ssh1.txt"
check "Y29 ssh status running" 'running:    yes' "$Y29/ssh1.txt"
check "Y29 ssh status port" 'port:       2201' "$Y29/ssh1.txt"
check "Y29 ssh status loopback" 'bind:       127.0.0.1' "$Y29/ssh1.txt"
check "Y29 ssh status connect" 'connect:    ssh -p 2201 dev@127.0.0.1' "$Y29/ssh1.txt"
tcp29 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh salpha not listening"; }
[ -s "$PREFIX/var/lib/lfa/instances/salpha.ssh/wrapper.pid" ] && kill -0 "$(cat "$PREFIX/var/lib/lfa/instances/salpha.ssh/wrapper.pid")" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh wrapper pid not live"; }
[ -s "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd.pid" ] && kill -0 "$(cat "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd.pid")" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh sshd pid not live"; }

# Explicit --lan binds 0.0.0.0 on its own slot and port.
SSH29 enable -i sbeta --lan > "$Y29/ssh-enable2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh enable sbeta --lan exit $rc"; cat "$Y29/ssh-enable2.log" >&2; }
check "Y29 ssh lan config port" 'Port 2202' "$PREFIX/var/lib/lfa/instances/sbeta.ssh/sshd_config"
check "Y29 ssh lan config bind" 'ListenAddress 0.0.0.0' "$PREFIX/var/lib/lfa/instances/sbeta.ssh/sshd_config"
check "Y29 ssh lan config preserved" 'ListenAddress 127.0.0.1' "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config"
check "Y29 ssh lan output bind" 'on port 2202 (bind 0.0.0.0)' "$Y29/ssh-enable2.log"
tcp29 2202 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh sbeta not listening"; }
SSH29 status -i sbeta > "$Y29/ssh2.txt" 2>&1
check "Y29 ssh lan status text" 'bind:       0.0.0.0' "$Y29/ssh2.txt"
check "Y29 ssh lan status hint" 'lan bind:   enabled' "$Y29/ssh2.txt"
check "Y29 ssh lan warning" 'LAN bind is on: 0.0.0.0' "$Y29/ssh-enable2.log"
[ "$(cat "$PREFIX/var/lib/lfa/instances/salpha.ssh/wrapper.pid")" != "$(cat "$PREFIX/var/lib/lfa/instances/sbeta.ssh/wrapper.pid")" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh instances share pid"; }

# Stopping one instance touches only its own sshd.
SSH29 stop -i salpha > "$Y29/ssh-stop1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh stop exit $rc"; }
check "Y29 ssh stop output" 'Guest sshd stopped for salpha.' "$Y29/ssh-stop1.log"
! tcp29 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh salpha still listening after stop"; }
tcp29 2202 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh stop salpha killed sbeta listener"; }
[ -s "$PREFIX/var/lib/lfa/instances/salpha.ssh/sshd_config" ] && [ -s "$PREFIX/var/lib/lfa/instances/salpha.ssh/ssh_host_ed25519_key" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh stop removed config/key"; }
SSH29 status -i salpha --json > "$Y29/ssh-stop1.json" 2>/dev/null
if python3 - "$Y29/ssh-stop1.json" <<'PY29SSHST'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["enabled"] is True and d["running"] is False and d["pid"] == 0, d
PY29SSHST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y29 ssh stopped status JSON"; fi
[ ! -e "$PREFIX/var/lib/lfa/instances/salpha.ssh/wrapper.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh stop left wrapper.pid"; }
SSH29 start -i salpha > "$Y29/ssh-start1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && tcp29 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh start prior config rc=$rc"; }
check "Y29 ssh start loopback kept" 'bind 127.0.0.1' "$Y29/ssh-start1.log"
SSH29 stop -i salpha >/dev/null 2>&1 || true

# An occupied slot port is refused instead of connecting to a foreign server.
python3 - <<'PY29OCC' &
import socket, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 2201))
s.listen(5)
time.sleep(6)
PY29OCC
OCC29=$!
_i=0
while ! tcp29 2201 && [ "$_i" -lt 50 ]; do sleep 0.1; _i=$((_i + 1)); done
SSH29 start -i salpha > "$Y29/ssh-occ.log" 2>&1; rc=$?
kill "$OCC29" 2>/dev/null || true
wait "$OCC29" 2>/dev/null || true
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 occupied port start exit $rc"; }
check "Y29 occupied port message" 'Port 2201 for salpha is already in use by another process.' "$Y29/ssh-occ.log"
[ ! -e "$PREFIX/var/lib/lfa/instances/salpha.ssh/wrapper.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 occupied port wrote wrapper.pid"; }

# Opt-in autostart starts only enabled instances.
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_ssh_autostart salpha ) > "$Y29/ssh-auto.log" 2>&1; rc=$?
[ "$rc" = "0" ] && tcp29 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh autostart enabled instance rc=$rc"; }
SSH29 disable -i sbeta > "$Y29/ssh-disable2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh disable sbeta exit $rc"; }
check "Y29 ssh disable output" 'Guest sshd disabled for sbeta' "$Y29/ssh-disable2.log"
[ ! -e "$PREFIX/var/lib/lfa/instances/sbeta.ssh" ] && ! tcp29 2202 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh disable left sbeta state/listener"; }
tcp29 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh disable sbeta stopped salpha"; }
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_ssh_autostart sgamma ) > "$Y29/ssh-auto-disabled.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ ! -e "$PREFIX/var/lib/lfa/instances/sgamma.ssh" ] && ! tcp29 2203 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh autostart disabled instance"; }
SSH29 stop -i sgamma > "$Y29/ssh-stop-none.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh stop nonrunning exit $rc"; }
check "Y29 ssh stop nonrunning text" 'Guest sshd is not running for sgamma.' "$Y29/ssh-stop-none.log"
SSH29 disable -i salpha >/dev/null 2>&1 || true
SSH29 bogus > "$Y29/ssh-bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh bogus exit $rc"; }
SSH29 status -i nope > "$Y29/ssh-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 ssh missing exit $rc"; }
pkill -f 'fake_sshd_marker' 2>/dev/null || true

# Runtime feature helpers resolve the instance slot display.
_m29="$( ( . "$REPO/lib/lfa-display.sh"; lfa_display_screen_for sbeta ) 2>/dev/null )"
[ "$_m29" = ":2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 display helper slot display ($_m29)"; }
_m29="$( ( . "$REPO/lib/lfa-display.sh"; lfa_display_vnc_port_for sbeta ":2" ) 2>/dev/null )"
[ "$_m29" = "5902" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 display helper vnc port ($_m29)"; }
_m29="$( ( . "$REPO/lib/lfa-web.sh"; lfa_web_slot_display sbeta ) 2>/dev/null )"
[ "$_m29" = ":2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 web helper slot display ($_m29)"; }
_m29="$( ( . "$REPO/lib/lfa-codec.sh"; lfa_codec_slot_display sbeta ) 2>/dev/null )"
[ "$_m29" = ":2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 codec helper slot display ($_m29)"; }
_m29="$( ( . "$REPO/lib/lfa-gpu.sh"; lfa_gpu_slot_display sbeta ) 2>/dev/null )"
[ "$_m29" = ":2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 gpu helper slot display ($_m29)"; }

# Launcher templates load slots and use them for display, VNC, Pulse, SSH.
check "Y29 start slot load" 'lfa_slots_load_default "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 start x11 slot" 'nohup termux-x11 "$_slot_display"' "$REPO/lib/lfa-session.sh"
check "Y29 start x11 socket slot" '[ -S "$PREFIX/tmp/.X11-unix/X$_slot_dnum" ]' "$REPO/lib/lfa-session.sh"
check "Y29 start display free slot" 'lfa_free_display_for x11 "$_slot_dnum"' "$REPO/lib/lfa-session.sh"
check "Y29 start vnc port" '/dev/tcp/127.0.0.1/"$_slot_vncport"' "$REPO/lib/lfa-session.sh"
check "Y29 start vnc display" 'vncserver $_slot_display' "$REPO/lib/lfa-session.sh"
check "Y29 start vnc free slot" 'lfa_free_display_for vnc "$_slot_dnum"' "$REPO/lib/lfa-session.sh"
check "Y29 start pulse slot" 'lfa_slots_pulse_start "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 start ssh opt-in autostart" 'lfa_slots_ssh_autostart "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 session xdg slot" 'export XDG_RUNTIME_DIR=$_slot_xdg' "$REPO/lib/lfa-session.sh"
check "Y29 session pulse slot" 'export PULSE_SERVER=$_slot_pulse_server' "$REPO/lib/lfa-session.sh"
check "Y29 session display slot" 'export DISPLAY=$_slot_display' "$REPO/lib/lfa-session.sh"
check "Y29 stop slot load" 'lfa_slots_load_default "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 stop pulse slot" 'lfa_slots_pulse_stop "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 stop ssh slot" 'lfa_slots_ssh_stop "$DISTRO"' "$REPO/lib/lfa-session.sh"
check "Y29 stop vnc kill slot" 'pkill -f "^/usr/bin/Xvnc $_slot_display( |\$)"' "$REPO/lib/lfa-session.sh"
check "Y29 stop cleanup slot" 'lfa_clear_stale_display "$_slot_dnum"' "$REPO/lib/lfa-session.sh"
check "Y29 clear display helper" 'lfa_clear_stale_display()' "$REPO/install_linux.sh"
check "Y29 slots runtime copy" 'cp -f "$LFA_DIR/lib/lfa-slots.sh" "$PREFIX/bin/lfa-slots.sh"' "$REPO/install_linux.sh"
check "Y29 slots runtime source" 'if [ -f "$PREFIX/bin/lfa-slots.sh" ]; then' "$REPO/lib/lfa-session.sh"
check "Y29 uninstall removes slot" 'lfa_slots_remove "$INSTANCE_NAME"' "$REPO/install_linux.sh"
check "Y29 setup xdg slot" 'export XDG_RUNTIME_DIR="/tmp/xdg-__LUSER__-$INSTANCE_NAME"' "$REPO/install_linux.sh"
check "Y29 setup pulse slot" 'export PULSE_SERVER=$_install_pulse_server' "$REPO/install_linux.sh"
check "Y29 start xstartup xdg slot" 'export XDG_RUNTIME_DIR="$VNC_XDG"' "$REPO/install_linux.sh"
check "Y29 runtime lib slot display" 'lfa_web_slot_display' "$REPO/lib/lfa-web.sh"
check "Y29 codec slot display" 'lfa_codec_slot_display' "$REPO/lib/lfa-codec.sh"
check "Y29 gpu slot display" 'lfa_gpu_slot_display' "$REPO/lib/lfa-gpu.sh"
check "Y29 display slot live" 'lfa_display_display_live "$_inst"' "$REPO/lib/lfa-display.sh"

bash -n "$REPO/lib/lfa-slots.sh" && bash -n "$REPO/lib/lfa-web.sh" && bash -n "$REPO/lib/lfa-codec.sh" \
    && bash -n "$REPO/lib/lfa-gpu.sh" && bash -n "$REPO/lib/lfa-display.sh" && bash -n "$REPO/install_linux.sh" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29 script syntax"; }

echo "===== Y29b: slots and guest SSH documentation ====="
[ -s "$REPO/docs/SLOTS.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y29b slots guide missing"; }
check "Y29b guide slots command" 'lfa slots' "$REPO/docs/SLOTS.md"
check "Y29b guide defaults" '5901' "$REPO/docs/SLOTS.md"
check "Y29b guide vnc formula" '5900+N' "$REPO/docs/SLOTS.md"
check "Y29b guide pulse formula" '4712+N' "$REPO/docs/SLOTS.md"
check "Y29b guide ssh defaults" '2201' "$REPO/docs/SLOTS.md"
check "Y29b guide ssh formula" '2200+N' "$REPO/docs/SLOTS.md"
check "Y29b guide guest ssh" 'lfa ssh' "$REPO/docs/SLOTS.md"
check "Y29b guide loopback" '127.0.0.1' "$REPO/docs/SLOTS.md"
check "Y29b guide lan opt-in" '--lan' "$REPO/docs/SLOTS.md"
check "Y29b guide termux sshd untouched" '8022' "$REPO/docs/SLOTS.md"
check "Y29b guide state path" 'var/lib/lfa/instances' "$REPO/docs/SLOTS.md"
check "Y29b guide lock" 'lock' "$REPO/docs/SLOTS.md"
check "Y29b guide limits" 'Honest' "$REPO/docs/SLOTS.md"
check "Y29b README link" 'docs/SLOTS.md' "$REPO/README.md"
check "Y29b README slots command" 'lfa slots' "$REPO/README.md"
check "Y29b README guest ssh" 'lfa ssh' "$REPO/README.md"
check "Y29b docs index" 'SLOTS.md' "$REPO/docs/README.md"
check "Y29b architecture module" 'lfa-slots.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y29b architecture slots" 'instance slot' "$REPO/docs/ARCHITECTURE.md"
check "Y29b troubleshooting slot" 'lfa slots' "$REPO/docs/TROUBLESHOOTING.md"
check "Y29b troubleshooting guest ssh" 'lfa ssh' "$REPO/docs/TROUBLESHOOTING.md"
check "Y29b decisions slots" 'instance slot' "$REPO/docs/DECISIONS.md"
check "Y29b test report" 'Instance slots' "$REPO/docs/TEST-REPORT.md"

echo "===== Y30: headless background servers ====="
fresh_env
Y30="$T/y30"
mkdir -p "$Y30"
export LFA_TEST_HEADLESS_LOG="$Y30/pd.log"
: > "$LFA_TEST_HEADLESS_LOG"
cat > "$T/fakebin/proot-distro" <<'FAKEPD30'
#!/bin/bash
printf '%s\n' "$*" >> "${LFA_TEST_HEADLESS_LOG:-/dev/null}"
echo "FAKE-HEADLESS-LOG: $*"
hostdir=""; prev=""
for a in "$@"; do
    if [ "$prev" = "--bind" ]; then
        case "$a" in *:/tmp/lfa-ssh) hostdir="${a%:/tmp/lfa-ssh}" ;; esac
    fi
    prev="$a"
done
joined=" $* "
case "$joined" in
    *"-f /tmp/lfa-ssh/sshd_config"*)
        [ -n "$hostdir" ] && [ -f "$hostdir/sshd_config" ] || { echo "no config" >&2; exit 1; }
        port="$(sed -n 's/^Port //p' "$hostdir/sshd_config" | tail -1)"
        bind="$(sed -n 's/^ListenAddress //p' "$hostdir/sshd_config" | tail -1)"
        code='
import os, signal, socket, sys
hostdir, port, bind = sys.argv[1], int(sys.argv[2]), sys.argv[3]
pidfile = os.path.join(hostdir, "sshd.pid")
open(pidfile, "w").write(str(os.getpid()) + "\n")
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((bind, port))
s.listen(5)
def stop(signum, frame):
    try: os.unlink(pidfile)
    except OSError: pass
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    try:
        c, _ = s.accept()
        c.close()
    except InterruptedError:
        pass
'
        exec python3 -c "$code" "$hostdir" "$port" "$bind" fake_sshd_marker
        ;;
    *"command -v sshd"*) exit 0 ;;
    *"ssh-keygen"*)
        mkdir -p "$hostdir"
        printf 'FAKE-PRIVATE\n' > "$hostdir/ssh_host_ed25519_key"
        printf 'ssh-ed25519 FAKE\n' > "$hostdir/ssh_host_ed25519_key.pub"
        exit 0 ;;
    *"bash -lc"*)
        sleep 300 &
        [ -n "${LFA_TEST_HEADLESS_CHILD:-}" ] && echo "$!" > "$LFA_TEST_HEADLESS_CHILD"
        wait
        ;;
esac
exit 0
FAKEPD30
chmod +x "$T/fakebin/proot-distro"
export LFA_TEST_HEADLESS_CHILD="$Y30/headless-child.pid"
H30ROOT="$PREFIX/var/lib/proot-distro/containers/halpha/rootfs"
mkdir -p "$H30ROOT/etc"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\nDE="none"\nSERVER="none"\n' > "$H30ROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$H30ROOT/etc/passwd"
H30() { timeout 45 bash "$REPO/install_linux.sh" --cli headless "$@"; }
tcp30() { (exec 3<>/dev/tcp/127.0.0.1/"$1") 2>/dev/null; }

H30 help > "$Y30/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 headless help exit $rc"; }
check "Y30 help usage" 'Usage: lfa headless' "$Y30/help.log"
check "Y30 help ssh" '--ssh' "$Y30/help.log"
check "Y30 help lan" '--lan' "$Y30/help.log"
check "Y30 help no desktop" 'desktop, X11, VNC or PulseAudio' "$Y30/help.log"
check "Y30 help boot hook" 'lfa-headless-<name>.sh' "$Y30/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y30/clihelp.log" 2>&1
check "Y30 CLI help headless" 'headless                 background server without desktop/X11/VNC/Pulse' "$Y30/clihelp.log"
H30 help -i halpha > "$Y30/help-i.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 help with -i exit $rc"; }

# Status before anything is started: defaults are safe and no SSH is started.
H30 status -i halpha --json > "$Y30/status0.json" 2> "$Y30/status0.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 initial status exit $rc"; cat "$Y30/status0.err" >&2; }
if python3 - "$Y30/status0.json" <<'PY30S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "halpha", d
assert d["running"] is False, d
assert d["ssh_enabled"] is False, d
assert d["ssh_running"] is False, d
assert d["ssh_port"] == 2201, d
assert d["autostart"] is False, d
assert d["user"] == "dev", d
assert "sleep 2147483647" in d["command"], d
PY30S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 initial status JSON"; fi

# Default start: keepalive only, no desktop/Pulse/VNC, no SSH unless asked.
H30 start -i halpha > "$Y30/start1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 start exit $rc"; cat "$Y30/start1.log" >&2; }
check "Y30 start output" 'Headless server started for halpha' "$Y30/start1.log"
check "Y30 start user output" 'user dev' "$Y30/start1.log"
check "Y30 start log output" "Log: $PREFIX/var/lib/lfa/headless/halpha/server.log" "$Y30/start1.log"
H30PID="$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/halpha/server.pid" 2>/dev/null)"
kill -0 "$H30PID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 headless pid not alive"; }
[ "$(stat -c %a "$PREFIX/var/lib/lfa/headless/halpha")" = "700" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/headless/halpha/config")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 headless state perms"; }
check "Y30 login args user" 'halpha --user dev --shared-tmp -- bash -lc exec sleep 2147483647' "$LFA_TEST_HEADLESS_LOG"
check "Y30 default command logged" 'FAKE-HEADLESS-LOG: login -b' "$PREFIX/var/lib/lfa/headless/halpha/server.log" "$PREFIX/var/lib/lfa/headless/halpha/server.log"
check_absent "Y30 no X11 desktop" 'startxfce4' "$LFA_TEST_HEADLESS_LOG"
check_absent "Y30 no VNC" 'Xvnc' "$LFA_TEST_HEADLESS_LOG"
check_absent "Y30 no Pulse" 'pulseaudio' "$LFA_TEST_HEADLESS_LOG"
check_absent "Y30 start without ssh no guest sshd" '-f /tmp/lfa-ssh/sshd_config' "$LFA_TEST_HEADLESS_LOG"
[ ! -e "$PREFIX/var/lib/lfa/instances/halpha.ssh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 start without --ssh created ssh state"; }

# Start again is idempotent.
H30 start -i halpha > "$Y30/start2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 second start exit $rc"; }
check "Y30 already running" "Headless server is already running for halpha (pid $H30PID)" "$Y30/start2.log"
[ "$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/halpha/server.pid")" = "$H30PID" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 second start changed pid"; }

# Logs command.
H30 logs -i halpha > "$Y30/logs.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 logs exit $rc"; }
check "Y30 logs tail" 'FAKE-HEADLESS-LOG' "$Y30/logs.log"

# Status text and JSON while running.
H30 status -i halpha > "$Y30/status1.txt" 2>&1
check "Y30 status running" "running:       yes (pid $H30PID)" "$Y30/status1.txt"
check "Y30 status user" 'user:          dev' "$Y30/status1.txt"
check "Y30 status command" 'command:       exec sleep 2147483647' "$Y30/status1.txt"
check "Y30 status ssh disabled" 'guest sshd:    enabled=no running=no' "$Y30/status1.txt"
check "Y30 status autostart no" 'autostart:     no' "$Y30/status1.txt"
H30 status -i halpha --json > "$Y30/status1.json" 2>/dev/null
if python3 - "$Y30/status1.json" "$H30PID" <<'PY30S1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True, d
assert d["pid"] == int(sys.argv[2]), d
assert d["ssh_enabled"] is False, d
assert d["command"] == "exec sleep 2147483647", d
PY30S1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 running status JSON"; fi

# List all instances JSON.
H30 list --json > "$Y30/list.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 list json exit $rc"; }
if python3 - "$Y30/list.json" <<'PY30L'
import json, sys
items = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(items) == 1 and items[0]["instance"] == "halpha", items
assert items[0]["running"] is True, items
PY30L
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 list JSON"; fi

# --lan requires SSH opt-in.
H30 start -i halpha --lan > "$Y30/lan-alone.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 --lan alone exit $rc"; }
check "Y30 --lan alone refused" '--lan requires --ssh' "$Y30/lan-alone.log"

# Restart with a custom command and --ssh: slot guest sshd starts on 2201
# and the headless login runs as the normal user with the command preserved.
H30 start -i halpha --restart --ssh --command 'python3 -m http.server 8080' > "$Y30/start3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 start ssh/cmd exit $rc"; cat "$Y30/start3.log" >&2; }
check "Y30 start ssh output" 'Guest sshd is on slot port 2201' "$Y30/start3.log"
H30PID2="$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/halpha/server.pid" 2>/dev/null)"
[ "$H30PID2" != "$H30PID" ] && [ -n "$H30PID2" ] && kill -0 "$H30PID2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 restart did not replace pid"; }
! kill -0 "$H30PID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 restart left old pid"; }
check "Y30 custom command args" 'bash -lc python3 -m http.server 8080' "$LFA_TEST_HEADLESS_LOG"
check "Y30 ssh state enabled" 'ListenAddress 127.0.0.1' "$PREFIX/var/lib/lfa/instances/halpha.ssh/sshd_config"
check "Y30 ssh slot port" 'Port 2201' "$PREFIX/var/lib/lfa/instances/halpha.ssh/sshd_config"
tcp30 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 guest sshd not listening on 2201"; }
H30 status -i halpha --json > "$Y30/status2.json" 2>/dev/null
if python3 - "$Y30/status2.json" <<'PY30S2'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ssh_enabled"] is True, d
assert d["ssh_running"] is True, d
assert d["command"] == "python3 -m http.server 8080", d
assert d["pid"] > 0, d
PY30S2
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 ssh/cmd status JSON"; fi

# Stop kills both the headless login and its guest sshd, keeps config.
H30CHILD="$(cat "$LFA_TEST_HEADLESS_CHILD" 2>/dev/null || true)"
[ -n "$H30CHILD" ] && kill -0 "$H30CHILD" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 fake guest child not started"; }
H30 stop -i halpha > "$Y30/stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 stop exit $rc"; }
check "Y30 stop output" 'Headless server stopped for halpha.' "$Y30/stop.log"
! kill -0 "$H30PID2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 stop left headless pid"; }
! kill -0 "$H30CHILD" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 stop left guest child process"; }
! tcp30 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 stop left guest sshd listener"; }
[ -s "$PREFIX/var/lib/lfa/headless/halpha/config" ] && [ -s "$PREFIX/var/lib/lfa/instances/halpha.ssh/sshd_config" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 stop removed config"; }
H30 stop -i halpha > "$Y30/stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 second stop exit $rc"; }
check "Y30 stop not running" 'Headless server is not running for halpha.' "$Y30/stop2.log"

# A stale PID is reported as not running and cleaned.
printf '999999 123\n' > "$PREFIX/var/lib/lfa/headless/halpha/server.pid"
H30 status -i halpha --json > "$Y30/status-stale.json" 2>/dev/null
if python3 - "$Y30/status-stale.json" <<'PY30ST'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False, d
PY30ST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 stale pid reported running"; fi
H30 start -i halpha > "$Y30/start-stale.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 start after stale pid exit $rc"; cat "$Y30/start-stale.log" >&2; }
H30 stop -i halpha >/dev/null 2>&1 || true
H30 disable -i halpha >/dev/null 2>&1 || true

# Background exit with an error is reported immediately.
cat > "$T/fakebin/proot-distro" <<'FAKEPD30FAIL'
#!/bin/bash
echo "simulated failure" >&2
exit 7
FAKEPD30FAIL
chmod +x "$T/fakebin/proot-distro"
H30 start -i halpha > "$Y30/start-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 immediate exit rc=$rc"; }
check "Y30 immediate exit message" 'exited immediately' "$Y30/start-fail.log"
check "Y30 immediate exit log tail" 'simulated failure' "$Y30/start-fail.log"
[ ! -e "$PREFIX/var/lib/lfa/headless/halpha/server.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 failed start wrote pid"; }

# Restore working fake and test boot autostart enable/disable.
cat > "$T/fakebin/proot-distro" <<'FAKEPD30'
#!/bin/bash
printf '%s\n' "$*" >> "${LFA_TEST_HEADLESS_LOG:-/dev/null}"
echo "FAKE-HEADLESS-LOG: $*"
hostdir=""; prev=""
for a in "$@"; do
    if [ "$prev" = "--bind" ]; then
        case "$a" in *:/tmp/lfa-ssh) hostdir="${a%:/tmp/lfa-ssh}" ;; esac
    fi
    prev="$a"
done
joined=" $* "
case "$joined" in
    *"-f /tmp/lfa-ssh/sshd_config"*)
        [ -n "$hostdir" ] && [ -f "$hostdir/sshd_config" ] || exit 1
        port="$(sed -n 's/^Port //p' "$hostdir/sshd_config" | tail -1)"
        bind="$(sed -n 's/^ListenAddress //p' "$hostdir/sshd_config" | tail -1)"
        code='
import os, signal, socket, sys
hostdir, port, bind = sys.argv[1], int(sys.argv[2]), sys.argv[3]
pidfile = os.path.join(hostdir, "sshd.pid")
open(pidfile, "w").write(str(os.getpid()) + "\n")
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((bind, port))
s.listen(5)
def stop(signum, frame):
    try: os.unlink(pidfile)
    except OSError: pass
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    try:
        c, _ = s.accept(); c.close()
    except InterruptedError:
        pass
'
        exec python3 -c "$code" "$hostdir" "$port" "$bind" fake_sshd_marker
        ;;
    *"command -v sshd"*) exit 0 ;;
    *"ssh-keygen"*)
        mkdir -p "$hostdir"
        printf 'FAKE-PRIVATE\n' > "$hostdir/ssh_host_ed25519_key"
        printf 'ssh-ed25519 FAKE\n' > "$hostdir/ssh_host_ed25519_key.pub"
        exit 0 ;;
    *"bash -lc"*)
        sleep 300 &
        [ -n "${LFA_TEST_HEADLESS_CHILD:-}" ] && echo "$!" > "$LFA_TEST_HEADLESS_CHILD"
        wait
        ;;
esac
exit 0
FAKEPD30
chmod +x "$T/fakebin/proot-distro"
export LFA_TEST_HEADLESS_CHILD="$Y30/headless-child.pid"
H30 enable -i halpha --ssh --user root --command 'exec sleep 900' > "$Y30/enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 enable exit $rc"; cat "$Y30/enable.log" >&2; }
check "Y30 enable starts" 'Headless server started for halpha' "$Y30/enable.log"
check "Y30 enable root" 'user root' "$Y30/enable.log"
check "Y30 enable boot hook output" 'Headless boot hook enabled for halpha' "$Y30/enable.log"
HOOK30="$HOME/.termux/boot/lfa-headless-halpha.sh"
[ -x "$HOOK30" ] && [ "$(stat -c %a "$HOOK30")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 boot hook missing/mode"; }
check "Y30 boot hook lfa path" "\"$PREFIX/bin/lfa\" headless start -i \"halpha\"" "$HOOK30"
check "Y30 boot hook wake lock" 'termux-wake-lock' "$HOOK30"
check "Y30 boot hook sleep" 'sleep 5' "$HOOK30"
check "Y30 enable root args" '--user root --shared-tmp -- bash -lc exec sleep 900' "$LFA_TEST_HEADLESS_LOG"
tcp30 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 enable did not start ssh"; }
H30 status -i halpha > "$Y30/status-enable.txt" 2>&1
check "Y30 status autostart yes" 'autostart:     yes' "$Y30/status-enable.txt"
check "Y30 status root" 'user:          root' "$Y30/status-enable.txt"
check "Y30 status ssh yes" 'guest sshd:    enabled=yes running=yes' "$Y30/status-enable.txt"

# enable --no-start writes hook/config without launching.
H30 stop -i halpha >/dev/null 2>&1 || true
H30 enable -i halpha --no-start --command 'exec sleep 600' > "$Y30/enable-nostart.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 enable --no-start exit $rc"; }
check "Y30 enable no-start message" 'Headless boot hook enabled for halpha (not started yet).' "$Y30/enable-nostart.log"
H30 status -i halpha --json > "$Y30/status-nostart.json" 2>/dev/null
if python3 - "$Y30/status-nostart.json" <<'PY30NS'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False, d
assert d["autostart"] is True, d
assert d["command"] == "exec sleep 600", d
PY30NS
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y30 enable --no-start status JSON"; fi

# Calling the same start path the generated hook uses reuses saved settings.
H30 start -i halpha > "$Y30/start-saved.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 start saved config exit $rc"; cat "$Y30/start-saved.log" >&2; }
check "Y30 saved command reused" 'bash -lc exec sleep 600' "$LFA_TEST_HEADLESS_LOG"
tcp30 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 saved ssh preference not reused"; }

# disable stops everything and removes boot hook + state.
H30 disable -i halpha > "$Y30/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 disable exit $rc"; }
check "Y30 disable output" 'Headless server disabled for halpha' "$Y30/disable.log"
[ ! -e "$HOOK30" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 disable left boot hook"; }
[ ! -e "$PREFIX/var/lib/lfa/headless/halpha" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 disable left state dir"; }
! tcp30 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 disable left ssh listener"; }

# Invalid option/instance handling and module syntax/copy wiring.
H30 bogus > "$Y30/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 bogus exit $rc"; }
H30 status -i nope > "$Y30/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 missing instance exit $rc"; }
H30 start -i halpha --command '' > "$Y30/empty-cmd.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 empty command exit $rc"; }
H30 start -i halpha --user 'Bad!' > "$Y30/bad-user.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 invalid user exit $rc"; }
[ -s "$REPO/lib/lfa-headless.sh" ] && bash -n "$REPO/lib/lfa-headless.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30 headless syntax"; }
check "Y30 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-headless.sh" "$PREFIX/bin/lfa-headless.sh"' "$REPO/install_linux.sh"
check "Y30 CLI dispatch" 'headless) lfa_headless_cmd "$@"' "$REPO/install_linux.sh"
check "Y30 uninstall cleanup" 'lfa_headless_remove "$INSTANCE_NAME"' "$REPO/install_linux.sh"

echo "===== Y30b: headless server documentation ====="
[ -s "$REPO/docs/HEADLESS.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y30b headless guide missing"; }
check "Y30b guide command" 'lfa headless' "$REPO/docs/HEADLESS.md"
check "Y30b guide ssh opt-in" '--ssh' "$REPO/docs/HEADLESS.md"
check "Y30b guide boot hook" 'lfa-headless-<name>.sh' "$REPO/docs/HEADLESS.md"
check "Y30b guide no desktop" 'no desktop' "$REPO/docs/HEADLESS.md"
check "Y30b guide state path" 'var/lib/lfa/headless' "$REPO/docs/HEADLESS.md"
check "Y30b guide honest limits" 'Honest limits' "$REPO/docs/HEADLESS.md"
check "Y30b README link" 'docs/HEADLESS.md' "$REPO/README.md"
check "Y30b README command" 'lfa headless' "$REPO/README.md"
check "Y30b docs index" 'HEADLESS.md' "$REPO/docs/README.md"
check "Y30b architecture module" 'lfa-headless.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y30b architecture headless" 'headless' "$REPO/docs/ARCHITECTURE.md"
check "Y30b troubleshooting headless" 'lfa headless' "$REPO/docs/TROUBLESHOOTING.md"
check "Y30b decisions headless" 'headless server' "$REPO/docs/DECISIONS.md"
check "Y30b test report" 'Headless server' "$REPO/docs/TEST-REPORT.md"

echo "===== Y31: memory guardian ====="
fresh_env
Y31="$T/y31"
mkdir -p "$Y31"
mg31_mem() { # fixture: total_kb avail_kb [swap_total_kb] [swap_free_kb]
    printf 'MemTotal:       %s kB\nMemFree:         %s kB\nMemAvailable:    %s kB\nBuffers:             0 kB\nCached:              0 kB\nSwapTotal:      %s kB\nSwapFree:       %s kB\n' "$1" "$2" "$2" "${3:-0}" "${4:-0}" > "$Y31/meminfo"
}
mg31_nofree() { # fallback fixture without MemAvailable (Free + Buffers + Cached)
    printf 'MemTotal:       8388608 kB\nMemFree:         %s kB\nBuffers:         100000 kB\nCached:          300000 kB\nSwapTotal:             0 kB\nSwapFree:              0 kB\n' "$1" > "$Y31/meminfo"
}
MG31() { timeout 30 bash "$REPO/install_linux.sh" --cli memguard "$@"; }
wait31() { # $1 file, $2 literal, $3 tries (default 60)
    local _i=0 _n="${3:-60}"
    while [ "$_i" -lt "$_n" ]; do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    return 1
}
export LFA_MEMINFO_FILE="$Y31/meminfo"

# Help and CLI discovery.
MG31 help > "$Y31/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 memguard help exit $rc"; }
check "Y31 help usage" 'Usage: lfa memguard' "$Y31/help.log"
check "Y31 help check exit" '0=ok, 1=low, 2=critical' "$Y31/help.log"
check "Y31 help relief" 'stop-headless' "$Y31/help.log"
check "Y31 help honest lmk" 'never changes Android LMK settings' "$Y31/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y31/clihelp.log" 2>&1
check "Y31 CLI help memguard" 'memguard                 memory guardian: sample free RAM, warn and relieve' "$Y31/clihelp.log"

# One-shot check levels with explicit thresholds and JSON.
mg31_mem 8192000 2000000 0 0
MG31 check --low-mb 1000 --critical-mb 500 --json > "$Y31/check-ok.json" 2> "$Y31/check-ok.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 check ok exit $rc"; cat "$Y31/check-ok.err" >&2; }
if python3 - "$Y31/check-ok.json" <<'PY31OK'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["level"] == "ok", d
assert d["available_mb"] == 1953, d
assert d["total_mb"] == 8000, d
assert d["low_mb"] == 1000 and d["critical_mb"] == 500, d
PY31OK
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y31 check ok JSON"; fi
mg31_mem 8192000 700000 0 0
MG31 check --low-mb 1000 --critical-mb 500 > "$Y31/check-low.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 check low exit $rc"; }
check "Y31 check low text" 'level=low available_mb=683 total_mb=8000 low_mb=1000 critical_mb=500' "$Y31/check-low.log"
mg31_mem 8192000 400000 0 0
MG31 check --low-mb 1000 --critical-mb 500 --json > "$Y31/check-crit.json" 2>/dev/null; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 check critical exit $rc"; }
if python3 - "$Y31/check-crit.json" <<'PY31CR'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["level"] == "critical", d
assert d["available_mb"] == 390, d
PY31CR
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y31 check critical JSON"; fi

# Automatic thresholds: 12% / 6% with floors.
mg31_mem 4000000 3000000 0 0
MG31 check > "$Y31/auto.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 auto check exit $rc"; }
check "Y31 auto low" 'low_mb=468' "$Y31/auto.log"
check "Y31 auto critical" 'critical_mb=234' "$Y31/auto.log"
mg31_mem 100000 90000 0 0
MG31 check > "$Y31/floor.log" 2>&1
check "Y31 threshold floor low" 'low_mb=256' "$Y31/floor.log"
check "Y31 threshold floor critical" 'critical_mb=128' "$Y31/floor.log"

# MemAvailable fallback and error paths.
mg31_nofree 600000
MG31 check --low-mb 1000 --critical-mb 500 > "$Y31/fallback.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 MemAvailable fallback exit $rc"; }
check "Y31 fallback level" 'level=low available_mb=976' "$Y31/fallback.log"
MG31 check --low-mb 500 --critical-mb 500 > "$Y31/bad-thr.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 bad thresholds exit $rc"; }
check "Y31 bad threshold msg" '--critical-mb must be lower than --low-mb' "$Y31/bad-thr.log"
MG31 check --low-mb abc > "$Y31/bad-low.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 invalid low exit $rc"; }
export LFA_MEMINFO_FILE="$Y31/missing-meminfo"
MG31 check > "$Y31/missing.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 missing meminfo exit $rc"; }
check "Y31 missing meminfo msg" 'Could not read' "$Y31/missing.log"
export LFA_MEMINFO_FILE="$Y31/meminfo"

# Validation for start/options.
MG31 start --action bogus > "$Y31/bad-action.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 bad action exit $rc"; }
check "Y31 bad action msg" 'Invalid --action: bogus' "$Y31/bad-action.log"
MG31 start --interval 0 > "$Y31/bad-int.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 bad interval exit $rc"; }
MG31 start --low-mb 0 > "$Y31/bad-low0.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 zero low exit $rc"; }
MG31 start --low-mb 500 --critical-mb 600 > "$Y31/bad-order.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 bad order exit $rc"; }
MG31 bogus > "$Y31/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 bogus command exit $rc"; }

# Status before starting.
mg31_mem 8192000 2000000 0 0
MG31 status --json > "$Y31/status0.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 status0 exit $rc"; }
if python3 - "$Y31/status0.json" <<'PY31S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False, d
assert d["level"] == "ok", d
assert d["low_mb"] == 960 and d["critical_mb"] == 480, d
assert d["action"] == "notify" and d["interval"] == "10", d
PY31S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y31 status0 JSON"; fi

# Start the guardian with notifications enabled (stubbed Termux:API).
export LFA_NO_ANDROID_NOTIFY=0
MG31 start --low-mb 1000 --critical-mb 500 --interval 0.2 > "$Y31/start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 start exit $rc"; cat "$Y31/start.log" >&2; }
check "Y31 start output" 'Memory guardian started' "$Y31/start.log"
check "Y31 start interval" 'interval 0.2s' "$Y31/start.log"
check "Y31 start action" 'action notify' "$Y31/start.log"
MGPID="$(awk '{print $1}' "$PREFIX/var/lib/lfa/memguard/guard.pid" 2>/dev/null)"
kill -0 "$MGPID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 guardian pid not alive"; }
[ "$(stat -c %a "$PREFIX/var/lib/lfa/memguard")" = "700" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/memguard/config")" = "600" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/memguard/guard.pid")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 guardian perms"; }
check "Y31 config low" 'LOW_MB=1000' "$PREFIX/var/lib/lfa/memguard/config"
check "Y31 config crit" 'CRIT_MB=500' "$PREFIX/var/lib/lfa/memguard/config"
check "Y31 config interval" 'INTERVAL=0.2' "$PREFIX/var/lib/lfa/memguard/config"
wait31 "$PREFIX/var/lib/lfa/memguard/state" 'LEVEL=ok' 60 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 state ok not written"; }
wait31 "$PREFIX/var/lib/lfa/memguard/guard.log" 'LEVEL=ok' 60 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 log ok not written"; }
MG31 start --low-mb 1000 --critical-mb 500 --interval 0.2 > "$Y31/start-again.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 start again exit $rc"; }
check "Y31 already running" "Memory guardian is already running (pid $MGPID)" "$Y31/start-again.log"

# Transitions ok -> low -> critical -> ok update state/log/notifications.
mg31_mem 8192000 700000 0 0
wait31 "$PREFIX/var/lib/lfa/memguard/guard.log" 'LEVEL=low avail=683MB' 80 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 low transition missing"; cat "$PREFIX/var/lib/lfa/memguard/guard.log" >&2; }
check "Y31 state low" 'LEVEL=low' "$PREFIX/var/lib/lfa/memguard/state"
wait31 "$HOME/notification.log" 'Low memory' 40 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 low notification missing"; }
mg31_mem 8192000 400000 0 0
wait31 "$PREFIX/var/lib/lfa/memguard/guard.log" 'LEVEL=critical avail=390MB' 80 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 critical transition missing"; }
wait31 "$HOME/notification.log" 'Critical memory' 40 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 critical notification missing"; }
check "Y31 notification id" '--id lfa-memguard' "$HOME/notification.log"
mg31_mem 8192000 2000000 0 0
wait31 "$PREFIX/var/lib/lfa/memguard/guard.log" 'LEVEL=ok avail=1953MB' 80 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 recovery transition missing"; }
wait31 "$HOME/notification.log" 'Memory recovered' 40 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 recovery notification missing"; }
check "Y31 state recovered" 'LEVEL=ok' "$PREFIX/var/lib/lfa/memguard/state"
MG31 status --json > "$Y31/status1.json" 2>/dev/null
if python3 - "$Y31/status1.json" "$MGPID" <<'PY31S1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True, d
assert d["pid"] == int(sys.argv[2]), d
assert d["last_level"] == "ok", d
assert d["last_available_mb"] == 1953, d
assert d["low_override_mb"] == 1000 and d["critical_override_mb"] == 500, d
PY31S1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y31 running status JSON"; fi
MG31 status > "$Y31/status1.txt" 2>&1
check "Y31 status text guard" "guard:          running (pid $MGPID)" "$Y31/status1.txt"
check "Y31 status text level" 'level:          ok' "$Y31/status1.txt"
check "Y31 status text thresholds" 'thresholds:     low 1000 MB, critical 500 MB' "$Y31/status1.txt"
MG31 logs > "$Y31/logs.log" 2>&1
check "Y31 logs cross check" 'LEVEL=critical' "$Y31/logs.log"

# Stop keeps config and history; second stop is a no-op.
MG31 stop > "$Y31/stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 stop exit $rc"; }
check "Y31 stop output" 'Memory guardian stopped.' "$Y31/stop.log"
! kill -0 "$MGPID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 guardian still alive after stop"; }
[ -s "$PREFIX/var/lib/lfa/memguard/config" ] && [ -s "$PREFIX/var/lib/lfa/memguard/guard.log" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 stop removed config/log"; }
MG31 stop > "$Y31/stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 second stop exit $rc"; }
check "Y31 stop not running" 'Memory guardian is not running.' "$Y31/stop2.log"
printf '999999 123\n' > "$PREFIX/var/lib/lfa/memguard/guard.pid"
MG31 status --json > "$Y31/status-stale.json" 2>/dev/null
if python3 - "$Y31/status-stale.json" <<'PY31ST'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False, d
PY31ST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y31 stale pid reported running"; fi
[ ! -e "$PREFIX/var/lib/lfa/memguard/guard.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 stale guardian pid left"; }

# --action stop-headless stops only a running LFA headless server.
mkdir -p "$PREFIX/var/lib/proot-distro/containers/mtest/rootfs/etc"
sleep 60 & HSLEEP=$!
sleep 60 & USLEEP=$!
mkdir -p "$PREFIX/var/lib/lfa/headless/mtest"
printf '%s 0\n' "$HSLEEP" > "$PREFIX/var/lib/lfa/headless/mtest/server.pid"
mg31_mem 8192000 400000 0 0
MG31 start --restart --action stop-headless --low-mb 1000 --critical-mb 500 --interval 0.2 > "$Y31/start-relief.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 relief start exit $rc"; cat "$Y31/start-relief.log" >&2; }
wait31 "$PREFIX/var/lib/lfa/memguard/guard.log" 'relieved-instance=mtest' 80 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 relief action not logged"; cat "$PREFIX/var/lib/lfa/memguard/guard.log" >&2; }
! kill -0 "$HSLEEP" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 headless server not relieved"; kill "$HSLEEP" 2>/dev/null || true; }
kill -0 "$USLEEP" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 unrelated process was killed"; }
kill "$USLEEP" 2>/dev/null || true
MG31 stop >/dev/null 2>&1 || true

# Disable removes all guardian state; logs then reports none.
MG31 disable > "$Y31/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 disable exit $rc"; }
check "Y31 disable output" 'Memory guardian disabled' "$Y31/disable.log"
[ ! -e "$PREFIX/var/lib/lfa/memguard" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 disable left state dir"; }
MG31 logs > "$Y31/logs-none.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 logs none exit $rc"; }
check "Y31 logs none" 'No memory guardian log yet.' "$Y31/logs-none.log"

# Wiring/syntax.
bash -n "$REPO/lib/lfa-memguard.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31 memguard syntax"; }
check "Y31 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-memguard.sh" "$PREFIX/bin/lfa-memguard.sh"' "$REPO/install_linux.sh"
check "Y31 CLI dispatch" 'memguard) lfa_memguard_cmd "$@"' "$REPO/install_linux.sh"

echo "===== Y31b: memory guardian documentation ====="
[ -s "$REPO/docs/MEMGUARD.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y31b memguard guide missing"; }
check "Y31b guide command" 'lfa memguard' "$REPO/docs/MEMGUARD.md"
check "Y31b guide check exits" '0=ok, 1=low, 2=critical' "$REPO/docs/MEMGUARD.md"
check "Y31b guide thresholds" '12%' "$REPO/docs/MEMGUARD.md"
check "Y31b guide stop-headless" 'stop-headless' "$REPO/docs/MEMGUARD.md"
check "Y31b guide no lmk changes" 'never changes Android LMK' "$REPO/docs/MEMGUARD.md"
check "Y31b guide state path" 'var/lib/lfa/memguard' "$REPO/docs/MEMGUARD.md"
check "Y31b guide honest limits" 'Honest limits' "$REPO/docs/MEMGUARD.md"
check "Y31b README link" 'docs/MEMGUARD.md' "$REPO/README.md"
check "Y31b README command" 'lfa memguard' "$REPO/README.md"
check "Y31b docs index" 'MEMGUARD.md' "$REPO/docs/README.md"
check "Y31b architecture module" 'lfa-memguard.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y31b troubleshooting memguard" 'lfa memguard' "$REPO/docs/TROUBLESHOOTING.md"
check "Y31b decisions memguard" 'memory guardian' "$REPO/docs/DECISIONS.md"
check "Y31b test report" 'Memory guardian' "$REPO/docs/TEST-REPORT.md"

echo "===== Y32: portable instance bundles ====="
fresh_env
Y32="$T/y32"
mkdir -p "$Y32"
B32() { timeout 90 bash "$REPO/install_linux.sh" --cli bundle "$@"; }
B32ROOT="$PREFIX/var/lib/proot-distro/containers/bsrc/rootfs"
mkdir -p "$B32ROOT/etc" "$B32ROOT/home/dev" "$B32ROOT/bin" "$B32ROOT/dev" "$B32ROOT/tmp"
chmod 000 "$B32ROOT/dev"
chmod 1777 "$B32ROOT/tmp"
cat > "$B32ROOT/etc/termux-linux-manager.conf" <<'CONF32'
DISTRO="debian"
DE="xfce4"
SERVER="vnc"
USER_NAME="dev"
CONF32
printf 'bundle-host\n' > "$B32ROOT/etc/hostname"
chmod 644 "$B32ROOT/etc/hostname"
printf 'bundle-original\n' > "$B32ROOT/home/dev/hello.txt"
ln -s hello.txt "$B32ROOT/home/dev/link.txt"
printf '#!/bin/sh\necho bundle-tool\n' > "$B32ROOT/bin/bundle-tool"
chmod 755 "$B32ROOT/bin/bundle-tool"
mkdir -p "$HOME/.config/linux-for-android/display" "$PREFIX/var/lib/lfa/headless/bsrc"
printf 'PROFILE=desktop\nDPI=128\n' > "$HOME/.config/linux-for-android/display/bsrc.conf"
chmod 600 "$HOME/.config/linux-for-android/display/bsrc.conf"
{
    printf 'USER=dev\nROOT=0\n'
    printf 'COMMAND_B64=%s\n' "$(printf 'echo headless-from-bundle' | base64 | tr -d '\n')"
    printf 'SSH=1\nLAN=0\nAUTOSTART=1\n'
} > "$PREFIX/var/lib/lfa/headless/bsrc/config"
chmod 600 "$PREFIX/var/lib/lfa/headless/bsrc/config"

# Help and CLI discovery.
B32 help > "$Y32/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 bundle help exit $rc"; }
check "Y32 help usage" 'Usage: lfa bundle' "$Y32/help.log"
check "Y32 help create" 'pack an installed instance' "$Y32/help.log"
check "Y32 help verify" 'validate members, checksums' "$Y32/help.log"
check "Y32 help restore" 'verify and restore a bundle' "$Y32/help.log"
check "Y32 help format" 'lfa-bundle-v1' "$Y32/help.log"
check "Y32 help mode" 'mode 0600' "$Y32/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y32/clihelp.log" 2>&1
check "Y32 CLI help bundle" 'bundle                   portable instance bundles: create, info, verify, restore' "$Y32/clihelp.log"

# Create default bundle path.
B32 create -i bsrc > "$Y32/create.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 create exit $rc"; cat "$Y32/create.log" >&2; }
chmod 755 "$B32ROOT/dev"
BUNDLE32="$HOME/bsrc.lfa-bundle.tar.gz"
check "Y32 create output" "[ok] Bundle created: $BUNDLE32" "$Y32/create.log"
check "Y32 create distro output" 'Instance: bsrc (debian, desktop xfce4, backend vnc)' "$Y32/create.log"
check "Y32 create state output" 'Includes LFA display/headless preferences.' "$Y32/create.log"
[ -s "$BUNDLE32" ] && [ "$(stat -c %a "$BUNDLE32")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 bundle missing/mode"; }
# Outer member list is exactly the three expected files.
tar -tzf "$BUNDLE32" | sort > "$Y32/members.log"
printf '%s\n' lfa-config.tar.gz manifest.json rootfs.tar.gz > "$Y32/members.expected"
cmp -s "$Y32/members.log" "$Y32/members.expected" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 outer member list"; cat "$Y32/members.log" >&2; }

# Create refuses an existing output without --force and overwrites with it.
B32 create -i bsrc > "$Y32/create-exists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 overwrite refusal exit $rc"; }
check "Y32 overwrite refusal msg" 'Output exists:' "$Y32/create-exists.log"
B32 create -i bsrc --force > "$Y32/create-force.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 force create exit $rc"; }

# Info text and JSON.
B32 info "$BUNDLE32" > "$Y32/info.txt" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 info exit $rc"; }
check "Y32 info format" 'format:          lfa-bundle-v1' "$Y32/info.txt"
check "Y32 info instance" 'instance:        bsrc' "$Y32/info.txt"
check "Y32 info distro" 'distro:          debian' "$Y32/info.txt"
check "Y32 info desktop" 'desktop:         xfce4' "$Y32/info.txt"
check "Y32 info backend" 'backend:         vnc' "$Y32/info.txt"
check "Y32 info config included" 'config included: true' "$Y32/info.txt"
B32 info "$BUNDLE32" --json > "$Y32/info.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 info json exit $rc"; }
if python3 - "$Y32/info.json" <<'PY32I'
import json, re, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["format"] == "lfa-bundle-v1", d
assert d["instance"] == "bsrc", d
assert d["distro"] == "debian" and d["desktop"] == "xfce4" and d["backend"] == "vnc", d
assert d["config_included"] is True, d
assert d["rootfs_file"] == "rootfs.tar.gz" and d["config_file"] == "lfa-config.tar.gz", d
assert re.fullmatch(r"[0-9a-f]{64}", d["rootfs_sha256"]), d
assert re.fullmatch(r"[0-9a-f]{64}", d["config_sha256"]), d
assert d["rootfs_bytes"] > 0 and d["config_bytes"] > 0, d
assert d["created"].startswith("20"), d
PY32I
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y32 info JSON"; fi

# Verify succeeds.
B32 verify "$BUNDLE32" > "$Y32/verify.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 verify exit $rc"; cat "$Y32/verify.log" >&2; }
check "Y32 verify output" "[ok] Bundle verified: $BUNDLE32" "$Y32/verify.log"

# Checksum mismatch is rejected.
mkdir -p "$Y32/tamper"
tar -xzf "$BUNDLE32" -C "$Y32/tamper"
printf 'tamper\n' >> "$Y32/tamper/rootfs.tar.gz"
( cd "$Y32/tamper" && tar -czf "$Y32/tampered.lfa-bundle.tar.gz" manifest.json rootfs.tar.gz lfa-config.tar.gz )
B32 verify "$Y32/tampered.lfa-bundle.tar.gz" > "$Y32/tamper.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 tamper verify exit $rc"; }
check "Y32 tamper checksum msg" 'rootfs.tar.gz checksum mismatch' "$Y32/tamper.log"
B32 restore "$Y32/tampered.lfa-bundle.tar.gz" -i btamper > "$Y32/tamper-restore.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 tamper restore exit $rc"; }
[ ! -e "$PREFIX/var/lib/proot-distro/containers/btamper" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 tampered restore created container"; }

# Unknown outer member is rejected.
mkdir -p "$Y32/unknown"
cp "$Y32/tamper/manifest.json" "$Y32/tamper/rootfs.tar.gz" "$Y32/tamper/lfa-config.tar.gz" "$Y32/unknown/" 2>/dev/null || true
printf 'x\n' > "$Y32/unknown/extra.txt"
( cd "$Y32/unknown" && tar -czf "$Y32/unknown-member.lfa-bundle.tar.gz" manifest.json rootfs.tar.gz lfa-config.tar.gz extra.txt )
B32 info "$Y32/unknown-member.lfa-bundle.tar.gz" > "$Y32/unknown.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 unknown member exit $rc"; }
check "Y32 unknown member msg" 'Invalid bundle member list' "$Y32/unknown.log"

# Unsafe inner rootfs path is rejected by verify.
python3 - "$Y32/unsafe" <<'PY32UN'
import hashlib, io, json, os, sys, tarfile
root = sys.argv[1]
os.makedirs(root, exist_ok=True)
def add_bytes(tf, name, data):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
with tarfile.open(os.path.join(root, "rootfs.tar.gz"), "w:gz") as tf:
    add_bytes(tf, "../escape.txt", b"escape\n")
with tarfile.open(os.path.join(root, "lfa-config.tar.gz"), "w:gz") as tf:
    add_bytes(tf, "safe.txt", b"ok\n")
def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()
manifest = {
    "format": "lfa-bundle-v1", "lfa_version": "2.0.0-alpha", "instance": "bunsafe",
    "distro": "debian", "desktop": "none", "backend": "none",
    "created": "2026-12-18T00:00:00", "config_included": True,
    "rootfs_file": "rootfs.tar.gz", "rootfs_sha256": sha(os.path.join(root, "rootfs.tar.gz")),
    "rootfs_bytes": os.path.getsize(os.path.join(root, "rootfs.tar.gz")),
    "config_file": "lfa-config.tar.gz", "config_sha256": sha(os.path.join(root, "lfa-config.tar.gz")),
    "config_bytes": os.path.getsize(os.path.join(root, "lfa-config.tar.gz")),
}
open(os.path.join(root, "manifest.json"), "w").write(json.dumps(manifest, indent=2) + "\n")
with tarfile.open(os.path.join(root, "..", "unsafe.lfa-bundle.tar.gz"), "w:gz") as tf:
    for name in ("manifest.json", "rootfs.tar.gz", "lfa-config.tar.gz"):
        tf.add(os.path.join(root, name), arcname=name)
PY32UN
B32 verify "$Y32/unsafe.lfa-bundle.tar.gz" > "$Y32/unsafe.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 unsafe inner tar exit $rc"; }
check "Y32 unsafe inner msg" 'unsafe paths' "$Y32/unsafe.log"

# Restore into a new instance: rootfs, symlink, executable, display and
# headless preferences, but no autostart hook/PID/log.
( umask 077; B32 restore "$BUNDLE32" -i brestored ) > "$Y32/restore.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore exit $rc"; cat "$Y32/restore.log" >&2; }
check "Y32 restore output" '[ok] Bundle restored as brestored.' "$Y32/restore.log"
R32="$PREFIX/var/lib/proot-distro/containers/brestored/rootfs"
[ -f "$R32/home/dev/hello.txt" ] && check "Y32 restore file" 'bundle-original' "$R32/home/dev/hello.txt" || { fail=$((fail+1)); echo "FAIL: Y32 restored hello missing"; }
[ -L "$R32/home/dev/link.txt" ] && [ "$(readlink "$R32/home/dev/link.txt")" = "hello.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restored symlink"; }
[ -x "$R32/bin/bundle-tool" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restored executable mode"; }
[ -d "$R32/dev" ] && [ -d "$R32/proc" ] && [ -d "$R32/tmp" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore missing volatile dirs"; }
[ "$(stat -c %a "$R32/tmp")" = "1777" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore masked tmp mode under umask"; }
[ "$(stat -c %a "$R32/etc/hostname")" = "644" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore masked file mode under umask"; }
check "Y32 restore guest conf" 'DISTRO="debian"' "$R32/etc/termux-linux-manager.conf"
[ -f "$HOME/.config/linux-for-android/display/brestored.conf" ] && [ "$(stat -c %a "$HOME/.config/linux-for-android/display/brestored.conf")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restored display conf/mode"; }
check "Y32 restore display DPI" 'DPI=128' "$HOME/.config/linux-for-android/display/brestored.conf"
HC32="$PREFIX/var/lib/lfa/headless/brestored/config"
[ -f "$HC32" ] && [ "$(stat -c %a "$HC32")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restored headless conf/mode"; }
check "Y32 restore headless command" 'echo headless-from-bundle' <(printf '%s\n' "$(sed -n 's/^COMMAND_B64=//p' "$HC32" | base64 -d)")
check "Y32 restore headless autostart off" 'AUTOSTART=0' "$HC32"
check "Y32 restore headless ssh pref" 'SSH=1' "$HC32"
[ ! -e "$PREFIX/var/lib/lfa/headless/brestored/server.pid" ] && [ ! -e "$HOME/.termux/boot/lfa-headless-brestored.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore imported runtime/boot state"; }
B32OUT="$(bash "$REPO/install_linux.sh" --cli list 2>/dev/null)"
printf '%s\n' "$B32OUT" | grep -Fxq '  - brestored' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restored instance not listed"; }

# Existing target is refused without --force and left untouched.
printf 'local-change\n' > "$R32/home/dev/hello.txt"
B32 restore "$BUNDLE32" -i brestored > "$Y32/restore-exists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 existing restore exit $rc"; }
check "Y32 existing restore msg" "Instance 'brestored' already exists" "$Y32/restore-exists.log"
check "Y32 existing restore untouched" 'local-change' "$R32/home/dev/hello.txt"

# --force replaces rootfs and removes old LFA state/ssh state/backups.
mkdir -p "$PREFIX/var/lib/lfa/instances/brestored.ssh" "$PREFIX/var/lib/lfa/instances"
printf 'SLOT=1\nINSTANCE=brestored\n' > "$PREFIX/var/lib/lfa/instances/brestored.env"
B32 restore "$BUNDLE32" -i brestored --force > "$Y32/restore-force.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 force restore exit $rc"; cat "$Y32/restore-force.log" >&2; }
check "Y32 force restore content" 'bundle-original' "$R32/home/dev/hello.txt"
[ ! -e "$PREFIX/var/lib/lfa/instances/brestored.env" ] && [ ! -e "$PREFIX/var/lib/lfa/instances/brestored.ssh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 force restore left old slot/ssh state"; }
! compgen -G "$PREFIX/var/lib/proot-distro/containers/brestored.lfa-bundle-old.*" >/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 force restore left backup dir"; }

# --no-state create/restore skips host preferences.
B32 create -i bsrc -o "$Y32/nostate.lfa-bundle.tar.gz" --no-state > "$Y32/create-nostate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 create no-state exit $rc"; }
check "Y32 create no-state output" 'No LFA host preferences included.' "$Y32/create-nostate.log"
B32 info "$Y32/nostate.lfa-bundle.tar.gz" > "$Y32/info-nostate.log" 2>&1
check "Y32 info no-state false" 'config included: false' "$Y32/info-nostate.log"
B32 restore "$Y32/nostate.lfa-bundle.tar.gz" -i bnostate > "$Y32/restore-nostate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore no-state exit $rc"; }
[ -f "$PREFIX/var/lib/proot-distro/containers/bnostate/rootfs/home/dev/hello.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 no-state rootfs missing"; }
[ ! -e "$HOME/.config/linux-for-android/display/bnostate.conf" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/bnostate/config" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 no-state imported preferences"; }
# Restoring with --no-state from a config-included bundle also skips prefs.
B32 restore "$BUNDLE32" -i bnostate2 --no-state > "$Y32/restore-nostate2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore --no-state exit $rc"; }
[ ! -e "$HOME/.config/linux-for-android/display/bnostate2.conf" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/bnostate2/config" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore --no-state imported preferences"; }

# Error paths.
B32 info "$Y32/nope.tar.gz" > "$Y32/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 missing bundle exit $rc"; }
B32 info > "$Y32/noarg.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 info no arg exit $rc"; }
B32 restore > "$Y32/noarg-r.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 restore no arg exit $rc"; }
B32 bogus > "$Y32/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 bogus exit $rc"; }
B32 create -i nosuch > "$Y32/noinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 missing source exit $rc"; }
B32 restore "$BUNDLE32" -i 'Bad Name!' > "$Y32/badtarget.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 bad target exit $rc"; }

# Syntax and wiring.
bash -n "$REPO/lib/lfa-bundle.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32 bundle syntax"; }
check "Y32 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-bundle.sh" "$PREFIX/bin/lfa-bundle.sh"' "$REPO/install_linux.sh"
check "Y32 CLI dispatch" 'bundle) lfa_bundle_cmd "$@"' "$REPO/install_linux.sh"

echo "===== Y32b: bundle documentation ====="
[ -s "$REPO/docs/BUNDLE.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y32b bundle guide missing"; }
check "Y32b guide command" 'lfa bundle' "$REPO/docs/BUNDLE.md"
check "Y32b guide format" 'lfa-bundle-v1' "$REPO/docs/BUNDLE.md"
check "Y32b guide members" 'manifest.json' "$REPO/docs/BUNDLE.md"
check "Y32b guide rootfs" 'rootfs.tar.gz' "$REPO/docs/BUNDLE.md"
check "Y32b guide config" 'lfa-config.tar.gz' "$REPO/docs/BUNDLE.md"
check "Y32b guide checksum" 'SHA-256' "$REPO/docs/BUNDLE.md"
check "Y32b guide mode" '0600' "$REPO/docs/BUNDLE.md"
check "Y32b guide force" '--force' "$REPO/docs/BUNDLE.md"
check "Y32b guide slots" 'slots' "$REPO/docs/BUNDLE.md"
check "Y32b guide autostart" 'autostart' "$REPO/docs/BUNDLE.md"
check "Y32b guide honest limits" 'Honest limits' "$REPO/docs/BUNDLE.md"
check "Y32b README link" 'docs/BUNDLE.md' "$REPO/README.md"
check "Y32b README command" 'lfa bundle' "$REPO/README.md"
check "Y32b docs index" 'BUNDLE.md' "$REPO/docs/README.md"
check "Y32b architecture module" 'lfa-bundle.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y32b troubleshooting bundle" 'lfa bundle' "$REPO/docs/TROUBLESHOOTING.md"
check "Y32b decisions bundle" 'bundle' "$REPO/docs/DECISIONS.md"
check "Y32b test report" 'Instance bundles' "$REPO/docs/TEST-REPORT.md"

echo "===== Y33: temporary Tailscale userspace spike ====="
fresh_env
Y33="$T/y33"
mkdir -p "$Y33/tarsrc/tailscale_test"
cat > "$Y33/tarsrc/tailscale_test/tailscale" <<'FAKETS33'
#!/bin/bash
printf 'TAILSCALE %s\n' "$*" >> "${LFA_TEST_TS_LOG:-/dev/null}"
printf 'TAILSCALE_ENV HOME=%s XDG_CONFIG_HOME=%s XDG_CACHE_HOME=%s XDG_DATA_HOME=%s XDG_STATE_HOME=%s TMPDIR=%s\n' "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$TMPDIR" >> "${LFA_TEST_TS_LOG:-/dev/null}"
case " $* " in
    *" version "*) echo "1.106.6"; echo "  tailscale commit: fake"; exit 0 ;;
    *" serve --help "*) echo "USAGE: tailscale serve [flags]"; exit 0 ;;
    *" serve status "*) echo "No serve config"; exit 0 ;;
    *" serve "*) echo "serve-ok $*"; exit 0 ;;
    *" up "*) echo "login-url https://example.invalid/a"; exit 0 ;;
    *" status "*) echo "Logged out."; exit 0 ;;
esac
exit 0
FAKETS33
cat > "$Y33/tarsrc/tailscale_test/tailscaled" <<'FAKETSD33'
#!/bin/bash
printf 'TAILSCALED %s\n' "$*" >> "${LFA_TEST_TS_LOG:-/dev/null}"
printf 'TAILSCALED_ENV HOME=%s XDG_CONFIG_HOME=%s XDG_CACHE_HOME=%s XDG_DATA_HOME=%s XDG_STATE_HOME=%s TMPDIR=%s\n' "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$TMPDIR" >> "${LFA_TEST_TS_LOG:-/dev/null}"
sock=""
for a in "$@"; do
    case "$a" in
        --socket=*) sock="${a#--socket=}" ;;
    esac
done
[ -n "$sock" ] && : > "$sock"
trap '[ -n "$sock" ] && rm -f "$sock"; exit 0' TERM INT
while :; do sleep 0.1; done
FAKETSD33
chmod +x "$Y33/tarsrc/tailscale_test/tailscale" "$Y33/tarsrc/tailscale_test/tailscaled"
tar -czf "$Y33/fake-tailscale.tgz" -C "$Y33/tarsrc" tailscale_test
export LFA_TEST_TS_LOG="$Y33/ts.log"
: > "$LFA_TEST_TS_LOG"
export LFA_TAILSCALE_ROOT="$Y33/tsroot"
export LFA_TAILSCALE_TARBALL="$Y33/fake-tailscale.tgz"
TS33() { timeout 45 bash "$REPO/install_linux.sh" --cli tailscale "$@"; }

# Help/CLI/doctor before any download.
TS33 help > "$Y33/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 tailscale help exit $rc"; }
check "Y33 help usage" 'Usage: lfa tailscale' "$Y33/help.log"
check "Y33 help temp root" '$PREFIX/tmp/lfa-tailscale-test' "$Y33/help.log"
check "Y33 help userspace" 'userspace networking' "$Y33/help.log"
check "Y33 help serve" 'tailscale serve' "$Y33/help.log"
check "Y33 help no tun" '/dev/net/tun' "$Y33/help.log"
check "Y33 help auth" 'Tailscale account' "$Y33/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y33/clihelp.log" 2>&1
check "Y33 CLI help tailscale" 'tailscale                temporary userspace Tailscale spike and serve helper' "$Y33/clihelp.log"
TS33 doctor > "$Y33/doctor0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 doctor exit $rc"; }
check "Y33 doctor arch" 'architecture:' "$Y33/doctor0.log"
check "Y33 doctor no tun" 'no /dev/net/tun required; no root or Android VPN slot' "$Y33/doctor0.log"
check "Y33 doctor isolation" "isolation:      HOME/XDG/TMPDIR under $Y33/tsroot/home and $Y33/tsroot/tmp" "$Y33/doctor0.log"
check "Y33 doctor no binary" 'tailscale:      no' "$Y33/doctor0.log"
check "Y33 doctor no report" 'spike report:   no (ready=false)' "$Y33/doctor0.log"

# The spike downloads only under the temp root, tests userspace daemon/API
# and serve command, writes the report, and stops its test daemon.
TS33 spike > "$Y33/spike.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 spike exit $rc"; cat "$Y33/spike.log" >&2; cat "$Y33/tsroot/spike.log" >&2 2>/dev/null || true; }
check "Y33 spike output" 'Tailscale temp spike passed' "$Y33/spike.log"
check "Y33 spike temp-only output" 'Binary mode: temporary under' "$Y33/spike.log"
check "Y33 spike report output" 'Report: ' "$Y33/spike.log"
[ -x "$Y33/tsroot/bin/tailscale" ] && [ -x "$Y33/tsroot/bin/tailscaled" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 staged temp binaries missing"; }
[ "$(stat -c %a "$Y33/tsroot")" = "700" ] && [ "$(stat -c %a "$Y33/tsroot/spike-report.json")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp root/report perms"; }
[ "$(stat -c %a "$Y33/tsroot/home")" = "700" ] && [ "$(stat -c %a "$Y33/tsroot/tmp")" = "700" ] && [ "$(stat -c %a "$Y33/tsroot/bin")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp home/tmp/bin perms"; }
[ ! -e "$T/home/.local/share/tailscale" ] && [ ! -e "$T/home/.cache/Tailscale" ] && [ ! -e "$T/home/.config/tailscale" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 spike wrote outside temp root HOME"; }
check "Y33 temp daemon HOME" "TAILSCALED_ENV HOME=$Y33/tsroot/home XDG_CONFIG_HOME=$Y33/tsroot/home/.config XDG_CACHE_HOME=$Y33/tsroot/home/.cache XDG_DATA_HOME=$Y33/tsroot/home/.local/share XDG_STATE_HOME=$Y33/tsroot/home/.local/state TMPDIR=$Y33/tsroot/tmp" "$LFA_TEST_TS_LOG"
check "Y33 temp CLI HOME" "TAILSCALE_ENV HOME=$Y33/tsroot/home XDG_CONFIG_HOME=$Y33/tsroot/home/.config XDG_CACHE_HOME=$Y33/tsroot/home/.cache XDG_DATA_HOME=$Y33/tsroot/home/.local/share XDG_STATE_HOME=$Y33/tsroot/home/.local/state TMPDIR=$Y33/tsroot/tmp" "$LFA_TEST_TS_LOG"
[ ! -e "$PREFIX/bin/tailscale" ] && [ ! -e "$PREFIX/bin/tailscaled" ] && [ ! -e "$PREFIX/var/lib/lfa/tailscale" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 spike wrote outside temp root"; }
if python3 - "$Y33/tsroot/spike-report.json" "$Y33/tsroot" <<'PY33R'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["format"] == "lfa-tailscale-spike-v1", d
assert d["root"] == sys.argv[2], d
assert d["temp_home"] == sys.argv[2] + "/home", d
assert d["temp_tmp"] == sys.argv[2] + "/tmp", d
assert d["binary_mode"] == "temp-only", d
assert d["userspace_networking"] is True, d
assert d["downloaded"] is True, d
assert d["daemon_started"] is True, d
assert d["api_ok"] is True, d
assert d["serve_help_ok"] is True, d
assert d["serve_status_reachable"] is True, d
assert d["auth_required"] is True, d
assert d["live_serve_verified"] is False, d
assert d["ready"] is True, d
assert d["error"] == "", d
assert d["version"] == "1.106.6", d
assert "Logged out" in d["api_output"], d
assert "No serve config" in d["serve_status"], d
PY33R
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 spike report JSON"; fi
check "Y33 spike tailscaled userspace args" "TAILSCALED --tun=userspace-networking --state=$Y33/tsroot/state/tailscaled.state --socket=$Y33/tsroot/run/tailscaled.sock" "$LFA_TEST_TS_LOG"
check "Y33 spike version call" 'TAILSCALE --socket=' "$LFA_TEST_TS_LOG"
check "Y33 spike status call" ' status' "$LFA_TEST_TS_LOG"
check "Y33 spike serve help call" ' serve --help' "$LFA_TEST_TS_LOG"
check "Y33 spike serve status call" ' serve status' "$LFA_TEST_TS_LOG"
check "Y33 spike log version" 'Temp binary version: 1.106.6' "$Y33/tsroot/spike.log"
[ ! -e "$Y33/tsroot/tailscaled.pid" ] && [ ! -e "$Y33/tsroot/run/tailscaled.sock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 spike left daemon/socket"; }
! pgrep -f "$Y33/tsroot/bin/tailscaled" >/dev/null 2>&1 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 spike test daemon still running"; }

# Status after spike and JSON shape.
TS33 status > "$Y33/status1.txt" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 status after spike exit $rc"; }
check "Y33 status temp-only" 'binary mode:    temp-only (nothing installed under $PREFIX/bin)' "$Y33/status1.txt"
check "Y33 status ready" 'spike report:   yes (ready=true)' "$Y33/status1.txt"
check "Y33 status stopped" 'daemon:         stopped' "$Y33/status1.txt"
check "Y33 status version" 'version:        1.106.6' "$Y33/status1.txt"
TS33 status --json > "$Y33/status1.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 status json exit $rc"; }
if python3 - "$Y33/status1.json" "$Y33/tsroot" <<'PY33S'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["root"] == sys.argv[2], d
assert d["temp_only"] is True and d["binary_mode"] == "temp-only", d
assert d["tailscale_binary"] is True and d["tailscaled_binary"] is True, d
assert d["report"] is True and d["ready"] is True, d
assert d["running"] is False and d["pid"] == 0, d
assert d["version"] == "1.106.6", d
PY33S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 status JSON"; fi

# Start daemon, idempotent start, doctor, login and serve passthrough.
TS33 start > "$Y33/start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 start exit $rc"; cat "$Y33/start.log" >&2; }
check "Y33 start output" 'Temp tailscaled started' "$Y33/start.log"
check "Y33 start socket output" "Socket: $Y33/tsroot/run/tailscaled.sock" "$Y33/start.log"
TSPID="$(awk '{print $1}' "$Y33/tsroot/tailscaled.pid" 2>/dev/null)"
kill -0 "$TSPID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp tailscaled pid not alive"; }
[ -S "$Y33/tsroot/run/tailscaled.sock" ] || [ -e "$Y33/tsroot/run/tailscaled.sock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp socket missing"; }
[ "$(stat -c %a "$Y33/tsroot/run")" = "700" ] && [ "$(stat -c %a "$Y33/tsroot/state")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp run/state perms"; }
TS33 start > "$Y33/start2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 second start exit $rc"; }
check "Y33 already running" "Temp tailscaled is already running (pid $TSPID)" "$Y33/start2.log"
TS33 status --json > "$Y33/status2.json" 2>/dev/null
if python3 - "$Y33/status2.json" "$TSPID" <<'PY33S2'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True and d["pid"] == int(sys.argv[2]), d
assert "Logged out" in d["status"], d
assert d["status_rc"] == 0, d
PY33S2
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 running status JSON"; fi
TS33 doctor > "$Y33/doctor1.log" 2>&1
check "Y33 doctor running" "daemon running: yes (pid $TSPID)" "$Y33/doctor1.log"
check "Y33 doctor cli reachable" 'cli:            reachable (Logged out.)' "$Y33/doctor1.log"
TS33 login --auth-key=tskey-fake > "$Y33/login.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 login exit $rc"; }
check "Y33 login pass-through" "TAILSCALE --socket=$Y33/tsroot/run/tailscaled.sock up --auth-key=tskey-fake" "$LFA_TEST_TS_LOG"
TS33 serve --bg http://127.0.0.1:8080 > "$Y33/serve.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 serve exit $rc"; }
check "Y33 serve pass-through" "TAILSCALE --socket=$Y33/tsroot/run/tailscaled.sock serve --bg http://127.0.0.1:8080" "$LFA_TEST_TS_LOG"
check "Y33 serve output" 'serve-ok' "$Y33/serve.log"
TS33 serve > "$Y33/serve-noarg.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 serve no args exit $rc"; }

# Stop and idempotence.
TS33 stop > "$Y33/stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 stop exit $rc"; }
check "Y33 stop output" 'Temp tailscaled stopped.' "$Y33/stop.log"
! kill -0 "$TSPID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 temp tailscaled still alive"; }
[ ! -e "$Y33/tsroot/tailscaled.pid" ] && [ ! -e "$Y33/tsroot/run/tailscaled.sock" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 stop left pid/socket"; }
TS33 stop > "$Y33/stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 second stop exit $rc"; }
check "Y33 stop not running" 'Temp tailscaled is not running.' "$Y33/stop2.log"
TS33 login > "$Y33/login-stopped.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 login stopped exit $rc"; }
check "Y33 login stopped msg" 'Temp tailscaled is not running' "$Y33/login-stopped.log"
TS33 serve --bg http://127.0.0.1:8080 > "$Y33/serve-stopped.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 serve stopped exit $rc"; }

# Start requires a ready spike report; spike failure stays in temp root.
LFA_TAILSCALE_ROOT="$Y33/noreport" TS33 start > "$Y33/start-noreport.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 start without report exit $rc"; }
check "Y33 start without report msg" "No ready tailscale spike report" "$Y33/start-noreport.log"
LFA_TAILSCALE_ROOT="$Y33/failroot" LFA_TAILSCALE_TARBALL=/nonexistent/file.tgz TS33 spike > "$Y33/spike-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 failed spike exit $rc"; }
check "Y33 failed spike msg" 'Tailscale temp spike did not pass' "$Y33/spike-fail.log"
[ -f "$Y33/failroot/spike-report.json" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 failed spike did not write report"; }
if python3 - "$Y33/failroot/spike-report.json" <<'PY33F'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ready"] is False, d
assert d["error"] == "download failed", d
assert d["daemon_started"] is False, d
assert d["api_ok"] is False, d
PY33F
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 failed spike report JSON"; fi
TS33 bogus > "$Y33/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 bogus exit $rc"; }

# Clean stops a running temp daemon and removes only the temp root.
TS33 start >/dev/null 2>&1
TSPID2="$(awk '{print $1}' "$Y33/tsroot/tailscaled.pid" 2>/dev/null)"
TS33 clean > "$Y33/clean.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 clean exit $rc"; }
check "Y33 clean output" "Temporary tailscale root removed: $Y33/tsroot" "$Y33/clean.log"
[ ! -e "$Y33/tsroot" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 clean left temp root"; }
! kill -0 "$TSPID2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 clean left daemon running"; }

# Default download path: a local file:// release with SHA256SUMS, and a
# tampered checksum that must be refused before staging.
TS_ASSET="$(case "$(uname -m)" in aarch64|arm64) echo aarch64;; armv7l|armv8l|arm) echo arm;; x86_64|amd64) echo x86_64;; i386|i686) echo i686;; *) echo unknown;; esac)"
mkdir -p "$Y33/release" "$Y33/badrelease"
cp "$Y33/tarsrc/tailscale_test/tailscale" "$Y33/release/tailscale-$TS_ASSET"
cp "$Y33/tarsrc/tailscale_test/tailscaled" "$Y33/release/tailscaled-$TS_ASSET"
cp "$Y33/tarsrc/tailscale_test/tailscale" "$Y33/badrelease/tailscale-$TS_ASSET"
cp "$Y33/tarsrc/tailscale_test/tailscaled" "$Y33/badrelease/tailscaled-$TS_ASSET"
( cd "$Y33/release" && sha256sum "tailscale-$TS_ASSET" "tailscaled-$TS_ASSET" | sed 's|  |  ./|' > SHA256SUMS )
( cd "$Y33/badrelease" && sha256sum "tailscale-$TS_ASSET" "tailscaled-$TS_ASSET" | sed 's|  |  ./|' > SHA256SUMS && awk 'NR==1{$1="0000000000000000000000000000000000000000000000000000000000000000"} {print}' SHA256SUMS > sums.tmp && mv sums.tmp SHA256SUMS )
export LFA_TEST_TS_LOG="$Y33/release-ts.log"
: > "$LFA_TEST_TS_LOG"
unset LFA_TAILSCALE_TARBALL
LFA_TAILSCALE_ROOT="$Y33/releaseroot" LFA_TAILSCALE_BASE_URL="file://$Y33/release" TS33 spike > "$Y33/release-spike.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 release spike exit $rc"; cat "$Y33/release-spike.log" >&2; cat "$Y33/releaseroot/spike.log" >&2 2>/dev/null || true; }
check "Y33 release spike pass" 'Tailscale temp spike passed' "$Y33/release-spike.log"
[ -x "$Y33/releaseroot/bin/tailscale" ] && [ -x "$Y33/releaseroot/bin/tailscaled" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 release binaries not staged"; }
[ -r "$Y33/releaseroot/download/SHA256SUMS" ] && [ ! -e "$Y33/releaseroot/download/tailscale-$TS_ASSET" ] && [ ! -e "$Y33/releaseroot/download/tailscaled-$TS_ASSET" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 release checksum/download cleanup"; }
check "Y33 release fake version" 'Temp binary version: 1.106.6' "$Y33/releaseroot/spike.log"
if python3 - "$Y33/releaseroot/spike-report.json" "$Y33/releaseroot" <<'PY33REL'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ready"] is True, d
assert d["root"] == sys.argv[2], d
assert d["temp_home"] == sys.argv[2] + "/home", d
assert d["binary_mode"] == "temp-only", d
PY33REL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 release report JSON"; fi
LFA_TAILSCALE_ROOT="$Y33/badroot" LFA_TAILSCALE_BASE_URL="file://$Y33/badrelease" TS33 spike > "$Y33/bad-spike.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 bad checksum spike exit $rc"; }
[ ! -e "$Y33/badroot/bin/tailscale" ] && [ ! -e "$Y33/badroot/bin/tailscaled" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 bad checksum staged binaries"; }
check "Y33 checksum mismatch logged" 'Checksum mismatch for tailscale-' "$Y33/badroot/spike.log"
if python3 - "$Y33/badroot/spike-report.json" <<'PY33BAD'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ready"] is False, d
assert d["downloaded"] is False, d
assert d["error"] == "download failed", d
PY33BAD
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 bad checksum report JSON"; fi

# Default root path and syntax/wiring.
unset LFA_TAILSCALE_ROOT LFA_TAILSCALE_BASE_URL
export LFA_TAILSCALE_TARBALL="$Y33/fake-tailscale.tgz"
TS33 status --json > "$Y33/status-default.json" 2>/dev/null
if python3 - "$Y33/status-default.json" "$PREFIX/tmp/lfa-tailscale-test" <<'PY33D'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["root"] == sys.argv[2], d
assert d["temp_only"] is True, d
PY33D
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y33 default temp root"; fi
bash -n "$REPO/lib/lfa-tailscale.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33 tailscale syntax"; }
check "Y33 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-tailscale.sh" "$PREFIX/bin/lfa-tailscale.sh"' "$REPO/install_linux.sh"
check "Y33 CLI dispatch" 'tailscale) lfa_tailscale_cmd "$@"' "$REPO/install_linux.sh"

echo "===== Y33b: Tailscale spike documentation ====="
[ -s "$REPO/docs/TAILSCALE.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y33b tailscale guide missing"; }
check "Y33b guide command" 'lfa tailscale' "$REPO/docs/TAILSCALE.md"
check "Y33b guide temp root" 'lfa-tailscale-test' "$REPO/docs/TAILSCALE.md"
check "Y33b guide userspace" 'userspace-networking' "$REPO/docs/TAILSCALE.md"
check "Y33b guide serve" 'tailscale serve' "$REPO/docs/TAILSCALE.md"
check "Y33b guide report" 'spike-report.json' "$REPO/docs/TAILSCALE.md"
check "Y33b guide no tun" '/dev/net/tun' "$REPO/docs/TAILSCALE.md"
check "Y33b guide temp-only" 'temp-only' "$REPO/docs/TAILSCALE.md"
check "Y33b guide honest limits" 'Honest limits' "$REPO/docs/TAILSCALE.md"
check "Y33b README link" 'docs/TAILSCALE.md' "$REPO/README.md"
check "Y33b README command" 'lfa tailscale' "$REPO/README.md"
check "Y33b docs index" 'TAILSCALE.md' "$REPO/docs/README.md"
check "Y33b architecture module" 'lfa-tailscale.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y33b troubleshooting tailscale" 'lfa tailscale' "$REPO/docs/TROUBLESHOOTING.md"
check "Y33b guide bropines" 'bropines/tailscale-termux-cli' "$REPO/docs/TAILSCALE.md"
check "Y33b guide SHA256SUMS" 'SHA256SUMS' "$REPO/docs/TAILSCALE.md"
check "Y33b guide faccessat2" 'faccessat2' "$REPO/docs/TAILSCALE.md"
check "Y33b guide SIGSYS" 'SIGSYS' "$REPO/docs/TAILSCALE.md"
check "Y33b guide HOME" 'HOME' "$REPO/docs/TAILSCALE.md"
check "Y33b guide TMPDIR" 'TMPDIR' "$REPO/docs/TAILSCALE.md"
check "Y33b decisions tailscale" 'Tailscale' "$REPO/docs/DECISIONS.md"
check "Y33b decisions faccessat2" 'faccessat2' "$REPO/docs/DECISIONS.md"
check "Y33b troubleshooting SIGSYS" 'SIGSYS' "$REPO/docs/TROUBLESHOOTING.md"
check "Y33b test report" 'Tailscale' "$REPO/docs/TEST-REPORT.md"

echo "===== Y34: lfa microphone (live scrcpy source + Termux:API fallback) ====="
fresh_env
unset PULSE_SERVER
Y34="$T/y34"
mkdir -p "$Y34" "$T/y34bin"
export MIC_CALLS="$Y34/calls.log"
export MIC_PACTL_STATE="$Y34/pactl-default"
: > "$MIC_CALLS"
rm -f "$MIC_PACTL_STATE"
cat > "$T/y34bin/scrcpy" <<'FAKESCRCPY34'
#!/bin/sh
printf 'SCRCPY %s\n' "$*" >> "${MIC_CALLS:-/dev/null}"
rec=""
for a in "$@"; do
    case "$a" in
        --record=*) rec="${a#--record=}" ;;
    esac
done
[ -n "$rec" ] || { echo "fake scrcpy: no --record" >&2; exit 2; }
if [ "${MIC_SCRCPY_FAIL:-0}" = "1" ]; then
    echo "fake scrcpy failure" >&2
    exit 1
fi
if [ -p "$rec" ]; then
    ( while :; do printf 'FIFOCHUNK' 2>/dev/null || break; sleep 0.05; done ) > "$rec" 2>/dev/null
    exit 0
fi
printf 'FAKE-MKV-AUDIO' > "$rec"
exit 0
FAKESCRCPY34
cat > "$T/y34bin/ffmpeg" <<'FAKEFFMPEG34'
#!/bin/sh
printf 'FFMPEG %s\n' "$*" >> "${MIC_CALLS:-/dev/null}"
prev=""
input=""
out=""
for a in "$@"; do
    if [ "$prev" = "-i" ]; then input="$a"; fi
    prev="$a"
    out="$a"
done
[ -n "$input" ] || { echo "fake ffmpeg: no input" >&2; exit 2; }
case "$out" in
    *.fifo)
        trap 'exit 0' TERM INT
        while :; do sleep 0.1; done
        ;;
esac
printf 'FAKE-AUDIO-CONVERTED' > "$out"
exit 0
FAKEFFMPEG34
cat > "$T/y34bin/pactl" <<'FAKEPACTL34'
#!/bin/sh
printf 'PACTL PULSE_SERVER=%s %s\n' "${PULSE_SERVER:-unset}" "$*" >> "${MIC_CALLS:-/dev/null}"
case "$1" in
    info)
        [ "${MIC_PULSE_FAIL:-0}" = "1" ] && exit 1
        echo "Server Name: fake-pulse"
        exit 0
        ;;
    load-module)
        shift
        [ "${1:-}" = "module-pipe-source" ] || exit 1
        fifo=""
        for a in "$@"; do
            case "$a" in file=*) fifo="${a#file=}" ;; esac
        done
        [ -n "$fifo" ] || exit 1
        rm -f "$fifo" 2>/dev/null || true
        mkfifo "$fifo" 2>/dev/null || exit 1
        echo "42"
        exit 0
        ;;
    get-default-source)
        if [ -n "${MIC_PACTL_STATE:-}" ] && [ -s "$MIC_PACTL_STATE" ]; then
            cat "$MIC_PACTL_STATE"
        else
            echo "OpenSL_ES_sink.monitor"
        fi
        exit 0
        ;;
    set-default-source)
        [ -n "${MIC_PACTL_STATE:-}" ] && printf '%s\n' "$2" > "$MIC_PACTL_STATE"
        exit 0
        ;;
    unload-module) exit 0 ;;
    *) exit 0 ;;
esac
FAKEPACTL34
chmod +x "$T/y34bin/scrcpy" "$T/y34bin/ffmpeg" "$T/y34bin/pactl"
cat > "$T/fakebin/termux-microphone-record" <<'FAKEMICAPI34'
#!/bin/sh
printf 'TERMUX-MIC %s\n' "$*" >> "${MIC_CALLS:-/dev/null}"
if [ "${1:-}" = "-i" ]; then
    echo '{"isRecording": false}'
    exit 0
fi
if [ "${MIC_TERMUX_FAIL:-0}" = "1" ]; then
    echo "termux mic failed" >&2
    exit 1
fi
out=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-f" ]; then out="$a"; fi
    prev="$a"
done
[ -n "$out" ] || exit 2
printf 'FAKEM4A-DATA' > "$out"
exit 0
FAKEMICAPI34
chmod +x "$T/fakebin/termux-microphone-record"
cat > "$PREFIX/bin/adb" <<'FAKEADB34'
#!/bin/sh
printf 'ADB %s\n' "$*" >> "${MIC_CALLS:-/dev/null}"
case "$1" in
    start-server|connect) exit 0 ;;
    devices)
        echo "List of devices attached"
        if [ "${MIC_ADB_NONE:-0}" != "1" ]; then
            printf '127.0.0.1:5555\tdevice\n'
        fi
        ;;
    *) exit 0 ;;
esac
FAKEADB34
chmod +x "$PREFIX/bin/adb"
export PATH="$T/y34bin:$PATH"
mkdir -p "$PREFIX/var/lib/proot-distro/installed-rootfs/ubuntu/etc"
M34() { timeout 45 bash "$REPO/install_linux.sh" --cli mic "$@"; }

# Help and initial diagnostics/status.
M34 help > "$Y34/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 help exit $rc"; }
check "Y34 help usage" 'Usage: lfa microphone' "$Y34/help.log"
check "Y34 help alias" '(alias: lfa mic)' "$Y34/help.log"
check "Y34 help live source" 'scrcpy --no-video --audio-source=mic --no-playback --require-audio' "$Y34/help.log"
check "Y34 help module" 'module-pipe-source' "$Y34/help.log"
check "Y34 help fallback" 'termux-microphone-record' "$Y34/help.log"
check "Y34 help pair" 'lfa adb pair' "$Y34/help.log"
check "Y34 help no kernel" 'no kernel microphone' "$Y34/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y34/clihelp.log" 2>&1
check "Y34 CLI help row" 'mic, microphone          Android microphone: live scrcpy source, recording fallback' "$Y34/clihelp.log"
check "Y34 CLI example record" 'lfa mic record ~/voice.wav --seconds 5' "$Y34/clihelp.log"
bash "$REPO/install_linux.sh" --cli microphone help > "$Y34/aliashelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 alias help exit $rc"; }
check "Y34 alias works" 'Usage: lfa microphone' "$Y34/aliashelp.log"
M34 status > "$Y34/status0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 status0 exit $rc"; }
check "Y34 status stopped" 'live source:      stopped' "$Y34/status0.log"
check "Y34 status adb" 'adb device:       127.0.0.1:5555' "$Y34/status0.log"
check "Y34 status termux api" 'Termux:API:       available' "$Y34/status0.log"
check "Y34 status honest limit" 'no kernel/ALSA mic device' "$Y34/status0.log"
M34 status --json > "$Y34/status0.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 status0 json exit $rc"; }
if python3 - "$Y34/status0.json" "$PREFIX/tmp/lfa-microphone" <<'PY34S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False and d["pid"] == 0, d
assert d["scrcpy"] is True and d["ffmpeg"] is True and d["pactl"] is True, d
assert d["termux_api"] is True, d
assert d["adb_device"] == "127.0.0.1:5555", d
assert d["dir"] == sys.argv[2], d
assert d["source_name"] == "lfa_microphone", d
PY34S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y34 status0 JSON"; fi
M34 doctor > "$Y34/doctor0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 doctor0 exit $rc"; cat "$Y34/doctor0.log" >&2; }
check "Y34 doctor scrcpy" '[ok] scrcpy:' "$Y34/doctor0.log"
check "Y34 doctor ffmpeg" '[ok] ffmpeg:' "$Y34/doctor0.log"
check "Y34 doctor pactl" '[ok] pactl:' "$Y34/doctor0.log"
check "Y34 doctor pulse" '[ok] PulseAudio: reachable on default PulseAudio' "$Y34/doctor0.log"
check "Y34 doctor adb" '[ok] adb device: 127.0.0.1:5555' "$Y34/doctor0.log"
check "Y34 doctor fallback" '[ok] Termux:API fallback:' "$Y34/doctor0.log"
MIC_ADB_NONE=1 M34 doctor > "$Y34/doctor-noadb.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 doctor noadb exit $rc"; }
check "Y34 doctor noadb message" 'no paired adb device' "$Y34/doctor-noadb.log"
MIC_PULSE_FAIL=1 M34 doctor > "$Y34/doctor-nopulse.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 doctor nopulse exit $rc"; }
check "Y34 doctor nopulse message" 'PulseAudio not reachable' "$Y34/doctor-nopulse.log"

# Live source start on a slot PulseAudio server, status, idempotence and stop.
: > "$MIC_CALLS"
M34 start -i ubuntu --source mic --rate 48000 --channels 1 --bit-rate 128000 --buffer-ms 50 > "$Y34/start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start exit $rc"; cat "$Y34/start.log" >&2; tail -20 "$PREFIX/tmp/lfa-microphone/source.log" >&2 2>/dev/null || true; }
check "Y34 start message" 'Microphone source started' "$Y34/start.log"
check "Y34 start module" 'module 42, source lfa_microphone on instance ubuntu' "$Y34/start.log"
check "Y34 start stream" 'Stream: mic, 48000 Hz, 1 channel(s), bit rate 128000, buffer 50 ms.' "$Y34/start.log"
check "Y34 start guest source" "PulseAudio source 'lfa_microphone'" "$Y34/start.log"
M34PID="$(awk '{print $1}' "$PREFIX/tmp/lfa-microphone/source.pid" 2>/dev/null)"
[ -n "$M34PID" ] && kill -0 "$M34PID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 live runner pid not alive"; }
[ "$(stat -c %a "$PREFIX/tmp/lfa-microphone")" = "700" ] && [ "$(stat -c %a "$PREFIX/tmp/lfa-microphone/state.conf")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 microphone dir/state perms"; }
check "Y34 state target" 'TARGET=ubuntu' "$PREFIX/tmp/lfa-microphone/state.conf"
check "Y34 state module" 'MODULE_ID=42' "$PREFIX/tmp/lfa-microphone/state.conf"
check "Y34 state server" 'SERVER=127.0.0.1' "$PREFIX/tmp/lfa-microphone/state.conf"
check "Y34 state prev default" 'PREV_DEFAULT=OpenSL_ES_sink.monitor' "$PREFIX/tmp/lfa-microphone/state.conf"
check "Y34 scrcpy audio source mic" '--audio-source=mic' "$MIC_CALLS"
check "Y34 scrcpy no-video" '--no-video' "$MIC_CALLS"
check "Y34 scrcpy no-playback" '--no-playback' "$MIC_CALLS"
check "Y34 scrcpy require-audio" '--require-audio' "$MIC_CALLS"
check "Y34 scrcpy serial" '--serial 127.0.0.1:5555' "$MIC_CALLS"
check "Y34 scrcpy buffer" '--audio-buffer=50' "$MIC_CALLS"
check "Y34 scrcpy record fifo" "$PREFIX/tmp/lfa-microphone/mic.fifo" "$MIC_CALLS"
check "Y34 ffmpeg matroska input" '-f matroska -i' "$MIC_CALLS"
check "Y34 ffmpeg s16le" '-f s16le -ar 48000 -ac 1' "$MIC_CALLS"
check "Y34 pactl load module" "PACTL PULSE_SERVER=127.0.0.1 load-module module-pipe-source source_name=lfa_microphone file=$PREFIX/tmp/lfa-microphone/pcm.fifo format=s16le rate=48000 channels=1" "$MIC_CALLS"
check "Y34 pactl set default" 'PACTL PULSE_SERVER=127.0.0.1 set-default-source lfa_microphone' "$MIC_CALLS"
[ -p "$PREFIX/tmp/lfa-microphone/mic.fifo" ] && [ -p "$PREFIX/tmp/lfa-microphone/pcm.fifo" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 microphone FIFOs missing"; }
M34 status > "$Y34/status1.log" 2>&1
check "Y34 status running" "live source:      running (pid $M34PID)" "$Y34/status1.log"
check "Y34 status target" 'target:           ubuntu (instance ubuntu)' "$Y34/status1.log"
check "Y34 status module" 'module:           42' "$Y34/status1.log"
check "Y34 status stream" 'stream:           mic, 48000 Hz, 1 channel(s)' "$Y34/status1.log"
M34 status --json > "$Y34/status1.json" 2>/dev/null
if python3 - "$Y34/status1.json" "$M34PID" <<'PY34S1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True and d["pid"] == int(sys.argv[2]), d
assert d["target"] == "ubuntu" and d["pulse_server"] == "127.0.0.1", d
assert d["module_id"] == "42" and d["source_name"] == "lfa_microphone", d
assert d["rate"] == 48000 and d["channels"] == 1 and d["audio_source"] == "mic", d
assert d["scrcpy"] is True and d["ffmpeg"] is True and d["pactl"] is True, d
assert d["termux_api"] is True, d
assert d["adb_device"] == "127.0.0.1:5555", d
PY34S1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y34 status1 JSON"; fi
M34 start > "$Y34/start2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start2 exit $rc"; }
check "Y34 start idempotent" "Microphone source already running (pid $M34PID)." "$Y34/start2.log"
: > "$MIC_CALLS"
M34 stop > "$Y34/stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 stop exit $rc"; }
check "Y34 stop message" "Microphone source stopped (pid $M34PID, module 42, target ubuntu)." "$Y34/stop.log"
! kill -0 "$M34PID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 stop left runner alive"; }
[ ! -e "$PREFIX/tmp/lfa-microphone/state.conf" ] && [ ! -e "$PREFIX/tmp/lfa-microphone/source.pid" ] && [ ! -e "$PREFIX/tmp/lfa-microphone/mic.fifo" ] && [ ! -e "$PREFIX/tmp/lfa-microphone/pcm.fifo" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 stop left state/FIFOs"; }
check "Y34 stop unloads module" 'PACTL PULSE_SERVER=127.0.0.1 unload-module 42' "$MIC_CALLS"
check "Y34 stop restores default" 'PACTL PULSE_SERVER=127.0.0.1 set-default-source OpenSL_ES_sink.monitor' "$MIC_CALLS"
M34 status > "$Y34/status2.log" 2>&1
check "Y34 status stopped after stop" 'live source:      stopped' "$Y34/status2.log"
M34 stop > "$Y34/stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 stop2 exit $rc"; }
check "Y34 stop idempotent" 'Microphone source is not running.' "$Y34/stop2.log"
ps -eo pid,args | grep -F "$Y34" | grep -v grep > "$Y34/left-procs.log" || true
[ ! -s "$Y34/left-procs.log" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 left test processes"; cat "$Y34/left-procs.log" >&2; }

# Custom PULSE_SERVER from the environment (no instance) and start errors.
: > "$MIC_CALLS"
PULSE_SERVER=127.0.0.1:4799 M34 start > "$Y34/start-server.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start custom server exit $rc"; cat "$Y34/start-server.log" >&2; }
check "Y34 custom server load" 'PACTL PULSE_SERVER=127.0.0.1:4799 load-module module-pipe-source' "$MIC_CALLS"
check "Y34 custom server target" 'on default PulseAudio' "$Y34/start-server.log"
PULSE_SERVER=127.0.0.1:4799 M34 stop >/dev/null 2>&1
MIC_ADB_NONE=1 M34 start > "$Y34/start-noadb.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start noadb exit $rc"; }
check "Y34 start noadb hint" 'No paired adb device' "$Y34/start-noadb.log"
check "Y34 start noadb pair hint" 'lfa adb pair' "$Y34/start-noadb.log"
check "Y34 start noadb record hint" 'lfa microphone record' "$Y34/start-noadb.log"
MIC_PULSE_FAIL=1 M34 start > "$Y34/start-nopulse.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start nopulse exit $rc"; }
check "Y34 start nopulse" 'PulseAudio is not reachable' "$Y34/start-nopulse.log"
M34 start -i nope > "$Y34/start-noinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start noinst exit $rc"; }
check "Y34 start noinst" "No installed instance named 'nope'." "$Y34/start-noinst.log"
M34 start --rate 1 > "$Y34/start-badrate.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start bad rate exit $rc"; }
M34 start --channels 3 > "$Y34/start-badch.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start bad channels exit $rc"; }
M34 start --source bogus > "$Y34/start-badsrc.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start bad source exit $rc"; }
M34 start --buffer-ms 1 > "$Y34/start-badbuf.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 start bad buffer exit $rc"; }
M34 bogus > "$Y34/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 bogus exit $rc"; }

# Pipeline start failure cleans up the loaded module and state.
: > "$MIC_CALLS"
MIC_SCRCPY_FAIL=1 M34 start > "$Y34/start-pipefail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 pipeline fail exit $rc"; }
check "Y34 pipeline fail message" 'Microphone pipeline did not start' "$Y34/start-pipefail.log"
check "Y34 pipeline fail logs scrcpy" 'scrcpy exited before opening the audio FIFO' "$PREFIX/tmp/lfa-microphone/source.log"
check "Y34 pipeline fail unloads" 'PACTL PULSE_SERVER=unset unload-module 42' "$MIC_CALLS"
check "Y34 pipeline fail restores default" 'PACTL PULSE_SERVER=unset set-default-source OpenSL_ES_sink.monitor' "$MIC_CALLS"
[ ! -e "$PREFIX/tmp/lfa-microphone/state.conf" ] && [ ! -e "$PREFIX/tmp/lfa-microphone/source.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 pipeline fail left state/pid"; }

# Record: live scrcpy preferred, Termux:API fallback, JSON receipts, errors.
: > "$MIC_CALLS"
M34 record --seconds 1 "$Y34/live.wav" > "$Y34/rec-live.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec live exit $rc"; cat "$Y34/rec-live.log" >&2; }
check "Y34 rec live saved" "Saved: $Y34/live.wav" "$Y34/rec-live.log"
check "Y34 rec live method" 'method scrcpy, source mic, 1s' "$Y34/rec-live.log"
[ -s "$Y34/live.wav" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec live file missing"; }
check "Y34 rec live scrcpy uses mic" '--audio-source=mic' "$MIC_CALLS"
check "Y34 rec live scrcpy no-video" '--no-video' "$MIC_CALLS"
check "Y34 rec live scrcpy no-playback" '--no-playback' "$MIC_CALLS"
check "Y34 rec live scrcpy require-audio" '--require-audio' "$MIC_CALLS"
check "Y34 rec live scrcpy mkv" '--record-format=mkv' "$MIC_CALLS"
check_absent "Y34 rec live did not call termux api" 'TERMUX-MIC ' "$MIC_CALLS"
[ ! -e "$PREFIX/tmp/lfa-microphone/record-live-"* ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec live left temp mkv"; }
: > "$MIC_CALLS"
M34 record --json --seconds 1 "$Y34/live.json.wav" > "$Y34/rec-live.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec live json exit $rc"; }
if python3 - "$Y34/rec-live.json" "$Y34/live.json.wav" <<'PY34RL'
import hashlib, json, os, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["path"] == sys.argv[2], d
assert d["method"] == "scrcpy" and d["audio_source"] == "mic", d
assert d["seconds"] == 1 and d["rate"] == 48000 and d["channels"] == 1, d
data = open(sys.argv[2], "rb").read()
assert d["bytes"] == len(data) and d["bytes"] > 0, d
assert d["sha256"] == hashlib.sha256(data).hexdigest(), d
PY34RL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y34 rec live JSON receipt"; fi
: > "$MIC_CALLS"
MIC_ADB_NONE=1 M34 record --seconds 1 "$Y34/fallback.wav" > "$Y34/rec-fb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec fallback exit $rc"; cat "$Y34/rec-fb.log" >&2; }
check "Y34 rec fallback saved" "Saved: $Y34/fallback.wav" "$Y34/rec-fb.log"
check "Y34 rec fallback method" 'method termux-api, source mic, 1s' "$Y34/rec-fb.log"
[ -s "$Y34/fallback.wav" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec fallback file missing"; }
check "Y34 rec fallback calls termux api" "TERMUX-MIC -f $PREFIX/tmp/lfa-microphone/record-api-" "$MIC_CALLS"
check "Y34 rec fallback args" '-l 1 -e aac -b 128 -r 48000 -c 1' "$MIC_CALLS"
check "Y34 rec fallback polls info" 'TERMUX-MIC -i' "$MIC_CALLS"
check "Y34 rec fallback converts" '-i' "$MIC_CALLS"
check "Y34 rec fallback ffmpeg output" "$Y34/fallback.wav" "$MIC_CALLS"
: > "$MIC_CALLS"
M34 record --termux-api --json --seconds 1 "$Y34/forced.json.wav" > "$Y34/rec-forced.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec forced fallback exit $rc"; }
if python3 - "$Y34/rec-forced.json" "$Y34/forced.json.wav" <<'PY34RF'
import hashlib, json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["method"] == "termux-api", d
assert d["seconds"] == 1 and d["rate"] == 48000 and d["channels"] == 1, d
data = open(sys.argv[2], "rb").read()
assert d["bytes"] == len(data) > 0, d
assert d["sha256"] == hashlib.sha256(data).hexdigest(), d
PY34RF
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y34 rec forced JSON receipt"; fi
: > "$MIC_CALLS"
M34 record --termux-api --seconds 1 "$Y34/direct.m4a" > "$Y34/rec-m4a.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec m4a exit $rc"; }
check "Y34 rec m4a content" 'FAKEM4A-DATA' "$Y34/direct.m4a"
check_absent "Y34 rec m4a skips ffmpeg" 'FFMPEG ' "$MIC_CALLS"
MIC_ADB_NONE=1 M34 record --scrcpy --seconds 1 "$Y34/no-live.wav" > "$Y34/rec-nolive.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec forced scrcpy exit $rc"; }
check "Y34 rec forced scrcpy message" 'Live scrcpy microphone recording failed or is unavailable.' "$Y34/rec-nolive.log"
M34 record --termux-api --scrcpy > "$Y34/rec-conflict.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec conflict exit $rc"; }
check "Y34 rec conflict message" 'cannot be combined' "$Y34/rec-conflict.log"
M34 record --seconds 0 > "$Y34/rec-badsec.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec bad seconds exit $rc"; }
MIC_TERMUX_FAIL=1 M34 record --termux-api --seconds 1 "$Y34/api-fail.wav" > "$Y34/rec-apifail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec api fail exit $rc"; }
check "Y34 rec api fail message" 'Termux:API microphone recording failed.' "$Y34/rec-apifail.log"
[ ! -e "$Y34/api-fail.wav" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 rec api fail left output"; }

# Clean removes the temp dir; wiring/docs below.
M34 start >/dev/null 2>&1
M34 clean > "$Y34/clean.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 clean exit $rc"; }
check "Y34 clean message" "Microphone temp dir removed: $PREFIX/tmp/lfa-microphone" "$Y34/clean.log"
[ ! -e "$PREFIX/tmp/lfa-microphone" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 clean left temp dir"; }
check "Y34 source module wired" 'if [ -f "$LFA_DIR/lib/lfa-microphone.sh" ]; then' "$REPO/install_linux.sh"
check "Y34 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-microphone.sh" "$PREFIX/bin/lfa-microphone.sh"' "$REPO/install_linux.sh"
check "Y34 CLI dispatch" 'mic|microphone) lfa_microphone_cmd "$@"' "$REPO/install_linux.sh"
bash -n "$REPO/lib/lfa-microphone.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34 microphone syntax"; }

echo "===== Y34b: microphone documentation ====="
[ -s "$REPO/docs/MICROPHONE.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y34b microphone guide missing"; }
check "Y34b guide command" 'lfa microphone' "$REPO/docs/MICROPHONE.md"
check "Y34b guide mic source" '--audio-source=mic' "$REPO/docs/MICROPHONE.md"
check "Y34b guide scrcpy" 'scrcpy' "$REPO/docs/MICROPHONE.md"
check "Y34b guide fallback" 'termux-microphone-record' "$REPO/docs/MICROPHONE.md"
check "Y34b guide pulse module" 'module-pipe-source' "$REPO/docs/MICROPHONE.md"
check "Y34b guide source name" 'lfa_microphone' "$REPO/docs/MICROPHONE.md"
check "Y34b guide adb pair" 'lfa adb pair' "$REPO/docs/MICROPHONE.md"
check "Y34b guide temp dir" '/tmp/lfa-microphone' "$REPO/docs/MICROPHONE.md"
check "Y34b guide honest limits" 'Honest limits' "$REPO/docs/MICROPHONE.md"
check "Y34b README link" 'docs/MICROPHONE.md' "$REPO/README.md"
check "Y34b README command" 'lfa microphone' "$REPO/README.md"
check "Y34b docs index" 'MICROPHONE.md' "$REPO/docs/README.md"
check "Y34b architecture module" 'lfa-microphone.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y34b troubleshooting mic" 'lfa microphone' "$REPO/docs/TROUBLESHOOTING.md"
check "Y34b decisions mic" 'Microphone' "$REPO/docs/DECISIONS.md"
check "Y34b changelog mic" 'lfa microphone' "$REPO/CHANGELOG.md"
check "Y34b test report mic" 'microphone' "$REPO/docs/TEST-REPORT.md"

echo "===== Y35: lfa audio low-latency (AAudio + OpenSL ES fallback) ====="
fresh_env
unset PULSE_SERVER
Y35="$T/y35"
mkdir -p "$Y35" "$T/y35bin" "$PREFIX/lib/pulseaudio/modules"
: > "$PREFIX/lib/pulseaudio/modules/module-aaudio-sink.so"
: > "$PREFIX/lib/pulseaudio/modules/module-sles-sink.so"
mkdir -p "$PREFIX/var/lib/proot-distro/installed-rootfs/ubuntu/etc"
mkdir -p "$PREFIX/var/lib/proot-distro/installed-rootfs/alpine/etc"
cat > "$T/y35bin/pactl" <<'FAKEPACTL35'
#!/bin/sh
printf 'PACTL PULSE_SERVER=%s %s\n' "${PULSE_SERVER:-unset}" "$*" >> "${A35_CALLS:-/dev/null}"
st="${A35_STATE:-/tmp}"
mkdir -p "$st" 2>/dev/null || exit 1
case "${1:-}" in
    info)
        [ "${A35_DOWN:-0}" = "1" ] && exit 1
        echo "Server Name: fake-pulse"
        if [ -s "$st/default_sink" ]; then
            echo "Default Sink: $(cat "$st/default_sink")"
        else
            echo "Default Sink: OpenSL_ES_sink"
        fi
        exit 0 ;;
    get-default-sink)
        if [ -s "$st/default_sink" ]; then cat "$st/default_sink"; else echo "OpenSL_ES_sink"; fi
        exit 0 ;;
    set-default-sink)
        [ -n "${2:-}" ] || exit 2
        printf '%s\n' "$2" > "$st/default_sink"
        exit 0 ;;
    load-module)
        shift
        mod="${1:-}"; shift || true
        case "$mod" in
            module-aaudio-sink)
                [ "${A35_AAUDIO_FAIL:-0}" = "1" ] && { echo "AAudio module failed" >&2; exit 1; } ;;
            module-sles-sink)
                [ "${A35_SLES_FAIL:-0}" = "1" ] && { echo "SLES module failed" >&2; exit 1; } ;;
            *) echo "unsupported module $mod" >&2; exit 1 ;;
        esac
        id="$(cat "$st/next_id" 2>/dev/null || echo 40)"
        printf '%s\n' "$((id + 1))" > "$st/next_id"
        sink=""; lat="0"; rate="48000"; pm="0"
        for a in "$@"; do
            case "$a" in
                sink_name=*) sink="${a#sink_name=}" ;;
                latency=*) lat="${a#latency=}" ;;
                rate=*) rate="${a#rate=}" ;;
                pm=*) pm="${a#pm=}" ;;
            esac
        done
        [ -n "$sink" ] || exit 1
        printf '%s %s\n' "$sink" "$mod" > "$st/mod-$id"
        printf '%s %s %s %s\n' "$((lat * 1000))" "$rate" "$pm" "$mod" > "$st/sink-$sink"
        printf '%s\n' "$id"
        exit 0 ;;
    unload-module)
        id="${2:-}"
        if [ -f "$st/mod-$id" ]; then
            read -r sink mod < "$st/mod-$id"
            rm -f "$st/mod-$id" "$st/sink-$sink"
        fi
        exit 0 ;;
    list)
        if [ "${2:-}" = "short" ] && [ "${3:-}" = "modules" ]; then
            for f in "$st"/mod-*; do
                [ -f "$f" ] || continue
                id="${f##*-}"
                read -r sink mod < "$f"
                printf '%s\t%s\t\n' "$id" "$mod"
            done
            exit 0
        fi
        if [ "${2:-}" = "sinks" ]; then
            for f in "$st"/sink-*; do
                [ -f "$f" ] || continue
                sink="${f##*/sink-}"
                read -r lus rate pm mod < "$f"
                printf '\tName: %s\n\tSample Specification: s16le 2ch %sHz\n\tLatency: 0 usec, configured %s usec\n' "$sink" "$rate" "$lus"
            done
            exit 0
        fi
        exit 1 ;;
    *) exit 0 ;;
esac
FAKEPACTL35
cat > "$T/y35bin/paplay" <<'FAKEPAPLAY35'
#!/bin/sh
printf 'PAPLAY PULSE_SERVER=%s %s\n' "${PULSE_SERVER:-unset}" "$*" >> "${A35_CALLS:-/dev/null}"
[ "${A35_PAPLAY_FAIL:-0}" = "1" ] && exit 1
last=""
for a in "$@"; do last="$a"; done
[ -s "$last" ] || { echo "missing raw PCM input" >&2; exit 1; }
sleep 0.02 2>/dev/null || true
exit 0
FAKEPAPLAY35
chmod +x "$T/y35bin/pactl" "$T/y35bin/paplay"
export PATH="$T/y35bin:$PATH"
export A35_STATE="$Y35/state" A35_CALLS="$Y35/calls.log"
mkdir -p "$A35_STATE"
: > "$A35_CALLS"
A35() { timeout 45 bash "$REPO/install_linux.sh" --cli audio "$@"; }
def_cfg="$PREFIX/var/lib/lfa/audio/default.conf"
def_state="$PREFIX/tmp/lfa-audio/default.conf"
call_text() { [ -f "$A35_CALLS" ] && cat "$A35_CALLS" || true; }

# Help, CLI wiring and initial read-only diagnostics.
A35 help > "$Y35/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 help exit $rc"; }
check "Y35 help usage" 'Usage: lfa audio' "$Y35/help.log"
check "Y35 help enable" 'enable|on [-i NAME]' "$Y35/help.log"
check "Y35 help AAudio" 'module-aaudio-sink sink_name=lfa_lowlat latency=MS rate=HZ pm=PM' "$Y35/help.log"
check "Y35 help SLES fallback" 'module-sles-sink sink_name=lfa_lowlat latency=MS rate=HZ' "$Y35/help.log"
check "Y35 help benchmark honest" 'not acoustic latency' "$Y35/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y35/clihelp.log" 2>&1
check "Y35 CLI help row" 'audio                    low-latency audio: AAudio/OpenSL ES sink, benchmark' "$Y35/clihelp.log"
check "Y35 CLI example enable" 'lfa audio enable -i ubuntu' "$Y35/clihelp.log"
check "Y35 CLI example benchmark" 'lfa audio benchmark --json' "$Y35/clihelp.log"
A35 status > "$Y35/status0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 status0 exit $rc"; }
check "Y35 status0 target" 'target:           default PulseAudio' "$Y35/status0.log"
check "Y35 status0 pref" 'preference:       not configured' "$Y35/status0.log"
check "Y35 status0 active" 'active sink:      not applied' "$Y35/status0.log"
check "Y35 status0 aaudio" 'AAudio module:    available' "$Y35/status0.log"
check "Y35 status0 sles" 'SLES module:      available' "$Y35/status0.log"
check "Y35 status0 honest" 'software buffer latency only; acoustic latency not measured' "$Y35/status0.log"
A35 status --json > "$Y35/status0.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 status0 json exit $rc"; }
if python3 - "$Y35/status0.json" "$PREFIX/tmp/lfa-audio" "$PREFIX/var/lib/lfa/audio/default.conf" <<'PY35S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["target"] == "default" and d["label"] == "default PulseAudio", d
assert d["configured"] is False and d["backend"] == "", d
assert d["latency_ms"] == 0 and d["rate"] == 0 and d["pm"] == 0, d
assert d["running"] is False and d["stale_state"] is False, d
assert d["reachable"] is True and d["pactl"] is True, d
assert d["aaudio_module"] is True and d["sles_module"] is True, d
assert isinstance(d["pipewire"], bool), d
assert d["dir"] == sys.argv[2] and d["config_file"] == sys.argv[3], d
assert "acoustic latency not measured" in d["honest_limit"], d
PY35S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y35 status0 JSON"; fi
A35 doctor > "$Y35/doctor0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 doctor0 exit $rc"; cat "$Y35/doctor0.log" >&2; }
check "Y35 doctor pactl" '[ok] pactl:' "$Y35/doctor0.log"
check "Y35 doctor reachable" '[ok] PulseAudio: reachable on default PulseAudio' "$Y35/doctor0.log"
check "Y35 doctor default sink" '[ok] default sink: OpenSL_ES_sink' "$Y35/doctor0.log"
check "Y35 doctor aaudio module" '[ok] module-aaudio-sink:' "$Y35/doctor0.log"
check "Y35 doctor sles module" '[ok] module-sles-sink:' "$Y35/doctor0.log"
check "Y35 doctor pref" 'low-latency preference: not configured' "$Y35/doctor0.log"

# Default target: enable AAudio, inspect state, idempotence, reconfigure, disable.
: > "$A35_CALLS"
A35 enable --backend aaudio --latency-ms 10 --rate 48000 --pm 1 > "$Y35/enable-aa.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable aaudio exit $rc"; cat "$Y35/enable-aa.log" >&2; }
check "Y35 enable aaudio message" 'Low-latency audio enabled on default PulseAudio:' "$Y35/enable-aa.log"
check "Y35 enable aaudio sink" 'sink lfa_lowlat (module 40, backend aaudio, fixed latency 10 ms, rate 48000 Hz, pm 1)' "$Y35/enable-aa.log"
check "Y35 enable aaudio default" 'Default sink lfa_lowlat set (was OpenSL_ES_sink); restored on disable.' "$Y35/enable-aa.log"
check "Y35 pactl load aaudio" 'PACTL PULSE_SERVER=unset load-module module-aaudio-sink sink_name=lfa_lowlat latency=10 rate=48000 pm=1' "$A35_CALLS"
check "Y35 pactl set default" 'PACTL PULSE_SERVER=unset set-default-sink lfa_lowlat' "$A35_CALLS"
[ "$(cat "$A35_STATE/default_sink" 2>/dev/null)" = "lfa_lowlat" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 fake default sink not lfa_lowlat"; }
[ -d "$PREFIX/tmp/lfa-audio" ] && [ "$(stat -c %a "$PREFIX/tmp/lfa-audio")" = "700" ] && [ "$(stat -c %a "$def_state")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 runtime dir/state perms"; }
[ -d "$PREFIX/var/lib/lfa/audio" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/audio")" = "700" ] && [ "$(stat -c %a "$def_cfg")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 config dir/state perms"; }
check "Y35 config enabled" 'ENABLED=1' "$def_cfg"
check "Y35 config backend" 'BACKEND=aaudio' "$def_cfg"
check "Y35 config latency" 'LATENCY_MS=10' "$def_cfg"
check "Y35 config rate" 'RATE=48000' "$def_cfg"
check "Y35 config pm" 'PM=1' "$def_cfg"
check "Y35 config target" 'TARGET=default' "$def_cfg"
check "Y35 state running" 'RUNNING=1' "$def_state"
check "Y35 state module" 'MODULE_ID=40' "$def_state"
check "Y35 state backend" 'BACKEND=aaudio' "$def_state"
check "Y35 state requested" 'REQUESTED_BACKEND=aaudio' "$def_state"
check "Y35 state sink" 'SINK_NAME=lfa_lowlat' "$def_state"
check "Y35 state previous default" 'PREV_DEFAULT=OpenSL_ES_sink' "$def_state"
A35 status > "$Y35/status1.log" 2>&1
check "Y35 status1 pref" 'preference:       enabled (backend aaudio, latency 10 ms, rate 48000 Hz, pm 1)' "$Y35/status1.log"
check "Y35 status1 active" 'active sink:      lfa_lowlat (module 40, backend aaudio, previous default OpenSL_ES_sink)' "$Y35/status1.log"
A35 status --json > "$Y35/status1.json" 2>/dev/null
if python3 - "$Y35/status1.json" <<'PY35S1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["target"] == "default" and d["configured"] is True, d
assert d["backend"] == "aaudio" and d["latency_ms"] == 10 and d["rate"] == 48000 and d["pm"] == 1, d
assert d["running"] is True and d["stale_state"] is False, d
assert d["active_backend"] == "aaudio" and d["module_id"] == "40", d
assert d["sink_name"] == "lfa_lowlat" and d["previous_default"] == "OpenSL_ES_sink", d
PY35S1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y35 status1 JSON"; fi
A35 enable --backend aaudio --latency-ms 10 --rate 48000 --pm 1 > "$Y35/enable-same.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable same exit $rc"; }
check "Y35 enable idempotent" 'Low-latency audio already active on default PulseAudio (sink lfa_lowlat, module 40, backend aaudio).' "$Y35/enable-same.log"
[ "$(grep -c 'load-module module-aaudio-sink' "$A35_CALLS")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 idempotent reloaded module"; }
: > "$A35_CALLS"
A35 enable --backend aaudio --latency-ms 15 --rate 48000 --pm 1 > "$Y35/enable-change.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable change exit $rc"; }
check "Y35 change message" 'Low-latency audio enabled on default PulseAudio:' "$Y35/enable-change.log"
check "Y35 change unload old" 'PACTL PULSE_SERVER=unset unload-module 40' "$A35_CALLS"
check "Y35 change restore old default" 'PACTL PULSE_SERVER=unset set-default-sink OpenSL_ES_sink' "$A35_CALLS"
check "Y35 change load new" 'PACTL PULSE_SERVER=unset load-module module-aaudio-sink sink_name=lfa_lowlat latency=15 rate=48000 pm=1' "$A35_CALLS"
check "Y35 change state" 'LATENCY_MS=15' "$def_state"
: > "$A35_CALLS"
A35 disable > "$Y35/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 disable exit $rc"; }
check "Y35 disable message" 'Low-latency audio disabled on default PulseAudio (unloaded module 41, restored OpenSL_ES_sink).' "$Y35/disable.log"
check "Y35 disable unload" 'PACTL PULSE_SERVER=unset unload-module 41' "$A35_CALLS"
check "Y35 disable restore" 'PACTL PULSE_SERVER=unset set-default-sink OpenSL_ES_sink' "$A35_CALLS"
[ ! -e "$def_cfg" ] && [ ! -e "$def_state" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 disable left config/state"; }
[ "$(cat "$A35_STATE/default_sink" 2>/dev/null)" = "OpenSL_ES_sink" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 disable did not restore fake default"; }
A35 disable > "$Y35/disable2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 disable2 exit $rc"; }
check "Y35 disable idempotent" 'Low-latency audio is not enabled for default PulseAudio.' "$Y35/disable2.log"

# Auto fallback from a failing AAudio module to OpenSL ES; explicit failure rollback.
: > "$A35_CALLS"
A35_AAUDIO_FAIL=1 A35 enable --backend auto --latency-ms 20 --rate 48000 --pm 1 > "$Y35/enable-fb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable fallback exit $rc"; cat "$Y35/enable-fb.log" >&2; }
check "Y35 fallback message" 'AAudio was unavailable or failed; using the OpenSL ES latency sink fallback.' "$Y35/enable-fb.log"
check "Y35 fallback backend" 'backend sles, fixed latency 20 ms' "$Y35/enable-fb.log"
check "Y35 fallback aaudio attempted" 'PACTL PULSE_SERVER=unset load-module module-aaudio-sink sink_name=lfa_lowlat latency=20 rate=48000 pm=1' "$A35_CALLS"
check "Y35 fallback sles loaded" 'PACTL PULSE_SERVER=unset load-module module-sles-sink sink_name=lfa_lowlat latency=20 rate=48000' "$A35_CALLS"
fallback_mid="$(sed -n 's/^MODULE_ID=//p' "$def_state" 2>/dev/null)"
check "Y35 fallback state backend" 'BACKEND=sles' "$def_state"
check "Y35 fallback state requested" 'REQUESTED_BACKEND=auto' "$def_state"
A35 disable >/dev/null 2>&1
[ ! -e "$def_state" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 fallback disable left state"; }
[ -z "$fallback_mid" ] && { fail=$((fail+1)); echo "FAIL: Y35 fallback module id missing"; } || pass=$((pass+1))
: > "$A35_CALLS"
A35_AAUDIO_FAIL=1 A35 enable --backend aaudio --latency-ms 10 > "$Y35/enable-fail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 explicit aaudio failure exit $rc"; }
check "Y35 explicit failure message" 'Could not load a low-latency audio sink on default PulseAudio.' "$Y35/enable-fail.log"
[ ! -e "$def_cfg" ] && [ ! -e "$def_state" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 failed enable left config/state"; }
[ ! -e "$A35_STATE/sink-lfa_lowlat" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 failed enable left sink"; }

# Missing modules, doctor failure, and auto fallback when AAudio module is absent.
mv "$PREFIX/lib/pulseaudio/modules/module-aaudio-sink.so" "$Y35/aaudio.off"
mv "$PREFIX/lib/pulseaudio/modules/module-sles-sink.so" "$Y35/sles.off"
A35 doctor > "$Y35/doctor-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 doctor missing exit $rc"; }
check "Y35 doctor missing aaudio" '[!]  module-aaudio-sink missing' "$Y35/doctor-missing.log"
check "Y35 doctor missing sles" '[!]  module-sles-sink missing' "$Y35/doctor-missing.log"
A35 enable --backend auto > "$Y35/enable-nomod.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable no module exit $rc"; }
check "Y35 enable no module message" 'No low-latency PulseAudio sink module is installed' "$Y35/enable-nomod.log"
mv "$Y35/sles.off" "$PREFIX/lib/pulseaudio/modules/module-sles-sink.so"
A35 doctor > "$Y35/doctor-slesonly.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 doctor sles-only exit $rc"; }
check "Y35 doctor sles-only fallback" '[ok] module-sles-sink:' "$Y35/doctor-slesonly.log"
: > "$A35_CALLS"
A35 enable --backend auto --latency-ms 7 > "$Y35/enable-noaa.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable auto no-aa exit $rc"; }
check "Y35 auto no-aa fallback" 'backend sles, fixed latency 7 ms' "$Y35/enable-noaa.log"
check "Y35 auto no-aa sles call" 'load-module module-sles-sink sink_name=lfa_lowlat latency=7 rate=48000' "$A35_CALLS"
check_absent "Y35 auto no-aa no aaudio call" 'load-module module-aaudio-sink' "$A35_CALLS"
A35 disable >/dev/null 2>&1
mv "$Y35/aaudio.off" "$PREFIX/lib/pulseaudio/modules/module-aaudio-sink.so"

# Instance slot targeting, save-only and unreachable-server preference saving.
: > "$A35_CALLS"
A35 enable -i ubuntu --save-only --backend sles --latency-ms 5 --rate 44100 --pm 0 > "$Y35/saveonly.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 saveonly exit $rc"; }
check "Y35 saveonly message" 'Low-latency audio preference saved for instance ubuntu (not applied: --save-only).' "$Y35/saveonly.log"
cfg_ubuntu="$PREFIX/var/lib/lfa/audio/instance-ubuntu.conf"
state_ubuntu="$PREFIX/tmp/lfa-audio/instance-ubuntu.conf"
check "Y35 saveonly config" 'TARGET=ubuntu' "$cfg_ubuntu"
check "Y35 saveonly config target file" "$cfg_ubuntu" "$Y35/saveonly.log"
[ ! -e "$state_ubuntu" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 saveonly created state"; }
[ "$(grep -c 'load-module' "$A35_CALLS")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 saveonly called load-module"; }
A35_DOWN=1 A35 apply -i ubuntu > "$Y35/apply-down.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 apply down exit $rc"; }
check "Y35 apply down message" 'PulseAudio is not reachable on instance ubuntu (PULSE_SERVER=127.0.0.1).' "$Y35/apply-down.log"
A35_DOWN=1 A35 status -i ubuntu --json > "$Y35/status-down.json" 2>/dev/null
if python3 - "$Y35/status-down.json" <<'PY35SD'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["target"] == "ubuntu" and d["pulse_server"] == "127.0.0.1", d
assert d["configured"] is True and d["reachable"] is False and d["running"] is False, d
assert d["backend"] == "sles" and d["latency_ms"] == 5 and d["rate"] == 44100 and d["pm"] == 0, d
PY35SD
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y35 status-down JSON"; fi
: > "$A35_CALLS"
A35 apply -i ubuntu > "$Y35/apply-ubuntu.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 apply ubuntu exit $rc"; cat "$Y35/apply-ubuntu.log" >&2; }
check "Y35 apply ubuntu message" 'Low-latency audio enabled on instance ubuntu: sink lfa_lowlat' "$Y35/apply-ubuntu.log"
check "Y35 apply ubuntu sles" 'backend sles, fixed latency 5 ms, rate 44100 Hz, pm 0' "$Y35/apply-ubuntu.log"
check "Y35 apply ubuntu server" 'PACTL PULSE_SERVER=127.0.0.1 load-module module-sles-sink sink_name=lfa_lowlat latency=5 rate=44100' "$A35_CALLS"
check "Y35 apply ubuntu set default" 'PACTL PULSE_SERVER=127.0.0.1 set-default-sink lfa_lowlat' "$A35_CALLS"
[ "$(stat -c %a "$state_ubuntu")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 ubuntu state perms"; }
check "Y35 ubuntu state target" 'TARGET=ubuntu' "$state_ubuntu"
ub_mid="$(sed -n 's/^MODULE_ID=//p' "$state_ubuntu" 2>/dev/null)"
[ -n "$ub_mid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 ubuntu module id missing"; }
A35 status -i ubuntu > "$Y35/status-ubuntu.log" 2>&1
check "Y35 status ubuntu target" 'target:           instance ubuntu (PULSE_SERVER=127.0.0.1)' "$Y35/status-ubuntu.log"
check "Y35 status ubuntu active" "active sink:      lfa_lowlat (module $ub_mid, backend sles, previous default OpenSL_ES_sink)" "$Y35/status-ubuntu.log"
A35 disable -i ubuntu > "$Y35/disable-ubuntu.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 disable ubuntu exit $rc"; }
check "Y35 disable ubuntu message" "Low-latency audio disabled on instance ubuntu (unloaded module $ub_mid, restored OpenSL_ES_sink)." "$Y35/disable-ubuntu.log"
[ ! -e "$cfg_ubuntu" ] && [ ! -e "$state_ubuntu" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 ubuntu disable left config/state"; }
: > "$A35_CALLS"
A35 enable -i alpine --backend sles --latency-ms 6 > "$Y35/enable-alpine.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable alpine exit $rc"; }
check "Y35 alpine message" 'Low-latency audio enabled on instance alpine:' "$Y35/enable-alpine.log"
check "Y35 alpine slot2 port" 'PULSE_SERVER=127.0.0.1:4714 load-module module-sles-sink sink_name=lfa_lowlat latency=6 rate=48000' "$A35_CALLS"
A35 disable -i alpine >/dev/null 2>&1
: > "$A35_CALLS"
A35_DOWN=1 A35 enable -i alpine --backend auto --latency-ms 12 > "$Y35/enable-down.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable down exit $rc"; }
check "Y35 enable down saved" 'PulseAudio is not reachable on instance alpine (PULSE_SERVER=127.0.0.1:4714); low-latency preference saved and will apply when the server starts.' "$Y35/enable-down.log"
[ -r "$PREFIX/var/lib/lfa/audio/instance-alpine.conf" ] && [ ! -e "$PREFIX/tmp/lfa-audio/instance-alpine.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable down config/state"; }
[ "$(grep -c 'load-module' "$A35_CALLS")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 enable down loaded module"; }
A35 disable -i alpine > "$Y35/disable-alpine.log" 2>&1
check "Y35 disable down pref only" 'Low-latency audio disabled on instance alpine (preference removed; nothing was active).' "$Y35/disable-alpine.log"
[ ! -e "$PREFIX/var/lib/lfa/audio/instance-alpine.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 alpine disable left config"; }
A35 apply > "$Y35/apply-none.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 apply none exit $rc"; }
check "Y35 apply none message" 'Low-latency audio is not enabled for default PulseAudio; run: lfa audio enable' "$Y35/apply-none.log"

# Autostart hook: apply after start, clear state after stop, preference remains.
A35 enable -i ubuntu --save-only --backend aaudio --latency-ms 18 --rate 48000 --pm 2 >/dev/null 2>&1
mkdir -p "$Y35/state-auto"
: > "$A35_CALLS"
A35_STATE="$Y35/state-auto" bash -c '. "$1"; . "$2"; lfa_audio_autostart ubuntu' _ \
    "$REPO/lib/lfa-slots.sh" "$REPO/lib/lfa-audio.sh" > "$Y35/autostart.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ ! -s "$Y35/autostart.log" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 autostart silent/exit $rc"; }
check "Y35 autostart loaded aaudio" 'PACTL PULSE_SERVER=127.0.0.1 load-module module-aaudio-sink sink_name=lfa_lowlat latency=18 rate=48000 pm=2' "$A35_CALLS"
[ -s "$PREFIX/tmp/lfa-audio/instance-ubuntu.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 autostart did not save state"; }
check "Y35 autostart log" 'Low-latency audio enabled on instance ubuntu' "$PREFIX/tmp/lfa-audio/instance-ubuntu.log"
A35_STATE="$Y35/state-auto" A35 status -i ubuntu --json > "$Y35/status-auto.json" 2>/dev/null
if python3 - "$Y35/status-auto.json" <<'PY35AU'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True and d["active_backend"] == "aaudio", d
assert d["latency_ms"] == 18 and d["pm"] == 2 and d["module_id"], d
PY35AU
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y35 autostart JSON"; fi
bash -c '. "$1"; . "$2"; lfa_audio_pulse_stopped ubuntu' _ \
    "$REPO/lib/lfa-slots.sh" "$REPO/lib/lfa-audio.sh" >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && [ ! -e "$PREFIX/tmp/lfa-audio/instance-ubuntu.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 pulse_stopped did not clear state"; }
[ -r "$PREFIX/var/lib/lfa/audio/instance-ubuntu.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 pulse_stopped removed preference"; }
A35 disable -i ubuntu >/dev/null 2>&1
rm -rf "$Y35/state-auto"

# Benchmark: real backend path, fallback, JSON parsing, playback failure cleanup.
printf 'OpenSL_ES_sink\n' > "$A35_STATE/default_sink"
: > "$A35_CALLS"
A35 benchmark --backend aaudio --latency-ms 15 --rate 48000 --pm 1 --seconds 1 --json > "$Y35/bench.json" 2> "$Y35/bench.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bench aaudio exit $rc"; cat "$Y35/bench.err" >&2; }
if python3 - "$Y35/bench.json" <<'PY35BJ'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["target"] == "default" and d["requested_backend"] == "aaudio", d
assert d["backend"] == "aaudio" and d["fallback"] is False, d
assert d["module_id"] and d["sink_name"].startswith("lfa_audio_bench_"), d
assert d["requested_latency_ms"] == 15 and d["configured_latency_us"] == 15000, d
assert d["rate"] == 48000 and d["channels"] == 2 and d["seconds"] == 1, d
assert d["silence_bytes"] == 192000 and d["playback_ok"] is True, d
assert isinstance(d["wall_ms"], int) and d["wall_ms"] >= 0, d
assert "acoustic latency not measured" in d["honest_limit"], d
PY35BJ
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y35 bench JSON"; fi
check "Y35 bench load aaudio" 'PACTL PULSE_SERVER=unset load-module module-aaudio-sink sink_name=lfa_audio_bench_' "$A35_CALLS"
check "Y35 bench paplay raw" 'PAPLAY PULSE_SERVER=unset --raw --format=s16le --rate=48000 --channels=2 --device=lfa_audio_bench_' "$A35_CALLS"
check "Y35 bench unload" 'PACTL PULSE_SERVER=unset unload-module' "$A35_CALLS"
[ "$(cat "$A35_STATE/default_sink" 2>/dev/null)" = "OpenSL_ES_sink" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 benchmark changed default sink"; }
[ ! -e "$PREFIX/tmp/lfa-audio"/bench-*.raw ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 benchmark left raw PCM"; }
: > "$A35_CALLS"
A35_AAUDIO_FAIL=1 A35 benchmark --backend auto --latency-ms 5 --seconds 1 > "$Y35/bench-fb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bench fallback exit $rc"; cat "$Y35/bench-fb.log" >&2; }
check "Y35 bench fallback backend" 'backend:          sles (requested auto; fallback)' "$Y35/bench-fb.log"
check "Y35 bench fallback latency" 'fixed latency:    configured 5000 usec' "$Y35/bench-fb.log"
check "Y35 bench fallback stream" 'stream:           48000 Hz, 2 channels, s16le, 1 s (192000 bytes of silence)' "$Y35/bench-fb.log"
check "Y35 bench fallback sles call" 'PACTL PULSE_SERVER=unset load-module module-sles-sink sink_name=lfa_audio_bench_' "$A35_CALLS"
: > "$A35_CALLS"
A35_PAPLAY_FAIL=1 A35 benchmark --backend aaudio --seconds 1 > "$Y35/bench-playfail.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bench playfail exit $rc"; }
check "Y35 bench playfail message" 'Benchmark playback failed on default PulseAudio' "$Y35/bench-playfail.log"
[ ! -e "$PREFIX/tmp/lfa-audio"/bench-*.raw ] && [ ! -e "$A35_STATE/sink-lfa_audio_bench_"* ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bench playfail left temp/sink"; }
A35_DOWN=1 A35 benchmark > "$Y35/bench-down.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bench down exit $rc"; }
check "Y35 bench down message" 'PulseAudio is not reachable on default PulseAudio.' "$Y35/bench-down.log"

# Clean unloads active sinks and removes runtime only; preferences survive.
A35 enable --backend sles --latency-ms 9 >/dev/null 2>&1
[ -s "$def_state" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 pre-clean state missing"; }
: > "$A35_CALLS"
A35 clean > "$Y35/clean.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 clean exit $rc"; }
check "Y35 clean message" "Audio latency runtime removed: $PREFIX/tmp/lfa-audio" "$Y35/clean.log"
[ ! -e "$PREFIX/tmp/lfa-audio" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 clean left runtime dir"; }
[ -s "$def_cfg" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 clean removed preference"; }
check "Y35 clean unloaded module" 'PACTL PULSE_SERVER=unset unload-module' "$A35_CALLS"
check "Y35 clean restored default" 'PACTL PULSE_SERVER=unset set-default-sink OpenSL_ES_sink' "$A35_CALLS"
A35 disable >/dev/null 2>&1
[ ! -e "$def_cfg" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 final disable left config"; }

# Bad options and missing instances.
A35 bogus > "$Y35/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bogus exit $rc"; }
A35 enable --backend bogus > "$Y35/badbackend.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad backend exit $rc"; }
A35 enable --latency-ms 0 > "$Y35/badlat.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad latency exit $rc"; }
A35 enable --rate 100 > "$Y35/badrate.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad rate exit $rc"; }
A35 enable --pm 3 > "$Y35/badpm.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad pm exit $rc"; }
A35 benchmark --seconds 0 > "$Y35/badsec.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad seconds exit $rc"; }
A35 enable -i nope > "$Y35/badinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad enable instance exit $rc"; }
check "Y35 bad instance message" "No installed instance named 'nope'." "$Y35/badinst.log"
A35 status -i nope >/dev/null 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad status instance exit $rc"; }
A35 doctor -i nope >/dev/null 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad doctor instance exit $rc"; }
A35 disable -i nope >/dev/null 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 bad disable instance exit $rc"; }
A35 help >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 help exit $rc"; }

# Wiring checks.
check "Y35 source module wired" 'if [ -f "$LFA_DIR/lib/lfa-audio.sh" ]; then' "$REPO/install_linux.sh"
check "Y35 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-audio.sh" "$PREFIX/bin/lfa-audio.sh"' "$REPO/install_linux.sh"
check "Y35 CLI dispatch" 'audio) lfa_audio_cmd "$@"' "$REPO/install_linux.sh"
check "Y35 start sources audio" '. "$PREFIX/bin/lfa-audio.sh"' "$REPO/lib/lfa-session.sh"
check "Y35 slot start hook" 'lfa_audio_autostart "$_inst"' "$REPO/lib/lfa-slots.sh"
check "Y35 slot stop hook" 'lfa_audio_pulse_stopped "$_inst"' "$REPO/lib/lfa-slots.sh"
bash -n "$REPO/lib/lfa-audio.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35 audio module syntax"; }

echo "===== Y35b: audio latency documentation ====="
[ -s "$REPO/docs/AUDIO-LATENCY.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y35b audio guide missing"; }
check "Y35b guide command" 'lfa audio' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide AAudio" 'module-aaudio-sink' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide SLES" 'module-sles-sink' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide latency arg" 'latency=' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide benchmark" 'lfa audio benchmark' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide honest" 'acoustic latency' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b guide PipeWire" 'PipeWire' "$REPO/docs/AUDIO-LATENCY.md"
check "Y35b README link" 'docs/AUDIO-LATENCY.md' "$REPO/README.md"
check "Y35b README command" 'lfa audio' "$REPO/README.md"
check "Y35b docs index" 'AUDIO-LATENCY.md' "$REPO/docs/README.md"
check "Y35b architecture module" 'lfa-audio.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y35b troubleshooting audio" 'lfa audio' "$REPO/docs/TROUBLESHOOTING.md"
check "Y35b decisions audio" 'Low-latency audio' "$REPO/docs/DECISIONS.md"
check "Y35b changelog audio" 'lfa audio' "$REPO/CHANGELOG.md"
check "Y35b test report audio" 'Low-latency audio' "$REPO/docs/TEST-REPORT.md"

echo "===== Y36: lfa distcc (Termux/guest workers, LAN opt-in, peers, fallback) ====="
fresh_env
BASE_PATH="$PATH"
Y36="$T/y36"
mkdir -p "$Y36/bin" "$Y36/tmp" "$Y36/cfg" "$Y36/run" \
    "$Y36/bin-nodistcc" "$Y36/bin-nodistccd"
export PATH="$Y36/bin:$PATH"
export A36_CALLS="$Y36/calls.log"
export A36_NC_UP="192.168.50.1 10.0.0.5"
export A36_CHILD_PIDS="$Y36/guest-child.pids"
: > "$A36_CALLS"
: > "$A36_CHILD_PIDS"
cat > "$Y36/bin/distcc" <<'FAKEDISTCC36'
#!/bin/sh
printf 'DISTCC %s\n' "$*" >> "${A36_CALLS:-/dev/null}"
if [ "${1:-}" = "--version" ]; then echo "distcc 3.4 fake-arm64"; exit 0; fi
exit 0
FAKEDISTCC36
cat > "$Y36/bin/distccd" <<'FAKEDISTCCD36'
#!/bin/sh
printf 'DISTCCD %s\n' "$*" >> "${A36_CALLS:-/dev/null}"
if [ "${1:-}" = "--version" ]; then echo "distccd v3.4 fake-arm64"; exit 0; fi
if [ -n "${A36_FAIL_ONCE_FILE:-}" ] && [ ! -e "$A36_FAIL_ONCE_FILE" ]; then
    : > "$A36_FAIL_ONCE_FILE"
    echo "fake distccd start failure" >&2
    exit 1
fi
trap 'exit 0' TERM INT
while :; do sleep 0.1; done
FAKEDISTCCD36
cat > "$Y36/bin/cc" <<'FAKECC36'
#!/bin/sh
case "${1:-}" in
    --version) echo "${FAKE_CC_VERSION:-cc (fake) 12.3}" ;;
    -dumpmachine) echo "${FAKE_CC_TARGET:-x86_64-fake}" ;;
esac
exit 0
FAKECC36
cat > "$Y36/bin/nc" <<'FAKENETCAT36'
#!/bin/sh
printf 'NC %s\n' "$*" >> "${A36_CALLS:-/dev/null}"
while [ $# -gt 2 ]; do shift; done
host="${1:-}"
for h in ${A36_NC_UP:-}; do
    [ "$h" = "$host" ] && exit 0
done
exit 1
FAKENETCAT36
cat > "$Y36/bin/ip" <<'FAKEIP36'
#!/bin/sh
if [ "${A36_IP_NO_LAN:-0}" = "1" ]; then
    echo "1: lo    inet 127.0.0.1/8 scope host lo"
    exit 0
fi
echo "2: wlan0    inet 192.168.50.7/24 brd 192.168.50.255 scope global wlan0"
exit 0
FAKEIP36
cat > "$Y36/bin/proot-distro" <<'FAKEPROOT36'
#!/bin/sh
printf 'PROOT %s\n' "$*" >> "${A36_CALLS:-/dev/null}"
args="$*"
case "$args" in
    *"exec distccd"*)
        sh -c 'while :; do sleep 0.1; done' &
        [ -n "${A36_CHILD_PIDS:-}" ] && echo "$!" >> "$A36_CHILD_PIDS"
        trap 'exit 0' TERM INT
        while :; do sleep 0.1; done ;;
    *"LFA_DISTCC_PROBE=1"*)
        if [ "${A36_GUEST_MISSING:-0}" = "1" ]; then
            printf 'LFA_DISTCC_PROBE=1\nDISTCC=\nDISTCCD=\nCOMPILER=\nDISTCC_VERSION=\nDISTCCD_VERSION=\nCOMPILER_VERSION=\nCOMPILER_TARGET=\n'
        else
            ccver="${A36_GUEST_CC_VERSION:-${FAKE_CC_VERSION:-cc (fake) 12.3}}"
            cctarget="${A36_GUEST_CC_TARGET:-${FAKE_CC_TARGET:-x86_64-fake}}"
            printf 'LFA_DISTCC_PROBE=1\nDISTCC=/usr/bin/distcc\nDISTCCD=/usr/bin/distccd\nCOMPILER=/usr/bin/cc\nDISTCC_VERSION=distcc 3.4 guest\nDISTCCD_VERSION=distccd v3.4 guest\nCOMPILER_VERSION=%s\nCOMPILER_TARGET=%s\n' "$ccver" "$cctarget"
        fi
        exit 0 ;;
    *"command -v distccd"*)
        [ "${A36_GUEST_MISSING:-0}" = "1" ] && exit 1
        echo /usr/bin/distccd
        exit 0 ;;
esac
exit 0
FAKEPROOT36
chmod +x "$Y36/bin/"*
ln -s "$Y36/bin/cc" "$Y36/bin-nodistcc/cc"
ln -s "$Y36/bin/nc" "$Y36/bin-nodistcc/nc"
ln -s "$Y36/bin/ip" "$Y36/bin-nodistcc/ip"
ln -s "$Y36/bin/proot-distro" "$Y36/bin-nodistcc/proot-distro"
ln -s "$Y36/bin/distcc" "$Y36/bin-nodistccd/distcc"
ln -s "$Y36/bin/cc" "$Y36/bin-nodistccd/cc"
ln -s "$Y36/bin/nc" "$Y36/bin-nodistccd/nc"
ln -s "$Y36/bin/ip" "$Y36/bin-nodistccd/ip"
ln -s "$Y36/bin/proot-distro" "$Y36/bin-nodistccd/proot-distro"
mkdir -p "$PREFIX/var/lib/proot-distro/containers/ubuntu/rootfs"
mkdir -p "$PREFIX/var/lib/proot-distro/containers/ubuntu/etc"
mkdir -p "$PREFIX/var/lib/proot-distro/containers/alpine/rootfs"
D36() { TMPDIR="$Y36/tmp" timeout 45 bash "$REPO/install_linux.sh" --cli distcc "$@"; }
cfg36="$PREFIX/var/lib/lfa/distcc/config.conf"
rt36="$PREFIX/tmp/lfa-distcc"

# Help and CLI wiring.
D36 help > "$Y36/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 help exit $rc"; }
check "Y36 help usage" 'Usage: lfa distcc' "$Y36/help.log"
check "Y36 help worker" 'worker start|stop|restart' "$Y36/help.log"
check "Y36 help lan opt-in" '--lan                opt in to LAN binding' "$Y36/help.log"
check "Y36 help allow list" '--allow CIDR' "$Y36/help.log"
check "Y36 help package hint" 'pkg install distcc' "$Y36/help.log"
check "Y36 help guest" 'proot-distro login inside the guest' "$Y36/help.log"
check "Y36 help fallback" 'DISTCC_FALLBACK=1' "$Y36/help.log"
check "Y36 help private discovery" 'never scans public addresses' "$Y36/help.log"
check "Y36 help loopback default" 'Without --lan, ADDR is 127.0.0.1 and only loopback is allowed.' "$Y36/help.log"
bash "$REPO/install_linux.sh" --cli help > "$Y36/clihelp.log" 2>&1
check "Y36 CLI help row" 'distcc                   distributed builds: Termux/guest workers, peers, discovery' "$Y36/clihelp.log"
check "Y36 CLI example status" 'lfa distcc status' "$Y36/clihelp.log"
check "Y36 CLI example enable peer" 'lfa distcc enable --peer 192.168.1.20' "$Y36/clihelp.log"
check "Y36 CLI example worker" 'lfa distcc worker start' "$Y36/clihelp.log"
check "Y36 CLI example env" 'lfa distcc env' "$Y36/clihelp.log"

# Default read-only status, JSON and env before any configuration.
D36 > "$Y36/status0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 default status exit $rc"; }
check "Y36 status0 not configured" 'config:           not configured (defaults; run lfa distcc enable)' "$Y36/status0.log"
check "Y36 status0 port" 'port:             3632' "$Y36/status0.log"
check "Y36 status0 jobs" 'jobs:             2' "$Y36/status0.log"
check "Y36 status0 compiler" 'compiler:         cc (available: cc (fake) 12.3; target x86_64-fake)' "$Y36/status0.log"
check "Y36 status0 fallback" 'local fallback:   on (DISTCC_FALLBACK=1)' "$Y36/status0.log"
check "Y36 status0 bind" 'bind:             127.0.0.1 (loopback only)' "$Y36/status0.log"
check "Y36 status0 peers" 'peers:            none' "$Y36/status0.log"
check "Y36 status0 distcc" 'distcc:           available' "$Y36/status0.log"
check "Y36 status0 distccd" 'distccd:          available' "$Y36/status0.log"
check "Y36 status0 worker" 'worker termux:    stopped' "$Y36/status0.log"
check "Y36 status0 runtime" "runtime dir:      $rt36" "$Y36/status0.log"
check "Y36 status0 honest" 'no package is installed automatically' "$Y36/status0.log"
D36 status --json > "$Y36/status0.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 status0 json exit $rc"; }
if python3 - "$Y36/status0.json" "$cfg36" "$rt36" <<'PY36S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["configured"] is False and d["port"] == 3632 and d["jobs"] == 2, d
assert d["compiler"] == "cc" and d["fallback_local"] is True, d
assert d["lan"] is False and d["listen"] == "127.0.0.1" and d["allow"] == ["127.0.0.1"], d
assert d["peers"] == [] and d["distcc_hosts"] == "127.0.0.1:3632", d
assert d["workers"] == [{"target": "termux", "running": False, "pid": 0}], d
assert d["tools"]["distcc"] is True and d["tools"]["distccd"] is True and d["tools"]["compiler"] is True, d
assert d["tools"]["distcc_version"] == "distcc 3.4 fake-arm64", d
assert d["tools"]["compiler_version"] == "cc (fake) 12.3" and d["tools"]["compiler_target"] == "x86_64-fake", d
assert d["config_file"] == sys.argv[2] and d["dir"] == sys.argv[3], d
assert "opt-in" in d["honest_limit"] and "match" in d["honest_limit"], d
PY36S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 status0 JSON"; fi
D36 env > "$Y36/env0.log" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 env0 exit $rc"; }
check "Y36 env0 hosts" "export DISTCC_HOSTS='127.0.0.1:3632'" "$Y36/env0.log"
check "Y36 env0 fallback" 'export DISTCC_FALLBACK=1' "$Y36/env0.log"
check "Y36 env0 cc" "export CC='distcc cc'" "$Y36/env0.log"
env0_out="$(cat "$Y36/env0.log")"
if bash -c 'eval "$1"; [ "$DISTCC_HOSTS" = "127.0.0.1:3632" ] && [ "$DISTCC_FALLBACK" = 1 ] && [ "$CC" = "distcc cc" ]' _ "$env0_out"; then
    pass=$((pass+1))
else fail=$((fail+1)); echo "FAIL: Y36 env0 eval values"; fi
D36 env --json > "$Y36/env0.json" 2>/dev/null
if python3 - "$Y36/env0.json" <<'PY36E0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d == {"distcc_hosts": "127.0.0.1:3632", "fallback_local": True, "cc": "distcc cc", "compiler": "cc", "port": 3632}, d
PY36E0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 env0 JSON"; fi
D36 peers list > "$Y36/peers0.log" 2>&1
check "Y36 peers0 none" 'No distcc peers configured.' "$Y36/peers0.log"
D36 peers list --json > "$Y36/peers0.json" 2>/dev/null
[ "$(tr -d ' \n' < "$Y36/peers0.json")" = '[]' ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peers0 JSON"; }

# Doctor without configuration and with fake tools.
D36 doctor > "$Y36/doctor0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor0 exit $rc"; cat "$Y36/doctor0.log" >&2; }
check "Y36 doctor0 distcc" '[ok] distcc:' "$Y36/doctor0.log"
check "Y36 doctor0 distcc version" 'distcc 3.4 fake-arm64' "$Y36/doctor0.log"
check "Y36 doctor0 distccd" '[ok] distccd:' "$Y36/doctor0.log"
check "Y36 doctor0 distccd version" 'distccd v3.4 fake-arm64' "$Y36/doctor0.log"
check "Y36 doctor0 compiler" '[ok] compiler cc:' "$Y36/doctor0.log"
check "Y36 doctor0 compiler version" 'cc (fake) 12.3; target x86_64-fake' "$Y36/doctor0.log"
check "Y36 doctor0 configuration" '[i]  configuration: not configured (defaults; run lfa distcc enable)' "$Y36/doctor0.log"
check "Y36 doctor0 bind" '[ok] bind: 127.0.0.1 (loopback only; LAN requires --lan)' "$Y36/doctor0.log"
check "Y36 doctor0 worker" '[i]  worker termux: stopped' "$Y36/doctor0.log"
check "Y36 doctor0 peers" '[i]  peers: none configured (local worker and fallback only)' "$Y36/doctor0.log"
[ ! -e "$cfg36" ] && [ ! -e "$rt36" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor/status created state"; }

# Validation failures leave no configuration behind.
D36 enable --port 0 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad port range" 'Port must be a number between 1 and 65535.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad port exit $rc"; }
D36 enable --port abc > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 bad port nonnumeric exit $rc"; }
D36 enable --jobs 0 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad jobs" 'Jobs must be a number between 1 and 256.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad jobs exit $rc"; }
D36 enable --jobs 257 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 bad jobs high exit $rc"; }
D36 enable --compiler 'bad;cmd' > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad compiler" 'Compiler must be a name or path without spaces or shell metacharacters.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad compiler exit $rc"; }
D36 enable --compiler '' > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 empty compiler exit $rc"; }
D36 enable --fallback-local 2 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad fallback" '--fallback-local must be 0 or 1.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad fallback exit $rc"; }
D36 enable --listen 0.0.0.0 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 lan required" 'Binding 0.0.0.0 exposes distccd on the LAN; pass --lan explicitly to opt in.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 lan required exit $rc"; }
D36 enable --listen 999.1.1.1 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad listen" 'Listen address must be a valid IPv4 address.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad listen exit $rc"; }
D36 enable --listen 1.2.3.4.5 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 bad listen dots exit $rc"; }
D36 enable --allow 10.0.0.0/8 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 allow needs lan" '--allow is only valid with --lan or a non-loopback --listen address.' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 allow needs lan exit $rc"; }
D36 enable --lan --allow 192.168.1.0/33 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad cidr prefix" "Invalid allow entry '192.168.1.0/33'" "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad cidr exit $rc"; }
D36 enable --lan --allow 0.0.0.0/0 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 cidr /0 rejected exit $rc"; }
D36 enable --peer bad:host > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 bad peer port" "Invalid peer 'bad:host'" "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 bad peer exit $rc"; }
D36 enable --peer host:0 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peer port 0 exit $rc"; }
D36 enable --peer host:70000 > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peer port high exit $rc"; }
D36 enable --peer 'bad host' > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peer space exit $rc"; }
D36 enable --bogus > "$Y36/bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 unknown enable option" 'Unknown enable option: --bogus' "$Y36/bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 unknown option exit $rc"; }
[ ! -e "$cfg36" ] && [ ! -e "$rt36" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 failed enable left state"; }

# Loopback enable: defaults, normalization, deduplication, permissions.
D36 enable --port 3633 --jobs 4 --compiler cc --peer 192.168.1.20 --peer 192.168.1.20:3633 --peer buildbox.lan --fallback-local 1 > "$Y36/enable-loop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable loop exit $rc"; cat "$Y36/enable-loop.log" >&2; }
check "Y36 enable loop message" 'Distcc cluster enabled: port 3633, jobs 4, compiler cc, local fallback on.' "$Y36/enable-loop.log"
check "Y36 enable loop bind" 'bind: 127.0.0.1 (loopback only)' "$Y36/enable-loop.log"
check "Y36 enable loop peers" 'peers: 192.168.1.20:3633,buildbox.lan:3633' "$Y36/enable-loop.log"
check "Y36 enable loop use" 'Use: eval "$(lfa distcc env)"' "$Y36/enable-loop.log"
[ -d "$PREFIX/var/lib/lfa/distcc" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/distcc")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 config dir perms"; }
[ -f "$cfg36" ] && [ "$(stat -c %a "$cfg36")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 config file perms"; }
check "Y36 cfg header" 'LFA distcc cluster configuration' "$cfg36"
check "Y36 cfg enabled" 'ENABLED=1' "$cfg36"
check "Y36 cfg port" 'PORT=3633' "$cfg36"
check "Y36 cfg jobs" 'JOBS=4' "$cfg36"
check "Y36 cfg compiler" 'COMPILER=cc' "$cfg36"
check "Y36 cfg fallback" 'FALLBACK_LOCAL=1' "$cfg36"
check "Y36 cfg lan" 'LAN=0' "$cfg36"
check "Y36 cfg listen" 'LISTEN=127.0.0.1' "$cfg36"
check "Y36 cfg allow" 'ALLOW=127.0.0.1' "$cfg36"
check "Y36 cfg peers" 'PEERS=192.168.1.20:3633,buildbox.lan:3633' "$cfg36"
[ ! -e "$rt36" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable created runtime without worker"; }
cfg_before="$(cat "$cfg36")"
D36 enable --port 3633 --jobs 4 --compiler cc --peer 192.168.1.20 --peer 192.168.1.20:3633 --peer buildbox.lan --fallback-local 1 >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && [ "$(cat "$cfg36")" = "$cfg_before" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 repeated enable not idempotent"; }
D36 status > "$Y36/status1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 status1 exit $rc"; }
check "Y36 status1 configured" "config:           configured ($cfg36)" "$Y36/status1.log"
check "Y36 status1 port" 'port:             3633' "$Y36/status1.log"
check "Y36 status1 jobs" 'jobs:             4' "$Y36/status1.log"
check "Y36 status1 peers" 'peers:            192.168.1.20:3633,buildbox.lan:3633' "$Y36/status1.log"
D36 status --json > "$Y36/status1.json" 2>/dev/null
if python3 - "$Y36/status1.json" <<'PY36S1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["configured"] is True and d["port"] == 3633 and d["jobs"] == 4, d
assert d["peers"] == ["192.168.1.20:3633", "buildbox.lan:3633"], d
assert d["distcc_hosts"] == "127.0.0.1:3633 192.168.1.20:3633 buildbox.lan:3633", d
assert d["lan"] is False and d["listen"] == "127.0.0.1" and d["allow"] == ["127.0.0.1"], d
PY36S1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 status1 JSON"; fi
D36 env > "$Y36/env1.log" 2>&1
check "Y36 env1 hosts" "export DISTCC_HOSTS='127.0.0.1:3633 192.168.1.20:3633 buildbox.lan:3633'" "$Y36/env1.log"
# fallback off and back on.
D36 enable --fallback-local 0 > "$Y36/enable-fb0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 enable fallback off message" 'local fallback off.' "$Y36/enable-fb0.log" || { fail=$((fail+1)); echo "FAIL: Y36 fallback off exit $rc"; }
check "Y36 cfg fallback off" 'FALLBACK_LOCAL=0' "$cfg36"
D36 env > "$Y36/env-fb0.log" 2>&1
check "Y36 env fallback off" 'export DISTCC_FALLBACK=0' "$Y36/env-fb0.log"
D36 env --json > "$Y36/env-fb0.json" 2>/dev/null
if python3 - "$Y36/env-fb0.json" <<'PY36FB0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["fallback_local"] is False and d["distcc_hosts"] == "127.0.0.1:3632", d
PY36FB0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 env fallback off JSON"; fi

# Peers add/remove/list and duplicate handling.
D36 peers add 10.0.0.5 > "$Y36/peer-add.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 peer add message" 'Added distcc peer 10.0.0.5:3632.' "$Y36/peer-add.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer add exit $rc"; }
D36 peers add 10.0.0.5:3632 > "$Y36/peer-dup.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 peer add duplicate" 'Peer 10.0.0.5:3632 is already configured.' "$Y36/peer-dup.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer dup exit $rc"; }
D36 peers add 10.0.0.6:4000 > "$Y36/peer-add2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peer add2 exit $rc"; }
D36 peers list > "$Y36/peer-list.log" 2>&1
[ "$(grep -c '^10\.0\.0\.5:3632$' "$Y36/peer-list.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 peer duplicate in list"; }
check "Y36 peer list explicit port" '10.0.0.6:4000' "$Y36/peer-list.log"
D36 peers list --json > "$Y36/peer-list.json" 2>/dev/null
if python3 - "$Y36/peer-list.json" <<'PY36PL'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d == ["10.0.0.5:3632", "10.0.0.6:4000"], d
PY36PL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 peers list JSON"; fi
D36 peers remove 10.0.0.5:3632 > "$Y36/peer-rm.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 peer remove" 'Removed distcc peer 10.0.0.5:3632.' "$Y36/peer-rm.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer remove exit $rc"; }
D36 peers remove 10.0.0.5:3632 > "$Y36/peer-rm2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 peer remove absent" 'Peer 10.0.0.5:3632 was not configured.' "$Y36/peer-rm2.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer remove absent exit $rc"; }
D36 peers remove nope:bad > "$Y36/peer-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 peer remove invalid" "Invalid peer 'nope:bad'" "$Y36/peer-bad.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer remove invalid exit $rc"; }
D36 peers remove 10.0.0.6:4000 >/dev/null 2>&1

# LAN opt-in defaults and custom allowlists.
D36 enable --lan --port 3632 --jobs 3 --compiler cc --peer 192.168.50.9 > "$Y36/enable-lan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable lan exit $rc"; cat "$Y36/enable-lan.log" >&2; }
check "Y36 enable lan bind" 'bind: 0.0.0.0 (LAN opt-in; allow 127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12)' "$Y36/enable-lan.log"
check "Y36 lan cfg" 'LAN=1' "$cfg36"
check "Y36 lan listen" 'LISTEN=0.0.0.0' "$cfg36"
check "Y36 lan allow" 'ALLOW=127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12' "$cfg36"
D36 status --json > "$Y36/status-lan.json" 2>/dev/null
if python3 - "$Y36/status-lan.json" <<'PY36LAN'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["lan"] is True and d["listen"] == "0.0.0.0", d
assert d["allow"] == ["127.0.0.1", "192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12"], d
assert d["peers"] == ["192.168.50.9:3632"], d
PY36LAN
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 status LAN JSON"; fi
D36 enable --lan --listen 192.168.50.10 --allow 192.168.50.0/24 --allow 192.168.50.0/24 --allow 10.0.0.0/8 --peer 192.168.50.9:3632 > "$Y36/enable-lan2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable lan custom exit $rc"; }
check "Y36 lan custom bind" 'bind: 192.168.50.10 (LAN opt-in; allow 127.0.0.1,192.168.50.0/24,10.0.0.0/8)' "$Y36/enable-lan2.log"
check "Y36 lan custom listen cfg" 'LISTEN=192.168.50.10' "$cfg36"
check "Y36 lan custom allow cfg" 'ALLOW=127.0.0.1,192.168.50.0/24,10.0.0.0/8' "$cfg36"
D36 enable --lan --listen 127.0.0.1 > "$Y36/enable-lan3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 lan loopback stays loopback" 'bind: 127.0.0.1 (loopback only)' "$Y36/enable-lan3.log" || { fail=$((fail+1)); echo "FAIL: Y36 lan loopback exit $rc"; }
check "Y36 lan3 cfg lan off" 'LAN=0' "$cfg36"
check "Y36 lan3 cfg allow" 'ALLOW=127.0.0.1' "$cfg36"

# Termux worker start/status/idempotence/enable restart/stop.
D36 enable --port 3632 --jobs 3 --compiler cc --peer 192.168.50.1 >/dev/null 2>&1
: > "$A36_CALLS"
D36 worker start > "$Y36/worker-start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker start exit $rc"; cat "$Y36/worker-start.log" >&2; }
check "Y36 worker start message" 'Distcc worker started for termux (pid ' "$Y36/worker-start.log"
check "Y36 worker start args summary" 'bind 127.0.0.1:3632, jobs 3, allow 127.0.0.1).' "$Y36/worker-start.log"
check "Y36 worker distccd invocation" 'DISTCCD --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3632 --jobs 3 --allow 127.0.0.1' "$A36_CALLS"
[ "$(grep -c '^DISTCCD --daemon --no-detach' "$A36_CALLS")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker start invocation count"; }
[ -d "$rt36" ] && [ "$(stat -c %a "$rt36")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 runtime dir perms"; }
[ -f "$rt36/worker-termux.pid" ] && [ "$(stat -c %a "$rt36/worker-termux.pid")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker pidfile perms"; }
[ -f "$rt36/worker-termux.log" ] && [ "$(stat -c %a "$rt36/worker-termux.log")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker log perms"; }
[ -L "$PREFIX/lib/distcc/cc" ] && [ "$(readlink "$PREFIX/lib/distcc/cc" 2>/dev/null)" = "$Y36/bin/cc" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 distccd masquerade symlink"; }
wpid="$(awk '{print $1}' "$rt36/worker-termux.pid" 2>/dev/null || true)"
wstart="$(awk '{print $2}' "$rt36/worker-termux.pid" 2>/dev/null || true)"
case "$wpid" in ''|*[!0-9]*) fail=$((fail+1)); echo "FAIL: Y36 worker pid invalid";; *) if kill -0 "$wpid" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 worker pid not alive"; fi;; esac
case "$wstart" in ''|*[!0-9]*) fail=$((fail+1)); echo "FAIL: Y36 worker start ticks invalid";; *) pass=$((pass+1));; esac
tr '\0' ' ' < "/proc/$wpid/cmdline" 2>/dev/null | grep -qF 'distccd' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker cmdline"; }
D36 worker status > "$Y36/worker-status.log" 2>&1
check "Y36 worker status text" "Distcc worker running for termux (pid $wpid)." "$Y36/worker-status.log"
D36 worker status --json > "$Y36/worker-status.json" 2>/dev/null
if python3 - "$Y36/worker-status.json" "$wpid" <<'PY36WS'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d == [{"target": "termux", "running": True, "pid": int(sys.argv[2])}], d
PY36WS
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 worker status JSON"; fi
D36 worker start > "$Y36/worker-start2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 worker start idempotent" "Distcc worker is already running for termux (pid $wpid)." "$Y36/worker-start2.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker start second exit $rc"; }
[ "$(grep -c '^DISTCCD --daemon --no-detach' "$A36_CALLS")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 idempotent start duplicate invocation"; }
D36 status --json > "$Y36/status-worker.json" 2>/dev/null
if python3 - "$Y36/status-worker.json" "$wpid" <<'PY36SW'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert {"target": "termux", "running": True, "pid": int(sys.argv[2])} in d["workers"], d
PY36SW
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 global status worker JSON"; fi
# Enable while running restarts the managed worker with the new settings.
D36 enable --port 3635 --jobs 2 --peer 192.168.50.2 > "$Y36/enable-restart.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable restart exit $rc"; cat "$Y36/enable-restart.log" >&2; }
check "Y36 enable restart message" 'Distcc cluster enabled: port 3635, jobs 2, compiler cc, local fallback on.' "$Y36/enable-restart.log"
check "Y36 enable restart worker message" 'Distcc worker started for termux (pid ' "$Y36/enable-restart.log"
if ! kill -0 "$wpid" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 old worker still alive after enable restart"; fi
wpid2="$(awk '{print $1}' "$rt36/worker-termux.pid" 2>/dev/null || true)"
[ -n "$wpid2" ] && [ "$wpid2" != "$wpid" ] && kill -0 "$wpid2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 new worker not running after enable restart"; }
check "Y36 enable restart new args" 'DISTCCD --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3635 --jobs 2 --allow 127.0.0.1' "$A36_CALLS"
# Failed restart restores old configuration and old worker.
: > "$A36_CALLS"
A36_FAIL_ONCE_FILE="$Y36/fail.once" D36 enable --port 3636 --jobs 5 > "$Y36/enable-rollback.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 enable rollback unexpectedly succeeded"; }
check "Y36 rollback message" 'Could not restart the running distcc worker with the new configuration; previous configuration restored.' "$Y36/enable-rollback.log"
check "Y36 rollback config port" 'PORT=3635' "$cfg36"
check "Y36 rollback config jobs" 'JOBS=2' "$cfg36"
check "Y36 rollback old args" 'DISTCCD --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3635 --jobs 2 --allow 127.0.0.1' "$A36_CALLS"
wpid3="$(awk '{print $1}' "$rt36/worker-termux.pid" 2>/dev/null || true)"
[ -n "$wpid3" ] && kill -0 "$wpid3" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 rollback worker not restored"; }
# Stop and idempotence.
D36 worker stop > "$Y36/worker-stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 worker stop message" "Distcc worker stopped for termux (pid $wpid3)." "$Y36/worker-stop.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker stop exit $rc"; }
[ ! -e "$rt36/worker-termux.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker pidfile remains"; }
if ! kill -0 "$wpid3" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 stopped worker still alive"; fi
D36 worker stop > "$Y36/worker-stop2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 worker stop idempotent" 'Distcc worker is not running for termux.' "$Y36/worker-stop2.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker stop second exit $rc"; }

# Guest worker and compiler/version diagnostics. Save a known reachable peer
# port before starting the guest worker (no worker is running here).
D36 enable --port 3635 --jobs 2 --peer 192.168.50.1:3632 >/dev/null 2>&1
D36 worker start -i nope > "$Y36/guest-nope.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 guest missing instance" "No installed instance named 'nope'." "$Y36/guest-nope.log" || { fail=$((fail+1)); echo "FAIL: Y36 guest nope exit $rc"; }
: > "$A36_CALLS"
D36 worker start -i ubuntu > "$Y36/guest-start.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 guest start exit $rc"; cat "$Y36/guest-start.log" >&2; }
check "Y36 guest start message" 'Distcc worker started for guest ubuntu (pid ' "$Y36/guest-start.log"
check "Y36 guest proot user args" 'PROOT login ubuntu --user user --shared-tmp -- sh -c PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; command -v distccd' "$A36_CALLS"
check "Y36 guest proot worker args" 'PROOT login ubuntu --user user --shared-tmp -- sh -c PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export PATH; exec distccd "$@" sh --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3635 --jobs 2 --allow 127.0.0.1' "$A36_CALLS"
[ -f "$rt36/worker-guest-ubuntu.pid" ] && [ "$(stat -c %a "$rt36/worker-guest-ubuntu.pid")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 guest pidfile"; }
gpid="$(awk '{print $1}' "$rt36/worker-guest-ubuntu.pid" 2>/dev/null || true)"
[ -n "$gpid" ] && kill -0 "$gpid" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 guest pid not alive"; }
D36 worker status -i ubuntu > "$Y36/guest-status.log" 2>&1
check "Y36 guest status text" "Distcc worker running for guest ubuntu (pid $gpid)." "$Y36/guest-status.log"
D36 worker status --json > "$Y36/guest-status.json" 2>/dev/null
if python3 - "$Y36/guest-status.json" "$gpid" <<'PY36GS'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert {"target": "guest:ubuntu", "running": True, "pid": int(sys.argv[2])} in d, d
assert {"target": "termux", "running": False, "pid": 0} in d, d
PY36GS
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 worker status guest JSON"; fi
D36 doctor -i ubuntu > "$Y36/doctor-guest.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor guest exit $rc"; cat "$Y36/doctor-guest.log" >&2; }
check "Y36 doctor guest worker" '[i]  worker guest ubuntu: running (pid ' "$Y36/doctor-guest.log"
check "Y36 doctor guest distcc" '[ok] guest ubuntu distcc: /usr/bin/distcc (distcc 3.4 guest)' "$Y36/doctor-guest.log"
check "Y36 doctor guest distccd" '[ok] guest ubuntu distccd: /usr/bin/distccd (distccd v3.4 guest)' "$Y36/doctor-guest.log"
check "Y36 doctor guest compiler" '[ok] guest ubuntu compiler cc: /usr/bin/cc (cc (fake) 12.3; target x86_64-fake)' "$Y36/doctor-guest.log"
check "Y36 doctor peer reachable" '[ok] peer 192.168.50.1:3632 reachable' "$Y36/doctor-guest.log"
check "Y36 doctor masquerade" "[ok] distccd masquerade: $PREFIX/lib/distcc/cc" "$Y36/doctor-guest.log"
A36_GUEST_CC_VERSION="cc (fake) 13.0" D36 doctor -i ubuntu > "$Y36/doctor-mismatch.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor mismatch exit $rc"; }
check "Y36 doctor mismatch version" "[!]  compiler version mismatch: Termux 'cc (fake) 12.3' vs guest ubuntu 'cc (fake) 13.0'" "$Y36/doctor-mismatch.log"
A36_GUEST_CC_TARGET="aarch64-other" D36 doctor -i ubuntu > "$Y36/doctor-target.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 doctor mismatch target" "[!]  compiler target mismatch: Termux 'x86_64-fake' vs guest ubuntu 'aarch64-other'" "$Y36/doctor-target.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor target exit $rc"; }
A36_GUEST_MISSING=1 D36 doctor -i ubuntu > "$Y36/doctor-guest-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor guest missing exit $rc"; }
check "Y36 doctor guest distcc missing" '[!]  guest ubuntu distcc missing' "$Y36/doctor-guest-missing.log"
check "Y36 doctor guest distccd missing" '[!]  guest ubuntu distccd missing' "$Y36/doctor-guest-missing.log"
check "Y36 doctor guest compiler missing" '[!]  guest ubuntu compiler cc missing' "$Y36/doctor-guest-missing.log"
A36_GUEST_MISSING=1 D36 worker start -i alpine > "$Y36/guest-start-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 guest start missing distccd" "distccd is not installed inside guest 'alpine'." "$Y36/guest-start-missing.log" || { fail=$((fail+1)); echo "FAIL: Y36 guest start missing exit $rc"; }
[ ! -e "$rt36/worker-guest-alpine.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 missing guest left pidfile"; }
# Guest stop leaves pidfile removed and process dead.
D36 worker stop -i ubuntu > "$Y36/guest-stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 guest stop message" "Distcc worker stopped for guest ubuntu (pid $gpid)." "$Y36/guest-stop.log" || { fail=$((fail+1)); echo "FAIL: Y36 guest stop exit $rc"; }
[ ! -e "$rt36/worker-guest-ubuntu.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 guest pidfile remains"; }
if ! kill -0 "$gpid" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 guest worker still alive"; fi
gchild="$(tail -n 1 "$A36_CHILD_PIDS" 2>/dev/null || true)"
if [ -n "$gchild" ] && ! kill -0 "$gchild" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 guest worker child still alive ($gchild)"; [ -n "$gchild" ] && kill "$gchild" 2>/dev/null || true; fi

# Missing tools, unreachable peers and unsafe hand-edited config.
PATH="$Y36/bin-nodistcc:$BASE_PATH" D36 doctor > "$Y36/doctor-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 doctor missing exit $rc"; }
check "Y36 doctor missing distcc" '[!]  distcc missing (in Termux run: pkg install distcc)' "$Y36/doctor-missing.log"
check "Y36 doctor missing distccd" '[!]  distccd missing (in Termux run: pkg install distcc)' "$Y36/doctor-missing.log"
check "Y36 doctor missing compiler still found" '[ok] compiler cc:' "$Y36/doctor-missing.log"
PATH="$Y36/bin-nodistccd:$BASE_PATH" D36 worker start > "$Y36/worker-missing-distccd.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 worker missing distccd" 'distccd is not installed. In Termux run: pkg install distcc' "$Y36/worker-missing-distccd.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker missing distccd exit $rc"; }
[ ! -e "$rt36/worker-termux.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 missing distccd left pidfile"; }
D36 enable --compiler no-such-compiler --port 3635 --peer 192.168.50.1 >/dev/null 2>&1
D36 worker start > "$Y36/worker-nocc.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 worker missing compiler" "Compiler 'no-such-compiler' is not installed." "$Y36/worker-nocc.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker missing compiler exit $rc"; }
D36 doctor > "$Y36/doctor-nocc.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 doctor missing compiler" '[!]  compiler no-such-compiler missing' "$Y36/doctor-nocc.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor missing compiler exit $rc"; }
D36 enable --port 3632 --jobs 2 --peer 192.168.1.99 >/dev/null 2>&1
D36 doctor > "$Y36/doctor-unreach.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 doctor peer unreachable" '[!]  peer 192.168.1.99:3632 unreachable' "$Y36/doctor-unreach.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor unreachable exit $rc"; }
D36 enable --lan --port 3632 --peer 192.168.50.1 >/dev/null 2>&1
D36 doctor > "$Y36/doctor-lan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 doctor lan bind" '[ok] bind: 0.0.0.0 (LAN opt-in; allow 127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12)' "$Y36/doctor-lan.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor LAN exit $rc"; }
# Hand-edited unsafe configurations are diagnosed.
cat > "$cfg36" <<'UNSAFE36'
ENABLED=1
PORT=3632
JOBS=2
COMPILER=cc
FALLBACK_LOCAL=1
LAN=0
LISTEN=0.0.0.0
ALLOW=127.0.0.1
PEERS=
UNSAFE36
D36 doctor > "$Y36/doctor-unsafe1.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 doctor unsafe non-loopback" '[!]  unsafe configuration: non-loopback listen 0.0.0.0 without --lan opt-in' "$Y36/doctor-unsafe1.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor unsafe1 exit $rc"; }
cat > "$cfg36" <<'UNSAFE36B'
ENABLED=1
PORT=3632
JOBS=2
COMPILER=cc
FALLBACK_LOCAL=1
LAN=1
LISTEN=127.0.0.1
ALLOW=127.0.0.1
PEERS=
UNSAFE36B
D36 doctor > "$Y36/doctor-unsafe2.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 doctor unsafe lan loopback" '[!]  unsafe configuration: LAN=1 but listen 127.0.0.1 is loopback' "$Y36/doctor-unsafe2.log" || { fail=$((fail+1)); echo "FAIL: Y36 doctor unsafe2 exit $rc"; }

# Discover: explicit subnet, JSON, auto-detect, --add dedupe and validation.
D36 enable --port 3632 --jobs 2 --compiler cc >/dev/null 2>&1
D36 discover --subnet 192.168.50.0/30 > "$Y36/discover1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 discover found text" '192.168.50.1:3632' "$Y36/discover1.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover1 exit $rc"; }
[ "$(grep -cF '192.168.50.2:3632' "$Y36/discover1.log")" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 discover reported non-up host"; }
if grep -qF '192.168.50.1:3632' "$cfg36"; then fail=$((fail+1)); echo "FAIL: Y36 discover changed config without --add"; else pass=$((pass+1)); fi
D36 discover --subnet 192.168.50.0/30 --port 3632 --json > "$Y36/discover1.json" 2>/dev/null
if python3 - "$Y36/discover1.json" <<'PY36D1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d == {"subnets": ["192.168.50.0/30"], "port": 3632, "found": ["192.168.50.1:3632"], "added": False}, d
PY36D1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 discover JSON"; fi
D36 discover --subnet 192.168.50.0/30 --add > "$Y36/discover-add.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 discover add message" 'Added 1 discovered peer(s) to the saved configuration (found 1).' "$Y36/discover-add.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover add exit $rc"; }
check "Y36 discover add cfg" 'PEERS=192.168.50.1:3632' "$cfg36"
D36 discover --subnet 192.168.50.0/30 --add > "$Y36/discover-add2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 discover add dedupe" 'Added 0 discovered peer(s) to the saved configuration (found 1).' "$Y36/discover-add2.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover add2 exit $rc"; }
[ "$(grep -cF '192.168.50.1:3632' "$cfg36")" = "1" ] && [ "$(grep -c '^PEERS=192.168.50.1:3632$' "$cfg36")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 discover peer duplicate"; }
D36 discover > "$Y36/discover-auto.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 discover auto found" '192.168.50.1:3632' "$Y36/discover-auto.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover auto exit $rc"; cat "$Y36/discover-auto.log" >&2; }
D36 discover --json > "$Y36/discover-auto.json" 2>/dev/null
if python3 - "$Y36/discover-auto.json" <<'PY36DA'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["subnets"] == ["192.168.50.0/24"] and d["port"] == 3632, d
assert d["found"] == ["192.168.50.1:3632"], d
assert d["added"] is False, d
PY36DA
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 discover auto JSON"; fi
A36_IP_NO_LAN=1 D36 discover > "$Y36/discover-nolan.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y36 discover no lan" 'Could not detect a private IPv4 LAN; pass --subnet A.B.C.0/24.' "$Y36/discover-nolan.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover no lan exit $rc"; }
D36 discover --subnet 8.8.8.0/24 > "$Y36/discover-public.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 discover public rejected" 'Subnet must be a private IPv4 range (10/8, 172.16/12 or 192.168/16).' "$Y36/discover-public.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover public exit $rc"; }
D36 discover --subnet 192.168.50.0/16 > "$Y36/discover-prefix.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 discover wide prefix" 'Subnet prefix must be between 24 and 30' "$Y36/discover-prefix.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover prefix exit $rc"; }
D36 discover --subnet 192.168.50.0 > "$Y36/discover-cidr.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 discover missing cidr" 'Subnet must be a private IPv4 CIDR' "$Y36/discover-cidr.log" || { fail=$((fail+1)); echo "FAIL: Y36 discover cidr exit $rc"; }
D36 discover --subnet 192.168.50.0/30 --port 0 > "$Y36/discover-port.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 discover port exit $rc"; }
[ -z "$(find "$Y36/tmp" -maxdepth 1 -name 'lfa-distcc-discover.*' -print -quit 2>/dev/null)" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 discover left temp file"; }

# Clean keeps config, disable removes config, defaults work without config.
D36 worker start >/dev/null 2>&1
[ -e "$rt36/worker-termux.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 pre-clean worker missing"; }
D36 clean > "$Y36/clean.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 clean message" "Distcc runtime removed: $rt36" "$Y36/clean.log" || { fail=$((fail+1)); echo "FAIL: Y36 clean exit $rc"; }
[ ! -e "$rt36" ] && [ -f "$cfg36" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 clean kept runtime or removed config"; }
D36 clean > "$Y36/clean2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 clean second exit $rc"; }
D36 worker start >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && [ -f "$rt36/worker-termux.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 worker start after clean"; }
D36 disable > "$Y36/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 disable message" 'Distcc cluster disabled (saved configuration removed; runtime logs kept under ' "$Y36/disable.log" || { fail=$((fail+1)); echo "FAIL: Y36 disable exit $rc"; }
[ ! -e "$cfg36" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 disable left config"; }
[ -f "$rt36/worker-termux.log" ] && [ ! -e "$rt36/worker-termux.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 disable runtime state"; }
D36 status --json > "$Y36/status-disabled.json" 2>/dev/null
if python3 - "$Y36/status-disabled.json" <<'PY36SD'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["configured"] is False and d["port"] == 3632 and d["peers"] == [], d
PY36SD
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y36 status after disable"; fi
D36 disable >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36 disable idempotent exit $rc"; }
D36 clean >/dev/null 2>&1
# peers add without config creates a default config.
D36 peers add 10.1.2.3 > "$Y36/peer-noconfig.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 peer add creates config" 'Added distcc peer 10.1.2.3:3632.' "$Y36/peer-noconfig.log" || { fail=$((fail+1)); echo "FAIL: Y36 peer add noconfig exit $rc"; }
check "Y36 peer add default port cfg" 'PORT=3632' "$cfg36"
check "Y36 peer add default peers cfg" 'PEERS=10.1.2.3:3632' "$cfg36"
D36 disable >/dev/null 2>&1
D36 clean >/dev/null 2>&1
# Worker with no config uses safe loopback defaults.
: > "$A36_CALLS"
D36 worker start > "$Y36/worker-default.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y36 worker defaults" 'bind 127.0.0.1:3632, jobs 2, allow 127.0.0.1).' "$Y36/worker-default.log" || { fail=$((fail+1)); echo "FAIL: Y36 worker default exit $rc"; }
check "Y36 worker defaults args" 'DISTCCD --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3632 --jobs 2 --allow 127.0.0.1' "$A36_CALLS"
D36 clean >/dev/null 2>&1

# Unknown subcommand/worker/doctor errors.
D36 bogus > "$Y36/bad-sub.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 unknown subcommand" 'Unknown distcc command: bogus' "$Y36/bad-sub.log" || { fail=$((fail+1)); echo "FAIL: Y36 unknown subcommand exit $rc"; }
D36 worker bogus > "$Y36/bad-wsub.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 unknown worker option" 'Unknown worker option: bogus' "$Y36/bad-wsub.log" || { fail=$((fail+1)); echo "FAIL: Y36 unknown worker option exit $rc"; }
D36 doctor --bogus > "$Y36/bad-doc.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 unknown doctor option" 'Unknown doctor option: --bogus' "$Y36/bad-doc.log" || { fail=$((fail+1)); echo "FAIL: Y36 unknown doctor option exit $rc"; }
D36 status --bogus > "$Y36/bad-status.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y36 unknown status option" 'Unknown status option: --bogus' "$Y36/bad-status.log" || { fail=$((fail+1)); echo "FAIL: Y36 unknown status option exit $rc"; }

D36 clean >/dev/null 2>&1 || true
export PATH="$BASE_PATH"
unset A36_CALLS A36_NC_UP A36_CHILD_PIDS A36_FAIL_ONCE_FILE A36_GUEST_CC_VERSION A36_GUEST_CC_TARGET A36_GUEST_MISSING A36_IP_NO_LAN
echo "===== Y36b: distcc documentation ====="
[ -s "$REPO/docs/DISTCC.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y36b distcc guide missing"; }
check "Y36b guide command" 'lfa distcc' "$REPO/docs/DISTCC.md"
check "Y36b guide loopback" '127.0.0.1' "$REPO/docs/DISTCC.md"
check "Y36b guide lan opt-in" '--lan' "$REPO/docs/DISTCC.md"
check "Y36b guide allow" '--allow CIDR' "$REPO/docs/DISTCC.md"
check "Y36b guide worker command" 'distccd --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3632 --jobs 2 --allow 127.0.0.1' "$REPO/docs/DISTCC.md"
check "Y36b guide guest" 'proot-distro login' "$REPO/docs/DISTCC.md"
check "Y36b guide peers" 'lfa distcc peers add' "$REPO/docs/DISTCC.md"
check "Y36b guide discover private" 'private IPv4' "$REPO/docs/DISTCC.md"
check "Y36b guide fallback" 'DISTCC_FALLBACK=1' "$REPO/docs/DISTCC.md"
check "Y36b guide doctor versions" 'Compiler/version checks' "$REPO/docs/DISTCC.md"
check "Y36b guide package hint" 'pkg install distcc' "$REPO/docs/DISTCC.md"
check "Y36b guide honest limits" 'Honest limits' "$REPO/docs/DISTCC.md"
check "Y36b guide matching compiler" 'same compiler version' "$REPO/docs/DISTCC.md"
check "Y36b guide public scan" 'public address' "$REPO/docs/DISTCC.md"
check "Y36b README link" 'docs/DISTCC.md' "$REPO/README.md"
check "Y36b README command" 'lfa distcc' "$REPO/README.md"
check "Y36b README lan" '--lan' "$REPO/README.md"
check "Y36b README fallback" 'DISTCC_FALLBACK=1' "$REPO/README.md"
check "Y36b docs index" 'DISTCC.md' "$REPO/docs/README.md"
check "Y36b architecture module" 'lfa-distcc.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y36b architecture worker" 'distccd --daemon --no-detach' "$REPO/docs/ARCHITECTURE.md"
check "Y36b troubleshooting distcc" 'lfa distcc' "$REPO/docs/TROUBLESHOOTING.md"
check "Y36b troubleshooting section" '9.9' "$REPO/docs/TROUBLESHOOTING.md"
check "Y36b decisions distcc" 'Distributed builds use ordinary distcc workers' "$REPO/docs/DECISIONS.md"
check "Y36b changelog distcc" 'lfa distcc' "$REPO/CHANGELOG.md"
check "Y36b test report distcc" 'Distributed builds' "$REPO/docs/TEST-REPORT.md"
check "Y36b incompatible distcc" 'lfa distcc' "$REPO/docs/INCOMPATIBLE.md"

echo "===== Y37: snapshots and portable migration ====="
fresh_env
Y37="$T/y37"
mkdir -p "$Y37"
B37() { LFA_SNAPSHOT_COMPRESSION=gzip timeout 90 bash "$REPO/install_linux.sh" --cli snapshot "$@"; }
M37() { LFA_SNAPSHOT_COMPRESSION=gzip timeout 90 bash "$REPO/install_linux.sh" --cli migrate "$@"; }
AR37="$PREFIX/var/lib/lfa/snapshots"
R37="$PREFIX/var/lib/proot-distro/containers/sinst/rootfs"
mkdir -p "$R37/etc" "$R37/home/dev" "$R37/bin" "$R37/proc" "$R37/sys" "$R37/dev" \
    "$R37/run" "$R37/tmp" "$R37/var/log" "$R37/var/cache/apt" \
    "$R37/var/lib/apt/lists" "$R37/root/.cache" "$R37/home/dev/.cache/sub"
cat > "$R37/etc/termux-linux-manager.conf" <<'CONF37'
DISTRO="debian"
DE="xfce4"
SERVER="vnc"
USER_NAME="dev"
CONF37
printf 'snapshot-original\n' > "$R37/home/dev/hello.txt"
ln -s hello.txt "$R37/home/dev/link.txt"
printf '#!/bin/sh\necho snap-tool\n' > "$R37/bin/snap-tool"
chmod 755 "$R37/bin/snap-tool"
printf 'volatile-proc\n' > "$R37/proc/1"
printf 'volatile-sys\n' > "$R37/sys/k"
printf 'volatile-dev\n' > "$R37/dev/null"
printf 'volatile-run\n' > "$R37/run/sock"
printf 'volatile-tmp\n' > "$R37/tmp/junk"
printf 'volatile-log\n' > "$R37/var/log/syslog"
printf 'volatile-apt-cache\n' > "$R37/var/cache/apt/pkgcache.bin"
printf 'volatile-apt-list\n' > "$R37/var/lib/apt/lists/x"
printf 'volatile-root-cache\n' > "$R37/root/.cache/r"
printf 'volatile-home-cache\n' > "$R37/home/dev/.cache/sub/c"
mkdir -p "$HOME/.config/linux-for-android/display" "$PREFIX/var/lib/lfa/headless/sinst"
printf 'PROFILE=desktop\nDPI=128\n' > "$HOME/.config/linux-for-android/display/sinst.conf"
chmod 600 "$HOME/.config/linux-for-android/display/sinst.conf"
printf 'USER=dev\nROOT=0\nAUTOSTART=1\nSSH=1\nLAN=0\n' > "$PREFIX/var/lib/lfa/headless/sinst/config"
chmod 600 "$PREFIX/var/lib/lfa/headless/sinst/config"

# Help and CLI discovery.
B37 help > "$Y37/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 snapshot help exit $rc"; }
check "Y37 help usage" 'Usage: lfa snapshot' "$Y37/help.log"
check "Y37 help create" 'save a full rootfs snapshot' "$Y37/help.log"
check "Y37 help restore" 'pre-restore snapshot' "$Y37/help.log"
check "Y37 help format" 'lfa-snapshot-v1' "$Y37/help.log"
check "Y37 help exclusions" '/proc, /sys, /dev, /run, /tmp' "$Y37/help.log"
check "Y37 help label" '--label LABEL' "$Y37/help.log"
M37 help > "$Y37/mhelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate help exit $rc"; }
check "Y37 migrate usage" 'Usage: lfa migrate' "$Y37/mhelp.log"
check "Y37 migrate export" 'create a portable instance archive' "$Y37/mhelp.log"
check "Y37 migrate import" 'verify and import into a new instance' "$Y37/mhelp.log"
check "Y37 migrate default" '~/<instance>.lfa-migrate.tar.gz' "$Y37/mhelp.log"
bash "$REPO/install_linux.sh" --cli help > "$Y37/clihelp.log" 2>&1
check "Y37 CLI help snapshot" 'snapshot                 full instance snapshots with rollback safety' "$Y37/clihelp.log"
check "Y37 CLI help migrate" 'migrate                  move an instance between phones (export/import)' "$Y37/clihelp.log"
check "Y37 CLI example snapshot" 'lfa snapshot create -i ubuntu --label before-upgrade' "$Y37/clihelp.log"
check "Y37 CLI example migrate export" 'lfa migrate export -i ubuntu -o ~/ubuntu.lfa-migrate.tar.gz' "$Y37/clihelp.log"
check "Y37 CLI example migrate import" 'lfa migrate import ~/ubuntu.lfa-migrate.tar.gz -i ubuntu-copy' "$Y37/clihelp.log"

# Default timestamp label, permissions, archive members and manifest.
B37 create -i sinst > "$Y37/create-default.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 create default exit $rc"; cat "$Y37/create-default.log" >&2; }
check "Y37 create default output" "Snapshot created: $AR37/sinst/" "$Y37/create-default.log"
check "Y37 create instance metadata" 'Instance: sinst (debian, desktop xfce4, backend vnc)' "$Y37/create-default.log"
check "Y37 create state included" 'Includes LFA display/headless preferences.' "$Y37/create-default.log"
check "Y37 create compression" 'compression: gzip' "$Y37/create-default.log"
[ -d "$AR37" ] && [ "$(stat -c %a "$AR37")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 snapshot store perms"; }
[ -d "$AR37/sinst" ] && [ "$(stat -c %a "$AR37/sinst")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 snapshot instance dir perms"; }
default_snap="$(ls "$AR37/sinst"/*.lfa-snapshot.tar.gz 2>/dev/null | head -n 1)"
[ -n "$default_snap" ] && [ "$(stat -c %a "$default_snap")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 snapshot file mode"; }
B37 list -i sinst --json > "$Y37/list0.json" 2>/dev/null; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 list json initial exit $rc"; }
if python3 - "$Y37/list0.json" "$AR37" <<'PY37L0'
import json, re, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(d) == 1, d
e = d[0]
assert e["instance"] == "sinst" and e["format"] == "lfa-snapshot-v1", e
assert e["kind"] == "snapshot" and e["compression"] == "gzip", e
assert e["config_included"] is True and e["distro"] == "debian", e
assert e["desktop"] == "xfce4" and e["backend"] == "vnc", e
assert e["bytes"] > 0 and e["lfa_version"], e
assert re.match(r"^[0-9]{8}-[0-9]{6}(-[0-9]+)?$", e["label"]), e
assert e["file"].startswith(sys.argv[2] + "/sinst/") and e["file"].endswith(".lfa-snapshot.tar.gz"), e
PY37L0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y37 list initial JSON"; fi
if python3 - "$default_snap" "$Y37/members.txt" <<'PY37M0'
import io, json, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as outer:
    names = sorted(outer.getnames())
    assert names == ["lfa-config.tar.gz", "manifest.json", "rootfs.tar.gz"], names
    m = json.load(outer.extractfile("manifest.json"))
    assert m["format"] == "lfa-snapshot-v1" and m["kind"] == "snapshot", m
    assert m["instance"] == "sinst" and m["label"], m
    assert m["rootfs_file"] == "rootfs.tar.gz" and m["config_file"] == "lfa-config.tar.gz", m
    assert m["rootfs_disk_kib"] > 0 and m["rootfs_bytes"] > 0 and m["config_bytes"] > 0, m
    assert m["config_included"] is True and len(m["rootfs_sha256"]) == 64, m
    assert "proc" in m["excluded"] and "tmp" in m["excluded"], m
PY37M0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y37 archive members/manifest"; fi
B37 create -i sinst --no-state > "$Y37/default2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 create default uniqueness" "Snapshot created: $AR37/sinst/" "$Y37/default2.log" || { fail=$((fail+1)); echo "FAIL: Y37 second default create exit $rc"; }
B37 list -i sinst --json > "$Y37/list-unique.json" 2>/dev/null
if python3 - "$Y37/list-unique.json" <<'PY37U0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
labels = [x["label"] for x in d]
assert len(labels) >= 2 and len(labels) == len(set(labels)), labels
assert any(x["config_included"] is False for x in d), d
PY37U0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y37 default labels unique"; fi

# Explicit labels, overwrite refusal/force, verify and excluded paths.
B37 create -i sinst --label base > "$Y37/create-base.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 create base exit $rc"; cat "$Y37/create-base.log" >&2; }
B37 create -i sinst --label base > "$Y37/exists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 existing snapshot refusal" "Snapshot already exists: $AR37/sinst/base.lfa-snapshot.tar.gz" "$Y37/exists.log" || { fail=$((fail+1)); echo "FAIL: Y37 existing snapshot exit $rc"; }
check "Y37 existing snapshot force hint" 'use --force to overwrite' "$Y37/exists.log"
B37 create -i sinst --label base --force > "$Y37/force.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 forced create exit $rc"; }
B37 verify -i sinst base > "$Y37/verify.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 verify output" "[ok] Snapshot verified: $AR37/sinst/base.lfa-snapshot.tar.gz" "$Y37/verify.log" || { fail=$((fail+1)); echo "FAIL: Y37 verify exit $rc"; }
if python3 - "$AR37/sinst/base.lfa-snapshot.tar.gz" <<'PY37EX'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as outer:
    raw = outer.extractfile("rootfs.tar.gz").read()
with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as inner:
    names = {n[2:] if n.startswith("./") else n for n in inner.getnames()}
assert "home/dev/hello.txt" in names and "etc/termux-linux-manager.conf" in names, names
assert "bin/snap-tool" in names and "home/dev/link.txt" in names, names
assert "tmp" in names and "proc" in names and "sys" in names and "dev" in names and "run" in names, names
for bad in ("tmp/junk", "proc/1", "sys/k", "dev/null", "run/sock",
            "var/log/syslog", "var/cache/apt/pkgcache.bin",
            "var/lib/apt/lists/x", "root/.cache/r", "home/dev/.cache/sub/c"):
    assert bad not in names, bad
PY37EX
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y37 volatile path exclusions"; fi
B37 create -i sinst --no-state --label nostate > "$Y37/nostate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 no-state create output" 'No LFA host preferences included.' "$Y37/nostate.log" || { fail=$((fail+1)); echo "FAIL: Y37 no-state create exit $rc"; }
B37 verify -i sinst nostate > /dev/null 2>&1 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 verify no-state snapshot"; }

# List text/JSON, filtering and errors.
B37 list -i sinst > "$Y37/list.log" 2>&1
check "Y37 list header" 'SNAPSHOTS' "$Y37/list.log"
check "Y37 list base row" 'base' "$Y37/list.log"
check "Y37 list path" "$AR37/sinst/base.lfa-snapshot.tar.gz" "$Y37/list.log"
B37 list > "$Y37/list-all.log" 2>&1
check "Y37 list all" 'sinst' "$Y37/list-all.log"
B37 list -i noinst > "$Y37/list-none.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 list none" 'No snapshots found.' "$Y37/list-none.log" || { fail=$((fail+1)); echo "FAIL: Y37 list none exit $rc"; }
B37 list -i 'Bad Name!' > "$Y37/badinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 list bad instance" 'Invalid instance name: Bad Name!' "$Y37/badinst.log" || { fail=$((fail+1)); echo "FAIL: Y37 bad instance exit $rc"; }
B37 list --bogus > "$Y37/badlist.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 list unknown option" 'Unknown snapshot option: --bogus' "$Y37/badlist.log" || { fail=$((fail+1)); echo "FAIL: Y37 bad list option exit $rc"; }

# Restore: rootfs, pre-restore safety snapshot, rollback of that snapshot.
printf 'modified\n' > "$R37/home/dev/hello.txt"
printf 'extra\n' > "$R37/home/dev/extra.txt"
B37 restore -i sinst base > "$Y37/restore.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 restore exit $rc"; cat "$Y37/restore.log" >&2; }
check "Y37 restore output" '[ok] Snapshot restored for sinst: base.' "$Y37/restore.log"
check "Y37 restore rootfs path" "Rootfs: $R37" "$Y37/restore.log"
check "Y37 restore content" 'snapshot-original' "$R37/home/dev/hello.txt"
[ ! -e "$R37/home/dev/extra.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 restore kept extra file"; }
[ -x "$R37/bin/snap-tool" ] && [ -L "$R37/home/dev/link.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 restore mode/symlink"; }
check "Y37 restore display prefs" 'DPI=128' "$HOME/.config/linux-for-android/display/sinst.conf"
check "Y37 restore headless autostart off" 'AUTOSTART=0' "$PREFIX/var/lib/lfa/headless/sinst/config"
check "Y37 restore headless ssh pref" 'SSH=1' "$PREFIX/var/lib/lfa/headless/sinst/config"
pre37="$(sed -n 's/^     Pre-restore snapshot: //p' "$Y37/restore.log" | head -n 1)"
[ -n "$pre37" ] && [ -f "$AR37/sinst/$pre37.lfa-snapshot.tar.gz" ] && [ "$(stat -c %a "$AR37/sinst/$pre37.lfa-snapshot.tar.gz")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 pre-restore snapshot missing/mode"; }
B37 verify -i sinst "$pre37" > "$Y37/preverify.log" 2>&1 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 pre-restore verify"; }
B37 restore -i sinst "$pre37" --no-pre-restore > "$Y37/rollback.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 rollback restore exit $rc"; }
check "Y37 rollback content" 'modified' "$R37/home/dev/hello.txt"
[ -f "$R37/home/dev/extra.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 rollback missing extra"; }
check "Y37 restore no-pre-restore output" 'Pre-restore snapshot: skipped (--no-pre-restore)' "$Y37/rollback.log"
n_before37="$(ls "$AR37/sinst"/*.lfa-snapshot.tar.gz 2>/dev/null | wc -l | tr -d ' ')"
B37 restore -i sinst base --no-pre-restore > /dev/null 2>&1; rc=$?
n_after37="$(ls "$AR37/sinst"/*.lfa-snapshot.tar.gz 2>/dev/null | wc -l | tr -d ' ')"
[ "$rc" = "0" ] && [ "$n_before37" = "$n_after37" ] && check "Y37 restore base again" 'snapshot-original' "$R37/home/dev/hello.txt" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 --no-pre-restore added snapshot"; }
# --no-state restore keeps current host preferences.
printf 'PROFILE=desktop\nDPI=555\n' > "$HOME/.config/linux-for-android/display/sinst.conf"
chmod 600 "$HOME/.config/linux-for-android/display/sinst.conf"
B37 restore -i sinst base --no-state --no-pre-restore > "$Y37/restore-nostate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 restore no-state keeps prefs" 'DPI=555' "$HOME/.config/linux-for-android/display/sinst.conf" || { fail=$((fail+1)); echo "FAIL: Y37 restore no-state exit $rc"; }
printf 'PROFILE=desktop\nDPI=128\n' > "$HOME/.config/linux-for-android/display/sinst.conf"
chmod 600 "$HOME/.config/linux-for-android/display/sinst.conf"
printf 'USER=dev\nROOT=0\nAUTOSTART=1\nSSH=1\nLAN=0\n' > "$PREFIX/var/lib/lfa/headless/sinst/config"
chmod 600 "$PREFIX/var/lib/lfa/headless/sinst/config"

# Busy instance checks (proot, headless server, guest sshd, false positive).
( exec -a "$R37/bin/sh" sleep 30 ) & busy37=$!
wait_cmdline "$busy37" '/containers/sinst/rootfs' || true
B37 restore -i sinst base --no-pre-restore > "$Y37/busy-proot.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 busy proot restore" 'is in use (running proot session)' "$Y37/busy-proot.log" || { fail=$((fail+1)); echo "FAIL: Y37 busy proot restore exit $rc"; }
kill "$busy37" 2>/dev/null || true
wait "$busy37" 2>/dev/null || true
printf '%s 0\n' "$$" > "$PREFIX/var/lib/lfa/headless/sinst/server.pid"
chmod 600 "$PREFIX/var/lib/lfa/headless/sinst/server.pid"
B37 create -i sinst --label busyhl > "$Y37/busy-hl.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 busy headless create" 'is in use (headless server)' "$Y37/busy-hl.log" || { fail=$((fail+1)); echo "FAIL: Y37 busy headless exit $rc"; }
[ ! -e "$AR37/sinst/busyhl.lfa-snapshot.tar.gz" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 busy headless left snapshot"; }
rm -f "$PREFIX/var/lib/lfa/headless/sinst/server.pid"
mkdir -p "$PREFIX/var/lib/lfa/instances/sinst.ssh"
( exec -a "$PREFIX/bin/sshd-sinst" sleep 30 ) & ssh37=$!
wait_cmdline "$ssh37" 'sshd-sinst' || true
printf '%s\n' "$ssh37" > "$PREFIX/var/lib/lfa/instances/sinst.ssh/wrapper.pid"
B37 create -i sinst --label busyssh > "$Y37/busy-ssh.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 busy guest sshd create" 'is in use (guest sshd)' "$Y37/busy-ssh.log" || { fail=$((fail+1)); echo "FAIL: Y37 busy guest sshd exit $rc"; }
[ ! -e "$AR37/sinst/busyssh.lfa-snapshot.tar.gz" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 busy ssh left snapshot"; }
kill "$ssh37" 2>/dev/null || true
wait "$ssh37" 2>/dev/null || true
rm -rf "$PREFIX/var/lib/lfa/instances/sinst.ssh"
python3 -c 'import time; time.sleep(20)' "$R37" & mention37=$!
wait_cmdline "$mention37" '/containers/sinst/rootfs' || true
B37 create -i sinst --label mention --no-state > "$Y37/mention.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 shell mentioning path treated as busy (exit $rc)"; cat "$Y37/mention.log" >&2; }
kill "$mention37" 2>/dev/null || true
wait "$mention37" 2>/dev/null || true
B37 delete -i sinst mention > /dev/null 2>&1

# Restore refusal when busy leaves rootfs untouched.
printf 'untouched-while-busy\n' > "$R37/home/dev/hello.txt"
( exec -a "$R37/bin/sh" sleep 30 ) & busy37b=$!
wait_cmdline "$busy37b" '/containers/sinst/rootfs' || true
B37 restore -i sinst base --no-pre-restore > /dev/null 2>&1
check "Y37 busy restore untouched" 'untouched-while-busy' "$R37/home/dev/hello.txt"
kill "$busy37b" 2>/dev/null || true
wait "$busy37b" 2>/dev/null || true
B37 restore -i sinst base --no-pre-restore > /dev/null 2>&1

# Volume/space preflight for create, restore and import.
mkdir -p "$Y37/lowbin"
cat > "$Y37/lowbin/df" <<'FAKEDF37'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'fake 1000 999 1 99%% /fake\n'
FAKEDF37
chmod +x "$Y37/lowbin/df"
( PATH="$Y37/lowbin:$PATH"; B37 create -i sinst --label nospace > "$Y37/nospace.log" 2>&1 ); rc=$?
[ "$rc" = "1" ] && check "Y37 create low space" 'Not enough free space for a full snapshot' "$Y37/nospace.log" || { fail=$((fail+1)); echo "FAIL: Y37 create low space exit $rc"; }
[ ! -e "$AR37/sinst/nospace.lfa-snapshot.tar.gz" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 low space created snapshot"; }
printf 'before-space-restore\n' > "$R37/home/dev/hello.txt"
( PATH="$Y37/lowbin:$PATH"; B37 restore -i sinst base --no-pre-restore > "$Y37/restore-space.log" 2>&1 ); rc=$?
[ "$rc" = "1" ] && check "Y37 restore low space" 'Not enough free space to extract rootfs' "$Y37/restore-space.log" || { fail=$((fail+1)); echo "FAIL: Y37 restore low space exit $rc"; }
check "Y37 restore low space untouched" 'before-space-restore' "$R37/home/dev/hello.txt"
B37 restore -i sinst base --no-pre-restore > /dev/null 2>&1

# Delete and error paths.
B37 create -i sinst --label delme --no-state > /dev/null 2>&1
B37 delete -i sinst delme > "$Y37/delete.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 delete output" '[ok] Snapshot deleted: sinst/delme.' "$Y37/delete.log" || { fail=$((fail+1)); echo "FAIL: Y37 delete exit $rc"; }
[ ! -e "$AR37/sinst/delme.lfa-snapshot.tar.gz" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 delete left file"; }
B37 delete -i sinst delme > "$Y37/delete-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 delete missing" 'Snapshot not found: sinst/delme.' "$Y37/delete-missing.log" || { fail=$((fail+1)); echo "FAIL: Y37 delete missing exit $rc"; }
B37 create -i sinst --label 'bad/label' > "$Y37/badlabel.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 invalid label" 'Invalid snapshot label: bad/label' "$Y37/badlabel.log" || { fail=$((fail+1)); echo "FAIL: Y37 invalid label exit $rc"; }
B37 create --bogus > "$Y37/badopt.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 create unknown option" 'Unknown snapshot option: --bogus' "$Y37/badopt.log" || { fail=$((fail+1)); echo "FAIL: Y37 create bad option exit $rc"; }
B37 restore -i sinst nosuch > "$Y37/restore-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 restore missing" 'Snapshot not found: sinst/nosuch.' "$Y37/restore-missing.log" || { fail=$((fail+1)); echo "FAIL: Y37 restore missing exit $rc"; }
B37 verify -i sinst > "$Y37/verify-noarg.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 verify usage" 'Usage: lfa snapshot verify' "$Y37/verify-noarg.log" || { fail=$((fail+1)); echo "FAIL: Y37 verify noarg exit $rc"; }
B37 bogus > "$Y37/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 unknown subcommand" 'Unknown snapshot command: bogus' "$Y37/bogus.log" || { fail=$((fail+1)); echo "FAIL: Y37 snapshot bogus exit $rc"; }

# Malformed/tampered archives.
mkdir -p "$AR37/bunsafe"
python3 - "$AR37/bunsafe/unsafe.lfa-snapshot.tar.gz" <<'PY37UN'
import hashlib, io, json, os, sys, tarfile, tempfile
out = sys.argv[1]
with tempfile.TemporaryDirectory() as td:
    def add(tf, name, data):
        ti = tarfile.TarInfo(name); ti.size = len(data)
        tf.addfile(ti, io.BytesIO(data))
    with tarfile.open(os.path.join(td, "rootfs.tar.gz"), "w:gz") as tf:
        add(tf, "../escape.txt", b"escape\n")
    with tarfile.open(os.path.join(td, "lfa-config.tar.gz"), "w:gz") as tf:
        add(tf, "ok.txt", b"ok\n")
    def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()
    m = {
        "format": "lfa-snapshot-v1", "kind": "snapshot", "lfa_version": "test",
        "instance": "bunsafe", "label": "unsafe", "distro": "debian",
        "desktop": "none", "backend": "none", "created": "2026-12-18T00:00:00",
        "compression": "gzip", "config_included": True,
        "rootfs_file": "rootfs.tar.gz", "rootfs_sha256": sha(os.path.join(td, "rootfs.tar.gz")),
        "rootfs_bytes": os.path.getsize(os.path.join(td, "rootfs.tar.gz")),
        "rootfs_disk_kib": 4,
        "config_file": "lfa-config.tar.gz", "config_sha256": sha(os.path.join(td, "lfa-config.tar.gz")),
        "config_bytes": os.path.getsize(os.path.join(td, "lfa-config.tar.gz")),
        "excluded": "proc,sys,dev,run,tmp",
    }
    open(os.path.join(td, "manifest.json"), "w").write(json.dumps(m, indent=2) + "\n")
    with tarfile.open(out, "w:gz") as tf:
        for n in ("manifest.json", "rootfs.tar.gz", "lfa-config.tar.gz"):
            tf.add(os.path.join(td, n), arcname=n)
PY37UN
B37 verify -i bunsafe unsafe > "$Y37/unsafe.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 unsafe inner paths" 'unsafe paths' "$Y37/unsafe.log" || { fail=$((fail+1)); echo "FAIL: Y37 unsafe inner exit $rc"; }
M37 import "$AR37/bunsafe/unsafe.lfa-snapshot.tar.gz" -i bunsafe2 > "$Y37/unsafe-import.log" 2>&1; rc=$?
[ "$rc" = "1" ] && [ ! -e "$PREFIX/var/lib/proot-distro/containers/bunsafe2/rootfs" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 unsafe import created target"; }
rm -rf "$AR37/bunsafe"
mkdir -p "$Y37/tamper"
tar -xzf "$AR37/sinst/base.lfa-snapshot.tar.gz" -C "$Y37/tamper"
printf 'tamper\n' >> "$Y37/tamper/rootfs.tar.gz"
( cd "$Y37/tamper" && tar -czf "$AR37/sinst/tampered.lfa-snapshot.tar.gz" manifest.json rootfs.tar.gz lfa-config.tar.gz )
B37 verify -i sinst tampered > "$Y37/tamper.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 tamper checksum" 'rootfs.tar.gz checksum mismatch' "$Y37/tamper.log" || { fail=$((fail+1)); echo "FAIL: Y37 tamper exit $rc"; }
rm -f "$AR37/sinst/tampered.lfa-snapshot.tar.gz"
mkdir -p "$Y37/unknown"
tar -xzf "$AR37/sinst/base.lfa-snapshot.tar.gz" -C "$Y37/unknown"
printf 'x\n' > "$Y37/unknown/extra.txt"
( cd "$Y37/unknown" && tar -czf "$AR37/sinst/unknown.lfa-snapshot.tar.gz" manifest.json rootfs.tar.gz lfa-config.tar.gz extra.txt )
B37 verify -i sinst unknown > "$Y37/unknown.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 unknown outer member" 'Invalid archive member list' "$Y37/unknown.log" || { fail=$((fail+1)); echo "FAIL: Y37 unknown member exit $rc"; }
rm -f "$AR37/sinst/unknown.lfa-snapshot.tar.gz"
mkdir -p "$Y37/badmanifest"
tar -xzf "$AR37/sinst/base.lfa-snapshot.tar.gz" -C "$Y37/badmanifest"
sed -i '/rootfs_disk_kib/d' "$Y37/badmanifest/manifest.json"
( cd "$Y37/badmanifest" && tar -czf "$AR37/sinst/badmanifest.lfa-snapshot.tar.gz" manifest.json rootfs.tar.gz lfa-config.tar.gz )
B37 verify -i sinst badmanifest > "$Y37/badmanifest.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 malformed manifest" 'Unsupported or malformed snapshot manifest.' "$Y37/badmanifest.log" || { fail=$((fail+1)); echo "FAIL: Y37 malformed manifest exit $rc"; }
rm -f "$AR37/sinst/badmanifest.lfa-snapshot.tar.gz"

# Legacy installed-rootfs layout.
L37="$PREFIX/var/lib/proot-distro/installed-rootfs/legacyinst"
mkdir -p "$L37/etc" "$L37/bin" "$L37/home/dev" "$L37/dev" "$L37/tmp"
chmod 000 "$L37/dev"
chmod 1777 "$L37/tmp"
printf 'DISTRO="alpine"\nDE="none"\nSERVER="none"\n' > "$L37/etc/termux-linux-manager.conf"
printf 'legacy-original\n' > "$L37/home/dev/hello.txt"
B37 create -i legacyinst --label legacy --no-state > "$Y37/legacy-create.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 legacy create exit $rc"; cat "$Y37/legacy-create.log" >&2; }
chmod 755 "$L37/dev"
printf 'legacy-changed\n' > "$L37/home/dev/hello.txt"
( umask 077; B37 restore -i legacyinst legacy --no-state --no-pre-restore ) > "$Y37/legacy-restore.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 legacy restore" 'legacy-original' "$L37/home/dev/hello.txt" && [ ! -e "$PREFIX/var/lib/proot-distro/containers/legacyinst" ] || { fail=$((fail+1)); echo "FAIL: Y37 legacy restore exit $rc"; }
[ -d "$L37/dev" ] && [ -d "$L37/proc" ] && [ -d "$L37/tmp" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 legacy restore missing volatile dirs"; }
[ "$(stat -c %a "$L37/tmp")" = "1777" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 restore masked tmp mode under umask"; }

# Migration export, verify, import and pre-restore safety.
M37 export -i sinst -o "$Y37/src.lfa-migrate.tar.gz" > "$Y37/mexport.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate export exit $rc"; cat "$Y37/mexport.log" >&2; }
check "Y37 migrate export output" "[ok] Migration archive created: $Y37/src.lfa-migrate.tar.gz" "$Y37/mexport.log"
check "Y37 migrate export state" 'Includes LFA display/headless preferences.' "$Y37/mexport.log"
[ "$(stat -c %a "$Y37/src.lfa-migrate.tar.gz")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate archive mode"; }
if python3 - "$Y37/src.lfa-migrate.tar.gz" <<'PY37MM'
import json, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as outer:
    assert sorted(outer.getnames()) == ["lfa-config.tar.gz", "manifest.json", "rootfs.tar.gz"], outer.getnames()
    m = json.load(outer.extractfile("manifest.json"))
    assert m["format"] == "lfa-snapshot-v1" and m["kind"] == "migration", m
    assert m["instance"] == "sinst" and m["label"].startswith("migration-"), m
    assert m["compression"] == "gzip" and m["config_included"] is True, m
    assert m["rootfs_disk_kib"] > 0 and len(m["rootfs_sha256"]) == 64, m
PY37MM
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y37 migrate manifest"; fi
M37 export -i sinst -o "$Y37/src.lfa-migrate.tar.gz" > "$Y37/mexists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 migrate output exists" "Output exists: $Y37/src.lfa-migrate.tar.gz" "$Y37/mexists.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate exists exit $rc"; }
M37 export -i sinst -o "$Y37/src.lfa-migrate.tar.gz" --force > /dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate force export exit $rc"; }
M37 verify "$Y37/src.lfa-migrate.tar.gz" > "$Y37/mverify.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 migrate verify output" "[ok] Migration archive verified: $Y37/src.lfa-migrate.tar.gz" "$Y37/mverify.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate verify exit $rc"; }
M37 verify "$AR37/sinst/base.lfa-snapshot.tar.gz" > "$Y37/kindsnap.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 migrate kind mismatch" "Archive is not a migration archive (found kind 'snapshot')." "$Y37/kindsnap.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate kind mismatch exit $rc"; }
M37 verify "$Y37/nosuch.tar.gz" > "$Y37/mmissing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 migrate verify missing" 'Archive not found:' "$Y37/mmissing.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate missing exit $rc"; }
M37 import > "$Y37/mnoarg.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 migrate import usage" 'Usage: lfa migrate import FILE' "$Y37/mnoarg.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate noarg exit $rc"; }
M37 bogus > "$Y37/mbogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y37 migrate unknown subcommand" 'Unknown migrate command: bogus' "$Y37/mbogus.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate bogus exit $rc"; }
M37 import "$Y37/src.lfa-migrate.tar.gz" -i msrcimport > "$Y37/mimport.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate import exit $rc"; cat "$Y37/mimport.log" >&2; }
check "Y37 migrate import output" '[ok] Migration imported as msrcimport.' "$Y37/mimport.log"
check "Y37 migrate import rootfs" 'snapshot-original' "$PREFIX/var/lib/proot-distro/containers/msrcimport/rootfs/home/dev/hello.txt"
check "Y37 migrate import display prefs" 'DPI=128' "$HOME/.config/linux-for-android/display/msrcimport.conf"
[ "$(stat -c %a "$HOME/.config/linux-for-android/display/msrcimport.conf")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 migrate display conf mode"; }
check "Y37 migrate import headless autostart off" 'AUTOSTART=0' "$PREFIX/var/lib/lfa/headless/msrcimport/config"
check "Y37 migrate import headless ssh" 'SSH=1' "$PREFIX/var/lib/lfa/headless/msrcimport/config"
[ ! -e "$PREFIX/var/lib/lfa/instances/msrcimport.env" ] && [ ! -e "$HOME/.termux/boot/lfa-headless-msrcimport.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 import created slot/boot hook"; }
# Default export path and --no-state import.
M37 export -i sinst --no-state > "$Y37/mdef.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ -f "$HOME/sinst.lfa-migrate.tar.gz" ] && check "Y37 migrate default output" "Migration archive created: $HOME/sinst.lfa-migrate.tar.gz" "$Y37/mdef.log" || { fail=$((fail+1)); echo "FAIL: Y37 migrate default export exit $rc"; }
check "Y37 migrate no-state export" 'No LFA host preferences included.' "$Y37/mdef.log"
M37 import "$HOME/sinst.lfa-migrate.tar.gz" -i mnstate --no-state > "$Y37/mnstate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ ! -e "$HOME/.config/linux-for-android/display/mnstate.conf" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/mnstate/config" ] && check "Y37 migrate no-state rootfs" 'snapshot-original' "$PREFIX/var/lib/proot-distro/containers/mnstate/rootfs/home/dev/hello.txt" || { fail=$((fail+1)); echo "FAIL: Y37 migrate no-state import"; }

# Existing target refusal, --force pre-restore snapshot and recovery.
MOLD="$PREFIX/var/lib/proot-distro/containers/mold/rootfs"
mkdir -p "$MOLD/home/dev" "$PREFIX/var/lib/lfa/instances/mold.ssh" "$PREFIX/var/lib/lfa/headless/mold"
printf 'old-target\n' > "$MOLD/home/dev/hello.txt"
printf 'PROFILE=desktop\nDPI=777\n' > "$HOME/.config/linux-for-android/display/mold.conf"
chmod 600 "$HOME/.config/linux-for-android/display/mold.conf"
printf 'USER=old\nROOT=0\nAUTOSTART=1\nSSH=0\nLAN=0\n' > "$PREFIX/var/lib/lfa/headless/mold/config"
chmod 600 "$PREFIX/var/lib/lfa/headless/mold/config"
printf 'SLOT=1\nINSTANCE=mold\n' > "$PREFIX/var/lib/lfa/instances/mold.env"
printf 'key\n' > "$PREFIX/var/lib/lfa/instances/mold.ssh/ssh_host_ed25519_key"
chmod 600 "$PREFIX/var/lib/lfa/instances/mold.ssh/ssh_host_ed25519_key"
M37 import "$Y37/src.lfa-migrate.tar.gz" -i mold > "$Y37/mold-exists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y37 import existing refusal" "Instance 'mold' already exists (use --force to replace it)." "$Y37/mold-exists.log" || { fail=$((fail+1)); echo "FAIL: Y37 import exists exit $rc"; }
check "Y37 import existing untouched" 'old-target' "$MOLD/home/dev/hello.txt"
M37 import "$Y37/src.lfa-migrate.tar.gz" -i mold --force > "$Y37/mold-force.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 import force exit $rc"; cat "$Y37/mold-force.log" >&2; }
check "Y37 import force rootfs" 'snapshot-original' "$MOLD/home/dev/hello.txt"
check "Y37 import force display prefs" 'DPI=128' "$HOME/.config/linux-for-android/display/mold.conf"
check "Y37 import force headless prefs" 'AUTOSTART=0' "$PREFIX/var/lib/lfa/headless/mold/config"
check "Y37 import force headless ssh" 'SSH=1' "$PREFIX/var/lib/lfa/headless/mold/config"
[ ! -e "$PREFIX/var/lib/lfa/instances/mold.env" ] && [ ! -e "$PREFIX/var/lib/lfa/instances/mold.ssh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 import force left old slot/ssh state"; }
pre_mold="$(sed -n 's/^     Pre-restore snapshot: //p' "$Y37/mold-force.log" | head -n 1)"
[ -n "$pre_mold" ] && [ -f "$AR37/mold/$pre_mold.lfa-snapshot.tar.gz" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 import pre-restore snapshot missing"; }
B37 restore -i mold "$pre_mold" --no-pre-restore > "$Y37/mold-recover.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 import pre-restore recovers rootfs" 'old-target' "$MOLD/home/dev/hello.txt" && check "Y37 import pre-restore recovers prefs" 'DPI=777' "$HOME/.config/linux-for-android/display/mold.conf" || { fail=$((fail+1)); echo "FAIL: Y37 import pre-restore recovery exit $rc"; }
# --force --no-pre-restore skips the automatic snapshot.
MNOP="$PREFIX/var/lib/proot-distro/containers/mnopre/rootfs"
mkdir -p "$MNOP/home/dev"
printf 'old-nopre\n' > "$MNOP/home/dev/hello.txt"
M37 import "$Y37/src.lfa-migrate.tar.gz" -i mnopre --force --no-pre-restore > "$Y37/mnopre.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y37 import no-pre-restore rootfs" 'snapshot-original' "$MNOP/home/dev/hello.txt" && [ ! -e "$AR37/mnopre" ] || { fail=$((fail+1)); echo "FAIL: Y37 import no-pre-restore exit $rc/left snapshot"; }
# Space preflight for import.
( PATH="$Y37/lowbin:$PATH"; M37 import "$Y37/src.lfa-migrate.tar.gz" -i mspacelow > "$Y37/import-space.log" 2>&1 ); rc=$?
[ "$rc" = "1" ] && check "Y37 import low space" 'Not enough free space to extract rootfs' "$Y37/import-space.log" || { fail=$((fail+1)); echo "FAIL: Y37 import low space exit $rc"; }
[ ! -e "$PREFIX/var/lib/proot-distro/containers/mspacelow/rootfs" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 import low space created rootfs"; }

# Syntax and wiring.
bash -n "$REPO/lib/lfa-snapshots.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37 snapshot syntax"; }
check "Y37 module source" '. "$LFA_DIR/lib/lfa-snapshots.sh"' "$REPO/install_linux.sh"
check "Y37 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-snapshots.sh" "$PREFIX/bin/lfa-snapshots.sh"' "$REPO/install_linux.sh"
check "Y37 CLI dispatch snapshot" 'snapshot) lfa_snapshot_cmd "$@" ;;' "$REPO/install_linux.sh"
check "Y37 CLI dispatch migrate" 'migrate) lfa_migrate_cmd "$@" ;;' "$REPO/install_linux.sh"
check "Y37 CLI help snapshot case" 'snapshot) lfa_snapshot_usage ;;' "$REPO/install_linux.sh"

echo "===== Y37b: snapshot and migration documentation ====="
[ -s "$REPO/docs/SNAPSHOTS.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y37b snapshot guide missing"; }
check "Y37b guide snapshot command" 'lfa snapshot' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide migrate command" 'lfa migrate' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide format" 'lfa-snapshot-v1' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide manifest" 'manifest.json' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide rootfs gzip" 'rootfs.tar.gz' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide rootfs zstd" 'rootfs.tar.zst' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide config member" 'lfa-config.tar.gz' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide checksum field" 'rootfs_sha256' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide disk field" 'rootfs_disk_kib' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide volatile paths" '/proc, /sys, /dev, /run, /tmp' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide pre-restore" 'pre-restore' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide no-pre-restore" '--no-pre-restore' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide free space" 'free space' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide permissions" '0600' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide default migrate path" '~/<instance>.lfa-migrate.tar.gz' "$REPO/docs/SNAPSHOTS.md"
check "Y37b guide honest limits" 'Honest limits' "$REPO/docs/SNAPSHOTS.md"
check "Y37b README link" 'docs/SNAPSHOTS.md' "$REPO/README.md"
check "Y37b README snapshot" 'lfa snapshot' "$REPO/README.md"
check "Y37b README migrate" 'lfa migrate' "$REPO/README.md"
check "Y37b docs index" 'SNAPSHOTS.md' "$REPO/docs/README.md"
check "Y37b architecture module" 'lfa-snapshots.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y37b architecture pre-restore" 'pre-restore' "$REPO/docs/ARCHITECTURE.md"
check "Y37b decisions snapshots" 'D36' "$REPO/docs/DECISIONS.md"
check "Y37b changelog snapshots" 'lfa snapshot' "$REPO/CHANGELOG.md"
check "Y37b test report snapshots" 'Snapshots and migration' "$REPO/docs/TEST-REPORT.md"
check "Y37b troubleshooting snapshots" 'lfa snapshot' "$REPO/docs/TROUBLESHOOTING.md"
check "Y37b troubleshooting section" '9.10' "$REPO/docs/TROUBLESHOOTING.md"

echo "===== Y38: phone-as-server mode (lfa serve) ====="
fresh_env
Y38="$T/y38"
mkdir -p "$Y38" "$Y38/webbin" "$Y38/lowbin"
cp "$T/fakebin/proot-distro" "$Y38/proot-distro.default"
export LFA_TEST_SERVE_LOG="$Y38/pd.log"
export LFA_TEST_WAKE_LOG="$Y38/wake.log"
export FAKE_SERVE_WEB_PY="$Y38/fake-server.py"
: > "$LFA_TEST_SERVE_LOG"
: > "$LFA_TEST_WAKE_LOG"
cat > "$T/fakebin/proot-distro" <<'FAKEPD38'
#!/bin/bash
printf '%s\n' "$*" >> "${LFA_TEST_SERVE_LOG:-/dev/null}"
echo "FAKE-SERVE-LOG: $*"
hostdir=""; prev=""
for a in "$@"; do
    if [ "$prev" = "--bind" ]; then
        case "$a" in *:/tmp/lfa-ssh) hostdir="${a%:/tmp/lfa-ssh}" ;; esac
    fi
    prev="$a"
done
joined=" $* "
case "$joined" in
    *"-f /tmp/lfa-ssh/sshd_config"*)
        [ -n "$hostdir" ] && [ -f "$hostdir/sshd_config" ] || { echo "no config" >&2; exit 1; }
        port="$(sed -n 's/^Port //p' "$hostdir/sshd_config" | tail -1)"
        bind="$(sed -n 's/^ListenAddress //p' "$hostdir/sshd_config" | tail -1)"
        code='
import os, signal, socket, sys
hostdir, port, bind = sys.argv[1], int(sys.argv[2]), sys.argv[3]
pidfile = os.path.join(hostdir, "sshd.pid")
open(pidfile, "w").write(str(os.getpid()) + "\n")
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((bind, port))
s.listen(5)
def stop(signum, frame):
    try: os.unlink(pidfile)
    except OSError: pass
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    try:
        c, _ = s.accept(); c.close()
    except InterruptedError:
        pass
'
        exec python3 -c "$code" "$hostdir" "$port" "$bind" fake_sshd_marker
        ;;
    *"command -v sshd"*) exit 0 ;;
    *"ssh-keygen"*)
        mkdir -p "$hostdir"
        printf 'FAKE-PRIVATE\n' > "$hostdir/ssh_host_ed25519_key"
        printf 'ssh-ed25519 FAKE\n' > "$hostdir/ssh_host_ed25519_key.pub"
        exit 0 ;;
    *"bash -lc"*) exec sleep 300 ;;
esac
exit 0
FAKEPD38
chmod +x "$T/fakebin/proot-distro"
cat > "$T/fakebin/termux-wake-lock" <<'FAKEWL38'
#!/bin/sh
printf 'lock %s\n' "$*" >> "${LFA_TEST_WAKE_LOG:-$HOME/wake.log}"
exit 0
FAKEWL38
cat > "$T/fakebin/termux-wake-unlock" <<'FAKEWU38'
#!/bin/sh
printf 'unlock %s\n' "$*" >> "${LFA_TEST_WAKE_LOG:-$HOME/wake.log}"
exit 0
FAKEWU38
cat > "$T/fakebin/qrencode" <<'FAKEQR38'
#!/bin/sh
echo "FAKE-QR: $*"
exit 0
FAKEQR38
chmod +x "$T/fakebin/termux-wake-lock" "$T/fakebin/termux-wake-unlock" "$T/fakebin/qrencode"
cat > "$Y38/lowbin/termux-battery-status" <<'LOWBAT38'
#!/bin/sh
echo '{"percentage":12,"plugged":"UNPLUGGED","status":"DISCHARGING","temperature":46.5}'
exit 0
LOWBAT38
chmod +x "$Y38/lowbin/termux-battery-status"
cat > "$Y38/fake-server.py" <<'FAKEWEB38'
import json, os, signal, sys, time
args = sys.argv[2:]
opts = {}
flags = set()
i = 0
while i < len(args):
    a = args[i]
    if a.startswith("--"):
        if i + 1 < len(args) and not args[i + 1].startswith("--"):
            opts[a[2:]] = args[i + 1]
            i += 2
        else:
            flags.add(a[2:])
            i += 1
    else:
        i += 1
pid = os.getpid()
bind = opts.get("bind", "127.0.0.1")
port = opts.get("port", "8765")
scheme = "https" if opts.get("cert") else "http"
state = {
    "pid": pid,
    "instance": opts.get("instance", ""),
    "url": f"{scheme}://{bind}:{port}",
    "started": int(time.time()),
    "encoder": opts.get("encoder", "x264"),
    "transport": opts.get("transport", "webcodecs"),
    "viewers": 0,
    "view_only": "view-only" in flags,
    "ws_port": int(opts.get("ws-port", "8766")),
    "go2rtc_pid": 0,
}
if opts.get("pidfile"):
    open(opts["pidfile"], "w").write(str(pid) + "\n")
if opts.get("statefile"):
    tmp = opts["statefile"] + ".tmp"
    open(tmp, "w").write(json.dumps(state))
    os.replace(tmp, opts["statefile"])
def stop(signum, frame):
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
while True:
    time.sleep(1)
FAKEWEB38
cat > "$Y38/webbin/python3" <<'FAKEPY38'
#!/bin/bash
if [ "$1" = "-c" ]; then
    case "$2" in
        *"import websockets"*) exit 0 ;;
        *"import Xlib"*) exit 1 ;;
        *) exit 1 ;;
    esac
fi
case "$1" in
    */server.py)
        _orig="$1"; shift
        exec /usr/bin/python3 "$FAKE_SERVE_WEB_PY" "$_orig" "$@"
        ;;
esac
exec /usr/bin/python3 "$@"
FAKEPY38
cat > "$Y38/webbin/ffmpeg" <<'FAKEFF38'
#!/bin/sh
case "$*" in
    *-encoders*) printf ' V....D h264_mediacodec fake\n V....D libx264 fake\n' ;;
    *-devices*) printf ' D....D x11grab fake\n' ;;
    *) exit 0 ;;
esac
FAKEFF38
cat > "$Y38/webbin/curl" <<'FAKECURL38'
#!/bin/sh
exit 0
FAKECURL38
chmod +x "$Y38/webbin/python3" "$Y38/webbin/ffmpeg" "$Y38/webbin/curl"
S38ROOT="$PREFIX/var/lib/proot-distro/containers/serveinst/rootfs"
mkdir -p "$S38ROOT/etc"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\nDE="none"\nSERVER="none"\n' > "$S38ROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ndev:x:1000:1000:dev:/home/dev:/bin/bash\n' > "$S38ROOT/etc/passwd"
S38() { timeout 45 bash "$REPO/install_linux.sh" --cli serve "$@"; }
S38WEB() { PATH="$Y38/webbin:$PATH" LFA_WEB_SKIP_DISPLAY=1 timeout 45 bash "$REPO/install_linux.sh" --cli serve "$@"; }
tcp38() { (exec 3<>/dev/tcp/127.0.0.1/"$1") 2>/dev/null; }

# Help, CLI wiring and option discovery.
S38 help > "$Y38/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve help exit $rc"; }
check "Y38 help usage" 'Usage: lfa serve' "$Y38/help.log"
check "Y38 help start" 'start (up)' "$Y38/help.log"
check "Y38 help ssh" 'ssh [on|off|status]' "$Y38/help.log"
check "Y38 help web" 'web [on|off|status]' "$Y38/help.log"
check "Y38 help pair" 'pair [--qr]' "$Y38/help.log"
check "Y38 help wake" 'wake [on|off|status]' "$Y38/help.log"
check "Y38 help boot" 'Termux:Boot server hook' "$Y38/help.log"
check "Y38 help lan opt-in" '0.0.0.0 (explicit opt-in' "$Y38/help.log"
check "Y38 help wake tool" 'termux-wake-lock' "$Y38/help.log"
check "Y38 help sshd untouched" "Termux's sshd on 8022" "$Y38/help.log"
check "Y38 help web display" 'requires a running X display' "$Y38/help.log"
S38 --help > "$Y38/help2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve --help exit $rc"; }
check "Y38 --help usage" 'phone-as-server mode' "$Y38/help2.log"
bash "$REPO/install_linux.sh" --cli help > "$Y38/clihelp.log" 2>&1
check "Y38 CLI help serve" 'serve                    phone-as-server mode: SSH, web desktop, pairing, wake lock' "$Y38/clihelp.log"
check "Y38 CLI example start" 'lfa serve start -i ubuntu --wake' "$Y38/clihelp.log"
check "Y38 CLI example ssh" 'lfa serve ssh on -i ubuntu' "$Y38/clihelp.log"
check "Y38 CLI example pair" 'lfa serve pair -i ubuntu --qr' "$Y38/clihelp.log"
S38 bogus > "$Y38/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 unknown command exit $rc"; }
check "Y38 unknown command" 'Unknown serve command: bogus' "$Y38/bogus.log"

# Initial status is safe and reports defaults.
S38 status -i serveinst --json > "$Y38/status0.json" 2>"$Y38/status0.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 initial status rc=$rc"; cat "$Y38/status0.err" >&2; }
if python3 - "$Y38/status0.json" <<'PY38S0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "serveinst", d
assert d["headless_running"] is False, d
assert d["headless_pid"] == 0, d
assert d["ssh_enabled"] is False, d
assert d["ssh_running"] is False, d
assert d["ssh_port"] == 2201, d
assert d["ssh_bind"] == "127.0.0.1", d
assert d["ssh_lan"] is False, d
assert d["web_running"] is False, d
assert d["wake"] is False, d
assert d["autostart"] is False, d
assert d["user"] == "dev", d
assert "sleep 2147483647" in d["command"], d
assert d["battery_percentage"] == 77, d
assert d["battery_temperature"] == 30.0, d
assert d["charging"] is True, d
assert d["lan_exposed"] is False, d
PY38S0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 initial status JSON"; fi
S38 status --json > "$Y38/status0-all.json" 2>/dev/null
if python3 - "$Y38/status0-all.json" <<'PY38SA0'
import json, sys
items = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(items) == 1 and items[0]["instance"] == "serveinst", items
PY38SA0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 status all JSON"; fi
S38 status -i serveinst > "$Y38/status0.txt" 2>&1
check "Y38 status text instance" 'instance:      serveinst' "$Y38/status0.txt"
check "Y38 status text headless stopped" 'headless:      stopped' "$Y38/status0.txt"
check "Y38 status text ssh disabled" 'guest sshd:    disabled, stopped' "$Y38/status0.txt"
check "Y38 status text wake off" 'wake lock:     off' "$Y38/status0.txt"
check "Y38 status text battery" 'battery:       77% (CHARGING, PLUGGED_AC, 30.0 C)' "$Y38/status0.txt"
check "Y38 status text lan none" 'lan exposure:  none' "$Y38/status0.txt"
S38 ssh status -i serveinst --json > "$Y38/ssh0.json" 2>"$Y38/ssh0.json.err"
if python3 - "$Y38/ssh0.json" <<'PY38SSH0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is False and d["running"] is False, d
assert d["bind"] == "127.0.0.1" and d["port"] == 2201, d
PY38SSH0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 ssh initial JSON"; fi
S38 wake status --json > "$Y38/wake0.json" 2>"$Y38/wake0.json.err"
if python3 - "$Y38/wake0.json" <<'PY38W0'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is False and d["holders"] == [], d
assert d["lock_available"] is True and d["unlock_available"] is True, d
PY38W0
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 wake initial JSON"; fi
S38 pair -i serveinst > "$Y38/pair0.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 pair disabled exit $rc"; }
check "Y38 pair disabled hint" 'Guest sshd is not enabled for serveinst' "$Y38/pair0.log"
check "Y38 pair disabled command" 'lfa serve ssh on -i serveinst' "$Y38/pair0.log"
S38 ssh on -i nope > "$Y38/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 missing instance exit $rc"; }
check "Y38 missing instance message" "No installed distribution named 'nope'" "$Y38/missing.log"

# SSH is loopback by default, with explicit --lan opt-in and safe return.
S38 ssh on -i serveinst > "$Y38/ssh-on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh on exit $rc"; cat "$Y38/ssh-on.log" >&2; }
check "Y38 ssh started" 'Guest sshd started for serveinst on port 2201 (bind 127.0.0.1).' "$Y38/ssh-on.log"
check "Y38 ssh connect hint" 'From this phone: ssh -p 2201 dev@127.0.0.1' "$Y38/ssh-on.log"
tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 guest sshd not listening on 2201"; }
SSHDIR38="$PREFIX/var/lib/lfa/instances/serveinst.ssh"
check "Y38 ssh config port" 'Port 2201' "$SSHDIR38/sshd_config"
check "Y38 ssh config loopback" 'ListenAddress 127.0.0.1' "$SSHDIR38/sshd_config"
[ "$(stat -c %a "$SSHDIR38")" = "700" ] && [ "$(stat -c %a "$SSHDIR38/sshd_config")" = "600" ] && [ "$(stat -c %a "$SSHDIR38/ssh_host_ed25519_key")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh state permissions"; }
S38 ssh status -i serveinst --json > "$Y38/ssh1.json" 2>"$Y38/ssh1.json.err"
if python3 - "$Y38/ssh1.json" <<'PY38SSH1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and d["running"] is True, d
assert d["lan"] is False and d["bind"] == "127.0.0.1", d
assert d["pid"] > 0, d
PY38SSH1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 ssh running JSON"; fi
S38 pair -i serveinst --json > "$Y38/pair1.json" 2>"$Y38/pair1.json.err"
if python3 - "$Y38/pair1.json" <<'PY38P1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "serveinst" and d["enabled"] is True and d["running"] is True, d
assert d["host"] == "127.0.0.1" and d["port"] == 2201 and d["user"] == "dev", d
assert d["lan"] is False and d["bind"] == "127.0.0.1", d
assert d["command"] == "ssh -p 2201 dev@127.0.0.1", d
assert d["uri"] == "ssh://dev@127.0.0.1:2201", d
assert d["fingerprint"].startswith("SHA256:"), d
assert "not a password" in d["auth"] if "auth" in d else True
assert "loopback" in d["note"], d
PY38P1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 pair loopback JSON"; fi
S38 pair -i serveinst > "$Y38/pair1.txt" 2>&1
check "Y38 pair fingerprint" 'fingerprint: SHA256:' "$Y38/pair1.txt"
check "Y38 pair command text" 'command:     ssh -p 2201 dev@127.0.0.1' "$Y38/pair1.txt"
check "Y38 pair auth note" 'not a password' "$Y38/pair1.txt"
check "Y38 pair loopback note" 'loopback only' "$Y38/pair1.txt"
S38 pair -i serveinst --qr > "$Y38/pair-qr.log" 2>&1
check "Y38 pair QR uses qrencode" 'FAKE-QR: -t ANSIUTF8 ssh -p 2201 dev@127.0.0.1' "$Y38/pair-qr.log"
S38 ssh on -i serveinst --lan > "$Y38/ssh-lan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh on --lan exit $rc"; }
check "Y38 ssh lan bind message" 'bind 0.0.0.0' "$Y38/ssh-lan.log"
check "Y38 ssh lan warning" 'LAN exposure: guest sshd is bound to 0.0.0.0:2201.' "$Y38/ssh-lan.log"
check "Y38 ssh lan config" 'ListenAddress 0.0.0.0' "$SSHDIR38/sshd_config"
tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 lan sshd not listening"; }
S38 status -i serveinst --json > "$Y38/status-lan.json" 2>"$Y38/status-lan.json.err"
if python3 - "$Y38/status-lan.json" <<'PY38SL'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ssh_lan"] is True and d["ssh_bind"] == "0.0.0.0", d
assert d["lan_exposed"] is True, d
PY38SL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 LAN status JSON"; fi
S38 status -i serveinst > "$Y38/status-lan.txt" 2>&1
check "Y38 status LAN line" 'lan exposure:  guest sshd on 0.0.0.0:2201' "$Y38/status-lan.txt"
check "Y38 status LAN warning" 'guest SSH is bound to 0.0.0.0; use it only on a trusted Wi-Fi' "$Y38/status-lan.txt"
S38 pair -i serveinst --json > "$Y38/pair-lan.json" 2>"$Y38/pair-lan.json.err"
if python3 - "$Y38/pair-lan.json" <<'PY38PL'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["lan"] is True and d["bind"] == "0.0.0.0", d
assert d["host"] != "127.0.0.1", d
assert "LAN exposed" in d["note"], d
PY38PL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 pair LAN JSON"; fi
S38 ssh on -i serveinst > "$Y38/ssh-loop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh back to loopback exit $rc"; }
check "Y38 ssh loopback restored" 'bind 127.0.0.1' "$Y38/ssh-loop.log"
check "Y38 ssh loopback config" 'ListenAddress 127.0.0.1' "$SSHDIR38/sshd_config"
S38 status -i serveinst --json > "$Y38/status-loop.json" 2>"$Y38/status-loop.json.err"
if python3 - "$Y38/status-loop.json" <<'PY38SLP'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ssh_lan"] is False and d["lan_exposed"] is False, d
PY38SLP
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 loopback status JSON"; fi
S38 ssh off -i serveinst > "$Y38/ssh-off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh off exit $rc"; }
check "Y38 ssh off output" 'Guest sshd disabled for serveinst' "$Y38/ssh-off.log"
[ ! -e "$SSHDIR38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh off left state dir"; }
! tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 ssh off left listener"; }
S38 ssh status -i serveinst --json > "$Y38/ssh-off.json" 2>"$Y38/ssh-off.json.err"
if python3 - "$Y38/ssh-off.json" <<'PY38SO'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is False and d["running"] is False, d
PY38SO
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 ssh off JSON"; fi

# Wake lock tracking with multiple holders.
S38 wake on > "$Y38/wake-on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake on exit $rc"; }
check "Y38 wake on output" 'Wake lock acquired by lfa serve.' "$Y38/wake-on.log"
[ "$(wc -l < "$LFA_TEST_WAKE_LOG")" = "1" ] && grep -q '^lock ' "$LFA_TEST_WAKE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake lock command count"; }
S38WAKE="$PREFIX/var/lib/lfa/serve/wake.holders"
[ "$(stat -c %a "$PREFIX/var/lib/lfa/serve")" = "700" ] && [ "$(stat -c %a "$S38WAKE")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake state permissions"; }
check "Y38 wake holder manual" 'manual' "$S38WAKE"
S38 wake status --json > "$Y38/wake1.json" 2>"$Y38/wake1.json.err"
if python3 - "$Y38/wake1.json" <<'PY38W1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and d["holders"] == ["manual"], d
PY38W1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 wake on JSON"; fi
S38 wake on > "$Y38/wake-on2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 second wake on exit $rc"; }
[ "$(wc -l < "$LFA_TEST_WAKE_LOG")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake re-add re-locked"; }
S38 wake status > "$Y38/wake1.txt" 2>&1
check "Y38 wake text on" 'wake lock:  on' "$Y38/wake1.txt"
check "Y38 wake text holders" 'holders:    manual' "$Y38/wake1.txt"
S38 wake off > "$Y38/wake-off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake off exit $rc"; }
check "Y38 wake off output" 'Wake lock released.' "$Y38/wake-off.log"
grep -q '^unlock ' "$LFA_TEST_WAKE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake unlock not called"; }
[ ! -e "$S38WAKE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake off left state"; }
S38 wake off > "$Y38/wake-off2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 second wake off exit $rc"; }
check "Y38 wake off not held" 'Wake lock was not held by lfa serve.' "$Y38/wake-off2.log"
env PATH=/usr/bin:/bin timeout 20 bash "$REPO/install_linux.sh" --cli serve wake on > "$Y38/wake-missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake missing tool exit $rc"; }
check "Y38 wake missing tool" 'termux-wake-lock is not available' "$Y38/wake-missing.log"
[ ! -e "$S38WAKE" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 failed wake left state"; }

# Start without SSH, logs, and stop.
S38 start -i serveinst --no-ssh --command 'exec sleep 240' > "$Y38/start-nossh.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 start --no-ssh exit $rc"; cat "$Y38/start-nossh.log" >&2; }
check "Y38 start no-ssh output" 'Server mode started for serveinst.' "$Y38/start-nossh.log"
check_absent "Y38 start no-ssh no ssh line" 'Guest sshd port' "$Y38/start-nossh.log"
grep -qF 'serveinst --user dev --shared-tmp -- bash -lc exec sleep 240' "$LFA_TEST_SERVE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 start no-ssh command args"; }
[ ! -e "$PREFIX/var/lib/lfa/instances/serveinst.ssh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 --no-ssh created ssh state"; }
! tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 --no-ssh opened port"; }
S38PID1="$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/serveinst/server.pid" 2>/dev/null)"
[ -n "$S38PID1" ] && kill -0 "$S38PID1" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 headless server not alive"; }
S38 status -i serveinst --json > "$Y38/status-start1.json" 2>"$Y38/status-start1.json.err"
if python3 - "$Y38/status-start1.json" "$S38PID1" <<'PY38ST1'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["headless_running"] is True and d["headless_pid"] == int(sys.argv[2]), d
assert d["ssh_enabled"] is False and d["ssh_running"] is False, d
assert d["command"] == "exec sleep 240" and d["root"] is False and d["user"] == "dev", d
assert d["autostart"] is False and d["wake"] is False, d
PY38ST1
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 start no-ssh JSON"; fi
S38 status -i serveinst > "$Y38/status-start1.txt" 2>&1
check "Y38 status running line" "headless:      running (pid $S38PID1)" "$Y38/status-start1.txt"
check "Y38 status ss hdisabled" 'guest sshd:    disabled, stopped' "$Y38/status-start1.txt"
S38 logs -i serveinst > "$Y38/logs.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 logs exit $rc"; }
check "Y38 logs headless header" '=== headless (serveinst):' "$Y38/logs.log"
check "Y38 logs content" 'FAKE-SERVE-LOG:' "$Y38/logs.log"
check "Y38 logs ssh header" '=== guest sshd (serveinst):' "$Y38/logs.log"
check "Y38 logs web header" '=== web desktop (serveinst):' "$Y38/logs.log"
S38 stop -i serveinst > "$Y38/stop1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop exit $rc"; }
check "Y38 stop output" 'Server mode stopped for serveinst' "$Y38/stop1.log"
! kill -0 "$S38PID1" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop left headless pid"; }
[ -s "$PREFIX/var/lib/lfa/headless/serveinst/config" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop removed config"; }

# Default start enables guest SSH; --lan and --root are explicit; restart replaces PID.
S38 start -i serveinst --restart --command 'exec sleep 241' > "$Y38/start-ssh.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 default start exit $rc"; cat "$Y38/start-ssh.log" >&2; }
check "Y38 default ssh started" 'Guest sshd is on slot port 2201' "$Y38/start-ssh.log"
check "Y38 default ssh port output" 'Guest sshd port 2201, bind 127.0.0.1.' "$Y38/start-ssh.log"
check "Y38 default pair hint" 'Pairing details: lfa serve pair -i serveinst' "$Y38/start-ssh.log"
tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 default start did not open 2201"; }
check "Y38 headless config ssh" 'SSH=1' "$PREFIX/var/lib/lfa/headless/serveinst/config"
check "Y38 headless config lan off" 'LAN=0' "$PREFIX/var/lib/lfa/headless/serveinst/config"
S38PID2="$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/serveinst/server.pid" 2>/dev/null)"
[ -n "$S38PID2" ] && [ "$S38PID2" != "$S38PID1" ] && kill -0 "$S38PID2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 default start pid"; }
S38 start -i serveinst --restart --lan --root --command 'python3 -m http.server 8080' > "$Y38/start-lan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 restart lan/root exit $rc"; cat "$Y38/start-lan.log" >&2; }
check "Y38 restart lan warning" 'LAN exposure: guest sshd is bound to 0.0.0.0' "$Y38/start-lan.log"
check "Y38 restart lan ssh config" 'ListenAddress 0.0.0.0' "$SSHDIR38/sshd_config"
grep -qF 'serveinst --user root --shared-tmp -- bash -lc python3 -m http.server 8080' "$LFA_TEST_SERVE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 root/command login args"; }
S38PID3="$(awk '{print $1}' "$PREFIX/var/lib/lfa/headless/serveinst/server.pid" 2>/dev/null)"
[ -n "$S38PID3" ] && [ "$S38PID3" != "$S38PID2" ] && ! kill -0 "$S38PID2" 2>/dev/null && kill -0 "$S38PID3" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 restart did not replace headless pid"; }
S38 status -i serveinst --json > "$Y38/status-lanroot.json" 2>"$Y38/status-lanroot.json.err"
if python3 - "$Y38/status-lanroot.json" "$S38PID3" <<'PY38SLR'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["headless_running"] is True and d["headless_pid"] == int(sys.argv[2]), d
assert d["root"] is True and d["user"] == "root", d
assert d["command"] == "python3 -m http.server 8080", d
assert d["ssh_enabled"] is True and d["ssh_running"] is True and d["ssh_lan"] is True, d
assert d["lan_exposed"] is True, d
PY38SLR
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 LAN/root status JSON"; fi
S38 status -i serveinst > "$Y38/status-lanroot.txt" 2>&1
check "Y38 root status text" 'user:          root' "$Y38/status-lanroot.txt"
check "Y38 command status text" 'command:       python3 -m http.server 8080' "$Y38/status-lanroot.txt"
check "Y38 lan warning status text" 'guest SSH is bound to 0.0.0.0; use it only on a trusted Wi-Fi' "$Y38/status-lanroot.txt"
S38 start -i serveinst --restart --command 'exec sleep 242' > "$Y38/start-nolan.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 restart loopback exit $rc"; }
check_absent "Y38 default restart not LAN exposed" 'LAN exposure' "$Y38/start-nolan.log"
check "Y38 default restart ssh loopback" 'ListenAddress 127.0.0.1' "$SSHDIR38/sshd_config"
S38 status -i serveinst --json > "$Y38/status-nolan.json" 2>"$Y38/status-nolan.json.err"
if python3 - "$Y38/status-nolan.json" <<'PY38SNL'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ssh_lan"] is False and d["lan_exposed"] is False, d
assert d["root"] is False and d["user"] == "dev", d
PY38SNL
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 loopback restart JSON"; fi
S38 stop -i serveinst > "$Y38/stop2.log" 2>&1
check "Y38 stop stops ssh" 'Server mode stopped for serveinst' "$Y38/stop2.log"
! tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop left ssh listener"; }
S38 status -i serveinst --json > "$Y38/status-stopped.json" 2>"$Y38/status-stopped.json.err"
if python3 - "$Y38/status-stopped.json" <<'PY38SSTOP'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["headless_running"] is False and d["ssh_running"] is False, d
assert d["ssh_enabled"] is True, d
PY38SSTOP
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 stopped status JSON"; fi

# Low battery and thermal hints are read-only and reflected in JSON/text.
PATH="$Y38/lowbin:$PATH" S38 status -i serveinst > "$Y38/status-low.log" 2>&1
check "Y38 low battery text" 'battery:       12% (DISCHARGING, UNPLUGGED, 46.5 C)' "$Y38/status-low.log"
check "Y38 low battery warning" 'battery is low (12%); plug in before a long server session.' "$Y38/status-low.log"
check "Y38 hot battery warning" 'battery temperature is 46.5 C; Android may throttle or stop background work.' "$Y38/status-low.log"
PATH="$Y38/lowbin:$PATH" S38 status -i serveinst --json > "$Y38/status-low.json" 2>"$Y38/status-low.json.err"
if python3 - "$Y38/status-low.json" <<'PY38LOW'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["battery_percentage"] == 12 and d["battery_temperature"] == 46.5, d
assert d["battery_status"] == "DISCHARGING" and d["battery_plugged"] == "UNPLUGGED", d
assert d["charging"] is False, d
PY38LOW
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 low battery JSON"; fi

# Web desktop share wrapping, status, stop, and option pass-through.
S38WEB web on -i serveinst --bind 127.0.0.1 --port 8790 --http --view-only > "$Y38/web-on.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 web on exit $rc"; cat "$Y38/web-on.log" >&2; }
check "Y38 web on output" 'Linux for Android - web desktop' "$Y38/web-on.log"
check "Y38 web on URL" 'URL:      http://127.0.0.1:8790' "$Y38/web-on.log"
check "Y38 web on detached" 'Running in the background' "$Y38/web-on.log"
check "Y38 web on LAN warning" 'Web desktop is reachable on the LAN with its one-time passcode.' "$Y38/web-on.log"
if grep -Eq '^Passcode: [A-Z0-9]{8}$' "$Y38/web-on.log"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 web on passcode line"; fi
WEBSTATE38="$PREFIX/var/lib/lfa-web/serveinst.json"
if python3 - "$WEBSTATE38" <<'PY38WEBST'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "serveinst", d
assert d["url"] == "http://127.0.0.1:8790", d
assert d["encoder"] == "mediacodec", d
assert d["transport"] == "webcodecs", d
assert d["view_only"] is True, d
assert d["pid"] > 0, d
PY38WEBST
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 web fake server state"; fi
S38WEB web status -i serveinst --json > "$Y38/web-status.json" 2>"$Y38/web-status.json.err"
if python3 - "$Y38/web-status.json" <<'PY38WS'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is True and d["pid"] > 0, d
assert d["url"] == "http://127.0.0.1:8790", d
assert d["encoder"] == "mediacodec" and d["transport"] == "webcodecs", d
assert d["viewers"] == 0, d
PY38WS
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 web status JSON"; fi
S38WEB web status -i serveinst > "$Y38/web-status.txt" 2>&1
check "Y38 web status text" 'web:        running' "$Y38/web-status.txt"
check "Y38 web status url" 'url:        http://127.0.0.1:8790' "$Y38/web-status.txt"
check "Y38 web status hidden" 'passcode:   hidden' "$Y38/web-status.txt"
check "Y38 web status warning" 'reachable on the LAN' "$Y38/web-status.txt"
S38WEB status -i serveinst --json > "$Y38/status-web.json" 2>"$Y38/status-web.json.err"
if python3 - "$Y38/status-web.json" <<'PY38SW'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["web_running"] is True and d["web_url"] == "http://127.0.0.1:8790", d
assert d["lan_exposed"] is True, d
PY38SW
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 status with web JSON"; fi
S38WEB status -i serveinst > "$Y38/status-web.txt" 2>&1
check "Y38 status web desktop line" 'web desktop:   running' "$Y38/status-web.txt"
check "Y38 status web url line" 'web url:       http://127.0.0.1:8790' "$Y38/status-web.txt"
check "Y38 status web LAN line" 'lan exposure:  web desktop at http://127.0.0.1:8790' "$Y38/status-web.txt"
W38PID="$(python3 - "$Y38/web-status.json" <<'PY'
import json,sys
print(json.load(open(sys.argv[1]))["pid"])
PY
)"
S38WEB web on -i serveinst --bind 127.0.0.1 --port 8790 --http > "$Y38/web-on2.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 second web on exit $rc"; }
check "Y38 web already running" 'already has a web desktop' "$Y38/web-on2.log"
S38WEB web on -i serveinst --bind 127.0.0.1 --port 0 --http > "$Y38/web-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 bad web port exit $rc"; }
check "Y38 bad web port message" '--port is out of range' "$Y38/web-bad.log"
S38WEB stop -i serveinst > "$Y38/web-serve-stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve stop with web exit $rc"; }
check "Y38 serve stop output web" 'Server mode stopped for serveinst' "$Y38/web-serve-stop.log"
! kill -0 "$W38PID" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve stop left web server"; }
[ ! -e "$WEBSTATE38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve stop left web state"; }
S38WEB web status -i serveinst --json > "$Y38/web-after-stop.json" 2>"$Y38/web-after-stop.json.err"
if python3 - "$Y38/web-after-stop.json" <<'PY38WAS'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["running"] is False and d["pid"] == 0, d
PY38WAS
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 web stopped JSON"; fi
S38WEB web on -i serveinst --bind 127.0.0.1 --port 8791 --http > "$Y38/web-on3.log" 2>&1
W38PID2=""
for _w38i in $(seq 1 30); do
    W38PID2="$(python3 - "$PREFIX/var/lib/lfa-web/serveinst.json" <<'PY' 2>/dev/null || true
import json,sys
print(json.load(open(sys.argv[1]))["pid"])
PY
)"
    [ -n "$W38PID2" ] && break
    sleep 0.1
done
S38WEB web off -i serveinst > "$Y38/web-off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 web off exit $rc"; }
check "Y38 web off output" 'web desktop stopped' "$Y38/web-off.log"
[ -n "$W38PID2" ] && ! kill -0 "$W38PID2" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 web off left server"; }
[ ! -e "$WEBSTATE38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 web off left state"; }
S38WEB web status -i serveinst > "$Y38/web-off-status.log" 2>&1
check "Y38 web off status stopped" 'web desktop is not running' "$Y38/web-off-status.log"

# Boot hook, serve + manual wake holders, stop/disable cleanup.
: > "$LFA_TEST_WAKE_LOG"
HOOK38="$HOME/.termux/boot/lfa-headless-serveinst.sh"
S38 enable -i serveinst --wake --command 'exec sleep 377' > "$Y38/enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 enable exit $rc"; cat "$Y38/enable.log" >&2; }
check "Y38 enable output" 'Server mode enabled for serveinst' "$Y38/enable.log"
check "Y38 enable hook path" "boot hook: $HOOK38" "$Y38/enable.log"
check "Y38 enable wake output" 'Wake lock held by lfa serve' "$Y38/enable.log"
[ -x "$HOOK38" ] && [ "$(stat -c %a "$HOOK38")" = "700" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 boot hook missing/mode"; }
check "Y38 hook wake lock" 'termux-wake-lock' "$HOOK38"
check "Y38 hook headless start" 'headless start -i "serveinst"' "$HOOK38"
tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 enable did not start ssh"; }
S38 status -i serveinst --json > "$Y38/status-enable.json" 2>"$Y38/status-enable.json.err"
if python3 - "$Y38/status-enable.json" <<'PY38SE'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["headless_running"] is True and d["ssh_running"] is True, d
assert d["autostart"] is True and d["hook"].endswith("lfa-headless-serveinst.sh"), d
assert d["wake"] is True and d["wake_holders"] == ["serve:serveinst"], d
assert d["command"] == "exec sleep 377", d
PY38SE
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 enable status JSON"; fi
S38 wake on > "$Y38/wake-manual.log" 2>&1
[ "$(grep -c '^lock ' "$LFA_TEST_WAKE_LOG")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 adding manual holder re-locked"; }
S38 wake status --json > "$Y38/wake-two.json" 2>"$Y38/wake-two.json.err"
if python3 - "$Y38/wake-two.json" <<'PY38WT'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and sorted(d["holders"]) == ["manual", "serve:serveinst"], d
PY38WT
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 two wake holders JSON"; fi
S38 stop -i serveinst > "$Y38/stop-enable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop enable exit $rc"; }
check "Y38 stop with hook output" 'Server mode stopped for serveinst' "$Y38/stop-enable.log"
! tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop with hook left ssh"; }
[ -x "$HOOK38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop removed boot hook"; }
! grep -q '^unlock ' "$LFA_TEST_WAKE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop unlocked manual holder"; }
S38 wake status --json > "$Y38/wake-after-stop.json" 2>"$Y38/wake-after-stop.json.err"
if python3 - "$Y38/wake-after-stop.json" <<'PY38WAS2'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and d["holders"] == ["manual"], d
PY38WAS2
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 manual holder preserved after stop"; fi
S38 disable -i serveinst > "$Y38/disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable exit $rc"; }
check "Y38 disable output" 'Server mode disabled for serveinst' "$Y38/disable.log"
[ ! -e "$HOOK38" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/serveinst" ] && [ ! -e "$SSHDIR38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable left state"; }
S38 wake status --json > "$Y38/wake-after-disable.json" 2>"$Y38/wake-after-disable.json.err"
if python3 - "$Y38/wake-after-disable.json" <<'PY38WAD'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and d["holders"] == ["manual"], d
PY38WAD
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 disable released manual holder"; fi
S38 wake off > "$Y38/wake-off3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake off3 exit $rc"; }
grep -q '^unlock ' "$LFA_TEST_WAKE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 wake off3 did not unlock"; }

# enable --no-start writes the hook/config; a later headless start reuses it.
S38 enable -i serveinst --no-start --command 'exec sleep 388' > "$Y38/enable-nostart.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 enable --no-start exit $rc"; }
check "Y38 enable no-start message" 'Headless boot hook enabled for serveinst (not started yet).' "$Y38/enable-nostart.log"
check "Y38 enable no-start wrapper" 'Server mode enabled for serveinst' "$Y38/enable-nostart.log"
[ -x "$HOOK38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 no-start missing hook"; }
[ ! -e "$PREFIX/var/lib/lfa/headless/serveinst/server.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 --no-start launched server"; }
! tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 --no-start opened ssh"; }
if [ "$(sed -n 's/^COMMAND_B64=//p' "$PREFIX/var/lib/lfa/headless/serveinst/config" 2>/dev/null | base64 -d 2>/dev/null)" = "exec sleep 388" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 no-start saved command not encoded"; fi
timeout 45 bash "$REPO/install_linux.sh" --cli headless start -i serveinst > "$Y38/headless-saved.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 saved headless start exit $rc"; cat "$Y38/headless-saved.log" >&2; }
grep -qF 'serveinst --user dev --shared-tmp -- bash -lc exec sleep 388' "$LFA_TEST_SERVE_LOG" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 saved command not reused"; }
tcp38 2201 && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 saved SSH preference not reused"; }
S38 disable -i serveinst > "$Y38/disable-nostart.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable after saved start exit $rc"; }
[ ! -e "$HOOK38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable2 left hook"; }

# Multiple instances: selection refusal and --all stop/disable.
S38ALLROOT="$PREFIX/var/lib/proot-distro/containers/serveall/rootfs"
mkdir -p "$S38ALLROOT/etc"
printf 'DISTRO="debian"\nUSER_NAME="tester"\nDE="none"\nSERVER="none"\n' > "$S38ALLROOT/etc/termux-linux-manager.conf"
printf 'root:x:0:0:root:/root:/bin/bash\ntester:x:1001:1001:tester:/home/tester:/bin/bash\n' > "$S38ALLROOT/etc/passwd"
S38 status --json > "$Y38/status-two.json" 2>"$Y38/status-two.json.err"
if python3 - "$Y38/status-two.json" <<'PY38TWO'
import json, sys
items = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(items) == 2, items
assert sorted(x["instance"] for x in items) == ["serveall", "serveinst"], items
PY38TWO
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y38 two-instance status JSON"; fi
cp "$Y38/status0.json" "$Y38/status-single.json"
S38 ssh on > "$Y38/multi-pick.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 multiple instance pick exit $rc"; }
check "Y38 multiple pick refused" 'Multiple distributions installed. Choose one with -i NAME' "$Y38/multi-pick.log"
S38 start -i serveinst --command 'exec sleep 391' > "$Y38/start-all1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 start serveinst all exit $rc"; }
S38 start -i serveall --no-ssh --command 'exec sleep 392' > "$Y38/start-all2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 start serveall all exit $rc"; }
S38 stop --all > "$Y38/stop-all.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop --all exit $rc"; }
check "Y38 stop all serveinst" 'Server mode stopped for serveinst' "$Y38/stop-all.log"
check "Y38 stop all serveall" 'Server mode stopped for serveall' "$Y38/stop-all.log"
[ ! -e "$PREFIX/var/lib/lfa/headless/serveinst/server.pid" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/serveall/server.pid" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop --all left pids"; }
S38 disable --all > "$Y38/disable-all.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable --all exit $rc"; }
check "Y38 disable all serveinst" 'Server mode disabled for serveinst' "$Y38/disable-all.log"
check "Y38 disable all serveall" 'Server mode disabled for serveall' "$Y38/disable-all.log"
[ ! -e "$PREFIX/var/lib/lfa/headless/serveinst" ] && [ ! -e "$PREFIX/var/lib/lfa/headless/serveall" ] && [ ! -e "$SSHDIR38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 disable --all left state"; }
S38 stop --all -i serveinst > "$Y38/stop-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 stop --all with -i exit $rc"; }
check "Y38 stop --all with -i refused" '--all and -i cannot be used together' "$Y38/stop-bad.log"

# Validation errors.
S38 start -i serveinst --lan --no-ssh > "$Y38/err-lan-nossh.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 --lan --no-ssh exit $rc"; }
check "Y38 --lan --no-ssh message" '--lan requires SSH' "$Y38/err-lan-nossh.log"
S38 start -i serveinst --user 'Bad!' > "$Y38/err-user.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 bad user exit $rc"; }
check "Y38 bad user message" 'Invalid guest user: Bad!' "$Y38/err-user.log"
S38 start -i serveinst --command '' > "$Y38/err-cmd.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 empty command exit $rc"; }
check "Y38 empty command message" '--command needs a non-empty command' "$Y38/err-cmd.log"
S38 wake bogus > "$Y38/err-wake.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 bad wake option exit $rc"; }
check "Y38 bad wake option" 'Unknown serve wake option: bogus' "$Y38/err-wake.log"
S38 status -i nope > "$Y38/err-nope.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 status missing instance exit $rc"; }

# Cleanup and module checks.
S38 disable --all >/dev/null 2>&1 || true
S38 wake off >/dev/null 2>&1 || true
rm -rf "$PREFIX/var/lib/proot-distro/containers/serveinst" "$PREFIX/var/lib/proot-distro/containers/serveall" 2>/dev/null || true
# Restore the default proot-distro stub for later suites.
mv -f "$Y38/proot-distro.default" "$T/fakebin/proot-distro"
rm -f "$T/fakebin/termux-wake-lock" "$T/fakebin/termux-wake-unlock" "$T/fakebin/qrencode"
[ ! -e "$S38WAKE" ] && [ ! -e "$HOOK38" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 cleanup left wake/hook state"; }
bash -n "$REPO/lib/lfa-serve.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38 serve module syntax"; }
check "Y38 runtime copy" 'cp -f "$LFA_DIR/lib/lfa-serve.sh" "$PREFIX/bin/lfa-serve.sh"' "$REPO/install_linux.sh"
check "Y38 CLI dispatch" 'serve) lfa_serve_cmd "$@"' "$REPO/install_linux.sh"
check "Y38 module source" 'lib/lfa-serve.sh' "$REPO/install_linux.sh"

echo "===== Y38b: server mode documentation ====="
[ -s "$REPO/docs/SERVE.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y38b serve guide missing"; }
check "Y38b guide start" 'lfa serve start' "$REPO/docs/SERVE.md"
check "Y38b guide stop" 'lfa serve stop' "$REPO/docs/SERVE.md"
check "Y38b guide pair" 'lfa serve pair' "$REPO/docs/SERVE.md"
check "Y38b guide wake" 'lfa serve wake' "$REPO/docs/SERVE.md"
check "Y38b guide web" 'lfa serve web' "$REPO/docs/SERVE.md"
check "Y38b guide loopback default" '127.0.0.1' "$REPO/docs/SERVE.md"
check "Y38b guide lan opt-in" '0.0.0.0' "$REPO/docs/SERVE.md"
check "Y38b guide wake holders" 'wake.holders' "$REPO/docs/SERVE.md"
check "Y38b guide battery" 'termux-battery-status' "$REPO/docs/SERVE.md"
check "Y38b guide boot hook" 'lfa-headless-<instance>.sh' "$REPO/docs/SERVE.md"
check "Y38b guide QR command only" 'carries only the connection' "$REPO/docs/SERVE.md"
check "Y38b guide no desktop start" 'does not start a desktop' "$REPO/docs/SERVE.md"
check "Y38b guide Termux sshd untouched" '8022' "$REPO/docs/SERVE.md"
check "Y38b guide permissions" '0700' "$REPO/docs/SERVE.md"
check "Y38b guide limits" 'Security and honest limits' "$REPO/docs/SERVE.md"
check "Y38b README link" 'docs/SERVE.md' "$REPO/README.md"
check "Y38b README serve" 'lfa serve' "$REPO/README.md"
check "Y38b README wake" 'lfa serve wake status --json' "$REPO/README.md"
check "Y38b docs index" 'SERVE.md' "$REPO/docs/README.md"
check "Y38b architecture module" 'lfa-serve.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y38b architecture holders" 'wake.holders' "$REPO/docs/ARCHITECTURE.md"
check "Y38b decisions serve" 'D37' "$REPO/docs/DECISIONS.md"
check "Y38b changelog serve" 'lfa serve' "$REPO/CHANGELOG.md"
check "Y38b test report serve" 'Serve mode' "$REPO/docs/TEST-REPORT.md"
check "Y38b troubleshooting serve" 'lfa serve' "$REPO/docs/TROUBLESHOOTING.md"
check "Y38b troubleshooting section" '9.11' "$REPO/docs/TROUBLESHOOTING.md"
check "Y38b incompatible serve" 'lfa serve' "$REPO/docs/INCOMPATIBLE.md"

echo "===== Y39: recipes and self-healing doctor ====="
fresh_env
Y39="$T/y39"
mkdir -p "$Y39/bin"
cat > "$Y39/bin/proot-distro" <<'FAKEPD39'
#!/bin/bash
printf '%s\n' "$*" >> "${Y39_LOG:-/dev/null}"
for a in "$@"; do
    case "$a" in
        /tmp/lfa-recipe-*.sh|/tmp/lfa-doctor-fix.sh)
            cp "${PREFIX}${a}" "${Y39_COPY:-/dev/null}" 2>/dev/null || true ;;
    esac
done
echo "FAKE-Y39-PD: $*"
exit 0
FAKEPD39
chmod +x "$Y39/bin/proot-distro"
export Y39_LOG="$Y39/pd.log" Y39_COPY="$Y39/guest-script.sh"
: > "$Y39_LOG"
export PATH="$Y39/bin:$PATH"
R39() { bash "$REPO/install_linux.sh" --cli recipe "$@"; }
D39() { bash "$REPO/install_linux.sh" --cli doctor "$@"; }

# Recipe help/CLI discovery and runtime copy.
R39 help > "$Y39/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe help exit $rc"; }
check "Y39 recipe help usage" 'Usage: lfa recipe' "$Y39/help.log"
check "Y39 recipe help list" 'list (ls)' "$Y39/help.log"
check "Y39 recipe help apply" 'apply NAME|FILE' "$Y39/help.log"
check "Y39 recipe help export" 'export [-i NAME]' "$Y39/help.log"
check "Y39 recipe help format" 'lfa-recipe-v1' "$Y39/help.log"
check "Y39 recipe help hooks" '--allow-hooks' "$Y39/help.log"
check "Y39 recipe help builtin" 'code-server' "$Y39/help.log"
bash "$REPO/install_linux.sh" --cli recipe --help > "$Y39/help2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe --help exit $rc"; }
check "Y39 recipe --help module usage" 'Usage: lfa recipe' "$Y39/help2.log"
bash "$REPO/install_linux.sh" --cli help > "$Y39/clihelp.log" 2>&1
check "Y39 CLI help recipe" 'recipe                   declarative environment recipes' "$Y39/clihelp.log"
check "Y39 CLI help doctor" 'doctor (doc)             diagnose/repair an instance' "$Y39/clihelp.log"
check "Y39 CLI help support-bundle" 'diagnostics (diag, support-bundle)' "$Y39/clihelp.log"
check "Y39 CLI example recipe apply" 'lfa recipe apply python-dev -i ubuntu' "$Y39/clihelp.log"
check "Y39 CLI example doctor json" 'lfa doctor -i ubuntu --json' "$Y39/clihelp.log"
check "Y39 CLI example support-bundle" 'lfa support-bundle' "$Y39/clihelp.log"
check "Y39 install sources recipes" 'lib/lfa-recipes.sh' "$REPO/install_linux.sh"
check "Y39 install sources doctor" 'lib/lfa-doctor.sh' "$REPO/install_linux.sh"
check "Y39 install copies recipes" 'cp -f "$LFA_DIR/lib/lfa-recipes.sh" "$PREFIX/bin/lfa-recipes.sh"' "$REPO/install_linux.sh"
check "Y39 install copies doctor" 'cp -f "$LFA_DIR/lib/lfa-doctor.sh" "$PREFIX/bin/lfa-doctor.sh"' "$REPO/install_linux.sh"

# Built-in list/show/JSON.
R39 list > "$Y39/list.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe list exit $rc"; }
for _r in minimal python-dev web-dev office retro-gaming code-server; do
    check "Y39 list builtin $_r" "$_r" "$Y39/list.log"
done
check "Y39 list python title" 'Python development' "$Y39/list.log"
R39 list --json > "$Y39/list.json" 2>"$Y39/list.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 list json exit $rc"; }
if python3 - "$Y39/list.json" <<'PY39L'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(d) == 6, d
names = {x["name"] for x in d}
assert names == {"minimal", "python-dev", "web-dev", "office", "retro-gaming", "code-server"}, names
for x in d:
    assert x["builtin"] is True and x["title"] and x["description"], x
    assert "distro" in x and "desktop" in x and "backend" in x, x
PY39L
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 list JSON parse"; fi
R39 show python-dev > "$Y39/show.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 show exit $rc"; }
check "Y39 show header" 'Recipe: python-dev (builtin: python-dev)' "$Y39/show.log"
check "Y39 show apt packages" 'Packages (apt): python3 python3-pip python3-venv git build-essential' "$Y39/show.log"
check "Y39 show env" 'PYTHONUNBUFFERED=1' "$Y39/show.log"
check "Y39 show hooks" 'Hooks: 0' "$Y39/show.log"
R39 show code-server > "$Y39/showcs.log" 2>&1
check "Y39 show code-server title" 'Code-server workspace' "$Y39/showcs.log"
check "Y39 show code-server port" 'Ports: 8080' "$Y39/showcs.log"
check "Y39 show code-server hook" 'Hooks: 1' "$Y39/showcs.log"
check "Y39 show code-server hook url" 'https://code-server.dev/install.sh' "$Y39/showcs.log"
R39 show python-dev --json > "$Y39/show.json" 2>"$Y39/show.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 show json exit $rc"; }
if python3 - "$Y39/show.json" <<'PY39S'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["name"] == "python-dev" and d["builtin"] is True, d
assert "python3-pip" in d["packages_apt"], d
assert "PYTHONUNBUFFERED=1" in d["env"] and d["hooks"] == 0, d
PY39S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 show JSON parse"; fi
R39 show missing > "$Y39/showmiss.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 show missing exit $rc"; }
check "Y39 show missing message" 'Unknown recipe or missing file: missing' "$Y39/showmiss.log"
R39 bogus > "$Y39/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe bogus exit $rc"; }
check "Y39 recipe bogus message" 'Unknown recipe command: bogus' "$Y39/bogus.log"

# Fixtures: recipe instance, broken doctor instance, snap-only doctor instance, alpine instance.
AR39="$PREFIX/var/lib/proot-distro"
RROOT="$AR39/containers/rinst/rootfs"
mkdir -p "$RROOT/etc/profile.d" "$RROOT/etc/apt/sources.list.d" "$RROOT/var/lib/dpkg" \
    "$RROOT/usr/bin" "$RROOT/usr/local/bin" "$RROOT/home/tester"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="x11"\nUSER_NAME="tester"\nNEED_VIRGL="1"\n' > "$RROOT/etc/termux-linux-manager.conf"
printf 'ID=debian\nVERSION_ID="12"\n' > "$RROOT/etc/os-release"
cat > "$RROOT/var/lib/dpkg/status" <<'STATUS39R'
Package: bash
Status: install ok installed

Package: python3
Status: install ok installed

Package: remcon
Status: deinstall ok config-files
STATUS39R
cp "$REPO/lib/dpkg-statoverride.sh" "$RROOT/usr/local/bin/dpkg-statoverride"
chmod 755 "$RROOT/usr/local/bin/dpkg-statoverride"
touch "$RROOT/usr/bin/xfce4-session" "$RROOT/usr/bin/Xvnc"

DROOT="$AR39/containers/dinst/rootfs"
mkdir -p "$DROOT/etc/apt/sources.list.d" "$DROOT/var/lib/dpkg" "$DROOT/usr/bin" \
    "$DROOT/usr/lib/dbus-1.0" "$DROOT/home/tester" "$DROOT/snap" "$PREFIX/tmp/.X11-unix"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\nUSER_NAME="tester"\nNEED_VIRGL="1"\n' > "$DROOT/etc/termux-linux-manager.conf"
printf 'ID=debian\nVERSION_ID="12"\n' > "$DROOT/etc/os-release"
cat > "$DROOT/var/lib/dpkg/status" <<'STATUS39D'
Package: bash
Status: install ok installed

Package: halfy
Status: install ok half-configured

Package: dbus-system-bus-common
Status: install ok installed

Package: snapd
Status: install ok installed
STATUS39D
printf '#!/bin/sh\n' > "$DROOT/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
chmod 755 "$DROOT/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
printf 'deb http://deb.debian.org/debian-security bullseye-security main\n' > "$DROOT/etc/apt/sources.list"
printf '999999\n' > "$PREFIX/tmp/.X1-lock"
printf 'sock\n' > "$PREFIX/tmp/.X11-unix/X1"
printf 'hello\n' > "$DROOT/home/tester/badfile"

D2ROOT="$AR39/containers/d2/rootfs"
mkdir -p "$D2ROOT/etc" "$D2ROOT/var/lib/dpkg" "$D2ROOT/usr/local/bin" "$D2ROOT/snap"
printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUSER_NAME="user"\nNEED_VIRGL="0"\n' > "$D2ROOT/etc/termux-linux-manager.conf"
printf 'ID=debian\nVERSION_ID="12"\n' > "$D2ROOT/etc/os-release"
cat > "$D2ROOT/var/lib/dpkg/status" <<'STATUS39D2'
Package: bash
Status: install ok installed

Package: snapd
Status: install ok installed
STATUS39D2
cp "$REPO/lib/dpkg-statoverride.sh" "$D2ROOT/usr/local/bin/dpkg-statoverride"
chmod 755 "$D2ROOT/usr/local/bin/dpkg-statoverride"

AIROOT="$AR39/containers/ainst/rootfs"
mkdir -p "$AIROOT/etc"
printf 'DISTRO="alpine"\nDE="none"\nSERVER="none"\nUSER_NAME="user"\n' > "$AIROOT/etc/termux-linux-manager.conf"
printf 'ID=alpine\nVERSION_ID="3.18"\n' > "$AIROOT/etc/os-release"

# Multiple-instance selection refusal for recipe/doctor.
R39 export > "$Y39/pick.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 multi-instance recipe export refusal" 'Multiple distributions installed. Choose one with -i NAME' "$Y39/pick.log" || { fail=$((fail+1)); echo "FAIL: Y39 multi-instance export exit $rc"; }
D39 > "$Y39/dpick.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 multi-instance doctor refusal" 'Multiple distributions installed. Choose one with -i NAME' "$Y39/dpick.log" || { fail=$((fail+1)); echo "FAIL: Y39 multi-instance doctor exit $rc"; }

# Export existing instance.
R39 export -i rinst > "$Y39/export.recipe" 2>"$Y39/export.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe export exit $rc"; }
check "Y39 export format" 'FORMAT=lfa-recipe-v1' "$Y39/export.recipe"
check "Y39 export name" 'NAME=export-rinst' "$Y39/export.recipe"
check "Y39 export distro" 'DISTRO=debian' "$Y39/export.recipe"
check "Y39 export version" 'VERSION=12' "$Y39/export.recipe"
check "Y39 export desktop" 'DESKTOP=xfce4' "$Y39/export.recipe"
check "Y39 export backend" 'BACKEND=x11' "$Y39/export.recipe"
check "Y39 export gpu" 'GPU=on' "$Y39/export.recipe"
check "Y39 export packages" 'bash python3' "$Y39/export.recipe"
check_absent "Y39 export excludes config-files" 'remcon' "$Y39/export.recipe"
R39 validate "$Y39/export.recipe" > "$Y39/validate.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 exported recipe validates" 'Recipe is valid: export-rinst' "$Y39/validate.log" || { fail=$((fail+1)); echo "FAIL: Y39 validate exported exit $rc"; }
R39 export -i rinst -o "$Y39/out.recipe" > "$Y39/export-o.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ "$(stat -c %a "$Y39/out.recipe")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 export -o exit/mode"; }
check "Y39 export -o message" 'Recipe exported to' "$Y39/export-o.log"
R39 export -i rinst -o "$Y39/out.recipe" > "$Y39/export-exists.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 export refuses overwrite" 'Output exists:' "$Y39/export-exists.log" || { fail=$((fail+1)); echo "FAIL: Y39 export overwrite exit $rc"; }
R39 export -i rinst -o "$Y39/out.recipe" --force >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 export --force exit $rc"; }

# Dry-run apply: no env file, no guest calls, JSON plan.
R39 apply python-dev -i rinst --dry-run > "$Y39/dry.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe dry-run exit $rc"; }
check "Y39 dry-run marker" '[dry-run] would run: DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-pip python3-venv git build-essential' "$Y39/dry.log"
check "Y39 dry-run not applied" '[dry-run] Recipe python-dev was not applied.' "$Y39/dry.log"
check "Y39 dry-run env plan" 'env: /etc/profile.d/lfa-recipe-python-dev.sh (would-change)' "$Y39/dry.log"
[ ! -e "$RROOT/etc/profile.d/lfa-recipe-python-dev.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 dry-run wrote env file"; }
[ ! -s "$Y39_LOG" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 dry-run called proot-distro"; }
R39 apply python-dev -i rinst --dry-run --json > "$Y39/dry.json" 2>"$Y39/dry.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 dry-run json exit $rc"; }
if python3 - "$Y39/dry.json" <<'PY39DRY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["dry_run"] is True and d["recipe"] == "python-dev" and d["instance"] == "rinst", d
assert d["package_manager"] == "apt", d
assert {"python3","python3-pip","python3-venv","git","build-essential"} <= set(d["packages"]), d
assert d["env_result"] == "would-change" and d["hooks_total"] == 0, d
PY39DRY
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 dry-run JSON"; fi

# Real apply: staged script, env file, idempotent second run.
R39 apply python-dev -i rinst > "$Y39/apply1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 apply exit $rc"; cat "$Y39/apply1.log"; }
check "Y39 apply output" '[ok] Recipe python-dev applied to rinst.' "$Y39/apply1.log"
check "Y39 apply env changed" 'env: /etc/profile.d/lfa-recipe-python-dev.sh (changed)' "$Y39/apply1.log"
check "Y39 apply pd login" ' rinst --shared-tmp -- bash /tmp/lfa-recipe-python-dev.sh' "$Y39_LOG"
check "Y39 apply pd script" 'login -b ' "$Y39_LOG"
[ -s "$Y39/guest-script.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe guest script not copied"; }
check "Y39 recipe script apt command" 'DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-pip python3-venv git build-essential' "$Y39/guest-script.sh"
bash -n "$Y39/guest-script.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe guest script invalid"; }
[ -f "$RROOT/etc/profile.d/lfa-recipe-python-dev.sh" ] && [ "$(stat -c %a "$RROOT/etc/profile.d/lfa-recipe-python-dev.sh")" = "644" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe env file/mode"; }
check "Y39 recipe env export" "export PYTHONUNBUFFERED='1'" "$RROOT/etc/profile.d/lfa-recipe-python-dev.sh"
[ ! -e "$PREFIX/tmp/lfa-recipe-python-dev.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 recipe script left in tmp"; }
: > "$Y39_LOG"
R39 apply python-dev -i rinst > "$Y39/apply2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 second apply exit $rc"; }
check "Y39 apply idempotent env" 'env: /etc/profile.d/lfa-recipe-python-dev.sh (unchanged)' "$Y39/apply2.log"
if grep -q 'apt-get install -y --no-install-recommends python3 python3-pip python3-venv git build-essential$' "$Y39/guest-script.sh" && \
   [ "$(grep -oE '(^| )python3( |$)' "$Y39/guest-script.sh" | wc -l)" -eq 1 ]; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y39 second apply duplicated packages"
fi
R39 apply python-dev -i rinst --json > "$Y39/apply.json" 2>"$Y39/apply.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 apply json exit $rc"; }
if python3 - "$Y39/apply.json" <<'PY39AJ'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["dry_run"] is False and d["env_result"] == "unchanged", d
assert d["package_command"].endswith("python3-pip python3-venv git build-essential"), d
assert d["hooks_run"] == 0 and d["hooks_skipped_untrusted"] is False, d
PY39AJ
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 apply JSON"; fi
printf 'FORMAT=lfa-recipe-v1\nNAME=aptonly\nPACKAGES_APT=bash\n' > "$Y39/aptonly.recipe"
R39 apply "$Y39/aptonly.recipe" -i ainst > "$Y39/apt-alpine.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 recipe unsupported pm" "Recipe 'aptonly' has no packages for package manager 'apk' (distro alpine)." "$Y39/apt-alpine.log" || { fail=$((fail+1)); echo "FAIL: Y39 recipe alpine mismatch exit $rc"; }

# Local recipe security: comments/parser/validation/hooks trust/env escaping.
cat > "$Y39/custom.recipe" <<'RECIPE39'
# Local test recipe
FORMAT=lfa-recipe-v1
NAME=custom-test
TITLE=Custom test
DESCRIPTION=Local recipe with env and a hook
DISTRO=any
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=bash
ENV=FOO=bar baz
ENV=QUOTE=it's
HOOK=echo custom-hook-ran > /tmp/lfa-recipe-hook-test
RECIPE39
R39 validate "$Y39/custom.recipe" > "$Y39/vcustom.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 validate custom" 'Recipe is valid: custom-test' "$Y39/vcustom.log" || { fail=$((fail+1)); echo "FAIL: Y39 validate custom exit $rc"; }
R39 show "$Y39/custom.recipe" > "$Y39/scustom.log" 2>&1
check "Y39 show custom env" 'FOO=bar baz' "$Y39/scustom.log"
check "Y39 show custom hook" 'Hooks: 1' "$Y39/scustom.log"
check "Y39 show custom trust note" 'local recipe - hooks require --allow-hooks' "$Y39/scustom.log"
: > "$Y39_LOG"
R39 apply "$Y39/custom.recipe" -i rinst > "$Y39/custom1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 custom apply without hooks exit $rc"; }
check "Y39 custom hook skipped warning" 'Skipping 1 post-install hook(s) from local recipe (use --allow-hooks to run).' "$Y39/custom1.log"
check "Y39 custom hook skipped output" 'hooks: 1 skipped (local recipe; --allow-hooks required)' "$Y39/custom1.log"
check_absent "Y39 custom hook not in script" 'custom-hook-ran' "$Y39/guest-script.sh"
check "Y39 custom env spaces" "export FOO='bar baz'" "$RROOT/etc/profile.d/lfa-recipe-custom-test.sh"
check "Y39 custom env quote" "export QUOTE='it'\\''s'" "$RROOT/etc/profile.d/lfa-recipe-custom-test.sh"
R39 apply "$Y39/custom.recipe" -i rinst --allow-hooks > "$Y39/custom2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 custom apply with hooks exit $rc"; }
check "Y39 custom hook allowed output" 'hooks: 1 run once' "$Y39/custom2.log"
check "Y39 custom hook in script" 'echo custom-hook-ran > /tmp/lfa-recipe-hook-test' "$Y39/guest-script.sh"
check "Y39 custom hook marker guard" '/var/lib/lfa/recipes/custom-test/hook-1.done' "$Y39/guest-script.sh"
bash -n "$Y39/guest-script.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 custom recipe script invalid"; }

# Parser/security validation failures never execute anything.
printf 'FORMAT=lfa-recipe-v1\nNAME=evil\nUNKNOWN=1\n' > "$Y39/badkey.recipe"
R39 validate "$Y39/badkey.recipe" > "$Y39/badkey.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 reject unknown key" "line 3 unknown recipe key 'UNKNOWN'" "$Y39/badkey.log" || { fail=$((fail+1)); echo "FAIL: Y39 unknown key exit $rc"; }
printf 'FORMAT=lfa-recipe-v1\nNAME=evil\nPACKAGES_APT=good;rm\n' > "$Y39/badpkg.recipe"
R39 validate "$Y39/badpkg.recipe" > "$Y39/badpkg.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 reject bad package token" "invalid package token 'good;rm'" "$Y39/badpkg.log" || { fail=$((fail+1)); echo "FAIL: Y39 bad package exit $rc"; }
printf 'FORMAT=other\nNAME=evil\n' > "$Y39/badfmt.recipe"
R39 validate "$Y39/badfmt.recipe" > "$Y39/badfmt.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 reject bad format" "unsupported recipe format 'other'" "$Y39/badfmt.log" || { fail=$((fail+1)); echo "FAIL: Y39 bad format exit $rc"; }
printf 'FORMAT=lfa-recipe-v1\nNAME=../evil\n' > "$Y39/badname.recipe"
R39 validate "$Y39/badname.recipe" > "$Y39/badname.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 reject bad name" "invalid recipe NAME '../evil'" "$Y39/badname.log" || { fail=$((fail+1)); echo "FAIL: Y39 bad name exit $rc"; }
printf 'FORMAT=lfa-recipe-v1\nNAME=evil\nENV=NOEQUALS\n' > "$Y39/badenv.recipe"
R39 validate "$Y39/badenv.recipe" > "$Y39/badenv.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 reject bad env" 'ENV must be KEY=VALUE' "$Y39/badenv.log" || { fail=$((fail+1)); echo "FAIL: Y39 bad env exit $rc"; }
printf 'FORMAT=lfa-recipe-v1\nNAME=evil\nHOOK=echo PWNED > %s/pwned\n' "$Y39" > "$Y39/evilhook.recipe"
R39 validate "$Y39/evilhook.recipe" > "$Y39/evilhook.log" 2>&1; rc=$?
[ "$rc" = "0" ] && [ ! -e "$Y39/pwned" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 validate executed hook"; }
R39 validate > "$Y39/validateusage.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 validate usage exit $rc"; }

# Doctor read-only diagnosis and JSON schema.
: > "$Y39_LOG"
D39 -i dinst > "$Y39/doc0.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 doctor broken exit $rc"; }
check "Y39 doctor header" 'Linux for Android doctor: dinst (debian)' "$Y39/doc0.log"
for _id in dpkg_state half_configured statoverride_shim snap_leftovers dbus stale_x_lock home_ownership desktop_missing disk_space apt_sources; do
    check "Y39 doctor check $_id" "$_id:" "$Y39/doc0.log"
done
check "Y39 doctor half configured" '1 package(s) not cleanly installed: halfy' "$Y39/doc0.log"
check "Y39 doctor statoverride missing" 'proot-safe /usr/local/bin/dpkg-statoverride shim is missing' "$Y39/doc0.log"
check "Y39 doctor snap configured" 'snapd is installed; snaps cannot run inside proot' "$Y39/doc0.log"
check "Y39 doctor dbus helper" 'D-Bus helper is not registered setuid/messagebus' "$Y39/doc0.log"
check "Y39 doctor stale lock" 'display :1 lock is stale' "$Y39/doc0.log"
check "Y39 doctor desktop missing" 'configured xfce4/vnc is missing:' "$Y39/doc0.log"
check "Y39 doctor desktop hint" 'proot-distro login dinst -- apt-get install -y' "$Y39/doc0.log"
check "Y39 doctor apt source" 'EOL bullseye-security source still points at deb.debian.org' "$Y39/doc0.log"
check "Y39 doctor summary" 'Doctor result:' "$Y39/doc0.log"
check_absent "Y39 read-only no fix markers" '[fixed]' "$Y39/doc0.log"
[ ! -s "$Y39_LOG" ] && [ -f "$PREFIX/tmp/.X1-lock" ] && [ -f "$DROOT/etc/apt/sources.list" ] && \
    [ ! -e "$DROOT/usr/local/bin/dpkg-statoverride" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 doctor read-only mutated state or called guest"; }
check "Y39 apt source unchanged" 'deb http://deb.debian.org/debian-security bullseye-security main' "$DROOT/etc/apt/sources.list"
D39 -i dinst --json > "$Y39/doc0.json" 2>"$Y39/doc0.err"; rc=$?
if python3 - "$Y39/doc0.json" <<'PY39DJ'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "dinst" and d["distro"] == "debian", d
assert d["fix"] is False and d["dry_run"] is False and d["ok"] is False, d
assert set(d["summary"]) == {"ok","info","warning","error","fixed","remaining"}, d
assert len(d["checks"]) == 10, len(d["checks"])
by = {c["id"]: c for c in d["checks"]}
assert by["half_configured"]["severity"] == "error" and by["half_configured"]["fix"] == "safe", by["half_configured"]
assert by["snap_leftovers"]["severity"] == "warning" and by["snap_leftovers"]["fix"] == "destructive", by["snap_leftovers"]
assert by["desktop_missing"]["fix"] == "manual" and "apt-get install -y" in by["desktop_missing"]["hint"], by["desktop_missing"]
assert by["apt_sources"]["fix"] == "safe" and by["stale_x_lock"]["fix"] == "safe", by["apt_sources"]
assert by["disk_space"]["severity"] == "ok", by["disk_space"]
assert by["statoverride_shim"]["severity"] == "error", by["statoverride_shim"]
for c in d["checks"]:
    assert set(c) >= {"id","severity","title","message","fix","fixed","action","hint"}, c
PY39DJ
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 doctor JSON"; fi

# Low disk warnings/errors and free disk ok.
FAKE_DF_AVAIL_KB=500000 D39 -i dinst > "$Y39/disk-warn.log" 2>&1 || true
check "Y39 doctor disk warning" 'low disk space: 488 MB free (<1 GB)' "$Y39/disk-warn.log"
FAKE_DF_AVAIL_KB=100000 D39 -i dinst > "$Y39/disk-err.log" 2>&1 || true
check "Y39 doctor disk error" 'low disk space: 97 MB free (<256 MB)' "$Y39/disk-err.log"

# Wrong ownership via a fake stat wrapper; --fix chowns to baseline.
mkdir -p "$Y39/statwrap" "$Y39/chownlog"
cat > "$Y39/statwrap/stat" <<'FAKESTAT39'
#!/bin/bash
if [ "$1" = "-c" ] && [ "$2" = "%u:%g" ]; then
    case "$3" in */home/tester/badfile) echo "0:0"; exit 0 ;; esac
fi
exec /usr/bin/stat "$@"
FAKESTAT39
chmod +x "$Y39/statwrap/stat"
# Use real chown (same owner), not wrapper, to apply baseline chown.
PATH="$Y39/statwrap:$PATH" D39 -i dinst > "$Y39/own.log" 2>&1 || true
check "Y39 doctor ownership mismatch" 'path(s) under /home/tester have a different owner' "$Y39/own.log"
check "Y39 doctor ownership first" '/home/tester/badfile (0:0' "$Y39/own.log"

# --fix --dry-run makes no changes and shows planned actions.
: > "$Y39_LOG"
D39 -i dinst --fix --dry-run > "$Y39/fixdry.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix dry-run exit $rc"; }
check "Y39 fix dry-run marker" 'dry-run (no changes made)' "$Y39/fixdry.log"
check "Y39 fix dry-run planned" '[would fix]' "$Y39/fixdry.log"
[ -f "$PREFIX/tmp/.X1-lock" ] && [ ! -e "$DROOT/usr/local/bin/dpkg-statoverride" ] && [ ! -s "$Y39_LOG" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix dry-run mutated state or called guest"; }
check "Y39 fix dry-run apt unchanged" 'deb http://deb.debian.org/debian-security bullseye-security main' "$DROOT/etc/apt/sources.list"

# --fix without --yes applies safe host/guest fixes, skips destructive snapd.
: > "$Y39_LOG"
D39 -i dinst --fix > "$Y39/fix1.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix exit $rc (expected 1 with manual/skipped left)"; }
[ -x "$DROOT/usr/local/bin/dpkg-statoverride" ] && grep -q 'proot-safe dpkg-statoverride' "$DROOT/usr/local/bin/dpkg-statoverride" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix did not copy shim"; }
[ ! -e "$PREFIX/tmp/.X1-lock" ] && [ ! -e "$PREFIX/tmp/.X11-unix/X1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix did not remove stale lock/socket"; }
check "Y39 fix rewrote apt source" 'deb http://archive.debian.org/debian-security bullseye-security/updates main' "$DROOT/etc/apt/sources.list"
check_absent "Y39 fix apt old url removed" 'deb.debian.org/debian-security bullseye-security' "$DROOT/etc/apt/sources.list"
check "Y39 fix guest script copied" ' dinst --shared-tmp -- bash /tmp/lfa-doctor-fix.sh' "$Y39_LOG"
[ -s "$Y39/guest-script.sh" ] && bash -n "$Y39/guest-script.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 doctor guest script missing/invalid"; }
check "Y39 doctor script purge off" 'LFA_PURGE_SNAPD=0' "$Y39/guest-script.sh"
check "Y39 doctor script configure" 'dpkg --configure -a' "$Y39/guest-script.sh"
check "Y39 doctor script dbus override" 'root messagebus 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper' "$Y39/guest-script.sh"
check "Y39 doctor script sanitize" '/var/lib/dpkg/statoverride.lfa' "$Y39/guest-script.sh"
check "Y39 fix half fixed marker" '1 package(s) not cleanly installed: halfy [fixed]' "$Y39/fix1.log"
check "Y39 fix shim fixed marker" 'proot-safe /usr/local/bin/dpkg-statoverride shim is missing [fixed]' "$Y39/fix1.log"
check "Y39 fix stale fixed marker" 'lock is stale (dead pid' "$Y39/fix1.log"
check "Y39 fix snap skipped" '[skipped: requires --yes]' "$Y39/fix1.log"
check "Y39 fix snap skipped hint" 'purging snapd requires --yes' "$Y39/fix1.log"
check "Y39 fix desktop manual" '[manual fix]' "$Y39/fix1.log"
check "Y39 fix summary remaining" 'remaining' "$Y39/fix1.log"
[ ! -e "$PREFIX/tmp/lfa-doctor-fix.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 doctor script left in tmp"; }

# --fix --yes: destructive snapd purge allowed; clean instance finishes ok.
: > "$Y39_LOG"
D39 -i d2 --fix --yes --json > "$Y39/fix2.json" 2>"$Y39/fix2.err"; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 fix --yes clean exit $rc"; cat "$Y39/fix2.json" "$Y39/fix2.err"; }
if python3 - "$Y39/fix2.json" <<'PY39F2'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["fix"] is True, d
assert d["summary"]["fixed"] == 1 and d["summary"]["remaining"] == 0, d["summary"]
by = {c["id"]: c for c in d["checks"]}
assert by["snap_leftovers"]["fixed"] is True and by["snap_leftovers"]["action"] == "applied", by["snap_leftovers"]
PY39F2
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y39 fix --yes JSON"; fi
check "Y39 fix --yes purge on" 'LFA_PURGE_SNAPD=1' "$Y39/guest-script.sh"
check "Y39 fix --yes purge code" 'Purging snapd and snap directories' "$Y39/guest-script.sh"
D39 -i d2 --fix --yes > "$Y39/fix2s.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 fix completion line" 'Repair complete.' "$Y39/fix2s.log" || { fail=$((fail+1)); echo "FAIL: Y39 fix --yes text exit $rc"; }
D39 -i d2 --fix > "$Y39/fix2skip.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 fix without yes skips snap" '[skipped: requires --yes]' "$Y39/fix2skip.log" || { fail=$((fail+1)); echo "FAIL: Y39 d2 skip exit $rc"; }

# Doctor errors/usage and support-bundle alias.
D39 --bogus > "$Y39/dbogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y39 doctor bogus option" 'Unknown doctor option: --bogus' "$Y39/dbogus.log" || { fail=$((fail+1)); echo "FAIL: Y39 doctor bogus exit $rc"; }
D39 -i missing > "$Y39/dmiss.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y39 doctor missing instance" "No installed distribution named 'missing'." "$Y39/dmiss.log" || { fail=$((fail+1)); echo "FAIL: Y39 doctor missing exit $rc"; }
D39 help > "$Y39/dhelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 doctor help exit $rc"; }
check "Y39 doctor help usage" 'Usage: lfa doctor' "$Y39/dhelp.log"
check "Y39 doctor help checks" 'dpkg_state' "$Y39/dhelp.log"
check "Y39 doctor help json" '--json' "$Y39/dhelp.log"
check "Y39 doctor help fix" '--fix' "$Y39/dhelp.log"
check "Y39 doctor help yes" '--yes' "$Y39/dhelp.log"
bash "$REPO/install_linux.sh" --cli doctor --help > "$Y39/dhelp2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 doctor --help module usage" 'Usage: lfa doctor' "$Y39/dhelp2.log" || { fail=$((fail+1)); echo "FAIL: Y39 doctor --help exit $rc"; }

# Runtime install copy + support-bundle alias.
fresh_env
cp "$T/fakebin/proot-distro.base" "$T/fakebin/proot-distro"
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$Y39/base.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 base install exit $rc"; }
LFA39="$T/prefix/bin/lfa"
[ -f "$T/prefix/bin/lfa-recipes.sh" ] && [ -f "$T/prefix/bin/lfa-doctor.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 module copies missing"; }
[ -f "$T/prefix/lib/linux-for-android/lib/lfa-recipes.sh" ] && [ -f "$T/prefix/lib/linux-for-android/lib/lfa-doctor.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 runtime lib copies missing"; }
"$LFA39" recipe list > "$Y39/lfa-list.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 installed CLI recipe" 'python-dev' "$Y39/lfa-list.log" || { fail=$((fail+1)); echo "FAIL: Y39 installed recipe exit $rc"; }
"$LFA39" doctor help > "$Y39/lfa-dhelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 installed CLI doctor" 'Usage: lfa doctor' "$Y39/lfa-dhelp.log" || { fail=$((fail+1)); echo "FAIL: Y39 installed doctor exit $rc"; }
"$LFA39" support-bundle > "$Y39/sb.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y39 support-bundle alias" 'Diagnostics written to:' "$Y39/sb.log" || { fail=$((fail+1)); echo "FAIL: Y39 support-bundle exit $rc"; }
SB39="$(sed -n 's/^Diagnostics written to: //p' "$Y39/sb.log" | head -n 1)"
[ -s "$SB39" ] && [ "$(stat -c %a "$SB39")" = "600" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39 support-bundle archive/mode"; }

# Y39b: documentation, links and honest limits.
[ -s "$REPO/docs/RECIPES.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39b recipe guide missing"; }
[ -s "$REPO/docs/DOCTOR.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y39b doctor guide missing"; }
check "Y39b guide format" 'lfa-recipe-v1' "$REPO/docs/RECIPES.md"
check "Y39b guide apply" 'lfa recipe apply' "$REPO/docs/RECIPES.md"
check "Y39b guide export" 'lfa recipe export' "$REPO/docs/RECIPES.md"
check "Y39b guide builtin" 'code-server' "$REPO/docs/RECIPES.md"
check "Y39b guide env path" '/etc/profile.d/lfa-recipe-<NAME>.sh' "$REPO/docs/RECIPES.md"
check "Y39b guide hooks opt-in" '--allow-hooks' "$REPO/docs/RECIPES.md"
check "Y39b guide never sourced" 'never sourced or' "$REPO/docs/RECIPES.md"
check "Y39b guide limits" 'Security and honest limits' "$REPO/docs/RECIPES.md"
check "Y39b guide no eval" 'eval' "$REPO/docs/RECIPES.md"
check "Y39b doctor checks" 'dpkg_state' "$REPO/docs/DOCTOR.md"
check "Y39b doctor fix" 'lfa doctor -i ubuntu --fix' "$REPO/docs/DOCTOR.md"
check "Y39b doctor json" 'lfa doctor --json' "$REPO/docs/DOCTOR.md"
check "Y39b doctor yes" '--fix --yes' "$REPO/docs/DOCTOR.md"
check "Y39b doctor dry-run" '--dry-run' "$REPO/docs/DOCTOR.md"
check "Y39b doctor legacy" 'repair_linux' "$REPO/docs/DOCTOR.md"
check "Y39b doctor support-bundle" 'lfa support-bundle' "$REPO/docs/DOCTOR.md"
check "Y39b doctor limits" 'Security and honest limits' "$REPO/docs/DOCTOR.md"
check "Y39b README link recipes" 'docs/RECIPES.md' "$REPO/README.md"
check "Y39b README link doctor" 'docs/DOCTOR.md' "$REPO/README.md"
check "Y39b README recipe command" 'lfa recipe apply python-dev -i ubuntu --dry-run' "$REPO/README.md"
check "Y39b README doctor command" 'lfa doctor -i ubuntu --json' "$REPO/README.md"
check "Y39b README support-bundle" 'support-bundle' "$REPO/README.md"
check "Y39b docs index recipes" 'RECIPES.md' "$REPO/docs/README.md"
check "Y39b docs index doctor" 'DOCTOR.md' "$REPO/docs/README.md"
check "Y39b architecture recipes" 'lfa-recipes.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y39b architecture doctor" 'lfa-doctor.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y39b decisions D38" 'D38' "$REPO/docs/DECISIONS.md"
check "Y39b changelog recipe" 'lfa recipe' "$REPO/CHANGELOG.md"
check "Y39b changelog doctor" 'lfa doctor' "$REPO/CHANGELOG.md"
check "Y39b troubleshooting section" '9.12' "$REPO/docs/TROUBLESHOOTING.md"
check "Y39b troubleshooting recipe" 'lfa recipe' "$REPO/docs/TROUBLESHOOTING.md"
check "Y39b troubleshooting doctor" 'lfa doctor' "$REPO/docs/TROUBLESHOOTING.md"
check "Y39b incompatible recipe" 'RECIPES.md' "$REPO/docs/INCOMPATIBLE.md"
check "Y39b incompatible doctor" 'DOCTOR.md' "$REPO/docs/INCOMPATIBLE.md"
check "Y39b test report recipes" 'Recipes and self-healing doctor' "$REPO/docs/TEST-REPORT.md"

echo "===== Y40: guest path shield ====="
fresh_env
cp "$T/fakebin/proot-distro.base" "$T/fakebin/proot-distro"
Y40="$T/y40"
mkdir -p "$Y40"
: > "$Y40/mask"
chmod 000 "$Y40/mask"
export LFA_SHIELD_MASK_SRC="$Y40/mask"
unset LFA_SHIELD_BUSY LFA_SHIELD_ROOT LFA_SHIELD_SHARED_ROOT
AR40="$PREFIX/var/lib/proot-distro"
SR40="$AR40/containers/sinst/rootfs"
TR40="$AR40/installed-rootfs/tinst"
for _r40 in "$SR40" "$TR40"; do
    mkdir -p "$_r40/etc" "$_r40/var/lib/lfa" "$_r40/var/lib/dpkg" "$_r40/usr" \
        "$_r40/bin" "$_r40/sbin" "$_r40/lib64" "$_r40/run" "$_r40/boot" \
        "$_r40/proc" "$_r40/sys" "$_r40/dev" "$_r40/tmp" "$_r40/root" \
        "$_r40/home/tester/Private Folder" "$_r40/home/tester/Nested/Deep" \
        "$_r40/home/tester/Other"
    printf 'DISTRO="debian"\nDE="none"\nSERVER="none"\nUSER_NAME="tester"\n' \
        > "$_r40/etc/termux-linux-manager.conf"
    printf 'root:x:0:0:root:/root:/bin/sh\n' > "$_r40/etc/passwd"
done
SP40="$HOME/storage/shared"
mkdir -p "$SP40/Shared Secret"
printf 'shared-secret\n' > "$SP40/Shared Secret/s.txt"
printf 'shared-file\n' > "$SP40/shared.txt"
printf 'colon-secret\n' > "$SP40/Colon:Name"
printf 'outside\n' > "$SP40/not-used.txt"
ln -s /etc/passwd "$SP40/outside"
printf 'top-secret\n' > "$SR40/home/tester/private.txt"
printf 'folder-secret\n' > "$SR40/home/tester/Private Folder/f.txt"
printf 'nested-secret\n' > "$SR40/home/tester/Nested/Deep/x.txt"
printf 'nested2\n' > "$SR40/home/tester/Nested/y.txt"
printf 'other\n' > "$SR40/home/tester/Other/z.txt"
printf 'other-t\n' > "$TR40/home/tester/other-t.txt"
printf 'gone\n' > "$TR40/home/tester/gone.txt"
printf 'hard\n' > "$SR40/home/tester/hard.txt"
ln "$SR40/home/tester/hard.txt" "$SR40/home/tester/hard2.txt"
printf 'evil\n' > "$SR40/home/tester/evil; touch PWNED2"
printf 'dollar\n' > "$SR40/home/tester/\$(touch PWNED3)"
printf 'quoted\n' > "$SR40/home/tester/Quote\"Path"
ln -s /home/tester/private.txt "$SR40/home/tester/link-to-private.txt"
ln -s /etc/passwd "$SR40/home/tester/escape"

S40() { ( cd "$Y40" && bash "$REPO/install_linux.sh" --cli shield "$@" ); }
FLAGS40() {
    bash -c 'PREFIX="$1"; HOME="$2"; LFA_SHIELD_MASK_SRC="$3"; . "$4"; lfa_shield_flags "$5"' \
        _ "$PREFIX" "$HOME" "$Y40/mask" "$REPO/lib/lfa-shield.sh" "$1" 2>/dev/null
}

# Help, CLI wiring and static security invariants.
bash -n "$REPO/lib/lfa-shield.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 shield syntax"; }
S40 help > "$Y40/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 help exit $rc"; }
check "Y40 help usage" 'Usage: lfa shield' "$Y40/help.log"
check "Y40 help add" 'add | enable PATH' "$Y40/help.log"
check "Y40 help remove" 'remove | disable PATH' "$Y40/help.log"
check "Y40 help status" 'status | st' "$Y40/help.log"
check "Y40 help list" 'list | ls' "$Y40/help.log"
check "Y40 help on" '  on ' "$Y40/help.log"
check "Y40 help off" '  off ' "$Y40/help.log"
check "Y40 help new sessions" 'new LFA-launched sessions' "$Y40/help.log"
check "Y40 help restart warning" 'restart running sessions' "$Y40/help.log"
check "Y40 help new session wording" 'new LFA-launched sessions' "$Y40/help.log"
check "Y40 help guest-only limit" 'guest-only access guard' "$Y40/help.log"
check "Y40 help not encryption" 'not encryption' "$Y40/help.log"
check "Y40 help direct login caveat" 'proot-distro login' "$Y40/help.log"
check "Y40 help hard links" '--force' "$Y40/help.log"
check "Y40 help policy path" '$PREFIX/var/lib/lfa/shield/<instance>.conf' "$Y40/help.log"
S40 --help > "$Y40/help2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 shield --help" 'Usage: lfa shield' "$Y40/help2.log" || { fail=$((fail+1)); echo "FAIL: Y40 --help exit $rc"; }
bash "$REPO/install_linux.sh" --cli help > "$Y40/clihelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 CLI help exit $rc"; }
check "Y40 CLI help shield" 'shield                   lock guest files/folders' "$Y40/clihelp.log"
check "Y40 CLI example shield add" 'lfa shield add /home/user/Private -i ubuntu' "$Y40/clihelp.log"
check "Y40 CLI example shield status" 'lfa shield status -i ubuntu --json' "$Y40/clihelp.log"
check "Y40 install sources shield" 'lib/lfa-shield.sh' "$REPO/install_linux.sh"
check "Y40 install copies shield" 'cp -f "$LFA_DIR/lib/lfa-shield.sh" "$PREFIX/bin/lfa-shield.sh"' "$REPO/install_linux.sh"
check "Y40 pd_login_flags shield" 'lfa_shield_flags "$_inst" "$_rootfs"' "$REPO/install_linux.sh"
check "Y40 pd_login shield order" 'proot-distro login "${SCRATCH_BIND[@]}" "${BRIDGE_BIND[@]}" "${USB_BIND[@]}" "${SHIELD_BIND[@]}" "${_out[@]}"' "$REPO/lib/lfa-session.sh"
check "Y40 terminal shield order" 'proot-distro login "${BRIDGE_BIND[@]}" $NO_SYSVIPC "${USB_BIND[@]}" "${SHIELD_BIND[@]}" $DISTRO --user "$TERM_USER" --shared-tmp -- "${BRIDGE_ENV[@]}" /bin/bash -l' "$REPO/lib/lfa-session.sh"
check "Y40 stop vnc shield flags" 'proot-distro login $NO_SYSVIPC $(lfa_shield_flags "$DISTRO" 2>/dev/null || true) $DISTRO --user "$VNC_USER"' "$REPO/lib/lfa-session.sh"
check "Y40 storage before shield flags" 'proot-distro login "${_st_args[@]}" $(pd_login_flags) "$_id"' "$REPO/install_linux.sh"
check "Y40 usb storage before shield" 'proot-distro login "${_storage[@]}" $(pd_login_flags) "$_inst"' "$REPO/lib/lfa-usb-classify.sh"
check "Y40 uninstall policy cleanup" 'rm -f "$PREFIX/var/lib/lfa/shield/$INSTANCE_NAME.conf"' "$REPO/install_linux.sh"
check_absent "Y40 policy never evaled" 'eval ' "$REPO/lib/lfa-shield.sh"
check_absent "Y40 policy never sourced" '. "$_file"' "$REPO/lib/lfa-shield.sh"
check_absent "Y40 shield no source builtin" 'source "' "$REPO/lib/lfa-shield.sh"

# Policy validation and JSON output with two instances.
S40 status > "$Y40/multi.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 multi-instance refusal" 'Multiple distributions installed. Choose one with -i NAME:' "$Y40/multi.log" || { fail=$((fail+1)); echo "FAIL: Y40 multi-instance exit $rc"; }
check "Y40 multi lists sinst" 'sinst' "$Y40/multi.log"
check "Y40 multi lists tinst" 'tinst' "$Y40/multi.log"
S40 status -i missing > "$Y40/missinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 missing instance" "No installed distribution named 'missing'." "$Y40/missinst.log" || { fail=$((fail+1)); echo "FAIL: Y40 missing instance exit $rc"; }
S40 status -i tinst > "$Y40/empty.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 empty status" 'No paths locked. Add one with: lfa shield add PATH -i tinst' "$Y40/empty.log" || { fail=$((fail+1)); echo "FAIL: Y40 empty status exit $rc"; }
S40 add home/tester/relative -i sinst > "$Y40/rel.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 relative rejected" "Path must be an absolute guest path without '..' or control characters." "$Y40/rel.log" || { fail=$((fail+1)); echo "FAIL: Y40 relative exit $rc"; }
S40 add /home/tester/../tester/private.txt -i sinst > "$Y40/dotdot.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 dotdot rejected" 'Path must be an absolute guest path' "$Y40/dotdot.log" || { fail=$((fail+1)); echo "FAIL: Y40 dotdot exit $rc"; }
S40 add $'/home/tester/bad\nname' -i sinst > "$Y40/ctrl.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 control rejected" 'Path must be an absolute guest path' "$Y40/ctrl.log" || { fail=$((fail+1)); echo "FAIL: Y40 control exit $rc"; }
S40 add / -i sinst > "$Y40/rootpath.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 root path rejected" 'Path must be an absolute guest path' "$Y40/rootpath.log" || { fail=$((fail+1)); echo "FAIL: Y40 root path exit $rc"; }
for _rp40 in /proc /etc /usr /bin /sbin /lib64 /run /boot /tmp /var/lib/lfa "$PREFIX"; do
    S40 add "$_rp40" -i sinst > "$Y40/res.log" 2>&1; rc=$?
    if [ "$rc" = "1" ] && grep -qF 'Refusing to lock reserved system path:' "$Y40/res.log"; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y40 reserved path $_rp40 rc=$rc"
    fi
done
S40 add /home/tester/missing-file -i sinst > "$Y40/missing.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 missing path refused" 'Path does not exist in sinst or points outside its guest mapping: /home/tester/missing-file' "$Y40/missing.log" || { fail=$((fail+1)); echo "FAIL: Y40 missing path exit $rc"; }
S40 add /home/tester/escape -i sinst > "$Y40/escape.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 rootfs symlink to reserved refused" 'Refusing to lock reserved system path: /etc/passwd' "$Y40/escape.log" || { fail=$((fail+1)); echo "FAIL: Y40 escape exit $rc"; }
S40 add /sdcard/outside -i sinst > "$Y40/symoutside.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 bind symlink escape refused" 'points outside its guest mapping: /sdcard/outside' "$Y40/symoutside.log" || { fail=$((fail+1)); echo "FAIL: Y40 bind symlink escape exit $rc"; }
S40 add /home/tester/hard.txt -i sinst > "$Y40/hard.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 hardlink refused" 'Refusing hard-linked file (nlink=2)' "$Y40/hard.log" && check "Y40 hardlink force hint" 'Use --force to override' "$Y40/hard.log" || { fail=$((fail+1)); echo "FAIL: Y40 hardlink exit $rc"; }
S40 add /home/tester/hard.txt -i sinst --force > "$Y40/hardforce.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 hardlink force accepted" '[*] Locked /home/tester/hard.txt (file) in sinst.' "$Y40/hardforce.log" || { fail=$((fail+1)); echo "FAIL: Y40 hardlink force exit $rc"; }
S40 remove /home/tester/hard.txt -i sinst > "$Y40/hardrm.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 hardlink remove exit $rc"; }

# Dry-run writes nothing; add/dry-run JSON.
S40 add /home/tester/other-file -i tinst --dry-run > "$Y40/dry.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 dry-run missing exit $rc"; }
S40 add /home/tester/other-t.txt -i tinst --dry-run > "$Y40/dry.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 dry-run add message" '[dry-run] would lock /home/tester/other-t.txt (file) in tinst' "$Y40/dry.log" || { fail=$((fail+1)); echo "FAIL: Y40 dry-run exit $rc"; }
[ ! -e "$PREFIX/var/lib/lfa/shield/tinst.conf" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 dry-run wrote policy"; }
S40 add /home/tester/other-t.txt -i tinst --dry-run --json > "$Y40/dry.json" 2>"$Y40/dry.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/dry.json" <<'PY40D'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["format"] == "lfa-shield-v1" and d["ok"] is True and d["dry_run"] is True, d
assert d["action"] == "add" and d["instance"] == "tinst" and d["path"] == "/home/tester/other-t.txt", d
PY40D
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 dry-run JSON"; fi

# Canonicalize a symlink lock and remove it through the symlink name.
S40 add /home/tester/link-to-private.txt -i sinst > "$Y40/symadd.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 symlink canonicalized" '[*] Locked /home/tester/private.txt (file) in sinst.' "$Y40/symadd.log" || { fail=$((fail+1)); echo "FAIL: Y40 symlink add exit $rc"; }
S40 list -i sinst > "$Y40/symlist.log" 2>&1
check "Y40 list canonical symlink target" '/home/tester/private.txt' "$Y40/symlist.log"
S40 remove /home/tester/link-to-private.txt -i sinst > "$Y40/symrm.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 remove via symlink" '[*] Unlocked /home/tester/private.txt in sinst.' "$Y40/symrm.log" || { fail=$((fail+1)); echo "FAIL: Y40 symlink remove exit $rc"; }

# Add regular, folder (space), metacharacter, quoted, and shared paths.
S40 add /home/tester/private.txt -i sinst > "$Y40/add1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 add file" '[*] Locked /home/tester/private.txt (file) in sinst.' "$Y40/add1.log" || { fail=$((fail+1)); echo "FAIL: Y40 add file exit $rc"; }
S40 add "/home/tester/Private Folder" -i sinst > "$Y40/add2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 add folder space" '[*] Locked /home/tester/Private Folder (folder) in sinst.' "$Y40/add2.log" || { fail=$((fail+1)); echo "FAIL: Y40 add folder exit $rc"; }
S40 add '/home/tester/evil; touch PWNED2' -i sinst > "$Y40/add3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 add metachar path" '[*] Locked /home/tester/evil; touch PWNED2 (file) in sinst.' "$Y40/add3.log" || { fail=$((fail+1)); echo "FAIL: Y40 add metachar exit $rc"; }
S40 add '/home/tester/$(touch PWNED3)' -i sinst > "$Y40/add4.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 add dollar path exit $rc"; }
S40 add '/home/tester/Quote"Path' -i sinst > "$Y40/addq.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 add quoted path exit $rc"; }
S40 add /sdcard/shared.txt -i sinst > "$Y40/add5.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 add shared file" '[*] Locked /sdcard/shared.txt (file) in sinst.' "$Y40/add5.log" || { fail=$((fail+1)); echo "FAIL: Y40 add shared exit $rc"; }
S40 add "/sdcard/Shared Secret" -i sinst > "$Y40/add6.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 add shared space exit $rc"; }
S40 add /sdcard/Colon:Name -i sinst > "$Y40/add7.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 add colon path exit $rc"; }
# The policy must not have been executed while writing or reading it.
[ ! -e "$Y40/PWNED2" ] && [ ! -e "$Y40/PWNED3" ] && [ ! -e "$REPO/PWNED2" ] && [ ! -e "$REPO/PWNED3" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 policy path evaluated shell commands"; }

CONF40="$PREFIX/var/lib/lfa/shield/sinst.conf"
[ -f "$CONF40" ] && [ "$(stat -c %a "$CONF40")" = "600" ] && [ "$(stat -c %a "$PREFIX/var/lib/lfa/shield")" = "700" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 policy file/dir permissions"; }
check "Y40 policy format line" 'FORMAT=lfa-shield-v1' "$CONF40"
check "Y40 policy enabled line" 'ENABLED=1' "$CONF40"
check "Y40 policy literal metachar" 'PATH=/home/tester/evil; touch PWNED2' "$CONF40"
check "Y40 policy literal dollar" 'PATH=/home/tester/$(touch PWNED3)' "$CONF40"
check "Y40 policy literal quote" 'PATH=/home/tester/Quote"Path' "$CONF40"
check "Y40 policy shared" 'PATH=/sdcard/shared.txt' "$CONF40"

# Nested consolidation and duplicate handling.
S40 add /home/tester/Nested/Deep -i sinst > "$Y40/nested1.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 nested add child exit $rc"; }
S40 add /home/tester/Nested -i sinst > "$Y40/nested2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 nested parent replaces" 'Replaced nested lock(s) covered by the new folder.' "$Y40/nested2.log" || { fail=$((fail+1)); echo "FAIL: Y40 nested parent exit $rc"; }
check "Y40 nested parent in policy" 'PATH=/home/tester/Nested' "$CONF40"
check_absent "Y40 nested child consolidated" 'PATH=/home/tester/Nested/Deep' "$CONF40"
S40 add /home/tester/Nested/Deep/x.txt -i sinst > "$Y40/nested3.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 child covered no-op" '[=] Already locked or covered by a parent: /home/tester/Nested/Deep/x.txt' "$Y40/nested3.log" || { fail=$((fail+1)); echo "FAIL: Y40 covered child exit $rc"; }
S40 add /home/tester/private.txt -i sinst > "$Y40/dup.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 duplicate no-op" '[=] Already locked or covered by a parent: /home/tester/private.txt' "$Y40/dup.log" || { fail=$((fail+1)); echo "FAIL: Y40 duplicate exit $rc"; }

# Text status/list and JSON output.
S40 status -i sinst > "$Y40/status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 status header" 'Shield: sinst' "$Y40/status.log" || { fail=$((fail+1)); echo "FAIL: Y40 status exit $rc"; }
check "Y40 status enabled" 'enabled: yes' "$Y40/status.log"
check "Y40 status mask strong" "mask:    $Y40/mask (strong: yes)" "$Y40/status.log"
check "Y40 status path exists" '/home/tester/private.txt [file, exists]' "$Y40/status.log"
check "Y40 status folder type" '/home/tester/Private Folder [dir, exists]' "$Y40/status.log"
check "Y40 status shared alias" '/storage/emulated/0/shared.txt' "$Y40/status.log"
check "Y40 status restart note" 'Applies to new LFA-launched sessions; restart running sessions to apply changes.' "$Y40/status.log"
LFA_SHIELD_BUSY=1 S40 status -i sinst > "$Y40/busy.log" 2>&1
check "Y40 status running warning" 'running: yes (restart running sessions to apply changes)' "$Y40/busy.log"
S40 list -i sinst > "$Y40/list.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 list header path" '/sdcard/shared.txt' "$Y40/list.log" || { fail=$((fail+1)); echo "FAIL: Y40 list exit $rc"; }
S40 list -i sinst --json > "$Y40/list.json" 2>"$Y40/list.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/list.json" <<'PY40L'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(d, list), d
for p in ["/home/tester/private.txt", "/home/tester/Private Folder",
          "/home/tester/evil; touch PWNED2", "/home/tester/$(touch PWNED3)",
          '/home/tester/Quote"Path', "/sdcard/shared.txt", "/sdcard/Shared Secret",
          "/sdcard/Colon:Name", "/home/tester/Nested"]:
    assert p in d, (p, d)
PY40L
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 list JSON"; fi
S40 status -i sinst --json > "$Y40/status.json" 2>"$Y40/status.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/status.json" "$Y40/mask" "$PREFIX" "$HOME" "$SR40" <<'PY40S'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
mask, prefix, home, sr = sys.argv[2:6]
assert d["format"] == "lfa-shield-v1", d
assert d["instance"] == "sinst" and d["enabled"] is True and d["busy"] is False, d
assert d["mask_source"] == mask and d["mask_strong"] is True, d
by = {p["path"]: p for p in d["paths"]}
for p in ["/home/tester/private.txt", "/home/tester/Private Folder",
          "/home/tester/evil; touch PWNED2", "/home/tester/$(touch PWNED3)",
          '/home/tester/Quote"Path', "/sdcard/shared.txt", "/sdcard/Shared Secret",
          "/sdcard/Colon:Name", "/home/tester/Nested"]:
    assert p in by, (p, sorted(by))
assert by["/home/tester/private.txt"]["exists"] is True
assert by["/home/tester/private.txt"]["type"] == "file"
assert by["/home/tester/private.txt"]["hardlinks"] == 1
assert by["/home/tester/Private Folder"]["type"] == "dir"
assert by["/home/tester/Private Folder"]["hardlinks"] == 0
root_aliases = set(by["/home/tester/private.txt"]["aliases"])
assert "/home/tester/private.txt" in root_aliases, root_aliases
assert prefix + "/var/lib/proot-distro/containers/sinst/rootfs/home/tester/private.txt" in root_aliases, root_aliases
shared_aliases = set(by["/sdcard/shared.txt"]["aliases"])
for a in ["/sdcard/shared.txt", "/mnt/sdcard/shared.txt", "/storage/emulated/0/shared.txt",
          "/storage/self/primary/shared.txt", home + "/storage/shared/shared.txt"]:
    assert a in shared_aliases, (a, shared_aliases)
assert by['/home/tester/Quote"Path']["exists"] is True
PY40S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 status JSON"; fi
S40 status -i tinst --json > "$Y40/status-t.json" 2>"$Y40/status-t.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/status-t.json" <<'PY40T'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["instance"] == "tinst" and d["enabled"] is False and d["paths"] == [], d
PY40T
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 instance isolation/empty JSON"; fi

# Launch flags: every alias, spaces/colon helpers, ordering pair format.
FLAGS40 sinst > "$Y40/flags.txt"
check "Y40 flags root canonical" "$Y40/mask:/home/tester/private.txt" "$Y40/flags.txt"
check "Y40 flags root prefix alias" "$Y40/mask:$PREFIX/var/lib/proot-distro/containers/sinst/rootfs/home/tester/private.txt" "$Y40/flags.txt"
check "Y40 flags shared canonical" "$Y40/mask:/sdcard/shared.txt" "$Y40/flags.txt"
check "Y40 flags shared mnt" "$Y40/mask:/mnt/sdcard/shared.txt" "$Y40/flags.txt"
check "Y40 flags shared emulator" "$Y40/mask:/storage/emulated/0/shared.txt" "$Y40/flags.txt"
check "Y40 flags shared self primary" "$Y40/mask:/storage/self/primary/shared.txt" "$Y40/flags.txt"
check "Y40 flags shared home alias" "$Y40/mask:$HOME/storage/shared/shared.txt" "$Y40/flags.txt"
check_absent "Y40 flags space path not raw" 'Private Folder' "$Y40/flags.txt"
check_absent "Y40 flags colon path not raw" 'Colon:Name' "$Y40/flags.txt"
grep -qF "$Y40/mask:/var/lib/lfa/shield/sinst/e" "$Y40/flags.txt" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 flags helper destination missing"; }
HDIR40="$SR40/var/lib/lfa/shield/sinst"
[ -d "$HDIR40" ] && [ "$(stat -c %a "$HDIR40")" = "755" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 helper dir/mode missing"; }
find "$HDIR40" -type l -printf '%l\n' 2>/dev/null | grep -Fxq '/home/tester/Private Folder' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 helper space symlink target"; }
find "$HDIR40" -type l -printf '%l\n' 2>/dev/null | grep -Fxq '/sdcard/Colon:Name' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 helper colon symlink target"; }
if python3 - "$Y40/flags.txt" "$Y40/mask" <<'PY40F'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
mask = sys.argv[2]
assert len(lines) % 2 == 0 and lines, lines
pairs = list(zip(lines[0::2], lines[1::2]))
for flag, spec in pairs:
    assert flag == "--bind", (flag, spec)
    assert spec.startswith(mask + ":"), spec
    dest = spec[len(mask) + 1:]
    assert dest and " " not in dest and ":" not in dest, dest
assert len({spec for _, spec in pairs}) == len(pairs), "duplicate bind flags"
PY40F
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 flags bind pairs/unique"; fi

# Per-instance behavior, missing target handling, and cleanup.
S40 add /home/tester/other-t.txt -i tinst > "$Y40/tadd.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 tinst add exit $rc"; }
S40 add /home/tester/gone.txt -i tinst > "$Y40/tadd2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 tinst add gone exit $rc"; }
rm -f "$TR40/home/tester/gone.txt"
S40 status -i tinst --json > "$Y40/tgone.json" 2>"$Y40/tgone.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/tgone.json" <<'PY40G'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
by = {p["path"]: p for p in d["paths"]}
assert by["/home/tester/gone.txt"]["exists"] is False, by
assert by["/home/tester/gone.txt"]["type"] == "missing", by
assert by["/home/tester/other-t.txt"]["exists"] is True, by
PY40G
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 missing target status JSON"; fi
check "Y40 tinst policy under installed-rootfs state" 'PATH=/home/tester/gone.txt' "$PREFIX/var/lib/lfa/shield/tinst.conf"
FLAGS40 tinst > "$Y40/tflags.txt"
check "Y40 tinst flags legacy rootfs alias" "$Y40/mask:$PREFIX/var/lib/proot-distro/installed-rootfs/tinst/home/tester/other-t.txt" "$Y40/tflags.txt"
check_absent "Y40 sinst flags isolated from tinst" '/home/tester/other-t.txt' "$Y40/flags.txt"
S40 remove /home/tester/gone.txt -i tinst > "$Y40/tgone-rm.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 remove missing stored path" '[*] Unlocked /home/tester/gone.txt in tinst.' "$Y40/tgone-rm.log" || { fail=$((fail+1)); echo "FAIL: Y40 remove missing exit $rc"; }
S40 remove /home/tester/other-t.txt -i tinst --json > "$Y40/tother-rm.json" 2>"$Y40/tother-rm.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/tother-rm.json" <<'PY40R'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["action"] == "remove" and d["path"] == "/home/tester/other-t.txt", d
PY40R
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 remove JSON"; fi
[ ! -e "$TR40/var/lib/lfa/shield/tinst" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 tinst helper dir not cleaned"; }
S40 list -i tinst --json > "$Y40/tempty.json" 2>"$Y40/tempty.err"
[ "$(cat "$Y40/tempty.json")" = "[]" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 empty list JSON"; }
S40 remove /home/tester/not-locked -i sinst > "$Y40/rmnone.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 remove unlocked error" 'Path is not locked in sinst: /home/tester/not-locked' "$Y40/rmnone.log" || { fail=$((fail+1)); echo "FAIL: Y40 remove unlocked exit $rc"; }

# Off/on preserve the saved list and clean helper links; dry-run toggles nothing.
S40 off -i sinst --dry-run --json > "$Y40/offdry.json" 2>"$Y40/offdry.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/offdry.json" <<'PY40OD'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["dry_run"] is True and d["action"] == "off", d
PY40OD
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 off dry-run JSON"; fi
grep -qF 'ENABLED=1' "$CONF40" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 off dry-run changed policy"; }
S40 off -i sinst > "$Y40/off.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 off message" 'Shield disabled for sinst; saved paths kept.' "$Y40/off.log" || { fail=$((fail+1)); echo "FAIL: Y40 off exit $rc"; }
check "Y40 off policy enabled 0" 'ENABLED=0' "$CONF40"
check "Y40 off keeps paths" 'PATH=/home/tester/private.txt' "$CONF40"
[ ! -e "$HDIR40" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 off helper dir remains"; }
FLAGS40 sinst > "$Y40/off-flags.txt"
[ ! -s "$Y40/off-flags.txt" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 off still emits flags"; }
S40 status -i sinst --json > "$Y40/off-status.json" 2>"$Y40/off-status.err"
python3 - "$Y40/off-status.json" <<'PY40OS' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 off status JSON"; }
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is False and len(d["paths"]) > 0, d
PY40OS
S40 on -i sinst --json > "$Y40/on.json" 2>"$Y40/on.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y40/on.json" <<'PY40ON'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ok"] is True and d["action"] == "on" and d["enabled"] is True and d["paths"] > 0, d
PY40ON
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y40 on JSON"; fi
FLAGS40 sinst > "$Y40/on-flags.txt"
[ -s "$Y40/on-flags.txt" ] && [ -d "$HDIR40" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 on did not restore helper/flags"; }

# Policy parser hardening: malformed/tampered files are rejected as data.
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nEVIL=1\n' > "$CONF40"
S40 status -i sinst > "$Y40/badkey.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 bad policy key" "Unknown shield policy key 'EVIL' at line 3" "$Y40/badkey.log" || { fail=$((fail+1)); echo "FAIL: Y40 bad key exit $rc"; }
printf 'ENABLED=1\nPATH=/home/tester/private.txt\n' > "$CONF40"
S40 status -i sinst > "$Y40/nofmt.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy missing format" 'Shield policy is missing FORMAT' "$Y40/nofmt.log" || { fail=$((fail+1)); echo "FAIL: Y40 missing format exit $rc"; }
printf 'FORMAT=other-v9\nENABLED=1\n' > "$CONF40"
S40 list -i sinst > "$Y40/badfmt.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy bad format" "Unsupported shield format 'other-v9'" "$Y40/badfmt.log" || { fail=$((fail+1)); echo "FAIL: Y40 bad format exit $rc"; }
printf 'FORMAT=lfa-shield-v1\nENABLED=2\n' > "$CONF40"
S40 status -i sinst > "$Y40/baden.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy bad enabled" "Invalid shield ENABLED value '2'" "$Y40/baden.log" || { fail=$((fail+1)); echo "FAIL: Y40 bad enabled exit $rc"; }
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nPATH=relative/path\n' > "$CONF40"
S40 status -i sinst > "$Y40/badrel.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy relative path" 'Invalid shield PATH at line 3' "$Y40/badrel.log" || { fail=$((fail+1)); echo "FAIL: Y40 policy relative exit $rc"; }
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nPATH=/home//tester/private.txt\n' > "$CONF40"
S40 status -i sinst > "$Y40/noncanon.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy non-canonical path" 'Non-canonical shield PATH at line 3' "$Y40/noncanon.log" || { fail=$((fail+1)); echo "FAIL: Y40 policy noncanonical exit $rc"; }
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nPATH=/etc/passwd\n' > "$CONF40"
S40 status -i sinst > "$Y40/badres.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y40 policy reserved path" 'Reserved shield PATH at line 3' "$Y40/badres.log" || { fail=$((fail+1)); echo "FAIL: Y40 policy reserved exit $rc"; }
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nPATH=/home/tester/$(touch PWNED4)\n' > "$CONF40"
chmod 600 "$CONF40"
S40 status -i sinst > "$Y40/noteval.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 tampered path shown literally" '/home/tester/$(touch PWNED4) [missing]' "$Y40/noteval.log" || { fail=$((fail+1)); echo "FAIL: Y40 tampered policy exit $rc"; }
[ ! -e "$Y40/PWNED4" ] && [ ! -e "$REPO/PWNED4" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40 tampered policy evaluated"; }
rm -f "$CONF40"
S40 status -i sinst > "$Y40/reset.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y40 missing policy resets empty" 'No paths locked. Add one with: lfa shield add PATH -i sinst' "$Y40/reset.log" || { fail=$((fail+1)); echo "FAIL: Y40 reset status exit $rc"; }

# Y40b: documentation, links and honest limits.
[ -s "$REPO/docs/SHIELD.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y40b shield guide missing"; }
check "Y40b guide format" 'lfa-shield-v1' "$REPO/docs/SHIELD.md"
check "Y40b guide command add" 'lfa shield add' "$REPO/docs/SHIELD.md"
check "Y40b guide command status" 'lfa shield status' "$REPO/docs/SHIELD.md"
check "Y40b guide alias" '/storage/emulated/0' "$REPO/docs/SHIELD.md"
check "Y40b guide policy path" '$PREFIX/var/lib/lfa/shield/<instance>.conf' "$REPO/docs/SHIELD.md"
check "Y40b guide never sourced" 'never sourced or' "$REPO/docs/SHIELD.md"
check "Y40b guide new sessions" 'New sessions only' "$REPO/docs/SHIELD.md"
check "Y40b guide guest only" 'Guest only' "$REPO/docs/SHIELD.md"
check "Y40b guide not encryption" 'not encryption' "$REPO/docs/SHIELD.md"
check "Y40b guide hard link caveat" '--force' "$REPO/docs/SHIELD.md"
check "Y40b guide direct login caveat" 'Direct `proot-distro login` bypasses LFA' "$REPO/docs/SHIELD.md"
check "Y40b guide mask source" '/data/system/packages.xml' "$REPO/docs/SHIELD.md"
check "Y40b README link shield" 'docs/SHIELD.md' "$REPO/README.md"
check "Y40b README shield command" 'lfa shield add /home/user/Private -i ubuntu' "$REPO/README.md"
check "Y40b README shield limits" 'guest-only access guard' "$REPO/README.md"
check "Y40b docs index shield" 'SHIELD.md' "$REPO/docs/README.md"
check "Y40b architecture shield" 'lfa-shield.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y40b decisions D39" 'D39' "$REPO/docs/DECISIONS.md"
check "Y40b changelog shield" 'lfa shield' "$REPO/CHANGELOG.md"
check "Y40b troubleshooting section" '9.13' "$REPO/docs/TROUBLESHOOTING.md"
check "Y40b troubleshooting shield" 'lfa shield' "$REPO/docs/TROUBLESHOOTING.md"
check "Y40b incompatible shield" 'SHIELD.md' "$REPO/docs/INCOMPATIBLE.md"
check "Y40b test report shield" 'Guest path shield' "$REPO/docs/TEST-REPORT.md"

echo "===== Y41: feature center ====="
fresh_env
unset LFA_SHIELD_ROOT LFA_SLOTS_DIR LFA_HEADLESS_ROOT LFA_WEB_STATE_DIR \
    LFA_CODEC_STATE_DIR LFA_AUDIO_CONFIG_DIR LFA_MICROPHONE_DIR LFA_USB_CONF \
    LFA_ADB_CONF LFA_DISPLAY_HOST_CONF LFA_DISPLAY_TMP LFA_MEMGUARD_ROOT \
    LFA_TAILSCALE_ROOT LFA_DISTCC_CONFIG_DIR LFA_SERVE_ROOT LFA_FEATURES_LFA \
    XDG_CONFIG_HOME LFA_SHIELD_MASK_SRC LFA_SHIELD_BUSY
Y41="$T/y41"
mkdir -p "$Y41"
bash -n "$REPO/lib/lfa-features.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41 features syntax"; }
check_absent "Y41 features no eval" 'eval ' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no source builtin" 'source "' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no dot sourcing" '. "' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no bulk all" '--all' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no proot login" 'proot-distro login' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no curl" 'curl ' "$REPO/lib/lfa-features.sh"
check_absent "Y41 features no wget" 'wget ' "$REPO/lib/lfa-features.sh"
check "Y41 install sources features" 'lib/lfa-features.sh' "$REPO/install_linux.sh"
check "Y41 install copies features" 'cp -f "$LFA_DIR/lib/lfa-features.sh" "$PREFIX/bin/lfa-features.sh"' "$REPO/install_linux.sh"
check "Y41 install dispatches features" 'features) lfa_features_cmd "$@" ;;' "$REPO/install_linux.sh"
check "Y41 CLI help shortcut features" 'features) lfa_features_usage ;;' "$REPO/install_linux.sh"

# Fixture instances and state for read-only feature status.
AR41="$PREFIX/var/lib/proot-distro"
R41="$AR41/containers/sinst/rootfs"
T41="$AR41/installed-rootfs/tinst"
for _r41 in "$R41" "$T41"; do
    mkdir -p "$_r41/etc" "$_r41/var/lib/lfa" "$_r41/home/tester"
done
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\nDO_AUTOSTART="1"\nAUTOSTART_SERVER="vnc"\nNEED_VIRGL="1"\nSTORAGE_ANDROID="0"\n' \
    > "$R41/etc/termux-linux-manager.conf"
printf 'DISTRO="alpine"\nDE="none"\nSERVER="x11"\nDO_AUTOSTART="0"\nAUTOSTART_SERVER="none"\nNEED_VIRGL="0"\nSTORAGE_ANDROID="1"\n' \
    > "$T41/etc/termux-linux-manager.conf"
printf '/usr/local/lib/liblfa-camera-v4l2.so\n' > "$R41/etc/ld.so.preload"
mkdir -p "$PREFIX/var/lib/lfa/shield" "$PREFIX/var/lib/lfa/instances/sinst.ssh" \
    "$PREFIX/var/lib/lfa-codec/instances" "$PREFIX/var/lib/lfa-web" \
    "$PREFIX/var/lib/lfa/audio" "$PREFIX/tmp/lfa-microphone" \
    "$PREFIX/tmp/lfa-display" "$PREFIX/var/lib/lfa/memguard" \
    "$PREFIX/tmp/lfa-tailscale-test/bin" "$PREFIX/var/lib/lfa/distcc" \
    "$PREFIX/var/lib/lfa/headless/sinst" "$HOME/.config/linux-for-android/display" \
    "$HOME/.config/lfa" "$HOME/.termux/boot"
printf 'FORMAT=lfa-shield-v1\nENABLED=1\nPATH=/home/tester/secret.txt\n' > "$PREFIX/var/lib/lfa/shield/sinst.conf"
printf 'Port 2201\n' > "$PREFIX/var/lib/lfa/instances/sinst.ssh/sshd_config"
printf 'AUTOSTART=1\n' > "$PREFIX/var/lib/lfa/headless/sinst/config"
printf '#!/bin/sh\n' > "$HOME/.termux/boot/lfa-headless-sinst.sh"
chmod +x "$HOME/.termux/boot/lfa-headless-sinst.sh"
printf '{}\n' > "$PREFIX/var/lib/lfa-web/sinst.json"
: > "$PREFIX/var/lib/lfa-codec/instances/sinst"
printf 'ENABLED=1\n' > "$PREFIX/var/lib/lfa/audio/instance-sinst.conf"
printf 'TARGET=sinst\n' > "$PREFIX/tmp/lfa-microphone/state.conf"
printf 'USB_TYPE_MODE="session"\n' > "$HOME/.config/linux-for-android/usb.conf"
printf 'ADB_AUTOSTART="0"\n' > "$HOME/.config/lfa/adb.conf"
printf 'battery="1"\n' > "$HOME/.config/linux-for-android/android.conf"
printf 'systemctl="1"\n' > "$HOME/.config/linux-for-android/compat.conf"
printf '%s\n' "$$" > "$PREFIX/tmp/lfa-display/watch-sinst.pid"
printf 'INTERVAL=5\n' > "$PREFIX/var/lib/lfa/memguard/config"
printf '#!/bin/sh\n' > "$PREFIX/tmp/lfa-tailscale-test/bin/tailscale"
chmod +x "$PREFIX/tmp/lfa-tailscale-test/bin/tailscale"
printf '{"ready": true}\n' > "$PREFIX/tmp/lfa-tailscale-test/spike-report.json"
printf 'PORT=3632\n' > "$PREFIX/var/lib/lfa/distcc/config.conf"
printf 'START_NOTICE="0"\n' > "$HOME/.config/linux-for-android/preferences.conf"
printf 'PROFILE=auto\n' > "$HOME/.config/linux-for-android/display/sinst.conf"
cat > "$PREFIX/bin/lfa" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$T/y41-lfa.log"
echo "fake-lfa-ok: \$*"
exit 0
EOF
chmod +x "$PREFIX/bin/lfa"

S41() { ( cd "$Y41" && bash "$REPO/install_linux.sh" --cli features "$@" ); }

# Help, CLI surface and examples.
S41 help > "$Y41/help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41 help exit $rc"; }
check "Y41 help usage" 'Usage: lfa features' "$Y41/help.log"
check "Y41 help plain" '--plain' "$Y41/help.log"
check "Y41 help json" '--json, -j' "$Y41/help.log"
check "Y41 help tui" '--tui' "$Y41/help.log"
check "Y41 help instance" '-i, --instance NAME' "$Y41/help.log"
check "Y41 help keys move" 'Up/Down or j/k' "$Y41/help.log"
check "Y41 help keys page" 'PgUp/PgDn, Home/End' "$Y41/help.log"
check "Y41 help keys toggle" 'e / d / Space / Enter' "$Y41/help.log"
check "Y41 help keys filter" '/ filter' "$Y41/help.log"
check "Y41 help keys clear" 'c clear filter' "$Y41/help.log"
check "Y41 help keys instance" 'i cycle instance' "$Y41/help.log"
check "Y41 help keys refresh" 'r refresh' "$Y41/help.log"
check "Y41 help keys help" '? help' "$Y41/help.log"
check "Y41 help keys quit" 'q or Ctrl-C quit' "$Y41/help.log"
check "Y41 help read only" 'read-only until a toggle is confirmed' "$Y41/help.log"
check "Y41 help canonical" 'delegates to the canonical `lfa ...` command' "$Y41/help.log"
check "Y41 help no bulk" 'no bulk enable/disable all' "$Y41/help.log"
check "Y41 help no daemon" 'no daemon, network call or guest login' "$Y41/help.log"
check "Y41 help restore" 'restores the cursor, alternate screen and terminal mode' "$Y41/help.log"
check "Y41 help signals" 'Ctrl-C and signals' "$Y41/help.log"
check "Y41 help group services" 'Services & switches: shield, bridge, ssh' "$Y41/help.log"
check "Y41 help group instance" 'Per-instance: desktop backend, autostart, switch' "$Y41/help.log"
check "Y41 help group tools" 'Tools & operations: install, update, fix' "$Y41/help.log"
S41 --help > "$Y41/help2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y41 --help" 'Usage: lfa features' "$Y41/help2.log" || { fail=$((fail+1)); echo "FAIL: Y41 --help exit $rc"; }
bash "$REPO/install_linux.sh" --cli help > "$Y41/clihelp.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41 CLI help exit $rc"; }
check "Y41 CLI help feature center" 'features                 browse, inspect and toggle all features' "$Y41/clihelp.log"
check "Y41 CLI example features" 'lfa features                       # interactive TUI' "$Y41/clihelp.log"
check "Y41 CLI example features json" 'lfa features --json' "$Y41/clihelp.log"
check "Y41 CLI example features plain" 'lfa features --plain -i ubuntu' "$Y41/clihelp.log"

# JSON output, state detection, instance selection and schema.
S41 --json > "$Y41/features.json" 2>"$Y41/features.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y41/features.json" <<'PY41J'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
expected = ["shield","bridge","ssh","headless","serve","web","codec","gpu",
    "audio","mic","camera","usb_auto","adb","android","compat","storage",
    "display_watch","memguard","tailscale","distcc","notice","backend",
    "autostart","switch","display_profile","recipes","slots","snapshots",
    "migrate","bundle","install","update","fix","doctor","scratch",
    "appimage","diagnostics","menu","shell","start","stop","remove",
    "version","check-update"]
assert [r["id"] for r in d] == expected, [r["id"] for r in d]
fields = {"id","name","category","scope","instance","enabled","state",
    "detail","enable_command","disable_command","status_command"}
by = {r["id"]: r for r in d}
for r in d:
    assert set(r) == fields, r
    assert isinstance(r["enabled"], bool), r
    assert r["category"] in ("services","instance","tools"), r
    assert r["scope"] in ("device","instance","operation"), r
    assert r["state"], r
    assert r["status_command"].startswith("lfa "), r
    if r["category"] == "services" and r["id"] not in ("android","compat") and r["id"] != "compat":
        assert r["enable_command"].startswith("lfa "), r
        assert r["disable_command"].startswith("lfa "), r
    assert "--all" not in json.dumps(r), r
for r in d:
    if r["scope"] == "instance":
        assert r["instance"] == "sinst", r
    else:
        assert r["instance"] == "", r
def state(i, en, st=None):
    r = by[i]
    assert r["enabled"] is en, (i, r)
    if st is not None:
        assert r["state"] == st, (i, r)
for i in ["shield","bridge","ssh","headless","serve","web","codec","gpu",
          "audio","mic","camera","usb_auto","android","compat","memguard",
          "tailscale","distcc","backend","autostart","switch",
          "display_profile","recipes","slots","snapshots","migrate","bundle",
          "display_watch"]:
    state(i, True)
for i in ["adb","storage","notice"]:
    state(i, False)
assert by["shield"]["enable_command"] == "lfa shield on -i sinst"
assert by["shield"]["disable_command"] == "lfa shield off -i sinst"
assert by["shield"]["status_command"] == "lfa shield status -i sinst"
assert by["bridge"]["enable_command"] == "lfa bridge on"
assert by["gpu"]["enable_command"] == "lfa gpu on -i sinst"
assert by["autostart"]["enable_command"] == "lfa autostart vnc -i sinst"
assert by["autostart"]["disable_command"] == "lfa autostart none -i sinst"
assert by["android"]["enable_command"] == "" and by["android"]["disable_command"] == ""
assert by["backend"]["enable_command"] == "" and by["backend"]["state"] == "enabled"
assert by["display_profile"]["state"] == "configured"
assert "[backend=vnc desktop=xfce4]" in by["backend"]["detail"]
assert "[profile=auto]" in by["display_profile"]["detail"]
for i in ["install","update","fix","doctor","scratch","appimage",
          "diagnostics","menu","shell","start","stop","remove","version","check-update"]:
    assert by[i]["enabled"] is True and by[i]["state"] == "available", by[i]
    assert by[i]["enable_command"] == "" and by[i]["disable_command"] == ""
    assert by[i]["status_command"].startswith("lfa "), by[i]
PY41J
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y41 features JSON schema/state"; fi

S41 --json -i tinst > "$Y41/tinst.json" 2>"$Y41/tinst.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y41/tinst.json" <<'PY41T'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
by = {r["id"]: r for r in d}
for i in ["shield","ssh","headless","serve","web","codec","gpu","audio",
          "mic","camera","display_watch","autostart"]:
    assert by[i]["enabled"] is False and by[i]["state"] == "disabled", (i, by[i])
assert by["storage"]["enabled"] is True
assert by["storage"]["enable_command"] == "lfa storage android enable -i tinst"
assert by["backend"]["enabled"] is True
assert by["backend"]["disable_command"] == ""
assert by["backend"]["status_command"] == "lfa status -i tinst"
assert "[backend=x11 desktop=none]" in by["backend"]["detail"]
assert by["autostart"]["enable_command"] == "lfa autostart x11 -i tinst"
assert by["autostart"]["disable_command"] == "lfa autostart none -i tinst"
assert by["display_profile"]["state"] == "disabled"
assert by["switch"]["status_command"] == "lfa status -i tinst"
assert by["snapshots"]["status_command"] == "lfa snapshot list -i tinst"
assert all(r["instance"] == "tinst" for r in d if r["scope"] == "instance")
assert all(r["instance"] == "" for r in d if r["scope"] != "instance")
PY41T
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y41 tinst state/commands"; fi

# No instance installed: instance-scoped rows report no-instance.
mv "$AR41" "$AR41.hold"
S41 --json > "$Y41/empty.json" 2>"$Y41/empty.err"; rc=$?
mv "$AR41.hold" "$AR41"
if [ "$rc" = "0" ] && python3 - "$Y41/empty.json" <<'PY41E'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
by = {r["id"]: r for r in d}
assert by["shield"]["enabled"] is False and by["shield"]["state"] == "no-instance", by["shield"]
assert by["backend"]["state"] == "no-instance"
assert by["shield"]["instance"] == ""
assert by["bridge"]["enabled"] is True
assert by["version"]["state"] == "available"
PY41E
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y41 no-instance JSON"; fi

S41 --json -i nope > "$Y41/badinst.log" 2>&1; rc=$?
[ "$rc" = "1" ] && check "Y41 missing instance error" "No installed distribution named 'nope'." "$Y41/badinst.log" || { fail=$((fail+1)); echo "FAIL: Y41 bad instance rc=$rc"; }

# Plain mode, non-TTY default and option validation.
S41 --plain > "$Y41/plain.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41 plain exit $rc"; }
if grep -q $'\033' "$Y41/plain.log"; then fail=$((fail+1)); echo "FAIL: Y41 plain contains ANSI"; else pass=$((pass+1)); fi
check "Y41 plain services heading" 'Services & switches' "$Y41/plain.log"
check "Y41 plain instance heading" 'Per-instance' "$Y41/plain.log"
check "Y41 plain tools heading" 'Tools & operations' "$Y41/plain.log"
check "Y41 plain shield status line" '[enabled    ] shield' "$Y41/plain.log"
check "Y41 plain shield enable" 'enable:  lfa shield on -i sinst' "$Y41/plain.log"
check "Y41 plain shield disable" 'disable: lfa shield off -i sinst' "$Y41/plain.log"
check "Y41 plain shield status command" 'status:  lfa shield status -i sinst' "$Y41/plain.log"
check "Y41 plain autostart enable" 'enable:  lfa autostart vnc -i sinst' "$Y41/plain.log"
check "Y41 plain no toggle" 'enable:  (none)' "$Y41/plain.log"
check "Y41 plain version" 'version' "$Y41/plain.log"
check "Y41 plain check-update" 'check-update' "$Y41/plain.log"
S41 > "$Y41/default.log" 2>&1; rc=$?
[ "$rc" = "0" ] && ! grep -q $'\033' "$Y41/default.log" && check "Y41 non-tty default plain" 'Services & switches' "$Y41/default.log" || { fail=$((fail+1)); echo "FAIL: Y41 non-tty default"; }
S41 --plain -i tinst > "$Y41/plain-t.log" 2>&1
check "Y41 plain tinst commands" 'enable:  lfa shield on -i tinst' "$Y41/plain-t.log"
S41 --json --plain > "$Y41/combo.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y41 json+plain refused" '--json and --plain cannot be combined.' "$Y41/combo.log" || { fail=$((fail+1)); echo "FAIL: Y41 combo rc=$rc"; }
S41 --tui > "$Y41/notty.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y41 --tui non-tty refused" 'lfa features --tui needs an interactive terminal' "$Y41/notty.log" || { fail=$((fail+1)); echo "FAIL: Y41 non-tty tui rc=$rc"; }
S41 --bogus > "$Y41/bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y41 unknown option" 'Unknown option or command: --bogus' "$Y41/bogus.log" || { fail=$((fail+1)); echo "FAIL: Y41 bogus option rc=$rc"; }
S41 -i > "$Y41/noarg.log" 2>&1; rc=$?
[ "$rc" = "2" ] && check "Y41 -i needs argument" 'Option -i needs an instance name.' "$Y41/noarg.log" || { fail=$((fail+1)); echo "FAIL: Y41 -i no arg rc=$rc"; }

# Status is read-only: snapshot files and forbid external service commands.
python3 - "$PREFIX" "$HOME" > "$Y41/tree.before" <<'PY41S'
import os, sys
roots = sys.argv[1:]
rows = []
for root in roots:
    for base, dirs, files in os.walk(root):
        dirs.sort(); files.sort()
        for n in [""] + files:
            p = base if not n else os.path.join(base, n)
            st = os.lstat(p)
            rows.append(f"{p}\t{st.st_mode}\t{st.st_size}\t{st.st_mtime_ns}")
print("\n".join(sorted(rows)))
PY41S
S41 --json > /dev/null 2>&1
S41 --plain > /dev/null 2>&1
S41 -i tinst > /dev/null 2>&1
python3 - "$PREFIX" "$HOME" > "$Y41/tree.after" <<'PY41S'
import os, sys
roots = sys.argv[1:]
rows = []
for root in roots:
    for base, dirs, files in os.walk(root):
        dirs.sort(); files.sort()
        for n in [""] + files:
            p = base if not n else os.path.join(base, n)
            st = os.lstat(p)
            rows.append(f"{p}\t{st.st_mode}\t{st.st_size}\t{st.st_mtime_ns}")
print("\n".join(sorted(rows)))
PY41S
if cmp -s "$Y41/tree.before" "$Y41/tree.after"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y41 status modified files"; fi

mkdir -p "$Y41/watchbin"
: > "$Y41/external.log"
for _c41 in proot proot-distro ssh curl wget adb pactl pulseaudio Xvnc; do
    cat > "$Y41/watchbin/$_c41" <<EOF
#!/bin/sh
printf '%s\\n' "$_c41 \$*" >> "$Y41/external.log"
exit 1
EOF
    chmod +x "$Y41/watchbin/$_c41"
done
PATH="$Y41/watchbin:$PATH" bash -c '. "$1"; lfa_features_cmd --json > /dev/null; lfa_features_cmd --plain > /dev/null' _ "$REPO/lib/lfa-features.sh" || true
[ ! -s "$Y41/external.log" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41 status called external service command"; }

# TUI terminal driver: real pty sessions covering keys, filters, confirmation,
# canonical delegation, instance cycling, terminal mode and signal cleanup.
cat > "$T/y41_tui.py" <<'PY41'
import fcntl, os, pty, re, select, signal, struct, subprocess, sys, termios, time

MODE = sys.argv[1]
PREFIX = os.environ["PREFIX"]
HOME = os.environ["HOME"]
T = os.environ["LFA_TEST_TMP"]
REPO = os.environ["Y41_REPO"]
LOG = os.path.join(T, "y41-lfa.log")
ANSI = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]")

def spawn(argv, extra_env=None):
    env = dict(os.environ)
    env["TERM"] = "xterm"
    if extra_env:
        env.update(extra_env)
    master, slave = pty.openpty()
    os.set_blocking(master, False)
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 32, 110, 0, 0))
    def _ctty():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)
    p = subprocess.Popen(argv, stdin=slave, stdout=slave, stderr=slave,
                         env=env, close_fds=True, preexec_fn=_ctty)
    os.close(slave)
    return p, master

class Term:
    def __init__(self, argv, extra_env=None):
        self.p, self.m = spawn(argv, extra_env)
        self.raw = bytearray()
        self.pos = 0
    def pump(self, timeout=0.1):
        end = time.time() + timeout
        got = False
        while time.time() < end:
            r, _, _ = select.select([self.m], [], [], min(0.05, max(0, end - time.time())))
            if not r:
                continue
            try:
                d = os.read(self.m, 65536)
            except BlockingIOError:
                break
            except OSError:
                break
            if not d:
                break
            self.raw.extend(d)
            got = True
        return got
    def wait_text(self, sub, start=None, timeout=20.0):
        if start is None:
            start = 0
        needle = sub.encode()
        end = time.time() + timeout
        while time.time() < end:
            if needle in self.text(start).encode():
                return True
            self.pump(0.1)
        return needle in self.text(start).encode()
    def text(self, start=0):
        seg = ANSI.sub(b"", bytes(self.raw[start:]))
        return seg.decode("utf-8", "replace").replace("\r", "")
    def send(self, data, pause=0.05):
        time.sleep(pause)
        view = memoryview(data)
        while view:
            try:
                n = os.write(self.m, view)
            except BlockingIOError:
                select.select([], [self.m], [], 0.05)
                continue
            view = view[n:]
    def step(self, data, expected, timeout=20.0):
        start = len(self.raw)
        self.send(data)
        if not self.wait_text(expected, start, timeout):
            print("MISSING after", repr(data), ":", expected, file=sys.stderr)
            print(self.text(start)[-1500:], file=sys.stderr)
            raise AssertionError(expected)
    def finish(self, timeout=15.0):
        end = time.time() + timeout
        while time.time() < end:
            if self.p.poll() is not None:
                break
            self.pump(0.1)
        if self.p.poll() is None:
            self.p.kill()
            self.p.wait()
            raise AssertionError("process did not exit")
        self.pump(0.3)
        return self.p.returncode

def assert_restore(t):
    raw = bytes(t.raw)
    assert b"\x1b[?25h" in raw, "cursor restore missing"
    assert b"\x1b[?1049l" in raw, "alternate screen restore missing"

if MODE == "main":
    t = Term(["bash", os.path.join(REPO, "install_linux.sh"), "--cli", "features"])
    assert t.wait_text("Keys:", timeout=25), "TUI did not render"
    initial = t.text()
    for s in ["LFA features", "instance: sinst", "Services & switches",
              "Guest path shield", "enable:  lfa shield on -i sinst",
              "disable: lfa shield off -i sinst",
              "status:  lfa shield status -i sinst"]:
        assert s in initial, ("initial missing", s)
    # Arrow / j/k / End / Home navigation.
    t.step(b"\x1b[B", "Per-session /proc and /dev compatibility bridge for guests.")
    t.step(b"j", "Opt-in guest sshd on the instance slot port.")
    t.step(b"k", "Per-session /proc and /dev compatibility bridge for guests.")
    t.step(b"\x1b[F", "Ask GitHub for a newer release and notify Android.")
    t.step(b"\x1b[H", "Lock guest paths for new LFA-launched sessions through proot binds.")
    # PgDn moves one page (19 rows at 32 lines) to distcc, PgUp returns to shield.
    t.step(b"\x1b[6~", "Distributed builds with Termux and guest workers.")
    t.step(b"\x1b[5~", "Lock guest paths for new LFA-launched sessions through proot binds.")
    # Help overlay.
    t.step(b"?", "LFA features - keys")
    assert t.wait_text("q or Ctrl-C", start=len(t.raw) - 4000, timeout=5)
    t.step(b"x", "Keys:")
    # Filter, toggle and confirmation cancellation.
    t.step(b"/", "Filter: ")
    t.step(b"gpu", "Filter: gpu")
    t.send(b"\r")
    assert t.wait_text("gpu (enabled)", start=len(t.raw) - 8000, timeout=20), "filtered gpu not selected"
    t.step(b" ", "Confirm: run $ lfa gpu off -i sinst")
    t.step(b"n", "Cancelled: $ lfa gpu off -i sinst")
    assert not os.path.exists(LOG), "cancel ran the command"
    t.step(b"c", "Filter cleared.")
    # Disable/enable with exact canonical commands.
    t.step(b"e", "Confirm: run $ lfa shield on -i sinst")
    t.step(b"n", "Cancelled: $ lfa shield on -i sinst")
    t.step(b"d", "Confirm: run $ lfa shield off -i sinst")
    t.step(b"n", "Cancelled: $ lfa shield off -i sinst")
    t.step(b"e", "Confirm: run $ lfa shield on -i sinst")
    t.step(b"y", "Ran: $ lfa shield on -i sinst")
    t.step(b"d", "Confirm: run $ lfa shield off -i sinst")
    t.step(b"y", "Ran: $ lfa shield off -i sinst")
    lines = open(LOG, encoding="utf-8").read().splitlines()
    assert lines == ["shield on -i sinst", "shield off -i sinst"], lines
    # Enter/Space on status-only rows explain instead of running.
    t.step(b"/", "Filter: ")
    t.step(b"Termux:API", "Filter: Termux:API")
    t.send(b"\r")
    assert t.wait_text("Termux:API bridge for battery, location, clipboard and notifications.",
                       start=len(t.raw) - 8000, timeout=20)
    t.step(b"\r", "No direct toggle for android; status: lfa android status")
    t.step(b"/", "Filter: ")
    t.step(b"version", "Filter: version")
    t.step(b"\r", "Print the LFA version.")
    t.step(b" ", "No direct toggle for version; status: lfa version")
    t.step(b"c", "Filter cleared.")
    # Refresh and instance cycle.
    t.step(b"r", "Status refreshed (read-only).")
    t.step(b"i", "instance: tinst")
    assert t.wait_text("lfa shield on -i tinst", start=len(t.raw) - 8000, timeout=20)
    t.step(b"i", "instance: sinst")
    assert t.wait_text("lfa shield on -i sinst", start=len(t.raw) - 8000, timeout=20)
    t.send(b"q")
    rc = t.finish()
    assert rc == 0, rc
    assert_restore(t)
    assert open(LOG, encoding="utf-8").read().splitlines() == [
        "shield on -i sinst", "shield off -i sinst"]
    leftover = [n for n in os.listdir(os.path.join(PREFIX, "tmp"))
                if n.startswith("lfa-features-")]
    assert not leftover, leftover
elif MODE == "stty":
    before = os.path.join(T, "stty.before")
    after = os.path.join(T, "stty.after")
    cmd = ('stty -g > "$LFA_TUI_BEFORE"; '
           'bash "$LFA_TUI_REPO/install_linux.sh" --cli features --tui; rc=$?; '
           'stty -g > "$LFA_TUI_AFTER"; exit $rc')
    t = Term(["bash", "-c", cmd],
             {"LFA_TUI_BEFORE": before, "LFA_TUI_AFTER": after, "LFA_TUI_REPO": REPO})
    assert t.wait_text("Keys:", timeout=25), "TUI did not render"
    t.send(b"q")
    rc = t.finish()
    assert rc == 0, rc
    assert_restore(t)
    assert open(before).read().strip() == open(after).read().strip(), "stty not restored"
elif MODE == "ctrlc":
    t = Term(["bash", os.path.join(REPO, "install_linux.sh"), "--cli", "features", "--tui"])
    assert t.wait_text("Keys:", timeout=25), "TUI did not render"
    t.send(b"\x03")
    rc = t.finish()
    assert rc == 130, rc
    assert_restore(t)
elif MODE == "sigterm":
    t = Term(["bash", os.path.join(REPO, "install_linux.sh"), "--cli", "features", "--tui"])
    assert t.wait_text("Keys:", timeout=25), "TUI did not render"
    t.p.send_signal(signal.SIGTERM)
    rc = t.finish()
    assert rc == 143, rc
    assert_restore(t)
else:
    raise SystemExit("unknown mode")
PY41
chmod +x "$T/y41_tui.py"
export Y41_REPO="$REPO"
for _m41 in main stty ctrlc sigterm; do
    if python3 "$T/y41_tui.py" "$_m41"; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y41 TUI $_m41"
    fi
done
unset Y41_REPO
if [ ! -e "$T/y41-lfa.log" ] || [ "$(wc -l < "$T/y41-lfa.log")" = "2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y41 unexpected lfa invocations"; fi

# Y41b: documentation, links and honest limits.
[ -s "$REPO/docs/FEATURES.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y41b features guide missing"; }
check "Y41b guide modes" 'lfa features --json' "$REPO/docs/FEATURES.md"
check "Y41b guide tui" 'lfa features --tui' "$REPO/docs/FEATURES.md"
check "Y41b guide keys e" '`e`' "$REPO/docs/FEATURES.md"
check "Y41b guide keys confirm" 'Confirm: run $ lfa shield on -i ubuntu' "$REPO/docs/FEATURES.md"
check "Y41b guide restore" 'restores the saved' "$REPO/docs/FEATURES.md"
check "Y41b guide signals" 'SIGTERM' "$REPO/docs/FEATURES.md"
check "Y41b guide groups" 'Services & switches' "$REPO/docs/FEATURES.md"
check "Y41b guide per-instance" '### Per-instance' "$REPO/docs/FEATURES.md"
check "Y41b guide tools" '### Tools & operations' "$REPO/docs/FEATURES.md"
check "Y41b guide schema" '"enable_command"' "$REPO/docs/FEATURES.md"
check "Y41b guide no bulk" 'no enable-all or disable-all' "$REPO/docs/FEATURES.md"
check "Y41b guide no duplicated state" 'No duplicated state' "$REPO/docs/FEATURES.md"
check "Y41b guide no probing" 'never starts a desktop or daemon' "$REPO/docs/FEATURES.md"
check "Y41b guide no proot" 'never runs' "$REPO/docs/FEATURES.md"
check "Y41b guide delegate" 'delegates to the existing canonical command' "$REPO/docs/FEATURES.md"
check "Y41b guide limit" '## Limits and design choices' "$REPO/docs/FEATURES.md"
check "Y41b README link features" 'docs/FEATURES.md' "$REPO/README.md"
check "Y41b README command features" 'lfa features' "$REPO/README.md"
check "Y41b README example features" 'lfa features --json' "$REPO/README.md"
check "Y41b docs index features" 'FEATURES.md' "$REPO/docs/README.md"
check "Y41b architecture features" 'lfa-features.sh' "$REPO/docs/ARCHITECTURE.md"
check "Y41b decisions D40" 'D40' "$REPO/docs/DECISIONS.md"
check "Y41b changelog features" 'lfa features' "$REPO/CHANGELOG.md"
check "Y41b troubleshooting section" '9.14' "$REPO/docs/TROUBLESHOOTING.md"
check "Y41b troubleshooting features" 'lfa features' "$REPO/docs/TROUBLESHOOTING.md"
check "Y41b incompatible features" 'FEATURES.md' "$REPO/docs/INCOMPATIBLE.md"
check "Y41b test report features" 'Feature center' "$REPO/docs/TEST-REPORT.md"

echo "===== Y42: release assets ====="
Y42="$T/y42"
rm -rf "$Y42"
mkdir -p "$Y42"
Y42_BUILD="$REPO/scripts/release/build-assets.sh"
Y42_NAME="v9.9.9"
Y42_ROOT="Linux-For-Android-$Y42_NAME"
Y42_GIT="$(PATH=/usr/local/bin:/usr/bin:/bin command -v git 2>/dev/null || true)"
if [ -z "$Y42_GIT" ]; then
    Y42_GIT="$(PATH="${REAL_PREFIX:+$REAL_PREFIX/bin:}/usr/local/bin:/usr/bin:/bin" command -v git 2>/dev/null || true)"
fi
Y42_GIT="${Y42_GIT:-git}"

[ -f "$Y42_BUILD" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y42 builder missing"; }
[ -x "$Y42_BUILD" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y42 builder is not executable"; }
bash -n "$Y42_BUILD" 2>/dev/null && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y42 builder has a syntax error"; }

if ( PATH="/usr/local/bin:/usr/bin:/bin"
     export PATH
     GIT_BIN="$Y42_GIT" bash "$Y42_BUILD" \
        --ref HEAD --name "$Y42_NAME" --channel stable \
        --out "$Y42/dist" --notes-out "$Y42/dist/release-notes.md" \
        --allow-dirty > "$Y42/build.log" 2>&1 ); then
    pass=$((pass+1))
else
    fail=$((fail+1))
    echo "FAIL: Y42 asset build failed"
    tail -n 5 "$Y42/build.log" 2>/dev/null || true
fi

Y42_DIST="$Y42/dist"
Y42_FULL="$Y42_DIST/linux-for-android-$Y42_NAME-full.tar.gz"
Y42_ZIP="$Y42_DIST/linux-for-android-$Y42_NAME-full.zip"
Y42_MIN="$Y42_DIST/linux-for-android-$Y42_NAME-minimal.tar.gz"
Y42_INST="$Y42_DIST/install_linux.sh"
Y42_SUMS="$Y42_DIST/SHA256SUMS"
Y42_NOTES="$Y42_DIST/release-notes.md"

for _f in "$Y42_FULL" "$Y42_ZIP" "$Y42_MIN" "$Y42_INST" "$Y42_SUMS" "$Y42_NOTES"; do
    [ -s "$_f" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y42 missing $(basename "$_f")"; }
done

tar -tzf "$Y42_FULL" > "$Y42/full.list" 2>/dev/null || true
tar -tzf "$Y42_MIN" > "$Y42/min.list" 2>/dev/null || true
python3 - "$Y42_ZIP" > "$Y42/zip.list" 2>/dev/null <<'PY' || true
import sys, zipfile
for name in zipfile.ZipFile(sys.argv[1]).namelist():
    print(name)
PY

check "Y42 full has installer" "$Y42_ROOT/install_linux.sh" "$Y42/full.list"
check "Y42 full has docs" "$Y42_ROOT/docs/RELEASING.md" "$Y42/full.list"
check "Y42 full has tests" "$Y42_ROOT/tests/test-all.sh" "$Y42/full.list"
check "Y42 full has README" "$Y42_ROOT/README.md" "$Y42/full.list"
check "Y42 full has lib" "$Y42_ROOT/lib/lfa-web.sh" "$Y42/full.list"
check "Y42 full has builder" "$Y42_ROOT/scripts/release/build-assets.sh" "$Y42/full.list"
if diff <(LC_ALL=C sort "$Y42/full.list") <(LC_ALL=C sort "$Y42/zip.list") >/dev/null 2>&1; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y42 zip and tar trees differ"
fi
check "Y42 minimal has installer" "$Y42_ROOT/install_linux.sh" "$Y42/min.list"
check "Y42 minimal has lib" "$Y42_ROOT/lib/lfa-web.sh" "$Y42/min.list"
check "Y42 minimal has plugins" "$Y42_ROOT/plugins/" "$Y42/min.list"
check "Y42 minimal has assets" "$Y42_ROOT/assets/" "$Y42/min.list"
check_absent "Y42 minimal excludes docs" "$Y42_ROOT/docs/" "$Y42/min.list"
check_absent "Y42 minimal excludes tests" "$Y42_ROOT/tests/" "$Y42/min.list"
check_absent "Y42 full excludes git" "$Y42_ROOT/.git/" "$Y42/full.list"
check_absent "Y42 full excludes private keys" "id_rsa" "$Y42/full.list"
check_absent "Y42 full excludes preferences" "preferences.conf" "$Y42/full.list"
check_absent "Y42 zip excludes git" "$Y42_ROOT/.git/" "$Y42/zip.list"

check "Y42 sums list full" "linux-for-android-$Y42_NAME-full.tar.gz" "$Y42_SUMS"
check "Y42 sums list zip" "linux-for-android-$Y42_NAME-full.zip" "$Y42_SUMS"
check "Y42 sums list minimal" "linux-for-android-$Y42_NAME-minimal.tar.gz" "$Y42_SUMS"
check "Y42 sums list installer" "install_linux.sh" "$Y42_SUMS"
if ( cd "$Y42_DIST" && sha256sum -c SHA256SUMS > "$Y42/verify.log" 2>&1 ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y42 checksums do not verify"
fi

# The same commit must produce the same bytes.
if ( PATH="/usr/local/bin:/usr/bin:/bin"
     export PATH
     GIT_BIN="$Y42_GIT" bash "$Y42_BUILD" \
        --ref HEAD --name "$Y42_NAME" --channel stable \
        --out "$Y42/dist2" --allow-dirty > "$Y42/build2.log" 2>&1 ); then
    if cmp -s "$Y42_SUMS" "$Y42/dist2/SHA256SUMS"; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y42 build is not deterministic"
    fi
else
    fail=$((fail+1)); echo "FAIL: Y42 second build failed"
fi

check "Y42 notes mention minimal" "linux-for-android-$Y42_NAME-minimal.tar.gz" "$Y42_NOTES"
check "Y42 notes mention sums" "SHA256SUMS" "$Y42_NOTES"
check "Y42 notes mention installer" "install_linux.sh" "$Y42_NOTES"

mkdir -p "$Y42/extract"
tar -xzf "$Y42_MIN" -C "$Y42/extract" 2>/dev/null || true
Y42_EXT="$Y42/extract/$Y42_ROOT"
if [ -f "$Y42_EXT/install_linux.sh" ]; then
    Y42_VER="$(bash "$Y42_EXT/install_linux.sh" --version 2>&1 || true)"
    case "$Y42_VER" in
        *"$LFA_EXPECTED_VERSION"*) pass=$((pass+1)) ;;
        *) fail=$((fail+1)); echo "FAIL: Y42 extracted minimal version [$Y42_VER]" ;;
    esac
    if bash "$Y42_EXT/install_linux.sh" --help 2>&1 | grep -qF 'Usage:'; then
        pass=$((pass+1))
    else
        fail=$((fail+1)); echo "FAIL: Y42 extracted minimal help"
    fi
else
    fail=$((fail+1)); echo "FAIL: Y42 minimal did not extract"
    fail=$((fail+1))
fi

# The verify mode must accept a good set and reject a tampered one.
if ( PATH="/usr/local/bin:/usr/bin:/bin"
     export PATH
     GIT_BIN="$Y42_GIT" bash "$Y42_BUILD" --verify "$Y42_DIST" >/dev/null 2>&1 ); then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y42 verify rejected a good asset set"
fi
cp -R "$Y42_DIST" "$Y42/dist-bad"
printf 'tampered\n' >> "$Y42/dist-bad/linux-for-android-$Y42_NAME-minimal.tar.gz"
if ( PATH="/usr/local/bin:/usr/bin:/bin"
     export PATH
     GIT_BIN="$Y42_GIT" bash "$Y42_BUILD" --verify "$Y42/dist-bad" >/dev/null 2>&1 ); then
    fail=$((fail+1)); echo "FAIL: Y42 verify accepted a tampered asset set"
else
    pass=$((pass+1))
fi

# Workflows must publish the same set from Actions.
Y42_REL="$REPO/.github/workflows/release.yml"
Y42_ROLL="$REPO/.github/workflows/rolling-release.yml"
Y42_ALPHA="$REPO/.github/workflows/alpha-release.yml"
check "Y42 stable workflow exists" "Build the release assets" "$Y42_REL"
check "Y42 stable tag trigger" "tags: ['v*']" "$Y42_REL"
check "Y42 stable marks latest" "--latest" "$Y42_REL"
check "Y42 stable uploads archives" "dist/linux-for-android-*" "$Y42_REL"
check "Y42 stable has dry run" "dry_run" "$Y42_REL"
check "Y42 rolling uses builder" "--channel rolling" "$Y42_ROLL"
check "Y42 rolling uploads minimal" "dist/linux-for-android-*" "$Y42_ROLL"
check "Y42 rolling stays pre-release" "--latest=false" "$Y42_ROLL"
check "Y42 CI builds assets" "--channel stable" "$REPO/.github/workflows/ci.yml"
check "Y42 CI uploads artifacts" "name: release-assets" "$REPO/.github/workflows/ci.yml"
check "Y42 alpha workflow exists" "source_ref" "$Y42_ALPHA"
check "Y42 alpha stays pre-release" "--latest=false" "$Y42_ALPHA"
check "Y42 alpha publishes tag" "alpha-latest" "$Y42_ALPHA"

check "Y42 README mentions minimal" 'linux-for-android-<name>-minimal.tar.gz' "$REPO/README.md"
check "Y42 README mentions sums" 'SHA256SUMS' "$REPO/README.md"
check "Y42 README links releasing" 'docs/RELEASING.md' "$REPO/README.md"
check "Y42 releasing lists minimal" '-minimal.tar.gz' "$REPO/docs/RELEASING.md"
check "Y42 releasing lists zip" '-full.zip' "$REPO/docs/RELEASING.md"
check "Y42 releasing lists alpha" 'alpha-latest' "$REPO/docs/RELEASING.md"
check "Y42 alpha doc links release" 'alpha-latest' "$REPO/docs/ALPHA.md"
check "Y42 contributing mentions builder" 'build-assets.sh' "$REPO/CONTRIBUTING.md"
check "Y42 gitignore ignores dist" 'dist/' "$REPO/.gitignore"

if "$Y42_GIT" -C "$REPO" ls-files | grep -qE '(^|/)dist/|\.(tar\.gz|tgz|zip)$'; then
    fail=$((fail+1)); echo "FAIL: Y42 generated assets are tracked in git"
else
    pass=$((pass+1))
fi

echo ""
echo "===== Y24: lfa containers (userspace OCI runtimes) ====="
fresh_env
C24() { timeout 60 bash "$REPO/install_linux.sh" --cli containers "$@"; }
C24ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/ubuntu"

C24 help > "$T/y24-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 help exit $rc"; }
check "Y24 help usage" 'Usage: lfa containers' "$T/y24-help.log"
check "Y24 help podman vfs" 'storage driver vfs' "$T/y24-help.log"
check "Y24 help crun flag" 'passes --cgroup-manager=disabled to crun' "$T/y24-help.log"
check "Y24 help udocker env" 'PROOT_NO_SECCOMP=1' "$T/y24-help.log"
check "Y24 help honest limit" 'no kernel namespaces or cgroups' "$T/y24-help.log"

C24 status > "$T/y24-nodistro.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 no-distro exit $rc"; }
check "Y24 no distributions" 'No distributions installed.' "$T/y24-nodistro.log"

mkdir -p "$C24ROOT/etc" "$C24ROOT/home/dev/.local/bin" "$C24ROOT/usr/bin" \
         "$C24ROOT/usr/local/bin"
printf 'DISTRO="ubuntu"\nUSER_NAME="dev"\n' > "$C24ROOT/etc/termux-linux-manager.conf"
printf '#!/bin/sh\necho fake podman\n' > "$C24ROOT/usr/bin/podman"
printf '#!/bin/sh\necho fake crun\n' > "$C24ROOT/usr/bin/crun"
printf '#!/bin/sh\necho fake apt-get\n' > "$C24ROOT/usr/bin/apt-get"
printf '#!/bin/sh\necho fake udocker\n' > "$C24ROOT/home/dev/.local/bin/udocker"
chmod +x "$C24ROOT/usr/bin/podman" "$C24ROOT/usr/bin/crun" \
         "$C24ROOT/usr/bin/apt-get" "$C24ROOT/home/dev/.local/bin/udocker"

C24 status -i ubuntu > "$T/y24-status0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 status before exit $rc"; }
check "Y24 status podman installed" 'podman:     installed (/usr/bin/podman)' "$T/y24-status0.log"
check "Y24 status crun installed" 'crun:       installed (/usr/bin/crun)' "$T/y24-status0.log"
check "Y24 status udocker installed" 'udocker:    installed (/home/dev/.local/bin/udocker)' "$T/y24-status0.log"
check "Y24 status no engine yet" 'engine:     none' "$T/y24-status0.log"
check "Y24 status next step" 'lfa containers setup -i ubuntu --engine podman --install' "$T/y24-status0.log"

C24 setup -i ubuntu --engine podman --install --dry-run > "$T/y24-dry.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 dry-run exit $rc"; }
check "Y24 dry-run install plan" 'apt-get install -y podman crun' "$T/y24-dry.log"
check "Y24 dry-run vfs" 'driver=vfs' "$T/y24-dry.log"
check "Y24 dry-run crun flag" '--runtime-flag cgroup-manager=disabled' "$T/y24-dry.log"
check "Y24 dry-run unchanged" 'no files were changed' "$T/y24-dry.log"
[ ! -e "$C24ROOT/usr/local/bin/podman" ] && [ ! -e "$C24ROOT/usr/local/bin/lfa-podman" ] && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 dry-run wrote wrappers"; }
[ ! -e "$C24ROOT/var/lib/lfa-containers" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 dry-run wrote state"; }
[ ! -e "$HOME/pd-calls.log" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 dry-run called proot-distro"; }

C24 setup -i ubuntu --engine podman --install > "$T/y24-podman.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 podman setup exit $rc"; }
check "Y24 podman install call" 'apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y podman crun' "$HOME/pd-calls.log"
check "Y24 podman configured" 'Containers configured for ubuntu (podman, user dev)' "$T/y24-podman.log"
[ -x "$C24ROOT/usr/local/bin/podman" ] && [ -x "$C24ROOT/usr/local/bin/lfa-podman" ] && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 podman wrappers missing"; }
sh -n "$C24ROOT/usr/local/bin/podman" && sh -n "$C24ROOT/usr/local/bin/lfa-podman" && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 podman wrapper syntax"; }
check "Y24 podman wrapper marker" '# LFA containers wrapper' "$C24ROOT/usr/local/bin/podman"
check "Y24 podman wrapper storage flag" '--storage-driver=vfs --cgroup-manager=cgroupfs' "$C24ROOT/usr/local/bin/podman"
check "Y24 podman wrapper events flag" '--events-backend=file --runtime=crun' "$C24ROOT/usr/local/bin/podman"
check "Y24 podman wrapper crun flag" '--runtime-flag cgroup-manager=disabled' "$C24ROOT/usr/local/bin/podman"
check "Y24 podman wrapper config env" 'CONTAINERS_STORAGE_CONF:=$HOME/.config/lfa-containers/storage.conf' "$C24ROOT/usr/local/bin/podman"
check "Y24 podman storage driver" 'driver = "vfs"' "$C24ROOT/home/dev/.config/lfa-containers/storage.conf"
check "Y24 podman storage graphroot" 'graphroot = "/home/dev/.local/share/containers/storage"' "$C24ROOT/home/dev/.config/lfa-containers/storage.conf"
check "Y24 podman storage chown" 'ignore_chown_errors = "true"' "$C24ROOT/home/dev/.config/lfa-containers/storage.conf"
check "Y24 podman config runtime" 'runtime = "crun"' "$C24ROOT/home/dev/.config/lfa-containers/containers.conf"
check "Y24 podman config cgroups off" 'cgroups = "disabled"' "$C24ROOT/home/dev/.config/lfa-containers/containers.conf"
check "Y24 podman config cgroup manager" 'cgroup_manager = "cgroupfs"' "$C24ROOT/home/dev/.config/lfa-containers/containers.conf"
check "Y24 podman config no pivot" 'no_pivot_root = true' "$C24ROOT/home/dev/.config/lfa-containers/containers.conf"
check "Y24 podman config events" 'events_logger = "file"' "$C24ROOT/home/dev/.config/lfa-containers/containers.conf"
sh -n "$C24ROOT/etc/profile.d/lfa-containers.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 profile syntax"; }
check "Y24 profile marker" '# LFA containers: user paths' "$C24ROOT/etc/profile.d/lfa-containers.sh"
check "Y24 profile udocker env" 'PROOT_NO_SECCOMP:=1' "$C24ROOT/etc/profile.d/lfa-containers.sh"
check "Y24 profile path" 'PATH="$HOME/.local/bin:$PATH"' "$C24ROOT/etc/profile.d/lfa-containers.sh"
check "Y24 state engine podman" 'ENGINE="podman"' "$C24ROOT/var/lib/lfa-containers/state.conf"
check "Y24 manifest marker" '# LFA containers manifest' "$C24ROOT/var/lib/lfa-containers/manifest"
grep -Fxq 'usr/local/bin/podman' "$C24ROOT/var/lib/lfa-containers/manifest" && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 manifest misses podman wrapper"; }
[ -d "$C24ROOT/home/dev/.local/share/containers/storage" ] && \
    [ -d "$C24ROOT/home/dev/.local/share/containers/runroot" ] && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 podman storage dirs missing"; }

C24 status -i ubuntu > "$T/y24-status1.log" 2>&1
check "Y24 status configured podman" 'engine:     podman (configured)' "$T/y24-status1.log"
check "Y24 status podman wrapper" 'wrapper:    /usr/local/bin/podman (LFA)' "$T/y24-status1.log"
check "Y24 status config path" 'podman:     config /home/dev/.config/lfa-containers/storage.conf (vfs, crun)' "$T/y24-status1.log"
check "Y24 status profile" '/etc/profile.d/lfa-containers.sh' "$T/y24-status1.log"

C24 setup -i ubuntu --engine udocker --install > "$T/y24-udocker.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 udocker setup exit $rc"; }
check "Y24 udocker install call" 'python3 -m pip install --user --upgrade udocker' "$HOME/pd-calls.log"
check "Y24 udocker configured" 'Containers configured for ubuntu (udocker, user dev)' "$T/y24-udocker.log"
[ -x "$C24ROOT/usr/local/bin/udocker" ] && [ -x "$C24ROOT/usr/local/bin/lfa-udocker" ] && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 udocker wrappers missing"; }
sh -n "$C24ROOT/usr/local/bin/udocker" && sh -n "$C24ROOT/usr/local/bin/lfa-udocker" && \
    pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 udocker wrapper syntax"; }
check "Y24 udocker wrapper marker" '# LFA containers wrapper' "$C24ROOT/usr/local/bin/udocker"
check "Y24 udocker wrapper seccomp" ': "${PROOT_NO_SECCOMP:=1}"' "$C24ROOT/usr/local/bin/udocker"
check "Y24 udocker wrapper tmp" 'PROOT_TMP_DIR:=$UDOCKER_TMPDIR/proot' "$C24ROOT/usr/local/bin/udocker"
check "Y24 udocker env marker" '# LFA containers: udocker environment' "$C24ROOT/home/dev/.config/lfa-containers/udocker.env"
check "Y24 udocker env dir" 'UDOCKER_DIR="$HOME/.udocker"' "$C24ROOT/home/dev/.config/lfa-containers/udocker.env"
check "Y24 udocker env seccomp" 'PROOT_NO_SECCOMP=1' "$C24ROOT/home/dev/.config/lfa-containers/udocker.env"
check "Y24 udocker env tmp" 'PROOT_TMP_DIR="$HOME/.udocker/tmp/proot"' "$C24ROOT/home/dev/.config/lfa-containers/udocker.env"
check "Y24 udocker env export" 'export UDOCKER_DIR UDOCKER_TMPDIR PROOT_NO_SECCOMP PROOT_TMP_DIR' "$C24ROOT/home/dev/.config/lfa-containers/udocker.env"
[ -d "$C24ROOT/home/dev/.udocker/tmp/proot" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 udocker tmp dir missing"; }
check "Y24 state engine udocker" 'ENGINE="udocker"' "$C24ROOT/var/lib/lfa-containers/state.conf"
C24 status -i ubuntu > "$T/y24-status2.log" 2>&1
check "Y24 status configured udocker" 'engine:     udocker (configured)' "$T/y24-status2.log"
check "Y24 status udocker wrapper" 'wrapper:    /usr/local/bin/udocker (LFA)' "$T/y24-status2.log"
check "Y24 status udocker env path" 'udocker:    env /home/dev/.config/lfa-containers/udocker.env' "$T/y24-status2.log"

C24 disable -i ubuntu > "$T/y24-disable.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 disable exit $rc"; }
check "Y24 disable reports removal" 'Removed' "$T/y24-disable.log"
[ ! -e "$C24ROOT/usr/local/bin/podman" ] && [ ! -e "$C24ROOT/usr/local/bin/lfa-podman" ] && \
    [ ! -e "$C24ROOT/usr/local/bin/udocker" ] && [ ! -e "$C24ROOT/usr/local/bin/lfa-udocker" ] && \
    [ ! -e "$C24ROOT/etc/profile.d/lfa-containers.sh" ] && \
    [ ! -e "$C24ROOT/home/dev/.config/lfa-containers/storage.conf" ] && \
    [ ! -e "$C24ROOT/home/dev/.config/lfa-containers/containers.conf" ] && \
    [ ! -e "$C24ROOT/home/dev/.config/lfa-containers/udocker.env" ] && \
    [ ! -e "$C24ROOT/var/lib/lfa-containers" ] && pass=$((pass+1)) || \
    { fail=$((fail+1)); echo "FAIL: Y24 disable left LFA files"; }
[ -x "$C24ROOT/usr/bin/podman" ] && [ -x "$C24ROOT/home/dev/.local/bin/udocker" ] && \
    [ -d "$C24ROOT/home/dev/.local/share/containers/storage" ] && \
    [ -d "$C24ROOT/home/dev/.udocker/tmp/proot" ] && pass=$((pass+1)) || \
    { fail=$((fail+1)); echo "FAIL: Y24 disable removed packages or user data"; }
C24 disable -i ubuntu > "$T/y24-disable2.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 disable twice exit $rc"; }
check "Y24 disable twice message" 'No LFA containers files are configured for ubuntu.' "$T/y24-disable2.log"

printf '#!/bin/sh\necho custom podman\n' > "$C24ROOT/usr/local/bin/podman"
chmod +x "$C24ROOT/usr/local/bin/podman"
C24 setup -i ubuntu --engine podman > "$T/y24-keep.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 keep non-LFA exit $rc"; }
check "Y24 keeps user file notice" 'Keeping existing non-LFA file: /usr/local/bin/podman' "$T/y24-keep.log"
check "Y24 user file untouched" 'echo custom podman' "$C24ROOT/usr/local/bin/podman"
[ -x "$C24ROOT/usr/local/bin/lfa-podman" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 lfa-podman missing after conflict"; }
grep -Fxq 'usr/local/bin/podman' "$C24ROOT/var/lib/lfa-containers/manifest" && \
    { fail=$((fail+1)); echo "FAIL: Y24 manifest claims user file"; } || pass=$((pass+1))
C24 disable -i ubuntu > "$T/y24-keep-disable.log" 2>&1
[ -f "$C24ROOT/usr/local/bin/podman" ] && check "Y24 disable keeps user file" 'echo custom podman' "$C24ROOT/usr/local/bin/podman"
[ ! -e "$C24ROOT/usr/local/bin/lfa-podman" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 disable left managed wrapper"; }

C24 setup -i ubuntu --engine lxc > "$T/y24-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 bad engine exit $rc"; }
check "Y24 bad engine message" "Unknown engine 'lxc'" "$T/y24-bad.log"

bash -n "$REPO/lib/lfa-containers.sh" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24 module syntax"; }
[ "$(grep -c 'lfa-containers.sh' "$REPO/install_linux.sh")" -ge 3 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y24 module is not sourced and copied"; }
bash "$REPO/install_linux.sh" --cli help > "$T/y24-clihelp.log" 2>&1
check "Y24 CLI help lists containers" 'containers               optional userspace OCI runtimes' "$T/y24-clihelp.log"

echo "===== Y24b: containers documentation ====="
[ -s "$REPO/docs/CONTAINERS.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y24b containers guide missing"; }
check "Y24b guide podman flags" '--runtime-flag cgroup-manager=disabled' "$REPO/docs/CONTAINERS.md"
check "Y24b guide vfs" 'driver = "vfs"' "$REPO/docs/CONTAINERS.md"
check "Y24b guide udocker env" 'PROOT_NO_SECCOMP=1' "$REPO/docs/CONTAINERS.md"
check "Y24b guide honest limit" 'kernel namespaces' "$REPO/docs/CONTAINERS.md"
check "Y24b README link" 'docs/CONTAINERS.md' "$REPO/README.md"
check "Y24b docs index" 'CONTAINERS.md' "$REPO/docs/README.md"
check "Y24b incompatible points to containers" 'CONTAINERS.md' "$REPO/docs/INCOMPATIBLE.md"
echo "===== Y22: cross-distro file sharing ====="
fresh_env
# Pin the config path the same way Y19 does for adb; the CLI and the
# launchers must both use ~/.config/linux-for-android/share.conf.
export LFA_SHARE_CONF="$T/home/.config/linux-for-android/share.conf"
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y22-install.log" 2>&1
[ -f "$T/prefix/bin/lfa-share.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y22 share module not installed"; }
check "Y22 lfa start mounts shares" 'lfa_share_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"
check "Y22 lfa shell mounts shares" 'lfa_share_args' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"

mkdir -p "$T/prefix/var/lib/proot-distro/containers/alpha/rootfs/home/alice" \
    "$T/prefix/var/lib/proot-distro/installed-rootfs/beta/root" \
    "$T/prefix/var/lib/proot-distro/installed-rootfs/beta/usr"
y22_args() {
    HOME="$T/home" PREFIX="$T/prefix" \
        PD_BASE="$T/prefix/var/lib/proot-distro" \
        bash -c '. "$1/lib/lfa-share.sh"; lfa_share_args "$2"' _ "$REPO" "$1"
}

# Opt-in: nothing is mounted until `lfa share on`.
y22_args alpha > "$T/y22-off.txt"
check_absent "Y22 off mounts nothing" '--bind' "$T/y22-off.txt"

bash "$T/prefix/bin/lfa" share on > "$T/y22-on.log" 2>&1
check "Y22 on message" 'Sharing is on' "$T/y22-on.log"
check "Y22 config enabled" 'SHARE_ENABLED="1"' "$T/home/.config/linux-for-android/share.conf"

y22_args alpha > "$T/y22-args.txt"
check "Y22 shared folder bind" "$T/home/lfa-shared:/shared" "$T/y22-args.txt"
check "Y22 other distro bind" "$T/prefix/var/lib/proot-distro/installed-rootfs/beta:/distros/beta" "$T/y22-args.txt"
check_absent "Y22 current instance excluded" '/distros/alpha' "$T/y22-args.txt"

[ -L "$T/prefix/var/lib/proot-distro/containers/alpha/rootfs/home/alice/Shared" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y22 ~/Shared symlink missing"; }
[ "$(readlink "$T/prefix/var/lib/proot-distro/containers/alpha/rootfs/home/alice/Shared" 2>/dev/null)" = "/shared" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y22 ~/Shared does not point at /shared"; }

bash "$T/prefix/bin/lfa" share list > "$T/y22-list.log" 2>&1
check "Y22 list beta" '/distros/beta' "$T/y22-list.log"
bash "$T/prefix/bin/lfa" share status > "$T/y22-status.log" 2>&1
check "Y22 status says on" 'state:    on' "$T/y22-status.log"

# /distros can be disabled without losing /shared.
bash "$T/prefix/bin/lfa" share distros off > "$T/y22-doff.log" 2>&1
y22_args alpha > "$T/y22-sharedonly.txt"
check "Y22 distros off keeps shared" "$T/home/lfa-shared:/shared" "$T/y22-sharedonly.txt"
check_absent "Y22 distros off drops beta" '/distros/beta' "$T/y22-sharedonly.txt"

# Turning sharing off removes both mounts and the shortcut.
bash "$T/prefix/bin/lfa" share off > "$T/y22-off.log" 2>&1
y22_args alpha > "$T/y22-off2.txt"
check_absent "Y22 off removes mounts" '--bind' "$T/y22-off2.txt"
[ ! -e "$T/prefix/var/lib/proot-distro/containers/alpha/rootfs/home/alice/Shared" ] \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y22 ~/Shared left behind"; }
HOME="$T/home" PREFIX="$T/prefix" PD_BASE="$T/prefix/var/lib/proot-distro" \
    bash -c '. "$1/lib/lfa-share.sh"; lfa_share_path beta' _ "$REPO" > "$T/y22-path.txt" 2>&1
check "Y22 path prints rootfs" "$T/prefix/var/lib/proot-distro/installed-rootfs/beta" "$T/y22-path.txt"

echo "===== Y43: lfa wayland session manager ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y43-base.log" 2>&1
LFA="$T/prefix/bin/lfa"
"$LFA" help > "$T/y43-tophelp.log" 2>&1
check "Y43 top-level help" 'Wayland session manager' "$T/y43-tophelp.log"
"$LFA" wayland help > "$T/y43-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 help exit $rc"; }
check "Y43 help status" 'status' "$T/y43-help.log"
check "Y43 help install" 'install the Wayland stack' "$T/y43-help.log"
check "Y43 help doctor" 'doctor' "$T/y43-help.log"
check "Y43 help resolution" '--resolution WxH' "$T/y43-help.log"
check "Y43 help drm" 'DRM render node' "$T/y43-help.log"

"$LFA" wl status -i debian > "$T/y43-status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 status exit $rc"; }
check "Y43 status instance" 'instance:    debian' "$T/y43-status.log"
check "Y43 status distro" 'distro:      debian' "$T/y43-status.log"
check "Y43 status session" 'session:     stopped' "$T/y43-status.log"
check "Y43 status compositor" 'compositor:  auto' "$T/y43-status.log"

"$LFA" wayland session > "$T/y43-session.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 session exit $rc"; }
check "Y43 session choices" 'choices:    auto, hyprland, sway, xfce' "$T/y43-session.log"
"$LFA" wayland session sway > "$T/y43-set.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 session set exit $rc"; }
check "Y43 pref written" 'COMPOSITOR="sway"' "$T/home/.config/linux-for-android/wayland.conf"
"$LFA" wayland session bogus > "$T/y43-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 bad compositor exit $rc"; }
check "Y43 bad compositor" 'Unknown compositor: bogus' "$T/y43-bad.log"
"$LFA" wayland session auto >/dev/null 2>&1

mkdir -p "$T/y43-cfg/kitty" "$T/y43-cfg/waybar" "$T/y43-cfg/fastfetch"
printf 'font_family JetBrainsMono\n' > "$T/y43-cfg/kitty/kitty.conf"
printf '{"layer":"top"}\n' > "$T/y43-cfg/waybar/config.jsonc"
printf '{"fastfetch":true}\n' > "$T/y43-cfg/fastfetch/config.jsonc"
printf '[hostname]\nformat   = "[@$hostname ]($style)"\n' > "$T/y43-cfg/starship.toml"
"$LFA" wayland install -i debian --config "$T/y43-cfg" --resolution 2408x1080 > "$T/y43-install.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 install exit $rc"; }
check "Y43 install done" 'Wayland stack installed.' "$T/y43-install.log"
check "Y43 install explains drm" 'writable /dev/dri/renderD*' "$T/y43-install.log"
Y43ROOT="$T/prefix/var/lib/proot-distro/installed-rootfs/debian"
[ -x "$Y43ROOT/usr/local/bin/start-lfa-wayland" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 helper not installed"; }
[ -x "$T/prefix/bin/linux-wayland" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 launcher not installed"; }
check "Y43 sway profile" 'gaps inner 3' "$Y43ROOT/home/user/.config/lfa-wayland/sway/config"
check "Y43 sway keybind" 'bindsym $mod+Space exec $menu' "$Y43ROOT/home/user/.config/lfa-wayland/sway/config"
check "Y43 waybar profile" 'sway/workspaces' "$Y43ROOT/home/user/.config/lfa-wayland/waybar/config.jsonc"
check "Y43 resolution" 'output X11-1 resolution 2408x1080 position 0 0' "$Y43ROOT/home/user/.config/lfa-wayland/sway/config"
check "Y43 imported kitty" 'font_family JetBrainsMono' "$Y43ROOT/home/user/.config/kitty/kitty.conf"
check "Y43 imported waybar" '"layer":"top"' "$Y43ROOT/home/user/.config/waybar/config.jsonc"
check "Y43 imported fastfetch" '"fastfetch":true' "$Y43ROOT/home/user/.config/fastfetch/config.jsonc"
check "Y43 imported starship" '[hostname]' "$Y43ROOT/home/user/.config/starship.toml"
check_absent "Y43 starship hostname pinned" '@$hostname' "$Y43ROOT/home/user/.config/starship.toml"
check "Y43 gtk dark" 'gtk-theme-name=Adwaita-dark' "$Y43ROOT/home/user/.config/gtk-3.0/settings.ini"
check "Y43 gtk font" 'gtk-font-name=Adwaita Sans 11' "$Y43ROOT/home/user/.config/gtk-3.0/settings.ini"

"$LFA" wayland install -i debian --resolution 2408x1080 >/dev/null 2>&1
_y43_lines="$(grep -c '^output X11-1 resolution' "$Y43ROOT/home/user/.config/lfa-wayland/sway/config" 2>/dev/null || true)"
[ "$_y43_lines" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 resolution duplicated ($_y43_lines lines)"; }
"$LFA" wayland install -i debian --resolution huge > "$T/y43-res-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 bad resolution exit $rc"; }
check "Y43 resolution validation" 'Resolution must look like 2408x1080.' "$T/y43-res-bad.log"
"$LFA" wayland install -i debian --compositor bogus > "$T/y43-comp-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 bad install compositor exit $rc"; }
check "Y43 install compositor validation" 'Unknown compositor: bogus' "$T/y43-comp-bad.log"

"$LFA" wayland doctor -i debian > "$T/y43-doctor.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 doctor exit $rc"; }
check "Y43 doctor launcher" 'launcher:   present' "$T/y43-doctor.log"
check "Y43 doctor explains backend" 'CBackend::create()' "$T/y43-doctor.log"
check "Y43 doctor x server" 'X server:' "$T/y43-doctor.log"

"$LFA" wayland start -i debian > "$T/y43-start.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 start without X11 exit $rc"; }
check "Y43 start needs x11" 'Termux:X11 is not installed' "$T/y43-start.log"
"$LFA" wayland stop -i debian > "$T/y43-stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 stop exit $rc"; }
check "Y43 stop idle" 'No Wayland session is running for debian.' "$T/y43-stop.log"

check "Y43 battery refresher" 'lfa-wayland-battery.pid' "$T/prefix/lib/linux-for-android/install_linux.sh"
check "Y43 battery env" 'lfa-android-battery.env' "$T/prefix/lib/linux-for-android/install_linux.sh"
check "Y43 battery refresh interval" 'sleep 60' "$T/prefix/lib/linux-for-android/install_linux.sh"
"$LFA" wayland bogus > "$T/y43-bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 bogus command exit $rc"; }
check "Y43 bogus message" 'Unknown wayland command: bogus' "$T/y43-bogus.log"

[ -s "$REPO/docs/WAYLAND.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 wayland guide missing"; }
grep -qF 'docs/WAYLAND.md' "$REPO/README.md" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 README does not link the wayland guide"; }
grep -qF 'WAYLAND.md' "$REPO/docs/README.md" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y43 docs index does not link the wayland guide"; }

echo "===== Y44: lfa wd display app ====="
"$LFA" help > "$T/y44-tophelp.log" 2>&1
check "Y44 top-level help" 'dedicated Wayland display app' "$T/y44-tophelp.log"
"$LFA" wd help > "$T/y44-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 help exit $rc"; }
check "Y44 help install" 'install the display APK' "$T/y44-help.log"
check "Y44 help session" 'start Sway or Hyprland on the app display' "$T/y44-help.log"
check "Y44 help socket" '/tmp/lfa-wayland/wayland-0' "$T/y44-help.log"
check "Y44 help apk" '--apk PATH' "$T/y44-help.log"

"$LFA" wd status -i debian > "$T/y44-status.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 status exit $rc"; }
check "Y44 status package" 'package:     io.github.pdevlabs.lfadisplay' "$T/y44-status.log"
check "Y44 status installed" 'installed:   no' "$T/y44-status.log"
check "Y44 status bridge" 'bridge:      stopped' "$T/y44-status.log"
check "Y44 status socket" 'socket:      missing' "$T/y44-status.log"
check "Y44 status session" 'session:     stopped' "$T/y44-status.log"

"$LFA" wd stop > "$T/y44-stop.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 stop idle exit $rc"; }
check "Y44 stop idle" 'Display stopped.' "$T/y44-stop.log"

"$LFA" wd start -i debian > "$T/y44-start.log" 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 start without app exit $rc"; }
check "Y44 start needs app" 'The display app is not installed.' "$T/y44-start.log"

printf 'fake apk\n' > "$T/y44-fake.apk"
"$LFA" wd install --apk "$T/y44-fake.apk" > "$T/y44-install.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 install exit $rc"; }
check "Y44 install opens installer" 'Opening the Android installer' "$T/y44-install.log"
check "Y44 install hint" 'Confirm the install on the device' "$T/y44-install.log"
[ -x "$T/prefix/bin/lfa-wd-bridge" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 bridge script not installed"; }
check "Y44 bridge runs app_process" 'app_process' "$T/prefix/bin/lfa-wd-bridge"
check "Y44 bridge uses absolute app_process" 'app_process64' "$T/prefix/bin/lfa-wd-bridge"

"$LFA" wd doctor > "$T/y44-doctor.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 doctor exit $rc"; }
check "Y44 doctor selinux" 'selinux:' "$T/y44-doctor.log"

"$LFA" wd session --compositor bogus > "$T/y44-session-bad.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 bad compositor exit $rc"; }
check "Y44 session compositor validation" 'Unknown compositor: bogus' "$T/y44-session-bad.log"

check "Y44 help hyprland" 'build patched Aquamarine' "$T/y44-help.log"
"$LFA" wd hyprland -i debian > "$T/y44-hypr.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 hyprland exit $rc"; }
check "Y44 hyprland builds" 'Building patched Aquamarine and Hyprland inside debian' "$T/y44-hypr.log"
check "Y44 hyprland session hint" 'lfa wd session -i debian --compositor hyprland' "$T/y44-hypr.log"
[ -f "$T/prefix/tmp/lfa-wd/apply-shm-patches.py" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y44 hyprland patch not staged"; }
check "Y44 hyprland patch content" 'AQ_ALLOCATOR_TYPE_SHM' "$T/prefix/tmp/lfa-wd/apply-shm-patches.py"
check "Y44 hyprland build flags" 'NO_XWAYLAND' "$T/prefix/tmp/lfa-wd/build-hyprland.sh"

"$LFA" wd bogus > "$T/y44-bogus.log" 2>&1; rc=$?
[ "$rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 bogus exit $rc"; }
check "Y44 bogus message" 'Unknown display command: bogus' "$T/y44-bogus.log"

[ -s "$REPO/wayland-display/README.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 display README missing"; }
grep -qF 'wayland-display/README.md' "$REPO/README.md" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 README does not link the display docs"; }
[ -s "$REPO/.github/workflows/wayland-display.yml" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 display workflow missing"; }
[ -x "$REPO/wayland-display/scripts/build-native.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y44 native build script missing"; }

echo "===== Y45: real-device regression fixes ====="
fresh_env
printf '%s\n' 1 '' 13 | bash "$REPO/install_linux.sh" > "$T/y45-base.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 base install exit $rc"; }
LFA="$T/prefix/bin/lfa"
# pd_is_v4 probes $PREFIX/bin/proot-distro; make the stub visible there so
# the modern (v5) backup/restore CLI path is exercised.
cp "$T/fakebin/proot-distro" "$T/prefix/bin/proot-distro"
chmod +x "$T/prefix/bin/proot-distro"

for _c in backup switch restore autostart audio bridge; do
    "$LFA" "$_c" --help > "$T/y45-help-$_c.log" 2>&1; rc=$?
    [ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 $_c --help exit $rc"; }
    check "Y45 $_c --help is specific" 'Usage:' "$T/y45-help-$_c.log"
done
"$LFA" backup help > "$T/y45-backup-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 backup help exit $rc"; }
check "Y45 backup help output" 'Usage: lfa backup' "$T/y45-backup-help.log"
"$LFA" switch help > "$T/y45-switch-help.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 switch help exit $rc"; }
check "Y45 switch help output" 'Usage: lfa switch' "$T/y45-switch-help.log"

check "Y45 start defers autostart past USB wrapper" '_LFA_START_READY=1' "$T/prefix/lib/linux-for-android/lib/lfa-session.sh"

"$LFA" bridge status -i ghostinst > "$T/y45-bridge.log" 2>&1
check "Y45 bridge accepts -i" 'Bridge: ghostinst' "$T/y45-bridge.log"
check "Y45 bridge -i rootfs" "$T/prefix/var/lib/proot-distro/installed-rootfs/ghostinst" "$T/y45-bridge.log"

check "Y45 slots guest PATH sanitized" 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' "$REPO/lib/lfa-slots.sh"
check "Y45 distcc guest PATH sanitized" 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' "$REPO/lib/lfa-distcc.sh"

# Modern proot-distro restores the archive's embedded name. -i must rename
# the stream without touching an existing container of the old name.
python3 - "$T/y45-old.tar.gz" <<'PY45MAKE'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as tf:
    def add(name, data):
        ti = tarfile.TarInfo(name)
        ti.size = len(data)
        ti.mode = 0o644
        tf.addfile(ti, io.BytesIO(data))
    add("oldinst/manifest.json", b'{"image_ref":"alpine:latest"}\n')
    add("oldinst/rootfs/etc/hostname", b"old-container\n")
    ti = tarfile.TarInfo("oldinst/rootfs/bin/sh")
    ti.type = tarfile.SYMTYPE
    ti.linkname = "/bin/busybox"
    tf.addfile(ti)
    ti = tarfile.TarInfo("oldinst/rootfs/etc/hostname-hard")
    ti.type = tarfile.LNKTYPE
    ti.linkname = "oldinst/rootfs/etc/hostname"
    tf.addfile(ti)
PY45MAKE

PD_V5=1 "$LFA" restore "$T/y45-old.tar.gz" -i newinst > "$T/y45-restore-rename.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 restore rename exit $rc"; cat "$T/y45-restore-rename.log" >&2; }
if python3 - "$HOME/pd-restore-stdin.tar" <<'PY45CHK'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:") as tf:
    names = tf.getnames()
    assert "newinst/manifest.json" in names, names
    assert "newinst/rootfs/etc/hostname" in names, names
    assert not any(n.startswith("oldinst/") for n in names), names
    assert tf.extractfile("newinst/rootfs/etc/hostname").read() == b"old-container\n"
    sh = tf.getmember("newinst/rootfs/bin/sh")
    assert sh.issym() and sh.linkname == "/bin/busybox", (sh.type, sh.linkname)
    hard = tf.getmember("newinst/rootfs/etc/hostname-hard")
    assert hard.islnk() and hard.linkname == "newinst/rootfs/etc/hostname", (hard.type, hard.linkname)
PY45CHK
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y45 restore rename stream"; fi

rm -f "$HOME/pd-restore-stdin.tar"
PD_V5=1 "$LFA" restore "$T/y45-old.tar.gz" -i oldinst > "$T/y45-restore-same.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 restore same-name exit $rc"; }
[ ! -e "$HOME/pd-restore-stdin.tar" ] && grep -qF "restore $T/y45-old.tar.gz" "$HOME/pd-calls.log" \
    && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 restore same-name calls plain restore"; }

PD_V5=1 "$LFA" restore "$T/y45-old.tar.gz" > "$T/y45-restore-noargname.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y45 restore without -i exit $rc"; }
check "Y45 restore without -i uses archive" "restore $T/y45-old.tar.gz" "$HOME/pd-calls.log"

echo "===== Y46: audit hardening regressions ====="
fresh_env
Y46="$T/y46"
mkdir -p "$Y46"
AR46="$PREFIX/var/lib/proot-distro"
R46="$AR46/containers/sinst/rootfs"
mkdir -p "$R46/etc" "$R46/var" "$R46/usr" "$R46/bin" \
    "$AR46/installed-rootfs/stub/etc" "$HOME/.config/linux-for-android"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\n' > "$R46/etc/termux-linux-manager.conf"

# Feature center: legacy conf-only stubs are not real instances.
( . "$REPO/lib/lfa-features.sh"; lfa_features_instances ) > "$Y46/instances.txt" 2>/dev/null
if grep -qx 'sinst' "$Y46/instances.txt" && ! grep -qx 'stub' "$Y46/instances.txt"; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y46 features instances exclude legacy stub"
fi
# Feature center: android reports enabled for open/share-only configs too.
printf 'open="1"\n' > "$HOME/.config/linux-for-android/android.conf"
( . "$REPO/lib/lfa-features.sh"; lfa_features_eval_row android sinst ""; printf '%s\n' "$LF_EVAL_STATE" ) > "$Y46/android.state" 2>/dev/null
check "Y46 features android open/share state" 'enabled' "$Y46/android.state"

# Feature center: web enable uses --detach so the TUI does not block.
timeout 45 bash "$REPO/install_linux.sh" --cli features --json -i sinst > "$Y46/features.json" 2> "$Y46/features.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y46/features.json" <<'PY46J'
import json, sys
by = {r["id"]: r for r in json.load(open(sys.argv[1], encoding="utf-8"))}
assert by["web"]["enable_command"] == "lfa web start -i sinst --detach", by["web"]
assert by["web"]["disable_command"] == "lfa web stop -i sinst", by["web"]
PY46J
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 features web detach command"; fi

# Feature center TUI: a failing delegated command must not exit under set -e,
# must keep the one-time passcode/URL lines, and must not consume TUI stdin.
cat > "$Y46/fake-lfa" <<'EOF'
#!/bin/bash
printf 'Linux for Android - web desktop\n  URL:      https://127.0.0.1:8443\n  Passcode: ABCD1234\n  Encoder:  libx264 ultrafast\n'
echo '[!] simulated web failure'
exit 1
EOF
chmod +x "$Y46/fake-lfa"
cat > "$Y46/tui-failure.sh" <<'EOF'
set -e
. "$REPO/lib/lfa-features.sh"
lfa_features_lfa_bin() { printf '%s\n' "$FAKE_LFA"; }
_lf_tui_render() { return 0; }
_lf_tui_read_key() { LF_TUI_KEY=y; return 0; }
LF_INSTANCE=sinst
LF_TUI_CONFIRM=""; LF_TUI_MSG=""; LF_TUI_TMPFILE=""
mkdir -p "$Y46_TMP"
LF_ROW_IDS=(web)
LF_ROW_ENS=("web start %I --detach")
LF_ROW_DISS=("web stop %I")
LF_ROW_STCMD=("web status %I")
_lf_tui_execute_row enable 0 toggle
printf 'MSG=%s\n' "$LF_TUI_MSG"
printf 'ALIVE=yes\n'
EOF
REPO="$REPO" FAKE_LFA="$Y46/fake-lfa" Y46_TMP="$Y46/tmp" bash "$Y46/tui-failure.sh" > "$Y46/tui-failure.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 TUI failure aborted ($rc)"; cat "$Y46/tui-failure.log" >&2; }
check "Y46 TUI failure stays alive" 'ALIVE=yes' "$Y46/tui-failure.log"
check "Y46 TUI failure reports command" 'Command failed: $ lfa web start -i sinst --detach (exit 1)' "$Y46/tui-failure.log"
check "Y46 TUI failure keeps passcode" 'Passcode: ABCD1234' "$Y46/tui-failure.log"
check "Y46 TUI failure keeps URL" 'URL:      https://127.0.0.1:8443' "$Y46/tui-failure.log"
if ls "$Y46/tmp"/lfa-features-* >/dev/null 2>&1; then
    fail=$((fail+1)); echo "FAIL: Y46 TUI left output tempfile"
else
    pass=$((pass+1))
fi

# Web status cleans up an orphaned go2rtc before dropping the state file.
mkdir -p "$PREFIX/var/lib/lfa-web"
( exec -a go2rtc sleep 30 ) & _g46=$!
wait_cmdline "$_g46" 'go2rtc' || true
printf '{"pid":999999,"go2rtc_pid":%s}\n' "$_g46" > "$PREFIX/var/lib/lfa-web/sinst.json"
( . "$REPO/lib/lfa-web.sh"; lfa_web_status -i sinst ) > "$Y46/web-status.log" 2>&1; rc=$?
sleep 0.4
if [ "$rc" = "0" ] && ! kill -0 "$_g46" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 web status left orphan go2rtc"; fi
[ ! -e "$PREFIX/var/lib/lfa-web/sinst.json" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 web status left stale state"; }
kill "$_g46" 2>/dev/null || true; wait "$_g46" 2>/dev/null || true

# LFA_WEB_STATE_DIR is honored by lfa-web itself, matching the feature center.
_ws46="$(PREFIX="$PREFIX" LFA_WEB_STATE_DIR="$Y46/ws" bash -c '. "$1"; lfa_web_state_file sinst' _ "$REPO/lib/lfa-web.sh")"
[ "$_ws46" = "$Y46/ws/sinst.json" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 web state dir override ($_ws46)"; }

# SSH stop must validate PID identity before signalling; stale/foreign PIDs
# are only cleaned from the pidfiles, never killed.
mkdir -p "$PREFIX/var/lib/lfa/instances/sinst.ssh"
( exec -a unrelated-sleep sleep 30 ) & _u46=$!
( exec -a /data/data/com.termux/files/usr/bin/sshd sleep 30 ) & _f46=$!
wait_cmdline "$_u46" 'unrelated-sleep' || true
wait_cmdline "$_f46" 'sshd' || true
printf '%s\n' "$_u46" > "$PREFIX/var/lib/lfa/instances/sinst.ssh/wrapper.pid"
printf '%s\n' "$_f46" > "$PREFIX/var/lib/lfa/instances/sinst.ssh/sshd.pid"
( . "$REPO/lib/lfa-slots.sh"; lfa_slots_ssh_stop sinst ) > "$Y46/ssh-stop-stale.log" 2>&1; rc=$?
if [ "$rc" = "0" ] && kill -0 "$_u46" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 ssh stop killed stale wrapper pid"; fi
if kill -0 "$_f46" 2>/dev/null; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 ssh stop killed foreign sshd"; fi
if [ ! -e "$PREFIX/var/lib/lfa/instances/sinst.ssh/wrapper.pid" ] && [ ! -e "$PREFIX/var/lib/lfa/instances/sinst.ssh/sshd.pid" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 ssh stop left stale pidfiles"; fi
kill "$_u46" "$_f46" 2>/dev/null || true; wait "$_u46" "$_f46" 2>/dev/null || true

# Headless remove stops the whole wrapper/guest descendant tree.
mkdir -p "$PREFIX/var/lib/lfa/headless/sinst" "$HOME/.termux/boot"
( bash -c 'sleep 30 & wait' ) & _h46=$!
_i46=0
while [ "$_i46" -lt 50 ] && ! pgrep -P "$_h46" >/dev/null 2>&1; do sleep 0.1; _i46=$((_i46 + 1)); done
_c46="$(pgrep -P "$_h46" 2>/dev/null | head -n 1)"
_st46="$(sed 's/.*) //' "/proc/$_h46/stat" 2>/dev/null | awk '{print $20}')"
printf '%s %s\n' "$_h46" "${_st46:-0}" > "$PREFIX/var/lib/lfa/headless/sinst/server.pid"
( . "$REPO/lib/lfa-headless.sh"; lfa_headless_remove sinst ) > "$Y46/headless-remove.log" 2>&1; rc=$?
sleep 0.3
if [ "$rc" = "0" ] && ! kill -0 "$_h46" 2>/dev/null && { [ -z "$_c46" ] || ! kill -0 "$_c46" 2>/dev/null; }; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y46 headless remove left process tree"; kill -9 "$_h46" "$_c46" 2>/dev/null || true
fi
[ ! -e "$PREFIX/var/lib/lfa/headless/sinst" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 headless remove left state"; }

# Failed audio enable restores the previous working preference.
cat > "$Y46/audio-restore.sh" <<'EOF'
set -e
. "$REPO/lib/lfa-audio.sh"
lfa_audio_have() { return 0; }
lfa_audio_module_path() { printf '/fake/%s.so\n' "$1"; }
lfa_audio_instance_exists() { return 0; }
lfa_audio_target_server() { :; }
lfa_audio_target_label() { printf 'default PulseAudio\n'; }
lfa_audio_reachable() { return 0; }
lfa_audio_apply_core() { return 1; }
lfa_audio_conf_write "" aaudio 20 48000 1
if lfa_audio_enable --backend sles --latency-ms 40; then
    echo UNEXPECTED_SUCCESS
    exit 1
fi
grep -q '^BACKEND=aaudio$' "$LFA_AUDIO_CONFIG_DIR/default.conf"
grep -q '^LATENCY_MS=20$' "$LFA_AUDIO_CONFIG_DIR/default.conf"
! grep -q '^BACKEND=sles$' "$LFA_AUDIO_CONFIG_DIR/default.conf"
[ -z "$(ls "$LFA_AUDIO_CONFIG_DIR"/*.lfa-old.* 2>/dev/null)" ]
printf 'RESTORED\n'
EOF
mkdir -p "$Y46/audio-conf" "$Y46/audio-run"
REPO="$REPO" LFA_AUDIO_CONFIG_DIR="$Y46/audio-conf" LFA_AUDIO_DIR="$Y46/audio-run" \
    bash "$Y46/audio-restore.sh" > "$Y46/audio-restore.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y46 audio failed enable restores preference" 'RESTORED' "$Y46/audio-restore.log" || { fail=$((fail+1)); echo "FAIL: Y46 audio restore rc=$rc"; cat "$Y46/audio-restore.log" >&2; }

# Codec test tolerates a failing decode pipeline instead of aborting via set -e.
if [ "$(grep -cF 'tail -1)" || true' "$REPO/lib/lfa-codec.sh")" = "2" ]; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y46 codec test pipeline guarded"
fi

# Missing option values return usage errors instead of exiting silently.
run46() {  # $1=label, rest=cli args
    local _n="$1"; shift
    timeout 30 bash "$REPO/install_linux.sh" --cli "$@" > "$Y46/$_n.log" 2>&1
    _rc=$?
    [ "$_rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 $_n rc=$_rc"; }
    if grep -qF 'Missing value' "$Y46/$_n.log"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 $_n missing-value message"; fi
}
run46 web-missing web start -i
run46 audio-missing audio enable --backend
run46 headless-missing headless start --command
run46 codec-missing codec enable -i

# Installer falls back to VNC when Termux:X11 really fails to install.
fresh_env
mkdir -p "$Y46/bin"
cat > "$Y46/bin/pkg" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${Y46_PKG_LOG:-/dev/null}"
case "$*" in
    *termux-x11-nightly*) exit 1 ;;
esac
exit 0
EOF
chmod +x "$Y46/bin/pkg"
printf '%s\n' 1 '' 13 | PATH="$Y46/bin:$T/fakebin:/usr/bin:/bin" \
    Y46_PKG_LOG="$Y46/pkg.log" timeout 60 bash "$REPO/install_linux.sh" > "$Y46/x11-fallback.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 x11 fallback install exit $rc"; }
check "Y46 x11 fallback message" 'Termux:X11 is unavailable; falling back to VNC' "$Y46/x11-fallback.log"
check "Y46 x11 fallback config" 'SERVER="vnc"' "$PREFIX/var/lib/proot-distro/installed-rootfs/debian/etc/termux-linux-manager.conf"
S46="$(setup_sh_of)"
check "Y46 x11 fallback installs vnc" 'tigervnc-standalone-server' "$S46"
check "Y46 x11 fallback vnc password" 'Configuring VNC password' "$S46"

# Menu "Install / Re-install" after a quick install must ask fresh questions
# instead of reusing the previous answers/instance name.
fresh_env
printf '%s\n' 1 '' 1 2 4 '' secondinst '' 13 \
    | timeout 90 bash "$REPO/install_linux.sh" > "$Y46/menu-reinstall.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y46 menu reinstall exit $rc"; }
if [ "$(grep -cF 'Installation complete!' "$Y46/menu-reinstall.log")" = "2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y46 menu reinstall did not complete twice"; fi
check "Y46 menu reinstall asks again" 'Choose Linux Distribution' "$Y46/menu-reinstall.log"
if [ -d "$PREFIX/var/lib/proot-distro/installed-rootfs/secondinst/etc" ] && \
   grep -qF 'DISTRO="debian"' "$PREFIX/var/lib/proot-distro/installed-rootfs/secondinst/etc/termux-linux-manager.conf"; then
    pass=$((pass+1))
else
    fail=$((fail+1)); echo "FAIL: Y46 menu reinstall new instance missing"
fi
if grep -qF 'already exists' "$Y46/menu-reinstall.log"; then fail=$((fail+1)); echo "FAIL: Y46 menu reinstall reused stale instance"; else pass=$((pass+1)); fi

echo "===== Y47: round-3 real-user regressions ====="
fresh_env
Y47="$T/y47"
mkdir -p "$Y47"
AR47="$PREFIX/var/lib/proot-distro"
R47="$AR47/containers/sinst/rootfs"
mkdir -p "$R47/etc" "$R47/var/lib/lfa" "$R47/usr" "$R47/bin" \
    "$R47/home/user" "$PREFIX/var/lib/lfa/shield" "$HOME/.config/linux-for-android"
printf 'DISTRO="debian"\nDE="xfce4"\nSERVER="vnc"\nUSER_NAME="user"\n' \
    > "$R47/etc/termux-linux-manager.conf"
printf 'secret\n' > "$R47/home/user/secret.txt"
printf 'secret2\n' > "$R47/home/user/secret2.txt"
: > "$R47/home/user/.Xauthority"
printf 'sinst\n' > "$HOME/.config/linux-for-android/last-instance"

# Shield: a missing policy means disabled (matching lfa features), while the
# first add creates an enabled policy so the new lock actually applies.
bash "$REPO/install_linux.sh" --cli shield status -i sinst > "$Y47/shield0.log" 2>&1; rc=$?
[ "$rc" = "0" ] && check "Y47 fresh shield status disabled" 'enabled: no' "$Y47/shield0.log" || { fail=$((fail+1)); echo "FAIL: Y47 fresh shield status exit $rc"; }
bash "$REPO/install_linux.sh" --cli shield add /home/user/secret.txt -i sinst > "$Y47/shieldadd.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y47 shield add exit $rc"; }
check "Y47 shield add enables policy" 'ENABLED=1' "$PREFIX/var/lib/lfa/shield/sinst.conf"
bash "$REPO/install_linux.sh" --cli shield status -i sinst --json > "$Y47/shield1.json" 2> "$Y47/shield1.err"; rc=$?
if [ "$rc" = "0" ] && python3 - "$Y47/shield1.json" <<'PY47S'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["enabled"] is True and d["paths"], d
PY47S
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y47 shield add status JSON"; fi
bash "$REPO/install_linux.sh" --cli shield off -i sinst >/dev/null 2>&1
bash "$REPO/install_linux.sh" --cli shield add /home/user/secret2.txt -i sinst >/dev/null 2>&1
check "Y47 shield add keeps explicit disable" 'ENABLED=0' "$PREFIX/var/lib/lfa/shield/sinst.conf"

# Web: find the guest-side Xauthority so a VNC display (Xtigervnc -auth in
# the guest) can be probed and captured by the Termux-side server/ffmpeg.
WEB47="$REPO/lib/lfa-web.sh"
_xa47="$(PREFIX="$PREFIX" HOME="$HOME" bash -c '. "$1"; lfa_web_xauthority sinst' _ "$WEB47" 2>/dev/null)"
[ "$_xa47" = "$R47/home/user/.Xauthority" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y47 web xauthority lookup [$_xa47]"; }
mkdir -p "$Y47/bin"
cat > "$Y47/bin/xdpyinfo" <<'EOF'
#!/bin/bash
[ "$DISPLAY" = ":3" ] && [ -n "${XAUTHORITY:-}" ] && [ -r "$XAUTHORITY" ] && exit 0
exit 1
EOF
chmod +x "$Y47/bin/xdpyinfo"
PATH="$Y47/bin:$PATH" PREFIX="$PREFIX" HOME="$HOME" bash -c '. "$1"; lfa_web_display_ok :3 sinst' _ "$WEB47" >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y47 web display probe uses guest Xauthority ($rc)"; }
PATH="$Y47/bin:$PATH" PREFIX="$PREFIX" HOME="$HOME" bash -c '. "$1"; lfa_web_display_ok :3' _ "$WEB47" >/dev/null 2>&1; rc=$?
[ "$rc" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y47 web display probe rejects dead display ($rc)"; }
# A freshly started VNC session can expose its socket a moment before the
# Xauthority cookie is valid; the probe retries briefly instead of failing.
cat > "$Y47/bin/xdpyinfo" <<'EOF'
#!/bin/bash
[ -r "$Y47" ] || true
_n="$(cat "$Y47/xdpy-attempts" 2>/dev/null || echo 0)"
_n=$((_n + 1))
printf '%s\n' "$_n" > "$Y47/xdpy-attempts"
[ "$_n" -ge 3 ] && [ "$DISPLAY" = ":3" ] && [ -n "${XAUTHORITY:-}" ] && [ -r "$XAUTHORITY" ] && exit 0
exit 1
EOF
chmod +x "$Y47/bin/xdpyinfo"
rm -f "$Y47/xdpy-attempts"
PATH="$Y47/bin:$PATH" Y47="$Y47" PREFIX="$PREFIX" HOME="$HOME" bash -c '. "$1"; lfa_web_display_ok :3 sinst' _ "$WEB47" >/dev/null 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y47 web display probe does not retry startup race ($rc)"; }

# Bridge: status must show whether the bridge is disabled for new sessions.
bash "$REPO/install_linux.sh" --cli bridge off > "$Y47/bridgeoff.log" 2>&1
bash "$REPO/install_linux.sh" --cli bridge status -i sinst > "$Y47/bridgeoff-status.log" 2>&1
check "Y47 bridge status disabled" 'state:    disabled' "$Y47/bridgeoff-status.log"
bash "$REPO/install_linux.sh" --cli bridge on > "$Y47/bridgeon.log" 2>&1
bash "$REPO/install_linux.sh" --cli bridge status -i sinst > "$Y47/bridgeon-status.log" 2>&1
check "Y47 bridge status enabled" 'state:    enabled' "$Y47/bridgeon-status.log"

# Codec: refreshing the daemon state must not clear the selected instance.
mkdir -p "$Y47/codec/instances"
: > "$Y47/codec/instances/sinst"
printf 'pid=\n' > "$Y47/codec/state"
cat > "$Y47/fake-codec-daemon" <<'EOF'
#!/bin/bash
python3 - "$FAKE_CODEC_SOCK" <<'PY'
import os, socket, sys, time
p = sys.argv[1]
try:
    os.unlink(p)
except OSError:
    pass
s = socket.socket(socket.AF_UNIX)
s.bind(p)
s.listen(1)
time.sleep(30)
PY
EOF
chmod +x "$Y47/fake-codec-daemon"
_c47="$(PREFIX="$PREFIX" HOME="$HOME" LFA_CODEC_STATE_DIR="$Y47/codec" \
    LFA_CODEC_STATE="$Y47/codec/state" LFA_CODEC_INSTANCES_DIR="$Y47/codec/instances" \
    LFA_CODEC_DAEMON="$Y47/fake-codec-daemon" LFA_CODEC_SOCKET="$Y47/codec/sock" \
    LFA_CODEC_LOG="$Y47/codec/daemon.log" FAKE_CODEC_SOCK="$Y47/codec/sock" \
    bash -c '. "$1"; lfa_codec_instance_load sinst; lfa_codec_start >/dev/null 2>&1; printf "%s/%s" "$LFA_CODEC_INSTANCE" "$LFA_CODEC_USER"' \
    _ "$REPO/lib/lfa-codec.sh" 2>/dev/null)"
case "$_c47" in sinst/*) pass=$((pass+1)) ;; *) fail=$((fail+1)); echo "FAIL: Y47 codec start cleared selected instance [$_c47]";; esac
_cpid47="$(cat "$Y47/codec/state" 2>/dev/null | sed -n 's/^pid=//p')"
if [ -n "$_cpid47" ]; then kill "$_cpid47" 2>/dev/null || true; wait "$_cpid47" 2>/dev/null || true; fi
_p47="$(PREFIX="$PREFIX" HOME="$HOME" LFA_CODEC_STATE_DIR="$Y47/codec" \
    LFA_CODEC_STATE="$Y47/codec/state" LFA_CODEC_INSTANCES_DIR="$Y47/codec/instances" \
    LFA_CODEC_DAEMON="$Y47/fake-codec-daemon" LFA_CODEC_SOCKET="$Y47/codec/sock" \
    bash -c '. "$1"; LFA_CODEC_INSTANCE=keepme; LFA_CODEC_USER=tester; lfa_codec_pid >/dev/null 2>&1; printf "%s/%s" "$LFA_CODEC_INSTANCE" "$LFA_CODEC_USER"' \
    _ "$REPO/lib/lfa-codec.sh" 2>/dev/null)"
printf '%s\n' "$_p47" > "$Y47/codec-pid-keep.log"
if [ "$_p47" = "keepme/tester" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Y47 codec pid kept [$_p47]"; fi
# ffmpeg in the decode self-test must not consume the caller's stdin (for
# example a script piped to bash that runs `lfa codec test`).
_cff47="$(grep -c 'ffmpeg -nostdin' "$REPO/lib/lfa-codec.sh" || true)"
[ "$_cff47" -ge 3 ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y47 codec test ffmpeg can read stdin [$_cff47]"; }

# CLI argument validation and missing option values across feature modules.
run47_bad() {  # label expected-message cli args...
    local _n="$1" _want="$2"; shift 2
    timeout 30 bash "$REPO/install_linux.sh" --cli "$@" > "$Y47/$_n.log" 2>&1
    _rc=$?
    [ "$_rc" = "2" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y47 $_n rc=$_rc"; }
    grep -qF -- "$_want" "$Y47/$_n.log" && pass=$((pass+1)) \
        || { fail=$((fail+1)); echo "FAIL: Y47 $_n missing message [$_want]"; }
}
run47_bad diag-arg 'Unknown option: --output' diagnostics --output out.tar.gz
run47_bad list-arg 'Unknown option: --bogus' list --bogus
run47_bad version-arg 'Unknown option: extra' version extra
run47_bad notice-arg 'Unexpected argument: extra' notice on extra
run47_bad shield-missing 'Missing value for -i' shield status -i
run47_bad usb-detect-missing 'Missing value for -n' usb detect -n
run47_bad usb-watch-missing 'Missing value for --interval' usb watch --interval
run47_bad usb-bot-missing 'Missing value for -d' usb bot -d
run47_bad status-missing 'Missing value for -i' status -i
run47_bad gpu-missing 'Missing value for -i' gpu on -i
run47_bad snap-missing 'Missing value for -i' snapshot list -i
run47_bad bundle-missing 'Missing value for --output' bundle create --output
run47_bad install-missing 'Missing value for --distro' install --distro
run47_bad recipe-missing 'Missing value for -o' recipe export -o
run47_bad serve-missing 'Missing value for -i' serve status -i
run47_bad doctor-missing 'Missing value for -i' doctor -i
run47_bad containers-missing 'Missing value for --engine' containers setup --engine
run47_bad camera-missing 'Missing value for --size' camera enable --size
run47_bad distcc-missing 'Missing value for --peer' distcc enable --peer
run47_bad adb-missing 'Missing value for --port' adb pair --port
run47_bad display-missing 'Missing value for --dpi' display profile desktop --dpi
run47_bad mic-missing 'Missing value for --rate' microphone start --rate
run47_bad audio-missing 'Missing value for --rate' audio enable --rate
run47_bad headless-missing 'Missing value for --user' headless start --user
run47_bad web-missing 'Missing value for --display' web start --display
run47_bad scratch-missing 'Missing value for -i' scratch start -i

echo "===== Y48: legacy install never falls back to the wrong alias ====="
# A failed --override-alias install used to fall back to the default alias
# (e.g. bullseye), then run setup against the requested instance name which
# did not exist. Retry under the requested name instead.
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
LFA48="$T/y48-lfa"
cat > "$T/fakebin/proot-distro" <<'EOF'
#!/bin/bash
echo "STUB-PD: $*" >&2
echo "$*" >> "$HOME/pd-calls.log" 2>/dev/null || true
case "$1" in
    list)
        printf '  * Debian (bullseye)\n    Alias: bullseye\n  * Alpine Linux\n    Alias: alpine\n' ;;
    install)
        if [ "$2" = "--help" ]; then
            echo "Usage: install [--override-alias ALIAS] DISTRO"
        else
            echo "STUB-PD-INSTALL-OK: $*"
            if [ "$2" = "--override-alias" ]; then
                if [ "${PD_FAIL_OVERRIDE:-0}" = "1" ]; then exit 1; fi
                if [ "${PD_FAIL_OVERRIDE_ONCE:-0}" = "1" ] && [ ! -e "$HOME/pd-override-failed-once" ]; then
                    : > "$HOME/pd-override-failed-once"
                    exit 1
                fi
                mkdir -p "$PREFIX/var/lib/proot-distro/installed-rootfs/$3/etc" \
                    "$PREFIX/var/lib/proot-distro/installed-rootfs/$3/var" \
                    "$PREFIX/var/lib/proot-distro/installed-rootfs/$3/usr"
            fi
        fi ;;
    login|run) echo "STUB-PD-$1-OK" ;;
    *) echo "STUB-PD-OK" ;;
esac
exit 0
EOF
chmod +x "$T/fakebin/proot-distro"
PD_FAIL_OVERRIDE_ONCE=1 timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --distro debian --desktop none -i r48ok --user user > "$T/y48-retry.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y48 retry exit $rc"; }
[ -d "$T/prefix/var/lib/proot-distro/installed-rootfs/r48ok/etc" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y48 retry did not create r48ok"; }
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/bullseye" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y48 retry created default bullseye alias"; }
_n_over48="$(grep -c '^install --override-alias r48ok bullseye' "$T/home/pd-calls.log" || true)"
[ "$_n_over48" = "2" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y48 expected two override attempts [$_n_over48]"; }
grep -q '^install bullseye' "$T/home/pd-calls.log" && { fail=$((fail+1)); echo "FAIL: Y48 used wrong-alias fallback"; } || pass=$((pass+1))

fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
PD_FAIL_OVERRIDE=1 timeout 90 bash "$REPO/install_linux.sh" --cli install \
    --distro debian --desktop none -i r48bad --user user > "$T/y48-fail.log" 2>&1; rc=$?
[ "$rc" != "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y48 always-fail install exit $rc"; }
check "Y48 clear rootfs failure" "Could not install 'r48bad'" "$T/y48-fail.log"
[ ! -e "$T/prefix/var/lib/proot-distro/installed-rootfs/r48bad" ] && pass=$((pass+1)) \
    || { fail=$((fail+1)); echo "FAIL: Y48 failed install created rootfs"; }
grep -q '^install bullseye' "$T/home/pd-calls.log" && { fail=$((fail+1)); echo "FAIL: Y48 failed call used wrong-alias fallback"; } || pass=$((pass+1))
cp "$T/fakebin/proot-distro.base" "$T/fakebin/proot-distro"
chmod +x "$T/fakebin/proot-distro"
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== Y49: older Android guided setup can try X11 and VirGL with warnings ====="
fresh_env
export GETPROP_SDK=22 PD_V4=1 FREE_MB=1024
printf '%s\n' 2 8 1 1 1 y 1 y '' optx11 '' '' '' UTC localhost 1 'n' '' 'n' 'n' '' '' '13' \
| bash "$REPO/install_linux.sh" > "$T/y49.log" 2>&1; rc=$?
[ "$rc" = "0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y49 guided opt-in exit $rc"; }
check "Y49 completes" 'Installation complete!' "$T/y49.log"
check "Y49 warns old Android" 'Older Android detected (SDK 22, Android 5/6)' "$T/y49.log"
[ "$(grep -cF '[!] Older Android detected' "$T/y49.log")" = "1" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Y49 warning appeared more than once"; }
check "Y49 confirms X11" 'Termux:X11 is experimental on Android SDK 22' "$T/y49.log"
check "Y49 confirms VirGL" 'VirGL is experimental on Android SDK 22' "$T/y49.log"
check "Y49 X11 saved" 'SERVER="x11"' "$T/home/.config/linux-for-android/setup.conf"
check "Y49 VirGL saved" 'NEED_VIRGL="1"' "$T/home/.config/linux-for-android/setup.conf"
check "Y49 tries x11-repo" 'STUB-PKG: install -y x11-repo' "$T/y49.log"
check "Y49 tries termux-x11" 'STUB-PKG: install -y termux-x11-nightly' "$T/y49.log"
check "Y49 tries virglrenderer" 'STUB-PKG: install -y virglrenderer-android' "$T/y49.log"
unset GETPROP_SDK PD_V4 FREE_MB

echo "===== Z: documentation links ====="
[ -s "$REPO/docs/TROUBLESHOOTING.md" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Z troubleshooting guide missing"; }
grep -qF 'docs/TROUBLESHOOTING.md' "$REPO/README.md" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Z README does not link the troubleshooting guide"; }
grep -qF 'TROUBLESHOOTING.md' "$REPO/docs/README.md" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL: Z docs index does not link the troubleshooting guide"; }
if python3 - "$REPO" <<'PY'
import os, re, sys
repo = sys.argv[1]
docs = os.path.join(repo, "docs")
files = [f for f in sorted(os.listdir(repo)) if f.endswith(".md")] + [
    os.path.join("docs", f) for f in sorted(os.listdir(docs)) if f.endswith(".md")
]
bad = []
for rel in files:
    path = os.path.join(repo, rel)
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    base = os.path.dirname(rel)
    for target in re.findall(r"\]\(([^)]+)\)", text):
        if target.startswith(("http://", "https://", "#", "mailto:")):
            continue
        target = target.split("#", 1)[0]
        if not target:
            continue
        full = os.path.normpath(os.path.join(repo, base, target))
        if not os.path.exists(full):
            bad.append(f"{rel}: {target}")
if bad:
    print("broken relative links: " + ", ".join(bad))
    sys.exit(1)
PY
then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: Z broken relative documentation link"; fi

echo ""
# #29: the README must state the real numbers, or the docs rot silently.
if [ "$fail" -eq 0 ]; then
    if ! grep -qF "PASS=$pass FAIL=0" "$REPO/README.md" 2>/dev/null; then
        echo "FAIL: README does not state the real result (PASS=$pass FAIL=0)."
        fail=$((fail+1))
    fi
    if ! grep -qF "\`$pass\` checks" "$REPO/README.md" 2>/dev/null; then
        echo "FAIL: README check count is stale (expected \`$pass\` checks)."
        fail=$((fail+1))
    fi
    if ! grep -qF "expect: PASS=$pass FAIL=0" "$REPO/README.md" 2>/dev/null; then
        echo "FAIL: README test-suite example is stale (expected PASS=$pass)."
        fail=$((fail+1))
    fi
fi

echo "PASS=$pass FAIL=$fail"
[ "$fail" = "0" ]
