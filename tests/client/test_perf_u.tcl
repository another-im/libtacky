# What a big store costs at the first unlock and per archive page (the
# findings of 2026-11-23 on a 10 GB store: the client's start and the
# steady rounds after it), counted rather than timed (ROBOTS.md): the
# plans SQLite takes, the virtual machine's instructions a read costs
# beside a few rows and beside thousands, the scans a pass makes. Each test
# asserts the answer too.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::testhelpers

set u_common {
    -setup {
        tacky_store create u_store
        tacky_messagestore create store -store u_store \
            -account [u_store account_id juliet@example.com]
    }
    -cleanup {
        store destroy
        u_store destroy
    }
}

proc u_msg {args} {
    dict merge {timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""} $args
}

# $n plain rows of $chat from $t0 on, a second apart, stored in one batch.
proc u_fill {chat n {t0 1000000000} args} {
    set batch {}
    for {set i 0} {$i < $n} {incr i} {
        lappend batch [u_msg chat_jid $chat timestamp [expr {$t0 + $i * 1000000}] \
            server_id $chat-s$i origin_id $chat-o$i body "filler $i" {*}$args]
    }
    if {[llength $batch]} { store store $batch }
}

proc u_db {} { set [store info vars db] }

# The progress handler's calls (every 100 instructions) while $script runs.
proc u_ops {db script} {
    set ::u_ops 0
    $db progress 100 {incr ::u_ops; expr 0}
    try {
        uplevel 1 $script
    } finally {
        $db progress 0 {}
    }
    return $::u_ops
}

# "flat" when the read cost about the same beside many rows as beside few.
proc u_flat {small big} {
    expr {$big <= 2 * $small + 10 ? "flat" : "grows $small -> $big"}
}

# The query plans (EXPLAIN QUERY PLAN's detail column, joined by " | ") of
# the statements $script runs on $db that read chat_message, in order.
proc u_plans {db script} {
    set ::u_sql {}
    $db trace {apply {{sql} { lappend ::u_sql $sql }}}
    try {
        uplevel 1 $script
    } finally {
        $db trace {}
    }
    set out {}
    foreach sql $::u_sql {
        if {![regexp {FROM chat_message\M} $sql]} continue
        set plan {}
        $db eval "EXPLAIN QUERY PLAN $sql" r { lappend plan $r(detail) }
        lappend out [join $plan " | "]
    }
    return $out
}

# U01: looseCaptions

proc u01_rows {chat} {
    list \
        [u_msg chat_jid $chat timestamp 9000000100 server_id $chat-c1 body early attach_to media-1] \
        [u_msg chat_jid $chat timestamp 9000000200 server_id $chat-c2 body folded attach_to media-1 \
            attached_ts 9000000000] \
        [u_msg chat_jid $chat timestamp 9000000300 server_id $chat-c3 body late attach_to media-1] \
        [u_msg chat_jid $chat timestamp 9000000400 server_id $chat-c4 body other attach_to media-2]
}

test perf-u01-loose-captions-take-the-attach-to-index \
    {looseCaptions looks each id up by chat_message_attach_to, not by walking the chat's key} \
    {*}$u_common -body {
        u_fill room@example.com 50
        store store [u01_rows room@example.com]
        set plans [u_plans [u_db] { store looseCaptions room@example.com {media-1} }]
        list [llength $plans] [string match *chat_message_attach_to* [lindex $plans 0]]
    } -result {1 1}

test perf-u01-loose-captions-cost-the-same-beside-a-big-chat \
    {the captions waiting for a media row cost the same beside 3,000 rows of the chat as beside 30, oldest first, folded ones and others' left out} \
    {*}$u_common -body {
        set sizes {}
        foreach n {30 3000} {
            set chat c$n@example.com
            u_fill $chat $n
            store store [u01_rows $chat]
            set got {}
            lappend sizes [u_ops [u_db] { set got [store looseCaptions $chat {media-1 "" media-1}] }]
        }
        list [lmap r $got { dict get $r body }] [u_flat {*}$sizes]
    } -result {{early late} flat}

# U02: TidyInvites

