#!/usr/bin/env python3
"""USB serial bridge for Linux-for-Android guests.

Android gives Termux a usbfs file descriptor, not a tty.  This script claims
the bulk endpoints behind that descriptor and exposes them as a pty, so
ordinary Linux serial tools (esptool, avrdude, minicom, picocom, pyserial)
see a normal /dev/ttyUSB0.  Together with the session preload
(liblfa-usb-node.so) the pty is inherited by the guest shell as a descriptor
and mapped onto the node path, which works even where a proot guest has no
devpts of its own.

Supported bridges:
  CDC ACM   (class 0x02/0x0a: ESP32-S2/S3/C3 native USB bootloader)
  CP210x    (0x10c4: ESP32 DevKit, many boards)
  FTDI      (0x0403:6001 FT232R, 0x0403:6015 FT231X)
  CH340     (0x1a86:7523: cheap ESP32/Arduino boards)

FTDI single-channel bridges need their two-byte bulk-IN status prefix
stripped; the bridge removes it before forwarding data to the pty.

Baud changes made by the client (termios on the pty) are forwarded to the
real chip, and DTR/RTS changes are forwarded through the session preload so
esptool's automatic reset sequence works.

Usage:
    lfa-usb-tty.py [--fd N] [--node /dev/ttyUSB0] [--baud 115200]
                   [--command CMD] [-- ARGS...]
    lfa-usb-tty.py --selftest
"""

from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import importlib.util
import os
import pty
import select
import struct
import sys
import termios
import threading
import time
import tty
from typing import Any, Dict, List, Optional, Tuple

HERE = os.path.dirname(os.path.abspath(__file__))


def _load_desc() -> Any:
    for candidate in (os.path.join(HERE, "usb-desc.py"),
                      os.path.join(HERE, "lfa-usb-desc.py"),
                      "/usr/local/libexec/lfa-usb-desc.py"):
        if os.path.exists(candidate):
            path = candidate
            break
    else:
        raise RuntimeError("usb-desc.py is not installed next to lfa-usb-tty.py")
    spec = importlib.util.spec_from_file_location("lfa_usb_desc", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


desc = _load_desc()

TIOCM_DTR = 0x002
TIOCM_RTS = 0x004


class BulkTransfer(ctypes.Structure):
    _fields_ = [
        ("ep", ctypes.c_uint),
        ("len", ctypes.c_uint),
        ("timeout", ctypes.c_uint),
        ("data", ctypes.c_void_p),
    ]


def _ioc(direction: int, kind: int, nr: int, size: int) -> int:
    return (direction << 30) | (size << 16) | (kind << 8) | nr


USBDEVFS_BULK = _ioc(3, ord("U"), 2, ctypes.sizeof(BulkTransfer))


class BulkUrb(ctypes.Structure):
    """struct usbdevfs_urb (bulk transfer fields only)."""

    _fields_ = [
        ("type", ctypes.c_ubyte),
        ("endpoint", ctypes.c_ubyte),
        ("status", ctypes.c_int),
        ("flags", ctypes.c_uint),
        ("buffer", ctypes.c_void_p),
        ("buffer_length", ctypes.c_int),
        ("actual_length", ctypes.c_int),
        ("start_frame", ctypes.c_int),
        ("number_of_packets", ctypes.c_int),
        ("error_count", ctypes.c_int),
        ("signr", ctypes.c_uint),
        ("usercontext", ctypes.c_void_p),
    ]


USBDEVFS_URB_TYPE_BULK = 3
USBDEVFS_SUBMITURB = _ioc(2, ord("U"), 10, ctypes.sizeof(BulkUrb))
USBDEVFS_REAPURB = _ioc(1, ord("U"), 12, ctypes.sizeof(ctypes.c_void_p))

_LIBC = ctypes.CDLL(None, use_errno=True)
_LIBC.ioctl.argtypes = [ctypes.c_int, ctypes.c_ulong, ctypes.c_void_p]
_LIBC.ioctl.restype = ctypes.c_int


def ioctl_addr(fd: int, request: int, address: int) -> int:
    """Call ioctl with an explicit buffer address.

    fcntl.ioctl makes a temporary copy of a ctypes buffer, and the kernel
    remembers the SUBMITURB address until the URB is reaped: the completion
    was written to the freed copy and our own URB stayed untouched. A raw
    ioctl keeps the address the kernel stores.
    """
    result = _LIBC.ioctl(fd, request, ctypes.c_void_p(address))
    if result < 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    return result


USBDEVFS_CLAIMINTERFACE = _ioc(2, ord("U"), 15, 4)
USBDEVFS_RELEASEINTERFACE = _ioc(2, ord("U"), 16, 4)
USBDEVFS_CLEAR_HALT = _ioc(2, ord("U"), 21, 4)
USBDEVFS_DISCONNECT = _ioc(0, ord("U"), 22, 0)
USBDEVFS_CONNECT = _ioc(0, ord("U"), 23, 0)

# Linux detaches a kernel driver and claims the interface in one request.
# The flags mirror libusb: except the named driver, which is usbfs there.
DISCONNECT_CLAIM_IF_DRIVER = 1
DISCONNECT_CLAIM_EXCEPT_DRIVER = 2


class DisconnectClaim(ctypes.Structure):
    _fields_ = [
        ("interface", ctypes.c_uint),
        ("flags", ctypes.c_uint),
        ("driver", ctypes.c_char * 256),
    ]


USBDEVFS_DISCONNECT_CLAIM = _ioc(3, ord("U"), 27,
                                 ctypes.sizeof(DisconnectClaim))


class DriverIoctl(ctypes.Structure):
    """struct usbdevfs_ioctl: run a driver request against one interface."""

    _fields_ = [
        ("ifno", ctypes.c_int),
        ("ioctl_code", ctypes.c_uint),
        ("data", ctypes.c_void_p),
    ]


USBDEVFS_IOCTL = _ioc(3, ord("U"), 18, ctypes.sizeof(DriverIoctl))


class BridgeError(Exception):
    """The device cannot be used as a serial port."""


# ---------------------------------------------------------------------------
# Chip-specific control requests
# ---------------------------------------------------------------------------


def control(fd: int, request_type: int, request: int, value: int,
            index: int, data: bytes = b"", length: Optional[int] = None) -> None:
    length = len(data) if length is None else length
    desc.control_transfer(fd, request_type, request, value, index,
                          length if data else 0)


class CdcAcm:
    name = "cdc-acm"

    def __init__(self, fd: int, interface: int) -> None:
        self.fd = fd
        self.interface = interface
        self.baud = 0
        self.dtr = False
        self.rts = False

    def open(self) -> None:
        # Do not assert DTR/RTS here. Some boards wire RTS straight to EN,
        # so raising it at open holds the chip in reset for the whole
        # session and esptool never receives the sync reply. The client
        # (esptool, pyserial) sets the lines it needs for reset.
        self.set_baud(115200)

    def set_baud(self, baud: int) -> None:
        if baud == self.baud:
            return
        payload = struct.pack("<IBBB", baud, 0, 0, 8)
        try:
            control(self.fd, 0x21, 0x20, 0, self.interface, payload)
        except Exception as exc:                     # pragma: no cover
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: SET_LINE_CODING: %s" % exc,
                      file=sys.stderr, flush=True)
        self.baud = baud

    def set_lines(self, set_bits: int, clear_bits: int) -> None:
        if set_bits & TIOCM_DTR:
            self.dtr = True
        if set_bits & TIOCM_RTS:
            self.rts = True
        if clear_bits & TIOCM_DTR:
            self.dtr = False
        if clear_bits & TIOCM_RTS:
            self.rts = False
        value = (1 if self.dtr else 0) | (2 if self.rts else 0)
        try:
            control(self.fd, 0x21, 0x22, value, self.interface)
        except Exception as exc:                     # pragma: no cover
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: SET_CONTROL_LINE_STATE %d: %s" % (
                    value, exc), file=sys.stderr, flush=True)


