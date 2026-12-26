# Which message an id names (messagestore, store/idlookup.tcl): the rules by
# who asks, each a ruling. The table is at the head of that file.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::ids {
    variable Room room@muc.example?join
    variable Bob bob@x.example
    variable Common {
        -setup {
            tacky_store create ::ids_st
            tacky_messagestore create ::ids_ms -store ::ids_st -account [::ids_st account_id me@x.example]
        }
        -cleanup {
            ::ids_ms destroy
            ::ids_st destroy
        }
    }
}

# A message of $chat at $ts, seconds, by $from, with the columns given.
proc ::ids::row {chat ts from args} {
    set row [dict merge {body words server_id "" origin_id "" own_id "" wire_id "" encryption ""} $args]
    set at [expr {$ts * 1000000}]
    dict with row {
        [::ids_st db] eval {INSERT INTO chat_message(account_id, chat_jid, timestamp, from_jid, body,
                server_id, origin_id, own_id, wire_id, encryption, id)
            VALUES (1, $chat, $at, $from, $body, $server_id, $origin_id, $own_id, $wire_id, $encryption, 'r' || $at || $chat)}
    }
}

# The stamp, in seconds, a method answers ("" for none); a row's own.
proc ::ids::at {args} {
    set got [::ids_ms {*}$args]
    if {[llength $got] > 1} { set got [dict get $got timestamp] }
    if {$got eq ""} { return "" }
    expr {$got / 1000000}
}

test store-ids-own-before-another-s {an id that is our own row's and another's origin-id names ours, though the other is older; a stanza-id comes before both, the id attribute after} \
    {*}$::ids::Common -body {
        ::ids::row $::ids::Bob 1 bob@x.example origin_id A
        ::ids::row $::ids::Bob 2 me@x.example own_id A
        ::ids::row $::ids::Bob 3 bob@x.example origin_id B
        ::ids::row $::ids::Bob 4 bob@x.example server_id B
        ::ids::row $::ids::Bob 5 bob@x.example wire_id C
        ::ids::row $::ids::Bob 6 bob@x.example origin_id C
        lmap id {A B C D} { ::ids::at resolveTargetTs $::ids::Bob $id }
    } -result {2 4 6 {}}

test store-ids-a-room-s-reference {in a room a reaction or a retraction names a stanza-id, or the origin-id of a message a carrier brought with none; another member's origin-id finds nothing, and does once it is an alias, by any id; outside a room every id counts} \
    {*}$::ids::Common -body {
        set r $::ids::Room
        ::ids::row $r 1 $r/eve server_id S1 origin_id O1
        ::ids::row $r 2 $r/eve server_id "" origin_id O2 encryption openpgp
        ::ids::row $r 3 $r/eve server_id "" origin_id O3
        ::ids::row $r 4 $r/eve server_id S4 origin_id O4 encryption openpgp
        set out [lmap id {S1 O1 O2 O3 O4} { ::ids::at refTargetTs $r $id }]
        ::ids_ms addAlias $r E3 O3
        lappend out [::ids::at refTargetTs $r E3]
        ::ids::row $::ids::Bob 5 bob@x.example origin_id O5
        lappend out [::ids::at refTargetTs $::ids::Bob O5]
    } -result {1 {} 2 {} {} 3 5}

test store-ids-an-alias-of-a-message-here-is-not-moved {an id that already stands for a stored message is not made to stand for another one, and may move to another id of the same} \
    {*}$::ids::Common -body {
        set r $::ids::Room
        ::ids::row $r 1 $r/eve server_id S1 origin_id O1
        ::ids::row $r 2 $r/amy server_id S2
        ::ids_ms addAlias $r E O1
        ::ids_ms addAlias $r E S2
        set out [::ids::at refTargetTs $r E]
        ::ids_ms addAlias $r E S1
        list $out [::ids::at refTargetTs $r E] [::ids_ms aliasOf $r E]
    } -result {1 1 S1}

test store-ids-a-reply-in-a-room {in a room a reply names a stanza-id; an origin-id only of the author it names, of a message with no stanza-id yet; what an alias leads to is found by any id, and with no author named, whoever wrote it} \
    {*}$::ids::Common -body {
        set r $::ids::Room
        ::ids::row $r 1 $r/eve server_id S1 origin_id O1
        ::ids::row $r 2 $r/eve origin_id O2
        ::ids::row $r 3 $r/amy origin_id O2
        set out [list [::ids::at resolveReply $r S1 $r/amy] [::ids::at resolveReply $r O1 $r/eve] \
            [::ids::at resolveReply $r O2 $r/amy] [::ids::at resolveReply $r O2 $r/zoe] [::ids::at resolveReply $r O2]]
        ::ids_ms addAlias $r E1 O1
        lappend out [::ids::at resolveReply $r E1] [::ids::at resolveReply $r E1 $r/eve] [::ids::at resolveReply $r E1 $r/amy]
    } -result {1 {} 3 {} {} 1 1 {}}

test store-ids-a-reply-to-a-person {in a one-to-one chat the only message of an id is meant whoever is named; of several, the oldest by the author named, his resource aside, the oldest of all with none named} \
    {*}$::ids::Common -body {
        set b $::ids::Bob
        ::ids::row $b 1 bob@x.example/pc origin_id A
        ::ids::row $b 2 bob@x.example/pc origin_id 1
        ::ids::row $b 3 me@x.example own_id 1
        ::ids::row $b 4 me@x.example wire_id 1
        list [::ids::at resolveReply $b A zoe@x.example] [::ids::at resolveReply $b 1 me@x.example/phone] \
            [::ids::at resolveReply $b 1 bob@x.example] [::ids::at resolveReply $b 1] [::ids::at resolveReply $b 1 zoe@x.example]
    } -result {1 3 2 2 {}}

test store-ids-a-receipt-names-ours {a receipt or a marker names a message of ours alone, by our id, then by its origin-id, then by a correction's id} \
    {*}$::ids::Common -body {
        set b $::ids::Bob
        ::ids::row $b 1 bob@x.example origin_id A
        ::ids::row $b 2 me@x.example own_id W2 origin_id A
        ::ids::row $b 3 me@x.example own_id A
        ::ids::row $b 4 me@x.example own_id W4 origin_id B
        ::ids_ms addAlias $b E W4
        list [::ids::at ownTargetTs $b A] [::ids::at ownTargetTs $b B] [::ids::at ownTargetTs $b E] \
            [::ids::at markerTargetTs $b E]
    } -result {3 4 {} 4}

# Two rows of a chat under one stanza-id, or one id of ours, are not made by
# the store, and no index forbids them. The second one here is the older by
# its stamp: it was stored later, or moved.
test store-ids-two-rows-of-one-id {of two messages under one id every question takes the older} \
    {*}$::ids::Common -body {
        set out {}
        foreach chat [list $::ids::Room $::ids::Bob] {
            ::ids::row $chat 9 $chat/eve server_id S own_id W
            ::ids::row $chat 5 $chat/eve server_id S own_id W
            lappend out [lmap ask {{resolveTargetTs S} {refTargetTs S} {resolveReply S} {serverIdTs S} {rowByOwnId W} {ownTargetTs W}} {
                ::ids::at [lindex $ask 0] $chat [lindex $ask 1]
            }]
        }
        set out
    } -result {{5 5 5 5 5 5} {5 5 5 5 5 5}}

cleanupTests
