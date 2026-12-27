# Software that LFA cannot run

This page lists software and capabilities that **cannot work** inside
Linux-for-Android (LFA), or that work only in a reduced form. It is deliberately
blunt: a false "it works" is worse than an honest failure.

LFA runs a Linux userspace under Termux and `proot` on top of Android. That
gives you paths, a root filesystem, users and most ordinary programs. It does
**not** give you the Android kernel, real init, namespaces, device nodes, or
the phone's GPU/userland drivers.

> Short rule: **userspace-visible state can be shimmed; kernel-visible
> capabilities cannot.** `lfa compat` can make a program believe a missing
> *service* exists. It cannot make the kernel provide a missing *facility*.

## Hard blockers

These need something the Android app sandbox does not expose. They fail even
on a fast phone.

| Software or category | Why it cannot work |
|---|---|
| `systemd`, `systemctl`, `journalctl`, `loginctl`, `systemd-networkd`, `systemd-resolved`, `systemd-timesyncd` | proot has no PID 1, cgroups, unit dependency graph, or real service manager. `lfa compat` provides a small optional CLI supervisor, not systemd. |
| `snapd`, Snap Store, all snap packages, Ubuntu's snap-only Firefox/Chromium | snapd needs systemd, mounts and `CAP_SETFCAP`. There is no confinement. `lfa compat` maps a few named snaps to distro packages instead. |
| Flatpak, Flathub applications, any bubblewrap-sandboxed application | needs user namespaces and a working sandbox. LFA can only run the program unsandboxed when the program has a fallback. |
| Docker daemon, containerd, LXC/LXD, libvirt, VirtualBox, VMware, QEMU/KVM, the Android Emulator, Waydroid | need namespaces, cgroups, `/dev/kvm`, or a host daemon. A proot wrapper is not a Docker daemon and is not presented as one. For **userspace OCI images** without a daemon, `lfa containers setup` optionally configures Podman (vfs storage, cgroups off, crun `--cgroup-manager=disabled`) or udocker (pre-patched proot environment); no kernel isolation is provided. See [CONTAINERS.md](CONTAINERS.md). |
| Hyprland, GNOME Wayland, KDE Wayland, or any compositor that needs DRM and a seat | an Android app cannot open `/dev/dri/card0` and there is no `/dev/dri/renderD128`, so Aquamarine and libweston cannot allocate buffers. `lfa wayland` runs Sway nested on X11 instead, and starts Hyprland only where a writable render node exists. |
| Real `sudo`/`su`/setuid, PAM, real `mount`, real `chroot`, `unshare` | Android marks app processes `NO_NEW_PRIVS`; setuid cannot elevate. LFA's `sudo` is a password ritual plus a narrow `uid0` library for tools such as `dpkg`. |
| Kernel modules, DKMS, eBPF, `perf`, `ftrace` | an Android app cannot load modules or control the kernel. |
| `tcpdump`, packet capture, `nmap -sS`, raw sockets | Termux has no raw-socket capability. `nmap -sT` (a normal connect scan) may work. |
| `iptables`, `nftables`, `ufw`, `firewalld` enforcement | no `CAP_NET_ADMIN` and no netfilter control. A "success" stub would be a dangerous no-op, so LFA does not provide one. |
| WireGuard, OpenVPN, Tailscale/ZeroTier **inside the guest** | no `/dev/net/tun` or TUN/TAP. Userspace proxies are the only workaround. |
| CUDA, ROCm/HIP, OpenCL, GPU compute through the vendor runtime | no CUDA, ROCm, or OpenCL runtime for the guest, and no GPU device passthrough to the proot guest. Vulkan compute over Venus is a separate experimental probe, not a stable compute runtime. See [GPU acceleration vs GPU compute](#gpu-acceleration-vs-gpu-compute). |
| VA-API, V4L2, NVDEC, hardware video encode/decode | `lfa codec` provides VA-API decode through Android MediaCodec (H.264, HEVC, VP9, VP8) for mpv, VLC, and ffmpeg. There are no V4L2 codec devices, no NVDEC, no hardware encode, and no dmabuf export; Chromium and Firefox stay on software decode. |
| Bluetooth/BlueZ, NFC, GPS as kernel devices, a real kernel camera node, sensors, USB host as `/dev/bus/usb`, IR, fingerprint, telephony, Wi-Fi control | Android owns the hardware. Termux:API can expose some **Android framework** data (battery, location, camera files, sensor values), not kernel devices. `lfa camera` presents a **userspace** V4L2 `/dev/video0` and sysfs view for normal camera applications; it is not a kernel driver and has no raw sensor access. |
| Real reboot/shutdown/suspend/hibernate, `fastboot`/flashing, ADB host, Magisk modules, real root | an app cannot control the Android system or bootloader. |
| Simultaneous X11 + VNC, or multiple displays | LFA uses display `:1` and VNC port `5901` only. |
| Foreign-architecture binaries: x86 on ARM, ARM on x86, ARM64 on 32-bit ARM | there is no CPU emulation. The guest runs at the phone's architecture. |

## Not supported or unreliable

These may start, or may work on some distros, but LFA does not promise them.

| Software or category | Caveat |
|---|---|
| Full GNOME session | experimental. `gnome-session` needs systemd/logind, so LFA starts `gnome-shell --x11` directly. Login/logout, screen locking, suspend/inhibit, UPower, portals, notifications and some Settings panels are missing or unstable. GNOME 49+ removed X11. Not offered on Alpine/Void or Android 5/6/7. |
| KDE Plasma, Cinnamon, Budgie, Deepin, Pantheon, LXQt | not offered or tested. Many assume systemd, Wayland, or a full session manager. |
| Nested Sway through `lfa wayland` | starts on X11 with the pixman renderer. Wayland clients get no hardware GL, dmabuf screencast may fail, and the bar uses Waybar's Sway modules rather than Hyprland's. |
| Steam, Proton, Wine games with anti-cheat or DXVK | no GPU/anti-cheat environment. Simple Wine applications may work, but this is not a supported target. |
| Blender GPU/Cycles CUDA/OptiX, DaVinci Resolve, OBS hardware encoders, GPU video editors | no CUDA/OptiX and no hardware encode. CPU rendering may work but is slow. |
| CUPS/USB printing, SANE scanners, Bluetooth audio | no hardware passthrough. |
| Android Studio with its emulator, VS Code Dev Containers, Docker Desktop | need KVM, Docker, or namespaces. |
| Snap-only Firefox/Chromium on Ubuntu | use Mozilla's tarball or the Debian Chromium build, as LFA's installer does. |
| VS Code on Alpine | no ARM64 build of the Microsoft package. Use `code-oss`. |
| VLC on Fedora default repositories | needs RPM Fusion. |
| GNOME Software, Ubuntu App Center, snap/Flatpak stores | depend on snapd or Flatpak. |
| Hardware-accelerated video in browsers | `lfa codec` does not change this: Chromium and Firefox need a DRM render node and dmabuf export to use a decoder, and the container has neither. They stay on software decode. mpv, VLC, and ffmpeg use the bridge. VirGL accelerates **rendering**, not the video decode block. |
| AppImage **self-mounting** (FUSE) | proot does not expose `/dev/fuse`, so the type-2 mount fails with `fuse: failed to open /dev/fuse`. The application itself can still run: LFA extracts it (`lfa appimage`, or `APPIMAGE_EXTRACT_AND_RUN=1` for a direct run). Extraction does not change architecture or licensing. |
| Changing permissions on `/storage/emulated/0` | Android's FUSE shared storage fixes ownership and mode and mounts the tree `noexec`. `chmod` is ignored even as root. Keep files that need a mode in the guest, or run them with `lfa storage exec`. |
| Reading `/storage/emulated/0/Android/data` and `Android/obb` | Android 11 and later block both folders for apps, including Termux and anything inside proot. `chmod`, a bind mount, and "All files access" do not help. `lfa storage data` copies them through adb, which runs as the shell user. |
| Forcing Android/DeX to resize the guest X screen | `lfa display` changes DPI, fonts, panel scale, cursor, and themes inside the desktop, not the Android display server. Some devices keep Termux:X11 at the phone resolution over DeX; use manual `lfa display profile phone|desktop` or `dpi N`. |
| Scratch sessions with Android shared storage | `lfa scratch` sessions run proot-distro `--isolated`, so `/sdcard`, `/storage`, and `/mnt` are hidden by design. Use a normal session for shared storage; scratch trees are temporary userspace copies, not kernel snapshots or filesystem overlays. |
| Fast scratch mode with static binaries or direct syscalls | `--scratch=system --fast` uses an `LD_PRELOAD` copy-up shim over hardlinks. Static binaries, raw syscalls, `io_uring`, `AT_SECURE` loaders, and inherited fds bypass it and can modify the original rootfs; xattrs/ACLs are not copied. Use `--scratch=system` for untrusted, static, or xattr-sensitive workloads. |
| Distributed builds with mismatched compiler versions or LAN isolation | `lfa distcc` uses the ordinary Termux/guest `distcc` package and requires matching compiler versions/targets on clients and workers; `pkg install distcc` is never automatic. LAN binding is opt-in and allowlisted, and `discover` scans only private IPv4 ranges. |
| Snapshots and migration while busy, with full `/tmp`/cache fidelity, or without space | `lfa snapshot`/`lfa migrate` refuse while the instance appears busy, replace the whole rootfs without merging, and are not incremental, deduplicated or encrypted. Volatile `/proc`, `/sys`, `/dev`, `/run`, `/tmp` contents plus package caches/lists and logs/caches are excluded; see [SNAPSHOTS.md](SNAPSHOTS.md). |
| Phone-as-server mode with kernel services, systemd, automatic power control, or firewall-protected LAN exposure | `lfa serve` composes a headless keepalive, the opt-in guest sshd and the existing web share; it starts no desktop/X11/VNC/PulseAudio and provides no systemd services, kernel daemons, automatic charging/thermal control or network firewall. Guest SSH is loopback-only unless `--lan` is passed, and `--lan`/web share are LAN-reachable without an allowlist; wake locks and battery/thermal hints depend on Termux tools and are best-effort; see [SERVE.md](SERVE.md). |
| Recipes installing distros, desktops, services or systemd units | `lfa recipe` installs packages into an existing instance and writes a profile environment file plus guarded hooks. `DESKTOP`, `BACKEND`, `GPU`, `DISPLAY`, `SERVICES`, `PORTS` and `VOLUMES` are descriptive metadata, not applied. Local hooks are arbitrary guest shell and require `--allow-hooks`; there is no rollback, sandbox or timeout, and package installation depends on distro repositories and network. Export covers dpkg packages only and omits environment/hooks; see [RECIPES.md](RECIPES.md). |
| Doctor fixing runtime failures, installing missing desktop packages, freeing disk, or making snapd/systemd work | `lfa doctor` is a host-side file/state check with a small safe repair set (shim copy, stale lock removal, EOL source rewrite, home chown, one guest dpkg/statoverride/D-Bus script). Destructive snapd purge and snap removal require `--yes`; missing desktop components and low disk space are manual hints; it does not diagnose running X/VNC/network/audio/GPU, does not re-audit guest repairs, and does not replace the legacy `./install_linux.sh --doctor` repair path; see [DOCTOR.md](DOCTOR.md). |
| Feature center as a settings daemon, remote control, live process probe or bulk toggler | `lfa features` reads local state files without starting anything; file-based status can be stale relative to live processes, multi-capability features (`android`, `compat`) and operations are status-only, toggles ask for confirmation and delegate one canonical command at a time, and there is no enable/disable all; see [FEATURES.md](FEATURES.md). |
| Shield as encryption, disk protection, a same-UID boundary, or a live-session lock | `lfa shield` locks guest paths for new LFA-launched sessions by overlaying a host mask file through proot binds; files stay in place and unencrypted, Termux and other apps with the same app UID can still read them, direct `proot-distro login` outside LFA bypasses the flags, running sessions keep their old view until restarted, and hard-linked files require `--force` because another link reaches the same inode; see [SHIELD.md](SHIELD.md). |

## Android 5/6 and Android 7 limitations

| Item | Android 5/6 (SDK < 24) | Android 7.0/7.1 (SDK 24/25) |
|---|---|---|
| Termux packages | frozen/archived repositories; `proot-distro` may need the source fallback | modern packages |
| Ubuntu, Fedora, openSUSE, Void, Arch | modern glibc usually fails on the 3.10 kernel. Debian maps to bullseye; Alpine works. An explicit try is allowed after the warning (interactive setup confirms). | generally usable |
| Kali | no legacy proot-distro plugin (an explicit try is still allowed) | usable |
| Termux:X11 | experimental try only; needs SDK 26 and usually fails | **experimental try only** (needs SDK 26) |
| Both backend | experimental try, with VNC kept as fallback | **experimental try**, with VNC kept as fallback |
| GNOME | unavailable | **unavailable** |
| VirGL / hardware acceleration | experimental try; the package is usually missing | may work, but not promised |
| Modern Electron apps and browsers | not guaranteed; old glibc and CPU limits | likely, subject to distro packages |

Android 5/6/7 gets one compatibility warning per run with recommendations:
use Alpine or Debian bullseye on Android 5/6, use VNC, and keep software
rendering. The safe defaults are selected automatically, and explicit
X11/Both/VirGL or modern-glibc tries are allowed after the warning (interactive
setup asks `Try anyway?`). A failed X11 package install keeps VNC available.
GNOME remains hidden because it depends on X11 and is very likely to fail.
Android 7.0/7.1 is **not** "legacy" for Termux packages, but it **is** too old
for Termux:X11; LFA tracks those two cutoffs separately.

## 32-bit ARM

Fedora, openSUSE, Void and Arch may not publish 32-bit ARM images. ARM64-only
vendor builds (VS Code, Firefox tarball, Antigravity) are unavailable on a
32-bit guest. Alpine, Debian, Ubuntu and Kali have 32-bit builds.

## GPU acceleration vs GPU compute

LFA's GPU path is **rendering acceleration**:

```text
guest app -> Mesa virpipe -> virgl -> virgl_test_server_android
          -> Android EGL/GLES -> phone GPU
```

It gives OpenGL/GLES drawing for desktops, browsers and editors. It does not
expose a usable vendor graphics or compute runtime, a DRM render node, or
command queues. proot can bind `/dev`, so `/dev/mali0` may be visible and even
writable, but the guest has no Bionic vendor driver to use it.
`lfa gpu status` reports the renderer and a verdict, `on` and `off` select
VirGL or llvmpipe, and `test` runs `glxgears -info` with `glxinfo` or `eglinfo`
as fallback. See the README's GPU acceleration section.

| Technology | Status in LFA |
|---|---|
| OpenGL/GLES rendering through VirGL | supported where the device supports VirGL; managed by `lfa gpu` |
| Software rendering (llvmpipe) | supported fallback |
| OpenCL on the CPU through POCL | optional, via `lfa compat enable opencl` |
| Vulkan on the CPU through Mesa lavapipe | optional, via `lfa compat enable vulkan` |
| Vulkan compute on the phone GPU over Venus | experimental probe, via `lfa gpu compute status` and `lfa gpu compute test`; not a stable runtime |
| OpenCL on the phone GPU | unavailable |
| CUDA / ROCm / vendor GPU compute | unavailable; no vendor runtime |

Native Vulkan compute on the phone GPU is reachable only through the
experimental `lfa gpu compute` probe, which runs a small dispatch over Venus.
OpenCL, CUDA, ROCm, and stable vendor compute remain unsupported, and the
optional Vulkan and OpenCL entries above run on the CPU through Mesa lavapipe
and POCL.

The Termux `virglrenderer-android` 1.3.0 package is built with Venus and ships
`virgl_render_server`; the Ubuntu guest also has Mesa's `libvulkan_virtio` and
`virtio_icd.json`. `lfa gpu compute test` starts the server with `--venus` on
its own socket and tries to dispatch a compute shader. The path was measured on
a Mali-G615 MC2 (`Virtio-GPU Venus`, Vulkan 1.3.247, `DRIVER_ID_MESA_VENUS`),
but that is device enumeration. The stock 1.3.0 package compiles out minigbm and
udmabuf allocation, so it cannot allocate host-visible Venus memory and the
dispatch is killed in `vkMapMemory`. `status` reports the blocker and `test`
fails fast until the renderer is rebuilt with one of those enabled and the
device exposes the matching allocator (the test phone has no `/dev/udmabuf`).
Vulkan WSI
and presentation, performance, and other devices are not guaranteed, and the
probe does not make DXVK or Proton games work.

VirGL is probed at runtime, not assumed. Some Android GPU drivers keep
`virgl_test_server_android` running but fail at `glXCreateNewContext`; the
window manager then dies and the desktop has no decorations. `lfa gpu status`
and `lfa gpu test` report the renderer the guest actually gets. LFA also
detects the failure in the session log, writes `NEED_VIRGL="0"` for that
instance, and restarts it with llvmpipe. Re-enable VirGL with
`lfa gpu on -i NAME` after a driver update if the device starts working.

## What Termux:API can and cannot provide

Termux:API talks to **Android framework services** under the normal app UID.
It is not a kernel or root bridge.

| Capability | Termux:API | What LFA gets |
|---|---|---|
| Battery / AC state | yes | real data for the `upower` shim |
| Location / GPS | yes | JSON bridge file |
| Camera | yes | still photos and torch via `lfa camera`; live frames through a userspace `/dev/video0` V4L2 shim, not a kernel node |
| Sensors | yes | readings, not `/dev/iio` |
| Microphone / speaker | yes | recordings and Android playback; `lfa microphone` adds a live userspace PulseAudio source via scrcpy and Termux:API recording fallback; `lfa audio` adds a low-latency AAudio/OpenSL ES PulseAudio sink (no kernel/ALSA device) |
| Clipboard, notifications, vibrate, torch, share | yes | Android-side actions |
| Wi-Fi information | yes | connection/scan data, not full control |
| Telephony / SMS / contacts | yes, with permissions | Android APIs |
| USB | partial | `lfa usb` lists real devices, maps the Termux:API descriptor to `/dev/bus/usb` and `/dev/ttyUSB0` with a preload, and runs esptool in the guest; kernel drivers still do not attach (see [USB.md](USB.md)) |
| Bluetooth | partial / version dependent | some Android APIs, not BlueZ HCI |
| Kernel modules, `mount`, namespaces, cgroups | no | unavailable |
| Raw sockets, TUN/TAP, iptables | no | unavailable |
| GPU/CUDA/ROCm, hardware codecs | no | unavailable |
| Real root or SELinux control | no | unavailable |

Use `lfa android status`, `lfa android test`, and `lfa android install` to see
what this device actually provides. The bridge writes files into
`$PREFIX/tmp`, which the guest sees as `/tmp` because LFA launches proot with
`--shared-tmp`.

`lfa usb` uses the same bridge for USB. It shows the real device list from
`termux-usb -l`, reads descriptors after Android grants permission, and maps
the real descriptor into guest sessions (`lfa usb attach`, `lfa usb tty`).
libusb and serial tools work against the real device; kernel USB drivers
(`usb-storage`, `usbhid`, USB audio) still do not attach. See [USB.md](USB.md).

## Emulator-verified vs device-verified

The CI matrix runs on GitHub-hosted Android emulators. That covers the
installer, CLI, backend switching, VNC/X11 startup, distro installs and most
API-level behaviour.

It does **not** fully cover:

- ARM64-only vendor builds and real ARM64 package availability
- Android 5/6 frozen Termux repositories (API 23 is the canonical legacy
  target; API 21/22 are best-effort)
- OEM phantom-process killers and battery policies
- real GPU, audio, thermal and performance behaviour
- real camera, Bluetooth, USB and sensor hardware

Those remain device checks. `docs/TEST-REPORT.md` records which claims are
emulator-verified and which are device-verified.

## Reporting a wrong entry

If a program in this list now works, or a program not listed fails, open an
issue with:

- distro and version
- Android version and architecture
- the exact command
- the relevant part of `~/start-linux-session.log` or the program's error
- the output of `lfa diagnostics`