class Cp210x:
    name = "cp210x"

    def __init__(self, fd: int, interface: int) -> None:
        self.fd = fd
        self.interface = interface
        self.baud = 0
        self.dtr = False
        self.rts = False

    def open(self) -> None:
        control(self.fd, 0x41, 0x00, 1, self.interface)          # IFC_ENABLE
        self.set_baud(115200)
        self.set_lines(TIOCM_DTR | TIOCM_RTS, 0)

    def set_baud(self, baud: int) -> None:
        if baud == self.baud:
            return
        control(self.fd, 0x41, 0x1E, 0, self.interface,
                struct.pack("<I", baud))                          # SET_BAUDRATE
        control(self.fd, 0x41, 0x03, 0x0800, self.interface)        # 8N1
        self.baud = baud

    def set_lines(self, set_bits: int, clear_bits: int) -> None:
        if set_bits & TIOCM_DTR:
            self.dtr = True
        if set_bits & TIOCM_RTS:
            self.rts = True
        if clear_bits & TIOCM_DTR:
            self.dtr = False
        if clear_bits & TIOCM_RTS:
            self.rts = False
        value = 0x100 | 0x200  # WRITE_DTR | WRITE_RTS
        if self.dtr:
            value |= 0x01
        if self.rts:
            value |= 0x02
        control(self.fd, 0x41, 0x07, value, self.interface)         # SET_MHS


class Ftdi:
    """FTDI FT232R/FT231X single-channel USB-UART bridge.

    Control requests are FTDI vendor requests (bmRequestType 0x40).  A
    bulk-IN packet starts with two status bytes (modem, line) that must be
    removed before the bytes are handed to the pty; status stripping is
    handled for each bulk-IN completion in BulkIn or serve()'s fallback.
    """

    name = "ftdi"
    CLKRATE = 48000000
    DIVFRAC = (0, 3, 2, 4, 1, 5, 6, 7)

    def __init__(self, fd: int, interface: int) -> None:
        self.fd = fd
        self.interface = interface
        self.baud = 0
        self.dtr = False
        self.rts = False

    def open(self) -> None:
        # SIO_SET_DATA: 8N1, SIO_SET_FLOW_CTRL: none. Leave the latency
        # timer at its default (16 ms) to avoid unnecessary status-only IN
        # traffic. Do not send SIO_RESET at open: it clears DTR/RTS and can
        # pulse the board's auto-reset circuit.
        control(self.fd, 0x40, 0x04, 0x0008, 0)          # SET_DATA 8N1
        control(self.fd, 0x40, 0x02, 0x0000, 0)          # SET_FLOW_CTRL none

    @staticmethod
    def divisor(baud: int) -> int:
        """FT232R divisor with fraction bits, as Linux ftdi_sio encodes it."""
        if baud <= 0:
            raise BridgeError("ftdi: unsupported baud %r" % baud)
        # DIV_ROUND_CLOSEST(48000000, 2 * baud)
        divisor3 = (Ftdi.CLKRATE + baud) // (2 * baud)
        value = divisor3 >> 3
        value |= Ftdi.DIVFRAC[divisor3 & 7] << 14
        if value == 1:
            value = 0
        elif value == 0x4001:
            value = 1
        return value

    def set_baud(self, baud: int) -> None:
        if baud <= 0 or baud == self.baud:
            return
        value = self.divisor(baud)
        control(self.fd, 0x40, 0x03, value & 0xFFFF, (value >> 16) & 0xFFFF)
        self.baud = baud

    def set_lines(self, set_bits: int, clear_bits: int) -> None:
        if set_bits & TIOCM_DTR:
            self.dtr = True
            control(self.fd, 0x40, 0x01, 0x0101, 0)      # DTR high
        if clear_bits & TIOCM_DTR:
            self.dtr = False
            control(self.fd, 0x40, 0x01, 0x0100, 0)      # DTR low
        if set_bits & TIOCM_RTS:
            self.rts = True
            control(self.fd, 0x40, 0x01, 0x0202, 0)      # RTS high
        if clear_bits & TIOCM_RTS:
            self.rts = False
            control(self.fd, 0x40, 0x01, 0x0200, 0)      # RTS low


