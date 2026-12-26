package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::testhelpers::mock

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

# A yes or no of a chat stops at the first row that answers it.

test perf-w-a-yes-or-no-stops-at-the-first-row \
    {whether a chat holds an archived row, one of ours, or more than invitations costs the same for a chat of 3,000 such rows as for one of 30} \
    {*}$pw_common -body {
        set chats {}
        foreach n {30 3000} {
            pw_fill room$n@muc.example.com $n {own_id own%i}
            lappend chats room$n@muc.example.com
        }
        set out {}
        foreach ask {{hasArchived CHAT} {ownBetween CHAT 0 9000000000} {onlySelfInvites CHAT}
                {onlyDeclinedInvites CHAT}} {
            set cost [lmap c $chats { pw_ops [pw_db] { set got [store {*}[string map [list CHAT $c] $ask]] } }]
            lappend out [lindex $ask 0] [list $got \
                [expr {[lindex $cost 1] <= [lindex $cost 0] + 10 ? "flat" : $cost}]]
        }
        set out
    } -result {hasArchived {1 flat} ownBetween {1 flat} onlySelfInvites {0 flat} onlyDeclinedInvites {0 flat}}

test perf-w-a-room-marker-for-an-id-not-held-reads-no-room \
    {the message with no stanza-id a room's marker names is looked up by its ids: the same cost in a room of 3,000 rows as of 30, the oldest of those that carry the id, never one the room gave a stanza-id} \
    {*}$pw_common -body {
        set room room@muc.example.com?join
        set cost [pw_flat {pw_fill $room $n {} [expr {$n * 10000000}]} {
            store unstampedIdTs $room nosuch
        }]
        pw_fill $room 1 {server_id {} origin_id x1 wire_id w1} 900
        pw_fill $room 1 {server_id {} origin_id x2 wire_id x1} 800
        pw_fill $room 1 {server_id named origin_id x1} 700
        list $cost [store unstampedIdTs $room x1] [store unstampedIdTs $room w1] \
            [store unstampedIdTs $room x2] [store unstampedIdTs $room nosuch]
    } -result {flat 800 900 800 {}}

test perf-w-a-chat-s-invites-to-itself-are-read-off-the-invites \
    {selfInviteRowsOf costs the same in a chat with 3,000 rows more as with 30; its rows are the chat's invites to its own JID, oldest first, not one to another room, nor another chat's to it} \
    {*}$pw_common -body {
        set r r1@muc.example.com
        set inv [list kind room room $r]
        pw_fill $r 2 [list invite $inv invite_room $r body second%i] 5000000
        pw_fill $r 1 [list invite $inv invite_room $r body first] 100
        pw_fill $r 1 {invite {kind room room r2@muc.example.com} invite_room r2@muc.example.com} 200
        pw_fill bob@example.com 1 [list invite $inv invite_room $r] 300
        set got x
        list [pw_flat {pw_fill $r $n {} [expr {$n * 10000000}]} { set got [store selfInviteRowsOf $r] }] \
            [lmap row $got { dict get $row body }]
    } -result {flat {first second0 second1}}

test perf-w-the-newest-invite-is-read-off-the-invites \
    {the newest call invite of a chat is found among the account's invites: the same cost in a chat of 3,000 messages as of 30; of another kind, or in another chat, it is none} \
    {*}$pw_common -body {
        set bob bob@example.com
        set call {kind call room c1@muc.example.com}
        pw_fill $bob 2 [list invite $call invite_room c1@muc.example.com invite_id i%i] 100
        pw_fill $bob 1 {invite {kind room room r1@muc.example.com} invite_room r1@muc.example.com} 50000
        pw_fill eve@example.com 1 [list invite $call invite_room c1@muc.example.com] 90000
        set got x
        list [pw_flat {pw_fill $bob $n {} [expr {$n * 10000000}]} { set got [store newestInvite $bob call] }] $got \
            [store newestInvite $bob room] [store newestInvite $bob other] [store newestInvite none@example.com call]
    } -result {flat {1100 c1@muc.example.com} {50000 r1@muc.example.com} {} {}}

