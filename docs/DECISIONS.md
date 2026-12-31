# Design decisions

Short records of choices that look strange until you know why. Each entry has
the decision, the reason, and what it costs.

## D1: proot-distro instead of chroot or a VM

Decision: run the guest under `proot` via `proot-distro`.

Why: no root, no bootloader, works on a stock phone, one command.

Cost: no real UIDs, no systemd, no loop mounts, no kernel modules. Every other
decision below follows from this one.

## D2: Wayland runs nested, and Hyprland waits for a DRM node

Decision: ship `lfa wayland` as a nested session. Sway is the compositor on a
stock phone. Hyprland starts only when the app can open a DRM render node.

Why: Termux:X11 is an X11 server, and Sway has an X11 backend, so a nested
session works without root. Hyprland's Aquamarine back end asks for
`zwp_linux_dmabuf_v1` and a render node while it starts. A stock Android app
cannot open `/dev/dri/card0`, and there is no `/dev/dri/renderD128`, so
Hyprland aborts with `CBackend::create() failed!`. A profile that copies the
Hyprland keybinds, gaps, borders, and colours gives the same look on Sway.

Cost: software rendering with pixman, no hardware GL in Wayland clients, and no
promise that Hyprland's blur, shadows, or screencast work. The Sway profile has
to be kept in step with the Hyprland config by hand. X11 is still the default
session for every distro.

## D3: the sudo ritual instead of a real sudo

Decision: ship a shim that asks for the install password and then runs the
command, with no privilege change.

Why: `NO_NEW_PRIVS` makes setuid binaries inert inside proot, and every guest
file is already owned by the Termux user. A real `sudo` cannot work. A
silently broken one is worse than an honest ritual.

Cost: it looks like authentication but does not change privileges. Documented
in `SECURITY.md`; do not build anything security-relevant on it.

## D4: one guest setup script instead of many `proot-distro login` calls

Decision: generate one bash script and execute it once in the guest.

Why: each `proot-distro login` costs seconds and loses environment. An install
with 40 steps would take minutes of pure startup time.

