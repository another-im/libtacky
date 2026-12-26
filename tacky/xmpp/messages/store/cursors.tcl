# Where a page of the archive starts: the stanza-ids beside a stamp or a hole,
# and the newest that the archive gave.

tacky::type tacky_messagestore_cursors {
    store_part

    # The stanza-id of the newest message at or before $ts that is not
    # ours (no own_id, and in a 1:1 chat not from $ownBare, our bare JID),
    # among those that have one; "" when none does. XEP-0490's read point.
    method newestInboundServerId {chatJid ts {ownBare ""}} {
        set ts [Int $ts]
        One $db {SELECT server_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND own_id = '' AND timestamp <= $ts
            AND ($ownBare = '' OR NOT (from_jid = $ownBare
                 OR substr(from_jid, 1, length($ownBare) + 1) = $ownBare || '/'))
            ORDER BY timestamp DESC LIMIT 1}
    }

    # The newest $limit messages after $fromTs and at or before $toTs that
    # are not ours (no own_id, and in a 1:1 chat not from $ownBare, our
    # bare JID), newest first, as {timestamp raw_xml} dicts: what a send
    # of ours or a read of this device passed (message.tcl ReadBySend,
    # mark_displayed's look back).
    method inboundRowsBetween {chatJid fromTs toTs ownBare limit} {
        set fromTs [Int $fromTs]
        set toTs [Int $toTs]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND own_id = '' AND timestamp > $fromTs AND timestamp <= $toTs
              AND ($ownBare = '' OR NOT (from_jid = $ownBare
                   OR substr(from_jid, 1, length($ownBare) + 1) = $ownBare || '/'))
            ORDER BY timestamp DESC LIMIT $limit} {
            lappend out [dict create timestamp $timestamp raw_xml $raw_xml]
        }
        return $out
    }

    # The newest $limit messages at or before $ts that are not ours (no
    # own_id), newest first, as {id timestamp raw_xml} triples: the
    # candidates a room's displayed marker may name (message.tcl
    # RoomDisplayed, which takes the first that asked for markers). The id
    # is the room's stanza-id; for a message the room gave
    # none (a room keeping no archive), the id its sender gave it: its
    # origin-id, as a reply names it (reply::pick_id), else its id
    # attribute.
    method inboundMarkIds {chatJid ts limit} {
        set ts [Int $ts]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT server_id, wire_id, origin_id, timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND (server_id != '' OR wire_id != '' OR origin_id != '')
              AND own_id = '' AND timestamp <= $ts
            ORDER BY timestamp DESC LIMIT $limit} {
            set id [if {$server_id ne ""} {string cat $server_id
                } elseif {$origin_id ne ""} {string cat $origin_id
                } else {string cat $wire_id}]
            lappend out [list $id $timestamp $raw_xml]
        }
        return $out
    }

    # The stamp of the oldest message of $chatJid the room gave no stanza-id
    # that carries $id as the id its sender gave it (origin-id or id
    # attribute), or "": what a room's marker names in a room keeping no
    # archive (markers.tcl ApplyRoomMarker). A message with a
    # stanza-id is named by that alone. Each id by its own index
    # (DirectTargetTs): the two in one condition walked the room.
    method unstampedIdTs {chatJid id} {
        if {$id eq ""} { return "" }
        One $db {SELECT MIN(t) FROM (
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND origin_id != '' AND origin_id=$id AND server_id=''
            UNION ALL
            SELECT MIN(+timestamp) AS t FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND wire_id != '' AND wire_id=$id AND server_id='')}
    }

    # chat_jid -> newest server_id-bearing timestamp; one chat or every chat.
    # A message a run counts (chat_unreadable_msg) is the archive's as much
    # as a stored one: the catch-up walks on from it, not back over it.
    method newestArchived {{chatJid ""}} {
        if {$chatJid ne ""} {
            set ts [One $db {SELECT MAX(ts) FROM (
                SELECT MAX(timestamp) AS ts FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message' AND server_id != ''
                UNION ALL
                SELECT MAX(timestamp) AS ts FROM chat_unreadable_msg WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '')}]
            return [expr {$ts eq "" ? {} : [list $chatJid $ts]}]
        }
        # Chat by chat down the primary key, (account_id, chat_jid,
        # timestamp): each chat's chat_jid found from the one before it,
        # and its newest server_id-bearing row read from its newest end,
        # which is nearly always that row. One GROUP BY over the account's
        # rows read every row, raw_xml pages and all, once a catch-up
        # (CatchupAnchor) and again where it settles (68 ms at 300,000 rows).
        set newest [dict create]
        $db eval [Sql {WITH EACH_CHAT
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND server_id != ''
                    ORDER BY timestamp DESC LIMIT 1) AS ts
                FROM chats WHERE jid IS NOT NULL}] {
            if {$ts ne ""} { dict set newest $jid $ts }
        }
        $db eval {SELECT chat_jid, MAX(timestamp) AS ts FROM chat_unreadable_msg
                WHERE account_id=$account AND server_id != '' GROUP BY chat_jid} {
            if {![dict exists $newest $chat_jid] || $ts > [dict get $newest $chat_jid]} {
                dict set newest $chat_jid $ts
            }
        }
        lsort -stride 2 -index 0 $newest
    }

    # chat_jid -> the stamp of its newest message at or below $ts, for every
    # chat with one: with an archive id or without, stored or counted by a
    # run. Chat by chat down the primary key, as newestArchived.
    method newestUnder {ts} {
        set ts [Int $ts]
        set newest [dict create]
        $db eval [Sql {WITH EACH_CHAT
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1) AS at
                FROM chats WHERE jid IS NOT NULL}] {
            if {$at ne ""} { dict set newest $jid $at }
        }
        $db eval {SELECT chat_jid, MAX(timestamp) AS at FROM chat_unreadable_msg
                WHERE account_id=$account AND server_id != '' AND timestamp <= $ts GROUP BY chat_jid} {
            if {![dict exists $newest $chat_jid] || $at > [dict get $newest $chat_jid]} {
                dict set newest $chat_jid $at
            }
        }
        return $newest
    }

    # The archive cursor for a MAM page: mode `before` (first citizen at or
    # after ts), `after` (last citizen at or before ts), `first` (the
    # oldest). `first` takes `?-thread $scope?` as the page calls do, so a
    # thread or the timeline is paged from its own oldest row (none: the
    # archive's newest page), not from a row of another scope.
    method cursorServerId {chatJid mode {ts ""} args} {
        if {$ts ne ""} { set ts [Int $ts] }
        if {$mode eq "before" && $ts ne ""} {
            return [One $db {SELECT server_id FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND server_id != '' AND timestamp >= $ts
                ORDER BY timestamp ASC LIMIT 1}]
        }
        if {$mode eq "after" && $ts ne ""} {
            # Each table from its newest end at or under $ts, the newer of
            # the two (a UNION ALL under one ORDER BY sorted the whole chat).
            set best ""
            set bestTs ""
            $db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND kind='message' AND server_id != '' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1} {
                set best $server_id
                set bestTs $timestamp
            }
            $db eval {SELECT server_id, timestamp FROM chat_unreadable_msg WHERE account_id=$account
                    AND chat_jid=$chatJid AND server_id != '' AND timestamp <= $ts
                    ORDER BY timestamp DESC LIMIT 1} {
                if {$bestTs eq "" || $timestamp > $bestTs} {
                    set best $server_id
                    set bestTs $timestamp
                }
            }
            return $best
        }
        set scope [ThreadScope {*}$args]
        if {[llength $scope]} { set thread [lindex $scope 0] }
        One $db {SELECT server_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND IN_SCOPE
            ORDER BY timestamp ASC LIMIT 1}
    }

    # The stored rows with an archive id a page of $chatJid can go on from,
    # as a flat {serverId timestamp ...} from the edge inwards, $limit of
    # them at most: $dir `older` the oldest at or after $ts and up, `newer`
    # the newest at or before it and down; no further than the nearest hole,
    # beyond which the rows are not one run (mam.tcl edgeOf).
    method cursorRows {chatJid dir ts limit} {
        set ts [Int $ts]
        if {$dir eq "older"} {
            set hole [One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='hole' AND timestamp > $ts}]
            if {$hole eq ""} { set hole 9223372036854775807 }
            return [$db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND server_id != ''
                AND timestamp >= $ts AND timestamp < $hole
                ORDER BY timestamp ASC LIMIT $limit}]
        }
        set hole [One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='hole' AND timestamp < $ts}]
        if {$hole eq ""} { set hole -1 }
        $db eval {SELECT server_id, timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND server_id != ''
            AND timestamp <= $ts AND timestamp > $hole
            ORDER BY timestamp DESC LIMIT $limit}
    }

    # A chat's stored archive ids strictly below $ts, newest first, at
    # most $limit, as a flat {serverId timestamp ...} list: the rows a
    # catch-up may continue after when the archive no longer knows the one
    # it anchored on (message.tcl ProbeIds). A row we hold as retracted is
    # left out (a moderated row's id is the one the archive dropped), as is
    # a hole; a counted unreadable row is the archive's as much as a
    # stored one (newestArchived).
    method archivedIdsBelow {chatJid ts limit} {
        set ts [Int $ts]
        set limit [Int $limit]
        set out {}
        $db eval {SELECT server_id, timestamp FROM (
                SELECT * FROM (SELECT server_id, timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND retracted=0 AND timestamp < $ts
                    ORDER BY timestamp DESC LIMIT $limit)
                UNION ALL
                SELECT * FROM (SELECT server_id, timestamp FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$chatJid
                      AND server_id != '' AND timestamp < $ts
                    ORDER BY timestamp DESC LIMIT $limit))
            ORDER BY timestamp DESC LIMIT $limit} {
            lappend out $server_id $timestamp
        }
        return $out
    }

    # A chat's oldest stored archive id below $ts, as {serverId timestamp},
    # {} for none; the same rows as archivedIdsBelow.
    method archivedIdOldest {chatJid ts} {
        set ts [Int $ts]
        set out {}
        $db eval {SELECT server_id, timestamp FROM (
                SELECT * FROM (SELECT server_id, timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                      AND server_id != '' AND retracted=0 AND timestamp < $ts
                    ORDER BY timestamp ASC LIMIT 1)
                UNION ALL
                SELECT * FROM (SELECT server_id, timestamp FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$chatJid
                      AND server_id != '' AND timestamp < $ts
                    ORDER BY timestamp ASC LIMIT 1))
            ORDER BY timestamp ASC LIMIT 1} {
            set out [list $server_id $timestamp]
        }
        return $out
    }
}
namespace eval ::tacky_messagestore_cursors { namespace path [list ::tacky_messagestore {*}[namespace path]] }
