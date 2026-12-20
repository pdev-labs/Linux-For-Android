#!/usr/bin/env python3
"""Plumbing test for lib/lfa-usb-tty.py (no USB hardware needed).

Runs the real serial bridge against a fake device: a socketpair stands in
for the bulk endpoints, control requests are accepted and ignored, and the
child command writes to the pty and reads the echo back.  This exercises the
pty setup, the fork/inherit hand-off, the relay loop, and the exit path.

Both a CDC ACM report and an FTDI FT232R report are exercised.  The FTDI
device prepends its two-byte modem/line status header to the bulk-IN echo,
so the bridge must strip it before handing bytes to the pty, and its control
requests must use FTDI's vendor requests for 8N1, baud and DTR/RTS.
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
ftdi_status = False


def fake_control(fd, request_type, request, value, index, data=b"", length=None):
    controls.append((request, value, index))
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
        # FTDI prepends a two-byte modem/line status header to every IN
        # record; the bridge must remove it before handing bytes to the pty.
        device.sendall((b"\x01\x60" + data) if ftdi_status else data)
    return len(data), b""


tty.bulk_transfer = fake_bulk

CDC_REPORT = {
    "vid": "303a", "bus": "001", "dev": "002",
    "configurations": [{"interfaces": [
        {"number": 0, "class": "02", "endpoints": []},
        {"number": 1, "class": "0a", "endpoints": [
            {"address": "0x81", "attributes": "0x02"},
            {"address": "0x02", "attributes": "0x02"}]},
    ]}],
}

FTDI_REPORT = {
    "vid": "0403", "pid": "6001", "bus": "001", "dev": "002",
    "configurations": [{"interfaces": [
        {"number": 0, "class": "ff", "endpoints": [
            {"address": "0x81", "attributes": "0x02",
             "max_packet_size": 64},
            {"address": "0x02", "attributes": "0x02",
             "max_packet_size": 64}]}]}],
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


def run_case(tmp: str, name: str, report: dict, ftdi: bool) -> int:
    global ftdi_status, out_attempts
    node = os.path.join(tmp, "ttyUSB0-" + name)
    child = os.path.join(tmp, "child.py")
    if not os.path.exists(child):
        with open(child, "w", encoding="utf-8") as fh:
            fh.write(CHILD)
    result = os.path.join(tmp, "reattach-" + name + ".txt")
    command = [sys.executable, child, node, result, GRANDCHILD]
    controls.clear()
    ftdi_status = ftdi
    out_attempts = 0
    signal.alarm(30)
    rc = tty.serve(3, report, node, 115200, command)
    signal.alarm(0)
    if rc != 0:
        print("plumbing %s: bridge exited %d" % (name, rc), file=sys.stderr)
        return 1
    if ftdi:
        # Ftdi.open sets 8N1 and no flow control; the session baud is sent
        # as the 115200 divisor; DTR set/clear comes from the control pipe
        # and RTS from the grandchild's line report.
        expected = [
            (0x04, 0x0008, 0),
            (0x02, 0x0000, 0),
            (0x03, 0x001A, 0),
            (0x01, 0x0101, 0),
            (0x01, 0x0100, 0),
            (0x01, 0x0202, 0),
        ]
        if controls != expected:
            print("plumbing ftdi: control requests %r != %r" % (
                controls, expected), file=sys.stderr)
            return 1
    else:
        line_states = [value for request, value, _index in controls
                       if request == 0x22]
        # DTR set, DTR clear from the control pipe, then RTS from the
        # grandchild's line-file report.
        if line_states != [1, 0, 2]:
            print("plumbing cdc: line control not forwarded: %r" % (controls,),
                  file=sys.stderr)
            return 1
    with open(result, encoding="utf-8") as fh:
        pty = fh.read().strip()
    if not pty.startswith("/dev/pts/"):
        print("plumbing %s: grandchild had no usable pty path: %r" % (
            name, pty), file=sys.stderr)
        return 1
    return 0


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        if run_case(tmp, "cdc", CDC_REPORT, False) != 0:
            return 1
        if run_case(tmp, "ftdi", FTDI_REPORT, True) != 0:
            return 1
    print("plumbing: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
