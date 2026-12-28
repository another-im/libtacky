# History handed from one of our devices to another: what may go, a page of it,
# and a row taken over.

tacky::type tacky_messagestore_handover {
    store_part

    # What this device hands another device of ours (devicehistory.tcl,
    # docs/protocol/history-0.md): the end-to-end encrypted messages it
    # read. An allow-list: only OMEMO and MLS rows (MLS: a 1.3 beta's; OTR, MTProto, Matrix,
    # an unreadable:<ns> method and any kind added later stay out, and so
    # does every row of a secret chat, which the callers leave out by its
    # chat), not a run or a placeholder (this device could not read those
    # either), a notice, a call, a send still on its way or failed, nor
    # an ephemeral row whose end has passed ($now the caller's variable), nor
    # one a device off its owner's list wrote (omemo strays.tcl), whose
    # mark would not go with it.
    proc TransferWhere {} {
        return "kind='message' AND unreadable='' AND encryption IN ('omemo', 'mls')
            AND notice='' AND call='' AND server_status=''
            AND NOT (encryption='omemo' AND sender_fp GLOB 'claimed:*')
            AND (eph_expires=0 OR eph_expires > \$now OR retracted != 0)"
    }

    # Whether nothing of $chatJid is ever handed over: a secret chat (OTR,
    # MTProto).
    method TransferShut {chatJid} {
        expr {$chatJid in [::tacky_backup::SecretChats $db $account] || [$ms OtrOnly $chatJid]}
    }

    # A page of $chatJid's messages of TransferWhere's kind stamped from
    # $start to $end (microseconds, "" for no bound), as XEP-0313 pages an
    # archive: $dir `before` the $max newest older than the cursor (""
    # for the newest of all), `after` the $max oldest newer than it (""
    # from the start). A cursor is a row's stamp. Answers {rows R first C
    # last C complete 0|1}: R row dicts (::tacky_backup::RowColumns)
    # oldest first, the cursors of the page's ends ("" for an empty page),
    # and whether nothing lies further the way the walk goes. One range of
    # the primary key per page.
    method transferQuery {chatJid start end dir cursor max} {
        set max [expr {max(1, [Int $max])}]
        set out [dict create rows {} first "" last "" complete 1]
        if {$chatJid eq "" || [$self TransferShut $chatJid]} { return $out }
        foreach v {start end cursor} {
            if {[set $v] ne "" && ![string is entier -strict [set $v]]} { return $out }
        }
        set now [tacky::clock microseconds]
        set lo [expr {$start eq "" ? 0 : [Int $start]}]
        set hi [expr {$end eq "" ? 9223372036854775807 : [Int $end]}]
        if {$dir eq "before"} {
            if {$cursor ne ""} { set hi [expr {min($hi, [Int $cursor] - 1)}] }
            set order DESC
        } else {
            if {$cursor ne ""} { set lo [expr {max($lo, [Int $cursor] + 1)}] }
            set order ASC
        }
        set limit [expr {$max + 1}]
        set cols $::tacky_backup::RowColumns
        set rows {}
        $db eval "SELECT [join $cols {, }] FROM chat_message
            WHERE account_id=\$account AND chat_jid=\$chatJid
              AND timestamp BETWEEN \$lo AND \$hi AND [TransferWhere]
            ORDER BY timestamp $order LIMIT \$limit" r {
            set row [dict create]
            foreach c $cols { dict set row $c $r($c) }
            lappend rows $row
        }
        if {[llength $rows] > $max} {
            set rows [lrange $rows 0 end-1]
            dict set out complete 0
        }
        if {$order eq "DESC"} { set rows [lreverse $rows] }
        if {[llength $rows]} {
            dict set out first [dict get [lindex $rows 0] timestamp]
            dict set out last [dict get [lindex $rows end] timestamp]
        }
        dict set out rows $rows
        return $out
    }

    # The chats this device has messages of TransferWhere's kind in,
    # stamped no later than $end ("" for no bound): {chats {{jid count
    # first last} ...} complete 0|1}, at most $max of them in the order of
    # their names after $after ("" from the start), never a secret chat.
    method transferChats {end after max {all 0}} {
        set max [expr {max(1, [Int $max])}]
        set now [tacky::clock microseconds]
        set hi [expr {[string is entier -strict $end] ? [Int $end] : 9223372036854775807}]
        set secret [::tacky_backup::SecretChats $db $account]
        set chats {}
        set complete 1
        set last $after
        while 1 {
            set n 0
            set limit [expr {$max + 1}]
            # $all: every chat with a message, of any kind of encryption or
            # none, counted 0 when nothing of it is handed over; its stamps
            # are those of all its messages.
            set what [expr {$all
                ? "SUM(CASE WHEN [TransferWhere] THEN 1 ELSE 0 END)" : "COUNT(*)"}]
            set which [expr {$all ? "kind='message' AND notice='' AND call=''" : [TransferWhere]}]
            $db eval "SELECT chat_jid, $what AS n, MIN(timestamp) AS lo, MAX(timestamp) AS hi2
                FROM chat_message
                WHERE account_id=\$account AND chat_jid > \$last AND timestamp <= \$hi
                  AND $which
                GROUP BY chat_jid ORDER BY chat_jid LIMIT \$limit" r {
                incr n
                if {[llength $chats] >= $max} { set complete 0; break }
                set last $r(chat_jid)
                if {$r(chat_jid) in $secret || [$ms OtrOnly $r(chat_jid)]} continue
                lappend chats [list $r(chat_jid) $r(n) $r(lo) $r(hi2)]
            }
            # A page the secret chats thinned is filled from the next.
            if {!$complete || $n < $limit} break
        }
        dict create chats $chats complete $complete
    }

    # How many messages of TransferWhere's kind this device holds in
    # $chatJid stamped no later than $end: what a pull compares with the
    # holder's count (devicehistory.tcl).
    method transferHeld {chatJid end} {
        set now [tacky::clock microseconds]
        set hi [expr {[string is entier -strict $end] ? [Int $end] : 9223372036854775807}]
        $db onecolumn "SELECT COUNT(*) FROM chat_message
            WHERE account_id=\$account AND chat_jid=\$chatJid AND timestamp <= \$hi
              AND [TransferWhere]"
    }

    # A row our device $device (its OMEMO id) handed over (a row dict of
    # ::tacky_backup::RowColumns, as RowFromResult makes it), kept unless it
    # is here already: the stamp it was stored at, or "" for a row this
    # device has (IsDuplicate), one the user deleted here (IsDeleted) or
    # one that is no OMEMO or MLS message (the allow-list TransferWhere has) or is
    # in a secret chat here. A placeholder of the
    # same message goes, and a message counted in a run of unreadable ones
    # is taken out of the count, the run with it when it was the last.
    # $args: the secret chats' JIDs (::tacky_backup::SecretChats), when the
    # caller read them once for many rows.
    # The row is kept as the other device's word, not as this device's own
    # reading: its sender_fp is cleared (no trust is
    # read from it, no untrusted_sender), and transferred_from names
    # $device.
    method adoptTransferred {row device args} {
        set secret [if {[llength $args]} {lindex $args 0} else {::tacky_backup::SecretChats $db $account}]
        set jid [dict get $row chat_jid]
        set ts [dict get $row timestamp]
        if {$jid eq "" || ![string is entier -strict $ts] || $ts <= 0
                || [dict get $row encryption] ni {omemo mls}
                || [dict get $row kind] ne "message" || [dict get $row call] ne ""
                || [dict get $row notice] ne "" || $jid in $secret || [$ms OtrOnly $jid]} { return "" }
        set ts [Int $ts]
        set serverId [dict get $row server_id]
        set originId [dict get $row origin_id]
        set from [dict get $row from_jid]
        dict set row server_status ""
        dict set row fail_reason ""
        dict set row sender_fp ""
        foreach c {edited_ts retracted mentions_me sticker attached_ts silent eph_ttl eph_expires spoiler} {
            if {![string is entier -strict [dict get $row $c]]} { dict set row $c 0 }
        }
        set stored ""
        $db transaction {
            if {[IsDeleted $db $account $jid $serverId [dict get $row own_id] $originId \
                    $from [dict get $row from_resource] [dict get $row body] $ts]} { return "" }
            # The placeholder a live copy this device could not read left,
            # found by the id's partial index (`!= ''` stated; without it
            # each row handed over walked the chat, twice).
            if {$serverId ne ""} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='message' AND unreadable IN ('not_for_us', 'crypto')
                    AND server_id != '' AND server_id=$serverId}
            }
            if {$originId ne ""} {
                $db eval {DELETE FROM chat_message WHERE account_id=$account AND chat_jid=$jid
                    AND kind='message' AND unreadable IN ('not_for_us', 'crypto')
                    AND origin_id != '' AND origin_id=$originId AND from_jid=$from}
            }
            if {[IsDuplicate $db $account $jid $row] ne ""} { return "" }
            # Counted in a run: by its stanza-id, or without one by its
            # origin-id from the same sender (absorbUnreadable's rule).
            set counted {}
            if {$serverId ne ""} {
                set counted [$db eval {SELECT rowid, timestamp, reason FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$jid AND server_id != ''
                      AND server_id=$serverId LIMIT 1}]
            }
            if {![llength $counted] && $originId ne ""} {
                set counted [$db eval {SELECT rowid, timestamp, reason FROM chat_unreadable_msg
                    WHERE account_id=$account AND chat_jid=$jid AND origin_id != ''
                      AND origin_id=$originId AND from_jid=$from LIMIT 1}]
            }
            if {[llength $counted]} {
                lassign $counted rid uts reason
                $db eval {DELETE FROM chat_unreadable_msg WHERE rowid=$rid}
                lassign [DayBounds $uts] lo hi
                set run [RunIn $db $account $jid $lo $hi]
                if {$run ne ""} { SettleRun $db $account $jid [dict get $run timestamp] $lo $hi }
            }
            set stored [BumpTs $db $account $jid $ts 1]
            dict set row timestamp $stored
            dict set row media [MediaOf [dict get $row media] [dict get $row attachments] [dict get $row body]]
            set newId [::tacky::core::storage::new_message_id $db]
            set cols $::tacky_backup::RowColumns
            set names {}
            foreach c $cols {
                set v_$c [dict get $row $c]
                lappend names "\$v_$c"
            }
            set fromDev [Int $device]
            $db eval "INSERT INTO chat_message(account_id, id, transferred_from, [join $cols {, }])
                VALUES (\$account, \$newId, \$fromDev, [join $names {, }])"
        }
        return $stored
    }

    # adoptTransferred for each of $rows (from our device $device) in one
    # transaction: the stamps, "" for a row not kept, in their order.
    method adoptAllTransferred {rows device} {
        set out {}
        $db transaction {
            set secret [::tacky_backup::SecretChats $db $account]
            foreach row $rows { lappend out [$self adoptTransferred $row $device $secret] }
        }
        return $out
    }

    # One message of TransferWhere's kind, for a device of ours that asks
    # for it by its ids (devicehistory.tcl): the row in $chatJid the archive
    # names $serverId; else (none asked, or none here by it) the row of
    # $originId from $from -- after a stanza-id that found nothing, only a
    # row that has no stanza-id itself, as our own send keeps until a
    # catch-up fills it; "" when this device has
    # no such row it may hand over. TransferWhere's rows, so a row handed
    # over to this device is handed on.
    method transferLookup {chatJid serverId originId from} {
        if {$serverId eq "" && $originId eq ""} { return "" }
        if {$chatJid in [::tacky_backup::SecretChats $db $account] || [$ms OtrOnly $chatJid]} { return "" }
        set now [tacky::clock microseconds]
        set cols $::tacky_backup::RowColumns
        # Each id by its partial index (`!= ''` stated), the oldest match
        # first as the walk down the chat found it before.
        set bys {}
        if {$serverId ne ""} { lappend bys {server_id != '' AND server_id=$serverId} }
        if {$originId ne ""} {
            lappend bys [expr {$serverId ne ""
                ? {server_id='' AND origin_id != '' AND origin_id=$originId AND from_jid=$from}
                : {origin_id != '' AND origin_id=$originId AND from_jid=$from}}]
        }
        foreach by $bys {
            set out ""
            $db eval "SELECT [join $cols {, }] FROM chat_message
                WHERE account_id=\$account AND chat_jid=\$chatJid AND $by
                  AND kind='message' AND unreadable='' AND encryption IN ('omemo', 'mls')
                  AND notice='' AND call='' AND server_status=''
                  AND NOT (encryption='omemo' AND sender_fp GLOB 'claimed:*')
                  AND (eph_expires=0 OR eph_expires > \$now OR retracted != 0)
                ORDER BY +timestamp LIMIT 1" r {
                set out [dict create]
                foreach c $cols { dict set out $c $r($c) }
            }
            if {$out ne ""} { return $out }
        }
        return ""
    }
}
namespace eval ::tacky_messagestore_handover { namespace path [list ::tacky_messagestore {*}[namespace path]] }
