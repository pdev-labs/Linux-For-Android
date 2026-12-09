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
for _i in 1 2 3; do
    if apt-get update -y; then break; fi
    echo "apt-get update failed (attempt $_i/3); retrying..." >&2
    sleep 5
done

# The APK bootstrap can predate the repo. Upgrading only curl pulls a
# libcurl built for a newer OpenSSL than the bootstrap's libssl, and curl
# then cannot link ("cannot locate symbol SSL_set_quic..."). Upgrade the
# whole set to one consistent version before installing anything.
apt-get "${APT_OPTS[@]}" upgrade -y || true
apt-get "${APT_OPTS[@]}" install -y \
    proot wget curl tar openssh pulseaudio termux-api || true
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
command -v ssh-keygen >/dev/null 2>&1 && ssh-keygen -A >/dev/null 2>&1 || true
if ! pgrep -x sshd >/dev/null 2>&1; then
    sshd 2>/dev/null || true
fi
if pgrep -x sshd >/dev/null 2>&1; then
    echo "sshd is running on port 8022."
else
    echo "sshd failed to start." >&2
    exit 1
fi

echo "Termux bootstrap complete: $(uname -m), Android SDK $(getprop ro.build.version.sdk 2>/dev/null)"
