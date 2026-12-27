# Linux for Android: frequently asked questions

Linux for Android Manager (LFA) runs a Linux desktop on an Android phone or
tablet through Termux, with no root and no PC. This page answers the questions
people ask before installing it. For the full manual, see the
[README](../README.md); for the blunt list of what cannot work, see
[INCOMPATIBLE.md](INCOMPATIBLE.md).

## What is Linux for Android Manager?

LFA is a Bash installer and manager that wraps
[proot-distro](https://github.com/termux/proot-distro) inside
[Termux](https://termux.dev/). It installs Ubuntu, Debian, Kali, Arch, Fedora,
openSUSE, Void, or Alpine, then configures a desktop (XFCE by default), users,
`sudo`, audio, storage, and a display server. It adds the `lfa` command line,
the classic `start-linux`/`stop-linux` commands, and a home-screen shortcut.
It is created and maintained by [pdev-labs](https://github.com/pdev-labs) and
licensed under GPL-3.0.

## Can I run Linux on Android without root?

Yes. LFA needs no root, no custom ROM, and no unlocked bootloader. It runs
inside the normal Android app sandbox as the Termux app user. Guest `root`
inside the distribution is a file-permission convenience, not Android root.

## Is it a virtual machine, container, or chroot?

No. `proot` is a userspace `ptrace` layer. It emulates path and permission
bookkeeping for a Linux userspace, but it shares the Android kernel and has no
namespaces, cgroups, real init, or device passthrough. It is not Docker, not a
VM, and not a security boundary. That is why Docker, systemd, Snap, Flatpak,
and Wayland compositors do not work.

## How is LFA different from Termux, Andronix, UserLAnd, or a VM app?

Termux is the Android terminal and package source; LFA runs inside Termux and
does not replace it. LFA is a free, open-source Bash script that wraps
`proot-distro`; it is not a standalone store app and not a virtual machine.
Other projects bundle their own apps or take different approaches, so compare
features directly. A VM app runs a separate kernel and is the right choice when
you need real isolation.

## Is LFA free? Does it collect data?

Yes, it is free and open source under GPL-3.0. There are no accounts, ads, or
telemetry. The installer downloads packages from Termux and distribution
mirrors, and `lfa status` may check GitHub for a newer manager release.

## Do I need Termux from F-Droid?

Yes. Install Termux from [F-Droid](https://f-droid.org/packages/com.termux/)
or the official Termux GitHub releases, never the Play Store build, which is
outdated and missing the packages LFA needs.

## Which Android versions are supported?

Android 5.1 (API 22) and newer. Android 16 (API 36) is verified. The
Termux:X11 display backend needs Android 8.0 (API 26) or newer. On Android
5/6/7, LFA warns once, recommends VNC with software rendering (plus Alpine or
Debian bullseye on Android 5/6), and keeps those safe defaults; you can still
choose to try Termux:X11/Both, VirGL, or another distro after a confirmation.
See the [verified hardware table](../README.md#verified-on-real-hardware).

## Which phones, tablets, and CPUs work?

Any device where Termux runs: phones, tablets, and Android app containers.
The guest runs at the phone's own architecture (arm64, armv7, x86_64, or
i386); there is no CPU emulation, so an x86_64 image cannot run on an ARM
phone. A 64-bit device with 4 GB of RAM or more is recommended for a desktop.

## Which Linux distributions can I install?

Ubuntu, Debian, Kali Linux, Arch Linux, Fedora, openSUSE, Void Linux, and
Alpine Linux. Debian/Ubuntu/Kali use apt, Arch uses pacman, Fedora uses dnf,
openSUSE uses zypper, Void uses xbps, and Alpine uses apk. On Android 5/6,
Alpine and Debian bullseye are the practical choices because modern glibc
needs a newer kernel.

## Which desktops and display servers are available?

XFCE is the default and best-tested desktop. LXDE and MATE are offered, and
GNOME is experimental. There are two display backends: Termux:X11 (fastest,
Android 8+) and VNC (works everywhere, including Android 5/6). LFA uses
display `:1` and VNC port `5901`; it cannot run X11 and VNC at the same time.
KDE Plasma, Cinnamon, and Wayland desktops are not supported.

## Does GPU acceleration work?

Partly. With Termux:X11 and a working host GPU, LFA can use VirGL for OpenGL
and GLES rendering. VNC stays on software rendering. There is no stable Vulkan,
CUDA, ROCm, or OpenCL runtime for the guest, and there is no `/dev/dri` render
node or raw DRM access. Browsers stay on software video decode; `lfa codec`
provides VA-API decode through Android MediaCodec for mpv, VLC, and ffmpeg.
See [GPU acceleration](../README.md#gpu-acceleration) and
[INCOMPATIBLE.md](INCOMPATIBLE.md).

## Can I run Docker, systemd, Snap, Flatpak, or Wayland apps?

No. Each needs kernel facilities (namespaces, cgroups, PID 1, mounts,
`CAP_SETFCAP`, or a Wayland compositor) that an Android app sandbox cannot
provide. `lfa compat` offers narrow, honest shims for a few services and
converts some named snaps to distro packages; it does not emulate Docker or
systemd. Snap-only Firefox/Chromium on Ubuntu are installed from Mozilla's
tarball or the Debian Chromium build instead.

## Can I run AppImages and other downloaded applications?

Usually, if the architecture matches. AppImages that self-mount need FUSE,
which proot does not expose, so the type-2 mount fails. LFA can extract the
AppImage instead with `lfa appimage`, or you can set
`APPIMAGE_EXTRACT_AND_RUN=1`. Games with anti-cheat, CUPS printing, and
hardware-accelerated video editors remain out of scope.

## How much storage and RAM do I need?

About 1 GB free for a CLI install, 2.5 GB for a desktop, and 3.5 GB for GNOME.
2 GB of RAM is enough to be useful, but 4 GB or more is recommended for a
desktop; at 2 GB or less the installer defaults to no desktop. It checks free
space before starting.

## Where do my files live, and can I see Android storage?

Each distribution has its own root filesystem and home directory. Run
`termux-setup-storage` once to expose shared storage at `/storage/emulated/0`.
That tree is mounted `noexec`, ignores `chmod`, and on Android 11+ blocks
`Android/data` and `Android/obb`. `lfa storage` has repair, run, and protected
data helpers. See [Storage](../README.md#android-storage).

## Does it start automatically after a reboot?

`lfa autostart x11|vnc|none` chooses which desktop `start-linux` launches.
LFA does not make Termux itself start after an Android reboot; that needs a
separate mechanism such as Termux:Boot, which LFA does not configure. Without
it, open Termux and run `start-linux` after a reboot.

## Is it secure? Does it give me root on Android?

No, it does not root Android and it is not a security sandbox. Everything runs
as the Termux app user (uid), and the guest's `root` account is simulated by
`proot` and a narrow uid-0 helper. Do not use LFA to run untrusted code and
expect isolation; use a real VM or separate device for that.

## Can I use USB devices, serial adapters, cameras, or sensors?

Some Android hardware can be reached through Termux:API (battery, location,
sensor values, camera files). `lfa usb` can attach real USB devices through
`termux-usb`, including serial adapters, and even flash boards. The guest does
not get kernel device nodes such as `/dev/video*`, `/dev/bus/usb`, or
`/dev/ttyUSB*` directly. See [USB.md](USB.md).

## How do I update or remove an installation?

Update one distribution with `lfa update -i NAME`. Update the manager itself by
running `git pull` in the clone and then `./install_linux.sh` again; `lfa fix`
applies the latest compatibility fixes to an existing distribution. Back up
with `lfa backup -i NAME`. Remove with `lfa remove -i NAME -y` or menu option
10. Uninstalling deletes the rootfs and any files inside it.

## How is the project tested?

The host suite runs 1,138 stubbed end-to-end checks with zero failures. Two
physical devices (a 2016 Oppo A37fw on Android 5.1 and a Vivo V2437 on Android
16) were tested for real installs. GitHub Actions boots Android emulators and
runs the same installer over SSH. See [TEST-REPORT.md](TEST-REPORT.md) and
[CI-ANDROID.md](CI-ANDROID.md).

## Who maintains it, and how can I cite it?

LFA is created and maintained by [pdev-labs](https://github.com/pdev-labs), a
solo developer, and is licensed under GPL-3.0. Citation metadata is in
[CITATION.cff](../CITATION.cff).

## Where do I report a bug or a security problem?

Open an issue with the bug form (it asks for version, device, distro, and
logs). Report security problems privately through [SECURITY.md](../SECURITY.md);
never open a public issue for them.
