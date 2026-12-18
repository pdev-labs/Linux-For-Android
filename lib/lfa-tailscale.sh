#!/bin/bash
# Tailscale userspace spike for Linux for Android (`lfa tailscale`).
#
# Everything this module downloads or runs lives strictly under
# $PREFIX/tmp/lfa-tailscale-test (override: LFA_TAILSCALE_ROOT), including
# HOME/XDG/TMPDIR for the temporary Tailscale processes.  It does not install
# binaries into $PREFIX/bin, add packages, start an Android VPN service, or
# require root.  Tailscale userspace networking avoids /dev/net/tun and
# Android's host VPN slot.  The spike downloads the Termux/Android build
# (upstream static Linux builds call faccessat2 and hit Android's seccomp
# SIGSYS in the CLI), verifies its SHA-256 sums, and verifies the daemon,
# local API and `tailscale serve` command in the temporary root before any
# persistent install is considered.  A live tailnet login and inbound serve
# still need the user's Tailscale account.

lfa_tailscale_error() {
    echo "[!] $*" >&2
}

lfa_tailscale_root() {
    printf '%s\n' "${LFA_TAILSCALE_ROOT:-$PREFIX/tmp/lfa-tailscale-test}"
}

lfa_tailscale_arch() {
    case "$(uname -m 2>/dev/null || echo unknown)" in
        aarch64|arm64) echo arm64 ;;
        armv7l|armv8l|arm) echo arm ;;
        x86_64|amd64) echo amd64 ;;
        i386|i686) echo 386 ;;
        *) return 1 ;;
    esac
}

lfa_tailscale_bin() { printf '%s/bin/%s\n' "$(lfa_tailscale_root)" "$1"; }
lfa_tailscale_sock() { printf '%s/run/tailscaled.sock\n' "$(lfa_tailscale_root)"; }
lfa_tailscale_state() { printf '%s/state/tailscaled.state\n' "$(lfa_tailscale_root)"; }
lfa_tailscale_log() { printf '%s/tailscaled.log\n' "$(lfa_tailscale_root)"; }
lfa_tailscale_pidfile() { printf '%s/tailscaled.pid\n' "$(lfa_tailscale_root)"; }
lfa_tailscale_report() { printf '%s/spike-report.json\n' "$(lfa_tailscale_root)"; }
lfa_tailscale_spikelog() { printf '%s/spike.log\n' "$(lfa_tailscale_root)"; }

lfa_tailscale_prepare_dirs() {
    local _root
    _root="$(lfa_tailscale_root)"
    mkdir -p "$_root/bin" "$_root/run" "$_root/state" "$_root/home" "$_root/tmp" 2>/dev/null || return 1
    chmod 700 "$_root" "$_root/bin" "$_root/run" "$_root/state" "$_root/home" "$_root/tmp" 2>/dev/null || true
    return 0
}

# Run the temporary Tailscale binaries with HOME, XDG dirs and TMPDIR inside
# the temp root so even logs/config/cache never land in the real Termux home.
lfa_tailscale_exec_env() {
    local _root
    _root="$(lfa_tailscale_root)"
    env HOME="$_root/home" \
        XDG_CONFIG_HOME="$_root/home/.config" \
        XDG_CACHE_HOME="$_root/home/.cache" \
        XDG_DATA_HOME="$_root/home/.local/share" \
        XDG_STATE_HOME="$_root/home/.local/state" \
        TMPDIR="$_root/tmp" "$@"
}

