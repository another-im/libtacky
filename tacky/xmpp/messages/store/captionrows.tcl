# A caption folded into the file it names, and what a file of ours still has to
# attach (XEP-0367).
#
# A caption is a row of its own (its edits, retraction, reactions and
# markers are a message's) with `attach_to` the id its <attach-to/>
# named. Folded into the media row that id names, it carries that row's
# stamp as `attached_ts` and is hidden from pages, unread counts and the
# chat list; RowToDict shows its text as the media row's caption.

tacky::type tacky_messagestore_captionrows {
    store_part

    # The caption folded into the media row at $ts that is shown: the
    # newest not retracted, as a column dict, or "".
    # The text of the caption attached to $row (a column dict), "" for none.
    method captionText {chatJid row} {
        if {$row eq "" || ![llength [dict getdef $row attachments {}]]} { return "" }
        set cap [$self captionOf $chatJid [dict get $row timestamp]]
        if {$cap ne ""} { return [string trim [dict get $cap body]] }
        set attach [dict getdef $row attach ""]
        if {$attach ne ""} { return [string trim [dict getdef $attach caption ""]] }
        return ""
    }

    # The caption of the row at $ts. By the partial index of folded rows
    # (chat_message_attached), named: for a bound stamp the planner took
    # the chat's whole key range instead, a read of every row of the chat
    # per call.
    method captionOf {chatJid ts} {
        set ts [Int $ts]
        if {$ts == 0} { return "" }
        lindex [HintedRows $db {SELECT COLS FROM chat_message INDEXED BY chat_message_attached
            WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=$ts AND attached_ts != 0 AND retracted=0
            ORDER BY timestamp DESC LIMIT 1}] 0
    }

    # Every caption row folded into the row at $ts, retracted or not.
    method captionsOf {chatJid ts} {
        set ts [Int $ts]
        if {$ts == 0} { return {} }
        HintedRows $db {SELECT COLS FROM chat_message INDEXED BY chat_message_attached
            WHERE account_id=$account
            AND chat_jid=$chatJid AND kind='message' AND attached_ts=$ts AND attached_ts != 0 ORDER BY timestamp}
    }

    # Fold the caption row at $captionTs into the row at $targetTs ($targetTs
    # 0 unfolds it: a visible text row again). A caption that mentions us
    # makes the media row mention us too, the caption being hidden from the
    # counts.
    method foldCaption {chatJid captionTs targetTs} {
        set captionTs [Int $captionTs]
        set targetTs [Int $targetTs]
        $db transaction {
            $db eval {UPDATE chat_message SET attached_ts=$targetTs WHERE account_id=$account
                AND chat_jid=$chatJid AND timestamp=$captionTs}
            if {$targetTs != 0} {
                $db eval {UPDATE chat_message SET mentions_me=1 WHERE account_id=$account
                    AND chat_jid=$chatJid AND timestamp=$targetTs AND EXISTS (
                        SELECT 1 FROM chat_message c WHERE c.account_id=$account
                        AND c.chat_jid=$chatJid AND c.timestamp=$captionTs AND c.mentions_me=1)}
            }
        }
    }

    # The caption rows not folded yet whose attach-to names one of $ids:
    # a media row stored after its caption (an archive walked backwards).
    # `+timestamp`: sorted after the lookup, so SQLite takes
    # chat_message_attach_to and never walks the chat by its key to skip
    # the sort (once per stored file message, it read the whole chat).
    method looseCaptions {chatJid ids} {
        set out {}
        foreach id [lsort -unique $ids] {
            if {$id eq ""} continue
            lappend out {*}[Rows $db {SELECT COLS FROM chat_message WHERE account_id=$account
                AND chat_jid=$chatJid AND kind='message' AND attach_to != '' AND attach_to=$id
                AND attached_ts=0 ORDER BY +timestamp}]
        }
        return $out
    }

    # Our own rows the server has whose caption or sources are still to go
    # (attach state `wait`), oldest first: of $chatJid, or of every chat
    # with "". Each a dict of the three columns FlushAttachTails reads,
    # chat_jid, timestamp and attach. `attach` stays on a row once its tail
    # went (state `sent`; `retract` reads its src_ids), so these read every
    # captioned file and album of ours ever sent: a room's settle asks for
    # its own chat's alone (chat_message_attach is keyed by chat), and no
    # row's other columns are read, its stanza least of all.
    method attachWaiting {{chatJid ""}} {
        set out {}
        set where [expr {$chatJid eq "" ? "" : { AND chat_jid=$chatJid}}]
        Hinted eval $db "SELECT chat_jid, timestamp, attach
                FROM chat_message INDEXED BY chat_message_attach
                WHERE account_id=\$account$where AND kind='message' AND attach != ''
                  AND own_id != '' AND server_status='' AND retracted=0
                ORDER BY timestamp, rowid" r {
            if {[dict getdef $r(attach) state ""] eq "wait"} {
                lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) attach $r(attach)]
            }
        }
        return $out
    }

    # Our own album rows with source messages the server has not acked
    # (followups.tcl SourceWrite, acked), oldest first; as attachWaiting.
    method attachSourcesPending {{chatJid ""}} {
        set out {}
        set where [expr {$chatJid eq "" ? "" : { AND chat_jid=$chatJid}}]
        Hinted eval $db "SELECT chat_jid, timestamp, attach, encryption, server_status
                FROM chat_message INDEXED BY chat_message_attach
                WHERE account_id=\$account$where AND kind='message' AND attach != ''
                  AND own_id != '' AND retracted=0 AND attach LIKE '%src_pending%'
                ORDER BY timestamp, rowid" r {
            if {[llength [dict getdef $r(attach) src_pending {}]]} {
                lappend out [dict create chat_jid $r(chat_jid) timestamp $r(timestamp) attach $r(attach) \
                    encryption $r(encryption) server_status $r(server_status)]
            }
        }
        return $out
    }
}
namespace eval ::tacky_messagestore_captionrows { namespace path [list ::tacky_messagestore {*}[namespace path]] }
