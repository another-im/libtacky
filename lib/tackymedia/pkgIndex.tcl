set dir [file dirname [info script]]
package ifneeded tackymedia 0.1 [list source [file join $dir media.tcl]]
# The another-rtc backend's adapter, in a build that carries that backend:
# one built for webrtc leaves the file out (tcl.mk, MEDIA_BACKEND).
if {[file exists [file join $dir media_another_rtc.tcl]]} {
    package ifneeded tackymedia::another_rtc 0.1 [list source [file join $dir media_another_rtc.tcl]]
}
package ifneeded tackymedia::host 0.1 [list source [file join $dir media_host.tcl]]
package ifneeded tackymedia::remote 0.1 [list source [file join $dir media_remote.tcl]]
