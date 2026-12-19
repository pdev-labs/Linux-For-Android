# Userspace containers: Podman and udocker in the guest

LFA can optionally configure a **userspace** OCI image runtime inside a
distribution. This is for running ordinary Docker/OCI images without root on
the phone. It does not provide a Docker daemon, a Docker socket, kernel
namespaces, cgroups, or real isolation.

> Docker's daemon and containerd need kernel namespaces, cgroups, pivot_root,
> overlayfs, and a long-running root daemon. proot provides none of those.
> `lfa containers` configures runtimes that work around those limits in
> userspace; it does not claim Docker compatibility.

## Quick start

```bash
# Option A: udocker (recommended on proot)
lfa containers setup -i ubuntu --engine udocker --install

# Option B: Podman with a vfs store and crun's cgroup manager disabled
lfa containers setup -i ubuntu --engine podman --install

lfa containers status -i ubuntu
lfa containers disable -i ubuntu
```

Then open a guest user shell:

```bash
lfa shell -i ubuntu --user
```

### udocker

`--engine udocker --install` installs `udocker` with `pip --user`, so it lives
in the desktop user's `~/.local/bin`. The wrapper `/usr/local/bin/udocker` and
`/etc/profile.d/lfa-containers.sh` pre-set the environment that proot needs:

```sh
UDOCKER_DIR="$HOME/.udocker"
UDOCKER_TMPDIR="$HOME/.udocker/tmp"
PROOT_NO_SECCOMP=1
PROOT_TMP_DIR="$HOME/.udocker/tmp/proot"
```

`PROOT_NO_SECCOMP=1` stops the inner proot layer from tripping over Android's
seccomp filters; the state and temporary directories stay inside the user's
home. A first run downloads udocker's runtime:

```sh
udocker install
udocker pull alpine:latest
udocker create --name=alpine alpine:latest
udocker run alpine sh
udocker ps
```

### Podman

`--engine podman --install` installs the guest's `podman` and `crun` packages
from its own package manager (apt, apk, dnf, zypper, pacman, or xbps). The
wrapper `/usr/local/bin/podman` adds proot-safe global flags before every
subcommand:

```text
--storage-driver=vfs --cgroup-manager=cgroupfs --events-backend=file \
--runtime=crun --runtime-flag cgroup-manager=disabled
```

The user configuration lives under `~/.config/lfa-containers/` and is selected
by `CONTAINERS_STORAGE_CONF` and `CONTAINERS_CONF`:

```toml
# storage.conf
[storage]
driver = "vfs"
runroot = "/home/USER/.local/share/containers/runroot"
graphroot = "/home/USER/.local/share/containers/storage"

[storage.options]
ignore_chown_errors = "true"
```

```toml
# containers.conf
[containers]
cgroups = "disabled"

[engine]
runtime = "crun"
cgroup_manager = "cgroupfs"
no_pivot_root = true
events_logger = "file"
```

`vfs` avoids overlayfs mounts, `cgroups = "disabled"` and `no_pivot_root = true`
avoid cgroup and `pivot_root(2)` work in the guest, and
`--runtime-flag cgroup-manager=disabled` is passed to **crun** itself. Podman's
own `--cgroup-manager` flag only accepts `cgroupfs` or `systemd`, so the wrapper
sets `cgroupfs` there. Usage:

```sh
podman pull docker.io/library/alpine:latest
podman run --rm -it alpine:latest sh
```

If Podman reports a namespace, mount, or runtime error on your device, use the
udocker engine instead; proot cannot provide the namespace operations Podman
expects.

## Commands

| Command | What it does |
|---|---|
| `lfa containers setup -i NAME [--engine podman\|udocker\|auto] [--install] [--dry-run]` | Write the wrappers, config, and profile for one instance. `--install` installs the engine first; `--dry-run` prints the plan and changes nothing. |
| `lfa containers status -i NAME` | Show installed engines, the configured engine, wrappers, config paths, and limits. |
| `lfa containers disable -i NAME` | Remove only the files LFA wrote (tracked in `var/lib/lfa-containers/manifest`). Engine packages, images, and container data stay. |
| `lfa containers doctor -i NAME [--fix] [--engine E]` | Show status; `--fix` re-runs setup. |
| `lfa containers help` | Show usage. |

`--engine auto` prefers an already-installed Podman, then udocker; with
neither installed it plans Podman. Pass `--engine` explicitly to choose.

## Files and removal

Inside the chosen rootfs:

```text
/usr/local/bin/lfa-podman, /usr/local/bin/podman
/usr/local/bin/lfa-udocker, /usr/local/bin/udocker
/home/USER/.config/lfa-containers/storage.conf
/home/USER/.config/lfa-containers/containers.conf
/home/USER/.config/lfa-containers/udocker.env
/etc/profile.d/lfa-containers.sh
/var/lib/lfa-containers/state.conf
/var/lib/lfa-containers/manifest
```

Each file carries an `# LFA containers` marker, and its relative path is
recorded in the manifest. `lfa containers disable` removes only files that are
still owned by LFA. If you already have your own `/usr/local/bin/podman` or
another target file, setup keeps it untouched and prints
`Keeping existing non-LFA file: ...`.

## Honest limits

- No Docker daemon, no `/var/run/docker.sock`, no containerd.
- No kernel namespaces, cgroups, `pivot_root`, overlayfs, or KVM.
- Container isolation is proot-level. Do not run untrusted images: a proot
  container shares the guest user and has no security boundary.
- Android still owns the hardware. Passing devices such as USB serial or the
  camera into a container follows LFA's separate bridge features
  (`lfa usb`, `lfa adb`, and `lfa camera`).
- udocker is the engine designed for proot. Podman support here is a careful
  best-effort configuration for phones where its userspace path works.
