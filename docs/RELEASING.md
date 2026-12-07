# Releases

LFA has two install channels.

| Channel | What moves | Use it for |
|---|---|---|
| Stable `vX.Y.Z` | A manual tag and GitHub Release | Reproducible installs and update notices |
| Rolling | The `rolling` branch and the `rolling-latest` pre-release | The newest merged features |

## Rolling

A push to `main` runs CI. When CI passes, `.github/workflows/rolling-release.yml`
runs the host suite again, builds a source archive, and then:

1. force-updates the `rolling` branch to the built commit;
2. force-updates the `rolling-latest` tag;
3. creates or edits the `rolling-latest` pre-release;
4. uploads `linux-for-android-rolling.tar.gz` and `SHA256SUMS`.

The pre-release stays out of GitHub's `latest` slot, so the stable badge and
`lfa check-update` keep pointing at the newest `vX.Y.Z` release.

Install the rolling branch:

```bash
pkg update -y && pkg install git -y
git clone --depth 1 --branch rolling \
  https://github.com/pdev-labs/Linux-For-Android.git
cd Linux-For-Android
chmod +x install_linux.sh
./install_linux.sh
```

Update it with `git -C ~/Linux-For-Android pull --ff-only`.

Install the archive:

```bash
curl -fL -o lfa-rolling.tar.gz \
  https://github.com/pdev-labs/Linux-For-Android/releases/download/rolling-latest/linux-for-android-rolling.tar.gz
tar -xzf lfa-rolling.tar.gz
cd Linux-For-Android-rolling
chmod +x install_linux.sh
./install_linux.sh
```

The archive has no `.git`, so update it by downloading a newer archive and
running `install_linux.sh` again.

## Stable

Stable releases are still manual. Tag the commit, push the tag, and publish a
release:

```bash
git tag v1.7.2
git push origin v1.7.2
gh release create v1.7.2 --title "v1.7.2" --notes-file notes.md
```

Stable releases are what `lfa check-update` reads from `/releases/latest`. Do
not mark a rolling build as latest.

## Alpha builds

An alpha is a snapshot published on the `alpha` branch with `LFA_VERSION` set
to a suffix such as `2.0.0-alpha`. The branch is separate from `main`, so the
stable and rolling channels keep the tested tree. Alpha builds are not tagged
as latest, and the update check only reads stable numeric tags, so an alpha
build is not offered a downgrade to the current stable release.

Treat an alpha as a test install. It can break between commits, and moving an
existing instance back to stable may need a backup and reinstall.

## Constraints

- The `rolling` branch is generated. Do not commit to it.
- Force-pushing `rolling` and `rolling-latest` must be allowed. Branch
  protection that blocks force pushes will stop the workflow.
- A manual `workflow_dispatch` run must start from `main`; the workflow checks
  this before publishing.
- The rolling archive keeps the current `LFA_VERSION`. A rolling build is
  identified by the release title and the commit SHA, not by a version bump.
- The rolling archive is a source snapshot, not a signed artifact. It carries a
  SHA256 checksum, not a signature.
