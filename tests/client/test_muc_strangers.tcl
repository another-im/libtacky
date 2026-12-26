# The stranger rule at the MUC module's door: what it claims
# outside a joined room's traffic -- invitations, declines, voice requests, an
# affiliation change while out -- passes only on the word of the party that
# really sent it, and only as the normal message XEP-0045 and XEP-0249 send;
# a stanza of any other type is no invitation and meets the rule wherever its
# type takes it. Beside test_message_strangers.tcl, which holds the 1:1 side.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ms_common [tacky_env -mock conn -account $acc -capture-emit 1]

proc ms_closed {} { tacky setting set -key messages_from_strangers -value 0 }

proc ms_friend {jid} {
    $::_client roster StoreItem [j item -jid $jid -subscription both]
}

proc ms_blocked {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<Blocked>"} continue
        dict get [lrange $e 2 end] -from
    }
}

proc ms_events {name} {
    llength [lsearch -all -index 1 [lsearch -all -inline -index 0 $::_emitted muc] $name]
}

proc ms_event {name} {
    set e [lindex [lsearch -all -inline -index 1 \
        [lsearch -all -inline -index 0 $::_emitted muc] $name] end]
    lrange $e 2 end
}

proc ms_join {room} {
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

proc ms_rows {chat} {
    llength [dict get [$::_client message messagestore get latest $chat] messages]
}

# A mediated invitation as $from sends it, naming $inviter.
proc ms_invite {from inviter args} {
    $::_client conn feed [j message -from $from {*}$args {
        j x -ns http://jabber.org/protocol/muc#user {
            j invite -from $inviter { j reason -body "come in" }
        }
    }]
}

# -- Mediated invitations: the room vouches, not the name inside -------------

# The disco#info query sent to $to, or "".
proc ms_info_query {to} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $to
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set found $st
        }
    }
    return $found
}

# $to answers its disco#info query with one identity of $category/$type, or
# with an item-not-found error when $category is "error".
proc ms_info_answer {to category {type text}} {
    set q [ms_info_query $to]
    if {$category eq "error"} {
        $::_client conn feed [j iq -type error -from $to -id [xsearch $q -get @id] {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        return
    }
    $::_client conn feed [j iq -type result -from $to -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category $category -type $type
        }
    }]
}

test muc-strangers-forged-mediated-invite-naming-a-contact-is-dropped \
    {a stranger sending a muc#user invite from its own JID, naming a contact as the inviter, is told as <Blocked> and invites nobody once its JID answers as no room} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_invite mallory@evil.example friend@example.org/pc
        set before [list [ms_events <Invite>] [ms_blocked]]
        ms_info_answer mallory@evil.example account registered
        list $before [ms_events <Invite>] [ms_blocked]
    } -result {{0 {}} 0 mallory@evil.example}

test muc-strangers-contact-named-invite-from-an-unknown-room-is-a-request \
    {a mediated invitation from a room we do not know, naming a contact, is asked of the room and, as it answers as a conference, comes as an <Invite> with request 1 for the host to accept or decline} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_invite new@muc.example.org friend@example.org/pc
        set asked [expr {[ms_info_query new@muc.example.org] ne ""}]
        ms_info_answer new@muc.example.org conference
        set ev [ms_event <Invite>]
        list $asked [ms_events <Invite>] [dict get $ev -jid] [dict get $ev -from] \
            [dict get $ev -request] [ms_blocked]
    } -result {1 1 new@muc.example.org friend@example.org/pc 1 {}}

test muc-strangers-contact-named-invite-from-a-room-that-does-not-answer-is-dropped \
    {a contact-named invitation whose room answers its disco#info with an error, its service no conference one, is told as <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_invite gone@muc.example.org friend@example.org/pc
        ms_info_answer gone@muc.example.org error
        ms_info_answer muc.example.org server im
        list [ms_events <Invite>] [ms_blocked]
    } -result {0 gone@muc.example.org}