set u02_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# An rc9 store's relayed invite of $room, filed in $chat with the password
# in its stanza and body (test_muc.tcl muc_rc9_invite_row).
proc u02_invite_row {room chat ts} {
    set body "alice@example.com/phone invites you to the room $room, the password is 'roompass'"
    dict create timestamp $ts chat_jid $chat from_jid $room \
        body $body server_id s-$chat-$ts own_id "" \
        raw_xml "<message xmlns='jabber:client' from='$room' to='user@test.example.com'><x xmlns='http://jabber.org/protocol/muc#user'><invite from='alice@example.com/phone'><reason>come join</reason></invite><password>roompass</password></x><x xmlns='jabber:x:conference' jid='$room'/><body>$body</body></message>" \
        invite [list kind room room $room inviter alice@example.com reason {come join} \
            password roompass decline_to alice@example.com]
}

test perf-u02-the-invite-tidy-reads-the-invites-once \
    {the start's invite tidy reads the account's invite rows once, however many rooms were taken for contacts, and still redacts every row and removes each such chat} \
    {*}$u02_common -body {
        set rooms {r1@muc.example.com r2@muc.example.com r3@muc.example.com}
        set ts 1000000
        foreach room $rooms {
            # One chat per store call: a batch is the first row's chat's.
            c message messagestore store [list [u02_invite_row $room $room [incr ts]]]
            c message messagestore store [list [u02_invite_row $room $room?join [incr ts]]]
        }
        [c store] commit [list [::tacky::core::storage::op_module_delete \
            [c account_id] message invites_tidied]]
        set ::u02_reads 0
        set cmd ::tacky_messagestore::Snit_methodinviteRows
        set cb {apply {{args} { incr ::u02_reads }}}
        trace add execution $cmd enter $cb
        try {
            c message TidyInvites
        } finally {
            trace remove execution $cmd enter $cb
        }
        set db [[c store] db]
        list $::u02_reads \
            [$db onecolumn {SELECT count(*) FROM chat_message WHERE chat_jid NOT LIKE '%?join'}] \
            [$db onecolumn {SELECT count(*) FROM chat_message WHERE chat_jid LIKE '%?join'
                AND raw_xml LIKE '%roompass%'}] \
            [$db onecolumn {SELECT count(*) FROM chat_message WHERE chat_jid LIKE '%?join'
                AND raw_xml LIKE '%<password>[hidden]</password>%'}]
    } -result {1 0 0 3}

# U03: ownIdChats, pendingChatsOf

# Our sends under own id `dup` in three chats: pending, acked at 5000 s,
# acked at 1000 s (before the bounce's floor).
proc u03_sends {} {
    foreach {chat ts status} {
        a@example.com 5000000000 pending
        b@example.com 5000000000 ""
        c@example.com 1000000 ""
    } {
        store store [list [u_msg chat_jid $chat timestamp $ts from_jid juliet@example.com \
            own_id dup server_status $status]]
    }
}

test perf-u03-own-id-chats-take-the-pending-index \
    {the chats a bounce or a refusal may fail are looked up by chat_message_pending, not by the account's key} \
    {*}$u_common -body {
        u03_sends
        lmap p [u_plans [u_db] {
            store ownIdChats dup 4000000000
            store pendingChatsOf dup
        }] { string match {*USING INDEX chat_message_pending *} $p }
    } -result {1 1}

test perf-u03-own-id-chats-cost-the-same-beside-a-big-account \
    {the chats holding a send under an own id cost the same beside 3,000 rows of other chats as beside 30} \
    {*}$u_common -body {
        u03_sends
        set sizes {}
        foreach n {30 3000} {
            u_fill o$n@example.com $n 2000000000
            set got {}
            lappend sizes [u_ops [u_db] {
                set got [list [store ownIdChats dup 4000000000] [store pendingChatsOf dup]]
            }]
        }
        list {*}$got [u_flat {*}$sizes]
    } -result {{a@example.com b@example.com} a@example.com flat}

# U04: newestOwnTs

test perf-u04-a-chat-with-nothing-of-ours-is-not-walked \
    {the newest message of ours in a chat holding none costs the same beside 3,000 rows as beside 30; one that holds some is still found} \
    {*}$u_common -body {
        set sizes {}
        foreach n {30 3000} {
            set chat r$n@example.com
            u_fill $chat $n
            lappend sizes [u_ops [u_db] { set none [store newestOwnTs $chat] }]
        }
        set mine m@example.com
        store store [list \
            [u_msg chat_jid $mine timestamp 1000000 own_id w1 from_jid juliet@example.com] \
            [u_msg chat_jid $mine timestamp 2000000 own_id w2 from_jid juliet@example.com]]
        u_fill $mine 20 3000000
        list $none [store newestOwnTs $mine] [u_flat {*}$sizes]
    } -result {{} 2000000 flat}

cleanupTests
