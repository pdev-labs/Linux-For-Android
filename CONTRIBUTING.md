# Contributing

Linux-For-Android is created and maintained by pdev-labs, a solo developer.
Contributions are welcome. This project installs real things on real phones,
so the bar is whether it works on a device, not whether it looks right.

## Quick rules

- Make one change per pull request. A fix plus a refactor plus a new feature is
  three pull requests.
- Never commit secrets: no passwords, no `setup.conf`, no logs containing them.
- Keep the docs honest. If you change behaviour, change the text that describes
  it, including the verified matrix.
- Say what you tested. "Works on my machine" is not a test report.

## Set up

Only Termux is required to use the script. A normal Linux machine is enough to
develop it.

```bash
git clone https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android
./install_linux.sh --help          # works outside Termux
./tests/test-all.sh                # stub-based suite, no device needed
```

The suite prints `PASS=<n> FAIL=<m>` and exits non-zero on failure. It also
fails when `README.md` still advertises the old numbers, so update the docs in
the same commit.

## Lint

```bash
shellcheck -S warning install_linux.sh lib/*.sh tests/*.sh
bash -n install_linux.sh
```

CI runs these commands, plus Android emulator scenarios. Run them before
pushing.

The emulator layer is documented in `docs/CI-ANDROID.md`. Locally:

```bash
python3 tests/generate-android-matrix.py --mode smoke --format list
python3 tests/generate-android-matrix.py --mode reduced --format json
```

Pull requests run six emulator scenarios. A weekly reduced matrix and a manual
sharded full matrix cover the rest. If you change installer, launcher or
backend behavior, add a scenario or a `tests/termux-e2e.sh` check as well.

## Testing on a device

1. Install Termux from F-Droid, not Google Play.
2. `pkg install git openssh`, then `git clone` your branch.
3. Run the suite on the phone as well: `./tests/test-all.sh`.
4. Run the real-device harness:
   `LFA_E2E_DISTRO=debian LFA_E2E_BACKEND=vnc bash tests/termux-e2e.sh`.
   It covers CLI, VNC/X11 startup, switching, refusal, and compatibility
   shims. `./tests/device-matrix.sh --install debian --e2e` does the install
   and harness in one step.
5. Install a distribution and start the desktop. Capture
   `~/start-linux-session.log` if it fails.
6. Report the device, Android version, distro, desktop, and backend in the PR.

## Adding a distribution

Everything a distro needs lives in one `case "$DISTRO"` block in
`install_linux.sh`: update command, package names, session command. Add it
there, add a stub test in `tests/test-all.sh`, and add a row to the verified
matrix only after a real install.

## Adding a desktop environment

1. Extend the `gnome_available` gating if the desktop cannot run everywhere.
2. Add the package set for each distro family.
3. Add the session command in both places: `lib/lfa-session.sh` (used by
   `lfa start`) and the VNC `xstartup` generator. `ask_desktop_environment` is
   the single menu source.
4. Add a test that the session runtime and xstartup both reference it.

## Releases

`main` is the rolling channel. A green CI run publishes the `rolling` branch and
the `rolling-latest` pre-release, so a merged feature is installable without a
manual tag. Do not commit to `rolling`; it is generated. Stable releases are
tagged `vX.Y.Z` by hand.

Every channel publishes a minimal archive, a full tar.gz, a full zip and
`SHA256SUMS`. The assets are built inside GitHub Actions by
`scripts/release/build-assets.sh`; never commit `dist/` or attach a locally
built archive. See [docs/RELEASING.md](docs/RELEASING.md).

## Reporting bugs

Use the issue form. It asks for the version, device, distro, and logs up front.
Security problems go through [SECURITY.md](SECURITY.md), never a public issue.

## Commit messages

Conventional Commits, one line, imperative:

```
fix: release display :1 after a killed X server
feat: add --list for scripted installs
docs: state which version the matrix was verified on
```

## Licence

Contributions are accepted under GPL-3.0. By opening a pull request you agree
to license your work under the same terms.