# anotherim-server issue #8: a private MUX room is item-not-found to who is
# no member yet, as the invitee of a member who may not invite is.
test muc-strangers-contact-named-invite-from-a-hidden-room-is-a-request \
    {a contact-named invitation whose room answers item-not-found is asked of the room's service: a conference one, or a MUX one by its feature, makes it an <Invite> with request 1, one row, no <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_invite hidden@muc.example.org friend@example.org/pc
        ms_info_answer hidden@muc.example.org error
        set before [ms_events <Invite>]
        ms_info_answer muc.example.org conference
        set ev [ms_event <Invite>]
        ms_invite proj@mux.example.org friend@example.org/pc
        ms_info_answer proj@mux.example.org error
        $::_client conn feed [j iq -type result -from mux.example.org \
                -id [xsearch [ms_info_query mux.example.org] -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category component -type generic
                j feature -var https://ns.another.im/mux/0
            }
        }]
        list $before [dict get $ev -jid] [dict get $ev -request] [ms_events <Invite>] [ms_blocked] \
            [ms_rows hidden@muc.example.org?join] [ms_rows proj@mux.example.org?join]
    } -result {0 hidden@muc.example.org 1 2 {} 1 1}

test muc-strangers-stranger-named-invite-from-an-unknown-room-is-dropped-unasked \
    {a mediated invitation from an unknown room naming a stranger is told as <Blocked> at once, and the room is not asked} \
    {*}$ms_common -body {
        ms_closed
        ms_invite new@muc.example.org nobody@example.net/pc
        list [ms_events <Invite>] [ms_blocked] \
            [expr {[ms_info_query new@muc.example.org] ne ""}]
    } -result {0 new@muc.example.org 0}

# Whether a presence went to $room or one of its occupant JIDs (a join).
proc ms_joined_to {room} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "presence"
                && [jid norm [jid bare [xsearch $st -get @to]]] eq $room} { return 1 }
    }
    return 0
}

# Since 1.2.6 (interop vm/batch-2 C): Prosody's relay from a semi-anonymous
# room names the inviter by occupant JID, the room's own room/nick.
test muc-strangers-occupant-named-invite-from-an-unknown-room-is-a-request \
    {a mediated invitation from a room we do not know, naming its own occupant JID as the inviter, is asked of the room and comes as an <Invite> with request 1, stored in room?join, with no join and no <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_invite new@muc.example.org new@muc.example.org/alice
        set asked [expr {[ms_info_query new@muc.example.org] ne ""}]
        ms_info_answer new@muc.example.org conference
        set ev [ms_event <Invite>]
        list $asked [ms_events <Invite>] [dict get $ev -jid] [dict get $ev -from] \
            [dict get $ev -request] [ms_blocked] [ms_rows new@muc.example.org?join] \
            [ms_rows new@muc.example.org] [ms_joined_to new@muc.example.org]
    } -result {1 1 new@muc.example.org new@muc.example.org/alice 1 {} 1 0 0}

test muc-strangers-occupant-named-invite-from-no-room-is-dropped-untold \
    {an occupant-named invitation whose sender answers its disco#info with an error, or as no conference, invites nobody and tells no <Blocked> for the room's JID} \
    {*}$ms_common -body {
        ms_closed
        ms_invite gone@muc.example.org gone@muc.example.org/alice
        ms_info_answer gone@muc.example.org error
        ms_info_answer muc.example.org server im
        ms_invite acct@example.net acct@example.net/pc
        ms_info_answer acct@example.net account registered
        list [ms_events <Invite>] [ms_blocked] [ms_rows gone@muc.example.org?join]
    } -result {0 {} 0}

test muc-strangers-invite-naming-another-rooms-occupant-is-dropped \
    {an invitation from an unknown room naming an occupant JID of some other room is a stranger's: told as <Blocked>, the room not asked} \
    {*}$ms_common -body {
        ms_closed
        ms_invite new@muc.example.org other@muc.example.org/alice
        list [ms_events <Invite>] [ms_blocked] \
            [expr {[ms_info_query new@muc.example.org] ne ""}]
    } -result {0 new@muc.example.org 0}

# A relayed invitation as the account archive keeps it, from $room naming
# $inviter, under archive id $id.
proc ms_archived {room inviter id {stamp 2024-01-01T00:00:00Z}} {
    j result -ns urn:xmpp:mam:2 -id $id -queryid "" {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -from $room -to $::acc {
                j x -ns http://jabber.org/protocol/muc#user {
                    j invite -from $inviter { j reason -body "while away" }
                }
            }
        }
    }
}

# The account catch-up bringing the results $args.
proc ms_catchup {args} {
    tacky_catchup_run [dict create messages $args complete 1]
}

# The disco#info queries sent to $to.
proc ms_info_queries {to} {
    llength [lmap st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $to
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set st
    }]
}