class Ch340:
    name = "ch340"
    CLKRATE = 48000000

    def __init__(self, fd: int, interface: int) -> None:
        self.fd = fd
        self.interface = interface
        self.baud = 0
        self.version = 0x30
        self.dtr = False
        self.rts = False

    def _out(self, request: int, value: int, index: int) -> None:
        control(self.fd, 0x40, request, value, index)

    def open(self) -> None:
        try:
            data = desc.control_transfer(self.fd, 0xC0, 0x5F, 0, 0, 2)
            if len(data) >= 1:
                self.version = data[0]
        except desc.UsbError:
            pass
        self._out(0xA1, 0, 0)                                      # SERIAL_INIT
        self.set_baud(115200)

    def divisor(self, baud: int) -> int:
        baud = max(50, min(baud, self.CLKRATE // 2))
        fact = 1
        ps = 3
        for candidate in (3, 2, 1, 0):
            if baud > self.CLKRATE // ((1 << (12 - 3 * candidate - 1)) * 512):
                ps = candidate
                break
        else:
            ps = 0
        clk_div = 1 << (12 - 3 * ps - fact)
        div = self.CLKRATE // (clk_div * baud)
        if div < 9 or div > 255:
            div //= 2
            clk_div *= 2
            fact = 0
        div = max(2, min(255, div))
        if div < 255:
            first = 16 * self.CLKRATE // (clk_div * div) - 16 * baud
            second = 16 * baud - 16 * self.CLKRATE // (clk_div * (div + 1))
            if first >= second:
                div += 1
        if fact == 1 and div % 2 == 0:
            div //= 2
            fact = 0
        return ((0x100 - div) << 8) | (fact << 2) | ps

    def set_baud(self, baud: int) -> None:
        if baud == self.baud:
            return
        value = self.divisor(baud)
        if self.version > 0x27:
            value |= 0x80
        self._out(0x9A, 0x1312, value)                             # divisor
        if self.version >= 0x30:
            self._out(0x9A, 0x2518, 0xC3)                          # 8N1
        self.baud = baud

    def set_lines(self, set_bits: int, clear_bits: int) -> None:
        if set_bits & TIOCM_DTR:
            self.dtr = True
        if set_bits & TIOCM_RTS:
            self.rts = True
        if clear_bits & TIOCM_DTR:
            self.dtr = False
        if clear_bits & TIOCM_RTS:
            self.rts = False
        mcr = 0
        if self.dtr:
            mcr |= 1 << 5
        if self.rts:
            mcr |= 1 << 6
        self._out(0xA4, (~mcr) & 0xFFFF, 0)                        # MODEM_CTRL


def enter_download(bridge: Any) -> None:
    """Pulse EN low with IO0 low so the ROM loader waits for a sync.

    The mapping is the same for the USB-JTAG peripheral and for a devkit's
    auto-reset transistors: RTS drives EN, DTR drives IO0, both active low
    at the pin and active high in the control request.
    """
    bridge.set_lines(0, TIOCM_DTR | TIOCM_RTS)      # idle: EN high, IO0 high
    time.sleep(0.1)
    bridge.set_lines(TIOCM_RTS, 0)                  # EN low: chip in reset
    time.sleep(0.1)
    bridge.set_lines(TIOCM_DTR, TIOCM_RTS)          # IO0 low, EN high: download
    time.sleep(0.15)


def reset_chip(bridge: Any) -> None:
    """Reset the chip with IO0 high so it boots the installed app."""
    bridge.set_lines(0, TIOCM_DTR | TIOCM_RTS)
    time.sleep(0.1)
    bridge.set_lines(TIOCM_RTS, 0)
    time.sleep(0.1)
    bridge.set_lines(0, TIOCM_RTS)                  # EN high, IO0 high: run
    time.sleep(0.15)


class Ch343:
    """CH343/CH9102 in CDC guise.

    The interface descriptor says CDC ACM, so a standard SET_CONTROL_LINE_STATE
    is accepted but never reaches the DTR/RTS pins, and the board never
    resets. Line state has to use WCH's vendor MODEM_CTRL request (0xA4),
    which is what the Linux ch34x drivers use.
    """

    name = "ch343"

    def __init__(self, fd: int, interface: int) -> None:
        self.fd = fd
        self.interface = interface
        self.baud = 0
        self.dtr = False
        self.rts = False

    def open(self) -> None:
        self.set_baud(115200)

    @staticmethod
    def divisor(baud: int) -> Tuple[int, int]:
        """Return (dvs, fct) exactly as WCH's ch343_get() computes them."""
        if baud in (6000000, 4000000, 2400000, 921600, 307200, 256000):
            b, c = 7, 12000000
        elif baud > 6000000 // 255:
            b, c = 3, 6000000
        elif baud > 750000 // 255:
            b, c = 2, 750000
        elif baud > 93750 // 255:
            b, c = 1, 93750
        else:
            b, c = 0, 11719
        a = c // baud
        if a <= 0 or a >= 0xFF:
            raise BridgeError("ch343: unsupported baud %d" % baud)
        if (c // a - baud) > (baud - c // (a + 1)):
            a += 1
        return b, (256 - a) & 0xFF

    def set_baud(self, baud: int) -> None:
        if baud == self.baud:
            return
        try:
            dvs, fct = self.divisor(baud)
            # CMD_C1: wValue = line control (8N1, RX/TX enabled),
            # wIndex = prescaler | divider. Without the enable bits the
            # UART stays silent even though every request is ACKed.
            value = 0x8C | (0xC3 << 8)          # L_R_CT|L_R_CL|L_R_T, E_R|E_T|C8
            index = (dvs & 0xFF) | (fct << 8)
            control(self.fd, 0x40, 0xA1, value, index)
        except Exception as exc:                     # pragma: no cover
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: ch343 LINE_CODING: %s" % exc,
                      file=sys.stderr, flush=True)
        self.baud = baud

    def set_lines(self, set_bits: int, clear_bits: int) -> None:
        if set_bits & TIOCM_DTR:
            self.dtr = True
        if set_bits & TIOCM_RTS:
            self.rts = True
        if clear_bits & TIOCM_DTR:
            self.dtr = False
        if clear_bits & TIOCM_RTS:
            self.rts = False
        # CH343's MODEM_CTRL uses its own mask: bit 5 = DTR, bit 6 = RTS
        # (ch343.h CH343_CTO_D/CH343_CTO_R), and the value is inverted.
        # This is not the CH341 TIOCM layout.
        mcr = 0
        if self.dtr:
            mcr |= 0x20
        if self.rts:
            mcr |= 0x40
        if os.environ.get("LFA_USB_CH343_CDC"):
            # Some 55d3 units answer plain CDC line control (what cdc_acm
            # sends on a laptop) and ignore the vendor request.
            value = (1 if self.dtr else 0) | (2 if self.rts else 0)
            try:
                control(self.fd, 0x21, 0x22, value, self.interface)
            except Exception as exc:                 # pragma: no cover
                if os.environ.get("LFA_USB_DEBUG"):
                    print("lfa-usb-tty: ch343 SET_CONTROL_LINE_STATE: %s"
                          % exc, file=sys.stderr, flush=True)
        try:
            control(self.fd, 0x40, 0xA4, (~mcr) & 0xFFFF, 0)
        except Exception as exc:                     # pragma: no cover
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: ch343 MODEM_CTRL: %s" % exc,
                      file=sys.stderr, flush=True)


CH343_PIDS = ("55d3", "55d4")


def pick_bridge(result: Dict[str, Any]) -> Tuple[str, int, Optional[Any]]:
    """Return (kind, interface, bridge) for a descriptor report."""
    vid = str(result.get("vid", "")).lower()
    pid = str(result.get("pid", "")).lower()
    if vid == "1a86" and pid in CH343_PIDS:
        if os.environ.get("LFA_USB_FORCE_CDC"):
            return "cdc-acm", 0, None
        return "ch343", 0, None
    for config in result.get("configurations", []):
        for iface in config.get("interfaces", []):
            if iface.get("class") == "02":
                return "cdc-acm", int(iface.get("number", 0)), None
    for config in result.get("configurations", []):
        for iface in config.get("interfaces", []):
            endpoints = iface.get("endpoints", [])
            bulk = [ep for ep in endpoints
                    if int(str(ep.get("attributes", "0x0")), 0) & 3 == 2]
            if vid == "0403" and len(bulk) >= 2:
                return "ftdi", int(iface.get("number", 0)), None
            if vid == "10c4" and len(bulk) >= 2:
                return "cp210x", int(iface.get("number", 0)), None
            if vid == "1a86" and len(bulk) >= 2:
                return "ch340", int(iface.get("number", 0)), None
    return "generic", 0, None


def find_endpoints(result: Dict[str, Any], interface: int,
                   cdc: bool) -> Tuple[int, int, int]:
    """Return (bulk_in, bulk_out, data_interface) endpoint addresses."""
    wanted = interface
    candidates: List[Dict[str, Any]] = []
    for config in result.get("configurations", []):
        for iface in config.get("interfaces", []):
            if cdc:
                if iface.get("class") == "0a":
                    candidates.append(iface)
            elif int(iface.get("number", -1)) == wanted:
                candidates.append(iface)
    for iface in candidates:
        ep_in = ep_out = 0
        for ep in iface.get("endpoints", []):
            attributes = int(str(ep.get("attributes", "0x0")), 0) & 3
            if attributes != 2:
                continue
            address = int(str(ep.get("address", "0x0")), 0)
            if address & 0x80 and not ep_in:
                ep_in = address
            elif not (address & 0x80) and not ep_out:
                ep_out = address
        if ep_in and ep_out:
            return ep_in, ep_out, int(iface.get("number", 0))
    raise BridgeError("no bulk IN/OUT endpoint pair on this device")


def find_endpoint_max_packet(result: Dict[str, Any], interface: int,
                             address: int, cdc: bool) -> int:
    """Return the IN endpoint's wMaxPacketSize, with a conservative default."""
    for config in result.get("configurations", []):
        for iface in config.get("interfaces", []):
            if cdc:
                if iface.get("class") != "0a":
                    continue
            elif int(iface.get("number", -1)) != interface:
                continue
            for ep in iface.get("endpoints", []):
                try:
                    if int(str(ep.get("address", "0x0")), 0) != address:
                        continue
                    packet = int(str(ep.get("max_packet_size", 0)), 0)
                except (TypeError, ValueError):
                    continue
                if packet > 0:
                    return packet & 0x7FF
    return 64


def strip_ftdi_status(data: bytes, max_packet: int) -> bytes:
    """Strip FTDI's two-byte status prefix from each bulk-IN record.

    A single URB completion can contain several max-packet-size records,
    each with its own [modem_status, line_status] prefix, followed by a
    short record.  Status-only records contribute no payload bytes.
    """
    if max_packet <= 2 or not data:
        return b""
    out = bytearray()
    offset = 0
    total = len(data)
    while offset < total:
        remaining = total - offset
        if remaining >= max_packet:
            out.extend(data[offset + 2:offset + max_packet])
            offset += max_packet
        elif remaining >= 2:
            out.extend(data[offset + 2:offset + remaining])
            break
        else:
            break
    return bytes(out)


def bulk_transfer(fd: int, endpoint: int, data: Any, timeout: int = 100) -> Tuple[int, bytes]:
    """Transfer bytes, or read up to `data` bytes when it is an int."""
    if isinstance(data, int):
        payload = b""
        length = data
    else:
        payload = data
        length = len(data)
    buffer = ctypes.create_string_buffer(max(length, 1))
    if payload:
        ctypes.memmove(buffer, payload, length)
    transfer = BulkTransfer(endpoint, length, timeout,
                            ctypes.cast(buffer, ctypes.c_void_p))
    count = fcntl.ioctl(fd, USBDEVFS_BULK, transfer)
    return int(count), bytes(buffer.raw[:max(count, 0)])


class BulkIn:
    """A bulk IN URB that stays submitted for the whole session.

    The synchronous USBDEVFS_BULK ioctl cancels its transfer when the
    timeout expires and discards whatever it had collected: reading 4 KB
    with a 20 ms timeout lost ~920 bytes per timeout at 460800, so the
    esptool stub's 4096-byte flash frame arrived as a 322-byte tail and
    esptool reported "Invalid head of packet". An async URB has no timeout.
    It completes on a short packet or a full buffer and is resubmitted at
    once, so the endpoint is always being drained at whatever rate the
    chip sends.
    """

    QUEUE_LIMIT = 131072

    def __init__(self, fd: int, endpoint: int, size: int = 4096,
                 ftdi_max_packet: int = 0) -> None:
        self.fd = fd
        self.endpoint = endpoint
        self.size = size
        # FTDI chips prefix every bulk-IN record with two status bytes.
        # Strip and drop status-only records here, before waking the relay
        # loop, so a burst of idle status records cannot delay real data.
        self.ftdi_max_packet = ftdi_max_packet
        self.buffer = ctypes.create_string_buffer(size)
        # The kernel writes the completion back into this exact address
        # after REAPURB, so keep the URB in a plain byte buffer and submit
        # it through ioctl_addr().
        self.urb_buf = ctypes.create_string_buffer(ctypes.sizeof(BulkUrb))
        self.urb = BulkUrb.from_buffer(self.urb_buf)
        self.lock = threading.Lock()
        self.chunks: List[bytes] = []
        self.queued = 0
        self.failed = False
        self.notify_r, self.notify_w = os.pipe()
        os.set_blocking(self.notify_r, False)
        os.set_blocking(self.notify_w, False)
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> bool:
        """Submit the first URB; False when the fd is not usbfs."""
        self.last_error: Optional[OSError] = None
        if not self._submit():
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: bulk-in submit failed: %s" % (
                    self.last_error,), file=sys.stderr, flush=True)
            os.close(self.notify_r)
            os.close(self.notify_w)
            return False
        self.thread.start()
        return True

    def _submit(self) -> bool:
        ctypes.memset(self.urb_buf, 0, ctypes.sizeof(BulkUrb))
        self.urb.type = USBDEVFS_URB_TYPE_BULK
        self.urb.endpoint = self.endpoint
        self.urb.buffer = ctypes.cast(self.buffer, ctypes.c_void_p)
        self.urb.buffer_length = self.size
        try:
            ioctl_addr(self.fd, USBDEVFS_SUBMITURB,
                       ctypes.addressof(self.urb_buf))
        except OSError as exc:
            self.last_error = exc
            return False
        return True

    def take(self) -> List[bytes]:
        with self.lock:
            chunks = self.chunks
            self.chunks = []
            self.queued = 0
        return chunks

    def _run(self) -> None:                                  # pragma: no cover
        while True:
            if self.queued > self.QUEUE_LIMIT:
                time.sleep(0.005)
                continue
            while True:
                ptr = ctypes.create_string_buffer(
                    ctypes.sizeof(ctypes.c_void_p))
                try:
                    ioctl_addr(self.fd, USBDEVFS_REAPURB,
                               ctypes.addressof(ptr))
                except InterruptedError:
                    continue
                except OSError as exc:
                    self.failed = True
                    if os.environ.get("LFA_USB_DEBUG"):
                        print("lfa-usb-tty: bulk-in reap failed: %s" % exc,
                              file=sys.stderr, flush=True)
                    return
                break
            status = self.urb.status
            if status == 0:
                if self.urb.actual_length > 0:
                    data = bytes(self.buffer.raw[:self.urb.actual_length])
                    if self.ftdi_max_packet:
                        data = strip_ftdi_status(data,
                                                 self.ftdi_max_packet)
                    if data:
                        if os.environ.get("LFA_USB_DEBUG"):
                            print("lfa-usb-tty: bulk-in %d %s" % (
                                len(data), data[:24].hex()),
                                file=sys.stderr, flush=True)
                        with self.lock:
                            self.chunks.append(data)
                            self.queued += len(data)
                        try:
                            os.write(self.notify_w, b"x")
                        except OSError:
                            pass
            elif status in (-errno.ENODEV, -errno.ESHUTDOWN):
                self.failed = True
                return
            else:
                if os.environ.get("LFA_USB_DEBUG"):
                    print("lfa-usb-tty: bulk-in urb status %d" % status,
                          file=sys.stderr, flush=True)
                if status == -errno.EPIPE:
                    clear_halt(self.fd, self.endpoint)
                time.sleep(0.001)
            if not self._submit():
                self.failed = True
                return


