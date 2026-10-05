# ::another_rtc::audio:: - Tcl 9 bindings for rtc-ma

A thin Tcl 9 wrapper over `include/rtcma.h`. Configuration and
lifecycle only - the data path stays entirely C-side, so there are no
Tcl trampolines on the audio or RTP hot path.

## Build

libtacky's `deps.mk` builds it (`make another-rtc`, a `MEDIA_BACKEND=another-rtc`
build): the CMake project one directory up compiles `rtcma_tcl.c` against
the another-rtc submodule's `librtcma.a` (Opus inside) and libdatachannel,
and puts `rtcma.so` and `pkgIndex.tcl` into `_build/ext/another_rtc/audio/`;
its RUNPATH is `$ORIGIN/../rtc`, where `libdatachannel.so` sits. The suite
(`tests/`) runs on miniaudio's null backend, through a second module over
`librtcma_testnull.a` that is never installed. Until another-rtc's v0.2 this
was its `ext/rtcma`.

```
lappend auto_path _build/ext/another_rtc/audio
package require another_rtc::audio      ;# 0.1.0
```

## Handles

Commands return int handles, mirroring libdatachannel-tcl's
convention so handles can be passed around like `::another_rtc::rtc::*` track ids.
Two kinds: player handles and capturer handles. The binding
type-checks on lookup, so passing a player handle to a capturer
command raises `RTCMA invalid-handle`.

## Error convention

Every command that maps to a `0/-1` C return:

- Returns `0` as the result on success.
- On failure raises a Tcl error with result `"rtcma error"` and
  `::errorCode {RTCMA failure}`. Wrap in `catch` if you need to
  recover.

Lookups raise `::errorCode {RTCMA invalid-handle}`.

## Interpreter lifetime

The log sink set with `set-log-level` belongs to the interpreter that
set it. When that interpreter is deleted the binding drops the sink
(the logger goes back to stderr at the same level) and the lines still
queued for it, so a line logged later from one of rtc-ma's threads
never reaches a deleted interpreter. Players and capturers are process
handles and outlive the interpreter that made them; destroy them
yourself.

## Commands

### `::another_rtc::audio::enumerate-devices`

Returns a dict `{playback {<entry>...} capture {<entry>...}}` where
each entry is itself a dict:

- `name` (string) - Human-readable, from the active miniaudio backend.
- `default` (bool) - The system default for this direction.
- `id` (string) - Persistable `backend:payload` identifier (see below).

The `id` is plain 7-bit ASCII in the form `<backend>:<payload>`, where
`backend` is the active miniaudio backend (`alsa`, `pulse`,
`coreaudio`, `wasapi`, `dsound`, `winmm`, ...) and `payload` is that
backend's native identifier - a C string for ALSA/Pulse/CoreAudio, a
hex GUID for DirectSound, a decimal integer for WinMM/AAudio, UTF-8
for WASAPI. The string round-trips through JSON, pipes, and SQLite
TEXT without escaping, and equality across enumerations is plain
string equality (matches `ma_device_id_equal`).

Pass an `id` from the dict back as `-device-id` on
`::another_rtc::audio::player::new` / `::another_rtc::audio::capturer::new` / their `reopen`
commands. Persisted ids stay valid across processes and rtc-ma
restarts as long as the same backend is in use; restoring an id with
a different backend tag fails at device-init time.

### `::another_rtc::audio::player::*`

Inbound RTP on a track -> speakers. Owns its own playback audio device.

- `::another_rtc::audio::player::new ?opts?` - Open a playback device and allocate
  state. Options: `-channels` (1 or 2; default 2), `-device-id STRING`,
  `-payload-type` (0 = auto from SDP, else 1..127). Returns a handle.
- `::another_rtc::audio::player::start $p` - Start the audio stream. Idempotent.
- `::another_rtc::audio::player::reopen $p ?-device-id STRING?` - Hot-swap the
  endpoint. Empty/omitted string = system default. Test-then-swap: on
  failure the old device stays running.
- `::another_rtc::audio::player::attach $p $rtc_track` - Bind to a libdatachannel
  track id. Installs `rtcSetMessageCallback`, auto-detects PT and
  decoder channels from SDP.
- `::another_rtc::audio::player::detach $p` - Clear callback + user pointer. Blocks
  until any in-flight callback returns.
- `::another_rtc::audio::player::set-volume $p $volume` - Linear playback gain in
  `[0.0, 1.0]` (0.0 = mute, 1.0 = unity). See "Volume" below.
- `::another_rtc::audio::player::destroy $p` - Implicit detach + free. Invalidates
  the handle.

### `::another_rtc::audio::capturer::*`

Mic -> outbound RTP via `rtcSendMessage`. Owns its own capture audio
device. Never installs any libdatachannel callback.

- `::another_rtc::audio::capturer::new ?opts?` - Open a capture device and allocate
  state. Options: `-channels` (0, 1, or 2; default 0 = mono),
  `-device-id STRING`, `-payload-type` (0 = auto from SDP, else 1..127).
  Returns a handle.