# Since 1.2.6: what the archive kept while we were away is asked of the
# room as live would ask it, not dropped.
test muc-strangers-archived-occupant-named-invite-becomes-the-request \
    {an archived relayed invitation from a room we do not know, naming its occupant JID, asks the room once and, as it answers as a conference, is stored in room?join as the request: one row for a burst of three, no 1:1 row, no <Invite> rung from history, no <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_catchup [ms_archived new@muc.example.org new@muc.example.org/alice a1 2024-01-01T00:00:00Z] \
            [ms_archived new@muc.example.org new@muc.example.org/alice a2 2024-01-01T00:01:00Z] \
            [ms_archived new@muc.example.org new@muc.example.org/alice a3 2024-01-01T00:02:00Z]
        set before [list [ms_rows new@muc.example.org?join] [ms_info_queries new@muc.example.org]]
        ms_info_answer new@muc.example.org conference
        set m [lindex [dict get [$::_client message messagestore get latest new@muc.example.org?join] messages] end]
        list $before [ms_rows new@muc.example.org?join] [dict get $m content type] \
            [dict get $m content room] [ms_rows new@muc.example.org] [ms_events <Invite>] [ms_blocked]
    } -result {{0 1} 1 invite new@muc.example.org 0 0 {}}

test muc-strangers-archived-contact-named-invite-becomes-the-request \
    {an archived relayed invitation from a room we do not know, naming a contact, is stored as the request once the room answers as a conference} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_catchup [ms_archived new@muc.example.org friend@example.org/pc b1]
        ms_info_answer new@muc.example.org conference
        list [ms_rows new@muc.example.org?join] [ms_blocked]
    } -result {1 {}}

test muc-strangers-archived-invite-from-no-room-is-dropped-untold \
    {an archived invitation whose sender answers as no conference, or with an error, stores nothing and tells no <Blocked>; one naming a stranger asks nobody} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_catchup [ms_archived gone@muc.example.org gone@muc.example.org/alice c1] \
            [ms_archived acct@example.net friend@example.org/pc c2] \
            [ms_archived other@muc.example.org nobody@example.net/pc c3]
        ms_info_answer gone@muc.example.org error
        ms_info_answer acct@example.net account registered
        list [ms_rows gone@muc.example.org?join] [ms_rows acct@example.net?join] \
            [ms_rows other@muc.example.org?join] [ms_info_queries other@muc.example.org] [ms_blocked]
    } -result {0 0 0 0 {}}

test muc-strangers-repeated-invite-merges-into-the-pending-request \
    {once a room's request stands (its row pending), another invitation from it, live or archived, is that request: no new row, no new <Invite>, the room not asked again; once declined, a new one is a new request} \
    {*}$ms_common -body {
        ms_closed
        ms_invite new@muc.example.org new@muc.example.org/alice
        ms_info_answer new@muc.example.org conference
        set first [list [ms_events <Invite>] [ms_rows new@muc.example.org?join]]
        ms_invite new@muc.example.org new@muc.example.org/alice
        ms_invite new@muc.example.org new@muc.example.org/bob
        ms_catchup [ms_archived new@muc.example.org new@muc.example.org/alice d1 2030-01-01T00:00:00Z]
        set again [list [ms_events <Invite>] [ms_rows new@muc.example.org?join] \
            [ms_info_queries new@muc.example.org]]
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest \
            new@muc.example.org?join] messages] end] timestamp]
        $::_client muc decline_invite -chat new@muc.example.org?join -id [row_id_of $::_client new@muc.example.org?join $ts]
        ms_invite new@muc.example.org new@muc.example.org/alice
        list $first $again [ms_info_queries new@muc.example.org]
    } -result {{1 1} {1 1 1} 2}

test muc-strangers-repeated-invites-ask-the-room-once \
    {invitations from one unknown room while its answer is pending ask it once and come as one request} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        ms_invite new@muc.example.org friend@example.org/pc
        ms_invite new@muc.example.org friend@example.org/pc
        set n [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set st
        }]]
        ms_info_answer new@muc.example.org conference
        list $n [ms_events <Invite>]
    } -result {1 1}

test muc-strangers-mediated-invite-from-a-joined-room-passes \
    {a room we are in relays an invitation, whoever it names} \
    {*}$ms_common -body {
        ms_closed
        ms_join room@muc.example.org
        ms_invite room@muc.example.org someone@example.net/pc
        set ev [ms_event <Invite>]
        list [ms_events <Invite>] [dict get $ev -from] [dict get $ev -request] [ms_blocked]
    } -result {1 someone@example.net/pc 0 {}}

