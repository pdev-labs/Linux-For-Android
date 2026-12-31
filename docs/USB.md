# USB devices through Termux:API

LFA gives the Linux guest a real userspace USB port. The device list comes
from Android, the descriptors come from the device, and every transfer goes
through the usbfs descriptor that Termux:API opened. Inside the guest you get
`/dev/bus/usb/001/002` for libusb programs and `/dev/ttyUSB0` for serial
programs, so unmodified tools such as `lsusb`, PyUSB, dfu-util, picocom and
`esptool` work the way they do on a desktop.

Transfers go to the real kernel object. Only the filesystem name is virtual:
proot cannot create device nodes (`mknod` needs root), so a small preload
object maps `open()` on the node path to the inherited usbfs descriptor.
Everything after that (`ioctl`, `read`, `write`, `close`) uses the real
descriptor.

## What is real, and what is not

| Thing | Status |
|---|---|
| Device list (`Bus`, `Device`, path) | real, from `termux-usb -l` |
| Descriptors, strings, interfaces, endpoints | real, read with `USBDEVFS_CONTROL` |
| `/dev/bus/usb/BBB/DDD` | a device path (shadow tree bound over `/dev/bus/usb`) plus a preload that opens the inherited descriptor; proot cannot mknod |
| Data transfers, control/bulk/interrupt requests | real, straight to the kernel driver |
| `/sys/bus/usb/devices` | synthetic files filled with the real descriptors; a session binds a minimal readable `/sys/bus` and `/sys/class` so libudev can scan them |
| `/dev/ttyUSB0` | pty bridged to the device's real bulk endpoints |
| Hotplug events | polled with `lfa usb watch`; Termux:API has no event stream |
| Kernel drivers (`usbhid`, `usb-storage`, ALSA USB audio) | not attached; userspace access only |

This is a real USB client with a real port name. It is not a second kernel
USB stack: programs that need a kernel driver (mounting a USB stick, USB
audio, a printer queue) still cannot use the device, because Android owns the
kernel side.

## Requirements

- Termux with the `termux-api` client package: `pkg install termux-api`
- `termux-api-package` 0.57 or newer, which supports `-E` (descriptor as
  `TERMUX_USB_FD`); update with `pkg upgrade termux-api`
