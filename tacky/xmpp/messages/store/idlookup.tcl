# An id to its row: which message a stanza-id, an origin-id, an id of ours or
# the id attribute names, and a row by its stamp. The rules differ by who asks,
# and each is a ruling: a reply, a correction or reaction, a marker, an
# archive's page.
#
# s stanza-id, w id of ours (own_id), o origin-id, i the id attribute it came
# with (wire_id); > then, when that found nothing; + looked at together, the
# oldest taken. An alias is an id a correction gave the message (addAlias).
#
#   a correction, a patch (ResolveTargetTs)   s > w > o > i > its alias's, so
#       Ours before another's of the same id: a peer that copies our id gets
#       no hold of our row.
#   a reaction, a retraction (RefTargetTs)    as above; in a room
#       s > o of a carrier's message, which has no s > its alias's by any id.
#       What an alias leads to is not held to the room's rule: addAlias moves
#       no id that stands for a stored message to another one.
#   a reply (resolveReply)                    s > o+w+i, by the author named;
#       a lone one outside a room whoever wrote it. In a room s > o+w+i of the
#       author named where the room gave no s > its alias's by the first rule,
#       where with no author named any fits.
#   a receipt, a marker (markerTargetTs)      w > o of a message of ours > its
#       alias's: never a message of another's
#   all rows of an id (rowsByTarget)          s, w, o, i > its alias's
#
# The others (the archive's, a thread's root, IsDuplicate) say theirs where
# they stand.

