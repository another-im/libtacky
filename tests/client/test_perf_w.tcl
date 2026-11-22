package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# The store's sweeps and writes that read more than their rows (the
# performance audit of 2026-11-22, W01-W12). Each test sets the same work
# beside few and beside many unrelated rows and counts what the store does
# for it -- the VM's instructions (a progress callback every 100), the
# statements, or the calls -- rather than the clock, and checks the answer
# is still the one it was.

set pw_common {
    -setup {
        tacky_store create pw_store
        tacky_messagestore create store -store pw_store \
            -account [pw_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        pw_store destroy
    }
}

proc pw_db {} { pw_store db }
proc pw_acc {} { pw_store account_id juliet@example.com }

# $n rows in $chat from stamp $ts0 a millisecond apart, columns as a plain
# 1:1 message of the contact's with its own ids, $cols over them (a value
# may name the row's index as %i).
proc pw_fill {chat n {cols {}} {ts0 1000000}} {
    set db [pw_db]
    set a [pw_acc]
    $db transaction {
        for {set i 0} {$i < $n} {incr i} {
            set ts [expr {$ts0 + $i * 1000}]
            set row [dict create from_jid $chat server_id $chat-s$i origin_id $chat-o$i \
                raw_xml "<message id='$chat-o$i'><body>b$i</body></message>" body b$i \
                id $chat-$ts0-$i]
            dict for {k v} $cols { dict set row $k [string map [list %i $i] $v] }
            set names {}
            set vals {}
            dict for {k v} $row {
                set v_$k $v
                lappend names $k
                lappend vals "\$v_$k"
            }
            $db eval "INSERT INTO chat_message(account_id, chat_jid, timestamp, [join $names {, }])
                VALUES (\$a, \$chat, \$ts, [join $vals {, }])"
        }
    }
}

# The VM instructions (in hundreds) $script makes on $db.
proc pw_ops {db script} {
    set ::pw_n 0
    $db progress 100 {incr ::pw_n; expr 0}
    try {
        uplevel 1 $script
    } finally {
        $db progress 0 {}
    }
    return $::pw_n
}

# "flat" when $script costs about the same beside the two sizes of
# unrelated rows $fill makes ($fill run with n set, then $script), else
# the two counts.
proc pw_flat {fill script {sizes {30 3000}}} {
    set out {}
    foreach n $sizes {
        uplevel 1 [list set n $n]
        uplevel 1 $fill
        lappend out [uplevel 1 [list pw_ops [pw_db] $script]]
    }
    lassign $out small big
    expr {$big <= $small + 10 ? "flat" : "$small $big"}
}

# An older store: a file made now, $sql run on it (what an older build left),
# then opened again (Migrate). Answers $query's value on the reopened file.
proc pw_reopened {sql query} {
    set path [file join [::tcltest::temporaryDirectory] pw-migrate-[pid].db]
    file delete -force $path $path-wal $path-shm
    try {
        tacky_store create pw_file -path $path
        pw_file account_id juliet@example.com
        [pw_file db] eval $sql
        pw_file destroy
        tacky_store create pw_file -path $path
        set out [[pw_file db] onecolumn $query]
        pw_file destroy
        return $out
    } finally {
        file delete -force $path $path-wal $path-shm
    }
}

# W05 CapOrphanReactions

test perf-w-an-orphan-reaction-under-the-caps-reads-no-chat \
    {a reaction to a message not stored costs the same in a chat of 3,000 rows as in one of 30 while the caps are not reached} \
    {*}$pw_common -body {
        set i 0
        set cost [pw_flat {pw_fill bob@example.com $n {} [expr {$n * 100000}]} {
            incr i
            store applyReaction bob@example.com nosuch$i carol@example.com carol 0 👍 [expr {1000 + $i}]
        }]
        list $cost [[pw_db] onecolumn {SELECT COUNT(*) FROM message_reaction}]
    } -result {flat 2}

test perf-w-the-orphan-caps-still-hold \
    {past a reactor's cap of orphans the oldest goes; a reaction whose target is stored is no orphan and stays} \
    {*}$pw_common -body {
        pw_fill bob@example.com 3
        store applyReaction bob@example.com bob@example.com-s1 carol@example.com carol 0 ❤️ 1
        for {set i 0} {$i < 102} {incr i} {
            store applyReaction bob@example.com nosuch$i carol@example.com carol 0 👍 [expr {1000 + $i}]
        }
        set db [pw_db]
        list [$db onecolumn {SELECT COUNT(*) FROM message_reaction}] \
            [$db onecolumn {SELECT COUNT(*) FROM message_reaction WHERE target_id='bob@example.com-s1'}] \
            [$db onecolumn {SELECT COUNT(*) FROM message_reaction WHERE target_id IN ('nosuch0', 'nosuch1')}]
    } -result {101 1 0}

# W09 the settle's hole sweep

test perf-w-the-settles-hole-sweep-is-one-statement \
    {hole removeAboveArchived removes the holes above the stamp of every 1:1 chat with an archived row, and only those, at the same cost beside 3,000 rows as beside 30} \
    {*}$pw_common -body {
        set db [pw_db]
        set a [pw_acc]
        # archived: a row with a stanza-id; counted: an unreadable one the
        # archive gave; local: our send the server never named; a room.
        pw_fill archived@example.com 1 {} 10
        pw_fill local@example.com 1 {server_id ""} 10
        $db eval {INSERT INTO chat_unreadable_msg(account_id, chat_jid, timestamp, server_id, origin_id, from_jid, reason)
            VALUES ($a, 'counted@example.com', 10, 'u1', '', 'counted@example.com', 'crypto')}
        pw_fill room@muc.example.com?join 1 {} 10
        foreach chat {archived@example.com counted@example.com local@example.com room@muc.example.com?join} {
            foreach ts {50 500} {
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, kind) VALUES ($a, $chat, $ts, 'hole')}
            }
        }
        set cost [pw_flat {pw_fill archived@example.com $n {} [expr {$n * 100000}]} {
            store hole removeAboveArchived 100
        }]
        list $cost [$db eval {SELECT chat_jid, timestamp FROM chat_message WHERE kind='hole'
            ORDER BY chat_jid, timestamp}]
    } -result {flat {archived@example.com 50 counted@example.com 50 local@example.com 50 local@example.com 500 room@muc.example.com?join 50 room@muc.example.com?join 500}}

