# Feature center (`lfa features`)

`lfa features` is one place to see every LFA feature, its current local
state, and the canonical `lfa` command that enables, disables or inspects it.
It is implemented by `lib/lfa-features.sh` and is part of the main `lfa`
command, so it adds no daemon, background process, network service or
installation step.

The center is read-only until a toggle is confirmed. Status is computed from
local state files and configuration; it never starts a desktop or daemon,
never opens a network connection, never logs into a guest and never runs
`proot`. Enabling or disabling delegates to the existing canonical command
and does not keep a second copy of feature state.

## Modes

```bash
lfa features                  # interactive TUI on a TTY, plain list when piped
lfa features --plain           # script-friendly list with commands
lfa features --json            # JSON array for automation
lfa features --tui             # force the TUI (requires stdin and stdout TTYs)
lfa features -i NAME           # select the instance for per-instance features
lfa features --help            # usage, keys, groups and limits
```

- In a terminal, the default is the interactive TUI. If stdin or stdout is
  not a TTY (for example in a pipe or script), the default is `--plain`.
- `--plain` and `--json` never emit ANSI escapes.
- `--json` and `--plain` cannot be combined, and `--tui` cannot be combined
  with either.
- `-i NAME` must name an installed distribution. Without `-i`, the center
  targets the first installed instance in name order; per-instance rows show
  `no-instance` when nothing is installed. In the TUI, `i` cycles through
  installed instances.

## TUI

```text
LFA features  instance: ubuntu (1/1)
State / id                           Feature
----------------------------------------------------------------------
  [Services & switches]
> [enabled    ] shield          Guest path shield
  [enabled    ] bridge          Guest /proc bridge
  ...
----------------------------------------------------------------------
shield (enabled)  Lock guest paths for new LFA-launched sessions through proot binds.
  enable:  lfa shield on -i ubuntu
  disable: lfa shield off -i ubuntu
  status:  lfa shield status -i ubuntu
Keys: arrows or j/k move, PgUp/PgDn, Home/End | e enable, d disable, Space/Enter toggle
      / filter, c clear filter, i instance, r refresh, ? help, q or Ctrl-C quit
```

| Key | Action |
|---|---|
| `↑`/`↓` or `j`/`k` | Move selection |
| `PgUp`/`PgDn` | Move one page |
| `Home`/`End` | Jump to first/last decoded row in the current filter |
| `e` | Ask to confirm and run the selected feature's enable command |
| `d` | Ask to confirm and run the selected feature's disable command |
| `Space` or `Enter` | Toggle: disable when enabled, enable when disabled; for status-only rows show that no direct toggle exists |
| `/` | Filter by id, name, state, group or detail; type and press Enter, Esc cancels |
| `c` | Clear the filter |
| `i` | Cycle the selected per-instance target |
| `r` | Refresh every status from local state |
| `?` | Show the key help; any key closes it |
| `q` or `Ctrl-C` | Quit |

Toggling always shows the exact canonical command first:

```text
Confirm: run $ lfa shield on -i ubuntu  [y/N]
```

Only `y`/`Y` runs it. The command is executed with its argument vector (no
`eval` or shell string parsing) through `lfa`; its exit code and last output
line are reported in the footer. Status-only features (for example
`android`, `compat`, per-instance inspect rows and operations) have no
direct enable/disable command and say so instead of guessing.

### Terminal restore

The TUI switches to the alternate screen, hides the cursor and puts the
terminal in non-echo, non-canonical mode. A cleanup trap restores the saved
`stty` settings, shows the cursor and leaves the alternate screen on every
exit path: normal quit, `Ctrl-C`, EOF, `SIGINT`, `SIGTERM`, `SIGHUP` and
`SIGQUIT`. Temporary command-output files are removed at the same time.
There is no interactive mode when stdin or stdout is not a TTY; `--tui`
returns an error instead of emitting screen-control escapes.

## Groups and catalog

Every row has the JSON fields `id`, `name`, `category`, `scope`, `instance`,
`enabled`, `state`, `detail`, `enable_command`, `disable_command` and
`status_command`. `category` is `services`, `instance` or `tools`; `scope`
is `device`, `instance` or `operation`. Per-instance rows carry the selected
instance; device and operation rows carry `""`. `enable_command` /
`disable_command` are empty when the feature is status-only. Commands that
apply to an instance include `-i NAME`.

### Services & switches