test muc-strangers-mediated-invite-from-a-room-being-joined-passes \
    {a room we are joining is a room we know} \
    {*}$ms_common -body {
        ms_closed
        $::_client muc join -jid room@muc.example.org -nick me
        ms_invite room@muc.example.org someone@example.net/pc
        list [ms_events <Invite>] [ms_blocked]
    } -result {1 {}}

test muc-strangers-mediated-invite-from-an-occupant-is-no-invitation \
    {an invite from room/nick is an occupant's word, not the room's: no <Invite>} \
    {*}$ms_common -body {
        ms_closed
        ms_join room@muc.example.org
        ms_invite room@muc.example.org/mallory friend@example.org/pc
        ms_events <Invite>
    } -result 0

test muc-strangers-mediated-invite-sent-carbon-is-no-invitation \
    {the sent carbon of an invitation we relayed through a room invites nobody} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -from user@test.example.com \
                -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from user@test.example.com/phone -to room@muc.example.org {
                        j x -ns http://jabber.org/protocol/muc#user {
                            j invite -to friend@example.org
                        }
                    }
                }
            }
        }]
        list [ms_events <Invite>] [ms_blocked]
    } -result {0 {}}

test muc-strangers-decline-from-a-stranger-is-dropped \
    {a decline from a party that is neither a known room nor admitted is told as <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        $::_client conn feed [j message -from mallory@evil.example {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -from friend@example.org
            }
        }]
        list [ms_events <Decline>] [ms_blocked]
    } -result {0 mallory@evil.example}

# -- The message type is no way around the rule ------------------------------

test muc-strangers-headline-invite-from-a-stranger-is-dropped \
    {a stranger's invite typed headline is no invitation, and its body meets the rule as any headline} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -type headline -from mallory@evil.example {
            j body -body "buy now"
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from mallory@evil.example
            }
        }]
        list [ms_events <Invite>] [ms_rows mallory@evil.example] [ms_blocked]
    } -result {0 0 mallory@evil.example}

test muc-strangers-groupchat-invite-from-an-unknown-room-is-dropped \
    {an invite typed groupchat from a room we are not in invites nobody and stores nothing} \
    {*}$ms_common -body {
        ms_closed
        ms_invite room@muc.example.org friend@example.org/pc -type groupchat
        list [ms_events <Invite>] [ms_rows room@muc.example.org] \
            [ms_rows room@muc.example.org?join]
    } -result {0 0 0}

test muc-strangers-error-typed-invite-is-no-invitation \
    {an invite typed error (which the rule lets by as a bounce) invites nobody} \
    {*}$ms_common -body {
        ms_closed
        ms_invite room@muc.example.org friend@example.org/pc -type error
        ms_events <Invite>
    } -result 0

test muc-strangers-headline-direct-invite-from-a-stranger-is-dropped \
    {a XEP-0249 invitation typed headline is no invitation; the rule drops it as a headline} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -type headline -from mallory@evil.example/pc {
            j x -ns jabber:x:conference -jid room@muc.example.org
        }]
        list [ms_events <Invite>] [ms_blocked]
    } -result {0 mallory@evil.example}

test muc-strangers-chat-direct-invite-from-a-contact-passes \
    {a contact's XEP-0249 invitation sent as a chat is still an invitation} \
    {*}$ms_common -body {
        ms_closed
        ms_friend friend@example.org
        $::_client conn feed [j message -type chat -from friend@example.org/pc {
            j x -ns jabber:x:conference -jid room@muc.example.org
        }]
        list [ms_events <Invite>] [ms_blocked]
    } -result {1 {}}

test muc-strangers-headline-voice-request-is-no-request \
    {a voice request form typed headline from a room we are not in is no request} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -type headline -from room@muc.example.org {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE { j value -body http://jabber.org/protocol/muc#request }
                j field -var muc#roomnick { j value -body spam }
            }
        }]
        list [ms_events <VoiceRequest>] [ms_blocked]
    } -result {0 room@muc.example.org}

test muc-strangers-voice-request-from-an-occupant-is-no-request \
    {in a room we are in, a voice request form from room/nick is an occupant's, not the room's} \
    {*}$ms_common -body {
        ms_closed
        ms_join room@muc.example.org
        $::_client conn feed [j message -from room@muc.example.org/mallory {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE { j value -body http://jabber.org/protocol/muc#request }
                j field -var muc#roomnick { j value -body mallory }
            }
        }]
        ms_events <VoiceRequest>
    } -result 0

