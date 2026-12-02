#!/usr/bin/env python3
"""LFA web desktop: passcode auth, H.264/WebCodecs stream, and X11 input.

The default transport runs ffmpeg, streams Annex-B H.264 over an authenticated
WebSocket, and injects XTEST input on the same socket. The optional WebRTC
transport keeps go2rtc on 127.0.0.1 and proxies its WHEP handshake. This
server is the only listener on the LAN. The passcode arrives on stdin once and
stays in memory.
"""

import argparse
import asyncio
import hmac
import json
import os
import secrets
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

try:
    import websockets
except ImportError:  # reported by `lfa web doctor`
    websockets = None

try:
    from Xlib import X, XK, display as xdisplay
    from Xlib.ext import xtest
except ImportError:  # video still works; input is disabled
    X = XK = xdisplay = xtest = None

ARGS = None
PASSCODE = ""
SESSIONS = {}
ATTEMPTS = {}
VIEWERS = 0
LOCK = threading.Lock()
STOP = None
HTTPD = None
GO2RTC = None
TMPDIR = None
X11 = None
X11_LOCK = threading.Lock()
X11_WARN_AT = 0.0
SCREEN_W = 1280
SCREEN_H = 720
PLAYER_HTML = b""
CSP = (
    "default-src 'self'; "
    "connect-src 'self' ws: wss:; "
    "media-src 'self' blob:; "
    "img-src 'self' data: blob:; "
    "style-src 'self'; "
    "script-src 'self'; "
    "base-uri 'none'; "
    "form-action 'self'; "
    "frame-ancestors 'none'"
)


def log(msg):
    print(msg, flush=True)


def state_write():
    if not ARGS.statefile:
        return
    with LOCK:
        viewers = VIEWERS
    data = {
        "pid": os.getpid(),
        "instance": ARGS.instance,
        "url": "%s://%s:%d" % ("https" if ARGS.cert else "http", ARGS.bind, ARGS.port),
        "started": ARGS.started,
        "encoder": ARGS.encoder,
        "transport": ARGS.transport,
        "viewers": viewers,
        "view_only": bool(ARGS.view_only),
        "ws_port": ARGS.ws_port,
        "go2rtc_pid": GO2RTC.pid if GO2RTC is not None else 0,
    }
    tmp = ARGS.statefile + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
        os.replace(tmp, ARGS.statefile)
    except OSError:
        pass


def cookie_token(header):
    if not header:
        return ""
    jar = SimpleCookie()
    try:
        jar.load(header)
    except Exception:
        return ""
    morsel = jar.get("lfa_web")
    return morsel.value if morsel else ""


def session_ok(header):
    token = cookie_token(header)
    if not token:
        return False
    now = time.time()
    with LOCK:
        expiry = SESSIONS.get(token)
        if not expiry or expiry < now:
            SESSIONS.pop(token, None)
            return False
        return True


def origin_ok(origin, host_header=""):
    if not origin:
        return True
    try:
        parts = urlsplit(origin)
    except ValueError:
        return False
    if parts.scheme not in ("http", "https"):
        return False
    try:
        port = parts.port
    except ValueError:
        return False
    if port not in (ARGS.port, ARGS.ws_port):
        return False
    request_host = (host_header or "").rsplit(":", 1)[0]
    return parts.hostname in (ARGS.bind, "localhost", request_host)


def rate_ok(ip):
    now = time.time()
    with LOCK:
        recent = [t for t in ATTEMPTS.get(ip, []) if now - t < 60]
        if len(recent) >= 5:
            ATTEMPTS[ip] = recent
            return False
        recent.append(now)
        ATTEMPTS[ip] = recent
        # Drop idle addresses so the dict cannot grow without bound.
        if len(ATTEMPTS) > 256:
            for key in [k for k, v in ATTEMPTS.items() if not v or now - v[-1] > 600]:
                ATTEMPTS.pop(key, None)
        return True


