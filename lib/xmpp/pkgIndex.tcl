set dir [file dirname [info script]]
package ifneeded xmpp 0.1 [list source [file join $dir xmpp.tcl]]
# The XEP-0114 component host (component/README.md), over tacky::session
# with no client. component/ cannot carry its own index: Tcl's pkgUnknown
# looks only one directory level below each auto_path entry.
package ifneeded tacky::xmpp::component 0.1 \
    [list source [file join $dir component component.tcl]]
