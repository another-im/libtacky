# A MUX channel's permissions told without asking: when an admin changes a
# channel's overwrites, the MUX service sends each member present in the
# channel its own presence again with its <permissions/> (the member dict's
# `self`, which tacky::xmpp::mucservice puts into the member's presence to
# its own sessions, since 1.3.0), and the client's mux module raises
# <PermissionsChanged> from it (mux.tcl OnPresence), so a member learns of
# the change at once rather than at its next `mux permissions`.
#
#   mux-perms-1  romeo denies everyone send in a channel juliet is in:
#                juliet hears <PermissionsChanged> for the channel without
#                send; the overwrite cleared, again with send
#
# Needs a MUX component on the rig's component port that runs on a
# libtacky with that mucservice (tests/servers/with_mux.sh with MUX_SRC,
# the service from source on this tree, or an image after mux 0.2.0-rc1):
# MUX_E2E=1 and MUX_SELF_PERMS=1, which with_mux.sh sets then.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_perms_int {
    variable D [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] ? $::env(XMPP_COMPONENT_DOMAIN) : "mux.example.local"}]
    variable TIMEOUT 20000
    variable R romeo@example.local
    variable J juliet@example.local
    variable ROOM prm@$D
    variable DEV prm.dev@$D
    variable EVERYONE https://ns.another.im/mux/hat/everyone
    variable Seq 0
    variable Heard {}

    testConstraint muxSelfPerms [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(MUX_SELF_PERMS)] && $::env(MUX_SELF_PERMS) eq "1"}]

    proc settle {ms} {
        set v [namespace current]::_s[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }
    proc call {acc module args} {
        variable TIMEOUT
        set v [namespace current]::_c[incr [namespace current]::Seq]
        set $v ""
        [tacky client $acc] $module {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how eq "error"} { error "$module [lindex $args 0]: $r" }
        return $r
    }
    # The last <PermissionsChanged> juliet heard for DEV after FROM for
    # which {*}MATCH ALLOW holds, waited for.
    proc waitPerm {from match {ms 15000}} {
        variable Heard
        variable DEV
        set end [expr {[clock milliseconds] + $ms}]
        while 1 {
            set hit ""
            foreach a [lrange $Heard $from end] {
                if {[dict getdef $a -channel ""] eq $DEV && [{*}$match [dict getdef $a -allow {}]]} { set hit $a }
            }
            if {$hit ne "" || [clock milliseconds] > $end} { return $hit }
            settle 100
        }
    }

    test mux-perms-1 \
        {romeo's set_overwrites denying everyone send in dev reaches juliet, present in dev, as <PermissionsChanged> -channel dev without send, with no permissions call of hers; cleared, as <PermissionsChanged> with send} \
        -constraints {withServer muxSelfPerms} \
        -setup { server_tacky } \
        -body {
            variable R
            variable J
            variable D
            variable ROOM
            variable DEV
            variable EVERYONE
            variable TIMEOUT
            foreach a [list $R $J] {
                set u [jid username $a]
                tacky account add -acc $a -password ${u}pass -domain $::test::server::HOST -username $u
                tacky account enable -acc $a
            }
            wait_events [lmap a [list $R $J] { list message <CatchupDone> -acc $a -jid "" }] $TIMEOUT
            set l [tacky listen mux <PermissionsChanged> -acc $J \
                [list apply {{a} { lappend ::test::mux_perms_int::Heard $a }}]]
            call $R mux create -service $D -slug prm -name Perms -public 1 -join_model open
            call $R mux create_channel -room $ROOM -slug dev -name Dev
            call $J mux join -room $ROOM -nick juliet
            tacky muc join -acc $J -jid $DEV -nick juliet
            wait_events [list [list muc <Joined> -acc $J -jid $DEV]] $TIMEOUT
            settle 1000
            set ow [call $R mux overwrites -channel $DEV]
            set m [llength $::test::mux_perms_int::Heard]
            set set [call $R mux set_overwrites -channel $DEV -version [dict get $ow version] \
                -overwrites [list [dict create hat $EVERYONE allow {} deny {send}]]]
            set off [waitPerm $m {apply {{allow} { expr {"view" in $allow && "send" ni $allow} }}}]
            set m [llength $::test::mux_perms_int::Heard]
            # An overwrite with nothing allowed or denied clears it.
            call $R mux set_overwrites -channel $DEV -version [dict get $set version] \
                -overwrites [list [dict create hat $EVERYONE allow {} deny {}]]
            set on [waitPerm $m {apply {{allow} { expr {"send" in $allow} }}}]
            tacky unlisten $l
            catch {call $R mux destroy -room $ROOM -reason rig}
            list [expr {$off ne ""}] [dict getdef $off -room ""] [expr {$on ne ""}]
        } -cleanup { catch {server_tacky_destroy} } \
        -result [list 1 $::test::mux_perms_int::ROOM 1]

    cleanupTests
}
namespace delete ::test::mux_perms_int