test perf-w-whether-we-wrote-encrypted-reads-our-rows \
    {whether a message of ours went out encrypted in a room is read off our own rows: the same cost in a room of 3,000 rows as of 30; one that waits, one of another encryption and another's do not count} \
    {*}$pw_common -body {
        set room room@muc.example.com?join
        pw_fill $room 1 {own_id w1 encryption omemo server_status pending} 100
        pw_fill $room 1 {own_id w2 encryption matrix} 200
        pw_fill $room 1 {encryption omemo} 300
        set out [list [pw_flat {pw_fill $room $n {} [expr {$n * 10000000}]} {
            set got [store wasEncrypted $room omemo 1]
        }] $got]
        lappend out [store wasEncrypted $room "" 1] [store wasEncrypted $room omemo] [store wasEncrypted $room otr]
        pw_fill $room 1 {own_id w3 encryption omemo} 400
        lappend out [store wasEncrypted $room omemo 1]
    } -result {flat 0 1 1 0 1}

# W01 settleRuns

test perf-w-settle-runs-reads-the-runs-not-the-account \
    {settleRuns at <Ready> finds the runs by the unreadable rows' index and rewrites none already in place: the same cost beside 3,000 rows as beside 30, and nothing written} \
    {*}$pw_common -body {
        store absorbUnreadable bob@example.com \
            [dict create timestamp 1000000 server_id s1 origin_id o1 from_jid bob@example.com] not_for_us
        store settleRuns
        set db [pw_db]
        set moved x
        set cost [pw_flat {pw_fill other$n@example.com $n} { set moved [store settleRuns] }]
        set before [$db total_changes]
        store settleRuns
        list $cost $moved [expr {[$db total_changes] - $before}] \
            [dict get [store runOf bob@example.com 1000000] run not_for_us]
    } -result {flat {} 0 1}

test perf-w-settle-runs-still-moves-a-stale-run \
    {a run left at an old stamp is still moved back and its chat named} \
    {*}$pw_common -body {
        foreach ts {1000000 2000000} {
            store absorbUnreadable bob@example.com \
                [dict create timestamp $ts server_id s$ts origin_id o$ts from_jid bob@example.com] not_for_us
        }
        set db [pw_db]
        set a [pw_acc]
        $db eval {UPDATE chat_message SET timestamp=9000000 WHERE account_id=$a AND unreadable='run'}
        list [store settleRuns] [dict get [store runOf bob@example.com 1000000] timestamp] [store settleRuns]
    } -result {bob@example.com 2000000 {}}

# W02 unreadableList

test perf-w-unreadable-list-reads-the-placeholders-not-the-account \
    {unreadableList (each history relay pump) pages the placeholders off their index: the same cost beside 3,000 rows as beside 30, the same answer, newest first} \
    {*}$pw_common -body {
        pw_fill bob@example.com 3 {unreadable not_for_us encryption omemo} 5000000
        set got x
        set cost [pw_flat {pw_fill other$n@example.com $n} { set got [store unreadableList 10] }]
        list $cost $got
    } -result {flat {{bob@example.com bob@example.com-s2 bob@example.com-o2 bob@example.com {} {}} {bob@example.com bob@example.com-s1 bob@example.com-o1 bob@example.com {} {}} {bob@example.com bob@example.com-s0 bob@example.com-o0 bob@example.com {} {}}}}

# W03 TidyRoomChats' candidates

proc pw_tidy_rows {} {
    # A room's invites to itself in a plain chat of its JID.
    pw_fill room@muc.example.com 2 {invite {kind room} invite_room room@muc.example.com} 100
    # A room's captcha filed as a contact's message.
    pw_fill cap@muc.example.com 1 {raw_xml "<message><captcha xmlns='urn:xmpp:captcha'/></message>"} 100
    # A plain chat beside its room's chat, and one with holes alone.
    pw_fill hall@muc.example.com 1 {} 100
    pw_fill hall@muc.example.com?join 1 {from_jid hall@muc.example.com/nick} 100
    pw_fill gone@muc.example.com 1 {kind hole id {}} 100
    pw_fill gone@muc.example.com?join 1 {from_jid gone@muc.example.com/nick} 100
}

test perf-w-tidy-candidates-read-their-rows-not-the-account \
    {selfInviteChats, selfChallengeChats and plainChatsOfRooms (once a client run) cost the same beside 3,000 incoming rows as beside 30, and name the same chats} \
    {*}$pw_common -body {
        pw_tidy_rows
        set got x
        set cost [pw_flat {pw_fill bob@example.com $n {} [expr {$n * 100000}]} {
            set got [list [store selfInviteChats] [store selfChallengeChats] [store plainChatsOfRooms]]
        }]
        list $cost $got
    } -result {flat {room@muc.example.com cap@muc.example.com hall@muc.example.com}}