def clear_halt(fd: int, endpoint: int) -> bool:
    try:
        fcntl.ioctl(fd, USBDEVFS_CLEAR_HALT, struct.pack("I", endpoint))
        return True
    except OSError:
        return False


def _disconnect_claim(fd: int, interface: int) -> bool:
    """Detach the kernel driver and claim the interface in one step."""
    request = DisconnectClaim(interface, DISCONNECT_CLAIM_EXCEPT_DRIVER,
                              b"usbfs")
    try:
        fcntl.ioctl(fd, USBDEVFS_DISCONNECT_CLAIM, request)
    except OSError:
        return False
    return True


def _driver_ioctl(fd: int, interface: int, code: int) -> bool:
    """Run a usbfs request that talks to one interface's driver."""
    request = DriverIoctl(interface, code, None)
    try:
        fcntl.ioctl(fd, USBDEVFS_IOCTL, request)
    except OSError:
        return False
    return True


def claim(fd: int, interface: int) -> bool:
    """Claim an interface, detaching a kernel driver when allowed.

    Returns True when a kernel driver had to be detached.  Android binds
    cdc_acm to CDC serial devices, so the plain claim returns EBUSY; a
    usbfs request can take the interface away from that driver without
    root, which is what USB Host API apps do.
    """
    try:
        fcntl.ioctl(fd, USBDEVFS_CLAIMINTERFACE, struct.pack("I", interface))
        return False
    except OSError as exc:
        if exc.errno != errno.EBUSY:
            raise BridgeError(
                "cannot claim interface %d: %s" % (interface, exc)) from exc

    # Android's USB Host API force-claims with USBDEVFS_DISCONNECT wrapped in
    # USBDEVFS_IOCTL, then claims the interface. The bare DISCONNECT code is
    # not a usbfs request of its own (it answers ENOTTY when sent directly).
    if _driver_ioctl(fd, interface, USBDEVFS_DISCONNECT):
        try:
            fcntl.ioctl(fd, USBDEVFS_CLAIMINTERFACE,
                        struct.pack("I", interface))
        except OSError as exc:
            raise BridgeError(
                "interface %d was detached from its driver but could not be "
                "claimed: %s" % (interface, exc)) from exc
        print("lfa-usb-tty: detached the kernel driver from interface %d"
              % interface, file=sys.stderr)
        return True

    # Newer kernels also offer an atomic detach-and-claim request.
    if _disconnect_claim(fd, interface):
        print("lfa-usb-tty: detached the kernel driver from interface %d"
              % interface, file=sys.stderr)
        return True

    raise BridgeError(
        "interface %d is held by a kernel driver and could not be detached; "
        "root or a CH340/CP210x/FTDI adapter is required" % interface)