class Handler(BaseHTTPRequestHandler):
    server_version = "LFAWeb/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        log("%s - %s" % (self.client_address[0], fmt % args))

    def _send(self, status, body, ctype="text/html; charset=utf-8", headers=None):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        if ctype.startswith("text/html"):
            self.send_header("Content-Security-Policy", CSP)
        for key, value in (headers or []):
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _redirect(self, location, headers=None):
        self.send_response(303)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        for key, value in (headers or []):
            self.send_header(key, value)
        self.end_headers()

    def _authed(self):
        return session_ok(self.headers.get("Cookie", ""))

    def _static(self, name, ctype):
        path = Path(ARGS.web_root) / name
        try:
            body = path.read_bytes()
        except OSError:
            self._send(404, "not found", "text/plain")
            return
        self._send(200, body, ctype)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/health":
            self._send(200, "ok", "text/plain")
            return
        if path in ("/app.js", "/login.js"):
            self._static(path.lstrip("/"), "application/javascript; charset=utf-8")
            return
        if path == "/style.css":
            self._static("style.css", "text/css; charset=utf-8")
            return
        if path == "/logout":
            self._redirect("/", [("Set-Cookie", "lfa_web=; Path=/; Max-Age=0; SameSite=Strict")])
            return
        if path not in ("/", "/index.html"):
            self._send(404, "not found", "text/plain")
            return
        if not self._authed():
            self._static("login.html", "text/html; charset=utf-8")
            return
        self._send(200, PLAYER_HTML, "text/html; charset=utf-8")

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        try:
            length = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            length = 0
        if length < 0 or length > (1 << 20):
            self._send(413, "request too large", "text/plain")
            return
        body = self.rfile.read(length) if length else b""
        if path == "/login":
            ip = self.client_address[0]
            if not rate_ok(ip):
                self._send(429, "Too many attempts. Wait a minute.", "text/plain")
                return
            try:
                code = parse_qs(body.decode("utf-8", "replace")).get("code", [""])[0].strip()
            except Exception:
                code = ""
            time.sleep(0.2)
            if hmac.compare_digest(code, PASSCODE):
                token = secrets.token_urlsafe(32)
                with LOCK:
                    SESSIONS[token] = time.time() + 12 * 3600
                cookie = "lfa_web=%s; Path=/; HttpOnly; SameSite=Strict" % token
                if ARGS.cert:
                    cookie += "; Secure"
                self._redirect("/", [("Set-Cookie", cookie)])
            else:
                self._redirect("/?error=1")
            return
        if path == "/api/webrtc":
            if not self._authed():
                self._send(401, "unauthorized", "text/plain")
                return
            url = "http://127.0.0.1:1984/api/webrtc?src=screen"
            req = urllib.request.Request(
                url,
                data=body,
                method="POST",
                headers={"Content-Type": self.headers.get("Content-Type", "application/sdp")},
            )
            try:
                with urllib.request.urlopen(req, timeout=20) as resp:
                    answer = resp.read()
                    self._send(resp.status, answer, resp.headers.get("Content-Type", "application/sdp"))
            except urllib.error.HTTPError as exc:
                self._send(exc.code, exc.read(), "text/plain")
            except Exception as exc:
                self._send(502, "go2rtc: %s" % exc, "text/plain")
            return
        self._send(404, "not found", "text/plain")

    def do_HEAD(self):
        self.do_GET()


def split_annexb(buf):
    """Split an Annex-B byte buffer into complete NAL units.

    Returns (nals, remainder). The last NAL is held until its next start code
    arrives, so a chunk boundary never cuts a NAL in half.
    """
    nals = []
    pos = 0
    while True:
        start = buf.find(b"\x00\x00\x01", pos)
        if start < 0:
            break
        nxt = buf.find(b"\x00\x00\x01", start + 3)
        if nxt < 0:
            break
        nal = buf[start + 3:nxt]
        if nal.endswith(b"\x00"):
            nal = nal[:-1]
        if nal:
            nals.append(nal)
        pos = nxt
    if pos == 0:
        return nals, buf[-2:] if len(buf) > 2 else buf
    return nals, buf[pos:]


def codec_string(sps):
    if sps and len(sps) >= 4:
        return "avc1.%02X%02X%02X" % (sps[1], sps[2], sps[3])
    return "avc1.42E01F"


