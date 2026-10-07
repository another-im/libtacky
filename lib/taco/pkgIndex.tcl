set dir [file dirname [info script]]
package ifneeded taco 0.1 [list source [file join $dir taco.tcl]]
# lib/taco/session/ cannot carry its own pkgIndex.tcl: Tcl's pkgUnknown scans
# only one directory level below each auto_path entry. The session package
# stands on its own (lib/taco/session/README.md), for a host with no taco.
package ifneeded tacky::session 0.1 \
    [list source [file join $dir session session_pkg.tcl]]
