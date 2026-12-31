# Test report for v1.7.1

> Current development suite: `PASS=4369 FAIL=0`.

## Unified `lfa` command surface, 2026-12-27

`lfa` is now the only installed session and manager command. The classic
generated wrappers (`start-linux`, `stop-linux`, `terminal-linux`, `linux`,
`switch-linux`, `autostart-linux`) are removed; `lfa start`, `lfa stop`,
`lfa shell`, `lfa switch`, and `lfa autostart` execute in `install_linux.sh`
and `lib/lfa-session.sh` through the thin `lfa` wrapper. `lfa start` opens the
interactive start menu unless `--desktop` is passed; `--desktop`, boot hooks,
backend restarts, and non-interactive runs stay silent. `lfa shell` defaults
to the user account; `-r/--root` selects root and `-u/--user` selects user.
Installs, upgrades, `lfa fix`, and menu 12 remove stale classic wrappers,
refresh the runtime and shortcuts, and rewrite old boot hooks to
`lfa start --desktop`.

Host coverage was updated and extended in Y1, N, Y4, Y18, Y29, Y40, and Y22
for wrapper removal, boot-hook rewriting (including literal `$PREFIX` hooks),
default/root shell modes, moved runtime checks, and share fixtures. A full
section-by-section host run passed `PASS=4369 FAIL=0`; no physical-device
rerun was performed for this change.

## Older Android warning and opt-in policy, 2026-12-27

Android versions below 8 (SDK 26) now get one compatibility warning per run
instead of repeated banners or hard refusals. It recommends Alpine Linux or
Debian bullseye with VNC and software rendering on Android 5/6, and Debian or
Ubuntu with VNC and software rendering on Android 7.0/7.1. Safe defaults stay
selected, GNOME stays unavailable, and saved `SERVER="x11"`/`"both"` configs
are no longer clamped.

Interactive guided/classic setup still offers Termux:X11, Both, VirGL, and
modern-glibc distros on Android 5/6, and menu 14 offers Termux:X11/Both, but
selecting an experimental option shows a `Try anyway?` confirmation (default
No). Explicit CLI choices
(`lfa install --backend x11|both`, `lfa switch`, `lfa autostart`) print the
warning once and proceed. `--remove-old` keeps VNC installed as a fallback on
Android < 8, failed Termux:X11 package installs leave VNC/configuration intact,
and `lfa start` warns and attempts X11 instead of refusing up
front, reporting the log path and `lfa switch vnc -i NAME` if the packages are
missing.

Host stub coverage was updated and extended in G, H, H2, I, N5, Y6, Y7 and new
Y49 (warnings once, recommendations, guided experimental confirmations, VirGL
and X11 package attempts, failed-install fallback, saved-config preservation,
and lfa start warning/attempt). The Oppo A37fw and other physical Android 5/6
hardware were not re-run for this policy change; the host suite is
`PASS=4352 FAIL=0`.

## Round-4 Android 5.1.1 legacy simulation, 2026-12-26

Third real-user walkthrough on the host Termux environment, forcing the
Android 5.1.1 (SDK 22) legacy path with a PATH `getprop` shim and a fresh
legacy Debian bullseye/XFCE/VNC instance (`r4x`, installed in 17m25s through
proot-distro v4.2.0). Every CLI and feature area was exercised, defects were
fixed, and each fix has regression coverage (Y8, Y14, Y27, Y32, Y37, Y40,
Y48; 24 new checks). The full suite is `PASS=4310 FAIL=0`.

| Area | Defect found | Fix |
|---|---|---|
| Legacy install | A failed `proot-distro install --override-alias INSTANCE IMAGE` fell back to the default alias (for example `bullseye`), then setup ran against the missing requested instance | Retry the requested alias once, never install under the wrong name, and fail clearly when the rootfs was not created; legacy proot-distro source builds also remove their temporary tree and archive |
| Fresh Debian bullseye locales | `locales` was left half-configured because its postinst ran `update-locale` against the caller's environment before the locale existed | Preseed `locales` debconf values, run its install with a neutral `LC_ALL=C LANG=C` environment, and finish with `dpkg --configure -a`; live `lfa doctor --fix` then reported 10 ok/0 error |
| VA-API driver on legacy FFmpeg | The guest driver did not build on Debian bullseye: `<drm/drm.h>` include path, a label declaration, and FFmpeg 4.3 surface attributes (`VAGenericValue.type == 0`); `export.c` had the same include issue | Use `<drm.h>`, fix the declaration/include, and accept the legacy surface-attribute type; live `lfa codec test` matched hardware and software MD5 output |
| Scratch cleanup | `lfa scratch clean --all --force` and stale cleanup removed the tree but left daemonised VNC/proot processes and guests alive | Kill processes tied to the session tree, their descendants, the session's VNC display from its pidfile, and Termux:X11; pass the instance through monitor, stale, stop, and force-clean paths; live start plus force-clean removed the tree, proot, and VNC/XFCE |
| Web doctor | `lfa web doctor --bind ADDR` rejected the option while its own output told users to use it | Accept and validate `--bind`, report `[ok] bind address: ADDR`, and suggest `--bind` only when no address was supplied |
| Legacy snapshot/bundle archives | Archiving a rootfs whose `/dev` placeholder is mode 000 failed; restoring could also skip volatile directories or mask permissions under umask 0077 | Pass `--ignore-failed-read` to snapshot/bundle tar creation, recreate missing `proc`/`sys`/`dev`/`run`/`tmp` on restore, and extract with `--preserve-permissions`; live snapshot, bundle, and migrate create/verify/restore/delete passed |
| Compat target naming | `lfa compat status/enable/disable` reported or used `installed-rootfs` as the instance name on legacy layouts | Resolve the legacy instance name from the rootfs path; live `-i r4x` status and messages now name `r4x` |
| Shield enforcement | `lfa_shield_flags` emitted `-b`, which proot-distro 4.2.0 does not accept (it requires `--bind`) | Emit `--bind`; live flags denied guest reads of a masked file and `.bashrc`, direct login without flags still read it, and `shield off`/`remove` cleared the flags |

### Real-user checks and cleanup

- **Legacy platform**: host SDK was faked to 22; SDK-22 refusals for `x11`, `both`, `gpu` behaved as documented; the Debian bullseye XFCE VNC instance installed under the custom name and ran with VNC.
- **Feature pass**: CLI status/list/features/slots/doctor/compat/storage/display/audio/camera/usb/bridge/shield/gpu/codec/web/headless/ssh/serve/mic/memguard/adb/android/notice/tailscale/distcc/appimage/update/diagnostics, scratch sessions, snapshots, bundles, migration, recipes, and compat shims (`loginctl`, `upower`, `snap`, `bwrap`, Vulkan, OpenCL) were exercised live; Web desktop start/login/MJPEG/WebCodecs/stop, VNC/XFCE start/stop, codec decode/play, battery bridge, and serve SSH pairing/stop worked after the fixes above.
- **Archives**: snapshot and bundle create/info/verify/restore/delete on the ~1.2 GB legacy rootfs succeeded, as did migrate export/verify/import and cleanup of the smoke targets.
- **Host restoration**: stopped the codec daemon, VNC/scratch leftovers and adb server; removed `r4x`, legacy proot-distro artifacts, round-4 temp/state files and backups from the host; restored pre-round runtime, launcher, config, boot and LFA state. `lfa list` again shows only `temp-test-wireless` and `ubuntu`; the pre-existing active `ubuntu` proot PID 31521 stayed alive.
- **Honest limits**: the Oppo A37fw was still unreachable, so SDK 22 was simulated on the host Termux rather than on that phone; the Vivo FTDI hardware recheck remained blocked; host Termux mirror metadata errors still affect `pkg`, not guest apt.

## Round-3 real-user hardening, 2026-12-26

Second real-user walkthrough on the host Termux environment using a fresh
Debian 12/XFCE/VNC instance (`r3x`, installed in 14m49s), exercising the CLI
and every feature area, fixing the defects found, and re-verifying with new
regressions (Y47, 66 checks). The full serial suite is `PASS=4286 FAIL=0`.

| Area | Defect found | Fix |
|---|---|---|
| Option parsing across modules | Missing values for legacy options (for example `-i`, `-o`, `--port`, `--rate`, `--peer`, `--engine`, `--display`) shifted the next argument, looped, or failed without a usage error | Added missing-value exit-2 guards to 181 handlers across 17 modules; `version`, `check-update`, `list`, `notice`, and `diagnostics` now reject unexpected arguments/options |
| Shield default state | A fresh instance with no policy file reported shield enabled while `lfa features` showed it disabled; `shield add` wrote the default state | Missing policy now loads as disabled; the first `shield add` auto-enables the policy, while an explicit `shield off` stays off after later adds; status shows the effective state and JSON matches |
| Web desktop on VNC | Xtigervnc uses the guest `/home/<user>/.Xauthority`; Termux-side `lfa web` preflight/server/ffmpeg ran outside proot without `XAUTHORITY`, so display probes failed and captures could not authenticate | Resolve the guest Xauthority from the instance rootfs and pass it to display probes, screen-size lookup, and the detached server/ffmpeg environment; retry the display probe briefly because VNC opens its port before the cookie is ready |
| Web start race | Running `lfa web doctor` immediately after `lfa start` reported display not running even though VNC was listening | The Xauthority-aware display probe retries briefly during startup before declaring the display dead |
| Codec instance state | `lfa_codec_pid`/`lfa_codec_start` refreshed the legacy global state and cleared the instance selected by `-i`, so `codec test/status` lost the target instance | Preserve the selected instance/user across state refresh; added regression coverage |
| Codec decode self-test | `ffmpeg` in `lfa codec test` read stdin, consuming scripts piped to bash or callers' input | All self-test ffmpeg invocations use `-nostdin`; verified live hardware decode matched software decode on `r3x` |
| Bridge status | `lfa bridge status` did not show whether new sessions were disabled | Status now prints `state: enabled|disabled` in text/JSON paths |
| CLI archive/feature options | Snapshot/bundle/migrate/scratch/serve/distcc/camera/audio/microphone/display/containers/adb/usb paths silently accepted incomplete options in some handlers | Covered by the module-wide missing-value guards and Y47 CLI validation cases |

### Real-user checks and cleanup

- **CLI and lifecycle**: `lfa list/status/slots/features/doctor`, `--json` forms, install, recipe apply/export/validate, `ssh enable/status/disable`, `headless start/status/logs/stop/enable/disable`, `diagnostics`, `snapshot create/list/verify/delete`, `display profile/status/detect`, `audio enable/disable` (live PulseAudio/AAudio), `containers setup/status/disable`, `camera enable/status/disable`, `share`, `storage`, `bridge on/off/status`, `gpu status/off`, `autostart none`, and `lfa start/stop` with live VNC.
- **Codec**: built and enabled the guest driver, started the daemon, confirmed `lfa codec test` matched hardware/software MD5 output, ran `--probe`, then stopped and disabled cleanly.
- **Web desktop**: logged in with the printed passcode over HTTP, received a valid JPEG over the MJPEG WebSocket and an Annex-B H.264 frame over the WebCodecs WebSocket; server log recorded viewers joining/leaving without X11 auth errors.
- **Archive and backup paths**: created and verified a 730 MB bundle and 746 MB migration archive, created/verified snapshots; snapshot cleanup removed the test snapshot.
- **Host restoration**: restored runtime `lib/linux-for-android` (including `install_linux.sh`), `$PREFIX/bin`, config/shortcuts, boot hooks, and `lfa`/`lfa-codec`/`lfa-bridge` state from the pre-round backup; removed `r3x` container, snapshots, web/codec/audio/bridge state, test logs and temp files; stopped the real host adb server that the saved adb autostart launched during the live check; `lfa list` again shows only `temp-test-wireless` and `ubuntu`, the pre-existing active `ubuntu` proot session stayed alive, and a recursive scan found no `r3x` leftovers.
- **Honest limits**: the Oppo A37fw was unreachable; the Vivo FTDI hardware recheck was blocked by an intermittently absent device; host Termux mirror metadata failures affected `pkg` but not the guest apt install. Browser UI rendering was validated through the real login and WebSocket frame paths rather than a graphical browser.

## Audit and real-user hardening, 2026-12-25

Follow-up guided-install walkthrough and code audit on the Debian/XFCE host
environment. Each fix has regression coverage in `tests/test-all.sh` (Y46 and
updated assertions); the suite had `4220` checks at that pass.

| Area | Defect found | Fix |
|---|---|---|
| Guided install menu | Choosing Install / Re-install after a completed guided install reused leftover globals and failed with `container already exists` | Clear setup answers and instance globals before `install_linux` from the menu |
| Termux:X11 dependency | A failed `termux-x11-nightly` package install printed "Use VNC instead" but continued with `SERVER="x11"` and no VNC guest packages; an already-present package was reinstalled | Skip installation when the binary already exists, flag a real failure, and fall back to VNC before guest configuration; adjust autostart server |
| CLI display | `lfa display` was routed to the Wayland `lfa wd` command | Route `display` to the display-profile command and keep `wd` separate |
| Feature center | Web enable blocked the TUI; failures in delegated commands aborted the TUI under `set -e` or consumed raw terminal input; long output lost URL/passcode lines | Run `web start %I --detach`, guard delegated commands with `LFA_NONINTERACTIVE=1` and `/dev/null` stdin, keep diagnostic summary lines |
| Feature center | Legacy conf-only `installed-rootfs` stubs appeared as instances; Android showed disabled with only open/share enabled; custom web state dir ignored | Match `pd_instances` rootfs detection, include open/share in Android state, honor `LFA_WEB_STATE_DIR` |
| Web desktop | `lfa web status` could discard state without stopping an orphaned `go2rtc` child | Kill the recorded orphan before removing stale state |
| Guest SSH stop | Stale/recycled PIDs and unrelated `sshd` processes from pidfiles could be signalled | Validate live non-zombie wrapper identity and guest sshd cmdline/config path; clean stale pidfiles without killing |
| Headless remove | Removing an instance killed only the wrapper, leaving proot/guest descendants | Stop the whole process tree through `lfa_headless_stop_instance` |
| Audio preference | A failed `lfa audio enable` deleted the previous working preference | Back up and restore the old config, then re-apply the old working preference when possible |
| Codec decode test | A failed hardware/software decode aborted the function under `set -e`/`pipefail` instead of reporting the diagnostic | Guard both decode pipeline assignments with `|| true` |
| Option parsing | Missing option values in web/audio/headless/codec/features paths shifted silently or exited without a usage error | Return exit code 2 with a `Missing value` error |
| Stale regression assertions | VNC stop escalation and distcc guest PATH-probe expectations did not match the current hardened code | Updated assertions to current tree-kill and guest-PATH command forms |

## Desktop environments on the Oppo A37fw, 2026-12-23

Verified on the Oppo A37fw (Android 5.1.1, SDK 22, aarch64, 2 GB RAM,
proot-distro 4.2.0, Alpine 3.18 / Debian bullseye) over the hotspot SSH
connection, with the active `debian-0900` fixture and Termux sshd on port
`8022` left untouched. Only one test instance was installed at a time and
removed after testing to stay within the ~2.6 GB free budget.