- The Termux:API app from F-Droid (the client alone is not enough)
- An OTG adapter or a USB-C port with host mode
- Python 3 with `ctypes` in the guest for descriptor reads and the serial
  bridge (`apt install python3` on Debian/Ubuntu/Kali, `apk add python3` on
  Alpine, `python3-ctypes` if Alpine's `import ctypes` fails)
- A C compiler *or* the bundled preload. `lfa usb enable` and the session
  commands build `lib/lfa-usb-node.c` with `clang` (or the host `cc`), and
  fall back to `lib/prebuilt/lfa-usb-node-<arch>.so`. arm64 devices are
  covered by the bundled object; other architectures need `pkg install clang`
  or a guest compiler.

Check the device side first:

```bash
lfa usb status
```

`USB host feature: not advertised` means Android's feature list has no
`android.hardware.usb.host` entry. Many phones still work with an OTG
adapter, so try it; a powered hub helps with devices that draw more than a
few milliamps.

`Termux:API app: installed (pm cannot list it)` is normal on Android 11 and
newer: `pm list packages` cannot see other apps, so LFA treats a working
`termux-usb -l` as proof that the app is present.

## Quick start

```bash
# 1. See what Android exposes right now.
lfa usb list
lfa usb refresh

# 2. Read descriptors. Android shows one permission dialog per device.
lfa usb scan

# 3. Install the guest helpers, the libusb preload, and the tty bridge.
lfa usb enable -i ubuntu

# 4. Open a session with a real device port.
lfa usb attach -i ubuntu            # shell with /dev/bus/usb + sysfs
lsusb
lsusb -v -d 1d6b:0002

# 5. Or a serial port.
lfa usb tty -i ubuntu               # shell with /dev/ttyUSB0

# 6. Flashing: esptool runs inside the guest, driven from Termux.
lfa usb flash --install
lfa usb flash probe
lfa usb flash write 0x0 /sdcard/firmware.bin

# 7. Backup: detect the flash size and keep a SHA-256 receipt.
lfa usb backup --board esp32s3 --out /sdcard/Download/backup.bin
```

`lfa usb attach` prints what it mapped, then runs your command (or a login
shell) inside the guest. `lfa usb list` still works without any session: it
reads the published bridge and needs no permission dialog.

## Automatic selection: detect and run

`lfa usb detect` searches the live list and names the device type before you
pick a view. It reads the cached descriptors first and only asks Termux:API
when a device's class cannot decide the answer.

```bash
lfa usb detect                  # every device, what it is, what to use
lfa usb detect --json           # machine-readable array
lfa usb detect --no-scan        # never claim a device; cached rows only
lfa usb detect --wait 60        # wait for a device to appear
lfa usb info                    # full report for every attached device
lfa usb info 001/002 --json     # type, vendor, class, interfaces, action
lfa usb types                   # every class LFA can name
lfa usb watch                   # keep printing add/remove events
```

Detection is not limited to storage and serial boards. Every device gets a
human type from its class/subclass/protocol descriptors, and well-known
families are labelled by VID:PID even before a scan:

| Device | Class | Kind | LFA view |
| --- | --- | --- | --- |
| USB-UART bridge (CH34x, CP210x, FTDI, PL2303) | 02/0a | `serial` | `lfa usb tty` |
| Arduino, ESP32, STM32 VCP | 02/ff | `serial` | `lfa usb tty` |
| mass storage, RP2040 BOOTSEL | 08 | `storage` | Android mount, `lfa usb storage` |
| camera, iPhone/iPad (PTP/MTP) | 06 | `storage` | Android mount |
| Android debug target | ff/42 | `adb` | `lfa adb otg on` |
| keyboard, mouse, HID receiver | 03 | `libusb` | `lfa usb attach` (userspace) |
| audio, headset, MIDI | 01 | `libusb` | `lfa usb attach` (userspace) |
| webcam, printer, Bluetooth, smart card | 0e/07/e0/0b | `libusb` | `lfa usb attach` (userspace) |
| DFU / ST-LINK / USBasp / vendor | fe/ff | `libusb` | `lfa usb attach` (userspace) |
| hub, billboard, Type-C bridge | 09/11/12 | `libusb` | `lfa usb attach` (userspace) |

The kind is the transport LFA can open: `serial`, `storage`, `libusb`, `adb`,
`unknown` (descriptors not read yet), or `unsupported` (only when a
`USB_DEVICE_<vid>:<pid>=skip` override asks to ignore the device). The report
also names the device itself, so an audio headset, printer, keyboard or hub is
still identified instead of being reported as a generic unknown. Unknown
devices are typed by their class codes; `lfa usb info DEV` prints the
interfaces and endpoints, and `lfa usb scan DEV` fills in descriptors.

Every device is compatible through one of four transports. Serial devices get
`/dev/ttyUSB0`, storage uses the Android mount (or the raw BOT bridge), an
Android target uses `lfa adb`, and every other class gets a real
`/dev/bus/usb/BBB/DDD` node through `lfa usb attach`/`lfa usb run`. Android
does not load USB class drivers inside proot, so ALSA audio, V4L2 webcam and
CUPS queues are not created; the raw device is still available to libusb,
pyusb and other userspace tools in the guest.

Android 11+ may hide `/sys/bus/usb/devices` from apps. LFA then builds the
live list from `termux-usb -l` and reads descriptors only after the Android
permission prompt (`lfa usb scan`, or the automatic scan when an instance is
configured). Detection still covers every device Termux:API exposes; a device
the API itself does not list cannot be opened from a guest.

The order is fixed: a `USB_DEVICE_<vid>:<pid>` override wins, then an adb
interface (`ff/42/01` or a phone vendor), then mass storage, then CDC/UART
(including CH340/CH341/CH343/CH9102, CP210x, FTDI, PL2303, and Arduino),
then everything else as `libusb` with a userspace claim. A composite device
with both mass storage and CDC is reported as `storage`, because Android
mounts it.

`lfa usb run` applies that decision to one command:

```bash
lfa usb run -- python3 monitor.py       # serial: /dev/ttyUSB0 @ 115200
lfa usb run -b 57600 -- picocom -b 57600
lfa usb run -d 002/006 -- ls /mnt/card  # storage: no claim
lfa usb run --dry-run --json            # show the decision and command
```

With one device attached, `DEV` may be omitted. With several, an interactive
run asks which one; a non-interactive run lists them and exits 2 instead of
guessing. `--kind serial|storage|libusb|adb` overrides the classification for
one command.

`lfa usb auto on` is the opt-in session mode. It classifies the attached
device at launcher start:

- `serial` opens the terminal through the tty bridge, so the session gets
  `/dev/ttyUSB0` at `USB_TTY_BAUD` (115200 by default).
- `storage`, `adb`, and `unsupported` start the session without claiming the
  device.
- `libusb` keeps the existing libusb view (`lfa usb enable`).

Desktop sessions with a serial device still print the `lfa usb tty` command;
automatic desktop serial is deferred until the CH343 path has real-device
coverage.

A stale cache never blocks a login. If no device is attached, or `termux-usb`
cannot open the one on record (unplugged between the scan and the session),
the launcher prints a one-line note and starts the session normally:

```text
[*] USB: no device is attached; starting without USB.
```

If the callback itself fails after `termux-usb` opened the device, the
session runtime falls back to the plain command as well. `lfa usb auto off` returns sessions to the libusb-only behavior;
`detect` and `run` keep working. The mode is additive: it never changes the
`lfa usb enable` opt-in and never installs a package.

Per-device overrides live in the same config file:

```bash
USB_DEVICE_1a86:55d3="libusb"     # treat this bridge as a raw device
USB_TYPE_MODE="session"           # written by lfa usb auto on
USB_TTY_BAUD="115200"
USB_SCAN_UNKNOWN="0"              # never auto-scan unknown vendor devices
```

## Automatic mode: enable once

`lfa usb enable -i NAME` also turns on automatic mode. After that, every
session LFA starts (`lfa shell`, `lfa start --desktop`, and the desktop or
terminal start-menu choices) is opened with the device already inside: no
`lfa usb attach`, no `lfa usb scan`, no environment variables.

```bash
lfa usb enable -i ubuntu-5623            # once
lfa start --desktop -i ubuntu-5623       # lsusb, PyUSB, esptool: already there
lfa shell -i ubuntu-5623                 # same
```

How it works: the session runtime calls `lfa-usb-auto`, which asks Termux:API
for the descriptor, prepares the synthetic sysfs tree once per device (it is
reused by later sessions), and re-runs the session command with `--bind` flags
and the guest preload exported. If no device is plugged in, the session starts
normally. GUI programs inherit the same view, so a serial tool opened from
the desktop menu sees `/dev/bus/usb/...` like any other process in that
session.

Limits of automatic mode:

- Android still asks for permission per device and connection. Tick "always
  allow for this app" to stop the repeat dialogs; LFA cannot bypass them.
- Only sessions started through LFA get the view. A bare
  `proot-distro login` is untouched.
- One device per session, as everywhere else in this bridge. Automatic
  mode follows the instance you enabled; a session for a different distro
  starts without it.
- `lfa usb disable -i NAME` turns automatic mode off again and removes
  `lfa-usb-auto`.

## Commands

```
lfa usb status                   Termux:API, host feature, bridge, preload state
lfa usb detect | det [DEV]       identify every device and its type
lfa usb info | show [DEV]         full report: type, vendor, class, interfaces
lfa usb types | classes           every USB class LFA recognises
lfa usb run [DEV] -- CMD...      classify, then run CMD in the right view
lfa usb auto | au on|off|status  opt-in: classify at session start
lfa usb list | ls | l [--json]   live devices with a [kind] tag
lfa usb refresh | rf             re-read `termux-usb -l` and rewrite the guest view
lfa usb scan | sc [DEV...]       request permission and read real descriptors
lfa usb storage | sdcard         list storage cards Android exposes to apps
lfa usb watch | w [--interval N] poll for hotplug, print add/remove events
lfa usb enable | en [-i NAME]    install helpers, preload, tty bridge, auto mode
lfa usb disable | dis [-i NAME]  remove those helpers
lfa usb attach | at [DEV] [-- CMD...]
                                 session with /dev/bus/usb/BBB/DDD and sysfs
lfa usb tty | t [DEV] [-- CMD...]
                                 session with /dev/ttyUSB0
lfa usb exec | x DEV -- CMD      raw descriptor only (no preload, no node)
lfa usb flash | fl [--install]   run esptool in the guest through the tty bridge
lfa usb backup | bk [opts]       read flash, auto-detect size, print SHA-256
lfa usb boards | profiles        list supported microcontroller profiles
lfa usb bot | bt [--probe]       read the card's sectors over USB (no block node)
lfa usb block | blk              show why raw block access needs root
```

`status` and `storage` have no short form: `st` would fit both. `sdcard` is a
full synonym for `storage`.

`DEV` is exactly what `termux-usb -l` reports (`/dev/bus/usb/001/002`).
`001/002` and `001:002` are accepted too. With one device attached, `DEV` may
be omitted.

Sessions accept `-i NAME`, `-u/--user NAME`, `-C/--cwd DIR`, `--root`,
`--no-permission`, and (for `attach`) `--no-sysfs`. `tty` and `flash` also
accept `-b/--baud N` and `-d/--device DEV`.

`lfa usb enable -i NAME` remembers that instance, so later `scan`, `attach`,
`tty` and `flash` work without repeating `-i` even when several distributions
are installed. If the remembered instance no longer exists, they print the
exact `-i NAME` form instead of exiting quietly.

## How the node works

`termux-usb -E -e COMMAND` opens the device and puts the real usbfs file
descriptor in `TERMUX_USB_FD`. File descriptors survive `fork` and `exec`, so
the descriptor is still valid after proot has entered the guest. The session
does three things:

1. It writes a sysfs-shaped directory for the device from the real
   descriptors (device, configuration, interfaces, endpoints) and binds it
   over `/sys/bus/usb/devices` with `proot-distro login --bind`.
2. It creates a placeholder path `/dev/bus/usb/BBB/DDD` and preloads
   `/usr/local/lib/lfa-usb-node.so`.
3. It sets `LFA_USB_MAP=BBB/DDD=<fd>` and starts the guest command.

The preload (`lib/lfa-usb-node.c`, built for the guest architecture) then:

- returns a duplicate of the real descriptor when a program opens the node;
- reports `SYSFS_MAGIC` for `statfs()` on `/sys`, because libudev rejects
  syspaths that are not on a sysfs filesystem;
- replaces the udev hotplug monitor with an idle pipe, because Android has no
  udev daemon for libusb to subscribe to. Enumeration still uses the real
  libudev and the synthetic tree; only hotplug notifications are missing.

Because the descriptor is duplicated, `fcntl`, `ioctl`, `read`, `write` and
`USBDEVFS_*` requests behave exactly as they do for a native usbfs client.
libusb 1.0's Linux backend (with or without udev) sees a normal device.

`lfa usb attach` needs the guest to read descriptors once, which is why it
opens the device twice: a short descriptor pass, then the session. Android
shows the permission dialog only for the first pass.

### Pointers for libusb code

Most programs need no changes at all. If you write your own code and the
device is already open, both of these work:

- libusb 1.0.23 or newer: `libusb_wrap_sys_device(NULL, fd, &handle)`
- PyUSB: `usb.core.device_from_fd(fd)` (newer PyUSB)

The plain `/dev/bus/usb/BBB/DDD` path also works, including `libusb_open()`.

The sysfs view has the device, configuration, interface (`1-2:1.0`) and
endpoint (`ep_81`) directories that libusb and usbutils walk, filled from the
real descriptors, so `lsusb -v` prints the real classes and endpoints. There
is no host-controller root hub in that tree (Termux:API does not expose one),
which is why `lsusb -t` prints nothing: topology needs the root hub entry.

`lfa usb enable` installs an `lsusb` helper in `/usr/local/bin` that reads the
bridge files. In a mapped session it hands over to the distribution's real
`usbutils` binary when one is installed (`apt install usbutils`), so
`lsusb -v` uses libusb against the real node; without usbutils the helper
still prints the device list from `lfa usb scan`.

## Serial port and flashing

`lfa usb tty` claims the device's bulk interface and exposes it as a pty at
`/dev/ttyUSB0`. A child shell inherits the pty descriptor, and the preload
maps the node path onto it, so serial programs do not need a devpts mount of
their own.

The bridge understands the usual USB-UART chips:

| Chip | IDs | Baud/line control |
|---|---|---|
| CDC ACM | interface class `02`/`0a` | standard `SET_LINE_CODING` / `SET_CONTROL_LINE_STATE` |
| CP210x | `10c4:*` | `SET_BAUDRATE`, `SET_LINE_CTL`, `SET_MHS` |
| FTDI | `0403:6001` (FT232R), `0403:6015` (FT231X) | `SIO_SET_DATA` 8N1, `SIO_SET_FLOW_CTRL` off, `SIO_SET_BAUDRATE`, `SIO_SET_MODEM_CTRL` for DTR/RTS; strips the 2-byte status prefix from each bulk-IN record |
| CH340 | `1a86:7523` | WCH divisor registers and `MODEM_CTRL` |
| other | any | raw 8N1 pipe, no baud changes (use 115200 if the chip defaults to it) |

For single-channel FTDI boards (FT232R, FT231X) the bridge sets 8N1,
disables flow control, sends the divisor through `SIO_SET_BAUDRATE`
(`0x03`), and drives DTR/RTS with `SIO_SET_MODEM_CTRL` (`0x01`). Every
bulk-IN packet or short record begins with two modem/line status bytes; the
bridge strips that prefix from each record before forwarding serial bytes to
the pty, so esptool does not see `01 60` noise and its DTR/RTS automatic reset
works without holding BOOT. Multi-channel FT2232/4232/FT232H channel offsets
are not implemented.

Baud changes made by the client are read from the pty termios and forwarded to
the real chip. DTR/RTS changes (`TIOCMBIS`/`TIOCMBIC`/`TIOCMSET`) are caught by
the preload and sent to the bridge, which keeps the two lines in step (setting
one does not clear the other), so esptool's automatic reset sequence reaches
the board. `TIOCMGET` reports DTR and RTS as set and CTS/DSR as
asserted, which is what a board with a working auto-reset circuit looks like
to pyserial. If a board has no auto-reset circuit, hold **BOOT**, tap
**EN/RST**, release **BOOT**, then run the flash command.

`lfa usb flash` is a thin wrapper around `esptool` inside the distribution:

```bash
lfa usb flash --install                 # pip install esptool in the guest
lfa usb flash probe                     # read the chip ID
lfa usb flash write 0x0 /sdcard/firmware.bin
lfa usb flash --baud 460800 write 0x0 /sdcard/app.bin
```

Firmware paths are guest paths. `/sdcard` is shared with the guest, so it is
the easiest place to keep a `.bin` file. Keep `--baud` the same in the bridge
and in esptool; the wrapper passes it to both.

The friendly verbs are translated to whichever esptool is installed
(`write` → `write_flash` on v4 and `write-flash` on v5, and the same for
`probe`/`verify`/`erase`/`read`). Any exact esptool command also works
unchanged.

`lfa usb backup` runs `esptool flash-id` first (unless `--size` is given),
converts the detected size to a byte count, reads the flash, and prints the
result of `sha256sum`:

```bash
lfa usb boards
lfa usb backup --board esp32s3
lfa usb backup --board esp8266 --out /sdcard/Download/esp8266.bin
lfa usb backup --size 0x400000 --out /sdcard/Download/app.bin
lfa usb backup --install          # install esptool only
```

`--board` selects the default baud (`460800` for ESP32-family profiles,
`115200` for ESP8266); `--baud` overrides it. The default output path is
`/sdcard/Download/lfa-backup-YYYYMMDD-HHMMSS.bin`. A full 16 MB dump takes
several minutes at 460800; keep the device connected. The backup is raw flash
from `0x0` unless `--offset` is given.

### When a chip is busy

Android binds kernel drivers for some classes (notably `cdc_acm` for CDC-ACM
devices and `usb-storage` for mass storage), so a plain claim fails with
`EBUSY`. The bridge then does exactly what a USB Host API app does
(`claimInterface(iface, true)`): it wraps `USBDEVFS_DISCONNECT` in
`USBDEVFS_IOCTL` for that interface, then claims it. The bare
`USBDEVFS_DISCONNECT` ioctl is not a usbfs request of its own and answers
`ENOTTY`; the wrapped form is the one Android's libusbhost uses. A newer
kernel may instead accept the atomic `USBDEVFS_DISCONNECT_CLAIM`; the bridge
falls back to it. A successful detach is logged as `detached the kernel
driver from interface N`. Both CDC interfaces are claimed, and the driver is
asked to bind again with `USBDEVFS_IOCTL`/`USBDEVFS_CONNECT` when the session
ends.

If a vendor kernel denies both requests, the bridge reports that and the
session hook starts the guest without `/dev/ttyUSB0` instead of leaving you
with no shell. Native-USB ESP32 bootloaders and CP210x/CH340/FTDI boards
normally have no bound driver, so they need no detach at all.

The CH343 (`1a86:55d3`) is the usual CDC-ACM case: interfaces `02/02/01` and
`0a/00/00`, which `cdc_acm` may own. On the Vivo test phone the wrapped
request detaches it without root.

### Automatic reset and boot mode

The bridge owns the device, so it also owns DTR/RTS. Those two lines are
what an ESP32 board uses for reset (EN) and boot selection (IO0):

| line | pin | download mode |
| --- | --- | --- |
| RTS | EN | low = chip held in reset |
| DTR | IO0 | low at release = ROM loader |

Two commands drive them directly and then exit:

```sh
lfa usb boot            # EN low, IO0 low, release: the ROM loader waits
lfa usb reset           # EN low, IO0 high, release: the app runs
```

`lfa usb flash` does not need them when the board actually wires those
lines: the same forwarding means esptool's own DTR/RTS reset reaches the
chip, so it enters the bootloader and starts the new firmware without a
button press. A device on Espressif's own USB (`303a:*`) is handed
`--before usb_reset`, which selects the USB-JTAG sequence. `--no-boot` and
`--no-reset` pass `--before no_reset` / `--after no_reset` for boards that
are already in the bootloader or should stay there.

What the pins mean depends on the silicon, and not every board connects
them:

The CH343 needs three WCH vendor requests, not plain CDC ones:

| request | value | what it does |
| --- | --- | --- |
| `CMD_C1` (`0xA1`) | `wValue=0xC38C`, `wIndex=(fct<<8)\u007cdvs` | 8N1 with RX/TX enabled, baud divisor |
| `CMD_C2` (`0xA4`) | `\u007e(0x20 for DTR, 0x40 for RTS)` | DTR/RTS |
| `CMD_C6` (`0x5F`) | - | chip type/version (optional) |

Without `CMD_C1` the bridge ACKs every request but the UART transceiver
stays off, so the chip is silent even though DTR/RTS look fine. The mask is
WCH's own `CH343_CTO_D`/`CH343_CTO_R` layout (bits 5/6), not the CH341
`TIOCM` layout.

**Verified on the phone**: with these requests the bench ESP32-S3 resets
itself, prints `ESP-ROM:esp32s3-20210327` on the `COM` port, and
`esptool flash_id` connects with no button press:

```
Chip is ESP32-S3 (QFN56) (revision v0.2)
MAC: ac:27:6e:a5:59:cc
Detected flash size: 16MB
Hard resetting via RTS pin...
```

The same firmware on the chip's own USB port (`303a:1001`) did not reset:
that ROM ignores CDC line state, so keep BOOT+EN for the `USB` port and use
`--before no_reset` there:

```sh
lfa usb flash -i INSTANCE -- --before no_reset write_flash ...
```

Android also shows a fresh "Allow access to USB device" dialog whenever a
reset re-enumerates the device on a new `/dev/bus/usb` path, so a manual
reset costs one tap.

This is also why the pty client can reset at all: the session preload
intercepts `TIOCMSET`/`TIOCMBIS`/`TIOCMBIC` and forwards the line state to
the bridge. The preload recognises any descriptor that points at
`/dev/ttyUSB0`, not only the descriptor it inherited, because tools such as
esptool open the node themselves. Without that, esptool's reset sequence
disappears into the pty and the chip only ever resets when a finger presses
EN.

### Running unmodified tools

Some tools insist on discovering a port instead of accepting a path.
`lfa usb run` bridges the device and puts a small `sitecustomize.py` on
`PYTHONPATH`, which appends the node to
`serial.tools.list_ports.comports()`. pyserial-based programs therefore see
`/dev/ttyUSB0` as if a kernel driver had created it:

```sh
lfa usb run -i temp-test-wireless --boot -- python3 lazy_esp.py flash app.bin
lfa usb run -i temp-test-wireless -- esptool flash_id
```

`--boot` puts the chip in download mode first, so tools that begin with
`esptool flash-id` detect the real chip instead of falling back to a generic
board. The shim only adds the bridged node; it never hides real ports, and it
does nothing when `LFA_USB_PORT` is unset.

esptool 5.x (bundled by Lazy-ESP32 in its venv) opens the port with an
exclusive `flock()`. proot refuses that on a pty, so the preload grants
`flock`/`F_SETLK` for the bridged node — the bridge already owns the device.
A shell that outlived its bridge no longer lists a phantom port either: the
shim checks that the bridge descriptor is still open.

### Tools a shell runs lose the device descriptor

Python's `subprocess` closes every descriptor above 2 unless it is told not
to, so a menu that shells out to `esptool` (Lazy-ESP32 does, with
`shell=True`) starts that tool without the session's fd 9. The port would
list and then fail to open, or vanish entirely.

The bridge therefore publishes two paths, both inherited through the
environment and both independent of descriptors:

| Variable | Value | Purpose |
| --- | --- | --- |
| `LFA_USB_PTY` | `/dev/pts/N` | the pty behind `/dev/ttyUSB0`; the preload opens it again when fd 9 is gone |
| `LFA_USB_LINES` | `…/run/lines-<pid>` | append-only DTR/RTS log used when the control pipe is gone |

The preload reattaches on the next `open("/dev/ttyUSB0")`, recognises the
resulting descriptor by its link target, and the bridge drains the line file
on every loop pass. A grandchild can open the port, change DTR/RTS, and reset
the chip exactly like the session shell.

The preload also reports every `tcsetattr` through the same channel *before*
forwarding it, so the CH343 moves at the moment the client changes the port
instead of on the next poll. Bytes already read from USB are dropped at a
switch: esptool flushes the port right after a rate change, and late
old-rate data would corrupt the next packet.

### Stub flash reads

The bridge keeps an async bulk-IN URB outstanding for the whole session, so
the CH343 is drained continuously at whatever rate the chip sends. The old
loop used synchronous `USBDEVFS_BULK` reads with a 20 ms timeout; usbfs
cancels a timed-out bulk transfer and discards the bytes it had collected.
The esptool stub's 4 KB flash frames therefore arrived truncated and esptool
reported `Invalid head of packet`. The async URB has no timeout and is
resubmitted as soon as each completion is reaped.

Stub `read_flash`/`read-flash` now reads 256 B, 4 KB, and 16 KB with the same
SHA-256 as `--no-stub` at 115200, 460800, and 921600 baud, and 4 MB reads
produce the same SHA-256 at all three rates. Lazy-ESP32's backup (option 6)
reads its 8 MB image through the stub and verifies against those hashes (its
flash-size check picks 8 MB because esptool prints `Embedded PSRAM 8MB`); no
`--no-stub` workaround is needed. (The ROM loader still works for reads
below `0x200000`; on this 16 MB board esptool 4.7's no-stub read stops there
with a ROM CRC error.)

### Re-enumeration keeps its descriptors

During a reset a board can come back on a different bus/device number. The
descriptor cache is therefore also searched by VID:PID when the exact path
has no cached interfaces, so a re-plugged device is classified from its real
descriptors instead of showing up as "unknown" until the next scan.

### ESP32-S3 native USB

ESP32-S3 devkits usually have two USB-C ports: one labelled `UART` behind a
CH343/CP210x bridge, and one labelled `USB` wired to the chip's USB-JTAG/
serial peripheral. The second one is the reliable flashing path. It
enumerates as `303a:1001` ("Espressif USB JTAG/serial debug unit"), exposes a
CDC interface that the same tty bridge claims, and esptool talks to it like a
serial port. On the test phone, an ESP32-S3 (QFN56, 8 MB PSRAM, 16 MB
flash) was identified and then flashed over that port with a sketch built
for `esp32:esp32:esp32s3`:

```sh
lfa usb flash -i INSTANCE -- --before no_reset --no-stub \
  write_flash 0x0     fw/rgb_fade.ino.bootloader.bin \
              0x8000  fw/rgb_fade.ino.partitions.bin \
              0x10000 fw/rgb_fade.ino.bin
```

esptool reported `Hash of data verified` for all three regions and the
sketch ran after a reset. Prefer the split images over
`<sketch>.ino.merged.bin`: the payload is only about 312 KB, so the split
write is much faster and does not touch the rest of the 16 MB flash.

Three board-level notes:

- A CH343 `UART` port can enumerate and still deliver no usable bytes. A
  115200 ESP32-S3 ROM log produced only one byte on that board, so treat a
  syncing failure there as a reason to move the cable to the `USB` port, not
  as proof that the bridge is broken.
- Debian's `esptool` package (4.7.0) ships without the stub flasher JSON for
  some targets. `--no-stub` works; alternatively fetch
  `stub_flasher_32s3.json` from the matching upstream esptool tag into
  `/usr/lib/python3/dist-packages/esptool/targets/stub_flasher/`.
- With the stub loaded, that Debian build also failed mid-write with
  `The chip stopped responding` and `Unable to verify flash chip connection`,
  then reported `Stub is already running` on the next attempt. Recover the
  chip by holding **BOOT** while tapping **EN**, then flash with `--before
  no_reset --no-stub`; the ROM loader wrote every region successfully.

### Both preloads compose

A serial session loads two preloads: the bridge shim (`lfa-bridge-node.so`)
and the USB shim (`lfa-usb-node.so`). Both interpose `open()`, so the bridge
shim exports a weak `lfa_usb_open()` hook and calls it for paths it does not
own. That keeps `/dev/ttyUSB0` and `/dev/bus/usb` visible even though the
bridge shim is first in `LD_PRELOAD`. Without the hook, the first shim
swallows the open and coreutils report "No such file or directory".

## Storage cards (SD, card readers, USB sticks)

A mass-storage device cannot become `/dev/sdb1` in this bridge. Android's
own `usb-storage` driver claims the reader's interface and mounts the card at
the kernel level; proot has no block layer, cannot create block nodes, and the
guest has no kernel of its own.
Bulk transfers to a claimed interface fail with `EBUSY`, so a userspace
reader cannot reach the files either without root.

What does work: Android already mounted the card, and on Android 11+
the FUSE view under `/storage/<VOLUME-ID>` is often readable by Termux.
LFA uses that path:

```bash
lfa usb storage
# VOLUME          SIZE     FREE  FS    MODE PATH
# CABC-1701       7.4G     7.4G  vfat  rw   /storage/CABC-1701

lfa shell -i ubuntu-5623
# [*] storage: CABC-1701 -> /mnt/card (rw)
ls /mnt/card
```

Sessions started by LFA bind:

| Path | Contents |
|---|---|
| `/media/<VOLUME-ID>` | every storage card Android exposes |
| `/mnt/card` | the largest card, as a stable alias (Ventoy cards: the data partition) |
| `/sdcard` | internal phone storage (proot-distro binds it itself) |
| `/mnt/sdcard` | also internal storage: proot-distro's own bind |

The card destinations deliberately avoid `/sdcard` and `/mnt/sdcard`:
proot-distro v5 binds internal storage there already and warns when a
destination is used twice.

The card binds follow the instance's external-storage policy. If it is off
(`lfa storage external disable -i NAME`), sessions start with `--isolated` and
neither `/media/<VOLUME-ID>` nor `/mnt/card` is bound. `lfa storage android`
controls internal storage separately, so a guest can keep `/sdcard` while
hiding cards and drives.

`lfa usb storage --json` prints the same data for scripts. If
`/storage/<VOLUME-ID>` is readable but not writable, the mode column says
`ro`; proot cannot enforce read-only binds, so LFA warns instead of
pretending. Unplugging the card removes the directory contents, exactly
as on a desktop.

If `/storage/<VOLUME-ID>` is denied (some Android builds restrict it),
there is no filesystem path for the app to bind. Use `termux-storage-get
FILE` (opens Android's picker and copies one file into Termux) or copy
with the Files app to internal storage, then bind that. `/mnt/media_rw`
is root/media_rw-only and unusable from Termux.

## Raw block devices (`dd`, Ventoy, Etcher)

The card is a block device. Android's `vold` mounts it from
`/dev/block/vold/public:8,65`. That node belongs to `vold` and `init`; an
unprivileged app is refused at three separate doors:

1. `/dev/block` is not searchable for apps, so the node has no path.
2. Its mode is `0660 root:media_rw`, and even with the group the node is not
   in the app's mount namespace.
3. SELinux labels the app domain `untrusted_app`, which cannot open
   `block_device`.

`lfa usb block` shows all of this for the card in front of you:

```bash
lfa usb block
# VOLUME       BACKING DEVICE                   FS     RAW
# CABC-1701    /dev/block/vold/public:8,65       vfat   no
#
#   CABC-1701: /dev/block/vold/public:8,65 is not in this app's namespace (root needed)
#
# No root: Android keeps block devices for vold/init. Card *files* are
# still fully usable through Android's mount (lfa usb storage).
```

LFA does not fake the device. A simulated `/dev/sdb1` would make `dd`,
`Ventoy2Disk` and `Etcher` report success while writing to a plain file, and
the card would stay untouched. Directory access through `lfa usb storage`
works. Raw block access is not available here, and the command says so.

### With root

If `su` works, the node is reachable and LFA writes and verifies images:

```bash
lfa usb block write ventoy.img -v CABC-1701          # plan only
lfa usb block write ventoy.img -v CABC-1701 --yes    # unmount, dd, read back
```

It unmounts the volume with `sm`, writes with `dd conv=fsync`, reads the same
number of bytes back, compares SHA-256, and remounts. On a non-rooted phone
this exits `3` and prints why.

Even with root, the write happens in Termux. Proot's `/dev` is a synthetic
tree, so a guest session cannot see `/dev/block`. If you want
the writer inside the guest, bind the node in from Termux as root
(`su -c 'mount --bind /dev/block/vold/public:8,65 ...'`) and start the
session with that bind.

### Without root: talk to the reader directly

The kernel's block node is one route to the sectors. Another is to speak USB
Mass Storage directly. Apps like EtchDroid flash drives on unrooted phones by
asking Android to detach its `usb-storage` driver from the reader, then
sending USB Mass Storage Bulk-Only Transport (BOT) commands over the
descriptor `termux-usb` handed over. No `/dev` node is involved.

LFA does the same:

```bash
lfa usb bot --probe          # read-only: INQUIRY, capacity, sector 0
lfa usb bot --probe --json   # same, for scripts
lfa usb bot --write ventoy.img --yes
```

`--probe` prints what the card actually is and whether a raw write is
possible on this phone:

```
Device:   Generic  Mass Storage Device (rev ...)
Capacity: 7.4G in 15523840 blocks of 512 bytes
Sector 0: MBR table, signature 0xaa55
          #1 type 0x07 start 2048 (1.0M) size 7.4G
RAW WRITE: possible without root through this transport
```

`--write` writes in 1 MiB chunks with `WRITE(10)`, flushes with
`SYNCHRONIZE CACHE(10)`, then reads the same byte range back and compares
it, so a truncated or refused transfer cannot pass as success.

Things to know:

- While the command runs, Android's mount of the card is gone: it will
  disappear from `/storage` and from `lfa usb storage`. Only one owner can
  have the device, so this cannot be avoided. Replug the reader afterwards
  and Android mounts it again.
- The detach is a permission the Android USB host API grants to the app that
  owns the descriptor. If a ROM refuses it, the probe fails with the exact
  errno (`EBUSY`, `EPERM`).
- `--write` always needs `--yes`; without it the tool only explains what it
  would erase. There is no dry-run that writes part of an image.
- Do not run `--write` while the card is mounted and in use. LFA detaches the
  driver, so vold cannot flush anything after that point.

If the detach is refused, the options are `lfa usb block` with root, or a PC
for the one-time Ventoy install.

### From a desktop session: the card as an image file

The guest cannot have `/dev/sdb`: proot has no block layer, no `mknod`, no
`/dev/loop*` and no `mount(2)`. It can have the card's bytes as a file, and
the real tools accept files:

```bash
lfa usb bot --export ~/card.img      # read-only, sparse
lfa shell -i ubuntu-5623

fdisk -l ~/card.img                  # real fdisk, real partition table
sfdisk ~/card.img < layout           # repartition
mkfs.vfat -F32 ~/card.img            # format the image, not the card
dd if=file.bin of=~/card.img bs=1M conv=notrunc seek=2048
fsck.vfat ~/card.img

exit
lfa usb bot --import ~/card.img --yes   # write back only changed chunks
```

`--export` writes a sparse file: 1 MiB chunks that are entirely zero become
holes, so a mostly empty 8 GB card costs a few MB on disk. Reading the card
still takes minutes over USB.

`--import` compares each 1 MiB chunk with the card and writes only the ones
that differ, then reads those back to confirm. A small edit writes a small
amount; a brand-new image writes everything.

This works with `fdisk`, `sfdisk`, `parted`, `mkfs.*` (files are valid
targets), `dd`, `fsck`, `debugfs` and byte patching. It does not work with
`losetup`, `mount -o loop`, or installers that insist on `S_ISBLK`
(Ventoy2Disk), because those need a kernel block device.

### Checking an existing Ventoy card

`lfa usb bot --probe` reads each partition's boot sector, so the report
names the filesystem and the volume label:

```
#1 type 0x07 start 2048      size 7.4G bootable FAT32 "NO NAME"
#2 type 0xef start 15540224  size 32.0M FAT16 "VTOYEFI"
This card already has Ventoy: put ISOs on the data partition (/mnt/card).
```

`VTOYEFI` is the 32 MB partition Ventoy creates. When it is present the card
is already bootable and nothing needs flashing. Check the data partition's
filesystem: a FAT32 partition cannot hold an ISO larger than 4 GiB, so such a
card needs small ISOs, or a reinstall with Ventoy's default exFAT (a PC job,
since the installer wants a block device).

A Bulk-Only session unbinds `usb-storage`, and the driver core only looks
again when the device re-enumerates. LFA asks for a USB reset afterwards and
reports whether Android remounted the card; if it did not, replug the reader.

### Ventoy without raw writes

Copying ISOs onto an existing Ventoy card works without root, because the
data partition is the volume Android mounts:

```bash
cp ubuntu.iso /media/CABC-1701/    # or /mnt/card
sync
```

Creating or updating Ventoy needs the card's boot sectors, so it is a PC job
(`Ventoy2Disk.sh -i /dev/sdX`) or a rooted-phone job. Ventoy boots from its
own MBR/GPT code, and no userspace tool can replace that.

## Raw descriptor mode: `lfa usb exec`

If the preload cannot be built for a guest, or you want the smallest possible
surface, `lfa usb exec` still forwards the descriptor without any filesystem
changes:

```bash
lfa usb exec 001/002 -i ubuntu -- lfa-usb desc
lfa usb exec 001/002 -i ubuntu -- python3 -c \
  'import os; print("fd", os.environ["TERMUX_USB_FD"])'
```

Guest helper `lfa-usb`:

```
lfa-usb list                 same as lsusb
lfa-usb info BUS DEV         cached descriptor fields
lfa-usb status               bridge and fd state
lfa-usb fd                   print TERMUX_USB_FD
lfa-usb run CMD [args]       run with the inherited fd
lfa-usb desc [FD]            read descriptors from FD
lfa-usb path BUS DEV         print the Android device path
```

`lfa-usb desc` performs raw `USBDEVFS_CONTROL` ioctls and needs neither libusb
nor udev, which is why it works in minbase distros.

## Where the data lives

`lfa usb refresh` writes into `$PREFIX/tmp/lfa-usb`. Every LFA guest sees that
directory as `/tmp/lfa-usb` because proot uses `--shared-tmp`:

```
devices.json    raw `termux-usb -l` output
devices.tsv     bus, dev, path, VID, PID, USB version, class, subclass,
                protocol, manufacturer, product, serial, interfaces, source
sys/BUS-DEV/    small files shaped like sysfs (busnum, idVendor, ...)
scan-*.json     full descriptors from `lfa usb scan`
scan-*.tsv      one-line form of the same descriptors
prep-*.json     descriptors read by the last attach session
session-sys/    sysfs tree bound over /sys/bus/usb/devices by attach
state.env       USB_COUNT, USB_UPDATED, USB_SOURCE
events.log      add/remove lines from `lfa usb watch`
```

`lfa usb enable` also creates `/run/lfa-usb -> /tmp/lfa-usb` in the guest so
scripts have a stable-looking path. The path is a symlink, not a mount.

Preload builds are cached in `~/.cache/linux-for-android/usb/build/`. The
descriptor cache lives in `~/.cache/linux-for-android/usb/`. It is keyed by
bus and device number. Bus and device numbers are reused when devices are
swapped, so run `lfa usb scan` again after replacing a device if you need
fresh strings.

## One device at a time

A session maps one device. Termux:API grants one descriptor per `termux-usb`
invocation, and Android permissions are per device. Run two sessions from two
Termux shells if you need two devices; `lfa usb watch` still shows all of them.

## Security

- Android grants USB access per app, per device, per connection. LFA cannot
  bypass that dialog.
- Sessions run as the desktop user by default. `--root` is explicit for a
  reason: a USB device is untrusted input, and a malicious one can exploit a
  buggy driver or program.
- Everyone in the guest can read `/tmp/lfa-usb`, including serial numbers.
  Do not put secrets in the bridge directory.
- The callback, descriptor reader, preload source and tty bridge are plain
  files you can read: `$PREFIX/bin/lfa-usb-callback`, `lib/usb-desc.py`,
  `lib/lfa-usb-node.c` and `lib/lfa-usb-tty.py`.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `termux-usb is not installed` | `lfa android install`, then reopen Termux |
| `cannot export a USB descriptor (-E)` | `termux-api-package` is older than 0.57. Run `pkg upgrade termux-api` |
| `termux-usb returned nothing` | Termux:API app was killed or is asleep. Open it once, run `lfa android test` |
| `Permission denied` during `scan` | You dismissed the Android dialog, or the app lost access. Replug the device and retry |
| `No USB devices are visible` | No OTG adapter, device is charge-only, or Android did not enumerate it. Try a powered hub |
| `ID ----:----` in `lsusb` | Live list works, descriptors are not cached. Run `lfa usb scan` |
| `usbfs preload could not be built` | `pkg install clang`, then `lfa usb enable -i NAME` again, or use `lfa usb exec` |
| `lsusb` prints nothing in a session | the command ran outside `lfa usb attach`, or the preload/sysfs is missing. Check `lfa usb status` |
| `Couldn't open device` / `USBDEVFS_CONTROL failed: Bad file descriptor` even though `FD` is set | a login shell marks inherited descriptors close-on-exec, so the device fd dies in every child. Fixed by the preload clearing the flag on `execve`; run `./install_linux.sh` → 12 after pulling |
| Saving session output | redirect both streams, e.g. `lfa usb attach -- lsusb > log 2>&1`; Termux:API captures stdout in a pipe, so a session keeps it on the terminal unless both are redirected |
| `lsusb -t` is empty | there is no root hub in the synthetic tree; use `lsusb` or `lsusb -v` |
| `held by a kernel driver and this kernel refuses to detach it` | Android bound `cdc_acm`/`usb-storage` and the kernel denied the detach. Unplug, use the native USB bootloader port, root, or a board without that driver |
| `esptool: command not found` | `lfa usb flash --install` |
| Flashing stops at "connecting" | Hold BOOT while plugging in, or check that the bridge picked the right chip (`lfa-usb-tty` prints it) |
| Device works in Termux but not in a plain guest shell | Use `lfa usb attach`; a shell started with `lfa shell` has no inherited descriptor |
| Device disappears after a while | Android power management closed it, or the OTG cable lost contact. `lfa usb watch` shows removals |

## Testing

The host suite fakes `termux-usb` and `proot-distro` and checks enumeration,
the bridge files, the descriptor cache, guest `lsusb`, `lfa-usb`, `exec`,
`attach`, `tty`, `flash`, `watch`, enable/disable, missing clients and
malformed output. The descriptor parser and the serial bridge have self-tests
that need no hardware, including FTDI divisor encoding (9600 and 115200),
modem-control requests, and stripping multiple status-prefixed records from
one bulk-IN URB:

```bash
python3 lib/usb-desc.py --selftest
python3 lib/lfa-usb-tty.py --selftest
```

The preload can also be checked without a device: opening a mapped path must
return a duplicate of the supplied descriptor. The host suite does this with
a regular file standing in for the usbfs descriptor, plus a fake sysfs tree
and the real libusb/lsusb from the host.

Real hardware still needs a device test: connect a known stick or keyboard,
run `lfa usb scan`, then `lfa usb attach DEV -- lsusb -v` and compare the
output with a PC. Flashing a board is the other end-to-end check. Neither is
claimed here until it has been run on a phone.
