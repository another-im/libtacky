# A native participant for a host app's MUX voice run (the mobile hosts'
# frame-encryption check, another device's app against this tree): vox1
# makes a room with a pairwise voice channel, joins its call with the test
# tone as its microphone, says where (a file), and waits for a second
# participant, which is the app under test signed in as vox2. Then it
# checks its own side: the call's keys ready, the peer's frame-encryption
# status neither missingKey nor decryptionFailed, and packets of the peer's
# audio arriving at its subscriber (a sound level only when the peer's
# microphone is not silent: an emulator's is).
#
# Opt-in: MUX_VOICE_PEER names a directory both sides see. This suite
# writes `ready` there ({room R channel C service D oid OID}) once it is in
# the call, and `native` (its findings) once the peer is checked; it stays
# in the call until the other side writes `done` (or MUX_VOICE_PEER_WAIT
# seconds, default 900, are over). Needs the voice rig as
# test_mux_voice.tcl does (with_mux.sh: MUX_E2E=1, MUX_LIVEKIT_*).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muxvoice_peer {
    variable D [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] ? $::env(XMPP_COMPONENT_DOMAIN) : "mux.example.local"}]
    variable DIR [expr {[info exists ::env(MUX_VOICE_PEER)] ? $::env(MUX_VOICE_PEER) : ""}]
    variable WAIT [expr {[info exists ::env(MUX_VOICE_PEER_WAIT)] ? $::env(MUX_VOICE_PEER_WAIT) : 900}]
    variable A vox1@example.local
    variable ROOM mob@$D
    variable VC mob.lounge@$D
    variable Seq 0

    testConstraint muxVoicePeer [expr {$DIR ne "" && [file isdirectory $DIR]
        && [info exists ::env(MUX_E2E)] && [info exists ::env(MUX_LIVEKIT_API)]}]
    testConstraint livekitClient [expr {![catch {package require tacky::livekit}]}]

    proc settle {ms} {
        set v [namespace current]::_s[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc c {acc} { tacky client $acc }
    proc callOk {acc module args} {
        variable Seq
        set v [namespace current]::_c[incr Seq]
        set $v ""
        [c $acc] $module {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v 20000
        lassign [set $v] how r
        if {$how eq "error"} { error "$module [lindex $args 0]: $r" }
        return $r
    }
    proc state {} {
        variable A
        variable VC
        if {[catch {lindex [tacky groupcall get -acc $A -jid $VC] 0} st] || $st eq ""} { return {} }
        return $st
    }
    proc put {name text} {
        variable DIR
        set f [open [file join $DIR $name.tmp] w]
        puts $f $text
        close $f
        file rename -force [file join $DIR $name.tmp] [file join $DIR $name]
    }
    proc heard {} {
        variable A
        variable VC
        set pc [[c $A] muxvoice Pc $VC sub]
        if {$pc eq "" || [catch {::tacky::media::rtc::stats $::tacky::media::native::B $pc} st]} { return {-1 -1} }
        list [dict getdef $st rtpPacketsReceived -1] [dict getdef $st audioLevelReceived -1]
    }

    test mux-voice-peer \
        {vox1 in a pairwise voice channel waits for the app under test (vox2): the two are in the call, the keys ready with one code, vox2's frames neither without a key nor failing to decrypt at vox1, and vox2's packets arriving} \
        -constraints {withServer muxVoicePeer livekitClient realMedia} -body {
            variable A
            variable D
            variable ROOM
            variable VC
            variable DIR
            variable WAIT
            foreach f {ready native done} { file delete -force [file join $DIR $f] }
            server_tacky
            tacky setting set -key matrix_rtc_private_focus -value 1
            tacky account add -acc $A -password vox1pass -domain $::test::server::HOST -username vox1
            tacky account enable -acc $A
            wait_events [list [list message <CatchupDone> -acc $A -jid ""]] 30000
            callOk $A mux create -service $D -slug mob -name {Mobile rig} -public 1 -join_model open
            callOk $A mux create_channel -room $ROOM -slug lounge -name Lounge -kind voice
            tacky groupcall join -acc $A -jid $VC
            set end [expr {[clock milliseconds] + 30000}]
            while {[dict getdef [state] phase ""] ne "live" && [clock milliseconds] < $end} { settle 200 }
            set me [dict getdef [dict getdef [state] voice {}] occupant_id ""]
            put ready [list room $ROOM channel $VC service $D oid $me]
            puts "    vox1 is in $VC ($me); waiting up to $WAIT s for the app"
            set end [expr {[clock milliseconds] + $WAIT * 1000}]
            set peer ""
            while {[clock milliseconds] < $end} {
                set ps [dict getdef [state] participants {}]
                if {[llength $ps]} { set peer [dict getdef [lindex $ps 0] occupant_id ""]; break }
                settle 500
            }
            if {$peer eq ""} { put native {peer 0}; return "no peer in $WAIT s" }
            # Keys, then twenty seconds of the peer's media.
            set kend [expr {[clock milliseconds] + 60000}]
            while {[dict getdef [dict getdef [state] keys {}] state ""] ne "ready" && [clock milliseconds] < $kend} { settle 300 }
            set keys [dict getdef [state] keys {}]
            lassign [heard] p0 -
            set level 0
            set seen {}
            for {set i 0} {$i < 100} {incr i} {
                settle 200
                lassign [heard] p l
                if {$l > $level} { set level $l }
                if {![catch {::tacky::media::e2ee::status [[c $A] muxvoice E2eeId $VC]} s]} {
                    foreach {id what} $s { dict set seen $id $what }
                }
            }
            lassign [heard] p1 -
            set status [dict getdef $seen $peer ""]
            set out [list peer 1 peer_oid $peer keys [dict getdef $keys state ""] sas [dict getdef $keys sas ""] \
                packets [expr {$p1 - $p0}] level $level status $status all $seen]
            put native $out
            puts "    vox1's side: $out"
            # Until the other side is done.
            while {![file exists [file join $DIR done]] && [clock milliseconds] < $end} { settle 500 }
            catch {tacky groupcall leave -acc $A -jid $VC}
            settle 1000
            list [dict getdef $keys state ""] [expr {$p1 - $p0 > 100}] [expr {$status ni {missingKey decryptionFailed}}]
        } -cleanup { catch {server_tacky_destroy} } -result {ready 1 1}
}
cleanupTests
