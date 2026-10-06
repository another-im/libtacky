# webrtc — the libwebrtc media backend

`libtacky_webrtc.so`: tacky's `webrtc` media backend, libwebrtc as a Tcl 9 stubs
extension. It exports only `Tackymediawebrtc_Init`; libwebrtc and its bundled libc++
stay private, so it loads next to libstdc++ (Qt). This directory was the
repository rtc-webrtc until 2026-09-23, when it was folded into the media repository then named another-rtc (tacky-media since 2026-09-29; not today's another-rtc, the in-process stack).

## third_party/

Not in git. The workspace's `webrtc.mk` fetches and checksums each piece
(`make -f webrtc.mk fetch-linux|fetch-android|fetch-windows|fetch-macos`,
`xwin`) and symlinks it in here under the names below (`stage-*`); building
this directory standalone means unpacking them by hand instead.

The four webrtc archives are assets of one release,
<https://github.com/shiguredo-webrtc-build/webrtc-build/releases/tag/m154.8037.1.1>.
Chromium's clang comes from
<https://commondatastorage.googleapis.com/chromium-browser-clang/Linux_x64/clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz>
(`third_party/update.py`, Chromium's own script, downloads that same package);
the macOS build takes the `Mac_arm64` package of the same name, since the
compiler has to run on the machine doing the building.
xwin is <https://github.com/Jake-Shadle/xwin/releases>, and its splat writes the
MSVC CRT and Windows SDK into place. The libc++ sources are
<https://chromium.googlesource.com/external/github.com/llvm/llvm-project/libcxx>,
`.../libcxxabi` and `https://chromium.googlesource.com/chromium/src/buildtools`.

- `webrtc/`: shiguredo webrtc-build m154.8037.1.1,
  `webrtc.ubuntu-22.04_x86_64.tar.gz`, sha256
  `e750206be6eed2b8b3dd91bd497112eb104a77fa9fafde6fa8d1fb126b8b2201`
- `webrtc-android/`: the same release's `webrtc.android.tar.gz`, sha256
  `4bd95b1d850613d54921e4daeddce5a248c8dc68e1570d1f1f65fa94f2fc48df`
- `webrtc-windows/`: the same release's `webrtc.windows_x86_64.zip`, sha256
  `7ed43bad348830f8d70e8d2be414274aa5bd07c0838cb8086162990c8c8671c9`
- `webrtc-macos/`: the same release's `webrtc.macos_arm64.tar.gz`, sha256
  `ece889e21009d7c545d61bfcd5f86a73b632744c5c398501a9a18421c1bd94b3`
  (its `Frameworks/WebRTC.xcframework` is not unpacked: the wrapper links
  `lib/libwebrtc.a`, as on every other platform)
- `xwin/`: the MSVC CRT and Windows SDK, from xwin 0.10.0:
  `xwin --accept-license --arch x86_64 splat --output third_party/xwin`
- `clang/`: Chromium clang `clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz`,
  sha256 `86d53b33007a35695645e3867589a20f6f8aeedd146331e1a2ec8fd371e05ea2`
  for `Linux_x64`, `50946ba4d9fef901a4a5f7cbf3893103ef4c82c569d088082f5497c7ae038515`
  for `Mac_arm64`
- `libcxx/`, `libcxxabi/`: sources at the commits in `webrtc/VERSIONS`
- `buildtools-libcxx/`: `third_party/libc++` from buildtools at the commit in
  `webrtc/VERSIONS`

## Build

    cmake -S . -B build -DTCL_PREFIX=<tcl 9 prefix>
    cmake --build build

libtacky's `make webrtc` (platforms/webrtc.mk) does the same with tcl.mk's
Tcl, into `dist/libtacky_webrtc.so`. The video frame stream writer is this
directory's own (`framestream/`): nothing of another-rtc is needed.
Build releases in the workspace's `common` image
(`docker/run.sh common make -f webrtc.mk linux-so`): a host
build takes the host's glibc floor.

`-DWEBRTC_ANDROID_NDK=<ndk>` builds for Android arm64-v8a, with `TCL_PREFIX`
from tacky's Android build (`docker/run.sh android make -f
webrtc.mk android`, which also stages `webrtc-android.jar`). The app must
ship `webrtc-android/jar/webrtc.jar`, load the library with
`System.loadLibrary`, and call `org.webrtc.ContextUtils.initialize` before tacky
opens the backend: audio and the camera go through libwebrtc's Java classes.

`-DWEBRTC_MACOS=ON` builds `libtacky_webrtc.dylib` for macOS arm64 against
`third_party/webrtc-macos` (`make -f webrtc.mk macos-dylib`, into
`dist/libtacky_webrtc.dylib`). It runs on a Mac and nowhere else: `src/
macos_camera.mm` is Objective-C++ against AVFoundation, which is the camera on
this platform because libwebrtc's own `modules/video_capture` has no macOS
implementation at all. The link takes `ld` from `xcrun` by absolute path --
an older ld64 earlier on PATH does not synthesise the `_objc_msgSend$` stubs
this clang emits -- and the app that loads the library must be a bundle whose
Info.plist carries `NSCameraUsageDescription`, or macOS refuses the camera
without ever asking the person.

`-DWEBRTC_WINDOWS_SDK=third_party/xwin -DTCL_SRC=<tcl source>` builds
`libtacky_webrtc.dll` with clang-cl, compiling in Tcl's stubs library (`make
-f webrtc.mk win-dll`, into `dist/libtacky_webrtc-win.dll`). It imports only
system DLLs and talks to Tcl only through the stubs, so tacky's MinGW build
loads it.

## Tests

    ctest --test-dir build --output-on-failure
    TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/loopback.tcl build/libtacky_webrtc.so
    TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/peer_handles.tcl build/libtacky_webrtc.so
    TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/datachannel_glare.tcl build/libtacky_webrtc.so
    TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/ice_servers.tcl build/libtacky_webrtc.so
    tclsh tests/repeat_calls.tcl build/libtacky_webrtc.so

`repeat_calls.tcl` runs three calls on one open backend with the real audio
device (it skips without a PulseAudio server, so it is not in
`make test-media-webrtc`, whose image has none): each must connect without
the device stalling.

The ctest is `tests/fanout_test.cc`, a plain C++ program (no libwebrtc) that
holds `src/fanout.h` -- the camera's fan-out to its sinks, what libwebrtc's
VideoBroadcaster does -- to the contract libwebrtc relies on: `RemoveSink`
returns only once no delivery to that sink is in progress, since
`PeerConnection::Close` destroys the encoder straight after detaching it.
`peer_handles.tcl` has a second `createPeer` under a live handle refused and
`attachVideoSender` twice on one peer still publishing into the new preview
stream. `make test-media-webrtc` in libtacky runs all five.

`TACKY_LIB` points at tacky's `lib/`; set it to `another-tacky/lib` (the
scripts' built-in default still names a `tacky_t` checkout beside the
workspace, which this tree does not have).
`TACKY_WEBRTC_FAKE_CAMERA` and `TACKY_WEBRTC_DUMMY_AUDIO` keep a run off the real
camera and microphone. tacky's `-webrtc-debug-level` sends libwebrtc's log to
jlog.
