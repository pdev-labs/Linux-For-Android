# Snapshots and portable migration

`lfa snapshot` saves and rolls back an installed instance locally, and
`lfa migrate` moves an instance between phones (or gives it a new name on the
same phone). Both use the same `lfa-snapshot-v1` archive format with a
manifest, SHA-256 checksums and validated inner tar paths.

```bash
# Local snapshots with pre-restore safety snapshots
lfa snapshot create -i ubuntu --label before-upgrade
lfa snapshot list -i ubuntu
lfa snapshot list --json
lfa snapshot verify -i ubuntu before-upgrade
lfa snapshot restore -i ubuntu before-upgrade
lfa snapshot delete -i ubuntu before-upgrade

# Portable migration archives
lfa migrate export -i ubuntu                 # ~/ubuntu.lfa-migrate.tar.gz
lfa migrate export -i ubuntu -o ~/storage/downloads/ubuntu.lfa-migrate.tar.gz
lfa migrate verify ~/storage/downloads/ubuntu.lfa-migrate.tar.gz
lfa migrate import ~/storage/downloads/ubuntu.lfa-migrate.tar.gz -i ubuntu-copy
lfa migrate import ~/ubuntu.lfa-migrate.tar.gz -i ubuntu --force
```

Snapshots are stored under `$PREFIX/var/lib/lfa/snapshots/<instance>/`
overridable with `LFA_SNAPSHOT_ROOT`; the store and per-instance directories
are mode `0700` and each archive is written atomically with mode `0600`
(its staging directory defaults to `$PREFIX/tmp/lfa-snapshots`, override
`LFA_SNAPSHOT_TMP_ROOT`). Migration archives are ordinary files written where
`-o/--output` (or `~/<instance>.lfa-migrate.tar.gz` by default) points, also
mode `0600`.

## Snapshot commands

* `create` (aliases `make`) archives the full rootfs of the selected instance.
  It refuses while that instance appears busy: a running headless server, an
  LFA guest sshd, a desktop session or a proot process using the rootfs.
  `--label LABEL` picks a name (letters, digits, `.`, `_`, `-`, at most 96
  characters); without `--label` a timestamp label is generated, with `-2`,
  `-3`, ... appended if needed. An existing label is refused unless `--force`
  is passed. `--no-state` omits LFA host display/headless preferences.
* `list` (alias `ls`) prints snapshots for one instance (`-i NAME`) or all
  instances, including labels, creation time, archive size, compression and
  path. `--json` emits an array with `instance`, `label`, `file`, `format`,
  `kind`, `created`, `bytes`, `compression`, `config_included`, `distro`,
  `desktop`, `backend` and `lfa_version`.
* `verify` (alias `check`) validates the outer member allowlist, manifest
  fields, SHA-256 checksums of the inner archives and safe member paths before
  any extraction.
* `restore` (alias `rollback`) verifies the snapshot, refuses if the instance
  is busy, saves an automatic `pre-restore-...` snapshot of the current rootfs
  when a rootfs already exists, checks free space on the target filesystem,
  moves the old rootfs aside, extracts the snapshot (rolling the old rootfs
  back if extraction fails) and restores display/headless preferences under
  the instance name unless `--no-state`. `--no-pre-restore` skips the automatic
  safety snapshot. On success the pre-restore label is printed so it can be
  restored if needed.
* `delete` (alias `rm`) removes one local snapshot file (and the empty
  per-instance directory). It does not need the instance to be stopped.

## Migration commands

* `export` (alias `out`) creates a portable archive with manifest
  `kind: "migration"`. The default output is
  `~/<instance>.lfa-migrate.tar.gz`; an existing output is refused unless
  `--force` is given. `--label LABEL` overrides the default
  `migration-TIMESTAMP` label and `--no-state` omits host preferences. Export
  refuses while the source instance is busy just like snapshot creation.
* `verify` (alias `check`) validates a migration archive; it rejects other
  archive kinds and malformed/tampered files.
* `import` (alias `in`) verifies the archive and creates the target instance
  rootfs. The target defaults to the source instance name and must be a valid
  instance name. An existing target is refused unless `--force` is passed;
  replacing with `--force` first saves a pre-restore snapshot of the target
  (unless `--no-pre-restore`), checks target free space, replaces the rootfs
  atomically with move-aside/rollback, removes the old target's slot state,
  LFA guest SSH state and headless state, then restores display/headless
  preferences under the target name unless `--no-state`. Importing into a new
  instance allocates no slot until the instance is started.

## Archive format (`lfa-snapshot-v1`)

The outer `.lfa-snapshot.tar.gz` / `.lfa-migrate.tar.gz` file is a gzip tar
containing exactly three members:

| Member | Contents |
|---|---|
| `manifest.json` | format, kind, version, source metadata and checksums |
| `rootfs.tar.gz` or `rootfs.tar.zst` | the full guest rootfs |
| `lfa-config.tar.gz` | optional LFA display/headless host preferences |

The compression is chosen automatically: `zstd` is used when the `zstd`
command is available, otherwise `gzip`; set `LFA_SNAPSHOT_COMPRESSION=gzip` or
`zstd` to force one. The outer archive stays gzip-compressed in either case,
and the manifest records the inner compression and rootfs member name. A
zstd-compressed archive needs `zstd` on the device that verifies or restores
it; use `LFA_SNAPSHOT_COMPRESSION=gzip` when exchanging with a device that may
not have it.

Example manifest:

```json
{
  "format": "lfa-snapshot-v1",
  "kind": "snapshot",
  "lfa_version": "2.0.0-alpha",
  "instance": "ubuntu",
  "label": "before-upgrade",
  "distro": "ubuntu",
  "desktop": "xfce4",
  "backend": "x11",
  "created": "2026-12-18T09:30:00",
  "compression": "gzip",
  "config_included": true,
  "rootfs_file": "rootfs.tar.gz",
  "rootfs_sha256": "...",
  "rootfs_bytes": 123456,
  "rootfs_disk_kib": 543210,
  "config_file": "lfa-config.tar.gz",
  "config_sha256": "...",
  "config_bytes": 456,
  "excluded": "proc,sys,dev,run,tmp,var/cache/apt,var/lib/apt/lists,var/log,root/.cache,home/*/.cache"
}
```

`rootfs_bytes`/`config_bytes` are the inner archive sizes and
`rootfs_disk_kib` is the `du -sk` size used for free-space preflight checks.
`verify` rejects unknown/duplicate outer members, wrong formats or kinds,
missing/malformed manifest values, checksum mismatches, unreadable inner
archives and inner member paths that are absolute or contain `..`. Extraction
also uses `--no-same-owner`.

## What is and is not included

Included: guest files, symlinks, permission/executable bits, guest config such
as `/etc/termux-linux-manager.conf`, and package state; optionally LFA display
preferences (`~/.config/linux-for-android/display/<instance>.conf`) and
headless preferences with `AUTOSTART=0` forced.

Excluded from the rootfs archive are the contents of volatile paths
`/proc, /sys, /dev, /run, /tmp` and caches/logs (`/var/cache/apt`,
`/var/lib/apt/lists`, `/var/log`, `/root/.cache`, `/home/*/.cache`). The
directory entries themselves are kept so restored guests still have those
mount points/directories. Also never included are LFA host-side slot files
(`$PREFIX/var/lib/lfa/instances/<name>.env`), LFA guest SSH state
(`<name>.ssh/`), headless PID/log/runtime files, boot hooks under
`~/.termux/boot/`, and per-instance display/slot runtime state.

Free-space preflight uses `df -Pk` on the temp and output filesystems at
creation time and on the nearest existing parent of the target rootfs before
restore/import; it needs at least the recorded `du -sk` size
(`rootfs_disk_kib`, or the archive size if unavailable). Existing target
rootfs is moved aside during replacement, so enough space for the new rootfs
is required while the old one is still on disk; a failed extraction rolls the
old rootfs back.

## Honest limits

* Snapshots and migration archives are full rootfs archives, not incremental,
  deduplicated or block-level images. Creation, verification and restore read
  and write the entire rootfs; time and disk use scale with its size.
* Archives are not encrypted and can contain guest home files, keys and
  credentials. They are created mode `0600` in `0700` directories; keep
  copies private and delete ones you no longer need.
* Pre-restore snapshots protect against a bad restore/import, but they consume
  disk space themselves and are not pruned automatically. Use `delete` to
  reclaim space.
* Restore/import replaces the entire rootfs rather than merging changes, and
  is refused while the instance appears busy. Detection is conservative based
  on LFA state files and `/proc` command lines; stop the instance and its
  headless server/guest sshd before operating.
* Path validation checks tar member names for absolute and `..` paths; it does
  not audit symlink targets inside malicious archives, so only restore
  archives you trust.
* Volatile and cache/log paths are deliberately not snapshotted. Files in
  those paths cannot be recovered from a snapshot; back up anything important
  stored there separately.
* The default compression depends on the device (`zstd` if installed,
  otherwise `gzip`). Verification/restoration of a zstd archive requires
  `zstd` on the destination device.
* Host tests use small fixture rootfs trees; large real-world Android storage
  speed, zstd behavior and cross-device transfer were checked separately on
  the test phone (see `docs/TEST-REPORT.md`). Files placed in Android shared
  storage still need to be moved between phones with the normal Android file
  workflow.
