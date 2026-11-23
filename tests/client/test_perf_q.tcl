# The message store's reads, kept to the rows they answer with (the
# algorithm audit of 2026-11-22; on the 1.2 line only Q09). Each test counts the SQLite
# virtual machine's instructions (the progress handler, every 100) a read
# costs beside a few rows and beside thousands: a statement that walked
# the chat or the account grew with it, one that takes its index does not.
# The answers are checked beside the counts.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::testhelpers

set q_common {
    -setup {
        tacky_store create q_store
        tacky_messagestore create store -store q_store \
            -account [q_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        q_store destroy
    }
}

proc q_msg {args} {
    dict merge {timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""} $args
}

# $n plain rows of $chat from $t0 on, a second apart, stored in one batch.
proc q_fill {chat n {t0 1000000000} args} {
    set batch {}
    for {set i 0} {$i < $n} {incr i} {
        lappend batch [q_msg chat_jid $chat timestamp [expr {$t0 + $i * 1000000}] \
            server_id $chat-s$i origin_id $chat-o$i body "filler $i" {*}$args]
    }
    if {[llength $batch]} { store store $batch }
}

# The progress handler's calls while $script runs on $db.
proc q_ops {db script} {
    set ::q_ops 0
    $db progress 100 {incr ::q_ops; expr 0}
    try {
        uplevel 1 $script
    } finally {
        $db progress 0 {}
    }
    return $::q_ops
}
proc q_db {} { set [store info vars db] }

# "flat" when the read cost about the same beside many rows as beside few.
proc q_flat {small big} {
    expr {$big <= 2 * $small + 10 ? "flat" : "grows $small -> $big"}
}

# Q09: loose captions (a media row stored after its caption)

test perf-q09-loose-captions-read-the-attach-to-index-not-the-chat \
    {looseCaptions costs the same in a chat of 3,000 rows as in one of 30, and answers the caption} \
    {*}$q_common -body {
        set sizes {}
        set got {}
        foreach n {30 3000} {
            set chat c$n@example.com
            q_fill $chat $n 1000000000
            store store [list [q_msg chat_jid $chat timestamp 9000000000 server_id $chat-cap \
                origin_id $chat-cap-o body "the caption" attach_to $chat-media]]
            lappend sizes [q_ops [q_db] {
                set got [lmap r [store looseCaptions $chat [list $chat-media $chat-none]] { dict get $r body }]
            }]
        }
        list [q_flat {*}$sizes] $got
    } -result {flat {{the caption}}}

cleanupTests