test muc-strangers-chat-affiliation-change-is-no-change \
    {a status 101 typed chat from a room we neither know nor are in changes nothing} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -type chat -from unknown@muc.example.org {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid user@test.example.com -affiliation owner
                j status -code 101
            }
        }]
        list [ms_events <AffiliationChanged>] [ms_blocked]
    } -result {0 unknown@muc.example.org}

test muc-strangers-headline-with-a-body-from-a-stranger-is-blocked \
    {message.tcl's rule covers a headline: a stranger's is neither stored nor shown} \
    {*}$ms_common -body {
        ms_closed
        $::_client conn feed [j message -type headline -from mallory@evil.example/pc {
            j body -body "buy now"
        }]
        list [ms_rows mallory@evil.example] [llength [lsearch -all -index 1 $::_emitted <New>]] \
            [ms_blocked]
    } -result {0 0 mallory@evil.example}


# -- Declines and voice requests come from a room of ours --------------------
# The room relays both (XEP-0045 7.8.2, 8.6): from a bare JID that is no room
# we are in or keep, a contact's or (with the rule open) anyone's, neither is
# believed. Ported from tacky ca97e58.

test muc-strangers-decline-and-voice-request-only-from-a-room-of-ours \
    {a decline or voice request from a contact's bare JID, or anyone's with the rule open, is ignored} \
    {*}$ms_common -body {
        ms_friend friend@example.org
        set got {}
        foreach open {0 1} {
            tacky setting set -key messages_from_strangers -value $open
            foreach from {friend@example.org stranger@example.net other@muc.example.org} {
                $::_client conn feed [j message -from $from {
                    j x -ns http://jabber.org/protocol/muc#user {
                        j decline -from bob@example.com
                    }
                }]
                $::_client conn feed [j message -from $from {
                    j x -ns jabber:x:data -type submit {
                        j field -var FORM_TYPE { j value -body http://jabber.org/protocol/muc#request }
                        j field -var muc#roomnick { j value -body newbie }
                    }
                }]
            }
        }
        list [ms_events <Decline>] [ms_events <VoiceRequest>]
    } -result {0 0}

test muc-strangers-decline-and-voice-request-from-a-room-we-are-in-pass \
    {a decline and a voice request from a room we are in are reported} \
    {*}$ms_common -body {
        ms_closed
        ms_join room@muc.example.org
        $::_client conn feed [j message -from room@muc.example.org {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -from bob@example.com
            }
        }]
        $::_client conn feed [j message -from room@muc.example.org {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE { j value -body http://jabber.org/protocol/muc#request }
                j field -var muc#roomnick { j value -body newbie }
            }
        }]
        list [ms_events <Decline>] [ms_events <VoiceRequest>] [ms_blocked]
    } -result {1 1 {}}

# -- "Messages from strangers" decides a stranger's invitation ----------------
# A room invitation from someone who is no contact follows the setting that
# governs a stranger's 1:1 message (messages_from_strangers): open, it is
# delivered as any invitation (<Invite>, stored as the invite row); closed
# (the default), it is dropped and told as message <Blocked> -reason
# stranger, as a stranger's message is. A contact's is the same either way.

proc ms_open {} { tacky setting set -key messages_from_strangers -value 1 }

# A XEP-0249 invitation from $from to $room, typed normal.
proc ms_direct {from room} {
    $::_client conn feed [j message -from $from {
        j x -ns jabber:x:conference -jid $room -reason "come in"
    }]
}

test muc-strangers-open-mediated-invite-from-a-stranger-is-delivered \
    {with messages from strangers allowed, a mediated invitation from a room we do not know naming a stranger is an <Invite> (request 0), stored in room?join, the room not asked and nothing told as <Blocked>} \
    {*}$ms_common -body {
        ms_open
        ms_invite new@muc.example.org nobody@example.net/pc
        set ev [ms_event <Invite>]
        list [ms_events <Invite>] [dict get $ev -jid] [dict get $ev -from] \
            [dict get $ev -request] [dict get $ev -reason] [ms_blocked] \
            [ms_rows new@muc.example.org?join] \
            [expr {[ms_info_query new@muc.example.org] ne ""}]
    } -result {1 new@muc.example.org nobody@example.net/pc 0 {come in} {} 1 0}

