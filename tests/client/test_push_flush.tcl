# The answer to a declared push target's enable (push.tcl
# OnTargetFlushResult): the upkeep that re-sends every declared target has no
# caller to answer, so a result is taken as proof the server does push, and a
# rejection is logged and changes nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set push_ready [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    set ::push_log {}
    set ::push_sink [jlog cget -logproc]
    jlog configure -logproc {apply {{opts} {lappend ::push_log $opts}}}
} -extra-cleanup {
    jlog configure -logproc $::push_sink
    unset -nocomplain ::push_log ::push_sink
}]

# The enable set_target wrote, and the server's answer to it.
proc enable_iq {} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq enable -ns urn:xmpp:push:0] ne ""} { return $iq }
    }
    return ""
}

proc push_warnings {} {
    lmap o $::push_log {
        if {[dict get $o -level] ne "warning"} continue
        dict get $o -text
    }
}

test push-target-flush-result-marks-support {a result to a declared target's enable marks push as supported before any disco answer} \
    {*}$push_ready -body {
        set before [c push supported]
        c push set_target -serviceJid push.example.org -node tok-1
        set iq [enable_iq]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com]
        list $before [xsearch $iq enable -get @node] [c push supported] [push_warnings]
    } -result {unknown tok-1 supported {}}

test push-target-flush-rejection-is-logged {a rejected enable leaves support as it was and logs a warning with the server's reason} \
    {*}$push_ready -body {
        c push set_target -serviceJid push.example.org -node tok-1
        set iq [enable_iq]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
            j error -type cancel {
                j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "no push for you"
            }
        }]
        set warn [lsearch -inline -all -index 1 [lmap o $::push_log {list [dict get $o -level] [dict get $o -text] $o}] {push: target flush rejected}]
        list [c push supported] [llength $warn] \
            [string match {*no push for you*} [lindex $warn 0 2]] [llength [c push targets]]
    } -result {unknown 1 1 1}

test push-target-flush-on-ready-re-sends-and-confirms {a fresh ready re-sends every declared target, and each result confirms support} \
    {*}$push_ready -body {
        c push set_target -serviceJid push.example.org -node tok-a
        c push set_target -serviceJid push.example.org -node tok-b
        c.conn clear
        c.conn fire_ready 0
        set enables {}
        foreach iq [c.conn get_written] {
            if {[xsearch $iq enable -ns urn:xmpp:push:0] eq ""} continue
            lappend enables [xsearch $iq enable -get @node]
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com]
        }
        list [lsort $enables] [c push supported]
    } -result {{tok-a tok-b} supported}