def release(fd: int, interface: int) -> None:
    try:
        fcntl.ioctl(fd, USBDEVFS_RELEASEINTERFACE, struct.pack("I", interface))
    except OSError:
        pass


def reattach(fd: int, interface: int) -> None:
    """Ask the kernel to bind a driver again after a forced claim."""
    _driver_ioctl(fd, interface, USBDEVFS_CONNECT)


def termios_bauds() -> Dict[int, int]:
    table: Dict[int, int] = {}
    for name in dir(termios):
        if name.startswith("B") and name[1:].isdigit():
            table[getattr(termios, name)] = int(name[1:])
    return table


BAUDS = termios_bauds()


def read_baud(fd: int) -> int:
    try:
        attrs = termios.tcgetattr(fd)
    except termios.error:
        return 0
    speed = attrs[5] or attrs[4]
    return BAUDS.get(speed, 0)


def make_pty() -> Tuple[int, int]:
    master, slave = pty.openpty()
    try:
        tty.setraw(slave, termios.TCSANOW)
    except termios.error:
        pass
    mode = termios.tcgetattr(slave)
    mode[0] = 0
    mode[1] = 0
    mode[3] = 0
    mode[4] = termios.B115200
    mode[5] = termios.B115200
    try:
        termios.tcsetattr(slave, termios.TCSANOW, mode)
    except termios.error:
        pass
    try:
        os.chmod(os.ttyname(slave), 0o666)
    except OSError:
        pass
    os.set_blocking(master, False)
    return master, slave


def run_dir() -> str:
    """Directory the bridge and every session process can both write.

    A descendant that drops the session descriptors (Python's subprocess
    closes every fd above 2, so Lazy-ESP32's shell-out loses the pty) reaches
    the port again through the files published here.
    """
    for candidate in (os.environ.get("LFA_USB_RUN_DIR"),
                      "/usr/local/lib/lfa-usb/run", "/tmp/lfa-usb"):
        if not candidate:
            continue
        try:
            os.makedirs(candidate, mode=0o1777, exist_ok=True)
            if os.access(candidate, os.W_OK):
                return candidate
        except OSError:
            continue
    return ""


