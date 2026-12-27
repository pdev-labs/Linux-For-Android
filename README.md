<div align="center">
  <h1>Linux for Android Manager</h1>
  <p>Run a real Linux desktop on an Android phone, with Ubuntu, Debian, Kali, Arch, Fedora, openSUSE, Void, or Alpine, or your own rootfs/ISO.<br>One script, no root, verified on a 2016 phone and a 2026 phone.</p>
  <p>Created and maintained by <a href="https://github.com/pdev-labs">pdev-labs</a>, a solo developer.</p>
  <p>
    <a href="https://github.com/pdev-labs/Linux-For-Android/actions/workflows/ci.yml"><img src="https://github.com/pdev-labs/Linux-For-Android/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
    <img src="https://img.shields.io/github/v/release/pdev-labs/Linux-For-Android" alt="Latest release">
    <img src="https://img.shields.io/badge/version-2.0.0--alpha-orange" alt="2.0.0 alpha">
    <img src="https://img.shields.io/badge/Android-5.1%20to%2016-blue" alt="Android 5.1 to 16">
    <img src="https://img.shields.io/badge/distros-8-green" alt="8 distributions">
    <img src="https://img.shields.io/badge/License-GPL%203.0-orange" alt="License">
  </p>
  <img src="docs/screenshots/ubuntu-xfce-x11.png" alt="Ubuntu 24.04 with XFCE running on an Android phone" width="760">
  <br>
  <sub>Ubuntu 24.04, XFCE4, and Termux:X11 on a Vivo V2437 running Android 16</sub>
</div>

> Known limitations are tracked in [issues.md](issues.md): 54 findings, with
> 38 fixed, 11 partial, and 5 deliberately deferred. Read it before installing
> anything experimental.

**Linux for Android Manager (LFA)** is a Bash installer and manager that runs
a Linux userspace and desktop on an Android phone or tablet through Termux and
`proot-distro`. It needs no root, no custom ROM, and no PC.

