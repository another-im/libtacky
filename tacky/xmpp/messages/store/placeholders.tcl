# A row that cannot be read yet, and how it ends: opened in place, given up on,
# or no message of its own after all.
#
# An OMEMO message the catch-up's newest page could not open out of
# order is stored as it came (raw_xml its wire stanza, its ids and
# stamp), unreadable `sealed`: a placeholder like any other (no unread
# count, no preview, no alert), but no run counts it, so the walk that
# reaches it in order finds it by its stanza-id (reconcile's `sealed`)
# and opens it in place. The row keeps its key (chat_jid, timestamp)
# and its ids throughout, so the host's row is the same row.
#
# `unreadable` says what a row waits for, or why it is not read; each word may
# become only what is said here, and a method asked of a row of another word
# writes nothing and answers "" (its callers ask on a guess).
#
#   sealed          opened (sealedOpened), or folded away (sealedHide), a run
#                   counting it first when it cannot be read (runs.tcl)
#   unknown_sender  opened, folded away: another copy may name its sender
#   waiting         a carrier's, its mail or key still to come: opened,
#                   folded away, or given up (waitingOver, foreignStays): ""
#                   and `encryption` unreadable:NS
#   matrix_key      a Megolm key still to come: opened (matrixOpened), folded
#                   away (matrixHide); its text may change meanwhile
#   not_for_us, crypto, too-large ...    stay; run: runs.tcl
#   "" with `encryption` unreadable:NS   a method we have not: after all
#                   `waiting` (foreignWaits) or matrix_key (matrixWaits)
#
# Folded away: `attached_ts` -1, a stamp no row has, and `unreadable` "": off
# every page, count and preview as a folded caption is, and still there, so a
# second copy or an id that names it finds it. Older versions read all these
# words.

