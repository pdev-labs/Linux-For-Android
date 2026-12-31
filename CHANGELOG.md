# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## A note on version numbering

Tags `v2.0.0` to `v4.6.0` from July 2026 predate a renumbering of the project.
The current line restarted at `v1.5.0` in October 2026 and continues upward.
`v1.6.1` is newer than `v4.6.0` despite the smaller number. Git tag dates, not
tag names, define the order. See the table at the bottom.

## [Unreleased]

### Added

- `lfa wayland` (alias `lfa wl`) adds a nested Wayland session. It installs
  Sway with a profile that copies the Hyprland keybinds, gaps, borders,
  colours, Waybar bar, notification centre, and wallpaper; starts it on
  Termux:X11; and stops it cleanly. `--config` imports hypr, waybar, kitty,
  wofi, swaync, fastfetch, and starship configs, `--resolution` sets the
  nested output size, and `--wallpaper` replaces the background. Hyprland is installed and used when a
  writable `/dev/dri/renderD*` exists. A stock phone has no such node, so
  Hyprland aborts with `CBackend::create() failed!` and the Sway profile runs
  instead. `status`, `doctor`, and `session` report which compositor is live.
- Downloadable release assets for every channel. A stable tag, the rolling
  build and the alpha snapshot now publish a minimal install archive, a full
  source tar.gz, a full zip and `SHA256SUMS`, built inside GitHub Actions by
  `scripts/release/build-assets.sh`. Every release job downloads its published
  assets again and verifies the checksums. Nothing generated is committed; see
  [docs/RELEASING.md](docs/RELEASING.md).
- `lfa features` (`lib/lfa-features.sh`) adds a read-only feature center with
  an interactive TUI on terminals, `--plain` and `--json` output,
  per-instance targeting (`-i` or `i`) and confirmed canonical enable/disable
  toggles (`e`/`d`/Space/Enter, filter, help, refresh, instance cycle, quit).
  Status reads local state files only (no daemon, network call or guest
  login), there is no duplicated state or bulk enable/disable all, and the
  TUI restores stty settings, cursor and alternate screen on normal exit,
  Ctrl-C and signals. See [docs/FEATURES.md](docs/FEATURES.md).
- `lfa shield` (`lib/lfa-shield.sh`) adds guest-only path locks for new
  LFA-launched sessions: `add`/`enable PATH`, `remove`/`disable PATH`,
  read-only `status`/`list`, `on`/`off`, `--json`, `--dry-run` and `--force`
  (hard-linked files). The per-instance policy at
  `$PREFIX/var/lib/lfa/shield/<instance>.conf` (mode `0600`) is parsed as
  data and never sourced or `eval`'d. Launch flags overlay a host mask file
  the Termux app cannot access over every known guest alias (canonical
  rootfs path, `$PREFIX`, `$HOME`, `/tmp` and shared storage) after storage
  binds, leaving files in place; paths with spaces/`:` use safe bind
  symlinks. Reserved system paths and symlink escapes are refused, nested
  locks are consolidated, and changes apply to new sessions only. It is a
  guest-only access guard, not encryption or protection from the same app
  UID. See [docs/SHIELD.md](docs/SHIELD.md).
- `lfa recipe` (`lib/lfa-recipes.sh`) adds declarative `lfa-recipe-v1`
  environments: built-ins `minimal`, `python-dev`, `web-dev`, `office`,
  `retro-gaming` and `code-server`, plus local recipe files parsed as
  key=value data without sourcing or `eval`. `list`/`show`/`validate` inspect
  safely, `apply` resolves the instance package manager, deduplicates
  packages, runs one staged guest script through `proot-distro login
  --shared-tmp`, atomically writes `/etc/profile.d/lfa-recipe-<name>.sh`,
  and guards hooks once with guest markers; local recipe hooks require
  `--allow-hooks`. `--dry-run` makes no changes/calls, and `export` writes a
  mode-0600 recipe from config/distro/dpkg packages (refusing overwrite
  without `--force`). See [docs/RECIPES.md](docs/RECIPES.md).
- `lfa doctor` (`lib/lfa-doctor.sh`) adds host-side read-only diagnosis for
  dpkg state, half-configured packages, the proot-safe statoverride shim,
  snap leftovers, D-Bus helper registration, stale X locks, home ownership,
  missing desktop/VNC components, disk space and EOL bullseye-security apt
  sources. `--fix` applies safe host/guest repairs, destructive snapd/snap
  cleanup requires `--yes`, `--dry-run` plans without mutating, `--json` is
  pure JSON, and `lfa support-bundle` aliases `lfa diagnostics`. Legacy
  `./install_linux.sh --doctor` and menu repair keep the old behavior. See
  [docs/DOCTOR.md](docs/DOCTOR.md).
- `lfa serve` (`lib/lfa-serve.sh`) adds phone-as-server mode: `start`/`stop`/
  `status`/`ssh`/`web`/`pair`/`wake`/`enable`/`disable`/`logs` orchestrate
  the existing headless keepalive, opt-in guest sshd on the slot port
  (loopback `127.0.0.1` by default, explicit warned `--lan`), and `lfa web`
  desktop share. Pairing prints the SSH command/URI and host-key fingerprint
  (`--qr` needs `qrencode` and carries only the connection command), wake
  locks use a tracked holder file under `$PREFIX/var/lib/lfa/serve/` so stop
  releases only that instance's holder, status adds read-only
  `termux-battery-status` low-battery/thermal hints and LAN-exposure flags,
  and `enable` reuses the headless Termux:Boot hook. Termux's sshd on `8022`
  is untouched. See [docs/SERVE.md](docs/SERVE.md).
- `lfa snapshot` and `lfa migrate` (`lib/lfa-snapshots.sh`) add full rootfs
  snapshots and portable migration archives in `lfa-snapshot-v1` format
  (`manifest.json`, `rootfs.tar.gz`/`rootfs.tar.zst`, `lfa-config.tar.gz`,
  SHA-256 checksums). Local snapshots live under
  `$PREFIX/var/lib/lfa/snapshots/<instance>/` (0700 directories, 0600
  archives); volatile `/proc`, `/sys`, `/dev`, `/run`, `/tmp` contents and
  package caches/lists/logs are excluded, host display/headless preferences
  are stored with `AUTOSTART=0`, and restore/import over an existing rootfs
  first saves a pre-restore snapshot (unless `--no-pre-restore`). Busy
  instances and insufficient free space are refused, replacement uses
  move-aside extraction with rollback, and migration `export`/`verify`/
  `import` reuses the same format with `kind: migration` and target naming.
  See [docs/SNAPSHOTS.md](docs/SNAPSHOTS.md).
- `lfa distcc` (`lib/lfa-distcc.sh`) adds distributed C/C++ builds with a
  Termux `distccd` worker and optional `-i NAME` guest worker via
  `proot-distro login`. The worker binds `127.0.0.1:3632` by default;
  `--lan` is explicit opt-in to a LAN bind with a private allowlist
  (`--allow CIDR`). Manual `HOST[:PORT]` peers and private-IPv4
  `/24`-`/30` `discover` (`--add`) feed `env`, which exports `DISTCC_HOSTS`,
  `DISTCC_FALLBACK=1` and `CC="distcc CMD"`. `doctor` checks
  `distcc`/`distccd`/compiler versions and targets locally and in a guest,
  bind safety and peer reachability; `enable` restarts a live worker with
  rollback on failure. Configuration is stored under
  `$PREFIX/var/lib/lfa/distcc` and runtime PID/log files under
  `$PREFIX/tmp/lfa-distcc`; worker start ensures the distccd compiler
  masquerade symlink and workers stop as their own session/process group so
  guest children do not linger. Packages are never installed automatically.
  See [docs/DISTCC.md](docs/DISTCC.md).
- `lfa audio` (`lib/lfa-audio.sh`) adds low-latency Android output through
  PulseAudio's `module-aaudio-sink` (`sink_name=lfa_lowlat`, `latency`,
  `rate`, `pm`) with explicit `--backend auto|aaudio|sles` and
  `module-sles-sink` latency fallback. `enable`/`disable`/`apply` switch and
  restore the target server's default sink, save per-instance preferences
  under `$PREFIX/var/lib/lfa/audio`, and re-apply them from the slot
  PulseAudio start hook. `status`, `doctor`, `benchmark` (silent PCM through
  a temporary sink with configured vs measured software timing) and `clean`
  keep runtime files under `$PREFIX/tmp/lfa-audio`. No package install,
  native binary, kernel/ALSA device or PipeWire dependency is required. See
  [docs/AUDIO-LATENCY.md](docs/AUDIO-LATENCY.md).
