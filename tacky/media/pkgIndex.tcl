set dir [file dirname [info script]]
# The packages were `tackymedia` and `tackymedia::native`, `::host` and
# `::remote` until 2026-10-07.
package ifneeded tacky::media 0.1 [list source [file join $dir media.tcl]]
# The native backends' adapter, over the binding tacky::media::rtc
# (ext/media), in a build that carries one: one with no native backend,
# or the browser's, leaves the file out (the Makefile's APP_EXCLUDE, wasm.mk).
if {[file exists [file join $dir media_native.tcl]]} {
    package ifneeded tacky::media::native 0.1 [list source [file join $dir media_native.tcl]]
}
package ifneeded tacky::media::host 0.1 [list source [file join $dir media_host.tcl]]
package ifneeded tacky::media::remote 0.1 [list source [file join $dir media_remote.tcl]]
package ifneeded tacky::media::e2ee 0.1 [list source [file join $dir media_e2ee.tcl]]
