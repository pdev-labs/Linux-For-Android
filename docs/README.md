# Documentation index

Start here to understand the project rather than install it.

| Document | What it answers |
|---|---|
| [README](../README.md) | What it does, screenshots, install, troubleshooting |
| [FAQ.md](FAQ.md) | Short answers: root, VM vs proot, Android versions, GPU, Docker, storage |
| [AUTHORS.md](../AUTHORS.md) | Project authorship and credits |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Diagnosis: evidence, root causes, verification, recovery |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the installer, launchers, and display back ends fit together |
| [WAYLAND.md](WAYLAND.md) | Nested Wayland sessions, the Sway profile, and why Hyprland needs a DRM node |
| [DECISIONS.md](DECISIONS.md) | Why proot, why Wayland runs nested, why the sudo shim is a ritual |
| [TEST-REPORT.md](TEST-REPORT.md) | What was verified, on which device, with which version |
| [CI-ANDROID.md](CI-ANDROID.md) | Android emulator workflows, matrix tiers, pinned APKs, and gaps |
| [RELEASING.md](RELEASING.md) | Stable, rolling and alpha release channels, downloadable assets, and how a build is published |
| [ALPHA.md](ALPHA.md) | Installing and setting up the 2.0.0-alpha snapshot, and returning to stable |
| [INCOMPATIBLE.md](INCOMPATIBLE.md) | Software that cannot run, and why shims cannot fix kernel limits |
| [USB.md](USB.md) | Real USB devices in the guest: /dev/bus/usb, /dev/ttyUSB0, esptool, and their limits |
| [CAMERA.md](CAMERA.md) | Android camera in the guest: userspace /dev/video0 V4L2, scrcpy, stills, torch, and limits |
| [MICROPHONE.md](MICROPHONE.md) | Android microphone: live `scrcpy --audio-source=mic` PulseAudio source, Termux:API recording fallback, and limits |
| [AUDIO-LATENCY.md](AUDIO-LATENCY.md) | Low-latency audio output: PulseAudio AAudio sink (`module-aaudio-sink`), OpenSL ES latency fallback, slot autostart, benchmark and limits |
| [DISTCC.md](DISTCC.md) | Distributed C/C++ builds: Termux/guest distccd workers, loopback default and opt-in `--lan`, manual or private-LAN peers, compiler checks, local fallback and limits |
| [DISPLAY.md](DISPLAY.md) | Phone and desktop display profiles: Xft DPI, XFCE/LXQt scaling, fonts, watcher, and DeX limits |
| [SCRATCH.md](SCRATCH.md) | Scratch sessions: temporary home or rootfs clone, isolation, cleanup, --keep, and limits |
| [SLOTS.md](SLOTS.md) | Instance slots: per-instance display/VNC/Pulse/SSH ports, locking, and opt-in guest sshd |
| [HEADLESS.md](HEADLESS.md) | Headless background servers: no desktop, opt-in guest sshd, PID/log state, and Termux:Boot hook |
| [MEMGUARD.md](MEMGUARD.md) | Memory guardian: polling `/proc/meminfo`, thresholds, notifications, and opt-in headless relief |
| [BUNDLE.md](BUNDLE.md) | Portable instance bundles: create/info/verify/restore, manifest, checksums, and safe replacement |
| [SNAPSHOTS.md](SNAPSHOTS.md) | Local snapshots and portable migration: create/list/verify/restore/delete, export/verify/import, manifest/checksums, exclusions, pre-restore safety, space checks, and limits |
| [SERVE.md](SERVE.md) | Phone-as-server mode: headless keepalive, opt-in guest sshd, pairing/QR and fingerprint, web desktop share, wake-lock holders, battery/thermal hints, boot hook, and limits |
| [RECIPES.md](RECIPES.md) | Declarative environment recipes: `lfa-recipe-v1` format, built-ins, apply/dry-run/hooks trust, export, and limits |
| [DOCTOR.md](DOCTOR.md) | Self-healing doctor: host-side checks, safe fixes, `--yes` destructive snap cleanup, JSON output, and limits |
| [SHIELD.md](SHIELD.md) | Guest-only path locks (`lfa shield`): per-instance policy, in-place proot mask binds and aliases, new-session semantics, JSON, and honest limits |
| [FEATURES.md](FEATURES.md) | Feature center (`lfa features`): read-only status for all services, per-instance features and tools, TUI keys, plain/JSON output, canonical confirmed toggles and limits |
| [TAILSCALE.md](TAILSCALE.md) | Temporary Tailscale userspace spike (Termux/Android build, SHA-256 verify, isolated temp env), serve passthrough, and limits |
| [CONTAINERS.md](CONTAINERS.md) | Optional userspace OCI runtimes in the guest: Podman (vfs + crun) and udocker, with limits |
| [ADB.md](ADB.md) | Phone as its own adb host: Wireless debugging, the guest adb client, limits, and recovery |
| [SHARING.md](SHARING.md) | Files between distros: the `/shared` folder, `/distros/<name>`, and the read-write limit |
| [issues.md](../issues.md) | Every known defect and limitation, with severity and status |
| [ghissue.md](../ghissue.md) | Repository-level improvements: metadata, CI, releases |
| [tracker.md](../tracker.md) | Live progress for the audit above |
| [CHANGELOG.md](../CHANGELOG.md) | Release history and the version-numbering note |
| [CONTRIBUTING.md](../CONTRIBUTING.md) | How to change code and test it on a real device |
| [SECURITY.md](../SECURITY.md) | Threat model, what is deliberately not protected, how to report |

## Reading order for a new contributor

1. `README.md` quick start. You should be able to run the suite.
2. `ARCHITECTURE.md`. The mental model in ten minutes.
3. `DECISIONS.md`. Read this before proposing a real Wayland session or systemd.
4. `TROUBLESHOOTING.md`. The failures users hit.
5. `issues.md`. Pick an item marked partial or deferred.
6. `CONTRIBUTING.md`. The lint and device-test gate before a pull request.

## For machine readers

- [llms.txt](../llms.txt) is a short, link-based index for LLM crawlers and
  answer engines, with a one-paragraph definition and the honest limits.
- [llms-full.txt](../llms-full.txt) is a single-file bundle of the README, FAQ,
  and documentation. Regenerate it with `tools/build-llms-full.sh` after
  changing any listed document; CI fails when it is stale.
- [CITATION.cff](../CITATION.cff) lets GitHub render a "Cite this repository"
  entry.