lfa_tailscale_status_cli() { # $1 timeout seconds (0/empty = none)
    local _timeout="${1:-0}" _root _ts _sock
    _root="$(lfa_tailscale_root)"
    _ts="$(lfa_tailscale_bin tailscale)"
    _sock="$(lfa_tailscale_sock)"
    if [ -n "$_timeout" ] && [ "$_timeout" != "0" ] && command -v timeout >/dev/null 2>&1; then
        timeout "$_timeout" env HOME="$_root/home" \
            XDG_CONFIG_HOME="$_root/home/.config" \
            XDG_CACHE_HOME="$_root/home/.cache" \
            XDG_DATA_HOME="$_root/home/.local/share" \
            XDG_STATE_HOME="$_root/home/.local/state" \
            TMPDIR="$_root/tmp" "$_ts" --socket="$_sock" status 2>&1 </dev/null
    else
        env HOME="$_root/home" \
            XDG_CONFIG_HOME="$_root/home/.config" \
            XDG_CACHE_HOME="$_root/home/.cache" \
            XDG_DATA_HOME="$_root/home/.local/share" \
            XDG_STATE_HOME="$_root/home/.local/state" \
            TMPDIR="$_root/tmp" "$_ts" --socket="$_sock" status 2>&1 </dev/null
    fi
}

lfa_tailscale_usage() {
    cat <<'TSHELP'
Linux for Android - temporary Tailscale userspace spike

Usage: lfa tailscale <command> [options]

  status [--json]          show temp root, binaries, spike report and daemon
  doctor                   check architecture/tooling and temp-root readiness
  spike [--force]          download the Termux/Android Tailscale build into
                           $PREFIX/tmp/lfa-tailscale-test, verify SHA-256,
                           test tailscaled userspace networking, local API and
                           the tailscale serve command, write
                           spike-report.json, then stop the test daemon
  start                    start tailscaled from the temp root after a ready spike
  stop                     stop the temp tailscaled
  login [ARGS...]          run `tailscale --socket ... up ARGS` interactively
  serve ARGS...            run `tailscale --socket ... serve ARGS` (for example
                           `serve --bg http://127.0.0.1:8080`)
  clean                    stop and remove the temporary root

Everything (binaries, HOME/XDG/TMPDIR, state, socket, logs) is written only
under $PREFIX/tmp/lfa-tailscale-test (override: LFA_TAILSCALE_ROOT; offline
test archive: LFA_TAILSCALE_TARBALL; mirror: LFA_TAILSCALE_BASE_URL).  No
persistent install, package, Termux:API change, Android VPN slot or
/dev/net/tun is used.  Userspace networking runs as the Termux user.  `spike`
stops its test daemon before returning; a live tailnet login and inbound
serve require your Tailscale account and are not performed automatically.
Keep this branch temporary until the spike passes.
TSHELP
}

lfa_tailscale_json_escape() {
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   '
}

lfa_tailscale_proc_start() {
    local _p="$1" _s=""
    [ -r "/proc/$_p/stat" ] && _s="$(sed 's/.*) //' "/proc/$_p/stat" 2>/dev/null | awk '{print $20}')"
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    printf '%s\n' "$_s"
}

lfa_tailscale_pid_alive() {
    local _pf _pid="" _start="" _cur=""
    _pf="$(lfa_tailscale_pidfile)"
    [ -r "$_pf" ] || return 1
    read -r _pid _start < "$_pf" 2>/dev/null || true
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_pid" 2>/dev/null || return 1
    if [ -r "/proc/$_pid/stat" ]; then
        case "$(sed 's/.*) //' "/proc/$_pid/stat" 2>/dev/null | awk '{print $1}')" in Z|X) return 1 ;; esac
    fi
    if [ -n "$_start" ] && [ "$_start" != "0" ]; then
        _cur="$(lfa_tailscale_proc_start "$_pid")"
        [ "$_cur" != "0" ] && [ "$_cur" != "$_start" ] && return 1
    fi
    printf '%s\n' "$_pid"
    return 0
}

lfa_tailscale_report_ready() {
    local _r
    _r="$(lfa_tailscale_report)"
    [ -r "$_r" ] && grep -q '"ready": true' "$_r" 2>/dev/null
}