test perf-w-the-challenge-index-holds-the-challenges-alone \
    {chat_message_self_challenge holds a room's captcha filed as a contact's message, not the contact's own words nor our sends} \
    {*}$pw_common -body {
        pw_tidy_rows
        pw_fill bob@example.com 50
        pw_fill bob@example.com 1 {own_id w1 raw_xml "<message><captcha xmlns='urn:xmpp:captcha'/></message>"} 9000000
        [pw_db] eval {SELECT COUNT(*) FROM chat_message INDEXED BY chat_message_self_challenge
            WHERE account_id=1 AND kind = 'message' AND own_id = '' AND from_jid = chat_jid
              AND instr(raw_xml, 'urn:xmpp:captcha') > 0}
    } -result 1

test perf-w-an-older-store-gets-the-challenge-index \
    {a store from before chat_message_self_challenge gets it at its next open} -body {
        pw_reopened {DROP INDEX chat_message_self_challenge} \
            {SELECT COUNT(*) FROM sqlite_master WHERE name = 'chat_message_self_challenge'}
    } -result 1

# W04 adoptTransferred, transferLookup

proc pw_handed {ts sid oid} {
    dict merge [::tacky_backup::EmptyRow] [dict create chat_jid bob@example.com timestamp $ts \
        from_jid bob@example.com body handed server_id $sid origin_id $oid encryption omemo kind message]
}

test perf-w-adopt-transferred-finds-placeholders-by-their-ids \
    {a row handed over looks for its placeholder by the id indexes: the same cost in a chat of 3,000 rows as in one of 30, and the placeholder still goes} \
    {*}$pw_common -body {
        set i 0
        set got {}
        set cost [pw_flat {pw_fill bob@example.com $n {encryption omemo} [expr {$n * 100000}]} {
            incr i
            pw_fill bob@example.com 1 [list unreadable crypto encryption omemo server_id ph$i origin_id pho$i] \
                [expr {500000000 + $i}]
            lappend got [expr {[store adoptTransferred [pw_handed [expr {600000000 + $i}] ph$i pho$i] 7] ne ""}]
        }]
        list $cost $got [[pw_db] onecolumn {SELECT COUNT(*) FROM chat_message WHERE unreadable='crypto'}]
    } -result {flat {1 1} 0}

test perf-w-transfer-lookup-asks-by-the-id-indexes \
    {transferLookup costs the same for an id the chat lacks in a chat of 3,000 rows as in one of 30, and still finds the oldest row of an id} \
    {*}$pw_common -body {
        set cost [pw_flat {pw_fill bob@example.com $n {encryption omemo} [expr {$n * 100000}]} {
            store transferLookup bob@example.com nosuch nosuchorigin bob@example.com
        }]
        pw_fill bob@example.com 1 {encryption omemo server_id "" origin_id dup body second} 900000000
        pw_fill bob@example.com 1 {encryption omemo server_id "" origin_id dup body first} 800000000
        list $cost [dict get [store transferLookup bob@example.com "" dup bob@example.com] body] \
            [dict get [store transferLookup bob@example.com bob@example.com-s1 "" ""] body]
    } -result {flat first b1}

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

test perf-w-an-orphan-reaction-over-the-chats-cap-probes-the-id-indexes \
    {with more reactions in the chat than its cap (lowered to 5, as messagestore-orphan-reactions-are-capped does), each orphan filed looks every reaction's target up by the id indexes: the same cost beside 3,000 rows as beside 30, and the cap still holds} \
    {*}$pw_common -body {
        set saved $::tacky_messagestore::MaxOrphanReactions
        set ::tacky_messagestore::MaxOrphanReactions 5
        try {
            # Ten reactions on stored rows: over the cap, none an orphan.
            pw_fill bob@example.com 10
            for {set i 0} {$i < 10} {incr i} {
                store applyReaction bob@example.com bob@example.com-s$i r$i@example.com r$i 0 ❤️ [expr {10 + $i}]
            }
            set k 0
            set cost [pw_flat {pw_fill bob@example.com $n {server_id f$n-s%i origin_id f$n-o%i} [expr {$n * 100000}]} {
                incr k
                store applyReaction bob@example.com nosuch$k carol@example.com carol 0 👍 [expr {1000 + $k}]
            }]
            # Past the cap: the oldest orphans go, the stored rows' stay.
            for {set j 0} {$j < 6} {incr j} {
                incr k
                store applyReaction bob@example.com nosuch$k carol@example.com carol 0 👍 [expr {1000 + $k}]
            }
            set db [pw_db]
            list $cost [$db onecolumn {SELECT COUNT(*) FROM message_reaction WHERE target_id LIKE 'bob@%'}] \
                [$db eval {SELECT target_id FROM message_reaction WHERE target_id LIKE 'nosuch%' ORDER BY ts}]
        } finally {
            set ::tacky_messagestore::MaxOrphanReactions $saved
        }
    } -result {flat 10 {nosuch4 nosuch5 nosuch6 nosuch7 nosuch8}}

