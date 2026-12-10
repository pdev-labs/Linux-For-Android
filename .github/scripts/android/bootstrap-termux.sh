#!/bin/bash
# Runs inside Termux through termux-exec.sh.
#
# $1 = SSH public key to authorize (optional)
set -uo pipefail
export PATH="$PREFIX/bin:$PATH"

AUTHORIZED_KEY="${1:-}"

# SSH must be able to start without a terminal. External app execution is
# also useful for debugging a failed run with `am broadcast`.
mkdir -p "$HOME/.termux"
cat > "$HOME/.termux/termux.properties" <<'EOF'
allow-external-apps=true
use-black-ui=true
EOF

echo "Updating Termux packages..."
# Use apt directly: `pkg` probes mirrors with the bootstrap's curl, and a
# version-mismatched bootstrap can make that probe fail before it updates
# anything. Pin the main repo if the bootstrap has no active entry.
if ! grep -qE '^[[:space:]]*deb[[:space:]]' "$PREFIX/etc/apt/sources.list" 2>/dev/null; then
    mkdir -p "$PREFIX/etc/apt"
    echo "deb https://packages.termux.dev/apt/termux-main stable main" \
        > "$PREFIX/etc/apt/sources.list"
fi
export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-o Dpkg::Options::=--force-confnew)

# When the harness provides a host-side proxy, point apt and the HTTP tools
# at it. Some emulator images never resolve names inside apps even though the
# host can, and the proxy sidesteps that.
if [ -n "${http_proxy:-}" ]; then
    export HTTP_PROXY="$http_proxy"
    export HTTPS_PROXY="${https_proxy:-$http_proxy}"
    mkdir -p "$PREFIX/etc/apt/apt.conf.d"
    cat > "$PREFIX/etc/apt/apt.conf.d/99lfa-ci-proxy" <<EOF
Acquire::http::Proxy "$http_proxy";
Acquire::https::Proxy "${https_proxy:-$http_proxy}";
// Android grants socket access to the app user (inet group), not to apt's
// sandbox user. Without this, apt fails with "socket (13: Permission denied)"
// when it uses a proxy inside the emulator.
APT::Sandbox::User "root";
EOF
fi

# A booted emulator can still have a dead resolver; apt would then "succeed"
# with empty indexes. Wait for one real HTTPS fetch before updating.
if command -v curl >/dev/null 2>&1; then
    for _i in $(seq 1 12); do
        curl -fsSI --max-time 8 https://packages.termux.dev >/dev/null 2>&1 && break
        echo "network is not ready (attempt $_i/12); waiting..." >&2
        sleep 5
    done
fi

# `apt-get update` exits 0 even when every index download fails, which is
# common right after boot before the emulator has DNS. Treat a fetch error
# as failure and retry until the indexes actually arrive.
apt_update() {
    local _i _out _mirrors _m
    _mirrors=("https://packages-cf.termux.dev/apt/termux-main"
              "https://packages.termux.dev/apt/termux-main")
    for _i in 1 2 3 4 5 6 7 8; do
        if [ "$_i" -ge 2 ]; then
            # Rotate the mirror: one name may fail to resolve while the
            # other does, especially on an emulator's first DNS lookup.
            _m="${_mirrors[$(( (_i - 1) % 2 ))]}"
            printf 'deb %s stable main\n' "$_m" \
                > "$PREFIX/etc/apt/sources.list"
        fi
        _out="$(apt-get update -y 2>&1)" || true
        printf '%s\n' "$_out"
        if ! printf '%s' "$_out" | grep -qE \
            'Failed to fetch|Some index files failed|Temporary failure resolving|No address associated'; then
            return 0
        fi
        echo "apt-get update could not reach the mirror (attempt $_i/8); retrying..." >&2
        sleep 10
    done
    return 1
}
apt_update || true

# The APK bootstrap can predate the repo. Upgrading only curl pulls a
# libcurl built for a newer OpenSSL than the bootstrap's libssl, and curl
# then cannot link ("cannot locate symbol SSL_set_quic..."). Upgrade the
# whole set to one consistent version before installing anything.
apt-get "${APT_OPTS[@]}" upgrade -y || true
for _i in 1 2 3; do
    apt-get "${APT_OPTS[@]}" install -y \
        proot wget curl tar openssh pulseaudio termux-api && break
    echo "package install failed (attempt $_i/3); refreshing indexes..." >&2
    apt_update || true
    sleep 5
done
if ! command -v sshd >/dev/null 2>&1; then
    echo "openssh is still missing; one more install attempt..." >&2
    apt_update || true
    apt-get "${APT_OPTS[@]}" install -y openssh || true
fi
if ! curl --version >/dev/null 2>&1; then
    echo "curl still cannot run; reinstalling it with OpenSSL..." >&2
    apt-get "${APT_OPTS[@]}" install --reinstall -y openssl libcurl curl || true
fi
curl --version >/dev/null 2>&1 || echo "[!] curl is still broken" >&2

# proot-distro may be missing on Android 5/6; LFA has a source fallback, so a
# failure here is not fatal.
apt-get "${APT_OPTS[@]}" install -y proot-distro \
    || echo "[i] proot-distro will be installed by LFA's fallback" >&2
apt-get "${APT_OPTS[@]}" install -y x11-repo || true
apt-get update -y >/dev/null 2>&1 || true
apt-get "${APT_OPTS[@]}" install -y termux-x11-nightly \
    || echo "[i] termux-x11-nightly unavailable on this device" >&2

# Keep the emulator awake during long distro installs (-w would time out).
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock || true

if [ -n "$AUTHORIZED_KEY" ]; then
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    printf '%s\n' "$AUTHORIZED_KEY" > "$HOME/.ssh/authorized_keys"
    chmod 600 "$HOME/.ssh/authorized_keys"
fi

# Make sure sshd is running on the standard Termux port. Generate host keys
# if the package did not ship them; sshd does not create them itself.
if ! command -v sshd >/dev/null 2>&1; then
    echo "sshd is not installed (openssh install failed)." >&2
    exit 1
fi
ssh-keygen -A >/dev/null 2>&1 || true
for _i in 1 2 3 4 5; do
    pgrep -x sshd >/dev/null 2>&1 && break
    sshd 2>/dev/null || true
    sleep 2
done
if pgrep -x sshd >/dev/null 2>&1; then
    echo "sshd is running on port 8022."
else
    echo "sshd failed to start." >&2
    exit 1
fi

echo "Termux bootstrap complete: $(uname -m), Android SDK $(getprop ro.build.version.sdk 2>/dev/null)"
