# Hardware video decode

This directory contains the two halves of the MediaCodec VA-API bridge:

- `daemon/` runs in Termux and drives Android's `MediaCodec` decoders through
  the NDK. It listens on a Unix socket under `$TMPDIR/termux-va/`.
- `vaapi/` is a libva driver loaded inside the Linux container. It turns VA-API
  decode calls into the daemon protocol and copies the decoded NV12 frames into
  VA surfaces.

The container shares Termux's temporary directory (`proot-distro --shared-tmp`
does this), so the daemon socket is visible as
`/tmp/termux-va/termux-va.sock` inside the guest.

```
mpv / ffmpeg / VLC
        |
      libva
        |
  lfa_codec_drv_video.so          (container)
        |
  /tmp/termux-va/termux-va.sock   (shared tmp)
        |
  termux-va daemon                (Termux)
        |
  Android MediaCodec
```

## What works

Decode is implemented for H.264 (Constrained Baseline, Main, High), HEVC Main,
VP9 Profile 0, and VP8. Output is NV12. The driver also implements
`vaDeriveImage`, `vaCreateImage`, `vaGetImage`, and `vaMapBuffer`, which is the
path mpv and ffmpeg use for `vaapi-copy` / `hwdownload`.

The bridge does not provide a DRM render node or zero-copy dmabuf export. On
devices where the container cannot open `/dev/dri`, `vaExportSurfaceHandle`
cannot hand a surface to a GPU consumer. That means Chromium and Firefox still
fall back to software decode. Media players using the copy path are the
supported target.

## Build

The daemon is built by Termux's clang:

```sh
make -C daemon
```

The driver is built inside the container with `libva-dev`, `libdrm-dev`,
`build-essential`, `pkg-config`, and `python3`:

```sh
make -C vaapi gen     # regenerate the vtable for the container's libva
make -C vaapi
make -C vaapi install # /usr/local/lib/lfa-codec/dri/lfa_codec_drv_video.so
```

`lfa codec enable -i NAME` (or `lfa codec enable --all`) runs both steps for
you.

## Runtime environment

The container-side consumer needs:

```sh
LIBVA_DRIVER_NAME=lfa_codec
LIBVA_DRIVERS_PATH=/usr/local/lib/lfa-codec/dri
DMD_ENDPOINT=unix:/tmp/termux-va/termux-va.sock
```

`lfa codec play FILE` sets these and starts mpv with `--hwdec=vaapi-copy`.

## Provenance and licenses

`daemon/termux-va.c` and `common/tva_protocol.h` come from
[lfdevs/termux-va](https://github.com/lfdevs/termux-va), which is GPL-3.0. The
files keep their upstream copyright and modification notices. LFA is also
GPL-3.0, so the combined work is distributed under the same license.

`vaapi/` comes from the socket-based VA-API proxy driver in
[Re-s/droidspaces-media-decode](https://github.com/Re-s/droidspaces-media-decode)
(commit before the V4L2 rewrite), which is Apache-2.0. The license text is in
`vaapi/LICENSE`. Apache-2.0 is compatible with GPL-3.0; the combined work is
distributed under GPL-3.0.

The LFA changes are limited to the build layout, the driver name and version
string, and the `lfa codec` integration.
