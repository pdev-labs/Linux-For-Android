#!/usr/bin/env bash
# Build the downloadable release assets for one channel.
#
# Every file this script writes is produced inside a CI runner and attached to
# a GitHub Release. Nothing it generates is committed to the repository; `dist/`
# is ignored for that reason.
#
# Usage:
#   scripts/release/build-assets.sh --name v2.1.0 --channel stable
#   scripts/release/build-assets.sh --name rolling --channel rolling \
#       --ref origin/main --out dist
#   scripts/release/build-assets.sh --verify dist
#
# Output (in --out, default ./dist):
#   linux-for-android-<name>-full.tar.gz     complete source tree
#   linux-for-android-<name>-full.zip        same tree, zip
#   linux-for-android-<name>-minimal.tar.gz  install-ready runtime only
#   install_linux.sh                         compatibility copy (needs lib/)
#   SHA256SUMS                               checksums for every asset
#   release-notes.md                         release body (not an asset)
#
# The rolling channel also gets the historical linux-for-android-rolling.tar.gz
# alias so existing links keep working.
set -euo pipefail

GIT_BIN="${GIT_BIN:-git}"
CHANNEL="stable"
REF="HEAD"
NAME=""
OUT="dist"
NOTES_OUT=""
VERIFY=""
ALLOW_DIRTY=0

usage() {
    sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() {
    echo "[!] $*" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --ref) REF="${2:-}"; shift 2 ;;
        --name) NAME="${2:-}"; shift 2 ;;
        --out) OUT="${2:-}"; shift 2 ;;
        --channel) CHANNEL="${2:-}"; shift 2 ;;
        --notes-out) NOTES_OUT="${2:-}"; shift 2 ;;
        --verify) VERIFY="${2:-}"; shift 2 ;;
        --allow-dirty) ALLOW_DIRTY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

# ---------------------------------------------------------------- verify mode
if [ -n "$VERIFY" ]; then
    [ -f "$VERIFY/SHA256SUMS" ] || die "no SHA256SUMS in $VERIFY"
    [ -f "$VERIFY/install_linux.sh" ] || die "no install_linux.sh in $VERIFY"
    grep -qE 'linux-for-android-[A-Za-z0-9._-]+-full\.tar\.gz' "$VERIFY/SHA256SUMS" \
        || die "SHA256SUMS does not list a full archive"
    grep -qE 'linux-for-android-[A-Za-z0-9._-]+-full\.zip' "$VERIFY/SHA256SUMS" \
        || die "SHA256SUMS does not list a zip archive"
    grep -qE 'linux-for-android-[A-Za-z0-9._-]+-minimal\.tar\.gz' "$VERIFY/SHA256SUMS" \
        || die "SHA256SUMS does not list a minimal archive"
    ( cd "$VERIFY" && sha256sum -c SHA256SUMS )
    echo "[ok] verified $VERIFY"
    exit 0
fi

[ -n "$NAME" ] || die "--name is required"
case "$NAME" in
    *[!A-Za-z0-9._-]*) die "--name may only contain letters, digits, dot, underscore and dash" ;;
esac
case "$CHANNEL" in
    stable|rolling|alpha) ;;
    *) die "--channel must be stable, rolling or alpha" ;;
esac

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ -d "$REPO/.git" ] || [ -f "$REPO/.git" ] || die "$REPO is not a git checkout"

COMMIT="$("$GIT_BIN" -C "$REPO" rev-parse --verify "${REF}^{commit}")" \
    || die "cannot resolve $REF"
COMMIT_SHORT="$("$GIT_BIN" -C "$REPO" rev-parse --short=12 "$COMMIT")"

if [ "$ALLOW_DIRTY" != "1" ] && [ "$REF" = "HEAD" ]; then
    if [ -n "$("$GIT_BIN" -C "$REPO" status --porcelain --untracked-files=no)" ]; then
        die "the checkout has uncommitted changes; commit them or pass --allow-dirty"
    fi
fi

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

PREFIX="linux-for-android-$NAME"
ROOT="Linux-For-Android-$NAME"
FULL_TGZ="$PREFIX-full.tar.gz"
FULL_ZIP="$PREFIX-full.zip"
MIN_TGZ="$PREFIX-minimal.tar.gz"
INSTALLER="install_linux.sh"
LEGACY_TGZ=""
[ "$CHANNEL" = "rolling" ] && LEGACY_TGZ="linux-for-android-rolling.tar.gz"

