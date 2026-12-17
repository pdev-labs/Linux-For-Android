# Scratch sessions in LFA

Scratch sessions let you run a distribution without keeping the changes you
make. LFA has two safe modes:

- **home** (`start-linux --scratch`, `lfa scratch start --mode home`): copies
  the selected user's home into a temporary directory and binds it over that
  home inside the guest. System changes (for example packages installed with
  `apt`) still persist in the real rootfs; only home changes are discarded.
  This is the lighter mode because only home is copied, not the whole
  rootfs. Copy time and space still scale with the size of the guest home,
  so a multi-gigabyte home can take minutes to prepare.
- **system** (`start-linux --scratch=system`,
  `lfa scratch start --mode system`): clones the complete rootfs into a
  temporary proot-distro container and starts that clone. Both home and system
  changes are discarded. The clone is slow to create on a large distro and
  needs enough free space for a full copy, but it protects the original rootfs
  completely.

An experimental fast system mode (`--scratch=system --fast` / `--mode fast`)
hardlink-clones the rootfs and installs an `LD_PRELOAD` copy-up shim inside
the clone; see the [fast section](#fast-experimental). It is faster and uses
far less space than a full copy, but it is interposition rather than a
filesystem, so static binaries and direct syscalls can bypass it. Use system
mode when safety matters more than speed.

## Commands

```bash
# start-linux directly
start-linux --scratch                 # home scratch (fast)
start-linux --scratch=system          # full rootfs clone (safe)
start-linux --scratch --keep          # keep the temporary home after exit
start-linux --scratch=system --keep   # keep the clone after exit
start-linux --scratch=system --fast   # experimental hardlink + copy-up

# lfa CLI (starts a desktop session through start-linux)
lfa scratch start --mode home -i ubuntu
lfa scratch start --mode system -i ubuntu
lfa scratch start --mode system --keep -i ubuntu
lfa scratch list
lfa scratch list --json
lfa scratch clean
lfa scratch clean --force
```

`-i NAME` is optional when only one distribution is installed (or when the
last instance is remembered). The scratch session uses the same backend and
desktop selection as a normal `start-linux` run; pass `--x11`, `--vnc`,
`--backend`, or `--restart` to `start-linux` or `lfa scratch start` as needed.

## What is temporary

| Mode | Copied | Persists after exit | Discarded on exit |
|---|---|---|---|
| `home` | guest home directory | packages, `/etc`, system files | home changes |
| `system` | full rootfs clone | nothing | home and system changes |
| `fast` (experimental) | hardlink-cloned rootfs + copy-up shim | nothing when the shim covers the writer | home and system changes |

All scratch sessions are started with proot-distro `--isolated`, so the
Android storage binds for `/sdcard`, `/storage`, and `/mnt` are not added.
Only the container's own empty placeholder directories remain there (for
example `/sdcard`, `/mnt/sdcard`, and `/storage/emulated/0` are empty);
no Android files are exposed. The shared `/tmp` directory is still used for
the desktop helpers, display socket, and LFA bridges, as in normal sessions.
Use normal (non-scratch) sessions when you need Android shared storage.

Temporary trees live under `$PREFIX/tmp/lfa-scratch` (overridable with
`LFA_SCRATCH_ROOT`). System clones are temp directories under
`$PREFIX/var/lib/proot-distro/containers/lfa-scratch-*`. Each session writes a
manifest under `$PREFIX/tmp/lfa-scratch/sessions/<id>.conf`.

## Cleanup and safety

- **Exit / logout / Ctrl-C**: terminal-mode scratch sessions have an
  `EXIT`/`INT`/`TERM`/`HUP` trap that removes the temporary home or clone.
  Desktop sessions get a detached monitor that removes the tree when the
  session process exits; `stop-linux` also kills scratch processes and removes
  their trees. `--keep` leaves the tree on disk and prints its path.
- **Stale trees**: the next scratch start sweeps old manifests whose session
  PID is gone and removes orphan trees/clones left by interruptions. Kept
  trees are preserved until `lfa scratch clean`.
