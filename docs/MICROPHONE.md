# Android microphone in LFA

`lfa microphone` (alias `lfa mic`) gives Linux guests the phone's own
microphone as a **PulseAudio source** and can also record microphone clips.
The live path uses `scrcpy --audio-source=mic` over a paired adb connection;
when adb/scrcpy is unavailable, `lfa microphone record` falls back to the
Termux:API `termux-microphone-record` recorder.

There are two honest layers:

- **Live source**: `scrcpy --no-video --audio-source=mic --no-playback
  --require-audio --record=<fifo> --record-format=mkv` captures the real
  Android microphone through the framework. `ffmpeg` decodes the Matroska
  audio to raw `s16le` PCM and `pactl load-module module-pipe-source` exposes
  it to PulseAudio as the source `lfa_microphone`.
- **Recording fallback**: `lfa microphone record` prefers the same live
  scrcpy audio capture when adb/scrcpy/ffmpeg are ready. Without a paired adb
  device it uses `termux-microphone-record` (AAC in an `.m4a` temp file) and
  converts to the requested output with `ffmpeg` when needed.

This is **not a kernel microphone**, ALSA `hw` device or Android VpnService.
Everything runs as the Termux user under `$PREFIX/tmp/lfa-microphone`
(override `LFA_MICROPHONE_DIR`), which guests see as `/tmp/lfa-microphone`
because LFA launches proot with `--shared-tmp`.

## Requirements

