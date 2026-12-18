# Phone-as-server mode

`lfa serve` runs an installed distribution as a background server on the
phone: a headless keepalive login, an opt-in guest sshd on the instance's
slot port, the existing web-desktop share and an explicit wake-lock holder.
It is an orchestration layer over existing modules; it does not add a
daemon, a second configuration store or a new network stack. Guest SSH binds
`127.0.0.1` by default; `--lan` is the explicit opt-in to `0.0.0.0`.

```bash
# Start a keepalive server. SSH is enabled on loopback by default.
lfa serve start -i ubuntu
lfa serve status -i ubuntu
lfa serve status -i ubuntu --json

# Start without SSH, or with an explicit custom command.
lfa serve start -i ubuntu --no-ssh --command 'python3 -m http.server 8080'

# Guest SSH is loopback-only by default; --lan is an explicit opt-in.
lfa serve ssh on -i ubuntu
lfa serve ssh on -i ubuntu --lan     # warns: bound to 0.0.0.0
lfa serve ssh status -i ubuntu --json
lfa serve ssh off -i ubuntu

# Pairing details, host-key fingerprint and optional terminal QR.
lfa serve pair -i ubuntu
lfa serve pair -i ubuntu --json
lfa serve pair -i ubuntu --qr

# Web desktop share, logs and stop/disable.
lfa serve web on -i ubuntu
lfa serve web status -i ubuntu
lfa serve logs -i ubuntu --follow
lfa serve stop -i ubuntu
lfa serve wake status
lfa serve wake off
```

## Commands

| Command | What it does |
|---|---|
| `start` (`up`) | Save settings and start the instance's headless keepalive login; ensure and start its opt-in guest sshd unless `--no-ssh` |
| `stop` (`down`) | Stop the headless login, that instance's guest sshd and web desktop, and release only its `serve:<name>` wake-lock holder; keep SSH config/keys and the boot hook |
| `status` (`st`) [`--json`] | Show headless, SSH, web, wake-lock, battery/thermal, autostart and LAN-exposure state for one instance (`-i`) or all instances |
| `ssh [on\|off\|status]` | Enable/start the guest sshd (loopback unless `--lan`), disable and remove its state, or show its status (`--json`) |
| `web [on\|off\|status]` | Start the existing web-desktop share in the background (`on` accepts `lfa web start` options), stop it, or show its status (`--json`) |
| `pair [--qr] [--json]` | Print the SSH command/URI and host-key fingerprint for the guest sshd; `--qr` renders only the connection command with `qrencode` |
| `wake [on\|off\|status]` | Acquire the manual wake-lock holder, release all serve-held locks, or show holders (`--json`) |
| `enable [options]` | Start now (or with `--no-start` only write state) and write the Termux:Boot server hook |
| `disable` (`off`) | Stop everything for the instance and remove headless state, guest-SSH config/keys and the boot hook |
| `logs [--follow]` | Show the tail of the headless, guest sshd and web-desktop logs |
| `help` | Show usage |

Selection follows the other per-instance commands: with one installed
distribution `-i` may be omitted; with several, `-i NAME` is required.
`stop --all` and `disable --all` act on every installed instance and refuse
to combine with `-i`. `--all` on `start` is not supported.

`start` / `enable` options:

* `--no-ssh` starts only the keepalive login and stops that instance's guest
  sshd. It cannot be combined with `--lan`.
* `--lan` binds the guest sshd to `0.0.0.0` and prints a LAN-exposure warning.
  Without it, every `serve start` restores the loopback bind even if the slot
  was previously LAN-bound.
* `--wake` records a `serve:<instance>` wake-lock holder while the server is
  running; `stop` releases only that holder. With `enable --no-start`, the
  boot hook itself requests the wake lock at boot and no holder is recorded
  yet.
* `--root` runs the keepalive command as root; without it the configured
  guest user is used again on every start.
* `--user NAME` overrides the guest user (and clears root). `--command CMD`
  sets the guest command (default keepalive login `exec sleep 2147483647`).
* `--restart` stops the existing headless server first; `--no-start` with
  `enable` writes the hook and saves settings without starting.

## What is shared and what is new

Server mode composes existing state instead of copying it:

* **Headless keepalive** lives in `lfa headless` state under
  `$PREFIX/var/lib/lfa/headless/<instance>/` (0700 directory, config and PID
  files 0600). `serve start` saves SSH/LAN/root/user/command settings there
  and calls the headless starter; it never starts a desktop, X11, VNC or
  PulseAudio.
