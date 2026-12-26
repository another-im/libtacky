# The search of the messages by their words, over the store's full-text index.

tacky::type tacky_messagestore_fulltext {
    store_part

    # Full-text search: each query word matches a body word by prefix, and a
    # body must match every word. Newest first, capped at -limit. An empty jid
    # searches every chat; -before is then the {timestamp chat_jid} pair.
    method search {jid query args} {
        array set opts {-limit 500 -before ""}
        array set opts $args
        set match [fts_match_expr $query]
        if {$match eq ""} { return {} }
        set limit [Int $opts(-limit)]
        if {$jid ne ""} {
            if {$opts(-before) ne ""} { set beforeTs [Int $opts(-before)] }
            set rows [Rows $db {SELECT COLS FROM chat_message
                WHERE account_id=$account AND kind='message' AND retracted=0
                  AND rowid IN (SELECT rowid FROM chat_fts WHERE chat_fts MATCH $match)
                  AND chat_jid=$jid AND ($beforeTs IS NULL OR timestamp < $beforeTs)
                ORDER BY timestamp DESC LIMIT $limit}]
        } else {
            if {$opts(-before) ne ""} {
                lassign $opts(-before) beforeTs beforeChat
                set beforeTs [Int $beforeTs]
            }
            # From the index's matches to their rows (CROSS JOIN keeps the
            # matches the outer loop; the subquery names the one column, so
            # COLS' `body` is the row's): `rowid IN (the matches)` had the
            # planner walk every row of the account and ask each whether
            # it matched.
            set rows [Rows $db {SELECT COLS
                FROM (SELECT rowid AS hit FROM chat_fts WHERE chat_fts MATCH $match) f
                    CROSS JOIN chat_message ON chat_message.rowid = f.hit
                WHERE account_id=$account AND kind='message' AND retracted=0
                  AND ($beforeTs IS NULL OR timestamp < $beforeTs
                       OR (timestamp = $beforeTs AND chat_jid < $beforeChat))
                ORDER BY timestamp DESC, chat_jid DESC LIMIT $limit}]
        }
        # An attached caption's words find the media row it is folded into.
        set out {}
        set seen [dict create]
        foreach row $rows {
            if {[dict get $row attached_ts] != 0} {
                set target [$ms rowAt [dict get $row chat_jid] [dict get $row attached_ts]]
                if {$target eq ""} continue
                set row $target
            }
            set key [list [dict get $row chat_jid] [dict get $row timestamp]]
            if {[dict exists $seen $key]} continue
            dict set seen $key 1
            lappend out [$ms RowToDict $row]
        }
        return $out
    }
}
namespace eval ::tacky_messagestore_fulltext { namespace path [list ::tacky_messagestore {*}[namespace path]] }