tacky::type tacky_messagestore_idlookup {
    store_part

    # Resolve an XEP-0461 reply target to its stored timestamp, or "". A
    # stanza-id match wins; else the origin-id/own-id/wire_id candidates: a lone 1:1
    # candidate is trusted even if the peer names the wrong author, while in
    # a PM client ids are not unique across senders, so the author must
    # match. In a room the room's stanza-id names a message (RefTargetTs):
    # an origin-id is the sender's to choose, so it names only a message
    # the room gave no stanza-id (a room that keeps no archive, whatever
    # its disco#info lists; XEP-0461 §3 then has the reply name the
    # message's own id) and only one from the occupant the reply says it
    # answers (RoomSenderTargetTs). An id no
    # message carries may be a correction's (message_alias): it resolves as
    # the id of the message corrected, which an author-checked correction
    # named, by any of its ids.
    method resolveReply {jid replyId {replyTo ""}} {
        if {$replyId eq ""} { return "" }
        set room [IsRoomChatJid $jid]
        set ts [ReplyTargetTs $db $account $jid $replyId $replyTo $room]
        if {$ts eq "" && $room} {
            set ts [RoomSenderTargetTs $db $account $jid $replyId $replyTo]
        }
        if {$ts eq ""} {
            set orig [CanonicalId $db $account $jid $replyId]
            if {$orig eq $replyId} { return "" }
            set ts [ReplyTargetTs $db $account $jid $orig $replyTo 0]
        }
        # A reply to an attached caption answers the media row it is folded
        # into, which is what is shown.
        if {$ts ne ""} {
            set at [One $db {SELECT attached_ts FROM chat_message WHERE account_id=$account
                AND chat_jid=$jid AND timestamp=$ts}]
            if {$at ne "" && $at != 0} { return $at }
        }
        return $ts
    }

    # Whether $replyTo names us in a room's private chat $chat (room/nick):
    # the row's $from is our bare JID, the reply says room/ournick
    # (message.tcl OwnAddressIn), an address of the room's not the chat's.
    proc IsOwnInPm {chat from replyTo} {
        expr {![IsRoomChatJid $chat] && [string first / $from] < 0
            && $replyTo ne $chat && [Bare $replyTo] eq [Bare $chat]}
    }

    # resolveReply's lookup of one id, aliases aside; by the stanza-id
    # alone when $strict.
    proc ReplyTargetTs {db account jid replyId replyTo strict} {
        set isMuc [IsMucChatJid $jid]
        set ts [lindex [Oldest $db $account $jid server_id $replyId] 0]
        if {$ts ne "" || $strict} { return $ts }
        # The rows naming it by origin-id, own id or the id attribute a
        # one-to-one or private message came with beside a different
        # origin-id (wire_id, as DirectTargetTs: XEP-0461 has a 1:1 reply
        # name the message's id, slixmpp's differs from its origin-id),
        # oldest first, each looked up by its own index.
        set byTs [dict create]
        foreach {ts from} [concat \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND origin_id != '' AND origin_id=$replyId}] \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND own_id != '' AND own_id=+$replyId}] \
                [$db eval {SELECT timestamp, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND wire_id != '' AND wire_id=$replyId}]] {
            dict set byTs $ts $from
        }
        set candidates {}
        foreach ts [lsort -integer [dict keys $byTs]] {
            lappend candidates $ts [dict get $byTs $ts]
        }
        if {[llength $candidates] == 2 && !$isMuc} { return [lindex $candidates 0] }
        foreach {ts from} $candidates {
            if {$replyTo eq "" || ($isMuc && $from eq $replyTo)
                || ($isMuc && [IsOwnInPm $jid $from $replyTo])
                || (!$isMuc && [Bare $from] eq [Bare $replyTo])} {
                return $ts
            }
        }
        return ""
    }

    # A room's message that has no stanza-id, named by the id its sender
    # gave it (origin-id, the id attribute, or ours for our own send),
    # from the occupant $replyTo alone: the oldest such row, or "". A
    # reply that names no author resolves nothing this way, since another
    # occupant may have chosen the same id.
    proc RoomSenderTargetTs {db account jid replyId replyTo} {
        if {$replyId eq "" || $replyTo eq ""} { return "" }
        set best ""
        foreach ts [concat \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND origin_id != '' AND origin_id=$replyId
                      AND server_id='' AND from_jid=$replyTo}] \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND own_id != '' AND own_id=+$replyId
                      AND server_id='' AND from_jid=$replyTo}] \
                [$db eval {SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$jid AND kind='message'
                      AND wire_id != '' AND wire_id=$replyId
                      AND server_id='' AND from_jid=$replyTo}]] {
            if {$best eq "" || $ts < $best} { set best $ts }
        }
        return $best
    }

    proc Bare {j} { lindex [split $j /] 0 }

    # The stamp of our own message $targetId names in $chatJid, or "": by
    # its own id, else by its origin-id (DirectTargetTs), as a peer's
    # receipt or marker names it.
    method ownTargetTs {chatJid targetId} {
        if {$targetId eq ""} { return "" }
        set ts [lindex [Oldest $db $account $chatJid own_id $targetId] 0]
        if {$ts eq ""} {
            set ts [One $db {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND origin_id != '' AND origin_id=$targetId AND own_id != ''
                ORDER BY +timestamp LIMIT 1}]
        }
        return $ts
    }

    # The stamp of our own message a peer's receipt or marker names: as
    # ownTargetTs finds it, else, for the id of a correction of it
    # (message_alias, filed where the correction was sent or seen), by the
    # id it corrected. A peer marks the newest message it holds by the id
    # its stanza came with, which for a corrected one is the correction's.
    method markerTargetTs {chatJid targetId} {
        set ts [$self ownTargetTs $chatJid $targetId]
        if {$ts ne "" || $targetId eq ""} { return $ts }
        set orig [Alias $db $account $chatJid $targetId]
        if {$orig eq ""} { return "" }
        $self ownTargetTs $chatJid $orig
    }

    # Record that $aliasId (a correction's own id) names the message $targetId
    # names. An alias of an alias is stored against the original, so every
    # chain is one hop; an id that is itself a stored message's is no alias.
    method addAlias {chatJid aliasId targetId} {
        if {$aliasId eq "" || $targetId eq "" || $aliasId eq $targetId} return
        $db transaction {
            if {[DirectTargetTs $db $account $chatJid $aliasId] ne ""} return
            set orig [CanonicalId $db $account $chatJid $targetId]
            if {$orig eq $aliasId} return
            # An alias already naming a different stored message stays: the
            # id is the sender's to choose, so another author's correction
            # under it must not re-point the first author's chain. Moving
            # it to another id of the same row (its stanza-id, once known)
            # is fine.
            set prev [Alias $db $account $chatJid $aliasId]
            if {$prev ne "" && $prev ne $orig} {
                set prevTs [DirectTargetTs $db $account $chatJid $prev]
                if {$prevTs ne "" && $prevTs ne [DirectTargetTs $db $account $chatJid $orig]} return
            }
            $db eval {INSERT OR REPLACE INTO message_alias(account_id, chat_jid, alias_id, target_id)
                VALUES ($account, $chatJid, $aliasId, $orig)}
        }
        return
    }

    # Whether a correction with these wire ids ($ids, its stanza-id, our
    # own id for ours, its origin-id) was applied to the row at $targetTs
    # already: one of them is an alias of that row (addAlias, filed when a
    # correction is applied, or made, here). The same correction delivered
    # again -- replayed by a fresh session after its <a/> was lost, or our
    # own back from the archive or as a carbon -- is no new edit.
    method aliasesRow {chatJid targetTs ids} {
        set targetTs [Int $targetTs]
        foreach id $ids {
            if {$id eq ""} continue
            set orig [Alias $db $account $chatJid $id]
            if {$orig ne "" && [DirectTargetTs $db $account $chatJid $orig] == $targetTs} { return 1 }
        }
        return 0
    }

    method resolveTargetTs {chatJid targetId} {
        ResolveTargetTs $db $account $chatJid $targetId
    }

    # The message a reaction, a reply or a shared pin names (RefTargetTs:
    # in a room by its stanza-id alone).
    method refTargetTs {chatJid targetId} {
        RefTargetTs $db $account $chatJid $targetId
    }

    # Whether a message of $chatJid carries one of $ids as its stanza-id,
    # origin-id or own id.
    method holdsAnyId {chatJid ids} {
        foreach id $ids {
            if {$id eq ""} continue
            if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '' AND server_id=$id LIMIT 1}]
                || [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND origin_id != '' AND origin_id=$id LIMIT 1}]
                || [Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND own_id != '' AND own_id=+$id LIMIT 1}]} {
                return 1
            }
        }
        return 0
    }

    # The message a stanza-id names (XEP-0359), by the server_id it was
    # stored with alone: never an origin-id or an id of ours, which a
    # sender chooses (in a room any occupant), nor a correction's alias.
    # XEP-0490's read points name messages this way. "" for none.
    method serverIdTs {chatJid serverId} {
        if {$serverId eq ""} { return "" }
        lindex [Oldest $db $account $chatJid server_id $serverId] 0
    }

    # Whether $ts of the chat is taken, by anything but the row the archive
    # calls $serverId.
    method stampTaken {chatJid ts serverId} {
        set ts [Int $ts]
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts AND server_id != $serverId}
    }

    # The stored row at a stamp (any kind), as a plain column dict, or "".
    # What a subscriber of messagestore:<Inserted> reads off a row it was
    # told of, without the whole row (rowAt, raw_xml and all): kind, from_jid,
    # the three ids and wire_id, attach_to, attached_ts and attachments, as stored; ""
    # for no row.
    method rowFacts {chatJid ts} {
        set ts [Int $ts]
        set out ""
        $db eval {SELECT kind, from_jid, server_id, origin_id, own_id, wire_id, attach_to,
                attached_ts, attachments, poll, invite_room FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$ts} r {
            set out [dict create kind $r(kind) from_jid $r(from_jid) \
                server_id $r(server_id) origin_id $r(origin_id) own_id $r(own_id) \
                wire_id $r(wire_id) \
                attach_to $r(attach_to) attached_ts $r(attached_ts) \
                attachments $r(attachments) poll $r(poll) invite_room $r(invite_room)]
        }
        return $out
    }

    method rowAt {chatJid ts} {
        set ts [Int $ts]
        lindex [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}] 0
    }

    # The id attribute the row at $ts came with where it is none of its
    # other ids (wire_id), or "".
    method wireIdAt {chatJid ts} {
        if {![string is entier -strict $ts]} { return "" }
        set ts [Int $ts]
        One $db {SELECT wire_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The id of the row at $ts (chat_message.id), or "" when there is none.
    method idAt {chatJid ts} {
        if {![string is entier -strict $ts]} { return "" }
        set ts [Int $ts]
        One $db {SELECT id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}
    }

    # The stamp the row of id $id is at now, or "" when no row of $chatJid
    # has it.
    method stampOf {chatJid id} {
        if {$id eq ""} { return "" }
        One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND id != '' AND id=$id AND chat_jid=$chatJid}
    }

    # The message matching a wire id (server_id, origin_id or own_id, or a
    # correction's id standing for the message it corrected), or "".
    method rowByTarget {chatJid targetId} {
        set ts [ResolveTargetTs $db $account $chatJid $targetId]
        if {$ts eq ""} { return "" }
        $self rowAt $chatJid $ts
    }

    # Every message a wire id names, in rowByTarget's order of preference:
    # the rows carrying it as their stanza-id, origin-id or own id, else
    # the rows of the message a correction's id stands for. Several can
    # share an origin-id, which is the sender's to choose, so a correction
    # or a retraction picks its row among them by author (message.tcl
    # PatchTarget).
    method rowsByTarget {chatJid targetId} {
        if {$targetId eq ""} { return {} }
        set rows [DirectRows $db $account $chatJid $targetId]
        if {[llength $rows]} { return $rows }
        set orig [$self aliasOf $chatJid $targetId]
        if {$orig eq ""} { return {} }
        DirectRows $db $account $chatJid $orig
    }

    # The ids standing for the message $targetId names (message_alias):
    # a Matrix send's event id (matrix.tcl), a correction's id.
    method aliasesOf {chatJid targetId} {
        $db eval {SELECT alias_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND target_id=$targetId}
    }

    # The id of the message a correction's id $id stands for
    # (message_alias), or "" when $id is no alias.
    method aliasOf {chatJid id} {
        Alias $db $account $chatJid $id
    }

    # {server_status timestamp ..} of our messages under $ownId: in $chatJid,
    # and where it has none in any other chat (moveChat), chat by chat down the
    # own-id index.
    method ownStates {chatJid ownId} {
        set row [$self rowByOwnId $chatJid $ownId]
        if {$row ne ""} { return [list [dict get $row server_status] [dict get $row timestamp]] }
        $db eval [Sql {WITH EACH_CHAT
            SELECT m.server_status, m.timestamp FROM chats CROSS JOIN chat_message m
            WHERE m.account_id=$account AND m.chat_jid=chats.jid AND m.own_id != '' AND m.own_id=+$ownId
                AND m.kind='message'}]
    }

    method rowByOwnId {chatJid ownId} {
        if {$ownId eq ""} { return "" }
        lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != '' AND own_id=+$ownId
            ORDER BY +timestamp LIMIT 1}] 0
    }
}
namespace eval ::tacky_messagestore_idlookup { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # The wire ids a row dict goes by: its server_id, origin_id and own_id,
    # those it has, and the id attribute it came with where that is none of
    # them (wire_id, which a row dict does not carry: read while the row is
    # stored).
    proc RowWireIds {db account row} {
        set ids {}
        foreach k {server_id origin_id own_id} {
            if {[dict get $row $k] ne ""} { lappend ids [dict get $row $k] }
        }
        set chatJid [dict get $row chat_jid]
        set ts [Int [dict get $row timestamp]]
        set wid [One $db {SELECT wire_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND timestamp=$ts}]
        if {$wid ne ""} { lappend ids $wid }
        return $ids
    }

