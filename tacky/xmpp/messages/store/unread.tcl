# What is unread, and whom it alerts: the counts of a chat and of all, the
# newest unread, a message no device of ours can read but which counts, one
# unread again after a correction, and the user's notification policy.

tacky::type tacky_messagestore_unread {
    store_part

    variable TallyVersion ""

    # Newest unread past $floorTs, newest first, as {timestamp mention
    # from_jid body attachments silent origin_id server_id spoiler
    # spoiler_hint spans key_changed}.
    # A row another device of ours handed over (transferred_from) was read
    # there and never alerts here, though it may stand above the read mark
    # (markTransferredRead stops below a live unread message).
    method unreadTail {chatJid floorTs limit} {
        set floorTs [Int $floorTs]
        set limit [Int $limit]
        set out {}
        $db eval [Sql {SELECT timestamp, mentions_me, from_jid, body, attachments, silent, origin_id, server_id,
                spoiler, spoiler_hint, spans, fail_reason FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND UNREAD
              AND timestamp > $floorTs
              AND timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                        WHERE account_id=$account AND chat_jid=$chatJid), 0)
              AND THREAD_READ
            ORDER BY timestamp DESC LIMIT $limit}] r {
            lappend out [list $r(timestamp) $r(mentions_me) $r(from_jid) $r(body) $r(attachments) $r(silent) \
                $r(origin_id) $r(server_id) $r(spoiler) $r(spoiler_hint) $r(spans) \
                [expr {$r(fail_reason) eq $::tacky_messagestore::KEY_CHANGED}]]
        }
        return $out
    }

    # {unread N mentions M again A} of a chat: the one kept (KeepTallies),
    # else counted.
    method unreadTally {chatJid} {
        set version [$db onecolumn {PRAGMA data_version}]
        if {$version ne $TallyVersion} {
            set TallyVersion $version
            if {[$db exists {SELECT 1 FROM unread_tally}]} { $db eval {DELETE FROM unread_tally} }
        }
        set kept [$db eval {SELECT unread, mentions, again FROM unread_tally
            WHERE account_id=$account AND chat_jid=$chatJid}]
        if {[llength $kept]} {
            lassign $kept unread mentions again
            return [list unread $unread mentions $mentions again $again]
        }
        set tally [$self CountUnread $chatJid]
        dict with tally {}
        if {$unread < $::tacky_messagestore::TallyKeptFrom} { return $tally }
        $db eval {INSERT OR REPLACE INTO unread_tally (account_id, chat_jid, read_ts, unread, mentions, again)
            VALUES ($account, $chatJid, COALESCE((SELECT read_ts FROM chat_own_read
                WHERE account_id=$account AND chat_jid=$chatJid), 0), $unread, $mentions, $again)}
        return $tally
    }

    # A handed-over row is not counted, as unreadTail does not alert for
    # it: the badge and the alerts agree.
    method CountUnread {chatJid} {
        lassign [$db eval [Sql {SELECT COUNT(*), COALESCE(SUM(mentions_me=1),0) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND UNREAD
              AND timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                        WHERE account_id=$account AND chat_jid=$chatJid), 0)
              AND THREAD_READ}]] \
            unread mentions
        # The rows a correction made unread again (unread_again), each at
        # or below the read point: counted among the unread, and among the
        # mentions those a correction named us in (`mention`) alone.
        lassign [$self unreadAgainTally $chatJid] again againMentions
        set read [dict get [$ms ownRead $chatJid] read_ts]
        incr unread [llength [$self LiveUnread $chatJid $read]]
        list unread [expr {$unread + $again}] mentions [expr {$mentions + $againMentions}] again $again
    }

    # An OMEMO message this device cannot read (not_for_us, crypto) that came
    # live in a 1:1 chat is unread like any other and can be its chat's
    # preview (message.tcl CountsUnreadable; the app's issue #271). The mark
    # is on the message: chat_message.unreadable_live of a placeholder,
    # chat_unreadable_msg.live of one a run counts. So whatever takes the
    # message out (a readable copy, another device's, a clear) takes it out
    # of the count, and a run's other messages, an archive's, never count.

    # The SELECT of them all as chat_jid, ts; $cond adds to both WHEREs.
    proc LiveSql {{cond ""}} {
        string map [list COND $cond] {SELECT chat_jid, timestamp AS ts
                FROM chat_message INDEXED BY chat_message_unreadable_live
                WHERE account_id=$account AND kind='message' AND unreadable_live=1
                  AND unreadable IN ('not_for_us', 'crypto') AND retracted=0 COND
            UNION ALL SELECT chat_jid, timestamp AS ts FROM chat_unreadable_msg
                WHERE account_id=$account AND live=1 COND}
    }

    # The message a run of $chatJid counts by $serverId came live after all,
    # its archive copy ahead of it: 1 when it is marked so now.
    method countedLive {chatJid serverId} {
        if {$serverId eq ""} { return 0 }
        $db eval {UPDATE chat_unreadable_msg SET live=1 WHERE account_id=$account
            AND chat_jid=$chatJid AND server_id != '' AND server_id=$serverId AND live=0}
        expr {[$db changes] > 0}
    }

    # The stamps of $chatJid's past $fromTs.
    method LiveUnread {chatJid fromTs} {
        set fromTs [Int $fromTs]
        Hinted eval $db "SELECT ts FROM ([LiveSql {AND chat_jid=$chatJid AND timestamp > $fromTs}])"
    }

    # The newest of $chatJid as {ts rowTs}: its own stamp, and that of the
    # row that shows it (itself, or its day's run); "" for none.
    method liveUnreadable {chatJid} {
        set ts [Hinted onecolumn $db "SELECT MAX(ts) FROM ([LiveSql {AND chat_jid=$chatJid}])"]
        if {$ts eq ""} { return "" }
        if {[Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$ts AND kind='message'
                AND unreadable IN ('not_for_us', 'crypto')}]} { return [list $ts $ts] }
        set run [$ms runOf $chatJid $ts]
        if {$run eq ""} { return "" }
        list $ts [dict get $run timestamp]
    }

    # chat_jid -> liveUnreadable, for every chat that has one.
    method liveUnreadables {} {
        set out {}
        foreach chat [Hinted eval $db "SELECT DISTINCT chat_jid FROM ([LiveSql])"] {
            set live [$self liveUnreadable $chat]
            if {$live ne ""} { dict set out $chat $live }
        }
        return $out
    }

    # A message already read that a peer's correction changed late or much
    # is unread again here: a set of rows beside the linear read point,
    # which does not move. Kept on the row (chat_message.unread_again, the
    # reason), read off its own index (chat_message_unread_again).

    # How many rows of $chatJid are unread again, as {rows mentions}: those
    # at or below the read point (one above it is unread anyway and counted
    # there), and of them those a correction named us in (`mention`).
    method unreadAgainTally {chatJid} {
        $db eval {SELECT COUNT(*), COALESCE(SUM(unread_again='mention'),0) FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND unread_again != ''
              AND kind='message' AND retracted=0
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)}
    }

    # The oldest row of $chatJid that is unread again, as {id timestamp},
    # or "": where a view opens, as on the first unread.
    method firstUnreadAgain {chatJid} {
        $db eval {SELECT id, timestamp FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND unread_again != ''
              AND kind='message' AND retracted=0
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)
            ORDER BY timestamp LIMIT 1}
    }

    # Make the row at $ts unread again for $reason (`mention`, `late`,
    # `changed`, or `waited`: message.tcl KeepUnread); 1 when it was not so already, or is a mention now where it
    # was unread again for another reason. Only a peer's message that is
    # stored, not retracted, and at or below the read point: one above it
    # is unread already.
    method setUnreadAgain {chatJid ts reason} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=$reason
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND own_id='' AND retracted=0
              AND (unread_again='' OR ($reason='mention' AND unread_again != 'mention'))
              AND timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                         WHERE account_id=$account AND chat_jid=$chatJid), 0)}
        expr {[$db changes] > 0}
    }

    # The row at $ts, unread again as a `mention`, names us no more: unread
    # again for $reason (`late` or `changed`) from now on, or "" for read.
    method lowerUnreadAgain {chatJid ts reason} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=$reason
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND unread_again='mention'}
    }

    # Whether the row at $ts names us (mentions_me), as a correction of it
    # says (message.tcl ApplyEditVerdict); 1 when that changed it.
    method setMentionsMe {chatJid ts value} {
        set ts [Int $ts]
        set value [expr {$value ? 1 : 0}]
        $db eval {UPDATE chat_message SET mentions_me=$value
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND mentions_me != $value}
        expr {[$db changes] > 0}
    }

    # The row at $ts was read again: 1 when it was unread again.
    method clearUnreadAgain {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unread_again=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND unread_again != ''}
        expr {[$db changes] > 0}
    }

    # Each chat's count of rows unread again, and of them those that are a
    # mention: {chat {N M} ..}, the chats with none left out.
    method unreadAgainCounts {} {
        set out {}
        Hinted eval $db {SELECT m.chat_jid AS chat_jid, COUNT(*) AS n,
                COALESCE(SUM(m.unread_again='mention'),0) AS m
            FROM chat_message m INDEXED BY chat_message_unread_again
            WHERE m.account_id=$account AND m.unread_again != '' AND m.kind='message'
              AND m.retracted=0
              AND m.timestamp <= COALESCE((SELECT read_ts FROM chat_own_read
                                           WHERE account_id=$account AND chat_jid=m.chat_jid), 0)
            GROUP BY m.chat_jid} r {
            dict set out $r(chat_jid) [list $r(n) $r(m)]
        }
        return $out
    }

    # Whether $chatJid may have more unread than are held: a hole stands above
    # its read point (a first catch-up that ended short of it).
    method unreadMore {chatJid} {
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='hole'
              AND timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                        WHERE account_id=$account AND chat_jid=$chatJid), 0) LIMIT 1}
    }

    method unreadCount {chatJid} {
        dict get [$self unreadTally $chatJid] unread
    }

    # Chat by chat down the primary key (lastMessages' walk), each chat's
    # unread rows counted from its read mark on in chat_message_unread: a
    # join of the whole index to the read marks read every peer message of
    # the account at each `chatlist get` (10.9 ms at 60,000 rows), where
    # this reads the chats and their unread rows alone. CROSS JOIN keeps
    # the chats the outer loop.
    method unreadTallies {} {
        set tallies {}
        # A lookup per unread row, for an account that read a thread alone.
        set without [if {![$db exists {SELECT 1 FROM module_state
            WHERE account_id=$account AND module='thread_read'}]} {list THREAD_READ(m) 1}]
        Hinted eval $db [Sql [string map $without {WITH EACH_CHAT
            SELECT m.chat_jid AS chat_jid, COUNT(*) AS unread,
                    COALESCE(SUM(m.mentions_me=1),0) AS mentions
            FROM chats c CROSS JOIN chat_message m INDEXED BY chat_message_unread
            WHERE c.jid IS NOT NULL AND m.account_id=$account AND m.chat_jid=c.jid
              AND UNREAD(m)
              AND m.timestamp > COALESCE((SELECT read_ts FROM chat_own_read
                                          WHERE account_id=$account AND chat_jid=c.jid), 0)
              AND THREAD_READ(m)
            GROUP BY m.chat_jid}]] r {
            dict set tallies $r(chat_jid) [list unread $r(unread) mentions $r(mentions) again 0]
        }
        Hinted eval $db "SELECT l.chat_jid AS chat, COUNT(*) AS n FROM ([LiveSql]) l
            WHERE l.ts > COALESCE((SELECT read_ts FROM chat_own_read
                                   WHERE account_id=\$account AND chat_jid=l.chat_jid), 0)
            GROUP BY l.chat_jid" r {
            set t [dict getdef $tallies $r(chat) {unread 0 mentions 0 again 0}]
            dict incr t unread $r(n)
            dict set tallies $r(chat) $t
        }
        dict for {jid nm} [$self unreadAgainCounts] {
            lassign $nm n m
            set t [dict getdef $tallies $jid {unread 0 mentions 0}]
            dict set tallies $jid [list unread [expr {[dict get $t unread] + $n}] \
                mentions [expr {[dict get $t mentions] + $m}] again $n]
        }
        return $tallies
    }

    method mentionAt {chatJid ts} {
        set ts [Int $ts]
        set n [One $db {SELECT mentions_me FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts}]
        expr {$n eq "" ? 0 : $n}
    }

    # {muted mentions}; without an override rooms start muted, 1:1 chats do not.
    method notifyPolicy {chatJid} {
        set res [dict create \
            muted [expr {[string match {*\?join} $chatJid] ? 1 : 0}] mentions 1]
        lassign [$db eval {SELECT muted, mentions FROM chat_notify
            WHERE account_id=$account AND chat_jid=$chatJid}] muted mentions
        if {$muted ne ""} {
            dict set res muted $muted
            dict set res mentions $mentions
        }
        return $res
    }

    # The chats with an override.
    method notifyChats {} {
        $db eval {SELECT chat_jid FROM chat_notify WHERE account_id=$account}
    }

    method setNotifyPolicy {chatJid muted mentions} {
        set muted [expr {$muted ? 1 : 0}]
        set mentions [expr {$mentions ? 1 : 0}]
        $db eval {INSERT OR REPLACE INTO chat_notify(account_id, chat_jid, muted, mentions)
            VALUES ($account, $chatJid, $muted, $mentions)}
        return
    }

    method dropNotifyPolicy {chatJid} {
        $db eval {DELETE FROM chat_notify WHERE account_id=$account AND chat_jid=$chatJid}
        return
    }
}
namespace eval ::tacky_messagestore_unread { namespace path [list ::tacky_messagestore {*}[namespace path]] }