# W06 the XEP-0466 sweep

test perf-w-the-expiry-sweep-reads-the-live-countdowns \
    {with preserve_history on, ephemeralNext and ephemeralDue cost the same beside 3,000 ended (retracted) rows as beside 30, and answer the live one} \
    {*}$pw_common -body {
        set now [clock microseconds]
        set live [expr {$now + 3600000000}]
        pw_fill bob@example.com 1 [list eph_ttl 60 eph_expires $live] 5
        set got x
        set cost [pw_flat {pw_fill old$n@example.com $n {eph_ttl 60 eph_expires 1000 retracted 1}} {
            set got [list [store ephemeralNext] [store ephemeralDue $now]]
        }]
        list $cost [expr {[lindex $got 0] == $live}] [lindex $got 1]
    } -result {flat 1 {}}

test perf-w-an-older-store-gets-the-live-countdown-index \
    {a store from before chat_message_eph_live gets it at its next open} -body {
        pw_reopened {DROP INDEX chat_message_eph_live} \
            {SELECT COUNT(*) FROM sqlite_master WHERE name = 'chat_message_eph_live'}
    } -result 1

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

# W08 the attach tails

test perf-w-a-rooms-attach-tails-are-read-by-the-room \
    {attachWaiting and attachSourcesPending of one room cost the same beside 3,000 sent captions of other chats as beside 30; every chat's are still found with ""} \
    {*}$pw_common -body {
        set chat room@muc.example.com?join
        pw_fill $chat 1 {own_id w1 attach {state wait caption hi}} 5
        pw_fill $chat 1 {own_id w2 attach {state sent form album src_pending {{id x1}}}} 6
        set got x
        set cost [pw_flat {pw_fill other$n@example.com $n {own_id o%i attach {state sent src_pending {}}}} {
            set got [list [lmap r [store attachWaiting $chat] { dict get $r timestamp }] \
                [lmap r [store attachSourcesPending $chat] { dict get $r timestamp }]]
        }]
        pw_fill bob@example.com 1 {own_id w3 attach {state wait}} 7
        list $cost $got [lmap r [store attachWaiting] { list [dict get $r chat_jid] [dict get $r timestamp] }]
    } -result {flat {5 6} {{room@muc.example.com?join 5} {bob@example.com 7}}}

test perf-w-an-older-store-gets-the-attach-index-by-chat \
    {a store whose chat_message_attach is keyed by stamp alone has it made again, keyed by chat, at its next open} -body {
        pw_reopened {DROP INDEX chat_message_attach;
            CREATE INDEX chat_message_attach ON chat_message (account_id, timestamp) WHERE attach != ''} \
            {SELECT sql LIKE '%chat_jid%' FROM sqlite_master WHERE name = 'chat_message_attach'}
    } -result 1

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

# W10 module_prefix

test perf-w-module-prefix-reads-the-prefix-range \
    {module_prefix costs the same beside 3,000 other keys of the module as beside 30, and answers the same keys in order, every key for the empty prefix} \
    {*}$pw_common -body {
        set a [pw_acc]
        set put {}
        foreach k [list ses/b ses/a ses/aé ses_x ses] {
            lappend put [::tacky::core::storage::op_module_put $a omemo $k [encoding convertto utf-8 v]]
        }
        pw_store commit $put
        set got x
        set cost [pw_flat {
            set put {}
            for {set i 0} {$i < $n} {incr i} {
                lappend put [::tacky::core::storage::op_module_put $a omemo other$n/$i [encoding convertto utf-8 v]]
            }
            pw_store commit $put
        } { set got [dict keys [pw_store module_prefix $a omemo ses/]] }]
        list $cost [expr {$got eq [list ses/a ses/aé ses/b]}] \
            [llength [dict keys [pw_store module_prefix $a omemo]]] \
            [dict keys [pw_store module_prefix $a omemo ses_]]
    } -result {flat 1 3035 ses_x}

