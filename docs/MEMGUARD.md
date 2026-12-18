# Memory guardian

Android has no swap and its low-memory killer can kill Termux (and every
proot session) without warning. `lfa memguard` samples `/proc/meminfo`,
classifies available memory as `ok`, `low` or `critical`, logs transitions,
posts a Termux:API notification when available, and can optionally stop LFA
headless servers at the critical threshold. It never changes Android LMK
settings and never kills arbitrary processes.

## Commands

```bash
lfa memguard status                 # current sample, thresholds, guard state
lfa memguard status --json
lfa memguard check                  # exit 0=ok, 1=low, 2=critical
lfa memguard check --json --low-mb 1000 --critical-mb 500
lfa memguard start                  # background guardian, default action notify
lfa memguard start --low-mb 1000 --critical-mb 500 --interval 10
lfa memguard start --action stop-headless
lfa memguard logs                   # tail -n 50; --follow to follow
lfa memguard stop                   # stop, keep config and history
lfa memguard disable                # stop and remove all guardian state
```

`check` is a one-shot, script-friendly evaluation. Exit codes: `0=ok, 1=low, 2=critical`.

| Exit | Level | Meaning |
|---|---|---|
| `0` | `ok` | available memory is above the low threshold |
| `1` | `low` | available memory is at or below the low threshold |
| `2` | `critical`, or an invalid/missing memory source | below the critical threshold or could not read `/proc/meminfo` |

`check --json` prints one JSON object with `level`, `available_mb`,
`total_mb`, `low_mb`, `critical_mb`, `swap_total_mb` and `swap_free_mb`.
The `--low-mb` / `--critical-mb` overrides on `check` are temporary and are
not saved.

## Thresholds and levels

By default thresholds scale with `MemTotal`:

* **low**: 12% of total memory, at least 256 MiB;
* **critical**: 6% of total memory, at least 128 MiB.

`MemAvailable` is used when the kernel exposes it; if it is missing, LFA
falls back to `MemFree + Buffers + Cached`. All values are truncated to MiB.
Values are compared inclusively: `available <= critical` is critical,
otherwise `available <= low` is low, otherwise ok.

`start --low-mb N --critical-mb N` saves explicit absolute thresholds (0
means automatic), and critical must be lower than low. If only one threshold
is explicit, the other remains automatic; if an automatic critical threshold
would be greater than or equal to low, it is clamped to half of low.

## Guardian lifecycle

`lfa memguard start` writes a mode-`0600` config under
`$PREFIX/var/lib/lfa/memguard/` (directory mode `0700`) and launches a
detached internal monitor that samples every `--interval S` seconds
(default 10). State lives in the same directory:

| File | Purpose | Mode |
|---|---|---|
| `config` | `LOW_MB`, `CRIT_MB`, `INTERVAL`, `ACTION` | `0600` |
| `state` | latest `TIME`, `LEVEL`, `AVAIL_MB`, `TOTAL_MB`, thresholds, swap and PID | `0600` |
| `guard.pid` | monitor wrapper PID plus `/proc` start time | `0600` |
| `guard.log` | timestamped transition lines and relief actions | created by monitor |

The PID file stores the `/proc` start time as well as the PID; a recycled PID
or zombie is reported as stopped and the stale file is removed. `start` when
already running is a no-op unless `--restart` is passed; a failed launch is
reported with the log tail and leaves no PID file. `stop` is idempotent and
keeps config/log; `disable` removes the whole state directory.

Every level transition writes a state snapshot and a log line such as:

```text
[2026-12-18T09:12:04] LEVEL=low avail=683MB total=8000MB low=1000MB critical=500MB
```

When Termux:API is available and Android notifications are enabled, `low`
and `critical` transitions post a notification, and a recovery from
low/critical posts a recovered notification. `LFA_NO_ANDROID_NOTIFY=1`
disables those notifications.

`--action stop-headless` is an explicit opt-in relief action: when memory
reaches `critical`, the monitor stops LFA headless servers owned by this
prefix (using the same wrapper PIDs and guest-sshd cleanup as `lfa headless
stop`) and logs `relieved-instance=<name>` for each one. It does not stop
desktop sessions, terminals, guest sshd-only servers, or unrelated
processes. Leave the default `notify` action if you want the guardian to
observe and warn only.

## Honest limits

* This is a polling monitor, not an Android service or a kernel memory
  controller. A sudden allocation spike between samples can still trigger
  Android's low-memory killer; `memguard` cannot make Android provide swap,
  lower LMK aggressiveness, or keep Termux alive by itself (see §10.2 of the
  troubleshooting guide for the phantom-process settings).
* Notifications are best-effort through Termux:API and may be delayed while
  the API app sleeps or be disabled by the user.
* `--action stop-headless` relieves only LFA headless servers. It is not a
  general process killer and has no effect on desktops or other apps.
* Host tests use `LFA_MEMINFO_FILE` fixtures and fake `termux-notification`;
  real phone thresholds, notification delivery and Android LMK interaction
  depend on the device.
* `LFA_MEMINFO_FILE` and `LFA_MEMGUARD_ROOT` override the memory source and
  state directory for tests and unusual layouts.
