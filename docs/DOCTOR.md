# Doctor and self-healing checks

`lfa doctor` (alias `lfa doc`) diagnoses common damage in an installed
instance and, with `--fix`, applies a small set of safe repairs. Diagnosis
is host-side and read-only: it reads the instance configuration, dpkg
database, rootfs paths and host display lock files without starting proot or
modifying the guest. It is separate from the original installer flag
`./install_linux.sh --doctor` and the manager menu's repair action, which
still call the legacy `repair_linux` apt/dpkg repair path.

```bash
lfa doctor -i ubuntu
lfa doctor -i ubuntu --json
lfa doctor -i ubuntu --fix --dry-run
lfa doctor -i ubuntu --fix
lfa doctor -i ubuntu --fix --yes     # allows destructive snapd/snap fixes
lfa doctor help
```

When more than one distribution is installed, `-i NAME` is required; with
one installed it is selected automatically. `lfa doctor` never touches
Termux's own sshd on `8022`, other instances or unrelated processes.

## Options and exit status

| Option | Effect |
|---|---|
| `-i, --instance NAME` | Choose the installed instance to inspect |
| `--fix` | Apply safe host repairs, skip destructive repairs without `--yes`, and run one guest repair script if needed |
| `--dry-run` | Print the report/plan without changing anything or calling proot; can be combined with `--fix` |
| `--json`, `-j` | Print one JSON object on stdout (guest output is logged, never printed) |
| `--yes`, `-y` | Confirm destructive fixes (purging an installed `snapd` and removing snap directories) |
| `help`, `-h`, `--help` | Show usage |

Exit status is `0` when no warning or error remains (all checks are `ok` or
`info`, or every problem was fixed in this run), `1` when a warning/error
remains or the instance is missing/rootfs is absent, and `2` for usage
errors such as an unknown option. Without `--fix`, any warning/error makes
the command exit `1`. With `--fix`, fixed issues are marked `[fixed]`; if a
warning/error remains, including manual fixes and destructive fixes skipped
without `--yes`, it still exits `1`. `--fix --dry-run` plans repairs, changes
nothing and exits according to the unfixed checks.

Text output starts with `Linux for Android doctor: <instance> (<distro>)`,
prints each check with a tag (`[ok]`, `[info]`, `[warn]`, `[error]`) and
suffix (`[fixed]`, `[would fix]`, `[skipped: requires --yes]`,
`[manual fix]`, `[fix failed]`), then a summary:
`Doctor result: ...; fixed N, remaining M.` When a real `--fix` leaves
nothing remaining it also prints `Repair complete.`.

## Checks

The checks run in this order. Severity `ok`/`info` does not affect the
result; `warning`/`error` does.

| Check | What is inspected | When it is not ok | Repair class |
|---|---|---|---|
| `dpkg_state` | Rootfs `/var/lib/dpkg` and `status` | Missing/unreadable status, a non-empty status with no `Package:` records, or a `reinstreq` status is an `error`; a distro without `var/lib/dpkg` is `info` | `safe` guest |
| `half_configured` | Package statuses in dpkg `status` | Any package not in `ok installed`, `ok config-files` or `ok not-installed` (for example `half-configured`) is an `error` listing up to five names; non-dpkg is `info` | `safe` guest |
| `statoverride_shim` | Rootfs `/usr/local/bin/dpkg-statoverride` | Missing, non-executable or not containing the proot-safe shim marker is an `error`; non-dpkg is `info` | `safe` host |
| `snap_leftovers` | dpkg `snapd` state and presence of `/snap` or `/var/lib/snapd` | No snapd package but snap directories is a `warning`; installed `snapd` is a `warning` explaining snaps cannot run in proot; broken/half-installed `snapd` is an `error` | Destructive for installed snapd or leftover directories (needs `--yes`); broken snapd is `safe` guest |
| `dbus` | Installed D-Bus packages, launch helper path and its registration/mode | Missing helper is `error` (`manual`); helper with no `dbus-daemon-launch-helper` statoverride row and mode not `4755`/`4754` is `error`; absent D-Bus or non-dpkg is `info` | `safe` guest (registers `root messagebus 4754`) |
| `stale_x_lock` | Instance slot `DISPLAY_NUM` (default `1`), `$PREFIX/tmp/.X<N>-lock` and dead PID | A lock whose PID is dead/empty is `error`; a live PID is `ok`; no lock is `ok` | `safe` host (removes lock and `.X11-unix/X<N>` socket) |
| `home_ownership` | Raw ownership under rootfs `/home/<USER_NAME>` (max depth 2) compared with the rootfs owner | Any path whose uid:gid differs from the rootfs owner's is an `error` showing the first mismatch; missing home or rootfs owner is `info` | `safe` host (chown back to the rootfs owner) |
| `desktop_missing` | Configured `DE`/`SERVER` and expected binaries | `xfce4-session`, `startlxde`, `mate-session`, GNOME (`gnome-shell` and `dconf`), or VNC (`vncserver`/`Xvnc`) missing is an `error` with a package-manager hint; CLI-only (`DE=none`) is `info` | `manual` |
| `disk_space` | `df -Pk "$PREFIX"` free space | Less than 256 MB is `error`; less than 1 GB is `warning`; unavailable is `info` | `manual` |
| `apt_sources` | `sources.list` and `sources.list.d/*.list` | A `deb http(s)://deb.debian.org/debian-security bullseye-security ` entry is an `error` (EOL Debian bullseye security host); non-dpkg/no files is `info` | `safe` host (rewrites the known entry to `archive.debian.org/debian-security bullseye-security/updates`) |