| Check | Result |
|---|---|
| Alpine 3.18 XFCE (VNC) | **phone-verified**: installed in 2m38s (220 MB), VNC on `5901`, RFB screenshot at 1280x720 showed wallpaper, desktop icons, top panel clock and bottom dock; removed afterwards |
| Alpine 3.18 MATE (VNC) | **phone-verified after fix**: the original `MATE_PKG` (only `mate-desktop mate-session-manager marco mate-settings-daemon dbus`) started `mate-session` with no panel, file manager, terminal or fonts, leaving a black screen with a tofu dialog. `MATE_PKG="mate-desktop-environment dbus-x11 font-dejavu"` installed in 7m46s (760 MB); the screenshot showed the full MATE panel, desktop icons and wallpaper |
| Debian bullseye LXDE (VNC) | **phone-verified after fixes**: `apt-get install lxde` pulled 745 packages and took ~46 minutes (1.9 GB rootfs), too heavy for routine use on a 2 GB phone. The first start failed with `Invalid geometry 1280x720n!`; `proot-distro` v4 wraps each login argument in single quotes, breaking the embedded `printf 'geometry=%s\n'` and writing `geometry=1280x720n`. Writing the geometry with `echo geometry=$RESOLUTION` fixed VNC startup. The panel/desktop then did not appear because lxsession ignored its LXDE autostart file under proot; XDG autostart entries (`lfa-lxde-panel.desktop`, `lfa-lxde-desktop.desktop`) start `lxpanel` and `pcmanfm --desktop`, the wallpaper helper waits for pcmanfm and caps its `--set-wallpaper` client with `timeout`, and lxpolkit is disabled (it only shows a "No session for pid" dialog in proot). Final screenshot showed the Debian wallpaper, desktop icons and LXDE panel; the stack (`Xtigervnc`, `lxsession`, `openbox`, `lxpanel`, `pcmanfm`) used ~103 MB RSS total; removed afterwards |
| Alpine 3.18 CLI (`--desktop none`) | **phone-verified**: installed in 1m28s (32 MB rootfs); guest reported Alpine `3.18.4`, uid `10164(user)`, working `apk` and `/home/user`; removed afterwards |
| Cleanup and limits | **phone-verified**: test instances, logs and copied source removed; `lfa list` shows only the untouched `debian-0900`; 2.6 GB free on `/data`; no leftover test proot processes and Termux sshd stayed on `8022`. Debian's `lxde` metapackage is much heavier than Alpine's minimal XFCE or a CLI-only install; on 2 GB devices prefer XFCE/CLI or LXDE only after trimming packages |

## Release assets, 2026-12-19

