# Low-latency Android audio in LFA

`lfa audio` switches guest desktop output from Termux PulseAudio's default
OpenSL ES sink to a dedicated low-latency sink loaded with the Android
AAudio module (`module-aaudio-sink`), with an OpenSL ES `module-sles-sink`
latency fallback. It also provides a repeatable software-path benchmark.

Termux's PulseAudio 17 package on this device already ships both modules:

- `module-aaudio-sink` — Android AAudio output; arguments `sink_name`,
  `latency` (milliseconds), `rate`, `pm` (performance mode `0`, `1` or `2`).
- `module-sles-sink` — OpenSL ES output; arguments `sink_name`, `latency`
  (milliseconds), `rate`.

No package is installed persistently, no native binary is compiled, and no
kernel or ALSA device is created. The Linux guest keeps its normal
PulseAudio connection; only that server's default sink changes while
low-latency mode is active.

## Commands

```bash
lfa audio status                         # read-only preference/server state
lfa audio status --json
lfa audio doctor                         # check pactl, server and modules
lfa audio enable                         # default server, AAudio, 20 ms
lfa audio enable -i ubuntu --latency-ms 10 --rate 48000 --pm 1
lfa audio enable -i ubuntu --backend sles --latency-ms 5
lfa audio apply -i ubuntu                # re-apply a saved preference
lfa audio disable -i ubuntu              # unload and restore previous sink
lfa audio benchmark --json
lfa audio benchmark --backend sles --latency-ms 5 --seconds 1
lfa audio clean                          # unload active sinks, remove runtime
```

`enable` and `on` are synonyms; `disable` and `off` are synonyms. `status`
and `doctor` never change the server.

With no `-i`, the target is the default PulseAudio server (honoring the
`PULSE_SERVER` environment variable if set). With `-i NAME`, the target is
that instance's slot PulseAudio server (`127.0.0.1` or
`127.0.0.1:<4712+N>`). Preferences are saved even when the instance server
is not running yet; `enable` reports that the preference will apply when
the server starts.

## What enable does

```text
pactl load-module module-aaudio-sink sink_name=lfa_lowlat \
      latency=20 rate=48000 pm=1
# fallback when AAudio is missing or fails, or with --backend sles:
pactl load-module module-sles-sink sink_name=lfa_lowlat \
      latency=20 rate=48000
pactl set-default-sink lfa_lowlat
```

- `--backend` is `auto` (default), `aaudio` or `sles`. `auto` tries AAudio
  first and falls back to OpenSL ES when `module-aaudio-sink` is missing or
  fails to load. Explicit `aaudio`/`sles` fails if that module is
  unavailable.
- `--latency-ms` accepts 1-1000 (default `20`); `--rate` accepts
  8000-192000 Hz (default `48000`); `--pm` accepts `0`, `1` or `2` (default
  `1`, low-latency performance mode; SLES does not take `pm`).
- The stream is stereo `s16le`. The module's configured fixed latency is
  reported by `pactl list sinks` as `configured <N> usec`.
- The previous default sink is saved and restored on `disable`, when the
  current default is still `lfa_lowlat`. Only the recorded module ID is
  unloaded; other sinks, streams and servers are untouched.
- Repeating `enable` with the same options is idempotent. Changing options
  unloads the old recorded module, restores the old default, then loads the
  new configuration. A failed load rolls back the saved preference.
- `--save-only` (or `--no-apply`) saves the preference without touching the
  server. `disable` removes both the active sink and the saved preference.
- Starting an instance desktop re-applies its saved preference after the
  slot PulseAudio server starts; stopping that desktop removes its runtime
  state so the next start is clean. The `lfa audio` CLI, generated
  `start-linux`/`stop-linux` and slot hooks all use the same state files.

## Benchmark and honest limits

`lfa audio benchmark` loads a temporary uniquely named sink with the
requested backend, plays silent stereo `s16le` PCM through `paplay` for
`--seconds N` (default `1`, range 1-30), reads the configured fixed latency
from `pactl list sinks`, then unloads the temporary sink. It never changes
the default sink. JSON fields include `backend`, `fallback`,
`configured_latency_us`, `silence_bytes`, `wall_ms` and `playback_ok`.

The benchmark measures the **software buffer configuration and playback
completion**, not acoustic latency through the phone speaker, headset or
Bluetooth path. Do not read it as a promise of 20-40 ms end-to-end; actual
output latency depends on Android's audio HAL, the active route, AAudio
performance mode, CPU load and the guest's PulseAudio buffering.

Other honest limits:

- This is a userspace PulseAudio sink module, not a kernel/ALSA driver and
  not a new audio server. PipeWire is not installed on the test phone; the
  feature detects `pipewire`/`pipewire-pulse`/`pw-cli` for information but
  uses the PulseAudio AAudio path that Termux actually provides. The
  existing TCP PulseAudio path remains the fallback.
- The guest connects to the PulseAudio server as before; low-latency mode
  changes that server's default output sink. Applications that explicitly
  pin a different device keep their device.
- The microphone path is separate (`lfa microphone`); this does not add
  microphone capture or a kernel device. Low-latency mode is opt-in and
  survives only as a saved preference under `$PREFIX/var/lib/lfa/audio`.
- On the test phone the phone speaker/AAudio route was exercised with
  short silent PCM; acoustic latency and Bluetooth/wired headset behavior
  were not measured.

## Files

```text
$PREFIX/var/lib/lfa/audio/default.conf             preference (0600, dir 0700)
$PREFIX/var/lib/lfa/audio/instance-<name>.conf     per-instance preference
$PREFIX/tmp/lfa-audio/default.conf                 active module/sink (0600)
$PREFIX/tmp/lfa-audio/instance-<name>.conf         active slot state (0600)
$PREFIX/tmp/lfa-audio/default.log                  module load attempts/log
$PREFIX/tmp/lfa-audio/instance-<name>.log          slot log
```

Override the directories with `LFA_AUDIO_CONFIG_DIR` and `LFA_AUDIO_DIR`.
Runtime files live under the shared `/tmp/lfa-audio` view in guests;
preferences are host-side. `lfa audio clean` unloads tracked sinks and
removes the runtime directory while preserving saved preferences.
