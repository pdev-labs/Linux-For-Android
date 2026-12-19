# Alpha install and setup

This guide installs the `2.0.0-alpha` snapshot from the `alpha` branch.

Most users should install the stable `v1.7.1` release instead. The alpha is a
development snapshot: it can break between commits, and an alpha install may
need to be replaced rather than upgraded. Back up the instances you care about
before switching.

## Requirements

- Termux from F-Droid, never the Play Store build.
- Android 5.1 or newer. Termux:X11 needs Android 8 or newer; older devices use
  VNC.
- About 1 GB free for a command-line install, 2.5 GB for a desktop, and 3.5 GB
  for GNOME.
- A network connection while the installer downloads packages.

## Install

```bash
pkg update -y && pkg install git -y
git clone --depth 1 --branch alpha \
  https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android
chmod +x install_linux.sh
./install_linux.sh
```

Choose Guided setup. The wizard asks for a distribution, a desktop, a display
backend, and storage policies. The default answers work for a first install.

The same snapshot is downloadable from the
[`alpha-latest` pre-release](https://github.com/pdev-labs/Linux-For-Android/releases/tag/alpha-latest)
as a minimal install archive, a full source archive and `SHA256SUMS`. That path
does not need `git`; see [RELEASING.md](RELEASING.md#install-from-a-release).

## Setup choices

| Choice | What it does |
|---|---|
| Distribution | Ubuntu, Debian, Kali, Arch, Fedora, openSUSE, Void, Alpine, or a custom rootfs or ISO. |
| Desktop | XFCE is the default. GNOME is experimental and uses more space. |
| Backend | Termux:X11 enables VirGL. VNC stays on software rendering and works on older devices. |
| Storage | Both, Android only, External only, or None. A disabled tree is not mounted. |
| Software | Optional apps such as Firefox, Chromium, VS Code, VLC, and GIMP. |

## Enable the new features

### GPU acceleration

```bash
lfa gpu on -i NAME
lfa gpu status -i NAME
lfa gpu test -i NAME
```

VirGL needs Termux:X11 and a running desktop. `lfa gpu off` returns the instance
to llvmpipe. The compute probe is separate and experimental:

```bash
lfa gpu compute status -i NAME
lfa gpu compute test -i NAME
```

The stock Termux renderer has minigbm and udmabuf allocation compiled out, so
the compute dispatch fails before it can verify a result on most phones.

### Hardware video decode

```bash
lfa codec enable -i NAME
lfa codec start
lfa codec status --probe
lfa codec test
```

The bridge copies frames through the CPU, so Chromium and Firefox stay on
software decode. mpv, VLC, and ffmpeg can use `vaapi-copy`.

### Browser desktop

```bash
lfa web start --port 1990
lfa web status
lfa web stop
```

Open the printed URL from another device on the same network and enter the
passcode. The default transport is H.264 over WebSocket with a WebCodecs
decoder; browsers without WebCodecs get MJPEG.

### Custom images

```bash
lfa install --rootfs /path/to/rootfs.tar.gz
lfa install --iso /path/to/image.iso
```

A live ISO is extracted, not booted. Installer-only images still need a rootfs
tarball. proot cannot emulate another CPU architecture.

### Storage policies

```bash
lfa storage android enable -i NAME
lfa storage external disable -i NAME
lfa storage status -i NAME
```

`--all` applies a policy to every instance. Disabling a category starts the
guest with proot-distro's `--isolated` mode and adds back only the enabled
binds.

### Files shared between distros

```bash
lfa share on
lfa share status
lfa share list
lfa share off
```

When sharing is on, every guest sees `/shared` (the Termux folder
`~/lfa-shared`) and `/distros/<name>` for each *other* installed instance. A
file only has to be saved once. It is opt-in, persists across reboots, and
applies to new sessions; restart a running desktop to pick it up. proot has no
read-only bind, so a sibling rootfs is read-write.

### Guest `/proc` and `/dev` bridge

```bash
lfa bridge status
lfa bridge doctor
lfa bridge flags ubuntu
lfa bridge ps ubuntu
```

The bridge keeps proot-distro's per-container `/dev/shm` (mode 1777) and
binds synthetic `/proc` memory, CPU, swap, boot-id, and hostname files. A small
freestanding preload fixes `/proc/thread-self/{exe,cwd,root}` and
`/proc/self/root`, and serves guest-sized `mounts`, `mountinfo`, and `cgroup`
files. Login shells get the environment from
`/etc/profile.d/zzz-lfa-bridge.sh`; `start-linux` and `terminal-linux` inject
it into the guest command because proot-distro v5 drops `LD_PRELOAD` from
`-e`.

This is a compatibility view, not a kernel feature. FUSE and a DRM render
node are not faked. AppImages are extracted, squashfs images use
`unsquashfs`/`rdsquashfs`, GL uses VirGL, VA-API uses MediaCodec, and
Vulkan/OpenCL fall back to lavapipe/pocl. Static binaries and Go programs that
bypass libc keep the host `/proc` view; PID namespaces, FUSE mounts, and raw
DRM ioctls still need kernel support Android does not expose.

### adb without a PC

```bash
lfa adb setup
lfa adb status
lfa adb guest on -i ubuntu
lfa adb otg on
```

Android 11+ pairs Termux with the phone's own Wireless debugging; the real
adb server stays in Termux and plain `adb` works there. On Android 5 to 10,
connect a PC once with USB debugging and run `adb tcpip 5555`, then
`lfa adb connect 127.0.0.1 5555`.

Wired USB is opt-in: `lfa adb otg on` switches the one server to the
`termux-adb` engine, which enumerates through Termux:API's `termux-usb`. A
plugged target then appears after Android's USB-permission dialog and the
target's RSA prompt; no adb command is needed. `lfa adb otg setup` is
check-only unless `--install` is given, and even then it requires a typed
`yes` in a terminal. Wireless keeps working while wired is on.

`lfa adb guest on` is the only command that installs adb inside a distro. It
points the guest client at the Termux server with
`ADB_SERVER_SOCKET=tcp:127.0.0.1:5037` (or the `lfa adb port` value). The
guest adb runs as the Android shell user (uid 2000), not root, and does not
bring Gradle, the Studio debugger, Layout Inspector, or the profiler.
`adb shell` in Termux is unaffected by `lfa adb guest off`.

### USB device types

`lfa usb detect` identifies what is plugged in and which view to use
(`serial`, `storage`, `libusb`, `adb`, `unsupported`). `lfa usb run -- CMD`
applies that decision to one command, and `lfa usb auto on` is an opt-in
session mode: a terminal with a serial bridge gets `/dev/ttyUSB0`, while
storage and adb targets are left unclaimed. Detection reads cached
descriptors and only asks Termux:API when it must; `--no-scan` forbids the
claim entirely. There is no separate `discover` command.

## Verify

```bash
lfa --version
lfa gpu status -i NAME
lfa codec status --probe
lfa web status
lfa bridge status NAME
lfa adb status
```

The version should say `Linux for Android Manager 2.0.0-alpha`. GPU status
should report `GPU rendering active` while the desktop runs. The codec probe
should print matching hardware and software MD5 values. `lfa adb status`
should show the adb version and `device: none` until you pair, then the saved
wireless serial.

## Return to stable

Back up the instances you want to keep, then install the stable branch again:

```bash
cd ~/Linux-For-Android
git fetch --tags origin
git switch --detach v1.7.1
./install_linux.sh
```

An alpha install may need to be recreated rather than moved back in place. Keep
the backup until the stable install works.

## Known limits

- The alpha can break between commits and is not the stable channel.
- GPU compute is a research probe. The stock Termux renderer blocks the
  dispatch on most devices.
- VirGL accelerates OpenGL and GLES drawing only. There is no usable Vulkan,
  OpenCL, or CUDA runtime.
- The codec bridge does not export dmabufs, so Chromium and Firefox use
  software decode.
- The web desktop listens on the local network only.
