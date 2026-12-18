# Instance slots and guest SSH

Each installed distribution gets a stable numeric slot. The slot owns the
runtime resources that used to be hardcoded to display `:1`, VNC port `5901`,
PulseAudio port `4713` and SSH port `2201`, so two instances can run at the
same time without fighting over one X display or TCP port.

The first instance keeps the historical defaults. Every other instance takes
the next free slot when its state file is first written.

## Slot layout

| Resource | Slot `N` | Slot 1 (default) |
|---|---|---|
| X display | `:N` | `:1` |
| VNC TCP port | `5900+N` | `5901` |
| PulseAudio TCP port | `4712+N` | `4713` |
| Guest SSH TCP port | `2200+N` | `2201` |
| Guest `XDG_RUNTIME_DIR` | `/tmp/xdg-<user>-<instance>` | same, per instance |
| Host Pulse runtime dir | `$PREFIX/tmp/lfa-pulse-<instance>` | same, per instance |
| State file | `$PREFIX/var/lib/lfa/instances/<instance>.env` | same |

Allocation uses an atomic `mkdir` lock in `$PREFIX/var/lib/lfa/instances/`.
A live allocator is awaited; a lock whose recorded PID is gone is cleared, and
an old lock without a PID is expired after 30 seconds. Existing slot files are
kept stable even if other instances are added or removed. `lfa slots clean`
removes state for distributions that are no longer installed; `--force` also
removes orphaned guest-SSH directories and stale locks.

```bash
lfa slots list                 # table for every installed instance
lfa slots list --json          # machine-readable slot fields
lfa slots show ubuntu          # one instance, including runtime paths
lfa slots clean                # remove orphaned slot files
lfa slots clean --force        # also orphaned SSH state and stale locks
```

The same fields appear in `lfa status -i NAME` and `lfa status --json`: slot,
display, VNC port, Pulse port, Pulse server, SSH port and XDG runtime dir.
`lfa start`/`start-linux` uses the instance display and ports for Termux:X11,
VNC, the desktop session and the guest setup xstartup. `stop-linux` stops only
that instance's PulseAudio server and guest sshd and clears only that slot's
stale X socket and lock. The live VNC port check is per slot; a listener on the
slot port is reported instead of being adopted as this instance's display.

The existing per-instance config file still holds the desktop user
(`USER_NAME`), and its value is used to build the XDG runtime path. For a
single instance nothing changes: the first slot is `:1`, `5901`, `4713` and
`2201`.

## Termux SSH versus guest SSH

Termux has its own SSH server on port `8022`. LFA does not change, stop or
configure it. The optional guest SSH server is a separate process inside one
proot-distro instance, on that instance's slot port (`2201 + N - 1`), and is
disabled until you opt in.

```bash
lfa ssh status -i ubuntu       # text; add --json for scripts
lfa ssh enable -i ubuntu       # install openssh-server if needed, write keys,
                               # start sshd on 127.0.0.1:2201
lfa ssh start -i ubuntu        # start using existing state
lfa ssh stop -i ubuntu         # stop this instance's guest sshd
lfa ssh disable -i ubuntu      # stop and remove config, host keys and PID files
lfa ssh enable -i ubuntu --lan # bind 0.0.0.0 instead of loopback
```

State lives under `$PREFIX/var/lib/lfa/instances/<instance>.ssh/` (mode 0700;
`sshd_config` and the ed25519 host key are mode 0600) and is bound into the
guest at `/tmp/lfa-ssh` only while the guest sshd runs. The generated config
uses:

* `Port` = the instance's slot SSH port (`2201`, `2202`, ...);
* `ListenAddress 127.0.0.1` by default; `0.0.0.0` only with an explicit
  `--lan` (config is rewritten and the daemon restarted when the bind changes);
* public-key authentication plus password authentication for the normal
  guest user; root may log in with a key only (`PermitRootLogin
  prohibit-password`); `UsePAM no`, `AuthorizedKeysFile .ssh/authorized_keys`;
* an ed25519 host key stored on the host side of the bind and a PidFile at
  `/tmp/lfa-ssh/sshd.pid`.

The default loopback bind is reachable from Termux on the same phone:

```bash
ssh -p 2201 dev@127.0.0.1
```

From a PC without `--lan`, forward the port over Termux's SSH server:

```bash
ssh -N -L 2201:127.0.0.1:2201 -p 8022 u0_aNNN@PHONE_IP
ssh -p 2201 dev@127.0.0.1
```

`--lan` makes the guest sshd listen on the phone's network interfaces. Use it
only on a trusted network, or keep the default loopback and forward through
Termux's own SSH server. When a slot port is already held by another process,
`lfa ssh start` refuses and names the port; it never connects to the foreign
listener or kills it. Stopping one instance touches only its own wrapper PID
and PID file.

If the instance was started with `lfa ssh enable` (or has an enabled config),
`start-linux` runs the guest sshd on desktop start. It is never started by
autostart for a disabled instance, and `stop-linux` stops it for that instance.

## Honest limits

* A guest sshd is proot, not a host-service integration: it runs only while
  its proot wrapper is alive, and stops with the instance's `stop-linux` or
  `lfa ssh stop`. It does not survive a Termux process kill or reboot.
* Installing `openssh-server` runs the guest package manager and needs free
  space and network. If the guest has no supported package manager, `lfa ssh
  enable` reports that and leaves the instance untouched.
* Password logins depend on the guest user's password; keys work through
  `~/.ssh/authorized_keys` in the guest. Root login is deliberately key-only.
* `--lan` exposes the guest sshd to the network without TLS or a proxy. The
  port is derived from the slot, not configurable independently; change the
  slot only by removing and reallocating it while the instance is stopped.
* Slot ownership is stored in `$PREFIX/var/lib/lfa/instances/`. Deleting that
  directory while instances are installed resets their displays and ports on
  the next run; stale X sockets or listeners on the old ports are not killed
  automatically and must be stopped first.
* Running more than one desktop at once still depends on the phone's RAM and
  Android process limits; slots remove LFA's accidental collisions, not
  Android's memory pressure.
