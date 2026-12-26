# The signalling seam of tacky_calls (calls.tcl "The signalling seam"): a
# module's driver, registered under a name, signals the calls of the chats
# it claims in its own protocol's words, and the stream's words never move
# them. A scripted driver stands for one here; the Matrix driver's suite
# is test_matrix_calls.tcl, the mail driver's test_chatmail_calls.tcl.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set drv_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    set ::drv::Log {}
    set ::drv::Sealed 1
    set ::drv::NoWay ""
    c.calls AddDriver far ::drv::cmd "Far"
    c.conn clear
} -extra-cleanup {
    catch {c bus unsubscribe ::drvtest}
}]

namespace eval ::drv {
    variable Log {}
    variable Sealed 1
    variable NoWay ""
}

# The driver: every chat at far.example is its own.
proc ::drv::cmd {verb args} {
    switch -- $verb {
        Claims { return [string match *@far.example [lindex $args 0]] }
        Sealed { return [expr {$::drv::Sealed && [string match *@far.example [lindex $args 0]]}] }
        NoWay  { return $::drv::NoWay }
        Way    { {*}[lindex $args 1] event; return }
        Holds  { return 0 }
        Jingle {
            lappend ::drv::Log [list Jingle [lindex $args 0] [xsearch [lindex $args 1] -get @action]]
            return
        }
        default { lappend ::drv::Log [list $verb {*}$args]; return }
    }
}

# The messages written to the stream (a disco question is none).
proc ::drv::wrote {} {
    lmap w [c.conn get_written] { if {[dict get $w tag] ne "message"} continue; set w }
}

proc ::drv::jmi {stanza} {
    foreach a {propose proceed ringing reject retract finish} {
        if {[xsearch $stanza $a -ns urn:xmpp:jingle-message:0 -get node] ne ""} { return $a }
    }
    return ""
}

# The driver's own propose of call SID from PEER, RING ms of ring left.
proc ::drv::propose {sid peer ring {age 0}} {
    set s [calls_jmi_in propose $sid $peer]
    dict set s driver_call far
    dict set s driver_ring_ms $ring
    dict set s driver_age_us $age
    return $s
}

test driver-a-call-to-a-claimed-chat-is-signalled-by-its-driver \
    {a call to a chat a driver claims leaves through the driver, by its way's word, and nothing of it is written to the stream; the call names its driver} \
    {*}$drv_env -body {
        set sid [c.calls start -to bob@far.example]
        set jmi [lmap l $::drv::Log { if {[lindex $l 0] ne "Jmi"} continue; list [lindex $l 1] [::drv::jmi [lindex $l 2]] }]
        list [expr {$jmi eq [list [list $sid propose]]}] [llength [::drv::wrote]] \
            [dict get [calls_state] $sid driver] [lindex [calls_events] 0 0]
    } -result {1 0 far <Outgoing>}

test driver-a-call-to-any-other-chat-is-the-streams \
    {a chat no driver claims is called with a JMI propose on the stream; the driver hears nothing} \
    {*}$drv_env -body {
        set sid [c.calls start -to peer@example.com]
        list [::drv::jmi [calls_last_written]] $::drv::Log [dict get [calls_state] $sid driver]
    } -result {propose {} {}}

test driver-no-way-refuses-the-call \
    {the driver's word that a chat's call has no way is start's error, and no call is made} \
    {*}$drv_env -body {
        set ::drv::NoWay "bob@far.example takes no calls"
        list [catch {c.calls start -to bob@far.example} err] $err [dict size [calls_state]]
    } -result {1 {start: bob@far.example takes no calls} 0}

test driver-a-propose-on-the-stream-in-a-sealed-chat-rings-nobody \
    {a JMI propose in the clear from a chat its driver knows sealed is ignored: no ring, no answer; the same from a chat it does not seal rings} \
    {*}$drv_env -body {
        c.conn feed [calls_jmi_in propose s1 bob@far.example/x]
        set a [list [calls_events] [llength [::drv::wrote]]]
        set ::drv::Sealed 0
        c.conn feed [calls_jmi_in propose s2 bob@far.example/x]
        list $a [lindex [calls_events] 0 0]
    } -result {{{} 0} <Incoming>}

test driver-its-own-propose-rings-and-the-streams-words-do-not-move-the-call \
    {a propose the driver feeds rings, its ringing goes to the driver and not to the stream; a retract of the same sid on the stream is not of the call's signalling and ends nothing} \
    {*}$drv_env -body {
        c.calls OnMessage [::drv::propose s3 bob@far.example 30000]
        set rang [lindex [calls_events] 0]
        c.conn feed [calls_jmi_in retract s3 bob@far.example/x]
        list $rang [llength [::drv::wrote]] [dict exists [calls_state] s3] \
            [lmap l $::drv::Log { if {[lindex $l 0] ne "Jmi"} continue; ::drv::jmi [lindex $l 2] }]
    } -result {{<Incoming> -sid s3 -from bob@far.example -video 0} 0 1 ringing}

test driver-a-ring-is-as-long-as-the-driver-says \
    {a driver's propose rings for the time it names, not for offer_timeout: one with 40 ms left is missed after them, and told as missed} \
    {*}$drv_env -body {
        set ::missed {}
        c bus subscribe ::drvtest calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -reason] }}}
        c.calls OnMessage [::drv::propose s4 bob@far.example 40]
        set before [dict exists [calls_state] s4]
        after 120 {set ::drv::done 1}
        vwait ::drv::done
        list $before [dict exists [calls_state] s4] $::missed [lindex [calls_events] end 0] \
            [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]
    } -result {1 0 timeout <Ended> missed}

test driver-a-call-with-no-ring-left-is-missed-and-told-once \
    {a driver's propose with nothing left of its ring never rings: a missed call, told as one (nothing else will say that somebody called), its row begun when the call was} \
    {*}$drv_env -body {
        set ::missed {}
        c bus subscribe ::drvtest calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -reason] }}}
        c.calls OnMessage [::drv::propose s5 bob@far.example 0 300000000]
        set ev [lmap e [calls_events] { lindex $e 0 }]
        c.calls OnMessage [::drv::propose s5 bob@far.example 0 300000000]
        list $ev $::missed [lmap e [calls_events] { lindex $e 0 }] [llength [calls_logged bob@far.example]]
    } -result {<Ended> stale <Ended> 1}

test driver-a-removed-driver-claims-nothing \
    {once its module took the driver away the chat's calls are the stream's again} \
    {*}$drv_env -body {
        c.calls RemoveDriver far
        set sid [c.calls start -to bob@far.example]
        list [lindex [::drv::jmi [calls_last_written]] 0] $::drv::Log
    } -result {propose {}}

test driver-hears-what-the-module-refused \
    {a Jingle action the driver feeds that the module will not take goes back to it as Refused with the condition, and nothing is written to the stream} \
    {*}$drv_env -body {
        c.calls OnMessage [::drv::propose s6 bob@far.example 30000]
        set ::drv::Log {}
        set iq [j iq -type set -from bob@far.example -to user@test.example.com/res -id x1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid s6
        }]
        dict set iq driver_call far
        c.calls OnJingleIq $iq
        list $::drv::Log [llength [lsearch -all -inline -index 1 [lmap w [c.conn get_written] { list [dict get $w tag] [xsearch $w -get @type] }] error]]
    } -result {{{Refused s6 out-of-order}} 0}

cleanupTests
