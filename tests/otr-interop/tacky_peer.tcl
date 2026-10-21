# Our OTR v3 engine (tacky::xmpp::otr over tacky::crypto) as one side of
# tests/otr-interop/interop.py: the line protocol its header describes,
# commands on stdin, events on stdout, every payload hex ("-" for none).
#
#   tclsh9.0 tacky_peer.tcl TACKY_ROOT
lassign $argv root
lappend auto_path [file join $root tacky] {*}[glob -type d [file join $root _build ext *]]
package require tacky::xmpp::otr
fconfigure stdout -buffering line -translation lf
fconfigure stdin -translation lf

proc hex {s} { expr {$s eq "" ? "-" : [binary encode hex $s]} }
proc unhex {h} { expr {$h eq "-" ? "" : [binary decode hex $h]} }
proc ev {args} { puts [join $args " "] }
proc outs {bodies} { foreach b $bodies { ev out [hex $b] } }

set key [::tacky::crypto::otr::dsa_generate]
set s [::tacky::xmpp::otr::new -key $key]
ev fp [::tacky::xmpp::otr::hex [::tacky::crypto::otr::dsa_fingerprint $key]]
ev ok

while {[gets stdin line] >= 0} {
    set w [split $line " "]
    set cmd [lindex $w 0]
    if {[catch {
        switch -- $cmd {
            query    { outs [list [::tacky::xmpp::otr::query $s]] }
            max      {
                # -max lives in the session: a new limit is a field of it
                dict set ::tacky::xmpp::otr::S($s) max [lindex $w 1]
            }
            recv     {
                set r [::tacky::xmpp::otr::receive $s [unhex [lindex $w 1]]]
                outs [dict get $r send]
                if {[dict get $r status] eq "plaintext" && [dict get $r encrypted]} {
                    ev msg [hex [encoding convertto utf-8 [dict get $r text]]]
                }
                if {[dict get $r status] eq "error"} { ev error [hex [encoding convertto utf-8 [dict get $r text]]] }
                if {[dict get $r status] eq "fragment"} { ev fragment }
                if {[dict get $r ended]} { ev ended }
                set smp [dict get $r smp]
                if {$smp ne ""} {
                    ev smp [dict get $smp event] [hex [encoding convertto utf-8 [dict get $smp question]]]
                }
            }
            send     { outs [::tacky::xmpp::otr::send $s [encoding convertfrom utf-8 [unhex [lindex $w 1]]]] }
            smp      {
                set q [encoding convertfrom utf-8 [unhex [lindex $w 2]]]
                outs [::tacky::xmpp::otr::smp_start $s [encoding convertfrom utf-8 [unhex [lindex $w 1]]] $q]
            }
            smpr     { outs [::tacky::xmpp::otr::smp_respond $s [encoding convertfrom utf-8 [unhex [lindex $w 1]]]] }
            smpabort { outs [::tacky::xmpp::otr::smp_abort $s] }
            end      { outs [::tacky::xmpp::otr::disconnect $s] }
            info     {
                set d [::tacky::xmpp::otr::describe $s]
                ev info [dict get $d state] \
                    [expr {[dict get $d fingerprint] eq "" ? "-" : [dict get $d fingerprint]}] \
                    [expr {[dict get $d ssid] eq "" ? "-" : [dict get $d ssid]}] \
                    [expr {[dict get $d ssid_bold] eq "" ? "-" : [dict get $d ssid_bold]}]
            }
            quit     { ev ok; exit 0 }
            default  { error "unknown command $cmd" }
        }
    } err]} {
        ev fail [hex [encoding convertto utf-8 $err]]
    }
    ev ok
}
