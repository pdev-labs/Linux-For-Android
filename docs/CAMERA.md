# Android camera in LFA

`lfa camera` gives Linux guests the phone's own camera as a **V4L2 capture
device**, `/dev/video0`, so ordinary applications can use it for video calls,
recording, photo capture, and computer vision. It also keeps the smaller
Termux:API helpers for still photos, camera metadata, and the LED torch.

There are two honest layers:

- `scrcpy --video-source=camera --record=FIFO` captures the real Android
  camera through the framework. Termux's scrcpy is built without
  `--v4l2-sink`, so its recording goes into a FIFO; ffmpeg decodes that to raw
  YUV420P and a small pump publishes the frames in shared memory.
- `liblfa-camera-v4l2.so` serves those frames to guests as a userspace V4L2
  device.
  It is loaded into guests through `/etc/ld.so.preload` and also serves the
  sysfs entries that libudev/Chromium/Firefox expect.

This is **not a kernel driver** and it does not create a real character device
node. Android does not expose its cameras as kernel V4L2 nodes, and proot
cannot create device nodes. The shim implements the V4L2 API that applications
actually call (MMAP streaming, the common formats, poll, and read), which is
what makes unmodified camera consumers work.

## Requirements

- Android 12 or newer for `scrcpy` camera mirroring.
- The `scrcpy` and `ffmpeg` packages in Termux:
  `pkg install scrcpy ffmpeg`.
- A paired adb connection from Termux to the phone itself. Enable
  **Developer options > Wireless debugging**, then run `lfa adb pair` once.
  `lfa adb status` should show a device.
- For the still-photo and torch commands, the Termux:API app and
  `pkg install termux-api`.
- The camera must not be in use by another app. A capture starts the camera
  each time, so the Android privacy indicator appears.
- Termux's scrcpy does not include `--v4l2-sink`. LFA does not need it: it
  records into a FIFO and uses ffmpeg plus a tiny pump instead.

## Start the stream

```bash
lfa camera start                    # back camera, 1280x720, 30 fps
lfa camera start --camera front     # front camera
lfa camera start --camera 1 --size 640x480 --fps 15
lfa camera start --torch            # LED torch while streaming
lfa camera status
lfa camera stop
```

`lfa camera status` shows the adb device, scrcpy, ffmpeg, the frame pump, the
shim, the server, and the shared frame ring. `lfa camera doctor` checks the same pieces and prints the
next step for anything missing.

The stream defaults to the back camera. A numeric id comes from
`lfa camera info`, which lists every camera and its largest JPEG size.

## Give a guest `/dev/video0`

```bash
lfa camera enable -i ubuntu
```

This installs the shim at `/usr/local/lib/liblfa-camera-v4l2.so`, adds it to
`/etc/ld.so.preload`, creates the sysfs view, and starts the stream. Restart
camera applications in the guest so they load the shim.

Inside the guest:

```bash
ls -l /dev/video0
cat /sys/class/video4linux/video0/name
ffmpeg -f v4l2 -i /dev/video0 -frames:v 1 shot.png
```

`/dev/video0` reports a character device, `driver=lfa-camera`,
`card=Android Camera (LFA)`, and supports MMAP streaming with YUYV, UYVY,
NV12, YUV420, RGB24, and BGR24. Udev/sysfs reads are served from
`/tmp/lfa-camera/sysfs`, which every LFA guest shares as `/tmp/lfa-camera`.

Typical consumers:

- **Chromium and Firefox** — choose "Android Camera (LFA)" in a meeting or
  WebRTC camera picker after restarting the browser.
- **Zoom, Teams, and other desktop clients** — select the camera in the
  application's video settings. They use the same V4L2 interface.
- **OBS, VLC, mpv, GStreamer, OpenCV** — open `/dev/video0` or use the
  application's V4L2 source.
- **ffmpeg** — `ffmpeg -f v4l2 -i /dev/video0 ...` for recording or snapshots.

Some applications enumerate `/dev` with their own syscall loop instead of
libc `opendir()`; those may not see the virtual entry in a directory listing.
They can still open `/dev/video0` directly or use udev/sysfs enumeration. The
shim cannot change a real `/dev` in proot; that is a limit of userspace
interposition.

## Still photos and torch

These use Termux:API directly and do not need adb or scrcpy:

```bash
lfa camera info                  # camera ids, facing, largest JPEG size
lfa camera info --json
lfa camera photo                 # shared /tmp/lfa-camera/photo-*.jpg
lfa camera photo -c 1 ~/front.jpg
lfa camera photo --json          # bytes and SHA-256 receipt
lfa camera photo --open          # open in Android's viewer
lfa camera torch on              # on|off|toggle|status
```

A failed or timed-out capture writes to a temporary file and is removed, so
an empty JPEG is never left behind. The default path is
`$PREFIX/tmp/lfa-camera`, which guests see as `/tmp/lfa-camera`.

## Manage the bridge

```bash
lfa camera status -i ubuntu
lfa camera disable -i ubuntu      # remove the shim and preload line
lfa camera disable -i ubuntu --stop
lfa camera serve start|stop|status
```

`disable` removes only LFA-marked files. An existing non-LFA
`/usr/local/lib/liblfa-camera-v4l2.so` is kept and reported; another
`/etc/ld.so.preload` line is preserved. Captured photos are left in place.

## Files

```text
$PREFIX/tmp/lfa-camera/v4l2.shm        shared frame ring (guest /tmp/lfa-camera)
$PREFIX/tmp/lfa-camera/sysfs/          fake udev-friendly sysfs view
$PREFIX/tmp/lfa-camera/fake-dev/       names used by readdir("/dev")
$PREFIX/tmp/lfa-camera/server.pid      scrcpy server pid
$PREFIX/tmp/lfa-camera/server.log      scrcpy log
$HOME/.config/linux-for-android/camera.conf   last camera/torch state
```

Host shim builds live under `$PREFIX/bin`; guest shims are prebuilt or
compiled inside the guest when `gcc` is available.

The shim honours `LFA_CAMERA_SHM`, `LFA_CAMERA_FAKE_SYSFS`,
`LFA_CAMERA_FAKE_DEV`, and `LFA_CAMERA_DEVICE` for tests. Normal use needs no
environment variables: the guest defaults match the shared `/tmp` paths.

## Honest limits

- **Userspace, not a kernel webcam.** There is no `v4l2loopback` module and no
  real `/dev/video*` character node. The shim is loaded into a process with
  `LD_PRELOAD`; statically linked programs and programs that deliberately
  ignore `/etc/ld.so.preload` cannot see it.
- **One phone camera at a time.** Android gives one client the camera. Stop
  other camera apps, and expect the stream to stop if another app takes it.
- **No raw sensor control.** Resolution and frame rate come from the scrcpy
  camera session; exposure, focus, ISO, and flash are chosen by Android. The
  shim exposes no meaningful V4L2 controls.
- **No `/dev/video` in the kernel.** Applications that require a hardware
  device node, a kernel driver name, or a v4l2loopback-specific ioctl will not
  work.
- **adb is required for live video.** Wireless debugging can turn off after a
  reboot or timeout; reconnect with `lfa adb pair` or `lfa adb reconnect`.
- **Latency and battery.** Encoding, USB/Wi-Fi debugging, decoding, and the
  shared-memory copy all cost CPU and power. Use a smaller size/fps for calls
  on a busy phone.
- **Privacy.** The camera starts when `lfa camera start` runs and stops when
  the server exits. Android still shows its camera indicator/notification.