- **`lfa scratch list`**: shows each session as `active`, `kept`, or `stale`,
  including mode, instance, PID, tree path, size, and creation time. `--json`
  prints an array with the same fields. Listing still succeeds when a cloned
  rootfs contains unreadable placeholder directories and `du` warns.
- **`lfa scratch clean`**: removes inactive trees (stale and kept). An active
  session is skipped with a message unless `--force`/`--all` is given; then
  LFA stops its session process and removes the tree. If a tree has stubborn
  permissions, removal retries after making it user-writable.
- **Preflight free space**: before copying, LFA estimates the source size
  (`du -sk`) plus a safety margin (`LFA_SCRATCH_MARGIN_KB`, default 100 MB) and
  checks `df -Pk` on the destination. If free space is insufficient the
  session is refused before any copy starts.
- **One active scratch session per instance**: a new scratch launch for an
  instance that already has an active scratch session stops the old one only
  with `--restart`; otherwise it prints how to stop or clean it.

## How the guest is launched

For **home** mode, `start-linux` adds:

```text
--isolated --bind <temp-home>:/home/<user>
```

(the bind target is the user's home from the guest `/etc/passwd`, including
`/root` for root terminals). The real rootfs is used as the container name,
so package installs and system config persist as usual.

For **system** mode, LFA copies the rootfs into
`$PREFIX/var/lib/proot-distro/containers/lfa-scratch-<id>/rootfs`, copies the
base container's `manifest.json`, `shm`, and `sysdata` when present, and logs
in to `lfa-scratch-<id>` with `--isolated`. The clone streams the tree with
`tar` and recreates unreadable empty placeholder files/directories (such as
mode-000 Android mount points and linker config entries) without altering
the source. The original container is never opened for writing. Removing the
clone removes the whole scratch container directory.

For **fast** mode, the native `lfa-scratch-clone` helper creates the clone:
directories and symlinks are new, regular files are hardlinked to the original
rootfs, and empty mode-000 placeholder entries are recreated as new empty
inodes. LFA then installs `lfa-scratch-copyup-aarch64-glibc.so` into the clone
at `/usr/local/lib/liblfa-copyup.so` and adds that path to the clone's
`/etc/ld.so.preload` (keeping existing entries such as the camera shim; the
original rootfs files are not modified). The clone logs in with `--isolated`
exactly like system mode. The helper is a bionic prebuilt for the Termux host,
and the shim targets a glibc guest (aarch64 prebuilt, baseline `GLIBC_2.17`);
if either is missing, fast mode refuses before creating a container tree.
Before cloning, LFA also runs `lfa-scratch-clone --probe` in the container
directory; if the filesystem or Android SELinux denies `link(2)` there, fast
mode refuses before creating any tree instead of silently falling back to a
full copy.

`LFA_SCRATCH_ROOT`, `LFA_SCRATCH_CONTAINERS_DIR`, `LFA_SCRATCH_LEGACY_DIR`,
`LFA_SCRATCH_MARGIN_KB`, `LFA_SCRATCH_COPYUP_SO`, and
`LFA_SCRATCH_CLONE_HELPER` can override defaults for tests or unusual
layouts. `LFA_SCRATCH_COPYUP_SO` is strict: when set, only that shim path is
used.

## Fast (experimental)

```bash
start-linux --scratch=system --fast
lfa scratch start --mode fast -i ubuntu
lfa scratch start --mode fast --keep -i ubuntu
```

Fast mode hardlink-clones the rootfs into `containers/lfa-scratch-<id>/rootfs`
and starts that clone with `--isolated`. Regular files share inodes with the
original rootfs, so they take no extra data blocks. Before a write through the
shim, a shared regular file is copied to a new inode in the same clone
directory (content plus mode/owner/timestamps) and atomically renamed over the
clone path; the original path keeps its own untouched inode. New files and
directories are clone-only already. The copy-up shim is loaded through the
clone's `/etc/ld.so.preload`, so it applies to dynamic programs started in the
clone without an environment variable.