MIN_PATHS=(
    install_linux.sh
    lib
    plugins
    assets
    web
    codec
    README.md
    LICENSE
    AUTHORS.md
)

echo "[*] building $NAME ($CHANNEL) from $REF ($COMMIT_SHORT)"

# Full source tree. git archive fixes mtimes to the commit time, sorts entries
# and zeroes ownership, so the same commit always produces the same bytes.
"$GIT_BIN" -C "$REPO" archive --format=tar --prefix="$ROOT/" "$COMMIT" \
    | gzip -n > "$OUT/$FULL_TGZ"
"$GIT_BIN" -C "$REPO" archive --format=zip --prefix="$ROOT/" "$COMMIT" \
    > "$OUT/$FULL_ZIP"

# Install-ready subset: no docs, tests or screenshots. The installer sources
# lib/, plugins/ and assets/ at runtime, so those stay.
"$GIT_BIN" -C "$REPO" archive --format=tar --prefix="$ROOT/" "$COMMIT" \
    -- "${MIN_PATHS[@]}" | gzip -n > "$OUT/$MIN_TGZ"

# Compatibility copy for scripts that download only the installer. It is not a
# complete install on its own; docs say so.
"$GIT_BIN" -C "$REPO" show "$COMMIT:$INSTALLER" > "$OUT/$INSTALLER"
chmod 755 "$OUT/$INSTALLER"

[ -n "$LEGACY_TGZ" ] && cp -f "$OUT/$FULL_TGZ" "$OUT/$LEGACY_TGZ"

# ------------------------------------------------------------- sanity checks
[ -s "$OUT/$FULL_TGZ" ] || die "full archive is empty"
[ -s "$OUT/$FULL_ZIP" ] || die "zip archive is empty"
[ -s "$OUT/$MIN_TGZ" ] || die "minimal archive is empty"
[ -s "$OUT/$INSTALLER" ] || die "installer copy is empty"
[ "$(wc -c < "$OUT/$FULL_TGZ")" -gt 1000000 ] || die "full archive is too small"
[ "$(wc -c < "$OUT/$MIN_TGZ")" -gt 100000 ] || die "minimal archive is too small"

scan_tar() { # $1 archive, $2 label
    local _bad
    _bad="$(tar -tzf "$1" 2>/dev/null | grep -E \
        '(^|/)\.git(/|$)|(^|/)id_rsa(\.|$)|(^|/)id_ed25519(\.|$)|\.pem$|(^|/)preferences\.conf$|\.log$' \
        || true)"
    [ -z "$_bad" ] || die "$2 contains forbidden members: $(printf '%s ' $_bad)"
}

scan_zip() { # $1 archive
    local _bad
    _bad="$(python3 - "$1" <<'PY'
import sys, zipfile
bad = []
for name in zipfile.ZipFile(sys.argv[1]).namelist():
    low = name.lower()
    if ("/.git/" in low or low.endswith("/.git") or low.startswith(".git/")
            or "/id_rsa" in low or "/id_ed25519" in low
            or low.endswith(".pem") or low.endswith("/preferences.conf")
            or low.endswith(".log")):
        bad.append(name)
print("\n".join(bad))
PY
)"
    [ -z "$_bad" ] || die "zip contains forbidden members: $(printf '%s ' $_bad)"
}

scan_tar "$OUT/$FULL_TGZ" "full archive"
scan_tar "$OUT/$MIN_TGZ" "minimal archive"
scan_zip "$OUT/$FULL_ZIP"

# The minimal archive must carry the runtime the installer sources.
_min_list="$(tar -tzf "$OUT/$MIN_TGZ")"
for _need in "$ROOT/install_linux.sh" "$ROOT/lib/" "$ROOT/plugins/" "$ROOT/assets/"; do
    printf '%s\n' "$_min_list" | grep -qF -- "$_need" \
        || die "minimal archive is missing $_need"
done

# The full archive must carry the documentation and tests.
_full_list="$(tar -tzf "$OUT/$FULL_TGZ")"
for _need in "$ROOT/docs/RELEASING.md" "$ROOT/tests/test-all.sh" "$ROOT/README.md"; do
    printf '%s\n' "$_full_list" | grep -qF -- "$_need" \
        || die "full archive is missing $_need"
done