- `lfa microphone` (alias `lfa mic`, `lib/lfa-microphone.sh`) adds a live
  Android microphone path: `scrcpy --no-video --audio-source=mic
  --no-playback --require-audio --record-format=mkv` over paired adb, ffmpeg
  decode to raw `s16le` PCM, and PulseAudio `module-pipe-source` source
  `lfa_microphone` on the default or selected instance slot server, with
  saved default-source restore and process-group-only stop. `record` prefers
  live scrcpy and falls back to Termux:API `termux-microphone-record` +
  ffmpeg (or direct `.m4a`), with JSON receipts and `--scrcpy`/`--termux-api`
  forcing. `start`/`stop`/`status`/`doctor`/`clean` keep runtime files under
  `$PREFIX/tmp/lfa-microphone`; no kernel/ALSA mic, root, VPN slot or
  persistent install is used. See [docs/MICROPHONE.md](docs/MICROPHONE.md).
- `lfa tailscale` (`lib/lfa-tailscale.sh`) adds a temporary-only Tailscale
  userspace spike under `$PREFIX/tmp/lfa-tailscale-test` (override
  `LFA_TAILSCALE_ROOT`), including isolated `HOME`/XDG/`TMPDIR`. `spike`
  downloads the Termux/Android build (`tailscale-<asset>`,
  `tailscaled-<asset>`, `SHA256SUMS` from `bropines/tailscale-termux-cli`) or
  a local tarball/mirror for offline tests, verifies both SHA-256 entries,
  stages binaries only in the temp root, runs `tailscaled
  --tun=userspace-networking` with temp state/socket, verifies the local API
  and `tailscale serve --help/status`, writes `spike-report.json` (mode
  `0600`) and stops the test daemon. The Android build is used because
  official static Linux binaries hit Android seccomp `SIGSYS` (`faccessat2`)
  in the CLI. `start`/`stop`, `login` and `serve` passthroughs,
  `status`/`doctor` and `clean` stay inside that temp root; no persistent
  install, package, `/dev/net/tun` or Android VPN slot is used. See
  [docs/TAILSCALE.md](docs/TAILSCALE.md).
- `lfa bundle` (`lib/lfa-bundle.sh`) creates `lfa-bundle-v1` portable
  `.lfa-bundle.tar.gz` archives (mode 0600) containing `manifest.json`,
  `rootfs.tar.gz` and `lfa-config.tar.gz` with SHA-256 checksums. `info`
  reads metadata, `verify` checks member allowlists/checksums/safe inner
  paths, and `restore` extracts into a new instance (or replaces with
  `--force`) while copying display/headless preferences under the target
  name, forcing headless `AUTOSTART=0`, and never importing boot hooks,
  PID/log state, SSH state or slots. See [docs/BUNDLE.md](docs/BUNDLE.md).
- `lfa memguard` (`lib/lfa-memguard.sh`) watches Android memory pressure from
  `/proc/meminfo` (`MemAvailable`, or `MemFree+Buffers+Cached`), classifies
  ok/low/critical with auto 12%/6% thresholds (256/128 MiB floors), logs
  transitions under `$PREFIX/var/lib/lfa/memguard/`, and posts Termux:API
  notifications. `check` exits 0/1/2 for scripts; `status`/`--json`, `start`,
  `stop`, `disable` and `logs` manage a guarded background monitor with a
  PID/`/proc` start-time check. Optional `--action stop-headless` stops only
  running LFA headless servers on critical and logs each relieved instance;
  the guardian never changes Android LMK settings or kills arbitrary
  processes. See [docs/MEMGUARD.md](docs/MEMGUARD.md).
- `lfa headless` (`lib/lfa-headless.sh`) runs a distribution as a background
  server without a desktop, X11, VNC or PulseAudio. `headless start` keeps a
  proot login alive (default `exec sleep 2147483647`, or `--command CMD`),
  runs as the configured user (or `--root`/`--user`), optionally enables and
  starts the slot's guest sshd (`--ssh`, `--lan`), and stores PID/log/config
  under `$PREFIX/var/lib/lfa/headless/<name>/` with a `/proc` start-time guard.
  `status`/`list` support `--json`, `logs` tails the log, `stop` stops only
  that instance's wrapper and guest sshd, `enable` starts it and writes a
  separate `~/.termux/boot/lfa-headless-<name>.sh` hook, and `disable`/uninstall
  remove state. See [docs/HEADLESS.md](docs/HEADLESS.md).
- Per-instance slots (`lfa slots`, `lib/lfa-slots.sh`): each installed distro
  gets a stable numeric slot under `$PREFIX/var/lib/lfa/instances/` allocated
  with an atomic lock. Slot `N` owns display `:N`, VNC port `5900+N`,
  PulseAudio TCP port `4712+N`, guest SSH port `2200+N`, a per-instance Pulse
  runtime directory and guest `XDG_RUNTIME_DIR`; slot 1 keeps the historical
  `:1`, `5901`, `4713` and `2201` defaults. `lfa slots list [--json]`,
  `show NAME`, and `clean [--force]` inspect and reclaim state; `lfa status`
  reports the slot fields; the session runtime, VNC/X11 handling, Pulse
  start/stop, display/web/codec/GPU helpers and uninstall all use the slot.
  `lfa ssh` adds an opt-in per-instance guest sshd with host keys/config under
  `$PREFIX/var/lib/lfa/instances/<name>.ssh/`, bound into the guest at
  `/tmp/lfa-ssh`: the default bind is `127.0.0.1` and `--lan` is required for
  `0.0.0.0`; Termux's own sshd on `8022` is untouched. See
  [docs/SLOTS.md](docs/SLOTS.md).
- `lfa scratch` and `lfa start --scratch` add temporary sessions. Home mode
  copies only the guest home into a temporary tree (fast; system changes
  persist); `--scratch=system` clones the full rootfs into a temporary
  proot-distro container (safe; all changes discarded). Scratch sessions pass
  `--isolated` to hide `/sdcard`, `/storage`, and `/mnt`, preflight free space,
  clean stale trees on the next start, remove trees on exit/logout/Ctrl-C or
  `lfa stop`, and honor `--keep`. `lfa scratch start --mode home|system|fast`,
  `lfa scratch list [--json]`, and `lfa scratch clean [--force]` are included.
  `--fast` adds an experimental hardlink clone with an `LD_PRELOAD` copy-up
  shim installed in the clone's `/etc/ld.so.preload`; it is fast and uses
  little data space but static binaries/direct syscalls can bypass copy-up,
  so system mode remains the safe default. Fast mode probes hardlink support
  first and refuses where the filesystem/SELinux denies links (for example
  Termux app data), pointing to `--scratch=system` instead of silently doing
  a full copy. See [docs/SCRATCH.md](docs/SCRATCH.md).
- `lfa display` adds phone and desktop display profiles: per-instance
  `phone`, `desktop`, `auto`, and `toggle` modes update `~/.Xresources`
  (`Xft.dpi`, `Xcursor.size`), XFCE xsettings/xfwm4 fonts and theme, every
  panel's size/icon-size, and LXQt panel/font files plus `environment.d`;
  `auto` runs a detached geometry watcher, `dpi N` forces 72-384, and
  `lfa start` re-applies the stored profile after the display starts.
  `status`, `detect`, `apply`, `watch on|off|status`, and `--json` are
  included. This is userspace desktop configuration and does not force DeX
  to resize a fixed X screen. See [docs/DISPLAY.md](docs/DISPLAY.md).
