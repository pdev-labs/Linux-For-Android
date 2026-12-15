#!/usr/bin/env python3
"""Plumbing test for lib/lfa-usb-tty.py (no USB hardware needed).

Runs the real serial bridge against a fake device: a socketpair stands in
for the bulk endpoints, control requests are accepted and ignored, and the
child command writes to the pty and reads the echo back.  This exercises the
pty setup, the fork/inherit hand-off, the relay loop, and the exit path.
"""

from __future__ import annotations

import importlib.util
import os
import signal
import socket
import sys
import tempfile

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location(
    "lfa_usb_tty", os.path.join(REPO, "lib", "lfa-usb-tty.py"))
tty = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(tty)

device, guest = socket.socketpair()
device.setblocking(False)
guest.setblocking(False)

tty.claim = lambda fd, interface: None
tty.release = lambda fd, interface: None

controls: list = []


def fake_control(fd, request_type, request, value, index, data=b"", length=None):
    controls.append((request, value))
    return b"\x02\x00"


tty.desc.control_transfer = fake_control


out_attempts = 0


def fake_bulk(fd, endpoint, data, timeout=100):
    global out_attempts
    if endpoint & 0x80:
        size = data if isinstance(data, int) else len(data)
        try:
            chunk = guest.recv(size)
        except BlockingIOError:
            raise OSError(110, "timeout") from None
        return len(chunk), chunk
    if data:
        # A real bulk OUT can time out between packets; the relay must keep
        # the unsent remainder instead of dropping the frame.
        out_attempts += 1
        if out_attempts == 1:
            raise OSError(110, "timeout")
        device.sendall(data)
    return len(data), b""


tty.bulk_transfer = fake_bulk

report = {
    "vid": "303a", "bus": "001", "dev": "002",
    "configurations": [{"interfaces": [
        {"number": 0, "class": "02", "endpoints": []},
        {"number": 1, "class": "0a", "endpoints": [
            {"address": "0x81", "attributes": "0x02"},
            {"address": "0x02", "attributes": "0x02"}]},
    ]}],
}


GRANDCHILD = """\
import os, struct, sys
node, result = sys.argv[1], sys.argv[2]
# No fd 9 and no control pipe here: subprocess close_fds() drops exactly what
# a menu that shells out to esptool loses. The pty path is the way back.
with open(node, "wb", buffering=0) as fh:
    fh.write(b".")
with open(os.environ["LFA_USB_LINES"], "ab", buffering=0) as fh:
    fh.write(b"s" + struct.pack("<i", 4))
with open(result, "w", encoding="utf-8") as fh:
    fh.write(os.environ.get("LFA_USB_PTY", "") + chr(10))
"""

CHILD = """\
import os, struct, subprocess, sys
node, result = sys.argv[1], sys.argv[2]
with open(node, "wb", buffering=0) as fh:
    fh.write(b"ping")
with open(node, "rb", buffering=0) as fh:
    data = fh.read(4)
if data != b"ping":
    print("plumbing: echo mismatch %r" % (data,), file=sys.stderr)
    sys.exit(1)
# Report DTR set and clear on the control pipe, exactly as the preload does
# for esptool. Writing to the pty by mistake must fail the assertion below.
ctl = int(os.environ["LFA_USB_TTY_CTL"])
os.write(ctl, b"s" + struct.pack("<i", 2))
os.write(ctl, b"c" + struct.pack("<i", 2))
# A grandchild without the session descriptors must still reach the port and
# report RTS through the line file.
raised = subprocess.run([sys.executable, "-c", sys.argv[3], node, result],
                        close_fds=True)
if raised.returncode != 0:
    sys.exit(raised.returncode)
"""


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        node = os.path.join(tmp, "ttyUSB0")
        child = os.path.join(tmp, "child.py")
        with open(child, "w", encoding="utf-8") as fh:
            fh.write(CHILD)
        result = os.path.join(tmp, "reattach.txt")
        command = [sys.executable, child, node, result, GRANDCHILD]
        signal.alarm(30)
        rc = tty.serve(3, report, node, 115200, command)
        signal.alarm(0)
        if rc != 0:
            print("plumbing: bridge exited %d" % rc, file=sys.stderr)
            return 1
        line_states = [value for request, value in controls if request == 0x22]
        # DTR set, DTR clear from the control pipe, then RTS from the
        # grandchild's line-file report.
        if line_states != [1, 0, 2]:
            print("plumbing: line control not forwarded: %r" % (controls,),
                  file=sys.stderr)
            return 1
        with open(result, encoding="utf-8") as fh:
            pty = fh.read().strip()
        if not pty.startswith("/dev/pts/"):
            print("plumbing: grandchild had no usable pty path: %r" % (pty,),
                  file=sys.stderr)
            return 1
    print("plumbing: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
