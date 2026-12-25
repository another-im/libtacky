# Room invitations against a real server: the XEP-0045 mediated form, which
# the room relays, and the XEP-0249 direct form, which is a plain message
# between the two contacts. Both surface as the same muc <Invite>, so a
# frontend acts on either identically (tacky/xmpp/modules/muc.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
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
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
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
                set c [dict getdef $m content {}]
                if {[dict getdef $c type ""] ne "invite"
                        || [dict getdef $c reason ""] ne $reason} continue
                dict get $c room
            }]
            list [llength $invites] [lindex $invites 0]
        } -result {1 invitetest@conference.example.local}

    # A fresh room per test, so no earlier run's affiliations linger.
    proc freshRoom {acc nick} {
        variable TIMEOUT
        set room "inv-[clock microseconds]@conference.example.local"
        awaitEvent muc <Joined> -acc $acc -jid $room {
            [tacky client $acc] muc join -jid $room -nick $nick
        }
        wait_call [tacky client $acc] muc create_instant -jid $room
        return $room
    }

    # The bare JIDs on one of $room's affiliation lists, as $acc reads it.
    proc listed {acc room what} {
        lsort [lmap i [wait_call [tacky client $acc] muc get_list -jid $room -what $what] {
            jid bare [dict get $i jid]
        }]
    }

    test muc-invite-int-owner-members-only \
        {an owner's mediated invite to a members-only room reaches the invitee and leaves them a member} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET

            set room [freshRoom $JULIET juliet]
            set c [tacky client $JULIET]
            set form [wait_call $c muc get_config -jid $room]
            wait_call $c muc set_config -jid $room \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]
            set ev [awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                $c muc invite -jid $room -to $ROMEO -reason "members only"
            }]
            set members {}
            for {set i 0} {$i < 25 && $ROMEO ni $members} {incr i} {
                after 200; update
                set members [listed $JULIET $room members]
            }
            list [dict get $ev -jid] [dict get $ev -reason] [expr {$ROMEO in $members}]
        } -match glob -result {inv-*@conference.example.local {members only} 1}

    # Interop vm/batch-2, issue 28: ejabberd writes the room's password into
    # the body of the invite it relays ("..., the password is 'P'"). The row
    # reads our own words, its kept stanza (the XML view) shows "[hidden]"
    # (since 1.2.6); the password reaches only <Invite>'s -password.
    # What $acc's chat list previews for $chat: its last message as the
    # host gets it (the stored stanza, raw_xml, is for the XML view alone
    # and never in a chat entry on the wire).
    proc preview {acc chat} {
        set entry [lsearch -inline -index 1 [[tacky client $acc] chatlist get] $chat]
        if {$entry eq ""} { error "no chat list entry for $chat" }
        set last [dict getdef $entry last_message {}]
        dict unset last raw_xml
        return $last
    }

    test muc-invite-int-password-stays-out-of-the-row \
        {a mediated invite to a password room is stored without the password in its body} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET

            set room [freshRoom $JULIET juliet]
            set c [tacky client $JULIET]
            set secret "pw[clock microseconds]"
            set form [wait_call $c muc get_config -jid $room]
            wait_call $c muc set_config -jid $room \
                -form [::tacky::forms::apply $form [list \
                    muc#roomconfig_passwordprotectedroom 1 \
                    muc#roomconfig_roomsecret $secret]]
            set ev [awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                $c muc invite -jid $room -to $ROMEO -reason "with a key"
            }]
            update
            set rows [dict get [[tacky client $ROMEO] message messagestore get \
                latest ${room}?join] messages]
            set bodies [lmap m $rows {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite"} continue
                list [dict getdef $m body ""] [dict get $ct body] [dict getdef $m raw_xml ""]
            }]
            list [dict get $ev -password] [llength $bodies] \
                [string first $secret $bodies] \
                [string first $secret [preview $ROMEO ${room}?join]]
        } -match glob -result {pw* 1 -1 -1}

    # Since 1.2.6 (interop vm/batch-2 C): Prosody relays a member's
    # invitation from a semi-anonymous room (an instant room's default)
    # naming the inviter by occupant JID, room/nick. With the stranger rule
    # closed and the two no contacts, it comes as a request once the room
    # says it is one, and the room is never told as a stranger. ejabberd,
    # MongooseIM and Openfire name the real JID there, a stranger's.
    test muc-invite-int-occupant-named-is-a-request \
        {with messages_from_strangers off, a semi-anonymous room's relayed invite naming its occupant JID reaches the invitee as an <Invite> request, with no <Blocked> for the room and no join; a second one while it is pending merges into it} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -setup { ::test::muc_invite_int::setup } \
        -cleanup { ::test::muc_invite_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET

            tacky setting set -key messages_from_strangers -value 0
            set room [freshRoom $JULIET juliet]
            set blocked [namespace current]::_blocked
            set $blocked {}
            set tag [tacky listen message <Blocked> -acc $ROMEO [list apply {{v args} {
                lappend $v [dict get $args -from]
            }} $blocked]]
            set ev [awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                [tacky client $JULIET] muc invite -jid $room -to $ROMEO -reason "occupant"
            }]
            after 300; update
            # Since 1.2.6 a second invitation while the request is pending
            # merges into it: no new <Invite>, no new row.
            set again [namespace current]::_again
            set $again 0
            set tag2 [tacky listen muc <Invite> -acc $ROMEO [list apply {{v args} {
                incr $v
            }} $again]]
            [tacky client $JULIET] muc invite -jid $room -to $ROMEO -reason "again"
            set rows 0
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            foreach m [dict get [[tacky client $ROMEO] message messagestore get latest \
                    ${room}?join] messages] {
                if {[dict getdef [dict getdef $m content {}] type ""] eq "invite"} { incr rows }
            }
            tacky unlisten $tag
            tacky unlisten $tag2
            list [dict get $ev -from] [dict get $ev -request] [dict get $ev -reason] \
                [expr {$room in [set $blocked]}] \
                [[tacky client $ROMEO] muc is_joined -jid $room] [set $again] $rows
        } -match glob -result {inv-*@conference.example.local/juliet 1 occupant 0 0 0 1}

    # An Android QA run of 2026-11-10 (app 0.8.0 on 1.2.7): the desktop app
    # invites into a members-only room as Conversations does -- the member
    # affiliation, a XEP-0249 direct invitation and the XEP-0045 mediated
    # one -- while the invitee is away. Back, the invitee holds the room's
    # request in room?join (pending, Join a tap away) and no 1:1 chat with
    # the room; accepting joins, and a message to the room's chat goes to
    # the room as groupchat. Since 1.2.8 the direct one carries a fallback
    # <body/>, so the archive keeps it too: it is juliet's message in her
    # chat, in our words and without the password, read joined once the
    # room is.
    test muc-invite-int-members-only-while-away \
        {an owner's member grant, direct and mediated invitations into a members-only room while the invitee is away: back, room?join holds the pending request and there is no 1:1 chat with the room; accepting joins and the room hears the invitee} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT

            set room [freshRoom $JULIET juliet]
            set c [tacky client $JULIET]
            set form [wait_call $c muc get_config -jid $room]
            wait_call $c muc set_config -jid $room \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]
            wait_call $c muc affiliation -jid $room -target $ROMEO -affiliation member
            tacky account disable -acc $ROMEO
            $c muc direct_invite -jid $room -to $ROMEO -reason "the team"
            $c muc invite -jid $room -to $ROMEO -reason "the team"
            # Both are with the server before romeo comes back.
            set ::test::muc_invite_int::pinged 0
            $c iq request -type get -to example.local -payload [j ping -ns urn:xmpp:ping] \
                -command {apply {{args} { incr ::test::muc_invite_int::pinged }}}
            wait_value ::test::muc_invite_int::pinged 1 $TIMEOUT
            after 300
            tacky account enable -acc $ROMEO
            wait_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]] $TIMEOUT
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            set r [tacky client $ROMEO]
            set store [list $r message messagestore]
            set requests [lmap m [dict get [{*}$store get latest ${room}?join] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite"} continue
                list [dict get $m timestamp] [dict get $ct state]
            }]
            set oneToOne [{*}$store hasChat $room]
            set direct [lmap m [dict get [{*}$store get latest $JULIET] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite" || [dict get $ct room] ne $room} continue
                list [dict get $ct room] [dict get $ct body]
            }]
            lassign [lindex $requests end] ts state
            awaitEvent muc <Joined> -acc $ROMEO -jid $room {
                $r muc accept_invite -chat ${room}?join -id [row_id_of $r ${room}?join $ts]
            }
            set heard [awaitEvent message <New> -acc $JULIET -jid ${room}?join {
                $r message send -chat ${room}?join -body "hello team"
            }]
            set directState [lmap m [dict get [{*}$store get latest $JULIET] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite" || [dict get $ct room] ne $room} continue
                dict get $ct state
            }]
            list [llength $requests] $state $oneToOne \
                [dict get $heard -message content body] \
                [expr {$direct eq [list [list $room "$JULIET invites you to the room $room"]]}] \
                $directState
        } -result {1 pending 0 {hello team} 1 joined}

    # r11 (2026-11-10): the app now invites into a members-only room by the
    # member grant and the XEP-0249 direct invitation alone. Sent while the
    # invitee is away, the direct one (bodied since 1.2.8, so archived) is
    # juliet's message in her chat after the catch-up, pending; accepting
    # that row joins the members-only room, and what romeo writes there
    # reaches juliet as the room's message. No chat with the room's JID
    # comes of it.
    test muc-invite-int-members-only-direct-only-while-away \
        {an owner's member grant and a direct invitation alone into a members-only room while the invitee is away: back, the inviter's chat holds the pending invite, accepting it joins and the room hears the invitee} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT

            set room [freshRoom $JULIET juliet]
            set c [tacky client $JULIET]
            set form [wait_call $c muc get_config -jid $room]
            wait_call $c muc set_config -jid $room \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]
            wait_call $c muc affiliation -jid $room -target $ROMEO -affiliation member
            tacky account disable -acc $ROMEO
            $c muc direct_invite -jid $room -to $ROMEO -reason "the team"
            set ::test::muc_invite_int::pinged 0
            $c iq request -type get -to example.local -payload [j ping -ns urn:xmpp:ping] \
                -command {apply {{args} { incr ::test::muc_invite_int::pinged }}}
            wait_value ::test::muc_invite_int::pinged 1 $TIMEOUT
            after 300
            tacky account enable -acc $ROMEO
            wait_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]] $TIMEOUT
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            set r [tacky client $ROMEO]
            set store [list $r message messagestore]
            set invites [lmap m [dict get [{*}$store get latest $JULIET] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite" || [dict get $ct room] ne $room} continue
                list [dict get $m timestamp] [dict get $ct state]
            }]
            set oneToOne [{*}$store hasChat $room]
            lassign [lindex $invites end] ts state
            awaitEvent muc <Joined> -acc $ROMEO -jid $room {
                $r muc accept_invite -chat $JULIET -id [row_id_of $r $JULIET $ts]
            }
            set heard [awaitEvent message <New> -acc $JULIET -jid ${room}?join {
                $r message send -chat ${room}?join -body "hello from romeo"
            }]
            set after [lmap m [dict get [{*}$store get latest $JULIET] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite" || [dict get $ct room] ne $room} continue
                dict get $ct state
            }]
            list [llength $invites] $state $oneToOne \
                [dict get $heard -message content body] $after
        } -result {1 pending 0 {hello from romeo} joined}

    # Forge #28 (app 0.8.0-rc9 on 1.2.3): after joining a room from an
    # invite the chat list held the room twice, the room and a contact-like
    # chat with the room's JID showing the invite's text and the room's
    # password. A password room, a direct and a mediated invitation while
    # the invitee is online, the invite accepted and the room joined, then a
    # reconnect whose catch-up reads both invitations back from the
    # archive: one entry for the room (room?join), none for its bare JID,
    # and the password in no entry's preview and no stored row's body.
    test muc-invite-int-password-room-joined-is-one-entry \
        {a password room joined from its invitations is one chat list entry, before and after a catch-up, and no entry or body shows the password} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT

            set room [freshRoom $JULIET juliet]
            set c [tacky client $JULIET]
            set secret "pw[clock microseconds]"
            set form [wait_call $c muc get_config -jid $room]
            wait_call $c muc set_config -jid $room \
                -form [::tacky::forms::apply $form [list \
                    muc#roomconfig_passwordprotectedroom 1 \
                    muc#roomconfig_roomsecret $secret]]
            awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                $c muc direct_invite -jid $room -to $ROMEO -reason "come" -password $secret
            }
            awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                $c muc invite -jid $room -to $ROMEO -reason "come"
            }
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            set r [tacky client $ROMEO]
            set store [list $r message messagestore]
            set ts [lindex [lmap m [dict get [{*}$store get latest ${room}?join] messages] {
                set ct [dict getdef $m content {}]
                if {[dict getdef $ct type ""] ne "invite"} continue
                dict get $m timestamp
            }] end]
            awaitEvent muc <Joined> -acc $ROMEO -jid $room {
                $r muc accept_invite -chat ${room}?join -id [row_id_of $r ${room}?join $ts]
            }
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            set look [list apply {{r room secret} {
                set entries [lmap e [$r chatlist get] {
                    set jid [dict get $e jid]
                    if {[string map {?join ""} $jid] ne $room} continue
                    set jid
                }]
                set leaks 0
                foreach e [$r chatlist get] {
                    set last [dict getdef $e last_message {}]
                    catch {dict unset last raw_xml}
                    if {[string first $secret $last] >= 0} { incr leaks }
                }
                foreach chat [list ${room}?join $room juliet@example.local] {
                    foreach m [dict get [$r message messagestore get latest $chat] messages] {
                        if {[string first $secret [dict getdef $m body ""]] >= 0} { incr leaks }
                        set ct [dict getdef $m content {}]
                        if {[string first $secret [dict getdef $ct body ""]] >= 0} { incr leaks }
                    }
                }
                list [lsort $entries] [$r message messagestore hasChat $room] $leaks
            }} $r $room $secret]
            set live [{*}$look]
            tacky account disable -acc $ROMEO
            tacky account enable -acc $ROMEO
            wait_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]] $TIMEOUT
            for {set i 0} {$i < 100 && ![[tacky client $ROMEO] muc is_joined -jid $room]} {incr i} {
                after 100; update
            }
            for {set i 0} {$i < 20} {incr i} { after 100; update }
            set r [tacky client $ROMEO]
            set back [{*}[lreplace $look end-2 end-2 $r]]
            list [expr {$live eq [list [list ${room}?join] 0 0]}] \
                [expr {$back eq [list [list ${room}?join] 0 0]}] $live $back
        } -match glob -result {1 1 *}

    # ejabberd lets only owners and admins invite unless the room says
    # otherwise (allow_user_invites, off by default) and answers anyone else
    # with an error message; Prosody lets anyone invite into an open room,
    # and so does Openfire 5.1.2 (romeo's invite reaches juliet), hence
    # `notOpenfire`. MongooseIM refuses as ejabberd does, by forbidden
    # rather than not-allowed and with no text: either condition is a
    # refusal, and the text is the server's to give.
    test muc-invite-int-refused-is-told \
        {an invite the room refuses comes back as muc <InviteFailed> naming the invitee} \
        -constraints {withServer notProsody notOpenfire} \
        -setup { ::test::muc_invite_int::setup } \
        -cleanup { ::test::muc_invite_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET

            set room [freshRoom $JULIET juliet]
            awaitEvent muc <Joined> -acc $ROMEO -jid $room {
                [tacky client $ROMEO] muc join -jid $room -nick romeo
            }
            set ev [awaitEvent muc <InviteFailed> -acc $ROMEO -jid $room {
                [tacky client $ROMEO] muc invite -jid $room -to nurse@example.local
            }]
            list [dict get $ev -to] [expr {[dict get $ev -error] in {not-allowed forbidden}}] \
                [expr {[dict get $ev -text] ne "" || $::env(XMPP_SERVER) eq "mongoose"}]
        } -result {nurse@example.local 1 1}

    # The tester, 2026-11-24: "everywhere it says the server doesn't allow
    # inviting you, but you still got in". In a members-only room ejabberd
    # refuses a member's mediated invitation (not-allowed: invitations are
    # the owners' and admins' unless the room lets members invite), and the
    # refusal is the room's true word on that invitation; the invitee, a
    # member already, joins anyway, and a direct invitation (XEP-0249)
    # reaches them with no refusal. The app sends someone the room already
    # counts as a member the direct one (anotherim-js MucRoom.inviteAll).
    test muc-invite-int-member-inviter \
        {a member's mediated invite into a members-only room is refused and never reaches the invitee; the direct one reaches them, and the invitee, a member, joins} \
        -constraints {withServer notProsody notMongoose notPlainOpenfire} \
        -setup {
            ::test::muc_invite_int::setup
            tacky account add -acc test@example.local -password testpass \
                -domain example.local -username test
            tacky account enable -acc test@example.local
            wait_events {
                {conn <State> -acc test@example.local -state connected}
                {message <CatchupDone> -acc test@example.local -jid ""}
            }
        } \
        -cleanup { ::test::muc_invite_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET

            set owner test@example.local
            set room [freshRoom $owner test]
            set o [tacky client $owner]
            set form [wait_call $o muc get_config -jid $room]
            wait_call $o muc set_config -jid $room \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]
            wait_call $o muc affiliation -jid $room -target $JULIET -affiliation member
            wait_call $o muc affiliation -jid $room -target $ROMEO -affiliation member
            awaitEvent muc <Joined> -acc $JULIET -jid $room {
                [tacky client $JULIET] muc join -jid $room -nick juliet
            }
            set heard [namespace current]::_member_invites
            set $heard 0
            set tag [tacky listen muc <Invite> -acc $ROMEO -jid $room \
                [list apply {{v args} { incr $v }} $heard]]
            set refused [awaitEvent muc <InviteFailed> -acc $JULIET -jid $room {
                [tacky client $JULIET] muc invite -jid $room -to $ROMEO
            }]
            for {set i 0} {$i < 10} {incr i} { after 100; update }
            set viaRoom [set $heard]
            tacky unlisten $tag
            awaitEvent muc <Invite> -acc $ROMEO -jid $room {
                [tacky client $JULIET] muc direct_invite -jid $room -to $ROMEO
            }
            awaitEvent muc <Joined> -acc $ROMEO -jid $room {
                [tacky client $ROMEO] muc join -jid $room -nick romeo
            }
            # XEP-0045 7.8.2 says <forbidden/>, ejabberd <not-allowed/>.
            list [dict get $refused -to] [expr {[dict get $refused -error] in {not-allowed forbidden}}] $viaRoom \
                [[tacky client $ROMEO] muc is_joined -jid $room]
        } -result {romeo@example.local 1 0 1}
}
