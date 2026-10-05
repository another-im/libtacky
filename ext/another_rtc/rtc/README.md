# rtc - Tcl 9 bindings for libdatachannel

A thin Tcl wrapper over [libdatachannel](https://libdatachannel.org/)'s C
API.

## Build

libtacky's `deps.mk` builds it (`make another-rtc`, a `MEDIA_BACKEND=another-rtc`
build): the CMake project one directory up compiles `rtc_runtime.c`,
`rtc_generated.c` and `rtc_special.c` against the libdatachannel the
another-rtc submodule's `make libdatachannel` installed, and puts `rtc.so`,
`pkgIndex.tcl` and `libdatachannel.so*` into `_build/ext/another_rtc/rtc/`.
`rtc_generated.{c,h}` are what `gen.tcl` writes from libdatachannel's
`rtc.h` (`make another-rtc-generate`; `another-rtc-check-generated` checks
them). Until another-rtc's v0.2 this was its `ext/rtc`.

```
lappend auto_path _build/ext/another_rtc/rtc
package require another_rtc::rtc        ;# 0.1.0
```

## Hello peer connection

```tcl
package require another_rtc::rtc
::another_rtc::rtc::set-log-level warning

set pc [::another_rtc::rtc::pc::new -ice-servers {stun:stun.l.google.com:19302}]

# Callbacks fire on libdatachannel worker threads and are dispatched
# onto the Tcl main thread via Tcl_ThreadQueueEvent. The script gets
# the rtc id appended first, then event-specific args.
::another_rtc::rtc::pc::on-state-change $pc [list apply {{pc state} {
    puts "pc $pc state: $state"
}}]
::another_rtc::rtc::pc::on-local-description $pc [list apply {{pc sdp type} {
    puts "local $type SDP (len=[string length $sdp])"
}}]
```

## Tcl command surface

The Tcl namespace mirrors libdatachannel's implicit class system: the
first-int argument of each `rtcXxx` function names the receiver class.

| Tcl namespace      | rtc functions handled                          |
|--------------------|------------------------------------------------|
| `::another_rtc::rtc::pc::*`     | `rtcXxx(int pc, ...)` - peer-connection methods |
| `::another_rtc::rtc::track::*`  | `rtcXxx(int tr, ...)` - track methods           |
| `::another_rtc::rtc::dc::*`     | `rtcXxx(int dc, ...)` - data-channel methods    |
| `::another_rtc::rtc::common::*` | `rtcXxx(int id, ...)` - track/dc/ws shared API  |
| `::another_rtc::rtc::ws::*`     | `rtcXxx(int ws, ...)` - websocket client        |
| `::another_rtc::rtc::*`         | global functions (`preload`, `cleanup`, etc.)   |

Conventions:
- Leaf names are kebab-cased and have the class token stripped (e.g.
  `rtcGetTrackMid` -> `::another_rtc::rtc::track::get-mid`; `rtcClosePeerConnection`
  -> `::another_rtc::rtc::pc::close`).
- Callback setters become `on-<event>` registration commands. Passing
  an empty string unregisters: `::another_rtc::rtc::pc::on-state-change $pc ""`.
- All callback scripts receive the rtc id as their first appended
  argument, then any event-specific args (state strings, SDP strings,
  binary message bytes, etc.).
- Negative libdatachannel return codes raise a Tcl error with
  `errorCode {RTC invalid|failure|not-avail|too-small}`.

## Interpreter lifetime

Callback scripts and the log sink belong to the interpreter that
registered them. When that interpreter is deleted the binding drops
every registration it made (and hands the logger back to stderr), so a
callback libdatachannel fires later, or a log line, is never dispatched
to a deleted interpreter. The peer connections, tracks and channels
themselves are process handles and outlive the interpreter; delete them
yourself.

## Receive backpressure

Each message libdatachannel hands the `on-message` trampoline is copied
into the registering thread's event queue. The bytes a channel has
queued there are counted, and past 16 MiB (`RTC_RX_QUEUE_CAP` in
`rtc_runtime.c`) the channel is switched to pull mode for the rest of
its life: the message callback is cleared, further messages wait in
libdatachannel's own receive queue (bounded, so SCTP's window closes and
the peer slows down), and the binding takes them with
`rtcReceiveMessage` once the messages already queued have been
dispatched. The script sees no difference: every message reaches its
`on-message` once, in order. `::another_rtc::rtc::common::receive-queue
id` answers what the binding knows of it (`queued`, `peak`, `pull`,
`cap`), for tests.

Integer arguments are checked against their C type before the call: a
negative value for an `unsigned int` or `uint32_t` parameter
(`track::request-bitrate`, `set-thread-pool-size`,
`common::set-track-rtp-timestamp`, ...) is an error, not a wrap to
four billion.

## Handle ownership

rtc ids returned by commands like `::another_rtc::rtc::pc::new`, `::another_rtc::rtc::pc::add-track`,
and `::another_rtc::rtc::pc::create-data-channel` are the **raw libdatachannel integer
ids** - not Tcl-side wrappers. This is deliberate: a C consumer (e.g. a
separate audio playback library) can take the same int and call
`rtcSet*Callback(id, ...)` directly.

Each `rtcSet*Callback` slot is single-writer in libdatachannel. The
binding never touches `rtcSetUserPointer` / `rtcGetUserPointer`, leaving
that slot free for C consumers' own state. Tcl-side registration via
`::another_rtc::rtc::*::on-...` and direct C-side `rtcSet*Callback` calls race for
the same slot - **last writer wins per slot**.
