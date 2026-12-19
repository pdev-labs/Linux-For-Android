# Guest path shield (`lfa shield`)

`lfa shield` locks a guest file or folder so processes in a Linux for Android
instance cannot read, write, list, traverse, execute, chmod, rename, or delete
it. It is a **guest-only access guard**: files stay where they are and are not
encrypted.

```bash
lfa shield add /home/user/Private -i ubuntu
lfa shield add "/sdcard/My Documents/Taxes" -i ubuntu
lfa shield status -i ubuntu
lfa shield list -i ubuntu
lfa shield disable /home/user/Private -i ubuntu
lfa shield off -i ubuntu       # keep the list, turn all locks off
lfa shield on -i ubuntu        # turn the saved locks back on
```

`enable` aliases `add`; `disable` aliases `remove`.

## Commands

```text
lfa shield add PATH          lock a guest file or folder for new sessions
lfa shield remove PATH       unlock a path
lfa shield status [--json]   show policy, mask source, path state and aliases
lfa shield list [--json]     print locked paths
lfa shield on                enable every saved path
lfa shield off               disable every saved path without deleting it
```

Options:

- `-i`, `--instance NAME` chooses the instance when several are installed.
- `--dry-run` shows the change (and computed aliases for `add`) without
  writing the policy or helper links.
- `--json` gives machine-readable output for `status`, `list`, `add`,
  `remove`, `on` and `off`.
- `--force` allows adding a hard-linked file. This is unsafe: another hard
  link to the same inode can still open the data.

Paths are **guest paths** (the path as seen inside the Linux instance), not
host Termux paths. `/sdcard/...`, `/storage/emulated/0/...`, `/mnt/sdcard/...`
and `/storage/self/primary/...` refer to shared storage. Relative paths, `..`
and control characters are rejected. Root and critical system paths (`/proc`,
`/sys`, `/dev`, `/etc`, `/usr`, `/bin`, `/sbin`, `/lib*`, `/run`, `/tmp`,
`/boot`, `/var/lib/lfa`) are refused so a lock cannot make a session
unusable.

Symlinks inside the rootfs and shared storage are resolved inside the guest
mapping; links that escape a bind tree are refused. Locking a parent folder
covers nested locks (the nested entry is consolidated into the parent).
Adding a duplicate or a child of an already locked folder is an idempotent
no-op. Hard-linked regular files are refused unless `--force` is given.

## Policy storage

Each instance has one small host-side file:

```text
$PREFIX/var/lib/lfa/shield/<instance>.conf
```

It is written atomically, with directory mode `0700` and file mode `0600`:

```text
FORMAT=lfa-shield-v1
ENABLED=1
PATH=/home/tester/Private
PATH=/sdcard/My Documents/Taxes
```

The file is parsed line by line as data. It is **never sourced or `eval`'d**,
and path names may contain spaces, `$`, backticks or semicolons safely. Unknown
keys, malformed lines and invalid values are rejected.

## How enforcement works

At the next launch of an instance, `lfa_shield_flags` (called by
`pd_login_flags` and by the generated `terminal-linux`/`start-linux` wrappers)
adds proot `-b` bindings after the normal rootfs and storage binds. Each lock
overlays a host file that the Termux app cannot read, write or execute on top
of the locked guest path. On Android, `/data/system/packages.xml` is used as
the mask source; other candidates are tried, and if none is suitable a
mode-`000` fallback file is created under the shield state directory (marked
`mask_strong: false`). The original target is never moved, copied, modified or
deleted.

The mask is applied to **every known guest alias** of the target, not only the
path you typed:

- the canonical rootfs path;
- the rootfs host path exposed through proot-distro's `$PREFIX` bind
  (`$PREFIX/var/lib/proot-distro/.../rootfs/...`);
- shared-storage aliases `/sdcard`, `/storage/emulated/0`, `/mnt/sdcard` and
  `/storage/self/primary`;
- `/tmp` and its shared `$PREFIX/tmp` host alias;
- other host binds such as `$HOME`.

Paths containing spaces or `:` cannot be passed directly in a word-split proot
flag list, so those aliases use proot-dereferenced symlink destinations under
`<rootfs>/var/lib/lfa/shield/<instance>/`. These internal links are created
only for active paths and are cleaned up by `remove`, `off` and the next
launch. Most normal paths use direct bind destinations.

Read, write, execute, `chmod`, `unlink` and rename fail with permission
errors. A locked folder's contents are unreachable (`ENOTDIR`/`EACCES`).
Commands that need to bypass the guard do not exist by design.

## Status and JSON

```bash
lfa shield status -i ubuntu
lfa shield status -i ubuntu --json
```

`status` prints the instance, master state, path count, mask source and
whether it is strong, a restart warning when a running session is detected,
and per-path existence/type/aliases/hard-link warnings.

`--json` prints pure JSON:

```json
{
  "format": "lfa-shield-v1",
  "instance": "ubuntu",
  "enabled": true,
  "busy": false,
  "mask_source": "/data/system/packages.xml",
  "mask_strong": true,
  "paths": [
    {
      "path": "/home/tester/Private",
      "canonical": "/home/tester/Private",
      "exists": true,
      "type": "dir",
      "hardlinks": 0,
      "aliases": ["/home/tester/Private", "/data/data/.../rootfs/home/tester/Private"]
    }
  ]
}
```

`lfa shield list --json` returns a JSON array of locked paths. `on`/`off`
update the saved `ENABLED` flag and preserve all `PATH` entries.

## Applying changes and limits

- **New sessions only.** Proot bindings are fixed when a session starts.
  Running terminals, desktops, headless servers, `lfa serve`, guest sshd and
  recipe/doctor sessions keep their old view; open file descriptors stay open.
  Restart those sessions (`lfa stop -i NAME` / `lfa start -i NAME`, etc.).
  `status` warns when it sees a related proot/proot-distro process.
- **Guest only.** Termux and other Android apps run as the same app UID and can
  still read the same files directly through Android. This is not encryption,
  not disk protection, and not a security boundary against another process
  with the same UID.
- **Direct `proot-distro login` bypasses LFA.** Use `lfa shell`, `lfa start`,
  `lfa headless`, `lfa serve`, `lfa recipe`, `lfa doctor`, and other `lfa`
  commands so the shield flags are included. A direct `proot-distro login` does
  not call `pd_login_flags`.
- **Hard links:** another path to the same inode is not masked; lock files
  with a single link (the default refusal protects against this) or remove the
  extra link.
- **Renames outside the guard:** if something with host access (Termux/Android)
  moves or replaces a locked guest path, the lock follows the guest path, not
  the old inode. Symlink targets are resolved at add time.
- **Internal helper links** (`/var/lib/lfa/shield/<instance>/`) are visible
  inside the guest when a path with spaces/`:` is locked. They do not grant
  access to the target, but they do reveal the locked path name to the guest.
- Removing an instance (`lfa remove`) deletes its shield policy file. The
  policy is host-side state and is not part of snapshot/migration archives.
