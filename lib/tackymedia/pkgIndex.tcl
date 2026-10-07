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