Copy-up covers common libc write paths: modifying `open`/`openat`/`creat`
flags (`O_WRONLY`, `O_RDWR`, `O_TRUNC`, `O_APPEND`), `fopen`/`freopen` write
modes, `truncate`/`ftruncate`, path and descriptor metadata (`chmod`, `chown`,
`utime*`, `utimensat`, `futimens`, xattrs), and `link`/`linkat` (copies up the
source before hardlinking inside the clone). Descriptor metadata operations
copy up and swap the caller's fd to the clone-only inode. If a required
copy-up fails, the modifying operation fails instead of touching the shared
inode.

### Honest limits

This is interposition, not a kernel snapshot or overlay filesystem:

- **Static binaries and direct syscalls bypass `LD_PRELOAD`.** Programs that
  call syscalls directly, use `io_uring`/`openat2`, run `AT_SECURE`/setuid
  loaders, inherit writable fds opened before login, or clear `LD_PRELOAD` can
  still modify the original rootfs. Use `--scratch=system` for untrusted or
  static workloads.
- **Extended attributes and ACLs are not copied** by copy-up; only content,
  mode, owner/group, and timestamps are preserved.
- **Pre-existing hardlinks inside the rootfs may diverge** when only one path
  is copied up.
- **Space is consumed by changes, not the clone.** Clone creation uses mainly
  directory metadata and is checked against the margin only; copy-ups and new
  files consume data space as the session writes. Preflight cannot predict
  writes; keep `lfa scratch list` size and free space in mind.
- **Prebuilt helper and glibc guest are required** as noted above; a missing
  helper/shim fails safely before clone creation.
- **Working hardlinks are required.** Fast mode probes the destination
  filesystem first. If Android SELinux or the filesystem denies `link(2)`
  (common under Termux app data on Android), fast mode refuses before creating
  any tree; it never silently degrades to a slow full copy. Use
  `--scratch=system` there.
- **Source placeholders**: mode-000 placeholder dirs/files are recreated as
  new empty entries rather than hardlinked.

Fast mode is never the default; `start-linux --scratch=system` remains the
safe full-copy path. `--fast` requires `--scratch=system`, and `lfa scratch
list` reports the session mode as `fast`.

## Combined with other features

- **Display profiles**: scratch sessions skip the automatic display startup
  hook so a scratch home/clone does not accidentally modify the base home
  config. Configure display inside the scratch session or run `lfa display`
  on a normal session.
- **USB / adb / camera**: scratch sessions still share `/tmp` and the normal
  bridge helpers; mode-specific bindings are kept outside storage binds.
- **Stop**: `stop-linux -i NAME` runs normal shutdown and then
  `lfa_scratch_stop_instance NAME`, which kills scratch session processes and
  removes their trees (honoring `--keep`).

## Troubleshooting

- **`Not enough free space for scratch`**: free space on the destination
  filesystem (usually `/data`) or lower `LFA_SCRATCH_MARGIN_KB`; system mode
  needs roughly the full rootfs size plus the margin. Home mode is only fast
  relative to a rootfs clone; a large home still takes time to copy.
- **`A scratch session for NAME is already running`**: stop the desktop with
  `stop-linux -i NAME`, use `start-linux --scratch --restart`, or run
  `lfa scratch list` and `lfa scratch clean --force`.
- **`Fast scratch mode needs the copy-up shim`**: the prebuilt shim for the
  host/guest architecture is missing or `LFA_SCRATCH_COPYUP_SO` is invalid;
  reinstall or use `--scratch=system`.
- **A fast session changed the original rootfs**: a static binary, raw
  syscall, or other bypass wrote through the hardlink. This is the documented
  interposition limit; use `--scratch=system` for such workloads.
- **Tree left behind after crash**: `lfa scratch list` marks it `stale` and
  the next scratch start or `lfa scratch clean` removes it. A `--keep` tree is
  marked `kept`; use `lfa scratch clean` to delete it.
- **Shared storage is missing in scratch**: expected; scratch sessions are
  isolated from `/sdcard`, `/storage`, and `/mnt` by design. Start a normal
  session for shared storage.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md#scratch-sessions) for the short
recovery steps.