def serve(fd: int, result: Dict[str, Any], node: str, baud: int,
          command: List[str], action: str = "none") -> int:
    kind, interface, _ = pick_bridge(result)
    ep_in, ep_out, data_interface = find_endpoints(
        result, interface, kind in ("cdc-acm", "ch343"))
    if os.environ.get("LFA_USB_DEBUG"):
        _if = []
        for _cfg in result.get("configurations", []):
            for _i in _cfg.get("interfaces", []):
                _if.append("%s(%s)" % (_i.get("number"), _i.get("class")))
        print("lfa-usb-tty: descriptor %s:%s kind=%s ctl=%s data=%s "
              "ep=%02x/%02x ifaces=%s" % (
                  result.get("vid"), result.get("pid"), kind, interface,
                  data_interface, ep_in, ep_out, " ".join(_if)),
              file=sys.stderr, flush=True)

    if kind == "cdc-acm":
        bridge: Any = CdcAcm(fd, interface)
    elif kind == "ch343":
        bridge = Ch343(fd, interface)
    elif kind == "cp210x":
        bridge = Cp210x(fd, interface)
    elif kind == "ftdi":
        bridge = Ftdi(fd, interface)
    elif kind == "ch340":
        bridge = Ch340(fd, interface)
    else:
        bridge = None

    # CDC ACM sends class requests to the communication interface and moves
    # data on the data interface; usbfs needs both claimed.
    claim_ifaces = [interface]
    if data_interface != interface:
        claim_ifaces.append(data_interface)
    claimed: List[int] = []
    detached: List[int] = []
    for _if in claim_ifaces:
        if claim(fd, _if):
            detached.append(_if)
        claimed.append(_if)
    try:
        if bridge is not None:
            bridge.open()
            bridge.set_baud(baud)
        else:
            print("lfa-usb-tty: unknown bridge chip; raw 8N1 pipe only",
                  file=sys.stderr)

        if action in ("boot", "reset"):
            if bridge is None:
                print("lfa-usb-tty: unknown bridge chip; cannot reset",
                      file=sys.stderr)
                return 5
            if action == "boot":
                enter_download(bridge)
            else:
                reset_chip(bridge)
            print("lfa-usb-tty: %s sequence sent (%s)" % (action, kind),
                  file=sys.stderr, flush=True)
            for _if in claimed:
                release(fd, _if)
            for _if in detached:
                reattach(fd, _if)
            claimed = []
            detached = []
            return 0

        master, slave = make_pty()
        node_created = False
        lines_path = ""
        lines_fd = -1
        try:
            if not os.path.lexists(node):
                os.symlink(os.ttyname(slave), node)
                node_created = True
        except OSError:
            pass

        ctl_r, ctl_w = os.pipe()
        os.set_inheritable(ctl_w, True)
        os.set_inheritable(slave, True)

        # Published session facts. The descriptors above die with the first
        # close_fds() exec; these paths do not, so a grandchild can open the
        # pty itself and report DTR/RTS by appending to the line file.
        try:
            pty_name = os.ttyname(slave)
        except OSError:
            pty_name = ""
        _run = run_dir()
        lines_path = os.path.join(_run, "lines-%d" % os.getpid()) if _run else ""
        if lines_path:
            try:
                os.unlink(lines_path)
            except OSError:
                pass
            try:
                os.mkfifo(lines_path, 0o666)
            except OSError:
                pass
            # A FIFO wakes select() at once; a regular file would leave the
            # bridge polling and esptool already talking at the new rate.
            try:
                lines_fd = os.open(lines_path, os.O_RDWR | os.O_NONBLOCK
                                   | os.O_CLOEXEC)
            except OSError:
                lines_fd = -1

        child = os.fork()
        if child == 0:                                       # pragma: no cover
            try:
                os.close(master)
                os.close(ctl_r)
                # The control pipe can land on fd 9, and the pty is moved
                # onto fd 9 right after. Move the write end somewhere the
                # tty hand-off never touches, or every DTR/RTS report is
                # written back into the pty and the chip never resets.
                ctl_fd = fcntl.fcntl(ctl_w, fcntl.F_DUPFD, 16)
                os.set_inheritable(ctl_fd, True)
                os.close(ctl_w)
                if slave != 9:
                    os.dup2(slave, 9)
                    os.close(slave)
                os.set_inheritable(9, True)
                environment = dict(os.environ)
                environment["LFA_USB_TTY"] = node
                environment["LFA_USB_TTY_FD"] = "9"
                environment["LFA_USB_TTY_CTL"] = str(ctl_fd)
                if pty_name:
                    environment["LFA_USB_PTY"] = pty_name
                if lines_path:
                    environment["LFA_USB_LINES"] = lines_path
                if _run:
                    environment["LFA_USB_RUN_DIR"] = _run
                # The pyserial shim advertises the node and its real USB
                # identity, so esptool picks the USB-JTAG reset on S2/S3/C3.
                environment["LFA_USB_PORT"] = node
                _vid = str(result.get("vid", "")).strip().lower()
                _pid = str(result.get("pid", "")).strip().lower()
                if _vid and _pid:
                    environment["LFA_USB_VIDPID"] = "%s:%s" % (_vid, _pid)
                environment["TERM"] = environment.get("TERM", "xterm-256color")
                if command:
                    os.execvpe(command[0], command, environment)
                shell = environment.get("SHELL", "/bin/bash")
                os.execvpe(shell, [shell, "-l"], environment)
            finally:
                os._exit(127)

        os.close(slave)
        os.close(ctl_w)

        clear_halt(fd, ep_in)
        clear_halt(fd, ep_out)
        ftdi_max_packet = (
            find_endpoint_max_packet(result, interface, ep_in, False)
            if kind == "ftdi" else 0)
        reader = BulkIn(fd, ep_in, ftdi_max_packet=ftdi_max_packet)
        if not reader.start():
            reader = None

        print("lfa-usb-tty: %s on %s (bulk %02x/%02x, baud %d)" % (
            kind, node, ep_in, ep_out, baud), file=sys.stderr, flush=True)
        if kind in ("cdc-acm", "ch343"):
            print("lfa-usb-tty: tip: esptool --port %s" % node,
                  file=sys.stderr, flush=True)

        output = b""
        pending_usb = b""
        last_baud = read_baud(master)

        def switch_baud(rate: int) -> None:
            """Move the chip to a new rate and drop old-rate bytes."""
            nonlocal last_baud, output, pending_usb
            if not rate or rate == last_baud:
                return
            last_baud = rate
            output = b""
            pending_usb = b""
            if bridge is None:
                return
            bridge.set_baud(rate)
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: baud %d" % rate,
                      file=sys.stderr, flush=True)

        def apply_line(op: bytes, bits: int) -> None:
            if op == b"b":
                switch_baud(bits)
                return
            if os.environ.get("LFA_USB_DEBUG"):
                print("lfa-usb-tty: line op %s bits 0x%x" % (
                    op.decode(errors="replace"), bits),
                    file=sys.stderr, flush=True)
            if bridge is None:
                return
            if op == b"s":
                bridge.set_lines(bits, 0)
            elif op == b"c":
                bridge.set_lines(0, bits)
            elif op == b"m":
                bridge.set_lines(bits, ~bits & (TIOCM_DTR | TIOCM_RTS))

        def drain_lines() -> None:
            """Apply reports from descendants that lost the control pipe."""
            while lines_fd >= 0:
                try:
                    chunk = os.read(lines_fd, 4096)
                except (BlockingIOError, OSError):
                    return
                if not chunk:
                    return
                for start in range(0, len(chunk) - 4, 5):
                    record = chunk[start:start + 5]
                    apply_line(record[:1],
                               struct.unpack("<i", record[1:5])[0])
                if len(chunk) < 4096:
                    return

        def flush_usb(buf: bytes) -> bytes:
            """Write buf to the device, returning whatever it did not take.

            A bulk OUT transfer can time out between packets; dropping the
            rest loses esptool's sync/stub frames, so keep the remainder for
            the next loop.
            """
            offset = 0
            while offset < len(buf):
                try:
                    count, _ = bulk_transfer(
                        fd, ep_out, buf[offset:], 500)
                except OSError as exc:
                    if exc.errno == errno.ETIMEDOUT:
                        break
                    raise
                if count <= 0:
                    break
                offset += count
                if os.environ.get("LFA_USB_DEBUG"):
                    print("lfa-usb-tty: out %d" % count,
                          file=sys.stderr, flush=True)
            return buf[offset:]
        last_poll = time.monotonic()
        output_cap = 65536
        status = 0
        done = 0
        try:
            while True:
                if output:
                    try:
                        written = os.write(master, output)
                        output = output[written:]
                    except BlockingIOError:
                        pass
                if pending_usb:
                    pending_usb = flush_usb(pending_usb)
                waitables = [ctl_r, master]
                if lines_fd >= 0:
                    waitables.append(lines_fd)
                if reader is not None and len(output) < output_cap:
                    waitables.append(reader.notify_r)
                wait_timeout = 0.002 if output else 0.02
                ready, _, _ = select.select(waitables, [], [], wait_timeout)
                if ctl_r in ready:
                    message = os.read(ctl_r, 64)
                    for offset in range(0, len(message) - 4, 5):
                        record = message[offset:offset + 5]
                        apply_line(record[:1],
                                   struct.unpack("<i", record[1:5])[0])
                if lines_fd >= 0 and lines_fd in ready:
                    drain_lines()
                if master in ready and not output:
                    try:
                        chunk = os.read(master, 4096)
                    except BlockingIOError:
                        chunk = b""
                    except OSError as exc:
                        if exc.errno == errno.EIO:
                            break          # every pty slave was closed
                        raise
                    if chunk and os.environ.get("LFA_USB_DEBUG"):
                        print("lfa-usb-tty: pty %d %s" % (
                            len(chunk), chunk[:24].hex()),
                            file=sys.stderr, flush=True)
                    if chunk:
                        pending_usb += chunk
                        pending_usb = flush_usb(pending_usb)
                if reader is not None:
                    if reader.notify_r in ready:  # only waited on if room
                        try:
                            while os.read(reader.notify_r, 4096):
                                pass
                        except BlockingIOError:
                            pass
                        for payload in reader.take():
                            output += payload
                            if os.environ.get("LFA_USB_DEBUG"):
                                print("lfa-usb-tty: in %d %s" % (
                                    len(payload), payload[:24].hex()),
                                    file=sys.stderr, flush=True)
                else:
                    # Fallback for descriptors that are not usbfs (the
                    # plumbing test's socketpair). Read one 64-byte packet
                    # per ioctl so a timeout never cancels a partial one.
                    while len(output) < output_cap:
                        try:
                            count, payload = bulk_transfer(fd, ep_in, 64, 20)
                        except OSError as exc:
                            if os.environ.get("LFA_USB_DEBUG"):
                                print("lfa-usb-tty: in error %s" % exc,
                                      file=sys.stderr, flush=True)
                            if exc.errno not in (errno.ETIMEDOUT, errno.EAGAIN):
                                raise
                            break
                        if count <= 0:
                            break
                        if kind == "ftdi":
                            payload = strip_ftdi_status(
                                payload, ftdi_max_packet)
                        if not payload:
                            continue
                        output += payload
                        if os.environ.get("LFA_USB_DEBUG"):
                            print("lfa-usb-tty: in %d %s" % (
                                len(payload), payload[:24].hex()),
                                file=sys.stderr, flush=True)
                        try:
                            written = os.write(master, output)
                            output = output[written:]
                        except BlockingIOError:
                            pass
                        if output:
                            break

                # Check every pass: esptool switches the chip's UART and the
                # host's baud together, so a 200 ms poll left the bridge at
                # the old rate while esptool already talked at the new one.
                # The preload reports tcsetattr over the control FIFO, so
                # this poll is only a fallback for clients that bypass ioctl.
                now = time.monotonic()
                if now - last_poll > 0.02:
                    last_poll = now
                    switch_baud(read_baud(master))

                done, status = os.waitpid(child, os.WNOHANG)
                if done:
                    status = os.waitstatus_to_exitcode(status)
                    break
            if not done:
                _, status = os.waitpid(child, 0)
                status = os.waitstatus_to_exitcode(status)
        finally:
            os.close(master)
            os.close(ctl_r)
            if lines_fd >= 0:
                os.close(lines_fd)
            if lines_path:
                try:
                    os.unlink(lines_path)
                except OSError:
                    pass
            for _if in claimed:
                release(fd, _if)
            for _if in detached:
                reattach(fd, _if)
            if node_created:
                try:
                    os.unlink(node)
                except OSError:
                    pass
        return status
    except Exception:
        for _if in claimed:
            release(fd, _if)
        raise