lfa_tailscale_read_report_field() { # $1 key (string field)
    local _r
    _r="$(lfa_tailscale_report)"
    [ -r "$_r" ] || return 0
    sed -n "s/^[[:space:]]*\"$1\":[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$_r" 2>/dev/null | head -n 1
}

lfa_tailscale_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    else
        return 1
    fi
}

lfa_tailscale_fetch() { # $1 URL, $2 destination
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$1" -o "$2" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q "$1" -O "$2" 2>/dev/null
    else
        lfa_tailscale_error "curl or wget is required to download Tailscale."
        return 1
    fi
}

lfa_tailscale_verify_asset() { # $1 SHA256SUMS file, $2 asset name, $3 downloaded file
    local _sums="$1" _name="$2" _file="$3" _want _got
    _want="$(awk -v n="$_name" '$2 == n || $2 == "./" n {print $1; exit}' "$_sums" 2>/dev/null)"
    case "$_want" in
        ''|*[!0-9a-fA-F]*) lfa_tailscale_error "SHA256SUMS has no checksum for $_name."; return 1 ;;
    esac
    if [ "${#_want}" != "64" ]; then
        lfa_tailscale_error "SHA256SUMS has a malformed checksum for $_name."
        return 1
    fi
    _got="$(lfa_tailscale_sha256 "$_file" 2>/dev/null || true)"
    if [ -z "$_got" ]; then
        lfa_tailscale_error "sha256sum or shasum is required to verify Tailscale downloads."
        return 1
    fi
    if [ "$_got" != "$_want" ]; then
        lfa_tailscale_error "Checksum mismatch for $_name."
        return 1
    fi
    return 0
}

lfa_tailscale_android_asset() { # $1 internal arch -> Termux release asset suffix
    case "$1" in
        arm64) echo aarch64 ;;
        arm) echo arm ;;
        amd64) echo x86_64 ;;
        386) echo i686 ;;
        *) return 1 ;;
    esac
}