These are file/state checks, not a full system test. `desktop_missing`
checks for binaries, not whether an X server, VNC process, audio or GPU is
currently working; `disk_space` measures the Termux `$PREFIX` filesystem; and
`home_ownership` uses the rootfs owner as the baseline rather than emulating
proot's uid mapping.

## What `--fix` changes

With `--fix` (and no `--dry-run`), safe repairs are applied:

* Host-side safe repairs: copy `lib/dpkg-statoverride.sh` from the installed
  LFA runtime (`$LFA_DIR/lib` or `$PREFIX/lib/linux-for-android/lib`) to the
  rootfs `/usr/local/bin/dpkg-statoverride` with mode `0755`; remove a stale
  dead X lock and its socket; rewrite the known EOL bullseye-security source;
  and `chown` mismatched home paths back to the rootfs owner.
* If any safe guest repair or confirmed destructive repair is needed, one
  guest script is staged at `$PREFIX/tmp/lfa-doctor-fix.sh` (mode `0700`) and
  run through `proot-distro login ... INSTANCE --shared-tmp -- bash
  /tmp/lfa-doctor-fix.sh`. Its output goes to
  `$PREFIX/tmp/lfa-doctor-fix.log` (removed on success, kept on failure).
  The script uses `DEBIAN_FRONTEND=noninteractive`, removes dpkg statoverride
  rows referring to users/groups that are missing, writes the proot apt
  sandbox setting and a `policy-rc.d` exit 101, handles `snapd` according to
  confirmation, runs `dpkg --configure -a`, and registers the D-Bus helper
  with the proot-safe statoverride shim when D-Bus is installed and the
  `messagebus` group exists.
* Destructive fixes are only scheduled when `--yes` is given: purging an
  installed or broken `snapd` with `dpkg --purge --force-all`, pinning
  `snapd` to priority `-1` in `/etc/apt/preferences.d/99-proot-no-snap`, and
  removing `/snap` and `/var/lib/snapd`. Without `--yes`, installed snapd and
  snap leftovers are reported `[skipped: requires --yes]` and the command
  exits `1`.
* Manual findings (`desktop_missing`, `disk_space`) are never repaired
  automatically; they print a `hint:` with a package command or cleanup
  advice.
* `--fix --dry-run` produces the same report with `[would fix]` markers and
  the text `mode: dry-run (no changes made)`; it runs no host or guest fix.

The guest script returning success marks every guest-scheduled repair
`[fixed]` without a second audit pass, so run `lfa doctor` again afterward to
verify the final state. Safe host fixes are also best-effort. Those checks
capture the state of the filesystem/dpkg database as read at the start of the
run; nothing here is atomic with a running package manager, desktop or other
process.

## JSON output

`lfa doctor --json` writes a single JSON object to stdout (diagnostics and
guest output stay off stdout):

```json
{
  "instance": "ubuntu",
  "distro": "ubuntu",
  "rootfs": "/data/data/com.termux/files/usr/var/lib/proot-distro/installed-rootfs/ubuntu",
  "fix": false,
  "dry_run": false,
  "ok": true,
  "summary": {"ok": 7, "info": 3, "warning": 0, "error": 0, "fixed": 0, "remaining": 0},
  "checks": [
    {"id": "dpkg_state", "severity": "ok", "title": "dpkg state",
     "message": "dpkg status database is readable and consistent",
     "fix": "none", "fixed": false, "action": "none", "hint": ""}
  ]
}
```

`ok` is true when `summary.remaining` is zero. Each check has `id`,
`severity` (`ok`, `info`, `warning`, `error`), `title`, `message`, `fix`
(`none`, `safe`, `destructive`, `manual`), `fixed` (boolean), `action`
(`none`, `applied`, `planned`, `skipped`, `manual`, `failed`) and `hint`.

## Support bundle alias

`lfa support-bundle` is an alias for `lfa diagnostics`/`lfa diag` and writes
the redacted diagnostics archive (mode `0600`) for troubleshooting. It does
not run doctor; use it when reporting a problem with the checks or recipes.

## Security and honest limits

* Diagnosis is host-side and read-only by default; it does not start proot
  or run guest commands. `--fix` is the only mode that writes files or logs
  into the rootfs and invokes `proot-distro login`; `--dry-run` prevents all
  writes and guest calls.
* The guest repair script is fixed LFA code (not recipe/input shell); it
  still runs through guest `dpkg`/apt tools and assumes a Debian-style
  `dpkg` database. On non-dpkg distros the dpkg checks are informational and
  no guest repair is scheduled for them. The script does not back up
  `sources.list`, `statoverride` or package state, and its repairs depend on
  guest tools/network not being needed (package configuration is local; it
  does not install packages).
* Destructive snap fixes permanently remove `snapd`, its package pin and
  snap directories; `--yes` is required. `home_ownership` only inspects two
  directory levels and uses the host rootfs owner; it is not a general
  permission audit. `stale_x_lock` uses the slot `DISPLAY_NUM` if present and
  otherwise assumes display `:1`; it never kills a live PID.
* `doctor` does not fix desktop/display/network/audio/GPU runtime failures,
  does not reinstall missing desktop packages, does not free disk space and
  does not replace `lfa compat`, `lfa fix`, `lfa gpu`, or the legacy
  `./install_linux.sh --doctor`. It does not run `lfa recipe`, and recipe
  apply errors are reported separately (see [RECIPES.md](RECIPES.md)).