    # Every wire id the message at $targetTs goes by -- its stanza-id,
    # origin-id, own id and the id attribute it came with (wire_id; in a
    # room its stanza-id only, RefTargetTs), and
    # the ids of its corrections -- with $given among them; just $given
    # when the message is not stored.
    proc TargetIds {db account chatJid targetTs given} {
        set ids [list $given]
        if {$targetTs ne ""} {
            set room [IsRoomChatJid $chatJid]
            foreach {sid oid own wid enc} [$db eval {SELECT server_id, origin_id, own_id, wire_id, encryption
                    FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$targetTs}] {
                foreach id [if {!$room} {list $sid $oid $own $wid} elseif {$enc eq "openpgp"} {list $sid $oid} else {list $sid}] {
                    if {$id ne ""} { lappend ids $id }
                }
            }
            foreach id [$db eval {SELECT alias_id FROM message_alias
                    WHERE account_id=$account AND chat_jid=$chatJid AND target_id IN
                        (SELECT server_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND server_id != ''
                         UNION SELECT origin_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND origin_id != ''
                         UNION SELECT own_id FROM chat_message WHERE account_id=$account
                           AND chat_jid=$chatJid AND timestamp=$targetTs AND own_id != '')}] {
                lappend ids $id
            }
        }
        lsort -unique $ids
    }

