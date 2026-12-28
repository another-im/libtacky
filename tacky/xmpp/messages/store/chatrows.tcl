# What is asked of chats rather than of a message: each one's last message and
# when it was active, who wrote in it, whether it was ever encrypted.

tacky::type tacky_messagestore_chatrows {
    store_part -client

    # Whether the store holds any message of $chatJid.
    method hasChat {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid LIMIT 1}
    }

    # The room chats the store holds a row of.
    method roomChats {} {
        $db eval [Sql {WITH EACH_CHAT SELECT jid FROM chats WHERE jid LIKE '%?join'}]
    }

    # The stamp of the chat's newest message under the occupant id, 0 for
    # none (muc.tcl NoteTaken).
    method newestOfOccupant {chatJid occupantId} {
        set ts [One $db {SELECT max(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND occupant_id=$occupantId}]
        expr {$ts eq "" ? 0 : $ts}
    }

    # Whether the user cleared the chat's history with its rows kept
    # (clearChat under preserve_history: message_archive holds them).
    method cleared {chatJid} {
        Exists $db {SELECT 1 FROM message_archive WHERE account_id=$account
            AND chat_jid=$chatJid LIMIT 1}
    }

    # The occupant-id on the newest message the other side of the room's
    # private chat $chatJid wrote that carries one, "" when none does.
    method peerOccupantId {chatJid} {
        One $db {SELECT occupant_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND occupant_id != ''
            ORDER BY timestamp DESC LIMIT 1}
    }

    # {FROM_JID OCCUPANT ...} of the room's rows whose occupant id begins with
    # $prefix (no % or _ in it), each pair once, who came first first.
    method nicksIn {chatJid prefix} {
        set like $prefix%
        set out {}
        $db eval {SELECT from_jid, occupant_id, min(timestamp) AS first FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND occupant_id LIKE $like
                GROUP BY from_jid, occupant_id ORDER BY first} r {
            lappend out $r(from_jid) $r(occupant_id)
        }
        return $out
    }

    # The newest message in the private chat $chatJid by an occupant other
    # than $occ, below $ts: {timestamp occupantId}, or {}.
    method newestOfOthers {chatJid occ ts} {
        $db eval {SELECT timestamp, occupant_id FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND timestamp < $ts
            AND occupant_id != '' AND occupant_id != $occ
            ORDER BY timestamp DESC LIMIT 1}
    }

    # The stamp of the other side's first message in $chatJid after $ts, "".
    method oldestPeerAfter {chatJid ts} {
        One $db {SELECT timestamp FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND own_id='' AND timestamp > $ts
            ORDER BY timestamp LIMIT 1}
    }

    # The private chats of room $room (room/nick) in which an occupant
    # under the occupant-id $occ wrote, the newest first. A range down the
    # primary key: every room/... chat sorts between "room/" and "room0"
    # ('0' follows '/').
    method pmChatsOf {room occ} {
        if {$occ eq ""} { return {} }
        set lo $room/
        set hi ${room}0
        $db eval {SELECT chat_jid FROM chat_message WHERE account_id=$account
            AND chat_jid >= $lo AND chat_jid < $hi AND kind='message' AND own_id=''
            AND occupant_id=$occ
            GROUP BY chat_jid ORDER BY MAX(timestamp) DESC}
    }

    # The chats holding a message of ours (an own_id), each once: who the
    # stranger rule admits for having been written to (hasOwn), for the
    # call tier's hints (client.tcl CallInboxHints). None on the word of a
    # device our own list never named (omemo strays.tcl), here and below; one
    # seen on it before has a `+` after its key.
    method ownChats {} {
        Hinted eval $db {SELECT DISTINCT chat_jid FROM chat_message INDEXED BY chat_message_own_id
            WHERE account_id=$account AND own_id != ''
              AND NOT (encryption='omemo' AND sender_fp GLOB 'claimed:*[^+]')}
    }

    # The newest $limit messages from others in the 1:1 chats stamped $since
    # or later, oldest first, as a flat list {chat timestamp server_id
    # origin_id ...}: what the call tier's walk is not to tell again
    # (client.tcl CallFiledAsTold). Chat by chat down the primary key, as
    # newestArchived.
    method receivedSince {since limit} {
        $db eval [Sql {WITH EACH_CHAT
            SELECT chat_jid, timestamp, server_id, origin_id FROM (
                SELECT m.chat_jid, m.timestamp, m.server_id, m.origin_id
                FROM chats CROSS JOIN chat_message m
                WHERE m.account_id=$account AND m.chat_jid=chats.jid AND m.timestamp >= $since
                  AND m.kind='message' AND m.own_id='' AND chats.jid NOT LIKE '%?join'
                ORDER BY m.timestamp DESC LIMIT $limit)
            ORDER BY timestamp}]
    }

    # Whether $chatJid holds a row of ours: one with an own id, which our
    # sends carry and so does our own copy from another device, by carbons
    # or from the archive (message.tcl ExtractEnvelopeIds). The stranger
    # rule's "written to" (message.tcl IsStranger), asked of every stanza
    # from someone not in the roster, so one probe of the own-id index.
    method hasOwn {chatJid} {
        expr {[llength [Hinted eval $db {SELECT 1 FROM chat_message INDEXED BY chat_message_own_id
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != ''
              AND NOT (encryption='omemo' AND sender_fp GLOB 'claimed:*[^+]') LIMIT 1}]] > 0}
    }

    # Whether a message of ours in $chatJid left this device, or another of
    # ours: none that waits, goes up or failed, no notice and no call's line.
    method wentOut {chatJid} {
        expr {[llength [Hinted eval $db {SELECT 1 FROM chat_message INDEXED BY chat_message_own_id
            WHERE account_id=$account AND chat_jid=$chatJid AND own_id != ''
              AND kind='message' AND notice='' AND call=''
              AND server_status NOT IN ('pending', 'uploading', 'failed')
              AND NOT (encryption='omemo' AND sender_fp GLOB 'claimed:*[^+]') LIMIT 1}]] > 0}
    }

    # Whether anybody's words are here: no hole, no notice, no call's line.
    method hasSaid {chatJid} {
        Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND notice='' AND call='' LIMIT 1}
    }

    # The newest row of a chat that a view draws (any message, a
    # placeholder or a run), as a plain column dict, or "".
    method tailRow {chatJid} {
        lindex [Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # The stamp of the newest message of ours in $chatJid, among its
    # newest 200 that offer XEP-0439 buttons, whose actions hold $actionId
    # (message.tcl ActionSelected: a pressed action names no message, and
    # a sender keeps its ids apart across its messages, XEP-0439 §5), or
    # "". Not a tombstone.
    method ownActionRow {chatJid actionId} {
        foreach {ts quick} [$db eval {SELECT timestamp, quick FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND own_id != '' AND retracted=0 AND quick != ''
                ORDER BY timestamp DESC LIMIT 200}] {
            if {[catch {dict getdef $quick actions {}} as] || [catch {llength $as}]} continue
            foreach a $as {
                if {![catch {dict getdef $a id ""} id] && $id eq $actionId} { return $ts }
            }
        }
        return ""
    }

    # Whether a received row of $chatJid may show its buttons' web app
    # marks: the chat is a bot on a registered gateway known to speak
    # mtproto/1 (mtprotoapps GatewayContact, audit W-M1). Decided when the
    # row is read, so marks stored before the gateway's features were known
    # show once they are.
    method WebappSender {chatJid} {
        set c $options(-client)
        if {$c eq "" || [catch {$c has mtprotoapps} has] || !$has} { return 0 }
        expr {![catch {$c mtprotoapps GatewayContact $chatJid} ok] && $ok}
    }

    # The newest received message of $chatJid, among its newest 200 that
    # offer XEP-0439 buttons, with a button marked as a web app of ref
    # $ref (mtproto/1, quickresponses.tcl ParseQuick): {ts T encryption E}, or ""
    # when none (webapps.tcl webapp_open: a ref is asked only of the sender of a
    # message that offered it). Not ours, not a tombstone.
    method peerAppRow {chatJid ref} {
        foreach {ts quick encryption} [$db eval {SELECT timestamp, quick, encryption
                FROM chat_message
                WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
                  AND own_id = '' AND retracted=0 AND quick != ''
                ORDER BY timestamp DESC LIMIT 200}] {
            if {[catch {dict size $quick}]} continue
            foreach k {actions responses} {
                set l [dict getdef $quick $k {}]
                if {[catch {llength $l}]} continue
                foreach e $l {
                    if {[catch {dict getdef $e app_ref ""} r]} continue
                    if {$r ne "" && $r eq $ref && [dict getdef $e app 0]} {
                        return [dict create ts $ts encryption $encryption]
                    }
                }
            }
        }
        return ""
    }

    # Whether $chatJid is an OTR secret chat, whose rows are OTR's alone.
    method OtrOnly {chatJid} {
        set client $options(-client)
        if {$client eq "" || [string first / $chatJid] < 0} { return 0 }
        expr {![catch {$client privateChat $chatJid} p] && $p eq "otr"}
    }

    # The newest message of one chat as a message dict, or "" when it has
    # none. A hole is not a message and is never the answer, nor is an OMEMO
    # message this device cannot read (a placeholder, a run) but for a live
    # one newer than all it can read (liveUnreadable): the row that shows it. Notices are not, but for
    # the subscription notices (roster.tcl Notice: a contact
    # request and its answer), which date and preview a chat that has
    # nothing else, so a request's chat stays in the list once answered;
    # their dict is stored with `type` first, which the test reads.
    method lastMessage {chatJid} {
        set row [lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND attached_ts=0 AND unreadable=''
              AND (notice='' OR substr(notice, 1, 17)='type subscription')
            ORDER BY timestamp DESC LIMIT 1}] 0]
        set live [$ms liveUnreadable $chatJid]
        if {$live ne "" && ($row eq "" || [lindex $live 0] > [dict get $row timestamp])} {
            return [$self MessageAt $chatJid [lindex $live 1]]
        }
        if {$row eq ""} { return "" }
        return [$ms RowToDict $row]
    }

    # The message row at $ts as a message dict.
    method MessageAt {chatJid ts} {
        $ms RowToDict [lindex [Rows $db {SELECT COLS FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND timestamp=$ts}] 0]
    }

    # The newest subscription notice of a chat (roster.tcl Notice) as its
    # notice dict, "" when it has none.
    method lastSubscriptionNotice {chatJid} {
        lindex [$db eval {SELECT notice FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND substr(notice, 1, 17)='type subscription'
            ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # chat_jid -> newest message dict, for every chat with history, in one
    # pass. What a chat list previews from without a `get` per row.
    # timestamp is unique within a chat, so the join picks one row per chat.
    method lastMessages {} {
        set out {}
        # Chat by chat down the primary key, each chat's newest such row
        # read from its newest end (newestArchived says why): the GROUP BY
        # over the account read every row of it, page by page decrypted
        # again on an encrypted store, at every `chatlist get` (0.67 s at
        # 62,000 messages, three times a catch-up as the host redraws).
        foreach row [Rows $db {WITH EACH_CHAT
                SELECT COLS FROM chat_message WHERE rowid IN (
                    SELECT (SELECT rowid FROM chat_message
                            WHERE account_id=$account AND chat_jid=chats.jid AND kind='message'
                              AND attached_ts=0 AND unreadable=''
                              AND (notice='' OR substr(notice, 1, 17)='type subscription')
                            ORDER BY timestamp DESC LIMIT 1)
                        FROM chats WHERE jid IS NOT NULL)
                ORDER BY timestamp DESC}] {
            dict set out [dict get $row chat_jid] [$ms RowToDict $row]
        }
        dict for {chat live} [$ms liveUnreadables] {
            lassign $live ts rowTs
            if {$ts > [dict getdef $out $chat timestamp 0]} {
                dict set out $chat [$self MessageAt $chat $rowTs]
            }
        }
        return $out
    }

    # The stamp of a chat's newest row this device cannot read (a run, a
    # placeholder), or "" when it has none: what dates a chat that has
    # nothing readable for lastMessage, so it is in the chat list all the
    # same.
    method lastUnreadable {chatJid} {
        Hinted onecolumn $db {SELECT MAX(timestamp) FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message' AND unreadable != ''}
    }

    # chat_jid -> lastUnreadable, for every chat that has such a row, in
    # one pass, over chat_message_unreadable's few rows.
    method lastUnreadables {} {
        Hinted eval $db {SELECT chat_jid, MAX(timestamp) FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND kind='message' AND unreadable != ''
            GROUP BY chat_jid}
    }

    # chat_jid -> newest message timestamp, most recent chat first; what this
    # device cannot read moves no chat up but as lastMessage has it, nor does a row
    # taken off the chat (matrixHide's attached_ts -1; a folded caption,
    # attached_ts its media row's stamp, still does).
    method activity {} {
        # Chat by chat down the primary key, each chat's newest such row read
        # from its newest end (newestArchived says why): a GROUP BY over the
        # account read every row of it at each client's start.
        set out {}
        set live [$ms liveUnreadables]
        $db eval [Sql {WITH EACH_CHAT
            SELECT jid, (SELECT timestamp FROM chat_message
                    WHERE account_id=$account AND chat_jid=chats.jid
                      AND kind='message' AND unreadable='' AND attached_ts >= 0
                      AND (notice='' OR substr(notice, 1, 17)='type subscription')
                    ORDER BY timestamp DESC LIMIT 1) AS ts
                FROM chats WHERE jid IS NOT NULL}] {
            lassign [dict getdef $live $jid {0 0}] at rowTs
            if {$at > ($ts eq "" ? 0 : $ts)} { set ts $rowTs }
            if {$ts ne ""} { lappend out [list $jid $ts] }
        }
        concat {*}[lsort -integer -decreasing -index 1 $out]
    }

    # Newest real message timestamp for a chat, or "". One chat's MAX on
    # the (account, chat, timestamp) index: every live row's <Tail> asks
    # this, and the whole account's `activity` GROUP BY per arrival grew
    # with the store.
    method maxTimestamp {chatJid} {
        One $db {SELECT MAX(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message'}
    }

    # The chat's oldest message's stamp, "" for none.
    method minTimestamp {chatJid} {
        One $db {SELECT MIN(timestamp) FROM chat_message WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message'}
    }

    # Distinct senders stored for a chat.
    method authors {chatJid} {
        $db eval {SELECT DISTINCT from_jid FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND kind='message'
              AND from_jid != ''}
    }

    # `authors` kept up by its caller (author.tcl), reading only the rows
    # stored since it last asked: {full 0|1 authors $list mark $mark}. With
    # the `mark` an earlier answer gave, `authors` are the senders of the
    # chat's rows stored since (full 0), else the chat's every sender (full
    # 1: no mark, or the marked row is gone). The mark is the newest row
    # with an id, as {rowid id}: while that row stands, every row stored
    # later has a greater rowid (SQLite gives a new row the largest rowid
    # plus one), whatever path stored it -- a transfer's or an import's
    # rows too, which tell nobody; the id, random and never reused, tells
    # the row apart from one given its rowid after it went. NOT INDEXED
    # keeps both walks on the rowids: by the chat's key the read went
    # through the chat, and the mark by an id index would sort every row.
    # Invariant, once the store is open: a row enters a chat (chat_jid,
    # from_jid, kind) only by an INSERT; no UPDATE of chat_message sets
    # those columns, or a row moved into the chat below the mark would never
    # be seen (test_perf_q.tcl checks the literal statements in the
    # sources). The one exception is the one-time JID migration as the
    # store opens (storage MigrateJids), which re-keys them through SQL it
    # builds, before any mark exists.
    # The walk covers every chat's rows since the mark, so past
    # AuthorsSinceMax of them (a catch-up's thousands, in other chats) the
    # chat is read whole by its key instead (full 1), which costs its own
    # rows only.
    method authorsSince {chatJid mark} {
        set full 1
        set newMark [$db eval {SELECT rowid, id FROM chat_message NOT INDEXED
            WHERE id != '' ORDER BY rowid DESC LIMIT 1}]
        if {[llength $mark] == 2} {
            lassign $mark since sinceId
            set since [Int $since]
            set full [expr {![Exists $db {SELECT 1 FROM chat_message
                WHERE rowid = $since AND id = $sinceId}]}]
            if {!$full && [lindex $newMark 0] - $since > $::tacky_messagestore::AuthorsSinceMax} { set full 1 }
        }
        if {$full} {
            set authors [$self authors $chatJid]
        } else {
            set authors [$db eval {SELECT DISTINCT from_jid FROM chat_message NOT INDEXED
                WHERE rowid > $since AND account_id=$account AND chat_jid=$chatJid
                  AND kind='message' AND from_jid != ''}]
        }
        dict create full $full authors $authors mark $newMark
    }

    # Every stored row (holes included) of one chat or of the account, as plain
    # column dicts in (chat, timestamp) order. For tests and diagnostics.
    method rows {{chatJid ""}} {
        Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
            AND ($chatJid = '' OR chat_jid=$chatJid) ORDER BY chat_jid, timestamp}
    }

    # Whether a chat holds any row stamped with $encryption (writers.tcl
    # isPrivate asks for `otr`).
    method hasEncryption {chatJid encryption} {
        expr {[One $db {SELECT COUNT(*) FROM (SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid
              AND encryption=$encryption LIMIT 1)}] > 0}
    }

    # Whether a message of the chat went out or came in encrypted: one that
    # waits to go, or failed, never did.
    # With $encryption, under that one alone (`omemo`: a gateway room's
    # Megolm rows say nothing of OMEMO there); with $own 1, a message of
    # ours alone.
    method wasEncrypted {chatJid {encryption ""} {own 0}} {
        if {$encryption eq ""} { unset encryption }
        # Ours off the index of our rows: with none encrypted, a room only
        # read was walked whole.
        if {$own} {
            return [expr {[llength [Hinted eval $db {SELECT 1 FROM chat_message
                INDEXED BY chat_message_own_id
                WHERE account_id=$account AND chat_jid=$chatJid AND own_id != '' AND encryption <> ''
                  AND ($encryption IS NULL OR encryption=$encryption)
                  AND server_status NOT IN ('pending', 'uploading', 'failed') LIMIT 1}]] > 0}]
        }
        Exists $db {SELECT 1 FROM chat_message
            WHERE account_id=$account AND chat_jid=$chatJid AND encryption <> ''
              AND ($encryption IS NULL OR encryption=$encryption)
              AND server_status NOT IN ('pending', 'uploading', 'failed') LIMIT 1}
    }

    # Row count, for tests: every row, one chat, one kind.
    method count {{chatJid ""} {kind ""}} {
        One $db {SELECT COUNT(*) FROM chat_message WHERE account_id=$account
            AND ($chatJid = '' OR chat_jid=$chatJid) AND ($kind = '' OR kind=$kind)}
    }
}
namespace eval ::tacky_messagestore_chatrows { namespace path [list ::tacky_messagestore {*}[namespace path]] }