- `::another_rtc::audio::capturer::start $c` - Start the audio stream. Idempotent.
- `::another_rtc::audio::capturer::reopen $c ?-device-id STRING?` - Hot-swap the
  endpoint. Empty/omitted string = system default.
- `::another_rtc::audio::capturer::attach $c $rtc_track` - Bind to a libdatachannel
  track id. Creates an Opus encoder.
- `::another_rtc::audio::capturer::detach $c` - Unbind. Captured audio is dropped.
- `::another_rtc::audio::capturer::set-volume $c $volume` - Linear capture gain in
  `[0.0, 1.0]`. `0.0` zeroes mic PCM *before* the Opus encoder, so it
  mutes on the wire. See "Volume" below.
- `::another_rtc::audio::capturer::destroy $c` - Implicit detach + free.

## Device selection - picking specific endpoints

```tcl
package require another_rtc::audio

set devs [::another_rtc::audio::enumerate-devices]

# Pick a playback endpoint by name.
set pb_id ""
foreach entry [dict get $devs playback] {
    if {[dict get $entry name] eq "USB Headphones"} {
        set pb_id [dict get $entry id]
        break
    }
}

# Pick the default mic.
set cap_id ""
foreach entry [dict get $devs capture] {
    if {[dict get $entry default]} {
        set cap_id [dict get $entry id]
        break
    }
}

# Pin at construction.
set p [::another_rtc::audio::player::new   -channels 2 -device-id $pb_id]
set c [::another_rtc::audio::capturer::new -channels 2 -device-id $cap_id]
```

Omit `-device-id` (or pass an empty string) to use the system default
for that direction. The Player and Capturer open independent hardware
streams - see the top-level README's "Same-card caveat" if you're on
bare ALSA with both sides pinned to the same `hw:N,M`.

## Volume

```tcl
::another_rtc::audio::player::set-volume   $p 0.5    ;# -6 dB on playback
::another_rtc::audio::capturer::set-volume $c 0.0    ;# wire-mute the mic
```

Per-instance linear gain in `[0.0, 1.0]`. Out-of-range or NaN values
raise `RTCMA failure` and leave the current gain untouched.

It's a software multiply applied in miniaudio's data callback - no OS
mixer call - so each Player/Capturer carries its own gain even when
two of them point at the same hardware. The setting is preserved
across `reopen`.

## Hot-swap mid-call

```tcl
# Switch playback to whatever the user just picked in a settings UI.
::another_rtc::audio::player::reopen $p -device-id $new_pb_id

# Fall back to system default (e.g. headphones unplugged).
::another_rtc::audio::player::reopen $p -device-id ""
```

Reopen is test-then-swap: if the new device fails to init, the old
one keeps running and the command raises an error. The player /
capturer remains valid and bound either way.

## End-to-end shape

The rtcma side, with the libdatachannel-tcl side sketched in pseudocode
- see [`../rtc/README.md`](../rtc/README.md)
for its actual command surface (`::another_rtc::rtc::pc::*`, `::another_rtc::rtc::track::*`, etc.).

```tcl
package require another_rtc::rtc       ;# libdatachannel-tcl
package require another_rtc::audio

# ... set up a peer connection and an outgoing Opus track via
# ::another_rtc::rtc::pc::new / ::another_rtc::rtc::pc::add-track / etc. ...
set pc      ...
set tr_out  ...

# Outbound mic -> rtc track.
set c [::another_rtc::audio::capturer::new -channels 2]
::another_rtc::audio::capturer::attach $c $tr_out
::another_rtc::audio::capturer::start  $c

# Inbound - bind a Player whenever a track arrives.
set p [::another_rtc::audio::player::new -channels 2]
::another_rtc::rtc::pc::on-track $pc [list apply {{p tr} {
    ::another_rtc::audio::player::attach $p $tr
    ::another_rtc::audio::player::start  $p
}} $p]

# ... drive offer/answer via libdatachannel-tcl as usual ...

# Teardown: detach rtcma handles BEFORE deleting the libdatachannel
# tracks. ::another_rtc::audio::*::destroy implicitly detaches.
::another_rtc::audio::capturer::destroy $c
::another_rtc::audio::player::destroy   $p
::another_rtc::rtc::pc::delete $pc
```

## libdatachannel-tcl coexistence

`::another_rtc::audio::player::attach` installs the C-level
`rtcSetMessageCallback` handler, replacing whatever was there (e.g. a
Tcl trampoline previously set via `::another_rtc::rtc::*::set-message-callback`).
Detach sets the slot to `NULL` - it does **not** restore the previous
callback. If you want Tcl-level message handling on the track after
detach, re-call `::another_rtc::rtc::*::set-message-callback` yourself.

The per-track user pointer (`rtcSet/GetUserPointer`) is used by the
Player while attached. libdatachannel-tcl leaves it free.