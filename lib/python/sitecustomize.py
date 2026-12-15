"""Make the bridged /dev/ttyUSB0 visible to pyserial-based tools.

Python imports `sitecustomize` automatically at start-up, so a serial session
that exports

    PYTHONPATH=/usr/local/lib/lfa-usb/python

is enough for esptool, Lazy-ESP32, PlatformIO, or any other script that
enumerates ports with `serial.tools.list_ports.comports()` to find the device
that `lfa usb tty` bridged. No tool has to know about LFA.

The entry advertises the node and, when the bridge knows it, the real VID:PID.
esptool uses that PID to select its USB-JTAG reset sequence for ESP32-S2/S3/C3
instead of the UART one.

The patch is a no-op when LFA_USB_PORT is unset or pyserial is missing, and it
never hides real ports.
"""

import os
import re

_port = os.environ.get("LFA_USB_PORT", "").strip()
_vidpid = os.environ.get("LFA_USB_VIDPID", "").strip().lower()


def _identity():
    if ":" not in _vidpid:
        return None, None
    vid, pid = _vidpid.split(":", 1)
    try:
        return int(vid, 16), int(pid, 16)
    except ValueError:
        return None, None


def _install() -> None:
    # Android's /dev is read-only, so the bridge cannot always create the
    # node itself; inside the session the preload maps the path to the pty.
    # Trust the session marker rather than requiring a visible node.
    if not _port:
        return
    # A session that outlived its bridge still exports LFA_USB_TTY/PORT but
    # fd 9 is closed; advertising the port then makes pyserial list a device
    # that fails with EBADF. An explicit bridge fd decides: if it is gone,
    # hide the port even when a node happens to exist. Without the fd, a
    # real node is enough, and the session marker covers the guest where
    # Android's read-only /dev has no node at all.
    _fd = os.environ.get("LFA_USB_TTY_FD", "").strip()
    _pty = os.environ.get("LFA_USB_PTY", "").strip()
    if _fd and _fd.isdigit() and os.path.exists("/proc/self/fd/%s" % _fd):
        pass                     # the inherited session descriptor
    elif _pty and os.path.exists(_pty):
        pass                     # a grandchild that dropped fd 9; the
                                 # preload reattaches through the pty path
    elif _fd:
        return                   # names only a dead descriptor: stale shell
    elif not os.path.exists(_port) and not os.environ.get("LFA_USB_TTY"):
        return
    try:
        import serial.tools.list_ports as list_ports
        from serial.tools.list_ports_common import ListPortInfo
    except Exception:                      # pyserial is optional for LFA
        return

    vid, pid = _identity()
    original = list_ports.comports

    def _entry(device: str):
        entry = ListPortInfo(device, skip_link_detection=True)
        entry.device = device
        entry.name = os.path.basename(device)
        entry.description = "LFA USB bridge"
        entry.hwid = "USB VID:PID=%04x:%04x LFA" % (vid or 0, pid or 0)
        entry.vid = vid
        entry.pid = pid
        entry.interface = None
        return entry

    def comports(include_links: bool = False):
        ports = list(original(include_links))
        have = {getattr(port, "device", None) for port in ports}
        # esptool realpath()s a symlinked node before matching it against the
        # port list, so advertise the target as well as the friendly name.
        for device in (_port, os.path.realpath(_port)):
            if device and device not in have:
                ports.append(_entry(device))
                have.add(device)
        return ports

    list_ports.comports = comports
    if hasattr(list_ports, "grep"):
        original_grep = list_ports.grep

        def grep(regexp, include_links: bool = False):
            if regexp and re.search(regexp, _port, re.IGNORECASE):
                for port in comports(include_links):
                    yield port
                return
            for port in original_grep(regexp, include_links):
                yield port

        list_ports.grep = grep


_install()