test muc-strangers-closed-mediated-invite-from-a-stranger-is-blocked-and-unstored \
    {with messages from strangers off, the same invitation is dropped: no <Invite>, no row, told once as <Blocked> -reason stranger for the room} \
    {*}$ms_common -body {
        ms_closed
        ms_invite new@muc.example.org nobody@example.net/pc
        set reasons [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Blocked>"} continue
            dict get [lrange $e 2 end] -reason
        }]
        list [ms_events <Invite>] [ms_blocked] $reasons [ms_rows new@muc.example.org?join]
    } -result {0 new@muc.example.org stranger 0}

test muc-strangers-empty-setting-blocks-a-strangers-invitation \
    {the setting empty (as an unset one reads) is off: a stranger's mediated and direct invitations are both dropped and told as <Blocked>} \
    {*}$ms_common -body {
        tacky setting set -key messages_from_strangers -value ""
        ms_invite new@muc.example.org nobody@example.net/pc
        ms_direct mallory@evil.example/pc room@muc.example.org
        list [ms_events <Invite>] [ms_blocked]
    } -result {0 {new@muc.example.org mallory@evil.example}}

test muc-strangers-open-direct-invite-from-a-stranger-is-delivered \
    {with messages from strangers allowed, a stranger's XEP-0249 invitation is an <Invite> naming the stranger, stored as their message, nothing told as <Blocked>} \
    {*}$ms_common -body {
        ms_open
        ms_direct mallory@evil.example/pc room@muc.example.org
        set ev [ms_event <Invite>]
        list [ms_events <Invite>] [dict get $ev -jid] [dict get $ev -from] \
            [dict get $ev -request] [ms_blocked] [ms_rows mallory@evil.example]
    } -result {1 room@muc.example.org mallory@evil.example/pc 0 {} 1}

test muc-strangers-closed-direct-invite-from-a-stranger-is-blocked-and-unstored \
    {with messages from strangers off, a stranger's XEP-0249 invitation is dropped: no <Invite>, no row, told as <Blocked>} \
    {*}$ms_common -body {
        ms_closed
        ms_direct mallory@evil.example/pc room@muc.example.org
        list [ms_events <Invite>] [ms_blocked] [ms_rows mallory@evil.example]
    } -result {0 mallory@evil.example 0}

test muc-strangers-contact-invitations-pass-whatever-the-setting \
    {a contact's direct invitation, and a mediated one from a room we are in, pass with the setting on and off} \
    {*}$ms_common -body {
        ms_friend friend@example.org
        ms_join room@muc.example.org
        foreach open {0 1} {
            tacky setting set -key messages_from_strangers -value $open
            ms_direct friend@example.org/pc other@muc.example.org
            ms_invite room@muc.example.org friend@example.org/pc
        }
        list [ms_events <Invite>] [ms_blocked]
    } -result {4 {}}

# -- MUC/Sub: a room we are subscribed to is a room we keep ------------------
# A subscribed room (ejabberd's MUC/Sub) relays declines and voice requests
# to us without a join, so it vouches for itself as a joined or bookmarked
# one does. The mucsub module is faked (mock_conn.tcl's mockmucsub).

set ms_sub [tacky_env -mock conn -account $acc -capture-emit 1 \
    -extra-setup {mockmucsub::install} -extra-cleanup {mockmucsub::uninstall}]

test muc-strangers-decline-from-a-subscribed-room-passes \
    {a decline relayed by a room we are subscribed to, not joined, is told as <Decline>} \
    {*}$ms_sub -body {
        ms_closed
        mockmucsub::subscribe room@muc.example.org me
        $::_client conn feed [j message -from room@muc.example.org {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -from friend@example.org
            }
        }]
        list [ms_events <Decline>] [ms_blocked]
    } -result {1 {}}

# -- Two invitations from one room are one row --------------------------------
# MongooseIM relays an invitation of its own (no reason) when an owner makes
# us a member of a members-only room, beside the owner's own mediated one.

proc ms_invite_reason {from inviter reason} {
    set ::ms_reason $reason
    $::_client conn feed [j message -from $from -id inv[incr ::ms_inv_seq] {
        j x -ns http://jabber.org/protocol/muc#user {
            j invite -from $inviter { if {$::ms_reason ne ""} { j reason -body $::ms_reason } }
        }
    }]
}

