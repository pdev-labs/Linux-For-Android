# Tailscale userspace spike (temporary only)

Tailscale normally needs `/dev/net/tun` or Android's VpnService. Inside
proot neither is available. Tailscale's **userspace networking** mode
(`tailscaled --tun=userspace-networking`) runs as an ordinary Termux user
without a kernel TUN device and without claiming Android's VPN slot.

This branch deliberately keeps everything in a **temporary** directory,
`$PREFIX/tmp/lfa-tailscale-test` (override: `LFA_TAILSCALE_ROOT`). That
includes the binaries, downloaded files, `HOME`/XDG dirs, `TMPDIR`, state,
socket, logs, PID and report. It does not install `tailscale`/`tailscaled`
into `$PREFIX/bin`, add packages, touch Termux:API, modify Termux's sshd, or
create a persistent service. Run the spike and verify the temporary setup
before considering a persistent install.

## Commands

```bash
lfa tailscale status                 # temp root/daemon/spike summary; --json
lfa tailscale doctor                 # architecture, tools, report, isolation
lfa tailscale spike                  # download/verify + temp userspace spike
lfa tailscale start                  # start temp tailscaled after a ready spike
lfa tailscale stop                   # stop the temp tailscaled
lfa tailscale login --auth-key ...   # tailscale --socket ... up ARGS
lfa tailscale serve --bg http://127.0.0.1:8080
lfa tailscale clean                  # stop and remove the temp root
```

## Which binaries the spike downloads

Tailscale's official static Linux tarballs do **not** work for the CLI in
Termux: the Linux build is compiled with `GOOS=linux`, so its Go
`os/exec.LookPath` reaches `faccessat2`, which Android's seccomp policy
rejects with `SIGSYS: bad system call`. On the real phone the official
`tailscaled` started, but `tailscale version`/`status`/`serve` crashed at
init. The spike therefore resolves the **Termux/Android build** from
`bropines/tailscale-termux-cli` (upstream Tailscale with Termux/Android
patches):

```text
https://github.com/bropines/tailscale-termux-cli/releases/latest/download/SHA256SUMS
https://github.com/bropines/tailscale-termux-cli/releases/latest/download/tailscale-<asset>
https://github.com/bropines/tailscale-termux-cli/releases/latest/download/tailscaled-<asset>
```

| CPU (`uname -m`) | Internal arch | Release asset suffix |
|---|---|---|
| `aarch64`/`arm64` | `arm64` | `aarch64` |
| `armv7l`/`armv8l`/`arm` | `arm` | `arm` |
| `x86_64`/`amd64` | `amd64` | `x86_64` |
| `i386`/`i686` | `386` | `i686` |

Both loose binaries are downloaded into the temp root, checked against the
64-hex SHA-256 entry for each asset in the release's `SHA256SUMS` using
`sha256sum` (or `shasum -a 256`), and only then moved to `<root>/bin/`
(mode 0755). A missing/malformed/mismatched checksum fails `spike` before
anything is staged.

For offline/tests, `LFA_TAILSCALE_TARBALL=/path/to/archive.tgz` supplies a
tarball containing `tailscale` and `tailscaled`; `LFA_TAILSCALE_BASE_URL`
points the download at a mirror with the same three file names. Neither
option installs anything.

The Termux/Android build is a third-party release of upstream Tailscale
source, not an official Termux package (Termux has no `tailscale` package).
It reports itself to the control plane as `App=tailscale-cli`,
`DeviceModel=Termux`; review that before using your tailnet. The official
static release remains useful as evidence for the SIGSYS limitation, not as
the CLI staged by this spike.

## What `spike` does

Everything happens under the temporary root:

1. creates `<root>` (`0700`) with `bin/`, `run/`, `state/`, `home/`, `tmp/`
   (all `0700`), downloads the release binaries or uses the local tarball,
   verifies checksums, and stages `tailscale` and `tailscaled` in `<root>/bin/`.
2. reads the temp binary version (first line of `tailscale version`).
3. starts the temporary daemon with isolated environment variables:

   ```text
   HOME=<root>/home
   XDG_CONFIG_HOME=<root>/home/.config
   XDG_CACHE_HOME=<root>/home/.cache
   XDG_DATA_HOME=<root>/home/.local/share
   XDG_STATE_HOME=<root>/home/.local/state
   TMPDIR=<root>/tmp

   tailscaled --tun=userspace-networking \
       --state=<root>/state/tailscaled.state \
       --socket=<root>/run/tailscaled.sock
   ```

4. checks the local API with `tailscale --socket=<root>/run/tailscaled.sock
   status` under the same isolated environment (a logged-out response such
   as `Logged out.` still proves the local API is reachable), checks
   `tailscale ... serve --help` and records `tailscale ... serve status`, and
