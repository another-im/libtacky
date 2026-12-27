# A room that takes a user's messages no faster than its server lets it:
# several forwarded, sent or uploaded at once, and one written meanwhile, all
# arrive, once each and in the order they were written. The server refuses
# what comes too soon (ejabberd and MongooseIM: resource-constraint, "Traffic
# rate limit is exceeded"; Prosody's mod_muc_limits: policy-violation; both of
# type wait), and a refused one was not taken.
#
# Runs on a rig whose rooms have such a limit alone (XMPP_MUC_RATE, handed on
# as XMPP_MUC_RATE_SET=1), e.g.
#   XMPP_MUC_RATE='min_message_interval: 1' XMPP_MUC_RATE_SET=1 \
#       tests/servers/with_ejabberd.sh tests/servers/in_image.sh tclsh9.0 \
#       tests/run.tcl -v -integration integration/test_room_rate.tcl
# Under tests/servers/s2s_pair.sh the writer is a user of the peer's too.
#
# firsta owns the room and reads; firstb (or rosa of the peer) writes.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::room_rate {
    variable HOST example.local
    variable A firsta@example.local
    variable B ""
    variable ROOM ""
    variable CHAT ""
    variable Seq 0
    variable Refused {}
    variable Took {}

    testConstraint roomRate [expr {[info exists ::env(XMPP_MUC_RATE_SET)]}]
    testConstraint s2sRig [expr {[info exists ::env(E2E_REMOTE_PORT)] && $::env(E2E_REMOTE_PORT) ne ""}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }
    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} { return 1 }
            settle 50
        }
        return 0
    }
    proc c {acc} { tacky client $acc }
    proc call {args} {
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var 15000
        lassign [set $var] how r
        if {$how eq "error"} { error "[lrange $args 1 2]: $r" }
        return $r
    }

    proc on {acc} {
        set user [jid username $acc]
        set dom [jid domain $acc]
        set via {}
        if {$dom ne $::test::room_rate::HOST} { set via [list -host 127.0.0.1 -port $::env(E2E_REMOTE_PORT)] }
        tacky account add -acc $acc -password ${user}pass -domain $dom -username $user {*}$via
        tacky account enable -acc $acc
    }

    # The word (zq1 ... zq5, zqt) of each message of the chat, in the order
    # of $acc's timeline, with KEYS of it.
    proc words {acc chat args} {
        lmap m [dict get [[c $acc] message messagestore get latest $chat] messages] {
            if {![regexp {zq[0-9t]} $m w]} continue
            if {![llength $args]} { set w } else { list $w {*}[lmap k $args { dict getdef $m $k "" }] }
        }
    }

    # Every refusal the writer got, as {condition type words from}, and the
    # id it was of.
    proc onConsole {dir xml args} {
        variable Refused
        if {$dir ne "in" || ![string match "<message*type=?error?*" $xml]} return
        set cond ""; set type ""; set text ""; set from ""
        regexp {<error[^>]*type=['"]([a-z]+)} $xml -> type
        foreach k {resource-constraint policy-violation not-acceptable forbidden} { if {[string first "<$k" $xml] >= 0} { set cond $k } }
        regexp {<text[^>]*>([^<]*)<} $xml -> text
        regexp {^<message[^>]*from=['"]([^'"]*)} $xml -> from
        lappend Refused [list $cond $type $text [jid domain $from]]
    }

    proc setup {writer {private 0}} {
        variable HOST; variable A; variable B; variable ROOM; variable CHAT; variable Refused; variable Took
        set B $writer
        server_tacky
        tacky setting set -key tls_ca_file -value [expr {[info exists ::env(E2E_REMOTE_CA)]
            ? $::env(E2E_REMOTE_CA) : [server_tls_ca]}]
        variable Dir [file tempdir]
        on $A
        on $B
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        set ROOM rate-[clock microseconds]@conference.$HOST
        set CHAT $ROOM?join
        [c $A] muc join -jid $ROOM -nick owner
        waitUntil {[[::test::room_rate::c $::test::room_rate::A] muc is_joined -jid $::test::room_rate::ROOM]}
        if {$private} {
            set form [call [c $A] muc get_config -jid $ROOM]
            call [c $A] muc set_config -jid $ROOM \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
            call [c $A] muc affiliation -jid $ROOM -target $B -affiliation member
        }
        [c $B] muc join -jid $ROOM -nick writer
        waitUntil {[[::test::room_rate::c $::test::room_rate::B] muc is_joined -jid $::test::room_rate::ROOM]}
        settle 1500
        set Refused {}
        set Took {}
        [c $B] conn configure -onconsole [namespace current]::onConsole
        [c $B] conn console 1
    }
    proc cleanup {} { variable Dir; server_tacky_destroy; file delete -force $Dir }

    # Five messages of the writer's in its chat with itself, to be forwarded.
    proc sources {{files 0}} {
        variable B
        for {set i 1} {$i <= 5} {incr i} {
            if {$files} {
                set path [file join $::test::room_rate::Dir zq$i.txt]
                set f [open $path w]; puts $f "file zq$i"; close $f
                [c $B] message send_file -chat $B -path $path
            } else {
                [c $B] message send -chat $B -body "zq$i source"
            }
        }
        if {$files} {
            waitUntil {[llength [lsearch -all [::test::room_rate::words $::test::room_rate::B $::test::room_rate::B server_status] {zq? {}}]] == 5}
        }
        settle 500
        dict get [[c $B] message messagestore get latest $B] messages
    }

    # What was written, once nothing waits any more: the writer's rows in the
    # order they were written with how each ended, how many refusals of what
    # kind, and the reader's timeline (what arrived) and the writer's own (shown).
    proc outcome {n label} {
        variable A; variable B; variable CHAT; variable Refused
        waitUntil {[llength [set r [::test::room_rate::words $::test::room_rate::B $::test::room_rate::CHAT server_status]]] >= $n
            && ![llength [lsearch -all -regexp $r {pending|uploading}]]} 60000
        settle 3000
        set rows [words $B $CHAT server_status fail_reason error]
        set got [words $A $CHAT]
        puts stderr "ROOMRATE $label"
        puts stderr "  rows     [lmap r $rows { lrange $r 0 2 }]"
        set kinds {}
        foreach r $Refused { dict incr kinds $r }
        puts stderr "  refusals $kinds"
        puts stderr "  arrived  $got"
        # Files go as their uploads end, at the same time and in any order: the
        # writer's timeline is to have the room's.
        if {[string match *-file $label] && [words $B $CHAT] eq $got} {
            set got [lsort $got]
            return [list failed [lsort [lmap r $rows { if {[lindex $r 1] ne "failed"} continue; lindex $r 0 }]] \
                arrived $got shown $got]
        }
        list failed [lsort [lmap r $rows { if {[lindex $r 1] ne "failed"} continue; lindex $r 0 }]] arrived $got \
            shown [words $B $CHAT]
    }

    proc typed {} {
        variable B; variable CHAT
        # Late enough for the room to take it though it refused those before.
        settle 1500
        [c $B] message send -chat $CHAT -body "zqt typed meanwhile"
    }

    proc burst {kind} {
        variable B; variable CHAT
        switch $kind {
            text {
                for {set i 1} {$i <= 5} {incr i} { [c $B] message send -chat $CHAT -body "zq$i plain" }
            }
            file {
                for {set i 1} {$i <= 5} {incr i} {
                    set path [file join $::test::room_rate::Dir zq$i.txt]
                    set f [open $path w]; puts $f "file zq$i"; close $f
                    [c $B] message send_file -chat $CHAT -path $path
                }
            }
            forward - forwardfile {
                foreach m [sources [expr {$kind eq "forwardfile"}]] {
                    if {![regexp {zq[0-9]} $m]} continue
                    lappend ids [dict get $m id]
                }
                foreach id [lrange $ids end-4 end] { [c $B] message forward -chat $B -id $id -to $CHAT }
            }
        }
        typed
    }

    set all {failed {} arrived {zq1 zq2 zq3 zq4 zq5 zqt} shown {zq1 zq2 zq3 zq4 zq5 zqt}}
    foreach {where writer con} {here firstb@example.local {} s2s rosa@remote.local s2sRig} {
        foreach {kind says} {
            text {five messages sent at once}
            forward {five messages forwarded at once}
            file {five files sent at once}
            forwardfile {five files forwarded at once}
        } {
            test room-rate-$where-$kind "$says, and one written meanwhile, all arrive once and in order" \
                -constraints [list withServer roomRate {*}$con] \
                -setup [list ::test::room_rate::setup $writer] \
                -body "::test::room_rate::burst $kind; ::test::room_rate::outcome 6 $where-$kind" \
                -cleanup {::test::room_rate::cleanup} -result $all
        }
        foreach {kind says} {text {five messages} forward {five forwards}} {
            test room-rate-$where-omemo-$kind "$says at once into an encrypted room, and one written meanwhile, all arrive once and in order" \
                -constraints [list withServer roomRate {*}$con] \
                -setup [list ::test::room_rate::setup $writer 1] \
                -body "::test::room_rate::burst $kind; ::test::room_rate::outcome 6 $where-omemo-$kind" \
                -cleanup {::test::room_rate::cleanup} -result $all
        }
    }
}
::tcltest::cleanupTests
