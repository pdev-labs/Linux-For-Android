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
lfa adb status          # version, server, device, SDK, shell uid, guest state
lfa adb connect         # reconnect to the saved port
lfa adb reconnect       # saved port first, then mDNS discovery
lfa adb shell           # real adb shell on the saved device
lfa adb shell id        # one command, same shell user
lfa adb repl            # interactive adb shell
lfa adb doctor          # explain what is wrong
lfa adb doctor --fix    # restart the server and reconnect
lfa adb disconnect      # drop the connection and forget the port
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
  `ADB_SERVER_SOCKET=tcp:127.0.0.1:5037`;
- shares the Termux adb key with the guest user, for the case where a guest
  process starts a server of its own;
- leaves Termux's adb as the server. The guest `adb` is a client only.

Open a new desktop terminal, then:

```bash
adb devices
adb install ~/app.apk
```

`ADB_SERVER_SOCKET` is a normal adb environment variable. Any adb in the
guest can use it. If the hook is not loaded (a non-login shell, an old
terminal), export it by hand:

```bash
export ADB_SERVER_SOCKET=tcp:127.0.0.1:5037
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
`ADB_SERVER_SOCKET=tcp:127.0.0.1:5037`. Check with `lfa adb guest status`.

**Multiple devices**
`lfa adb` uses the saved wireless serial, then `127.0.0.1:5555`, then the
first non-emulator device. Plain `adb -s SERIAL` still selects explicitly.

## Limits of the no-PC path

Wireless debugging is a developer setting, not a general remote-access
feature. It is off after reboot, the port rotates, and some OEMs disable
pairing on the same phone or block loopback. When loopback fails, use the LAN
IP; when the OEM blocks wireless pairing entirely, the USB `adb tcpip 5555`
route from a PC is the fallback. No part of `lfa adb` fakes those controls.