tacky::type tacky_messagestore_placeholders {
    store_part

    # A Matrix placeholder (unreadable `matrix_key`) decrypted in place
    # (matrix.tcl): its text, sending device, stanza and reply, and since
    # 1.3.0 COLUMNS {location L sticker 0|1 mentions M}, the place or the
    # sticker it opened to and whom it names; it is no placeholder any more. Answers its timestamp, ""
    # when it is none.
    method matrixOpened {chatJid ts body senderFp rawXml replyId {columns {}}} {
        set ts [Int $ts]
        # What the event opened to beside its words: a place,
        # a sticker.
        set location [dict getdef $columns location ""]
        set sticker [expr {[dict getdef $columns sticker 0] ? 1 : 0}]
        set mentions [dict getdef $columns mentions ""]
        $db eval {UPDATE chat_message SET body=$body, sender_fp=$senderFp, raw_xml=$rawXml,
                reply_id=$replyId, unreadable='', encryption='matrix',
                location=$location, sticker=$sticker, mentions=$mentions
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key'}
        expr {[$db changes] ? $ts : ""}
    }

    # A Matrix row opened under a key backup's copy of its session
    # (sender_fp `backup`) whose session a vouched key replaced: its
    # sender_fp the sending device's now (keysin.tcl Remark); or one under
    # the sender_fp WAS that another occupant's line repeats (RowFp). Answers
    # its timestamp, "" for none.
    method matrixRemarked {chatJid ts senderFp {was backup}} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET sender_fp=$senderFp
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND encryption='matrix' AND sender_fp=$was}
        expr {[$db changes] ? $ts : ""}
    }

    # The rows of an encrypted event of namespace NS filed as one we cannot
    # read (encryption `unreadable:NS`): {chat_jid timestamp raw_xml} each,
    # flat, oldest first.
    method matrixUnread {ns} {
        set enc unreadable:$ns
        $db eval {SELECT chat_jid, timestamp, raw_xml FROM chat_message
            WHERE account_id=$account AND encryption=$enc AND kind='message' AND retracted=0
            ORDER BY timestamp}
    }

    # One of them a Matrix placeholder after all, waiting for its key
    # (chatrooms.tcl WaitAfterAll), its body TEXT. Answers its timestamp, "" for
    # none.
    method matrixWaits {chatJid ts ns text} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET body=$text, encryption='matrix', unreadable='matrix_key'
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND encryption=$enc}
        expr {[$db changes] ? $ts : ""}
    }

    # The placeholders that wait for a Megolm key, {CHAT TS ...}, the newest
    # first (keysin.tcl Refile).
    method matrixWaiting {} {
        Hinted eval $db {SELECT chat_jid, timestamp FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account AND unreadable != '' AND unreadable='matrix_key'
              AND encryption='matrix' AND kind='message' AND retracted=0
            ORDER BY timestamp DESC}
    }

    # A Matrix placeholder's text: why it stays unread (a withheld key).
    method matrixPlaceholderText {chatJid ts text} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET body=$text
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key'}
        expr {[$db changes] ? $ts : ""}
    }

    # A Matrix placeholder (unreadable `matrix_key`) whose late key showed
    # no message (a reaction, applied to its message, or another event)
    # taken off the chat: it leaves pages (get latest, before, after,
    # around), unread counts, the chat list's last row and its activity,
    # lastUnreadable and search, as a folded caption does (attached_ts,
    # here -1, which no row's stamp is), and is no placeholder any more
    # (unreadable ''). The row and its ids stay, so a duplicate of the
    # event or a relation naming it still finds it (rowByTarget, get ids).
    # Answers its timestamp the first time, "" when it is no such row or
    # hidden already; the caller then emits `message <Removed>` once
    # (matrix.tcl DecryptInPlace).
    method matrixHide {chatJid ts} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET attached_ts=-1, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='matrix_key' AND attached_ts=0}
        expr {[$db changes] ? $ts : ""}
    }

    # The placeholder at $ts opened: every column of what it says, from the
    # message dict $msg as a new row would take it (MessageRow), replaces
    # the placeholder's; its stamp, ids and sender stay (an id the row
    # lacks is taken from $msg). Also a live `unknown_sender` placeholder
    # a copy naming its sender opened (Reopenable). A run counting the
    # message lets it go (ReleaseCounted). Answers $ts, or "" when the
    # row is no such placeholder (opened already, or never one).
    method sealedOpened {chatJid ts msg} {
        set ts [Int $ts]
        dict set msg timestamp $ts
        dict set msg chat_jid $chatJid
        set m [MessageRow $msg]
        set opened ""
        $db transaction {
            if {![Exists $db {SELECT 1 FROM chat_message WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$ts AND kind='message'
                    AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}]} {
                return ""
            }
            set m [$ms EphemeralRow $chatJid $m $ts]
            if {$m eq ""} {
                # Its timer ran out before it could be read: no row, as a
                # copy stored that late is none (EphemeralRow).
                set opened [$self sealedHide $chatJid $ts]
                return $opened
            }
            dict with m {
                $db eval [Sql {UPDATE chat_message SET OPENED
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
                      AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}]
            }
            set opened $ts
            if {[dict get $m unreadable] eq "" && [dict get $m encryption] ne ""} {
                $db eval {SELECT server_id, origin_id, from_jid FROM chat_message
                    WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts} r {
                    $ms ReleaseCounted $chatJid $r(server_id) $r(origin_id) $r(from_jid)
                }
            }
        }
        return $opened
    }

    # The placeholder at $ts opened to no row of its own (a reaction, a
    # correction, a heartbeat, what a page would drop): taken off the chat
    # as matrixHide takes a Matrix one (attached_ts -1: off every page,
    # count and preview), its ids kept so a copy walked again is still its
    # duplicate. Also an `unknown_sender` placeholder, which sealedOpened
    # hides when the copy that opened it had outlived its timer. Answers
    # $ts the first time, "" after; the caller emits `message <Removed>`.
    #
    # $part 1: what it opened to went into another row, which its sender's id
    # stands for from then on (addAlias), so it keeps the archive's alone.
    method sealedHide {chatJid ts {part 0}} {
        set ts [Int $ts]
        if {$part} {
            $db eval {UPDATE chat_message SET origin_id='', wire_id=''
                WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
                  AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}
        }
        $db eval {UPDATE chat_message SET attached_ts=-1, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable IN ('sealed', 'unknown_sender', 'waiting')}
        expr {[$db changes] ? $ts : ""}
    }

    # The placeholders waiting for their carrier to open them (message.tcl
    # "Carriers"), newest first, at most $limit, as sealedRows has them;
    # with $before those stamped earlier than it.
    method waitingRows {limit {before ""}} {
        set limit [Int $limit]
        if {$before eq ""} { set before 0x7fffffffffffffff }
        set before [Int $before]
        set out {}
        Hinted eval $db {SELECT chat_jid, timestamp, raw_xml
            FROM chat_message INDEXED BY chat_message_unreadable
            WHERE account_id=$account
              AND kind='message' AND unreadable != '' AND unreadable='waiting'
              AND timestamp < $before
            ORDER BY timestamp DESC LIMIT $limit} r {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) raw_xml $r(raw_xml)]
        }
        return $out
    }

    # One of them given up on: it keeps its place and reads as $reason, its
    # stanza $rawXml from then on ("": as it is).
    method waitingOver {chatJid ts reason {rawXml ""}} {
        set ts [Int $ts]
        $db eval {UPDATE chat_message SET unreadable='', encryption=$reason,
                raw_xml=CASE WHEN $rawXml != '' THEN $rawXml ELSE raw_xml END
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND unreadable='waiting'}
        expr {[$db changes] ? $ts : ""}
    }

    # The one-to-one messages of namespace $ns filed as ones we cannot read
    # (encryption `unreadable:NS`, their text $body, the notice of a client
    # without the method, a glob, or $tried, that of one tried with a key),
    # oldest first: {chat_jid timestamp ...}.
    # With them what a process that ended left between the two steps of
    # opening one (foreignWaits): `waiting`, its raw_xml naming <$tag>.
    method foreignRows {ns body tag {tried ""}} {
        set enc unreadable:$ns
        set like %<$tag%
        $db eval {SELECT chat_jid, timestamp FROM chat_message
            WHERE account_id=$account AND kind='message' AND retracted=0 AND chat_jid NOT LIKE '%?join'
              AND ((encryption=$enc AND (body GLOB $body OR ($tried != '' AND body=$tried)))
                OR (unreadable != '' AND unreadable='waiting' AND raw_xml LIKE $like))
            ORDER BY timestamp}
    }

    # One of them about to be opened (sealedOpened, sealedHide).
    method foreignWaits {chatJid ts ns} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET encryption='', unreadable='waiting'
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND encryption=$enc}
    }

    # One of them that does not open: its text $body from now on. 1 when it
    # was another.
    method foreignStays {chatJid ts ns body} {
        set ts [Int $ts]
        set enc unreadable:$ns
        $db eval {UPDATE chat_message SET body=$body, encryption=$enc, unreadable=''
            WHERE account_id=$account AND chat_jid=$chatJid AND timestamp=$ts
              AND kind='message' AND ((encryption=$enc AND body != $body) OR unreadable='waiting')}
        expr {[$db changes] > 0}
    }

    # The placeholders still sealed, oldest first: of $chatJid, or of every
    # chat when it is "" -- what a walk's settle classifies. A list of
    # dicts {chat_jid timestamp server_id origin_id own_id from_jid raw_xml}.
    # One chat's are asked with `chat_jid=$chatJid` stated (a room's
    # settle): `($chatJid = '' OR ...)` ran down the index's every chat.
    method sealedRows {{chatJid ""}} {
        set out {}
        set body {
            lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) \
                server_id $r(server_id) origin_id $r(origin_id) own_id $r(own_id) \
                from_jid $r(from_jid) raw_xml $r(raw_xml)]
        }
        if {$chatJid eq ""} {
            Hinted eval $db {SELECT chat_jid, timestamp, server_id, origin_id, own_id, from_jid, raw_xml
                FROM chat_message INDEXED BY chat_message_unreadable
                WHERE account_id=$account
                  AND kind='message' AND unreadable != '' AND unreadable='sealed'
                ORDER BY timestamp} r $body
        } else {
            Hinted eval $db {SELECT chat_jid, timestamp, server_id, origin_id, own_id, from_jid, raw_xml
                FROM chat_message INDEXED BY chat_message_unreadable
                WHERE account_id=$account AND chat_jid=$chatJid
                  AND kind='message' AND unreadable != '' AND unreadable='sealed'
                ORDER BY timestamp} r $body
        }
        return $out
    }
}
namespace eval ::tacky_messagestore_placeholders { namespace path [list ::tacky_messagestore {*}[namespace path]] }
