# Releases

LFA publishes three channels. Each one carries a downloadable, checksummed copy
of the code, so a user can install without cloning the repository.

| Channel | Moves with | Release | Use it for |
|---|---|---|---|
| Stable `vX.Y.Z` | A manual tag on `main` | Normal release, marked latest | Reproducible installs and update notices |
| Rolling | Every green CI run on `main` | `rolling-latest` pre-release | The newest merged features |
| Alpha | Manual dispatch from `alpha` | `alpha-latest` pre-release | Experimental work, never offered as an update |

Stable is the only channel that `lfa check-update` and GitHub's "latest" badge
read. Rolling and alpha are explicitly pre-releases.

## Assets

Every channel publishes the same set, built by
[`scripts/release/build-assets.sh`](../scripts/release/build-assets.sh) inside
GitHub Actions:

| Asset | Contents |
|---|---|
| `linux-for-android-<name>-minimal.tar.gz` | `install_linux.sh`, `lib/`, `plugins/`, `assets/`, `web/`, `codec/`, `README.md`, `LICENSE`, `AUTHORS.md` |
| `linux-for-android-<name>-full.tar.gz` | the complete source tree, including `docs/` and `tests/` |
| `linux-for-android-<name>-full.zip` | the same tree for unzip/Windows users |
| `install_linux.sh` | compatibility copy; it needs `lib/` and is not a complete install on its own |
| `SHA256SUMS` | SHA-256 for every asset above |

`<name>` is the tag for stable (`v1.8.0`), `rolling` for rolling and `alpha` for
alpha. The rolling channel also keeps the historical
`linux-for-android-rolling.tar.gz` alias for links that predate the new names.

Nothing in this list is committed to git. `dist/` is ignored, and the archives,
checksums and release notes exist only as workflow outputs and release assets.

## Install from a release

Minimal archive, the smallest install:

```bash
pkg update -y && pkg install curl tar -y
curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/v1.8.0/linux-for-android-v1.8.0-minimal.tar.gz
curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/v1.8.0/SHA256SUMS
sha256sum -c SHA256SUMS
tar -xzf linux-for-android-v1.8.0-minimal.tar.gz
cd Linux-For-Android-v1.8.0
chmod +x install_linux.sh
./install_linux.sh
```

Full source, when you also want the documentation and tests offline:

```bash
curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/v1.8.0/linux-for-android-v1.8.0-full.tar.gz
tar -xzf linux-for-android-v1.8.0-full.tar.gz
cd Linux-For-Android-v1.8.0
./install_linux.sh
```

The zip is the same tree for `unzip` users:

```bash
unzip linux-for-android-v1.8.0-full.zip
cd Linux-For-Android-v1.8.0
./install_linux.sh
```

For rolling, replace `v1.8.0` with `rolling` in the URL and directory name.
For alpha, use `alpha`. The release notes on each page repeat the exact
commands for that build.

An archive install has no `.git`. Update it by downloading the newer minimal
archive and running `install_linux.sh` again. `lfa check-update` still reports
newer stable releases, and its hint for archive installs says the same thing.

## Stable releases

Tag the commit on `main` and push the tag:

```bash
git tag v1.8.0
git push origin v1.8.0
```

The tag push runs `.github/workflows/release.yml`, which:

1. checks out the tag and requires it to be reachable from `main`;
2. runs the host suite;
3. builds the full tar.gz, full zip, minimal tar.gz, installer copy and
   `SHA256SUMS`;
4. verifies the checksums;
5. creates or edits the release with `--latest` and uploads every asset;
6. downloads the published assets again and verifies `SHA256SUMS`.

To backfill a tag whose workflow failed, dispatch the workflow manually:

```bash
gh workflow run release.yml --ref main -f tag=v1.8.0
```

To test the whole build without publishing:

```bash
gh workflow run release.yml --ref main -f tag=v1.8.0 -f dry_run=true
```

A dry run uploads `dist/*` as run artifacts and creates no release. That is also
how the asset set is exercised before a release is cut.

## Rolling

A push to `main` runs CI. When CI passes,
`.github/workflows/rolling-release.yml` runs the host suite again, builds the
rolling assets, and then:

1. force-updates the `rolling` branch to the built commit;
2. force-updates the `rolling-latest` tag;
3. creates or edits the `rolling-latest` pre-release with `--latest=false`;
4. uploads the asset set;
5. downloads the assets again and verifies the checksums.

The pre-release stays out of GitHub's `latest` slot, so the stable badge and
`lfa check-update` keep pointing at the newest `vX.Y.Z` release.

The `rolling` branch is generated; do not commit to it. Force-pushing `rolling`
and `rolling-latest` must be allowed, or the workflow stops.

## Alpha

Alpha assets are built from the `alpha` branch but with the workflow and builder
from `main`, so the release infrastructure does not have to be copied to the
alpha branch:

```bash
gh workflow run alpha-release.yml --ref main -f source_ref=alpha
gh workflow run alpha-release.yml --ref main -f source_ref=alpha -f dry_run=true
```

The workflow runs the host suite on the alpha tree, builds the assets, moves the
`alpha-latest` tag to the alpha commit, and publishes the `alpha-latest`
pre-release with `--latest=false`. Alpha builds are never offered as updates to
stable users.

## Verification

Every release job ends by downloading its own published assets and running:

```bash
scripts/release/build-assets.sh --verify dist
```

That checks the expected names are present and `sha256sum -c SHA256SUMS` passes.
Locally, after a dry run, download the artifacts and run the same command.

The build is deterministic: `git archive` fixes mtimes to the commit time and
sorts entries, `gzip -n` drops the timestamp, and tar metadata is normalised.
Building the same commit twice produces identical checksums.

## Constraints

- Assets are built by GitHub Actions only. Do not commit `dist/` or attach
  locally built archives.
- A stable tag must be reachable from `main`; the workflow refuses otherwise.
- The host suite must pass before any channel publishes.
- Checksums are SHA-256 only. GPG signing is tracked separately and is not
  implemented yet.
- The minimal archive excludes `docs/` and `tests/` on purpose. The full
  archive is the offline documentation copy.
- `install_linux.sh` alone is not a complete install for the current tree; it
  sources `lib/`. Use the minimal or full archive.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `sha256sum -c` fails | Partial download or a stale file next to the new one | Download again; remove the old archive first |
| `lfa: runtime missing` | Only `install_linux.sh` was downloaded | Use the minimal archive |
| Release job stops at "Require the tag on main" | Tag was cut from a side branch | Merge to `main`, re-tag |
| Release job stops at "Verify the published assets" | Upload was incomplete or an old asset with the same name remains | Re-run the workflow; it uses `--clobber` |
| Rolling release did not run | CI failed or branch protection blocks force pushes | Fix CI, or allow force pushes to `rolling` and `rolling-latest` |