Cost: four levels of quoting, and a secret-bearing file that must be protected
and deleted (issues #1, #26).

## D5: fixed display `:1` and port `5901`

Decision: every distro uses the same display and port.

Why: the session runtime stays simple and predictable, and a phone rarely runs two
desktops at once.

Cost: the shared socket and lock are a recurring failure mode, and two distros
cannot run together (issue #12). Superseded by D27: slot 1 still keeps these
exact defaults, while additional instances get their own display and ports.

## D6: GNOME ships as beta, with a warning

Decision: offer GNOME Shell on six distros, behind a full warning and an
explicit confirmation. Hide it where it cannot work.

Why: it runs on the Vivo, but only because `gnome-session` is bypassed.
Calling it supported would mean owning a session manager that proot cannot
provide.

Cost: a user can install something that will misbehave. The warning is the
mitigation (issue #20).

## D7: no package signing for this project's own releases

Decision: ship releases with notes only, no signed binaries, no assets.

Why: there was nothing to sign. The product is the script in the repo.

Cost: no reproducibility and no way to install a pinned version without git.
Tracked as G23/G24. A signed `install_linux.sh` and `SHA256SUMS` per release is
the intended fix.

## D8: the test suite is stubbed, not containerised

Decision: test with fake `proot-distro`, `pkg`, `df`, `free`, and `getprop`.

Why: CI has no Android kernel and no 3 GB rootfs. A containerised test would be
slow and would still not prove the thing that matters: a real phone.

Cost: the suite proves the installer's logic, not the guest's behaviour. Device
runs cover that (issue #39).

## D9: legacy support is a first-class path

Decision: Android 5/6 gets `proot-distro` v4.2.0 from source, safe defaults of
VNC with software rendering, Alpine or Debian bullseye recommendations, and
one compatibility warning per run. Explicit X11/Both/VirGL or modern-glibc
tries are allowed after the warning (interactive setup confirms first); GNOME
is not offered.

Why: modern glibc aborts on a 3.10 kernel at the first guest command. musl and
glibc 2.31 do not. Safe defaults keep new users on proven choices, while an
explicit try avoids pretending the device is a hard wall when a user wants to
experiment. A failed attempt still leaves the VNC fallback available.

Cost: a second code path in every package decision, a frozen `proot-distro`
release that will never get fixes, and display/GPU paths that must accept a
user's experimental choice without silently swapping it away.

## D10: what is not attempted

Explicitly out of scope, so it does not get proposed again every month:

- real `systemctl` and systemd (there is no PID 1)
- real logind session locking and suspend control
- auto-mounting USB or SD cards
- exposing Android sensors, GPS or camera as Linux kernel devices
- nested virtualisation or Docker inside the guest
- faking kernel facilities (namespaces, TUN/TAP, netfilter, modules, GPU
  compute) just to make a program start

The optional `lfa compat` supervisor and `lfa android` bridge were added later
(D14). They answer userspace expectations and expose Android framework data;
they do not change this list.

## D11: one distro can carry both display back ends

Decision: `SERVER` accepts `x11`, `vnc`, `both`, or `none`. `both` installs
Termux:X11 support and the guest VNC packages, then shows a backend menu at
each desktop start.

Why: some users want X11 speed at home and VNC when they need to connect from
another device. Reinstalling to switch was unnecessary.

Cost: the package, password, xstartup, verification, and autostart paths all
check for VNC rather than comparing `SERVER` to `vnc`. The two back ends still
share display `:1` and port `5901`, so they cannot run at the same time.
On Android 5/6/7, VNC stays the recommended default because Termux:X11 needs
Android 8 or newer; X11/Both remain opt-in experimental tries and keep VNC as
a fallback.

## D12: `lfa` is the single command surface with explicit backend removal

Decision: `lfa` is the only installed session and manager command.
`lfa start` opens the start menu (desktop, terminals, stop, manager, quit)
unless `--desktop` is passed; `lfa shell` opens a terminal without display or
audio servers; `lfa stop` tears down a session; `lfa switch` handles backend
changes; and `lfa autostart` manages the boot hook. Backend packages are kept
by default and removed only with `--remove-old`.

Why: `lfa start` is a good menu but a poor scripting target. Users who live
in the terminal need stable commands with predictable exit codes, and widget
users need a desktop shortcut that does not stop at a menu. Keeping old
packages by default makes switching reversible and avoids re-downloading a
large VNC or X11 package set because a user wanted to try the other backend.
Removal stays explicit because it crosses an instance boundary: the host X11
package is shared, and a guest VNC removal deletes the user's VNC password and
xstartup.

Cost: `lfa` needs a private runtime copy rather than calling the clone, so an
upgrade has one more directory to refresh. The start/stop/shell logic lives in
`lib/lfa-session.sh` inside that runtime rather than in generated wrapper
scripts. Installs and repairs delete any stale classic launcher commands and
rewrite old boot hooks to `lfa start --desktop`. The shared-X11 guard has to
inspect every installed config before removing a host package. Android < 8
needs one compatibility warning, opt-in confirmation, and fallback handling
instead of a generic "not supported" message or silent clamp.

The thin `$PREFIX/bin/lfa` script is a real file, not a shell alias. That is
deliberate: aliases do not exist in widgets, SSH commands, `nohup`, or
Termux:Boot scripts.

The notice about the unified command is printed by `lfa start` to stderr on
interactive runs only. It can be hidden for one run with `--no-notice` or
`LFA_NO_NOTICE=1`, and permanently with `lfa notice off`. The preference is
stored outside the guest so it survives distro reinstalls.

## D13: Android 7 is not "legacy", but it still has no supported X11

Decision: keep two independent Android cutoffs. `IS_LEGACY` means SDK < 24
(archived Termux repositories). `X11_SUPPORTED` means SDK >= 26 (supported
Termux:X11, Both, and GNOME). SDK 24/25 gets modern packages, one warning,
recommended VNC/software defaults, and opt-in experimental X11/Both/VirGL
tries; saved configs are never silently clamped.

Why: the old single `IS_LEGACY` flag answered two different questions. Android
7.0/7.1 has working modern Termux packages, so treating it as legacy would
force obsolete repos and the proot-distro source path for no reason. But
Termux:X11 genuinely needs Android 8, so treating it as fully modern offered a
desktop that could never start. Two flags describe the two realities while
still letting an explicit user choice be tried.

Cost: call sites had to change (installer defaults, guided server choice,
compatibility warning/confirmation, `lfa install`, `lfa switch`,
`lfa autostart`, menu 14, and `lfa start`). The CI includes API 24
and 25 boundary scenarios so the two flags cannot drift back together.

## D14: `lfa compat` and `lfa android` are separate commands

Decision: `lfa compat` shims Linux-side expectations; `lfa android` exposes
real Android framework data through files in `$PREFIX/tmp`. They share a
status view but not an implementation, and risky shims are opt-in.

Why: the failure modes are different. A compatibility shim may deliberately
lie about a service, and users need to disable it without losing battery or
location data. The Android bridge touches privacy-sensitive permissions and
depends on an app the user may not want. Merging them would make the risky
part harder to audit and the safe part harder to use.

Cost: two command names and two config files instead of one. The alternative,
a single "make everything work" switch, would hide which part is real and
which part is a fallback.

The rules are strict:

- no silent faking of security controls (`sudo`, sandboxing, firewall rules)
- prefer a real fallback over a success stub
- report the limit in `lfa compat explain`
- never claim a kernel facility the app sandbox cannot provide
- test the actual operation, not `--version`

`lfa android` is not a kernel bridge. Termux:API talks to Android framework
services under the normal app UID; it cannot create TUN/TAP, GPU devices, or
`/dev` nodes.

## D15: VirGL is optional and self-healing

Decision: keep VirGL as the preferred renderer, but verify it against the
running session. If the session log shows a GLX context failure, write
`NEED_VIRGL="0"` for that instance and restart it once with llvmpipe.

Why: `virgl_test_server_android` can be running on a device whose driver
cannot create a GLX context. The old code assumed that a running server meant
a working renderer, so xfwm4 died with `BadValue` and the desktop had no
window manager. A software fallback is slower but usable; an undecorated
desktop is not. The fallback is recorded so later starts skip the broken path
instead of retrying it every time.

Cost: one background watcher per instance/backend for 12 seconds after a
start, plus a per-instance config write. The watcher is locked so repeated
starts cannot stop each other's fresh session, and it does nothing after a
deliberate `lfa stop`.

## D16: AppImages are extracted, not FUSE-mounted

Decision: run AppImages by extracting them. Guest sessions export
`APPIMAGE_EXTRACT_AND_RUN=1`, and `lfa appimage add` extracts a large app once
into `~/.local/opt/appimages` with a launcher and a desktop entry.

Why: an AppImage type 2 mounts its own squashfs through FUSE. proot does not
expose `/dev/fuse` (`Permission denied`), and no guest package can change
that. The runtime already supports extraction for exactly this case, so LFA
uses the supported path instead of claiming FUSE works or asking users to pass
an undocumented flag. This is the same rule as `lfa compat`: report the
missing kernel facility, offer the real fallback.

Cost: direct execution re-extracts on every launch, which is fine for small
tools and slow for a 100 MB app. `lfa appimage add` pays that cost once and
keeps the menu entry working. Extraction also needs temporary space in `/tmp`
(the shared Termux tmp). Licensing and architecture do not change: the AppImage
content still has to be legitimate and built for the phone's CPU.

## D17: Android storage uses gid 1023 as the desktop user's primary group

Decision: give the desktop user gid 1023 (the group Android uses for
`/storage/emulated/0`) as its primary group. The group name is cosmetic: use
the name already assigned to 1023, or create `lfa_storage`.

Why: Android mounts shared storage as `1023:1023` with mode `2770`. proot
lets reads and writes through because the real process is the Termux uid, but
Thunar checks the Unix mode and draws `emblem-unreadable` on every folder.
Adding the user as a secondary group did not work because proot only maps the
primary gid. Reads and writes were never broken; the X was false.

Cost: new files in the guest home are group `media_rw` instead of the user's
private group. The private group still exists, and the change is applied by
install/upgrade and by `lfa storage fix`. `chmod` on shared storage remains
impossible because the FUSE mount fixes the mode and is `noexec`;
`lfa storage exec` is the working alternative.

## D18: Android/data and Android/obb are copied through adb

Decision: leave the two protected folders out of the guest and copy an app's
folders on demand with `lfa storage data pull`. The command uses adb, which
runs as the shell user.

Why: Android 11 and later deny `/storage/emulated/0/Android/data` and
`Android/obb` to every app, including Termux. The guest runs as Termux, so a
bind mount, a group change, or `chmod` cannot pass the check. Granting "All
files access" did not help on the Vivo. adb is the only unrooted path, and the
shell user is allowed in.

Cost: the copy is not live, and it needs the adb client in Termux plus one
`adb tcpip 5555` from a PC after each reboot. Wireless debugging removes the
PC requirement but needs a one-time pairing. Root or Shizuku would allow live
access; neither is present on the test device.

## D19: the browser share uses WebCodecs, not VNC

Decision: `lfa web` captures display `:1` with ffmpeg's `x11grab` (or
`xcbgrab`), encodes H.264 with `h264_mediacodec` when available, and streams
Annex-B NAL units over an authenticated WebSocket. The browser decodes them
with WebCodecs and draws each frame to a canvas. The same socket carries XTEST
input. `--transport webrtc` keeps a go2rtc path for devices where WebRTC works.

Why: noVNC is simpler to ship, but it sends a full framebuffer over a
WebSocket and decodes in software. On a phone that already runs a proot
desktop, that cost is visible. H.264 plus WebCodecs uses the phone's hardware
encoder and the browser's hardware decoder while keeping the protocol small.
The measured target is 100 to 250 ms on a clean Wi-Fi LAN at 720p30.

WebRTC was the first choice, but Android 16 denies the netlink route query
that pion uses to enumerate interfaces, so go2rtc cannot gather ICE candidates
(`netlinkrib: permission denied`). WebCodecs avoids that query entirely and
works on the phone. WebRTC remains behind `--transport webrtc` for hosts where
pion can enumerate interfaces.

Cost: the share depends on ffmpeg, the Python `websockets` module, and
`python-xlib` for input. The browser needs Chrome 94+, Edge 94+, or Safari
16.4+ for WebCodecs. A Wi-Fi network that blocks client-to-client traffic
still breaks the connection, and the browser has to accept a self-signed
certificate or use `--http`. VNC remains available as a separate, fully local
back end for users who prefer it.

## D20: hardware decode uses a MediaCodec daemon and a standalone VA-API driver

Decision: `lfa codec` installs a small Termux daemon that drives Android
MediaCodec through the NDK, plus a libva driver inside the container. The two
talk over a Unix socket in the shared `/tmp`. The driver implements the VA-API
decode and copy paths (`vaDeriveImage`, `vaCreateImage`, `vaGetImage`,
`vaMapBuffer`). It is installed as `lfa_codec_drv_video.so` under
`/usr/local/lib/lfa-codec/dri`, and consumers select it with
`LIBVA_DRIVER_NAME=lfa_codec`.

Why: MediaCodec is the only decoder API that works on both Qualcomm and
MediaTek phones without a vendor-specific kernel interface. A standalone libva
driver needs no patched Mesa and no custom distro package, so the same build
works on Debian, Ubuntu, Fedora, Arch, and the other supported guests. The
protocol and the driver are derived from projects that had already solved the
hard parts: SPS/PPS reconstruction for H.264/HEVC, frame reordering with
B-frames, MediaCodec back-pressure, and a path-based socket that works across
proot's namespaces. Reimplementing those would add a large maintenance surface
for no user-visible gain.

The alternatives do not fit this device:

- A V4L2 M2M driver needs `/dev/video*` and, on newer kernels, dmabufs. The
  container cannot open either; MediaTek's decoder nodes are SELinux-protected.
- The termux-va Mesa bridge is the other complete design, but it requires a
  custom Mesa build in the container and its Chromium path is Snapdragon-only.
  LFA needs a driver that works with the distro's existing libva.
- Zero-copy via `vaExportSurfaceHandle` needs a DRM render node. The container
  has no usable `/dev/dri`, and MediaCodec's NDK output does not expose a
  dmabuf fd. The copy path is the honest limit.

Cost: every frame is copied through the CPU, so hardware decode is not always
faster than software at low resolutions. Chromium and Firefox need dmabuf
export and stay on software decode. The bridge supports H.264, HEVC Main, VP9
Profile 0, and VP8; 10-bit HEVC, VP9 Profile 2, AV1, and some H.264 POC type 1
streams fall back to software. The source is vendored (GPL-3.0 daemon,
Apache-2.0 driver), which is compatible with this project's GPL-3.0 license
but adds two upstream trees to track.

## D21: `lfa gpu` verifies the real renderer and asks before a restart

Decision: `lfa gpu status` and `lfa gpu test` read the renderer from
`glxgears -info`, with `glxinfo` or `eglinfo` as fallback, inside the guest.
When VirGL is enabled they export `GALLIUM_DRIVER=virpipe`, because a fresh
guest shell otherwise picks llvmpipe even while the desktop is using VirGL.
They do not treat a running `virgl_test_server_android` process as proof that
GPU rendering works. `lfa gpu on` and `lfa gpu off` ask before restarting a
running desktop; `--restart` and `--no-restart` answer that question for
scripts.

Why: a VirGL server can be running while the guest falls back to llvmpipe or
fails to create a GLX context. A status command that only checks `pgrep` would
report success for a desktop that is drawing in software. The guest renderer is
the thing the user sees, so that is what the verdict reports. The restart
question exists because the new `NEED_VIRGL` value only applies to a new
session. Stopping a working desktop without consent is disruptive, and in a
non-interactive run there is nobody to ask.

Cost: `status` has to enter the guest, and an exact renderer needs
`mesa-utils`. When `glxgears`, `glxinfo`, and `eglinfo` are all missing, the
command reports an unknown state instead of guessing. `glxinfo -B` can abort
with `BadMatch` under virpipe, which is why `glxgears -info` is the primary
probe. `on` and `off` cannot apply a change to the current session, so they
either restart it or leave it for the next start.

## D22: Vulkan compute is a separate experimental Venus probe

Decision: expose Vulkan compute only through `lfa gpu compute status` and
`lfa gpu compute test`. The test starts its own
`virgl_test_server_android --venus` on `/tmp/lfa-venus.sock`, compiles a small
compute program in the guest, tries to dispatch it and verify the result, and
stops the server. It does not change `NEED_VIRGL`, the desktop back end, or the
default startup path.

Why: the Termux `virglrenderer-android` 1.3.0 package is built with Venus, and
the guest ships Mesa's virtio Vulkan driver, so the guest can enumerate the
phone GPU through Vulkan. That is useful research, but it is not a supported
runtime. Vulkan WSI and presentation, performance, and behaviour on other GPUs
are not characterised. CUDA, OpenCL, DXVK, and Proton need more than this probe
provides. Presenting it as a general compute path would promise support the
project cannot test.

The separate socket keeps the experiment isolated. The desktop VirGL server
runs without `--venus` and owns the OpenGL path on its own socket. Reusing that
process would mean restarting the desktop to change flags, and a failed Vulkan
probe could disturb the running session. A second server on
`/tmp/lfa-venus.sock` leaves the desktop alone and lets the test start and stop
the compute path on demand. The guest sees the socket because the login uses
`--shared-tmp`.

The stock Termux `virglrenderer-android` 1.3.0 package does not complete the
dispatch. It is built with minigbm and udmabuf allocation disabled, so the
renderer cannot provide host-visible Venus memory. The device still enumerates,
but the guest is killed in `vkMapMemory` before it can read the result. `status`
detects the compiled-out allocation and reports the reason, and `test` stops
before it starts the server. Attempting the dispatch anyway costs a long hang
and can take down the guest, so the fail-fast check is deliberate. A custom
virglrenderer build with minigbm or udmabuf enabled is the next step, but the
device must also expose the matching allocator; the test phone has no
`/dev/udmabuf`. The probe should keep reporting the blocker until both exist.

Cost: the probe needs `vulkan-tools` and `libvulkan-dev` in the guest, and
`--install` only covers package-manager installs. It tests one dispatch and one
result, so a pass says the chain works, not that an application will. The
separate server adds another process and socket to clean up, and the test must
stop it even when the guest program fails. Keeping it off by default means users
who want it must ask for it and read the experimental status.

## D23: adb runs on the phone, and the guest is a client

Decision: `lfa adb` keeps the real adb server in Termux. It pairs that server
with the phone's own Wireless debugging on Android 11+, or uses the existing
`127.0.0.1:5555` after a one-time `adb tcpip` from a PC on older releases.
The guest gets a distro adb only when the user runs `lfa adb guest on`; that
client uses `ADB_SERVER_SOCKET=tcp:127.0.0.1:5037` and shares the Termux key.

Why: the phone is already both host and target, so a PC-side proxy would add
a machine requirement the feature exists to remove. One server also means one
pairing state and one device list. Starting a second server in the guest would
compete for port 5037 and produce two independent key stores, which is why the
guest wrapper is a client and not a copy of the server.

The guest package is opt-in because installing it changes the distro and
because the client must match the server's protocol version. adb clients
compare `ADB_SERVER_VERSION` exactly and kill a mismatched server. Version
1.0.41 (Android 10 and newer, including Debian bullseye+, Ubuntu 22.04+, and
the Termux package) matches. A 1.0.40 or older guest client is refused unless
`LFA_ADB_ALLOW_OLD_CLIENT=1` is set, because the alternative is a silent
`adb server version doesn't match` followed by a dead Termux server.

Limits are stated rather than bridged: the shell is uid 2000, not Android
root, and Gradle, the Studio debugger, Layout Inspector, and the profiler are
host tools that adb does not provide. Wireless debugging turns off after
reboot, rotates its port, and some OEMs block same-phone loopback pairing;
the LAN IP is the fallback.

Cost: `lfa adb guest on` copies the Termux adb private key into the guest
user's home and writes a login hook. `guest off` removes the hook and key;
`--purge` also removes the package. The key is already readable by the Termux
app user, so the copy does not widen the Android sandbox, but it does widen
what a process inside that distro can do as the shell user.

## D24: one adb server, two engines, opt-in wired discovery

Decision: wired USB uses the same single adb server on `127.0.0.1:5037`, not a
second server or a separate device list. The `stock` engine is the
`android-tools` adb and handles wireless. The optional `termux-adb` engine is a
drop-in adb build that also enumerates devices through `termux-usb`, because a
normal Android app cannot open `/dev/bus/usb`. `lfa adb otg on` switches the
server to `termux-adb` and persists `ADB_OTG_AUTO=1`; `otg off` returns to the
stock server. Wireless and wired clients are the same binary either way, so
wireless keeps working while wired mode is on.

Why: Termux owns the server and the key store. A second server would compete
for the port and split pairing state, exactly the problem D23 avoids. Wired
discovery must be persistent and command-free after setup, but "automatic"
still cannot skip Android's USB-permission dialog or the target's RSA prompt,
so the documentation says that instead of promising magic.

Engine switching is explicit and guarded. LFA probes `host:version` first. A
listener that is not an adb server is reported with a suggested port and never
killed. If the USB engine fails to answer, LFA rolls the server back to stock.
A busy 5037 is handled with `lfa adb port PORT`, persisted in the config and
propagated to the guest hook and a guarded `ANDROID_ADB_SERVER_PORT` export.

The third-party engine is not vendored or patched. `otg setup` is check-only
by default; `--install` shows a tag-pinned installer URL (v0.2.3) and requires a
literal `yes` in an interactive terminal. Non-interactive callers are refused
before any download, so automation cannot accept third-party code on the
user's behalf.

Cost: `termux-adb` adds a third-party apt repository and two binaries
(`termux-adb`, `termux-fastboot`). Its USB scan is slower than native adb and
still depends on Termux:API. Android 7/8 Termux builds cannot always open the
USB node even with the fd, so those targets keep the wireless path. The engine
switch costs a server restart and a reconnect; the host tests use a fake
adb-protocol server, but the real fd transfer and permission dialogs remain a
two-phone device check.

## D25: cross-distro files are mount points, not copies

Decision: sharing uses proot binds, not a copy, hardlink, or daemon. When the
user runs `lfa share on`, every guest login gets `~/lfa-shared` as `/shared`
and each *other* installed rootfs as `/distros/<name>`. The current instance
is excluded, so a distro cannot mount itself recursively. A `Shared` symlink
in each guest home makes the folder visible to file managers.

Why: copying a file into every distro wastes space and immediately goes stale.
A shared Termux folder is enough for documents, but users also want to read a
file in another distro's home or `/etc` without exporting it first. Binding the
rootfs gives that directly and costs nothing: all rootfs directories are on the
same filesystem, and proot already translates paths for every guest.

Opt-in, not default. Exposing another distro's system tree is a real change in
what a guest can reach, and an `--isolated` install should stay isolated until
the user asks otherwise. `lfa share on` is one command and persists in
`~/.config/linux-for-android/share.conf`; the mounts are applied at the next
login, so a running desktop is never modified underneath the user.

Cost: proot has no read-only bind, so `/distros/<name>` is read-write. The docs
and the command output say so; two package managers must not touch one rootfs
at once. The mount list is built per login from `lfa_instances`, so a renamed
or removed instance disappears on the next session. The guest directories are
created under the rootfs, which leaves empty `shared/` and `distros/<name>/`
directories after `off`; they are inert and cost no space. Host tests cover the
argument builder and the `lfa start`/`lfa shell` runtime; the two-distro behaviour is a
device check.
## D26: classify the USB device before choosing a view

Decision: `lfa usb detect` is the search-and-identify command, not a separate
`discover`. It reads the cached `devices.tsv` row and classifies it as
`serial`, `storage`, `libusb`, `adb`, or `unsupported`; it asks Termux:API
for descriptors only when the row cannot decide (missing VID/PID or
interfaces, vendor class `ff`, or a composite conflict). `lfa usb run`
applies the same decision to one command, and `lfa usb auto on` applies it
at session start.

The precedence is deliberate: a per-device `USB_DEVICE_<vid>:<pid>` override
wins; then adb (`ff/42/01` or a phone vendor), because an Android target needs
`lfa adb`, not a tty; then mass storage, because Android has already mounted
it and a raw claim would fight the kernel; then CDC/UART, including the CH34x
family, CP210x, FTDI, PL2303, and Arduino; then HID as `libusb`; then classes
Android owns (audio, video, printer, hub, wireless); finally vendor-specific
as `libusb`. Composite storage+CDC resolves to `storage` for the same reason.

Why: the old module made the user choose the view (`attach`, `tty`,
`storage`) before looking at the device. The descriptor already says which
view can work, and choosing wrong is the most common failure: opening a
mass-storage device through libusb fails, and opening a serial bridge without
the tty bridge leaves no `/dev/ttyUSB0`. Detection is permission-free when a
descriptor row exists, so it stays a fast, read-only command.

Session auto is opt-in and additive. It does not replace `lfa usb enable`
(libusb view) and it does not install packages. A serial terminal session
opens the tty bridge; desktop sessions print the `lfa usb tty` command until
the CH343 path has real-device coverage. Storage, adb, and unsupported
devices start the session without a claim. Android still shows one USB
permission dialog per device; "always allow" stops repeats, and LFA cannot
bypass it.

A CDC-ACM interface is usually bound to Android's `cdc_acm`, so a plain
`USBDEVFS_CLAIMINTERFACE` returns `EBUSY`. The tty bridge first asks the
kernel to detach the driver and claim the interface atomically
(`USBDEVFS_DISCONNECT` inside `USBDEVFS_IOCTL`, the same request Android's
libusbhost sends for `claimInterface(iface, true)`), then claims the second
CDC interface, and asks the driver to bind again when the session ends. The
bare `USBDEVFS_DISCONNECT` ioctl is not a usbfs request and returns `ENOTTY`;
the wrapped form is the one that works. Some vendor kernels refuse the ioctl; the bridge reports that
precisely and the session wrapper falls back to the plain launcher. A cached
device is also checked against the live `termux-usb -l` list before use: a
session hook must never turn "the device was unplugged" into a failed login
with no shell.

Patching Termux:API is not a distribution option. Its manifest declares
`sharedUserId="com.termux"`, so Android accepts only a build signed with the
same key as the installed Termux app; a third-party rebuild conflicts with the
existing package even after the plugin is uninstalled. If a kernel refuses the
fd-level detach, the remaining option is a standalone helper app with its own
package id that owns the USB connection and passes a descriptor, not a modified
Termux:API.

Two preloads can be active in one session (the bridge shim and the USB shim),
and both interpose `open()`. The bridge shim therefore calls a weak
`lfa_usb_open()` exported by the USB shim for paths it does not own. Relying on
`LD_PRELOAD` order instead would silently hide `/dev/ttyUSB0` from any tool
that uses the symbol the first shim owns, which is how a working bridge
reported "No such file or directory".

Cost: the classifier is another heuristic layer, so unknown vendor devices
stay `unknown` until `lfa usb scan` reads descriptors, and a wrong
`USB_DEVICE_*` override can force a bad view. The CH343 `1a86:55d3` reports a
CDC interface, which is why raw 8N1 at 115200 remains the default rather than
a baud guessed from the descriptor. The host tests use descriptor fixtures
and fake Termux:API; the real permission dialog, tty path, and desktop serial
session remain device checks.

## D27: stable per-instance slots instead of one global `:1`

Decision: allocate a stable numeric instance slot per installed instance in
`$PREFIX/var/lib/lfa/instances/<instance>.env`, serialized by an atomic
`mkdir` lock. Slot `N` owns display `:N`, VNC port `5900+N`, PulseAudio TCP
port `4712+N`, guest SSH port `2200+N`, its Pulse runtime directory and the
guest `XDG_RUNTIME_DIR`. Slot 1 is deliberately the old `:1` / `5901` / `4713`
/ `2201` tuple, so a single-instance setup keeps the documented defaults.

Why: D5 made every distro share `:1` and `5901`. That was simple, but two
desktops cannot run together and the shared X socket/lock is the source of
the stale-display failures. A stable slot also keeps VNC port checks,
PulseAudio servers, the display watcher and screenshots from crossing between
instances. Existing slot files are never renumbered just because an instance
was added or removed, and allocation waits on a live lock while clearing a
dead one.

Guest SSH is a separate opt-in decision: Termux's own sshd stays on `8022`,
while `lfa ssh enable` starts a per-instance guest sshd on the slot's SSH
port, loopback-bound unless `--lan` is explicit. Its host keys, config, PIDs
and log live under `$PREFIX/var/lib/lfa/instances/<instance>.ssh/` and are
bound at `/tmp/lfa-ssh` only while the server runs.

Cost: removing the slot directory resets the mapping on the next run, and an
old listener on a reallocated port is reported rather than killed. A guest
sshd lasts only as long as its proot wrapper (so it does not survive a reboot
or a Termux kill), and `--lan` exposes the guest directly to the network.

## D28: keep headless servers separate from desktop sessions

Decision: a headless server is a detached `proot-distro login` with no display,
VNC or PulseAudio arguments, started by `lfa headless start`. It uses the
instance's configured user and a keepalive command by default, accepts a
custom `--command`, and persists its settings under
`$PREFIX/var/lib/lfa/headless/<instance>/`. The optional guest sshd reuses
the slot allocator and remains loopback-bound unless `--ssh --lan` is
explicit. `enable` writes its own Termux:Boot hook rather than editing the
desktop boot script, and `disable`/uninstall remove only that instance's
state.

Why: a CLI-only service should not pay for X11, VNC or PulseAudio, and mixing
it into `lfa start` would make `lfa stop` stop servers the user wanted to
keep (or make desktop boot scripts fight headless hooks). Keeping the wrapper
PID and `/proc` start time prevents a recycled PID from being killed; reusing
the slot SSH helpers keeps Termux's sshd on `8022` untouched and avoids a
second port allocation model.

Cost: the command runs inside proot and is not an Android service. If the
wrapper exits (for example after a crash, Termux kill or reboot), the log
shows the failure and nothing restarts it except an enabled Termux:Boot hook.
`lfa headless stop` also stops the instance's guest sshd, matching
`lfa stop`; use `lfa ssh start` again if only SSH is wanted. Host tests use
a fake proot-distro and listener, so argument order, PID tracking, state and
cleanup are verified, while a real long-running guest service depends on the
guest's packages and Android process limits. A future OOM/memory guard branch
can watch headless and desktop sessions without changing this lifecycle.

## D30: watch memory from userspace and grant relief only by opt-in

Decision: the memory guardian (`lfa memguard`) polls `/proc/meminfo` (with `MemAvailable` fallback
to `MemFree + Buffers + Cached`) on an interval, computes low/critical
thresholds as 12%/6% of `MemTotal` with floors, logs level transitions,
notifies through Termux:API, and defaults its critical action to notification
only. The explicit `--action stop-headless` option stops only LFA headless
servers when memory reaches critical and logs each relieved instance.
`check` exposes exit codes 0/1/2 for scripts. State lives under
`$PREFIX/var/lib/lfa/memguard/` with a PID/`/proc` start-time pair.

Why: Android has no swap and its LMK/phantom-process policy is outside
proot's control. A userspace monitor can give the user time to save work and
can relieve optional LFA services, but auto-killing desktops or arbitrary
processes would be more destructive than helpful. Keeping notification the
default makes the tool safe to leave running; making `stop-headless` explicit
keeps relief predictable and auditable in the log.

Cost: polling can miss a sudden allocation spike and cannot change LMK
aggression or provide swap; notifications are best-effort through Termux:API.
Host tests use `LFA_MEMINFO_FILE` fixtures and a fake notification command;
real thresholds, notification delivery and LMK behavior remain device checks.
The guardian is a single global watcher, not per-instance, because Android's
memory pressure applies to the whole Termux process.

## D31: portable bundles carry rootfs and safe preferences, never live state

Decision: `lfa bundle` defines a `lfa-bundle-v1` archive with exactly
`manifest.json`, `rootfs.tar.gz` and `lfa-config.tar.gz`. Manifest fields and
SHA-256 checksums cover both inner archives; verify rejects unknown/duplicate
outer members, checksum mismatches, and absolute or `..` inner paths. Create
writes atomically with mode `0600`. Restore creates a new container, or moves
an existing one aside only with explicit `--force` and rolls back on
extraction failure. Display and headless preferences are copied under the
target instance name; boot hooks, PID/log files, SSH host keys and slot state
are not imported, and headless `AUTOSTART` is forced to 0.

Why: the existing backup/export paths move only a proot-distro archive and
leave host preferences behind, while a full "phone clone" risks port
collisions and stale autostart/ssh state. Restricting the bundle format to
three known members and validating before extraction keeps a shared bundle
from writing outside the target rootfs. Reallocating slots on the target is
the only safe behavior when the source phone's instances may still exist.

Cost: bundles are full rootfs copies, not incremental or encrypted; creation,
verification and restore read large archives and need matching free space.
The format carries only host display/headless preferences, not passwords,
plans or browser state outside the rootfs. `--force` stops the target session
and replaces it without merging. Host tests use a tiny fixture rootfs and
crafted archives; real large cross-device restores remain device checks.

## D32: Tailscale starts as a temporary userspace spike with a verified Termux/Android build

Decision: `lfa tailscale` keeps every downloaded binary, checksum list,
`HOME`/XDG dir, `TMPDIR`, state file, socket, log, PID and report under
`$PREFIX/tmp/lfa-tailscale-test` (override `LFA_TAILSCALE_ROOT`). `spike`
downloads the Termux/Android release's `tailscale-<asset>` and
`tailscaled-<asset>` plus `SHA256SUMS` from
`bropines/tailscale-termux-cli`'s latest release (or a local tarball/mirror
for offline tests), verifies both 64-hex SHA-256 entries, stages the
binaries in the temp root, runs `tailscaled --tun=userspace-networking` with
`HOME`, XDG dirs and `TMPDIR` pointing inside the temp root, verifies the
local CLI API and `tailscale serve --help/status`, writes a mode-`0600`
`spike-report.json` with `binary_mode: temp-only` and `ready`, then stops the
test daemon. `start` refuses unless the report is ready; `login` and `serve`
are explicit passthroughs with the same isolated environment; `clean`
removes the temp root. Nothing is installed into `$PREFIX/bin` as a
Tailscale binary, no package is added, and no Android VPN slot or
`/dev/net/tun` is used.

Why: proot has no TUN device and Android VpnService is outside Termux's
control. Userspace networking can work as an ordinary Termux user, but on
the real phone the official static Linux build crashed in the CLI with
`SIGSYS: bad system call` (`syscall.faccessat2` from Go's `os/exec.LookPath`
during clipboard init) because Android's seccomp policy rejects
`faccessat2` for `GOOS=linux`; only `tailscaled` started. The
Termux/Android build (`GOOS=android`) runs the CLI and daemon in the temp
root. Verifying release checksums and isolating `HOME`/XDG/`TMPDIR` prevents
download tampering and keeps Tailscale logs/cache out of the real Termux home.

Cost: the spike is not a persistent service: Termux/reboot removes it, there
is no boot hook or autostart, and the only optional long-running daemon is
still in the temp root. The Termux/Android build is a third-party packaging
of upstream Tailscale (reports as `App=tailscale-cli`, `DeviceModel=Termux`),
not an official Termux or Tailscale package; checksums verify release
integrity, not the project's trustworthiness. `spike` verifies local API and
serve command availability, not live tailnet connectivity;
`live_serve_verified` stays false and `auth_required` true until a user logs
in and tests `serve` from another device. Host tests use fake
binaries/tarballs and a `file://` release mirror; real downloads depend on
network and architecture.


## D33: Microphone prefers live scrcpy audio into PulseAudio, with Termux:API recording fallback

Decision: `lfa microphone` (alias `lfa mic`) uses
`scrcpy --no-video --audio-source=mic --no-playback --require-audio
--record-format=mkv` over a paired adb serial for the live path. A generated
runner pipes scrcpy's Matroska FIFO through `ffmpeg` to raw `s16le` PCM and
loads PulseAudio `module-pipe-source` as `lfa_microphone` on the default or
selected instance slot `PULSE_SERVER`; it saves/switches/restores the default
source and only kills its recorded process group on stop. `lfa microphone
record` prefers the same live scrcpy path and falls back to Termux:API
`termux-microphone-record` plus `ffmpeg` (or direct `.m4a`) when adb/scrcpy
is unavailable, with `--scrcpy`/`--termux-api` to force either side.
Everything runtime stays under `$PREFIX/tmp/lfa-microphone` (override
`LFA_MICROPHONE_DIR`), shared into guests as `/tmp/lfa-microphone`.

Why: Android does not expose its microphone as an ALSA/Pulse kernel device
to proot, and Termux:API recording is file-based, not a live source. scrcpy
over paired adb captures the real microphone in userspace, and a PulseAudio
`module-pipe-source` gives ordinary guest audio clients a normal source to
choose. Keeping a Termux:API fallback means recording still works on an
unpaired device or when scrcpy is unavailable, while explaining the pairing
requirement for live audio instead of silently faking it.

Cost: live audio needs a paired adb device, scrcpy, ffmpeg, pactl and a
running PulseAudio server for the target; it is a userspace source, not a
kernel/ALSA device, and the PCM FIFO source is consumed on demand. Recording
fallback uses the Termux:API app and Android microphone permission. Host
tests fake scrcpy/ffmpeg/pactl/adb/Termux:API and the real phone run verified
the fallback and diagnostics; live scrcpy capture still needs a paired phone
and a real guest audio consumer to test end to end.


## D34: Low-latency audio uses PulseAudio's AAudio sink with OpenSL ES latency fallback

Decision: `lfa audio` loads a dedicated PulseAudio sink
`module-aaudio-sink sink_name=lfa_lowlat latency=<ms> rate=<hz> pm=<0|1|2>`
on the default or selected instance slot PulseAudio server, switches that
server's default sink, and restores the previous sink on disable. `auto`
falls back to `module-sles-sink latency=<ms> rate=<hz>` when the AAudio
module is missing or fails to load; explicit `--backend aaudio|sles` never
silently falls back. Preferences are stored under
`$PREFIX/var/lib/lfa/audio` (mode 0600) and re-applied when a slot
PulseAudio server starts; active module/sink/default state stays under
`$PREFIX/tmp/lfa-audio` (mode 0600). `benchmark` loads a temporary uniquely
named sink, plays silent stereo s16le PCM through `paplay`, reads the
configured fixed latency from `pactl list sinks`, and unloads it without
changing the default sink.

Why: Termux PulseAudio 17 already ships the Android AAudio and OpenSL ES sink
modules with a `latency` argument and performance-mode control, so the real
low-latency path needs no persistent package, native helper, bytecode or
kernel device. Using the existing PulseAudio server keeps the guest's TCP
PulseAudio fallback intact and isolates changes to one module and one default
sink per server. Saving per-slot preferences gives the desktop the setting
again after a restart.

Cost: this is a userspace PulseAudio sink module, not a kernel/ALSA driver
or a new audio server; PipeWire is not installed on the test phone, so it is
only reported when present. `benchmark` measures the software buffer
configuration and playback completion, not acoustic latency through the
speaker or headset, and no 20-40 ms end-to-end promise is made. Applications
that pin another sink keep it.

## D35: Distributed builds use ordinary distcc workers with loopback default and opt-in LAN

Decision: `lfa distcc` wraps the Termux/guest `distcc` package. Configuration
lives in `$PREFIX/var/lib/lfa/distcc/config.conf` (0600 in a 0700 directory);
runtime PID files (PID plus `/proc` start time) and logs live under
`$PREFIX/tmp/lfa-distcc` (0700 directory, 0600 files). The Termux worker runs
`distccd --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3632
--jobs 2 --allow 127.0.0.1` unless `enable --lan` is passed explicitly;
`--lan` defaults to `0.0.0.0` with loopback plus RFC1918 allowlist entries,
and non-loopback `--listen` is refused without `--lan`. Worker start ensures
`$PREFIX/lib/distcc/<compiler-basename>` is a symlink to the resolved
configured compiler so distccd's masquerade allowlist accepts that compiler
without `--enable-tcp-insecure`. Workers start in their own session with
`setsid` when available and stop terminates that whole session (not just the
recorded PID, because guest `proot`/`distccd` children can use a different
process group). Guest workers run through `proot-distro login`. Peers are
manual `HOST[:PORT]` entries or results of
`discover` over private IPv4 `/24`-`/30` subnets (`nc -z`, else Bash
`/dev/tcp` with `timeout`, at most 16 probes at once); `--add` is required to
save responders. `env` prints `DISTCC_HOSTS` (local worker and peers),
`DISTCC_FALLBACK=1` by default and `CC="distcc CMD"`. `doctor` reports
`distcc`, `distccd` and compiler versions/targets locally and for `-i NAME`,
checks binding safety and probes configured peers. `enable` restarts a live
managed worker and restores the previous configuration if a restart fails;
`disable` stops workers and removes configuration, `clean` removes runtime
files only.

Why: distcc is a normal userspace TCP protocol that works inside proot and
across Android's loopback/LAN without root, kernel modules, Android VPN or
new native code. Loopback-by-default plus explicit `--lan` and an allowlist
avoids exposing a compiler service by accident; private-only discovery avoids
public scanning. Matching compiler versions and reachability are the usual
distcc failure modes, so `doctor` checks them and `DISTCC_FALLBACK`
keeps local builds working when peers fail.

Cost: users must install `distcc` and a compiler (and matching versions in
guests); nothing is installed automatically. Compiler version/target of a
remote peer cannot be queried by this wrapper, only reachability; peer
mismatches rely on distcc itself and local fallback. Discovery scans only one
/24 per interface or an explicit private `/24`-`/30`; it is not an mDNS or
broadcast protocol. No speedup benchmark is promised and Termux's sshd/desktop
processes are untouched.

## D36: Snapshots and migration share a checksummed full-rootfs archive with pre-restore safety

Decision: `lfa snapshot` and `lfa migrate` use one `lfa-snapshot-v1` outer
archive containing `manifest.json`, `rootfs.tar.gz` or `rootfs.tar.zst`
(`zstd` when installed, otherwise `gzip`, override
`LFA_SNAPSHOT_COMPRESSION`) and `lfa-config.tar.gz`. The manifest records the
kind (`snapshot` or `migration`), source metadata, `rootfs_sha256`/
`config_sha256`, archive bytes and `rootfs_disk_kib`; verification checks the
outer member allowlist, manifest fields, checksums and inner tar paths before
any extraction. Local snapshots live under
`$PREFIX/var/lib/lfa/snapshots/<instance>/` (0700 directories, 0600 archives);
migration exports default to `~/<instance>.lfa-migrate.tar.gz`. Rootfs
archives exclude volatile path contents (`/proc`, `/sys`, `/dev`, `/run`,
`/tmp`), package cache/list directories and common cache/log trees while
keeping the directory entries. Host display/headless preferences are optional
(`--no-state`) and archived with headless `AUTOSTART=0`; slot files, boot
hooks, PID/log/runtime files and LFA guest-SSH state stay outside the archive.
Creation refuses busy instances (headless server, LFA guest sshd or
proot/desktop session) and checks free space on the temp and output
filesystems; restore/import check target free space against
`rootfs_disk_kib`. Restoring or `--force` importing over an existing rootfs
first saves a `pre-restore-...` snapshot unless `--no-pre-restore`, moves the
old rootfs aside, extracts the new one with rollback on failure, and for a new
migration target name restores preferences under that target name while
never copying runtime state. `--force` is required to overwrite an output
file or existing target.

Why: full rootfs archives are simple, portable between proot-distro layouts
and use only `tar`, `sha256sum`, `gzip` (or `zstd` when available), so they
work in Termux without a daemon or native helper. A manifest plus checksums
makes corrupted or mismatched copies fail before touching a live rootfs;
validating inner tar paths rejects absolute/`..` entries. A pre-restore
snapshot and move-aside rollback make a bad rollback or replacement
recoverable, while busy detection and free-space preflight avoid clobbering
running sessions or filling storage mid-extract. Reusing one format for
snapshots and migration avoids two backup implementations with different
safety properties.

Cost: snapshots are full copies, not incremental or deduplicated, so time and
storage scale with the rootfs and old snapshots must be deleted manually.
Archives are not encrypted and contain guest files/credentials; they are
mode 0600. The excluded volatile/cache paths cannot be restored from a
snapshot, and validation audits member names rather than symlink targets in
untrusted archives. Default compression depends on the device; zstd archives
require `zstd` to verify or restore. Restore/import replaces the whole rootfs
rather than merging, and busy detection is best-effort via LFA state files
and `/proc` command lines.

## D37: Server mode orchestrates existing headless, slot-SSH and web resources

Decision: `lfa serve` (`lib/lfa-serve.sh`) is an orchestration layer over
`lfa headless`, the slot guest sshd (`lfa-slots.sh`) and `lfa web`; it does
not copy their configuration. `serve start` saves SSH/LAN/root/user/command
into the headless config, ensures the slot sshd config with loopback
(`127.0.0.1`) as the default on every start and `--lan` (`0.0.0.0`) only as an
explicit warned opt-in, starts the keepalive login (no desktop/X11/VNC/Pulse)
and only optionally requests a wake lock. `serve stop` stops the headless
server, that instance's guest sshd and web share while keeping SSH config/keys
and the boot hook; `serve disable` removes them. `serve enable` reuses the
single headless boot hook `~/.termux/boot/lfa-headless-<instance>.sh`.
Pairing prints the host-key fingerprint and optionally renders only the SSH
command as a QR; it never embeds or stores a password. The only new state is
the wake-lock holder list `$PREFIX/var/lib/lfa/serve/wake.holders` (0700
directory, 0600 file) with `serve:<instance>` and `manual` tokens, so stopping
one instance cannot drop a manual hold and only the first/last holder calls
`termux-wake-lock`/`termux-wake-unlock`. `status` includes read-only
`termux-battery-status` hints (low battery, 45 C) and `lan_exposed` flags for
an `0.0.0.0` sshd or a running LAN-reachable web share. Termux's own sshd on
`8022` is never changed.

Why: the pieces needed for a phone server already exist as tested headless,
slot and web features. Reusing them avoids a second lifecycle, duplicate
state or new daemon; loopback-by-default plus explicit `--lan` and loud
warnings prevent accidental LAN exposure; explicit wake-lock holders avoid
the common bug of a stop unlocking another consumer's lock; an honest QR
(command only) avoids pretending a password is carried insecurely in a QR
image.

Cost: `serve start` defaults SSH on (unlike raw headless, which is opt-in),
and `serve web` requires an already running display. The guest sshd has no
firewall/allowlist/rate limiting and the web share is LAN-reachable while
running; users must stop sharing on untrusted networks. Wake lock, battery
and thermal hints require Termux tools and are best-effort read-only; QR
output requires `qrencode`. Busy/process state is sampled, not atomic.

## D38: Recipes are parsed data; doctor diagnoses before it repairs

Decision: `lfa recipe` (`lib/lfa-recipes.sh`) stores environments as
validated `lfa-recipe-v1` key/value text and parses it line by line without
sourcing or `eval`. Built-in recipes are embedded and trusted; local files
must be named explicitly and their `HOOK=SHELL` lines are skipped unless
`--allow-hooks` is passed. Applying a recipe resolves the instance's package
manager, deduplicates packages, runs one staged guest script via
`proot-distro login --shared-tmp`, writes only a managed
`/etc/profile.d/lfa-recipe-<name>.sh` profile file atomically, and guards
each hook with a guest marker under `/var/lib/lfa/recipes/<name>/`.
Metadata (desktop, backend, GPU/display, services, ports, volumes) is
descriptive and not applied; export captures distro, config display fields
and apt dpkg installed packages only, writing mode 0600 and refusing
overwrite without `--force`. `lfa doctor` (`lib/lfa-doctor.sh`) performs
host-side read-only checks (`dpkg_state`, `half_configured`,
`statoverride_shim`, `snap_leftovers`, `dbus`, `stale_x_lock`,
`home_ownership`, `desktop_missing`, `disk_space`, `apt_sources`);
`--fix` applies safe host fixes and one guest repair script, while
destructive snapd purge/snap directory removal requires `--yes`.
`--dry-run` plans without mutation, `--json` keeps stdout pure JSON, exit
codes are 0 clean / 1 remaining issues / 2 usage, and `support-bundle`
aliases `lfa diagnostics`. The legacy `./install_linux.sh --doctor` and menu
repair path still call `repair_linux`.

Why: recipe files are easier to review, diff and export than shell scripts,
and a strict parser with validated tokens prevents unintended shell
expansion; making local hooks opt-in keeps sharing a recipe file from being
equivalent to running a script. Reusing proot-distro login and package
managers avoids a parallel package mechanism, and idempotent package lists,
unchanged-file checks and hook markers make re-apply safe. Doctor needs to
give useful evidence without disturbing a running instance, so diagnosis is
host-side and read-only by default; separate safe host/guest repairs from
destructive snap cleanup with `--yes`, and leave missing package installs and
disk cleanup as manual hints instead of guessing.

Cost: recipes do not install distros, start desktops, configure services or
roll back packages/hooks, and metadata can drift from the actual instance.
Local hooks are arbitrary guest shell when approved and have no timeout,
sandbox or way to invalidate an existing hook marker. Export covers dpkg
packages only and omits environment/hook state. Doctor checks are snapshots
of files/state rather than runtime probes; the guest repair script assumes a
dpkg-based distro, does not re-audit its own work, does not back up rewritten
files, inspects home ownership only two levels deep, and treats manual
desktop/disk findings as hints. `lfa doctor` does not replace the legacy
installer `--doctor`/menu repair behavior.

## D39: Shield locks guest paths in place with mask binds over every alias

Decision: `lfa shield` (`lib/lfa-shield.sh`) stores a per-instance path list
in `$PREFIX/var/lib/lfa/shield/<instance>.conf` (directory `0700`, file
`0600`) as `FORMAT=lfa-shield-v1`, `ENABLED=0|1` and repeated `PATH=` lines.
The file is parsed line by line as data — never sourced or `eval`'d — with
unknown keys, malformed lines, non-canonical paths and reserved system paths
rejected. `add`/`enable PATH` resolves the guest path through the rootfs or
bind tree, refuses symlink escapes and hard-linked files (unless `--force`),
consolidates nested locks, and stores the canonical guest path. At launch
`lfa_shield_flags`, called from `pd_login_flags` and the `lfa start`/`lfa shell`
runtime (plus the VNC-stop and direct
login call sites), emits proot `-b` flags after storage binds. Each lock
overlays a host file unreadable to the Termux app — `/data/system/packages.xml`
with fallbacks to `/data/system/users/0.xml`, `/proc/1/mem` or `/proc/kcore`,
else a mode-000 fallback file under the shield state directory — onto every
known alias: the canonical rootfs path, the `$PREFIX` host view, `$HOME`,
shared storage (`/sdcard`, `/mnt/sdcard`, `/storage/emulated/0`,
`/storage/self/primary`, `/storage`) and `/tmp`/`$PREFIX/tmp`. Paths with
spaces or `:` use symlink bind destinations under
`<rootfs>/var/lib/lfa/shield/<instance>/`, dereferenced by proot, and those
internal links are cleaned up when inactive. `status`/`list` are read-only,
`--json` is pure JSON, `--dry-run` writes nothing, `on`/`off` toggle a
per-instance master flag while preserving paths, and `lfa remove` deletes the
policy file.

Why: proot binds change remounts without copying, encrypting or rewriting the
user's files, so in-place locks are fast and reversible. Covering every alias
closes the obvious bypass of reading the same host file through the `$PREFIX`
or shared-storage guest view, and putting shield binds after storage binds
prevents proot-distro's default storage mounts from hiding the mask. Using a
host file the Termux app cannot open as the mask avoids needing root, a new
daemon or custom kernel support. A plain data policy with validated paths
avoids shell injection through file names and keeps state inspectable.

Cost: this is a guest-only access guard. Termux and other Android apps run
as the same app UID and can still read the underlying files directly; it is
not encryption and not a same-UID security boundary. Proot bindings are fixed
when a session starts, so running terminals, desktops, headless servers,
`lfa serve`, guest sshd and recipe/doctor sessions keep their old view until
restarted, and open descriptors stay open. Direct `proot-distro login`
bypasses LFA's flags. Locking a folder masks it as a non-directory (its
contents are unreachable via `ENOTDIR`/`EACCES`), hard links to the same inode
remain reachable (hence the `--force` requirement), and user-created symlinks
are resolved at add time. Internal helper symlinks reveal a locked path name
to the guest when it contains spaces/`:`; the fallback mask file is weaker
than the system file; status busy detection scans `/proc` and is advisory.


## D40: Feature center is a read-only catalog that delegates toggles

Decision: `lfa features` (`lib/lfa-features.sh`) exposes one catalog of
services/switches, per-instance features and tools/operations. Status
evaluators read the state files owned by each module (shield policy, boot
hooks, config files, tiny state markers) and never start a daemon, perform a
network request, write state, log into a guest or invoke `proot`. Plain
output is ANSI-free, `--json` emits one array with stable fields
(`id`, `name`, `category`, `scope`, `instance`, `enabled`, `state`, `detail`,
`enable_command`, `disable_command`, `status_command`), and a TTY default
opens an ANSI TUI with grouped rows, status badges, selection details and a
command footer. The TUI confirms the exact canonical `lfa ...` command, then
runs it through `lfa` with an argv array (no eval); it has no bulk toggle.
Per-instance rows use `-i NAME` or the TUI `i` cycle (defaulting to the first
installed instance) and report `no-instance` honestly. A cleanup trap
restores saved stty settings, cursor and alternate screen on normal exit,
Ctrl-C and signals.

Why: a single discoverable overview makes the growing command set usable
without duplicating each feature's state machine or inventing a settings
daemon. Delegating every change to the existing command keeps permissions,
confirmations, hard-link rules and module ownership single-sourced; reading
files only keeps status fast, safe and usable over ssh without starting
services or touching active desktops.

Cost: file-based status is a snapshot and can be stale relative to live
processes or stale PID files; multi-capability features (`android`, `compat`)
and operation rows are status-only rather than toggles; shared headless/serve
boot hooks can make serve detection conservative; toggling a switch such as
shield only affects new sessions by that feature's own rules; the TUI needs a
real terminal and cannot restore an untrappable SIGKILL.