# W11 the backup export

test perf-w-the-export-streams-the-archive \
    {a sealed export writes its chunks while the archive is still being read, rather than once the whole document is in memory, and the plain document still holds the archive oldest first across chats} \
    -setup {
        set pw_root [file tempdir tacky-perf-w]
        set ::pw_argon2 $::tacky_backup::Argon2
        set ::tacky_backup::Argon2 {m 8 t 1 p 1}
    } -cleanup {
        set ::tacky_backup::Argon2 $::pw_argon2
        catch {trace remove execution ::tacky_backup::WriteChunk enter pw_chunk}
        file delete -force $pw_root
    } -body {
        set accounts [file join $pw_root accounts.db]
        set s [tacky_store %AUTO% -path $accounts]
        set a [$s account_id foo@example.com]
        $s commit [list [::tacky::core::storage::op_account_settings $a -enabled 1 -password pw]]
        $s destroy
        set acct [file join $pw_root foo@example.com.aps]
        set s [tacky_store %AUTO% -path $acct]
        set a [$s account_id foo@example.com]
        set db [$s db]
        # 3,000 rows over three chats, interleaved in time, each with 2 KB
        # of noise for a body (hardly compressible: chunks fill).
        $db transaction {
            for {set i 0} {$i < 3000} {incr i} {
                set chat [lindex {a@example.com b@example.com c@example.com} [expr {$i % 3}]]
                set ts [expr {1000000 + $i * 1000}]
                set sid s$i
                set body "b[binary encode hex [::tacky::core::keyring::random 1024]]"
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id)
                    VALUES ($a, $chat, $ts, $chat, $body, $sid)}
            }
        }
        $s destroy
        set files [dict create accounts.db $accounts foo@example.com.aps $acct]
        set ::pw_chunks {}
        proc pw_chunk {args} {
            set inUser 0
            for {set l 1} {$l < [info level]} {incr l} {
                if {[string match *WriteUser* [lindex [info level $l] 0]]} { set inUser 1 }
            }
            lappend ::pw_chunks $inUser
        }
        trace add execution ::tacky_backup::WriteChunk enter pw_chunk
        tacky_backup export [file join $pw_root b.aimbak] pw $files
        trace remove execution ::tacky_backup::WriteChunk enter pw_chunk
        set plain [file join $pw_root b.xml]
        tacky_backup export $plain "" $files -format plain
        set fh [open $plain rb]
        set doc [encoding convertfrom utf-8 [read $fh]]
        close $fh
        set ids [regexp -all -inline {<result xmlns='urn:xmpp:mam:2' id='s([0-9]+)'} $doc]
        set ids [lmap {- n} $ids { set n }]
        list [expr {[llength $::pw_chunks] > 10}] [expr {[lsearch $::pw_chunks 1] >= 0}] \
            [llength $ids] [expr {$ids eq [lsort -integer $ids]}]
    } -result {1 1 3000 1}

