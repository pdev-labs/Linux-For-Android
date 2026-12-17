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
uses hardlink cloning plus an `LD_PRELOAD` copy-up shim; see the
[fast scratch section](#fast-experimental) and `docs/SCRATCH-FAST.md` when
present.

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
| `fast` (experimental) | hardlinked rootfs + copy-up | nothing (with working copy-up) | home and system changes |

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

`LFA_SCRATCH_ROOT`, `LFA_SCRATCH_CONTAINERS_DIR`, `LFA_SCRATCH_LEGACY_DIR`,
and `LFA_SCRATCH_MARGIN_KB` can override defaults for tests or unusual layouts.

## Fast (experimental)

`start-linux --scratch=system --fast` and `lfa scratch start --mode fast` are
reserved for hardlink clone plus an `LD_PRELOAD` copy-up shim. Hardlinks share
inodes with the original rootfs, so files must be copied up before writes and
metadata changes. This is interposition, not a kernel filesystem: static
binaries and direct syscalls can bypass the shim and modify the real rootfs,
so fast mode is documented as experimental and never the default. This branch
rejects `--fast` with a clear message unless the copy-up shim is available;
the fast implementation and its safety tests land separately.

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
- **`Fast scratch mode ... not enabled`**: use `--scratch=system` or wait for
  the experimental fast/copy-up build; fast mode is never advertised as a
  kernel snapshot.
- **Tree left behind after crash**: `lfa scratch list` marks it `stale` and
  the next scratch start or `lfa scratch clean` removes it. A `--keep` tree is
  marked `kept`; use `lfa scratch clean` to delete it.
- **Shared storage is missing in scratch**: expected; scratch sessions are
  isolated from `/sdcard`, `/storage`, and `/mnt` by design. Start a normal
  session for shared storage.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md#scratch-sessions) for the short
recovery steps.
