# Backported from legacy-tacky/tests/tacky_integration/test_muc_edit.tcl on
# 2026-09-18. The one change: `tacky_init` in bringUp became `server_tacky`,
# which makes the front end transient and hands it the test server's
# certificate (`-tls-ca $::env(SPOOF_SSL_CERT)`); without it no connection
# completes against the launcher's self-signed server. `muc join -history`,
# `muc create_instant`, `message send/edit`, the message events and
# `messagestore get latest` (whose message dicts still carry own_id,
# server_id, timestamp and raw_xml) are unchanged in this tree, so both test
# bodies are as they were.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# End-to-end regression for the XEP-0308 MUC correction id (the bug where an
# edit in a room shows up as a fresh message on other clients). Two accounts
# join a real Prosody room; one sends then edits; we assert the correction's
# on-wire <replace id> is the message's origin-id (the id peers correlate
# against), NOT the room-assigned stanza-id. A tacky<->tacky body/dedup check
# alone can't catch this: our own receiver matches the id-triple leniently, so
# it would tolerate a stanza-id here; only the wire value exposes the defect.
namespace eval ::test::muc_edit_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM "muctest@conference.example.local"
    variable CHAT "muctest@conference.example.local?join"

    variable _awaitCounter 0

    # Register a listener, run $script (its last arg), and return the event's
    # argument list once it fires. Errors on timeout.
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

    # Join $acc to the room. The first joiner creates a locked instant room;
    # $unlock submits the empty owner config form so a second occupant can
    # enter (Prosody keeps a freshly created room locked until then).
    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        set ev [awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }]
        if {$unlock} {
            variable TIMEOUT
            set done [namespace current]::_unlock_[incr [namespace current]::_awaitCounter]
            set ${done} 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        return $ev
    }

    proc msgs {acc} {
        variable CHAT
        return [dict get \
            [[tacky client $acc] message messagestore get latest $CHAT] messages]
    }

    proc rowOfBody {acc body} {
        set found ""
        foreach m [msgs $acc] {
            if {[::test::helpers::msgText $m] eq $body} { set found $m }
        }
        return $found
    }

    proc setup {} {
        variable ROMEO
        variable JULIET
        bringUp
        joinRoom $ROMEO romeo 1
        joinRoom $JULIET juliet
    }

    # Only Juliet joins, so Romeo can later join a room that already has
    # history - the cold-join case.
    proc setupJulietOnly {} {
        variable JULIET
        bringUp
        joinRoom $JULIET juliet 1
    }

    # Both in the room, Romeo without stream management.
    proc setupRomeoWithoutSm {} {
        variable ROMEO
        variable JULIET
        bringUp 0
        joinRoom $ROMEO romeo 1
        joinRoom $JULIET juliet
    }

    # $romeoSm 0 brings Romeo up without stream management (conn -sm 0).
    proc bringUp {{romeoSm 1}} {
        # A room of the case's own: a server may keep one for ever, with
        # the case before's owner (anotherim-server's Openfire does).
        variable ROOM "muctest-[clock microseconds]@conference.example.local"
        variable CHAT ${ROOM}?join
        variable HOST
        variable ROMEO
        variable JULIET

        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass \
            -domain $HOST -username juliet

        if {!$romeoSm} {
            [tacky client $ROMEO] conn configure -sm 0
        }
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
        -setup { ::test::muc_edit_int::setup }
        -cleanup { ::test::muc_edit_int::cleanup }
    }

    # Without stream management a room message is confirmed in the session,
    # by the room's echo or by the ping behind the send, whichever comes
    # first, and the other occupant gets it.
    test muc-int-send-confirmed-without-sm \
        {without SM a room message is confirmed and delivered} \
        -constraints withServer \
        -setup { ::test::muc_edit_int::setupRomeoWithoutSm } \
        -cleanup { ::test::muc_edit_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            awaitEvent message <New> -acc $JULIET -jid $CHAT {
                set confirmed [awaitEvent message <Confirmed> -acc $ROMEO -jid $CHAT {
                    [tacky client $ROMEO] message send -chat $CHAT -body "room without sm"
                }]
            }
            list [dict get [[tacky client $ROMEO] conn status] sm_enabled] \
                [dict get $confirmed -server_status] \
                [expr {[rowOfBody $JULIET "room without sm"] ne ""}]
        } -result {0 {} 1}

    # maxstanzas 0 suppresses the room's own replay, so the archive query is
    # the only thing that can supply the message.
    test muc-int-join-syncs-room-archive \
        {joining a room pulls its archive, with no help from the join replay} \
        -constraints withServer \
        -setup { ::test::muc_edit_int::setupJulietOnly } \
        -cleanup { ::test::muc_edit_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT

            # Wait for the room's echo, so the message is archived before
            # Romeo asks for the archive.
            awaitEvent message <Confirmed> -acc $JULIET -jid $CHAT {
                [tacky client $JULIET] message send -chat $CHAT -body "archived"
            }

            set before [llength [msgs $ROMEO]]
            awaitEvent message <CatchupDone> -acc $ROMEO -jid $CHAT {
                [tacky client $ROMEO] muc join -jid $ROOM -nick romeo \
                    -history {maxstanzas 0}
            }
            list $before [expr {[rowOfBody $ROMEO "archived"] ne ""}]
        } -result {0 1}

    # On MongooseIM too, whose rooms send no occupant ids (XEP-0421): a
    # correction heard live goes by the present occupant's nick.
    test muc-int-edit-replace-id-is-origin-not-stanza-id \
        {a MUC correction goes out referencing the origin-id, not the room stanza-id} \
        {*}$common -constraints {withServer} \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT

            # Juliet posts to the room; wait until Romeo receives it.
            awaitEvent message <New> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message send -chat $CHAT -body "первое"
            }

            # The origin-id is Juliet's own_id, reflected verbatim to every
            # occupant as the message @id (peers correlate corrections against
            # it). The stanza-id is the room-assigned server_id Romeo recorded.
            set jRow [rowOfBody $JULIET "первое"]
            set rRow [rowOfBody $ROMEO "первое"]
            set originId [dict get $jRow own_id]
            set serverId [dict get $rRow server_id]
            if {$originId eq "" || $serverId eq ""} {
                error "expected Juliet own_id and Romeo server_id; got\
                       own_id='$originId' server_id='$serverId'"
            }
            if {$originId eq $serverId} {
                error "own_id and server_id coincide ($originId); the room did\
                       not assign a distinct stanza-id, test can't discriminate"
            }

            # Juliet edits her own message; wait for Romeo's in-place patch.
            set jts [dict get $jRow timestamp]
            awaitEvent message <Edited> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message edit \
                    -chat $CHAT -id [row_id_of [tacky client $JULIET] $CHAT $jts] -body "второе"
            }

            # Romeo's stored row: the correction applied in place (no dup),
            # and its recorded wire form references the origin-id.
            # This case's rows alone (an archive that outlives the room
            # shows earlier cases' and runs' lines too: below).
            set rts [dict get $rRow timestamp]
            set rMsgs [lmap m [msgs $ROMEO] {
                if {[dict get $m timestamp] < $rts} continue
                set m
            }]
            set nFirst 0
            set nSecond 0
            set raw_xml ""
            foreach m $rMsgs {
                switch -- [::test::helpers::msgText $m] {
                    "первое" { incr nFirst }
                    "второе" { incr nSecond; set raw_xml [dict get $m raw_xml] }
                }
            }
            set replaceId ""
            regexp {<replace [^>]*id='([^']*)'} $raw_xml -> replaceId

            list [expr {$nSecond == 1}] [expr {$nFirst == 0}] \
                 [expr {$replaceId eq $originId}] \
                 [expr {$replaceId eq $serverId}]
        } -result {1 1 1 0}

    # Conversations reacts to a corrected message by the stanza-id of its
    # newest correction. Juliet sends such a reaction by hand, naming the id
    # the room gave her correction; Romeo shows it on the original. Here the
    # correction's ids are message_alias rows naming the original, so the
    # check before the reaction is that Romeo's store resolves the
    # correction's stanza-id to the original's time (upstream tacky b47c648
    # read the alias table's columns, which this store does not have).
    test muc-int-reaction-by-correction-stanza-id \
        {a reaction naming a correction's stanza-id shows on the corrected message} \
        {*}$common -constraints {withServer} \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT

            awaitEvent message <New> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message send -chat $CHAT -body "helo"
            }
            set jts [dict get [rowOfBody $JULIET "helo"] timestamp]
            set rts [dict get [rowOfBody $ROMEO "helo"] timestamp]
            awaitEvent message <Edited> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message edit \
                    -chat $CHAT -id [row_id_of [tacky client $JULIET] $CHAT $jts] -body "hello"
            }
            # The row's wire form is now the correction's, as the room
            # relayed it: its <stanza-id/> is the id the room gave it.
            set corrSid ""
            regexp {<stanza-id\s[^>]*?\sid='([^']*)'} \
                [dict get [rowOfBody $ROMEO "hello"] raw_xml] -> corrSid
            if {$corrSid eq ""} { error "no stanza-id on the correction Romeo stored" }
            set aliased [expr {[[tacky client $ROMEO] message messagestore \
                resolveTargetTs $CHAT $corrSid] == $rts}]

            awaitEvent message <Reactions> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] conn writeImmediate [j message -type groupchat -to $ROOM {
                    j reactions -ns urn:xmpp:reactions:0 -id $corrSid {
                        j reaction -body 👍
                    }
                    j store -ns urn:xmpp:hints
                }]
            }
            set row [rowOfBody $ROMEO "hello"]
            # This case's rows alone: the room is the suite's, and an
            # archive that outlives it (Openfire keeps a room's log after
            # the room is gone, and the next room of that name reads it
            # again) shows Romeo at his join the lines of the cases and
            # runs before.
            set mine [lmap m [msgs $ROMEO] {
                if {[dict get $m timestamp] < $rts} continue
                set m
            }]
            list $aliased [llength $mine] [dict keys [dict get $row reactions]]
        } -result {1 1 👍}
    # A room's private chat (room/nick): the room is semi-anonymous and
    # Juliet no moderator, so she sees no real JID, and the room need stamp
    # no occupant-id on a private message. Romeo's correction, from the
    # same occupant JID as his message, patches it on Juliet's side
    # (2026-12-04: it showed as a second message).
    test muc-int-pm-correction-patches-the-message \
        {a correction in a room's private chat patches the message for a non-moderator in a semi-anonymous room} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            set toJuliet $ROOM/juliet
            set fromRomeo $ROOM/romeo
            # Semi-anonymous as the case needs it: Openfire 5.1.2's instant
            # room shows real JIDs to anyone, ejabberd's and Prosody's to
            # moderators alone. The owner says so where it is not; the 104
            # has the room's disco#info asked again.
            set r [tacky client $ROMEO]
            if {[$r muc ShowsRealJids $ROOM]} {
                set form [::tacky::forms::apply [wait_call $r muc get_config -jid $ROOM] \
                    {muc#roomconfig_whois moderators}]
                wait_call $r muc set_config -jid $ROOM -form $form
                set deadline [expr {[clock milliseconds] + 10000}]
                while {[$r muc ShowsRealJids $ROOM] && [clock milliseconds] < $deadline} {
                    after 100 {set ::test::muc_edit_int::_tick 1}; vwait ::test::muc_edit_int::_tick
                }
            }
            awaitEvent message <New> -acc $JULIET -jid $fromRomeo {
                [tacky client $ROMEO] message send -chat $toJuliet -body "pm helo"
            }
            set rRow ""
            foreach m [dict get [[tacky client $ROMEO] message messagestore get latest $toJuliet] messages] {
                if {[::test::helpers::msgText $m] eq "pm helo"} { set rRow $m }
            }
            set ev [awaitEvent message <Edited> -acc $JULIET -jid $fromRomeo {
                [tacky client $ROMEO] message edit -chat $toJuliet \
                    -id [row_id_of [tacky client $ROMEO] $toJuliet [dict get $rRow timestamp]] \
                    -body "pm hello"
            }]
            set jMsgs [dict get [[tacky client $JULIET] message messagestore get latest $fromRomeo] messages]
            list [llength $jMsgs] [::test::helpers::msgText [lindex $jMsgs 0]] \
                [dict get [lindex $jMsgs 0] edited] \
                [[tacky client $ROMEO] muc ShowsRealJids $ROOM] \
                [[tacky client $JULIET] muc my_role -jid $ROOM]
        } -result {1 {pm hello} 1 0 participant}
    # Whose address a forward shows (files/forwarding.tcl Shown): a line of
    # a direct chat forwarded into the room, as the other occupant gets it.
    test muc-int-forward-into-a-semi-anonymous-room-names-no-jid \
        {Romeo forwards Juliet's direct message into a room: where the members do not see each other's JIDs the forward names hers nowhere, in one that shows them its inner from does} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT
            set r [tacky client $ROMEO]
            set out {}
            foreach whois {moderators anyone} {
                set shows [expr {$whois eq "anyone"}]
                if {[$r muc ShowsRealJids $ROOM] != $shows} {
                    set form [::tacky::forms::apply [wait_call $r muc get_config -jid $ROOM] \
                        [list muc#roomconfig_whois $whois]]
                    wait_call $r muc set_config -jid $ROOM -form $form
                    set deadline [expr {[clock milliseconds] + 10000}]
                    while {[$r muc ShowsRealJids $ROOM] != $shows && [clock milliseconds] < $deadline} {
                        after 100 {set ::test::muc_edit_int::_tick 1}; vwait ::test::muc_edit_int::_tick
                    }
                }
                set body "told to romeo alone, $whois"
                awaitEvent message <New> -acc $ROMEO -jid $JULIET {
                    [tacky client $JULIET] message send -chat $ROMEO -body $body
                }
                set row ""
                foreach m [dict get [$r message messagestore get latest $JULIET] messages] {
                    if {[::test::helpers::msgText $m] eq $body} { set row $m }
                }
                awaitEvent message <New> -acc $JULIET -jid $CHAT {
                    $r message forward -chat $JULIET -to $CHAT \
                        -id [row_id_of $r $JULIET [dict get $row timestamp]]
                }
                set got [lindex [msgs $JULIET] end]
                set raw [dict get $got raw_xml]
                # (The stanza's own `to` is Juliet: what is inside counts.)
                set inner [xsearch [::tacky::core::xml::parse $raw] forwarded -ns urn:xmpp:forward:0 message -get node]
                lappend out [expr {$inner ne ""}] [regexp {juliet@example} [::tacky::core::xml::write $inner]] \
                    [regexp {juliet@example} [::test::helpers::msgText $got]]
            }
            set out
        } -result {1 0 0 1 1 0}
}
