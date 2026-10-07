set dir [file dirname [info script]]
package ifneeded tackymedia 0.1 [list source [file join $dir media.tcl]]
# The native backends' adapter, over the binding tackymedia::rtc
# (ext/tackymedia), in a build that carries one: one with no native backend,
# or the browser's, leaves the file out (the Makefile's APP_EXCLUDE, wasm.mk).
if {[file exists [file join $dir media_native.tcl]]} {
    package ifneeded tackymedia::native 0.1 [list source [file join $dir media_native.tcl]]
}
package ifneeded tackymedia::host 0.1 [list source [file join $dir media_host.tcl]]
package ifneeded tackymedia::remote 0.1 [list source [file join $dir media_remote.tcl]]

# The binding itself in a bundled build that links it in, registered as a
# static package by embed/tacky.c and embed/tackyd_static.c built without
# TACKY_WITHOUT_AV: the desktop archive of a webrtc build (the Makefile says
# why the others leave it out); from a checkout the shared object in
# _build/ext/tackymedia answers.
if {[string match //zipfs:* $dir]
        && [lsearch -exact -index 1 [info loaded] Tackymedia] >= 0} {
    package ifneeded tackymedia::rtc 0.1 [list load {} Tackymedia]
}
