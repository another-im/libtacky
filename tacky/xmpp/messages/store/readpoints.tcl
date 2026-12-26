# How far a chat is read: by us, on any device, and in a room by each of its
# occupants (XEP-0333).

tacky::type tacky_messagestore_readpoints {
    store_part -client

    # Whether $chatJid has a reader kept.
    method hasReader {chatJid} {
        $db exists {SELECT 1 FROM chat_reader WHERE account_id=$account AND chat_jid=$chatJid}
    }

    # A chat's reader $reader read up to the message at $ts: kept when it
    # moves the reader forward (a marker only moves forward, XEP-0333 §3),
    # the nick and real JID refreshed with it, and $readAt (the marker's
    # own time, microseconds; never later than now) as when it
    # moved. Answers the reader's row {reader nick real_jid timestamp
    # read_at} when it moved, else "".
    method noteReader {chatJid reader nick realJid ts {readAt 0}} {
        if {$reader eq "" || ![string is entier -strict $ts] || $ts <= 0} { return "" }
        set ts [Int $ts]
        set now [tacky::clock microseconds]
        set readAt [expr {[string is entier -strict $readAt] && $readAt > 0
            ? min([Int $readAt], $now) : $now}]
        set prev [One $db {SELECT read_ts FROM chat_reader
            WHERE account_id=$account AND chat_jid=$chatJid AND reader=$reader}]
        if {$prev ne "" && $ts <= $prev} { return "" }
        $db eval {INSERT OR REPLACE INTO chat_reader
            (account_id, chat_jid, reader, nick, real_jid, read_ts, read_at)
            VALUES ($account, $chatJid, $reader, $nick, $realJid, $ts, $readAt)}
        dict create reader $reader nick $nick real_jid $realJid timestamp $ts read_at $readAt
    }

    # The readers of a room, newest read first, as {reader nick real_jid
    # timestamp read_at}: every one with $sinceTs 0, else those whose read
    # point is at or past it (who read the message at $sinceTs). read_at is
    # 0 for an older reader row.
    method readers {chatJid {sinceTs 0}} {
        if {![string is entier -strict $sinceTs]} { set sinceTs 0 }
        set out {}
        $db eval {SELECT reader, nick, real_jid, read_ts, read_at FROM chat_reader
            WHERE account_id=$account AND chat_jid=$chatJid AND read_ts >= $sinceTs
            ORDER BY read_ts DESC, nick} {
            lappend out [dict create reader $reader nick $nick real_jid $real_jid \
                timestamp $read_ts read_at $read_at]
        }
        return $out
    }

    # Every send of ours in $chatJid up to the message at $ts read: a
    # room's `displayed` marker names the room's stanza-id of any message,
    # ours or not, and covers each of ours before it (markRemoteStatus
    # finds the target by our own ids, which a room's marker does not use).
    # Returns the rows that moved, as markRemoteStatus does.
    method markReadUpTo {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return {} }
        set ts [Int $ts]
        set rows {}
        $db transaction {
            # A failed row of ours never reached the room (markRemoteStatus).
            set moved [$db eval {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND own_id != ''
                  AND remote_status != 'read' AND timestamp BETWEEN 0 AND $ts
                  AND server_status != 'failed'
                ORDER BY timestamp}]
            foreach t $moved {
                $db eval {UPDATE chat_message SET remote_status='read'
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$t}
                lappend rows [dict create chat_jid $chatJid timestamp $t remote_status read]
            }
        }
        return $rows
    }

    method ownRead {chatJid} {
        lassign [$db eval {SELECT read_ts, read_id FROM chat_own_read
            WHERE account_id=$account AND chat_jid=$chatJid}] readTs readId
        if {$readTs eq ""} { set readTs 0 }
        dict create read_ts $readTs read_id $readId
    }

    method markOwnRead {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set moved 0
        set started {}
        $db transaction {
            set prev [One $db {SELECT read_ts FROM chat_own_read
                WHERE account_id=$account AND chat_jid=$chatJid}]
            if {$prev ne "" && $ts <= $prev} { return 0 }
            set refId [One $db {SELECT CASE WHEN server_id != '' THEN server_id ELSE origin_id END
                FROM chat_message WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}]
            $db eval {INSERT OR REPLACE INTO chat_own_read(account_id, chat_jid, read_ts, read_id)
                VALUES ($account, $chatJid, $ts, $refId)}
            set moved 1
            # XEP-0466: a received message's countdown starts once it is
            # displayed (here, or on another device of ours).
            set now [tacky::clock microseconds]
            set started [$db eval {SELECT timestamp FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                  AND eph_expires = 0 AND timestamp <= $ts AND own_id = ''}]
            if {[llength $started]} {
                $db eval {UPDATE chat_message SET eph_expires = $now + eph_ttl * 1000000
                    WHERE account_id=$account AND chat_jid=$chatJid AND eph_ttl != 0
                      AND eph_expires = 0 AND timestamp <= $ts AND own_id = ''}
            }
        }
        if {[llength $started] && $options(-client) ne ""} {
            $options(-client) bus publish messagestore:<EphemeralStarted> \
                -jid $chatJid -timestamps $started
        }
        return $moved
    }

    # What another device of ours handed over was read there: the read
    # mark moves up to $ts, the newest row kept, but never past a message
    # that reached this device itself and is unread -- that one was not
    # handed over, and neither it nor what follows it is read by this
    # (devicehistory.tcl, review L1). A row that is never unread
    # (a notice, a call, a retraction, a caption's attached row; unreadTally's
    # filter) does not stop it (review r13p2 L4). Answers markOwnRead's.
    method markTransferredRead {chatJid ts} {
        if {![string is entier -strict $ts] || $ts <= 0} { return 0 }
        set ts [Int $ts]
        set prev [dict get [$self ownRead $chatJid] read_ts]
        set first [One $db {SELECT MIN(timestamp) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND UNREAD AND timestamp > $prev}]
        # A live one this device cannot read, and was not handed, stops it too.
        set live [lindex [lsort -integer [$ms LiveUnread $chatJid $prev]] 0]
        if {$live ne "" && ($first eq "" || $live < $first)} { set first $live }
        if {$first ne "" && $first <= $ts} {
            set ts [One $db {SELECT MAX(timestamp) FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp < $first}]
            if {$ts eq ""} { return 0 }
        }
        $self markOwnRead $chatJid $ts
    }

    # serverIdTs, or the stamp of a message a run counts by that id: where
    # another device of ours, which read it, says it is (mds.tcl).
    method readPointTs {chatJid serverId} {
        set ts [$ms serverIdTs $chatJid $serverId]
        if {$ts ne "" || $serverId eq ""} { return $ts }
        One $db {SELECT timestamp FROM chat_unreadable_msg
            WHERE account_id=$account AND chat_jid=$chatJid
              AND server_id != '' AND server_id=$serverId LIMIT 1}
    }

    # The stamp of the 1:1 message TARGETID (its own id) that a <displayed/>
    # of another device of ours names, one a run counts included: this
    # device cannot read it, that one did.
    method ownMarkerTs {chatJid targetId} {
        set ts [$ms resolveTargetTs $chatJid $targetId]
        if {$ts ne "" || $targetId eq ""} { return $ts }
        One $db {SELECT timestamp FROM chat_unreadable_msg
            WHERE account_id=$account AND chat_jid=$chatJid
              AND origin_id != '' AND origin_id=$targetId LIMIT 1}
    }

    # readPointTs of each {chat serverId} pair of the flat list $pairs, in
    # their order, a statement per 50 pairs: each pair looked up by the
    # server_id index as serverIdTs is (mds.tcl resolve, after
    # every catch-up page). Not one statement for all: its cost per pair
    # grows with its length (5,000 pairs in one took twice what 5,000
    # serverIdTs did, 50 at a time a ninth), and the full chunks share one
    # cached statement.
    method readPointTsMany {pairs} {
        set out {}
        # One text whatever the number: fifty places, those over with no id.
        set places {}
        for {set i 0} {$i < 50} {incr i} { lappend places "($i, \$c$i, \$s$i)" }
        for {set o 0} {$o < [llength $pairs]} {incr o 100} {
            for {set i 0; set at $o} {$i < 50} {incr i; incr at 2} {
                set c$i [lindex $pairs $at]
                set s$i [lindex $pairs $at+1]
            }
            set chunk [lrepeat 50 ""]
            $db eval "WITH p(i, chat, sid) AS (VALUES [join $places {, }])
                SELECT p.i AS i, COALESCE((SELECT timestamp FROM chat_message
                        WHERE account_id=\$account AND chat_jid=p.chat AND kind='message'
                          AND server_id != '' AND server_id=p.sid
                        ORDER BY +timestamp LIMIT 1),
                    (SELECT timestamp FROM chat_unreadable_msg
                        WHERE account_id=\$account AND chat_jid=p.chat
                          AND server_id != '' AND server_id=p.sid LIMIT 1)) AS ts
                    FROM p" {
                lset chunk $i $ts
            }
            lappend out {*}$chunk
        }
        lrange $out 0 [expr {[llength $pairs] / 2 - 1}]
    }
}
namespace eval ::tacky_messagestore_readpoints { namespace path [list ::tacky_messagestore {*}[namespace path]] }
