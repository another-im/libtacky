# A MUX voice channel whose media does not get through (issue #208), against
# the MUX image's own livekit-server: the rig in a pod of its own
# (tests/servers/with_pod.sh), where tc drops the call's UDP and the SFU's
# RTC over TCP while the signalling and the XMPP streams go on.
#
#   ordinary   MUX_VOICE_JOINS (20) joins and leaves of one account beside
#              another in the channel, and one alone: always live, never a
#              warning
#   listener   joined into a stage channel's audience, which may publish
#              nothing: live, and no warning
#   let-in     a join with the media blocked: <Warning> media-down and the
#              phase joining after about 5 s; the block taken away, live
#              with no warning and both connections up
#   slow       the media let through late (MUX_VOICE_DELAYS: ms each way, a,b, so
#              that the connection takes about 10 and 15 s): up, and the call
#              goes on
#   for-good   blocked until the end: tried again, then the same code again
#              and <Left>
#
#   XMPP_PORT=45222 XMPP_HTTP_PORT=45280 XMPP_COMPONENT_PORT=45347 \
#   XMPP_COMPONENT_DOMAIN=mux.example.local tests/servers/with_pod.sh \
#     tests/servers/with_ejabberd.sh tests/servers/with_mux.sh \
#     integration/test_mux_voice_blocked.tcl
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muxblocked {
    variable D [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] ? $::env(XMPP_COMPONENT_DOMAIN) : "mux.example.local"}]
    variable A vox1@example.local
    variable B vox2@example.local
    variable ROOM vxb.[clock seconds]@$D
    variable Seq 0
    variable Up 0
    variable Events {}
    variable Listen {}
    variable DELAYS [expr {[info exists ::env(MUX_VOICE_DELAYS)] ? [split $::env(MUX_VOICE_DELAYS) ,] : {1600 2500}}]
    variable JOINS [expr {[info exists ::env(MUX_VOICE_JOINS)] ? $::env(MUX_VOICE_JOINS) : 20}]

    regsub {^vxb\.} $ROOM vxb ROOM
    variable VC [string map {@ .lounge@} $ROOM]
    variable STAGE [string map {@ .stage@} $ROOM]

    testConstraint muxVoiceRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(MUX_LIVEKIT_API)]}]
    testConstraint livekitClient [expr {![catch {package require tacky::livekit}]}]
    testConstraint rigPod [expr {[info exists ::env(RIG_POD)] && ![catch {exec tc qdisc show dev lo}]}]

    proc settle {ms} {
        set v [namespace current]::_s[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }
    proc call {acc module args} {
        set v [namespace current]::_c[incr [namespace current]::Seq]
        set $v ""
        [tacky client $acc] $module {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v 20000
        lassign [set $v] how r
        if {$how eq "error"} { error "$module [lindex $args 0]: $r" }
        return $r
    }
    # Every interface's UDP out and the SFU's RTC over TCP, dropped or not:
    # the pod's own addresses all go by lo.
    proc block {on {how {loss 100%}}} {
        catch {exec tc qdisc del dev lo root}
        if {!$on} return
        regexp {:([0-9]+)$} $::env(MUX_LIVEKIT_API) -> api
        set tcp [expr {$api + 1}]
        exec tc qdisc add dev lo root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        exec tc qdisc add dev lo parent 1:4 handle 40: netem {*}$how
        exec tc filter add dev lo parent 1:0 protocol ip prio 1 u32 match ip protocol 17 0xff flowid 1:4
        exec tc filter add dev lo parent 1:0 protocol ipv6 prio 2 u32 match ip6 protocol 17 0xff flowid 1:4
        foreach way {sport dport} {
            exec tc filter add dev lo parent 1:0 protocol ip prio 1 u32 match ip protocol 6 0xff \
                match ip $way $tcp 0xffff flowid 1:4
            exec tc filter add dev lo parent 1:0 protocol ipv6 prio 2 u32 match ip6 protocol 6 0xff \
                match ip6 $way $tcp 0xffff flowid 1:4
        }
    }
    proc up {} {
        variable Up
        variable Listen
        variable A
        variable B
        variable D
        variable ROOM
        if {$Up} return
        set Up 1
        server_tacky
        tacky setting set -key matrix_rtc_private_focus -value 1
        foreach a [list $A $B] {
            set u [jid username $a]
            tacky account add -acc $a -password ${u}pass -domain $::test::server::HOST -username $u
            tacky account enable -acc $a
        }
        wait_events [lmap a [list $A $B] { list message <CatchupDone> -acc $a -jid "" }] 20000
        foreach ev {<State> <Joined> <Left> <Warning>} {
            lappend Listen [tacky listen groupcall $ev [list apply {{ev a} {
                lappend ::test::muxblocked::Events [list [clock milliseconds] $ev $a]
            }} $ev]]
        }
        regexp {^[^@]+} $ROOM slug
        call $A mux create -service $D -slug $slug -name {Blocked rig} -public 1 -join_model open
        call $A mux create_channel -room $ROOM -slug lounge -name Lounge -kind voice
        call $A mux create_channel -room $ROOM -slug stage -name Stage -kind voice -voice_stage 1
        call $B mux join -room $ROOM -nick vox2
        foreach ch {lounge stage} { call $B muxvoice channel -jid [string map [list @ .$ch@] $ROOM] }
    }
    proc state {acc ch} {
        if {[catch {lindex [tacky groupcall get -acc $acc -jid $ch] 0} st]} { return "" }
        return $st
    }
    proc phase {acc ch} { dictish [state $acc $ch] phase }
    proc dictish {d k} { expr {[dict exists $d $k] ? [dict get $d $k] : ""} }
    # {ms code} of ACC's warnings, and its <Left>, since FROM.
    proc said {acc from {which <Warning>}} {
        variable Events
        set out {}
        foreach e $Events {
            lassign $e at ev a
            if {$at < $from || $ev ne $which || [dictish $a -acc] ne $acc} continue
            lappend out [list [expr {$at - $from}] [dictish $a [expr {$ev eq "<Left>" ? "-reason" : "-code"}]]]
        }
        return $out
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 100
        }
        return 1
    }
    proc legs {acc ch} {
        if {[state $acc $ch] eq "" || [phase $acc $ch] in {idle ended}} { return "" }
        set s {}
        foreach k {pub_state sub_state} { lappend s [[tacky client $acc] muxvoice SG $ch $k] }
        return $s
    }
    proc leave {acc ch} {
        tacky groupcall leave -acc $acc -jid $ch
        until {[state $acc $ch] eq "" || [phase $acc $ch] in {idle ended}} 5000
    }

    set common {
        -constraints {withServer muxVoiceRig livekitClient realMedia rigPod}
        -setup { ::test::muxblocked::up }
        -cleanup { ::test::muxblocked::block 0 }
    }

    test mux-voice-blocked-ordinary \
        {ordinary joins, alone in the channel (nothing to receive) and beside another, muted and not: each is live with both connections up, none is warned about} \
        {*}$common -body {
            set from [clock milliseconds]
            tacky groupcall join -acc $A -jid $VC
            until {[phase $A $VC] eq "live"} 20000
            settle 7000
            set out [list [phase $A $VC] [legs $A $VC]]
            set good 0
            for {set i 0} {$i < $JOINS} {incr i} {
                tacky groupcall join -acc $B -jid $VC
                set ok [until {[phase $B $VC] eq "live" && [legs $B $VC] eq {connected connected}} 20000]
                if {$i % 2} { tacky groupcall set_mute -acc $B -jid $VC -enabled 1 }
                # Long enough for a watch that is wrong to speak, and no more
                # joins in a row than the service takes (resource-constraint).
                settle 6000
                if {$ok && [phase $B $VC] eq "live"} { incr good } else { puts "    join $i: [state $B $VC]" }
                leave $B $VC
            }
            puts "    $good of $JOINS live; warnings [said $A $from] [said $B $from]"
            lappend out [expr {$good == $JOINS}] [said $A $from] [said $B $from]
            leave $A $VC
            set out
        } -result {live {connected connected} 1 {} {}}

    test mux-voice-blocked-listener \
        {vox2 in a stage channel's audience may publish nothing: its publisher stays idle, the call is live for 15 s with no warning and no resume} \
        {*}$common -body {
            tacky groupcall join -acc $A -jid $STAGE
            until {[phase $A $STAGE] eq "live"} 20000
            set from [clock milliseconds]
            tacky groupcall join -acc $B -jid $STAGE
            until {[phase $B $STAGE] eq "live"} 20000
            settle 15000
            set st [state $B $STAGE]
            puts "    the audience's connections: [legs $B $STAGE]; voice [dictish $st voice]"
            set out [list [dictish $st phase] [lindex [legs $B $STAGE] 1] [said $B $from]]
            leave $B $STAGE
            leave $A $STAGE
            set out
        } -result {live connected {}}

    test mux-voice-blocked-let-in \
        {vox2 joins with its media blocked: warned with media-down, the phase joining; the block taken away after 8 s, live within 20 s, no warning left, in the call all the while} \
        {*}$common -body {
            block 1
            set from [clock milliseconds]
            tacky groupcall join -acc $B -jid $VC
            until {[llength [said $B $from]]} 20000
            set warned [said $B $from]
            set out [list [lmap w $warned { lindex $w 1 }] [phase $B $VC]]
            puts "    warned $warned: [dictish [state $B $VC] warning]; [legs $B $VC]"
            until {[clock milliseconds] - $from > 8000} 9000
            block 0
            set t [clock milliseconds]
            lappend out [until {[phase $B $VC] eq "live" && [legs $B $VC] eq {connected connected}} 20000]
            puts "    live [expr {[clock milliseconds] - $t}] ms after the block went"
            settle 7000
            lappend out [phase $B $VC] [dictish [state $B $VC] warning] [llength [said $B $from]] [said $B $from <Left>]
            leave $B $VC
            set out
        } -result {media-down joining 1 live {} 1 {}}

    test mux-voice-blocked-slow \
        {vox2 joins over a path as slow as MUX_VOICE_DELAYS says: each time connected within 60 s, live with no warning left, and still in the call 15 s later} \
        {*}$common -body {
            set out {}
            foreach ms $DELAYS {
                block 1 [list delay ${ms}ms limit 100000]
                set from [clock milliseconds]
                tacky groupcall join -acc $B -jid $VC
                set up [until {[set l [legs $B $VC]] ne "" && [lindex $l 0] eq "connected" && [lindex $l 1] in {connected ""}} 60000]
                set took [expr {[clock milliseconds] - $from}]
                settle 15000
                lappend out $up [phase $B $VC] [dictish [state $B $VC] warning] [said $B $from <Left>]
                puts "    $ms ms each way: up $up after $took ms; [legs $B $VC]; warnings [said $B $from]; left [said $B $from <Left>]"
                block 0
                leave $B $VC
                settle 3000
            }
            expr {$out eq [concat {*}[lmap ms $DELAYS { list 1 live {} {} }]] ? "up" : $out}
        } -result up

    test mux-voice-blocked-for-good \
        {blocked until the end: warned, never live after that, out after at most 240 s with media-down again, which <Left> has as its code and reason, and nothing dialled afterwards} \
        {*}$common -body {
            block 1
            set from [clock milliseconds]
            tacky groupcall join -acc $B -jid $VC
            set out [until {[llength [said $B $from <Left>]]} 240000]
            puts "    warnings [said $B $from]; left [said $B $from <Left>]"
            lappend out [lmap w [said $B $from] { lindex $w 1 }] [lindex [said $B $from <Left>] 0 1]
            settle 3000
            lappend out [phase $B $VC]
        } -match regexp -result {^1 \{media-down media-down\} \{the call's media could not be connected\} (\{\}|ended|idle)$}

    if {$Up} { catch {call $A mux destroy -room $ROOM -reason rig} }
    foreach l $Listen { catch {tacky unlisten $l} }
    catch {server_tacky_destroy}
    cleanupTests
}
namespace delete ::test::muxblocked
