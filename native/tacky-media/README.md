# tacky-media — the webrtc media backend

Tacky's calls and direct files run on one native media backend per build,
behind the backend-neutral API `tacky::media` (`lib/tackymedia/media.tcl`,
package `tackymedia`), never two:

| backend | what | where |
|---|---|---|
| `webrtc` | libwebrtc whole, from a pinned prebuilt: its codecs, echo cancellation and ICE | here: `webrtc/`, a library of its own, `libtacky_webrtc.so` (and its Android, Windows and macOS twins), loaded rather than linked: package `tackymedia::webrtc`, load prefix `Tackymediawebrtc`, commands `::tacky::media::webrtc::*`; `platforms/webrtc.mk` builds it |
| `another-rtc` | libdatachannel (ICE, DTLS-SRTP, SCTP) with the audio engine rtc-ma (miniaudio, Opus) and the video engine rtc-mv (V4L2, VP8 over libvpx) | the another-rtc repository, the submodule `another-rtc/` here, `native/tacky-media/another-rtc/` (not checked out by default): three Tcl 9 extensions in `_build/ext/{rtc,rtcma,rtcmv}`, packages `tackymedia::datachannel::{rtc,audio,video}`, built by its `make tcl-ext` |

The Tcl adapter over another-rtc is `lib/tackymedia/media_another_rtc.tcl` (package
`tackymedia::another_rtc`); webrtc's is the wrapper itself; `host` (the
embedding app owns the media) and `remote` (the browser page does) are the
other two backends, in `lib/tackymedia` too.

Until 2026-09-29 this was a repository of its own, then named another-rtc
(a name the in-process stack's repository took later); until 2026-10-05 it
held the in-process stack as well (`tcl/`, `rtc-ma/`, `rtc-mv/`,
`third_party/libdatachannel`, the backend `datachannel`), which is the
another-rtc repository now (the user's ruling: the stack separated into a
repository of its own, webrtc or another-rtc selectable per build, not both).

## Choosing a backend

At build time, `MEDIA_BACKEND` (deps.mk): `webrtc` (the default, and the
only one on Android, iOS and Windows), `another-rtc` (a build without libwebrtc)
or `none`. `make media` builds that one and nothing of the other.

At run time, `-media-backend` (taco_type) names it: `webrtc`, `another-rtc`,
`host`, `remote`, or `auto` (webrtc when `-webrtc-lib` names a library or
the one beside the executable loads, else another-rtc when its extensions load).
A backend that will not open is an error, never a switch to the other one;
`media status` says what was asked for and why it would not open.
another-rtc's old names (its first name, `datachannel` and `rtc`) are read
as another-rtc for one release.

## What is here

| path | what |
|---|---|
| `webrtc/` | the libwebrtc wrapper (its README says what it is built against) |
| `framestream/` | rtc-mv's frame-stream writer, which the wrapper compiles in so its video reaches the channel the clients read (its README: the format is shared with another-rtc's rtc-mv) |

The libwebrtc prebuilt and its Chromium clang are fetched by
`platforms/webrtc.mk`, pinned by release and checksum.

## Build and test

```sh
make webrtc                # libtacky_webrtc.so (fetches the pinned prebuilt); `make media` on a webrtc build
make test-media-webrtc     # its fan-out ctest, loopback, peer handles, data-channel glare and ICE-server tests
make all test MEDIA_BACKEND=another-rtc   # another-rtc's extensions and `make test` (test-media) instead
```
