# A mention in a channel of a MUX room that this device has never opened,
# against the service itself (mux-0 §8): a member subscribed at `mentions`
# and in no channel is sent XEP-0452's copy of the message, and it is filed
# and told as a message of the channel's.
#
# Needs a MUX component on the rig's component port, as test_mux_create.tcl
# (tests/servers/with_mux.sh). Skipped otherwise.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_mention_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME romeo@example.local
    variable B juliet@example.local
    variable Seq 0
    variable Told {}

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]
    # An image that makes unencrypted channels (MUX 0.4.0 with that policy):
    # with_mux.sh says it for a checkout, by hand MUX_CLEAR=1 for an image.
    testConstraint muxClear [expr {[info exists ::env(MUX_CLEAR)] && $::env(MUX_CLEAR) eq "1"}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc mux {acc args} {
        variable TIMEOUT
        set v [namespace current]::_m[incr [namespace current]::Seq]
        set $v ""
        [c $acc] mux {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how ne "ok"} { error "mux [lindex $args 0]: $r" }
        return $r
    }

    proc c {acc} { tacky client $acc }

    proc bringUp {} {
        variable HOST
        variable ME
        variable B
        variable TIMEOUT
        server_tacky
        foreach acc [list $ME $B] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $ME $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
    }

    test mux-mention-1 {a clear channel whose level is mentions, unknown to this device and never opened: a message naming nobody leaves no trace, one naming us is a <New> of the channel's chat with mentions_me 1 and the room's stanza-id, no <Mentioned>, and the chat's last line with one unread mention} -constraints {muxRig muxClear} -setup {
        bringUp
    } -body {
        variable ME
        variable B
        variable Told {}
        set room [dict get [mux $ME create -service $::env(XMPP_COMPONENT_DOMAIN) -name Mentions -template community -join_model open -public 1] room]
        set ch [dict get [lindex [dict get [mux $ME create_channel -room $room -slug talk -name Talk -kind text -encryption none] channels] 0] jid]
        mux $B join -room $room -nick Juliet
        mux $B set_subscription -room $room -channel $ch -level mentions
        [c $B] mux StoreRecord $ch ""
        tacky muc join -acc $ME -jid $ch -nick Romeo
        waitUntil {[[c $ME] muc is_joined -jid $ch]}
        settle 1000
        foreach e {<New> <Mentioned>} {
            tacky listen message $e -acc $B [list apply {{ns e a} { lappend ${ns}::Told [list $e $a] }} [namespace current] $e]
        }
        tacky message send -acc $ME -chat $ch?join -body "to nobody"
        settle 1500
        tacky message send -acc $ME -chat $ch?join -body "Juliet: yes" \
            -mentions [list [dict create begin 0 end 6 uri xmpp:$ch/Juliet]]
        waitUntil {[llength $Told]}
        settle 1000
        set out [lmap t $Told {
            lassign $t e a
            if {$e ne "<New>"} { list $e } else {
                set m [dict get $a -message]
                list $e [expr {[dict get $m chat_jid] eq "$ch?join"}] [dict get $m content body] \
                    [dict get $m mentions_me] [expr {[dict get $m server_id] ne ""}]
            }
        }]
        set row [lindex [lmap r [tacky chatlist get -acc $B] { if {[dict get $r jid] ni [list $ch $ch?join]} continue; set r }] 0]
        lappend out [lmap k {unread unread_mentions} { dict getdef $row $k "" }]
    } -cleanup {
        server_tacky_destroy
    } -result {{<New> 1 {Juliet: yes} 1 1} {1 1}}
}

namespace delete ::test::mux_mention_int
cleanupTests
