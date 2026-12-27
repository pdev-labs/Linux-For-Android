# Android CI

LFA's host suite (`tests/test-all.sh`) proves the shell logic with stubs. This
page describes the other half: running LFA on **real Android emulators** so a
release does not depend on manual phone testing.

## What runs, and when

| Tier | Workflow | Trigger | Scope | Approx. jobs |
|---|---|---|---|---|
| PR smoke | `android-e2e.yml` | PR touching the installer, launchers, tests or CI | CLI, VNC, X11, Both/switch, older-Android opt-in/fallback, software probe | 6 |
| Weekly reduced | `android-matrix.yml` | Sunday 02:00 UTC | every distro, every desktop, Android version sweep, switch, software | ~23 |
| Full matrix | `android-full.yml` | manual, sharded | every valid distro × desktop × backend × API level | ~674 |

The full matrix is deliberately **not** nightly. It is large, slow and
flaky by nature; shard it and run it before a release.

Generate any matrix locally:

```bash
python3 tests/generate-android-matrix.py --mode smoke --format list
python3 tests/generate-android-matrix.py --mode reduced --format json
python3 tests/generate-android-matrix.py --mode full --shard 0 --total-shards 8 --format json
```

Only combinations LFA claims to support are generated. Older-Android
combinations use the `legacy` scenario, which verifies the one-time warning,
the safe VNC default, explicit X11 opt-in/fallback, and that VNC still starts.

## How a scenario works

```text
GitHub runner
  └─ Android emulator (KVM, x86/x86_64)
      ├─ install pinned Termux debug APK
      ├─ launch Termux once so it extracts its bootstrap
      ├─ run bootstrap over `adb shell run-as com.termux`
      ├─ install openssh and start sshd
      ├─ adb forward tcp:8022 -> device 8022
      ├─ copy the repository over scp
      ├─ run tests/termux-e2e.sh over ssh
      ├─ adb forward tcp:5901 -> device 5901
      ├─ run a real RFB handshake + framebuffer probe
      └─ collect logs, diagnostics and a screenshot
```

Why SSH and not `adb shell input text`: typing into the Termux UI is slow and
race-prone. `run-as` is used only for the bootstrap, then SSH carries the
long-running installs. The Termux **debug** APK is required because `run-as`
only works for a debuggable package.

Some emulator images cannot resolve names from inside apps. The harness
starts a forward proxy on the runner and exposes it on the device loopback
with `adb reverse tcp:8899 tcp:8899`, then points Termux and apt at
`http://127.0.0.1:8899`. This does not depend on the emulator's user-mode
network or its resolver, and it avoids the `10.0.2.2` timeouts seen on hosted
runners. The apt proxy profile also sets `APT::Sandbox::User "root"` so the
download methods run as the app user, which is the only user Android gives
socket access to.

Android 7/8 images need one more step before any of that works. Their
kernels refuse `socket(AF_INET)` to a process that is not in the `inet`
group, and `adb shell run-as` clears supplementary groups, so the bootstrap
failed with `socket (13: Permission denied)` and then `Unable to locate
package`. Android 10 dropped the kernel check, which is why only API 24/26
were affected. For API < 29 the harness builds a small `lfa-appexec` helper
with the runner's NDK (the disk cleanup keeps the NDK on those jobs), switches
adbd to root on the userdebug image, and
runs Termux as its own uid with `inet` (3003) and `everybody` (9997)
restored. This is a CI workaround only: a Termux launched from the Android
launcher already carries those groups.

The guest needs the same proxy: the current proot-distro
does not inherit Termux's environment, so LFA forwards `http_proxy`,
`https_proxy`, `all_proxy` and their uppercase forms to every login with
`--env`. Without that, `apt-get update` exits 0 with empty indexes and the
install fails later with `Unable to locate package`.

The reverse proxy is not reachable from every image: a guest can get the
variables and still see `Connection failed [IP: 127.0.0.1 8899]` while the
direct network works. The generated setup script therefore probes the proxy
from inside the guest once and unsets it when the connection fails. A proxy
that accepts the TCP connection but cannot fetch (an upstream `408 Request
Timeout`) is dropped after the first repository-update failure and the update
is retried direct. Either way a bad proxy falls back to the direct route
instead of failing every apt call.

The scenario runs the installer over SSH. `pkg upgrade` can upgrade openssh
and restart the daemon, dropping that session halfway through the install, so
the installer skips the Termux upgrade when `SSH_CONNECTION` is set. The
bootstrap has already refreshed the packages, and `LFA_FORCE_TERMUX_UPGRADE=1`
overrides the skip for a deliberate upgrade.

The bootstrap is normally extracted by the Termux app on first launch. Some
emulator images leave it half-installed (the app process is killed, a native
library fails to load, or a dialog is never dismissed). The pinned APK also
contains the same bootstrap zip as `lib/<abi>/libtermux-bootstrap.so`;
`install-termux.sh` extracts it through `run-as`, recreates the symlinks from
`SYMLINKS.txt`, and runs the second-stage script. APK downloads retry with
backoff and fall back to the authenticated GitHub API when the release CDN
returns 502/504.

### What `tests/termux-e2e.sh` checks

- `lfa install`, `list`, `status`, `version`, `notice`, `compat`, `android`
- the manager config values, not just exit codes
- real VNC server on `5901`, `Xvnc` process, desktop session process, and a
  session log without fatal errors
- real Termux:X11 `:1` socket, `termux-x11` process, desktop process, and
  `xdpyinfo` inside the guest
- Both install → start VNC → stop → start X11 → stop → switch to VNC with
  `--remove-old`
- on SDK < 26: one compatibility warning with recommendations, VNC defaults, and explicit X11/Both opt-in/fallback checks
- compatibility shims: enable `systemctl`, verify the guest file, disable it
- diagnostics bundle creation (when enabled)
- optional software install and launch probes (`tests/software-probe.sh`)