# W07 one chat's sealed rows, one chat cleared

test perf-w-one-chats-sealed-rows-are-read-by-the-chat \
    {sealedRows of one chat (each room's settle) costs the same beside 3,000 sealed rows of other chats as beside 30} \
    {*}$pw_common -body {
        pw_fill room@muc.example.com?join 2 {unreadable sealed from_jid room@muc.example.com/n} 5
        set got x
        set cost [pw_flat {pw_fill other$n@example.com $n {unreadable sealed}} {
            set got [lmap r [store sealedRows room@muc.example.com?join] { dict get $r timestamp }]
        }]
        list $cost $got [llength [store sealedRows]]
    } -result {flat {5 1005} 3032}

test perf-w-clearing-a-chat-reads-the-chat \
    {clearChat of one chat costs the same beside 3,000 rows of another chat as beside 30, and leaves that chat's rows} \
    {*}$pw_common -body {
        set i 0
        set cost [pw_flat {
            pw_fill other@example.com $n {} [expr {$n * 100000}]
            pw_fill bob$n@example.com 3
        } { store clearChat bob$n@example.com }]
        list $cost [store count other@example.com message] [store count bob3000@example.com message]
    } -result {flat 3030 0}

proc pw_no_history {args} {
    if {[lindex $args 0] eq "cget"} { return ::pw_no_history_owner }
    return
}
proc pw_no_history_owner {args} { return 0 }

test perf-w-deleting-a-chat-reads-the-chat \
    {with preserve_history off, clearChat deletes one chat at the same cost beside 3,000 rows of another chat as beside 30, and every chat with ""} \
    -setup {
        tacky_store create pw_store
        tacky_messagestore create store -store pw_store \
            -account [pw_store account_id juliet@example.com] -client pw_no_history
    } -cleanup {
        store destroy
        pw_store destroy
    } -body {
        set cost [pw_flat {
            pw_fill other@example.com $n {} [expr {$n * 100000}]
            pw_fill bob$n@example.com 3
        } { store clearChat bob$n@example.com }]
        set kept [store count other@example.com message]
        list $cost $kept [store clearChat] [store count other@example.com message]
    } -result {flat 3030 3030 0}

cleanupTests