5. stops the test daemon again before returning, leaving binaries, state,
   logs, downloaded checksum list and report under the temporary root only.

The spike writes `<root>/spike-report.json` (mode `0600`) with fields
`format` (`lfa-tailscale-spike-v1`), `root`, `temp_home`, `temp_tmp`, `arch`,
`version`, `binary_mode` (`temp-only`), `userspace_networking`, `downloaded`,
`daemon_started`, `api_ok`, `serve_help_ok`, `serve_status_reachable`,
`auth_required`, `live_serve_verified`, `ready`, `error`, `api_output` and
`serve_status`. `spike` returns success only when the download/checksum
staging succeeded, the daemon started, the local API answered, and the
`serve --help` check passed.

## Starting and inbound serve

`lfa tailscale start` refuses to run unless `<root>/spike-report.json` says
`"ready": true`. It starts the temporary `tailscaled` with the same
userspace-networking/state/socket arguments and isolated environment, and
writes `<root>/tailscaled.pid` (PID plus `/proc` start time).
`lfa tailscale login` passes arguments to `tailscale --socket ... up`;
authentication prints/opens Tailscale's login flow and depends on the user's
account. `lfa tailscale serve ARGS` is a passthrough to
`tailscale --socket ... serve`, for example:

```bash
lfa tailscale start
lfa tailscale login
lfa tailscale serve --bg http://127.0.0.1:8080
lfa tailscale serve status
```

Without a login, `serve --bg http://127.0.0.1:8080` reaches the daemon and
returns `Logged out.` (exit 1) and writes no serve config. After login, test
the published URL from another device.

`stop` signals only the recorded temporary wrapper, removes the PID/socket
and keeps state; `clean` stops it and removes the whole temporary root.
`login` and `serve` require the temporary daemon to be running. Termux's own
sshd on `8022` and any real `/dev/net/tun` or Android VPN state are untouched.

## Temporary layout

| Path under `$PREFIX/tmp/lfa-tailscale-test` | Purpose |
|---|---|
| `bin/tailscale`, `bin/tailscaled` | staged executables (temporary, mode 0755) |
| `download/SHA256SUMS` | release checksum list (downloaded assets are moved to `bin/`) |
| `dist/` | extracted offline test tarball, when used |
| `home/` | isolated `HOME`/XDG dirs for temp Tailscale logs/cache/config |
| `tmp/` | isolated `TMPDIR` for temp processes |
| `state/tailscaled.state` | Tailscale state |
| `run/tailscaled.sock` | local API socket (mode 0700 parent) |
| `tailscaled.pid` | running temp daemon PID + `/proc` start time |
| `tailscaled.log`, `spike.log` | daemon/temporary logs |
| `spike-report.json` | machine-readable result of `spike` (mode 0600) |

No `/dev/net/tun` is needed. Nothing is written to `$PREFIX/bin` by the
tailscale commands themselves (only LFA's small feature helper script is
installed by `lfa fix`/launchers like other modules), and no Tailscale state
or logs are written into the real Termux home (`~/.local/share/tailscale`,
`~/.cache/Tailscale`) during the temp spike.

## Honest limits

* This branch is a **temporary** spike: there is no persistent install,
  boot hook, service manager entry, or Android VPN/VpnService integration.
  Closing Termux/reboot removes the daemon and `$PREFIX/tmp` contents.
* A successful spike proves the verified Termux/Android binaries run,
  userspace-networking starts, and the local API/serve command exist. It
  does **not** log in to a tailnet or prove inbound `tailscale serve`
  connectivity; `auth_required` is true and `live_serve_verified` is false
  unless the user performs `login` and `serve` with their own Tailscale
  account and tests from another device. Calling `serve --bg ...` while
  logged out only proves the CLI reaches the daemon and reports `Logged out.`.
* Userspace networking is a SOCKS5/proxy mode for outbound access and
  `tailscale serve` for inbound HTTP(S); it does not provide a kernel TUN
  interface for arbitrary apps. Download, DNS and daemon behavior still
  depend on Android's background limits (see §10.2 of the troubleshooting
  guide).
* The Termux/Android build comes from `bropines/tailscale-termux-cli`, a
  third-party packaging of upstream Tailscale. Checksums are verified
  against that release's `SHA256SUMS`, but this is not an official Termux or
  Tailscale package and no persistent installation is done here.
* Host tests use fake tarballs/binaries and a local `file://` release mirror;
  real download/checksum/daemon/CLI behavior must be run on the phone inside
  the temporary root before any persistent installation is considered.
