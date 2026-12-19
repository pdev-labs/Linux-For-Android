# Documentation index

Start here to understand the project rather than install it.

| Document | What it answers |
|---|---|
| [README](../README.md) | What it does, screenshots, install, troubleshooting |
| [FAQ.md](FAQ.md) | Short answers: root, VM vs proot, Android versions, GPU, Docker, storage |
| [AUTHORS.md](../AUTHORS.md) | Project authorship and credits |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Diagnosis: evidence, root causes, verification, recovery |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the installer, launchers, and display back ends fit together |
| [DECISIONS.md](DECISIONS.md) | Why proot, why no Wayland, why the sudo shim is a ritual |
| [TEST-REPORT.md](TEST-REPORT.md) | What was verified, on which device, with which version |
| [CI-ANDROID.md](CI-ANDROID.md) | Android emulator workflows, matrix tiers, pinned APKs, and gaps |
| [RELEASING.md](RELEASING.md) | Stable, rolling and alpha release channels, downloadable assets, and how a build is published |
| [ALPHA.md](ALPHA.md) | Installing and setting up the 2.0.0-alpha snapshot, and returning to stable |
| [INCOMPATIBLE.md](INCOMPATIBLE.md) | Software that cannot run, and why shims cannot fix kernel limits |
| [USB.md](USB.md) | Real USB devices in the guest: /dev/bus/usb, /dev/ttyUSB0, esptool, and their limits |
| [issues.md](../issues.md) | Every known defect and limitation, with severity and status |
| [ghissue.md](../ghissue.md) | Repository-level improvements: metadata, CI, releases |
| [tracker.md](../tracker.md) | Live progress for the audit above |
| [CHANGELOG.md](../CHANGELOG.md) | Release history and the version-numbering note |
| [CONTRIBUTING.md](../CONTRIBUTING.md) | How to change code and test it on a real device |
| [SECURITY.md](../SECURITY.md) | Threat model, what is deliberately not protected, how to report |

## Reading order for a new contributor

1. `README.md` quick start. You should be able to run the suite.
2. `ARCHITECTURE.md`. The mental model in ten minutes.
3. `DECISIONS.md`. Read this before proposing Wayland or systemd.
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
