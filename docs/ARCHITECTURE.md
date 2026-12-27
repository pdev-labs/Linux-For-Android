# Architecture

This document explains how the installer is built and why. It should let you
change the design without reading the whole 3,000-line script first.

## The shape of the thing

```
Termux (Android app, one UID)
│
├── install_linux.sh          the manager: menus, install, repair, backup
│   ├── lib/real-feel.sh      writes the guest shell/desktop wrappers
│   ├── lib/wallpaper.sh      stages the distro wallpaper, first-login hook
│   ├── lib/uid0.c            tiny LD_PRELOAD shim so dpkg accepts uid 0
│   └── lib/dpkg-statoverride.sh  proot-safe statoverride replacement
│
├── $PREFIX/bin/start-linux   classic launcher (X11 or VNC, desktop or shell)
├── $PREFIX/bin/linux         desktop shortcut: start-linux --desktop
├── $PREFIX/bin/stop-linux    generated teardown
├── $PREFIX/bin/terminal-linux  shell only, no display/audio servers
├── $PREFIX/bin/lfa           unified command line (install/list/status/...)
├── $PREFIX/bin/switch-linux  alias for lfa switch
├── $PREFIX/bin/autostart-linux  alias for lfa autostart
├── $PREFIX/bin/lfa-lib.sh    shared layout/pid/display helpers
├── $PREFIX/lib/linux-for-android/  private runtime used by lfa
│   ├── install_linux.sh      copied manager (works after the repo moves)
│   ├── lib/                  guest helper scripts and C sources
│   ├── plugins/              legacy proot-distro plugins
│   └── assets/               wallpapers used by the runtime
│
└── proot-distro containers
    └── <name>/rootfs         the guest filesystem
        └── /etc/termux-linux-manager.conf   per-instance settings
```

There is no daemon and no state beyond those files. Everything is
regenerated from `install_linux.sh` on every install or repair, which is why
`menu 12 (Apply Latest Fixes)` can migrate an old distro: it rewrites the
generated files rather than patching them.

## Why the installer is one file

`proot-distro` runs on Android 5 devices with a minimal Termux userland. A
multi-file installer would need a stable path to its own resources before it
has installed anything, and `curl | bash` gives it no directory at all. The
single-file design keeps the script self-contained and lets `lib/` be optional
(the installer works, with degraded polish, if `lib/` is missing).

The cost is size. This is the main maintainability debt, tracked as issue #24.

## The install pipeline

```
guided setup ─┐
quick setup  ─┼─> install_linux()
saved config ─┘        │
                       ├─ 1. resolve distro, legacy mapping, disk space
                       ├─ 2. proot-distro install  (OCI image or plugin)
                       ├─ 3. build $PREFIX/tmp/gui_setup_<pid>.sh  (0600)
                       ├─ 4. proot-distro login ... bash /tmp/gui_setup_<pid>.sh
                       ├─ 5. delete the setup script
                       ├─ 6. write launchers + wallpaper + extras
                       └─ 7. verify core components, then "Installation complete"
```

A custom source replaces step 2. Guided setup unpacks the chosen ISO, tarball,
or directory into a private staging tree before the desktop/software menus so
it can read `/etc/os-release` and pick the package-manager family. The stage
is moved into the proot-distro container layout once the instance name is
known; `install_linux()` reuses it instead of unpacking twice. If the family is
unknown, the desktop/software menus and the guest setup script are skipped and
the instance is terminal-only. The EXIT trap removes a stage that never
reaches an installed instance.