### Real framebuffer check

A listening port is not proof that a desktop drew anything. The host-side
`vnc-probe.py` performs the RFB handshake, authenticates with VNC auth,
requests a raw framebuffer update, and fails if the frame is black or has
fewer than four colours. It uses `pycryptodome` if available and otherwise
falls back to `openssl`'s DES implementation.

## Android versions

| API | Android | Role |
|---|---|---|
| 21/22 | 5.0/5.1 | best effort, off by default; current Termux may refuse to install |
| 23 | 6.0 | canonical legacy target |
| 24/25 | 7.0/7.1 | boundary: modern Termux, **no** Termux:X11 or GNOME |
| 26 | 8.0 | minimum for X11 and GNOME |
| 29 | 10 | older modern |
| 31 | 12 | phantom-process changes |
| 33 | 13 | stable default |
| 34 | 14 | current restrictions |
| 35 | 15 | new |
| 36 | 16 | newest |

API 24/25 used to be treated as "modern" and were offered X11. LFA now keeps
`IS_LEGACY` (Termux package cutoff, SDK < 24) separate from
`X11_SUPPORTED` (SDK >= 26). The CI includes boundary scenarios so this
cannot regress silently.

## Pinned downloads

The workflow never downloads `latest` at runtime.

| Artifact | Version | Where |
|---|---|---|
| Termux debug APK, API >= 24 | `0.118.3` | `.github/scripts/android/install-termux.sh` |
| Termux debug APK, API < 24 | `0.118.0` (last Android 5 build) | `.github/scripts/android/install-termux.sh` |
| Termux:X11 debug APK | nightly `1.03.01` with a pinned SHA-256 | `.github/scripts/android/install-termux-x11.sh` |

The Termux releases publish a `sha256sums` asset; the digests are copied into
the script. The Termux:X11 release uses the moving `nightly` tag, so the
script verifies the digest and fails loudly when upstream moves. That failure
is the signal to review and bump the pin in one PR.

API 21/22/23 use Termux 0.118.0; API 24+ uses 0.118.3. A single "latest"
APK would make the legacy jobs fail before the installer even runs. Legacy
jobs are also the most fragile: their Termux repositories are archived, and a
dead mirror fails `pkg update` before LFA starts. The logs and
`lfa-diagnostics.tar.gz` artifact are there to tell those failures apart from
installer bugs.

APKs are cached with `actions/cache`; the cache key includes the pinned
versions.

## Reproducing a scenario locally

Prerequisites: Linux with `/dev/kvm`, Android SDK platform tools, an emulator
system image and Python 3.

```bash
# Boot the emulator yourself, then:
export ANDROID_SERIAL=emulator-5554
export TERMUX_API_LEVEL=33 TERMUX_ARCH=x86_64
bash .github/scripts/android/install-termux.sh
bash .github/scripts/android/install-termux-x11.sh
bash .github/scripts/android/start-termux-ssh.sh

tar -czf /tmp/lfa-repo.tar.gz --exclude=.git .
scp -i "$RUNNER_TEMP/termux-ssh/id_ed25519" -P 8022 /tmp/lfa-repo.tar.gz termux@127.0.0.1:
ssh -i "$RUNNER_TEMP/termux-ssh/id_ed25519" -p 8022 termux@127.0.0.1 \
  'rm -rf ~/lfa && mkdir ~/lfa && tar -xzf ~/lfa-repo.tar.gz -C ~/lfa'

ssh -i "$RUNNER_TEMP/termux-ssh/id_ed25519" -p 8022 termux@127.0.0.1 \
  'cd ~/lfa && LFA_E2E_DISTRO=debian LFA_E2E_BACKEND=vnc bash tests/termux-e2e.sh'
```

On a real phone with Termux and SSH already running, only the last command is
needed:

```bash
cd ~/lfa
LFA_E2E_DISTRO=debian LFA_E2E_DESKTOP=xfce4 LFA_E2E_BACKEND=vnc \
  bash tests/termux-e2e.sh
```

## Runner disk

The hosted `ubuntu-24.04` image carries an Android NDK, dotnet, CodeQL, and
Docker images that the scenario does not use. The reusable workflow deletes
them before creating the AVD and uses an 8 GiB data partition. The emulator
refuses to start when its userdata image cannot fit (`Not enough space to
create userdata partition`), so the cleanup is part of the scenario, not an
optimization.

## Known gaps

GitHub-hosted emulators are x86/x86_64 and use software GPU rendering. They
do not cover:

- ARM64-only vendor builds (VS Code ARM64, Firefox ARM64 tarball, Antigravity)
- real ARM64 package availability
- Android 5/6 frozen Termux repositories in full (API 23 is the reliable
  target; API 21/22 are best effort)
- OEM phantom-process killers and battery policies
- real GPU, audio, thermal and performance behaviour
- real camera, Bluetooth, USB and sensor hardware
- same-phone adb Wireless debugging pairing (`lfa adb`); the emulator is
  reached by the runner's adb, not by an adb server inside the emulated phone,
  so the pairing dialog, rotated ports, and OEM loopback behaviour need a real
  device
- wired OTG (`lfa adb otg`). A hosted emulator has no USB host controller and
  no Termux:API app, so `termux-usb` enumeration, the USB-permission dialog,
  the target RSA prompt, replug and hub behaviour need two real phones

Those remain device checks. A self-hosted runner with a phone attached would
close most of the gap, but it is not required for the emulator matrix.

The workflow also does not claim that the **phone GPU** is used. VirGL
accelerates rendering in the emulator only when the emulator image and host
support it; the compatibility page documents GPU compute as unavailable.
