# Environment recipes

`lfa recipe` describes a repeatable set of packages, environment variables
and optional post-install hooks for an installed instance. Recipes are plain
`lfa-recipe-v1` key/value files. They are parsed line by line and are
never sourced or `eval`'d. Built-in recipes are trusted; a local recipe file
is only used when you name it, and its hooks are skipped unless you pass
`--allow-hooks`.

```bash
lfa recipe list
lfa recipe list --json
lfa recipe show python-dev
lfa recipe apply python-dev -i ubuntu --dry-run
lfa recipe apply python-dev -i ubuntu
lfa recipe export -i ubuntu > ubuntu.recipe
lfa recipe validate ubuntu.recipe
```

`apply`, `export` and the other per-instance recipe commands require `-i NAME`
when more than one distribution is installed; with exactly one they select
it automatically. The recipe commands require an existing installed instance
and do not install a distribution or start a desktop.

## Built-in recipes

| Name | Description | Package manager coverage | Hooks |
|---|---|---|---|
| `minimal` | Small terminal toolset (`bash`, `coreutils`, `nano`) | all six package managers | 0 |
| `python-dev` | Python 3, pip, venv, git and build tools; sets `PYTHONUNBUFFERED=1` | all six | 0 |
| `web-dev` | Node.js, npm, git and curl; sets `NODE_ENV=development` | all six | 0 |
| `office` | LibreOffice for an existing X11 or VNC desktop | all six | 0 |
| `retro-gaming` | RetroArch emulator frontend (add libretro cores separately) | all six | 0 |
| `code-server` | Code-server prerequisites and official installer hook; metadata port `8080` | all six | 1 |

The built-in recipes carry package names for `apt`, `dnf`, `zypper`,
`pacman`, `apk` and `xbps` where provided. Package names are snapshots of
common repository names and are not a guarantee that a package exists or is
named identically on every distro release. The `code-server` hook runs the
official `https://code-server.dev/install.sh` script with `curl` when
`code-server` is not already on `PATH`, so it needs network access and is
trusted because it belongs to the built-in recipe.

## Commands

| Command | What it does |
|---|---|
| `list` (`ls`) [`--json`] | List built-in names, titles, descriptions and metadata |
| `show NAME\|FILE` [`--json`] | Parse and print one built-in recipe or local file; never runs hooks |
| `validate FILE` [`--json`] | Parse and validate a local recipe file without applying it |
| `apply NAME\|FILE [-i NAME] [--dry-run] [--allow-hooks] [--json]` | Install packages, write the environment profile and optionally run hooks once |
| `export [-i NAME] [-o FILE] [--force]` | Write a recipe describing an installed instance (stdout by default) |
| `help` | Show usage |

Exit status is `0` on success, `1` for a recipe/instance/runtime failure, and
`2` for usage errors. `--json` is available for `list`, `show`, `validate`
and `apply`; on stdout it is standalone JSON. Human-readable diagnostics go
to stderr. Recipe, script and log state live under `$PREFIX` and inside the
instance rootfs as described below.

## Recipe format (`lfa-recipe-v1`)

A recipe is UTF-8/ASCII key=value text:

```ini
# Local example recipe
FORMAT=lfa-recipe-v1
NAME=example-dev
TITLE=Example development
DESCRIPTION=Packages, profile exports and one approved hook
DISTRO=any
VERSION=any
DESKTOP=none
BACKEND=none
PACKAGES_APT=bash python3 python3-pip
ENV=EXAMPLE_MODE=development
HOOK=command -v example-tool >/dev/null 2>&1 || echo install-example-tool
```

Rules:

* Blank lines and lines whose first non-space character is `#` are ignored.
  A `#` in the middle of a value is data, not a comment. CRLF endings are
  tolerated.
* Every other line must be `KEY=VALUE`. Keys and values are trimmed. One
  pair of matching outer single or double quotes is stripped from the value.
* `FORMAT` must be `lfa-recipe-v1`; unknown keys are rejected with the line
  number. `NAME` is required, must start with an alphanumeric character, may
  contain only letters, digits, `.`, `_` and `-`, and is at most 64
  characters.
* `TITLE`, `DESCRIPTION`, `DISTRO`, `VERSION`, `DESKTOP`, `BACKEND`, `GPU`,
  `DISPLAY`, `SERVICES`, `PORTS` and `VOLUMES` are metadata and planning
  fields. `DISTRO` accepts `any` or a known distro name; `DESKTOP` accepts
  `any`, `xfce4`, `lxde`, `mate`, `gnome` or `none`; `BACKEND` accepts
  `any`, `x11`, `vnc`, `both` or `none`; `GPU` accepts `auto`, `on` or
  `off`; `DISPLAY` accepts `auto`, `x11`, `vnc` or `none`. `SERVICES` and
  `VOLUMES` values are checked as safe tokens, and `PORTS` as digits, `:`,
  `/` or `-`.
* Package keys are `PACKAGES_APT`, `PACKAGES_DNF`, `PACKAGES_ZYPPER`,
  `PACKAGES_PACMAN`, `PACKAGES_APK` and `PACKAGES_XBPS`. Each is a
  whitespace-separated list of tokens limited to letters, digits, `.`, `_`,
  `+`, `:`, `-`; duplicates are removed when applying.
* Repeated `ENV=KEY=VALUE` lines are allowed. The key must match
  `[A-Za-z_][A-Za-z0-9_]*`; the value may contain any non-newline text.
  Environment entries are written to a shell profile with single-quote
  escaping (`'` becomes `'\''`), not by evaluating the value.
* Repeated `HOOK=SHELL` lines are allowed; each must be non-empty. Hooks are
  arbitrary shell commands and run inside the guest only when trusted or
  explicitly approved.