# The plain document of a fixed installation: two hosts, three accounts,
# 1,500 rows of one account stored out of order over three chats with
# stamps shared across chats, beside rows the export leaves out (a run, an
# OTR row, a notice) and one it keeps (a gateway's service notice). The
# clock is held, so the document is the same at every run.
proc pw_fixed_export {root} {
    package require sha256
    set accounts [file join $root accounts.db]
    set s [tacky_store %AUTO% -path $accounts]
    set files [dict create accounts.db $accounts]
    foreach jid {foo@example.com bar@example.com baz@other.example} {
        set a [$s account_id $jid]
        $s commit [list [::tacky::core::storage::op_account_settings $a -enabled 1 -password pw-$jid]]
    }
    $s destroy
    foreach jid {foo@example.com bar@example.com baz@other.example} {
        set path [file join $root $jid.aps]
        dict set files $jid.aps $path
        set s [tacky_store %AUTO% -path $path]
        set a [$s account_id $jid]
        set db [$s db]
        set n [expr {$jid eq "foo@example.com" ? 1500 : 3}]
        $db transaction {
            for {set k 0} {$k < $n} {incr k} {
                # Newest first, and every third stamp in two chats.
                set i [expr {$n - 1 - $k}]
                set chat [lindex {c@example.com a@example.com b@example.com} [expr {$i % 3}]]
                set ts [expr {1000000000 + ($i / 2) * 1000}]
                set body "row $i of $chat <&>"
                $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, server_id, origin_id)
                    VALUES ($a, $chat, $ts, $chat, $body, 's' || $i, 'o' || $i)}
            }
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, unreadable)
                VALUES ($a, 'a@example.com', 1, 'a@example.com', 'a run', 'run')}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, encryption)
                VALUES ($a, 'a@example.com', 2, 'a@example.com', 'otr', 'otr')}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, notice)
                VALUES ($a, 'a@example.com', 3, 'a@example.com', 'a notice', 'type omemo x')}
            $db eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body, notice)
                VALUES ($a, 'gw.example.com', 4, 'gw.example.com', 'service', 'type service hello')}
        }
        $s destroy
    }
    rename ::tacky_backup::NowSecs ::tacky_backup::NowSecs.real
    proc ::tacky_backup::NowSecs {} { return 1700000000 }
    try {
        set plain [file join $root doc.xml]
        tacky_backup export $plain "" $files -format plain -generator pw
    } finally {
        rename ::tacky_backup::NowSecs {}
        rename ::tacky_backup::NowSecs.real ::tacky_backup::NowSecs
    }
    set fh [open $plain rb]
    set doc [read $fh]
    close $fh
    list [string length $doc] [::sha2::sha256 -hex $doc]
}

test perf-w-the-streamed-export-writes-the-document-it-wrote-whole \
    {the plain document of a fixed installation is byte for byte the one the export wrote before it streamed (its length and SHA-256 taken from that export)} \
    -setup {
        set pw_root [file tempdir tacky-perf-w]
    } -cleanup {
        file delete -force $pw_root
    } -body {
        pw_fixed_export $pw_root
        # Since 1.3.0-rc8 the installation's app_state carries the store's
        # storage/parked_state_dropped mark (one row; the storage mtproto_e2e_1
        # mark of rc7 is gone), and since 1.3.0-rc11 its
        # storage/empty_chat_archived mark (one row more).
    } -result {874310 cb46292a724225c262aaf4a31e2335d79c04c8e51c65aec8681c847c018a5c18}