proc ms_invite_rows {chat} {
    lmap m [dict get [$::_client message messagestore get latest $chat] messages] {
        set ct [dict getdef $m content {}]
        if {[dict getdef $ct type ""] ne "invite"} continue
        list [dict get $ct reason] [dict get $ct state]
    }
}

test muc-strangers-second-mediated-invite-from-a-room-folds-into-the-first \
    {a second pending mediated invitation from the same room merges into the first row, which takes its reason; the duplicate is deleted locally (<Deleted>), one row stays} \
    {*}$ms_common -body {
        ms_open
        ms_invite_reason new@muc.example.org friend@example.org ""
        ms_invite_reason new@muc.example.org friend@example.org "the team"
        set deleted [llength [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {message <Deleted>}} continue; set e}]]
        list [ms_invite_rows new@muc.example.org?join] $deleted
    } -result {{{{the team} pending}} 1}

test muc-strangers-the-row-an-invite-folds-into-is-told-with-its-reason \
    {the row a second invitation was merged into is told again (<Edited>), once, with the reason it took} \
    {*}$ms_common -body {
        ms_open
        ms_invite_reason new@muc.example.org friend@example.org ""
        set ::_emitted {}
        ms_invite_reason new@muc.example.org friend@example.org "the team"
        lmap e $::_emitted {
            if {[lrange $e 0 1] ne {message <Edited>}} continue
            dict get [lrange $e 2 end] -message content reason
        }
    } -result {{the team}}

test muc-strangers-invites-from-two-rooms-stay-two-rows \
    {invitations from two different rooms are not merged} \
    {*}$ms_common -body {
        ms_open
        ms_invite_reason one@muc.example.org friend@example.org a
        ms_invite_reason two@muc.example.org friend@example.org b
        list [ms_invite_rows one@muc.example.org?join] [ms_invite_rows two@muc.example.org?join]
    } -result {{{a pending}} {{b pending}}}

test muc-strangers-a-declined-invite-is-not-merged-into \
    {a new invitation after the last was turned down is a row of its own, the declined one kept as it was} \
    {*}$ms_common -body {
        ms_open
        ms_invite_reason new@muc.example.org friend@example.org first
        set ts [dict get [lindex [dict get [$::_client message messagestore get latest new@muc.example.org?join] messages] 0] timestamp]
        $::_client message messagestore setInviteState new@muc.example.org?join $ts declined
        ms_invite_reason new@muc.example.org friend@example.org again
        lsort [ms_invite_rows new@muc.example.org?join]
    } -result {{again pending} {first declined}}

# -- An invitation that was accepted waits no more (issue #134) ----------------

# A mediated invitation into new@muc.example.org by its occupant bob, as
# Prosody relays it, the room answering its disco#info when asked.
proc ms_occupant_invite {reason} {
    set n [llength [$::_client conn get_written]]
    ms_invite_reason new@muc.example.org new@muc.example.org/bob $reason
    foreach st [lrange [$::_client conn get_written] $n end] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        ms_info_answer new@muc.example.org conference
        return
    }
}

proc ms_left {room} {
    $::_client conn feed [j presence -from $room/me -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role none -affiliation member
            j status -code 110
        }
    }]
}

proc ms_states {chat} {
    [[$::_client store] db] eval {SELECT invite_state FROM chat_message
        WHERE chat_jid=$chat AND invite != '' ORDER BY timestamp}
}

