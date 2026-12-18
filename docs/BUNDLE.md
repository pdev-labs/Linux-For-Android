# Portable instance bundles

`lfa bundle` packs an installed distribution and its LFA host-side
preferences into one portable `.lfa-bundle.tar.gz` file and restores it on
another phone (or under a new instance name on the same phone). It is the
CLI, script-friendly counterpart to the manager's internal backup and
Downloads export/import menus.

## Commands

```bash
lfa bundle create -i ubuntu
lfa bundle create -i ubuntu -o ~/storage/downloads/ubuntu.lfa-bundle.tar.gz
lfa bundle info ~/ubuntu.lfa-bundle.tar.gz
lfa bundle info ~/ubuntu.lfa-bundle.tar.gz --json
lfa bundle verify ~/ubuntu.lfa-bundle.tar.gz
lfa bundle restore ~/ubuntu.lfa-bundle.tar.gz -i ubuntu-copy
lfa bundle restore ~/ubuntu.lfa-bundle.tar.gz -i ubuntu --force
lfa bundle create -i ubuntu --no-state
lfa bundle restore FILE -i NAME --no-state
```

* `create` archives `pd_rootfs` for the selected instance. Default output is
  `~/<instance>.lfa-bundle.tar.gz`; an existing output is refused unless
  `--force` is given. The bundle is written atomically and has mode `0600`
  because the rootfs contains guest home files and possibly credentials.
* `info` reads only `manifest.json` and prints metadata (or the raw JSON with
  `--json`). It validates the outer member list and manifest format but does
  not decompress the large rootfs archive.
* `verify` validates the member list, manifest, SHA-256 checksums of both
  inner archives, and that the inner tar archives are readable and contain no
  absolute or `..` paths.
* `restore` runs the same verification first, extracts into a new
  proot-distro container, and refuses to overwrite an existing instance name
  unless `--force` is given. `--force` stops the target's headless/guest-SSH
  state, moves the old container aside, restores the new one, and removes the
  old container only after success.

`--no-state` on `create` omits LFA host-side display/headless preferences;
on `restore` it ignores them even if present in the bundle.

## Bundle format

The outer archive is `lfa-bundle-v1` and contains exactly these members:

| Member | Contents |
|---|---|
| `manifest.json` | format/version, instance, distro, desktop, backend, created timestamp, `config_included`, and SHA-256/size of each inner archive |
| `rootfs.tar.gz` | the complete instance rootfs, including guest home and `/etc/termux-linux-manager.conf` |
| `lfa-config.tar.gz` | optional LFA host preferences: `display/<instance>.conf` and `headless.conf` |

Manifest example:

```json
{
  "format": "lfa-bundle-v1",
  "lfa_version": "2.0.0-alpha",
  "instance": "ubuntu",
  "distro": "ubuntu",
  "desktop": "xfce4",
  "backend": "x11",
  "created": "2026-12-18T09:30:00",
  "config_included": true,
  "rootfs_file": "rootfs.tar.gz",
  "rootfs_sha256": "...",
  "rootfs_bytes": 123456,
  "config_file": "lfa-config.tar.gz",
  "config_sha256": "...",
  "config_bytes": 456
}
```

The member list is checked against an exact allowlist (duplicates and
unknown entries are rejected). Inner archives are validated for absolute and
`..` paths before extraction, and checksum mismatches stop restore before any
target container is touched.

## What restore does and does not copy

Restored:

* the full guest rootfs, files, symlinks and permission bits;
* `/etc/termux-linux-manager.conf` and guest user configuration inside the
  rootfs;
* host display preferences as `~/.config/linux-for-android/display/<target>.conf`
  (mode `0600`), unless `--no-state`;
* headless preferences as `$PREFIX/var/lib/lfa/headless/<target>/config`
  (mode `0600`), with headless autostart forced off (`AUTOSTART=0`), unless `--no-state`.

Not copied or created:

* boot hooks (`~/.termux/boot/lfa-headless-*.sh`), PID files, logs or other
  live runtime state;
* instance slots: the restored instance allocates a slot lazily on first use,
  so its display/VNC/Pulse/SSH ports cannot collide with the source phone;
* the source instance's SSH host keys/config is not restored as live state
  (bundle state includes preferences only, not `.ssh` directories); Termux's
  own sshd on `8022` and all other instances are untouched.

When restoring under `-i NAME`, display/headless preferences are saved under
the target name (`NAME.conf` and `headless/NAME/config`) rather than the
manifest's source name. If the destination preference already exists and
`--force` was not given, it is left alone.

## Slots, SSH and `--force`

A restored container is a normal proot-distro instance in
`$PREFIX/var/lib/proot-distro/containers/<name>/rootfs`. Existing slot files
and guest-SSH state for the target name are removed during `--force` restore
before extraction, so the old mapping cannot point at the replaced rootfs;
the next start allocates a fresh slot. For a new name no slot exists until it
is needed. `--force` calls `proot-distro kill NAME` best-effort and removes
the headless state/boot hook for the target before replacing it.

## Honest limits

* Bundles are full rootfs archives, not incremental or compressed
  deduplicated backups: creating/restoring one reads and writes the entire
  rootfs (and `verify` reads/decompresses the inner archives to check
  checksums and paths). Free space and time scale with the rootfs size.
* A bundle is not encrypted. It can contain guest home files, keys and
  passwords; keep it private (created mode `0600`) and delete copies you no
  longer need.
* Restoring does not merge an existing instance; `--force` replaces it. Save
  anything you need from the old rootfs first.
* The manifest stores the source instance metadata; `restore -i NAME` uses
  the new name for the container and host preference files. Existing
  processes for the target are stopped only with `--force`; normal restore
  refuses an existing target.
* Host tests use small fixture rootfs trees and archives; real large
  rootfs/Android storage performance and cross-device restore remain device
  checks.
