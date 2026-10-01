set dir [file dirname [info script]]
package ifneeded tackymedia 0.1 [list source [file join $dir media.tcl]]
package ifneeded tackymedia::datachannel 0.1 [list source [file join $dir media_datachannel.tcl]]
package ifneeded tackymedia::host 0.1 [list source [file join $dir media_host.tcl]]
package ifneeded tackymedia::remote 0.1 [list source [file join $dir media_remote.tcl]]

# The datachannel backend's natives, in a bundled build only. Inside
# libtacky.a they are static packages registered by embed/tacky.c (and
# embed/tackyd_static.c), reached with `load {} <prefix>`. From a checkout
# they are the shared objects in ext-tcl9/{rtc,rtcma,rtcmv}, and when those
# are not built the loud stubs in lib/stubs/ (version 0.0) answer instead, so
# nothing is registered there. Nor in an archive built without them
# (MEDIA_BACKENDS without datachannel, iOS: TACKY_WITHOUT_AV): a 0.1.0 here
# would outbid the stub and fail to load. They were the packages rtc, rtcma
# and rtcmv, each with an index of its own under lib/, until 2026-09-29.
# (rtcmv's index was missing until 2026-09-22, so every bundled build took
# the stub's 0.0 and advertised no video.)
if {[string match //zipfs:* $dir]} {
    foreach {pkg prefix} {
        tackymedia::datachannel::rtc   Tackymediartc
        tackymedia::datachannel::audio Tackymediaaudio
        tackymedia::datachannel::video Tackymediavideo
    } {
        if {[lsearch -exact -index 1 [info loaded] $prefix] >= 0} {
            package ifneeded $pkg 0.1.0 [list load {} $prefix]
        }
    }
    unset pkg prefix
}