# ------------------------------------------------------------------- checksums
ASSETS=("$FULL_TGZ" "$FULL_ZIP" "$MIN_TGZ" "$INSTALLER")
[ -n "$LEGACY_TGZ" ] && ASSETS+=("$LEGACY_TGZ")
(
    cd "$OUT"
    sha256sum "${ASSETS[@]}" | LC_ALL=C sort -k2 > SHA256SUMS
)
( cd "$OUT" && sha256sum -c SHA256SUMS >/dev/null ) \
    || die "checksum verification failed"

# ---------------------------------------------------------------- release notes
write_notes() {
    local _out="$1" _prev="" _changes
    case "$CHANNEL" in
        stable)
            _prev="$("$GIT_BIN" -C "$REPO" describe --tags --abbrev=0 \
                --match 'v[0-9]*' "$COMMIT^" 2>/dev/null || true)"
            ;;
        rolling) _prev="rolling-latest" ;;
        alpha) _prev="alpha-latest" ;;
    esac
    if [ -n "$_prev" ] && "$GIT_BIN" -C "$REPO" rev-parse -q --verify "$_prev^{commit}" >/dev/null 2>&1 \
        && "$GIT_BIN" -C "$REPO" merge-base --is-ancestor "$_prev" "$COMMIT" 2>/dev/null; then
        _changes="$("$GIT_BIN" -C "$REPO" log --no-merges --pretty='- %s (`%h`)' "$_prev..$COMMIT")"
    else
        _changes="$("$GIT_BIN" -C "$REPO" log -n 20 --no-merges --pretty='- %s (`%h`)' "$COMMIT")"
    fi
    {
        case "$CHANNEL" in
            stable)
                printf 'Stable release `%s`.\n\n' "$NAME"
                printf 'Pinned, reproducible install of the tagged commit `%s`.\n\n' "$COMMIT_SHORT"
                ;;
            rolling)
                printf 'Rolling build of `main` at `%s`.\n\n' "$COMMIT_SHORT"
                printf 'This pre-release moves with every green push to `main` and is not pinned.\n\n'
                ;;
            alpha)
                printf 'Alpha snapshot at `%s`.\n\n' "$COMMIT_SHORT"
                printf 'This pre-release follows the `alpha` branch. It can break between commits;\n'
                printf 'back up the instances you care about before switching.\n\n'
                ;;
        esac
        printf '### Changes\n\n%s\n\n' "$_changes"
        printf '### Downloads\n\n'
        printf '| File | Use it for |\n|---|---|\n'
        printf '| `%s` | install only; smallest download |\n' "$MIN_TGZ"
        printf '| `%s` | complete source, docs and tests |\n' "$FULL_TGZ"
        printf '| `%s` | same tree for unzip/Windows users |\n' "$FULL_ZIP"
        printf '| `%s` | checksums for every asset above |\n' "SHA256SUMS"
        printf '| `%s` | compatibility only; needs `lib/` |\n\n' "$INSTALLER"
        printf '### Install\n\n'
        printf '```bash\n'
        printf 'pkg update -y && pkg install curl tar -y\n'
        printf 'curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/%s/%s\n' "$NAME" "$MIN_TGZ"
        printf 'tar -xzf %s\n' "$MIN_TGZ"
        printf 'cd Linux-For-Android-%s\n' "$NAME"
        printf 'chmod +x install_linux.sh\n'
        printf './install_linux.sh\n'
        printf '```\n\n'
        printf 'Verify the download first:\n\n'
        printf '```bash\n'
        printf 'curl -fLO https://github.com/pdev-labs/Linux-For-Android/releases/download/%s/SHA256SUMS\n' "$NAME"
        printf 'sha256sum -c SHA256SUMS\n'
        printf '```\n\n'
        printf 'Archive installs have no `.git`. Update by downloading the newer\n'
        printf '`-minimal.tar.gz` and running `install_linux.sh` again.\n'
    } > "$_out"
}

if [ -n "$NOTES_OUT" ]; then
    write_notes "$NOTES_OUT"
    echo "[*] notes: $NOTES_OUT"
fi

echo "[ok] built $NAME in $OUT"
ls -lh "$OUT/$FULL_TGZ" "$OUT/$FULL_ZIP" "$OUT/$MIN_TGZ" "$OUT/$INSTALLER" "$OUT/SHA256SUMS"