# The sealed document of the same installation, opened again: its 1,500
# rows are handed to the sealing writer 500 at a time (WriteUser's emit),
# and with 1 KiB chunks each piece's gzip output spans chunks and leaves
# a part carried to the next, so the pieces and what each chunk carries
# over are all read back.
test perf-w-a-sealed-export-of-many-pieces-opens-to-the-plain-document \
    {a sealed export whose account hands its rows over in several pieces decrypts to the plain document byte for byte, and restores onto a fresh install with every row} \
    -setup {
        set pw_root [file tempdir tacky-perf-w]
        set ::pw_argon2 $::tacky_backup::Argon2
        set ::tacky_backup::Argon2 {m 8 t 1 p 1}
        set ::pw_chunk $::tacky_backup::Chunk
    } -cleanup {
        set ::tacky_backup::Argon2 $::pw_argon2
        set ::tacky_backup::Chunk $::pw_chunk
        file delete -force $pw_root
    } -body {
        pw_fixed_export $pw_root
        set ::tacky_backup::Chunk 1024
        set files [dict create accounts.db [file join $pw_root accounts.db]]
        foreach jid {foo@example.com bar@example.com baz@other.example} {
            dict set files $jid.aps [file join $pw_root $jid.aps]
        }
        set sealed [file join $pw_root doc.aimbak]
        set ::pw_pieces 0
        set ::pw_chunks 0
        trace add execution ::tacky_backup::ExportPut enter {apply {args { incr ::pw_pieces }}}
        trace add execution ::tacky_backup::WriteChunk enter {apply {args { incr ::pw_chunks }}}
        rename ::tacky_backup::NowSecs ::tacky_backup::NowSecs.real
        proc ::tacky_backup::NowSecs {} { return 1700000000 }
        try {
            tacky_backup export $sealed pw $files -generator pw
        } finally {
            rename ::tacky_backup::NowSecs {}
            rename ::tacky_backup::NowSecs.real ::tacky_backup::NowSecs
            trace remove execution ::tacky_backup::ExportPut enter {apply {args { incr ::pw_pieces }}}
            trace remove execution ::tacky_backup::WriteChunk enter {apply {args { incr ::pw_chunks }}}
        }
        # Opened as import opens it.
        set fh [open $sealed rb]
        set bytes [read $fh]
        close $fh
        lassign [::tacky_backup::ReadSealedHeader $bytes] h pos
        set kek [::tacky::core::keyring::argon2id pw [dict get $h kdf salt] \
            [dict get $h kdf m] [dict get $h kdf t] [dict get $h kdf p]]
        set dek [::tacky::core::keyring::open $kek [dict get $h dek nonce] \
            [encoding convertto utf-8 $::tacky_backup::AadDek] [dict get $h dek ct]]
        set doc [::tacky_backup::OpenStream $bytes $pos $dek [dict get $h stream]]
        if {[dict get $h compression] ne ""} { set doc [::tacky_backup::GunzipIfNeeded $doc] }
        set fh [open [file join $pw_root doc.xml] rb]
        set plain [read $fh]
        close $fh
        # And restored.
        set new [file join $pw_root new]
        file mkdir [file join $new cfg]
        set accounts [file join $new cfg accounts.db]
        tacky_backup import $sealed pw $accounts [file join $new data]
        set rdek [dict get [::tacky::core::keyring::unwrap $accounts.keys \
            [dict create kind passphrase secret pw]] dek]
        set s [tacky_store %AUTO% -path [file join $new data foo@example.com.aps] -rawkey $rdek]
        set rows [[$s db] onecolumn {SELECT count(*) FROM chat_message WHERE body LIKE 'row %'}]
        $s destroy
        list [expr {$::pw_pieces > 4}] [expr {$::pw_chunks > 10}] [expr {$doc eq $plain}] $rows
    } -result {1 1 1 1500}

# W12 purgeKept