def ffmpeg_input():
    capture = getattr(ARGS, "capture_size", "")
    cmd = [
        ARGS.ffmpeg, "-hide_banner", "-loglevel", "warning",
        "-fflags", "nobuffer", "-flags", "low_delay",
        "-f", ARGS.grab, "-framerate", str(ARGS.fps),
    ]
    # Without -video_size, x11grab reads the current screen size. Termux:X11
    # resizes its virtual screen when the Android window changes, so a size
    # captured once at startup can be stale by the time ffmpeg runs.
    if capture:
        cmd += ["-video_size", capture]
    cmd += ["-i", ARGS.display]
    if getattr(ARGS, "scale", False):
        cmd += ["-vf", "scale=%d:%d:flags=fast_bilinear" % (ARGS.width, ARGS.height)]
    else:
        # h264_mediacodec rejects odd dimensions. Termux:X11 can have an odd
        # height (for example 2103), so round down by at most one pixel.
        cmd += ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2:flags=fast_bilinear"]
    return cmd


def ffmpeg_command():
    if ARGS.encoder == "mediacodec":
        enc = ["-c:v", "h264_mediacodec", "-b:v", "4M",
               "-g", str(ARGS.fps), "-bf", "0"]
    else:
        enc = ["-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
               "-b:v", "4M", "-g", str(ARGS.fps), "-bf", "0", "-pix_fmt", "yuv420p"]
    return ffmpeg_input() + [*enc, "-flush_packets", "1", "-f", "h264", "pipe:1"]


def mjpeg_command():
    return ffmpeg_input() + [
        "-c:v", "mjpeg", "-q:v", "7", "-pix_fmt", "yuvj420p",
        "-flush_packets", "1", "-f", "mjpeg", "pipe:1",
    ]


def split_jpeg(buf):
    """Return complete JPEG images and the unfinished tail."""
    frames = []
    while True:
        start = buf.find(b"\xff\xd8")
        if start < 0:
            return frames, b""
        end = buf.find(b"\xff\xd9", start + 2)
        if end < 0:
            return frames, buf[start:]
        frames.append(buf[start:end + 2])
        buf = buf[end + 2:]



async def drain_stderr(stream):
    while True:
        line = await stream.readline()
        if not line:
            return
        log("ffmpeg: %s" % line.decode("utf-8", "replace").rstrip())


