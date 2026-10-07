# Room invitations against a real server: the XEP-0045 mediated form, which
# the room relays, and the XEP-0249 direct form, which is a plain message
# between the two contacts. Both surface as the same muc <Invite>, so a
# frontend acts on either identically (tacky/xmpp/client/modules/muc.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_invite_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM "invitetest@conference.example.local"

    variable _awaitCounter 0

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]

        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""

        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]

        uplevel 1 $script

        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }

        tacky unlisten $tag
        return [set $var]
    }

    # As test_muc_edit.tcl: join, and unlock a room the server just created.
    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }
        if {$unlock} {
            variable TIMEOUT
            set done [namespace current]::_unlock_[incr [namespace current]::_awaitCounter]
            set ${done} 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET

        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass \
            -domain $HOST -username juliet

        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET

        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
            {message <CatchupDone> -acc juliet@example.local}
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_invite_int::setup }
        -cleanup { ::test::muc_invite_int::cleanup }
    }

    test muc-invite-int-mediated \
        {a mediated invite from an occupant reaches the invitee as muc <Invite>} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM

            joinRoom $JULIET juliet 1
            set ev [awaitEvent muc <Invite> -acc $ROMEO -jid $ROOM {
                [tacky client $JULIET] muc invite -jid $ROOM -to $ROMEO \
                    -reason "come in"
            }]
            # The room relays the invite and names the inviter as it sees fit:
            # a semi-anonymous room (both rigs' default) gives the occupant
            # JID, a non-anonymous one the real JID. Either way someone is
            # named; the room and the reason are what the invitee acts on.
            list [dict get $ev -jid] [expr {[dict get $ev -from] ne ""}] \
                [dict get $ev -reason]
        } -result {invitetest@conference.example.local 1 {come in}}

    test muc-invite-int-direct \
        {a XEP-0249 direct invite, a plain message between contacts, is the same <Invite>} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM

            set ev [awaitEvent muc <Invite> -acc $ROMEO -jid $ROOM {
                [tacky client $JULIET] conn writeImmediate [j message -to $ROMEO {
                    j x -ns jabber:x:conference -jid $ROOM \
                        -reason "no room needed" -password secret
                }]
            }]
            list [dict get $ev -jid] [jid bare [dict get $ev -from]] \
                [dict get $ev -reason] [dict get $ev -password]
        } -result {invitetest@conference.example.local juliet@example.local {no room needed} secret}

    test muc-invite-int-direct-is-an-invite-row \
        {the direct invite is also juliet's message in romeo's 1:1 chat with her, as one invite row naming the room} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM

            # A reason of this run's own: the chat holds whatever earlier
            # tests and suites archived, the direct invite above among them.
            set reason "direct [clock microseconds]"
            awaitEvent muc <Invite> -acc $ROMEO -jid $ROOM {
                [tacky client $JULIET] conn writeImmediate [j message -to $ROMEO {
                    j x -ns jabber:x:conference -jid $ROOM -reason $reason
                }]
            }
            update
            # Since the group-call merge a direct XEP-0249 invite is the
            # inviter's message in their 1:1 chat (message.tcl, "Invites"),
            # its content {type invite room inviter reason state body}.
            set rows [dict get [[tacky client $ROMEO] message messagestore get \
                latest $JULIET] messages]
            set invites [lmap m $rows {
                set c [dict get $m content]
                if {[dict getdef $c type ""] ne "invite"
                        || [dict getdef $c reason ""] ne $reason} continue
                dict get $c room
            }]
            list [llength $invites] [lindex $invites 0]
        } -result {1 invitetest@conference.example.local}
}