* **Guest sshd** uses the existing slot helpers: port `2200+N` (slot 1 is
  `2201`), host keys/config under
  `$PREFIX/var/lib/lfa/instances/<instance>.ssh/` (0700 directory, config and
  private key 0600), and the slot SSH config. If the guest has no sshd, the
  existing `lfa slots` helper installs `openssh-server` in that instance.
* **Web desktop share** delegates to `lfa web start -i NAME --detach` and
  its option set (`--bind`, `--port`, `--ws-port`, `--size`, `--fps`,
  `--encoder`, `--transport`, `--view-only`, `--http`, `--display`). It
  requires an X display that is already running; `serve start` does not start
  one. The passcode is generated/printed once by the web server and is never
  stored by serve mode; `web status` hides it. The web share is reachable on
  the LAN by design, so status warns while it runs.
* **Boot hook** is the existing headless hook
  `~/.termux/boot/lfa-headless-<instance>.sh`, not a second parallel hook.
  It requests `termux-wake-lock`, waits briefly and calls the headless
  starter.
* **Serve-specific state** is only the wake-lock holder list at
  `$PREFIX/var/lib/lfa/serve/wake.holders` (0700 directory, 0600 file).
  Valid holder tokens include `serve:<instance>` and `manual`.

## Pairing and host-key fingerprint

`lfa serve pair -i NAME` requires the instance's guest sshd to be enabled
(config present). It prints the host, port, user, bind address, fingerprint,
`ssh` command and `ssh://` URI. The fingerprint is computed with `ssh-keygen
-lf` from the instance's guest host public key (or private key if the public
file is missing). The SSH authentication is still the guest user's password
or `~/.ssh/authorized_keys`; the QR carries only the connection command, not
a password or key.

When the sshd is bound to `0.0.0.0`, `pair` uses the detected private LAN
address (if available), marks the note as LAN exposed and prints a warning.
The guest sshd config/keys are independent of Termux's own sshd on port
`8022`; this feature never changes Termux's sshd configuration or stops it.

`--qr` requires the Termux `qrencode` package (`pkg install qrencode`). If it
is missing, the command prints an error with the install hint and still
shows the plain connection details.

## Wake lock and battery hints

`serve wake on` adds the `manual` holder; `serve wake off` releases all serve
holds with `termux-wake-unlock` and removes the holder file; `serve wake
status` (or `status`) shows holders. Adding a duplicate holder does not call
`termux-wake-lock` again. Only the first holder actually acquires the lock;
removing the last holder releases it. If `termux-wake-lock` or
`termux-wake-unlock` is missing or fails, the command reports the error and
keeps the prior holder state so a stale lock is not recorded silently.

Status reads battery information best-effort with a short timeout from
`termux-battery-status` (Termux:API). It prints percentage, status, plugged
state and temperature, and warns when the battery is at or below 20% while
not charging or when the reported temperature is 45 C or higher. These are
read-only hints; serve mode does not control charging, thermal policy or
Android background restrictions.

## Security and honest limits

* Guest SSH is loopback-only by default. `--lan` binds it to `0.0.0.0`; there
  is no firewall, allowlist or connection limit, so use it only on a trusted
  network and stop sharing when done (see `lfa serve ssh off`).
* The web desktop share is also LAN-reachable and uses its own one-time
  passcode and self-signed HTTPS unless `--http` is chosen. Do not expose it
  on an untrusted network.
* `serve start` does not start a desktop, X11, VNC, PulseAudio or systemd
  service. The web share needs an already running display.
* Wake lock, battery and thermal information depend on Termux tools
  (`termux-wake-lock`/`termux-wake-unlock` and Termux:API
  `termux-battery-status`); without them the corresponding status shows
  unavailable and warnings are skipped.
* The status JSON is an inspection snapshot, not an atomic lock: processes can
  start/stop between the PID checks and output. PID files are checked for
  liveness and command-line/start-time evidence where the underlying helper
  supports it.
* `serve stop`/`disable` signal only recorded LFA PIDs for that instance via
  the headless/slot/web helpers; they never kill arbitrary processes or
  Termux's sshd on `8022`.
* `serve pair --qr` requires `qrencode`; the QR contains only the SSH command
  and does not replace guest authentication.