async def video_loop(websocket):
    proc = None
    stderr_task = None
    try:
        proc = await asyncio.create_subprocess_exec(
            *ffmpeg_command(),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        stderr_task = asyncio.create_task(drain_stderr(proc.stderr))
        buf = b""
        sps = b""
        pps = b""
        first = True
        last_ts = 0
        while True:
            chunk = await proc.stdout.read(65536)
            if not chunk:
                break
            buf += chunk
            nals, buf = split_annexb(buf)
            for nal in nals:
                nal_type = nal[0] & 0x1F
                if nal_type == 7:
                    sps = nal
                    continue
                if nal_type == 8:
                    pps = nal
                    continue
                if nal_type not in (1, 5):
                    continue
                if first:
                    await websocket.send(json.dumps({
                        "t": "config",
                        "transport": "webcodecs",
                        "codec": codec_string(sps),
                        "width": ARGS.width,
                        "height": ARGS.height,
                    }))
                    first = False
                payload = b""
                if nal_type == 5:
                    if sps:
                        payload += b"\x00\x00\x00\x01" + sps
                    if pps:
                        payload += b"\x00\x00\x00\x01" + pps
                payload += b"\x00\x00\x00\x01" + nal
                ts = int(time.monotonic() * 1_000_000)
                if ts <= last_ts:
                    ts = last_ts + 1
                last_ts = ts
                header = bytes([1 if nal_type == 5 else 0]) + ts.to_bytes(8, "big")
                await websocket.send(header + payload)
        if not first:
            log("video stream ended")
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        log("video: %s" % exc)
    finally:
        if proc is not None:
            try:
                proc.terminate()
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(proc.wait(), 5)
            except asyncio.TimeoutError:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
        if stderr_task is not None:
            stderr_task.cancel()
        try:
            await websocket.close()
        except Exception:
            pass


async def mjpeg_loop(websocket):
    proc = None
    stderr_task = None
    try:
        proc = await asyncio.create_subprocess_exec(
            *mjpeg_command(),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        stderr_task = asyncio.create_task(drain_stderr(proc.stderr))
        buf = b""
        frames = 0
        while True:
            chunk = await proc.stdout.read(65536)
            if not chunk:
                break
            buf += chunk
            images, buf = split_jpeg(buf)
            for image in images:
                await websocket.send(image)
                frames += 1
        if frames:
            log("mjpeg stream ended")
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        log("mjpeg: %s" % exc)
    finally:
        if proc is not None:
            try:
                proc.terminate()
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(proc.wait(), 5)
            except asyncio.TimeoutError:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
        if stderr_task is not None:
            stderr_task.cancel()
        try:
            await websocket.close()
        except Exception:
            pass


async def input_loop(websocket):
    async for message in websocket:
        if ARGS.view_only or isinstance(message, bytes):
            continue
        try:
            event = json.loads(message)
        except ValueError:
            continue
        if isinstance(event, dict):
            inject(event)


async def ws_handler(websocket, *_):
    global VIEWERS
    request = getattr(websocket, "request", None)
    headers = getattr(request, "headers", None)
    if headers is None:
        headers = getattr(websocket, "request_headers", {})
    cookie = headers.get("Cookie", "")
    origin = headers.get("Origin", "")
    if not session_ok(cookie) or not origin_ok(origin, headers.get("Host", "")):
        await websocket.close(code=1008)
        return
    with LOCK:
        VIEWERS += 1
        count = VIEWERS
    state_write()
    log("viewer joined (%d active)" % count)
    path = ""
    if request is not None:
        path = getattr(request, "path", "") or ""
    else:
        path = getattr(websocket, "path", "") or ""
    mode = (parse_qs(urlsplit(path).query).get("mode", [""])[0] or ARGS.transport)
    tasks = [asyncio.create_task(input_loop(websocket))]
    if mode == "webcodecs":
        tasks.append(asyncio.create_task(video_loop(websocket)))
    elif mode == "mjpeg":
        tasks.append(asyncio.create_task(mjpeg_loop(websocket)))
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        with LOCK:
            VIEWERS = max(0, VIEWERS - 1)
            count = VIEWERS
        state_write()
        log("viewer left (%d active)" % count)


def x11_open():
    """Open (or reopen) the X display used for XTEST input."""
    global X11, SCREEN_W, SCREEN_H, X11_WARN_AT
    if xdisplay is None:
        return False
    try:
        X11 = xdisplay.Display(ARGS.display)
        SCREEN_W = X11.screen().width_in_pixels
        SCREEN_H = X11.screen().height_in_pixels
        X11_WARN_AT = 0.0
        return True
    except Exception as exc:
        now = time.time()
        if now - X11_WARN_AT > 30:
            log("X11 input unavailable: %s" % exc)
            X11_WARN_AT = now
        X11 = None
        return False


def keycode(event):
    if X11 is None or XK is None:
        return 0
    key = event.get("key", "")
    special = {
        "Enter": "Return", "Backspace": "BackSpace", "Tab": "Tab",
        "Escape": "Escape", "Delete": "Delete", "Insert": "Insert",
        "Home": "Home", "End": "End", "PageUp": "Prior", "PageDown": "Next",
        "ArrowUp": "Up", "ArrowDown": "Down", "ArrowLeft": "Left",
        "ArrowRight": "Right", "Control": "Control_L", "Shift": "Shift_L",
        "Alt": "Alt_L", "Meta": "Super_L", "CapsLock": "Caps_Lock",
        "NumLock": "Num_Lock", "ContextMenu": "Menu", "Pause": "Pause",
        "PrintScreen": "Print", "ScrollLock": "Scroll_Lock",
    }
    sym = 0
    if key in special:
        sym = XK.string_to_keysym(special[key])
    elif len(key) == 1:
        # ASCII and Latin-1 code points are their own keysyms. Uppercase and
        # shifted punctuation map to the same physical key as the base char;
        # the browser sends the Shift keydown first, so the result is correct.
        point = ord(key)
        if 0x20 <= point <= 0x7E or 0xA0 <= point <= 0xFF:
            sym = point
    elif len(key) <= 4 and key.startswith("F") and key[1:].isdigit():
        sym = XK.string_to_keysym(key)
    if not sym:
        return 0
    return X11.keysym_to_keycode(sym)


def _inject(event):
    kind = event.get("t")
    if kind == "m":
        # Read the root geometry for every move. Termux:X11 resizes its
        # virtual screen, and stale dimensions put the pointer in the wrong
        # place (or outside the screen).
        geom = X11.screen().root.get_geometry()
        width, height = geom.width, geom.height
        x = int(float(event.get("x", 0)) * (width - 1))
        y = int(float(event.get("y", 0)) * (height - 1))
        x = max(0, min(width - 1, x))
        y = max(0, min(height - 1, y))
        xtest.fake_input(X11, X.MotionNotify, x=x, y=y)
    elif kind == "mr":
        # Relative motion for the touchpad mode. The browser sends a
        # fraction of the screen; add it to the current pointer position.
        dx = float(event.get("dx", 0))
        dy = float(event.get("dy", 0))
        root = X11.screen().root
        geom = root.get_geometry()
        width, height = geom.width, geom.height
        pointer = root.query_pointer()
        x = max(0, min(width - 1, pointer.root_x + int(dx * width)))
        y = max(0, min(height - 1, pointer.root_y + int(dy * height)))
        xtest.fake_input(X11, X.MotionNotify, x=x, y=y)
    elif kind == "b":
        button = int(event.get("button", 1))
        if 1 <= button <= 9:
            xtest.fake_input(
                X11, X.ButtonPress if event.get("down") else X.ButtonRelease, button
            )
    elif kind == "w":
        dy = float(event.get("dy", 0))
        dx = float(event.get("dx", 0))
        if dy:
            button = 4 if dy < 0 else 5
            xtest.fake_input(X11, X.ButtonPress, button)
            xtest.fake_input(X11, X.ButtonRelease, button)
        if dx:
            button = 6 if dx < 0 else 7
            xtest.fake_input(X11, X.ButtonPress, button)
            xtest.fake_input(X11, X.ButtonRelease, button)
    elif kind in ("kd", "ku"):
        code = keycode(event)
        if code:
            xtest.fake_input(X11, X.KeyPress if kind == "kd" else X.KeyRelease, code)


def inject(event):
    global X11
    if xtest is None:
        return
    with X11_LOCK:
        if X11 is None and not x11_open():
            return
        try:
            _inject(event)
            X11.sync()
        except Exception:
            # The desktop may have been restarted after the share started.
            X11 = None
            if x11_open():
                try:
                    _inject(event)
                    X11.sync()
                except Exception:
                    X11 = None


def children(pid):
    try:
        with open("/proc/%d/task/%d/children" % (pid, pid), encoding="ascii") as fh:
            return [int(x) for x in fh.read().split()]
    except (OSError, ValueError):
        return []


def process_tree(pid):
    out = []
    for child in children(pid):
        out.append(child)
        out.extend(process_tree(child))
    return out


def start_go2rtc():
    global GO2RTC
    logf = open(os.path.join(TMPDIR, "go2rtc.log"), "ab", buffering=0)
    env = dict(os.environ)
    env["DISPLAY"] = ARGS.display
    GO2RTC = subprocess.Popen(
        [ARGS.go2rtc, "-config", ARGS.go2rtc_config],
        stdout=logf,
        stderr=logf,
        env=env,
        start_new_session=True,
    )
    for _ in range(50):
        if GO2RTC.poll() is not None:
            break
        try:
            with urllib.request.urlopen("http://127.0.0.1:1984/api", timeout=1):
                log("go2rtc ready")
                return True
        except Exception:
            time.sleep(0.2)
    tail = ""
    try:
        tail = Path(os.path.join(TMPDIR, "go2rtc.log")).read_text(errors="replace")[-800:]
    except OSError:
        pass
    log("go2rtc did not start. %s" % tail)
    return False


def stop_go2rtc():
    if GO2RTC is None:
        return
    tree = process_tree(GO2RTC.pid)
    try:
        GO2RTC.terminate()
        GO2RTC.wait(timeout=5)
    except Exception:
        try:
            GO2RTC.kill()
        except Exception:
            pass
    for pid in tree:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass


def make_ssl():
    if not ARGS.cert:
        return None
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(ARGS.cert, ARGS.key)
    return ctx


def render_player():
    global PLAYER_HTML
    path = Path(ARGS.web_root) / "player.html"
    html = path.read_text(encoding="utf-8")
    html = html.replace("{{WS_PORT}}", str(ARGS.ws_port))
    html = html.replace("{{WS_SCHEME}}", "wss" if ARGS.cert else "ws")
    html = html.replace("{{VIEW_ONLY}}", "true" if ARGS.view_only else "false")
    html = html.replace("{{TRANSPORT}}", ARGS.transport)
    html = html.replace("{{INSTANCE}}", ARGS.instance)
    html = html.replace("{{WIDTH}}", str(ARGS.width))
    html = html.replace("{{HEIGHT}}", str(ARGS.height))
    PLAYER_HTML = html.encode("utf-8")


async def serve():
    global STOP
    STOP = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, STOP.set)
        except NotImplementedError:
            pass
    ssl_ctx = make_ssl()
    async with websockets.serve(
        ws_handler,
        ARGS.bind,
        ARGS.ws_port,
        ssl=ssl_ctx,
        max_size=1 << 20,
        ping_interval=20,
    ):
        log("websocket channel on %s:%d" % (ARGS.bind, ARGS.ws_port))
        await STOP.wait()
    return 0


def main():
    global ARGS, PASSCODE, TMPDIR, X11, SCREEN_W, SCREEN_H, HTTPD
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", required=True)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--ws-port", type=int, default=8766)
    parser.add_argument("--display", default=":1")
    parser.add_argument("--size", default="1280x720")
    parser.add_argument("--capture-size", default="")
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--encoder", choices=("mediacodec", "x264"), default="x264")
    parser.add_argument("--transport", choices=("webcodecs", "webrtc"), default="webcodecs")
    parser.add_argument("--ffmpeg", default="ffmpeg")
    parser.add_argument("--grab", default="xcbgrab")
    parser.add_argument("--web-root", required=True)
    parser.add_argument("--go2rtc", default="")
    parser.add_argument("--go2rtc-config", default="")
    parser.add_argument("--instance", default="")
    parser.add_argument("--cert", default="")
    parser.add_argument("--key", default="")
    parser.add_argument("--pidfile", default="")
    parser.add_argument("--statefile", default="")
    parser.add_argument("--view-only", action="store_true")
    ARGS = parser.parse_args()
    ARGS.started = int(time.time())
    ARGS.scale = ARGS.size not in ("", "auto")
    if not ARGS.scale:
        ARGS.size = "1280x720"
    try:
        _w, _h = ARGS.size.split("x", 1)
        ARGS.width = max(2, int(_w))
        ARGS.height = max(2, int(_h))
    except ValueError:
        ARGS.width, ARGS.height = 1280, 720
    # h264_mediacodec rejects odd dimensions (crop_bottom must be even).
    ARGS.width -= ARGS.width % 2
    ARGS.height -= ARGS.height % 2
    ARGS.size = "%dx%d" % (ARGS.width, ARGS.height)

    PASSCODE = sys.stdin.readline().strip()
    if not PASSCODE:
        log("no passcode on stdin")
        return 2
    if websockets is None:
        log("python websockets module is missing (pip install websockets)")
        return 2
    if ARGS.transport == "webrtc" and (not ARGS.go2rtc or not ARGS.go2rtc_config):
        log("webrtc transport needs --go2rtc and --go2rtc-config")
        return 2

    TMPDIR = tempfile.mkdtemp(prefix="lfa-web.")
    if ARGS.pidfile:
        Path(ARGS.pidfile).parent.mkdir(parents=True, exist_ok=True)
        Path(ARGS.pidfile).write_text(str(os.getpid()), encoding="utf-8")

    rc = 1
    try:
        render_player()
    except OSError as exc:
        log("player template: %s" % exc)
        shutil.rmtree(TMPDIR, ignore_errors=True)
        return 1

    if xdisplay is not None:
        x11_open()

    try:
        if ARGS.transport == "webrtc" and not start_go2rtc():
            return 1
        ssl_ctx = make_ssl()
        HTTPD = ThreadingHTTPServer((ARGS.bind, ARGS.port), Handler)
        HTTPD.daemon_threads = True
        if ssl_ctx is not None:
            HTTPD.socket = ssl_ctx.wrap_socket(HTTPD.socket, server_side=True)
        thread = threading.Thread(target=HTTPD.serve_forever, daemon=True)
        thread.start()
        state_write()
        log("web server on %s:%d" % (ARGS.bind, ARGS.port))
        rc = asyncio.run(serve())
    finally:
        try:
            if HTTPD is not None:
                HTTPD.shutdown()
                HTTPD.server_close()
        except Exception:
            pass
        stop_go2rtc()
        if ARGS.pidfile:
            try:
                os.unlink(ARGS.pidfile)
            except OSError:
                pass
        if ARGS.statefile:
            try:
                os.unlink(ARGS.statefile)
            except OSError:
                pass
        if TMPDIR:
            shutil.rmtree(TMPDIR, ignore_errors=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
