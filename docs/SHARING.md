# Sharing files between distros

Each LFA distribution normally has its own root filesystem and its own home
directory. A file downloaded or created in one distro is invisible in the
others unless you copy it.

`lfa share` removes that copy step. When it is on, every guest gets:

| Guest path | Source on the phone | Use |
|---|---|---|
| `/shared` | `~/lfa-shared` in Termux | One folder for every distro |
| `/distros/<name>` | another instance's root filesystem | Read or edit one distro from another |

The current instance is never mounted into itself, and `/distros` only lists
the *other* installed instances. Nothing is copied, so a change written in one
place is immediately visible everywhere.

## Enable it

Sharing is **off by default**.

```bash
lfa share on
```

That creates `~/lfa-shared`, writes
`~/.config/linux-for-android/share.conf`, and adds a `Shared` shortcut to each
guest home. Open a new terminal, or restart a running desktop, to pick up the
mounts:

```bash
lfa shell -i debian
lfa start --desktop -i ubuntu --restart
```

Check the state at any time:

```bash
lfa share status
lfa share list
```

`lfa share list` shows the shared folder and every instance's guest path. Add
`--size` to include the on-disk size of each rootfs (slow on large images).

## Use it

Copy a file once, then read it from any distro:

```bash
# In Termux, or in any guest:
cp ~/Downloads/tool.tar.gz ~/lfa-shared/

# In another distro:
ls /shared
tar xf /shared/tool.tar.gz
```

Reach another distro directly:

```bash
ls /distros/debian/home/user/projects
cp /distros/ubuntu/etc/apt/sources.list ~/sources.list.bak
```

`lfa share path` prints the host path of the shared folder; `lfa share path
NAME` prints one instance's rootfs:

```bash
lfa share path          # /data/data/com.termux/files/home/lfa-shared
lfa share path debian   # .../installed-rootfs/debian
```

## Turn parts off

```bash
lfa share distros off   # keep /shared, drop /distros/<name>
lfa share distros on    # bring the other instances back
lfa share off           # drop both mounts
```

`off` keeps the files in `~/lfa-shared`; it only stops the mounts for new
sessions. A desktop that is already running keeps its mounts until it exits.

## Read-write, not read-only

proot has no read-only bind option, so `/distros/<name>` is writable. That is
useful for editing configs, but it also means a mistake is a real change to
that distro. Treat another distro's `/etc`, `/usr`, and package database as
that distro's own:

- Do not run two distros' package managers against the same rootfs at once.
- Do not delete files under `/distros/<name>` unless you mean to change that
  distro.
- For documents, prefer `/shared`. It is a plain folder and cannot break a
  guest.

Files keep the ownership they have inside the source distro. proot maps the
Android app uid to guest root, so you can normally read and write them as the
guest user; `chmod` inside another rootfs may not stick for Android's storage
rules, but normal files in a rootfs are fine.

## Isolated instances

An instance installed with Android or external storage disabled runs proot
with `--isolated`. Sharing is still opt-in and explicit: `lfa share on` adds
only `/shared` and `/distros/<name>`, not the rest of Termux. `lfa share off`
returns the instance to its isolated view on the next login.

## Interaction with Android storage

`/shared` and `/distros` are separate from `/storage/emulated/0`. Sharing does
not change the Android or SD-card policy; use `lfa storage` for those.

## Troubleshooting

**`/shared` or `/distros` is missing**

The mounts are applied at login. Open a new terminal (`lfa shell`) or restart
the desktop. Check that the toggle is on:

```bash
lfa share status
lfa share on
```

**A distro is missing from `/distros`**

Only instances with a readable rootfs are mounted, and the instance you are
currently inside is excluded. Check the list:

```bash
lfa share list
```

**A file in `/shared` has the wrong owner or cannot be executed**

`/shared` is on the Termux filesystem, not Android shared storage, so `chmod`
works. If the file came from `/storage/emulated/0`, copy it into `~/lfa-shared`
first; Android mounts that tree `noexec` and ignores `chmod`.

**A running desktop does not see a new mount**

Mounts are fixed when the session starts. Restart it:

```bash
lfa start --desktop -i NAME --restart
```

## Commands

```
lfa share                  status
lfa share on | off         enable or disable both mounts
lfa share distros on|off   toggle only /distros/<name>
lfa share list [--size]    shared path and per-instance guest paths
lfa share path [NAME]      host path of the shared folder or one rootfs
lfa share help             full help
```