lfa_tailscale_download() { # $1 force 0/1; stages temp tailscale+tailscaled
    local _force="${1:-0}" _root _arch _asset _dl _dist _ts _tsd
    local _base _sums _ts_dl _tsd_dl
    _root="$(lfa_tailscale_root)"
    _arch="$(lfa_tailscale_arch)" || { lfa_tailscale_error "Unsupported CPU architecture: $(uname -m 2>/dev/null || echo unknown)"; return 1; }
    if [ -x "$(lfa_tailscale_bin tailscale)" ] && [ -x "$(lfa_tailscale_bin tailscaled)" ] && [ "$_force" != "1" ]; then
        return 0
    fi
    mkdir -p "$_root/bin" "$_root/download" "$_root/dist" 2>/dev/null || {
        lfa_tailscale_error "Could not create temp root $_root."
        return 1
    }
    chmod 700 "$_root" "$_root/bin" 2>/dev/null || true
    if [ -n "${LFA_TAILSCALE_TARBALL:-}" ]; then
        # Offline/tests: a tarball containing tailscale and tailscaled.
        [ -r "$LFA_TAILSCALE_TARBALL" ] || { lfa_tailscale_error "LFA_TAILSCALE_TARBALL is not readable: $LFA_TAILSCALE_TARBALL"; return 1; }
        _dl="$_root/download/tailscale_${_arch}.tgz"
        cp -f "$LFA_TAILSCALE_TARBALL" "$_dl" 2>/dev/null || { lfa_tailscale_error "Could not copy tarball into temp root."; return 1; }
        _dist="$_root/dist"
        rm -rf "$_dist" 2>/dev/null || true
        mkdir -p "$_dist" 2>/dev/null || true
        if ! tar -xzf "$_dl" -C "$_dist" 2>/dev/null; then
            lfa_tailscale_error "Could not extract Tailscale tarball $_dl."
            return 1
        fi
        _ts="$(find "$_dist" -type f -name tailscale 2>/dev/null | head -n 1)"
        _tsd="$(find "$_dist" -type f -name tailscaled 2>/dev/null | head -n 1)"
        if [ -z "$_ts" ] || [ -z "$_tsd" ]; then
            lfa_tailscale_error "Tailscale tarball did not contain tailscale and tailscaled."
            return 1
        fi
        cp -f "$_ts" "$_root/bin/tailscale" 2>/dev/null || { lfa_tailscale_error "Could not stage tailscale in temp root."; return 1; }
        cp -f "$_tsd" "$_root/bin/tailscaled" 2>/dev/null || { lfa_tailscale_error "Could not stage tailscaled in temp root."; return 1; }
    else
        # Official static Linux builds crash in the Tailscale CLI on Android
        # (Go's os/exec LookPath calls faccessat2, which Android seccomp
        # rejects with SIGSYS).  Use the Termux/Android build's loose binaries
        # and verify both against the release SHA256SUMS before staging them,
        # still entirely inside the temporary root.
        _asset="$(lfa_tailscale_android_asset "$_arch")" || {
            lfa_tailscale_error "No Android/Termux Tailscale build for architecture $_arch."
            return 1
        }
        _base="${LFA_TAILSCALE_BASE_URL:-https://github.com/bropines/tailscale-termux-cli/releases/latest/download}"
        _base="${_base%/}"
        _sums="$_root/download/SHA256SUMS"
        _ts_dl="$_root/download/tailscale-$_asset"
        _tsd_dl="$_root/download/tailscaled-$_asset"
        lfa_tailscale_fetch "$_base/SHA256SUMS" "$_sums" || {
            lfa_tailscale_error "Tailscale Termux build checksum list download failed: $_base/SHA256SUMS"
            return 1
        }
        lfa_tailscale_fetch "$_base/tailscale-$_asset" "$_ts_dl" || {
            lfa_tailscale_error "Tailscale Termux CLI download failed: $_base/tailscale-$_asset"
            return 1
        }
        lfa_tailscale_fetch "$_base/tailscaled-$_asset" "$_tsd_dl" || {
            lfa_tailscale_error "Tailscale Termux daemon download failed: $_base/tailscaled-$_asset"
            return 1
        }
        lfa_tailscale_verify_asset "$_sums" "tailscale-$_asset" "$_ts_dl" || return 1
        lfa_tailscale_verify_asset "$_sums" "tailscaled-$_asset" "$_tsd_dl" || return 1
        mv -f "$_ts_dl" "$_root/bin/tailscale" 2>/dev/null || { lfa_tailscale_error "Could not stage tailscale in temp root."; return 1; }
        mv -f "$_tsd_dl" "$_root/bin/tailscaled" 2>/dev/null || { lfa_tailscale_error "Could not stage tailscaled in temp root."; return 1; }
    fi
    chmod 755 "$_root/bin/tailscale" "$_root/bin/tailscaled" 2>/dev/null || true
    return 0
}