Step 3 is the unusual one. Instead of a long chain of `proot-distro login
... -- cmd` calls (each paying proot startup and losing environment), the
installer writes one guest bash script and runs it once. It is fast and can
resume after an interrupted step, but it needs four levels of quoting
(issue #26). Two rules keep it safe:

- the file is created `0600` before the first byte is written,
- it is deleted after the run and on interrupt via `trap`.

## Display model

`lib/lfa-slots.sh` gives every installed instance a stable numeric instance
slot in `$PREFIX/var/lib/lfa/instances/<instance>.env`, allocated under an
atomic `mkdir` lock. Slot `N` owns display `:N`, VNC port `5900+N`,
PulseAudio TCP port `4712+N`, guest SSH port `2200+N`, a per-instance Pulse
runtime directory and the guest `XDG_RUNTIME_DIR`. Slot 1 keeps the historical
`:1`, `5901`, `4713` and `2201`, so a single instance behaves as before; two
instances can start without colliding over a display or port.

A dead server can still poison the next start, so `lfa_clear_stale_display N`
releases `/tmp/.X11-unix/XN` and `/tmp/.XN-lock` only when no process whose
argv[0] is a real X server holds display `:N`. `lfa_free_display_for` stops
only the other backend on that same slot display. `pgrep -f` alone is not
enough: the launcher's own command line contains the string `Xvnc`.

```
X11:  termux-x11 :N ──socket──> proot-distro login --user <u> -- dbus-run-session -- <session>
VNC:  Xvnc :N (inside proot, exec sleep keepalive) ──> <session>
```

The opt-in guest sshd is part of the same module. `lfa ssh enable` installs
`openssh-server` in the instance if needed, keeps host keys and `sshd_config`
under `$PREFIX/var/lib/lfa/instances/<instance>.ssh/` (mode 0700/0600), binds
that directory at `/tmp/lfa-ssh` only while sshd runs, and listens on the
instance slot SSH port, `127.0.0.1` by default or `0.0.0.0` only with `--lan`.
Termux's own sshd on `8022` is untouched. `start-linux` starts it only when
enabled and `stop-linux` stops only that instance's wrapper and sshd.

`lib/lfa-headless.sh` is a separate lifecycle layer on top of the same slot
and guest-SSH helpers. `lfa headless start` runs a detached `proot-distro
login` with no display, VNC or PulseAudio argument, records the wrapper PID
plus its `/proc` start time under `$PREFIX/var/lib/lfa/headless/<instance>/`,
and optionally starts that slot's guest sshd. Its boot hook is a standalone
`~/.termux/boot/lfa-headless-<instance>.sh`, so it does not share or rewrite
the desktop boot script. `stop` signals only the recorded wrapper and guest
sshd; uninstall removes the same state.

`lib/lfa-memguard.sh` is a single global sampler rather than a per-instance
session: it reads `/proc/meminfo`, resolves percentage thresholds from
`MemTotal`, writes a latest snapshot plus transition log under
`$PREFIX/var/lib/lfa/memguard/`, and keeps its monitor PID with a `/proc`
start time. Its only optional action beyond notifications is
`--action stop-headless`, which calls the headless stop helper for LFA
headless servers only; it never signals desktop/shell processes or changes
Android LMK configuration.

`lib/lfa-bundle.sh` handles portable archives. `create` stages
`manifest.json`, a gzipped rootfs tar and an optional LFA preferences tar
(`display/<instance>.conf` plus headless config with `AUTOSTART=0`), hashes
the inner archives, and writes the outer `.lfa-bundle.tar.gz` atomically with
mode 0600. `verify` allowlists outer members, checks SHA-256 by streaming the
inner archives, and validates inner tar paths; `restore` repeats verification
before extracting into `$PREFIX/var/lib/proot-distro/containers/<name>/rootfs`,
uses an old-container move-aside/rollback path for `--force`, and copies host
preferences only under the target name. Slots and live SSH/boot/PID state are
deliberately not part of the bundle.

`lib/lfa-snapshots.sh` implements local snapshots and portable migration.
Both use `lfa-snapshot-v1` archives (`manifest.json`,
`rootfs.tar.gz`/`rootfs.tar.zst` and `lfa-config.tar.gz`) with SHA-256
checksums, validated outer member lists and safe inner tar paths. Snapshots
live under `$PREFIX/var/lib/lfa/snapshots/<instance>/` (0700 directories,
0600 files); migration archives default to
`~/<instance>.lfa-migrate.tar.gz`. Creation records the rootfs disk usage in
the manifest, checks free space on the temp and output filesystems, excludes
volatile `/proc`, `/sys`, `/dev`, `/run`, `/tmp` contents plus package
caches/lists and logs/caches, and captures host display/headless preferences
with `AUTOSTART=0` while omitting slots, boot hooks and PID/log state. Busy
instances (headless server, guest sshd or proot/desktop session) are refused.
Restoring or replacing an existing rootfs first writes a `pre-restore-...`
snapshot (skippable with `--no-pre-restore`), checks target free space, and
uses move-aside extraction with rollback on failure. Migration `import`
applies the same safety to a target name and removes old target slot/headless
state after a successful replacement.

`lib/lfa-serve.sh` is the phone-as-server orchestration layer. It adds no
daemon or parallel configuration: `serve start` saves SSH/LAN/root/user/
command choices into the headless config, ensures the slot guest-SSH config
(loopback unless `--lan`), starts the headless keepalive, and optionally
records a `serve:<instance>` wake-lock holder. `serve ssh` and `serve web`
wrap the slot guest-sshd and web-share helpers; `serve pair` reads the guest
host key with `ssh-keygen -lf` and renders only the SSH command as a QR with
`qrencode`; `serve wake` stores holders in
`$PREFIX/var/lib/lfa/serve/wake.holders` (0700 directory, 0600 file) and
calls `termux-wake-lock`/`termux-wake-unlock` only on first/last holder
changes; `status` reports headless/SSH/web/wake/autostart/LAN exposure plus
read-only `termux-battery-status` hints. `serve enable` reuses the headless
Termux:Boot hook `~/.termux/boot/lfa-headless-<instance>.sh`, and
`stop`/`disable` delegate stopping and cleanup to the existing modules while
never touching Termux's sshd on `8022`.

`lib/lfa-recipes.sh` implements declarative `lfa-recipe-v1` environments.
The parser reads `KEY=VALUE` lines (comments, metadata, per-package-manager
package lists, repeated `ENV` and `HOOK` lines), validates names/tokens and
never sources or evaluates recipe text. Built-ins are embedded in the
module; local files are explicit inputs whose hooks are skipped unless
`--allow-hooks`. `apply` detects the instance package manager, deduplicates
packages, stages one mode-0700 guest script under
`$PREFIX/tmp/lfa-recipe-<name>.sh`, runs it via `proot-distro login
--shared-tmp`, atomically writes the mode-0644 rootfs profile
`/etc/profile.d/lfa-recipe-<name>.sh` (changed/unchanged/skipped), and wraps
hooks with guest marker files under `/var/lib/lfa/recipes/<name>/` so each
hook runs once. `--dry-run` reports the plan without writing or calling the
guest; `export` reads `/etc/os-release`, the manager config and dpkg
installed status (apt only) and emits a mode-0600 recipe (refusing overwrite
without `--force`). Metadata fields such as desktop/services/ports are not
applied.

`lib/lfa-doctor.sh` implements host-side self-healing diagnostics. It reads
rootfs configuration, dpkg `status`/`statoverride`, home ownership, host
display locks and `df` output without starting proot, producing ten checks
(`dpkg_state`, `half_configured`, `statoverride_shim`, `snap_leftovers`,
`dbus`, `stale_x_lock`, `home_ownership`, `desktop_missing`, `disk_space`,
`apt_sources`). `--fix` applies safe host actions (shim copy, dead X
lock/socket removal, EOL source rewrite, home chown) and, if needed, stages
`$PREFIX/tmp/lfa-doctor-fix.sh` (mode 0700) and runs one guest repair script
through `proot-distro login --shared-tmp`; destructive snapd purge/removal
requires `--yes`. `--dry-run` plans repairs without mutation, `--json` keeps
stdout one JSON object, and the exit status is `0` with no remaining
warnings/errors, `1` with remaining issues and `2` on usage errors.

`lib/lfa-shield.sh` implements guest-only path locks. Each instance keeps a
small mode-0600 policy file at `$PREFIX/var/lib/lfa/shield/<instance>.conf`
(`FORMAT=lfa-shield-v1`, `ENABLED=0|1`, repeated `PATH=` lines) parsed line
by line as data; it is never sourced or evaluated. At launch time
`pd_login_flags` and the generated `start-linux`/`terminal-linux` wrappers
call `lfa_shield_flags`, which maps each stored guest path through the known
rootfs, `$PREFIX`, `$HOME`, `/tmp` and shared-storage bind aliases and appends
proot `-b` flags after the storage binds. Each flag overlays a host mask file
the Termux app cannot read/write/execute (`/data/system/packages.xml` with
fallbacks, or a mode-000 file under the shield state directory) on top of
every alias; paths containing spaces or `:` use safe bind-destination
symlinks under `<rootfs>/var/lib/lfa/shield/<instance>/` that proot
dereferences. The target is never moved, copied, modified or deleted.
`status`/`list` are read-only and `--json` is machine-readable; `--dry-run`
plans without writing; `--force` allows hard-linked files with a warning.
Nested paths are consolidated, reserved system paths and symlink escapes are
refused, and `lfa remove` deletes the instance's policy file. Changes apply to
new sessions only, and direct `proot-distro login` outside LFA receives no
flags.

`lib/lfa-features.sh` implements the read-only feature center. Its catalog
groups services/switches, per-instance features and tools/operations; state
evaluators read the owning modules' local files without starting a daemon,
opening a network connection, logging into a guest or running proot. The
interactive TUI uses ANSI screen control and raw `read` keys, confirms the
exact canonical `lfa ...` command before running it through `lfa` with an
argv array (no eval), and a cleanup trap restores saved stty settings, the
cursor and the alternate screen on normal exit, Ctrl-C and signals;
`--plain`/`--json` are ANSI-free script outputs, and there is no bulk toggle
or duplicate feature state.

`lib/lfa-microphone.sh` is the Android microphone bridge. The live path
runs `scrcpy --no-video --audio-source=mic --no-playback --require-audio`
over a paired adb serial, records Matroska audio to a FIFO under
`$PREFIX/tmp/lfa-microphone`, decodes it with `ffmpeg` to raw `s16le` PCM and
loads PulseAudio `module-pipe-source` as source `lfa_microphone` on the
default or selected instance slot server. The runner records its PID/start
time and process-group marker; `stop` kills only that group, unloads the
recorded module ID and restores the saved default source. `record` prefers
the live scrcpy capture and falls back to Termux:API
`termux-microphone-record` plus `ffmpeg` when adb/scrcpy is unavailable.
Runtime files (FIFOs, state mode 0600, logs, PID, runner) stay in the 0700
temp directory shared into guests as `/tmp/lfa-microphone`.

`lib/lfa-audio.sh` implements low-latency Android audio output. It validates
the target PulseAudio server (default or an instance slot), loads a dedicated
`lfa_lowlat` sink with `module-aaudio-sink sink_name=... latency=... rate=...
pm=...` and falls back to `module-sles-sink` with `latency=... rate=...` when
AAudio is missing or fails, switches the server's default sink, and saves the
previous default in runtime state under `$PREFIX/tmp/lfa-audio` (mode 0600,
directory 0700). Persistent preferences live under
`$PREFIX/var/lib/lfa/audio` and are re-applied by the slot PulseAudio start
hook; `disable` unloads only the recorded module and restores the default
sink. `benchmark` loads a temporary uniquely named sink, plays silent PCM
via `paplay`, reads the configured fixed latency from `pactl list sinks`, and
unloads it without changing the default sink.

`lib/lfa-distcc.sh` manages distributed C/C++ builds. It saves one cluster
configuration under `$PREFIX/var/lib/lfa/distcc/config.conf` (mode 0600 in a
0700 directory) with the port, jobs, compiler, fallback flag, listen address,
allowlist and peer list. The local worker runs
`distccd --daemon --no-detach --log-stderr --listen ADDR --port PORT --jobs N
--allow CIDR...`; before starting it ensures the distccd masquerade
allowlist has `$PREFIX/lib/distcc/<compiler>` symlinked to the resolved
configured compiler (no insecure TCP mode). Without `--lan` it binds
`127.0.0.1` and allows only loopback, while `--lan`
opts in to a LAN bind with a private default allowlist. Guest workers run the
same command through `proot-distro login`; workers start in their own session
with `setsid` when available and stop terminates every process in that session
(so guest `proot`/`distccd` children do not linger). PID plus `/proc` start
time and logs live under `$PREFIX/tmp/lfa-distcc` (0700 directory, 0600 files).
Manual
peers use `HOST[:PORT]`; `discover` scans only private IPv4 `/24`-`/30`
ranges with at most 16 concurrent `nc`/`/dev/tcp` probes and `--add` appends
responders. `env` exports `DISTCC_HOSTS` (local worker plus peers),
`DISTCC_FALLBACK` (default 1) and `CC="distcc CMD"`, and `doctor`
checks `distcc`, `distccd` and compiler versions/targets locally and in an
optional guest, safe binding and peer reachability. `enable` restarts a live
managed worker and restores the previous configuration if that fails; no
package is installed automatically.

`lib/lfa-tailscale.sh` is a temporary userspace spike, not an installed
service. All binaries, downloads, `HOME`/XDG dirs, `TMPDIR`, state, socket,
logs, PID and `spike-report.json` live under `$PREFIX/tmp/lfa-tailscale-test`
(override `LFA_TAILSCALE_ROOT`). `spike` downloads the Termux/Android build's
`tailscale-<asset>` and `tailscaled-<asset>` release files plus
`SHA256SUMS`, verifies both SHA-256 entries, stages them in the temp root,
and runs `tailscaled --tun=userspace-networking` with isolated environment
variables against the temp state/socket. It checks the local CLI API and
`tailscale serve --help` / `serve status`, records the report, and stops the
test daemon. The Android build is required because official static Linux
binaries call `faccessat2` from Go's `os/exec.LookPath` and hit Android's
seccomp `SIGSYS`. `start` only proceeds after `ready: true`; `login` and
`serve` are passthroughs to the temp CLI with the same isolated environment,
keeping the temporary boundary and avoiding `/dev/net/tun`.

The VNC server runs inside the proot session, which is why the launcher keeps an
`exec sleep 2147483647` alive: `proot --kill-on-exit` would otherwise reap
the server when the login command returns. `exec` matters for shutdown: a
shell loop defers SIGTERM until its current `sleep` returns, so `stop-linux`
could leave the proot wrapper behind. The single sleep process dies at once.

`lfa wayland` adds a third session on the same display. It starts Sway with
`WLR_BACKENDS=x11` inside Termux:X11, so the compositor is a client of the X
server. Hyprland runs as a client of a small Sway host when a writable DRM
render node exists. The session has its own pidfile and log, and it refuses to
start while an X11 or VNC desktop is up.

An install can carry both back ends. `SERVER="both"` installs both package
sets, and `start-linux` resolves the choice to `x11` or `vnc` before starting.
Only one runs at a time because they share `:1` and port `5901`. The last
desktop choice is stored per instance under
`~/.config/linux-for-android/last-server-<instance>`. Terminal-only sessions
do not update it. `stop-linux` handles both values, so a both install can stop
whichever server is running without leaving the other behind.

`lfa switch` changes `SERVER` in the guest config, installs the backend being
entered first, and only then removes the backend being left when
`--remove-old` is given. Termux:X11 is a host package shared by every distro,
so removal scans the other installed configs first; `--force` overrides that
guard. VNC removal runs the guest package manager and deletes the per-user
`.vnc` and `.config/tigervnc` directories.

The generated launchers are deliberately small and self-contained. They read
`lfa-lib.sh` when present and fall back to inline helpers, so a damaged or
partially upgraded install still starts. `lfa` is different: it uses the
private runtime copy under `$PREFIX/lib/linux-for-android`, which is refreshed
on every install and on menu 12. That copy is what lets the command line keep
working after the repository is moved, renamed, or deleted.

Preferences that are not tied to one distro live in
`~/.config/linux-for-android/preferences.conf`. The key there is
`START_NOTICE`, written by `lfa notice on|off`. The notice is printed to
stderr by the classic `start-linux` path only; `linux`, non-interactive runs,
and Termux:Boot are silent. The Wayland compositor choice lives next to it in
`wayland.conf`.

### Display profiles

`lfa display` stores per-instance choices in
`~/.config/linux-for-android/display/<instance>.conf` and sends a small
`lib/lfa-display-guest.sh` helper into the guest through shared `/tmp`. The
helper reads `xdpyinfo`/`xrandr` geometry on the instance slot display, resolves `auto` to
`phone` or `desktop`, and writes user configuration only: a marked block in
`~/.Xresources` (`Xft.dpi`, `Xcursor.size`), XFCE keys through
`xfconf-query` (xsettings DPI/cursor/fonts/theme, xfwm4 title font/theme,
all `xfce4-panel` size/icon-size properties), or LXQt panel/font files and
`environment.d` variables when LXQt is present. `xrdb -merge` applies the
Xresources block to a live session.

Auto mode starts a detached guest watcher (`display-guest.sh watch`) when
the instance slot display is live; it polls geometry every two seconds and re-applies when
the X screen changes. Manual profiles stop the watcher, and `start-linux`
re-applies the stored profile after the display starts. This is userspace
desktop configuration, not a display-server integration: it cannot make DeX
or Android resize Termux:X11, so a fixed X screen is handled manually. See
[DISPLAY.md](DISPLAY.md).

### Scratch sessions

`lib/lfa-scratch.sh` is sourced by `lfa`, `start-linux`, and `stop-linux`.
Each session has a manifest under `$PREFIX/tmp/lfa-scratch/sessions/<id>.conf`
and a tree either under `$PREFIX/tmp/lfa-scratch/trees/<id>` (home mode) or as
a temporary proot-distro container `containers/lfa-scratch-<id>` (system
mode). Preparation records the guest home from `/etc/passwd`, checks `du`
against `df -Pk` plus a margin, copies the home or rootfs, and returns the
proot-distro login target and argument array. `start-linux` skips normal storage
binds when scratch is active, adds `--isolated` (plus `--bind temp-home:home`
for home mode), and routes all logins through the scratch container. Terminal
sessions rely on an `EXIT/INT/TERM/HUP` trap; desktop sessions hand ownership
to a detached monitor process that waits for the session PID and removes the
tree. `stop-linux` calls `lfa_scratch_stop_instance`, which kills scratch
processes by PID/cwd and removes the tree. Stale trees are swept on the next
scratch start; `--keep` marks a tree to survive until `lfa scratch clean`.
Fast mode (`--fast`) uses the native `lfa-scratch-clone` helper to create a
second container tree with hardlinked regular files and fresh
directories/symlinks/placeholders,
then installs the prebuilt glibc preload at
`rootfs/usr/local/lib/liblfa-copyup.so` and appends it to the clone's
`/etc/ld.so.preload` (existing entries kept; original files untouched). The
shim intercepts modifying libc calls (open flags, stdio writes, truncate,
metadata, xattrs, link), and for a regular file with `st_nlink > 1` copies it
to a new inode in the same clone directory and atomically renames it over the
clone path before the call; descriptor metadata ops also swap the caller's fd
with `dup3`. Copy-up failure fails the operation. It is interposition, not a
filesystem: static binaries, direct syscalls/io_uring, `AT_SECURE` loaders,
and inherited fds can bypass it, and xattrs/ACLs are not copied. Fast clone
creation checks only the space margin because hardlinks take no data blocks.
See [SCRATCH.md](SCRATCH.md).

## Android version cutoffs

Two cutoffs are tracked separately because they moved at different times:

| Name | Value | Controls |
|---|---|---|
| `IS_LEGACY` | SDK < 24 | archived Termux repos, proot-distro v4.2.0 source install, Alpine/Debian bullseye recommendations |
| `X11_SUPPORTED` | SDK >= 26 (or SDK 0 for non-Android shells) | Termux:X11, Both, GNOME, VirGL expectations |

Android 7.0/7.1 (SDK 24/25) has modern Termux packages but no supported
Termux:X11. On Android < 8, installer defaults, `lfa install`, `lfa switch`,
`lfa autostart`, menu 14, quick setup, and the generated `start-linux` all
consult `X11_SUPPORTED`: they warn once with recommendations and pick VNC and
software rendering by default, while explicit experimental choices proceed
(interactive setup confirms first) and keep VNC as a fallback. GNOME stays
unavailable below SDK 26.

## Compatibility and Android bridge layers

```
lfa compat                          lfa android
  systemctl -> LFA supervisor          termux-battery-status
  loginctl  -> CLI answers             termux-location
  upower    -> /tmp battery data       termux-clipboard-get
  snap      -> apt/tarball mapping     termux-notification
  bwrap     -> unsandboxed fallback    termux-wifi-connectioninfo
  vulkan    -> lavapipe (CPU)                 │
  opencl    -> POCL (CPU)                     ▼
        │                            $PREFIX/tmp/lfa-android-*
        ▼                                     │
  guest /usr/local/bin shims  <───────────────┘
```

They are separate commands on purpose. `lfa compat` changes Linux-side
expectations and may lie about a service; `lfa android` exposes real Android
data and never claims to be a kernel device. The guest sees bridge files as
`/tmp/...` because proot runs with `--shared-tmp`.

LFA's own notices (`ui_ok`, `ui_warn`, `ui_err`, and the release check) call
`termux-notification` directly, so success, warning, error, and update
messages reach Android even when no guest session is running. The guest
bridge queues notifications for `lfa android pump` instead.

Neither layer may fake a kernel facility. Docker/Podman daemons, Flatpak,
TUN/TAP, iptables, CUDA, ROCm, KVM, and modules are listed as unsupported by
`lfa compat list` and explained by `lfa compat explain`. A separate optional
layer, `lfa containers`, configures userspace OCI runtimes (Podman with vfs
storage and crun cgroups disabled, or udocker with proot-safe environment); it
provides no daemon, namespaces, or isolation. See [CONTAINERS.md](CONTAINERS.md).

## adb control layer

`lfa adb` does not add a kernel feature. It runs one adb server in Termux
and pairs it with the phone's own Wireless debugging (Android 11+), or
connects to the `127.0.0.1:5555` port opened once by `adb tcpip` on older
releases. The saved state is `~/.config/lfa/adb.conf`; the pairing code is
never stored.

The server has two interchangeable engines on the same port. `stock` is the
`android-tools` adb. `termux-adb` is a drop-in build that also enumerates USB
devices through `termux-usb`, because an app cannot open `/dev/bus/usb`
directly. `lfa adb otg on` switches to it and persists `ADB_OTG_AUTO=1`;
`otg off` returns to stock. LFA probes `host:version` before switching, never
kills a non-adb listener, rolls back to stock if the USB engine fails, and
moves its own server with `lfa adb port` when 5037 is busy.

The guest is optional and is only a client:

```
Termux                         Linux guest
lfa adb pair/connect           lfa adb guest on
  └─ adb server :5037  <────── ADB_SERVER_SOCKET=tcp:127.0.0.1:<port>
       ├─ Wireless debugging        └─ distro adb (uid 2000 shell)
       └─ USB via termux-usb
```

The guest hook is `/etc/profile.d/zzz-lfa-adb.sh` plus a guarded block in the
user's `~/.bashrc`. `lfa adb guest off` removes both; `--purge` asks before
removing the package. The guest client must report 1.0.41 to match the server's
protocol version; an older client kills a newer server, so it is refused by
default. `lfa adb` does not touch `fastboot`, Gradle, the Studio debugger,
Layout Inspector, or the profiler.

### USB bridge

```
Termux:API app ── Binder ──> UsbManager ──> /dev/bus/usb/BBB/DDD
      │                                           (Android-owned)
      ▼
termux-usb -l ────────────────> $PREFIX/tmp/lfa-usb/devices.tsv
      │                                   │
      │                                   ▼  guest /tmp/lfa-usb
      │                            lsusb / lfa-usb (shims)
      ▼
termux-usb -E -e lfa-usb-callback DEV
      │  TERMUX_USB_FD = real descriptor
      ▼
descriptor pass: lib/usb-desc.py --sysfs -> $PREFIX/tmp/lfa-usb/session-sys
      │
      ▼
proot-distro login --bind sys:/sys/bus/usb/devices -- CMD
      │  LFA_USB_MAP=BBB/DDD=<fd>, LD_PRELOAD=liblfa-usb-node.so
      ▼
guest CMD: open("/dev/bus/usb/BBB/DDD") -> dup(real fd)
           ioctl/read/write -> the real device
```

`lfa usb refresh` is the only writer of the shared view. It enumerates with
`termux-usb -l`, enriches from host sysfs when Android allows it, and publishes
`devices.tsv` plus a small sysfs-shaped tree under `sys/`. `lfa usb scan`
requests permission for each device and runs `lib/usb-desc.py` in the guest
with the inherited descriptor; that script reads the device, string, and
configuration descriptors with raw ioctls, so it needs no libusb.

The descriptor is owned by Android and handed to one process at a time by
`termux-usb`. proot does not virtualise file descriptors, so the number is
valid inside the guest. `lfa usb attach` uses that to build a real port:

- `lib/usb-desc.py --sysfs` writes a sysfs-shaped directory from the real
  descriptors (device, configuration, interfaces, endpoints).
- `proot-distro login --bind` mounts it at `/sys/bus/usb/devices`.
- `lib/lfa-usb-node.c`, built for the guest architecture and preloaded as
  `liblfa-usb-node.so`, duplicates the inherited descriptor on `open()` of
  the node path, reports `SYSFS_MAGIC` for `statfs()` on `/sys` (libudev
  rejects syspaths elsewhere), and replaces the udev hotplug monitor with an
  idle pipe (Android has no udev daemon).

The node name is virtual. The descriptor, and every `ioctl`, `read` and
`write` on it, are real. A plain regular-file placeholder would
open successfully and then fail every `USBDEVFS_*` request, which is why LFA
does not use one. `lfa usb tty` builds on the same descriptor: it claims the
bulk interface and bridges it to a pty, with baud and DTR/RTS forwarded, so
serial tools see `/dev/ttyUSB0`. `lfa usb exec` remains the raw-descriptor
route for guests where the preload cannot be built.

### Camera bridge

```
Android Camera2 ── framework ──> scrcpy --video-source=camera
      │                               │  --record=FIFO (Matroska)
      │                               ▼
      │                        ffmpeg (decode, scale, yuv420p)
      │                               │  rawvideo on stdout
      │                               ▼
      │                        lfa-camera-pump
      │                               │  shared-memory slots
      │                               ▼
      │                     /tmp/lfa-camera/v4l2.shm ring
      │                               │
      ▼                               ▼
Termux:API stills/torch      liblfa-camera-v4l2.so (role=capture)
                                      │
                                      ▼
                         guest app: /dev/video0 + sysfs
```

The live path uses `scrcpy --video-source=camera` over the same local adb
connection as `lfa adb`. Termux's scrcpy has no `--v4l2-sink`, so it records
Matroska into a FIFO; `ffmpeg` decodes that to the requested raw YUV420P size,
and `lfa-camera-pump` copies each frame into a slot in a shared-memory ring
under `$PREFIX/tmp/lfa-camera`, which guests see as `/tmp/lfa-camera`. (The
shim also still implements a V4L2 sink role for scrcpy builds that include
`--v4l2-sink`; it intercepts `open()` and `write()` in the same ring.) The capture role is loaded into guest processes by
`/etc/ld.so.preload`; it serves `open`, the common V4L2 ioctls, MMAP buffers,
`poll`, `read`, and a fake `/sys/class/video4linux/video0` view. YUV420P
source frames are converted to YUYV, UYVY, NV12, YUV420, RGB24, or BGR24 on
demand.

This is interposition, not a kernel driver. The guest sees a character device
for `stat`, but no real node exists. Static binaries and programs that ignore
`ld.so.preload` cannot use it; there is no raw sensor control, and Android
still owns camera arbitration. `lfa camera info`, `photo`, and `torch` remain
direct Termux:API operations for stills and the LED. See
[docs/CAMERA.md](CAMERA.md).

## Storage model

Android shared storage is at `/storage/emulated/0`. proot binds it at the
same path and also exposes `/sdcard`, so the guest and Termux see one tree.
Android mounts it as `1023:1023` with mode `2770` and `noexec`. LFA gives the
desktop user gid 1023 as its primary group, which makes the mode check pass.
Without it Thunar draws `emblem-unreadable` on every folder even though the
files are readable.

Android storage and external storage are separate policies in the instance
config. With both on, LFA leaves proot-distro's default binds alone. If either
is off, `lfa_storage_args` adds `--isolated` and re-adds only the enabled
category: `/sdcard` plus `/storage/emulated/0` for Android, or
`/media/<VOLUME-ID>` for SD cards and USB drives. The same helper is used by
`start-linux`, `terminal-linux`, and `lfa storage status`, so the policy
applies to every normal guest session rather than only the desktop.

`chmod` does not work there. The FUSE mount fixes the mode, so `chmod +x` is
ignored even as root. `lfa storage exec` and the guest-side `lfa-run-file`
copy a file to `/tmp`, set the mode on the copy, and run it.

`/storage/emulated/0/Android/data` and `Android/obb` are a separate case.
Android 11 and later deny both folders to every app, including Termux, and
"All files access" does not change that. adb runs as the shell user and is
allowed in, so `lfa storage data` copies an app's folders into
`/storage/emulated/0/Android-backup/<package>`. The copy is a snapshot, not a
mount.

## Cross-distro sharing

`lfa share` is another bind layer, but between instances rather than with
Android. `lib/lfa-share.sh` reads `~/.config/linux-for-android/share.conf` and
`lfa_share_args CURRENT` prints the `--bind` pairs for one login:

- `~/lfa-shared:/shared`, always when sharing is on;
- `<other-rootfs>:/distros/<name>` for each other instance, unless
  `SHARE_DISTROS=0`;
- the current instance is skipped, and the guest destination directories are
  created inside its rootfs first.

`start-linux` and `terminal-linux` append those arguments to the same array as
`lfa_storage_args`, so the desktop and `lfa shell` see the same mounts. The
module also owns the `Shared -> /shared` symlink in each guest home, added on
`on` and removed on `off`. There is no daemon and no copy: the mount list is
built from `lfa_instances` at login. Because proot has no read-only bind, the
sibling rootfs mount is read-write, and the documentation states that plainly.

## Web desktop

`lfa web` turns the running display into a browser stream. It does not start a
second X server and it works with either back end because both serve `:1`.

```
Termux:X11 or Xvnc :1
        |
        | ffmpeg -f x11grab (or xcbgrab)
        v
   h264_mediacodec or libx264
        |
        | Annex-B H.264 on stdout
        v
   web/server.py  ── WebSocket :8766 ──> browser WebCodecs
        ^
        | JSON input -> XTEST
```

The default transport sends H.264 over the same authenticated WebSocket that
carries input. The browser configures a `VideoDecoder` with the SPS profile
and level, feeds it Annex-B NAL units, and draws each `VideoFrame` to a canvas.
A browser without WebCodecs asks for `?mode=mjpeg` on the same socket; the
server then runs ffmpeg's `mjpeg` encoder and sends complete JPEG images,
which the player draws through an `<img>` element. The fallback works
everywhere but spends more bandwidth than H.264.
Each viewer gets its own ffmpeg process, so a second viewer does not disturb
the first. ffmpeg omits `-video_size` unless a caller sets one, so x11grab
reads the current screen size. Termux:X11 resizes its virtual screen when the
Android window changes, and a size read at startup can be stale by the time a
viewer connects. `--size WxH` adds a scale filter to the output instead of
cropping the capture. `--transport webrtc` keeps the older path:

```
ffmpeg -> RTSP 127.0.0.1:8554 -> go2rtc -> WebRTC/UDP :8555 -> browser
```

WebRTC is optional because Android's SELinux policy denies the netlink route
query that pion and go2rtc use to enumerate interfaces. The default
`webcodecs` transport avoids that query and works on the phone. On the WebRTC
path, go2rtc's API and RTSP server bind to `127.0.0.1`, so its
unauthenticated web interface is not reachable from the network. The config
uses an absolute ffmpeg path: Android's seccomp filter kills `faccessat2`,
which Go's `os/exec.LookPath` uses, and an absolute path skips `LookPath`.

The shell starts the server with the passcode on stdin. That keeps the code
out of argv, the environment, the log, and the state file. The server writes
only the URL, encoder, transport, viewer count, and PIDs to
`$PREFIX/var/lib/lfa-web/<instance>.json`.

Input arrives as small JSON messages on the WebSocket and is injected with
XTEST through `python-xlib`. Pointer positions are normalized in the browser
and scaled to the X screen, so a viewer with a different window size still
lands on the right pixel. Modifier keys are sent as ordinary key events, so
Shift and Ctrl behave like the physical keyboard. Touch viewers get a
relative touchpad mode (`mr` deltas), a tap-to-position mode, mouse buttons, a
hold-drag latch, and an on-screen keyboard whose text is translated into key
presses.

The passcode is 8 characters from uppercase letters and digits, generated
from `/dev/urandom`, with at least one letter and one digit. `0/O` and `1/I`
are excluded to reduce typing mistakes. Sessions last until the server stops;
the cookie is `HttpOnly`, `SameSite=Strict`, and `Secure` when TLS is on.
Failed logins are limited to five per minute per address and compared in
constant time.

`lfa web stop` and `lfa stop` terminate the server and its ffmpeg child, plus
go2rtc when the WebRTC transport is in use. The state file records the go2rtc
PID so a hard-killed server does not leave an orphan holding ports 1984 and
8554. A recorded PID is only signalled when its command line still matches
`server.py` or `go2rtc`.

## GPU acceleration

`lfa gpu` manages the VirGL rendering path. The guest does not load the phone's
vendor graphics driver directly, because that driver is built for Android's
Bionic libc and talks to Android's graphics allocator and display stack. It
also expects GPU device nodes and binder services that the Termux app cannot
open from inside proot. VirGL moves the driver to the Android side:

```
guest app
    |
    | OpenGL / GLES
    v
Mesa virpipe (guest)
    |
    | virtio-gpu protocol over a Unix socket
    v
virgl_test_server_android (Termux)
    |
    | Android EGL / GLES
    v
phone GPU
```

The guest Mesa driver is `virpipe`, a client that serialises OpenGL commands.
`virgl_test_server_android` receives them, creates the real GL context through
Android EGL/GLES, and submits the work to the GPU. The server runs as the
Termux app, so it already has the Android graphics access the guest lacks.

`NEED_VIRGL` in the instance config selects the path. `lfa gpu on` sets it to
`1`, installs `virglrenderer-android` if the package is missing, and asks before
restarting a running desktop. `lfa gpu off` sets it to `0` and stops the server
when no instance still needs it. The change only affects a new session, so
`--restart` applies it immediately and `--no-restart` leaves the running desktop
alone.

`lfa gpu status` checks the package, the server process, the desktop session,
and the renderer reported by `glxinfo` or `eglinfo` inside the guest. A running
server is not proof that the guest has a GPU context, so the verdict comes from
the guest renderer, not from `pgrep`. `lfa gpu test` runs the same probes plus
`glxgears` and reports the result.

VirGL carries OpenGL and GLES only. It does not expose Vulkan, OpenCL, CUDA, or
GPU device nodes to the container, and it does not change video decode.
Browsers remain on software video decode; `lfa codec` covers hardware decode as
a separate path.

### Vulkan compute through Venus

`lfa gpu compute` is a separate probe from the VirGL desktop path. It reuses
the same Termux renderer package but starts `virgl_test_server_android` with
`--venus` on its own socket, `/tmp/lfa-venus.sock`, and points a guest Vulkan
app at Mesa's Venus client:

```text
guest Vulkan app
    |
    | Vulkan API
    v
Mesa Venus client (libvulkan_virtio, virtio_icd.json)
    |
    | virtio-gpu Venus protocol over /tmp/lfa-venus.sock
    v
virgl_test_server_android --venus   (Termux)
    |
    | Android Vulkan
    v
phone GPU
```

The guest sees the socket because the login uses `--shared-tmp`, the same
mechanism the codec bridge uses. The server runs as the Termux app, so it can
use the Android Vulkan loader and driver. `status` inspects the guest Vulkan
tools and ICD plus the Termux renderer package. `test` starts the server,
builds a small compute program inside the guest, tries to dispatch one shader
and check the output buffer, and stops the server again.

The dispatch also needs host-visible Venus memory for the storage buffer and
its readback. The renderer provides that through minigbm or udmabuf. The stock
Termux `virglrenderer-android` 1.3.0 package has both compiled out, so the
device enumerates but the guest is killed in `vkMapMemory`. `status` detects the
compiled-out stubs in `libvirglrenderer.so`, and `test` stops before starting
the server instead of hanging. A renderer build with either allocator enabled
is required for the dispatch to complete.

The separate socket keeps the experiment isolated. The desktop VirGL server
runs without `--venus` and owns the OpenGL path on its own socket. Replacing or
reconfiguring that process would require a desktop restart, and a failed Vulkan
probe could disturb the running session. A second server on
`/tmp/lfa-venus.sock` leaves the desktop alone and lets the test start and stop
the compute path on demand. `lfa gpu compute` is not part of `start-linux` or
the desktop lifecycle: it is a research path, and enabling it by default would
put an unverified Vulkan stack in every session.

## Hardware video decode

`lfa codec` bridges VA-API in the container to Android's MediaCodec decoders.
The two processes are deliberately separate: MediaCodec is only reachable from
a native Android process, and libva only loads a driver inside the consumer's
process.

```
mpv / VLC / ffmpeg
        |
        | VA-API
        v
/usr/local/lib/lfa-codec/dri/lfa_codec_drv_video.so
        |
        | protocol over a Unix socket
        v
/tmp/termux-va/termux-va.sock      (Termux $TMPDIR, shared by --shared-tmp)
        |
        v
$PREFIX/libexec/lfa-codec/termux-va
        |
        | NDK AMediaCodec
        v
Android MediaCodec (H.264 / HEVC / VP9 / VP8)
```

The daemon is built with Termux's clang against `libmediandk`. Its default API
level is too low for the NDK calls it uses, so the build pins
`aarch64-linux-android29`. The driver is built inside the container against
the container's `libva` headers. `lfa codec enable` regenerates the vtable
with `codec/vaapi/tools/gen_vtable.py`, because the vtable layout follows the
installed libva version; a driver built against a different libva can load but
leave slots null.

The driver keeps surfaces in ordinary memory and implements `vaDeriveImage`,
`vaCreateImage`, `vaGetImage`, and `vaMapBuffer`. That is the copy path mpv
uses for `--hwdec=vaapi-copy` and ffmpeg uses for `hwdownload`. MediaCodec
returns I420 or NV12; the daemon normalises to NV12 and the driver copies into
the VA surface. There is no DRM render node in the container, so
`vaExportSurfaceHandle` cannot hand a surface to a GPU consumer. Chromium and
Firefox require that export and stay on software decode. mpv and ffmpeg use
the copy path; VLC can decode with `--avcodec-hw=vaapi`, though its GL output
may still choose software.

The bridge is a decode accelerator, not a zero-copy pipeline. Every frame
crosses the socket and the VA surface, so at low resolutions software decode
can be just as fast. The gain is CPU headroom and larger frames. On the test
phone, H.264 High with B-frames, HEVC, and VP9 decoded byte-for-byte
identically to software at 720p, 1080p, and 4K.

The socket lives in Termux's private `$TMPDIR`, not on the network. Only the
Termux app and the container that shares `/tmp` can open it. The daemon runs
as the Termux user; it does not need root.

## CI model

## Session wrappers

`lib/real-feel.sh` writes `/usr/local/bin/lfa-set-wallpaper` and, for GNOME,
`/usr/local/bin/start-gnome-session`. Wrappers exist because
`gnome-session` cannot run without systemd/logind: the wrapper substitutes for
the two things `gnome-session` would have done (a system bus and an
environment published to the session bus) and then `exec`s the shell.

For XFCE/LXDE/MATE the session is started directly by `dbus-run-session`, and
the launcher sets the locale.

## Secrets

| Secret | Where it lives | Protection |
|---|---|---|
| user/root password | guest `/etc/shadow` | hashed by the guest |
| install passwords (transient) | `$PREFIX/tmp/gui_setup_<pid>.sh` | mode 0600, deleted after use and on interrupt |
| sudo ritual password | salted SHA-256 in `/usr/local/bin/sudo` | mode 0700, one-way hash |
| VNC password | `~/.vnc/passwd` in the guest | TigerVNC's own encryption, 8 characters only |
| saved answers | `~/.config/linux-for-android/setup.conf` | mode 0600, base64 (obfuscation only) |

The sudo shim is not a security boundary: inside proot every process is the
same UID. It exists to make the ritual familiar, not to protect anything.

## Testing model

`tests/test-all.sh` runs the installer against a fake `HOME`, `PREFIX` and
`PATH`, with stub `pkg`, `proot-distro`, `sshd`, `pulseaudio`, `getprop`,
`free` and `df`. It asserts on generated files and on exit codes, never on a
real container. That is deliberate: it must run in CI in seconds.

Everything that needs a real kernel, a real package manager or a real display
is verified on devices and recorded in `docs/TEST-REPORT.md` and the README
matrix. The suite checks that the documented `PASS=` count matches the real
count, so the docs cannot drift silently.

The Android CI layer boots emulators and runs `tests/termux-e2e.sh` over SSH.
A small PR smoke matrix, a weekly reduced matrix, and a manual sharded full
matrix share one reusable scenario workflow. The host-side VNC probe performs
a real RFB handshake and checks the framebuffer pixels; the X11 check runs
`xdpyinfo` inside the guest. `docs/CI-ANDROID.md` explains the tiers and the
known emulator gaps.