def selftest() -> int:
    # CH340 divisor for 115200 must be in the documented range.
    chip = Ch340(-1, 0)
    value = chip.divisor(115200)
    assert 0 < value <= 0xFFFF
    assert (value & 0x0F) <= 3
    payload = struct.pack("<IBBB", 115200, 0, 0, 8)
    assert len(payload) == 7
    # Endpoint selection from a synthetic CDC descriptor report.
    report = {"vid": "303a", "configurations": [{"interfaces": [
        {"number": 0, "class": "02", "endpoints": [
            {"address": "0x83", "attributes": "0x03"}]},
        {"number": 1, "class": "0a", "endpoints": [
            {"address": "0x81", "attributes": "0x02"},
            {"address": "0x02", "attributes": "0x02"}]},
    ]}]}
    assert pick_bridge(report)[0] == "cdc-acm"
    assert find_endpoints(report, 0, True) == (0x81, 0x02, 1)
    ch343 = {"vid": "1a86", "pid": "55d3", "configurations": [{"interfaces": [
        {"number": 0, "class": "02", "endpoints": [
            {"address": "0x82", "attributes": "0x02"},
            {"address": "0x02", "attributes": "0x02"},
            {"address": "0x83", "attributes": "0x03"}]},
        {"number": 1, "class": "0a", "endpoints": [
            {"address": "0x81", "attributes": "0x02"},
            {"address": "0x01", "attributes": "0x02"}]},
    ]}]}
    assert pick_bridge(ch343)[0] == "ch343", pick_bridge(ch343)
    assert find_endpoints(ch343, 0, True) == (0x81, 0x01, 1)
    cp = {"vid": "10c4", "configurations": [{"interfaces": [
        {"number": 0, "class": "ff", "endpoints": [
            {"address": "0x81", "attributes": "0x02"},
            {"address": "0x01", "attributes": "0x02"},
            {"address": "0x82", "attributes": "0x03"}]}]}]}
    assert pick_bridge(cp)[0] == "cp210x"
    assert find_endpoints(cp, 0, False) == (0x81, 0x01, 0)
    # DTR/RTS changes must merge with the current state: esptool sets and
    # clears one line at a time, and the other must survive.
    calls = []
    saved = globals()["control"]

    def fake_control(fd, request_type, request, value, index, data=b""):
        calls.append((request, value))

    globals()["control"] = fake_control
    try:
        cdc = CdcAcm(-1, 0)
        cdc.set_lines(TIOCM_DTR, 0)
        cdc.set_lines(TIOCM_RTS, 0)
        assert calls[-1] == (0x22, 3)
        cdc.set_lines(0, TIOCM_DTR)
        assert calls[-1] == (0x22, 2)      # RTS survives a DTR clear
        assert Ch343.divisor(115200) == (3, 0xCC), Ch343.divisor(115200)
        assert Ch343.divisor(921600) == (7, 0xF3), Ch343.divisor(921600)
        assert Ch343.divisor(9600) == (2, 0xB2), Ch343.divisor(9600)
        calls.clear()
        ch343 = Ch343(-1, 0)
        ch343.set_lines(TIOCM_DTR | TIOCM_RTS, 0)
        assert calls[-1][0] == 0xA4, calls
        assert (~calls[-1][1]) & 0xFF == 0x60
        ch343.set_lines(0, TIOCM_RTS)
        assert (~calls[-1][1]) & 0xFF == 0x20
        calls.clear()
        chip = Ch340(-1, 0)
        chip.set_lines(TIOCM_DTR, 0)
        chip.set_lines(TIOCM_RTS, 0)
        assert calls[-1][0] == 0xA4
        assert (~calls[-1][1]) & 0x60 == 0x60
        chip.set_lines(0, TIOCM_DTR)
        assert (~calls[-1][1]) & 0x60 == 0x40
        cdc = CdcAcm(-1, 0)
        calls.clear()
        enter_download(cdc)
        assert [value for _req, value in calls] == [0, 2, 1], calls
        calls.clear()
        reset_chip(cdc)
        assert [value for _req, value in calls] == [0, 2, 0], calls

        # FTDI FT232R: endpoint classification, divisor encoding, 8N1/open
        # requests, modem-control sequences, and multi-packet status stripping.
        ftdi_report = {
            "vid": "0403", "pid": "6001",
            "configurations": [{"interfaces": [
                {"number": 0, "class": "ff", "endpoints": [
                    {"address": "0x81", "attributes": "0x02",
                     "max_packet_size": 64},
                    {"address": "0x02", "attributes": "0x02",
                     "max_packet_size": 64}]}]}]}
        assert pick_bridge(ftdi_report)[0] == "ftdi"
        assert find_endpoints(ftdi_report, 0, False) == (0x81, 0x02, 0)
        assert find_endpoint_max_packet(
            ftdi_report, 0, 0x81, False) == 64
        ftdi_report_231 = dict(ftdi_report, pid="6015")
        assert pick_bridge(ftdi_report_231)[0] == "ftdi"
        assert Ftdi.divisor(115200) == 0x001A, Ftdi.divisor(115200)
        assert Ftdi.divisor(9600) == 0x4138, Ftdi.divisor(9600)

        full_calls = []

        def fake_full(fd, request_type, request, value, index,
                      data=b"", length=None):
            full_calls.append((request_type, request, value, index))

        globals()["control"] = fake_full
        ftdi = Ftdi(-1, 0)
        ftdi.open()
        assert full_calls == [
            (0x40, 0x04, 0x0008, 0),
            (0x40, 0x02, 0x0000, 0),
        ], full_calls
        full_calls.clear()
        ftdi.set_baud(115200)
        ftdi.set_baud(9600)
        assert full_calls == [
            (0x40, 0x03, 0x001A, 0),
            (0x40, 0x03, 0x4138, 0),
        ], full_calls
        full_calls.clear()
        ftdi.set_lines(TIOCM_DTR | TIOCM_RTS, 0)
        ftdi.set_lines(0, TIOCM_DTR | TIOCM_RTS)
        assert full_calls == [
            (0x40, 0x01, 0x0101, 0),
            (0x40, 0x01, 0x0202, 0),
            (0x40, 0x01, 0x0100, 0),
            (0x40, 0x01, 0x0200, 0),
        ], full_calls

        rec1 = b"\x01\x60" + bytes(range(1, 63))
        rec2 = b"\x01\x60" + bytes(range(63, 125))
        short = b"\x01\x60hello"
        assert len(rec1) == 64 and len(rec2) == 64 and len(short) == 7
        assert strip_ftdi_status(rec1 + rec2 + short, 64) == (
            bytes(range(1, 125)) + b"hello")
        assert strip_ftdi_status(b"\x01\x60", 64) == b""

        # BulkIn drops status-only completions and strips each record before
        # waking the relay loop, using the same per-record boundaries.
        payload = bytes(i % 251 for i in range(96))
        records = [b"\x01\x60" + payload[:62], b"\x01\x60",
                   b"\x01\x60" + payload[62:]]
        reader = BulkIn(-1, 0x81, ftdi_max_packet=64)
        saved_ioctl = globals()["ioctl_addr"]
        seen = [0]

        def fake_ioctl(fd, request, address):
            if request == USBDEVFS_SUBMITURB:
                return 0
            if request != USBDEVFS_REAPURB:
                raise AssertionError(hex(request))
            if seen[0] >= len(records):
                raise OSError(errno.EIO, "done")
            data = records[seen[0]]
            seen[0] += 1
            reader.urb.status = 0
            reader.urb.actual_length = len(data)
            ctypes.memmove(reader.buffer, data, len(data))
            return 0

        globals()["ioctl_addr"] = fake_ioctl
        try:
            reader._run()
        finally:
            globals()["ioctl_addr"] = saved_ioctl
            os.close(reader.notify_r)
            os.close(reader.notify_w)
        chunks = reader.take()
        assert [len(chunk) for chunk in chunks] == [62, 34], chunks
        assert b"".join(chunks) == payload
    finally:
        globals()["control"] = saved
    print("selftest: ok")
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Expose a Termux:API usbfs descriptor as a serial pty.")
    parser.add_argument("--fd", type=int, default=None)
    parser.add_argument("--node", default="/dev/ttyUSB0")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--action", choices=("none", "boot", "reset"),
                        default="none",
                        help="send a reset sequence and exit")
    parser.add_argument("--selftest", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()

    fd = args.fd
    if fd is None:
        raw = os.environ.get("TERMUX_USB_FD", "").strip()
        if not raw:
            print("lfa-usb-tty: no USB descriptor; start with "
                  "'lfa usb tty' in Termux", file=sys.stderr)
            return 3
        fd = int(raw)

    command = [item for item in args.command if item != "--"]
    path = os.environ.get("LFA_USB_PATH", "")
    bus = os.environ.get("LFA_USB_BUS", "")
    dev = os.environ.get("LFA_USB_DEV", "")
    try:
        result = desc.read_device(fd, path, bus, dev)
        return serve(fd, result, args.node, args.baud, command, args.action)
    except (desc.UsbError, BridgeError) as exc:
        print("lfa-usb-tty: %s" % exc, file=sys.stderr)
        return 4
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
