set dir [file dirname [info script]]
package ifneeded tackymedia 0.1 [list source [file join $dir media.tcl]]
# The another-rtc backend's adapter, in a build that carries that backend:
# one built for webrtc leaves the file out (tcl.mk, MEDIA_BACKEND).
if {[file exists [file join $dir media_another_rtc.tcl]]} {
    package ifneeded tackymedia::another_rtc 0.1 [list source [file join $dir media_another_rtc.tcl]]
}
package ifneeded tackymedia::host 0.1 [list source [file join $dir media_host.tcl]]
package ifneeded tackymedia::remote 0.1 [list source [file join $dir media_remote.tcl]]

# The another-rtc backend's natives (the packages another_rtc::{rtc,audio,video},
# as another-rtc names them since its v0.1), in a bundled build only, and only when the
# archive registered them as static packages (embed/tacky.c and
# embed/tackyd_static.c without TACKY_WITHOUT_AV), reached with
# `load {} <prefix>`. libtacky.a has carried none since the stack moved to
# the another-rtc repository (2026-10-05: every archive is built with
# TACKY_WITHOUT_AV), so the check below finds nothing there today. From a
# checkout they are the shared objects another-rtc's `make tcl-ext` installs in
# _build/ext/{rtc,rtcma,rtcmv}, and when those are not built the loud stubs in
# lib/stubs/ (version 0.0) answer instead, so nothing is registered there: a
# 0.1.0 here would outbid the stub and fail to load. They were the packages rtc, rtcma
# and rtcmv, each with an index of its own under lib/, until 2026-09-29.
# (rtcmv's index was missing until 2026-09-22, so every bundled build took
# the stub's 0.0 and advertised no video.)
if {[string match //zipfs:* $dir]} {
    foreach {pkg prefix} {
        another_rtc::rtc   Anotherrtc
        another_rtc::audio Anotherrtcaudio
        another_rtc::video Anotherrtcvideo
    } {
        if {[lsearch -exact -index 1 [info loaded] $prefix] >= 0} {
            package ifneeded $pkg 0.1.0 [list load {} $prefix]
        }
    }
    unset pkg prefix
}
