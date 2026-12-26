# The call log and the media browser.

tacky::type tacky_messagestore_mediarows {
    store_part

    # How many of a chat's newest call rows callLogged looks through: a ring
    # (the archive's reach for a propose) holds a few calls at most.
    typevariable CALL_SID_REACH 20

    # Whether $chatJid holds a call row for the call $sid, among its newest
    # CALL_SID_REACH call rows (calls/elsewhere.tcl ObserveArchive asks it of an
    # archived propose: a call the call tier's ledger or a run before a
    # restart logged is not logged again). The sid is
    # in the row's `call` dict, not a column of its own: the chat's last
    # call rows are read and their dicts asked. Down the account's call rows
    # (chat_message_call, `+chat_jid` keeps the planner off the chat's key):
    # down the chat's key it would read every message of a chat with fewer calls.
    method callLogged {chatJid sid} {
        if {$sid eq ""} { return 0 }
        set limit $CALL_SID_REACH
        foreach call [$db eval {SELECT call FROM chat_message
                WHERE account_id=$account AND +chat_jid=$chatJid AND kind='message'
                  AND call != '' ORDER BY timestamp DESC LIMIT $limit}] {
            if {![catch {dict get $call sid} s] && $s eq $sid} { return 1 }
        }
        return 0
    }

    # The calls logged at $since or later, the newest $limit, oldest first, as
    # {chat sid ...}: none is missed anew by the call tier (client.tcl
    # CallFiledAsTold).
    method callsSince {since limit} {
        set out {}
        $db eval {SELECT chat_jid, call FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != '' AND timestamp >= $since
                ORDER BY timestamp DESC LIMIT $limit} row {
            if {[catch {dict get $row(call) sid} sid] || $sid eq ""} continue
            set out [linsert $out 0 $row(chat_jid) $sid]
        }
        return $out
    }

    # Logged calls across every chat, newest first; $before "" for the newest
    # page, else the stamp to page back from. Down chat_message_call from
    # the page's start, stopping at its end; the bound is a statement's own
    # (`$beforeTs IS NULL OR ...` kept the planner off the index's range):
    # without the index every row of the account was read for a page, and
    # the call rows sorted.
    method callRows {limit {before ""}} {
        set limit [expr {max([Int $limit], 0)}]
        if {$before eq ""} {
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != ''
                ORDER BY timestamp DESC LIMIT $limit}]
        } else {
            set beforeTs [Int $before]
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND call != ''
                  AND timestamp < $beforeTs
                ORDER BY timestamp DESC LIMIT $limit}]
        }
        lmap row $rows { $ms RowToDict $row }
    }

    # The media browser's page: rows of $chatJid ("" for the
    # account) carrying media, newest first, $limit at a time; $kind "" for
    # any, `media` for image or video, else one kind; $before "" for the
    # newest page, else the stamp to page back from. A sticker (sticker 1,
    # whose media is `image` from its mime) is no media the chat shared:
    # neither here nor in mediaCounts.
    # The chat and the bound are stated only when given: an optional
    # `($chatJid IS NULL OR chat_jid=$chatJid)` kept the planner to the
    # account's range of chat_message_media, so one chat's page read and
    # sorted every media row of the account; stated, the chat's rows are
    # walked newest first and the walk stops at the page's end.
    method mediaRows {chatJid kind limit {before ""}} {
        set limit [expr {max([Int $limit], 0)}]
        if {$kind eq ""} { unset kind }
        set sql {SELECT COLS FROM chat_message
            WHERE account_id=$account AND kind='message' AND retracted=0 AND media != ''
              AND sticker=0
              AND ($kind IS NULL
                   OR ($kind='media' AND (instr(' '||media||' ', ' image ') > 0
                                       OR instr(' '||media||' ', ' video ') > 0))
                   OR instr(' '||media||' ', ' '||$kind||' ') > 0)}
        if {$chatJid ne ""} { append sql { AND chat_jid=$chatJid} }
        if {$before ne ""} {
            set beforeTs [Int $before]
            append sql { AND timestamp < $beforeTs}
        }
        append sql { ORDER BY timestamp DESC LIMIT $limit}
        set rows [Rows $db $sql]
        if {$chatJid ne ""} { return [$ms Dressed $rows] }
        lmap row $rows { $ms RowToDict $row }
    }

    # kind -> count over the rows mediaRows pages, every kind present (0
    # when none) plus `media`, the image-or-video union. Counted per
    # distinct `media` set in the statement (a handful of them), the chat
    # stated plainly as in mediaRows, rather than every row's set read out.
    method mediaCounts {chatJid} {
        set kinds {image video audio file webxdc link}
        set out [dict create]
        foreach k $kinds { dict set out $k 0 }
        set media 0
        set sql {SELECT media, COUNT(*) FROM chat_message
                WHERE account_id=$account AND kind='message' AND retracted=0 AND media != ''
                  AND sticker=0}
        if {$chatJid ne ""} { append sql { AND chat_jid=$chatJid} }
        append sql { GROUP BY media}
        foreach {kindSet n} [$db eval $sql] {
            set visual 0
            foreach word [split $kindSet " "] {
                if {$word in $kinds} {
                    dict incr out $word $n
                    if {$word in {image video}} { set visual 1 }
                }
            }
            if {$visual} { incr media $n }
        }
        dict set out media $media
        return $out
    }
}
namespace eval ::tacky_messagestore_mediarows { namespace path [list ::tacky_messagestore {*}[namespace path]] }