    # The message matching a wire id (server_id, origin_id or own_id), or "".
    # A stanza-id match wins: it is the one id unique across a room's
    # senders. Then our own send's id (own_id, which only our sends carry):
    # an origin-id is the sender's to write, and a peer that copies ours
    # into a message of its own must not have our edit or retraction land
    # on its row (nor its row be what a correction of ours is checked
    # against). Then the oldest, so the answer never rests on the order
    # SQLite happens to read the rows in. An id no row carries may be a
    # correction's (message_alias), which names the message it corrected.
    proc ResolveTargetTs {db account chatJid targetId} {
        if {$targetId eq ""} { return "" }
        set ts [DirectTargetTs $db $account $chatJid $targetId]
        if {$ts ne ""} { return $ts }
        set orig [Alias $db $account $chatJid $targetId]
        if {$orig eq ""} { return "" }
        DirectTargetTs $db $account $chatJid $orig
    }

    # The message a reaction or a reply names by $targetId. In a 1:1 or a
    # PM as ResolveTargetTs finds it; in a room by the room's stanza-id
    # alone, or by a correction's id standing for the message it corrected
    # (message_alias, filed from a correction its author was checked for):
    # an origin-id is the occupant's to choose, so it can be another
    # message's stanza-id, and no other occupant knows our own id.
    proc RefTargetTs {db account chatJid targetId} {
        if {![IsRoomChatJid $chatJid]} {
            return [ResolveTargetTs $db $account $chatJid $targetId]
        }
        if {$targetId eq ""} { return "" }
        set ts [lindex [Oldest $db $account $chatJid server_id $targetId] 0]
        if {$ts ne ""} { return $ts }
        # A message a carrier brought (message.tcl "Carriers") and filed in
        # the room's chat has no stanza-id of the room's: its id is the one
        # its author signed.
        set ts [One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id='' AND encryption='openpgp'
            AND origin_id != '' AND origin_id=$targetId ORDER BY +timestamp LIMIT 1}]
        if {$ts ne ""} { return $ts }
        set orig [Alias $db $account $chatJid $targetId]
        if {$orig eq ""} { return "" }
        DirectTargetTs $db $account $chatJid $orig
    }

    # The row $targetId names: by its stanza-id first, then its own id,
    # then its origin-id, then the id attribute a one-to-one or private
    # message came with beside a different origin-id (wire_id: XEP-0424 5.2
    # has a one-to-one retraction name that), the oldest of each. One
    # lookup per id, each
    # spelling its partial index's condition (`server_id != ''` and so on):
    # SQLite takes a partial index only for a query that states it, and a
    # statement OR-ing the three ids, or one asking `server_id=$x` alone,
    # walks every row of the chat. The
    # order is `+timestamp`, not `timestamp`: ordered by the column, the
    # planner walks the primary key for the order and the chat again.
    proc DirectTargetTs {db account chatJid targetId} {
        if {$targetId eq ""} { return "" }
        foreach column {server_id own_id origin_id wire_id} {
            set row [Oldest $db $account $chatJid $column $targetId]
            if {[llength $row]} { return [lindex $row 0] }
        }
    }

    # The id a stored message's sender gave its stanza, as the wire has it:
    # what a copy's origin-id (or @id) is held against. A Matrix or Megolm
    # row's origin_id is its event's id, "$..." (olm/eventsin.tcl): the
    # stanza's own is its wire_id, which every incoming one of a 1:1 has. It
    # is never made by taking the "$" off: a Matrix server's event id is no
    # stanza's, with it or without.
    proc SentId {originId wireId} {
        if {[string index $originId 0] eq "\$" && $wireId ne ""} { return $wireId }
        return $originId
    }

    # The oldest message of the chat whose $column is $id, as {timestamp
    # unreadable origin_id from_jid wire_id}, or {}. Each its own text, its partial
    # index's condition stated. One row at most is read whatever the id: an
    # origin-id is the sender's to choose, and one who numbers from 1 gives a
    # thousand messages of one id.
    proc Oldest {db account chatJid column id} {
        switch -- $column {
            server_id { $db eval {SELECT timestamp, unreadable, origin_id, from_jid, wire_id FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND server_id != '' AND server_id=$id ORDER BY +timestamp LIMIT 1} }
            own_id { $db eval {SELECT timestamp, unreadable, origin_id, from_jid, wire_id FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND own_id != '' AND own_id=+$id ORDER BY +timestamp LIMIT 1} }
            origin_id { $db eval {SELECT timestamp, unreadable, origin_id, from_jid, wire_id FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND origin_id != '' AND origin_id=$id ORDER BY +timestamp LIMIT 1} }
            wire_id { $db eval {SELECT timestamp, unreadable, origin_id, from_jid, wire_id FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND wire_id != '' AND wire_id=$id ORDER BY +timestamp LIMIT 1} }
        }
    }

    # The id that $id stands for, a correction's or an earlier one's of the
    # same message (addAlias), or "".
    proc Alias {db account chatJid id} {
        One $db {SELECT target_id FROM message_alias
            WHERE account_id=$account AND chat_jid=$chatJid AND alias_id=$id}
    }

    # The original a wire id stands for: itself, or what the alias it is
    # names (message_alias holds originals only, so one hop is the chain).
    proc CanonicalId {db account chatJid id} {
        set orig [Alias $db $account $chatJid $id]
        if {$orig eq ""} {string cat $id} else {string cat $orig}
    }

    # Every row $targetId names: those by stanza-id, then by own id, then
    # by origin-id, then by wire_id, each oldest first and each row once
    # (DirectTargetTs).
    proc DirectRows {db account chatJid targetId} {
        if {$targetId eq ""} { return {} }
        set out {}
        set seen [dict create]
        foreach row [concat \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND server_id=$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND own_id != '' AND own_id=+$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND origin_id != '' AND origin_id=$targetId ORDER BY +timestamp}] \
                [Rows $db {SELECT COLS FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND wire_id != '' AND wire_id=$targetId ORDER BY +timestamp}]] {
            set ts [dict get $row timestamp]
            if {[dict exists $seen $ts]} continue
            dict set seen $ts 1
            lappend out $row
        }
        return $out
    }
}