| id | Scope | State source (read-only) | Commands |
|---|---|---|---|
| `shield` | instance | `$PREFIX/var/lib/lfa/shield/<instance>.conf` has `ENABLED=1` | `lfa shield on/off/status -i NAME` |
| `bridge` | device | disabled marker `$PREFIX/var/lib/lfa-bridge/disabled` absent | `lfa bridge on/off/status` |
| `ssh` | instance | `$PREFIX/var/lib/lfa/instances/<instance>.ssh/sshd_config` non-empty | `lfa ssh enable/disable/status -i NAME` |
| `headless` | instance | headless config or boot hook `~/.termux/boot/lfa-headless-<instance>.sh` present | `lfa headless enable/disable/status -i NAME` |
| `serve` | instance | boot hook plus guest SSH config, web share state or serve wake holder | `lfa serve enable/disable/status -i NAME` |
| `web` | instance | `$PREFIX/var/lib/lfa-web/<instance>.json` present | `lfa web start/stop/status -i NAME` |
| `codec` | instance | `$PREFIX/var/lib/lfa-codec/instances/<instance>` present | `lfa codec enable/disable/status -i NAME` |
| `gpu` | instance | instance config has `NEED_VIRGL="1"` | `lfa gpu on/off/status -i NAME` |
| `audio` | instance | `$PREFIX/var/lib/lfa/audio/instance-<instance>.conf` has `ENABLED=1` | `lfa audio enable/disable/status -i NAME` |
| `mic` | instance | `$PREFIX/tmp/lfa-microphone/state.conf` targets the instance | `lfa microphone start/stop/status -i NAME` |
| `camera` | instance | guest `/etc/ld.so.preload` contains the LFA camera shim | `lfa camera enable/disable/status -i NAME` |
| `usb_auto` | instance | `~/.config/linux-for-android/usb.conf` has `USB_TYPE_MODE=session` | `lfa usb auto on/off/status -i NAME` |
| `adb` | device | `~/.config/lfa/adb.conf` `ADB_AUTOSTART` (default `1`) | `lfa adb autostart on/off`, `lfa adb status` |
| `android` | device | any enabled capability in `~/.config/linux-for-android/android.conf` | status only: `lfa android status` |
| `compat` | instance | any enabled shim in `~/.config/linux-for-android/compat.conf` | status only: `lfa compat status -i NAME` |
| `storage` | instance | instance config `STORAGE_ANDROID` (default `1`) | `lfa storage android enable/disable/status -i NAME` |
| `display_watch` | instance | live PID in `$PREFIX/tmp/lfa-display/watch-<instance>.pid` | `lfa display watch on/off/status -i NAME` |
| `memguard` | device | `$PREFIX/var/lib/lfa/memguard/config` present | `lfa memguard start/disable/status` |
| `tailscale` | device | temporary `bin/tailscale` and a ready `spike-report.json` | `lfa tailscale start/stop/status` |
| `distcc` | device | `$PREFIX/var/lib/lfa/distcc/config.conf` present | `lfa distcc enable/disable/status` |
| `notice` | device | `~/.config/linux-for-android/preferences.conf` `START_NOTICE` (default `1`) | `lfa notice on/off/status` |

### Per-instance

| id | State source (read-only) | Notes |
|---|---|---|
| `backend` | instance config `SERVER` (`x11`, `vnc`, `both` or `none`) | inspect only; change with `lfa switch` |
| `autostart` | instance config `DO_AUTOSTART` and `AUTOSTART_SERVER` | enable uses `lfa autostart x11/vnc -i NAME`; disable uses `none` |
| `switch` | instance `SERVER` | inspect only; status shows the current backend |
| `display_profile` | `~/.config/linux-for-android/display/<instance>.conf` `PROFILE` | inspect only; set with `lfa display profile` |
| `recipes` | available | status `lfa recipe list` |
| `slots` | available | status `lfa slots list` |
| `snapshots` | available | status `lfa snapshot list -i NAME` |
| `migrate` | available | status `lfa migrate --help` |
| `bundle` | available | status `lfa bundle --help` |

### Tools & operations

`install`, `update`, `fix`, `doctor`, `scratch`, `appimage`, `diagnostics`,
`menu`, `shell`, `start`, `stop`, `remove`, `version` and `check-update` are
listed with state `available` and no enable/disable toggle. Their
`status_command` is the command's help entry (or `lfa version`), so the center
can point at them without running them during status.

## JSON schema

`lfa features --json` prints a JSON array. One row looks like:

```json
{
  "id": "shield",
  "name": "Guest path shield",
  "category": "services",
  "scope": "instance",
  "instance": "ubuntu",
  "enabled": true,
  "state": "enabled",
  "detail": "Lock guest paths for new LFA-launched sessions through proot binds.",
  "enable_command": "lfa shield on -i ubuntu",
  "disable_command": "lfa shield off -i ubuntu",
  "status_command": "lfa shield status -i ubuntu"
}
```

`enabled` is a boolean; `state` is one of `enabled`, `disabled`,
`available`, `configured` or `no-instance`. Dynamic details are appended in
brackets (for example `[backend=vnc desktop=xfce4]`). Hex escapes are used
for JSON strings.

## Limits and design choices

- **No duplicated state:** the center owns no state files, sockets or
  processes. Every value is derived from the module that owns the feature.
- **No bulk changes:** there is no enable-all or disable-all command or key;
  every toggle is confirmed individually for the selected row and instance.
- **No live probing:** status is file-based so it stays fast and read-only.
  A stale PID file is reported honestly (for example display watcher or
  memguard running status may differ from a live process check); running
  services should be confirmed with their own status command.
- **Shared hooks are reported conservatively:** `headless` and `serve` share
  the headless config/boot hook. `serve` additionally requires an SSH,
  web-share or wake-holder state; a `serve enable --no-ssh` setup with none
  of those can show as disabled even though the headless hook exists.
- **Multi-capability features are status-only:** `android` and `compat`
  require a capability id (`battery`, `location`, `systemctl`, `bwrap`, ...);
  the center shows whether any capability is enabled and points to the
  canonical status command rather than inventing a default toggle.
- **Instance default:** without `-i`, the first installed instance is used;
  use `-i NAME` or cycle with `i`. Global/device rows are unaffected.
- **Same guest-only shield caveat:** toggling `shield` only changes future
  LFA-launched sessions; see [SHIELD.md](SHIELD.md).
- **No privilege or safety changes:** the center does not bypass any
  confirmation, hard-link, network or Android-permission rule enforced by
  the canonical command it delegates to.
