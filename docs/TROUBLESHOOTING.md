# Linux for Android troubleshooting guide

This is the long-form troubleshooting guide. The [README](../README.md) has the
short answers and the [known issues](../issues.md) list has every defect and
limitation; this page explains how to diagnose a failure, what the error
means inside proot, and how to verify the fix.

Everything here is for the manager (v1.7.x) running in Termux on Android.
Commands that say *inside the distro* are run in a guest shell opened by
choosing Root terminal in `lfa start` (or running `lfa shell --root`). Commands that say
*in Termux* are run before you enter the distro.

> Before you change anything: run `./install_linux.sh --diagnostics`.
> It writes `~/lfa-diagnostics-<date>.tar.gz` with the version, device, free
> space, installed instances, display processes, logs and redacted configs.
> Passwords and tokens are removed. If a fix makes things worse, you still
> have the evidence.

## Find your symptom

| What you see | Go to |
|---|---|
| Installer exits immediately, unknown option, permission denied | [§2.1](#21-installer-exits-immediately-or-will-not-start) |
| Download fails, checksum mismatch, `git clone` fails | [§2.2](#22-download-or-checksum-failure) |
| "Not enough free space" | [§2.3](#23-not-enough-free-space) |
| Red `apt`/`dpkg` noise during install | [§2.4](#24-red-apt-and-dpkg-output-during-install) |
| `dpkg: requested operation requires superuser privilege` | [§2.5](#25-dpkg-requested-operation-requires-superuser-privilege) |
| `unknown system group 'messagebus' in statoverride` | [§2.6](#26-unknown-system-group-messagebus-in-statoverride) |
| `snapd` will not configure (`CAP_SETFCAP`) | [§2.7](#27-snapd-will-not-configure) |
| Install looks frozen at an icon theme | [§2.8](#28-install-looks-frozen) |
| Install was interrupted or the phone rebooted | [§2.9](#29-install-was-interrupted) |
| `Cannot establish any listening sockets` | [§3.1](#31-cannot-establish-any-listening-sockets) |
| `No distributions installed` | [§3.2](#32-no-distributions-installed) |
| `Multiple distributions found` / `Choose one with -i NAME` | [§3.10](#310-lfa-needs-an-instance-name) |
| `lfa is the command for every Linux-for-Android action` | [§3.11](#311-the-lfa-start-change-notice) |
| `Termux:X11 is still used by another installed distro` | [§3.9](#39-how-do-i-switch-between-termuxx11-and-vnc) |
| `Older Android detected` / `Termux:X11` fails on Android 5/6/7 | [§4.0](#40-termuxx11-is-experimental-on-android-567) |
| Black screen, `Unable to contact settings server` | [§3.3](#33-black-screen-or-unable-to-contact-settings-server) |
| Desktop dies with `Gtk:ERROR ... Bail out!` | [§3.4](#34-desktop-dies-with-a-gtk-bail-out) |
| `Non UTF-8 locale` or apps exit with status 8 | [§3.5](#35-non-utf-8-locale) |
| No panel, no wallpaper, no window borders | [§3.6](#36-panel-wallpaper-or-window-borders-are-missing) |
| `lfa stop` leaves Termux:X11 open | [§3.7](#37-lfa-stop-leaves-termuxx11-open) |
| `lfa start` starts a second desktop | [§3.8](#38-lfa-start-starts-a-second-desktop) |
| Need to switch between Termux:X11 and VNC | [§3.9](#39-how-do-i-switch-between-termuxx11-and-vnc) |
| `lfa` says no instance, or a command does nothing | [§3.10](#310-lfa-needs-an-instance-name) |
| `lfa start` shows a notice about the new commands | [§3.11](#311-the-lfa-start-change-notice) |
| Termux:X11 shows "display :1 not found" | [§4.1](#41-termuxx11-says-display-1-not-found) |
| Screen is the wrong size or rotated | [§4.2](#42-wrong-resolution-or-rotation) |
| Touch pointer is offset, keys are missing | [§4.3](#43-touch-pointer-keyboard-and-clipboard) |
| VNC black screen or connection refused | [§4.4](#44-vnc-does-not-connect-or-shows-black) |
| Wayland session fails, or Hyprland prints `CBackend::create() failed!` | [§4.6](#46-a-wayland-session-or-hyprland-fails) |
| VS Code / Chromium / Antigravity do nothing | [§5.1](#51-electron-apps-do-nothing-at-all) |
| Firefox or Chromium shows a sandbox warning | [§5.2](#52-firefox-or-chromium-shows-a-sandbox-warning) |
| App is missing from the XFCE menu | [§5.3](#53-app-is-missing-from-the-menu) |
| App window is off-screen | [§5.4](#54-app-window-opens-off-screen) |
| App closes when the terminal closes | [§5.5](#55-app-closes-with-the-terminal) |
| No sound | [§5.6](#56-no-sound) |
| Chromium video is black or GPU rendering crashes | [§5.7](#57-chromium-video-is-black-or-crashes) |
| Hardware video decode fails or mpv falls back to software | [§5.10](#510-hardware-video-decode-does-not-start) |
| GPU acceleration is not active | [§5.11](#511-gpu-acceleration-is-not-active) |
| Experimental GPU compute does not start | [§5.12](#512-experimental-gpu-compute-does-not-start) |
| AppImage: `failed to open /dev/fuse` or nothing starts | [§5.9](#59-an-appimage-does-not-start) |
| GNOME does not start | [§6.1](#61-gnome-experimental-does-not-start) |
| `sudo` rejects the password or you forgot it | [§7.1](#71-sudo-rejects-the-password) |
| `groups: cannot find name for group ID` | [§7.2](#72-groups-cannot-find-name-for-group-id) |
| Permission denied writing files | [§7.3](#73-permission-denied-writing-files) |
| Android files are not visible in the distro | [§8.1](#81-android-files-are-not-visible-in-the-distro) |
| Disk full | [§8.2](#82-disk-full) |
| Backup, restore, export, import fails | [§8.3](#83-backup-restore-export-and-import) |
| `lfa bundle` create/verify/restore fails | [§8.5](#85-bundle-create-verify-or-restore-fails) |
| Uninstalled distro still appears | [§8.4](#84-uninstalled-distro-still-appears) |
| Guest has no internet or DNS fails | [§9.1](#91-guest-has-no-internet) |
| `apt` TLS or clock errors | [§9.2](#92-apt-tls-or-clock-errors) |
| SSH from the PC fails | [§9.3](#93-ssh-from-the-pc-fails) |
| Two instances collide on display/VNC/Pulse/SSH | [§3.10a](#310a-two-instances-collide-on-display-vnc-pulse-or-ssh-ports) |
| Headless server will not stay up or is not reachable | [§3.10b](#310b-headless-server-will-not-stay-up-or-is-not-reachable) |
| SSH dies after a few minutes | [§9.4](#94-ssh-dies-randomly) |
| `lfa tailscale` spike fails or serve is unreachable | [§9.6](#96-tailscale-userspace-spike-or-serve-fails) |
| `lfa microphone` live source or recording fails | [§9.7](#97-microphone-source-or-recording-fails) |
| `lfa audio` low-latency sink fails, reverts or benchmarks slowly | [§9.8](#98-low-latency-audio-sink-or-benchmark-fails) |
| `lfa distcc` worker, tools, peers or discovery fails | [§9.9](#99-distcc-worker-tools-peers-or-discovery-fails) |
| `lfa snapshot` or `lfa migrate` refuses, fails verification, or restore/import fails | [§9.10](#910-snapshot-or-migrate-refuses-fails-verify-or-restoreimport-fails) |
| `lfa serve` server, SSH, web share, pairing or wake lock fails | [§9.11](#911-serve-server-ssh-web-pairing-or-wake-lock-fails) |
| Install or desktop is very slow | [§10.1](#101-everything-is-slow) |
| Android kills Termux (signal 9) | [§10.2](#102-android-kills-termux-signal-9) |
| `lfa memguard` says low/critical, or why did memory not recover? | [§10.4](#104-memory-guardian-warnings-and-relief) |
| Phone sleeps and the session dies | [§10.3](#103-phone-sleep-and-battery-optimisation) |
| Which update command should I use? | [§11.1](#111-manager-update-distro-update-or-menu-12) |
| Everything is broken, how do I recover? | [§12](#12-recovery-ladder) |
| I need to report this | [§13](#13-reporting-a-bug) |
| `lfa adb`: no device, offline, authenticate, or guest sees nothing | [§14](#14-adb-and-wireless-debugging) |
| Desktop too small/big on DeX, panel or fonts wrong size | [§4.0a](#display-profiles) |
| Scratch session left a tree, refuses to start, or has no shared storage | [Scratch sessions](#scratch-sessions) |

## 1. Collect evidence first

Most failures have one line in a log that identifies them. Collect these
before guessing.

### 1.1 Version and inventory

```bash
cd ~/Linux-For-Android
./install_linux.sh --version
./install_linux.sh --list
```

`--list` prints the instance names exactly as `proot-distro` knows them. A
custom instance name (for example `ubuntu-2`) is not the same as `ubuntu`; use
the name from this output in every later command.

### 1.2 Where the logs are

| Log | Path | Written when |
|---|---|---|
| Manager debug log | `~/.config/linux-for-android/debug.log` | only with `--debug` |
| Desktop session | `~/start-linux-session.log` inside the distro | every desktop start |
| VNC server | `$PREFIX/tmp/lfa-vnc-<instance>.log` | VNC installs |
| VNC session | `~/.vnc/*.log` inside the distro | VNC installs |
| Guest setup script | printed by `--debug`; kept for inspection | `--debug` |
| Diagnostics bundle | `~/lfa-diagnostics-<date>.tar.gz` | on request |

Find the guest logs from Termux without knowing the rootfs layout:

```bash
find "$PREFIX/var/lib/proot-distro" -name start-linux-session.log 2>/dev/null
find "$PREFIX/var/lib/proot-distro" -path '*/.vnc/*.log' 2>/dev/null
```

Inside the distro, read the last lines first. The first error is often
buried above a cascade of warnings:

```bash
tail -n 60 ~/start-linux-session.log
```

### 1.3 Display checks

Inside the distro, with the desktop supposedly running:

```bash
echo "$DISPLAY"                       # expect :1
xdpyinfo >/dev/null 2>&1 && echo X-OK || echo X-FAIL
xwininfo -root -tree | head -n 40     # does your app have a window?
pgrep -af 'xfce4-session|xfwm4|xfce4-panel|Xvnc|gnome-shell'
```

In Termux, on the host side:

```bash
pgrep -af 'termux-x11|Xvnc'
ls -l "$PREFIX/tmp/.X11-unix" "$PREFIX/tmp/.X1-lock" 2>/dev/null
```

A live server owns `X1` and `.X1-lock`. A stale socket with a dead PID is the
cause of the "listening sockets" error in §3.1.

### 1.4 Debug a first install

```bash
./install_linux.sh --debug
```

`--debug` keeps the generated guest script and appends a trace to
`~/.config/linux-for-android/debug.log`. Use it only while reproducing a
problem; normal installs stay quiet.

## 2. Installation problems

### 2.1 Installer exits immediately or will not start

Symptom: `./install_linux.sh` prints `Permission denied`, `No such file or
directory`, or `Unknown option`.

Why: the file was downloaded without the executable bit, the clone is
incomplete, or the command was run in the wrong directory.

Fix:

```bash
cd ~/Linux-For-Android
chmod +x install_linux.sh
bash install_linux.sh --version
```

If `--version` works, run `./install_linux.sh`. If it does not, re-clone:

```bash
cd ~
rm -rf Linux-For-Android
git clone --depth 1 https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android && chmod +x install_linux.sh && ./install_linux.sh
```

Verify: `Linux for Android Manager 1.7.1` (or newer) is printed.

### 2.2 Download or checksum failure

Symptom: `wget`/`curl` errors, `proot-distro install` cannot fetch the
rootfs, or `sha256sum -c SHA256SUMS` fails.

Why: a mirror is unreachable, the connection dropped, or the asset was
truncated.

Fix:

1. Test the network in Termux: `curl -I https://github.com`.
2. Re-download the release asset and verify it:

   ```bash
   gh release download v1.7.1 -R pdev-labs/Linux-For-Android
   sha256sum -c SHA256SUMS
   ```

3. If GitHub is blocked, use a mirror or a VPN for the download; the rootfs
   itself comes from the distro's official image host.
4. Retry `proot-distro install <distro>`; a half-written rootfs is detected and
   the installer asks you to remove it.

Verify: the checksum prints `install_linux.sh: OK`.

### 2.3 Not enough free space

Symptom: the installer refuses to start and prints `Not enough free space:
this install needs about N MB`.

Why: proot copies the rootfs and then unpacks packages; a desktop needs
more than the downloaded image. Requirements: ~1 GB CLI, ~2.5 GB desktop,
~3.5 GB GNOME.

Fix:

```bash
df -h "$PREFIX"
du -sh "$PREFIX"/var/lib/proot-distro/* 2>/dev/null
```

Free space by removing unused instances or backups:

```bash
./install_linux.sh          # 3) Manager → 10) Uninstall
rm -f ~/*-backup.tar.gz
pkg clean
```

Inside an existing distro: `apt clean` (Debian family) or `apk cache clean`
(Alpine). Do not delete `$PREFIX/var/lib/proot-distro` by hand. That can leave
`proot-distro list` showing a ghost instance (§8.4).

### 2.4 Red `apt` and `dpkg` output during install

Symptom: messages such as:

- `Failed to scan devices: Permission denied`
- `Failed to write database /usr/lib/udev/hwdb.bin`
- `Failed to send reload request`
- `Creating group 'kvm' with GID 993`

Why: package post-install scripts talk to physical hardware, udev and
systemd. None of those exist inside proot. The hooks fail safely.

Fix: none. These lines are expected and do not mean the install failed.
Scroll to the final `Installation complete` message. Only act if `dpkg` exits
non-zero or leaves packages half-configured (§2.5, §2.6).

### 2.5 `dpkg: requested operation requires superuser privilege`

Symptom: `apt update` works, but `apt install` fails in a user shell
with this exact message.

Why: `dpkg` refuses to run unless uid is 0. The user shell runs as your
normal uid; proot cannot elevate it.

Fix: use the root terminal (choose Root terminal in `lfa start`, or run
`lfa shell --root`), or prefix with the sudo shim:

```bash
sudo apt install -y <package>
```

The shim accepts the user password set during installation and emulates uid 0
for `dpkg`. It is not real privilege elevation; it cannot give you access to
anything you do not already own.

Verify: `dpkg -l <package>` shows `ii` (installed, configured).

### 2.6 `unknown system group 'messagebus' in statoverride`

Symptom: every `apt install` aborts with a `dpkg` fatal error naming a
group that does not exist, even as root. `apt update` still works.

Why: `/var/lib/dpkg/statoverride` contains a row for a user/group that is
missing in this guest. `dpkg` validates the file on every run and treats a
missing group as fatal. Old installers seeded dbus's `messagebus` row on
CLI-only installs where dbus was never installed.

Fix: update the manager (`git pull`), then run 3) Manager → 0) Repair a
Distro or 12) Apply Latest Fixes. The Doctor prunes bad rows, installs
the proot-safe `dpkg-statoverride` shim and finishes half-configured packages.

Manual one-liner inside the guest as root:

```bash
sed -i '/dbus-daemon-launch-helper/d' /var/lib/dpkg/statoverride
apt-get -f install
```

Verify: `apt install -y htop` completes without the statoverride error.

### 2.7 `snapd` will not configure

Symptom: `dpkg: error processing package snapd (--configure) ...
unable to set CAP_SETFCAP effective capability`, and every later `apt` command
stops on the same package.

Why: snapd needs setuid helpers, mount namespaces and a running systemd.
proot provides none of them. Snap packages cannot work here.

Fix: update the manager and run 0) Repair a Distro; it purges snapd and
pins it off. Manually:

```bash
sudo dpkg --purge --force-all snapd
sudo apt-get -f install
```

Verify: `apt install -y <something>` no longer warns about snapd.
Removing snapd does not remove an already-installed desktop; `ubuntu-desktop`
is only a metapackage.

### 2.8 Install looks frozen

Symptom: the log has not moved for several minutes, most often at
`Setting up elementary-xfce-icon-theme`.

Why: that package contains tens of thousands of tiny icon files, and proot
translates every file operation through the phone CPU. 10 to 20 minutes is
normal on mid-range hardware, and longer on Android 5/6.

Fix: leave Termux in the foreground, keep the phone charging and do not
kill the process. Check that it is alive and doing work:

```bash
ps -o pid,etime,pcpu,comm -C dpkg -C apt -C proot 2>/dev/null | tail -n 5
```

If there is no CPU use and no log growth for 20+ minutes, the install is
genuinely stuck. See §2.9. Do not interrupt an install that is still
unpacking.

### 2.9 Install was interrupted

Symptom: the phone rebooted, Termux was killed, or you pressed Ctrl+C
during package setup. `proot-distro list` shows the instance but
`lfa start` fails.

Why: the rootfs exists but package configuration did not finish.

Fix, in this order:

1. Update the manager and run 0) Repair a Distro. It runs
   `dpkg --configure -a`, `apt-get -f install` and the statoverride repair.
2. If the instance does not boot at all, back up what you can, then
   10) Uninstall, 1) Install and 7) Restore.
3. A backup made before the failure is the safest path; see §8.3.

Verify: `lfa start --desktop` reaches the desktop and the session log has no
`dpkg` or `apt` error.

### 2.10 Package not found after installation

Symptom: `apt install <app>` says `Unable to locate package`, or the ISO
of a distro release is EOL and its repositories return 404.

Why: the image is old, the package name differs by distro, or the clock is
wrong (§9.2).

Fix:

```bash
sudo apt update
sudo apt install -y <package>
```

Check the name for your distro (the README's [software
section](../README.md#software-and-app-fixes) has the table), then refresh the
manager with 12) Apply Latest Fixes if the image predates the current
package list. For Termux itself, `termux-change-repo` switches to a working
mirror.

## 3. Starting and stopping the desktop

### 3.1 `Cannot establish any listening sockets`

Symptom: `lfa start` immediately prints *"Cannot establish any listening
sockets - Make sure an X server isn't already running"*.

Why: a display server from an earlier session is still alive, or it died
and left `X1`/`.X1-lock` behind. Android can kill the server without letting it
clean up.

Fix:

```bash
lfa stop
```

`lfa stop` kills the session, the display server and PulseAudio, then
removes stale sockets. Start again. If it still fails, inspect and remove only
the stale files:

```bash
pgrep -af 'termux-x11|Xvnc'
ls -l "$PREFIX/tmp/.X11-unix" "$PREFIX/tmp/.X1-lock"
```

If no matching process is alive, remove `$PREFIX/tmp/.X11-unix/X1` and
`$PREFIX/tmp/.X1-lock`, then run `lfa start`. Do not remove them while a
server is running. Two servers on `:1` cannot coexist.

Verify: `xdpyinfo` inside the distro prints dimensions.

### 3.2 `No distributions installed`

Symptom: `lfa start` prints that no distributions are installed, but the
installer said it finished.

Why: the instance name in the launcher does not match the folder
`proot-distro` created, or the install was into a custom name that was later
removed.

Fix:

```bash
./install_linux.sh --list
ls "$PREFIX/var/lib/proot-distro/containers" 2>/dev/null
ls "$PREFIX/var/lib/proot-distro/installed-rootfs" 2>/dev/null
```

Install again if the list is empty. If the name is present, run 12) Apply
Latest Fixes so the runtime and shortcuts are current.

### 3.3 Black screen or "Unable to contact settings server"

Symptom: Termux:X11 opens, `lfa start` says the desktop started, but you
see only black or an XFCE error. The log contains
`dbus-update-activation-environment: unable to connect to D-Bus`.

Why: `dbus-launch` forks a daemon that dies under proot, and some images
ship an empty `/etc/machine-id`, which prevents D-Bus from starting.

Fix: update to v1.5.6+ and run 12) Apply Latest Fixes. The launcher
prefers `dbus-run-session` and the installer generates `machine-id`. Then:

```bash
lfa stop
lfa start
```

Verify: `pgrep -af dbus-daemon` inside the distro shows a session bus, and
the desktop is visible.

### 3.4 Desktop dies with a GTK bail out

Symptom: the session starts and immediately disappears.
`~/start-linux-session.log` contains:

```
Gtk:ERROR:...ensure_surface_for_gicon: assertion failed
Bail out!
```

or a `bwrap` command line.

Why: modern GTK (Kali 2026, Arch, Fedora 44, Void) decodes images through
glycin, which uses bubblewrap to sandbox its loader. proot cannot create
the namespaces, so the loader aborts GTK.

Fix: update the manager and run 12) Apply Latest Fixes. It installs a
`/usr/local/bin/bwrap` shim so glycin falls back to in-process decoding, and
installs `glycin-loaders` where the distro splits it out. Restart the desktop.

Verify: the log contains `WARNING: Glycin running without sandbox.` and
the desktop stays up. The warning is expected.

### 3.5 Non UTF-8 locale

Symptom: `Non UTF-8 locale (ANSI_X3.4-1968) is not supported!`, or GUI
apps exit with status 8 right after launch.

Why: the session was started without a UTF-8 locale. Some minimal images
do not set `LANG`.

Fix: run 12) Apply Latest Fixes (current launchers export
`LANG=C.UTF-8`), then `lfa stop` and `lfa start`. To verify inside the
distro:

```bash
locale        # LANG and LC_* should contain UTF-8
```

If the image lacks the locale, install it (Debian/Ubuntu:
`sudo apt install -y locales && sudo locale-gen C.UTF-8`).

### 3.6 Panel, wallpaper or window borders are missing

Symptom: the desktop background renders but there is no panel, no
wallpaper, or windows have no title bar and cannot be moved.

Why: one session component crashed (often the panel) or the window manager
never started. proot makes some panel plugins fail on first run.

Fix:

```bash
# inside the distro, root or user shell
pgrep -af xfwm4 || xfwm4 --replace &
pgrep -af xfce4-panel || xfce4-panel --restart &
```

Then run 12) Apply Latest Fixes to restore the wallpaper and autostart
entries. If the panel keeps crashing, read its output:

```bash
xfce4-panel --quit
xfce4-panel
```

Missing borders specifically mean `xfwm4` is not running; the command above
fixes that until the next session. If it recurs, reinstall the desktop
packages through the manager.

### 3.7 `lfa stop` leaves Termux:X11 open

Symptom: `lfa stop` finished, but the Termux:X11 app window is still on
screen.

Why: Android does not allow one app to close another app's window.
`lfa stop` stops the Linux servers, not the Android activity.

Fix: swipe Termux:X11 away from Recents. The next `lfa start` reuses
the app. This is normal and not a leak.

### 3.8 `lfa start` starts a second desktop

Symptom: windows from two sessions appear, or the screen shows only a cross
cursor because no window manager won display `:1`.

Why: more than one `xfce4-session` (or LXDE/MATE session) was started for the
same instance. Two session managers compete for the window manager, and the
desktop that loses leaves the X root cursor, which is a cross.

Fix: current versions refuse to start a session when one is already running:

```text
A desktop for ubuntu is already running on display :1.
  stop it:    lfa stop -i ubuntu
  restart it: lfa start --desktop -i ubuntu --restart
```

`--restart` stops the old session (including its guest proot wrapper) and
starts a fresh one. `lfa stop` now kills the desktop session process, not
only the X server, so a stale session cannot survive a stop or a backend
switch.

If the screen is still a lone cross cursor with exactly one session, check
for a stuck session child:

```bash
ps -eo pid,ppid,stat,cmd | grep -E 'gpgconf|gpg-connect-agent'
```

`xfce4-session` runs `gpgconf --kill gpg-agent` and
`gpgconf --launch gpg-agent` before it starts `xfwm4`. Under proot both can
block forever, which is why the desktop never gets a window manager. Current
versions disable GPG/SSH agent startup in the user's `xfce4-session` channel
(`~/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml`) and also
install `/usr/local/bin/gpgconf`, which stops the agent directly and starts
nothing inside a GUI session. If you upgraded from an older version, run
`lfa fix -i NAME` (or menu 12) once.

### 3.9 How do I switch between Termux:X11 and VNC?

If both backends are installed, `lfa start` shows a desktop entry for each
one. Pick the backend you want. After a desktop start, the manager
remembers the choice and preselects it next time. Terminal-only sessions do not
change it.

To change the installed backend itself:

```bash
lfa switch both -i <instance>          # install both, keep everything
lfa switch x11  -i <instance>          # use X11, keep VNC packages
lfa switch vnc  -i <instance> --remove-old
```

`--remove-old` removes the packages of the backend you are leaving. The new
backend is installed first. Termux:X11 is a host package shared by every
distro, so if another instance still uses it, the switch keeps the package and
reports `Termux:X11 is still used by another installed distro; keeping the host
packages`. This instance still switches to VNC; add `--force` to remove the
package anyway, which breaks the other distro's desktop. The same operation is
menu 14, **Change Display Backend**. The two backends share display `:1` and
port `5901` and cannot run together. Starting one backend stops the other
backend's server on `:1` automatically; if a different instance already serves
VNC on port `5901`, start refuses instead of connecting to it and reporting
success.

If a desktop was running when you switch, it is restarted on the new backend.
Use `--no-start` to leave it stopped, or start it yourself with
`lfa start --desktop -i <instance>`. A switch no longer leaves an empty display behind, so
opening Termux:X11 after the switch shows the desktop instead of a lone cross
cursor.

If only one backend was installed by an old version, menu 12 can add the other
one without touching packages. On Android 5/6/7, LFA warns once and recommends
VNC, but X11 and Both can still be tried; VNC is kept as a fallback there even
when `--remove-old` is requested.

### 3.9a Android storage shows an X, and chmod fails

Symptom: Thunar shows a gray X on every folder under `/storage/emulated/0`
or `~/storage`, but the folders open and files read normally. `chmod +x`
does nothing.

The X is Thunar's `emblem-unreadable`. Android mounts shared storage as
`1023:1023` with mode `2770`, and the desktop user was outside group 1023.
The access itself works through proot, so the warning is false. Run:

```bash
lfa storage fix -i <instance>
lfa start --desktop -i <instance> --restart
```

The fix gives the desktop user gid 1023 as its primary group, recreates the
storage links, and adds a Thunar bookmark and desktop shortcut.

`chmod` cannot work on `/storage/emulated/0`. Android generates the permission
bits and mounts the tree `noexec`, so the mode is ignored even as root. Keep
scripts and binaries in the guest, or run them with:

```bash
lfa storage exec /storage/emulated/0/script.sh
lfa storage exec --interpreter python3 /storage/emulated/0/tool.py
```

`lfa storage status -i <instance>` shows the Termux permission, guest group,
write access, and the chmod result.

The same helper is installed in the guest as `lfa-run-file`. Thunar also gets
a **Run in Linux** entry in the right-click menu for files under shared
storage; it opens a terminal, runs the file from a copy in `/tmp`, and keeps
the output on screen.

### 3.9b Android/data and Android/obb print Permission denied

Symptom: `ls /storage/emulated/0/Android/data` prints `Permission denied`,
and the folders do not open in Thunar.

Android 11 and later block those two folders for every app, including Termux.
The guest inherits Termux's identity, so LFA cannot open them directly.
`chmod`, a bind mount, and "All files access" do not change this. adb runs as
the shell user, which is allowed in:

```bash
lfa storage data status
lfa storage data list
lfa storage data pull com.example.app both
```

The command copies the folders into
`/storage/emulated/0/Android-backup/<package>`, where the guest can read them.
From a PC, run `adb tcpip 5555` once to let Termux's adb connect to the phone.
The connection lasts until the phone reboots; after that, run the command
again or pair Termux's adb with Wireless debugging.

### 3.10 `lfa` needs an instance name

Symptom: `lfa switch vnc` prints `Multiple distributions found. Choose one
with -i NAME`, or a command reports that a name is not installed.

Why: `lfa` never guesses when a command changes one distribution. `lfa start`,
`lfa shell`, and `lfa stop` may reuse the last started instance, but install,
switch, autostart, update, doctor, backup, restore, and remove need an explicit
target when several exist.

Fix: add `-i` (short for `--instance`):

```bash
lfa switch vnc -i ubuntu
lfa status -i ubuntu --json
lfa list
```

`lfa list` shows the exact names. Names are also the directory names under
`$PREFIX/var/lib/proot-distro/`.

### 3.10a Two instances collide on display, VNC, Pulse or SSH ports

Symptom: `lfa start -i <instance>` reports the display or VNC port is
already in use, audio comes from the wrong instance, or a guest SSH listener
does not answer.

Why: older versions shared display `:1`, VNC `5901`, Pulse `4713` and SSH
`2201` across every distro. Each instance now gets a stable slot.

Check the mapping first:

```bash
lfa slots list
lfa slots show <instance>
lfa status -i <instance>
```

Slot `N` uses display `:N`, VNC `5900+N`, Pulse `4712+N` and guest SSH
`2200+N`; slot 1 keeps the old `:1`, `5901`, `4713`, `2201`. Slot state lives
under `$PREFIX/var/lib/lfa/instances/<instance>.env` and is written under an
atomic lock. If an instance was removed, reclaim orphan state with:

```bash
lfa slots clean
lfa slots clean --force    # also removes orphan SSH dirs and stale locks
```

If a slot port is held by a foreign process, LFA reports it
(`Port 220N for <instance> is already in use by another process`) and does
not adopt or kill the listener. Stop that process, or stop the old desktop
with `lfa stop -i <instance>` before changing slot state. For the optional
guest SSH server, `lfa ssh status -i <instance>` shows whether it is enabled
and running; `lfa ssh enable -i <instance>` keeps it on `127.0.0.1` unless
`--lan` is passed, while Termux's own sshd stays on `8022`. See
[SLOTS.md](SLOTS.md).

### 3.10b Headless server will not stay up or is not reachable

Symptom: `lfa headless start -i NAME` says the server exited immediately, or
`lfa headless status` is not running after a reboot, or SSH to the slot port
is refused.

Check the state and log first:

```bash
lfa headless status -i NAME --json
lfa headless logs -i NAME
lfa ssh status -i NAME
```

`start` waits briefly and prints the log tail when the guest command exits
immediately. A custom `--command` defines the server lifetime: an
`http.server` stopped by Ctrl-C inside the guest exits the headless login,
which is expected. The default `exec sleep 2147483647` keeps the wrapper
alive. If the wrapper was killed with Termux (signal 9) or the phone rebooted,
nothing restarts it unless `lfa headless enable -i NAME` created the
`~/.termux/boot/lfa-headless-NAME.sh` hook and Termux:Boot is installed; see
§10.2 for Android process limits. `lfa headless stop` also stops that
instance's guest sshd, so run `lfa ssh start -i NAME` if you only wanted to
stop the headless command and keep SSH. `--ssh` is needed to enable the guest
sshd; `--lan` requires it explicitly and binds `0.0.0.0` only for a trusted
network. Termux's own sshd on `8022` is separate and is never changed. See
[HEADLESS.md](HEADLESS.md).

### 3.11 The `lfa start` change notice

Symptom: every interactive `lfa start` run prints a short notice about the new
`lfa` commands and the start menu.

Why: `lfa start` opens the start menu (desktop, terminals, stop, manager,
quit), and the notice points to `lfa start`, `lfa shell`, `lfa stop`, and
`lfa menu`. The older separate launcher commands are no longer installed.

Fix: hide it permanently with `lfa notice off`. `lfa notice on` brings it back,
and `lfa notice status` reports the current value. For one run use
`lfa start --no-notice`; for scripts and widgets use `LFA_NO_NOTICE=1`.
`lfa start --desktop`, Termux:Boot, and non-interactive runs never print it.
The preference is stored in `~/.config/linux-for-android/preferences.conf`.

## 4. Display and input

### 4.0 Termux:X11 is experimental on Android 5/6/7

Symptom: on a device reporting Android SDK below 26, LFA prints one notice
recommending VNC (and, on Android 5/6, Alpine or Debian bullseye with software
rendering). If you explicitly try `lfa install --backend x11`, `lfa switch
x11`, `lfa autostart x11`, menu 14, or X11/Both in guided setup, LFA confirms
in interactive setup and then attempts it anyway. If Termux:X11 is missing or
cannot start, the log ends with a package-install error or a start failure.

Why: Termux packages work on Android 7, but Termux:X11 and GNOME need Android
8 (SDK 26) and usually fail below that. LFA tracks the package cutoff (SDK <
24 is legacy) separately from the X11 cutoff (SDK >= 26), warns once per run,
and keeps VNC as the default and as a fallback. GNOME remains unavailable.

Fix: stay on VNC (recommended):

```bash
lfa switch vnc -i <instance>
lfa start -i <instance> --vnc
```

If X11 packages failed to install, `--remove-old` did not delete VNC; the
instance still has VNC installed and the command above restores its config.
If a config says `SERVER="x11"`, `lfa start` warns and attempts X11; if the
packages cannot be installed it exits with the log path and the same switch
command.

### Display profiles

Symptom: the desktop is tiny or huge after connecting a monitor/DeX, fonts
and panel do not scale, or `lfa display` reports `geometry none`.

Why: X11 geometry is controlled by the display server, not the desktop
session. Some Android devices keep Termux:X11 at the phone resolution when
DeX or an external monitor is attached. `lfa display profile auto` can only
follow the geometry the guest X server actually reports, and it starts a
watcher only while display `:1` is live.

Fix: switch manually; this always works:

```bash
lfa display detect -i <instance>
lfa display profile desktop -i <instance>
lfa display profile phone -i <instance>
lfa display dpi 120 -i <instance>
lfa display status -i <instance>
```

For automatic switching, start the desktop first, then check
`lfa display watch status -i <instance>`; `watch on` restarts the watcher for
`profile auto`. If `geometry=none`, verify the desktop is running and
`xdpyinfo` works inside the guest. The helper writes `~/.Xresources`,
`xfconf-query` keys, or LXQt files per user; restart an application that
cached its DPI. See [DISPLAY.md](DISPLAY.md) for the rules and commands.

### Scratch sessions

Symptom: `lfa start --scratch` refuses to start, a temporary tree remains
after a crash, or `/sdcard` and `/storage` are empty inside the session.

Why: scratch sessions are intentionally isolated and temporary. Home mode
copies only the user's home and binds it over the real home; system mode
clones the full rootfs into a temporary proot-distro container. Both pass
`--isolated` so `/sdcard`, `/storage`, and `/mnt` are hidden. A crash or
`kill -9` can leave a tree that the next start sweeps as stale, while `--keep`
trees intentionally survive until cleaned.

Fix:

```bash
lfa scratch list
lfa scratch clean
lfa scratch clean --force     # also stop/remove active sessions
lfa start --scratch --restart
```

If it reports insufficient space, free space on `/data` or lower the margin
with `LFA_SCRATCH_MARGIN_KB`; system mode needs room for a full rootfs copy.
If an active session refuses a new one, stop it with `lfa stop -i NAME` or
use `--restart`. Use a normal (non-scratch) session when you need Android
shared storage. See [SCRATCH.md](SCRATCH.md).

Fast mode (`--scratch=system --fast`): if it reports `Fast scratch mode
requires working hardlinks` or `hardlinks are not supported`, the destination
filesystem or Android SELinux policy denies `link(2)` (common for Termux app
data under `/data/data`). Fast mode is unavailable there and deliberately
refuses instead of silently copying the full rootfs; use `--scratch=system`
or home scratch. If it reports a missing copy-up shim or clone helper,
reinstall or run `lfa fix -i NAME`; fast mode needs the native clone helper
and the glibc aarch64/x86_64 copy-up prebuilt. Hardlinks
take no data blocks,
so fast preflight only checks the safety margin; copy-ups and new files still
consume space as the session writes. **Never rely on fast mode for static
binaries, direct syscalls, `io_uring`, setuid/`AT_SECURE` programs, or
xattr-sensitive changes**: those can bypass the `LD_PRELOAD` shim and touch
the original rootfs. Use `--scratch=system` when safety matters. If a fast
clone cleanup fails, `lfa scratch clean --force` retries removal with
recursive permission repair.

### 4.1 Termux:X11 says display :1 not found

Symptom: `xdpyinfo` fails with `unable to open display ":1"`, or
`lfa start` reports that `termux-x11` is missing.

Why: the Termux:X11 app and the `termux-x11` host package are two
different things. The app provides the Android display; the package provides
the server binary. The app must also be installed from the same source as
Termux (F-Droid builds match; mixed signatures cannot share files).

Fix:

1. Install Termux:X11 from F-Droid (or the project's releases) on the
   phone.
2. In Termux: `pkg install x11-repo && pkg install termux-x11-nightly`.
3. Open the Termux:X11 app once, then run `lfa start`.

Verify: `pgrep -af termux-x11` shows the server, and `xdpyinfo` prints
`dimensions`.

### 4.2 Wrong resolution or rotation

Symptom: the desktop is tiny, stretched, or rotated 90°.

Why: Termux:X11 uses the Android surface size, and the session was saved
with a geometry from a different orientation or a previous device.

Fix: rotate the phone to the orientation you want, then restart:

```bash
lfa stop
lfa start
```

For VNC installs the geometry is fixed at install time. Change it in
`~/.vnc/config` (inside the distro), then restart. For X11, Termux:X11's
preferences can override the resolution; matching the phone's aspect ratio
avoids black bars.

### 4.3 Touch pointer, keyboard and clipboard

Touch pointer offset: usually a Termux:X11 preference. Use "pointer" or
"touchpad" mode rather than direct touch, and restart the app after changing
it. A rotated session can also offset the pointer until both the app and the
desktop agree on the orientation.

Missing keys (`|`, `~`, arrows): use the extra-keys row above the keyboard.
For a physical keyboard, `setxkbmap us` inside the distro fixes a wrong layout.
For non-US layouts, `setxkbmap -layout <code>`.

Clipboard: bridging is provided by the Termux:X11 app, not by the distro.
Update the app if copy/paste between Android and Linux does nothing. Inside the
guest, `xclip`/`xsel` can move text between X11 applications.

### 4.4 VNC does not connect or shows black

Symptom: the VNC viewer says connection refused, or connects to a black
screen.

Why: the server is on port 5901 (`:1`), the password file is missing or
in the old location, or `xstartup` exited before starting the desktop.

Fix:

1. In Termux, check the server and the port:

   ```bash
   pgrep -af Xvnc
   (exec 3<>/dev/tcp/127.0.0.1/5901) 2>/dev/null && echo PORT-OK || echo PORT-FAIL
   tail -n 40 "$PREFIX/tmp/lfa-vnc-"*.log
   ```

2. Read `~/start-linux-session.log` and `~/.vnc/*.log` inside the distro.
3. If the password is missing, recreate it inside the distro:

   ```bash
   vncpasswd ~/.vnc/passwd
   mkdir -p ~/.config/tigervnc
   cp ~/.vnc/passwd ~/.config/tigervnc/passwd
   chmod 600 ~/.vnc/passwd ~/.config/tigervnc/passwd
   ```

4. Run 12) Apply Latest Fixes to regenerate the `xstartup` in both the
   legacy and modern TigerVNC locations.

Connect from the phone: VNC viewer → `127.0.0.1:5901`.

Connect from a PC: keep the server bound to the phone and tunnel it:

```bash
ssh -N -L 5901:127.0.0.1:5901 -p 8022 u0_aNNN@PHONE_IP
```

Then point the viewer at `localhost:5901`. Do not expose 5901 to the network;
VNC's password is not a substitute for SSH.

### 4.5 The browser share does not connect

Symptom: `lfa web start` prints a URL, but the other device cannot open it,
the passcode is rejected, or the page loads with a black video.

First run the preflight on the phone:

```bash
lfa web doctor
```

It reports the missing piece: ffmpeg without `x11grab`/`xcbgrab`, a missing
Python `websockets` or `python-xlib` module, a dead display, or no Wi-Fi IPv4
address. go2rtc is only needed for the optional WebRTC transport, and `lfa web
start --transport webrtc` downloads v1.9.15 into
`$PREFIX/lib/linux-for-android/bin` and verifies its SHA-256.

If the phone prints `https://...` and the browser refuses the certificate,
accept the warning once. The certificate is self-signed and names the phone's
Wi-Fi address. A browser that still refuses it can use `--http` on a trusted
network.

A browser without WebCodecs gets an MJPEG fallback automatically. It works in
every browser, but it sends more data than H.264. If it feels slow, switch to
Chrome 94+, Edge 94+, or Safari 16.4+ for the WebCodecs path.

If the page loads but video stays black, check the phone log at
`$PREFIX/var/lib/lfa-web/lfa-web-<instance>.log`. An ffmpeg error there means
the capture or encoder failed; try `--encoder x264`. If the log is clean, the
connection may be blocked between the two devices; many guest Wi-Fi networks
block client-to-client traffic. Put both devices on the same normal Wi-Fi
network, or use the phone's hotspot and connect the viewer to it.

If the player alternates between "Waiting for video" and "Connection lost.
Reconnecting.", the WebSocket is connected but ffmpeg is exiting. The log
usually names the reason. A common one is a capture size that no longer
matches the screen: Termux:X11 changes its virtual screen when the Android
window changes, so keep the Termux:X11 app open while viewing, or reconnect
after resizing it.

If video works but input does not, `python-xlib` is missing. Install it with
`pkg install python-xlib` and restart the share. Without it the server still
serves video; it just cannot inject XTEST events.

The WebSocket uses a second port. A browser that accepted the page
certificate may still block the WebSocket certificate on that port. Open
`https://PHONE_IP:8766` once and accept the warning, or start the share with
`--http` on a trusted network.

If the phone's hardware encoder fails on a large display, choose software
encoding:

```bash
lfa web start -i ubuntu --encoder x264 --size 1280x720
```

Check the state and the log:

```bash
lfa web status -i ubuntu
tail -n 40 "$PREFIX/var/lib/lfa-web/lfa-web-ubuntu.log"
```

The log never contains the passcode. If it is lost, stop the share and start
it again to print a new one.

### 4.6 A Wayland session or Hyprland fails

Symptom: `lfa wayland start` exits, the session dies after a few seconds, or
Hyprland prints `CBackend::create() failed!`.

Why: the phone has no DRM render node that an app can open. Aquamarine, the
Hyprland back end, needs one for dmabuf. Sway can fall back to its X11 backend
and the pixman renderer, so it works where Hyprland cannot.

Fix:

1. Read the state and the logs:

   ```bash
   lfa wayland status -i arch
   lfa wayland doctor -i arch
   tail -n 40 ~/lfa-wayland.log
   tail -n 40 ~/.cache/lfa-wayland-sway-pixman.log
   ```

2. Check the render nodes. `render=none` means Hyprland cannot start:

   ```bash
   ls -l /dev/dri/
   ```

   On the Vivo V2437, `card0` is `system:system` mode `660` and there is no
   `renderD128`. A rooted device or a vendor build with a render node may
   differ.

3. Use the Sway profile, which keeps the Hyprland keybinds and look:

   ```bash
   lfa wayland session sway
   lfa wayland start -i arch --restart
   ```

4. If the session was killed from outside, clear the leftover processes:

   ```bash
   lfa wayland stop -i arch
   lfa wayland start -i arch
   ```

5. To go back to XFCE, run `lfa wayland session xfce`, or stop the session and
   use `lfa start -i arch`.

The full explanation and the verified device results are in
[WAYLAND.md](WAYLAND.md).

## 5. Applications

### 5.0 `systemctl`, `snap`, Docker, or CUDA still fail

Symptom: `systemctl` says the system was not booted with systemd; `snap`
says snapd is unavailable; Docker or CUDA fails even after a compatibility
shim was enabled.

Why: the compatibility layer replaces **userspace expectations**, not kernel
facilities. `lfa compat` can map units to a small supervisor, answer
`loginctl`, read battery data, map a few snaps to distro packages, and provide
CPU Vulkan/OpenCL. It cannot create PID 1, namespaces, cgroups, TUN/TAP,
netfilter, GPU compute runtimes, or kernel modules.

Check what is real:

```bash
lfa compat list
lfa compat explain systemctl
lfa compat explain docker
lfa compat status
```

Use the specific command, not a version flag, to test it. `docker --version`
prints a string even when the daemon cannot run; `docker info` is the honest
test.

For Docker/OCI images without a daemon, optionally configure a userspace
runtime with `lfa containers setup -i NAME --engine udocker --install` (or
`--engine podman`). Check `lfa containers status -i NAME`, or read
[CONTAINERS.md](CONTAINERS.md). This provides no Docker daemon, namespaces, or
isolation, and Podman may still fail on a device where proot lacks namespace
support; use udocker in that case.

If a program needs a missing service, enable the matching shim and read the
`limit:` line in `explain`. If the entry says `unsupported`, nobody can shim
it safely. Use a native Android app, a userspace proxy, or CPU rendering
instead. The full list is in [INCOMPATIBLE.md](INCOMPATIBLE.md).

### 5.0a Battery or location data is missing in the guest

Symptom: `upower -d` shows `unknown`, or the guest bridge file is empty.

Fix:

```bash
lfa android status
lfa android install          # termux-api client package
# install the Termux:API app from F-Droid and grant permissions
lfa android permissions
lfa android test
lfa android enable battery -i <instance>
lfa android refresh
```

The bridge writes `$PREFIX/tmp/lfa-android-battery.env` (and JSON files for
location/clipboard). The guest sees `/tmp/...` because LFA uses `--shared-tmp`.
Termux:API exposes Android framework data; it does not create
`/dev/video*`, `/dev/iio`, TUN/TAP, or GPU devices.

### 5.0c The guest has no `/dev/video0`, or a meeting app cannot see the camera

Symptom: `lfa camera start` reports frames, but a guest has no `/dev/video0`,
Chromium/Firefox shows no camera, or an application opens the device and gets
`ENODEV`/`EINVAL`.

Run the host checks first:

```bash
lfa camera doctor -i NAME
lfa camera status -i NAME
```

The live stream needs a paired adb device plus `scrcpy` and `ffmpeg`:

```bash
lfa adb status                 # must show a device, not "none"
pkg install scrcpy ffmpeg
lfa camera start
```

Termux's scrcpy prints `V4L2 (--v4l2-sink) is disabled` if asked for a V4L2
sink; that build option is absent. `lfa camera start` does not use it: it
records into a FIFO, so this error only appears if you run scrcpy yourself
with `--v4l2-sink`.

If adb says `none`, enable Developer options > Wireless debugging and run
`lfa adb pair` once, then retry. The camera must not be held by another app.
`lfa camera start` waits for the first shared frame; if it prints scrcpy's log
tail, fix that first.

For a guest, install the shim and restart the application:

```bash
lfa camera enable -i NAME
lfa camera status -i NAME      # guest NAME: enabled
```

The shim is loaded with `/etc/ld.so.preload`; a process that was already
running before `enable` still has the old address space. Close and reopen the
browser or meeting app. Statically linked programs and programs that ignore
`ld.so.preload` cannot use the shim — that is a userspace limitation, not a
configuration error.

If only directory enumeration is missing but `/dev/video0` opens, the app is
scanning `/dev` with raw syscalls; point it at `/dev/video0` explicitly or use
its udev/sysfs source. `ffmpeg -f v4l2 -i /dev/video0 ...` is a quick check.
The full model and limits are in [CAMERA.md](CAMERA.md).

### 5.1 Electron apps do nothing at all

Symptom: `code`, `chromium` or `antigravity` returns immediately, prints
nothing, and no window appears. `code` may exit with status 0.

Why: Electron and Chromium need a setuid sandbox helper. proot cannot
create setuid binaries, so the zygote aborts. VS Code is the confusing case:
the CLI still returns 0, so it looks like the app is missing.

Fix: v1.7.1 writes `/usr/local/bin` wrappers with `--no-sandbox` and points
the desktop entries at them. On an older install run 12) Apply Latest
Fixes. To test the real cause without changing anything:

```bash
/usr/share/code/code --no-sandbox --disable-gpu --user-data-dir=/tmp/code-test
```

If a window appears, the wrapper is missing or not first in `PATH`. Check:

```bash
command -v code          # expect /usr/local/bin/code
grep -n no-sandbox /usr/local/bin/code
```

Recreate the wrapper manually if needed:

```bash
sudo tee /usr/local/bin/code >/dev/null <<'EOF'
#!/bin/sh
exec /usr/share/code/code --no-sandbox --disable-gpu "$@"
EOF
sudo chmod 755 /usr/local/bin/code
```

Chromium also needs `--disable-dev-shm-usage` because `/dev/shm` is small in
proot. The same rule applies to Antigravity.

Verify: the window is listed:

```bash
xwininfo -root -tree | grep -i 'visual studio\|chromium\|antigravity'
```

### 5.2 Firefox or Chromium shows a sandbox warning

Symptom: Firefox displays *"The security sandbox is disabled. Your
configuration is unsupported and less secure."* Chromium displays *"You are
using an unsupported command-line flag: --no-sandbox."*

Why: both warnings are the truthful consequence of running without a
setuid sandbox under proot.

Fix: none; the browsers work. Do not remove `--no-sandbox` to silence the
warning. Without it the browser aborts. On Ubuntu, use the installer's
Firefox build: the archive's `firefox` package is a snap transitional package
and snaps cannot run in proot.

### 5.3 App is missing from the menu

Symptom: `command -v <app>` prints a path, but the XFCE application menu
does not list it.

Why: the package did not install a desktop entry, the entry is in a
directory XFCE does not scan, or the menu cache is stale.

Fix:

```bash
update-desktop-database /usr/share/applications 2>/dev/null || true
update-desktop-database ~/.local/share/applications 2>/dev/null || true
```

Then look for the entry:

```bash
grep -R "^Name=\|^Exec=" /usr/share/applications/<app>.desktop
```

If there is no `.desktop` file, the app is CLI-only (for example `htop`), or it
needs a manual entry. Antigravity is extracted into `/opt` and has no entry by
default; v1.7.1 creates `/usr/local/bin/antigravity`. You can always launch by
name from a guest terminal.

### 5.4 App window opens off-screen

Symptom: the window is mostly outside the visible area; only a strip or the
title bar is visible, often after changing resolution or orientation.

Why: the app saved window bounds from a larger virtual screen (for example
a 2312×726 session restored as `y=627`).

Fix: delete that app's window state, not its settings:

```bash
rm -rf ~/.config/Code           # VS Code window/profile state
rm -rf ~/.config/chromium       # Chromium profile (also clears the profile)
```

For a gentler test, start with a temporary profile:
`code --user-data-dir=/tmp/code-test`. For any X11 window, `wmctrl` or
`xdotool` can move it back:

```bash
xdotool search --name "Visual Studio Code" windowmove 0 0
```

### 5.5 App closes with the terminal

Symptom: a GUI app started from a one-off `lfa shell` vanishes when that
shell exits.

Why: the app is a child of that shell's session. `lfa start` owns the
desktop session; a separate login is a different session and may be killed
when it exits.

Fix: start GUI apps from the desktop menu (or from a terminal opened
inside the running desktop), not from a throwaway shell. If you must use a
shell, `setsid` detaches the app:

```bash
setsid code >/tmp/code.log 2>&1 < /dev/null &
```

Closing the terminal still leaves the app in the desktop session, which is the
supported arrangement.

### 5.6 No sound

Symptom: the desktop is silent; VLC or Firefox shows a playing stream but
no audio.

Why: PulseAudio runs in Termux, and the guest reaches it over
`PULSE_SERVER=127.0.0.1`. If the host daemon died (Android killed it, or a
previous `lfa stop` left a stale socket), the guest has no server.

Fix:

1. In Termux, run 3) Manager → 5) Audio Fixer. It restarts PulseAudio with
   TCP access limited to `127.0.0.1`.
2. Or manually:

   ```bash
   pulseaudio -k
   pulseaudio --start --load="module-native-protocol-tcp auth-ip-acl=127.0.0.1 auth-anonymous=1" --exit-idle-time=-1
   ```

3. Restart the desktop (`lfa stop`, `lfa start`) so the session picks up
   `PULSE_SERVER`.
4. Test with a local file in VLC, not a streaming site, to separate network
   problems from audio problems.

If PulseAudio is unavailable on Android 5/6, installs continue without audio;
that is a documented limitation, not a broken session.

### 5.7 Chromium video is black or crashes

Symptom: Chromium opens but video is black, or the tab crashes when
hardware acceleration is enabled.

Why: VirGL is helpful on some GPUs and harmful on others. The manager's
11) Browser acceleration menu writes `/etc/lfa-chromium-flags`; it does not
change the app itself.

Fix: run 3) Manager → 11) Browser acceleration → 2) Disable, then
restart Chromium. This removes the flags file and returns to the default
software renderer. Re-enable it only if video was working before. Other apps
are unaffected because the flags are read only by the Chromium wrapper.

### 5.8 First start of LibreOffice or GIMP is slow

Symptom: LibreOffice or GIMP takes 30 to 60 seconds to show its window the
first time.

Why: both build font caches and scan plugins on first run; proot makes
that I/O much slower. Subsequent starts are faster.

Fix: wait for the first start. Do not kill it during profile creation. If
it never appears, check `xwininfo -root -tree` and the terminal output; a
missing library is a package problem, not a speed problem.

### 5.9 An AppImage does not start

Symptom: running `./Foo.AppImage` prints

```text
fuse: failed to open /dev/fuse: Permission denied
Cannot mount AppImage, please check your FUSE setup.
```

or the app simply exits with status 127.

Why: AppImage type 2 mounts its own squashfs through FUSE. proot does not pass
`/dev/fuse` into the guest, so the mount can never succeed. This is a kernel
boundary, not a missing package; installing `fuse` or `libfuse2` does not help.

Fix: run the AppImage extracted instead of mounted. LFA exports
`APPIMAGE_EXTRACT_AND_RUN=1` in every guest session, so this works as-is:

```bash
./Foo.AppImage
```

For a large AppImage, extract it once and use the menu entry:

```bash
lfa appimage add ~/Foo.AppImage
lfa appimage list
lfa appimage run Foo
```

`lfa appimage add` keeps the unpacked app in `~/.local/opt/appimages/<name>`,
writes a launcher to `~/.local/bin/<name>`, and adds
`~/.local/share/applications/<name>.desktop`. Direct execution re-extracts on
every launch and leaves nothing behind.

If `lfa run` says `No desktop is running`, start the desktop first
(`lfa start -i <instance>`). If extraction fails, the file is not a valid
AppImage or it is truncated; check it with `sha256sum` against the download
page. On a musl guest (Alpine), an AppImage that bundles glibc programs may
still fail to start after extraction; use a glibc distro for that app.

### 5.10 Hardware video decode does not start

Symptom: `lfa codec test` fails, mpv prints a hardware-decoder warning and
falls back to software, or the video is black.

Run the bridge checks first:

```bash
lfa codec status
lfa codec doctor
```

`status` reports whether the bridge is enabled and working, then shows the
instance, daemon, socket, and guest driver. Add `--probe` to decode a sample
and confirm the whole path. `doctor` checks the Termux MediaCodec decoders,
clang/make, the daemon, the socket, the driver, and libva.

Common causes:

- **The daemon is stopped.** `lfa codec start` starts it. It also starts with
  the desktop and stops with `lfa stop`.
- **The socket is not visible in the container.** The daemon listens on
  `$TMPDIR/termux-va/termux-va.sock`; the guest sees it only when the login
  uses `--shared-tmp`. `lfa codec play`, `test`, and `run` add it. A manual
  `proot-distro login` without `--shared-tmp` will not see the socket.
- **The driver was not built.** Re-run `lfa codec enable --force -i NAME`.
  The build needs `libva-dev`, `libdrm-dev`, `build-essential`, `pkg-config`,
  and `python3` in the container; the installer adds them.
- **The desktop is not on `:1`.** The VA-API device is the X display. Start
  the desktop with `lfa start -i NAME` and keep Termux:X11 open.
- **The stream uses an unsupported profile.** The bridge advertises H.264
  Constrained Baseline/Main/High, HEVC Main, VP9 Profile 0, and VP8. HEVC
  Main10, VP9 Profile 2, AV1, and H.264 POC type 1 streams are not covered;
  the player should fall back to software. `lfa codec test` uses H.264.
- **Chromium or Firefox still uses software.** That is expected. Both need a
  DRM render node and dmabuf export to hand decoded frames to the GPU, and the
  container cannot open `/dev/dri`. Use mpv, VLC, or ffmpeg with the copy
  path.

The daemon log is `$PREFIX/var/lib/lfa-codec/daemon.log`. The driver logs to
stderr when `DMD_VA_LOG=1` is set; `lfa codec run` inherits the environment,
so `lfa codec run -- env DMD_VA_LOG=1 mpv ...` shows its messages.

Hardware decode is not automatically faster. Every frame is copied through
the CPU, so at 480p or 720p software decode can keep up. The bridge helps most
when the CPU is the bottleneck or the frame is 1080p/4K.

### 5.11 GPU acceleration is not active

Symptom: `lfa gpu status` reports `software fallback (llvmpipe)`,
`GPU not active (server stopped)`, or `software (VNC cannot use VirGL)`.

Start with the status and the renderer test:

```bash
lfa gpu status -i <instance>
lfa gpu test -i <instance>
```

Common causes:

- **`virglrenderer-android` is missing.** The `package:` line says `missing`.
  Run `lfa gpu on -i <instance>`, or in Termux run
  `pkg install virglrenderer-android`, then restart the desktop. `lfa gpu on`
  installs the package for you when `pkg` is available.
- **The VirGL server is stopped.** The verdict says
  `GPU not active (server stopped)`. Check with
  `pgrep -af virgl_test_server`, then start the desktop again with
  `lfa start --desktop -i <instance> --restart`. The server starts with the X11 session.
- **The instance uses VNC.** VNC renders in software and has no path to the
  phone GPU, so the verdict is `software (VNC cannot use VirGL)`. Switch the
  backend first with `lfa switch x11 -i <instance>`, then run
  `lfa gpu on -i <instance>`.
- **The guest falls back to llvmpipe.** The server can be running while the
  guest still gets a software context. `lfa gpu test` shows the renderer; if it
  says `llvmpipe`, the virgl path failed. Update the phone's GPU driver if one
  is available, or leave VirGL off and use software rendering. LFA also records
  `NEED_VIRGL="0"` when it detects a GLX context failure at desktop start.
- **`glxinfo` or `eglinfo` is missing.** `lfa gpu test` reports
  `glxinfo/eglinfo is missing in <instance>`, and `status` cannot name the
  renderer. Install the distro's Mesa tools, for example
  `sudo apt install mesa-utils` on Debian or Ubuntu, or
  `sudo dnf install glx-utils` on Fedora. Then run `lfa gpu test` again.

Verify: `lfa gpu status -i <instance>` ends with `GPU rendering active`.

### 5.12 Experimental GPU compute does not start

Symptom: `lfa gpu compute status` reports the path unavailable, or
`lfa gpu compute test` fails before it prints a result.

This path is experimental. `test` needs a Venus-capable
`virglrenderer-android` in Termux, plus `vulkan-tools` and `libvulkan-dev` in
the guest. Start with the status, then let the test install the guest tools:

```bash
lfa gpu compute status -i <instance>
lfa gpu compute test -i <instance> --install
```

Common causes:

- **The Termux server has no Venus support.** `virgl_test_server_android
  --help` should list `--venus`. The Termux `virglrenderer-android` 1.3.0
  package is built with Venus. An older package, or one built without it,
  cannot start the server, and `test` stops before the guest runs. Update it in
  Termux with `pkg upgrade virglrenderer-android`, then retry.
- **`vulkan-tools` or `libvulkan-dev` is missing.** The probe compiles and runs
  a small program in the guest, so it needs the headers, the loader, and
  `vulkaninfo`. Run `lfa gpu compute test -i <instance> --install`, or install
  them with the guest package manager.
- **The stock package cannot map host-visible memory.** The Termux
  `virglrenderer-android` 1.3.0 build compiles out minigbm and udmabuf
  allocation. `vulkaninfo` can still list the Venus device, but a compute
  program is killed in `vkMapMemory` before it can read its result. `status`
  reports this reason and `test` stops early. Reinstalling the stock package
  does not fix it; use a virglrenderer build with minigbm or udmabuf enabled.
  The device must also expose the allocator, and the test phone has no
  `/dev/udmabuf`.
- **The server fails to start.** `test` starts its own server on
  `/tmp/lfa-venus.sock`. Check that no stale server holds the socket
  (`pgrep -af 'virgl_test_server.*venus'`) and that `/tmp` is writable in both
  Termux and the guest. A failure in the server log usually means the package
  lacks Venus or Android refused the Vulkan device.
- **The guest finds no Venus ICD.** `vulkaninfo` should list `Virtio-GPU
  Venus` and `DRIVER_ID_MESA_VENUS`. If it lists only lavapipe, llvmpipe, or no
  device, the guest has the wrong `virtio_icd.json` or the Mesa virtio driver
  is missing. Install the guest's Mesa Vulkan driver and confirm that
  `VK_ICD_FILENAMES` points at the Venus ICD. `lfa compat enable vulkan`
  selects lavapipe on the CPU and does not provide this path, so disable it
  before the probe.

The measured device reports `Virtio-GPU Venus (Mali-G615 MC2)`, Vulkan 1.3.247,
and `DRIVER_ID_MESA_VENUS`. That is device enumeration. The stock Termux
`virglrenderer-android` 1.3.0 package still cannot complete the compute
dispatch because host-visible allocation is compiled out, so `status` reports
the path unavailable and `test` fails fast on that build. Other devices are not
guaranteed, and a passing test would not promise application support.

## 6. Desktop environments

### 6.1 GNOME (experimental) does not start

GNOME is documented as experimental. The full decision record is in
[DECISIONS.md](DECISIONS.md), and the short checklist is in the README
([§16](../README.md#16-gnome-experimental-does-not-start-or-the-desktop-is-broken)).

Quick order of operations:

1. `tail -n 80 ~/start-linux-session.log` inside the distro.
2. Run 12) Apply Latest Fixes (regenerates the session bus and locale).
3. Switch to VNC if X11 keeps crashing.
4. Run 0) Doctor, then start again.
5. If it still fails, reinstall with MATE  (option 3). It has the same GTK heritage,
   no systemd requirement.

Do not expect GNOME 49+ to work: it needs a session manager this container
does not provide.

### 6.2 XFCE starts but Settings or Thunar crashes

Symptom: the desktop is up, but opening Settings, Thunar or a portal-using
app exits immediately.

Why: proot lacks the system D-Bus, logind and portals that those apps
expect. Some crashes are cosmetic, some are permanent limitations.

Fix: check the app's stderr for `Failed to connect to bus` (expected, not
fatal). Run 0) Doctor after package upgrades. For a specific app, reinstall
it inside the distro; a half-configured package is more common than a proot
incompatibility.

## 7. Accounts, sudo and passwords

### 7.1 `sudo` rejects the password

Symptom: `sudo` prints `Sorry, try again` three times, although the
password worked at install time.

Why: the sudo shim stores a salted SHA-256 hash captured at install time.
Changing the Linux account password with `passwd` does not update the shim,
and a reinstall with a different password replaces it.

Fix: the root terminal (`lfa shell --root`, or Root terminal in the `lfa start`
menu) never asks for a password.
For the shim, reset its hash from the root terminal. This prompts without
echoing and does not put the password in your shell history:

```bash
read -rsp "New sudo password: " P; echo
S=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
H=$(printf '%s%s' "$S" "$P" | sha256sum | cut -d' ' -f1)
sed -i "s|^SUDO_SALT=.*|SUDO_SALT=\"$S\"|; s|^SUDO_HASH=.*|SUDO_HASH=\"$H\"|" /usr/local/bin/sudo
unset P S H
```

Verify: `sudo true` accepts the new password (it prints nothing and exits
0).

To change the actual account password (used by login managers and `su`):

```bash
sudo passwd <user>
```

This is separate from the shim hash; do both if you want them to match.

### 7.2 `groups: cannot find name for group ID`

Symptom: every user shell prints `groups: cannot find name for group ID
99909997` before the prompt.

Why: Android passes its supplementary GIDs into proot. Some have no name in
the distro's `/etc/group`. Cosmetic.

Fix: v1.6+ names the mapped GIDs during install/migration. If you still see
it, add them from the root terminal:

```bash
for g in $(id -G); do
  getent group "$g" >/dev/null 2>&1 || echo "android_$g:x:$g:" >> /etc/group
done
```

### 7.3 Permission denied writing files

Symptom: an app or `sudo` command cannot write a file, although you own the
distro.

Why: the file is owned by a numeric UID that does not match the account, or
it was created by root in a root shell and is not writable by the user.

Fix: check the owner and fix it from the root terminal:

```bash
ls -ln <file>
chown -R "$(id -un):$(id -gn)" ~
```

Do not `chmod 777` the whole home directory; that hides the cause and breaks
SSH key permissions. Android's own storage permissions are separate. See
§8.1.

## 8. Storage, backup, restore and uninstall

### 8.1 Android files are not visible in the distro

Symptom: `/sdcard`, `~/storage/shared` or the phone's Downloads folder is
missing inside Linux.

Why: the guest is a rootfs under Termux's private data. It does not
automatically mount Android storage, by design: that keeps the distro portable
and avoids Android's scoped-storage permissions leaking into every app.

Fix: use Termux as the bridge.

1. In Termux (not in the distro), grant storage access once:

   ```bash
   termux-setup-storage
   ```

2. Copy files through the shared `/tmp`, which `lfa start` already maps:

   ```bash
   # in Termux
   cp ~/storage/shared/photo.jpg "$PREFIX/tmp/"
   # inside the distro
   cp /tmp/photo.jpg ~/
   ```

3. Or download the file directly inside the distro with `curl`/`wget`; that
   avoids the phone's storage permission entirely.

Do not expect `adb push` paths or `/sdcard` inside the guest. The manager's
8) Export and 9) Import menus already move backups through
`~/storage/downloads`.

### 8.2 Disk full

Symptom: `No space left on device`, `dpkg` fails to unpack, or the desktop
cannot create temporary files.

Fix:

```bash
df -h "$PREFIX"
du -sh "$PREFIX"/var/lib/proot-distro/* 2>/dev/null
du -sh ~/* 2>/dev/null | sort -h | tail -n 10
```

Reclaim space inside the distro with `sudo apt clean` (Debian family) or
`sudo apk cache clean` (Alpine). In Termux, `pkg clean` removes package
archives. Delete unused backups and instances with menu 10. Do not delete
files inside a live rootfs to make room; stop the desktop first.

### 8.3 Backup, restore, export and import

| Action | Menu | Where the file goes |
|---|---|---|
| Backup | 3) Manager → 6) Backup | `~/<instance>-backup.tar.gz` in Termux |
| Restore | 3) Manager → 7) Restore | reads the same path; overwrites the instance |
| Export | 3) Manager → 8) Export | `~/storage/downloads/<instance>-shared.tar.gz` |
| Import | 3) Manager → 9) Import | reads `~/storage/downloads/<file>` |

Restore fails or the instance disappears: check that the backup was made
by the same manager generation and that the file is not truncated
(`tar -tzf <file> >/dev/null`). Restore stops the instance first; a running
desktop will make it fail.

Import fails: the name must match exactly, including `.tar.gz`, and the file
must be in `~/storage/downloads`. Run `termux-setup-storage` first. Import
overwrites an existing instance with the same name; rename the file or uninstall
the old instance first.

Always make a backup before changing the desktop server, resolution or distro
release.

### 8.4 Uninstalled distro still appears

Symptom: menu 10) Uninstall says the instance was removed, but
`proot-distro list` (or `lfa start`) still shows it.

Why: an older uninstall could stop half-way when a session was still
running or the rootfs was already damaged, leaving a ghost container.

Fix: update the manager and run 10) Uninstall again. It kills sessions,
finishes the deletion and removes legacy `installed-rootfs` stubs. If the
directory still exists:

```bash
ls -la "$PREFIX/var/lib/proot-distro/containers/<instance>"
```

Stop all sessions, then remove that directory only after confirming the name.
Never remove the whole `proot-distro` tree; other instances live there.

### 8.5 Bundle create, verify or restore fails

Symptom: `lfa bundle restore` refuses a bundle, reports a checksum mismatch,
says an instance already exists, or leaves no visible new instance.

Check and inspect first:

```bash
lfa bundle verify ~/name.lfa-bundle.tar.gz
lfa bundle info ~/name.lfa-bundle.tar.gz
lfa list
```

`verify` failing with a checksum or unsafe-path error means the file is
truncated, modified or not an `lfa-bundle-v1` archive; re-copy the bundle.
Outer members are limited to `manifest.json`, `rootfs.tar.gz` and
`lfa-config.tar.gz`; inner paths may not be absolute or contain `..`.
Restore refuses an existing instance name to avoid merging or overwriting;
choose another `-i NAME` or pass `--force` (which stops the target's headless
and guest-SSH state and replaces the old container). Create with an existing
output path likewise needs `--force`. Bundles are full rootfs archives and
are mode `0600` because they can contain private files; make sure the target
phone has free space. Restored instances get their slot lazily on first use,
and headless autostart is deliberately off. See [BUNDLE.md](BUNDLE.md).

## 9. Network and SSH

### 9.1 Guest has no internet

Symptom: `apt update` cannot resolve hosts, `curl` hangs, but the phone's
browser works.

Why: DNS inside the guest is inherited from Android/proot-distro. A VPN,
private DNS setting or a broken `/etc/resolv.conf` can break only the guest.

Fix: test in layers.

```bash
# Termux
ping -c 1 1.1.1.1
getent hosts deb.debian.org
# inside the distro
getent hosts deb.debian.org
curl -I https://deb.debian.org
```

If the IP works but names do not, DNS is the problem. In the guest, as root:

```bash
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
```

Then retry. If `lfa start` resets the file, fix DNS on Android (turn off
Private DNS or the VPN) rather than fighting the container. If even the IP
fails, the problem is the phone's connection, not the distro.

If you are behind a proxy, export it in Termux before installing or starting
(`export https_proxy=http://proxy:8080 http_proxy=$https_proxy`). The current
proot-distro starts guests with a curated environment, so LFA forwards these
variables with `--env`; apt, pip and npm then use the same proxy as Termux.
During install the guest probes that proxy once. If it is unreachable, the
setup script unsets it and uses the direct network instead, so a stale proxy
does not hide a working connection. If the first repository update fails
anyway (a proxy that connects but returns `408 Request Timeout`), the update
is retried without the proxy. Run `lfa status` after changing the proxy and
restart the desktop.

If you install over SSH, LFA skips `pkg upgrade` because upgrading openssh
can restart sshd and cut the session mid-install. Set
`LFA_FORCE_TERMUX_UPGRADE=1` if you want the upgrade anyway.

### 9.2 `apt` TLS or clock errors

Symptom: `Release file ... is not valid yet`, certificate errors, or
`The following signatures were invalid`.

Why: the phone clock is wrong (common after a battery drain or a long
sleep), or the image predates the current CA bundle.

Fix: enable Automatic date and time in Android, then inside the distro:

```bash
date
sudo apt install -y ca-certificates
sudo apt update
```

For a mirror with a broken certificate, switch repositories rather than
disabling TLS verification. `termux-change-repo` fixes the Termux side.

### 9.3 SSH from the PC fails

Symptom: `ssh: connect to host ... port 8022: Connection refused` or the
password is rejected.

Why: `sshd` is not running (it does not start at boot unless you added the
boot script), the PC is on a different network, or the Termux account has no
password.

Fix:

1. In Termux, run 3) Manager → 3) Start SSH Server.
2. If you have never set a Termux password: `passwd`.
3. Find the phone's IP: `ifconfig` (look for `inet` on `wlan0`), or the
   manager prints it.
4. From the PC:

   ```bash
   ssh -p 8022 u0_aNNN@PHONE_IP
   ```

   The username is Termux's `whoami` (usually `u0_aNNN`), not the Linux
   account name.

Still refused: check that both devices are on the same Wi-Fi, that the
router does not isolate clients, and that `sshd` is alive:
`pgrep -af sshd`. Starting `sshd` without `-E` can block on the terminal on
some Termux builds; the manager starts it safely.

### 9.4 SSH dies randomly

Symptom: SSH works, then drops after a few minutes, often while the
desktop or the test suite is running. Termux may show
`[Process completed (signal 9)]`.

Why: Android's phantom-process killer. An XFCE session plus a build easily
exceeds the default child-process limit, and Android kills the surplus,
including `sshd`.

Fix: §10.2. Also keep Termux in the foreground while using SSH, disable
battery optimisation for Termux, and run `termux-wake-lock` before long
sessions.

### 9.5 VNC from another device

Do not open port 5901 to the LAN. Use the SSH tunnel from §4.4; it works with
the default localhost binding and keeps VNC traffic inside SSH. If you need VNC
without SSH, understand that the VNC password is the only protection and the
connection is unencrypted.

### 9.6 Tailscale userspace spike or serve fails

Symptom: `lfa tailscale spike` fails downloading/extracting/starting, or
`lfa tailscale serve --bg http://127.0.0.1:8080` asks for login/returns an
error, or nothing is reachable from another device.

Run the diagnostics first:

```bash
lfa tailscale doctor
lfa tailscale status --json
tail -n 80 "$PREFIX/tmp/lfa-tailscale-test/spike.log" 2>/dev/null
cat "$PREFIX/tmp/lfa-tailscale-test/spike-report.json" 2>/dev/null
```

Everything is temporary under `$PREFIX/tmp/lfa-tailscale-test` (including
`HOME`/XDG, `TMPDIR`, binaries, downloads, state, socket, logs and report).
The spike needs `curl` or `wget`, `sha256sum` (or `shasum`), and `tar` when
using `LFA_TAILSCALE_TARBALL`. It downloads the Termux/Android build
(`tailscale-<asset>`, `tailscaled-<asset>`, `SHA256SUMS`) from
`bropines/tailscale-termux-cli`'s latest release, or use
`LFA_TAILSCALE_BASE_URL` for a mirror; a missing or mismatched checksum is
refused before staging. Official static Linux tarballs do not work for the
CLI in Termux: `tailscale version/status/serve` crashes with `SIGSYS: bad
system call` (`faccessat2`) from Go's `os/exec.LookPath` under Android's
seccomp policy — that is why the spike uses the Android/Termux build, not
the static Linux one. `spike` stops its test daemon before returning;
`start` refuses unless `spike-report.json` says `ready: true`. A ready spike
means the userspace daemon, local API and serve command work — it does
**not** mean a tailnet login exists. Run `lfa tailscale start`, then
`lfa tailscale login` and complete the account login; run
`lfa tailscale serve --bg http://127.0.0.1:8080` only after login (before
login it reaches the daemon and returns `Logged out.`), and test the
published URL from another device. If serve still fails, check
`lfa tailscale serve status`. No `/dev/net/tun`, root, Android VPN slot,
persistent install or package is used; Termux's sshd and other instances are
untouched. Use `lfa tailscale clean` to remove the temp root. See
[TAILSCALE.md](TAILSCALE.md).

### 9.7 Microphone source or recording fails

Symptom: `lfa mic start` says no paired adb device, PulseAudio is not
reachable, or the pipeline did not start; `lfa mic record` uses the
Termux:API fallback unexpectedly or fails.

Run the diagnostics and logs first:

```bash
lfa mic doctor
lfa mic status --json
tail -n 80 "$PREFIX/tmp/lfa-microphone/source.log" 2>/dev/null
tail -n 80 "$PREFIX/tmp/lfa-microphone/record.log" 2>/dev/null
tail -n 80 "$PREFIX/tmp/lfa-microphone/record-api.log" 2>/dev/null
```

For the live source, `lfa microphone` requires `scrcpy`, `ffmpeg`, `pactl`
and a paired adb device from `lfa adb pair` (enable Developer options >
Wireless debugging; this phone needs to pair to itself over loopback).
`start -i NAME` uses that instance's slot `PULSE_SERVER`; if PulseAudio is
not running there, start the desktop/instance audio server first (the audio
fixer can repair host PulseAudio). `module-pipe-source` creates the PCM FIFO
itself; stale FIFOs and state are cleaned by `lfa mic stop`/`clean`. The live
source is a userspace PulseAudio source, not an ALSA/kernel mic; restart
guest applications after changing the default source. Before login/pairing,
use `lfa mic record` for a file: it prefers live
`scrcpy --audio-source=mic` and falls back to Termux:API
`termux-microphone-record`. If fallback fails, check `termux-api`/the
Termux:API app and Android microphone permission; `.m4a`/`.aac` outputs skip
`ffmpeg`, while `.wav` conversion needs `ffmpeg`. See
[MICROPHONE.md](MICROPHONE.md).

### 9.8 Low-latency audio sink or benchmark fails

Symptom: `lfa audio enable` says a backend module is missing or fails to
load, the default sink is not `lfa_lowlat`, audio still takes the old
PulseAudio path, or `lfa audio benchmark` fails or reports unexpected
numbers.

Start with the read-only diagnostics and logs:

```bash
lfa audio doctor
lfa audio status --json
lfa audio status -i ubuntu --json
tail -n 80 "$PREFIX/tmp/lfa-audio/default.log" 2>/dev/null
tail -n 80 "$PREFIX/tmp/lfa-audio/instance-ubuntu.log" 2>/dev/null
```

Check `pactl info` on the target server: without `-i`, `lfa audio` uses the
default PulseAudio server (or `PULSE_SERVER`); with `-i NAME`, it uses that
instance's slot server (`127.0.0.1` or `127.0.0.1:<4712+N>`). An instance
slot server that is not running saves the preference and reports it as not
yet applied; start that desktop/instance or run the audio fixer.

`lfa audio enable` needs `pactl` and `module-aaudio-sink` (AAudio) or
`module-sles-sink` (OpenSL ES fallback) from the Termux `pulseaudio`
package; update/preserve that package if the module file is missing. With
`--backend auto`, a missing or failing AAudio module logs a fallback to
OpenSL ES and still enables `lfa_lowlat`. With explicit `--backend aaudio`,
failure removes the saved preference instead of pretending it worked.
`lfa audio disable` unloads only the recorded module ID and restores the
previous default sink; use `lfa audio clean` to unload tracked sinks and
remove `$PREFIX/tmp/lfa-audio` while keeping preferences. `lfa audio
benchmark` needs `paplay` and plays silent stereo s16le PCM through a
temporary sink; its `wall_ms` and `configured_latency_us` describe the
software buffer and playback path, not acoustic latency. PipeWire is
reported for information when installed but is not required. See
[AUDIO-LATENCY.md](AUDIO-LATENCY.md).

### 9.9 `distcc` worker, tools, peers or discovery fails

Symptom: `lfa distcc worker start` fails immediately, `doctor` reports a
missing tool or version mismatch, peers are unreachable, or `discover` finds
no workers.

Start with read-only diagnostics and the worker log:

```bash
lfa distcc status --json
lfa distcc doctor
lfa distcc doctor -i ubuntu
tail -n 80 "$PREFIX/tmp/lfa-distcc/worker-termux.log" 2>/dev/null
tail -n 80 "$PREFIX/tmp/lfa-distcc/worker-guest-ubuntu.log" 2>/dev/null
```

`lfa distcc` does not install packages. In Termux run `pkg install distcc`
for `distcc`/`distccd` and make sure the configured compiler (`--compiler`,
default `cc`) exists. In a guest install `distcc` and the **same compiler
version/target** as the Termux/peer side (`apt install distcc gcc` or the
distro equivalent); `doctor -i NAME` fails on a version or target mismatch.
Peers are manual `HOST[:PORT]` entries or results from `lfa distcc discover
--subnet 192.168.1.0/24`, which scans private IPv4 `/24`-`/30` ranges only
using `nc -z` (or Bash `/dev/tcp` with `timeout`). If auto-detection fails,
pass `--subnet`.

The local worker binds `127.0.0.1:3632` by default. A LAN peer cannot reach
it until `lfa distcc enable --lan` (or a non-loopback `--listen` with
`--lan`) is saved and the worker is restarted; keep `--allow CIDR` narrow
and check the router/AP client isolation. `lfa distcc env` exports
`DISTCC_FALLBACK=1` unless `--fallback-local 0` was configured, so a
failed peer falls back to a local compile. `lfa distcc worker stop` and
`disable` terminate only the recorded worker's own session/process group
(never a broad process-name kill); `disable` removes the saved
configuration and `clean` removes `$PREFIX/tmp/lfa-distcc` while keeping
configuration. See [DISTCC.md](DISTCC.md).

### 9.10 `snapshot` or `migrate` refuses, fails verify, or restore/import fails

Symptom: `lfa snapshot`/`lfa migrate` refuses with `is in use (...)`,
`Not enough free space`, `Instance ... already exists`, checksum/invalid
member errors, or a restore/import fails partway.

`lfa snapshot create`/`restore` and `lfa migrate export`/`import` refuse while
the instance appears busy (headless server, LFA guest sshd, desktop session
or proot process using the rootfs). Stop only that instance's own components
with `lfa headless stop -i NAME`, `lfa ssh stop -i NAME` or
`lfa stop -i NAME`; keep other instances and Termux's sshd on `8022` alone.
Never use a broad process-name kill.

Check free space with `df -h "$PREFIX"`. Snapshot creation needs at least the
rootfs `du -sk` size in the temp filesystem and the snapshot/output
filesystem; restore and import additionally keep the old rootfs on disk
while the new one extracts and may save a pre-restore snapshot first.
`lfa snapshot list -i NAME` (or `--json`) shows stored snapshots and
`lfa snapshot delete -i NAME LABEL` frees space. The automatic
`pre-restore-...` snapshot printed by restore/import (or listed by
`lfa snapshot list`) can be restored with
`lfa snapshot restore -i NAME LABEL` to recover the previous rootfs.

`verify` checksum mismatches, invalid outer members, malformed manifests and
unsafe inner paths mean the archive is corrupted, tampered with, or not an
LFA snapshot/migration archive; copy it again or re-export. `zstd is
required to read zstd-compressed archives` means the archive was created on a
device with `zstd`; install `zstd` on this device or re-create with
`LFA_SNAPSHOT_COMPRESSION=gzip` for cross-device use. Migration archives
must be imported with `lfa migrate import FILE`; local snapshots are restored
with `lfa snapshot restore LABEL`. Existing target rootfs replacement requires
`--force` (or `--force --no-pre-restore` to skip the automatic safety
snapshot). Snapshots live under `$PREFIX/var/lib/lfa/snapshots` (0700
directories, 0600 files) and default migration output is
`~/<instance>.lfa-migrate.tar.gz`; archives are not encrypted, so keep them
private. See [SNAPSHOTS.md](SNAPSHOTS.md).

### 9.11 `serve` server, SSH, web, pairing or wake lock fails

Symptom: `lfa serve start`, `ssh on`, `web on`, `pair --qr` or `wake on`
fails, or `status` warns about LAN exposure, low battery or temperature.

First read `lfa serve status -i NAME` (or `--json`) and
`lfa serve logs -i NAME`. `start` uses the headless keepalive: a custom
`--command` exiting stops the server, so use a long-running command or the
default keepalive. If the guest sshd fails to start, check `lfa serve ssh
status -i NAME` and the sshd log shown by `serve logs`; enabling SSH needs the
guest to have an sshd binary (the slot helper installs `openssh-server` if
needed) and the slot port (`2200+N`, usually `2201`) must be free. `ssh on`
uses `127.0.0.1` by default; use `--lan` only on a trusted network, and
disable and re-enable loopback with `lfa serve ssh off -i NAME && lfa serve
ssh on -i NAME`. Termux's own sshd on port `8022` is separate and stays
untouched.

`serve web on` does not start a desktop: start the instance's display first
(`lfa start -i NAME`), then run `lfa serve web on -i NAME` (it wraps `lfa web
start --detach`). The passcode is printed once when starting and never stored;
the web share is LAN-reachable, so stop it with `lfa serve web off -i NAME`
when done. `serve pair -i NAME` requires the guest sshd to be enabled; `--qr`
needs `qrencode` (`pkg install qrencode`). The QR carries only the SSH
command; authentication still uses the guest password or
`~/.ssh/authorized_keys`.

`serve wake on` needs `termux-wake-lock` and `serve wake off` needs
`termux-wake-unlock`. If a command fails, the holder file is kept rather than
silently reporting a state change; check `lfa serve wake status --json`.
Battery and thermal status is read-only from `termux-battery-status` (install
Termux:API if the battery line is unavailable); low battery (20% or below
while not charging) and temperatures of 45 C or higher print warnings but are
not changed by LFA. Stop serving with `lfa serve stop -i NAME` or clean all
state with `lfa serve disable -i NAME`. See [SERVE.md](SERVE.md).

### 9.12 `recipe` apply/export or `doctor` fails or keeps reporting issues

Symptom: `lfa recipe apply`, `export` or `validate` refuses a recipe/file, or
`lfa doctor` exits `1` with warnings/errors that `--fix` did not clear.

Read the parsed/validation message first: recipes are `lfa-recipe-v1`
`KEY=VALUE` files with only known keys, a safe `NAME`, safe package tokens
per package manager and `ENV=KEY=VALUE` entries. `lfa recipe show`/`validate`
never execute hooks; local recipe hooks are skipped during `apply` unless
`--allow-hooks` is passed (built-in hooks are trusted). Apply needs an
existing installed instance and a package manager with packages in the
recipe; use `lfa recipe apply NAME -i NAME --dry-run` to see the selected
package command without changing anything. A failed apply keeps
`$PREFIX/tmp/lfa-recipe-<name>.log` for inspection. `export` refuses to
overwrite a file without `--force`; exported recipes include dpkg packages
for apt only and no environment or hooks. See [RECIPES.md](RECIPES.md).

For `doctor`, run `lfa doctor -i NAME --json` for the full per-check messages
and hints. `--fix` only applies safe repairs; destructive snapd purge/snap
directory removal is skipped with `[skipped: requires --yes]` until
`--fix --yes` is explicitly passed. Missing desktop/VNC components and low
disk space are manual hints (`binaries` and `df` advice in the report), and
non-dpkg distros report the dpkg checks as `info`. The guest repair script
runs `proot-distro login` and may leave `$PREFIX/tmp/lfa-doctor-fix.log` on
failure; re-run `lfa doctor -i NAME` after a fix to confirm the new state.
`--fix --dry-run` never calls the guest. `lfa doctor` is separate from the
legacy `./install_linux.sh --doctor`/menu repair path. See
[DOCTOR.md](DOCTOR.md).

### 9.13 `shield` does not block a path or reports errors

Symptom: after `lfa shield add PATH`, a file is still readable/writable, or
`add`/`remove` refuses a path.

First check `lfa shield status -i NAME --json`: it reports the saved paths,
the host mask source (`mask_strong`), whether a related proot process appears
to be running, and any missing target or hard-link warning. A lock only
affects **new LFA-launched sessions**; proot bindings are fixed when a
session starts, so restart running terminals, desktops, headless servers,
`lfa serve`, guest sshd or other LFA sessions (`lfa stop -i NAME`, then
`lfa start -i NAME`). Direct `proot-distro login` calls do not include the
shield flags; start sessions through `lfa` (`shell`, `start`, `headless`,
`serve`, `recipe`, `doctor`, and similar) instead.

Use **guest** paths as seen inside the instance, not Termux host paths:
`/home/user/...`, `/root/...`, or `/sdcard/...` (also `/mnt/sdcard/...`,
`/storage/emulated/0/...`, `/storage/self/primary/...`). Relative paths,
`..`, control characters, and reserved system prefixes (`/`, `/proc`, `/sys`,
`/dev`, `/etc`, `/usr`, `/bin`, `/sbin`, `/lib*`, `/run`, `/tmp`, `/boot`,
`/var/lib/lfa`, `$PREFIX`) are refused. A symlink that escapes the guest
mapping is refused; add its real guest target instead. A hard-linked file is
refused unless `--force` is given, but another hard link to the same inode
still reaches the data, so remove the extra link or copy the file. Locking a
parent folder masks nested paths too; duplicate and child adds are no-ops.

If a running session still sees the content, remember the guard is
guest-only: Termux, Android apps and tools with the same app UID can still
read the underlying host file directly, and the mask file is not encryption.
An unmasked `$PREFIX` or storage alias is typically an old session started
before `add`; standard LFA launchers and `pd_login_flags` cover the known
aliases listed by `lfa shield status`. A path with spaces or `:` creates
internal bind-destination links under the guest's
`/var/lib/lfa/shield/<instance>/`; if those are missing or the policy is
unreadable, check the policy file mode (`0600`) under
`$PREFIX/var/lib/lfa/shield/<instance>.conf` and re-run
`lfa shield add PATH -i NAME` or `lfa shield on -i NAME` after fixing it.
`lfa shield off -i NAME` keeps the saved list but accepts every path again;
`lfa remove PATH` deletes one entry. See [SHIELD.md](SHIELD.md).

### 9.14 `features` TUI, status or toggles behave unexpectedly

Symptom: `lfa features` prints a list instead of the TUI, shows a feature as
disabled/enabled when you expect the opposite, refuses to toggle, or exits
without restoring the terminal.

`lfa features` opens the TUI only when stdin and stdout are both terminals;
pipes and scripts get `--plain` (use `--tui` explicitly to require a
terminal). Pass `-i NAME` or press `i` to choose the per-instance target;
without one the first installed instance is used, and rows show
`no-instance` when none are installed. Status is file-based and read-only:
no daemon, network call or guest login runs, so live processes can differ
from saved state (use the feature's own status command, such as
`lfa memguard status` or `lfa display watch status`). Shared headless/serve
hooks mean `serve enable --no-ssh` can appear disabled; multi-capability
features (`android`, `compat`) and operations have no direct toggle and say
so. Press `r` to refresh, `c` to clear a filter, and answer `y` to the exact
`$ lfa ...` confirmation; cancelled prompts change nothing.
`lfa features --json` lists `state`, commands and instance for scripts. The
TUI restores the cursor, alternate screen and stty settings on `q`, Ctrl-C
and signals; if a terminal was left odd after an untrappable kill such as
SIGKILL, run `reset` or `stty sane`. See [FEATURES.md](FEATURES.md).

## 10. Performance and Android limits

### 10.1 Everything is slow

Why: proot translates every syscall in user space, and phone storage is
slower than a PC SSD. Installing a desktop and unpacking icons are the worst
cases; normal app use is much lighter.

What helps:

- Keep the phone charging and Termux in the foreground during installs.
- Use a lighter desktop (LXDE, or CLI) on 2 to 3 GB devices.
- Avoid concurrent `apt`/`npm`/browser installs.
- Do not run the test suite while the desktop is up; it is CPU-heavy.

What does not help: killing and restarting the install. That loses unpacked
work and can leave `dpkg` half-configured.

### 10.2 Android kills Termux (signal 9)

Symptom: Termux closes with `[Process completed (signal 9)]`, or `sshd` and
the desktop disappear together.

Why: Android 12+ limits background child processes. A Linux desktop looks
like a process storm to Android.

Fix (Android 14 and newer):

1. Settings → About phone → tap Build number seven times.
2. Settings → System → Developer options → enable Disable child process
   restrictions.
3. Restart Termux.

Fix with ADB (any supported Android):

```bash
adb shell settings put global settings_enable_monitor_phantom_procs false
adb shell device_config put activity_manager max_phantom_processes 2147483647
adb shell cmd deviceidle whitelist +com.termux
```

The first line is the Android 14+ switch; the second raises the limit on
Android 12/13. Verify with:

```bash
adb shell settings get global settings_enable_monitor_phantom_procs
# false
```

Also set Termux to Unrestricted battery usage (Settings → Apps → Termux →
Battery). None of this requires root.

### 10.3 Phone sleep and battery optimisation

Symptom: the desktop freezes when the screen turns off, or the session
dies overnight.

Fix: run `termux-wake-lock` before long sessions (or let the manager's boot
script do it), set the screen timeout long enough for installs, and exclude
Termux from battery optimisation. `termux-wake-unlock` releases the lock. A
charging phone is the most reliable setup for a long install.

Low memory: `free -m` shows the guest's view; Android may still kill
background apps. Close other apps, use a lighter desktop, and avoid swap tools.
They cannot create a real swap file inside proot.

### 10.4 Memory guardian warnings and relief

Symptom: `lfa memguard check` exits `1` or `2`, the guardian log shows
`LEVEL=low`/`LEVEL=critical`, notifications appear, or a headless server
stopped unexpectedly after enabling `--action stop-headless`.

Check current memory and thresholds:

```bash
lfa memguard status --json
lfa memguard check --low-mb 1000 --critical-mb 500
lfa memguard logs
```

Exit code `0` means available memory is above low, `1` is low, and `2` is
critical. Default thresholds are 12%/6% of `MemTotal` with 256/128 MiB
floors; `MemAvailable` falls back to `MemFree + Buffers + Cached` when
missing. Notifications require Termux:API and are disabled by
`LFA_NO_ANDROID_NOTIFY=1`; they are best-effort. The default action is
`notify` only. If `--action stop-headless` is active, a critical transition
stops running `lfa headless` servers for this prefix and logs
`relieved-instance=<name>`; desktops, shells, guest-sshd-only sessions and
unrelated processes are not killed. `lfa memguard stop` stops the watcher but
keeps config/history; `lfa memguard disable` removes it. The guardian cannot
prevent a sudden spike between samples or change Android LMK settings; for
Termux being killed use §10.2 and close heavy apps as well. See
[MEMGUARD.md](MEMGUARD.md).

## 11. Updates and migration

### 11.1 Manager update, distro update, or menu 12?

| Goal | Command |
|---|---|
| Get a newer manager | `cd ~/Linux-For-Android && git pull` |
| Update packages inside the distro | `./install_linux.sh` → 3) Manager → 2) Update a Distro |
| Reapply launchers/fixes to an existing install | `./install_linux.sh` → 3) Manager → 12) Apply Latest Fixes |
| Repair apt/dpkg/users | `./install_linux.sh --doctor` or menu 0 |
| Upgrade the distro release (e.g. 24.04 → 24.10) | Inside the distro: `sudo do-release-upgrade` (Ubuntu) or the distro's own tool |

`git pull` does not change an installed distro. Menu 12 is the bridge: it
refreshes the session runtime, the VNC `xstartup`, the sudo shim support files,
the wallpaper and the proot-safe guest wrappers without reinstalling the rootfs.

### 11.2 An update broke the desktop

Run 0) Doctor, then 12) Apply Latest Fixes, then `lfa stop` and
`lfa start --desktop`. Package upgrades can replace a guest wrapper or remove
`glycin-loaders`; menu 12 restores what this project adds. If the desktop is
still broken, restore the backup you made before the upgrade (§8.3).

### 11.3 Configuration was lost or the instance was renamed

The per-instance settings live in `/etc/termux-linux-manager.conf` inside the
rootfs. `--list` shows the real instance names. If you rename the directory by
hand, the instance name and the conf no longer agree; reinstall or run menu 12
to refresh the runtime and config from the actual name. Do not edit the conf
while the desktop is running.

## 12. Recovery ladder

Work down this list; stop as soon as the problem is fixed.

1. Stop everything: `lfa stop`.
2. Read the last 60 lines of `~/start-linux-session.log` (inside the
   distro) and the VNC log if applicable.
3. Repair: `./install_linux.sh --doctor` (or menu 0).
4. Reapply fixes: menu 12.
5. Collect evidence: `./install_linux.sh --diagnostics`.
6. Back up: menu 6 before anything destructive.
7. Reinstall the instance: menu 10 (Uninstall) → 1 (Install) →
   7 (Restore). Your files inside the rootfs are lost unless you backed
   them up; Android storage is not inside the rootfs.
8. Report with the diagnostics bundle and the exact steps (§13).

Never delete `$PREFIX/var/lib/proot-distro` wholesale, and never run `rm -rf`
on a path you have not confirmed with `ls`. Most "unfixable" installs are
recoverable with Doctor plus a reinstall.

## 13. Reporting a bug

Open an issue with the form:
<https://github.com/pdev-labs/Linux-For-Android/issues/new/choose>

Include:

- manager version (`./install_linux.sh --version`)
- device model and Android version:
  `getprop ro.product.model`, `getprop ro.build.version.release`
- Termux source and version (`termux-info`), and whether it is the F-Droid
  build
- distro, desktop and display server (`--list`, then the instance's
  `/etc/termux-linux-manager.conf`: `DE`, `SERVER`)
- the exact command, what you expected, and what happened
- the last 60 lines of `~/start-linux-session.log` and any VNC log
- `~/lfa-diagnostics-<date>.tar.gz` (it already redacts secrets)
- a screenshot if the failure is visual

Security problems go through [SECURITY.md](../SECURITY.md), never a public
issue. Known limitations and their status are in [issues.md](../issues.md);
please check there before filing a duplicate.

## 14. adb and Wireless debugging

`lfa adb` keeps the real adb server in Termux and pairs it with the phone's
own Wireless debugging on Android 11+, or with a USB target through
`termux-usb` when wired mode is on. `lfa adb guest on` makes a distro adb a
client of that server. The full command set is in [ADB.md](ADB.md); these are
the failures.

**`adb: no devices/emulators found`.** Run `lfa adb status`. A saved port with
no device means Wireless debugging was toggled or the phone rebooted. Open it
and run `lfa adb reconnect`. If the port changed, pair again with a fresh
code.

**`device offline`.** The saved port points at a stale session, or the key no
longer matches. Turn Wireless debugging off and on, run `lfa adb pair` with
the new pairing and connect ports, then check `adb devices`.

**`failed to authenticate to 127.0.0.1:PORT`.** The phone does not trust this
phone's adb key, usually after clearing Termux data or restoring a backup.
Pair again and accept the key if Android asks.

**`Connection refused` on the saved port.** Wireless debugging is off or the
port rotated. `lfa adb doctor` checks the saved TCP port, the device state,
and the guest hooks. `lfa adb doctor --fix` restarts the selected engine and
reconnects; it does not turn Wireless debugging back on for you.

**The guest says `no devices` but Termux works.** Open a new desktop terminal
so `/etc/profile.d/zzz-lfa-adb.sh` loads, or run
`export ADB_SERVER_SOCKET=tcp:127.0.0.1:5037` (use the `lfa adb port` value
if you changed it). Check `lfa adb guest status`.
If the guest client is 1.0.40 or older, `guest on` refuses it: a mismatched
client kills the newer server. Use a newer distro package or set
`LFA_ADB_ALLOW_OLD_CLIENT=1` only if you accept the restart.

**`adb server version doesn't match this client`.** Same cause. Do not run a
second server in the guest. Update the guest package, or let the Termux side
own port and use the distro adb only as a client. When LFA moved the server
with `lfa adb port`, make sure the guest hook uses the same port.

**Pairing works but connecting does not.** The pairing port and the connect
port are different numbers. Some OEMs block same-phone loopback; pass the
phone's LAN IP to `lfa adb pair --host` and connect to that address.

**Wired: `lfa adb otg on` says termux-adb is not installed.** Run
`lfa adb otg setup` for the pinned installer, then
`lfa adb otg setup --install` and type `yes`. Install Termux and Termux:API
from F-Droid; Play builds are outdated.

**Wired: the target never appears.** `lfa adb otg status` lists
`termux-usb -l` and `adb devices`. An empty USB list means a charge-only
cable, a target without USB support, or a dismissed Android USB permission
dialog. A non-empty list with no adb device means the RSA prompt on the
target was not accepted. Android 7/8 Termux builds often cannot open the USB
node even with the fd (`socket (13: Permission denied)`); use wireless there.

**Port 5037 is held by something else.** `lfa adb status` says the listener is
not adb; LFA never kills it. Run `lfa adb port 5038` and open a new Termux
shell so `ANDROID_ADB_SERVER_PORT` applies. The guest hook is rewritten for
the new port automatically.

**`adb shell` says `uid=2000`.** That is correct. adb shell is the Android
shell user, not root, even when the proot guest shows root inside Linux.
Gradle, the Studio debugger, Layout Inspector, and the profiler are not adb
features and remain unavailable.

**`lfa usb detect` says `unknown` or `no descriptors`.** The cached row has
no interface list yet, which is normal for a vendor-specific device. Run
`lfa usb scan -i NAME` once and accept Android's permission dialog; detection
is then permission-free. `--no-scan` deliberately never claims the device.

**`lfa usb run` refuses with `Several USB devices are attached`.** It will not
guess. Pass `-d 001/002` (the path printed by `lfa usb detect`), or unplug the
others. An interactive run offers a numbered choice; a scripted run exits 2.

**`lfa usb run` picks the wrong view.** Check `lfa usb detect` first. A
vendor-specific serial chip that is not in the UART table is reported as
`libusb`; force it with `--kind serial`, or add
`USB_DEVICE_<vid>:<pid>="serial"` to
`~/.config/linux-for-android/usb.conf`.

**`lfa usb auto on` is set but the session still has no `/dev/ttyUSB0`.**
Only shell sessions (`lfa shell` and the `Terminal-Linux` shortcut) open the
serial tty bridge; desktop sessions print the `lfa usb tty` command instead. Check
`lfa usb auto status`, then start a new terminal (existing sessions are not
modified). Android must still grant USB access to Termux once per device.

**`lfa usb auto off` did not remove the libusb view.** That is intentional:
`lfa usb auto` controls type detection only. `lfa usb disable` turns off the
libusb automatic view installed by `lfa usb enable`.

**`lfa usb tty` says `interface N is held by a kernel driver and could not be
detached`.** Android's `cdc_acm` owns CDC-ACM interfaces. The bridge does what
a USB Host app does: `USBDEVFS_DISCONNECT` wrapped in `USBDEVFS_IOCTL`, then
`USBDEVFS_CLAIMINTERFACE`; if the vendor kernel denies that, it tries the
atomic `USBDEVFS_DISCONNECT_CLAIM`. When both fail, Termux cannot take the
interface without root. The CH343 (`1a86:55d3`) works on the Vivo test phone;
if your kernel refuses, use a CH340/CP210x/FTDI adapter or root the phone to
unbind `cdc_acm`. Mass storage is similar: Android mounts it, so read the
mounted files instead of claiming it.

**`esptool` says `Failed to get PID of a device on /dev/ttyUSB0`.** The node
is a pty, so esptool cannot normally read a USB identity and falls back to its
classic UART reset. The session ships a `sitecustomize.py` shim that
advertises the bridged port with its real VID:PID, which is what makes
esptool pick the USB-JTAG reset on `303a:*`. If the message appears, check
that the shim was staged (`ls /usr/local/lib/lfa-usb/python` inside the
guest) and that `PYTHONPATH` names it (`echo $PYTHONPATH`).

**`lfa usb boot` prints `boot sequence sent` but the chip still waits for a
finger.** The request reached the bridge, not necessarily the pins. Boards
without EN/IO0 auto-reset transistors (and the ESP32-S3's own USB port, whose
ROM loader ignores CDC line state) cannot be reset this way. Hold BOOT, tap
EN, then flash with `--before no_reset`:

```sh
lfa usb flash -i INSTANCE -- --before no_reset --no-stub write_flash ...
```

Android also asks for USB permission again after that reset because the
device re-enumerates on a new bus/device path. If `lfa usb boot` says
`unknown bridge chip`, the descriptor has no CDC or UART interface: run
`lfa usb scan` and check `lfa usb detect`.

**A flash dies with `The chip stopped responding` or `Unable to verify flash
chip connection`.** Debian's esptool 4.7.0 leaves the chip in its flasher
stub after such a failure and then reports `Stub is already running` on the
next run. Recover with BOOT+EN (or `lfa usb boot`), then flash with
`lfa usb flash -- --no-stub write_flash ...` or use the ROM loader's split
images. The bridge is not at fault here: the ROM mode writes and verifies
the same regions.

**`esptool` never syncs on an ESP32-S3.** Use the board's native **USB**
port, not the `UART` port. The S3 USB-JTAG enumerates as `303a:1001`, and the
same tty bridge drives it; the UART port's CH343 can enumerate yet deliver
almost no bytes. If Debian's esptool fails with `FileNotFoundError:
...stub_flasher_32s3.json`, add `--no-stub` (slower) or copy the JSON from
the matching upstream esptool tag.

**`stty: /dev/ttyUSB0: No such file or directory` inside a serial session.**
The node is virtual: the USB preload maps `open("/dev/ttyUSB0")` to the pty.
If the bridge preload (`lfa-bridge-node.so`) is loaded first, it must hand
unknown paths to `lfa_usb_open()`; without that hook the first shim swallows
the open. Update `lib/lfa-bridge-node.c` and `lib/lfa-usb-node.c` together
and rebuild both prebuilts. `ls /dev/ttyUSB0` still fails by design because
`/dev` is not writable and `stat` is not intercepted; tools that call
`open()` work.

**`lfa shell` prints `No such device.` instead of starting.** The session hook
used to exec `termux-usb` with a cached device that had been unplugged. It now
checks the live list first and starts the guest normally when nothing is
attached. If you still see it, run `lfa usb detect` once to refresh the cache,
or `lfa usb auto off` to disable the hook for that shell.
## 15. Shared folders between distros

**`/shared` or `/distros` does not exist.** Sharing is opt-in and is applied
at login. Run `lfa share on`, then open a new terminal (`lfa shell`) or
restart the desktop. `lfa share status` shows the state and the config path.

**A distro is missing under `/distros`.** Only instances with a readable
rootfs are mounted, and the instance you are inside is skipped on purpose.
`lfa share list` prints the guest path for every instance.

**A new mount is invisible in a running desktop.** Mounts are fixed when the
session starts; run `lfa start --desktop -i NAME --restart` or open a new terminal.

**Edits in `/distros/<name>` changed the other distro.** That is expected:
proot has no read-only bind, so the mount is read-write. Use `/shared` for
files you only want to pass around, and never run two package managers against
one rootfs at the same time.

**`/shared` is not Android storage.** It lives in Termux (`~/lfa-shared`), so
`chmod` works there. A file copied from `/storage/emulated/0` keeps the
Android `noexec` limitation; copy it into `~/lfa-shared` first.

## Appendix A: command cheat sheet

In Termux (host):

```bash
./install_linux.sh --version        # manager version
./install_linux.sh --list           # instances
./install_linux.sh --doctor         # repair the selected instance
./install_linux.sh --diagnostics    # redacted support bundle
lfa start                           # desktop / root / user terminal menu
lfa start --desktop                 # desktop directly, no menu
lfa shell                           # shell only, no display
lfa stop                            # stop session, display and audio
lfa share on                        # /shared + /distros/<name> in every guest
lfa share list                      # shared folder and instance paths
pgrep -af 'termux-x11|Xvnc|sshd'   # what is running
```

Inside the distro:

```bash
tail -n 60 ~/start-linux-session.log
echo "$DISPLAY"; xdpyinfo >/dev/null && echo X-OK
xwininfo -root -tree | head -n 40
pgrep -af 'xfce4-session|xfwm4|xfce4-panel|gnome-shell'
sudo apt update && sudo apt install -y <package>
sudo dpkg --configure -a
sudo apt-get -f install
sudo apt clean
```

Android (ADB, optional):

```bash
adb shell settings get global settings_enable_monitor_phantom_procs
adb shell settings put global settings_enable_monitor_phantom_procs false
adb shell cmd deviceidle whitelist +com.termux
```

## Appendix B: error string index

| Exact text | Section |
|---|---|
| `Cannot establish any listening sockets` | [§3.1](#31-cannot-establish-any-listening-sockets) |
| `No distributions installed` | [§3.2](#32-no-distributions-installed) |
| `unable to connect to D-Bus` | [§3.3](#33-black-screen-or-unable-to-contact-settings-server) |
| `Gtk:ERROR` / `Bail out!` / `bwrap` | [§3.4](#34-desktop-dies-with-a-gtk-bail-out) |
| `Non UTF-8 locale` / exit status 8 | [§3.5](#35-non-utf-8-locale) |
| `requested operation requires superuser privilege` | [§2.5](#25-dpkg-requested-operation-requires-superuser-privilege) |
| `unknown system group 'messagebus'` | [§2.6](#26-unknown-system-group-messagebus-in-statoverride) |
| `CAP_SETFCAP` / `snapd` configure | [§2.7](#27-snapd-will-not-configure) |
| `Not enough free space` | [§2.3](#23-not-enough-free-space) |
| `No space left on device` | [§8.2](#82-disk-full) |
| `Connection refused` on port 8022 | [§9.3](#93-ssh-from-the-pc-fails) |
| `Process completed (signal 9)` | [§10.2](#102-android-kills-termux-signal-9) |
| `The security sandbox is disabled` | [§5.2](#52-firefox-or-chromium-shows-a-sandbox-warning) |
| `unsupported command-line flag: --no-sandbox` | [§5.2](#52-firefox-or-chromium-shows-a-sandbox-warning) |
| `CBackend::create() failed!` | [§4.6](#46-a-wayland-session-or-hyprland-fails) |
| `Unable to locate package` | [§2.10](#210-package-not-found-after-installation) |
| `Release file ... is not valid yet` | [§9.2](#92-apt-tls-or-clock-errors) |