Host verification of the Actions-only release pipeline. The builder is run by
GitHub Actions on tags, rolling pushes and alpha dispatches; the host suite
runs the same script to check what it emits.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=1201 FAIL=0` (63 Y42 checks) |
| Full tar.gz | complete tree with `install_linux.sh`, `lib/`, `docs/RELEASING.md`, `tests/test-all.sh`, `scripts/release/build-assets.sh`; no `.git`, keys, preferences or logs |
| Full zip | same member set as the full tar.gz |
| Minimal tar.gz | installer, `lib/`, `plugins/`, `assets/`, `web/`, `codec/`, README, LICENSE, AUTHORS; excludes `docs/` and `tests/` |
| Compatibility installer | `install_linux.sh` copy; documented as incomplete without `lib/` |
| Checksums | `SHA256SUMS` lists every asset and `sha256sum -c` passes |
| Determinism | two builds of the same commit produce identical `SHA256SUMS` |
| Tamper check | builder `--verify` accepts the built set and rejects a modified archive |
| Extracted minimal | `install_linux.sh --version` matches the installer and `--help` prints usage |
| Workflows | `release.yml` triggers on `v*`, runs the suite, builds, publishes with `--latest`, uploads the set, verifies after upload, supports `dry_run`; `rolling-release.yml` and `alpha-release.yml` stay `--latest=false`; `ci.yml` builds and verifies the assets and uploads them as run artifacts |
| Repo hygiene | no archives, `dist/` or checksum files are tracked; `dist/` is ignored |
| GitHub Actions CI (run `50522910529`, PR #14) | `shellcheck`, `bash -n`, the full host suite (`PASS=1201 FAIL=0`) and the `release assets` job all passed; the job built the full/minimal/zip/installer set in the runner and uploaded it as the `release-assets` artifact |
| Downloaded CI artifact | `SHA256SUMS` verified with `sha256sum -c` after download |
| Phone (`temp-test-wireless` over sshd) | copied the CI-built minimal archive and `SHA256SUMS` into `$PREFIX/tmp/lfa-release-test` (mode `0700`), verified the checksum, extracted, `install_linux.sh --version` printed `Linux for Android Manager 1.7.1`, `--help` printed usage, every `lib/*.sh` passed `bash -n`; temp directory removed; active proot PID `31305`, sshd PID `4958` and port `8022` untouched |
| Publishing workflows | **not run live yet**: `release.yml` and `alpha-release.yml` are dispatchable only after they land on `main`; the next green `main` push and the first `v*` tag exercise rolling and stable |

## Instance slots, 2026-12-17

Host verification of `lfa slots`, slot-aware `lfa start`/`lfa stop` runtime
helpers, PulseAudio startup, and opt-in guest SSH, followed by phone
verification in `temp-test-wireless`.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: `PASS=1943 FAIL=0`; Y29/Y29b cover slot help/CLI, single-instance historical defaults (`:1`, `5901`, `4713`, `2201`), multi-instance slots, status/list/show JSON, atomic lock concurrency, stale-lock recovery, orphan clean and `--force`, per-slot PulseAudio runtime/ports/stop isolation, guest sshd config/keys/permissions, loopback default, `--lan` opt-in, status/start/stop/disable, occupied-port refusal, opt-in autostart, display/VNC/web/codec/GPU slot helpers, runtime wiring, and slot documentation |
| Runtime deployment on the phone | **phone-verified**: runtime `install_linux.sh` and changed `lib/*.sh` copied to `$PREFIX/lib/linux-for-android`, `lfa fix -i temp-test-wireless` refreshed the `lfa start`/`lfa stop` runtime with slot loading, per-slot Pulse/VNC/display handling and SSH autostart, and copied `lfa-slots.sh` to `$PREFIX/bin` |
| Slot allocation on the phone | **phone-verified in `temp-test-wireless`**: the CLI-only container kept slot 1 (`:1`, VNC `5901`, Pulse `4713`, SSH `2201`, `/tmp/xdg-tester-temp-test-wireless`, state file mode 0600) while the other installed `ubuntu` instance received slot 2 (`:2`, `5902`, `4714`, `2202`); `lfa slots show`, `slots list --json`, `lfa status --json` and `slots clean` reported the mapping without touching `ubuntu` processes |
| Guest sshd opt-in on the phone | **phone-verified in `temp-test-wireless`**: `lfa ssh status` was disabled first; `lfa ssh enable -i temp-test-wireless` detected no guest `/usr/sbin/sshd`, installed Debian `openssh-server` 10.0p1-7+deb13u4 noninteractively, wrote `sshd_config` (`Port 2201`, `ListenAddress 127.0.0.1`, `/tmp/lfa-ssh` host key/PID path, `PermitRootLogin prohibit-password`), host key and config with mode 0600 under the 0700 state dir, and started the guest `/usr/sbin/sshd` on loopback. The first attempt exposed an implementation bug: Termux's own `sshd` is reachable inside proot at `$PREFIX/bin/sshd`, so `command -v sshd` had selected Termux's server instead of the guest's; the fix checks only `/usr/sbin/sshd`, `/usr/bin/sshd` and `/usr/local/sbin/sshd` and generates keys with the Termux host `ssh-keygen` (explicit guest path as fallback). The fix was redeployed and re-verified on the phone |
| Real guest login | **phone-verified**: a temporary ed25519 key added to the guest `/root/.ssh/authorized_keys` (then removed) logged in through `ssh -p 2201 root@127.0.0.1` with `StrictHostKeyChecking=no`; the session printed `guest-login-ok`, `uid=0(root)`, hostname `localhost`, and `/usr/sbin/sshd`; `sshd.log` recorded the accepted ED25519 key and disconnect |
| Stop, cleanup, autostart, Termux SSH | **phone-verified**: `lfa ssh stop` closed port 2201, removed wrapper/sshd PIDs and kept config/keys; sourcing `lfa-slots.sh` and calling `lfa_slots_ssh_autostart` restarted the enabled instance on 2201; `lfa ssh disable` removed the `.ssh` state directory and closed the port; autostart for a disabled instance was a no-op with no state; `lfa slots clean` reported no orphans. The test session stayed connected to Termux sshd on port 8022 throughout, and the guest listener bound only `127.0.0.1:2201` |
| Honest limit | Per-slot PulseAudio start/stop and `--lan` config/bind behavior were host-verified with stubbed `pulseaudio` and the fake proot/listener; the phone run did not restart the user's PulseAudio server and did not start two real desktops simultaneously (slot separation was verified through state allocation and templates). Guest password login for `tester` was not attempted because that password was not available; public-key guest login as root was verified, and Termux's sshd on `8022` was untouched |

## Headless server, 2026-12-18

Host verification of `lfa headless` and its launcher/state integration
(`feat/headless-server`).

| Check | Result |
|---|---|
| Host tests (Y30/Y30b, 107 checks) | **host-verified**: Y30/Y30b cover help/CLI usage, safe default status JSON, background `proot-distro login` with configured user and no X11/VNC/Pulse arguments, state directory/files permissions, PID liveness and `/proc` start-time guard, idempotent start, logs, text/JSON status and list, `--lan` opt-in refusal, custom command and `--ssh` slot guest sshd, stop killing only the wrapper and guest sshd, stale PID cleanup, immediate-exit failure/log reporting, `--no-start`, boot hook content/mode, saved preferences on restart, disable cleanup, invalid option/instance/user handling, and documentation/links. Full-suite integration is rerun on the final branch |
| Runtime deployment on the phone | **phone-verified**: runtime `install_linux.sh` and `lib/lfa-headless.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-headless.sh` to `$PREFIX/bin` |
| Headless lifecycle on the phone | **phone-verified in `temp-test-wireless`**: `lfa headless start -i temp-test-wireless --command 'echo phone-headless-ok; sleep 300'` created the 0700 state dir, started the proot login as `tester`, logged `phone-headless-ok`, and reported the live PID in status JSON; `lfa headless logs` showed the output and `stop` killed the wrapper; `--ssh` started the guest sshd on loopback port 2201 (`ssh status` running, port open), and `stop` closed 2201 while keeping SSH config; `enable --no-start` wrote the executable `~/.termux/boot/lfa-headless-temp-test-wireless.sh` hook and status reported `autostart:true`, then `disable` removed the hook and state directory; `lfa ssh disable` cleaned the SSH state; the active `ubuntu` proot session stayed alive and no headless guest wrappers remained |
| Honest limit | Host tests use a fake `proot-distro` and fake sshd listener; phone verification used short-lived custom commands and the existing CLI-only container, so a real long-running service, reboot/Termux:Boot startup, and Android signal-9 behavior were not exercised. No desktop/X11/VNC/Pulse process was started by headless mode |

## Memory guardian, 2026-12-18

Host verification of `lfa memguard` (`feat/memguard`).

| Check | Result |
|---|---|
| Host tests (Y31/Y31b, 94 checks) | **host-verified**: fixtures cover help/CLI usage, `check` ok/low/critical exit codes 0/1/2 and JSON, explicit/auto thresholds and floors, missing-`MemAvailable` fallback, invalid option/threshold/missing-meminfo errors, status text/JSON, guardian start/stop/idempotence/restart, state/config/PID permissions, transition log/state/notification updates for ok→low→critical→ok (with fake `termux-notification`), logs, stale PID cleanup, `--action stop-headless` relieving only a fake headless server while leaving an unrelated process alive, disable cleanup, and documentation/links |
| Runtime deployment on the phone | **phone-verified**: runtime `install_linux.sh` and `lib/lfa-memguard.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-memguard.sh` to `$PREFIX/bin` |
| Memory status and monitor on the phone | **phone-verified in `temp-test-wireless`**: real `/proc/meminfo` status/check reported `level: ok`, `available_mb: 3313`, `total_mb: 7504`, auto thresholds `900/450 MB` and swap values; with `LFA_MEMINFO_FILE` fixtures and `LFA_NO_ANDROID_NOTIFY=1`, the monitor started as a live PID with interval 0.2s, logged `LEVEL=ok` → `LEVEL=low` → `LEVEL=critical` → `LEVEL=ok` at 1953/683/390/1953 MB, updated status JSON (`running:true`, last level/available), stopped cleanly, and `disable` removed the state directory; the active `ubuntu` proot session remained alive |
| Honest limit | Real notifications and `--action stop-headless` on the phone were not triggered (no real memory pressure was induced; notifications were suppressed to avoid disturbing the device); those paths are host-verified with fixtures/stubs. The guardian is a polling tool and cannot prevent sudden memory spikes or change Android LMK settings |

## Instance bundles, 2026-12-18

Host verification of `lfa bundle` (`feat/bundle`).

| Check | Result |
|---|---|
| Host tests (Y32/Y32b, 92 checks) | **host-verified**: tiny fixture rootfs and crafted archives cover help/CLI usage, create default/custom/force/no-state output, mode `0600`, exact outer members, JSON/text info, checksum verification, tampered archive rejection, unknown outer member rejection, unsafe inner (`../`) path rejection before extraction, restore of files/symlinks/executable bits and guest config, display/headless preference restore under the target name with `AUTOSTART=0` and no PID/log/boot hook, existing-target refusal and untouched data, `--force` replacement plus old slot/SSH cleanup and no leftover backup, `--no-state` create/restore, error paths, and documentation/links |
| Runtime deployment on the phone | **phone-verified**: runtime `install_linux.sh` and `lib/lfa-bundle.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-bundle.sh` to `$PREFIX/bin` |
| Bundle lifecycle on the phone | **phone-verified with temporary fixture instances** (`bphonesrc`/`bphonedst`, removed afterward): created a mode-`0600` bundle whose outer members were exactly `manifest.json`, `rootfs.tar.gz`, `lfa-config.tar.gz`; `info --json` parsed with format `lfa-bundle-v1` and 64-hex checksums; `verify` passed; a tampered copy was rejected; restore recovered file content, symlink and executable bit, restored display/headless configs mode `0600` under the target name with `AUTOSTART=0` and no boot hook; re-restore refused and left existing data untouched; `--force` restored the original content; cleanup trap removed all fixtures; the real `ubuntu` proot session stayed alive |
| Honest limit | Phone verification used a tiny fixture rootfs, not a full-size rootfs bundle; full-size archive/verify/restore time and cross-device storage behavior were not measured. Bundles are not encrypted and `--force` replaces the target without merging |

## Tailscale userspace spike, 2026-12-18

Host verification of the temporary-only `lfa tailscale` spike (`feat/tailscale`).

| Check | Result |
|---|---|
| Host tests (Y33/Y33b) | **host-verified (116 checks)**: fake tarball/binaries and a local `file://` release mirror cover help/CLI/doctor, temp-root-only staging (no persistent binary/state), SHA-256 verification and tampered-checksum refusal, isolated `HOME`/XDG/`TMPDIR` for daemon and CLI with no writes into the real home, userspace-networking/state/socket arguments, local API and serve help/status checks, `spike-report.json` schema/ready/error/isolation fields, modes `0700` dirs and `0600` report, spike daemon stop/socket cleanup, post-spike status JSON/text, ready-report gate for start, idempotent start, login and serve passthrough, stop/idempotence, failed download report, clean removing only the temp root, default root path, and documentation/links |
| First phone attempt (official static Linux tarball) | **phone-observed failure**: the static build downloaded and `tailscaled --tun=userspace-networking` started, but `tailscale version/status/serve` died with `SIGSYS: bad system call` at `syscall.faccessat2` from Go `os/exec.LookPath` in clipboard init (Android seccomp blocks `faccessat2` for `GOOS=linux`). The initial test also wrote log/cache under the real `$HOME/.local/share/tailscale` because env isolation was not yet added; those temp-test artifacts were removed and the module now isolates `HOME`/XDG/`TMPDIR` inside the temp root. |
| Phone verification (`feat/tailscale`, `temp-test-wireless`) | **phone-verified**: deployed updated runtime, ran `lfa fix -i temp-test-wireless`; `lfa tailscale spike` downloaded the Termux/Android release `tailscale-aarch64`/`tailscaled-aarch64` plus `SHA256SUMS`, verified both SHA-256 entries, staged only under `$PREFIX/tmp/lfa-tailscale-test` (mode `0700`, report `0600`), and returned ready with version `1.106.7-dev20261124`, `binary_mode: temp-only`, `userspace_networking: true`, `daemon_started: true`, `api_ok: true`, `serve_help_ok: true`, `serve_status_reachable: true`, `api_output: "Logged out."`, `serve_status: "No serve config"`, `auth_required: true`, `live_serve_verified: false`. Temp root perms `0700` for root/bin/home/tmp/run/state; no `tailscale`/`tailscaled` in `$PREFIX/bin`; no state/log/cache in real `$HOME/.local/share/tailscale`, `$HOME/.cache/Tailscale`, `$HOME/.tailscale` or `$HOME/.config/tailscale`. `start` started the temp daemon, `status`/`doctor` showed it reachable with `Logged out.`, `serve --bg http://127.0.0.1:8080` reached the daemon and returned `Logged out.` (exit 1, no serve config), `serve status` returned `No serve config`, `login --help` forwarded to `tailscale up --help`, `stop` stopped only the temp daemon, and `clean` removed the temp root. End state: no temp root, no temp tailscaled process, no outside Tailscale artifacts; headless `temp-test-wireless` remained stopped and the active `ubuntu` proot remained untouched. |
| Full host suite | `./tests/test-all.sh` passed all **2353** checks (`PASS=2353 FAIL=0`) after reconciling the README count; the only failures in the first full run were the three stale README count assertions before that update. |
| Honest limit | Live tailnet login and inbound `tailscale serve` connectivity were **not** verified because they need the user's Tailscale account and a second device; the spike verifies userspace daemon, local API and serve CLI/passthrough only. The `bropines/tailscale-termux-cli` build is a third-party Android/Termux packaging of upstream Tailscale (verified against its release `SHA256SUMS`); no persistent install, package, boot hook, Android VPN slot, `/dev/net/tun` or Termux sshd change was made. This feature is deliberately temp-only |

## Android microphone, 2026-12-18

Host verification of `lfa microphone` (`feat/microphone`) and phone
verification of its diagnostics, Termux:API fallback and real PulseAudio
source lifecycle.

| Check | Result |
|---|---|
| Host tests (Y34/Y34b, 152 checks) | **host-verified**: Y34/Y34b cover help/alias/status/doctor, live start FIFO/pipeline arguments, default and instance-slot PulseAudio servers, idempotence, stop/module unload/default restore, pipeline-failure cleanup, live scrcpy record, Termux:API fallback and forced `--termux-api`/`--scrcpy`, JSON SHA-256/byte receipts, direct `.m4a` copy, conflict/bad-option handling, API-failure cleanup, clean, wiring and documentation/links |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh` and `lib/lfa-microphone.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-microphone.sh` to `$PREFIX/bin` |
| Diagnostics on the phone | **phone-verified in `temp-test-wireless`**: `lfa mic help`/`status`/`status --json`/`doctor` ran with the real binaries; `scrcpy`, `ffmpeg`, `pactl`, PulseAudio and `termux-microphone-record` were found, adb reported no paired device with `lfa adb pair` next step, `doctor` returned non-zero for the unpaired live path, and `lfa mic start` refused honestly pointing to `lfa mic record` |
| Termux:API fallback on the phone | **phone-verified**: `lfa mic record fallback.wav --seconds 1 --json` reported `method: "termux-api"`, 98382 bytes, SHA-256 and real ffprobe duration `1.024000` s (`wav`); direct `--termux-api` recording to `.m4a` produced a 19676-byte file; temporary output files were removed afterwards |
| Real PulseAudio source lifecycle on the phone | **phone-verified with fake adb/scrcpy/ffmpeg and a temporary private PulseAudio server** (port 4799, removed afterwards): `lfa mic start` loaded real `module-pipe-source` (module 18), `pactl list short sources` showed `lfa_microphone` and `pactl get-default-source` returned it; 2 s of `parecord` from `lfa_microphone` produced 79680 bytes of PCM from the fake pipeline; `status`/`--json` reported the live PID/module/stream; `stop` unloaded the module and restored `OpenSL_ES_sink.monitor`; `clean` removed `$PREFIX/tmp/lfa-microphone`; no test processes remained |
| Full host suite | `./tests/test-all.sh` passed all **2505** checks (`PASS=2505 FAIL=0`); the serial rerun had only the three stale README count assertions before updating `2353` to `2505` |
| Honest limit | The phone's adb was not paired (`127.0.0.1:44567` closed, no Wireless debugging pairing), so real live scrcpy microphone capture was **not** device-verified; pipeline execution and real PulseAudio module/source/default/capture lifecycle were phone-verified with fake scrcpy/ffmpeg, while live scrcpy and fallback are host-verified with fakes. The live source is a userspace PulseAudio source, not a kernel/ALSA microphone. The active `ubuntu` proot (PID 5193) and Termux sshd on `8022` remained untouched |

## Low-latency audio, 2026-12-18

Host verification of `lfa audio` (`feat/audio-latency`) and phone verification
of its PulseAudio AAudio sink, OpenSL ES latency fallback and benchmark.

| Check | Result |
|---|---|
| Host tests (Y35/Y35b, 190 checks) | **host-verified**: Y35/Y35b cover help/CLI wiring, read-only status/doctor, AAudio enable/state/perms/idempotence/reconfigure/disable/default restore, automatic AAudio-to-OpenSL ES fallback and explicit failure rollback, missing-module diagnostics, instance slot targeting (`127.0.0.1` and `:4714`), save-only and unreachable-server preference saving, autostart and pulse-stopped hooks, benchmark JSON/text/fallback/playback-failure cleanup, clean, bad options and documentation/links |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh`, `lib/lfa-slots.sh` and `lib/lfa-audio.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-audio.sh` to `$PREFIX/bin`; `lfa start` and `lfa stop` source it |
| Read-only diagnostics on the phone | **phone-verified**: `lfa audio status`/`--json`/`doctor` on the real default PulseAudio server found `pactl`, `module-aaudio-sink` and `module-sles-sink` available, PipeWire not installed, default sink `OpenSL_ES_sink`, reachable, no preference configured and no runtime state; `doctor` exited 0. `lfa audio enable -i temp-test-wireless --save-only` wrote a mode-0600 preference under `$PREFIX/var/lib/lfa/audio`, reported slot reachability false (its server was not running), and `disable` removed the preference and empty config directory |
| Real PulseAudio sink lifecycle on the phone | **phone-verified on a temporary private PulseAudio server** (port 4795, temp config/runtime dirs, removed afterwards): `enable --backend auto --latency-ms 10 --rate 48000 --pm 1` loaded real `module-aaudio-sink` (module 18), `pactl list short sinks` showed `lfa_lowlat` driver `module-aaudio-sink.c` `s16le 2ch 48000Hz`, configured fixed latency `10000 usec`, and the default sink changed to `lfa_lowlat`. State/log dirs were 0700 and files 0600; `status --json` reported configured/active AAudio; repeating the same `enable` was idempotent and left one sink; switching to explicit `--backend aaudio` loaded module 19 and preserved `PREV_DEFAULT=OpenSL_ES_sink` (the first run caught a real PulseAudio device-restore issue where the replacement sink was read back as its own previous default; the fix now records the previous default before loading and was re-verified). `disable` unloaded module 19, restored `OpenSL_ES_sink`, and removed config/state |
| Real benchmarks and OpenSL ES fallback on the phone | **phone-verified on the same private server**: `benchmark --backend aaudio --latency-ms 10 --seconds 1 --json` returned `backend: aaudio`, `configured_latency_us: 10000`, `silence_bytes: 192000`, `playback_ok: true` with wall time inside the 0.5-5 s guard; `benchmark --backend sles --latency-ms 5 --seconds 1 --json` returned `backend: sles` (no fallback), `configured_latency_us: 5000`, `playback_ok: true`; both unloaded their temporary sinks and left the default sink and no raw PCM behind. Explicit `enable --backend sles --latency-ms 5 --rate 48000` loaded real `module-sles-sink` (`lfa_lowlat`, `s16le 2ch 48000Hz`, configured `5000 usec`), `status --json` reported active SLES, `clean` unloaded it, restored `OpenSL_ES_sink`, removed the runtime directory and kept the preference, and `disable` then removed the preference. Unreachable `PULSE_SERVER=127.0.0.1:9` saved the preference, `doctor` exited 1 with the server unreachable, and `disable` removed it. The real default PulseAudio server remained on `OpenSL_ES_sink` with only its original `module-sles-sink`; no test process or temp dir remained and the active `ubuntu` proot (PID 5193) stayed alive |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **2695** checks (`PASS=2695 FAIL=0`, exit 0) in a serial run after the audio docs/count updates |
| Honest limit | The benchmark measures the configured software buffer and playback completion only; acoustic latency, Bluetooth/wired headset behavior and end-to-end 20-40 ms were not measured. PipeWire is not installed on the test phone, so the feature uses Termux PulseAudio's own `module-aaudio-sink`/`module-sles-sink` rather than installing PipeWire or compiling a native helper. The desktop/autostart re-apply path was host-verified with fake PulseAudio and was not phone-tested by restarting the active desktop; `temp-test-wireless`'s slot PulseAudio was not running, so instance apply was covered by save-only/diagnostics on the phone and fakes on the host |

## Distributed builds, 2026-12-18

Host verification of `lfa distcc` (`feat/distcc-cluster`) and phone
verification of its configuration, diagnostics, peer/discovery flows and
worker lifecycle.

| Check | Result |
|---|---|
| Host tests (Y36/Y36b, 258 checks) | **host-verified**: Y36/Y36b cover help/CLI wiring, read-only status/JSON/doctor/env, option validation, loopback-by-default configuration, permissions, manual peer add/remove/dedupe, `--lan` opt-in with default/custom allowlists, Termux worker start/status/idempotence/enable-restart/rollback/stop (including the `--daemon --no-detach --log-stderr` invocation and `$PREFIX/lib/distcc/<compiler>` masquerade symlink), guest worker via `proot-distro` and guest compiler/version/target mismatch diagnostics, session/process-group stop killing a guest child process, missing-tool and unreachable-peer checks, unsafe hand-edited bind rejection, private IPv4 discovery (`--subnet`, auto-detect, `--add`, public/prefix rejection, no-LAN error), clean/disable/defaults, and documentation/links |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh` and `lib/lfa-distcc.sh` copied to `$PREFIX/lib/linux-for-android`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-distcc.sh` to `$PREFIX/bin`; the final module revision was copied to both paths before the phone rerun |
| Real tools and default diagnostics on the phone | **phone-verified**: the Termux `distcc` 3.4 package was downloaded with `apt-get download` and extracted into a temporary directory (never installed); real `distcc 3.4`/`distccd 3.4` and real compiler `cc` (`clang version 21.1.8`, target `aarch64-unknown-linux-android24`) were reported. Default status/doctor (no distcc installed) reported the missing-package install hints, real compiler, loopback default and untouched config/runtime; temporary config/runtime dirs were `0700` with `0600` files |
| Termux worker and client on the phone | **phone-verified**: real `distccd` started on loopback port `3642` with the fixed `--daemon --no-detach --log-stderr` invocation (the first attempt exposed `dcc_should_be_inetd` under redirected stdin), worker start was idempotent, status JSON reported the live PID, a real `distcc` compile with `DISTCC_FALLBACK=0` succeeded through the worker and its log recorded `COMPILE_OK`. `worker stop` closed the port; a compile with the worker stopped and `DISTCC_FALLBACK=0` failed (proving the remote path), while local fallback with `DISTCC_FALLBACK=1` succeeded. `env` exported `DISTCC_HOSTS`, `DISTCC_FALLBACK` and `CC='distcc cc'`; manual peer add/list/remove, doctor reachability and the `$PREFIX/lib/distcc/cc` masquerade symlink were verified |
| Discovery on the phone | **phone-verified with deterministic fake `ip`/`nc` tools**: `discover --subnet 192.168.50.0/30 --add --json` found `192.168.50.1:3642` and saved it; a public subnet was rejected; no discovery temp files remained |
| Guest worker on the phone | **phone-verified in `temp-test-wireless`**: with temporary Termux-prefix visibility, `doctor -i temp-test-wireless` found real `distcc`/`distccd` and the real compiler, `worker start -i temp-test-wireless` started `distccd` via `proot-distro` on loopback port `3643`, status JSON reported it, and a real compile with fallback disabled succeeded and logged `COMPILE_OK`. The first stop attempt exposed that guest `proot`/`distccd` children can occupy a different process group; stop now terminates the worker's whole `setsid` session. After the fix, stop killed the guest worker and closed port `3643` |
| Cleanup and limits | **phone-verified**: `disable` removed the temporary config and `clean` removed the runtime; no temporary `$PREFIX/bin/distcc`/`distccd` symlinks, `$PREFIX/lib/distcc` masquerade dir, temp dirs, listeners on `3642`/`3643` or test processes remained. Default config/runtime were untouched, and the active `ubuntu` proot (PID 5193) and Termux sshd on `8022` stayed alive. |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **2953** checks (`PASS=2953 FAIL=0`, exit 0) in a serial run after the distcc docs/count updates |
| Honest limit | The phone run used temporary extracted Termux `distcc` binaries via temporary symlinks, not a persistent package install; inside the guest those tools were visible through Termux PATH rather than a guest-installed apt package. LAN `--lan` bind/allowlist behavior, guest compiler-version/target mismatch rejection, enable-restart rollback and missing-tool paths were host-verified with fakes/stubs. Discovery on the phone used fake `ip`/`nc`; no true second machine/LAN compile or speedup benchmark was run, and no speedup is claimed. Remote peer compiler versions cannot be queried, only reachability |

## Snapshots and migration, 2026-12-18

Host verification of `lfa snapshot` and `lfa migrate`
(`feat/snapshots-migration`).

| Check | Result |
|---|---|
| Host tests (Y37/Y37b, 160 checks) | **host-verified** in a targeted run: Y37/Y37b cover snapshot/migration help and CLI wiring, default/explicit labels and overwrite safety, full rootfs archive with excluded volatile/cache/log paths and permissions, manifest/checksum verification, list text/JSON filtering, restore with pre-restore safety snapshot and rollback, `--no-state`, busy-instance refusals (proot/headless/guest sshd), free-space preflight, malformed/tampered/unsafe archives, legacy rootfs layout, migration export/verify/import, existing-target refusal/`--force` pre-restore recovery, default migration path and `--no-state`, and documentation/links |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh` and `lib/lfa-snapshots.sh` copied to `$PREFIX/lib/linux-for-android` (SHA-256 matched), and `lfa-snapshots.sh` copied to `$PREFIX/bin`; `lfa snapshot help`/`lfa migrate help` ran through the installed `lfa` runtime |
| Snapshot and migration lifecycle on the phone | **phone-verified in a temporary fixture instance** (`pnapsrc`, `pnapdst`, `pnapold`, `pnapnostate`, removed afterward; 85 checks): real `zstd` default snapshot (`manifest.json`, `rootfs.tar.zst`, `lfa-config.tar.gz`) passed tar/member checks and `verify`, with mode `0700` store/instance dirs and mode `0600` archive; volatile `/proc`, `/tmp` and `/var/log` contents were excluded while directory entries remained; `LFA_SNAPSHOT_COMPRESSION=gzip` produced a gzip-inner `--no-state` snapshot that verified; `snapshot restore` restored files/mode/symlink/preferences (`AUTOSTART=0`), saved a mode-`0600` pre-restore snapshot, and restoring that snapshot recovered the modified rootfs; fake proot and live-PID headless-state refusals rejected without creating an archive; real zstd migration export/verify/import restored the rootfs and preferences under the new target name with no slot/boot hook, existing target was refused without `--force` and replaced with a recoverable pre-restore snapshot after `--force`, and `--no-state` migration import created no preferences; kind-mismatch and malformed archive checks were rejected |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **3113** checks (`PASS=3113 FAIL=0`, exit 0) in a serial run after the snapshot docs/count updates (a first run hit a transient distcc Y36 worker-stop timing failure, and both targeted Y36 and the full serial rerun passed) |
| Cleanup and limits | **phone-verified**: fixture containers, snapshots, prefs, migration temp files and test processes were removed; no `lfa/snapshots` or temp snapshot store remained; active `ubuntu` proot PID `5193` and Termux sshd PID `4958` on `8022` stayed alive and untouched. The phone run used a tiny fixture rootfs rather than snapshotting the 11 GB `temp-test-wireless`/`ubuntu` rootfs, so full-size archive/restore timing and cross-device behavior were not measured on hardware (host suite covers large-archive logic with small fixtures and fake space checks) |

## Recipes and self-healing doctor, 2026-12-18

Verification of `lfa recipe` and self-healing `lfa doctor`
(`feat/recipes-doctor`).

| Check | Result |
|---|---|
| Host tests (Y39/Y39b) | **host-verified (221 checks)**: Y39 covers recipe list/show/validate/export/apply (built-ins, JSON, dry-run, package manager selection/error, local recipe parsing/security, hook trust skip/allow/markers, env escaping, idempotence, export mode/overwrite, multi-instance selection refusal), doctor checks with fixture states (clean/missing dpkg, half-configured, missing shim, snap installed/broken/leftovers, D-Bus helper, stale X lock, home ownership, missing desktop/VNC, low disk warning/error, EOL apt source), read-only/no-guest-call assertions, text/JSON summaries, `--fix` safe host/guest repairs, `--dry-run`, `--yes` destructive snap purge and skip-without-yes behavior, errors/usage and support-bundle alias, plus installer copies/help/dispatch. Y39b covers the new recipe/doctor guides, README examples/links, docs index, architecture/decisions/changelog/troubleshooting/incompatibility cross-checks and working relative-link gate |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh` (SHA-256 `8cfbda6d...`), `lib/lfa-recipes.sh` (`38fcf24f...`) and `lib/lfa-doctor.sh` (`26c5a83a...`) deployed to `$PREFIX/lib/linux-for-android/` and the two modules copied to `$PREFIX/bin/` (SHA-256 matched both locations). `lfa help` listed the `recipe`, new `doctor` diagnostic/repair and `support-bundle` entries and examples. |
| Recipe lifecycle on the phone | **phone-verified in `temp-test-wireless`**: `lfa recipe list`/`--json` showed all six built-ins; `show python-dev --json` and `show code-server` exposed packages/env/hook/port metadata; `show missing` exited 1 and a bogus subcommand exited 2; `export -i temp-test-wireless` emitted `FORMAT=lfa-recipe-v1`, `DISTRO=debian`, `VERSION=13`, `DESKTOP=none`, `BACKEND=none`, `GPU=off` with installed dpkg packages and validated; `-o` wrote mode `0600`, refused overwrite without `--force` and succeeded with `--force`; multi-instance calls without `-i` refused with the standard message. A local recipe (`bash`, `ENV=PHONE_RECIPE_OK=yes`, one hook) passed `validate` and `show` without executing; `--dry-run` reported the apt command and `would-change` env without writing anything; real apply wrote `/etc/profile.d/lfa-recipe-phone-test.sh` (mode `0644`, single-quote escaped), ran `proot-distro login --shared-tmp` for the package command, skipped the untrusted local hook with the warning and left no staged script/log, then `--allow-hooks --json` reported `env_result:"unchanged"`, `hooks_total:1`, `hooks_run:1`, `hooks_skipped_untrusted:false` and wrote the hook output plus `/var/lib/lfa/recipes/phone-test/hook-1.done`. Removing the hook output and re-applying with `--allow-hooks` kept the marker and did not rerun the hook; an unknown recipe key was rejected by `validate`. |
| Doctor on the phone | **phone-verified on the clean `temp-test-wireless` fixture**: text output reported `Linux for Android doctor: temp-test-wireless (debian)`, nine `ok` checks, `desktop_missing` as `info` (CLI-only), `0 warning, 0 error; fixed 0, remaining 0`; `--json` parsed with all ten check IDs in order and the same summary. Read-only `doctor` and `doctor --fix --dry-run --json` left dpkg status/statoverride, apt sources, shim and home ownership checksums unchanged and staged no guest script. `doctor --fix` on the clean fixture printed `Repair complete.`, stayed unchanged and did not invoke the guest script. A bogus option exited 2 and a missing instance exited 1; `lfa support-bundle` wrote a mode-`0600` diagnostics archive via the alias. |
| Phone cleanup and active processes | **phone-verified**: removed the test recipe env file, guest recipe marker directory, hook output, work directory and diagnostics archive; `temp-test-wireless` rootfs remained; no `lfa-recipe-phone-test` process remained; active `ubuntu` proot PID `5193` (at that time) and Termux sshd PID `4958` stayed alive and port `8022` remained reachable. `--all` was not run and no active instance was touched. |
| Expanded phone verification over sshd | **phone-verified (`PHONE_PASS=122 PHONE_FAIL=0`)**: the recipe/doctor lifecycle plus `validate --json`, `apply --dry-run --json`, the `lfa doc` alias and a throwaway synthetic rootfs (`var/lib/proot-distro/containers/lfa-phone-doc-test-*`) exercising real host-side `doctor --fix` repairs without a guest login. All 122 checks passed: baseline JSON reported the three expected errors (`statoverride_shim`, `stale_x_lock`, `apt_sources`) and exit 1; `--fix --dry-run --json` planned them with exit 1 and changed nothing; `--fix --json` exited 0, copied the executable proot-safe statoverride shim, rewrote the bullseye-security source to `archive.debian.org/debian-security bullseye-security/updates`, removed `.X9-lock` and `.X11-unix/X9`, staged no guest script, and a post-fix doctor run reported `ok:true` with `ok:8, info:2, error:0`. The active `ubuntu` proot PID was `31305` before and after the run (it had replaced the earlier PID `5193` externally before this pass) and stayed alive and untouched with Termux sshd PID `4958` and port `8022`; cleanup left no test artifacts. |
| Honest limit | The phone fixture was already clean, so live `--fix` repair of guest-side cases (broken/half-configured dpkg, D-Bus registration, guest repair script) and destructive snapd/snap cleanup were **host-verified with fixtures**; phone verification covered read-only, clean, dry-run, `--fix` clean path, real local-recipe apply (installing the already-present `bash` package), and real host-side `--fix` repairs on a synthetic rootfs. `lfa recipe` metadata is descriptive and does not start desktops/services; local hooks are arbitrary guest shell when approved; `lfa doctor` does not replace the legacy `./install_linux.sh --doctor`/menu repair path. |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **3590** checks (`PASS=3590 FAIL=0`, exit 0) in a final serial run. Earlier runs failed only the six Y39 installed-CLI checks because Y30/Y38 left a fake `proot-distro` stub in `$T/fakebin`; Y38 now restores its stub and Y39's fresh-install block restores the saved default stub (`proot-distro.base`) before running. README counts (`3590`) and the Z documentation/count gate passed. |

## Guest path shield, 2026-12-19

Verification of `lfa shield` (`feat/shield`).

| Check | Result |
|---|---|
| Host tests (Y40/Y40b) | **host-verified (171 checks)**: Y40 covers help/main CLI examples, help warnings and guest-only limits, install source/copy and launcher/pd_login order wiring, storage-before-shield ordering, uninstall policy cleanup, multi/missing instance selection, relative/.. /control/root/reserved path rejection, missing targets and symlink escapes, hard-link refusal and `--force`, dry-run JSON/no writes, symlink canonicalization and removal, folder/space/colon/metacharacter/quoted/shared/`/tmp` paths, literal policy storage (no sourcing/`eval`), policy `0600` file/`0700` directory permissions, nested consolidation and duplicate no-ops, text/list/status JSON with masks/aliases/hardlinks, per-instance isolation and legacy rootfs layout, missing-target status/removal, `off`/`on`/dry-run preservation and helper cleanup, parser hardening for unknown keys/missing or bad format/bad enabled/non-canonical/reserved paths and tampered literal paths without execution. Y40b covers [SHIELD.md](SHIELD.md), README commands/links, docs index, architecture, D39 decisions, changelog, troubleshooting 9.13, incompatible limits and this report |
| Runtime deployment on the phone | **phone-verified**: deployed `install_linux.sh`, `lib/lfa-shield.sh`, `lib/lfa-display.sh`, `lib/lfa-camera.sh`, `lib/lfa-codec.sh`, `lib/lfa-gpu.sh` and `lib/lfa-usb-classify.sh` to `$PREFIX/lib/linux-for-android/` and modules to `$PREFIX/bin/`; SHA-256 matched the local sources for all eight files (including the installed `lfa-shield.sh` copies) and `bash -n` passed on each |
| Shield CLI and policy on the phone | **phone-verified in `temp-test-wireless`**: `lfa shield help`, `lfa help` shield entry/examples, multi-instance refusal without `-i`, missing-instance and empty status messages all matched; relative/reserved/missing path additions were refused; dry-run JSON wrote no policy. Locked seven paths (rootfs file, executable script, space folder, colon file, shared-storage file, shared-storage space folder and `/tmp` file) with `add`; policy file mode `0600`, state directory mode `0700`, `FORMAT=lfa-shield-v1`, `ENABLED=1`, literal space/colon/tmp `PATH=` lines. `status` reported `/data/system/packages.xml (strong: yes)`, folder/file existence and shared aliases; `status --json` and `list --json` parsed with Python 3.14.10 and exposed canonical, `$PREFIX`, `/sdcard`, `/mnt/sdcard`, `/storage/emulated/0`, `/storage/self/primary`, `/tmp` and `$PREFIX/tmp` aliases |
| Real guest enforcement on the phone | **phone-verified**: generated flag array from `lfa_shield_flags` contained `-b`/`/data/system/packages.xml:...` pairs, with helper-destination symlinks under `<rootfs>/var/lib/lfa/shield/temp-test-wireless` (mode `0755`) for space/colon paths. Through real `proot-distro login` as `tester`, locked files refused read/write/chmod/rm/mv/exec (`Permission denied`), the masked folder refused traversal/listing (`ENOTDIR`/`EACCES`), and all canonical, `$PREFIX`, shared-storage and `/tmp` aliases failed; no secret leaked from the guarded run and host targets stayed byte-identical. `off` preserved paths, removed helpers and left flags empty while guest reads succeeded; `on` re-blocked; removing one folder, one file, remaining paths and a missing path behaved correctly; final `list --json` was `[]`, flags were empty and the internal helper parent was gone |
| Phone cleanup, processes and honest limit | **phone-verified**: all fixtures, state, helper links, temp logs and policy were removed; active `ubuntu` proot PID `31305` and Termux sshd PID `4958` stayed alive and port `8022` remained reachable; no active instance was touched. **Honest limits**: Termux app-data refused `ln` for creating a hard link, so the hard-link refusal was `PHONE_SKIP=1` and covered by host fixture tests (as was `--force`); guest enforcement on the phone used the generated `lfa_shield_flags` array directly, while runtime launcher wiring was host-verified (existing installs pick it up on the next `lfa fix`/update). `lfa shield` remains a guest-only path guard, not encryption or same-UID protection; changes apply to new sessions only and direct `proot-distro login` bypasses LFA. Overall phone result: `PHONE_PASS=105 PHONE_FAIL=0 PHONE_SKIP=1` |
| Full host suite | **host-verified**: the first serial run on the shield tree gave `PASS=3754 FAIL=7`, all seven failures in Y26 because its fake `proot-distro` assumed the instance was always `$2` and did not skip the login flags now passed before the instance (the real CLI accepts flags there, as existing `pd_login_flags` call sites already did). The fake now finds the installed instance past flags and targeted Y26 reran `PASS=81 FAIL=0`. All shield checks are included in the final feature-center serial run (`PASS=4149 FAIL=0`, exit 0), whose README count (`4149`) and Z documentation/count gate passed |

## Feature center, 2026-12-19

Verification of `lfa features` (`feat/features-center`).

| Check | Result |
|---|---|
| Host tests (Y41/Y41b, 100 checks) | **host-verified**: targeted run `PASS=100 FAIL=0`. Y41 covers feature-module syntax and static invariants (no `eval`, sourcing, `--all`, `proot-distro login`, `curl` or `wget`), install source/copy/dispatch and CLI help wiring, JSON catalog with 44 ids/fields/state booleans/instance selection/no-instance/`display_watch` state/commands, JSON/plain option validation, plain and non-TTY default output, read-only file-tree snapshot, forbidden external command stubs, and a real-PTY TUI with a controlling terminal covering navigation (`j`/`k`/arrows/PgUp/PgDn/Home/End), help overlay, filter and clear, exact canonical confirm prompts, cancellation and `y` delegation (argv-only to fake `lfa`), status-only row explanations, refresh, instance cycling, temp-output cleanup, `q`/Ctrl-C/SIGTERM terminal restore and stty restoration. Y41b covers [FEATURES.md](FEATURES.md), README commands/links/examples, docs index, architecture, D40 decisions, changelog, troubleshooting 9.14, incompatible limits and this report |
| Runtime deployment on the phone | **phone-verified**: copied `install_linux.sh` (SHA-256 `d4a895b4...`) and `lib/lfa-features.sh` (SHA-256 `c307da46...`) to `$PREFIX/lib/linux-for-android/` and `$PREFIX/bin/lfa-features.sh` (SHA-256 `c307da46...`); `bash -n` passed on all three and installed `$PREFIX/bin/lfa features --help` printed the new usage |
| Phone CLI and status checks | **phone-verified in `temp-test-wireless`** (`PHONE_FEATURES_CLI_PASS=37 PHONE_FEATURES_CLI_FAIL=0`): help and `lfa help` wiring; JSON parsed with 44 rows, stable schema fields, per-instance selection, canonical commands and empty status-only commands; plain list with shield commands and no ANSI; non-TTY default identical to `--plain`; invalid option combinations, missing instance and non-TTY `--tui` refusal; a before/after Python metadata snapshot of instance, web, codec and `~/.config` state was byte-identical; no temp files were left, active `ubuntu` proot PID `31305` and Termux sshd PID `4958` stayed alive and port `8022` remained reachable |
| Phone TUI over sshd PTY | **phone-verified**: real `ssh -tt` PTY sessions against installed `$PREFIX/bin/lfa features -i temp-test-wireless --tui`. The first session rendered the grouped TUI, moved selection with `j`/`k`, opened and closed `?` help, filtered `/` `Termux:API` showing the android detail, cleared with `c`, asked `e` and showed `Confirm: run $ lfa shield on -i temp-test-wireless`, cancelled with `n` (`Cancelled: $ lfa shield on -i temp-test-wireless`) without running or creating shield state, then `q` exited 0 with `TUI_DONE rc=0 same=yes` and cursor/alternate-screen restore escapes. A second session sent Ctrl-C (`\x03`) after render and exited 130 with cursor/alternate-screen restore; the test driver gives the real PTY child a session and controlling terminal so Ctrl-C exercises the INT cleanup trap (bash `read` re-enables ISIG). Cleanup left no temp files or shield policy state, active PIDs `31305`/`4958` alive and port `8022` open |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **4149** checks (`PASS=4149 FAIL=0`, exit 0) in a serial run after the feature-center additions; README counts (`4149`) and the Z documentation/count gate passed. An earlier serial run stopped at D5 only because its launcher-menu probe used a 3-second timeout under load; the probe now allows 15 seconds, targeted D5 passed 5/5, and the clean rerun passed |
| Honest limits | Status is read-only and file-based, so a stale PID/state file can differ from live processes; there is no daemon, network call, guest login or bulk enable/disable all; multi-capability features (`android`, `compat`) and operations are status-only; a terminal is required for the TUI, and SIGKILL cannot run cleanup traps (recover with `reset`/`stty sane`); toggles only affect future sessions according to each feature's own rules and `shield` remains a guest-only path guard |

## Serve mode, 2026-12-18

Host verification of `lfa serve` (`feat/serve-mode`).

| Check | Result |
|---|---|
| Host tests (Y38/Y38b, 256 checks) | **host-verified** in a targeted run: Y38/Y38b cover help/CLI wiring, safe initial status text/JSON, loopback-default guest SSH with `--lan` opt-in warning and safe return to loopback, wake-lock holders/permissions/idempotence/failure state, headless start/stop/restart, `--no-ssh`, custom user/root/command handling, multi-instance selection and `--all` stop/disable, web-share wrapping/status/stop/options and display-refusal handling, pairing text/JSON/QR/fingerprint and LAN notes, boot-hook enable/disable and saved preferences, battery/thermal warnings, validation errors, runtime copy/dispatch, and documentation/links |
| Runtime deployment on the phone | **phone-verified**: updated `install_linux.sh` (SHA-256 `5d73aa8e...`) and `lib/lfa-serve.sh` (SHA-256 `6082d9e9...`) copied to `$PREFIX/lib/linux-for-android/`; `lfa fix -i temp-test-wireless` refreshed the runtime and copied `lfa-serve.sh` to `$PREFIX/bin` (SHA-256 matched); installed `lfa serve help` printed the new usage |
| Serve lifecycle on the phone | **phone-verified in `temp-test-wireless` (129 checks)**: help/CLI wiring and multi-instance selection refusal; initial status text/JSON with live battery values; validation (`--lan --no-ssh`); real slot guest sshd on loopback port `2201` (`sshd_config` `Port 2201`/`ListenAddress 127.0.0.1`, no `0.0.0.0`, state dir/config/key modes `0700`/`0600`, real `/dev/tcp` connect), pairing text/JSON with `SHA256:` host-key fingerprint and `ssh://` URI, `--qr` missing-`qrencode` hint, and `ssh off` removing state and closing `2201`; `serve start --wake --command 'echo phone-serve-ok; exec sleep 300'` produced a live headless PID whose `/proc` cmdline contained the instance/keepalive and no X11/VNC/Pulse markers, started loopback guest sshd, wrote `phone-serve-ok` to the headless log, logged all three log sections, and created `wake.holders` (`0700`/`0600`) with `serve:temp-test-wireless`; `status` text/JSON matched and battery/thermal fields were live; `wake on` added `manual`, duplicate `wake on` succeeded, `stop` killed the server/sshd while preserving `manual` and SSH config, `wake off` released all and removed holders, and second `wake off` reported not held; `web status` reported stopped, `web on` refused without a running display and left no web state; `enable --no-start` wrote the executable mode-`700` headless boot hook (`termux-wake-lock`, `headless start -i "temp-test-wireless"`) with status `autostart:true` and no server/SSH started, then `disable` removed hook, headless state and SSH state |
| Full host suite | **host-verified**: `./tests/test-all.sh` passed all **3369** checks in a serial run after the serve docs updates; the first full run had `PASS=3369 FAIL=3`, the only three failures being stale README count assertions, which were updated to `3369` and the Z documentation gate rechecked to zero failures |
| Cleanup and limits | **phone-verified**: cleanup removed the boot hook, headless/SSH state, serve and web state; `temp-test-wireless.env` remained; port `2201` closed; port `8022` remained reachable; active `ubuntu` proot PID `5193` and Termux sshd PID `4958` stayed alive and untouched. `--all` was not run on the phone to avoid touching `ubuntu` (host-verified); live `--lan` bind and web-server lifecycle were host-verified with fakes, while phone verification covered the `--lan` refusal/config/default loopback path and the real display refusal; `qrencode` was not installed, so only the missing-tool path was phone-verified; Android hides `/proc/net/tcp`, so the loopback bind was confirmed via `sshd_config` plus real loopback connect rather than the kernel table. |

## Scratch sessions, 2026-12-17

Host verification of `lfa scratch` and the `lfa start` scratch
integration, followed by phone verification in `temp-test-wireless`.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: Y27/Y27b cover help, CLI start pass-through, runtime `lfa start` option parsing/validation, home copy and bind args, root home selection, exit trap cleanup, `--keep`, system clone with manifest/marker, preflight space refusal, stale cleanup on next start, list text/JSON, active skip, and `clean --force` |
| Runtime deployment on the phone | **phone-verified**: runtime `install_linux.sh` and `lib/lfa-scratch.sh` installed and `lfa fix -i temp-test-wireless` refreshed the `lfa start` runtime with scratch options, original-argument preservation across the USB-auto re-exec, and the scratch helper to `$PREFIX/bin` |
| Home scratch on the phone | **phone-verified in `temp-test-wireless`**: root home scratch (19K copy) entered the guest, hid `/sdcard` and `/mnt/sdcard`, created a marker that did not appear in the real root home, and removed its tree on exit; user home scratch (`tester`, ~9.2 GB home) copied in ~2m46s, ran as `tester`, kept storage isolated, discarded the marker, and cleaned up on exit |
| System scratch on the phone | **phone-verified in `temp-test-wireless`**: full rootfs clone (~11 GB, ~2m28s) started as `lfa-scratch-<id>`, ran the guest terminal with storage isolated, wrote home/system markers only in the clone (real rootfs untouched), removed the clone on exit, and reproduced kept/clean behavior (clone kept on exit, `lfa scratch clean` removed it) |
| CLI on the phone | **phone-verified**: `help`, `list` text and `--json`, `--keep` (`kept` state with tree path/size), `clean` of kept home and system trees, `lfa start --scratch=system --fast` honest rejection with no clone created, and listing a system manifest whose tree has unreadable placeholders (`du` errors) still returns the session |
| Clone safety | **phone-verified**: the rootfs clone skipped and recreated mode-000 placeholder directories and files without changing source permissions; the source container stayed intact |
| Isolation | Scratch sessions use `--isolated`; `/sdcard` and `/mnt/sdcard` are empty placeholders and `/storage/emulated` contains only an empty placeholder; no Android storage files are visible |
| Honest limit | Home mode persists system changes and copies the entire home (time scales with home size); system mode is a full copy (slow, needs space); fast hardlink/copy-up is experimental and not the default; the CLI-only `temp-test-wireless` desktop was not installed, so desktop monitor cleanup was host-verified with stubbed launches while terminal exit traps were phone-verified |

## Fast scratch sessions, 2026-12-17

Host verification of the experimental hardlink clone and `LD_PRELOAD`
copy-up shim, followed by phone verification in `temp-test-wireless`.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: Y28 compiles the shim and native clone helper for the host, checks the `--probe` hardlink check succeeds on a usable directory, prepares a fast clone, checks hardlinked files, fresh placeholders and clone-only preload/shim/manifest metadata, exercises copy-up for open/fopen/truncate/chmod/fchmod-fd/openat/symlink via a C probe, verifies the original rootfs stays unchanged, lists mode `fast`, cleans the clone including mode-000 placeholders, refuses missing shims, missing space, and a stubbed probe reporting denied hardlinks without creating a tree, and checks build tooling/docs |
| Runtime deployment on the phone | **phone-verified in `temp-test-wireless`**: runtime `install_linux.sh`, `lib/lfa-scratch.sh`, the bionic clone helper and glibc copy-up prebuilt were installed and `lfa fix -i temp-test-wireless` refreshed the runtime and copied both binaries to `$PREFIX/bin`; the on-device helper `--probe` exited 3 with `hardlinks are not supported ... Permission denied` |
| Fast mode on this phone | **phone-verified refusal, as designed**: Android SELinux on this phone denies `link(2)` everywhere under Termux app data (tested the containers directory and `$HOME`), so `lfa start -i temp-test-wireless --scratch=system --fast` refused in ~14 s total with the helper diagnostic and LFA's `Fast scratch mode requires working hardlinks ... use --scratch=system`, created no clone tree or manifest, and left the original rootfs hash/mode/inode/nlink unchanged. An earlier prototype fell back to a full copy (~154 s, ~11 GB) and was changed to refuse honestly instead of silently degrading |
| Normal system scratch regression | **phone-verified in `temp-test-wireless`**: after the change, `--scratch=system` still cloned (~2m44s), ran the guest with `/etc/ld.so.preload` absent as expected, wrote a marker only in the clone, left the real rootfs marker absent, and removed the tree on exit with no leftovers |
| Copy-up shim on the phone | **partially phone-verified**: in the earlier prototype clone the prebuilt shim was installed into the clone's `/etc/ld.so.preload`, loaded in guest processes (`grep liblfa-copyup /proc/self/maps` showed 4 mappings), and clone-side `/etc/hostname` changes did not touch the original. Because that clone had no hardlinks, the `st_nlink > 1` copy-up break path was not exercised on this phone; it remains **host-verified** only (`docs/TEST-REPORT.md` Y28) |
| Copy-up semantics | **host-verified**: shared regular files (`st_nlink > 1`) are copied to a new inode in the clone directory and atomically renamed before the modifying call; new files and directories are clone-only; descriptor metadata swaps the caller fd to the new inode; original content, mode, mtime, and inodes stay unchanged |
| Honest limit | Interposition only: static binaries, raw syscalls, `io_uring`, `AT_SECURE` loaders, inherited fds, and other `LD_PRELOAD` bypasses can modify the original rootfs; xattrs/ACLs are not copied; fast mode is experimental and never the default. Fast mode needs working hardlinks and refuses at probe time when Android SELinux/filesystem policy denies `link(2)`, which is the case for Termux app data on this phone; use `--scratch=system` there |

## Display profiles, 2026-12-17

Host and phone verification of `lfa display`. The guest helper was also run
inside the phone's `temp-test-wireless` container with stubbed X tools to
verify XFCE and LXQt file updates without claiming a real DeX geometry switch.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: Y26/Y26b cover help, status text/JSON, phone/desktop/auto/toggle, forced DPI and range rejection, XFCE xsettings/xfwm4/panel commands, LXQt panel/font/environment files, managed `~/.Xresources` block replacement and preservation, watcher start/status/stop, no-display fallback, missing instance, CLI help, and documentation links |
| Guest helper on the phone | **phone-verified in `temp-test-wireless`**: auto geometry 1920x1080 resolved desktop (110 DPI, cursor 24, Sans 9, panel 30/icon 20) with XFCE commands; 1280x720 resolved phone (192 DPI, cursor 32, Sans 11, panel 40/icon 32) with LXQt panel, font, `environment.d`, and `~/.Xresources` updates; user Xresources lines preserved and one marked LFA block |
| CLI on the phone | **phone-verified in `temp-test-wireless`**: `status`, `profile phone`, `profile desktop`, `dpi 128`, bad DPI exit 2, JSON status, `profile auto` with no live display, and `watch on`/`watch status`/`watch off` with no leftover watcher |
| Runtime deployment | **phone-verified**: runtime `install_linux.sh` and both display scripts installed; `lfa fix -i temp-test-wireless` refreshed the `lfa start` runtime with the startup hook and copied the display helpers to `$PREFIX/bin` |
| Honest limit | Userspace desktop configuration; Android/DeX may keep the X screen at phone size, so manual `profile phone|desktop` and `dpi N` remain the reliable switch. No real DeX/external-monitor resize test was available in this session |

## Android camera V4L2 bridge, 2026-12-16

Host verification of the `lfa camera` CLI, guest install/remove, and the
userspace V4L2 shim. Real camera streaming still needs a paired Wireless
debugging session and a phone-side run.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: Y25 covers help, status/doctor, info (text/JSON/filter/error), photo (path, JSON/SHA-256, failure cleanup), torch, start/stop with a fake adb, a fake scrcpy record FIFO, the real pump, guest enable/disable, non-LFA preservation, and the CLI help row |
| Shim (`Y25` direct) | **host-verified**: a sink process writes three 320x240 YUV420P frames; a separate capture process opens `/dev/video0`, enumerates formats, uses two MMAP buffers, polls, dequeues, and receives the expected YUYV frame; `stat` reports a character device; the fake sysfs name is readable |
| Guests | **host-verified**: shim and LFA marker installed under `usr/local/lib`, `/etc/ld.so.preload` updated, `disable` removes only LFA files, existing user files win |
| Guest preload on the phone | **phone-verified** with a synthetic host frame ring: Ubuntu 24.04 loaded the shim from `/etc/ld.so.preload` with no environment, `stat` reported a character device, `cat /sys/class/video4linux/video0/name` worked, `ls /dev` showed `video0`, and the guest capture test received the frames |
| Real V4L2 consumer on the phone | **phone-verified** with synthetic frames: Ubuntu 24.04 `ffmpeg -f v4l2 -i /dev/video0 -frames:v 1` wrote a 1280x720 PNG, with no `LD_PRELOAD` on the command line (the shim came from `/etc/ld.so.preload`) |
| Guest input under the camera preload | **phone-verified**: with `/etc/ld.so.preload` still pointing at the camera shim, the zero-timeout `poll()` probe reports ready stdin, and `opencode` plus `opencode --standalone` accept typed input in Ubuntu. Y25 also runs the probe with the shim preloaded so the old early-return cannot come back |
| Live camera end-to-end | **phone-verified**: `lfa camera start --camera front` published 1280x720 @ 30 fps frames through the record/ffmpeg/pump path; Ubuntu 24.04 `ffmpeg -f v4l2 -i /dev/video0 -frames:v 1` wrote a 1280x720 PNG with real camera content. `lfa camera stop` removed the runner and left no scrcpy, ffmpeg, or pump processes across repeated starts |
| Termux:API stills/torch | **phone-verified**: `termux-camera-info` reports the back and front cameras; `termux-camera-photo` writes a JPEG; `termux-torch` exists |
| Honest limit | userspace V4L2 interposition; no kernel `/dev/video*` node, no v4l2loopback, no raw sensor controls |

## Userspace containers, 2026-12-16

Host verification of `lfa containers` with fake rootfs trees and fake
`proot-distro`, so the complete CLI path runs without installing packages or
touching a phone.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | **host-verified**: containers setup/status/disable/dry-run/help cases including Podman vfs + crun flags, udocker env, non-LFA file preservation, and docs links |
| Podman setup | writes `/usr/local/bin/{podman,lfa-podman}`, `~/.config/lfa-containers/{storage.conf,containers.conf}`, and `/etc/profile.d/lfa-containers.sh`; wrapper passes `--storage-driver=vfs --cgroup-manager=cgroupfs --events-backend=file --runtime=crun --runtime-flag cgroup-manager=disabled`; config sets `driver = "vfs"`, `cgroups = "disabled"`, `no_pivot_root = true`, `cgroup_manager = "cgroupfs"` |
| udocker setup | writes wrappers and `~/.config/lfa-containers/udocker.env` with `UDOCKER_DIR`, `UDOCKER_TMPDIR`, `PROOT_NO_SECCOMP=1`, and `PROOT_TMP_DIR`; `--install` pipes through `python3 -m pip install --user --upgrade udocker` |
| Safety | dry-run writes nothing; existing non-LFA wrapper is kept and reported; manifest tracks every LFA file; disable removes only LFA files and keeps packages and user data |
| Real phone runtime | **not yet run**: Podman namespace behaviour and udocker image pull/run on a device are pending |

## Cross-distro sharing, 2026-12-11

`lfa share` mounts `~/lfa-shared` at `/shared` and every other instance's
rootfs at `/distros/<name>`. Host tests use fake rootfs directories, so the
argument builder and the `lfa start`/`lfa shell` runtime are covered without proot. The real
two-distro behaviour (enter one instance, read a file in the other) is a phone
check.

| Check | Result |
|---|---|
| Opt-in default | sharing off; `lfa_share_args` prints nothing |
| Enable | `lfa share on` writes `share.conf`, creates `~/lfa-shared`, adds the `Shared` symlink |
| Mounts | `--bind ~/lfa-shared:/shared` plus each other rootfs as `/distros/<name>` |
| Self-mount | the current instance is excluded from `/distros` |
| Toggle | `share distros off` keeps `/shared`; `share off` drops both and removes the symlink |
| Paths | `lfa share path` and `lfa share path NAME` resolve the shared folder and a rootfs |
| Session runtime | `lfa start` and `lfa shell` append the share arguments |
| Two real distros | Vivo V2437, Android 16: Debian wrote `/shared`, Ubuntu read it; `/distros/ubuntu` and `/distros/temp-test-wireless` were visible from the other instance; the `tester` user could write `/shared` |

## adb control, 2026-12-10

Host verification of `lfa adb` with fake `adb` and `proot-distro`, so the
complete command path runs without a phone. The Wireless debugging dialog, a
real pairing code, a rotated port, and OEM loopback behaviour still need a
real device; do not claim them before that run.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=1370 FAIL=0` |
| Pairing | six-digit code accepted; invalid port and code rejected with exit 2 |
| Saved state | host, connect port, serial, and flags in `~/.config/lfa/adb.conf`, mode 0600 in a 0700 directory; code never written |
| Connect/reconnect | saved port works twice; reconnect after the device file disappears; mDNS fallback |
| Status | adb version, device, SDK, shell uid 2000, and guest state |
| Shell helpers | `lfa adb shell id` and `repl` select the saved serial |
| Guest enable | distro adb reused, `/etc/profile.d/zzz-lfa-adb.sh` plus a single guarded `~/.bashrc` block, key copied with mode 0600 |
| Guest disable | hooks and key removed, package kept; `--purge` asks first, refuses non-interactive without `LFA_ASSUME_YES=1`, then removes the package |
| Client gate | guest adb 1.0.40 refused before hooks; Termux server is 1.0.41 |
| Package mapping | Debian/Ubuntu/Kali use `adb`; Fedora/openSUSE/Arch/Void/Alpine use `android-tools`; `ID_LIKE=debian` maps to `debian` |
| Storage bridge | `lfa storage data status` uses the saved wireless serial instead of assuming `127.0.0.1:5555` |
| Wired engine switch | `otg on` starts the `termux-adb` server and persists `ADB_ENGINE`/`ADB_OTG_AUTO`; `otg off` returns to stock |
| Wired setup consent | check-only by default; `--install` refuses without a terminal and downloads nothing; pinned URL printed |
| Device tags | `lfa adb devices` labels a USB serial `[usb]` and a `host:port` `[wireless]` |
| Custom port | `lfa adb port 5038` persists the port, rewrites the guest hook and `ANDROID_ADB_SERVER_PORT`, and the server answers on it |
| Foreign listener | a non-adb listener on the port is reported, not killed; `otg on` fails cleanly |
| Real Wireless debugging | **not yet run**; Android 11+ pairing and guest adb need a phone |
| Real wired OTG | **not yet run**; `termux-usb` fd transfer and both permission dialogs need two phones |

Package data checked at the same time: Termux `android-tools` 37.0.1 and the
Debian bullseye/bookworm/trixie and Ubuntu 22.04/24.04 packages all report adb
1.0.41, so their `ADB_SERVER_VERSION` is 41. A 1.0.40 client compares against
41, kills the Termux server, and then fails to start a replacement on a remote
socket. That is why `guest on` refuses it.

## USB device detection, 2026-12-12

Host verification of `lfa usb detect`, `lfa usb run`, and the opt-in session
auto mode. Termux:API is faked and the descriptor rows are fixtures
(CH343 CDC, CP210x, FTDI, CH340, mass storage, HID, ADB, hub, audio, an
unknown vendor device, and a storage+CDC composite), so the classifier and
its precedence are exercised without hardware.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=1370 FAIL=0` |
| Detection | each fixture is classified as `serial`, `storage`, `libusb`, `adb`, `unknown`, or `unsupported` (a `skip` override); `--json` carries `kind`, `reason`, `suggest`, and `verified` |
| Precedence | adb interface before storage; mass storage before CDC; vendor UART table before raw CDC; composite storage+CDC reported as storage |
| Honesty | unknown vendor without interfaces stays `unknown` and asks for `lfa usb scan`; `--no-scan` never claims a descriptor; `verified` is false without an interface list |
| Overrides | `USB_DEVICE_<vid>:<pid>` wins over every heuristic and reports the override |
| `run` dispatch | serial prints the tty command with baud; storage prints the guest login; adb and unknown exit 3 with the right next command; every other class prints or executes the libusb attach command, including HID, audio, webcam, printer, Bluetooth and hub fixtures; `--kind` forces a view; `--dry-run`/`--json` print without executing |
| Multi-device | an interactive run prompts; a non-interactive run lists the devices and exits 2 instead of guessing |
| Instance policy | a missing instance is refused with the `-i NAME` hint; a saved instance is reused |
| Session auto | `auto on` persists `USB_TYPE_MODE=session`, the instance, and the baud, leaves the `lfa usb enable` opt-in alone, and installs the launcher hook; `auto off` returns to libusb-only behavior; `auto status` shows mode, instance, baud, overrides, and the last decision |
| List | `lfa usb list` adds a `[kind]` tag and JSON `kind`/`reason`; the human list accepts short `BUS/DEV` |
| Failure paths | no device prints the permission/hotplug hints and exits 2; a stale or absent `getprop` warning goes to stderr so `--json` stays parseable |
| Session fallback | **verified on the phone**: with the CH343 unplugged, the launcher printed `no device is attached; starting without USB.` and the Debian shell started; a `termux-usb` failure before the callback also fell back to the launcher instead of ending the session |
| Real USB hardware | **serial path verified** on the Vivo (Android 16) with the CH343 (`1a86:55d3`, CDC `02/02/01`): `lfa usb detect` reports `serial`; the tty bridge detaches `cdc_acm` from interface 0 with `USBDEVFS_DISCONNECT` inside `USBDEVFS_IOCTL`, picks bulk `82/02`, and `stty -F /dev/ttyUSB0 115200 raw` succeeds inside the guest in a normal login session. A reset during a read returned 2 bytes, and esptool 4.7.0 in the guest opens `/dev/ttyUSB0` and sends its sync. The attached ESP32-S3 did not answer the sync, and its 115200 ROM log produced only 1 byte after a manual EN reset, so the CH343 UART path on that board is still unconfirmed. The S3 native USB port is the next hardware check; that is a board-level issue, not a bridge failure |
| Preload composition | the bridge and USB shims both interpose `open()`; the bridge shim calls the weak `lfa_usb_open()` hook. Without it, `stty`/`head` failed with `No such file or directory` while `bash`'s redirection worked |
| ESP32-S3 native USB | **verified** on the Vivo with an ESP32-S3 (QFN56 rev v0.2, 8 MB PSRAM, 16 MB flash): the `USB` port enumerates as `303a:1001`, the tty bridge claims its CDC interface, and esptool 4.7.0 detects the chip, reads the MAC, and reports the flash size in both stub and `--no-stub` modes |
| ESP32-S3 flash | **verified**: `lfa usb flash` wrote an Arduino sketch built for `esp32:esp32:esp32s3` (bootloader at `0x0`, partition table at `0x8000`, app at `0x10000`) with `--no-stub write_flash`; esptool verified the hash of all three regions and the sketch ran after a reset |

## USB reset, pyserial shim, and VID:PID cache, 2026-12-14

Hardware run on the same Vivo phone with the CH343 (`1a86:55d3`) and the
ESP32-S3 native USB (`303a:1001`). The bridge is the pty relay, so these
checks exercise real bulk transfers and real control requests.

| Check | Result |
| --- | --- |
| pyserial shim delivery | **verified**: staged at `/usr/local/lib/lfa-usb/python` (rootfs `/tmp` was hidden by `--shared-tmp`); esptool 4.7.0 stops printing `Failed to get PID of a device on /dev/ttyUSB0` and selects the USB-JTAG reset from the advertised `303a:1001` |
| Shim without a node | host test: the shim advertises the bridged port when the session sets `LFA_USB_TTY`, even if Android's read-only `/dev` has no node |
| CH343 line control | **verified**: `CMD_C1` (`0xA1`, `wValue=0xC38C`, `wIndex=fct/dvs`) enables the UART and sets 115200; `CMD_C2` (`0xA4`) uses WCH's `0x20`/`0x40` mask. A reset now prints `ESP-ROM:esp32s3-20210327` on the COM port |
| No-button flashing | **verified end-to-end** over the CH343: `esptool flash_id` (default reset) detected the S3, uploaded and ran the stub, read the 16 MB flash and did `Hard resetting via RTS pin` — no BOOT/EN press |
| Native-USB reset | **not possible on this board**: on `303a:1001` neither `--before usb_reset`, nor `lfa usb boot`, nor a 1200-baud touch (with DTR asserted or released) moves the ROM loader; the same reset works on the CH343 port |
| Relay remainder | plumbing test fails a bulk OUT once; the relay retries the unsent bytes instead of dropping the frame (regression for esptool's sync being written once and lost) |
| Re-enumeration | after a manual reset the device moves to a new `/dev/bus/usb` path (`001/005` → `001/008`) and Android asks for permission again; classification still resolves from the VID:PID cache |

## Lazy-ESP32 compatibility, 2026-12-15

Lazy-ESP32 runs in the `ubuntu` container with its own esptool 5.7 in a venv
and shells out to it with `subprocess`. Python's `subprocess` closes every
descriptor above 2, so the session's fd 9 and control pipe never reach that
tool. The bridge now publishes the pty path and a line-report file instead.

| Check | Result |
| --- | --- |
| Nested tool, no inherited fd | **verified on the phone** in `temp-test-wireless`: `python3 -c 'subprocess.run(["esptool", …])'` detected the ESP32-S3, uploaded the stub, read the 16 MB flash and printed `Hard resetting via RTS pin` |
| Lazy-ESP32 esptool 5.7 | **verified**: `lfa usb run -i ubuntu -- .venv/bin/python3 -m esptool … flash-id` reads the flash info and hard-resets; esptool 5.x's exclusive `flock()` no longer aborts with `Permission denied` |
| Baud matrix, `flash_id` and a 256-byte read | **verified** at 115200, 230400, 460800 and 921600 after the baud poll moved from 200 ms to 20 ms; 5/5 `flash-id` at 460800 with esptool 4.7 and 5/5 with 5.7 |
| esptool stub flash reads | **verified on the phone** over the CH343: 256 B, 4 KB, and 16 KB reads match a `--no-stub` SHA-256 at 115200, 460800, and 921600 baud, and 4 MB reads produce the same SHA-256 at all three rates. Synchronous timed USB reads were cancelling and dropping partial packets; the bridge now keeps an async bulk-IN URB outstanding. A single 4 MB `--no-stub` read stops at the 2 MB boundary with a ROM CRC error; smaller no-stub reads and all stub reads verify |
| Lazy-ESP32 backup (option 6) | **verified**: `lazy_esp.py` option 6 reads through the esptool stub at 460800 into `backup_esp32_*.bin`; the saved image's 16 KB app slice (`af50f70d…`) and 4 MB slice at `0x10000` (`6e2d76a6…`) match the reference SHA-256 values. Lazy picks 8 MB because its size check matches esptool's `Embedded PSRAM 8MB` line (Lazy itself was not modified) |
| Board recovery | **verified**: after Lazy's factory reset erased the flash and stopped at the missing `arduino-cli`, the sketch was restored with `esptool --no-stub write_flash` (bootloader/partitions/app, `Hash of data verified`) |
| `arduino-cli` missing | Lazy's factory reset step 2 shells out to `arduino-cli`, which was not installed in the `ubuntu` container (the ESP32 core 4.0.0 was, 6.6 GB), so the step failed with exit 127. Installed `arduino-cli 1.6.0` into `~/.local/bin` and linked it into `/usr/local/bin`, because the session's `PATH` has no `~/.local/bin` |
| Factory reset, end to end | **verified** with Lazy-ESP32's own menu: `erase-flash` at 460800 (50 s), then `arduino-cli compile --clean --upload` wrote bootloader, partitions, `boot_app0` and app at 921600, every region `Hash of data verified`, then `erase_region` cleared NVS/OTA. The stub writes, reads and erases at 460800/921600 are fine |
| Grandchild reattach | plumbing test: a `close_fds=True` grandchild opens the published pty and its RTS report reaches the chip's control request (`[1, 0, 2]`) |
| Stale session | host test: with the bridge descriptor closed and no pty path, the shim lists no port instead of advertising one that opens with `EBADF` |
| Stale device cache | observed on the phone: after the board re-enumerated (`001/005` → `001/002`) `lfa usb run` reported no visible device until `lfa usb refresh`; the next session used the new path |
| USB backup profiles | **host-verified**: `lfa usb boards`, board-specific default baud, `--size`/auto size detection, `read-flash` wrapper, and SHA-256 receipt; a phone run is pending |
| Universal USB identification | **host-verified** with fake descriptors: `lfa usb info` and `--json` report type/vendor/class/interfaces/action for serial, storage, ADB, HID, audio, webcam, printer, Bluetooth, hub, vendor, RP2040, STM32 DFU, Arduino and iPhone rows; `lfa usb types` lists every recognised class. **Phone-verified** against cached real descriptors: the CH343 shows as `CH343 USB-UART bridge` and the ESP32 as `Espressif ESP32 USB-JTAG serial`, with interfaces and actions. **Phone-verified** compatibility routing: the same cached rows now produce `lfa usb tty` for the CH343 and ESP32, and every non-serial/storage/adb class produces a libusb attach command; a live HID/audio device is still pending |
| Android bridge commands | **phone-verified** on the Vivo (Android 16): `lfa android status` shows the new `open`/`share` capabilities; `notify`, `open` (file and URL) and `share` work; guest clipboard/open/share wrappers queue through `/tmp/lfa-android-outbox` and `lfa android pump` clears them. Clipboard `set` returns 0 but `get` is empty, and direct `termux-clipboard-get` is empty too, so background clipboard reads are blocked by the platform/Termux:API on this device |

## USB bridge, 2026-11-18

Host verification of the `lfa usb` bridge. `termux-usb` and `proot-distro` are
faked, so the complete host path is exercised without hardware. The Android
permission dialog, a real descriptor, real transfers and flashing still need a
phone with an OTG adapter; do not claim them before that run.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=872 FAIL=0` |
| Descriptor parser (`python3 lib/usb-desc.py --selftest`) | device and configuration descriptors parsed; sysfs blob built |
| Serial bridge (`python3 lib/lfa-usb-tty.py --selftest`) | CH340 and FTDI divisor encoding, CDC/CP210x/FTDI detection, endpoint selection, FTDI modem-control requests and multi-packet status stripping |
| Preload build | `lib/lfa-usb-node.c` built for the guest architecture, no `DT_NEEDED`; aarch64 prebuilt bundled |
| Preload map | `open()` on a mapped node returns a duplicate of the inherited fd; reads and writes reach it; an unmapped node is untouched; DTR/RTS ioctls succeed and are forwarded to the bridge |
| Enumeration | `termux-usb -l` JSON parsed into `devices.tsv`, `sys/`, and `state.env` |
| Guest view | `lsusb` default, `-d`, `-s`, `-t`, `-v`, `-V`, and missing-bridge paths |
| sysfs shape | device, configuration, interface and endpoint directories written from the descriptors, with the attributes usbutils reads |
| Guest helper | `lfa-usb status`, `info`, `path`, `fd`, `desc`, and `help` |
| Real access | `lfa usb exec` ran the Termux:API callback and entered the guest with `--shared-tmp`; the run script was removed |
| Attach | descriptor pass wrote the sysfs tree; session bound it at `/sys/bus/usb/devices`, mapped `001/002=<fd>`, preloaded the node helper, and created the placeholder node |
| TTY | `/dev/ttyUSB0` session forwarded baud and the client command to `lfa-usb-tty.py`; a fake-device harness relayed bytes through the pty in both directions |
| ESP32 flashing | `--install`, `probe` -> `flash_id`, and `write` wrapper checked for `--port /dev/ttyUSB0` and the requested baud; a real board is not run |
| Hotplug | `lfa usb watch --count 1` printed the initial add event |
| Status honesty | a working `termux-usb -l` counts as proof that Termux:API is installed when `pm` cannot list packages, and a feature list without `usb.host` reads "not advertised" |
| Instance selection | USB commands reuse the instance saved by `lfa usb enable`; a saved-but-missing or unset instance prints the exact `-i NAME` hint instead of exiting silently |
| Failure paths | missing client, non-JSON `termux-usb` output, and old `termux-api` without `-E` reported honestly |
| Real USB hardware | **not yet run** |

The session preload was also exercised outside the fake harness: with a
regular file standing in for the usbfs descriptor, `open()` on a mapped node
returned a duplicate of that descriptor; with a synthetic sysfs tree bound
over `/sys/bus/usb/devices`, the host `libusb`/`lsusb` enumerated the device,
including its strings, interface class, endpoint address, packet size, and
serial number. That test found three requirements that are now handled:
libudev rejects a syspath whose filesystem is not sysfs, libusb's init fails
when the udev hotplug monitor cannot be created in an Android guest, and
usbutils reads `bMaxPacketSize0`, `bcdDevice`, `bmAttributes`, `maxchild`
and the lane counts straight from sysfs. `lsusb -t` stays empty because the
tree has no host-controller root hub.

## Android notifications, 2026-11-22

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=881 FAIL=0` |
| Newer release | terminal notice plus one `termux-notification` call with `--id lfa-update` |
| Same version | no second Android notification |
| Older release | no notice |
| Opt-out | `LFA_NO_UPDATE_CHECK=1` silences the check; `LFA_NO_ANDROID_NOTIFY=1` keeps the terminal notice |
| CLI success notice | `ui_ok` from `lfa update` posted `Update complete!` to the fake Android notifier |
| Delivery failure | a failed or timed-out `termux-notification` prints a hint and does not slow later `lfa status` calls |
| Real Android delivery | **not verified in this session**; `termux-notification` timed out, so the terminal notice is the fallback until Termux:API responds |

## Fresh Arch reinstall, 2026-11-08

The Vivo V2437 was wiped and rebuilt through LFA, then themed from the host.

| Step | Result |
|---|---|
| `lfa remove -i arch -y` | old 3.0G container removed |
| `lfa install --distro archlinux --desktop xfce4 --backend x11 --user pdev -i arch` | completed in 29m 16s |
| `lfa wayland install -i arch --config ~/host-config.tar.gz --resolution 2408x1080 --wallpaper ~/lfa-wayland-wallpaper.jpg` | 91 packages plus Hyprland, profile and host configs applied |
| Session | Sway at 2408x1080; Waybar, SwayNC, SwayBG, kitty, wofi |
| Host look | host wallpaper, graphite and teal Waybar, kitty, wofi, swaync, GTK dark, Adwaita Sans 11, Adwaita-Tiny cursor, Starship prompt with `pdev@arch` |
| Battery | 46% charging, refreshed by the Termux:API loop |
| Fastfetch | host config and Arch wordmark render correctly |
| Hyprland | installed; still blocked by the missing DRM render node |

## Wayland session, 2026-11-08

Verified on the Vivo V2437 (Android 16, SDK 36, aarch64) with the unreleased
Wayland changes.

| Check | Result |
|---|---|
| Host suite | `PASS=721 FAIL=0` |
| `lfa wayland install -i arch --resolution 2408x1080` | packages and profile installed |
| `lfa wayland start -i arch` | Termux:X11, Sway, Waybar, SwayNC, and SwayBG started |
| Nested output | `swaymsg` reported `2408x1080`; `grim` screenshot checked |
| Battery bridge | Waybar showed the Android percentage and charging state |
| `lfa wayland status -i arch` | `session: running (Sway)`, `drm: render=none` |
| Hyprland 0.57.1 | config parses; start aborts with `CBackend::create() failed!` because no writable render node exists |
| `lfa wayland stop -i arch` | compositor and bar processes removed |

The Wayland session uses Sway's X11 backend and the pixman renderer. Hyprland
cannot start on this device: `/dev/dri/card0` is `system:system` mode `660` and
`/dev/dri/renderD128` is absent. The Sway profile keeps the Hyprland keybinds,
gaps, borders, colours, and bar layout. See [WAYLAND.md](WAYLAND.md).

## Android storage, 2026-11-06

Verified on the Vivo V2437 (Android 16, SDK 36, aarch64) with the unreleased
storage changes.

| Check | Result |
|---|---|
| Host suite | `PASS=721 FAIL=0` |
| Thunar false X | gid 1023; folder icons normal; screenshot checked |
| `lfa storage exec` | shell and Python scripts from `/storage/emulated/0` ran from a `/tmp` copy |
| `lfa storage data` | adb at `127.0.0.1:5555`; `list` and `pull` worked for `Android/data` and `Android/obb`; guest read the copy |

The X was `emblem-unreadable`, not an access error. Android mounts the tree
as `1023:1023` with mode `2770`, and the desktop user was outside group 1023.
The fix makes gid 1023 the primary group. `chmod` stayed impossible because
the FUSE mount fixes the mode and is `noexec`.

Android 11 and later also deny `Android/data` and `Android/obb` to every app.
"All files access" did not help. adb runs as the shell user, so
`lfa storage data pull` copies the folders into shared storage. The copy is a
snapshot, not a mount.

## Android CI, SDK cutoffs, and compatibility layers, 2026-11-05

Verified on the Vivo V2437 (Android 16, SDK 36, aarch64, Termux 0.118.3,
proot-distro 5.10.3) and on the host. The emulator workflow is new and has
not run on GitHub Actions yet. The Oppo A37fw (Android 5.1, SDK 22) was off
the network during this pass, so the legacy-device rows remain pending.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=721 FAIL=0` |
| On-device VNC scenario (`termux-e2e.sh`) | `PASS=14 FAIL=0` |
| On-device Both → VNC/X11 switch | `PASS=22 FAIL=0` |
| On-device X11 scenario | `PASS=14 FAIL=0` |
| `bash -n` on the installer, libraries, tests, and CI helpers | clean |
| Matrix generator (`smoke` / `reduced` / `full`) | 6 / 23 / 674 scenarios, sharding validated |
| Python helpers | `py_compile` clean |
| SDK 24/25 boundary | X11 and Both refused; VNC selected; legacy repo path not used |
| `lfa compat` | systemctl, logind, upower, snap, and bwrap enabled and exercised; CPU Vulkan installed lavapipe; Alpine OpenCL refused honestly |
| `lfa android` | battery, clipboard, and notification bridge exercised; stalled Termux:API calls now time out instead of hanging |
| `lfa install --software` | Alpine CLI install with `python,git,htop`; `software-probe.sh` `PASS=12 FAIL=0 SKIP=10` |
| VirGL fallback | device GLX context failure detected; instance switched to llvmpipe; `xfwm4` stayed running |

### Device scenarios

| Scenario | Result |
|---|---|
| VNC start/stop | RFB port 5901 listening, Xvnc and xfce4-session running, port closed after stop |
| Both switch | VNC start, X11 start, X11 socket and `xdpyinfo`, switch back to VNC, shared Termux:X11 kept for the other instance |
| Android bridge | `lfa android status/test/refresh`, battery data, clipboard wrapper, queued notification and `pump` |
| Compatibility shims | `loginctl list-sessions`, `upower -d`, `snap list`, `bwrap -- /bin/echo`, `systemctl start/stop` |
| Software | `lfa install --software python,git,htop`; Python 3.14.10, Git 2.54.0, htop 3.5.3 |
| VirGL failure | initial xfwm4 `BadValue` with virpipe, automatic `NEED_VIRGL="0"` restart, llvmpipe GLX and live `xfwm4` |

### Device findings fixed in this pass

1. The E2E harness wrote logs to `/tmp`, which is read-only on Android; moved
   to `$TMPDIR`/`$PREFIX/tmp`.
2. `lfa status` crashed on a fresh install because its PID helper existed only
   in the generated helper library.
3. X11 was reported as running for every instance because the check was global.
4. `lfa start --vnc` claimed success when port 5901 was not listening, and a
   VNC server owned by another instance was mistaken for this one.
5. VNC attached to a leftover Termux:X11 server on display `:1`, so `xfwm4`
   died with a GLX `BadValue`; each start now frees `:1` from the other backend.
6. VirGL could be present but unable to create a GLX context; LFA now falls
   back to llvmpipe once and records `NEED_VIRGL="0"`.
7. Termux:API helpers could hang the CLI; probes now time out and refresh only
   touches enabled capabilities.
8. `lfa compat status` showed `rootfs` instead of the instance name, and a
   failed Vulkan/OpenCL package install still marked the shim enabled.
9. `lfa remove` exited silently without deleting the instance because Android
   `du` returned non-zero while still printing a size; the size probe is now
   best-effort and the host suite covers the failure (`P2`).

### Device/emulator verification still required

- The PR smoke matrix on GitHub Actions (6 scenarios).
- Android 5/6 and Android 7.0/7.1 refusal paths on real devices or emulators.
- Real VNC RFB handshake and framebuffer pixel probe (`vnc-probe.py`) on the
  emulator image.
- The full 674-scenario sharded matrix.

The intended evidence is uploaded by `collect-artifacts.sh`: logcat,
`getprop`, a screenshot, `lfa-diagnostics.tar.gz`, `termux-logs.tar.gz`, and
the tail of `start-linux-session.log`.

## Both backends, 2026-11-04

Unreleased development verification on the Vivo V2437, Android 16 (SDK 36),
aarch64, Termux 0.118.3, proot-distro 5.10.3.

### Automated

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=491 FAIL=0` |
| Device suite (`./tests/device-matrix.sh`) | `PASS=404 FAIL=0` (last device run before the CLI feature) |
| `bash -n` on the installer, libraries, and tests | clean |

### Device scenarios

| Scenario | Result |
|---|---|
| Guided setup, Ubuntu 24.04 + XFCE4 + Both (`bothdev`) | completed in 40m27s; `SERVER="both"` in setup.conf and the guest config |
| Installed packages | host `termux-x11-nightly`; guest `vncserver`, `Xvnc`, VNC password, XFCE session |
| First Both desktop start with blank input | `Invalid selection.`, no remembered-backend file, no server started |
| Start Termux:X11 | `termux-x11 :1`, `xfce4-session`; guest `xdpyinfo` reports display `:1` |
| Start VNC | `vncserver :1`, `xfce4-session`; RFB `003.008` banner on `127.0.0.1:5901` |
| Remembered choice | X11 and VNC were each preselected on the next start; blank input used the stored value |
| Terminal-only start | root shell opened and `last-server-<instance>` kept its previous value |
| `lfa stop`, X11 | `termux-x11` and `xfce4-session` gone; `.X11-unix` empty, no `.X1-lock` |
| `lfa stop`, VNC | `vncserver`, `Xtigervnc`, proot wrapper, and keepalive all gone |
| Menu 12 on an X11-only Ubuntu install | installed `tigervnc-standalone-server`, wrote Xstartup/password, set `SERVER="both"` |
| Menu 12 on a VNC-only config | enabled Termux:X11 as the second backend, set `SERVER="both"` |
| Backend added by Menu 12 | removed the stale remembered-backend file |
| `lfa start --server x11` / `--server vnc` | started the requested backend with no menu; invalid value exited 1 |
| Guided Both autostart prompt | offered VNC, Termux:X11, and None; cancelling the summary changed nothing |

### Findings fixed during device testing

1. N3 assumed `termux-x11` was missing. On a device that already has it, the
   test took the "already installed" branch and failed. The test now removes
   the real Termux prefix from `PATH` for that case.
2. `lfa stop` left the VNC proot wrapper and `sleep 3600` loop alive after
   the X server was gone. The keepalive is now `exec sleep 2147483647`, and
   stop escalates to SIGKILL if the wrapper does not exit.
3. Menu 12 warned that `tigervnc` was missing on a healthy Both install.
   `vncserver` and `Xvnc` are absolute symlinks into `/etc/alternatives`;
   the host-side check followed them into the host's `/etc`. Guest checks now
   accept symlinks.

Not exercised on hardware in this pass: Android 5/6 display-server hiding,
GNOME with Both, and the actual Termux:Boot reboot path. Those remain covered
by the stubbed host suite only.

## CLI, switching, and removal, 2026-11-04

Host verification only in this pass. The new commands are exercised with the
stubbed Termux environment; the next device pass should repeat the switch
matrix on the Vivo and the refusal path on the Oppo. The Oppo was not
reachable over SSH during this pass, so its Android 5 path is covered by the
stub suite only.

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=491 FAIL=0` |
| `lfa` runtime copy | `lfa` and `lfa-lib.sh` generated |
| `lfa install --backend both -i <name>` | `SERVER="both"`, desktop config, JSON status |
| `lfa switch x11 --remove-old` | guest TigerVNC package removal, VNC config deleted, config `SERVER="x11"` |
| `lfa switch vnc --remove-old --force` | host `termux-x11-nightly` removed, config `SERVER="vnc"` |
| Shared Termux:X11 | refused without `--force`; config left on `both` |
| Boot script ownership | switching another instance does not rewrite a boot script that targets a different one |
| `lfa autostart vnc|none` | boot script and `DO_AUTOSTART` updated |
| `lfa notice off|on|status` | preference file and reported state round-trip |
| Explicit `-i` | invalid name exits 1 in `lfa start`, `lfa shell`, and `lfa stop` |
| Non-interactive Both start | exits 1 with "no default is remembered" instead of guessing |
| Android 5/6 switch/install to X11 or Both | refused with explanation, `--remove-old` warning, and VNC restore command |

The test suite now also runs a `lfa shell -i <name> --root` case to prove that
option order does not drop the instance.

## Android 5 legacy verification, 2026-11-04

Device: Oppo A37fw, Android 5.1.1 (SDK 22), aarch64, 2 GB RAM, 3.6 GB free.
Termux runs the frozen Android 5 repositories; proot-distro v4.2.0 was
installed from source by the installer.

| Check | Result |
|---|---|
| Device suite (`./tests/device-matrix.sh`) | `PASS=404 FAIL=0` (last device run before the CLI feature) |
| Guided setup menu | `LEGACY MODE: Android 5/6 detected`; X11 and Both absent; VNC selected automatically |
| Fresh install, Alpine 3.18 + XFCE4 + VNC (`legacyvnc`) | completed in 9m38s; 3686 MB free reported, 2500 MB needed |
| Guest packages | `vncserver`, `Xvnc`, `xfce4-session`, VNC password, Xstartup |
| VNC desktop | RFB `003.008` on `127.0.0.1:5901`; `Xvnc`, `xinit`, and `xfce4-session` running |
| `lfa stop` | Xvnc, vncserver, xinit, xfce4-session, and the proot wrapper all gone; `.X11-unix` empty |
| Existing `SERVER="both"` config run through Menu 12 | clamped to `SERVER="vnc"`, `AUTOSTART_SERVER="vnc"`, remembered choice removed |
| `lfa start` after clamping | showed only `Desktop available: xfce4 via vnc`; no X11/Both menu |

The legacy suite needed `python3` for the test shims; it was installed from the
main Termux repository. The installer itself does not use Python.

### Findings fixed on Android 5

1. Toybox `df` does not accept `-Pk` and reports `10.8G 7.2G 3.6G`. The
   preflight parsed `3.6` as zero blocks and refused the install. `lfa_free_mb`
   now uses `stat -f`, then the human value.
2. Alpine's TigerVNC `vncserver` has no `-kill`. Its Xvnc re-parents to init
   and survives the proot wrapper, so stop left the desktop running. Stop now
   kills the managed `:1` processes with anchored patterns.
3. The first fallback pattern was unanchored and killed the invoking SSH
   shell. Patterns now match `argv[0]` only.
4. Menu 12's legacy clamp changed `SERVER` in memory only. It now persists
   `vnc`, forces the autostart backend to VNC, and clears the remembered choice.

## v1.7.1 verification, 2026-11-01

This release is a hardening pass based on the audit in `issues.md`: 54
findings, with 38 fixed, 11 partial, and 5 deferred. See `tracker.md`.
Post-release findings #55 to #57 were fixed in v1.7.1.

### Automated

| Check | Result |
|---|---|
| Host suite (`./tests/test-all.sh`) | `PASS=356 FAIL=0` |
| `shellcheck -S warning install_linux.sh lib/*.sh tests/*.sh` | clean |
| `bash -n` and `sh -n` on every script | clean |
| CLI surface (`--version`, `--help`, unknown option) | exit 0, 0, 2 |
| CI workflow (`.github/workflows/ci.yml`) | runs the three checks above on push and PR |

New behavioural tests cover stale display `:1` release and live-server respect
(M4), pidfile command-line verification (M6), disk-space refusal (M7), and
interrupt cleanup of the secret-bearing setup script (M8). The v1.6.1 GNOME
system-bus and locale checks are also included.

### Device: Vivo V2437, Android 16 (SDK 36), aarch64

The repository was copied to `~/Linux-For-Android` in Termux, and every check
below ran on the phone itself over SSH with `LFA_VERSION="1.7.1"`.

| Check | Result |
|---|---|
| `./tests/test-all.sh` on the phone | `PASS=356 FAIL=0` |
| `./install_linux.sh --version` | `Linux for Android Manager 1.7.1` |
| `./install_linux.sh --help` | lists all flags, exit 0 |
| `./install_linux.sh --list` | `ubuntu` |
| `./install_linux.sh --diagnostics` | bundle written, `report.txt` and redacted config, mode 0600 |
| Menu 12 on the existing Ubuntu install | statoverride sanitised, snapd pinned off, session runtime refreshed |
| `lfa start` (Ubuntu 24.04, XFCE4, Termux:X11) | desktop live; `xfce4-session`, `xfwm4`, `xfce4-panel`, and `xfdesktop` running |
| `lfa stop` | `termux-x11` gone, `.X11-unix` empty, `.X1-lock` removed |
| Alpine CLI install and uninstall | installed in 5m11s, `user` and sudo ritual present; uninstall removed the rootfs, pidfile, log, and runtime dir (#49) |
| Documentation gate (Z) | guide present, both index links resolve, every relative doc link resolves |
| Every install-menu application (v1.7.1) | Python 3.12.3, Git 2.43.0, Node 26.13.0/npm 11.20.0, curl 8.5.0, wget 1.21.4, neofetch 7.1.0, htop 3.3.0, VS Code 1.144.0, Firefox, Chromium, LibreOffice 24.2, VLC, GIMP, and Antigravity all launch |

Screenshot from 2026-10-31 on a real device:

![Ubuntu XFCE on the Vivo V2437](screenshots/vivo-ubuntu-xfce-x11-v170.png)

#### A note on the test environment

The first device runs appeared to wedge `sshd`. New connections reached the
listener but never received a banner, and `sshd` kept `CLOSE_WAIT` sockets
with no child process. The cause was Android's phantom-process killer. An XFCE
session plus the stub test suite pushes Termux past the default child-process
limit, and Android silently kills the surplus processes, including `sshd`.
Disabling the monitor
(`settings put global settings_enable_monitor_phantom_procs false`, the same
change the README asks users to make in Developer options) made the device
stable for the whole run. The troubleshooting section documents this as the
phantom process killer. It is a device setting, not a project defect.

Previous hardware results for v1.6.1 and earlier are recorded below.

Live validation on two physical devices, 28 and 29 October 2026. Every item
below was reproduced on hardware, fixed, then re-verified on the device.
Nothing in this report is inferred from the unit suite alone.

- Suite: `tests/test-all.sh`, `PASS=273 FAIL=0` on host, Vivo, and Oppo
- Versions: v1.5.6 and v1.5.7
- Scope: X11 (Termux:X11) and VNC, all 8 supported distributions, plus Android
  5.1.1 legacy mode

## Devices

| | Vivo V2437 | Oppo A37fw |
|---|---|---|
| Android | 16 (SDK 36) | 5.1.1 (SDK 22) |
| ABI and kernel | aarch64, 6.1.145 | aarch64, 3.10 |
| RAM | 7.5 GB plus 8 GB swap | 1.8 GB, no swap |
| proot-distro | v4 (containers layout) | 4.2.0 (installed-rootfs layout) |
| Backend | Termux:X11 and VNC | VNC only |

## Defects found and fixed

### Desktop startup

| # | Defect | Root cause | Fix |
|---|---|---|---|
| 1 | Black desktop, "Unable to contact settings server" on openSUSE and Arch | `dbus-launch`'s forked daemon dies immediately under proot | Launchers use `dbus-run-session -- <session>`; `dbus-launch` remains as a fallback |
| 2 | No session at all on openSUSE | `/etc/machine-id` empty and read-only | Generated once per rootfs during install and menu 12 |
| 3 | `lfa start` hangs on a dead desktop after switching distros | Shared `$PREFIX/tmp` keeps dead D-Bus and `/tmp/.X11-unix/X1` sockets | Cleared before each X11 start, only when no `termux-x11 :1` is running |

### Image decoding

| # | Defect | Root cause | Fix |
|---|---|---|---|
| 4 | Whole session aborts with `Gtk:ERROR ... Bail out!` on Kali, Arch, Fedora, and Void | glycin decodes PNG and JPEG in a bubblewrap sandbox; proot cannot create namespaces | `/usr/local/bin/bwrap` shim triggers glycin's unsandboxed fallback |
| 5 | Every icon missing on Fedora 44 and Void | gdk-pixbuf ships without PNG and JPEG backends | `glycin-loaders` or `glycin-loaders-all` installed when available |

### Wallpaper

| # | Defect | Root cause | Fix |
|---|---|---|---|
| 6 | First login is black until the wallpaper is re-applied | Applier ran before xfdesktop created its backdrop keys | Waits for `workspace*/last-image`, seeds `monitorscreen`, and nudges `xfdesktop --reload` |
| 7 | No wallpaper on Arch | No `xrandr`, so the real connector was never seeded | Seeding no longer depends on `xrandr` |

### Distro specific

| # | Distro | Defect | Fix |
|---|---|---|---|
| 8 | openSUSE Tumbleweed | `dbus-1-x11` removed upstream, install failed three times | `dbus-1-daemon dbus-1-tools` |
| 9 | Void | No fonts, text rendered as boxes | `dejavu-fonts-ttf` |
| 10 | Void | No `vncserver` wrapper, VNC could not start | Direct `Xvnc` fallback with the same password, geometry, and session |
| 11 | All VNC | TigerVNC 1.15 and later rejects `-geometry` | Geometry written to `~/.vnc/config` and `~/.config/tigervnc/config` |
| 12 | Alpine on Android 5/6 | Image ships edge repos; edge glib and GTK abort on kernel 3.10 with `ENOSYS` | Legacy installs pin `v3.18`, use a minimal XFCE set and `font-dejavu` |

Legacy Alpine went from 11m13s and 956 MB with a crashing desktop to 3m32s and
204 MB with a working VNC desktop.

## Install and live-desktop matrix (Vivo, XFCE, Termux:X11)

| Distro | Install | Time | Size | Live desktop |
|---|---|---|---|---|
| Ubuntu 24.04 | pass | n/a | 1.9 G | pass, light and dark, clean first login |
| Kali Rolling | pass | 38m | 1.8 G | pass |
| Fedora 44 | pass | 12m | 1.1 G | pass |
| openSUSE Tumbleweed | pass | 11m | 831 M | pass |
| Arch Linux ARM | pass | 18m | 1.6 G | pass |
| Void Linux | pass | 10m | 1.1 G | pass |
| Alpine edge | pass | 3m | 649 M | partial: desktop and wallpaper render, `xfce4-panel` does not start |
| Debian (CLI) | pass | n/a | 195 M | CLI only, by design |

VNC was verified live on Void with direct `Xvnc` and on legacy Alpine 3.18 on
the Oppo. The wallpaper, panel, clock, and menus were correct.

## Android 5.1.1 (Oppo A37fw)

- `debian-4452` CLI: realistic prompt, `hostname`, ritual `sudo` password
  prompt, and an in-place upgrade through menu 12 applied cleanly.
- `lfa5` (Alpine 3.18, XFCE, VNC): 3m32s, 204 MB, desktop confirmed by
  screenshot.

## Known limitations

- Alpine edge on the Vivo: the session and wallpaper render, but
  `xfce4-panel` does not start. This did not reproduce on legacy Alpine 3.18,
  which works. It appears to be an edge packaging issue rather than a launcher
  issue.
- Void over VNC: the window manager and desktop start, but the panel is
  inconsistent. Void over X11 works.
- Wayland is not supported. All work targets X11 or VNC.
- GNOME is experimental. It was validated on the Vivo (Android 16) with Ubuntu
  24.04 and GNOME 46. `gnome-shell --x11` renders over both Termux:X11 and
  VNC, and `gnome-terminal` and Nautilus launch from the session. Session
  services such as logind, portals, and the session manager are still absent,
  so login and logout, screen locking, and settings panels remain broken. Two
  proot patches are documented in the README: a private system D-Bus, without
  which the shell dies with "A connection to the bus can't be made", and a
  UTF-8 locale published to the session bus, without which GTK apps exit with
  status 8. First-login overview and black window shadows under software
  rendering are cosmetic and expected.