test muc-strangers-an-accepted-invite-is-no-pending-request \
    {issue #134: an invitation accepted, the room joined, its bookmark removed: the next one is an <Invite> and a row of its own; repeated while that one is pending it is the same request again, no event and no row} \
    {*}$ms_common -body {
        ms_closed
        set room new@muc.example.org
        ms_occupant_invite first
        set out [ms_events <Invite>]
        set m [lindex [dict get [$::_client message messagestore get latest $room?join] messages] 0]
        $::_client muc accept_invite -chat $room?join -id [dict get $m id]
        ms_join $room
        lappend out [$::_client message messagestore pendingInvite $room?join]
        $::_client bookmarks remove -jid $room -onerror list
        ms_left $room
        ms_occupant_invite second
        lappend out [ms_events <Invite>] [ms_states $room?join]
        ms_occupant_invite third
        ms_occupant_invite fourth
        lappend out [ms_events <Invite>] [ms_states $room?join]
    } -result {1 0 2 {accepted {}} 2 {accepted {}}}

test muc-strangers-an-invite-while-in-the-room-is-used-up-by-the-stay \
    {issue #134: one that comes while we are in the room is no request once we left it; a join that failed uses none up} \
    {*}$ms_common -body {
        ms_closed
        set room new@muc.example.org
        ms_join $room
        ms_occupant_invite inside
        ms_left $room
        set out [list [ms_states $room?join]]
        ms_occupant_invite outside
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -type error -from $room/me {
            j error -type auth { j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        lappend out [ms_states $room?join]
        ms_occupant_invite again
        lappend out [ms_events <Invite>]
    } -result {accepted {accepted {}} 2}

test muc-strangers-invites-used-up-leave-the-chat-list-told \
    {the invitations of a room with no bookmark used up: the chat list tells the room's entry once, and not again when none waits} \
    {*}$ms_common -body {
        ms_open
        set room new@muc.example.org
        ms_invite_reason $room friend@example.org a
        set out {}
        foreach again {0 1} {
            set ::_emitted {}
            $::_client message InvitesAccepted $room
            lappend out [llength [lmap e $::_emitted {
                if {[lindex $e 0] ne "chatlist" || [dict get [lrange $e 2 end] -jid] ne "$room?join"} continue
                set e
            }]]
        }
        lappend out [ms_states $room?join]
    } -result {1 0 accepted}

test muc-strangers-invites-accepted-before-are-marked-once \
    {issue #134, rows an earlier version stored: at the first start an unanswered invitation of a room this account was in (its features kept) is marked accepted, one of a room never entered stays pending, a direct one in its inviter's chat is left alone; it runs once} \
    {*}$ms_common -body {
        ms_open
        ms_invite_reason new@muc.example.org friend@example.org a
        ms_invite_reason other@muc.example.org friend@example.org b
        ms_direct friend@example.org/pc new@muc.example.org
        $::_client muc KeepFeatures new@muc.example.org {}
        set tidy {{} {
            $::_client message TidyAcceptedInvites
            list [ms_states new@muc.example.org?join] [ms_states other@muc.example.org?join] [ms_states friend@example.org]
        }}
        set before [apply $tidy]
        [$::_client store] commit [list [::tacky::core::storage::op_module_delete \
            [$::_client account_id] message invites_accepted]]
        list $before [apply $tidy] [$::_client message messagestore pendingInvite new@muc.example.org?join]
    } -result {{{{}} {{}} {{}}} {accepted {{}} {{}}} 0}

test muc-strangers-invites-into-a-mux-room-left-are-used-up \
    {issue #134: once our membership of a MUX room ended (mux <Left>), the invitations into it and its channels are no pending request, though no muc join ever entered them (a voice channel's); another room's stays} \
    {*}$ms_common -body {
        ms_open
        foreach r {proj@mux.example.org proj.voice@mux.example.org project@mux.example.org} {
            ms_invite_reason $r friend@example.org a
        }
        $::_client mux KeepChannel proj@mux.example.org {room proj@mux.example.org kind text}
        $::_client bus publish mux:<Left> -acc user@test.example.com -room proj@mux.example.org -reason removed
        lmap r {proj@mux.example.org proj.voice@mux.example.org project@mux.example.org} { ms_states $r?join }
    } -result {accepted accepted {{}}}

# -- The stream goes while the room is being asked ----------------------------

set ms_bound [tacky_env -mock conn -account $acc -capture-emit 1 -bound-jid $acc/res \
    -extra-setup {tacky::clock freeze}]

foreach how {fresh disconnect resumed-late} {
    test muc-strangers-invite-asked-over-a-lost-stream-$how \
        "a contact's invitation whose room is being asked as the stream goes ($how) is asked of it again on the next one, and not told as a stranger's" \
        {*}$ms_bound -body {
            ms_closed
            ms_friend friend@example.org
            ms_invite new@muc.example.org friend@example.org/pc
            $::_client conn clear
            $::_client conn fire_state [expr {$how eq "disconnect" ? "offline" : "waiting"}]
            if {$how eq "disconnect"} { $::_client conn fire_disconnect gone }
            if {$how ne "fresh"} { tacky::clock advance 400000; update }
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready [expr {$how eq "resumed-late"}]
            update
            set asked [expr {[ms_info_query new@muc.example.org] ne ""}]
            if {$asked} { ms_info_answer new@muc.example.org conference }
            tacky::clock advance 400000
            update
            list $asked [ms_events <Invite>] [ms_blocked]
        } -result {1 1 {}}
}
