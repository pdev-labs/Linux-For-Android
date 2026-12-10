# Android adb control

`lfa adb` turns the phone into its own adb host. The real adb server runs in
Termux and talks to the phone's own Wireless debugging, so you get the normal
`adb` command without a PC, a cable, or a second device. The Linux guest can
use the same server, opt-in, from the desktop terminal.

This is the same `adb` binary and the same server protocol Android Studio
uses. `lfa` only handles pairing, saving the port, starting the server, and
pointing the guest at it.

## Requirements

- **Android 11 or newer:** Wireless debugging, no PC needed.
- **Android 5 to 10:** no in-phone pairing dialog. Connect the phone to a PC
  once with USB debugging enabled and run `adb tcpip 5555`. After that,
  `lfa adb connect 127.0.0.1 5555` works until the phone reboots.
- **Wired USB (OTG):** optional. Needs Termux and Termux:API from F-Droid and
  the `termux-adb` engine; `lfa adb otg setup` explains and installs it.
- Termux `android-tools` (`pkg install android-tools`). `lfa adb setup`
  installs it when it is missing.

## Pair once

1. Open **Developer options > Wireless debugging**.
2. Tap **Pair device with pairing code**. The dialog shows a pairing port and
   a six-digit code. Leave it open.
3. Run:

```bash
lfa adb setup
```

`setup` asks for the pairing port and the code, pairs, then asks for the
connect port from the main Wireless debugging screen. In a script:

```bash
lfa adb pair --port 37000 --code 123456 --connect-port 41000
```

`lfa adb pair` does not print or save the code. The saved file is
`~/.config/lfa/adb.conf`, mode `0600`, and contains the host, the connect
port, the serial, and the autostart flags. The pairing port and code are not
stored.

The connect port is not the pairing port. They are different numbers, and
both change when Wireless debugging is turned off and on again. If the code
dialog closes before `adb pair` finishes, reopen it; the code is single-use.

`lfa adb pair` also discovers the connect port through mDNS when the network
allows it. If discovery is blocked, pass `--connect-port` or enter the port
when asked.

## Everyday use

Once paired, plain adb works in Termux:

```bash
adb devices
adb shell
adb install app.apk
adb logcat
adb push file /sdcard/Download/
adb forward tcp:8080 tcp:8080
```

`lfa` adds the recovery commands around it:

```bash
lfa adb status          # version, engine, devices, ports, guest state
lfa adb devices         # real adb list, each device tagged [usb] or [wireless]
lfa adb connect         # reconnect to the saved port
lfa adb reconnect       # saved port first, then mDNS discovery
lfa adb shell           # real adb shell on the saved device
lfa adb shell id        # one command, same shell user
lfa adb shell -s SERIAL # pick a device when several are attached
lfa adb repl            # interactive adb shell
lfa adb doctor          # explain what is wrong
lfa adb doctor --fix    # restart the selected engine and reconnect
lfa adb disconnect      # drop the connection and forget the port
lfa adb port 5038       # move the server off a busy port (persisted)
lfa adb otg on|off      # wired USB auto-search on/off
lfa adb autostart off   # do not connect when start-linux runs
lfa adb menu            # menu 15 in the manager
```

Wireless debugging turns itself off after a reboot, and the phone rotates the
port. After a reboot, open Wireless debugging and run `lfa adb reconnect`.

### Same phone, loopback or LAN

The phone is both the adb host and the target. Many devices accept
`127.0.0.1:<port>` because Wireless debugging listens on all interfaces. Some
OEM builds bind only to the Wi-Fi address; use the phone's LAN IP instead:

```bash
lfa adb pair --host 192.168.1.50 --port 37000 --code 123456 --connect-port 41000
```

The same host is saved for later reconnects. mDNS discovery may need the LAN
address too.

## Wired USB (OTG) with termux-usb

Wireless needs both devices on the same network and Android 11+. A cable is
more direct: put the target phone on the other end of an OTG adapter and run
the same real `adb` from Termux. Android does not let a normal app open
`/dev/bus/usb`, so LFA uses Termux:API's `termux-usb` to get a file descriptor
for the device and the optional `termux-adb` engine to speak adb over it.

There is one server either way. `stock` is the `android-tools` adb and handles
wireless. `termux-adb` is a drop-in adb build that also enumerates through
`termux-usb`. Both listen on the same port, so wireless keeps working when
wired mode is on, and a hub with several targets appears as several devices.

### Setup

```bash
lfa adb otg setup            # check only; prints the pinned installer
lfa adb otg setup --install  # after a typed "yes"
```

`otg setup` never installs the third-party engine by default. With
`--install` it shows the pinned URL, asks for a literal `yes` in an
interactive terminal, downloads that one script, and runs it. It refuses in a
pipe or script. The engine is MIT-licensed from
`github.com/nohajc/termux-adb`; LFA does not vendor or patch the binary. Use
Termux and Termux:API from F-Droid, not Play, or `termux-usb` will be missing
or outdated.

