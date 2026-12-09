# Working in this repository

Guidance for AI coding agents and automated contributors. Read this before
changing anything, then read [CONTRIBUTING.md](CONTRIBUTING.md) and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## What this project is

Linux for Android Manager (LFA) is a Bash installer and manager that runs a
Linux userspace and desktop inside Termux through `proot-distro`. It is not a
VM, container, or security boundary. Do not add features that imply kernel
isolation that `proot` cannot provide.

## Branch and release rules

- `main` is the stable line (currently `v1.7.1`). Do not mix alpha features
  into it.
- `alpha` carries the 2.0 line, including the guest `/dev` and `/proc` bridge.
- Do work on a dedicated branch and open a pull request against the correct
  base (`main` for stable, `alpha` for 2.0 work).
- Never commit credentials, keystores, tokens, or logs that contain them.

## Commands

```bash
# Lint (warnings are errors)
shellcheck -S warning install_linux.sh lib/*.sh tests/*.sh tools/*.sh .github/scripts/android/*.sh

# Parse every script
bash -n install_linux.sh
for f in lib/*.sh tests/*.sh tools/*.sh .github/scripts/android/*.sh; do bash -n "$f"; done

# Full host suite: stubbed, no network, no root, no real installs
bash tests/test-all.sh

# Regenerate the LLM documentation bundle after editing listed docs
bash tools/build-llms-full.sh
```

The host suite ends with `PASS=<n> FAIL=0`. The README states that same count,
and CI fails when it drifts. Update the README when you add or remove tests.

The suite needs `bash`, `coreutils`, `timeout`, `python3`, and `script` from
util-linux (the pty test is skipped when `script` is absent).

## Layout

- `install_linux.sh`: entry point, menus, CLI dispatch.
- `lib/*.sh`: installer, distro, desktop, backend, sudo, storage, USB, and
  bridge modules. Sourced, not executed.
- `lib/*.c` and `lib/build-bridge-shim.sh`: freestanding preloads for the
  guest `/dev` and `/proc` bridge.
- `tests/`: host suite and Android emulator helpers.
- `.github/workflows/`: host CI, Android emulator matrix, and release jobs.
- `docs/`: architecture, compatibility, troubleshooting, and test evidence.
- `llms.txt` and `llms-full.txt`: generated/curated machine-readable docs.

## Testing expectations

- Run the host suite before every pull request.
- Android changes also need an emulator scenario; see
  [docs/CI-ANDROID.md](docs/CI-ANDROID.md). Device-only behaviour must be
  labelled as such in the test report.
- Do not weaken a test to make a failure pass. Fix the cause, or record the
  limitation in [issues.md](issues.md) and [docs/INCOMPATIBLE.md](docs/INCOMPATIBLE.md).
- Keep the tone factual. State what is verified, on which device, and what
  cannot work.