test perf-w-purge-kept-asks-for-the-urls-in-one-pass \
    {turning preserve_history off reads the live rows once for every file the kept forms named rather than once a file, and still leaves out a url a live row shows as a file} \
    {*}$pw_common -body {
        set db [pw_db]
        set a [pw_acc]
        set urls {}
        for {set i 0} {$i < 20} {incr i} { lappend urls https://up.example.com/f$i.png }
        set i 0
        foreach u $urls {
            set atts [list [dict create url $u]]
            incr i
            $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
                VALUES ($a, 'bob@example.com', $i, 1, 'edit', '', $atts)}
        }
        # Live rows showing f0 as a file and f1 only inside a longer url
        # (f1.png.thumb, which shows no f1.png); f2 only on a retracted row.
        pw_fill bob@example.com 1 [list attachments [list [dict create url https://up.example.com/f0.png]]] 10
        pw_fill bob@example.com 1 [list attachments [list [dict create url https://up.example.com/f1.png.thumb]]] 20
        pw_fill bob@example.com 1 [list retracted 1 attachments [list [dict create url https://up.example.com/f2.png]]] 30
        mock_trace add ::tacky_messagestore showsUrl enter {apply {args { incr ::calls }}}
        set ::calls 0
        set got [store purgeKept]
        mock_trace remove ::tacky_messagestore showsUrl enter {apply {args { incr ::calls }}}
        list $::calls [llength $got] [expr {"https://up.example.com/f0.png" in $got}] \
            [expr {"https://up.example.com/f1.png" in $got}] [expr {"https://up.example.com/f2.png" in $got}] \
            [$db onecolumn {SELECT COUNT(*) FROM message_revision}]
    } -result {0 19 0 1 1 0}

# The kept urls are looked up among each live row's attachment values (as
# deleteRows does), not searched for in the column: a url a live row
# carries only inside a longer one is unshown and goes, and the live rows'
# read costs the same SQL with 200 kept urls as with 20 (instr per row and
# url grew with both).
test perf-w-purge-kept-matches-whole-urls-at-a-cost-flat-in-the-urls \
    {purgeKept leaves out a url a live row has as an attachment's value, not one only inside a longer url (live3 in live30.png), and its SQL beside 1,000 live files costs about the same for 200 kept urls as for 20} \
    {*}$pw_common -body {
        set db [pw_db]
        set a [pw_acc]
        pw_fill bob@example.com 1000 [list attachments [list [dict create url https://up.example.com/live%i.png]]] 10
        set cost {}
        set got {}
        foreach u {20 200} {
            $db transaction {
                for {set i 0} {$i < $u} {incr i} {
                    set atts [list [dict create url https://up.example.com/k$u-$i.png]]
                    $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
                        VALUES ($a, 'bob@example.com', $i, 1, 'edit', '', $atts)}
                }
                foreach k {live1.png} {
                    set atts [list [dict create url https://up.example.com/$k]]
                    $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
                        VALUES ($a, 'bob@example.com', -1, 1, 'edit', '', $atts)}
                }
                $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
                    VALUES ($a, 'bob@example.com', -2, 1, 'edit', '', '{url https://up.example.com/live3}')}
            }
            lappend cost [pw_ops $db { set got [store purgeKept] }]
        }
        lassign $cost small big
        list [llength $got] [expr {"https://up.example.com/live1.png" in $got}] \
            [expr {"https://up.example.com/live3" in $got}] \
            [expr {$big <= 2 * $small ? "flat" : "grows $small -> $big"}]
    } -result {201 0 1 flat}

test perf-w-purge-kept-asks-for-a-few-urls-in-one-pass-too \
    {with three files named, purgeKept still reads the live rows once, not once a file} \
    {*}$pw_common -body {
        set db [pw_db]
        set a [pw_acc]
        foreach i {1 2 3} {
            set atts [list [dict create url https://up.example.com/g$i.png]]
            $db eval {INSERT INTO message_revision(account_id, chat_jid, target_ts, ts, kind, body, attachments)
                VALUES ($a, 'bob@example.com', $i, 1, 'edit', '', $atts)}
        }
        pw_fill bob@example.com 1 [list attachments [list [dict create url https://up.example.com/g2.png]]] 10
        mock_trace add ::tacky_messagestore showsUrl enter {apply {args { incr ::calls }}}
        set ::calls 0
        set got [store purgeKept]
        mock_trace remove ::tacky_messagestore showsUrl enter {apply {args { incr ::calls }}}
        list $::calls [lsort $got]
    } -result {0 {https://up.example.com/g1.png https://up.example.com/g3.png}}

# A deletion's files (deleteRows, expireRow, dropFiles) are looked for in the
# live rows together: a walk of the account's rows a file took 0.9 s each in
# a store of a million.
test perf-w-a-deletion-looks-for-its-files-in-one-walk \
    {a message of eight files deleted costs about the SQL of one of two; a file another row names stays, be it in a row with no kinds of media recorded (a restored one), inside a longer url, or in a column that is no list; one a retracted row alone names goes} \
    -setup {
        tacky_store create pw_store
        tacky_messagestore create store -store pw_store \
            -account [pw_store account_id juliet@example.com] -client pw_no_history
    } -cleanup {
        store destroy
        pw_store destroy
    } -body {
        set db [pw_db]
        set U https://up.example.com
        pw_fill bob@example.com 1000 [list attachments [list [dict create url $U/live%i.png]]] 10
        set files {}
        foreach n {2 8} {
            set atts {}
            for {set i 0} {$i < $n} {incr i} { lappend atts [dict create url $U/m$n-$i.png] }
            pw_fill eve@example.com 1 [list attachments $atts] [expr {5000 + $n}]
            lappend files eve@example.com-[expr {5000 + $n}]-0
        }
        pw_fill amy@example.com 1 [list media "" attachments [list [dict create url $U/m8-0.png]]] 6000
        pw_fill amy@example.com 1 [list attachments [list [dict create url $U/m8-1.png.thumb]]] 6010
        pw_fill amy@example.com 1 [list attachments "\{url $U/m8-2.png"] 6020
        pw_fill amy@example.com 1 [list retracted 1 attachments [list [dict create url $U/m8-3.png]]] 6030
        set cost {}
        foreach id $files {
            lappend cost [pw_ops $db { set got [store deleteRows eve@example.com [list $id]] }]
        }
        lassign $cost two eight
        list [lmap u [dict get $got urls] { file tail $u }] [expr {$eight <= 1.5 * $two ? "flat" : "grows $two -> $eight"}]
    } -result {{m8-3.png m8-4.png m8-5.png m8-6.png m8-7.png} flat}

cleanupTests