| At a glance | |
|---|---|
| Root required | No. Guest `root` is simulated; this is not a security sandbox. |
| Android | 5.1+ (API 22+). Termux:X11 needs 8.0+ (API 26+); older devices use VNC. |
| CPU | The device's own architecture (arm64, armv7, x86_64, i386). No emulation. |
| Distributions | Ubuntu, Debian, Kali, Arch, Fedora, openSUSE, Void, Alpine. |
| Desktops | XFCE (default), LXDE, MATE, GNOME (experimental). |
| Display | Termux:X11 or VNC. Display `:1`, VNC port `5901`; not both at once. |
| Disk | ~1 GB for CLI, ~2.5 GB for a desktop, ~3.5 GB for GNOME. |
| Cost | Free and open source (GPL-3.0). No accounts, ads, or telemetry. |
| Official guide | [docs.pdevlabs.me/linux-for-android](https://docs.pdevlabs.me/linux-for-android) |
| License | GPL-3.0. Maintained by [pdev-labs](https://github.com/pdev-labs). |

See [the FAQ](docs/FAQ.md) for short answers about root, GPUs, Docker,
systemd, storage, security, and what cannot run.

## Table of contents

- [Quick start](#quick-start)
- [Screenshots](#screenshots)
- [About the project](#about-the-project)
- [Verified on real hardware](#verified-on-real-hardware)
- [Hard problems solved](#hard-problems-solved)
- [GNOME (experimental)](#gnome-experimental)
- [Key features](#key-features)
- [Installation](#installation)
- [Wayland sessions](#wayland-sessions)
- [Older and custom distro versions](#older-and-custom-distro-versions)
- [First-run setup](#first-run-setup)
- [Older devices (Android 5/6)](#older-devices-android-56-eg-oppo-a37fw)
- [Usage guide](#usage-guide)
- [Software and app fixes](#software-and-app-fixes)
- [Software that cannot run](#software-that-cannot-run) and [full compatibility list](docs/INCOMPATIBLE.md)
- [Troubleshooting index](#troubleshooting-index) and [detailed guide](docs/TROUBLESHOOTING.md)
- [FAQ](docs/FAQ.md)
- [Machine-readable docs](llms.txt) ([llms.txt](llms.txt), [llms-full.txt](llms-full.txt))
- [Android CI](docs/CI-ANDROID.md)
- [Architecture](docs/ARCHITECTURE.md), [design decisions](docs/DECISIONS.md), and [changelog](CHANGELOG.md)
- [Known issues](issues.md), [contributing](CONTRIBUTING.md), and [security](SECURITY.md)
- [Credits](#credits)
- [License](#license)

## Quick start

```bash
# 1. Install Termux from F-Droid (never the Play Store build)
# 2. Then, in Termux:
pkg update -y && pkg install git -y
git clone --depth 1 --branch v1.7.1 https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android && ./install_linux.sh
```

Choose Guided setup, pick a distro and desktop, answer a few questions, and you
get the `linux` desktop shortcut, the `lfa` command line, and the classic
`start-linux` / `stop-linux` commands plus a home-screen shortcut. Pin a
different version by changing `--branch`. `main` is development. The command
above installs the stable `v1.7.1` release; the `2.0.0-alpha` build is on the
`alpha` branch (see [Alpha build](#alpha-build)).

Requirements: about 1 GB free for a CLI install, 2.5 GB for a desktop, and
3.5 GB for GNOME. Android 5.1 or newer. The installer checks free space before
it starts.

## Screenshots

All captured on real devices, not mockups. Notification-bar icons are removed.
Everything below the status bar is the live session.

| Ubuntu 24.04, XFCE | Ubuntu, dark mode |
|---|---|
| ![](docs/screenshots/ubuntu-xfce-x11.png) | ![](docs/screenshots/ubuntu-dark-mode.png) |

| Kali Rolling | Arch Linux ARM |
|---|---|
| ![](docs/screenshots/kali-xfce-x11.png) | ![](docs/screenshots/arch-xfce-x11.png) |

| Alpine Linux | GNOME 46 (experimental) |
|---|---|
| ![](docs/screenshots/alpine-xfce-x11.png) | ![](docs/screenshots/gnome-46-vnc.png) |

Android 5.1.1 on the 2016 Oppo A37fw, running Alpine 3.18 in legacy mode over
VNC:

![](docs/screenshots/oppo-android5-alpine-vnc.png)

Application screenshots for VS Code, Firefox, Chromium, LibreOffice, GIMP, VLC,
Antigravity, and the CLI tools are in
[Software and app fixes](#software-and-app-fixes).

## About the project

Linux for Android Manager runs a Linux desktop on an Android phone or tablet
without root. It is an interactive Bash script that wraps `proot-distro` to
install and manage the distributions.

Supported distributions:

- Ubuntu (apt)
- Debian (apt)
- Kali Linux (apt)
- Arch Linux (pacman)
- Fedora (dnf)
- openSUSE (zypper)
- Void Linux (xbps)
- Alpine Linux (apk, musl, recommended for Android 5/6)

> Android 5/6 devices with a 3.10 kernel are detected automatically. The script
> installs `proot-distro` v4.2.0 from source when the package is missing,
> warns once per run with recommendations (Alpine or Debian bullseye, VNC and
> software rendering), and keeps those safe defaults. You can still try
> Termux:X11/Both, VirGL, or another distro after the warning (interactive
> setup confirms first), and a failed X11 install keeps VNC available.
> Alpine (musl) and Debian (auto-switches to
> bullseye, glibc 2.31) are verified working there. Modern glibc distributions
> such as bookworm, Ubuntu mantic, and Fedora 39 usually fail on a 3.10 kernel.

## Verified on real hardware

Every distribution below was installed and its desktop launched on physical
hardware, not simulated. Full details, root causes, and evidence are in
[docs/TEST-REPORT.md](docs/TEST-REPORT.md).

| Device | Android | Kernel | Backend |
|---|---|---|---|
| Vivo V2437 | 16 (SDK 36) | 6.1.145 | Termux:X11 and VNC |
| Oppo A37fw | 5.1.1 (SDK 22) | 3.10 | VNC (legacy mode) |

| Distro | Install | Live desktop | Notes | Verified on |
|---|---|---|---|---|
| Ubuntu 24.04 | Yes | Yes | light and dark; Both backends installed and each launched (2026-11-04) | v1.7.1 |
| Kali Rolling | Yes | Yes | | v1.7.0 |
| Fedora 44 | Yes | Yes | | v1.7.0 |
| openSUSE Tumbleweed | Yes | Yes | first login shows a PulseAudio panel warning | v1.7.0 |
| Arch Linux ARM | Yes | Yes | | v1.7.0 |
| Void Linux | Yes | Partial | X11 works; panel inconsistent over VNC | v1.7.0 |
| Alpine Linux (edge) | Yes | Partial | desktop and wallpaper render; `xfce4-panel` does not start | v1.7.0 |
| Alpine 3.18 (Android 5) | Yes | Yes | legacy VNC desktop, panel works; X11/Both are experimental opt-in tries | v1.7.1 |
| Ubuntu GNOME 46 (experimental) | Yes | Yes | shell and apps run; session services missing | v1.7.0 |

> The test suite runs `4352` checks with 0 failures. The same suite runs on the
> devices (`tests/device-matrix.sh`). The table is as of v1.7.1. Ubuntu was
> re-verified on v1.7.1, and Alpine 3.18 was re-verified on Android 5 on
> 2026-11-04; the other rows were last verified on v1.7.0. A row is
> marked verified only after a real install on the device named above. The
> `2.0.0-alpha` tree was checked on the Vivo on 2026-12-07 for VirGL, hardware
> decode, and web access; the distro table still reflects the last full matrix.

Fresh v1.7.0 capture: Ubuntu 24.04, XFCE4, and Termux:X11 on the Vivo V2437
(Android 16), 2026-10-31, with the suite and `--diagnostics` verified in the
same session:

<img src="docs/screenshots/vivo-ubuntu-xfce-x11-v170.png" alt="Ubuntu XFCE desktop running on a Vivo V2437 over Termux:X11" width="760">

### Measured on hardware

| Measurement | Value |
|---|---|
| Alpine 3.18, XFCE, and VNC on the Oppo A37fw (2016) | 3m 32s, 204 MB |
| Ubuntu 24.04 and GNOME 46 on the Vivo V2437 | 27m 45s, about 2.5 GB |
| Desktop cold start (XFCE, X11 on the Vivo) | about 10 seconds after `start-linux` |
| Hardware decode on the Vivo (MT6878) | 1080p H.264/HEVC/VP9 and 4K H.264 matched software output byte-for-byte; the copy path is CPU-bound |
| GNOME over software rendering | 1 to 7 FPS video playback, usable shell |

## Hard problems solved

These failures were found on a device, diagnosed, and fixed. The notes are in
`docs/TEST-REPORT.md`.

- GNOME died before its first frame. `gnome-shell` asks logind for suspend and
  lock state over the system bus, which proot does not have, so
  `Gio.DBus.system` threw and the shell aborted. The fix points
  `DBUS_SYSTEM_BUS_ADDRESS` at a private daemon with no logind, so the lookup
  fails softly.
- Every GTK app exited with status 8. proot starts sessions with an empty
  `LANG`; glib reports it as ASCII, and GTK refuses to start. The fix is
  `C.UTF-8` plus `dbus-update-activation-environment --all`, which
  `gnome-session` normally does.
- `snapd` permanently broke `apt`. Ubuntu's snap packages cannot run in proot
  because there is no `CAP_SETFCAP`, no mounts, and no systemd. A
  half-configured `snapd` wedged dpkg. Doctor purges it and pins it out with an
  APT preference file.
- VNC refused to start after an X11 session with "display :1 is taken". The
  fix releases the socket and lock, but only when no process whose argv[0] is
  a real X server holds `:1`. `pgrep -f` alone matches the launcher's own
  command line.
- Android 5.1 could not run Debian 12 at all. Modern glibc aborts on the 3.10
  kernel at the first guest command. The fix auto-switches to Debian bullseye
  (glibc 2.31) or Alpine (musl), and it was verified on a 2016 phone.
- TigerVNC 1.15 and later killed the session when the xstartup returned. The
  fix uses a foreground `exec` session plus a proot keepalive, because
  `proot --kill-on-exit` reaps the server otherwise.
- Thunar drew a gray X on every folder in Android shared storage. Android
  mounts the tree as `1023:1023` with mode `2770`, and the desktop user was
  outside group 1023. Reads and writes worked, so the X was false. The fix
  makes gid 1023 the user's primary group.
- `/storage/emulated/0/Android/data` and `Android/obb` stayed closed even
  after "All files access". Android 11 and later deny both folders to every
  app, including Termux, so the guest cannot open them. `lfa storage data`
  copies an app's folders through adb, which runs as the shell user.

## GNOME (experimental)

> Status: BETA and EXPERIMENTAL. It is not a supported desktop. Expect crashes
> and missing features. Do not use it for anything you depend on.

> Hardware validation: GNOME Shell does start and render on the Vivo (Android
> 16, Ubuntu 24.04, GNOME 46) over both Termux:X11 and VNC, and
> `gnome-terminal` runs inside it. It is still beta. The session services below
> are missing, and the first login opens with the overview.

Guided setup offers GNOME (experimental) as option 5, but only on Ubuntu,
Debian, Kali, Arch Linux, Fedora, and openSUSE, and only on Android 8 or newer.
It is hidden on Android 5/6, Alpine, and Void, where it cannot be installed.

### Why it is experimental

A normal GNOME session starts `gnome-session`, which requires systemd and
logind. Neither exists inside proot. This option skips `gnome-session` and
launches `gnome-shell --x11` directly inside a D-Bus session.

The shell itself runs. The session services that `gnome-session` normally
starts do not.

Two proot-specific patches make it start:

1. A private system bus. GNOME Shell asks logind for suspend and lock state
   while building the background. proot has a session bus but no system bus, so
   `Gio.DBus.system` throws "A connection to the bus can't be made" and the
   shell dies before the first frame. The launcher points
   `DBUS_SYSTEM_BUS_ADDRESS` at a private daemon that has no logind.
2. A UTF-8 locale. proot starts the session with an empty `LANG`, which glib
   reports as `ANSI_X3.4-1968`. GTK apps then refuse to start with "Non UTF-8
   locale ... is not supported!" and `gnome-terminal` exits with status 8. The
   launcher sets `LANG=C.UTF-8` and publishes the environment with
   `dbus-update-activation-environment --all`, which `gnome-session` would
   normally do.

### What is missing or broken

- Login and logout menu, session saving, and session restore
- Screen locking, idle blanking, and suspend or inhibit
- Some panel and dock entries, and the app grid on first login
- GNOME Settings (`gnome-control-center`) may crash, especially the Sound
  panel. The usual workaround wipes `~/.cache ~/.config ~/.local`, which also
  wipes your settings.
- Portals, auto-mount, polkit prompts, UPower and brightness, and
  notifications are partial or absent
- Extensions that need root or Android files do not work
- Touch input often only works in mouse mode
- Video playback runs at about 1 to 7 FPS because rendering is software-only
- Termux:X11 crashes the session often. VNC is pre-selected and is more stable
  for GNOME.
- A package upgrade that updates systemd or gdm can break the session. If that
  happens, run menu 0 (Doctor), then `start-linux` again.
- GNOME 49 and later removed the X11 session. The launcher detects this and
  refuses with a clear message instead of showing a black screen. Use a release
  with GNOME 48 or older.
- Under software rendering the window shadow is drawn as a solid black
  rectangle, and the first login opens in the overview instead of the desktop.

### Requirements

- Android 8 or newer. Android 5/6 is not supported.
- 3 GB RAM minimum, 4 GB or more recommended. It is heavy.
- About 2.5 to 3 GB of free storage.
- Ubuntu, Debian, Kali, Arch, Fedora, or openSUSE. Not Alpine and not Void.

### The warning is not optional

Selecting it prints the full warning and requires an explicit Yes. If you
decline, the installer falls back to XFCE4. Bug reports for GNOME are accepted
as experimental only.

> If you want a stable GNOME-family desktop today, use MATE (option 3). It has
> the same GTK and GNOME 2 heritage, needs no systemd or compositor, and is
> covered by the test suite and the verified matrix above.

## Key features

### Desktop experience

- `start-linux` and the standalone `terminal-linux` shortcut ask every boot
  whether you want a root terminal with full admin access or the `user`
  terminal. Terminal modes do not start display or audio servers.
- The guest has an Ubuntu-style colored prompt with the hostname you chose, a
  login banner, a `hostname` command that reports that name, colorised `ls` and
  `grep`, and Termux and Android variables removed from `env`. There are no
  proot caveats or "use the root terminal" notices in the guest.
- Every GUI install gets the selected distribution's real default wallpaper:
  Ubuntu 24.04, Debian 13, Kali 2026, Fedora 44, openSUSE Tumbleweed, Arch's
  official `archlinux-wallpaper` wave pair, and official Void and Alpine
  artwork. Guided setup asks for the light or dark variant. The chosen image is
  bundled, staged into the guest, and applied on desktop login through an XDG
  autostart entry. CLI-only installs skip wallpaper setup.
- Real setuid elevation is impossible inside proot on Android, so the project
  ships a ritual-only `sudo` shim. It asks for the install password, then runs
  the command with the access you already have.
- The installer uses arrow-key menus with descriptions, Enter to choose, Space
  to toggle packages, y/n confirmations, and coloured status screens. You can
  also type an option number, including multi-digit ones such as `10`. When
  stdin is piped, as in CI or `curl | bash`, every menu falls back to numbered
  prompts so automation does not hang.
- The software menu maps each choice to the right package for APT, DNF,
  Zypper, XBPS, Pacman, or APK. It includes `python3-pip` and `py3-pip`, real
  Firefox, Chromium, LibreOffice, GIMP, VLC, VS Code, Node/npm, and Google
  Antigravity IDE.
- Ubuntu 24.04 and later ship snap-only Firefox and Chromium, which cannot run
  in proot. The manager installs the official Mozilla ARM64 Firefox tarball and
  Debian bookworm's Chromium, with an APT pin that keeps them from being
  replaced by snap stubs.
- Google Antigravity IDE installs the official ARM64 build into
  `/opt/antigravity-ide` and launches it with the dbus and GPU flags it needs
  inside proot. It is the full IDE.
- The managed `/etc/lfa-chromium-flags` file lets the acceleration menu add or
  remove VirGL flags without overwriting the proot-safe Chromium wrapper.
- The uninstaller shows the instance, distro and desktop, rootfs path, and
  size. It asks for confirmation, stops active sessions, verifies removal, and
  cleans up half-deleted containers or legacy ghost entries left by older
  versions.
- The manager understands proot-distro v3, v4, and v5. It reads the rootfs from
  `installed-rootfs/` or `containers/<name>/rootfs`, understands v5 OCI image
  installs such as `alpine:latest`, and supports its `restore FILE` interface.
  Doctor, migration, backup and restore, and the launchers work on all layouts.
- Older Android devices (SDK < 26) get one compatibility warning per run with
  recommendations (Alpine or Debian bullseye on Android 5/6, VNC, software
  rendering), safe defaults, opt-in experimental tries, and workarounds for old
  proot.
- VirGL configures `virglrenderer-android` and passes 3D OpenGL rendering to
  the phone's GPU.
- Choose VNC for software rendering or Termux:X11 for a hardware-accelerated
  desktop. Guided setup can also install both. With both, `linux` and
  `start-linux` ask which backend to use and remember the last desktop choice.
  `lfa switch x11|vnc|both` changes the backend later. Terminal-only sessions
  do not change that choice.
- `lfa switch <backend> --remove-old` removes the packages of the backend
  you are leaving. Termux:X11 is shared between distros, so the manager refuses to
  remove it while another installed distro still uses it unless `--force` is
  given. On Android 5/6/7 the compatibility warning recommends VNC, but
  explicit X11/Both installation and switching still try after the warning;
  VNC packages are kept as a fallback even when `--remove-old` is requested,
  and the message shows `lfa switch vnc -i <instance>` if restoration is needed.
- If a desktop was running, `lfa switch` restarts it on the new backend;
  `--no-start` leaves it stopped. A second `linux`/`start-linux` for the same
  instance is refused instead of starting a competing session, and
  `linux --restart` replaces a wedged one. This is what prevents the
  "two session managers, no window manager, cross cursor" state.
  `lfa start --restart` forwards to the same flag.
- A scoped `gpgconf` guard keeps `xfce4-session` from waiting forever on
  `gpgconf --kill gpg-agent` under proot. Without it the session never reaches
  `xfwm4` and the screen stays on the root cross cursor. A cursor-theme helper
  runs from XDG autostart as a second line of defence.
- GNOME compatibility and XFCE session restore are off for desktop sessions.
  A keyring cannot be unlocked without PAM, and restoring the last session
  kept bringing the locked-keyring prompt back on every login.
- VNC uses a modern TigerVNC config, an `exec`-style desktop session, and a
  persistent proot keepalive so `--kill-on-exit` cannot kill the server. The
  keepalive is a single `exec sleep`, so `stop-linux` can terminate it.
  `stop-linux` cleans up the server and its PID file.
- Repository and package operations retry. The installer refuses to print
  "Installation complete" when the chosen desktop or VNC components are
  missing.
- Display settings let you pick the resolution and UI scaling: Auto, 720p,
  1080p, or Tablet.

### Reliability and security

- Free-space preflight refuses a 2.5 to 3.5 GB install on a device that cannot
  hold it, instead of dying halfway through `apt`.
- The generated guest script holds install passwords in a mode-`0600` file that
  is deleted after use and on Ctrl-C.
- The sudo shim stores a salted SHA-256 hash, never the password, and is mode
  `0700`.
- The Microsoft signing key is checked by fingerprint before the VS Code
  repository is added. Scraped download URLs are restricted to the vendor's
  own hosts, and the legacy proot-distro tree is validated.
- Pidfiles are matched against the process command line before anything is
  killed, so a recycled PID cannot hit an unrelated process.
- A failure anywhere in a pipeline fails the step. This caught two real bugs
  in the dashboard.
- LFA's success, warning, error, and update notices also post an Android
  notification through Termux:API. The release check is cached and bounded;
  `LFA_NO_UPDATE_CHECK=1` disables the check and `LFA_NO_ANDROID_NOTIFY=1`
  keeps every notice terminal-only.

### Automation and management

- The manager menu detects the distro and updates it.
- Doctor (menu 0) sanitises `dpkg`'s `statoverride`, reinstalls the proot-safe
  `dpkg-statoverride` shim, re-applies apt hardening, finishes half-configured
  packages with `dpkg --configure -a`, and audits the package database. It is
  safe to run any time.
- Apply Latest Fixes (menu 12) updates a distro installed by an older version
  without reinstalling. It runs Doctor, adds new config keys (`USER_NAME`,
  `COLOR_MODE`, `TIMEZONE`, `HOSTNAME`, `NEED_VIRGL`), bakes the hostname into
  the shell prompt, refreshes the VNC `xstartup`, re-applies the saved light or
  dark wallpaper for GUI instances, regenerates `start-linux`,
  `terminal-linux`, `stop-linux`, `linux`, and `lfa` from the current
  templates, updates the legacy bullseye plugin, rebuilds `libuid0` if missing,
  and repairs EOL apt sources. The same migration runs without the menu:
  `lfa fix -i NAME`.
- Change Display Backend (menu 14) switches X11, VNC, or Both in place and can
  remove the packages of the backend being left.
- The system dashboard shows Android RAM availability, Termux storage use, and
  CPU architecture.
- The audio fixer restarts PulseAudio and binds it to TCP protocols to resolve
  audio crackling.
- The browser menu can force hardware-accelerated video decoding with
  `--enable-gpu-rasterization` and `--use-gl=egl`.
- Start a native SSH server on port 8022 from the menu.
- `lfa storage` repairs the shared-storage links and the false Thunar X, runs
  scripts from shared storage without `chmod`, and copies `Android/data` and
  `Android/obb` through adb.
- `lfa usb` exposes real Android USB devices through Termux:API. `list` and
  `refresh` show the live device list, `scan` reads descriptors, `attach`
  opens a guest session with a real `/dev/bus/usb/BBB/DDD` and a sysfs view,
  `tty` provides `/dev/ttyUSB0` for serial tools, `flash` runs esptool in the
  guest, `watch` reports hotplug, and `exec DEV -- CMD` passes the raw
  descriptor in `TERMUX_USB_FD`. `detect` identifies the device type
  (serial, storage, libusb, adb, unsupported) from its descriptors, and
  `run` applies that choice to one command; `auto on` opts a session into
  the same classification.
- `lfa camera` gives guests a userspace V4L2 `/dev/video0` backed by the
  phone's real camera: `start` records `scrcpy --video-source=camera` into a
  FIFO, decodes it with ffmpeg, and pumps the frames into shared memory,
  `enable -i NAME` installs an `LD_PRELOAD` shim plus the sysfs entries udev
  expects, and apps such as Chromium, Firefox, ffmpeg, OBS, and meeting
  clients can select it. `info`, `photo`, and `torch` keep the smaller
  Termux:API helpers. This is a userspace device, not a kernel driver.
- `lfa display` switches a guest between phone and desktop layouts, updating
  Xft DPI, XFCE/LXQt panel scale, fonts, cursor size, and window themes via
  `~/.Xresources`, `xfconf-query`, and LXQt config files. `profile auto` can
  follow live X geometry with a watcher, while `phone`, `desktop`, and `dpi N`
  always work manually when DeX leaves the X screen at phone size. See
  [docs/DISPLAY.md](docs/DISPLAY.md).
- `lfa scratch` runs temporary sessions: `start-linux --scratch` copies only
  the guest home into a temporary tree (fast; system changes persist),
  `start-linux --scratch=system` clones the full rootfs into a temporary
  proot-distro container (safe; everything is discarded), and `--keep` retains
  the tree for inspection. Scratch sessions hide `/sdcard`, `/storage`, and
  `/mnt`, preflight free space, clean stale trees on the next start, and remove
  trees on exit/logout/Ctrl-C or `stop-linux`. `lfa scratch start/list/clean`
  manage them; `--scratch=system --fast` is an experimental hardlink clone
  with an `LD_PRELOAD` copy-up shim in the clone (fast and low-space, but
  static binaries and direct syscalls can bypass it). Fast mode probes
  hardlink support and refuses on filesystems/SELinux that deny links (such
  as Termux app data on this phone) rather than silently copying the rootfs.
  See [docs/SCRATCH.md](docs/SCRATCH.md).
- `lfa adb` pairs the phone with its own Wireless debugging, then leaves the
  real adb command working in Termux. `lfa adb guest on` installs a distro
  adb and points it at the Termux server, so the desktop terminal can install
  APKs and read logcat without a PC.
- `lfa slots` gives each installed instance a stable numeric slot: display
  `:N`, VNC port `5900+N`, PulseAudio port `4712+N` and guest SSH port
  `2200+N`. Slot 1 keeps the historical `:1`, `5901`, `4713` and `2201`, so
  one instance behaves as before while two instances can run without colliding.
  Slot state lives under `$PREFIX/var/lib/lfa/instances/` with an atomic lock;
  `lfa slots list/show/clean` inspect and reclaim it.
- `lfa ssh enable -i NAME` starts an opt-in guest sshd on that instance's slot
  port with host keys and config under `$PREFIX/var/lib/lfa/instances/<name>.ssh/`.
  It binds `127.0.0.1` by default and only uses `0.0.0.0` with `--lan`;
  Termux's own sshd stays on `8022`. See [docs/SLOTS.md](docs/SLOTS.md).
- `lfa headless` runs an instance as a background server with no desktop,
  X11, VNC or PulseAudio: `start -i NAME [--command CMD] [--ssh] [--lan]`
  keeps a proot login alive, saves settings under
  `$PREFIX/var/lib/lfa/headless/<name>/`, and can start the slot's opt-in
  guest sshd. `status`, `list`, `logs`, `stop`, `enable` (a separate
  Termux:Boot hook) and `disable` manage it. See
  [docs/HEADLESS.md](docs/HEADLESS.md).
- `lfa memguard` samples `/proc/meminfo` for Android memory pressure,
  classifies `ok`/`low`/`critical`, logs transitions and notifies through
  Termux:API, and can opt-in stop only LFA headless servers at critical
  (`--action stop-headless`). `status`, one-shot `check` (exit `0`/`1`/`2`),
  `start`, `logs`, `stop` and `disable` manage it. It never changes Android
  LMK settings or kills arbitrary processes. See [docs/MEMGUARD.md](docs/MEMGUARD.md).
- `lfa bundle` packs an installed instance into one `.lfa-bundle.tar.gz`
  (mode `0600`) containing `manifest.json`, `rootfs.tar.gz` and
  `lfa-config.tar.gz`, plus SHA-256 checksums. `info` reads metadata,
  `verify` validates members/checksums/safe inner paths, and `restore`
  extracts into a new instance (or replaces with `--force`) while copying
  display/headless preferences without boot hooks, PID/log state or slots.
  See [docs/BUNDLE.md](docs/BUNDLE.md).
- `lfa snapshot` and `lfa migrate` save full rootfs snapshots
  (`manifest.json`, `rootfs.tar.gz`/`rootfs.tar.zst` and `lfa-config.tar.gz`
  with SHA-256 checksums) under `$PREFIX/var/lib/lfa/snapshots/<instance>/`
  and export portable migration archives (`~/<instance>.lfa-migrate.tar.gz`).
  Volatile `/proc`, `/sys`, `/dev`, `/run`, `/tmp` contents and package
  caches/lists/logs are excluded; busy instances and low free space are
  refused; restoring or replacing an existing rootfs first saves a
  pre-restore snapshot (`--no-pre-restore` skips). See
  [docs/SNAPSHOTS.md](docs/SNAPSHOTS.md).
- `lfa serve` runs an instance as a phone-as-server: a headless keepalive
  login plus opt-in guest sshd on the slot port (loopback `127.0.0.1` by
  default; `--lan` is explicit and warned), the existing `lfa web` desktop
  share (requires a running display and is LAN-reachable), pairing details
  and host-key fingerprint (`pair --qr` needs `qrencode`), explicit wake-lock
  holders, read-only battery/thermal hints, and the headless Termux:Boot
  hook. `start`/`stop`/`status`/`ssh`/`web`/`pair`/`wake`/`enable`/`disable`/
  `logs` manage it without touching Termux's sshd on `8022`. See
  [docs/SERVE.md](docs/SERVE.md).
- `lfa recipe` applies declarative `lfa-recipe-v1` environments: built-ins
  (`minimal`, `python-dev`, `web-dev`, `office`, `retro-gaming`,
  `code-server`) or a local file are parsed as key/value data (never sourced
  or `eval`'d), with validated package lists per package manager and shell
  environment exports. `apply` stages one guest script to install packages,
  writes `/etc/profile.d/lfa-recipe-<name>.sh` atomically, and guards hooks
  once per recipe with guest markers; local recipe hooks are skipped unless
  `--allow-hooks` is explicit. `list`, `show`, `validate`, `export` and
  `--dry-run` inspect safely; export writes a mode-`0600` recipe (refuses
  overwrite without `--force`). See [docs/RECIPES.md](docs/RECIPES.md).
- `lfa doctor` (`doc`) diagnoses an instance host-side and read-only:
  dpkg state/half-configured packages, the proot-safe statoverride shim,
  snap leftovers, D-Bus launch helper registration, stale X locks, guest home
  ownership, missing desktop/VNC components, disk space and EOL apt sources.
  `--fix` applies safe host/guest repairs, `--dry-run` plans them, `--json`
  is machine-readable, and destructive snapd purge/snap removal waits for
  `--yes`; missing desktop packages and low disk space stay manual hints.
  `lfa support-bundle` aliases `lfa diagnostics`. See
  [docs/DOCTOR.md](docs/DOCTOR.md).
- `lfa shield` locks guest files or folders in place for new LFA-launched
  sessions by overlaying a host mask the Termux app cannot access over every
  known guest alias (canonical rootfs path, `$PREFIX` alias, shared storage
  aliases and `/tmp`); files are not moved, copied or encrypted. `add`/`enable`
  and `remove`/`disable` manage a small per-instance policy under
  `$PREFIX/var/lib/lfa/shield/<instance>.conf` (directory `0700`, file
  `0600`) that is parsed as data and never sourced or `eval`'d. `status`,
  `list`, `on`, `off`, `--json` and `--dry-run` inspect or batch-change saved
  locks; system paths, symlink escapes and hard-linked files are refused
  (hard links require `--force`). Changes apply to new sessions only and
  direct `proot-distro login` outside LFA does not receive the flags. It is a
  guest-only access guard, not encryption or protection from Termux itself.
  See [docs/SHIELD.md](docs/SHIELD.md).
- `lfa features` opens a read-only feature center for every LFA service,
  switch, per-instance feature and tool. In a terminal the default is an
  interactive TUI (`Up`/`Down` or `j`/`k`, PgUp/PgDn, Home/End, `e`/`d`,
  Space/Enter, `/` filter, `c` clear, `i` cycle instance, `r` refresh, `?`
  help, `q` quit); piped output is `--plain`, and `--json` emits a stable
  array. Status reads local state files only (no daemon, network call or
  guest login); confirmed toggles delegate to the canonical `lfa ...`
  command and there is no bulk enable/disable all. The TUI restores the
  terminal, cursor and alternate screen on every exit path. See
  [docs/FEATURES.md](docs/FEATURES.md).
- `lfa tailscale` is a temporary-only Tailscale userspace spike under
  `$PREFIX/tmp/lfa-tailscale-test`: `spike` downloads the Termux/Android build
  (`bropines/tailscale-termux-cli` release binaries), verifies both against
  `SHA256SUMS`, isolates `HOME`/XDG/`TMPDIR`, tests
  `tailscaled --tun=userspace-networking`, checks the local API and
  `tailscale serve` command, writes `spike-report.json`, and stops the test
  daemon. Official static Linux binaries hit Android seccomp `SIGSYS`
  (`faccessat2`) in the CLI, hence the Android build; nothing is installed
  system-wide or uses `/dev/net/tun`. A live tailnet login/serve still needs
  your account. See [docs/TAILSCALE.md](docs/TAILSCALE.md).
- `lfa microphone` (alias `lfa mic`) exposes the phone microphone to guests
  as a live PulseAudio source `lfa_microphone` using
  `scrcpy --audio-source=mic` over a paired adb connection, `ffmpeg` PCM
  decode and `module-pipe-source`; `lfa mic record` prefers that live path
  and falls back to Termux:API `termux-microphone-record` with `ffmpeg`
  conversion. `start`, `stop`, `status`, `doctor`, `record` and `clean` keep
  runtime files under `$PREFIX/tmp/lfa-microphone` (shared as
  `/tmp/lfa-microphone`). No kernel/ALSA mic, root or VPN slot is used; live
  audio needs `lfa adb pair`. See [docs/MICROPHONE.md](docs/MICROPHONE.md).
- `lfa audio` loads a low-latency PulseAudio output sink through Termux's
  Android `module-aaudio-sink` (`latency=`, `rate=`, `pm=`), with
  `module-sles-sink` latency fallback, switches the default sink, restores
  the previous sink on disable, and re-applies a saved preference when an
  instance's slot PulseAudio starts. `status`, `doctor`, `enable`, `disable`,
  `apply`, `benchmark` and `clean` keep preferences under
  `$PREFIX/var/lib/lfa/audio` and runtime state under `$PREFIX/tmp/lfa-audio`.
  No package, native binary, root, kernel/ALSA device or PipeWire install is
  required; `benchmark` reports the software buffer path and playback time,
  not acoustic latency. See [docs/AUDIO-LATENCY.md](docs/AUDIO-LATENCY.md).
- `lfa distcc` manages Termux and guest `distccd` workers (loopback
  `127.0.0.1` by default, `--lan` opt-in with a private allowlist), manual
  `HOST[:PORT]` peers or private-IPv4 LAN discovery, compiler/version checks
  and peer reachability in `doctor`, and `env` exporting `DISTCC_HOSTS`,
  `DISTCC_FALLBACK=1` and `CC="distcc CMD"`. `enable`, `disable`,
  `worker`, `peers`, `discover`, `status` and `clean` keep configuration under
  `$PREFIX/var/lib/lfa/distcc` and runtime files under `$PREFIX/tmp/lfa-distcc`.
  It uses the ordinary `distcc` package (`pkg install distcc`), installs
  nothing automatically, and never scans public address ranges. See
  [docs/DISTCC.md](docs/DISTCC.md).

### Portability and convenience

- Export a customized Linux install as a `.tar.gz` file in the Android
  `Downloads` folder. Another user can place the file in `Downloads` and use
  Import to clone the setup.
- If Termux:Widget is installed, the script generates shortcuts for
  `Start-Linux` and `Terminal-Linux`.

## Installation

### Prerequisites

Download and install [Termux](https://f-droid.org/en/packages/com.termux/) from
F-Droid.

> Warning: do not use the Google Play Store version of Termux. It is outdated
> and broken.

### Rolling release

`main` is the rolling channel. When CI passes on `main`, the release workflow
publishes the newest build to the `rolling` branch and the `rolling-latest`
pre-release. This channel has the newest merged features and is not pinned.

```bash
pkg update -y && pkg install git -y
git clone --depth 1 --branch rolling \
  https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android
chmod +x install_linux.sh
./install_linux.sh
```

Update it later with `git -C ~/Linux-For-Android pull --ff-only`. The same build
is downloadable from the
[`rolling-latest` release](https://github.com/pdev-labs/Linux-For-Android/releases/tag/rolling-latest)
as a minimal install archive, a full source archive (tar.gz or zip) and
`SHA256SUMS`. See [docs/RELEASING.md](docs/RELEASING.md) for both channels.

### Alpha build

> The `2.0.0-alpha` snapshot is on the `alpha` branch, separate from `main` and
> the rolling channel. It adds custom rootfs and ISO images, separate storage
> policies, VirGL, MediaCodec decode, browser access, and an experimental
> Vulkan compute probe. It can break between commits, and the GPU compute path
> is blocked on the stock Termux renderer. Install the stable `v1.7.1` unless
> you are testing it, and back up your instances first.

See [docs/ALPHA.md](docs/ALPHA.md) for the detailed install and setup guide.

```bash
pkg update -y && pkg install git -y
git clone --depth 1 --branch alpha \
  https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android
chmod +x install_linux.sh
./install_linux.sh
```

Choose Guided setup when the installer starts. To return to the stable release,
install again with `--branch v1.7.1`. The same snapshot is downloadable from the
[`alpha-latest` pre-release](https://github.com/pdev-labs/Linux-For-Android/releases/tag/alpha-latest).

### Download from a release

Every release carries a complete, checksummed copy, so you do not need `git`.
Pick the smallest file that matches what you need.

| Asset | Use it for |
|---|---|
| `linux-for-android-<name>-minimal.tar.gz` | install only; smallest download |
| `linux-for-android-<name>-full.tar.gz` | complete source, docs and tests |
| `linux-for-android-<name>-full.zip` | the same tree for unzip/Windows users |
| `SHA256SUMS` | verify any download |
| `install_linux.sh` | compatibility only; it needs `lib/` |

`<name>` is the stable tag (`v1.7.1`), `rolling` or `alpha`. Stable example;
replace the tag with the newest one:

```bash
pkg update -y && pkg install curl tar -y
curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/v1.7.1/linux-for-android-v1.7.1-minimal.tar.gz
curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/v1.7.1/SHA256SUMS
sha256sum -c SHA256SUMS
tar -xzf linux-for-android-v1.7.1-minimal.tar.gz
cd Linux-For-Android-v1.7.1
chmod +x install_linux.sh
./install_linux.sh
```

For rolling use `rolling` in place of the version; for alpha use `alpha`. The
release page repeats the exact commands for that build. Archives have no
`.git`, so update by downloading the newer minimal archive and running
`install_linux.sh` again. The full asset set, build pipeline and limits are in
[docs/RELEASING.md](docs/RELEASING.md).

### Command line

The installer itself keeps its original flags:

```text
-h, --help       show usage and exit
-V, --version    print the version
    --list       list installed distributions
    --doctor     repair the selected distribution
    --yes        quick setup, all defaults, no menus
    --debug      keep the generated guest script for inspection
```

`--help` and `--version` work outside Termux too. Everything else still has
its interactive path in the menu.

After an install, `lfa` is the command line for day-to-day work. It is a
private copy of the manager, so it keeps working if the cloned repository is
moved or deleted. `-i` is shorthand for `--instance` everywhere the long form
is accepted. `lfa doctor` is the new host-side diagnostic/self-healing
command; the installer flag `./install_linux.sh --doctor` and the menu's
repair action keep the original apt/dpkg repair behavior.

| Command | What it does |
| --- | --- |
| `lfa install` (`i`, `in`) | install without menus; accepts `-d/--distro`, `--iso`, `--rootfs`, `--android-storage`, `--external-storage`, `-D/--desktop`, `-b/--backend`, `-a/--autostart`, `-u/--user`, `-H/--hostname`, `-t/--timezone`, `-s/--software`, and `-i` |
| `lfa list` (`ls`, `l`) | list installed distributions (`-j/--json` for scripts) |
| `lfa status` | show desktop, backend, autostart, and running state (`-j/--json`); also checks for a newer manager release |
| `lfa start` (`desktop`) | start the desktop; `-x/--x11` or `-v/--vnc` forces a backend, `-r/--restart` replaces a running session |
| `lfa shell` (`sh`) | open a terminal; `--root` or `-u/--user` picks the account |
| `lfa stop` | stop a desktop; `--all` stops every instance |
| `lfa menu` (`manager`) | open the full interactive manager menu (install, update, backup, repair) |
| `lfa switch` (`sw`) | switch `x11`, `vnc`, or `both`; `-r` removes the old backend's packages, `-k` keeps them, `-f` forces |
| `lfa autostart` (`as`) | set boot desktop to `x11`, `vnc`, or `none` |
| `lfa update` (`upg`) | update one distribution |
| `lfa fix` (`fx`) | apply the latest manager fixes to one distribution, no menus |
| `lfa doctor` (`doc`) | self-healing diagnostics: read-only checks, `--fix` safe repairs, `--yes` destructive snap cleanup, `--dry-run`, `--json` |
| `lfa recipe` | declarative `lfa-recipe-v1` environments: `list`, `show`, `validate`, `apply` (`--dry-run`, `--allow-hooks`), `export` |
| `lfa shield` | guest-only path locks for new LFA sessions: `add`/`enable`, `remove`/`disable`, `status`, `list`, `on`, `off`, `--json`, `--dry-run`, `--force` hard-link override |
| `lfa features` | feature center for all services, per-instance features and tools: TUI by default on a TTY, `--plain`, `--json`, `--tui`, `-i NAME`; read-only status and confirmed canonical toggles |
| `lfa backup` (`bk`) | write `~/<instance>-backup.tar.gz` |
| `lfa restore` (`rs`) | restore a backup file |
| `lfa remove` (`rm`) | delete a distribution (`-y` skips the question) |
| `lfa compat` (`cx`) | list, explain, enable, or disable compatibility shims |
| `lfa android` | check, install, test, and bridge the Termux:API clipboard, notifications, open and share features |
| `lfa adb` | wireless pairing, wired USB OTG through `termux-usb`, and real adb in Termux or the guest |
| `lfa usb` | detect, identify (info/types), run, list, scan, attach, tty, flash, backup, and exec real USB devices through Termux:API |
| `lfa camera` | Android camera as `/dev/video0` V4L2: live stream, guest shim, stills, and torch |
| `lfa microphone` (`lfa mic`) | Android microphone as a live PulseAudio source via `scrcpy --audio-source=mic`; recording prefers live scrcpy and falls back to Termux:API |
| `lfa audio` | low-latency Android output: PulseAudio AAudio sink with OpenSL ES latency fallback, saved default-sink restore, slot autostart, and software-path benchmark |
| `lfa distcc` | distributed C/C++ builds: Termux/guest `distccd` workers, loopback default with `--lan` opt-in, manual/discovered peers, compiler checks and local fallback |
| `lfa display` | phone/desktop display profiles: DPI, panel scale, fonts, cursor, and geometry watcher |
| `lfa scratch` | temporary home or rootfs clone sessions: `start`, `list`, `clean` |
| `lfa slots` | per-instance display `:N`, VNC `5900+N`, Pulse `4712+N`, SSH `2200+N`; `list`, `show`, `clean` |
| `lfa ssh` | opt-in guest sshd on the instance slot port; `status`, `enable`, `start`, `stop`, `disable`, `--lan` |
| `lfa headless` | background server without desktop/X11/VNC/Pulse; `start`, `stop`, `status`, `list`, `enable`, `disable`, `logs` |
| `lfa memguard` | sample free RAM, warn on low/critical memory, and optionally stop headless servers; `status`, `check`, `start`, `stop`, `disable`, `logs` |
| `lfa bundle` | portable instance bundles with manifest and checksums: `create`, `info`, `verify`, `restore` |
| `lfa snapshot` / `lfa migrate` | full rootfs snapshots with manifest/checksums, pre-restore rollback safety, and portable migration export/import |
| `lfa serve` | phone-as-server mode: headless keepalive, opt-in guest sshd (loopback default or explicit `--lan`), web desktop share, pairing/QR, wake lock, battery/thermal hints, boot hook |
| `lfa tailscale` | temporary userspace Tailscale spike (Termux build + SHA-256 verify), start/stop, login and `serve` passthrough under `$PREFIX/tmp/lfa-tailscale-test` |
| `lfa containers` | optional userspace OCI runtimes in a guest: configure Podman (vfs, crun `--cgroup-manager=disabled`) or udocker (proot-safe env) without root |
| `lfa appimage` (`app`, `ai`) | extract an AppImage once and add a menu entry |
| `lfa run` | run an AppImage once without installing it |
| `lfa storage` | Android storage status, repair, run, protected data helpers, and separate Android/external access toggles |
| `lfa share` | files between distros: one folder at `/shared` and every other instance at `/distros/<name>` |
| `lfa web` | share the running desktop with a browser on the local network; `start`, `status`, `stop`, `doctor` |
| `lfa codec` | hardware video decode through Android MediaCodec; `enable`, `disable`, `status`, `start`, `stop`, `doctor`, `test`, `play`, `env`, `run` |
| `lfa gpu` | VirGL GPU rendering for the desktop; `status`, `on`, `off`, `test` |
| `lfa gpu compute` | experimental Vulkan compute over Venus; `status`, `test` (`--install`) |
| `lfa wayland` / `lfa wl` | nested Wayland session: install, start, stop, status, doctor, and compositor choice |
| `lfa diagnostics` (`diag`, `support-bundle`) | write a redacted support bundle |
| `lfa notice` | `on`, `off`, or `status` for the `start-linux` change notice |
| `lfa version` (`ver`) / `lfa help` | version and command list |
| `lfa check-update` | ask GitHub for a newer manager release; prints it and posts an Android notification through Termux:API |

Short commands exist only where they cannot be confused with another one:
`status`, `stop`, `usb`, `camera`, `storage`, `web`, and `android` stay spelled
out. The long forms always work.

Examples:

```bash
lfa install --distro ubuntu --desktop xfce4 --backend both -i ubuntu
lfa install --rootfs ~/storage/downloads/debian-rootfs.tar.gz -i debian-custom
lfa install --iso ~/storage/downloads/alpine-live-arm64.iso -i alpine-live
lfa start -i ubuntu --vnc
lfa shell -i ubuntu --user
lfa switch x11 -i ubuntu --remove-old
lfa autostart vnc -i ubuntu
lfa install --distro debian --desktop xfce4 --software python,git,htop -i dev
lfa compat list
lfa android test
lfa adb setup
lfa adb status
lfa adb guest on -i ubuntu
lfa usb status
lfa usb scan
lfa usb enable -i ubuntu
lfa usb exec 001/002 -- lfa-usb desc
lfa camera info
lfa camera start
lfa camera enable -i ubuntu
lfa mic status
lfa mic start -i ubuntu
lfa mic record ~/voice.wav --seconds 5
lfa audio status
lfa audio enable -i ubuntu --latency-ms 10
lfa audio benchmark --json
lfa distcc status
lfa distcc enable --peer 192.168.1.20
lfa distcc worker start
eval "$(lfa distcc env)"
lfa display status -i ubuntu
lfa display profile desktop -i ubuntu
lfa display profile auto -i ubuntu
lfa scratch start --mode home -i ubuntu
lfa scratch start --mode system --keep -i ubuntu
lfa scratch start --mode fast -i ubuntu
lfa scratch list
lfa scratch clean
lfa slots list
lfa slots show ubuntu
lfa ssh status -i ubuntu
lfa ssh enable -i ubuntu
lfa headless start -i ubuntu --ssh
lfa headless status -i ubuntu
lfa memguard status
lfa memguard check --low-mb 1000 --critical-mb 500
lfa bundle create -i ubuntu -o ~/ubuntu.lfa-bundle.tar.gz
lfa bundle verify ~/ubuntu.lfa-bundle.tar.gz
lfa bundle restore ~/ubuntu.lfa-bundle.tar.gz -i ubuntu-copy
lfa snapshot create -i ubuntu --label before-upgrade
lfa snapshot list -i ubuntu --json
lfa snapshot restore -i ubuntu before-upgrade
lfa migrate export -i ubuntu -o ~/storage/downloads/ubuntu.lfa-migrate.tar.gz
lfa migrate import ~/storage/downloads/ubuntu.lfa-migrate.tar.gz -i ubuntu-copy
lfa serve start -i ubuntu --wake
lfa serve pair -i ubuntu --qr
lfa serve status -i ubuntu --json
lfa recipe list
lfa recipe apply python-dev -i ubuntu --dry-run
lfa recipe apply python-dev -i ubuntu
lfa recipe export -i ubuntu > ubuntu.recipe
lfa doctor -i ubuntu --json
lfa doctor -i ubuntu --fix
lfa support-bundle
lfa shield add /home/user/Private -i ubuntu
lfa shield add "/sdcard/My Documents/Taxes" -i ubuntu
lfa shield status -i ubuntu --json
lfa shield off -i ubuntu
lfa shield remove /home/user/Private -i ubuntu
lfa features
lfa features --plain -i ubuntu
lfa features --json
lfa tailscale spike
lfa tailscale status
lfa tailscale serve --bg http://127.0.0.1:8080
lfa containers setup -i ubuntu --engine udocker
lfa containers status -i ubuntu
lfa appimage add ~/Foo.AppImage
lfa appimage run Foo
lfa storage status
lfa web start -i ubuntu
lfa web status -i ubuntu
lfa codec enable -i ubuntu
lfa codec play ~/Videos/sample.mp4
lfa gpu status
lfa gpu on -i ubuntu
lfa wayland install -i arch --resolution 2408x1080
lfa wayland start -i arch
lfa wayland status -i arch
lfa notice off
```

When more than one distribution is installed, commands that operate on one
instance require `-i` instead of guessing. `lfa start`, `lfa shell`, and
`lfa stop` otherwise reuse the last instance you started.

### Compatibility shims and the Android bridge

Two optional layers make missing components easier to diagnose:

```bash
lfa compat list                         # what can be shimmed, and how honestly
lfa compat explain docker               # why an entry is not shimmable
lfa compat enable systemctl -i ubuntu   # tiny service supervisor in the guest
lfa compat disable systemctl -i ubuntu

lfa android status                      # Termux:API and bridge state
lfa android install                     # install the termux-api client package
lfa android test                        # read-only battery/location/clipboard probes
lfa android enable battery -i ubuntu    # guest tools read real Android battery data
lfa android clipboard get               # read the Android clipboard
lfa android clipboard set "hello"       # write the Android clipboard
lfa android notify "Build done" "ok"    # post an Android notification now
lfa android open ~/report.pdf           # open a file or URL in Android
lfa android share ~/backup.tar.gz       # share a file through Android
```

`lfa compat` is the Linux side: it maps `systemctl`, `loginctl`, `upower`,
`snap`, and `bwrap` calls to small, visible fallbacks. `lfa android` is the
Android side: it exposes real framework data through files in `$PREFIX/tmp`
(the guest sees them as `/tmp`). It also provides guest wrappers for clipboard,
notification, open and share requests; they queue work under
`/tmp/lfa-android-outbox` and `lfa android pump` delivers it through
Termux:API. They are separate on purpose, so a shim can be disabled without
losing hardware data, and the risky parts are easier to audit.

Neither layer provides a kernel feature. Docker/Podman daemons, Flatpak,
TUN/TAP, iptables, CUDA, ROCm, KVM, and kernel modules remain unavailable.
The full list, with reasons, is in
[docs/INCOMPATIBLE.md](docs/INCOMPATIBLE.md).

### Userspace OCI containers

For running Docker/OCI images **without** a daemon, `lfa containers setup`
optionally configures a userspace runtime inside a guest:

```bash
lfa containers setup -i ubuntu --engine udocker --install   # recommended on proot
lfa containers setup -i ubuntu --engine podman --install    # vfs + crun cgroups off
lfa containers status -i ubuntu
lfa containers disable -i ubuntu
```

The Podman setup writes a `vfs` storage config, disables container cgroups and
`pivot_root`, and wraps `podman` so `crun` receives
`--cgroup-manager=disabled`. The udocker setup installs with `pip --user` and
pre-sets `UDOCKER_DIR`, `UDOCKER_TMPDIR`, `PROOT_NO_SECCOMP=1`, and
`PROOT_TMP_DIR`. Both wrappers carry an LFA marker and a manifest entry, so
`disable` removes only LFA files. This is not Docker: there is no daemon, no
Docker socket, and no security boundary. [docs/CONTAINERS.md](docs/CONTAINERS.md)
documents usage, files, and limits.

### Guest `/proc` and `/dev` bridge

`lfa bridge` makes the guest look less like an Android app and more like a
normal Linux box. It keeps proot-distro's per-container `/dev/shm` (mode
1777), binds synthetic `meminfo`, `cpuinfo`, `swaps`, `boot_id`, and
`hostname`, and preloads a small freestanding library that fixes the paths
Android gets wrong:

```bash
lfa bridge status                 # session, preload, FUSE, DRI, shm
lfa bridge doctor                 # explain what can and cannot be bridged
lfa bridge flags ubuntu           # the proot-distro login flags
lfa bridge ps ubuntu              # guest processes, listed from the host
lfa bridge off                    # disable for new sessions
lfa bridge on                     # enable again
```

The preload normalizes `/proc/thread-self/{exe,cwd,root}` and
`/proc/self/root`, and returns a guest-sized `/proc/self/mounts`,
`/proc/self/mountinfo`, and `/proc/self/cgroup` instead of the host tables.
Login shells get the same variables from
`/etc/profile.d/zzz-lfa-bridge.sh`; the generated `start-linux` and
`terminal-linux` launchers set them on the guest command because proot-distro
v5 drops `LD_PRELOAD` from `-e`.

This is a compatibility view, not a security boundary. FUSE and a DRM render
node are not faked: AppImages are extracted, squashfs images use
`unsquashfs`/`rdsquashfs`, GL uses VirGL, VA-API uses the MediaCodec bridge,
and Vulkan/OpenCL fall back to lavapipe/pocl. Static binaries and Go programs
that bypass libc keep the host view of `/proc`; FUSE mounts, PID namespaces,
and raw DRM ioctls still need kernel support Android does not expose.

### Android camera

`lfa camera` gives a guest the phone's real camera as a V4L2 capture device,
`/dev/video0`, so ordinary Linux applications can use it for video calls,
recording, snapshots, and computer vision.

```bash
lfa adb pair                    # one-time: Wireless debugging pairing
lfa camera start                # back camera -> userspace V4L2 stream
lfa camera start --camera front --size 640x480 --fps 15
lfa camera enable -i ubuntu     # install the guest shim and start
lfa camera status -i ubuntu
lfa camera stop
```

Inside the guest:

```bash
ls -l /dev/video0
ffmpeg -f v4l2 -i /dev/video0 -frames:v 1 shot.png
```

The shim is loaded through `/etc/ld.so.preload` and serves both the V4L2
ioctls and `/sys/class/video4linux/video0`, so libudev-based applications
(Chromium, Firefox, meeting clients) can enumerate it. Source frames come from
`scrcpy --video-source=camera --record=FIFO`, decoded with ffmpeg and pumped
into the shared ring; there is no kernel module and no real character node. Statically linked programs and applications that ignore
`/etc/ld.so.preload` cannot see the shim. `info`, `photo`, and `torch` remain
available through Termux:API for stills and the LED. Full setup, files, and
limits are in [docs/CAMERA.md](docs/CAMERA.md).

### Display profiles

`lfa display` switches a desktop between a phone-sized layout and an
external-monitor layout. It writes a marked block in `~/.Xresources`
(`Xft.dpi`, `Xcursor.size`), updates XFCE through `xfconf-query` (xsettings
DPI, cursor, fonts, xfwm4 title font/theme, and every panel's size/icon-size),
and updates LXQt panel/font files plus `environment.d` when LXQt is detected.

```bash
lfa display status -i ubuntu
lfa display detect -i ubuntu
lfa display profile phone -i ubuntu
lfa display profile desktop -i ubuntu
lfa display profile auto -i ubuntu
lfa display profile toggle -i ubuntu
lfa display dpi 120 -i ubuntu
lfa display watch on|off|status -i ubuntu
```

Phone uses DPI 192, cursor 32, font 11, and panel 40/icon 32; desktop uses
24/9 and 30/20 with DPI 144 (height >= 2000), 120 (>= 1400), or 110. A screen
at least 1366 wide or 900 tall auto-resolves to desktop; anything smaller
resolves to phone. `profile auto` starts a guest watcher that re-applies when
X geometry changes. If Android/DeX keeps the X screen fixed, the manual
`profile desktop|phone` or `dpi N` commands still work. This changes desktop
configuration, not the Android display server. Full details and limits are in
[docs/DISPLAY.md](docs/DISPLAY.md).

### Scratch sessions

Scratch sessions let you try changes and discard them. `start-linux --scratch`
is the fast mode: it copies the guest user's home into a temporary directory
and binds it over the real home, so home changes vanish on exit while package
or system changes persist. `start-linux --scratch=system` clones the complete
rootfs into a temporary proot-distro container, so both home and system changes
vanish; it is slower and needs space for a full copy.

```bash
start-linux --scratch               # temporary home copy (fast)
start-linux --scratch=system        # full rootfs clone (safe)
start-linux --scratch=system --fast # experimental hardlink + copy-up clone
start-linux --scratch --keep        # keep the tree after exit
lfa scratch start --mode home -i ubuntu
lfa scratch start --mode system -i ubuntu
lfa scratch start --mode system --keep -i ubuntu
lfa scratch list
lfa scratch clean
```

Scratch sessions are isolated from `/sdcard`, `/storage`, and `/mnt`. LFA
checks free space before copying, removes temp trees on exit/logout/Ctrl-C and
with `stop-linux`, keeps `--keep` trees until `lfa scratch clean`, and sweeps
stale trees on the next scratch start. `--scratch=system --fast` hardlink-clones
the rootfs and loads a copy-up shim through the clone's `/etc/ld.so.preload`;
shared files are copied to a new inode before writes. It is fast and uses
little data space, but it is interposition rather than a filesystem: static
binaries, direct syscalls, and other bypasses can still reach the original
rootfs, so fast mode is experimental and never the default. It also probes
hardlink creation first and refuses with a pointer to `--scratch=system` when
the destination filesystem or Android SELinux denies hardlinks (common for
Termux app data) instead of falling back to a full copy. Full details and
limits are in [docs/SCRATCH.md](docs/SCRATCH.md).

### Instance slots and guest SSH

Each installed instance gets a stable slot so its display and TCP ports do not
collide with another instance. Slot 1 keeps the old defaults (`:1`, VNC
`5901`, Pulse `4713`, SSH `2201`); slot `N` uses display `:N`, VNC `5900+N`,
Pulse `4712+N` and SSH `2200+N`. State is stored under
`$PREFIX/var/lib/lfa/instances/<name>.env` and allocated with an atomic lock.
`lfa start`/`start-linux` uses the slot's display, VNC port, Pulse runtime
directory and guest `XDG_RUNTIME_DIR`, and `stop-linux` cleans only that
instance's stale display and processes.

```bash
lfa slots list
lfa slots list --json
lfa slots show ubuntu
lfa slots clean
lfa slots clean --force
```

Guest SSH is opt-in and separate from Termux's own sshd on `8022`:

```bash
lfa ssh status -i ubuntu       # --json for scripts
lfa ssh enable -i ubuntu       # port 2201, bind 127.0.0.1
lfa ssh start -i ubuntu
lfa ssh stop -i ubuntu
lfa ssh disable -i ubuntu
lfa ssh enable -i ubuntu --lan # explicit 0.0.0.0 bind; trusted LAN only
```

Guest host keys, `sshd_config`, PID files and the log live under
`$PREFIX/var/lib/lfa/instances/<name>.ssh/` and are bound into the guest at
`/tmp/lfa-ssh` while sshd runs. `PermitRootLogin` is key-only; the normal
guest user can log in with a password or `~/.ssh/authorized_keys`. From
Termux use `ssh -p 2201 <user>@127.0.0.1`; from a PC keep the loopback bind and
forward through Termux's SSH server, or opt into `--lan` on a trusted network.
When the instance slot port is occupied by another process, LFA refuses and
names the port instead of adopting it. An enabled guest sshd starts with
`start-linux` and stops with `stop-linux`. Full details and limits are in
[docs/SLOTS.md](docs/SLOTS.md).

### Headless servers

Run a distribution as a background server without starting a desktop, X11,
VNC or PulseAudio:

```bash
lfa headless start -i ubuntu                     # keepalive login only
lfa headless start -i ubuntu --ssh               # + guest sshd on slot port 2201
lfa headless start -i ubuntu --command "python3 -m http.server 8080"
lfa headless status -i ubuntu --json
lfa headless logs -i ubuntu                      # --follow to tail
lfa headless stop -i ubuntu                      # stops login and guest sshd
lfa headless enable -i ubuntu --ssh              # start now + Termux:Boot hook
lfa headless disable -i ubuntu                   # stop and remove hook/state
```

The default command is `exec sleep 2147483647`, which keeps the proot session
alive without a GUI; a custom `--command` determines the server lifetime. The
configured guest user is used unless `--root` or `--user` is passed. State and
logs live under `$PREFIX/var/lib/lfa/headless/<name>/` (mode `0700`, config and
PID mode `0600`); `enable` writes a separate `~/.termux/boot/lfa-headless-<name>.sh`
hook without touching the desktop boot script. `--ssh` reuses the slot guest
sshd and `--lan` is explicit; Termux's own sshd on `8022` is never changed.
See [docs/HEADLESS.md](docs/HEADLESS.md).

### Memory guardian

Watch Android memory pressure while long builds or headless servers run:

```bash
lfa memguard status
lfa memguard check --json --low-mb 1000 --critical-mb 500  # 0=ok, 1=low, 2=critical
lfa memguard start --interval 10                          # notify only
lfa memguard start --action stop-headless                 # opt-in relief
lfa memguard logs --follow
lfa memguard stop
lfa memguard disable
```

Auto thresholds are 12% of `MemTotal` for low and 6% for critical, with
minimums of 256 MiB and 128 MiB; `--low-mb` and `--critical-mb` override them
(critical must be below low). The guardian reads `MemAvailable` (or
`MemFree + Buffers + Cached` when unavailable), stores config/state/log under
`$PREFIX/var/lib/lfa/memguard/` (mode `0700`), tracks the monitor PID with its
`/proc` start time, and posts Termux:API notifications on low/critical/recovery
transitions. `--action stop-headless` stops only running LFA headless servers
on a critical transition and logs `relieved-instance=NAME`; it never kills
desktops, shells or unrelated processes and never changes Android's low-memory
killer. A polling monitor cannot prevent a sudden spike between samples. See
[docs/MEMGUARD.md](docs/MEMGUARD.md).

### Portable instance bundles

Pack and move an installed distribution with its guest files and LFA
preferences:

```bash
lfa bundle create -i ubuntu                        # ~/ubuntu.lfa-bundle.tar.gz
lfa bundle create -i ubuntu -o ~/storage/downloads/ubuntu.lfa-bundle.tar.gz
lfa bundle info ~/ubuntu.lfa-bundle.tar.gz         # --json for scripts
lfa bundle verify ~/ubuntu.lfa-bundle.tar.gz
lfa bundle restore ~/ubuntu.lfa-bundle.tar.gz -i ubuntu-copy
lfa bundle restore ~/ubuntu.lfa-bundle.tar.gz -i ubuntu --force
```

The archive is format `lfa-bundle-v1` with `manifest.json`,
`rootfs.tar.gz` and `lfa-config.tar.gz`; SHA-256 checksums cover both inner
archives. The outer member list and inner paths are validated (no absolute
or `..` entries), bundles are written atomically with mode `0600`, and an
existing output/target requires `--force`. Restore copies the rootfs and
(unless `--no-state`) display/headless preferences under the target name,
forces headless `AUTOSTART=0`, never imports boot hooks or PID/logs, and
leaves slots to be allocated on first use. Existing target processes are
stopped only with `--force`. See [docs/BUNDLE.md](docs/BUNDLE.md).

### Snapshots and portable migration

Save rollback points locally and move an instance to another phone:

```bash
lfa snapshot create -i ubuntu --label before-upgrade
lfa snapshot list -i ubuntu                        # --json for scripts
lfa snapshot verify -i ubuntu before-upgrade
lfa snapshot restore -i ubuntu before-upgrade      # saves pre-restore first
lfa snapshot restore -i ubuntu before-upgrade --no-pre-restore
lfa snapshot delete -i ubuntu before-upgrade
lfa migrate export -i ubuntu                       # ~/ubuntu.lfa-migrate.tar.gz
lfa migrate export -i ubuntu -o ~/storage/downloads/ubuntu.lfa-migrate.tar.gz
lfa migrate verify ~/ubuntu.lfa-migrate.tar.gz
lfa migrate import ~/ubuntu.lfa-migrate.tar.gz -i ubuntu-copy
lfa migrate import ~/ubuntu.lfa-migrate.tar.gz -i ubuntu --force
```

Snapshots are stored under `$PREFIX/var/lib/lfa/snapshots/<instance>/` with
`0700` directories and `0600` archives. Both snapshots and migration archives
use format `lfa-snapshot-v1` containing `manifest.json`,
`rootfs.tar.gz`/`rootfs.tar.zst` and `lfa-config.tar.gz` with SHA-256
checksums, safe inner path validation and a `rootfs_disk_kib` size for
free-space preflight. Volatile `/proc`, `/sys`, `/dev`, `/run`, `/tmp`
contents, package caches/lists and common cache/log trees are excluded while
the directory entries remain; host display/headless preferences are optional
(`--no-state`) with `AUTOSTART=0`. Creating, restoring or exporting refuses
while the instance appears busy (headless server, guest sshd, desktop or
proot session). Restore and `--force` import over an existing rootfs first
save a `pre-restore-...` snapshot unless `--no-pre-restore`, check target
free space, and move the old rootfs aside with rollback on extraction
failure; migration import removes old target slot/headless state on
replacement and restores preferences under the target name without copying
slots, boot hooks, PID/log state or LFA guest-SSH state. See
[docs/SNAPSHOTS.md](docs/SNAPSHOTS.md).

### Phone-as-server mode

Run a distribution as a background server and connect to it from a terminal
or browser:

```bash
lfa serve start -i ubuntu                      # keepalive + loopback guest sshd
lfa serve start -i ubuntu --no-ssh --command 'python3 -m http.server 8080'
lfa serve ssh on -i ubuntu                     # loopback 127.0.0.1:2201
lfa serve ssh on -i ubuntu --lan               # explicit LAN bind, warned
lfa serve pair -i ubuntu --qr                  # command, fingerprint, QR
lfa serve web on -i ubuntu                     # existing lfa web share, needs display
lfa serve wake status --json
lfa serve status -i ubuntu --json
lfa serve enable -i ubuntu --wake              # boot hook + start now
lfa serve logs -i ubuntu --follow
lfa serve stop -i ubuntu
lfa serve disable -i ubuntu                    # remove state, keys and boot hook
```

`lfa serve` composes the existing headless, slot/guest-SSH and web modules
instead of copying their state. Guest SSH inherits the slot port (`2201` for
slot 1), host keys/config under `$PREFIX/var/lib/lfa/instances/<name>.ssh`
and `127.0.0.1` default bind; `--lan` binds `0.0.0.0` and prints a warning.
The web share delegates to `lfa web start --detach`, requires an already
running X display, prints the one-time passcode (never stored) and is
LAN-reachable while running. Pairing prints the host-key fingerprint; the QR
carries only the SSH command, not a password. Wake-lock holders live in
`$PREFIX/var/lib/lfa/serve/wake.holders` (0700/0600) so stopping one instance
does not release a manual hold. Status adds read-only battery/thermal hints
from `termux-battery-status` (low battery and 45 C warnings). The boot hook
is the headless `~/.termux/boot/lfa-headless-<name>.sh`, and Termux's own
sshd on `8022` is never changed. See [docs/SERVE.md](docs/SERVE.md).

### Tailscale userspace spike (temporary)

Experiment with Tailscale inside proot without `/dev/net/tun` or a persistent
install:

```bash
lfa tailscale doctor
lfa tailscale spike                  # download/test under $PREFIX/tmp/lfa-tailscale-test
lfa tailscale status --json
lfa tailscale start
lfa tailscale login                  # interactive tailnet login
lfa tailscale serve --bg http://127.0.0.1:8080
lfa tailscale stop
lfa tailscale clean
```

Everything (binaries, downloaded files, `HOME`/XDG, `TMPDIR`, state, socket,
logs and report) stays in `$PREFIX/tmp/lfa-tailscale-test` (override:
`LFA_TAILSCALE_ROOT`). `spike` downloads the Termux/Android Tailscale build
from `bropines/tailscale-termux-cli`'s latest release, verifies
`tailscale-<asset>` and `tailscaled-<asset>` against the release
`SHA256SUMS`, stages them in the temp root, runs
`tailscaled --tun=userspace-networking` with an isolated environment and
temp state/socket, checks the local API plus `tailscale serve --help/status`,
writes a mode-`0600` `spike-report.json`, and stops its test daemon. Official
static Linux binaries crash in the Termux CLI with Android seccomp `SIGSYS`
(`faccessat2`), which is why the spike uses the Android build; for tests,
`LFA_TAILSCALE_TARBALL` and `LFA_TAILSCALE_BASE_URL` give offline/local
sources. `start` refuses unless the report says `ready: true`. Nothing is
copied to `$PREFIX/bin` by these commands, no Android VPN slot or Termux sshd
is touched, and a live tailnet login/inbound serve still needs your Tailscale
account and verification from another device. See
[docs/TAILSCALE.md](docs/TAILSCALE.md).

### Android microphone

`lfa microphone` (alias `lfa mic`) gives guests the phone microphone as a
PulseAudio source and records clips:

```bash
lfa mic doctor                         # adb/scrcpy/ffmpeg/pactl and fallback
lfa mic start -i ubuntu                # live source on that instance's Pulse
lfa mic status --json
lfa mic stop
lfa mic record ~/voice.wav --seconds 5 # live scrcpy, Termux:API fallback
lfa mic record --termux-api ~/voice.m4a --seconds 5
lfa mic clean
```

The live path runs `scrcpy --no-video --audio-source=mic --no-playback
--require-audio --record=<fifo> --record-format=mkv` over a paired adb
device, decodes the stream with `ffmpeg` to raw `s16le` PCM, and loads
PulseAudio `module-pipe-source` as source `lfa_microphone` on the default or
selected instance's slot `PULSE_SERVER`. It switches that server's default
source while running and restores it on stop; unloads its recorded module and
kills only its own runner process group. `record` prefers the same live
scrcpy capture and falls back to Termux:API `termux-microphone-record`
(converted with `ffmpeg`, or direct `.m4a` output) when adb/scrcpy is
unavailable; `--scrcpy` forces live and `--termux-api` forces the fallback.
Runtime stays under `$PREFIX/tmp/lfa-microphone` (shared as
`/tmp/lfa-microphone`), with no kernel/ALSA mic device, root, package,
`/dev/net/tun` or Android VPN slot. Live audio requires `lfa adb pair` and
Wireless debugging. See [docs/MICROPHONE.md](docs/MICROPHONE.md).

### Low-latency audio

`lfa audio` switches the default or selected instance's PulseAudio output to
a low-latency Android sink and benchmarks it:

```bash
lfa audio status
lfa audio doctor
lfa audio enable -i ubuntu --latency-ms 10 --rate 48000 --pm 1
lfa audio status -i ubuntu --json
lfa audio benchmark --json
lfa audio disable -i ubuntu
```

`enable` tries `module-aaudio-sink` (`sink_name=lfa_lowlat latency=... rate=...
pm=...`) and falls back to `module-sles-sink` with the same `latency`/`rate`
when AAudio is unavailable or `--backend sles` is chosen. It saves the
previous default sink, switches to `lfa_lowlat`, and `disable` unloads only
its recorded module while restoring that previous sink. Per-instance
preferences are saved under `$PREFIX/var/lib/lfa/audio` and re-applied when
the slot PulseAudio server starts; runtime state and logs stay under
`$PREFIX/tmp/lfa-audio`. `benchmark` plays silent PCM through a temporary
sink and reports the configured fixed latency and measured playback wall
time; it is a software-path benchmark, not an acoustic measurement. No
package is installed, no native helper is compiled and no kernel/ALSA device
or PipeWire dependency is needed (PipeWire is reported if present). See
[docs/AUDIO-LATENCY.md](docs/AUDIO-LATENCY.md).

### Distributed builds

`lfa distcc` runs a small `distcc` cluster with a local Termux worker, optional
guest workers and peers on the local network:

```bash
pkg install distcc
lfa distcc doctor
lfa distcc enable --jobs 4 --peer 192.168.1.20
lfa distcc worker start
lfa distcc status --json
lfa distcc discover --subnet 192.168.1.0/24
eval "$(lfa distcc env)"
lfa distcc worker stop
```

The local worker binds `127.0.0.1:3632` with `--allow 127.0.0.1` by default.
`--lan` is explicit opt-in to bind `0.0.0.0` (or `--listen ADDR`) with an
allowlist that defaults to loopback plus the private RFC1918 ranges; narrow
it with repeatable `--allow CIDR`. `worker start -i NAME` runs `distccd`
inside a guest through `proot-distro`, and worker start ensures the
`$PREFIX/lib/distcc/<compiler>` masquerade symlink for the configured
compiler. `peers` adds/removes manual
`HOST[:PORT]` entries and `discover` probes private IPv4 `/24`-`/30` ranges
only (`--add` saves responders). `env` exports `DISTCC_HOSTS`,
`DISTCC_FALLBACK=1` and `CC="distcc <compiler>"`; `doctor` checks the
local and optional guest `distcc`/`distccd`/compiler versions and targets,
the bind/allowlist and peer reachability. Configuration lives under
`$PREFIX/var/lib/lfa/distcc` and runtime PID/log files under
`$PREFIX/tmp/lfa-distcc`. No package is installed automatically and
compiler versions must match between clients and workers. See
[docs/DISTCC.md](docs/DISTCC.md).

### USB devices

`lfa usb` shows the USB devices Android exposes and gives a guest a real
userspace USB port. Enumeration, descriptors and transfers go through
Termux:API to the device itself.

```bash
lfa usb status                  # Termux:API, host mode, bridge state
lfa usb detect                  # what is plugged in, and what to use
lfa usb info                    # full report: type, vendor, class, interfaces
lfa usb types                   # every USB class LFA can identify
lfa usb run -- python3 tool.py  # pick tty/attach/storage for one command
lfa usb list                    # real devices with a [kind] and type
lfa usb scan                    # Android permission + real descriptors
lfa usb enable -i ubuntu        # helpers, libusb preload, tty bridge
lfa usb attach -i ubuntu        # shell with /dev/bus/usb/001/002 + sysfs
lfa usb attach 001/002 -- lsusb -v
lfa usb tty -i ubuntu           # shell with /dev/ttyUSB0
lfa usb boards                  # supported microcontroller profiles
lfa usb flash --install         # one-time: esptool in the guest
lfa usb flash probe
lfa usb flash write 0x0 /sdcard/firmware.bin
lfa usb backup                  # read flash, detect size, print SHA-256
lfa usb backup --board esp32s3 --out /sdcard/Download/backup.bin
lfa usb watch --interval 5      # poll for hotplug
lfa usb exec 001/002 -- lfa-usb desc
```

Short forms work for the uncluttered ones: `lfa usb ls`, `sc`, `rf`, `en`,
`dis`, `at`, `t`, `x`, `fl`, `bk`, `boards`, `bt`, `blk`. `status` and
`storage` stay spelled out because `st` fits both.

`attach` maps the real usbfs descriptor onto `/dev/bus/usb/BBB/DDD` with a
small preload and binds a sysfs tree built from the real descriptors, so
`lsusb`, PyUSB, dfu-util and other libusb tools work unmodified. `tty` bridges
the device's bulk endpoints to a pty, so `picocom` and `esptool` see a normal
`/dev/ttyUSB0`; DTR/RTS and baud changes are forwarded to the chip. `exec`
stays available for the raw descriptor in `TERMUX_USB_FD`.

proot cannot create device nodes, so the node comes from the preload. LFA
gives every attached device a real userspace port: serial gets
`/dev/ttyUSB0`, storage uses the Android mount (or the raw BOT bridge), adb
uses `lfa adb`, and every other class -- HID, audio, video, printer, wireless,
smart card, hub, DFU, vendor -- gets `/dev/bus/usb/BBB/DDD` through `lfa usb
attach`/`lfa usb run`. Android does not load USB class drivers inside proot,
so ALSA audio, V4L2 webcam and CUPS queues are not created; the raw device is
still available to libusb, pyusb and other userspace tools. The full model,
requirements, security notes, and troubleshooting are in
[docs/USB.md](docs/USB.md).

### Android adb control

`lfa adb` makes the phone its own adb host: the real adb server runs in
Termux and talks to the phone's Wireless debugging, or to a USB target through
Termux:API's `termux-usb`. The Linux desktop can use the same server through
its own distro adb.

```bash
lfa adb setup                   # install adb, pair, save the connect port
lfa adb devices                 # real list, tagged [usb] or [wireless]
lfa adb status                  # engine, server, device, SDK, guest state
lfa adb reconnect               # after a reboot or a rotated port
lfa adb otg setup               # check or install the USB engine
lfa adb otg on                  # wired: plug in, accept the two prompts
lfa adb port 5038               # move off a busy 5037, persisted
lfa adb doctor --fix            # restart the selected engine and reconnect
lfa adb guest on -i ubuntu      # real adb inside the desktop, opt-in
lfa adb guest off -i ubuntu --purge
```

Pair from **Developer options > Wireless debugging > Pair device with
pairing code**. The pairing port and the connect port are different numbers.
After pairing, plain `adb devices`, `adb install`, `adb logcat`, `adb push`,
and `adb forward` work in Termux. The guest gets
`ADB_SERVER_SOCKET=tcp:127.0.0.1:5037` from `/etc/profile.d/zzz-lfa-adb.sh`,
so its adb is a client of the Termux server, not a second server.

Wired mode is an explicit opt-in. `lfa adb otg on` switches the single server
to the USB-capable `termux-adb` engine, so wireless keeps working and a hub
with several targets shows every device. `lfa adb otg setup --install` asks
for a literal `yes` before it runs the pinned third-party installer; the
default is check-only. After that, plugging the target in is enough: accept
Android's USB permission dialog and the RSA prompt on the target. LFA never
kills a non-adb listener on 5037; `lfa adb port` moves its own server instead.

Wireless debugging needs Android 11+. On Android 5 to 10, connect a PC once
with USB debugging and run `adb tcpip 5555`, then `lfa adb connect 127.0.0.1
5555`. `adb shell` is the Android shell user (uid 2000), not root; Gradle,
Android Studio's debugger, Layout Inspector, and the profiler are not part of
adb and do not move into the phone. Some OEMs block same-phone pairing on
loopback; use the LAN IP. The full model, the Android Studio mapping, wired
and auto-discovery details, and the failure table are in
[docs/ADB.md](docs/ADB.md).

### AppImages

An AppImage normally mounts itself through FUSE. proot does not expose
`/dev/fuse`, so a raw `./Foo.AppImage` fails with
`fuse: failed to open /dev/fuse: Permission denied`. LFA extracts the AppImage
instead:

```bash
./Foo.AppImage                    # works: the session exports APPIMAGE_EXTRACT_AND_RUN=1
lfa run ~/Foo.AppImage            # run once, without installing
lfa appimage add ~/Foo.AppImage   # extract once and add a menu entry
lfa appimage list                 # name, app title, install date
lfa appimage run Foo              # launch the installed copy
lfa appimage remove Foo -y        # delete it
```

`lfa appimage add` is the better choice for large apps: it extracts to
`~/.local/opt/appimages/<name>`, writes a launcher in `~/.local/bin`, and adds
a desktop entry, so the menu and the command line share one copy. Direct
execution re-extracts on every launch, which is fine for small tools but slow
for a 100 MB launcher.

Extraction uses `/tmp` (the Termux tmp directory, shared with the guest), so
make sure the phone has free space for the unpacked app. An AppImage that
bundles glibc programs still needs a glibc guest; that part is unchanged by
the extraction method.

### Android storage

Android shared storage appears at `/storage/emulated/0`. LFA also links the
Termux folders under `~/storage`, adds `~/Android`, and puts a Thunar bookmark
and a desktop shortcut in place. `lfa storage fix` recreates the links and
sets the desktop user's primary group to gid 1023.

Android mounts the tree as `1023:1023` with mode `2770`, so a user outside
group 1023 makes Thunar draw a false "unreadable" X on every folder, even
though reads and writes work. The group change removes the X. Restart the
desktop after running the fix.

`chmod` does not work on shared storage. Android generates the permission bits
and mounts the tree `noexec`, so `chmod +x` is ignored even as root. Keep
scripts and binaries in the guest filesystem, or run them through the helper:

```bash
lfa storage status
lfa storage fix -i ubuntu
lfa storage exec /storage/emulated/0/script.sh
lfa storage exec --interpreter python3 /storage/emulated/0/tool.py
```

`lfa storage exec` copies the file to `/tmp`, sets the mode there, runs it,
and removes the copy. `lfa storage status` shows the Termux permission, the
guest group, write access, and the chmod result. The same helper is installed
in the guest as `lfa-run-file`, and Thunar gets a **Run in Linux** entry in the
right-click menu for files under shared storage.

### Sharing files between distros

Every distro has its own home directory, so a file created in one is invisible
in another. `lfa share` gives every guest two mounts instead of making you
copy files around:

- `/shared` is `~/lfa-shared` in Termux — one folder for all distros.
- `/distros/<name>` is another instance's root filesystem.

Sharing is opt-in:

```bash
lfa share on
lfa shell -i debian
ls /shared /distros/ubuntu/home/user
```

The current instance is never mounted into itself. Open a new terminal, or
restart the desktop, after changing the toggle:

```bash
lfa share status
lfa share list
lfa share distros off   # keep /shared, drop /distros
lfa share off           # drop both (files are kept)
```

proot has no read-only bind mode, so `/distros/<name>` is read-write. Editing
another distro's system files changes that distro. Use `/shared` for documents
you only want to pass around. See [docs/SHARING.md](docs/SHARING.md) for the
full behaviour and troubleshooting.

### Storage access policies

Android shared storage and external devices are separate policies. Both are
on by default. Guided setup asks once with four choices (Both, Android only,
External only, None), and the CLI accepts:

```bash
lfa install --distro ubuntu --android-storage off -i ubuntu
lfa install --distro debian --external-storage off -i debian
lfa install --distro debian --no-android-storage --no-external-storage -i minimal
```

Change an existing install without reinstalling:

```bash
lfa storage android disable -i ubuntu
lfa storage external disable -i ubuntu
lfa storage android enable -i ubuntu
lfa storage external status -i ubuntu
```

To change every installed instance at once, add `--all`:

```bash
lfa storage android disable --all
lfa storage external enable --all
lfa storage android status --all
```

Without `--all` or `-i`, the command uses the only installed instance, or
stops and lists them when several exist. `on` and `off` are accepted as
aliases for `enable` and `disable`.

Changes apply to new desktop and terminal sessions. When either category is
off, LFA starts the guest with proot-distro's `--isolated` mode and adds back
only the binds you kept: Android shared storage at `/sdcard` and
`/storage/emulated/0`, or external volumes at `/media/<VOLUME-ID>`. The
disabled category is not reachable through `/storage`. Disabling both also
hides the other Android and Termux host paths that `--isolated` skips.

### Web desktop in a browser

`lfa web` shares the running desktop with another device on the same Wi-Fi.
The viewer opens a URL in a browser, types the passcode printed on the phone,
and gets the desktop with mouse and keyboard control.

```bash
lfa web start -i ubuntu
lfa web status -i ubuntu
lfa web stop -i ubuntu
```

`start` prints the URL and one 8-character passcode:

```text
URL:      https://192.168.1.42:8765
Passcode: K7M2Q9XA
```

The code uses uppercase letters and digits, with 0/O and 1/I left out so it is
easier to read from a screen. It is generated per run, kept in memory, and
never written to the log, the state file, or the diagnostics bundle. Every
viewer that enters it gets full control until the share stops. Use
`--view-only` to send video without input.

The default transport sends H.264 over a WebSocket and the browser decodes it
with WebCodecs. This works on Android, where WebRTC's network discovery is
blocked by the platform. `--transport webrtc` uses go2rtc for a WebRTC stream
on devices where that path is available.

```bash
lfa web start -i ubuntu --size 1920x1080 --fps 30
lfa web start -i ubuntu --encoder x264
lfa web start -i ubuntu --view-only --http
lfa web start -i ubuntu --detach
lfa web start -i ubuntu --transport webrtc
```

`--encoder auto` (the default) picks `h264_mediacodec` when ffmpeg reports it
and falls back to `libx264 -preset ultrafast -tune zerolatency`. The default
captures the whole display at 30 fps. `--size WxH` scales the capture to that
output size, which is useful on a large desktop. The phone's hardware encoder
keeps CPU use low, and the browser decodes H.264 with its own hardware path
when it has one.

The MJPEG fallback keeps up at 60 fps when you ask for it. On the test phone's
hotspot, `--size 1280x720 --fps 60` used about 8 Mbps and
`--size 960x540 --fps 60` about 6 Mbps. The H.264 path uses much less
bandwidth for the same picture. The viewer HUD shows the actual frame rate and
bitrate, so you can tune `--size` and `--fps` against what the viewer can
decode.

WebCodecs gives the lowest latency and needs Chrome 94+, Edge 94+, or Safari
16.4+. Firefox support depends on the build. A browser without WebCodecs
automatically gets an MJPEG fallback, which works in every browser but uses
more bandwidth. Use a WebCodecs browser when you can.

A phone or tablet viewer shows a floating menu button. The touch panel
switches between a relative touchpad and tap-to-position pointer mode, and
adds left, right, and middle click, hold-drag, scrolling, arrow and modifier
keys, plus a text field that opens the on-screen keyboard. It also has Fit,
Stretch, Fill, and 1:1 screen modes with a zoom control. The screen mode is
remembered in the browser.

`lfa web doctor` checks ffmpeg's X11 capture input (`x11grab` or `xcbgrab`)
and H.264 encoders, the Python `websockets` and `python-xlib` modules, the
display, and the LAN address. It also reports go2rtc, which only the optional
WebRTC transport uses.

The server binds to the Wi-Fi IPv4 address, not to cellular or to every
interface. The passcode page runs over HTTPS with a self-signed certificate;
the browser shows a warning once. `--http` skips TLS when the network is
trusted. Five failed passcodes per minute per address are refused, and the
comparison uses `hmac.compare_digest`. The video WebSocket uses the same
session cookie as the page. In the WebRTC transport, go2rtc listens on
`127.0.0.1` only and the Python server proxies the WebRTC handshake.

`Ctrl-C`, `lfa web stop`, and `lfa stop` stop ffmpeg, go2rtc when it is in use,
and the server. A stale PID is never signalled unless its command line still
matches the server.

The share is for the local network and does not open a port on the internet.
If the browser connects but video stays black, check that the Wi-Fi access
point allows client-to-client traffic; guest networks often block it. Try
`--encoder x264` if the phone's hardware encoder fails on a large display.

### GPU acceleration

`lfa gpu` manages VirGL, the path that lets the guest draw with the phone's GPU.
The guest sends OpenGL commands to `virgl_test_server_android`, which uses
Android EGL/GLES and the phone's GPU.

```bash
lfa gpu status                 # every installed instance
lfa gpu status -i ubuntu       # one instance
lfa gpu on -i ubuntu           # enable VirGL, install the server if needed
lfa gpu off -i ubuntu          # force software rendering (llvmpipe)
lfa gpu test -i ubuntu         # run glxgears/glxinfo in the guest
```

`status` reports the backend, `NEED_VIRGL`, whether `virglrenderer-android` is
installed, whether `virgl_test_server_android` is running, whether the desktop
is running, the renderer the guest reports through `glxgears -info` (with
`glxinfo` or `eglinfo` as fallback), and the codec video state. It ends with
one of these verdicts:

- `GPU rendering active`
- `software fallback (llvmpipe)`
- `GPU not active (server stopped)`
- `GPU configured, desktop stopped`
- `software (VirGL disabled)`
- `software (VNC cannot use VirGL)`

`on` writes `NEED_VIRGL="1"` and installs `virglrenderer-android` in Termux if
it is missing. `off` writes `NEED_VIRGL="0"` and stops the VirGL server when no
instance still needs it. In an interactive terminal, both commands ask before
restarting a desktop that is already running, because the change applies to a
new session. `--restart` answers yes without prompting; `--no-restart` saves
the change and leaves the running desktop alone, so it takes effect on the next
start. With several instances, pass `-i NAME` or `--all`.

VirGL needs Termux:X11. `lfa gpu on` refuses a VNC instance and points to
`lfa switch x11 -i NAME`, because the VNC server renders in software and has no
path to the phone GPU. A `both` install can use VirGL when the desktop starts
on X11.

VirGL accelerates OpenGL and GLES drawing for the desktop, browsers, editors,
and other GUI apps. It does not expose Vulkan, OpenCL, or CUDA to the
container. The separate `lfa gpu compute` probe below exercises Vulkan compute
over Venus; CUDA, OpenCL, and native vendor drivers remain unsupported. Browsers
still decode video in software; hardware video decode is a separate path
managed by `lfa codec`, covered next.

### Experimental GPU compute

`lfa gpu compute` is a research probe for running Vulkan compute on the phone's
GPU through Venus. It is not a stable compute runtime.

```bash
lfa gpu compute status -i ubuntu          # does the path look available?
lfa gpu compute test -i ubuntu            # compile, dispatch, verify
lfa gpu compute test -i ubuntu --iterations 100
lfa gpu compute test --all --install      # install guest tools first
```

`status` reports whether the guest Vulkan tools, the Venus client, the server
package, and the host's host-visible memory support look available. `test`
starts a separate Venus server on `/tmp/lfa-venus.sock`, compiles a small Vulkan
compute program in the guest, tries to dispatch a compute shader and verify the
result, and stops the server. The separate socket leaves the OpenGL desktop and
its server alone. `--install` installs `vulkan-tools` and `libvulkan-dev` in the
guest before the test.

The chain is:

```text
guest Vulkan app
  -> Mesa Venus client (libvulkan_virtio)
  -> virgl_test_server_android --venus
  -> Android Vulkan
  -> Mali GPU
```

On the test phone the guest reported `Virtio-GPU Venus (Mali-G615 MC2)`,
Vulkan 1.3.247, and `DRIVER_ID_MESA_VENUS`.

Device enumeration works, but the stock Termux `virglrenderer-android` 1.3.0
package cannot complete the dispatch. It is built with both `minigbm` and
`udmabuf` allocation disabled, so the renderer cannot allocate host-visible
Venus memory. The guest still sees the device, but the compute program is killed
in `vkMapMemory` before it can read its result. `status` reports this reason and
`test` stops before starting the server. A `virglrenderer` build with minigbm or
udmabuf enabled is required, and the device must provide the matching allocator.
The test phone has no `/dev/udmabuf`.

Limits: Vulkan window-system integration (WSI) and presentation are not part
of the test, performance is not characterised, and other devices are not
guaranteed. It does not provide CUDA or OpenCL and does not make DXVK or Proton
games work by itself. The Termux `virglrenderer-android` 1.3.0 package is built
with Venus; this probe is the research path for that support.

### Hardware video decode

`lfa codec` routes VA-API decode from the container to Android's MediaCodec
hardware decoders. H.264 (Constrained Baseline, Main, High), HEVC Main, VP9
Profile 0, and VP8 are supported. The phone's decoder does the work; the
container gets NV12 frames through a small driver.

```bash
lfa codec enable -i ubuntu     # one instance
lfa codec enable --all         # every installed instance
lfa codec status               # enabled and working?
lfa codec status --probe       # also decode a sample
lfa codec test
lfa codec play ~/Videos/sample.mp4
```

`enable` builds a Termux-side daemon and a libva driver inside the container.
Use `-i NAME` for one instance or `--all` for every installed instance. The
daemon is shared, so it is built once. `disable -i NAME` and `disable --all`
remove the driver again. The daemon starts with the desktop and stops with
`lfa stop`. `test` decodes a small sample with the bridge and with software
decode, then compares the two results. `play` runs mpv with
`--hwdec=vaapi-copy` and the right environment. A Termux-local file is copied
into the shared `/tmp` first; `/sdcard`, `/storage`, and container paths are
used as they are.

`status` reports `enabled and working`, `enabled, daemon stopped`, or
`enabled, not working` with the first failing part. Add `--probe` to decode a
sample and confirm the whole path. When more than one instance is enabled, add
`-i NAME` to `status`, `doctor`, `test`, `play`, `env`, or `run` to choose one.

Use it with any VA-API consumer:

```bash
lfa codec run -- ffmpeg -hwaccel vaapi -vaapi_device :1 \
    -hwaccel_output_format vaapi -i in.mp4 -f null -
lfa codec env
```

The container and Termux share `/tmp`, so the daemon socket is
`/tmp/termux-va/termux-va.sock` in the guest. The driver is installed under
`/usr/local/lib/lfa-codec/dri`, separate from the distro's Mesa files.

Two limits matter:

- The bridge copies each decoded frame through the CPU. At low resolutions
  software decode can be just as fast; the gain is CPU headroom and larger
  frames, not a guaranteed higher frame rate. The test phone decoded 1080p
  H.264, HEVC, and VP9 byte-for-byte identically to software.
- Chromium and Firefox need a DRM render node and dmabuf export to use a
  hardware decoder. The container normally cannot open `/dev/dri`, so those
  browsers stay on software decode. mpv and ffmpeg use the copy path; VLC can
  decode with `--avcodec-hw=vaapi`, though its GL output may still choose
  software.

`lfa codec doctor` reports the daemon, socket, driver, libva, and whether a DRM
render node is available. If decode fails, check that the desktop is running
on `:1` and that `lfa codec status` shows the daemon as running.

### Android/data and Android/obb

Android 11 and later block `/storage/emulated/0/Android/data` and
`/storage/emulated/0/Android/obb` for every app, including Termux. The guest
runs as Termux, so it cannot open them, and `chmod`, a bind mount, or "All
files access" does not change that. adb runs as the shell user and is allowed
in, so LFA copies the folders on demand:

```bash
lfa storage data status
lfa storage data list
lfa storage data pull com.example.app both
```

The default destination is `~/storage/shared/Android-backup/<package>`, which
the guest sees at `/storage/emulated/0/Android-backup/<package>`. Pass
`--dest DIR` to put it elsewhere. The copy is a snapshot; changes go back to
the live folder only through adb. The copy is in shared storage, so other apps
can read it. Delete it when you are done.

The data commands need the adb client in Termux and a connection to the
phone's own adbd. Install the client once:

```bash
pkg install android-tools
```

From a PC with USB debugging enabled, run:

```bash
adb tcpip 5555
```

Then `lfa storage data status` connects to `127.0.0.1:5555`. The connection
lasts until the phone reboots. After a reboot, run `adb tcpip 5555` again, or
enable Wireless debugging and pair Termux's adb once.

## Wayland sessions

Termux:X11 is an X11 server, so a Wayland compositor has to run nested inside
it. `lfa wayland` installs Sway with a profile that copies the Hyprland look,
starts it, and stops it. Hyprland is installed too, and started instead when
the phone has a DRM render node that an app can open.

The stock phone does not have one. `/dev/dri/card0` is owned by
`system:system` with mode `660`, and there is no `/dev/dri/renderD128`.
Hyprland's Aquamarine back end needs a render node for dmabuf, so it exits with
`CBackend::create() failed!`. Sway with the pixman renderer does run nested on
X11. The profile keeps the host keybinds, gaps, borders, colours, Waybar,
SwayNC, wallpaper, and the Android battery reading.

```bash
lfa wayland install -i arch --resolution 2408x1080
lfa wayland install -i arch --config ~/hypr-config.tar.gz
lfa wayland start -i arch
lfa wayland status -i arch
lfa wayland doctor -i arch
lfa wayland stop -i arch
```

`--config` imports `hypr`, `waybar`, `kitty`, `wofi`, `swaync`, and `fastfetch`
directories plus `starship.toml` from a folder or a tarball. `--resolution` sets the nested output size, which
is useful because the phone panel is portrait. `lfa wayland session` chooses
`auto`, `hyprland`, `sway`, or `xfce`.

The Vivo V2437 was tested at 2408x1080 with Waybar, SwayNC, SwayBG, the
launcher, the battery bridge, and a working `grim` screenshot. Hyprland
0.57.1 parses the host config but cannot start on that device. Full detail,
logs, and the DRM explanation are in [docs/WAYLAND.md](docs/WAYLAND.md).

![Sway session on the Vivo V2437](docs/screenshots/wayland-sway.png)

### Dedicated display app

Nesting inside an X11 server costs a full X round trip per frame. The display
app runs a small shm Wayland compositor itself and shows the guest desktop on
an Android Surface, the way Termux:X11 shows X11. It is built by GitHub
Actions, and `lfa wd` installs and drives it.

```bash
lfa wd install                 # download the APK and open the installer
lfa wd start -i arch           # start the bridge and the app
lfa wd session -i arch         # start Sway on the app display
lfa wd status -i arch
lfa wd doctor
lfa wd stop
```

The guest connects to `/tmp/lfa-wayland/wayland-0`. A Termux-side bridge binds
that socket, accepts each connection, and passes the connected fd to the app
over Binder. Android's SELinux policy lets the app use that fd but not accept
on a socket owned by Termux, which is why the bridge does the accept. The
shared-UID build creates the socket directly and is the faster option when the
signatures match. Hyprland needs the Aquamarine shm patch series in
`wayland-display/scripts/`; Sway works as-is with `WLR_BACKENDS=wayland`.

On a Vivo T4x 5G running Android 16, Sway 1.12 and kitty render at the native
1080x2408. The same APK may be rejected by an OEM package installer with
"problem parsing the package" even though `apksigner` verifies it; `adb
install` works.

Sources, build instructions, and the patch series are in
[wayland-display/README.md](wayland-display/README.md).

## Older and custom distro versions

The installer defaults to one image per distro. On proot-distro builds that
support OCI images, you can override the tag for a single run with an
environment variable. The tag must exist in the upstream registry and must
include an arm64 build, because the guest runs on the phone's CPU without
emulation.

| Distro | Variable | Default image |
| --- | --- | --- |
| Ubuntu | `LFA_IMAGE_UBUNTU` | `ubuntu:24.04` |
| Debian | `LFA_IMAGE_DEBIAN` | `debian:stable` |
| Kali | `LFA_IMAGE_KALI` | `kalilinux/kali-rolling:latest` |
| Fedora | `LFA_IMAGE_FEDORA` | `fedora:latest` |
| openSUSE | `LFA_IMAGE_OPENSUSE` | `opensuse/tumbleweed:latest` |
| Void | `LFA_IMAGE_VOID` | `ghcr.io/void-linux/void-musl:latest` |
| Alpine | `LFA_IMAGE_ALPINE` | `alpine:latest` |

Examples:

```bash
LFA_IMAGE_UBUNTU=ubuntu:22.04 ./install_linux.sh
LFA_IMAGE_DEBIAN=debian:12 ./install_linux.sh
LFA_IMAGE_FEDORA=fedora:44 ./install_linux.sh
LFA_IMAGE_ALPINE=alpine:3.20 ./install_linux.sh
```

Arch Linux has no variable. The installer picks
`danhunsaker/archlinuxarm:latest` on aarch64 and `archlinux/archlinux:latest`
elsewhere.

The override only works when `proot-distro install --help` advertises OCI image
support. On older proot-distro plugin mode, the installer can only use the
distro aliases shipped with proot-distro. To keep an existing install, choose a
different instance name in guided setup. Each instance has its own rootfs. The
chosen image is recorded as `IMAGE="..."` in
`/etc/termux-linux-manager.conf` inside the guest.

### Custom ISO and rootfs images

The installer can also unpack a userland you provide. This is the same proot
container model as the supported distros: the image must match the phone's
CPU, and the ISO itself is never booted.

| Source | What happens |
| --- | --- |
| Rootfs tarball (`.tar`, `.tar.gz`, `.tar.xz`, `.tar.bz2`, `.tar.zst`) | Extracted directly; a single top-level directory is flattened. |
| Extracted rootfs directory | Copied into the instance. |
| Live ISO or raw image (`.iso`, `.img`, `.zip`) | `7z` unpacks the image, LFA finds the live squashfs (or the ext4 inside Fedora's `squashfs.img`) and extracts that root filesystem. `7zip` is installed automatically when missing. |

Choose **Custom Linux ISO / rootfs** in guided setup (option 9), or use the
CLI:

```bash
lfa install --rootfs ~/storage/downloads/debian-rootfs.tar.gz -i debian-custom
lfa install --iso ~/storage/downloads/alpine-live-arm64.iso -i alpine-live
lfa install --iso ~/storage/downloads/debian-live-arm64.iso -i debian-live \
    --desktop xfce4 --backend vnc
```

`--iso` and `--rootfs` imply `--distro custom`; do not combine them with
another `--distro`. On the CLI, a custom install defaults to `--desktop none`,
because LFA only knows how to drive a desktop for the families it recognises.

LFA reads `/etc/os-release` after extraction and maps the image to Debian,
Ubuntu, Kali, Fedora, openSUSE, Void, Arch, or Alpine. A recognised family
gets the normal desktop/software setup and the same launchers as a distro
installed from proot-distro. If the package manager is unknown, the instance
is installed terminal-only and LFA prints the command to open a root shell;
install a desktop inside the guest with its own package manager if you want
one.

Things that will not work:

- **A different CPU.** proot does not emulate, so an `x86_64` ISO cannot run
  on an arm64 phone. Use an arm64 image (most desktop ISOs are amd64-only).
- **Installer-only ISOs.** Images without a live squashfs/root filesystem
  (for example Ubuntu Server) have nothing for LFA to extract. Use the
  distro's rootfs tarball or cloud image instead.
- **Booting, kernels, and block devices.** There is no kernel, initramfs,
  systemd, loop mount, or block layer under proot. Live-ISO extraction gives
  you the filesystem only.
- **OCI/Docker archives.** These need `proot-distro` v5's own installer.
  Export a plain rootfs instead: `docker export NAME -o rootfs.tar`.

The chosen source and detected identity are recorded as `CUSTOM_SOURCE`,
`CUSTOM_NAME`, and `CUSTOM_ID` in
`/etc/termux-linux-manager.conf` inside the guest.

### Testing an older version

Run the host suite first:

```bash
./tests/test-all.sh
```

It checks the installer logic with stubbed commands. It does not boot the image.
Then install the tag into a separate instance and start the desktop on the
device.

Check these after the install:

- `./install_linux.sh --version` reports the manager version.
- The install finishes without a package error.
- `start-linux` reaches the desktop, or a CLI instance opens a shell.
- `~/start-linux-session.log` has no repeated D-Bus, locale, or GTK failure.
- `cat /etc/termux-linux-manager.conf` inside the guest shows the tag you
  requested.

Record the device, Android version, distro tag, and backend if you report a
result. The verified matrix in this README covers only the tags listed there.

## First-run setup

On a real terminal, move with the arrow keys and press Enter. Shortcuts are
shown at the bottom of every screen:

| Key | Action |
| --- | --- |
| `↑` / `↓` | move the highlight |
| `Enter` | select the highlighted item |
| `1` to `14` | type a number, then `Enter` (multi-digit works) |
| `Space` | toggle a package in the multi-select screen |
| `a` / `n` | select all or none in a multi-select |
| `q` | go back one screen |
| `y` / `n` | answer a confirmation |

Colours turn off automatically with `NO_COLOR=1` or when output is not a
terminal. The first screen offers these paths:

- Quick setup: every default, no questions. It picks Alpine on Android 5/6 and
  Debian elsewhere, CLI-only on small or old phones, `user` / `root` / `root`
  credentials, the device timezone, and `localhost`.
- Guided setup: walks through distro with a recommendation for your device,
  desktop (XFCE4, LXDE, MATE, CLI, plus experimental GNOME on supported
  distros), light or dark wallpaper mode, display server (Termux:X11, VNC, or
  both), hardware acceleration, resolution, optional software, instance name,
  username, user and root passwords typed blind, timezone, hostname, prompt
  style, autostart, storage, SSH, and widget. It then shows a summary with
  passwords masked and installs without asking twice.
- Manager menu: Install, update, repair (Doctor), backup, restore,
  export/import, SSH, browser acceleration, migration, and uninstall, all in
  the same arrow-key UI. Menu 12 also rewrites the proot-safe launchers for VS
  Code, Chromium, and Antigravity on an existing distro.

Answers are saved to `~/.config/linux-for-android/setup.conf` with mode `0600`.
Passwords are base64-encoded, which is obfuscation, not encryption. If the file
exists you get a fourth option, Re-install with saved answers, for one-command
rebuilds. A corrupt file falls back to guided setup instead of crashing.

## Older devices (Android 5/6, e.g. Oppo A37fw)

This configuration was tested end-to-end on Android 5.1.1 with kernel 3.10 on
aarch64.

> **Android 7.0/7.1 (SDK 24/25) is different from Android 5/6.** Termux
> packages are modern, but Termux:X11 and GNOME still need Android 8 (SDK 26).
> LFA tracks the package cutoff and the X11 cutoff separately, warns once,
> recommends VNC and software rendering, and keeps VNC as the default. Explicit
> X11/Both/VirGL tries are allowed (with a confirmation in interactive setup);
> GNOME stays hidden. Android 5/6 still uses the legacy package path described
> below.

### 1. Install the right Termux

- Current Termux requires Android 7 or newer. On Android 5/6, install Termux
  0.118, the last build with Android 5 support, from the F-Droid archive. Do
  not use the Play Store or the latest F-Droid build.
- If packages return 404, run `termux-change-repo` and pick a working mirror.

### 2. What the script handles automatically

- Detects older Android with one compatibility warning per run that
  recommends what works (Alpine or Debian bullseye, VNC, software rendering)
  and installs proot-distro v4.2.0 from source when the package is missing or
  broken.
- Keeps VNC and software rendering as safe defaults. Guided setup still offers
  Termux:X11, Both, and VirGL as **experimental** options; choosing one asks
  `Try anyway?` and explicit CLI choices proceed after the warning. If the X11
  packages cannot be installed, the install/switch falls back to VNC and keeps
  VNC available. GNOME is not offered on Android 5/6/7.
- Skips optional audio backends gracefully when their packages do not exist,
  and a failed VirGL package install continues with software rendering.

### 3. Recommended choices in the wizard

- Distro: Alpine (option 8, musl, about 35 MB) or Debian, which auto-switches
  to bullseye on legacy devices. Ubuntu, Fedora, Kali, Arch, and Void are still
  available to try after a confirmation, but their modern glibc usually fails
  on the 3.10 kernel at the first guest command; Kali also has no legacy
  plugin.
- Desktop: None (CLI only) for 1 to 2 GB RAM phones. XFCE with VNC is also
  verified there, at 3m32s and 204 MB for Alpine 3.18, if you have headroom.
  You need a VNC Viewer app on the phone.
- Software selector: keep it light, with `git` and `htop`. Skip browsers and
  LibreOffice on old phones.
- Keep about 1 GB free before installing. CLI systems are small: Alpine about
  35 MB, Debian about 150 MB plus the package cache.

> On legacy devices the installer pins Alpine to the v3.18 branch. The
> proot-distro image ships edge repositories, and edge glib and GTK abort on
> the 3.10 kernel with `ENOSYS: Function not implemented`, which kills the
> desktop.

### 4. Day-to-day notes

- `start-linux` and `terminal-linux` always ask whether you want the root or
  user terminal. Root is the default. Pick user when you want the
  restricted-feeling shell.
- Install packages with `apk add` on Alpine, `apt install` as root, or
  `sudo apt install` from a user shell. The shim emulates uid 0. Never use
  `su`. Plain `apt install` without `sudo` fails in user shells because `dpkg`
  demands uid 0. On Alpine even that works because `apk` performs no uid
  check. From either terminal you can edit any file and configure services.
  You cannot use `su` or user switching because the kernel `NO_NEW_PRIVS` flag
  makes setuid impossible. You also cannot use `ping`, raw sockets, or
  `mount`. The user shell is not restricted: it owns every file, so elevation
  is unnecessary.
- On Debian bullseye the installer points `bullseye-security` at
  `archive.debian.org` because the suite is EOL and pruned from the main
  mirror.
- `fastfetch` does not exist in bullseye. Use `neofetch`.
- Sharing root-installed tools with `user`: both accounts are the same owner
  underneath, so nothing is permission-blocked. Tools are only invisible when
  they live under `/root`. Link any binary you need into the shared
  `/usr/local/bin`, which is on everyone's `PATH`:

  ```bash
  ln -sf /root/.opencode/bin/opencode /usr/local/bin/
  ```

  Per-user configs stay separate (`~/.config`, `~/.local/share`), so each
  account keeps its own setup while running the same binaries.
- Ignore apt and dpkg warnings about hardware, systemd, or dbus hooks failing.
  Post-install hooks cannot reach real hardware from proot and fail safely.
  Fresh installs ship a proot-safe `dpkg-statoverride` shim that rewrites the
  file in place and never records a missing user or group, plus a
  `policy-rc.d`, so dbus configures cleanly.

## Usage guide

When you run `./install_linux.sh`, it launches the interactive Manager Menu.
From there you can install, update, configure SSH, view the dashboard, export,
import, back up, restore, or uninstall any supported distribution.

Two maintenance options keep old installs healthy without reinstalling:

- 0) Repair a Distro: Doctor for broken `dpkg` and `apt`, half-configured
  packages, and stale `statoverride` rows. Safe any time, and also runs
  automatically before every distro update.
- 12) Apply Latest Fixes: migration for a distro created by an older version of
  this script. It refreshes launchers and `xstartup`, re-applies the saved
  light or dark wallpaper for GUI installs, adds new config keys, fixes the
  hostname prompt, updates the legacy plugin, and rebuilds the uid0 helper if
  needed.

### Starting your Linux desktop

Once installed, you never need to run the setup script again. For daily use,
the `linux` shortcut starts the desktop directly without the classic
terminal/desktop menu:

```bash
linux
```

`linux` accepts the same backend and instance flags, for example
`linux --vnc` or `linux -i ubuntu`. It is a real script in `$PREFIX/bin`, so it
also works from widgets, SSH sessions, and boot scripts.

The classic launcher is still available and opens a start menu:

```bash
start-linux
```

If you installed multiple distributions, it shows a menu asking which one to
boot (or uses the last one). If the install has a GUI, `start-linux` asks what
you want: full desktop, root terminal only, user terminal only, stop the
running desktop, the manager menu, or quit. Terminal modes do not start
display or audio servers. CLI-only installs ask root terminal, user terminal,
manager menu, or quit. Terminal choices default to root when you press Enter.
Use `start-linux --desktop` when you want the direct desktop behaviour without
the menu, or `lfa menu` to open the full manager menu directly.

The first interactive `start-linux` run after upgrading shows a short notice
about `linux` and `lfa`. Hide it permanently with `lfa notice off`, hide it for
one run with `start-linux --no-notice`, or set `LFA_NO_NOTICE=1`. The notice is
never printed by `linux`, non-interactive runs, or Termux:Boot.

When both Termux:X11 and VNC are installed, the menu has a desktop entry for
each backend. The first start has no default, so you must pick one. After a
desktop start, `start-linux` remembers that backend and preselects it next
time. Only one backend runs at a time because both use display `:1` and port
`5901`. `stop-linux` stops whichever backend is running, and stops both if both
were started.

### Changing the display backend

Use `lfa switch` to install a different backend and update the per-instance
config. The default keeps the old packages so you can switch back instantly:

```bash
lfa switch both -i ubuntu            # install the other backend, keep both
lfa switch x11  -i ubuntu            # use X11; VNC packages stay installed
lfa switch vnc  -i ubuntu --remove-old   # use VNC and remove the X11 packages
```

`--remove-old` removes the packages of the backend being left: host
`termux-x11-nightly` for X11, and the distro's TigerVNC package plus the
user's `~/.vnc` and `~/.config/tigervnc` for VNC. The new backend is installed
before the old one is removed, so a failed download does not leave you without
a desktop.

Termux:X11 is shared by every distro on the phone. If another installed distro
still has `SERVER="x11"` or `SERVER="both"`, the manager refuses to remove it
and tells you which distro is using it. Use `--force` only when you mean to
remove X11 for all of them.

On Android 5/6/7, `lfa switch x11`, `lfa switch both`, and the equivalent
installer options warn once with recommendations and then try anyway because
Termux:X11 needs Android 8 or newer. On the target instance, `--remove-old`
keeps VNC installed as a fallback on those devices instead of leaving the
phone with no desktop. If X11 installation fails, nothing is removed and the
message shows `lfa switch vnc -i <instance>`, which restores the server,
password, and xstartup. `start-linux` likewise warns and attempts X11 instead
of refusing up front, and reports the real failure if Termux:X11 is missing.

The same operation is available as menu 14, **Change Display Backend**.

### Quick terminal without servers

```bash
lfa shell
# or the classic shortcut
terminal-linux
```

This opens a shell in a distro without touching PulseAudio, VirGL, or the
display server. `lfa shell` defaults to the user account; `lfa shell --root`
uses the admin account. `terminal-linux` asks which one. Both accept
`-i <instance>`. It is useful for quick admin work and as a Termux:Widget
shortcut, which is created automatically.

### Default credentials and privileges

- GUI sessions run as `user`, with VNC password `root`.
- `start-linux` and `terminal-linux` ask every time: root terminal, which is
  the default and has full admin access, or user terminal. Install packages
  directly with `apk add` on Alpine, `apt install` on Debian or Ubuntu, and so
  on.
- `sudo` is a ritual-plus-emulation shim at `/usr/local/bin/sudo`, with
  password `root`. It asks for the password, then runs your command with a
  tiny `libuid0` preloaded. The helper is built during setup, works like
  fakeroot with no daemon, answers identity queries as uid 0, and neutralises
  `chown`, `setuid`, and `setgroups`, so `sudo apt install` works from a user
  shell. Setup also tells apt to skip its sandbox user because privilege
  dropping is impossible in proot. Real setuid elevation remains impossible
  inside proot and is unnecessary because you already own every file.
- Why no real sudo? Android app processes carry the `NO_NEW_PRIVS` flag, and
  proot cannot grant real root, so `sudo` and `su` can never work inside proot
  on any device. On Alpine the manager is `apk`, not `apt`. Bare `apt` resolves
  to Termux's host copy and fails to link.

### Stopping your Linux desktop

To stop the desktop, display servers, and audio systems, run:

```bash
stop-linux
# or
lfa stop -i <instance>
```

`stop-linux --all` stops every installed instance. The launchers also accept
`-i <instance>`, which is required when more than one is installed.

## Software and app fixes

The Software Selector in the installer is optional. Skipping it costs nothing.
The desktop still installs, and every entry is either a normal package or a
vendor download you can add later. You never need to reinstall the distro just
to add one.

### Add software after installation

Open the root terminal, option 2 in `start-linux`. It needs no password:

```bash
start-linux     # pick X11 or VNC if both are installed, then the root terminal
```

From a user terminal you can also use `sudo`, which asks for the password you
chose during setup. Then install with your distro's package manager:

| Distro family | Package manager |
|---|---|
| Ubuntu, Debian, Kali | `apt install -y <packages>` |
| Fedora | `dnf install -y <packages>` |
| openSUSE | `zypper install -y <packages>` |
| Arch Linux | `pacman -S --noconfirm <packages>` |
| Void Linux | `xbps-install -y <packages>` |
| Alpine Linux | `apk add <packages>` |

Everything the selector offers, in one copy-paste block:

```bash
# Ubuntu / Debian / Kali  (root terminal, no sudo needed)
apt update
apt install -y python3 python3-pip git nodejs npm curl wget htop \
               neofetch vlc gimp libreoffice

# Fedora
dnf install -y python3 python3-pip git nodejs npm curl wget htop \
               neofetch vlc gimp libreoffice

# openSUSE
zypper install -y python3 python3-pip git nodejs npm curl wget htop \
                 neofetch vlc gimp libreoffice MozillaFirefox

# Arch Linux
pacman -S --noconfirm python python-pip git nodejs npm curl wget htop \
                       neofetch vlc gimp libreoffice-fresh

# Void Linux
xbps-install -y python3 python3-pip git nodejs npm curl wget htop \
                neofetch vlc gimp libreoffice

# Alpine Linux (no neofetch; fastfetch is the replacement)
apk add python3 py3-pip git nodejs npm curl wget htop \
        fastfetch vlc gimp libreoffice
```

> The `nodejs` in the distro repositories can be old. For a current Node, use
> [NodeSource](https://github.com/nodesource/distributions) or `nvm`. The
> installer does not pin a Node version.
>
> Fedora: `vlc` is not in the default repositories. Enable
> [RPM Fusion](https://rpmfusion.org/Configuration) first if `dnf install vlc`
> says the package cannot be found. The same applies to some codecs.

### VS Code

Ubuntu, Debian, and Kali have no Microsoft package configured by default. From
the root terminal:

```bash
apt install -y wget gpg
install -d -m 0755 /etc/apt/keyrings
rm -f /etc/apt/keyrings/packages.microsoft.gpg
wget -qO- https://packages.microsoft.com/keys/microsoft.asc \
  | gpg --dearmor > /etc/apt/keyrings/packages.microsoft.gpg
chmod 644 /etc/apt/keyrings/packages.microsoft.gpg
echo "deb [arch=arm64 signed-by=/etc/apt/keyrings/packages.microsoft.gpg] \
https://packages.microsoft.com/repos/code stable main" \
  > /etc/apt/sources.list.d/vscode.list
apt update && apt install -y code
```

The installer checks the Microsoft signing key fingerprint
(`BC528686B50D79E339D3721CEB3E94ADBE1229CF`) before trusting this repository.
When you add it by hand, you are trusting the key you just downloaded.

Then add the proot launcher. This is required because without it VS Code exits
silently:

```bash
cat > /usr/local/bin/code <<'EOF'
#!/bin/sh
# proot has no setuid sandbox; Electron aborts without this flag.
exec /usr/share/code/code --no-sandbox --disable-gpu "$@"
EOF
chmod 755 /usr/local/bin/code
```

Other distros use different packages for the editor:

| Distro | How to get VS Code |
|---|---|
| Fedora or openSUSE | Add the Microsoft repo above, then `dnf install code` or `zypper install code` |
| Arch Linux | `pacman -S code`, or `yay -S visual-studio-code-bin` for the Microsoft build |
| Void Linux | `xbps-install -y vscode` for the Code OSS build |
| Alpine | No ARM64 build. Use `code-oss` from the community repo if you only need the editor |

Running menu 12 (Apply Latest Fixes) does the wrapper step for you, even for a
VS Code installed by hand. It also repoints the desktop entry so the
application menu uses the wrapper.

### Firefox on Ubuntu

The store package is a snap, and snaps cannot run in proot. Use Mozilla's own
ARM64 build:

```bash
apt install -y curl ca-certificates xz-utils
curl -fL 'https://download.mozilla.org/?product=firefox-latest-ssl&os=linux64-aarch64&lang=en-US' \
  -o /tmp/firefox.tar.xz
mkdir -p /opt && tar -xJf /tmp/firefox.tar.xz -C /opt
ln -sf /opt/firefox/firefox /usr/local/bin/firefox
```

### Chromium on Ubuntu

Chromium is also snap-only upstream. The installer uses the Debian arm64 build
instead:

```bash
apt install -y curl ca-certificates gnupg debian-archive-keyring
echo 'deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] \
http://deb.debian.org/debian bookworm main' \
  > /etc/apt/sources.list.d/debian-chromium.list
printf 'Package: *\nPin: release n=bookworm\nPin-Priority: 100\n' \
  > /etc/apt/preferences.d/99-lfa-debian
apt update && apt install -y chromium chromium-common
```

Chromium also needs `--no-sandbox`. Menu 12 writes that wrapper with
`--no-sandbox --disable-dev-shm-usage`, or you can create it:

```bash
cat > /usr/local/bin/chromium <<'EOF'
#!/bin/sh
exec /usr/bin/chromium --no-sandbox --disable-dev-shm-usage "$@"
EOF
chmod 755 /usr/local/bin/chromium
```

### Antigravity IDE

Download the linux-arm archive from
<https://antigravity.google/download>, then:

```bash
mkdir -p /opt/antigravity-ide
tar -xzf Antigravity-IDE.tar.gz -C /opt/antigravity-ide --strip-components=1
cat > /usr/local/bin/antigravity <<'EOF'
#!/bin/sh
exec /opt/antigravity-ide/antigravity-ide --no-sandbox --disable-gpu --use-gl=swiftshader "$@"
EOF
chmod 755 /usr/local/bin/antigravity
```

### Check that it worked

```bash
command -v code chromium firefox libreoffice gimp vlc   # prints a path per app
code --version
```

GUI apps appear in the XFCE menu under Applications, or in a terminal inside
the desktop session:

```bash
code ~/project        # editor
chromium &            # browser
libreoffice --writer  # word processor
```

If a newly installed app is missing from the menu, refresh the cache:

```bash
update-desktop-database /usr/share/applications 2>/dev/null || true
```

### Verified CLI tools

![](docs/screenshots/cli-tools-x11.png)

### Why an app does not open

| Symptom | Cause | Fix |
|---|---|---|
| VS Code, Chromium, or Antigravity do nothing at all | proot cannot provide a setuid sandbox; Electron aborts and the CLI still exits 0 | v1.7.1 writes `--no-sandbox` wrappers automatically. On an older install, run menu 12 |
| Firefox shows "The security sandbox is disabled" | the same limitation; Mozilla only warns | harmless; the browser works |
| Chromium shows "unsupported command-line flag: --no-sandbox" | Chromium warns about the flag the launcher must pass | harmless; dismiss the bar |
| The window opens mostly off-screen, with only a strip visible | a saved window position from a different screen size | delete that app's state, for example `rm -rf ~/.config/Code`, then reopen |
| The app vanishes when the terminal closes | GUI apps live inside the `start-linux` session | start them from the desktop menu, not from a one-off shell |
| `apt` says "requested operation requires superuser privilege" | you are in the user terminal | use the root terminal, or prefix the command with `sudo` |

If something still fails, collect the state and attach it to an issue:

```bash
./install_linux.sh --diagnostics     # ~/lfa-diagnostics-<date>.tar.gz, secrets removed
```

### Tested applications

Captured on a Vivo V2437 running Android 16 with Ubuntu 24.04, XFCE4, and
Termux:X11:

| VS Code 1.144 | Firefox |
|---|---|
| ![](docs/screenshots/vscode-x11.png) | ![](docs/screenshots/firefox-x11.png) |

| Chromium | LibreOffice Writer 24.2 |
|---|---|
| ![](docs/screenshots/chromium-x11.png) | ![](docs/screenshots/libreoffice-writer-x11.png) |

| GIMP | VLC |
|---|---|
| ![](docs/screenshots/gimp-x11.png) | ![](docs/screenshots/vlc-x11.png) |

Antigravity IDE:

![](docs/screenshots/antigravity-x11.png)

CLI tools verified in the same session: Python 3.12.3, Git 2.43.0,
Node 26.13.0, npm 11.20.0, curl 8.5.0, wget 1.21.4, neofetch 7.1.0, and htop
3.3.0.

## Software that cannot run

Some software needs kernel features, namespaces, device nodes, or a real
service manager, and no amount of userspace shimming can provide those. The
short list is:

- `systemd`, `snapd`, Flatpak and bubblewrap sandboxes
- Docker daemons, containerd, LXC/LXD, libvirt, VirtualBox, QEMU/KVM, Waydroid
  (userspace OCI images can use optional `lfa containers` with Podman config or
  udocker; see [docs/CONTAINERS.md](docs/CONTAINERS.md))
- WireGuard/OpenVPN/TUN/TAP, raw packet capture, iptables/nftables enforcement
- CUDA, ROCm, vendor GPU compute, hardware video encode (decode is available
  through `lfa codec`)
- kernel modules, real `mount`/`chroot`/`unshare`, real root/SELinux control
- Bluetooth/BlueZ, NFC, a real kernel camera node, sensors, USB host as
  device nodes (`lfa usb` and `lfa camera` provide userspace access instead)
- Hyprland on a phone without a writable DRM render node, simultaneous X11 + VNC,
  foreign-architecture binaries

Full reasons, the "works with caveats" list, Android 5/6/7 differences, and
what Termux:API can actually expose are in
[docs/INCOMPATIBLE.md](docs/INCOMPATIBLE.md).

## Troubleshooting index

> Detailed guide: [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) covers
> evidence collection, the root cause of each failure, verification steps, the
> recovery ladder, and an error-string index. The entries below are the short
> version.

Jump to a symptom:

| Symptom | Entry |
|---|---|
| Termux randomly exits with signal 9 | [#1 Phantom process killer](#1-the-phantom-process-killer-termux-randomly-crashes) |
| `sudo` and `su` do not elevate | [#2 sudo](issues.md) |
| `apt` prints scary errors during install | [#3](#3-scary-apt-errors-during-installation) |
| `dpkg: requested operation requires superuser privilege` | [#4](#4-dpkg-error-requested-operation-requires-superuser-privilege) |
| `unknown system group 'messagebus' in statoverride` | [#5](#5-dpkg-unrecoverable-fatal-error--unknown-system-group-messagebus-in-statoverride-file) |
| "Cannot establish any listening sockets" | [#6](#6-cannot-establish-any-listening-sockets---make-sure-an-x-server-isnt-already-running) |
| Termux:X11 stays open after `stop-linux` | [#7](#7-termuxx11-app-stays-open-after-running-stop-linux) |
| VS Code or Chromium does not open | [Sandboxed apps](#17-sandboxed-apps-open-and-close-immediately) |
| `groups: cannot find name for group ID ...` | [#8](#8-groups-cannot-find-name-for-group-id-99909997-in-a-user-terminal) |
| Uninstall leaves a ghost distro | [#9](#9-uninstall-says-the-distro-is-gone-but-it-still-appears-or-is-incomplete) |
| Install seems frozen | [#10](#10-installation-seems-frozen-at-setting-up-elementary-xfce-icon-theme) |
| Black screen or "Unable to contact settings server" | [#11](#11-desktop-is-black-or-says-unable-to-contact-settings-server) |
| GTK crash, desktop vanishes | [#12](#12-gtk-crashes-with-gtkerror--bail-out-and-the-desktop-vanishes) |
| `snapd` fails to configure | [#13](#13-snapd-fails-to-configure-unable-to-set-cap_setfcap-effective-capability) |
| GNOME does not start | [#16](#16-gnome-experimental-does-not-start-or-the-desktop-is-broken) |
| Need to switch between X11 and VNC | [3.9 in the detailed guide](docs/TROUBLESHOOTING.md#39-how-do-i-switch-between-termuxx11-and-vnc) |
| `adb` has no device, or the guest adb cannot see it | [adb troubleshooting](docs/ADB.md#troubleshooting) |
| Desktop is too small/big, panel wrong size, or DeX did not resize X | [display profiles](docs/TROUBLESHOOTING.md#display-profiles) |
| Scratch session left a tree, refuses to start, or has no `/sdcard` | [scratch troubleshooting](docs/TROUBLESHOOTING.md#scratch-sessions) |
| `/shared` or `/distros` is missing | [sharing troubleshooting](docs/SHARING.md#troubleshooting) |

Everything else, including known bugs, limitations, and the deferred list, is
in [issues.md](issues.md).

### 1. The "Phantom Process Killer" (Termux randomly crashes)

Starting in Android 12, Android limits background child processes. A Linux
desktop needs many processes, so Android may kill Termux with
`[Process completed (signal 9)]`.

Fix for Android 14 and later:

1. Open Android Settings, then About phone, and tap Build number seven times.
2. Go to Settings, then System, then Developer options.
3. Turn on Disable child process restrictions and restart Termux.

For Android 12 or 13, search for "Termux ADB disable phantom process" to apply
the fix from a PC.

### 2. `sudo` / `su` fail inside the distro ("no new privileges", wrong ownership)

The real binaries can never work here, so every install ships a ritual-only
`sudo` shim. No real `sudo` package is installed.

- `sudo <cmd>` asks for the install-time password (`root`, three tries like the
  real thing), then runs the command with your current identity and passes
  through its exit status. Flags `-i` and `-s` for a shell, `-u` for yourself
  or root, `-v`, `-n`, `-p`, and `-E` behave sanely. Switching to any other
  account is refused with an explanation.
- Why? Android app processes carry the `NO_NEW_PRIVS` flag, and proot cannot
  grant real root, so `sudo` and `su` can never elevate inside proot on any
  device. This was verified: even nested re-execution fails because no host
  binary can link under the outer session. You already own every file, so
  elevation is unnecessary. The shim exists so muscle memory keeps working.

### 3. Scary `apt` errors during installation

While installing packages, you may see red errors such as:

- `Failed to scan devices: Permission denied`
- `Failed to write database /usr/lib/udev/hwdb.bin`
- `Failed to send reload request`

Ignore them. Linux packages try to communicate with physical hardware or the
`systemd` init process during installation. Since you are inside Android
without direct hardware or init access, these post-install hooks fail safely
and do not affect the desktop.

### 4. `dpkg: error: requested operation requires superuser privilege`

Symptom: plain `apt install` fails inside a user terminal while `apt update`
works.

Fix: `dpkg` refuses to run unless uid is 0, and the user shell runs as your
normal uid. Either use `sudo apt install`, since the shim emulates uid 0, or
reopen the distro as a root terminal with `start-linux` or `terminal-linux` and
install there. On Alpine this never happens because `apk` performs no uid
check.

### 5. `dpkg: unrecoverable fatal error ... unknown system group 'messagebus' in statoverride file`

Symptom: every `apt install` or `apt upgrade` aborts with this message, even as
root, while `apt update` still works.

Why: `/var/lib/dpkg/statoverride` contains a row naming a user or group that
does not exist in this guest. `dpkg` validates those rows on every run and
treats a missing group as fatal. Older versions of this installer pre-seeded
dbus's `messagebus` row before the group existed, for example on CLI-only
installs where dbus is never installed.

Easiest fix: update the manager with `git pull`, then run `./install_linux.sh`,
then 3) Manager, then 0) Repair a Distro. Use 12) Apply Latest Fixes for a full
migration of an older install. The Doctor prunes the bad rows, installs the
proot-safe shim, finishes half-configured packages, and audits the database. It
also runs automatically before every Update a Distro.

Manual one-liner inside the distro as root:

```bash
sed -i '/dbus-daemon-launch-helper/d' /var/lib/dpkg/statoverride
```

Then retry `apt install`. New installs cannot hit this. Setup installs a
proot-safe `dpkg-statoverride` shim that validates users and groups and
rewrites the file in place, and stale rows are pruned during setup and before
updates.

### 6. "Cannot establish any listening sockets - Make sure an X server isn't already running"

Symptom: you type `start-linux` and it immediately fails with this error.

Fix: the Termux:X11 display server is stuck running in the background from a
previous session. Run `stop-linux` to clean up the ghost processes, then run
`start-linux` again.

### 7. Termux:X11 app stays open after running `stop-linux`

This is normal. `stop-linux` shuts down the background Linux servers, but it
cannot force-close the Android app window because of Android's security
sandbox. Swipe the Termux:X11 app away in Recent Apps.

### 8. `groups: cannot find name for group ID 99909997` in a user terminal

Symptom: after `start-linux` and choosing the user terminal, the shell prints
this before the prompt.

Why: Android passes the app's supplementary groups into proot. Some of them,
especially the synthesized `99909997`, have no name in the distro's
`/etc/group`, so `groups` and `id` show a warning and the raw number. It is
cosmetic.

Fix inside the distro as root:

```bash
for g in $(id -G); do
  getent group "$g" >/dev/null 2>&1 || echo "android_$g:x:$g:" >> /etc/group
done
```

### 9. Uninstall says the distro is gone but it still appears or is "incomplete"

Why: an older uninstall could stop halfway if a login session was still
running or the rootfs was already damaged. That left a ghost container that
`proot-distro list` still showed.

Fix: update the manager with `git pull`, then run 3) Manager and 10) Uninstall
on that instance. It kills sessions, finishes the deletion, and removes legacy
`installed-rootfs` stubs. If it still cannot remove the directory, check
permissions under `$PREFIX/var/lib/proot-distro`.

### 10. Installation seems frozen at "Setting up elementary-xfce-icon-theme..."

Be patient. This package contains tens of thousands of tiny icon files. proot
translates every file operation through the phone's CPU, so unpacking thousands
of files takes much longer than on a native PC, sometimes 10 to 20 minutes on
mid-range phones. Keep Termux open and let it finish.

### 11. Desktop is black, or says "Unable to contact settings server"

Symptom: Termux:X11 opens, `start-linux` reports the desktop started, but you
only see a black screen or an XFCE error about the settings server. The session
log shows `dbus-update-activation-environment: unable to connect to D-Bus`.

Cause: two proot-specific problems. `dbus-launch` forks a daemon that dies
instantly under proot, and some images ship an empty `/etc/machine-id`, which
stops D-Bus from starting at all.

Fix: update to v1.5.6 or newer. On an existing install, run menu 12, then
`stop-linux` and `start-linux` again. The launchers now prefer
`dbus-run-session`, and the installer generates a machine-id.

### 12. GTK crashes with "Gtk:ERROR ... Bail out!" and the desktop vanishes

Symptom: the XFCE session starts and immediately dies.
`~/start-linux-session.log` shows `Gtk:ERROR:...ensure_surface_for_gicon:
assertion failed`, followed by `Bail out!` and a `bwrap` command line.

Cause: modern GTK on Kali 2026, Arch, Fedora 44, and Void decodes PNG and JPEG
through glycin, which sandboxes its loader with bubblewrap. proot cannot create
namespaces, so the loader fails and GTK aborts the application.

Fix: update to v1.5.6 or newer and run menu 12. The installer drops a
`/usr/local/bin/bwrap` shim that makes glycin fall back to in-process decoding,
and installs `glycin-loaders` where the distro splits them out. You should then
see `WARNING: Glycin running without sandbox.` in the session log.

### 13. `snapd` fails to configure: "unable to set CAP_SETFCAP effective capability"

Symptom: `apt` ends with `dpkg: error processing package snapd (--configure):
... returned error exit status 1`, and every later `apt` command stops on the
same package. This usually appears after installing `ubuntu-desktop` or an app
that pulls `snapd` in.

Cause: snap packages cannot work inside proot. `snapd`'s post-install script
needs `CAP_SETFCAP`, mount namespaces, and a running systemd, none of which
exist in a container without init. It will never configure successfully.

Fix: update to v1.5.8 or newer and run menu 0 (Repair a Distro / Doctor). It
purges a broken `snapd` and pins it off so apt stays usable. Manually:

```bash
sudo dpkg --purge --force-all snapd
sudo apt-get -f install
```

If you need `ubuntu-desktop`, note that it is only a metapackage. Removing
`snapd` does not remove the desktop you already installed.

### 14. `reboot` / `shutdown` say "System has not been booted with systemd" or "Failed to talk to init daemon"

Cause: a proot guest is a container with no PID 1, so there is nothing to
reboot. Android owns the kernel.

Fix: leave the guest with `exit`, then from Termux use `stop-linux` to stop
everything or `start-linux` to restart the desktop. From v1.5.8, `reboot`,
`poweroff`, `halt`, and `shutdown` inside the guest print this guidance instead
of a systemd error.

### 15. Harmless proot warnings you can ignore

- `Detected unsafe path transition / (owned by pdev) to /dev (owned by root)`:
  systemd tooling in a package post-install walking into proot's bind-mounted
  `/dev`. Cosmetic.
- `Creating group 'kvm' with GID 993` or `render`: package post-installs adding
  groups. Harmless.
- `Failed to connect to bus: Host is down`: anything that expects a system
  D-Bus, such as system services, `systemctl`, or `service`, cannot work in
  proot. Use the manager menu or run services by hand.

### 16. GNOME (experimental) does not start, or the desktop is broken

Symptom: `start-linux` reports the desktop started, but the screen stays on the
X cursor, or GNOME starts with no dock or settings and crashes at random.

Cause: GNOME is experimental here. It runs `gnome-shell --x11` without
`gnome-session`, so the services the session normally provides, such as the
systemd user session, logind, portals, and the session manager, are absent.

Fix, in order:

1. Read `~/start-linux-session.log` inside the distro.
2. `A connection to the bus can't be made` or `LoginManagerSystemd` in the log
   means the private system bus is missing. Re-run menu 12 (Apply Latest Fixes)
   so the launcher is regenerated.
3. `Non UTF-8 locale (ANSI_X3.4-1968) is not supported!` or apps exiting with
   status 8 means the session has no UTF-8 locale. Use menu 12.
4. If it says the X11 session is not supported, your GNOME is 49 or newer. Use
   a release with GNOME 48 or older.
5. Switch to VNC if you were using Termux:X11. GNOME crashes far more often
   over X11.
6. Run menu 0 (Doctor), then `start-linux` again. Package upgrades can break
   the session.
7. If Settings crashes, the only known workaround is to wipe
   `~/.cache ~/.config ~/.local`. This also deletes your settings.
8. If it keeps misbehaving, reinstall with MATE (option 3). It has the same
   GNOME heritage, is stable, and needs no systemd.

### 17. Sandboxed apps open and close immediately

Symptom: VS Code, Chromium, or Antigravity "does not open". The command returns
silently, or the window flashes and disappears. Firefox starts but shows "The
security sandbox is disabled".

Why: Electron and Chromium need a setuid sandbox helper. proot cannot create
setuid binaries, so the zygote aborts. VS Code is the worst case: its CLI exits
with status 0 and prints nothing, so it looks like nothing happened.

Fix: v1.7.1 writes safe launchers automatically. On an older install, run
menu 12 (Apply Latest Fixes), or recreate them by hand:

```bash
sudo tee /usr/local/bin/code >/dev/null <<'EOF'
#!/bin/sh
exec /usr/share/code/code --no-sandbox --disable-gpu "$@"
EOF
sudo chmod 755 /usr/local/bin/code
```

Then make the menu entry use it:

```bash
sudo sed -i 's|^Exec=/usr/share/code/code |Exec=/usr/local/bin/code |' \
  /usr/share/applications/com.microsoft.VSCode.desktop
update-desktop-database /usr/share/applications 2>/dev/null || true
```

Chromium needs `--no-sandbox --disable-dev-shm-usage`. The menu 12 wrapper adds
both. The apps cannot fix this proot limitation.

## Contributing

Contributions, issues, and feature requests are welcome. Read
[CONTRIBUTING.md](CONTRIBUTING.md) first. It covers the lint gate, the device
test procedure, and how to add a distro or desktop.

- Bug reports: use the issue form. It asks for version, device, distro, and
  logs.
- Security problems: use [SECURITY.md](SECURITY.md). Never a public issue.
- Design questions: `docs/DECISIONS.md` explains why real `sudo` and systemd are
  out of scope, and what a nested Wayland session can and cannot do.

### Running the test suite

`tests/test-all.sh` exercises the installer end to end with stubbed system
commands: entry modes, the install matrix for modern and legacy distros,
questionnaire validation, generated scripts, the sudo password ritual over a
real pty, and every manager-menu operation. It needs no network, no root, and
no real installs. It requires `bash`, `coreutils`, `timeout`, and `python3`,
plus `script` from util-linux for the pty test, which is skipped if absent:

```bash
chmod +x tests/test-all.sh
./tests/test-all.sh   # expect: PASS=4352 FAIL=0
```

The suite is deliberately stubbed. It cannot prove a desktop actually appears.
The results on two physical devices are in
[docs/TEST-REPORT.md](docs/TEST-REPORT.md).

For the real Android layer, CI boots emulators and runs
`tests/termux-e2e.sh` over SSH. Pull requests run a six-scenario smoke matrix;
a reduced matrix runs weekly, and the full ~700-scenario matrix is a manual,
sharded run. See [docs/CI-ANDROID.md](docs/CI-ANDROID.md) for the architecture,
the pinned APKs, and the emulator-vs-device gaps.

## Credits

Linux-For-Android is created and maintained by
[pdev-labs](https://github.com/pdev-labs), a solo developer.

All original code, documentation, tests, screenshots, and release work in this
repository are by pdev-labs. Upstream projects are dependencies and are
credited below. See [AUTHORS.md](AUTHORS.md).

It builds on these upstream projects:

- [Termux](https://termux.dev/): the Android terminal and package environment
- [proot-distro](https://github.com/termux/proot-distro): the container manager
- [Termux:X11](https://github.com/termux/termux-x11): the X11 display server
- [TigerVNC](https://tigervnc.org/): the VNC server
- [VirGL](https://virglrenderer.github.io/): 3D acceleration
- The eight supported distributions and their package maintainers

## License

This project is licensed under the GNU General Public License v3.0 (GPL-3.0).
Any derivatives, forks, or modifications must also remain open source and be
distributed under the same license.