lfa_tailscale_start_daemon() {
    local _root _tsd _sock _state _log _pid _start _i
    _root="$(lfa_tailscale_root)"
    _tsd="$(lfa_tailscale_bin tailscaled)"
    _sock="$(lfa_tailscale_sock)"
    _state="$(lfa_tailscale_state)"
    _log="$(lfa_tailscale_log)"
    [ -x "$_tsd" ] || { lfa_tailscale_error "No temp tailscaled binary; run lfa tailscale spike first."; return 1; }
    _pid="$(lfa_tailscale_pid_alive 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        printf '%s\n' "$_pid"
        return 0
    fi
    lfa_tailscale_prepare_dirs || { lfa_tailscale_error "Could not create temp dirs under $_root."; return 1; }
    rm -f "$_sock" 2>/dev/null || true
    : > "$_log" 2>/dev/null || true
    nohup env HOME="$_root/home" \
        XDG_CONFIG_HOME="$_root/home/.config" \
        XDG_CACHE_HOME="$_root/home/.cache" \
        XDG_DATA_HOME="$_root/home/.local/share" \
        XDG_STATE_HOME="$_root/home/.local/state" \
        TMPDIR="$_root/tmp" "$_tsd" --tun=userspace-networking --state="$_state" --socket="$_sock" > "$_log" 2>&1 </dev/null &
    _pid=$!
    _i=0
    while [ "$_i" -lt 25 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        if [ -S "$_sock" ] || [ -e "$_sock" ]; then break; fi
        kill -0 "$_pid" 2>/dev/null || break
        _i=$((_i + 1))
    done
    if ! kill -0 "$_pid" 2>/dev/null; then
        lfa_tailscale_error "Temp tailscaled exited immediately. Log:"
        tail -n 20 "$_log" >&2 2>/dev/null || true
        rm -f "$(lfa_tailscale_pidfile)" 2>/dev/null || true
        return 1
    fi
    _start="$(lfa_tailscale_proc_start "$_pid")"
    ( umask 077; printf '%s %s\n' "$_pid" "${_start:-0}" > "$(lfa_tailscale_pidfile)" ) 2>/dev/null || true
    chmod 600 "$(lfa_tailscale_pidfile)" 2>/dev/null || true
    printf '%s\n' "$_pid"
    return 0
}

lfa_tailscale_stop_daemon() {
    local _pid _i=0
    _pid="$(lfa_tailscale_pid_alive 2>/dev/null || true)"
    if [ -n "$_pid" ]; then
        kill "$_pid" 2>/dev/null || true
        while [ "$_i" -lt 25 ]; do
            kill -0 "$_pid" 2>/dev/null || break
            sleep 0.1 2>/dev/null || sleep 1
            _i=$((_i + 1))
        done
        kill -9 "$_pid" 2>/dev/null || true
        rm -f "$(lfa_tailscale_pidfile)" 2>/dev/null || true
        rm -f "$(lfa_tailscale_sock)" 2>/dev/null || true
        echo "[ok] Temp tailscaled stopped."
    else
        rm -f "$(lfa_tailscale_pidfile)" 2>/dev/null || true
        rm -f "$(lfa_tailscale_sock)" 2>/dev/null || true
        echo "[i] Temp tailscaled is not running."
    fi
}

lfa_tailscale_cli() { # rest = args to tailscale CLI using the temp socket
    local _ts _sock
    _ts="$(lfa_tailscale_bin tailscale)"
    _sock="$(lfa_tailscale_sock)"
    [ -x "$_ts" ] || { lfa_tailscale_error "No temp tailscale binary; run lfa tailscale spike first."; return 1; }
    lfa_tailscale_exec_env "$_ts" --socket="$_sock" "$@"
}

lfa_tailscale_spike() {
    local _force="${1:-0}" _root _ts _tsd _log _version _daemon_rc _api_out _api_rc _serve_help _serve_help_rc _serve_out _serve_rc
    local _downloaded=0 _daemon_ok=false _api_ok=false _serve_help_ok=false _serve_reachable=false _ready=false _error=""
    local _created _api_esc _serve_esc _version_esc _api_rc=0 _serve_help_rc=0 _serve_rc=0
    _root="$(lfa_tailscale_root)"
    _ts="$(lfa_tailscale_bin tailscale)"
    _tsd="$(lfa_tailscale_bin tailscaled)"
    _log="$(lfa_tailscale_spikelog)"
    lfa_tailscale_prepare_dirs || { lfa_tailscale_error "Could not create temp root $_root."; return 1; }
    : > "$_log" 2>/dev/null || true
    if [ -x "$_ts" ] && [ -x "$_tsd" ] && [ "$_force" != "1" ]; then
        _downloaded=1
    elif lfa_tailscale_download "$_force" >> "$_log" 2>&1; then
        _downloaded=1
    else
        _error="download failed"
        lfa_tailscale_error "Tailscale temp download failed; see $_log."
    fi
    if [ "$_downloaded" = "1" ]; then
        _version="$(lfa_tailscale_exec_env "$_ts" version 2>&1 | head -n 1 || true)"
        echo "[*] Temp binary version: ${_version:-unknown}" >> "$_log"
        lfa_tailscale_stop_daemon >/dev/null 2>&1 || true
        _daemon_rc=0
        lfa_tailscale_start_daemon >> "$_log" 2>&1 || _daemon_rc=$?
        if [ "$_daemon_rc" = "0" ] && lfa_tailscale_pid_alive >/dev/null 2>&1; then
            _daemon_ok=true
            _api_out="$(lfa_tailscale_exec_env "$_ts" --socket="$(lfa_tailscale_sock)" status 2>&1 </dev/null)" || _api_rc=$?
            echo "--- tailscale status ($_api_rc) ---" >> "$_log"
            printf '%s\n' "$_api_out" >> "$_log"
            if [ -n "$_api_out" ] && ! printf '%s' "$_api_out" | grep -qiE 'failed to connect|connection refused|no such file|dial unix'; then
                _api_ok=true
            fi
            _serve_help="$(lfa_tailscale_exec_env "$_ts" --socket="$(lfa_tailscale_sock)" serve --help 2>&1 </dev/null)" || _serve_help_rc=$?
            if [ "$_serve_help_rc" = "0" ] && printf '%s' "$_serve_help" | grep -qi 'serve'; then
                _serve_help_ok=true
            fi
            _serve_out="$(lfa_tailscale_exec_env "$_ts" --socket="$(lfa_tailscale_sock)" serve status 2>&1 </dev/null)" || _serve_rc=$?
            echo "--- tailscale serve status ($_serve_rc) ---" >> "$_log"
            printf '%s\n' "$_serve_out" >> "$_log"
            if [ -n "$_serve_out" ] && ! printf '%s' "$_serve_out" | grep -qiE 'failed to connect|connection refused|no such file|dial unix'; then
                _serve_reachable=true
            fi
        else
            _error="daemon failed to start"
        fi
        lfa_tailscale_stop_daemon >/dev/null 2>&1 || true
    fi
    if [ "$_daemon_ok" = "true" ] && [ "$_api_ok" = "true" ] && [ "$_serve_help_ok" = "true" ]; then
        _ready=true
    fi
    _created="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || date)"
    _version_esc="$(lfa_tailscale_json_escape "${_version:-}")"
    _api_esc="$(lfa_tailscale_json_escape "${_api_out:-}")"
    _serve_esc="$(lfa_tailscale_json_escape "${_serve_out:-}")"
    (
        umask 077
        cat > "$(lfa_tailscale_report)" <<REPORT
{
  "format": "lfa-tailscale-spike-v1",
  "created": "$_created",
  "root": "$(lfa_tailscale_json_escape "$_root")",
  "temp_home": "$(lfa_tailscale_json_escape "$_root/home")",
  "temp_tmp": "$(lfa_tailscale_json_escape "$_root/tmp")",
  "arch": "$(lfa_tailscale_json_escape "$(lfa_tailscale_arch 2>/dev/null || echo unknown)")",
  "version": "$_version_esc",
  "binary_mode": "temp-only",
  "downloaded": $([ "$_downloaded" = "1" ] && echo true || echo false),
  "userspace_networking": true,
  "daemon_started": $_daemon_ok,
  "api_ok": $_api_ok,
  "serve_help_ok": $_serve_help_ok,
  "serve_status_reachable": $_serve_reachable,
  "auth_required": true,
  "live_serve_verified": false,
  "ready": $_ready,
  "error": "$(lfa_tailscale_json_escape "$_error")",
  "api_output": "$_api_esc",
  "serve_status": "$_serve_esc"
}
REPORT
    ) 2>/dev/null || true
    chmod 600 "$(lfa_tailscale_report)" 2>/dev/null || true
    if [ "$_ready" = "true" ]; then
        echo "[ok] Tailscale temp spike passed (version ${_version:-unknown}, userspace networking, local API, serve command)."
        echo "     Binary mode: temporary under $_root (nothing installed)."
        echo "     Report: $(lfa_tailscale_report)"
        echo "     Next: lfa tailscale start  (then lfa tailscale login and lfa tailscale serve)"
        return 0
    fi
    lfa_tailscale_error "Tailscale temp spike did not pass${_error:+: $_error}. See $_log and $(lfa_tailscale_report)."
    return 1
}

lfa_tailscale_cmd() {
    local _sub="" _json=0 _force=0
    local -a _rest=()
    while [ $# -gt 0 ]; do
        # login and serve forward every argument after the subcommand to the
        # temporary Tailscale CLI (for example --auth-key or serve --bg).
        if [ -n "$_sub" ] && { [ "$_sub" = "login" ] || [ "$_sub" = "serve" ]; }; then
            _rest+=("$@")
            break
        fi
        case "$1" in
            --json|-j) _json=1; shift ;;
            --force|-f) _force=1; shift ;;
            -h|--help) lfa_tailscale_usage; return 0 ;;
            --) shift; _rest+=("$@"); break ;;
            -*) echo "Unknown tailscale option: $1" >&2; return 2 ;;
            *)
                if [ -z "$_sub" ]; then _sub="$1"; shift
                else _rest+=("$1"); shift
                fi ;;
        esac
    done
    [ -n "$_sub" ] || _sub="status"
    case "$_sub" in
        st) _sub=status ;; test|spike-test) _sub=spike ;;
        up) _sub=start ;; down) _sub=stop ;; rm|remove) _sub=clean ;;
    esac
    local _root _ts _tsd _pid _ready=false _report=false _socket _version _status_out="" _status_rc=0
    _root="$(lfa_tailscale_root)"
    _ts="$(lfa_tailscale_bin tailscale)"
    _tsd="$(lfa_tailscale_bin tailscaled)"
    _pid="$(lfa_tailscale_pid_alive 2>/dev/null || true)"
    _socket="$(lfa_tailscale_sock)"
    lfa_tailscale_report_ready && _ready=true
    [ -f "$(lfa_tailscale_report)" ] && _report=true
    case "$_sub" in
        help) lfa_tailscale_usage ;;
        doctor)
            echo "architecture:   $(uname -m 2>/dev/null || echo unknown) -> $(lfa_tailscale_arch 2>/dev/null || echo unsupported)"
            echo "temp root:      $_root"
            echo "tailscale:      $([ -x "$_ts" ] && echo yes || echo no)"
            echo "tailscaled:     $([ -x "$_tsd" ] && echo yes || echo no)"
            echo "spike report:   $([ "$_report" = "true" ] && echo yes || echo no) (ready=$_ready)"
            echo "daemon running: $([ -n "$_pid" ] && echo "yes (pid $_pid)" || echo no)"
            echo "userspace mode: no /dev/net/tun required; no root or Android VPN slot"
            echo "isolation:      HOME/XDG/TMPDIR under $_root/home and $_root/tmp"
            echo "network tools:  curl=$([ "$(command -v curl 2>/dev/null || true)" != "" ] && echo yes || echo no) wget=$([ "$(command -v wget 2>/dev/null || true)" != "" ] && echo yes || echo no) tar=$(command -v tar >/dev/null 2>&1 && echo yes || echo no) sha256=$([ "$(command -v sha256sum 2>/dev/null || command -v shasum 2>/dev/null || true)" != "" ] && echo yes || echo no)"
            if [ -n "$_pid" ] && [ -x "$_ts" ]; then
                _status_out="$(lfa_tailscale_status_cli 5 || true)"
                echo "cli:            $([ -n "$_status_out" ] && echo "reachable ($(printf '%s' "$_status_out" | head -n 1))" || echo "no response")"
            fi
            ;;
        spike)
            lfa_tailscale_spike "$_force"
            ;;
        start)
            if ! lfa_tailscale_report_ready; then
                lfa_tailscale_error "No ready tailscale spike report in $_root. Run 'lfa tailscale spike' first."
                return 1
            fi
            if [ -n "$_pid" ]; then
                echo "[i] Temp tailscaled is already running (pid $_pid)."
                return 0
            fi
            _pid="$(lfa_tailscale_start_daemon)" || return 1
            echo "[ok] Temp tailscaled started (pid $_pid, userspace networking)."
            echo "     Socket: $_socket"
            echo "     Next:   lfa tailscale login"
            ;;
        stop)
            lfa_tailscale_stop_daemon
            ;;
        login)
            [ -n "$_pid" ] || { lfa_tailscale_error "Temp tailscaled is not running; run lfa tailscale start first."; return 1; }
            lfa_tailscale_cli up ${_rest[@]+"${_rest[@]}"}
            ;;
        serve)
            [ -n "$_pid" ] || { lfa_tailscale_error "Temp tailscaled is not running; run lfa tailscale start first."; return 1; }
            [ "${#_rest[@]}" -gt 0 ] || { echo "Usage: lfa tailscale serve ARGS (for example: serve --bg http://127.0.0.1:8080)" >&2; return 2; }
            lfa_tailscale_cli serve "${_rest[@]}"
            ;;
        clean)
            lfa_tailscale_stop_daemon >/dev/null 2>&1 || true
            rm -rf "$_root" 2>/dev/null || true
            echo "[ok] Temporary tailscale root removed: $_root"
            ;;
        status)
            if [ -n "$_pid" ] && [ -x "$_ts" ]; then
                _status_out="$(lfa_tailscale_status_cli 5)" || _status_rc=$?
            fi
            if [ -r "$(lfa_tailscale_report)" ]; then
                _version="$(lfa_tailscale_read_report_field version)"
            else
                _version=""
            fi
            if [ "$_json" = "1" ]; then
                printf '{"root":"%s","temp_only":true,"binary_mode":"temp-only","tailscale_binary":%s,"tailscaled_binary":%s,"report":%s,"ready":%s,"running":%s,"pid":%s,"socket":"%s","version":"%s","status_rc":%s,"status":"%s"}\n' \
                    "$(lfa_tailscale_json_escape "$_root")" \
                    "$([ -x "$_ts" ] && echo true || echo false)" \
                    "$([ -x "$_tsd" ] && echo true || echo false)" \
                    "$_report" "$_ready" \
                    "$([ -n "$_pid" ] && echo true || echo false)" "${_pid:-0}" \
                    "$(lfa_tailscale_json_escape "$_socket")" \
                    "$(lfa_tailscale_json_escape "$_version")" \
                    "$_status_rc" "$(lfa_tailscale_json_escape "$_status_out")"
            else
                echo "temp root:      $_root"
                echo "binary mode:    temp-only (nothing installed under \$PREFIX/bin)"
                echo "tailscale:      $([ -x "$_ts" ] && echo yes || echo no)"
                echo "tailscaled:     $([ -x "$_tsd" ] && echo yes || echo no)"
                echo "spike report:   $([ "$_report" = "true" ] && echo yes || echo no) (ready=$_ready)"
                echo "version:        ${_version:-unknown}"
                echo "daemon:         $([ -n "$_pid" ] && echo "running (pid $_pid)" || echo stopped)"
                echo "socket:         $_socket"
                if [ -n "$_status_out" ]; then
                    echo "tailscale cli:  $_status_out"
                fi
            fi
            ;;
        *) echo "Unknown tailscale command: $_sub" >&2; lfa_tailscale_usage >&2; return 2 ;;
    esac
}