# Asked by other parts too, by their bare names.
namespace eval ::tacky_messagestore {
    # The tallies unreadTally counted, kept on the connection (TEMP: in
    # memory, gone with it, nothing of it in the store) and right through
    # every write whoever makes it: a message that counts moves its chat's
    # by one; any other change a tally may hang on -- a row's columns the
    # count reads, a row gone or moved, the read point, a thread's own, what
    # a run counts -- drops the chat's, and the next question counts anew. A
    # transaction rolled back takes its changes here back with it. Counting
    # at each message of a room of 40,000 unread took 76 ms a message. One
    # that found fewer than TallyKeptFrom is not kept: it is counted sooner
    # than written down.
    #
    # A trigger sees its own connection alone. One process holds a profile
    # (client.tcl, the profile lock), and in it an account's messages are
    # written over its client's connection; but a store opened beside that,
    # by a host or an older build, is not kept out by SQLite: another
    # connection's commit changes data_version, and every tally goes.
    proc KeepTallies {db} {
        $db eval {CREATE TEMP TABLE IF NOT EXISTS unread_tally (
            account_id INTEGER NOT NULL, chat_jid TEXT NOT NULL, read_ts INTEGER NOT NULL,
            unread INTEGER NOT NULL, mentions INTEGER NOT NULL, again INTEGER NOT NULL,
            PRIMARY KEY (account_id, chat_jid)) WITHOUT ROWID}
        # A new row that counts, by unreadTally's conditions.
        $db eval [Sql {
            CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_new AFTER INSERT ON main.chat_message
            WHEN UNREAD(new)
                AND new.unread_again='' BEGIN
                UPDATE unread_tally SET unread = unread + 1, mentions = mentions + new.mentions_me
                    WHERE account_id = new.account_id AND chat_jid = new.chat_jid
                      AND new.timestamp > read_ts AND THREAD_READ(new);
            END}]
        foreach {name event drop} {
            odd {INSERT ON main.chat_message
                WHEN new.unreadable_live != 0 OR new.unread_again != ''} new
            changed {UPDATE OF UNREAD_COLUMNS, account_id, chat_jid, timestamp, unreadable_live,
                mentions_me, thread, unread_again ON main.chat_message} {old new}
            gone {DELETE ON main.chat_message WHEN old.kind='message'} old
            read {INSERT ON main.chat_own_read} new
            reread {UPDATE ON main.chat_own_read} {old new}
            unread {DELETE ON main.chat_own_read} old
            counted {INSERT ON main.chat_unreadable_msg WHEN new.live != 0} new
            recounted {UPDATE ON main.chat_unreadable_msg} {old new}
            uncounted {DELETE ON main.chat_unreadable_msg WHEN old.live != 0} old
        } {
            set body ""
            foreach row $drop {
                append body "DELETE FROM unread_tally WHERE account_id = $row.account_id AND chat_jid = $row.chat_jid; "
            }
            $db eval [Sql "CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_$name AFTER $event BEGIN $body END"]
        }
        # A thread read alone, whose key names its chat and the thread.
        foreach {name event row} {thread INSERT new rethread UPDATE new unthread DELETE old} {
            $db eval "CREATE TEMP TRIGGER IF NOT EXISTS unread_tally_$name AFTER $event ON main.module_state
                WHEN $row.module = 'thread_read' BEGIN
                DELETE FROM unread_tally WHERE account_id = $row.account_id
                    AND chat_jid = substr($row.key, 1, instr($row.key, char(10)) - 1); END"
        }
    }
}