`lfa recipe show` and `validate` only parse and print. They never execute a
hook or write to an instance.

## Applying a recipe

`lfa recipe apply` takes a built-in name or a local file path, selects one
installed instance, and:

1. Detects the instance's distro/package manager from its
   `/etc/termux-linux-manager.conf` (falling back to `/etc/os-release`).
   Supported managers are `apt` (`ubuntu`, `debian`, `kali`), `dnf`
   (`fedora`), `zypper` (`opensuse`), `pacman` (`archlinux`), `apk`
   (`alpine`) and `xbps` (`void`).
2. Selects the matching `PACKAGES_*` list, removes duplicate tokens while
   keeping first-seen order, and builds one command such as
   `DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ...`
   (or the corresponding `dnf`, `zypper`, `pacman`, `apk`, `xbps` command).
   If a recipe defines packages for some manager but not the instance's
   manager, apply fails before changing anything.
3. Writes the managed environment file
   `/etc/profile.d/lfa-recipe-<NAME>.sh` inside the rootfs when the recipe
   has `ENV` lines. It is written to a temporary file and moved into place
   with mode `0644`. If the content is already identical it is left
   untouched and reported as `unchanged`; `--dry-run` reports `would-change`
   without creating the directory or file. Recipes without `ENV` report
   `skipped`.
4. If packages or approved hooks are needed, stages one script at
   `$PREFIX/tmp/lfa-recipe-<NAME>.sh` (mode `0700`) and runs it in the guest
   through `proot-distro login ... INSTANCE --shared-tmp -- bash
   /tmp/lfa-recipe-<NAME>.sh`. Guest output is redirected to
   `$PREFIX/tmp/lfa-recipe-<NAME>.log`; the host script is removed after the
   run and the log is removed on success (kept on failure for inspection).
5. Runs approved hooks once. Each hook is wrapped in a guard checking
   `/var/lib/lfa/recipes/<NAME>/hook-N.done` inside the guest; the marker is
   written only after the hook succeeds. Built-in hooks are trusted. Hooks in
   a local recipe file are skipped with a warning unless `--allow-hooks` is
   given. Metadata such as `DESKTOP`, `BACKEND`, `SERVICES`, `PORTS`,
   `VOLUMES`, `GPU` and `DISPLAY` is reported but never applied, so apply
   does not reconfigure the desktop, open ports or start services.
6. In text mode prints the plan and result; in `--json` mode prints an
   object with `instance`, `recipe`, `distro`, `dry_run`, `package_manager`,
   `packages`, `package_command`, `env_file`, `env_result`,
   `hooks_total`, `hooks_run` and `hooks_skipped_untrusted`.

`--dry-run` makes no changes and makes no guest calls: it does not write the
profile file, stage a guest script or run package commands/hooks. It still
checks that the recipe parses, the instance exists and the package manager
is supported. Re-running `apply` is idempotent for the package list (one
command with duplicates removed), leaves an unchanged profile file alone,
and skips hooks whose marker already exists. Package installation itself is
performed by the distro package manager, so it is only as idempotent and
reliable as that manager and its network sources.

## Exporting an instance

`lfa recipe export [-i NAME] [-o FILE] [--force]` writes a recipe with:

* `FORMAT=lfa-recipe-v1`, `NAME=export-<instance>`, a title/description, the
  detected `DISTRO` and the `VERSION_ID` from `/etc/os-release` (or `any`);
* `DESKTOP`, `BACKEND` and `GPU` from the instance configuration; and
* for apt-based instances, `PACKAGES_APT` with installed dpkg packages from
  `/var/lib/dpkg/status` (sorted and deduplicated; packages in config-files
  state are excluded).

Without `-o` the recipe goes to stdout. With `-o` the file is written with
mode `0600`; an existing file is refused unless `--force` is passed. Export
does not capture `ENV`, hooks, services/ports/volumes, installed files
outside dpkg, or user data, and it does not infer environment variables from
the guest.

## Security and honest limits

* Recipe files are data, not shell. The parser rejects unknown keys and
  invalid tokens and never sources, evaluates or interpolates recipe text.
  `ENV` values are escaped for shell single quotes when written into the
  profile file, and package lists are validated tokens before forming a
  package command. Treat the recipe file itself as untrusted input; names
  are validated and script paths are fixed under `/tmp` with the recipe name.
* `HOOK=SHELL` **is executable code**. A local recipe's hooks are skipped
  unless `--allow-hooks` is explicit; when approved they run as the guest
  login user through `proot-distro login` (whatever privileges that gives
  the login), so only approve recipes you trust. Hook markers prevent rerunning
  the same hook slot, but hooks can do anything inside the guest, have no
  sandbox, timeout or rollback, and changing hook text does not reset an
  existing marker.
* Recipes are not signed or encrypted. Built-in recipes are embedded in the
  installed module; local files are whatever is on disk. A recipe cannot
  install a distro, install a kernel package or make systemd/snap services
  run, and metadata fields do not configure a desktop or display.
* Applying packages requires working package repositories and network access;
  failure leaves whatever earlier steps already completed (possibly a
  written profile file or partial package state) and keeps the guest log for
  diagnosis. There is no transaction/rollback or automatic removal of
  packages/hooks when a recipe is abandoned.
* Export covers dpkg-installed packages for apt only. For other package
  managers it exports empty package fields; environment variables, hooks,
  services and manually installed files are not included. The generated
  package list may be large and includes dependencies, not just packages
  requested by the user. It is a portable starting point, not a bit-for-bit
  system image (use `lfa snapshot`/`lfa migrate` for full rootfs copies).
