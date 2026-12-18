# Distributed builds with distcc

`lfa distcc` manages a small Termux/guest `distcc` cluster for compiling large
C/C++ projects across the phone and other machines on the local network.
It uses the ordinary `distcc` package and its `distccd` worker; it does not
patch the compiler, build a native helper, or require root.

```bash
lfa distcc doctor
lfa distcc enable --jobs 4 --peer 192.168.1.20
lfa distcc worker start
lfa distcc status --json
eval "$(lfa distcc env)"
```

Install the package first when it is missing: `pkg install distcc` in Termux,
and inside a guest install `distcc` plus the **same compiler version** as the
other cluster members. `lfa distcc` never installs packages automatically.

## Worker binding and LAN opt-in

The local Termux worker runs:

```text
distccd --daemon --no-detach --log-stderr --listen 127.0.0.1 --port 3632 --jobs 2 --allow 127.0.0.1
```

Without `--lan`, `lfa distcc enable` always binds `127.0.0.1` and allows only
loopback. Binding a LAN address requires the explicit opt-in flag:

```bash
lfa distcc enable --lan --port 3632 --jobs 4
# bind 0.0.0.0 with default allowlist:
#   127.0.0.1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12

lfa distcc enable --lan --listen 192.168.1.10 --allow 192.168.1.0/24
```

Passing a non-loopback `--listen` address without `--lan` is refused.
`distccd` also needs its compiler allowlist directory; `worker start` creates
`$PREFIX/lib/distcc/<compiler-basename>` as a symlink to the resolved
configured compiler when it is missing (the standard distcc masquerade
mechanism), so the insecure all-compilers TCP mode is never enabled.
Workers are started with `setsid` when available so `worker stop` can terminate
every process in that worker's own session (including `proot` and guest
`distccd` children, which may run in a different process group) with TERM and
then KILL after a short grace period.
`--allow CIDR` is repeatable and narrows the allowlist; loopback is always
added so local clients keep working. An invalid CIDR, unsafe `--listen` or
unknown option is rejected before the saved configuration changes.

`lfa distcc enable` saves the configuration and, if a managed worker is
already running, restarts that worker with the new settings. If the restart
fails, the previous configuration and worker are restored. A stopped worker
stays stopped until `lfa distcc worker start` is run.

## Termux and guest workers

```bash
lfa distcc worker start                 # Termux worker
lfa distcc worker restart               # restart Termux worker
lfa distcc worker status --json
lfa distcc worker stop

lfa distcc worker start -i ubuntu       # worker inside an instance
lfa distcc worker stop -i ubuntu
lfa distcc doctor -i ubuntu             # check guest tools/compiler too
```

A guest worker runs the same `distccd` arguments through
`proot-distro login NAME --user USER --shared-tmp --`. Before starting it,
`lfa distcc` checks that `distccd` is visible inside the guest. The worker PID
file contains the PID and `/proc` start time; `stop` terminates only that
worker's own session/process group (so `proot` and guest `distccd` children do
not linger) and never uses a broad process-name kill. Runtime PID files and
logs live under `$PREFIX/tmp/lfa-distcc` (directory `0700`, files `0600`).

## Peers, discovery and local fallback

Manual peers are stored as `HOST[:PORT]` in the saved configuration:

```bash
lfa distcc peers add 192.168.1.20
lfa distcc peers add buildbox.lan:3632
lfa distcc peers list
lfa distcc peers remove buildbox.lan:3632
```

Without a port, a peer uses the configured worker port (default `3632`).
Duplicates are ignored and invalid hosts/ports are rejected.

`lfa distcc discover` probes a private IPv4 LAN for open distccd ports:

```bash
lfa distcc discover --subnet 192.168.1.0/24
lfa distcc discover --subnet 192.168.1.0/24 --add --json
```

With no `--subnet`, it derives a `/24` scan range from private non-loopback
IPv4 addresses reported by `ip -4 -o addr show` or `ifconfig`; pass `--subnet`
if detection fails or you want a smaller range. Explicit subnets must be
private (`10/8`, `172.16/12` or `192.168/16`) with a prefix between `/24` and
`/30`, so public address ranges are never scanned. Probes use `nc -z` when
available, otherwise Bash `/dev/tcp` with `timeout`, at most 16 at a time.
Only `--add` changes the peer list.

`lfa distcc env` prints shell exports for a build:

```bash
eval "$(lfa distcc env)"
make -j8
```

It exports `DISTCC_HOSTS` containing the local worker (`127.0.0.1:PORT`) and
all configured peers, `DISTCC_FALLBACK=1` by default, and
`CC="distcc <compiler>"`. When a remote worker cannot be reached, distcc
compiles locally because of the fallback variable; disable it with
`lfa distcc enable --fallback-local 0` if every job must be remote. Use
`lfa distcc env --json` for machine-readable values.

## Compiler/version checks

Distributed compilation only works cleanly when the client and workers use
the same compiler and version/target. `lfa distcc doctor` reports the local
`distcc`, `distccd` and configured compiler (`--compiler CMD`, default `cc`)
versions and target triple, plus the saved bind/allowlist, worker status and
reachability of every configured peer. With `-i NAME`, it also probes the
guest for `distcc`, `distccd`, the compiler version and target, and fails on
a version or target mismatch. A missing tool or unreachable peer exits
nonzero with an install/LAN hint.

`lfa distcc status` is read-only and reports the configuration (`--json`
includes tools, workers, peers, `distcc_hosts` and file paths).

## Saved files and cleanup

| Path | Contents |
|---|---|
| `$PREFIX/var/lib/lfa/distcc/config.conf` | mode `0600` in a `0700` directory: port, jobs, compiler, fallback, LAN opt-in, listen, allowlist and peers |
| `$PREFIX/tmp/lfa-distcc/worker-termux.pid` | PID + `/proc` start time (mode `0600`) |
| `$PREFIX/tmp/lfa-distcc/worker-termux.log` | worker stdout/stderr |
| `$PREFIX/tmp/lfa-distcc/worker-guest-NAME.pid` / `.log` | guest worker PID/log |
| `$PREFIX/lib/distcc/<compiler>` | symlink to the resolved compiler, created by `worker start` if missing for distccd's masquerade allowlist |

Override the directories with `LFA_DISTCC_CONFIG_DIR` and `LFA_DISTCC_DIR`.
`lfa distcc disable` stops managed workers and removes the saved
configuration. `lfa distcc clean` stops managed workers and removes
`$PREFIX/tmp/lfa-distcc` while keeping the configuration.

## Honest limits

* `lfa distcc` is a wrapper around the Termux/guest `distcc` package. If
  `distcc`/`distccd` or a compiler is not installed, it reports that with an
  install hint and does not install packages automatically. `worker start`
  creates the minimal `$PREFIX/lib/distcc/<compiler>` masquerade symlink for
  the configured compiler; to use other compiler names, add them yourself or
  configure distcc's own `update-distcc-symlinks` tool.
* Compiler versions and target triples must match between client and workers;
  `doctor` checks the Termux and optional guest toolchains and probes peers,
  but a peer's compiler version cannot be queried without a build/worker
  configuration of its own. A reachable peer can still reject jobs if its
  compiler differs, in which case local fallback (if enabled) takes over.
* LAN binding is opt-in and allowlisted; discovery scans only private IPv4
  ranges (`/24` through `/30`). It does not perform public-network scanning
  or automatic authentication between hosts.
* No benchmark or speedup claim is made: build speed depends on project size,
  network, worker CPU count and matching compiler setup.
