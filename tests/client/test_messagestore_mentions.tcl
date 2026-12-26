# The per-chat and all-chats counts of unread messages that named us
# (messagestore unreadTally / unreadTallies), over an ephemeral store as a
# client's would be.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

set ms_common {
    -setup {
        tacky_store create ms_store
        tacky_messagestore create store -store ms_store \
            -account [ms_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        ms_store destroy
    }
}

proc ms_msg {args} {
    dict merge {
        timestamp 1000000 chat_jid room@muc.example.com?join
        from_jid room@muc.example.com/romeo body hello
        server_id "" own_id "" raw_xml ""
    } $args
}

test messagestore-mention-count-counts-unread-mentions {a tally's mentions are the chat's unread messages that named us, not every unread one} \
    {*}$ms_common -body {
        store store [list [ms_msg timestamp 100 body "juliet, look" mentions_me 1] \
                          [ms_msg timestamp 200 body "no one"] \
                          [ms_msg timestamp 300 body "juliet?" mentions_me 1]]
        list [dict get [store unreadTally room@muc.example.com?join] mentions] \
            [store unreadCount room@muc.example.com?join]
    } -result {2 3}

test messagestore-mention-count-past-the-watermark {a mention behind the read watermark no longer counts} \
    {*}$ms_common -body {
        store store [list [ms_msg timestamp 100 body "juliet, one" mentions_me 1] \
                          [ms_msg timestamp 300 body "juliet, two" mentions_me 1]]
        store markOwnRead room@muc.example.com?join 100
        dict get [store unreadTally room@muc.example.com?join] mentions
    } -result 1

test messagestore-mention-count-of-a-quiet-chat {a chat with no messages has no mentions} \
    {*}$ms_common -body {
        dict get [store unreadTally nobody@example.com] mentions
    } -result 0

test messagestore-mention-counts-lists-only-chats-with-mentions {the tallies of all chats give each its mentions, none to a chat nobody named us in} \
    {*}$ms_common -body {
        store store [list [ms_msg timestamp 100 body "juliet, one" mentions_me 1] \
                          [ms_msg timestamp 200 body "juliet, two" mentions_me 1]]
        store store [list [ms_msg timestamp 100 chat_jid other@muc.example.com?join \
                               from_jid other@muc.example.com/tybalt mentions_me 1]]
        store store [list [ms_msg timestamp 100 chat_jid alice@example.com \
                               from_jid alice@example.com/phone body plain]]
        set out {}
        dict for {chat tally} [store unreadTallies] { dict set out $chat [dict get $tally mentions] }
        lsort -stride 2 $out
    } -result {alice@example.com 0 other@muc.example.com?join 1 room@muc.example.com?join 2}

test messagestore-mention-counts-empty-store {with nothing stored there are no tallies} \
    {*}$ms_common -body {
        dict size [store unreadTallies]
    } -result 0

# unreadTallies walks the chats and counts each from its read mark on: the
# same tallies as unreadTally chat by chat, over chats read in part, wholly,
# never, and with only our own messages, a hole, a notice and an unreadable
# row besides; a chat with nothing unread is absent, and the chats come in
# chat_jid order as the GROUP BY over the whole index gave them.
test messagestore-unread-tallies-match-each-chat {unreadTallies answers as unreadTally does chat by chat, and names only chats with something unread} \
    {*}$ms_common -body {
        set chats {room@muc.example.com?join alice@example.com bob@example.com carol@example.com dave@example.com}
        store store [list [ms_msg timestamp 100 body "juliet, look" mentions_me 1] \
                          [ms_msg timestamp 200 body "no one"] \
                          [ms_msg timestamp 300 body "juliet?" mentions_me 1] \
                          [ms_msg timestamp 400 body "" unreadable crypto] \
                          [ms_msg timestamp 500 body "a notice" notice {type service text x}]]
        store markOwnRead room@muc.example.com?join 100
        store store [list [ms_msg chat_jid alice@example.com from_jid alice@example.com/phone timestamp 100 body a] \
                          [ms_msg chat_jid alice@example.com from_jid alice@example.com/phone timestamp 200 body b]]
        store store [list [ms_msg chat_jid bob@example.com from_jid bob@example.com/phone timestamp 100 body c]]
        store markOwnRead bob@example.com 100
        store store [list [ms_msg chat_jid carol@example.com from_jid juliet@example.com/res timestamp 100 body mine own_id o1]]
        set each {}
        foreach c [lsort $chats] {
            set t [store unreadTally $c]
            if {[dict get $t unread] > 0} { lappend each $c $t }
        }
        set all [store unreadTallies]
        list [expr {$all eq $each}] $all
    } -result {1 {alice@example.com {unread 2 mentions 0 again 0} room@muc.example.com?join {unread 2 mentions 1 again 0}}}

# The statements that name their index (INDEXED BY) on a store that lacks it
# (an outside tool rebuilt it; every open makes them): the planner's choice
# and the same answers, not an error that broke the whole chat list (audit
# 2026-10-30 A1 L5).
test messagestore-hinted-statements-without-their-index {unreadTallies, lastUnreadable and lastUnreadables answer the same with chat_message_unread and chat_message_unreadable dropped} \
    {*}$ms_common -body {
        store store [list [ms_msg timestamp 100 body "juliet, look" mentions_me 1] \
                          [ms_msg timestamp 200 body "no one"] \
                          [ms_msg timestamp 300 body "" unreadable crypto]]
        set with [list [store unreadTallies] [store lastUnreadable room@muc.example.com?join] \
            [store lastUnreadables]]
        [ms_store db] eval {DROP INDEX chat_message_unread; DROP INDEX chat_message_unreadable;
            DROP INDEX chat_message_unread_again}
        set without [list [store unreadTallies] [store lastUnreadable room@muc.example.com?join] \
            [store lastUnreadables]]
        list [expr {$with eq $without}] $without
    } -result {1 {{room@muc.example.com?join {unread 2 mentions 1 again 0}} 300 {room@muc.example.com?join 300}}}

# With its index there, a hinted statement runs once: Hinted handed a success
# back with catch's own -level 0, which does not leave the proc, so every
# chat list query ran a second time without its hint and logged that the
# index was missing.
test messagestore-hinted-statements-run-once-with-their-index {unreadTallies, lastUnreadable and lastUnreadables each run their statement once when the indexes exist} \
    {*}$ms_common -body {
        store store [list [ms_msg timestamp 100 body "juliet, look" mentions_me 1] \
                          [ms_msg timestamp 300 body "" unreadable crypto]]
        set ::hinted_sql {}
        [ms_store db] trace {lappend ::hinted_sql}
        set got [list [store unreadTallies] [store lastUnreadable room@muc.example.com?join] \
            [store lastUnreadables]]
        [ms_store db] trace {}
        set tallies 0; set unreadable 0
        foreach sql $::hinted_sql {
            # unreadTallies' own statement; the rows unread again are
            # counted by another (unreadAgainCounts).
            if {[string match *chat_own_read* $sql] && [string match *mentions_me* $sql]} { incr tallies }
            if {[string match "*MAX(timestamp)*unreadable != ''*" $sql]} { incr unreadable }
        }
        list $tallies $unreadable $got
    } -result {1 2 {{room@muc.example.com?join {unread 1 mentions 1 again 0}} 300 {room@muc.example.com?join 300}}}