The install script adds the termux-adb apt repository and installs
`termux-adb` and `termux-fastboot`. Future updates come with `pkg upgrade`.

### Enable once, then just plug in

```bash
lfa adb otg on
```

This switches the server to `termux-adb`, remembers the choice in
`~/.config/lfa/adb.conf`, and starts automatic discovery. From then on,
plugging the target in is enough: accept the Android **USB permission**
dialog for Termux, then accept the **RSA key** prompt on the target. The target
shows up in `adb devices` on its own. No adb command, no `lfa` command.

"Automatic" means no commands to type, not no taps. Android shows those two
prompts for any app that talks to a USB device, and no app can skip them.

```bash
lfa adb devices
lfa adb otg status      # auto flag, engine, server, USB devices, permission hints
lfa adb otg doctor      # wired-specific checks
lfa adb otg off         # back to the stock wireless server
```

`lfa adb otg off` does not uninstall anything. To remove the engine, use
`pkg uninstall termux-adb`.

### Do I need to keep the screen on?

The server scans USB in the background. The first connection after a reboot
needs the permission dialogs. Replugging usually reuses the approval for that
device. If a device is missing, run `lfa adb otg status`; it lists
`termux-usb -l` so you can see whether Android is exposing the device at all.

### Wireless and wired at the same time

With wired mode on, pair once as usual and both transports share the server:

```bash
lfa adb pair --port 37000 --code 123456 --connect-port 41000
lfa adb devices                 # a USB serial and 127.0.0.1:41000
adb -s SERIAL shell id          # pick one
lfa adb shell -s SERIAL id
```

### When 5037 is taken

Some Android utilities start their own adb server on `127.0.0.1:5037`. LFA
never kills a listener it did not start. It reports the owner and leaves the
process alone; move LFA's server with a persisted port:

```bash
lfa adb port 5038
```

This rewrites the guest hook and the guarded `ANDROID_ADB_SERVER_PORT` export
in `~/.bashrc`, so a plain `adb` in a new Termux shell follows the new port.
Open a new shell (or run `hash -r`) for the export to apply in the current one.

## Real adb in the Linux desktop

By default the guest does not get adb. Enable it per instance:

```bash
lfa adb guest on -i ubuntu
```

This is the only command that installs an adb package in the guest. It:

- installs `adb` (Debian/Ubuntu/Kali) or `android-tools` (Fedora, openSUSE,
  Arch, Void, Alpine) with the distro's package manager;
- checks the guest client's protocol version before pointing it at the
  Termux server. adb 1.0.41 (Android 10 era and newer, which includes Debian
  bullseye/bookworm/trixie and Ubuntu 22.04+) matches the Termux server. A
  1.0.40 or older client would kill the newer server, so it refuses unless
  `LFA_ADB_ALLOW_OLD_CLIENT=1` is set;
- writes `/etc/profile.d/zzz-lfa-adb.sh` and a guarded block in the user's
  `~/.bashrc` that export
  `ADB_SERVER_SOCKET=tcp:127.0.0.1:<port>` (5037 unless `lfa adb port`
  changed it);
- shares the Termux adb key with the guest user, for the case where a guest
  process starts a server of its own;
- leaves Termux's adb as the server. The guest `adb` is a client only.

Open a new desktop terminal, then:

```bash
adb devices
adb install ~/app.apk
```

The guest is a client of the Termux server, so it sees whatever that server
sees: wireless devices, and wired OTG devices when `lfa adb otg on` is set.
`adb devices` inside the guest shows both. Nothing extra is installed in the
guest for wired mode.

`ADB_SERVER_SOCKET` is a normal adb environment variable. Any adb in the
guest can use it. If the hook is not loaded (a non-login shell, an old
terminal), export it by hand:

```bash
export ADB_SERVER_SOCKET=tcp:127.0.0.1:5037   # or the lfa adb port value
adb devices
```

Do not run `adb kill-server` inside the guest unless you mean to stop the
Termux server too; both clients talk to the same process. If a guest tool
starts its own server on port 5037, the Termux server loses that socket. Run
`lfa adb doctor --fix` on the Termux side, then reopen the guest terminal.

Turn it off without removing the package:

```bash
lfa adb guest off -i ubuntu
```

Or remove the package as well (it asks first):

```bash
lfa adb guest off -i ubuntu --purge
```

`lfa adb guest status` lists every instance. Termux adb is never modified by
`guest off`.

## What it can and cannot do

`adb shell` runs as the Android **shell** user, uid 2000. That is not root,
even if the LFA guest is root inside proot. It covers:

| Task | Works? |
| --- | --- |
| `adb install`, `adb uninstall`, `adb shell am start` | yes |
| `adb logcat`, `adb bugreport`, `adb shell dumpsys` | yes, subject to shell permissions |
| `adb push`, `adb pull`, `/sdcard` files | yes |
| `adb shell run-as`, debuggable app data | yes, for debuggable builds |
| `adb forward`, `adb reverse`, port forwarding | yes |
| `adb shell pm list packages`, `cmd` services | yes |
| Gradle builds and Android Studio sync | no, that is the host toolchain, not adb |
| Java debugger attach through Studio | no Studio; `jdb`/lldb only with manual setup |
| Layout Inspector, profiler, Studio device explorer | no |
| Root-only paths (`/data/data` of non-debuggable apps) | no |
| `fastboot`, bootloader, partitioning | no |
| Nested emulator inside the guest | no |

The guest bridge (`lfa bridge`) does not change any of this: adb is a TCP
protocol and a shell user, not a kernel capability.

## Security

- Pairing authorises this phone's adb key on this phone. The private key is
  `~/.android/adbkey`; keep it private. `lfa adb guest on` copies it into the
  guest user's home so a guest-started server can authenticate. `guest off`
  removes that copy.
- Anyone who can reach the wireless debugging port and has an authorised key
  can run shell commands as uid 2000. Turn Wireless debugging off when you do
  not need it.
- `lfa adb` never stores the pairing code and does not put it in shell
  history when you use the interactive prompts.
- The adb server listens on localhost only by default. `lfa` does not expose
  it to the LAN.
- Wired mode authorises the target when you accept the RSA prompt. The cable
  carries adb, not storage sharing. Unplug when you are done; the target can
  still be listed until the server rescans.
- `termux-adb` is third-party code. LFA downloads its pinned installer only
  when you pass `--install` and type `yes`, and never runs it non-interactively.
  Review the script or install it yourself if you prefer.

## Troubleshooting

**`adb: no devices/emulators found`**
Run `lfa adb status`. If the port is saved but the device is missing, the
phone rebooted or Wireless debugging was toggled. Open it and run
`lfa adb reconnect`.

**`device offline`**
The pairing key and the connect port are out of step. Turn Wireless debugging
off and on, pair again with a fresh code, then connect with the new port.

**`failed to authenticate to 127.0.0.1:PORT`**
The phone no longer trusts the key, usually after clearing Termux data or
restoring a backup. Run `lfa adb pair` again and accept the new key on the
phone if a dialog appears.

**`Connection refused`**
Wireless debugging is off, or the port changed. `lfa adb doctor` checks the
TCP port, the saved serial, and the guest hooks.

**`adb server version doesn't match this client`**
The distro adb and the Termux adb are different builds. They normally
interoperate; the client only needs to be able to talk to the server. Update
the guest package (`lfa adb guest on` again) or the Termux
`android-tools`. Do not run a second server in the guest.

**The guest says `no devices` but Termux works**
Open a new login shell so `/etc/profile.d/zzz-lfa-adb.sh` loads, or export
`ADB_SERVER_SOCKET=tcp:127.0.0.1:5037` (the port from `lfa adb port`). Check
with `lfa adb guest status`.

**Wired: `lfa adb otg on` says termux-adb is not installed**
Run `lfa adb otg setup` to see the pinned installer, then
`lfa adb otg setup --install` and type `yes`. Install Termux and Termux:API
from F-Droid first.

**Wired: the target never appears**
Run `lfa adb otg status`. If `termux-usb` is missing, install Termux:API.
If the USB list is empty, the cable is charge-only, the target lacks USB
host/accessory support, or the Android USB permission dialog was dismissed.
If `adb devices` shows nothing but the USB list is not empty, accept the RSA
prompt on the target.

**Wired: `socket (13: Permission denied)` on old Android**
On Android 7/8, the Termux app uid is not allowed to open the USB node even
with the fd. `lfa adb otg status` still lists the device; use wireless or a
newer Android for that target. LFA does not fake a kernel permission.

**Port 5037 is held by something else**
`lfa adb status` names the listener as non-adb. Nothing is killed. Run
`lfa adb port 5038` (any free port), then start a new Termux shell so the
export applies.

**Multiple devices**
`lfa adb` uses the saved wireless serial, then `127.0.0.1:5555`, then the
first non-emulator device. `lfa adb devices` tags each one; plain
`adb -s SERIAL` and `lfa adb shell -s SERIAL` still select explicitly.

## Limits of the no-PC path

Wireless debugging is a developer setting, not a general remote-access
feature. It is off after reboot, the port rotates, and some OEMs disable
pairing on the same phone or block loopback. When loopback fails, use the LAN
IP; when the OEM blocks wireless pairing entirely, the USB `adb tcpip 5555`
route from a PC is the fallback. Wired OTG avoids the network entirely, but
still needs a target that exposes USB and, on Android 7/8, a Termux uid that
the kernel lets open the USB node. `lfa adb otg status` says which part is
missing. No part of `lfa adb` fakes those controls.