- `lfa camera` now gives guests a **userspace V4L2 camera**: `lfa camera start`
  records the phone's real camera through `scrcpy --video-source=camera`
  (Termux's scrcpy has no `--v4l2-sink`), decodes it with ffmpeg, and pumps
  raw YUV420P into shared memory;
  `lfa camera enable -i NAME` installs a preload shim that exposes
  `/dev/video0` plus `/sys/class/video4linux/video0` to normal applications
  (Chromium, Firefox, ffmpeg, OBS, meeting clients). MMAP streaming supports
  YUYV, UYVY, NV12, YUV420, RGB24, and BGR24, with blocking/nonblocking
  dequeue, poll, and read. It is a userspace device, not a kernel node: there
  is no v4l2loopback module and no raw sensor control. `info`, `photo`, and
  `torch` keep the Termux:API still-photo/LED helpers. See
  [docs/CAMERA.md](docs/CAMERA.md).
- Optional userspace OCI runtimes through `lfa containers setup -i NAME
  --engine podman|udocker [--install]`. Podman is configured with the `vfs`
  storage driver, `cgroups = "disabled"`, `no_pivot_root = true`, and
  `--runtime-flag cgroup-manager=disabled` passed to `crun`. udocker is
  installed with `pip --user` and wrapped with `UDOCKER_DIR`, `UDOCKER_TMPDIR`,
  `PROOT_NO_SECCOMP=1`, and `PROOT_TMP_DIR` pre-set. `status`, `doctor
  --fix`, and `disable` manage the LFA-marked wrappers/config; existing
  non-LFA files are kept, and `disable` removes only LFA files. There is no
  Docker daemon, socket, namespace, or isolation boundary; see
  [docs/CONTAINERS.md](docs/CONTAINERS.md).
- `lfa share` gives every guest `/shared` (Termux `~/lfa-shared`) and
  `/distros/<name>` (every other instance's root filesystem), so a file is
  stored once and is visible from all distros. It is opt-in (`lfa share on`),
  persists in `~/.config/linux-for-android/share.conf`, and applies at the
  next login. `lfa share distros off` keeps `/shared` only; `lfa share off`
  stops the mounts and keeps the files. proot has no read-only bind, so a
  sibling rootfs mount is read-write and editing its system files changes that
  distro. A `Shared` shortcut in each guest home points at `/shared`.
- Guest `/proc` and `/dev` bridge. `lfa bridge` keeps proot-distro's
  per-container `/dev/shm` (mode 1777), binds synthetic `/proc`
  memory/CPU/swap/boot-id/hostname files,
  and preloads a freestanding shim that fixes `/proc/thread-self/*`,
  `/proc/self/root`, mount tables, and cgroup paths.
  `lfa bridge status`, `doctor`, `flags`, `ps`, `on`, and `off` expose the
  state. The bridge is a compatibility view, not a kernel feature; FUSE,
  render nodes, PID namespaces, and raw DRM ioctls keep their honest
  fallbacks.
- The `lfa start` start menu now includes stop-the-desktop, the full
  manager menu, and quit, so leaving no longer needs Ctrl-C. `lfa menu`
  opens the manager directly, and the one-time notice describes the menu
  that actually appears.
- `lfa adb` pairs the phone with its own Wireless debugging and keeps the
  real adb server in Termux, so plain `adb` works without a PC. `lfa adb
  guest on` installs a distro adb (opt-in, no package by default) and points
  it at that server with `ADB_SERVER_SOCKET`. `status`, `connect`,
  `reconnect`, `disconnect`, `doctor --fix`, `autostart`, and a manager menu
  entry cover recovery. Android 11+ pairs on-device; older releases use the
  USB `adb tcpip 5555` route.
- Wired USB control through `termux-usb`. `lfa adb otg on` switches the one
  adb server to the USB-capable `termux-adb` engine and persists automatic
  discovery, so a plugged target appears after the Android USB-permission and
  target RSA prompts and needs no adb command. `lfa adb otg setup` is
  check-only unless `--install` is given, and even then it requires a typed
  `yes` in a terminal and a pinned installer URL. `lfa adb devices` tags
  `[usb]` and `[wireless]`; `lfa adb port` moves the server off a busy 5037
  and rewrites the guest hook and `ANDROID_ADB_SERVER_PORT`; a non-adb
  listener is reported and never killed, and a failed engine switch rolls
  back to the stock server.
- `lfa android` bridges both directions: clipboard `get`/`set`/`sync`,
  immediate notifications, open and share through Termux:API, plus guest
  wrappers that queue requests under `/tmp/lfa-android-outbox` for
  `lfa android pump`.

- `lfa usb detect` searches the live list and identifies each device as
  `serial`, `storage`, `libusb`, `adb`, `unknown`, or `unsupported` (a `skip`
  override), with `--json`, `--wait`, `--watch`, and `--scan`/`--no-scan`.
  `lfa usb run` applies the decision to one command (`--dry-run`, `--json`,
  `--kind`, `--baud`), and `lfa usb auto on` is an additive, opt-in session
  mode: terminal sessions with a serial device get `/dev/ttyUSB0`, while
  storage and adb devices are left unclaimed. `lfa usb list` now shows a
  `[kind]` tag and JSON `kind`/`reason` fields. A `USB_DEVICE_<vid>:<pid>`
  override wins over every heuristic. Espressif's own USB (`303a:1001`) is
  reported as `serial (Espressif USB-JTAG serial)`.
- USB detection is no longer limited to storage and serial boards.
  `lfa usb info [DEV]` reports the type, vendor, class, interfaces, endpoints,
  speed, driver and action for any device, with `--json`. Every class gets a
  human label (HID keyboard/mouse, audio, MIDI, webcam, printer, Bluetooth,
  smart card, hub, billboard, Type-C bridge, DFU, vendor), and known VID:PID
  families are named before a scan: Espressif ESP32, Arduino, STM32/ST-LINK,
  RP2040 BOOTSEL, AVR/USBasp, FTDI, CH34x/CH9102, CP210x, PL2303, Android
  phones, iPhone/iPad, Logitech receivers, and common storage/Bluetooth
  adapters. `lfa usb types` prints the reference table.
- Every non-serial, non-storage, non-adb device now classifies as `libusb`
  instead of `unsupported`, so HID, audio, video, printer, wireless, smart
  card, hub, DFU and vendor devices can be opened with `lfa usb run` or
  `lfa usb attach` as a real `/dev/bus/usb` node. Android still cannot load
  USB class drivers inside proot, so ALSA audio, V4L2 webcam and CUPS queues
  are not created; the raw device is available to userspace tools.
- `lfa usb boards` lists microcontroller profiles, and `lfa usb backup`
  reads ESP32/ESP8266 flash through the tty bridge, auto-detects the size
  with `esptool flash-id`, and prints a SHA-256 receipt. `--board` selects
  the default baud, `--size`/`--offset` allow partial or full dumps, and
  `--install` installs esptool only.
- `lfa usb boot` and `lfa usb reset` drive the board's EN/IO0 lines through
  DTR/RTS, and `lfa usb flash` selects `--before usb_reset` for Espressif's
  native USB (`303a:*`). On the CH343 this is verified end-to-end on the
  phone: esptool resets the S3, detects it, runs the stub and reads the
  flash with no button press. The chip's own USB port still needs a manual
  BOOT+EN because its ROM ignores CDC line state. `--no-boot` and
  `--no-reset` pass `--before/--after no_reset` for boards that are already
  in the bootloader or should stay there.
- `lfa usb run --boot -- CMD...` also exports a pyserial shim
  (`sitecustomize.py`), so unmodified tools that enumerate ports — esptool,
  Lazy-ESP32, PlatformIO — see the bridged `/dev/ttyUSB0` and detect the real
  chip before flashing.

### Changed

- `lfa` is now the only installed session and manager command. `lfa start`,
  `lfa stop`, `lfa shell`, `lfa switch`, and `lfa autostart` execute directly
  in the installed runtime (`install_linux.sh` and `lib/lfa-session.sh`)
  instead of exec'ing generated wrapper scripts. `lfa start` opens the start
  menu unless `--desktop` is passed; `lfa start --desktop`, widgets, boot
  hooks, and backend restarts remain non-interactive. The `lfa` entry point
  stays a thin `exec bash ... install_linux.sh --cli "$@"` wrapper. Installs,
  upgrades, `lfa fix`, and menu 12 remove stale `start-linux`, `stop-linux`,
  `terminal-linux`, `linux`, `switch-linux`, and `autostart-linux` scripts
  and rewrite old boot hooks to `lfa start --desktop`; the
  `start-linux-session.log` and `start-linux-services.sh` filenames remain
  for compatibility.
- Older Android (SDK < 26) now gets one compatibility warning per run with
  recommendations (Alpine/Debian bullseye on Android 5/6, VNC, software
  rendering) instead of repeated banners or hard refusals. Safe defaults stay
  selected, guided setup offers X11/Both/VirGL as experimental with a
  `Try anyway?` confirmation, explicit CLI choices proceed, failed X11 installs
  keep VNC available, and saved X11/Both configs are no longer clamped.

### Fixed

- The camera preload no longer swallows zero-timeout `poll()`/`ppoll()` calls
  on ordinary file descriptors. The shim returned "nothing ready" before
  polling real fds, so guest TUIs such as OpenCode rendered but ignored typed
  stdin. A zero timeout now performs one real poll and maps those events back.
- The CH343 bridge now programs the chip the way WCH's own driver does:
  `CMD_C1` (`0xA1`) sets 8N1 plus the `fct`/`dvs` divisor and enables the
  UART transceiver, and `CMD_C2` (`0xA4`) uses WCH's `0x20`/`0x40` DTR/RTS
  mask. Without `CMD_C1` every request was ACKed but the UART stayed silent,
  which looked like a board without auto-reset.
- The relay kept the remainder of a bulk OUT transfer that timed out. It
  used to drop it, so after one slow packet (esptool's sync) every later
  frame never reached the chip.
- A tool that a session shell spawns (`subprocess` closes every fd above 2,
  so Lazy-ESP32's `shell=True` esptool ran without the port) now reattaches
  through the pty path the bridge publishes; DTR/RTS reports fall back to an
  append-only line file when the control pipe is gone.
- The preload reports `tcsetattr` to the bridge before forwarding it (a
  FIFO the bridge selects on), so the CH343 changes rate when the client
  does instead of on the next poll. Bytes already read from USB are dropped
  at the switch.
- The USB tty bridge now drains bulk IN with a persistent async URB instead
  of timed synchronous reads. usbfs cancelled a timed-out bulk read and
  discarded the partial data, truncating the esptool stub's 4 KB flash
  frames (`Invalid head of packet`). Stub flash reads now verify from 256 B
  through 4 MB at 115200/460800/921600, and Lazy-ESP32's option 6 backup
  reads its 8 MB image without a `--no-stub` workaround.
- esptool 5.x opens the port with an exclusive `flock()`, and proot answers
  `EACCES` on the bridged pty, so Lazy-ESP32 (which ships esptool 5.7 in its
  venv) aborted with "Could not exclusively lock port". The preload now
  grants `flock`/`F_SETLK` on the bridged node; the real device is already
  owned by the bridge.
- A shell that outlived its bridge no longer advertises a phantom
  `/dev/ttyUSB0`: the shim checks that fd 9 is still open, and the preload
  stops mapping the node once the descriptor is closed. pyserial now
  reports "no port" instead of `EBADF` in a stale session.
- The pyserial shim is staged at `/usr/local/lib/lfa-usb/python` instead of
  `/tmp`: sessions use `--shared-tmp`, so a shim written into the rootfs
  `/tmp` was hidden and esptool fell back to the UART reset sequence.
- The pyserial shim no longer requires the `/dev/ttyUSB0` node to exist in
  the guest: Android's `/dev` is read-only, so the bridge may be unable to
  create it even though the preload maps the path. It now trusts the
  session's `LFA_USB_TTY` marker.
- The session preload only forwarded DTR/RTS for the descriptor it inherited.
  A client that opens `/dev/ttyUSB0` itself (esptool, pyserial) got a new
  descriptor, so its reset sequence vanished into the pty and only a manual
  BOOT+EN press could reach the chip. The ioctl interposer now also matches
  opened descriptors by resolving both the node and its pty target.
- A board that re-enumerates after a reset is classified from descriptors
  cached under its previous bus/device number (matched by VID:PID) instead of
  showing as an unknown device until the next `lfa usb scan`.
- `lfa usb tty` takes back a CDC interface from a bound kernel driver the
  same way Android's USB Host API does: `USBDEVFS_DISCONNECT` wrapped in
  `USBDEVFS_IOCTL`, then `USBDEVFS_CLAIMINTERFACE`, with the atomic
  `USBDEVFS_DISCONNECT_CLAIM` as a fallback. The driver is asked to bind again
  when the session ends. The bare `DISCONNECT` ioctl is not a usbfs request
  and answers `ENOTTY`, which is why the earlier attempt failed.
- The bridge and USB preloads compose. Both interpose `open()`, so the bridge
  shim now hands unknown paths to a weak `lfa_usb_open()` exported by the USB
  shim. Before this, a serial session with the bridge enabled reported
  `/dev/ttyUSB0: No such file or directory` from `stty`, `head`, and any other
  tool that used the shadowed symbol.
- Session auto honours the launcher's `-i/--instance` even when it differs
  from the saved `USB_INSTANCE`, and uses that instance's login user. Before,
  `lfa shell -i ubuntu` could wrap the serial session as the other instance's
  user and fail with "no user ... defined".
- A USB session hook never leaves the user without a shell. The launcher
  checks the live `termux-usb -l` list before using a cached device and
  starts the guest normally when nothing is attached; if `termux-usb` fails
  before the callback, it execs the original launcher too.
- The Android CI harness reaches its host forward proxy through
  `adb reverse tcp:8899 tcp:8899` and `http://127.0.0.1:8899` instead of the
  emulator's `10.0.2.2` alias. Hosted images that cannot route the user-mode
  network now fail with a clear proxy error instead of a 30-minute DNS wait.
  The apt profile also runs download methods as the app user, which is the
  only Android identity with socket access.
- The Android CI harness bootstraps Termux on Android 7/8 images. Those
  kernels only allow an AF_INET socket to a process in the `inet` group,
  and `run-as` drops supplementary groups, so every package install died
  with `socket (13: Permission denied)` on API 24/26. A small helper built
  with the runner's NDK re-enters the app uid from a root adbd with the
  group set restored.
- Proxy variables exported in Termux now reach the guest. Current
  proot-distro builds start sessions with a curated environment, so LFA
  passes `http_proxy`, `https_proxy`, `all_proxy` (and the uppercase forms)
  with `--env`. Guests behind a proxy can update packages again instead of
  silently ending up with empty apt indexes.
- The guest install probes the forwarded proxy once and drops it if it is
  unreachable. A dead forward proxy (for example an `adb reverse` that did
  not take effect on an emulator image) used to mask a working direct
  network and fail every apt call with `Connection failed [IP: ...]` and
  then `Unable to locate package`. A proxy that accepts the connection but
  cannot fetch (`408 Request Timeout`) is dropped after the first failed
  repository update and the update is retried direct.
- The Android CI disk cleanup keeps the NDK on API < 29 jobs. Those jobs
  compile the `lfa-appexec` helper that restores the `inet` group; deleting
  the NDK first made API 24/26 lose network under `run-as`.
- Installing over SSH no longer runs `pkg upgrade`. Upgrading openssh can
  restart sshd and drop the session halfway through the install, leaving a
  half-configured distro. `LFA_FORCE_TERMUX_UPGRADE=1` restores the old
  behavior.
- Bridge preparation no longer writes the login profile hook on an
  architecture with no preload shim, and removes a stale hook. A missing
  `.so` used to make every login print a dynamic-loader warning.
- The Android CI harness follows Termux:X11's renamed nightly APK
  (`termux-x11-default-release.apk`), so API 26+ scenarios install it
  again instead of failing on a 404.
- The Android CI harness extracts the Termux bootstrap on the runner and
  copies it in through `run-as`. Older emulator images (API 24 x86,
  API 26) fail the app's first-launch extraction and have no `unzip`
  applet in toybox, which used to leave those scenarios dead.
- The Android CI harness pushes its bootstrap script and runs it by path.
  Piping it to `bash -s` through `adb exec-out` gave bash a tty, so it
  opened an interactive prompt and every scenario stalled at 90 minutes.
- The Android CI harness requests software rendering (`NEED_VIRGL=0`),
  and CLI installs honor that value. Emulator GPUs cannot run VirGL's
  virpipe, so Xvnc aborted with `lost connection to rendering server`
  instead of starting the desktop.

## [2.0.0-alpha] - 2026-12-07

This is the first alpha of the 2.0 line. It is not the old `v2.0.0` tag from
July 2026; the suffix keeps the two apart. The stable release remains `v1.7.1`.

### Added

- Rolling releases. When CI passes on `main`, the workflow updates the `rolling`
  branch and publishes the `rolling-latest` pre-release with a source archive
  and SHA256 checksum. Merged features can be installed without waiting for a
  tag. Stable `vX.Y.Z` releases remain the pinned channel.
- GPU acceleration controls. `lfa gpu` manages VirGL, which lets the guest draw
  with the phone GPU. `status` reports the backend, `NEED_VIRGL`, the
  `virglrenderer-android` package, the `virgl_test_server_android` process,
  whether the desktop runs, the real guest renderer from `glxgears -info`
  (falling back to `glxinfo` or `eglinfo`), the codec video state, and a
  verdict. `on` enables VirGL and installs the server if it is missing, `off`
  forces llvmpipe, and `test` runs the same probe. Both `on` and `off` ask
  before restarting a running desktop; `--restart` and `--no-restart` skip the
  question for scripts. VirGL needs Termux:X11, and VNC stays on software
  rendering. It accelerates OpenGL and GLES drawing only; there is no usable
  Vulkan, OpenCL, or CUDA runtime. The Termux `virglrenderer-android` build
  includes Venus, which the experimental probe below exposes.
- Experimental Vulkan compute over Venus. `lfa gpu compute status` reports
  whether the phone GPU compute path looks available. `lfa gpu compute test`
  starts a separate Venus server on `/tmp/lfa-venus.sock`, compiles a small
  Vulkan compute program in the guest, dispatches a compute shader, verifies
  the result, and stops the server. `--install` adds `vulkan-tools` and
  `libvulkan-dev` in the guest. On the test phone the probe reported
  `Virtio-GPU Venus (Mali-G615 MC2)`, Vulkan 1.3.247, and
  `DRIVER_ID_MESA_VENUS`. Device enumeration works, but the stock Termux 1.3.0
  package is built without minigbm and udmabuf allocation, so the dispatch dies
  in `vkMapMemory` before it can verify a result. `status` gives that reason
  and `test` fails fast until the renderer is rebuilt with one of them enabled.
  Treat this as a research probe, not a stable compute runtime. Vulkan WSI,
  presentation, performance, and other devices are not guaranteed, and it is
  not CUDA or OpenCL.
- Hardware video decode. `lfa codec` installs a Termux MediaCodec daemon and a
  VA-API driver in the container, so mpv, VLC, and ffmpeg decode H.264, HEVC,
  VP9, and VP8 on the phone decoder instead of the CPU. `enable -i NAME`
  configures one instance and `enable --all` configures every installed
  instance. `disable`, `status`, `start`, `stop`, `doctor`, `test`, `play`,
  `env`, and `run` cover the rest. `status` says whether the bridge is enabled
  and working, and `status --probe` decodes a sample to confirm it. Frames still
  pass through the CPU and the bridge does not export dmabufs, so Chromium and
  Firefox keep using software decode. The daemon runs over a Unix socket in the
  shared `/tmp` and stops with `lfa stop`.
- Browser access to the desktop. `lfa web start` shares display `:1` with
  another device on the local network; `status`, `stop`, and `doctor` sit
  alongside it. The command prints one 8-character passcode of letters and
  digits, and every viewer who enters it gets mouse and keyboard control until
  the share stops. `--view-only`, `--size`, `--fps`, `--encoder`, `--http`,
  `--detach`, and `--transport` adjust the share. The default transport sends
  H.264 over a WebSocket and decodes it with WebCodecs in the browser, which
  works on Android; a browser without WebCodecs gets MJPEG instead. Phone and
  tablet viewers get a floating touch panel with a relative touchpad,
  tap-to-position, mouse buttons, hold-drag, scrolling, and an on-screen
  keyboard. The panel also offers Fit, Stretch, Fill, and 1:1 screen modes with
  zoom. `--transport webrtc` uses go2rtc v1.9.15, downloaded on first use after
  a SHA-256 check. Video uses `h264_mediacodec` when ffmpeg supports it and
  falls back to `libx264 -preset ultrafast -tune zerolatency`. The passcode
  stays in memory, and the Python server is the only LAN listener; it serves a
  self-signed HTTPS page by default.
- Separate Android and external storage policies. Guided setup offers Both,
  Android only, External only, or None instead of one storage switch.
  `lfa install` accepts `--android-storage on|off` and
  `--external-storage on|off`, plus `--no-android-storage` and
  `--no-external-storage`. `lfa storage android|external enable|disable|status`
  changes an existing instance without reinstalling, and `--all` applies the
  change to every instance; `on` and `off` remain aliases. Disabling either
  category starts the guest with proot-distro's `--isolated` mode and adds back
  only the enabled binds, so the disabled tree cannot be reached through
  `/storage`.
- Custom Linux userlands. Guided setup has option 9, and `lfa install` accepts
  `--iso PATH` and `--rootfs PATH`, so a rootfs tarball, an extracted
  directory, or a live ISO can run under proot next to the eight built-in
  distros. LFA checks the CPU architecture, extracts a live squashfs (or the
  ext4 inside Fedora's `squashfs.img`), reads `/etc/os-release`, and maps the
  image to a package-manager family so the normal desktop and software setup
  can run. Unknown families install terminal-only rather than calling a package
  manager that does not exist. The ISO is never booted, proot cannot emulate
  another CPU, and installer-only images still need a rootfs tarball.
- LFA notices reach Android. `ui_ok`, `ui_warn`, and `ui_err` post a
  `termux-notification` through Termux:API as well as printing the terminal
  line, so install, update, backup, restore, repair, import, and error notices
  appear on the phone. The cached release check does the same, and
  `lfa check-update` forces a fresh check. The comparison is version-aware, so a
  development build is not told to downgrade to an older release, and a failed
  refresh falls back to the last cached version. `LFA_NO_ANDROID_NOTIFY=1`
  keeps every notice in the terminal. Termux:API still needs the Android
  Notifications permission.
- Short commands and options. `lfa i`, `ls`, `sh`, `sw`, `as`, `upg`, `fx`,
  `doc`, `bk`, `rs`, `rm`, `cx`, `ai`, `diag`, `ver`, and `desktop` work
  alongside the long names, and `lfa usb` accepts `ls`, `l`, `rf`, `sc`, `w`,
  `en`, `dis`, `at`, `t`, `x`, `fl`, `bt`, and `blk`. Options have short forms
  too: `-D` desktop, `-u` user, `-H` hostname, `-t` timezone, `-s` software,
  `-r/-k/-f` for `switch`, `-x/-v/-r` for `start`, and `-j`, `-d`, `-b`, `-C`,
  `-n`, `-c`, `-v`, `-y`, `-f` on the USB commands. A short name exists only
  where it cannot be confused with another command in the same group. `status`,
  `stop`, `usb`, `storage`, and `android` stay spelled out, and every long form
  still works.
- `lfa usb storage` lists the storage cards Android mounts for apps
  (`/storage/<VOLUME-ID>`), with filesystem, size, free space, and a real
  read/write probe. LFA sessions bind the first card at `/media/<VOLUME-ID>`
  and the largest card at `/mnt/card`, avoiding the `/sdcard` and `/mnt/sdcard`
  destinations proot-distro already uses for internal storage. A card reader
  then behaves like a normal directory. Mounting the block device itself still
  needs root: Android's `usb-storage` driver owns the interface, and proot has
  no block layer.
- `lfa usb block` reports the card's real backing device
  (`/dev/block/vold/public:X,Y`), whether this app can open it, and whether a
  root shell is available. `lfa usb block write IMAGE [-v VOLUME]` plans a
  write and, with root and `--yes`, unmounts the card, writes the image with
  `dd`, and verifies it by reading the bytes back. Without root it refuses
  rather than simulating a block device, because a fake `/dev/sdb1` would let
  `dd` and Ventoy report success while writing to a file.
- `lfa usb bot` reaches the storage card's sectors with no block device and no
  root. It detaches Android's `usb-storage` driver from the `termux-usb`
  descriptor and speaks USB Mass Storage Bulk-Only Transport. `--probe` is
  read-only (INQUIRY, READ CAPACITY, and the sector 0 partition table);
  `--write IMAGE --yes` writes with `WRITE(10)`, flushes the cache, and reads
  the range back to verify it. The card leaves `/storage` while the driver is
  detached, and a ROM that refuses the detach returns a real errno instead of a
  simulated success.
- `lfa usb bot --export FILE` reads the card into a sparse image, and
  `--import FILE --yes` writes it back, rewriting only the 1 MiB chunks that
  differ and verifying those. Partitioning, `mkfs`, `dd`, and `fsck` then work
  on the card from inside a desktop session with the normal tools. A block
  device still cannot exist in the guest, so `losetup` and `mount -o loop`
  remain impossible.
- USB automatic mode. `lfa usb enable -i NAME` makes every later session that
  LFA starts (`lfa shell`, `lfa start --desktop`, the Terminal shortcut) open with the
  plugged-in device already available. The session runtime calls `lfa-usb-auto`, which
  takes the real descriptor from Termux:API, prepares the synthetic sysfs tree
  once per device, and re-runs the session command with `--bind` flags and the guest
  preload exported. There is no `lfa usb attach` step and no environment
  variables to set, and GUI programs inherit the same view. Sessions still
  start normally when nothing is plugged in, and `lfa usb disable` turns the
  mode off.
- `lfa appimage` (alias `lfa app`) adds AppImage support. `add` extracts an
  AppImage once into `~/.local/opt/appimages`, writes a launcher in
  `~/.local/bin`, and adds a desktop entry; `list`, `run`, and `remove` manage
  it. `lfa run FILE` runs an AppImage once without installing it.
- `lfa fix -i NAME` runs "Apply Latest Fixes" without the interactive manager,
  so upgrades over SSH or from a script are deterministic.
- `lfa storage status|fix|exec|open` handles Android shared storage. `fix` gives
  the desktop user gid 1023, recreates the Termux links, and adds a Thunar
  bookmark, a desktop shortcut, and a **Run in Linux** right-click action.
  `exec` runs a script from shared storage without needing `chmod`. `status`
  shows the permission, group, write access, and the chmod result.
- `lfa storage data status|list|pull` copies an app's `Android/data` and
  `Android/obb` folders through adb into shared storage. Android blocks both
  folders for apps, including Termux, so direct access is not possible without
  shell access.
- `lfa usb` exposes real USB devices through Termux:API. `status`, `list`, and
  `refresh` read `termux-usb -l`; `scan` requests Android permission and reads
  real descriptors; `enable` installs the guest helpers.
- `lfa usb attach` opens a guest session with a real `/dev/bus/usb/BBB/DDD` and
  a `/sys/bus/usb/devices` tree built from the device's descriptors.
  `lib/lfa-usb-node.c`, preloaded for the session, duplicates the usbfs
  descriptor that Termux:API opened, reports sysfs magic for libudev, and stubs
  the hotplug monitor, so unmodified `lsusb`, PyUSB, dfu-util, and other libusb
  tools work with real ioctls and transfers. The preload is built for the guest
  architecture with clang or cc and falls back to
  `lib/prebuilt/lfa-usb-node-<arch>.so` (aarch64 is bundled).
- `lfa usb tty` bridges the device's bulk endpoints to a pty and exposes
  `/dev/ttyUSB0` for serial tools. CDC-ACM, CP210x, and CH340 are supported.
  Baud changes and DTR/RTS are forwarded to the chip, so esptool's reset
  sequence works. `lfa usb flash` installs and runs `esptool` inside the
  distribution instead of delegating to nrflash.
- `lfa usb exec DEV -- CMD` still forwards the raw descriptor as
  `TERMUX_USB_FD` for guests where the preload cannot be built. proot still
  cannot create device nodes; the node is a preload over the real descriptor.
  See `docs/USB.md`.
- `lfa usb status` no longer asks you to install Termux:API when
  `pm list packages` cannot see other apps (Android 11 and newer). A working
  `termux-usb -l` counts as proof, and host mode is reported as "not advertised"
  rather than "no".
- USB commands fall back to the instance remembered by `lfa usb enable`, so
  `lfa usb scan` works with several distros installed. An unusable or missing
  instance is reported instead of exiting silently.
- `lfa usb attach`, `lfa usb tty`, and `lfa usb exec` keep the terminal. A
  zero-second timeout no longer wraps the session in GNU `timeout`, which put
  the guest shell in a background process group so reads stopped with SIGTTIN
  or failed with EIO.
- USB sessions show output live. `termux-usb` runs its callback inside
  `OUTPUT="$(...)"`, so the guest's stdout was captured and only printed when
  the session ended. The callback now points stdout at the terminal when stderr
  is still a tty. Redirecting both streams (`> log 2>&1`) still captures the
  session.
- USB enumeration works in real usbutils and libusb. libudev scans `/sys/bus`
  and `/sys/class` before `/sys/bus/usb/devices`, and Android's `/sys` is not
  readable for an app, so `udev_enumerate_scan_devices()` failed with `EACCES`
  and `lsusb` listed nothing even though the device tree was bound. The session
  now binds a small readable `/sys/bus` (containing our `usb/devices` tree) and
  an empty `/sys/class`, and the synthetic `subsystem` links are absolute so
  proot cannot resolve them out of `/sys`.
- USB tools can open the device from inside the session's login shell. bash
  marks the descriptors it inherited close-on-exec when it starts as an
  interactive login shell, so the shell kept the device fd while every child
  (`lsusb`, `python3`, `esptool`) got `EBADF`: `lsusb -v` printed
  `Couldn't open device` and kept going on sysfs descriptors alone. The preload
  now clears `FD_CLOEXEC` on `execve`, so the first child inherits a plain
  descriptor and the flag is never set again for the rest of the session.
- The inherited USB descriptor survives into child processes. Termux:API can
  hand it over with `FD_CLOEXEC`, so `lsusb`, `python3`, and `esptool` started
  without it (`os.dup(7)` returned `EBADF`, control transfers `ENOTTY`) while
  descriptors still came from sysfs. The generated session script now
  duplicates it onto a free fd with a plain redirection (`dup2()` clears the
  flag; bash's `{var}<&N` form allocates with `F_DUPFD_CLOEXEC` on some
  builds), rewrites `LFA_USB_MAP` to the new number, and prints whether children
  really inherited it. The login profile keeps `TERMUX_USB_FD` in a USB
  session.
- The guest login profile keeps the USB session's `LD_PRELOAD`. The "make env
  look normal" cleanup unset every `LD_PRELOAD`, including the usbfs shim a
  `bash -l` session needs, so libusb still failed with `-99`. It now removes
  only a Termux/bionic preload, recognized by the absence of `LFA_USB_MAP`.
- The usbfs preload is set inside the guest script. proot-distro v5 removes
  `LD_PRELOAD` from the environment it passes to proot, so libusb started
  without the udev stubs and failed with `unable to initialize libusb: -99`.
  The generated session scripts export it after proot has started.
- `/dev/bus/usb/BBB/DDD` is visible inside the guest. proot-distro binds the
  host `/dev` over the rootfs, which hid the placeholder node. The node is now
  also kept in a Termux-side shadow tree and bound over `/dev/bus/usb`, so
  `ls`, `stat()`, and tools that check the path before opening it work.
- Guest sessions export `APPIMAGE_EXTRACT_AND_RUN=1`, because proot does not
  expose `/dev/fuse` and an AppImage cannot self-mount. A direct
  `./Foo.AppImage`, a file-manager double-click, and a menu entry all work.
  Every distro gets the setting at install time, and `lfa appimage` adds it to
  existing instances on demand.
- New `lfa` command line: `install`, `list`, `status`, `start`, `shell`, `stop`,
  `switch`, `autostart`, `update`, `fix`, `doctor`, `backup`, `restore`,
  `remove`, `compat`, `android`, `appimage`, `run`, `diagnostics`, `notice`,
  `version`, and `help`. `-i` is shorthand for `--instance` everywhere the long
  form is accepted.
- A direct desktop shortcut started the desktop without the classic
  terminal/desktop menu. It was a script, not an alias, so it worked from
  widgets, SSH, and boot scripts. The full start menu stayed available
  through `lfa start`.
- `lfa switch x11|vnc|both` changes the backend in place. `--remove-old` removes
  the packages of the backend being left, and `--keep-packages` is the default.
  The new backend is installed before anything is removed.
- `lfa switch` keeps the shared Termux:X11 host package when another installed
  distro still uses it, and switches this instance anyway. `--force` removes
  the package and warns that the other distro's desktop will break. VNC removal
  also deletes the per-user `.vnc` and `.config/tigervnc` directories.
- Menu 14, Change Display Backend, wraps the same switch and removal logic.
- Interactive `lfa start` runs print a short change notice. Hide it with
  `lfa notice off`, `lfa start --no-notice`, or `LFA_NO_NOTICE=1`; restore it
  with `lfa notice on`. The preference is stored per user, not per distro.
- Android 5 and 6 refuse X11 and Both switches and installer requests with an
  explanation. If `--remove-old` was requested, the manager warns that deleting
  VNC would leave no desktop and prints the command that reinstalls VNC.
- Guided setup can install Termux:X11, VNC, or both. With both, `lfa start`
  asks which backend to use, remembers the last desktop choice, and
  `lfa stop` stops either or both.
- Apply Latest Fixes (menu 12) can add the missing backend to an existing
  single-backend install after confirmation.
- Termux:Boot can start either backend when both are installed. X11 autostart
  starts the server and desktop in the background; open the Termux:X11 app when
  you want to see it.
- `lfa compat` lists, explains, enables, and disables optional compatibility
  shims for `systemctl`, `loginctl`, `upower`, `snap`, `bwrap`, CPU Vulkan, and
  CPU OpenCL. Unsupported kernel features (Docker, Flatpak, TUN/TAP, CUDA,
  ROCm, KVM, modules) are reported honestly instead of faked.
- `lfa android` reports Termux:API state and provides a real bridge for
  battery, location, clipboard, and notifications. Data is written to
  `$PREFIX/tmp`, which the guest sees as `/tmp` under `--shared-tmp`.
- `lfa install --software` accepts a comma-separated app list for unattended
  installs.
- Android CI: a reusable emulator scenario plus PR smoke, weekly reduced, and
  manual sharded full matrices. The on-device harness covers real VNC RFB
  handshakes, framebuffer pixels, X11 `xdpyinfo`, backend switching, legacy
  refusal, shims, and software probes.
- New `docs/INCOMPATIBLE.md` and `docs/CI-ANDROID.md`.

### Changed

- `lfa` and its aliases run from a private copy under
  `$PREFIX/lib/linux-for-android`, so the command line keeps working after
  the cloned repository is moved or deleted. The copy is refreshed on install
  and on menu 12.
- The session runtime now rejects unknown options instead of silently
  starting a desktop. Explicit `-i` names are validated even when only one
  distro is installed, and non-interactive Both starts fail rather than
  guessing a backend.
- A backend switch no longer rewrites a Termux:Boot script that belongs to a
  different instance.
- Diagnostics bundles now include the `lfa` command and shared launcher
  helpers.

### Fixed

- Starting a desktop twice for the same instance left two session managers on
  display `:1`. They competed for the window manager, and the screen showed
  only the X root cross cursor. `lfa start` now refuses a second session,
  `--restart` replaces one, and `lfa stop` also stops the guest session
  process instead of only the X server.
- `xfce4-session` waits for `gpgconf` before launching `xfwm4`. Under proot,
  both `gpgconf --kill gpg-agent` and `gpgconf --launch gpg-agent` can block
  forever (the second because the daemonized agent keeps the pipe open), so
  the desktop stayed on the root cross cursor. The manager now disables
  GPG/SSH agent startup in the user's `xfce4-session` channel and keeps a
  scoped `gpgconf` guard as a fallback; outside a session the real `gpgconf`
  is untouched.
- `lfa stop` now recognises a desktop session by `/proc/<pid>/cwd`, so an
  orphaned `xfce4-session` whose proot wrapper died is stopped too. This was
  the remaining way to end up with two sessions and no window manager.
- Desktop sessions disable GNOME compatibility and XFCE session save/restore.
  There is no PAM conversation to unlock a keyring under proot, and restoring
  a stopped session kept relaunching the locked keyring prompt (and Remmina)
  on every login. The saved session is cleared during install/upgrade.
- Thunar marked every folder on Android shared storage with a false
  "unreadable" X. Android mounts the tree as `1023:1023` with mode `2770`,
  and the desktop user was outside group 1023. The user's primary group is
  now gid 1023, so the mode check passes. Reads and writes worked all along.
- `chmod` on `/storage/emulated/0` is documented as impossible. The FUSE
  mount fixes the mode and is `noexec`; `lfa storage exec` provides the
  working alternative.
- `lfa switch` stopped the running desktop and left the display empty. When a
  desktop was running, the switch now restarts it on the new backend;
  `--no-start` keeps it stopped.
- Sessions apply a cursor theme (`XCURSOR_THEME`, `xsettings`, and an
  `lfa-set-cursor` autostart helper), so a desktop that starts before its
  theme is available no longer stays on the root cross cursor.
- `lfa status` failed on a fresh install because its PID helper only existed
  in the shared helper library, not in the CLI's private runtime. The
  helper now lives in both. X11 is also reported only for the instance whose
  rootfs is actually running, instead of for every installed distro.
- `lfa start --vnc` printed "VNC server started" even when nothing was
  listening on 5901. It now verifies the port, prints the log path, and exits
  non-zero on failure. A VNC server owned by another instance is refused
  instead of being mistaken for this one.
- VNC and Termux:X11 both use display `:1`. A leftover server from the other
  backend made the guest attach to the wrong X server, so xfwm4 died with a
  GLX `BadValue` and the VNC desktop appeared without a window manager.
  `start` now frees `:1` from the other backend before starting.
- Some Android GPU drivers expose `virgl_test_server_android` but cannot
  create a GLX context. The desktop now detects the failure in the session
  log, switches that instance to llvmpipe, and restarts it once. The choice
  is stored as `NEED_VIRGL="0"` so later starts are reliable.
- Termux:API helpers can block forever when the app was killed or a
  permission prompt is waiting. `lfa android test`, `refresh`, and `pump`
  now apply short timeouts. `refresh` only probes location, clipboard, and
  Wi-Fi when the matching capability is enabled.
- `lfa compat status` printed `(target: rootfs)` instead of the instance
  name, and `lfa compat enable vulkan|opencl` marked the shim enabled even
  when no packages could be installed. The target label is fixed, Alpine's
  lavapipe packages are supported, and a failed install leaves the shim
  disabled.
- `lfa remove` could exit silently without deleting anything. The size
  preflight ran `du -sh` inside `set -e`/`pipefail`; Android's `du` can print
  a size and still exit non-zero when a few entries are unreadable, which
  aborted the function before the first prompt. The size is now best-effort.
- Android 7.0/7.1 (SDK 24/25) was treated as fully modern and offered
  Termux:X11, Both, and GNOME even though all three require Android 8 (SDK 26).
  The package/repo cutoff (`IS_LEGACY`, SDK < 24) and the X11 cutoff
  (`X11_SUPPORTED`, SDK >= 26) are now tracked separately. The installer,
  `lfa install`, `lfa switch`, `lfa autostart`, menu 14, quick setup, and
  `lfa start` all select or refuse VNC correctly on those devices.
- Android 5's toybox `df` ignores `-Pk` and prints human units. The disk
  preflight read `3.6G` as zero and refused every legacy install. It now
  falls back to `stat -f` and then to the human value.
- Legacy Alpine's TigerVNC has no `-kill`, and its Xvnc reparents to init and
  survives the proot wrapper, so `lfa stop` left the desktop running. It now
  stops the managed `:1` processes directly as a fallback.
- Menu 12 clamped `SERVER="both"` to VNC in memory on Android 5/6 but did not
  write it back, so the next `lfa start` offered the unsupported X11 choice
  again. The clamp is now persisted and the autostart backend is forced to VNC.
- `lfa stop` could leave the VNC proot wrapper behind. The keepalive used a
  shell loop around `sleep`, which defers SIGTERM; it is now a single
  `exec sleep`, with a SIGKILL fallback for a wedged wrapper.
- Menu 12 reported `tigervnc` missing on healthy installs. `vncserver` is an
  absolute symlink into `/etc/alternatives`, so checking it from the host
  followed the link into the host filesystem.

### Documentation

- Credited pdev-labs as the solo author and maintainer in the README,
  contributing guide, code of conduct, and new `AUTHORS.md`.
- Removed first-person plural wording from project documentation and code
  comments.
- Rewrote the Markdown documentation to remove AI-style prose patterns and
  decorative formatting.

## [1.7.1] - 2026-11-01

### Fixed

- VS Code did not open. Electron's setuid sandbox cannot work under proot, so
  `/usr/share/code/code` aborted in the zygote while the `code` CLI still
  returned 0. From the user's side nothing happened; from the shell nothing
  was printed. `/usr/local/bin/code` is now a wrapper that passes
  `--no-sandbox --disable-gpu`, and the desktop entries in
  `/usr/local/share/applications` point at it, so the menu works too.
  Applying `menu 12` or reinstalling fixes an existing distro.
- Chromium's proot-safe launcher is now written by the shared guest polish in
  `lib/real-feel.sh`, not only by menu 11. A fresh Chromium install gets
  `--no-sandbox --disable-dev-shm-usage` immediately.
- Antigravity's launcher is recreated during migration if `/opt` survived but
  `/usr/local/bin/antigravity` did not.

### Documentation

- New README section, "Software and app fixes": installing anything the
  optional selector skipped, per-distro package names, the extra steps for VS
  Code, Firefox, Chromium, and Antigravity, why an app "does not open", and
  screenshots of every application running on the phone.
- New `docs/TROUBLESHOOTING.md`: evidence collection, installation and apt
  repair, X11 and VNC, sandboxed apps, audio, storage, SSH, Android process
  limits, a recovery ladder, and an error-string index.
- Device screenshots no longer show notification-bar app icons or the status
  chip. The session itself is unchanged.

### Verified

- Every application in the install menu on the Vivo V2437: Python 3.12.3, Git
  2.43.0, Node 26.13.0/npm 11.20.0, curl 8.5.0, wget 1.21.4, neofetch 7.1.0,
  htop 3.3.0, VS Code 1.144.0, Firefox, Chromium, LibreOffice Writer 24.2,
  VLC, GIMP, and Antigravity IDE. All launch.

## [1.7.0] - 2026-10-31

Security and correctness pass over the whole installer, based on the audit in
[issues.md](issues.md). There were 54 review findings: 38 fixed, 11 partial,
and 5 deliberately deferred. See `tracker.md`.

### Security

- Install secrets are written to a mode-`0600` file that is deleted after use
  and on interrupt. They used to survive forever in shared `/tmp`.
- The `sudo` shim stores a salted SHA-256 hash instead of a base64 copy of the
  password, and is mode `0700`.
- VS Code's repository is only added after the Microsoft signing key's
  fingerprint (`BC528686B50D79E339D3721CEB3E94ADBE1229CF`) is verified.
- Antigravity download URLs from the scraped page are restricted to vendor
  hosts before anything is downloaded.
- The legacy `proot-distro` source tree is validated after download.
- `set -o pipefail` is enabled, so a failure inside a pipeline is no longer
  swallowed. This caught two real bugs in the dashboard. It also exposed the
  `proot-distro ... --help | grep -q` idiom: `grep -q` exits at the first
  match, the producer dies with SIGPIPE, and the pipeline reports failure.
  That made every fresh install on proot-distro v5 abort with "knows no
  'alpine' distribution". All capability probes now use a pipeline-free
  `lfa_match` helper, with a regression test that feeds 64 KiB or more of help
  text through the probe.

### Added

- `--help`, `--version`, `--list`, `--doctor`, `--yes`, and `--debug`
  command-line flags. `--help` and `--version` work outside Termux.
- A cached, non-blocking "newer release available" notice.
- Free-space preflight before an install: 900 MB for CLI, 2.5 GB for desktop,
  3.5 GB for GNOME. The installer refuses clearly instead of leaving a
  half-installed rootfs.
- `LFA_IMAGE_<DISTRO>` environment variables to pin rolling container images.
  The image reference used is recorded in the manager config.
- `CHANGELOG.md`, `SECURITY.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`,
  issue and pull-request templates, `.editorconfig`, and `.gitattributes`.
- GitHub Actions CI: `shellcheck -S warning`, `bash -n`, the full test suite,
  and the CLI surface.

### Fixed

- VNC refused to start after an X11 session with "display :1 is taken". Display
  `:1` is now released on stop, and only when no real X server holds it.
- PID files are verified against the process command line before signalling,
  so a recycled PID can no longer kill an unrelated process.
- `lfa stop` only stops the Termux:X11 instance for display `:1`, not every
  instance on the device.
- UTF-8 locale is set for XFCE, LXDE, and MATE too. GTK apps used to fail with
  "Non UTF-8 locale".
- `XDG_RUNTIME_DIR` is per distro, so two distros no longer share bus sockets.
- Menu 12 reports components a newer release needs, with the exact install
  command, instead of silently leaving a half-migrated distro.
- Uninstall removes the Termux-side leftovers: pidfiles, logs, runtime dirs,
  and the shortcut and boot script when the last distro is gone.
- Password prompts ask twice on a terminal. The default `root` password and
  the 8-character VNC password limit are called out at the point of choice.
- Unquoted `$PREFIX` in generated-launcher `sed` calls.
- The X11 backend installs `termux-x11` on demand and logs the attempt.

### Changed

- The desktop and display-server menus are a single implementation shared by
  guided setup and the install wizard.
- `--help` and `--version` answer before the device probe, so they print one
  line on any machine instead of a "could not read Android version" warning.
- `README.md` numbers are enforced by the test suite, which fails when the
  documented `PASS=` count goes stale.

## [1.6.1] - 2026-10-29

### Fixed

- GNOME (experimental) starts. A private system D-Bus is created so
  `gnome-shell` stops dying on `Gio.DBus.system`, and the session publishes a
  UTF-8 locale so GTK apps stop exiting with status 8.
- Stale `/tmp/.X11-unix/X1` and `.X1-lock` are released when no real X server
  holds display `:1`. This fixes VNC after X11 for every desktop.
- Switching an existing distro to Termux:X11 installs the X11 packages on
  demand instead of dead-ending.

## [1.6.0] - 2026-10-29

### Added

- GNOME Shell as an explicitly experimental and beta desktop. It is hidden on
  Android 5/6, Alpine, and Void, and gated by a full warning and a
  confirmation.

## [1.5.8] - 2026-10-29

### Fixed

- Doctor purges a broken `snapd` and pins it, so `apt` stops failing.
- `reboot`, `poweroff`, `halt`, and `shutdown` inside the guest give guidance
  instead of failing silently.

## [1.5.7] - 2026-10-28

### Fixed

- A stale `/tmp/.X11-unix/X1` is cleared when no `termux-x11 :1` is running.

## [1.5.6] - 2026-10-28

### Fixed

- Desktop launch reliability: `dbus-run-session` launchers, machine-id
  generation, and stale session cleanup.
- openSUSE `dbus-1-daemon`, Void fonts, TigerVNC 1.15 and later geometry,
  `Xvnc` fallback, and legacy Alpine pinned to 3.18 with a minimal XFCE set.
- First-login wallpaper race.

## Version order

Newest first. `v4.x` is older than `v1.5.x`; see the note at the top.

| Tag | Date |
|---|---|
| 2.0.0-alpha | 2026-12-07 (unreleased) |
| v1.7.1 | 2026-11-01 |
| v1.7.0 | 2026-10-31 |
| v1.6.1 | 2026-10-29 |
| v1.6.0 | 2026-10-29 |
| v1.5.8 | 2026-10-29 |
| v1.5.7 | 2026-10-28 |
| v1.5.6 | 2026-10-28 |
| v1.5.5 | 2026-10-27 |
| v1.5.0 | 2026-10-23 |
| v4.6.0 | 2026-07-29 (pre-renumbering) |
| v2.0.0 | 2026-07-29 (pre-renumbering) |
| v1.0.0 | 2026-07 (initial) |
