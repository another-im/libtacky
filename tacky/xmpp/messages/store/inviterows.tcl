# Invitations to rooms and calls as rows, and the questions that tidy rooms up
# which an older version filed wrongly.
#
# A row that is an invitation (message/roominvites.tcl, callanswers.tcl) keeps the invite
# dict, its room and id, and what became of it (invite_state: '' while
# pending). A room's own membership is not stored: a group chat invite
# reads `joined` from its bookmark (roominvites.tcl content). One that
# took us into its room is `accepted` (roominvites.tcl accepted):
# used up, no request that waits, though the room is left again.

tacky::type tacky_messagestore_inviterows {
    store_part

    # The invite stored at $ts in $chatJid as {invite state}, or "" when that
    # row is none.
    method inviteAt {chatJid ts} {
        set ts [Int $ts]
        set found ""
        $db eval {SELECT invite, invite_state FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''} r {
            set found [dict create invite $r(invite) state $r(invite_state)]
        }
        return $found
    }

    # An invite row's invite dict rewritten in place (message.tcl
    # FoldInvites: a second invitation from the same room merged into it).
    method setInvite {chatJid ts invite} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET invite=$invite
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''}
    }

    method setInviteState {chatJid ts state} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET invite_state=$state
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND invite != ''}
    }

    # Every invite of $kind (room or call) to $room, wherever it sits, as
    # {chat_jid ts}, oldest first.
    method invitesToRoom {room {kind ""}} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, invite FROM chat_message
            WHERE account_id=$account AND invite_room != '' AND invite_room=$room AND kind='message'
            ORDER BY timestamp} r {
            if {$kind ne "" && [dict getdef $r(invite) kind ""] ne $kind} continue
            lappend out [list $r(chat_jid) $r(timestamp)]
        }
        return $out
    }

    # The rows of $chatJid carrying the call invite $id, as {ts state room}.
    method invitesById {chatJid id} {
        set out {}
        $db eval {SELECT timestamp, invite, invite_state, invite_room FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND invite_id=$id
              AND invite_id != '' AND kind='message'} r {
            if {[dict getdef $r(invite) kind ""] eq "meeting"} continue
            lappend out [list $r(timestamp) $r(invite_state) $r(invite_room)]
        }
        return $out
    }

    # The rows of $chatJid that are the invitation $id to a meeting
    # (meetings.tcl), as {ts invite state own encryption}.
    method meetingRows {chatJid id} {
        set out {}
        $db eval {SELECT timestamp, invite, invite_state, own_id, encryption FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND invite_id=$id
              AND invite_id != '' AND kind='message'} r {
            if {[dict getdef $r(invite) kind ""] ne "meeting"} continue
            lappend out [list $r(timestamp) $r(invite) $r(invite_state) [expr {$r(own_id) ne ""}] $r(encryption)]
        }
        return $out
    }

    # The newest invite of $kind in $chatJid, as {ts room}, or "": off the
    # account's invites, as pendingInvite.
    method newestInvite {chatJid kind} {
        set found ""
        Hinted eval $db {SELECT timestamp, invite_room, invite FROM chat_message
            INDEXED BY chat_message_invite_room
            WHERE account_id=$account AND chat_jid=$chatJid AND invite_room != ''
              AND kind='message' ORDER BY timestamp DESC} r {
            if {[dict getdef $r(invite) kind ""] ne $kind} continue
            set found [list $r(timestamp) $r(invite_room)]
            break
        }
        return $found
    }

    # Whether $chatJid holds a group chat invite not yet turned down. Read
    # off the account's invites (chat_message_invite_room: a room invite
    # always names its room) rather than the chat's every row: the chat
    # list asks it for each room it lists that is not joined, and a room
    # with a long history took milliseconds each time (12 ms at 50,000
    # rows).
    method pendingInvite {chatJid} {
        foreach inv [Hinted eval $db {SELECT invite FROM chat_message
                INDEXED BY chat_message_invite_room
                WHERE account_id=$account AND invite_room != '' AND chat_jid=$chatJid
                  AND kind='message' AND invite != '' AND invite_state = ''}] {
            if {[dict getdef $inv kind ""] eq "room"} { return 1 }
        }
        return 0
    }

    # Whether the room chat $chatJid holds a line of the room, no invitation
    # to it and no notice.
    method roomSpoke {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND invite_room='' AND notice='' LIMIT 1}
    }

    # Whether everything $chatJid holds is invitations turned down: a room
    # we were only ever invited to, and said no.
    method onlyDeclinedInvites {chatJid} {
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                    AND (invite = '' OR invite_state != 'declined')}]}
    }

    # Every room invite with no state yet that sits in its room's own chat,
    # as {chat_jid ts room}, oldest first.
    method pendingRoomInvites {} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, invite, invite_room FROM chat_message
            WHERE account_id=$account AND kind='message' AND invite_room != ''
              AND invite_state = '' AND chat_jid = invite_room || '?join'
            ORDER BY timestamp} r {
            if {[dict getdef $r(invite) kind ""] ne "room"} continue
            lappend out [list $r(chat_jid) $r(timestamp) $r(invite_room)]
        }
        return $out
    }

    # Every invitation to a room, waiting or not: {chat ts} each.
    method roomInvites {} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, invite FROM chat_message
            WHERE account_id=$account AND invite_room != '' AND kind='message'} r {
            if {[dict getdef $r(invite) kind ""] eq "room"} { lappend out [list $r(chat_jid) $r(timestamp)] }
        }
        return $out
    }

    # Every invite row, as {chat_jid timestamp body raw_xml invite}: the
    # one-time tidy of 1.2.6 (message/tidying.tcl invites) reads them.
    method inviteRows {} {
        set out {}
        $db eval {SELECT chat_jid, timestamp, body, raw_xml, invite FROM chat_message
            WHERE account_id=$account AND kind='message' AND invite != ''} r {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) \
                body $r(body) raw_xml $r(raw_xml) invite $r(invite)]
        }
        return $out
    }

    # An invite row's body and stored stanza rewritten in place (the tidy's
    # redaction of a room password), nothing else of it touched.
    method redactInvite {chatJid ts body rawXml} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET body=$body, raw_xml=$rawXml
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND invite != ''}
    }

    # The plain chats (no `?join`, no resource) holding an invite to the
    # chat's own JID: a room taken for a contact.
    # The invite rows by chat_message_invite_room (`invite_room != ''`
    # stated; else the planner walks the account), in chat order.
    method selfInviteChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_invite_room
            WHERE account_id=$account AND kind='message' AND invite != ''
              AND invite_room != '' AND invite_room=chat_jid AND chat_jid NOT LIKE '%?join'
              AND chat_jid NOT LIKE '%/%'
            ORDER BY chat_jid}
    }

    # Whether $chatJid holds invites to itself and nothing else: no row of
    # another kind but holes, no message that is no such invite, nothing
    # cleared into the archive.
    method onlySelfInvites {chatJid} {
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind != 'hole'
                    AND (kind != 'message' OR invite = '' OR invite_room != chat_jid)}]
              && ![Exists $db {SELECT 1 FROM message_archive
                  WHERE account_id=$account AND chat_jid=$chatJid}]}
    }

    # Whether $chatJid, a plain chat with a room's own JID, holds nothing
    # but what a host that took the room for a contact leaves there
    # (tidying.tcl roomChats): the room's own invites to itself,
    # our own sends (each went to the room as a 1:1 message, which a room
    # refuses), the room's own XEP-0158 challenges (its
    # captcha on our join or MUC/Sub subscribe, a <captcha/> in the row's
    # stanza), holes; and at least one message. An incoming row of any
    # other kind is someone's word, and keeps it.
    #
    # $known 1: the JID is a room on record (a bookmark, a
    # room known or subscribed to, rows in its room?join chat), and every
    # message from the chat's own JID is the room's traffic too -- what an
    # older build filed there from the room's archive or the MUC/Sub copies
    # in ours, once a host had opened the room's bare JID as a contact's:
    # no person writes from a room's JID.
    method onlyRoomChatRows {chatJid {known 0}} {
        set known [expr {$known ? 1 : 0}]
        expr {[Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'}]
              && ![Exists $db {SELECT 1 FROM chat_message
                  WHERE account_id=$account AND chat_jid=$chatJid AND kind != 'hole'
                    AND (kind != 'message'
                         OR (own_id = '' AND (invite = '' OR invite_room != chat_jid)
                             AND NOT (from_jid = chat_jid
                                      AND ($known OR instr(raw_xml, 'urn:xmpp:captcha') > 0))))}]}
    }

    # The plain chats holding a XEP-0158 challenge from their own JID (a
    # room's, filed as a contact's message): roomChats' candidates
    # beside the self-invite chats.
    # Off chat_message_self_challenge, whose condition the statement
    # states word for word (storage.tcl SWEEP_INDEX), so no incoming
    # row's stanza is read for it.
    method selfChallengeChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_self_challenge
            WHERE account_id=$account AND kind = 'message' AND own_id = ''
              AND from_jid = chat_jid AND instr(raw_xml, 'urn:xmpp:captcha') > 0
              AND chat_jid NOT LIKE '%?join' AND chat_jid NOT LIKE '%/%'
            ORDER BY chat_jid}
    }

    # The plain chats whose JID is also a room's with rows here (a
    # room?join chat of the same bare JID): roomChats' candidates
    # beside the bookmarked rooms. Chat by chat down the
    # primary key (newestArchived says how), each plain one asked for its
    # room's chat and a message of its own by the key: the DISTINCT over
    # the account would read every row of it once a client run.
    method plainChatsOfRooms {} {
        $db eval [Sql {WITH EACH_CHAT
            SELECT jid FROM chats
            WHERE jid IS NOT NULL AND jid NOT LIKE '%?join' AND jid NOT LIKE '%/%'
              AND EXISTS (SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid = chats.jid || '?join')
              AND EXISTS (SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid = chats.jid AND kind='message')}]
    }

    # The invite rows of $chatJid to its own JID, each as the row dict
    # `store` takes (roomChats files them in the room's chat).
    # Read off the account's invites, as pendingInvite.
    method selfInviteRowsOf {chatJid} {
        set out {}
        Hinted eval $db {SELECT timestamp, from_jid, from_resource, body, server_id,
                origin_id, raw_xml, invite, invite_state FROM chat_message
            INDEXED BY chat_message_invite_room
            WHERE account_id=$account AND invite_room != '' AND invite_room=$chatJid
              AND chat_jid=$chatJid AND kind='message' AND invite != ''
            ORDER BY timestamp} r {
            lappend out [dict create timestamp $r(timestamp) from_jid $r(from_jid) \
                from_resource $r(from_resource) body $r(body) server_id $r(server_id) \
                own_id "" origin_id $r(origin_id) raw_xml $r(raw_xml) invite $r(invite) \
                invite_state $r(invite_state)]
        }
        return $out
    }
}
namespace eval ::tacky_messagestore_inviterows { namespace path [list ::tacky_messagestore {*}[namespace path]] }