- `scrcpy` and `ffmpeg` in Termux: `pkg install scrcpy ffmpeg`.
- `pactl` from `pkg install pulseaudio` and a running PulseAudio server on the
  target (the default Termux server or the selected instance's slot server).
- A paired adb connection to the phone itself for the live source: enable
  **Developer options > Wireless debugging**, then run `lfa adb pair`.
  `lfa adb status` should show a device. `lfa microphone start` refuses
  without pairing and points to `lfa microphone record` for the fallback.
- For the recording fallback: the Termux:API app and
  `pkg install termux-api` (`termux-microphone-record`).
- The microphone must not be blocked by another app; Android's privacy
  indicator appears while capturing.

## Live PulseAudio source

```bash
lfa mic doctor                         # check adb/scrcpy/ffmpeg/pactl/PulseAudio
lfa mic start                          # default PulseAudio server
lfa mic start -i ubuntu                # load into ubuntu's slot PulseAudio server
lfa mic start --source mic --rate 48000 --channels 1 --bit-rate 128000
lfa mic status                         # text; add --json for structured state
lfa mic stop
```

`start` runs, with `-i NAME` using that instance's slot `PULSE_SERVER`:

```text
scrcpy --serial <paired-adb-serial> --no-video --audio-source=mic \
       --no-playback --require-audio --audio-bit-rate=128000 \
       --audio-buffer=50 --record=<dir>/mic.fifo --record-format=mkv
ffmpeg -hide_banner -loglevel warning -fflags nobuffer -f matroska \
       -i <dir>/mic.fifo -vn -f s16le -ar 48000 -ac 1 <dir>/pcm.fifo
pactl load-module module-pipe-source source_name=lfa_microphone \
      file=<dir>/pcm.fifo format=s16le rate=48000 channels=1
```

`module-pipe-source` creates `pcm.fifo` itself, so LFA removes any old one
before loading. It also saves the previous default source and switches the
default to `lfa_microphone` while running; `stop` unloads the module and
restores the previous default if it is still the LFA source. Other audio
sources and servers are untouched. `start` refuses if fast tools or a
PulseAudio server are missing, and cleans up the module if the pipeline dies
during startup.

Available `--source` values mirror scrcpy: `mic` (default), `mic-unprocessed`,
`mic-camcorder`, `mic-voice-recognition` and `mic-voice-communication`.
`--rate` accepts 8000-192000 Hz, `--channels` 1 or 2, `--bit-rate`
6000-510000 bits/s, and `--buffer-ms` 5-2000 ms.

Inside a guest connected to that PulseAudio server (for example the desktop
opened with `lfa start -i ubuntu`):

```bash
pactl list short sources | grep lfa_microphone
parecord --device=lfa_microphone --format=s16le --rate=48000 --channels=1 \
         --file-format=wav /tmp/lfa-microphone/test.wav
```

Applications that use PulseAudio/ALSA-pulse pick the default source and use
the phone microphone. The source is on-demand: the PCM FIFO pair may wait
until a guest starts reading before audio flows, and `status` reports the
pipeline as running while scrcpy/ffmpeg stay alive.

`lfa mic stop` sends TERM only to the recorded runner process group, unloads
the recorded PulseAudio module ID, restores the previous default source when
appropriate, and removes the PID/FIFO/state files. The log stays for
diagnosis; `lfa mic clean` removes the whole temp directory.

## Recording and Termux:API fallback

```bash
lfa mic record ~/voice.wav --seconds 5
lfa mic record --json --seconds 1 ~/clip.wav
lfa mic record --termux-api ~/voice.m4a --seconds 5
lfa mic record --scrcpy ~/must-use-live.wav --seconds 1
```

By default `record` tries the live scrcpy path first (`--audio-source=mic`,
`--no-video`, `--no-playback`, `--require-audio`, Matroska FIFO/record) and
converts with `ffmpeg` to the requested file. If adb pairing or scrcpy is
missing, or the live attempt fails, it falls back to Termux:API unless
`--scrcpy`/`--no-fallback` was given. `--termux-api` forces the fallback.

The fallback calls:

```text
termux-microphone-record -f <temp>.m4a -l <seconds> -e aac -b 128 \
                         -r <rate> -c <channels>
termux-microphone-record -i      # wait until isRecording is false
ffmpeg -i <temp>.m4a -ar <rate> -ac <channels> <OUT>
```

Outputs ending in `.m4a`, `.aac`, `.3gp` or `.mp4` are moved directly
without `ffmpeg`; other formats (including the default `.wav`) need `ffmpeg`.
A failed capture removes only its temp/output file so an empty file is never
left behind. `--json` prints a receipt with `path`, `bytes`, `sha256`,
`method` (`scrcpy` or `termux-api`), `seconds`, `rate`, `channels` and
`audio_source`.

The default output path is `$PREFIX/tmp/lfa-microphone/record-*.wav`.

## Status and diagnostics

```bash
lfa mic status
lfa mic status --json
lfa mic doctor
lfa mic doctor -i ubuntu
```

`status` shows `scrcpy`, `ffmpeg`, `pactl`, the target PulseAudio server,
the paired adb device, Termux:API fallback availability, live pipeline PID
and module/source/stream values, plus the honest limit. `doctor` checks the
live prerequisites and reports missing tools or unpaired adb with the next
command; it returns non-zero if the live path is not ready. The Termux:API
fallback being available is reported separately.

## Files

```text
$PREFIX/tmp/lfa-microphone/state.conf      target/server/module/default (0600)
$PREFIX/tmp/lfa-microphone/source.pid      runner PID + /proc start time
$PREFIX/tmp/lfa-microphone/grouped         process-group marker
$PREFIX/tmp/lfa-microphone/runner.sh       generated pipeline runner
$PREFIX/tmp/lfa-microphone/mic.fifo        scrcpy -> ffmpeg FIFO
$PREFIX/tmp/lfa-microphone/pcm.fifo        module-pipe-source FIFO
$PREFIX/tmp/lfa-microphone/source.log      scrcpy/ffmpeg log
$PREFIX/tmp/lfa-microphone/record.log      live record log
$PREFIX/tmp/lfa-microphone/record-api.log  Termux:API record log
```

## Honest limits

- The live source is a **userspace PulseAudio source** backed by scrcpy and
  ffmpeg. It is not a kernel/ALSA microphone device, needs a running
  PulseAudio server, and Android's capture rules still apply. Live audio
  requires a paired adb device (`lfa adb pair`), scrcpy and ffmpeg; on this
  project's test phone adb was not paired, so live capture/pairing remains a
  device check while the pipeline is host-verified with fakes and the
  fallback is phone-verified.
- `lfa microphone record` fallback uses the Termux:API app and permitted
  Android microphone access; it records a file and cannot replace the live
  PulseAudio source for real-time input.
- Starting a source on an instance (`-i NAME`) requires that instance's slot
  PulseAudio server to be running; LFA does not start or kill other audio
  servers for you. Userspace networking is not involved; this feature does
  not open TUN/TAP, need root, install packages, or change Termux's sshd.
- Host tests fake scrcpy/ffmpeg/pactl/adb/Termux:API. Real phone verification
  covers the Termux:API recording fallback and diagnostics; real paired adb
  scrcpy microphone capture must be run once a device is paired.
