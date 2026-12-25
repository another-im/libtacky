# Tests for the sync of the chat list's pinned chats (chatlist.tcl pin /
# unpin / move) through the sync store's open tier (sync.tcl,
# docs/protocol/sync-0.md section 7.4): an entry chatpin/<chat>
# {"weight":N} per pinned chat, a tombstone for an unpin, a move writing the
# moved chat alone while there is room and every pin again when there is
# none; another device's entries placed here by weight, ties by key, and
# re-emitting the rows whose place moved; pins made on two devices at once
# both kept; a chat with no row kept in its place; a store that refuses the
# write leaving the pin here. And the move of the old node
# https://ns.another.im/chatpins/0 (section 7.5): read once under its old
# signer rule by a device that held pins, each pin put at the old list's
# stamp, a newer store entry winning, a fresh device on a moved account not
# reading it, nothing published to it and no +notify, no second move.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_PINS https://ns.another.im/chatpins/0
set NS_SYNC https://ns.another.im/sync/0

proc chatpins_log {record} { lappend ::chatpins_log [dict get $record -text] }

set chatpins_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::chatpins_log {}
    set ::chatpins_savedLogproc [jlog cget -logproc]
    set ::chatpins_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc chatpins_log -defaultlevel debug
    set ::chatpins_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::chatpins_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::chatpins_events [dict get $ev -jid] [dict get [dict get $ev -item] pinned]
    }}}
    tacky listen chatlist <Remove> {apply {{ev} {
        lappend ::chatpins_events [dict get $ev -jid] removed
    }}}
} -extra-cleanup {
    jlog configure -logproc $::chatpins_savedLogproc -defaultlevel $::chatpins_savedLevel
    lassign $::chatpins_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::chatpins_events ::chatpins_log ::chatpins_savedLogproc \
        ::chatpins_savedLevel ::chatpins_saved
}]

proc chatpins_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

# Weights that can be written down: a pin at the foot goes STEP past the
# highest; the clock's part has a case of its own.
set ::tacky_chatlist::PinClock {expr 0}

proc chatpins_up {} {
    ::drafts_h::up $::_client $::acc laptop
    chatpins_settle
}

proc chatpins_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc chatpins_roster {args} {
    foreach jid $args {
        $::_client roster StoreItem [j item -jid $jid -name $jid -subscription both]
    }
}

proc chatpins_T {} { $::_client sync tier open }

# The entry the store holds for $chat's pin, and its weight ("" for none).
proc chatpins_entry {chat} { [chatpins_T] own_get chatpin/$chat }
proc chatpins_weight {chat} {
    set e [chatpins_entry $chat]
    if {$e eq "" || [dict get $e del]} { return "" }
    dict get [::tacky::core::json::parse [dict get $e value]] weight
}

# {chat weight ...} of every live pin entry, in key order.
proc chatpins_store {} {
    set out {}
    foreach {k e} [[chatpins_T] own_list chatpin/] {
        lappend out [string range $k 8 end] [dict get [::tacky::core::json::parse [dict get $e value]] weight]
    }
    return $out
}

# Another device ($o) publishes the bucket of the store holding $entries
# {key value ts ?del?} (one bucket's keys), as a PEP event.
proc chatpins_remote {o entries} {
    set bid [::tacky_sync::BidOf tacky [lindex $entries 0 0]]
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e $entries {
            lassign $e key value ts del
            if {$del eq "1"} {
                j e -space tacky -k $key -ts $ts -dev 777 -del 1
            } else {
                j e -space tacky -k $key -ts $ts -dev 777 -body $value
            }
        }
    }]]
    ::drafts_h::event $::_client $::acc $::NS_SYNC $bid \
        [::drafts_h::pteFromOther $::_client $o $::NS_SYNC $bid [expr {[lindex $entries 0 2] + 1}] $xml]
    chatpins_settle
}

# One remote entry per bucket, each its own event.
proc chatpins_remote_each {o entries} {
    foreach e $entries { chatpins_remote $o [list $e] }
}

proc chatpins_later {} { expr {[tacky::clock microseconds] + 10000000} }

# The entries of the store's bucket holding $key as device $o opens it from
# the node: {key value del ...}.
proc chatpins_published {o key} {
    set bid [::tacky_sync::BidOf tacky $key]
    set item [::drafts_srv item $::acc $::NS_SYNC $bid]
    if {$item eq ""} { return {} }
    set xml [::xmpp::client::pte_seal::open [list $::NS_SYNC $bid] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
    set out {}
    foreach e [xsearch [::tacky::core::xml::parse $xml] e] {
        if {[xsearch $e -get @k] ne $key} continue
        lappend out [xsearch $e -get @k] [xsearch $e -get body] [expr {[xsearch $e -get @del] eq "1"}]
    }
    return $out
}

proc chatpins_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

proc chatpins_places {} {
    set out {}
    foreach e [$::_client chatlist get] {
        if {[dict get $e pinned]} { lappend out [dict get $e jid] [dict get $e pinned] }
    }
    lsort -stride 2 -index 1 -integer $out
}

proc chatpins_logged {pattern} { llength [lsearch -all -glob $::chatpins_log $pattern] }

# The old node's list as device $o published it in 1.3.10: sealed to this
# device and $o, signed by $o, stamped $ts.
proc chatpins_old {o ts jids} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_PINS {
        foreach jid $jids { j chat -jid $jid }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_PINS current $ts $xml
}

# Reads of the old node since the client's log was cleared, and publishes
# to it since the server's were.
proc chatpins_old_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_PINS} { incr n }
    }
    return $n
}
proc chatpins_old_publishes {} {
    llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $::NS_PINS]
}

proc chatpins_features {} {
    $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    xsearch [lindex [$::_client conn get_written] end] query feature -gather @var
}

# This device as it was before 1.4.0, after a first session that moved
# nothing: not moved, the old node declared again, its pins $jids stamped
# $ts (0: made before the sync).
proc chatpins_as_before {jids ts} {
    $::_client setting set -key sync_moved:chatpin -value 0
    $::_client setting set -key chatlist_pinned -value $jids
    $::_client setting set -key chatlist_pinned_ts -value $ts
    $::_client chatlist DeclareOld
}

# -- local changes ------------------------------------------------------------

test chatpins-a-pin-is-an-entry {each pin is an entry chatpin/<chat> {"weight":N}, each after the highest weight, and goes up sealed in the store's bucket, never in clear; nothing goes to the old node} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster secret-friend@hidden.example alice@example.com
        $::_client conn clear
        ::drafts_srv clear_publishes
        $::_client chatlist pin -jid secret-friend@hidden.example
        $::_client chatlist pin -jid alice@example.com
        chatpins_settle
        list [chatpins_store] [dict get [chatpins_entry alice@example.com] value] \
            [chatpins_published $o chatpin/alice@example.com] [chatpins_on_wire secret-friend] \
            [chatpins_old_publishes]
    } -result {{alice@example.com 2048 secret-friend@hidden.example 1024} {{"weight":2048}} {chatpin/alice@example.com {{"weight":2048}} 0} 0 0}

test chatpins-unpin-is-a-tombstone {an unpin leaves a tombstone for the chat, the other pins as they were} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        set bob [chatpins_entry bob@example.com]
        $::_client chatlist unpin -jid alice@example.com
        chatpins_settle
        list [dict get [chatpins_entry alice@example.com] del] [expr {[chatpins_entry bob@example.com] eq $bob}] \
            [chatpins_published $o chatpin/alice@example.com] [$::_client setting get -key chatlist_pinned]
    } -result {1 1 {chatpin/alice@example.com {} 1} bob@example.com}

test chatpins-no-change-writes-nothing {pinning a pinned chat again or unpinning one that is not pinned writes nothing to the store} \
    {*}$chatpins_env -body {
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        set before [[chatpins_T] own_list chatpin/ -deleted 1]
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist unpin -jid bob@example.com
        expr {[[chatpins_T] own_list chatpin/ -deleted 1] eq $before}
    } -result 1

test chatpins-a-move-writes-the-moved-chat-alone {a move to the head or between two pins writes the moved chat's weight alone: before the first, or midway between its new neighbours} \
    {*}$chatpins_env -body {
        chatpins_up
        chatpins_roster alice@example.com bob@example.com cy@example.com
        foreach j {alice bob cy} { $::_client chatlist pin -jid $j@example.com }
        $::_client chatlist move -jid cy@example.com -place 2
        set mid [chatpins_store]
        $::_client chatlist move -jid bob@example.com -place 1
        list $mid [chatpins_store] [$::_client setting get -key chatlist_pinned]
    } -result {{alice@example.com 1024 bob@example.com 2048 cy@example.com 1536} {alice@example.com 1024 bob@example.com 0 cy@example.com 1536} {bob@example.com alice@example.com cy@example.com}}

test chatpins-a-move-with-no-room-renumbers {a move between two weights with no room between them writes every pin again, 1024 apart, in the new order} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com cy@example.com
        set ts [chatpins_later]
        chatpins_remote_each $o [list [list chatpin/alice@example.com {{"weight":1}} $ts] \
            [list chatpin/bob@example.com {{"weight":2}} $ts] [list chatpin/cy@example.com {{"weight":3}} $ts]]
        set before [$::_client setting get -key chatlist_pinned]
        $::_client chatlist move -jid cy@example.com -place 2
        list $before [chatpins_store] [$::_client setting get -key chatlist_pinned]
    } -result {{alice@example.com bob@example.com cy@example.com} {alice@example.com 1024 bob@example.com 3072 cy@example.com 2048} {alice@example.com cy@example.com bob@example.com}}

test chatpins-closed-chats-are-never-synced {closing a chat writes nothing to the store, and a closed chat that is not pinned is no entry} \
    {*}$chatpins_env -body {
        chatpins_up
        chatpins_roster alice@example.com closed-one@example.com
        $::_client chatlist close -jid closed-one@example.com
        set afterClose [[chatpins_T] own_list chatpin/]
        $::_client chatlist pin -jid alice@example.com
        list $afterClose [chatpins_store]
    } -result {{} {alice@example.com 1024}}

test chatpins-a-full-store-keeps-the-pin-here {a pin the store refuses (its bucket full: TACKY SYNC FULL) is logged and kept here, pinned on its row} \
    {*}$chatpins_env -body {
        chatpins_up
        chatpins_roster alice@example.com
        # The pin's bucket filled to its last few bytes.
        set bid [::tacky_sync::BidOf tacky chatpin/alice@example.com]
        set i 0
        foreach size {16000 1000 100 10} {
            while 1 {
                while {[::tacky_sync::BidOf tacky zz/[incr i]] ne $bid} {}
                if {[catch {[chatpins_T] own_set zz/$i [string repeat z $size]}]} break
            }
        }
        $::_client chatlist pin -jid alice@example.com
        list [chatpins_entry alice@example.com] [chatpins_places] \
            [chatpins_logged "chatlist: chatpin/alice@example.com not synced: *"]
    } -result {{} {alice@example.com 1} 1}

test chatpins-stay-local-without-an-identity {without an OMEMO identity nothing is published, and the pins are kept here and in the local store} \
    {*}$chatpins_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client conn clear
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        update
        set pub 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish] ne ""} { incr pub }
        }
        list $pub [$::_client setting get -key chatlist_pinned] [chatpins_store]
    } -result {0 {alice@example.com bob@example.com} {alice@example.com 1024 bob@example.com 2048}}

# -- another device's entries ---------------------------------------------------

test chatpins-a-remote-pin-takes-its-place-by-weight {another device's entry places its chat among the pins here by weight, re-emits the rows whose place moved, each once, and writes nothing back} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com cy@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        set mine [[chatpins_T] own_list chatpin/]
        set ::chatpins_events {}
        chatpins_remote $o [list [list chatpin/cy@example.com {{"weight":1500}} [chatpins_later]]]
        list [$::_client setting get -key chatlist_pinned] [lsort -stride 2 $::chatpins_events] \
            [expr {[dict remove [[chatpins_T] own_list chatpin/] chatpin/cy@example.com] eq $mine}]
    } -result {{alice@example.com cy@example.com bob@example.com} {bob@example.com 3 cy@example.com 2} 1}

test chatpins-a-remote-tombstone-unpins {another device's tombstone unpins the chat here and re-emits the rows behind it} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        set ::chatpins_events {}
        chatpins_remote $o [list [list chatpin/alice@example.com "" [chatpins_later] 1]]
        list [$::_client setting get -key chatlist_pinned] [lsort -stride 2 $::chatpins_events]
    } -result {bob@example.com {alice@example.com 0 bob@example.com 1}}

test chatpins-pins-made-on-two-devices-at-once-are-both-kept {a pin made here and one another device made at the same moment, at the same weight, are both kept, ordered by key; the list whole on a node of its own lost one of them} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid bob@example.com
        chatpins_remote $o [list [list chatpin/alice@example.com {{"weight":1024}} [chatpins_later]]]
        list [$::_client setting get -key chatlist_pinned] [chatpins_store] [chatpins_places]
    } -result {{alice@example.com bob@example.com} {alice@example.com 1024 bob@example.com 1024} {alice@example.com 1 bob@example.com 2}}

test chatpins-a-later-pin-stands-after-an-earlier-one-made-elsewhere {two lists made apart stand in the order they were made: a pin's weight is the clock's milliseconds where they are more than the highest weight and 1024, so three pins made here after another device's two come after both, not between them} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com cy@example.com
        set ::tacky_chatlist::PinClock {expr 5000000}
        foreach j {cy@example.com bob@example.com alice@example.com} { $::_client chatlist pin -jid $j }
        set ::tacky_chatlist::PinClock {expr 0}
        chatpins_remote $o [list [list chatpin/x@example.com {{"weight":4000000}} [chatpins_later]]]
        chatpins_remote $o [list [list chatpin/y@example.com {{"weight":4001024}} [chatpins_later]]]
        list [$::_client setting get -key chatlist_pinned] [chatpins_store]
    } -result {{x@example.com y@example.com cy@example.com bob@example.com alice@example.com} {alice@example.com 5002048 bob@example.com 5001024 cy@example.com 5000000 x@example.com 4000000 y@example.com 4001024}}

test chatpins-a-remote-entry-that-is-no-chat-is-left-out {an entry whose chat is no chat JID, or whose value is no weight, pins nothing; a room and a room PM do} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        set ts [chatpins_later]
        chatpins_remote_each $o [list [list chatpin/https://ns.another.im/tags/0 {{"weight":1}} $ts] \
            [list {chatpin/bad jid@x} {{"weight":2}} $ts] [list chatpin/zed@example.com {{"w":3}} $ts] \
            [list chatpin/room@muc.example.com?join {{"weight":4}} $ts] \
            [list chatpin/room@muc.example.com/nick {{"weight":5}} $ts]]
        $::_client setting get -key chatlist_pinned
    } -result {room@muc.example.com?join room@muc.example.com/nick}

test chatpins-pinned-chat-without-a-row-is-kept {a chat another device pinned that has no row here is kept in its place, counted in the places, re-emitted as nothing; a pin here goes after it} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        set ::chatpins_events {}
        set ts [chatpins_later]
        chatpins_remote_each $o [list [list chatpin/ghost@example.com {{"weight":10}} $ts] \
            [list chatpin/alice@example.com {{"weight":20}} $ts]]
        set events $::chatpins_events
        set places [chatpins_places]
        $::_client chatlist pin -jid bob@example.com
        list $events $places [$::_client setting get -key chatlist_pinned] [chatpins_weight bob@example.com]
    } -result {{alice@example.com 2} {alice@example.com 2} {ghost@example.com alice@example.com bob@example.com} 1044}

test chatpins-row-appearing-later-takes-its-place {a chat pinned elsewhere whose row appears here afterwards shows its place} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com
        set ts [chatpins_later]
        chatpins_remote_each $o [list [list chatpin/ghost@example.com {{"weight":10}} $ts] \
            [list chatpin/alice@example.com {{"weight":20}} $ts]]
        chatpins_roster ghost@example.com
        chatpins_places
    } -result {ghost@example.com 1 alice@example.com 2}

# -- the move of the old node (sync-0.md section 7.5) ---------------------------

test chatpins-move-reads-the-old-node-once-and-puts-each-pin-at-its-stamp {a device that held pins reads the old node once under its old rule, a newer list there replacing its pins; each pin goes into the store at the list's stamp; a second session reads nothing; nothing goes to the old node and caps carry no +notify for it} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        ::drafts_h::verify $::_client $acc $o
        chatpins_settle
        chatpins_roster alice@example.com bob@example.com cy@example.com
        set t0 [expr {[tacky::clock microseconds] - 50000000}]
        set t1 [expr {$t0 + 1000000}]
        chatpins_as_before {alice@example.com} $t0
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o $t1 {bob@example.com cy@example.com}]
        ::drafts_srv clear_publishes
        $::_client conn clear
        $::_client conn fire_ready 0
        chatpins_settle
        set reads [chatpins_old_reads]
        set entries [lmap c {alice bob cy} {
            set e [chatpins_entry $c@example.com]
            if {$e eq ""} { string cat - } else { list [dict get $e value] [expr {[dict get $e ts] == $t1}] }
        }]
        $::_client conn clear
        $::_client conn fire_ready 0
        chatpins_settle
        list $reads [$::_client setting get -key chatlist_pinned] $entries [chatpins_old_reads] \
            [chatpins_old_publishes] [$::_client sync moved chatpin] \
            [expr {"$NS_PINS+notify" in [chatpins_features]}]
    } -result {1 {bob@example.com cy@example.com} {- {{{"weight":1024}} 1} {{{"weight":2048}} 1}} 0 0 1 0}

# The three old nodes of the chat list (chatpins/0, chatunread/0,
# folders/0) and their types.
set chatpins_olds {chatpin https://ns.another.im/chatpins/0 unread https://ns.another.im/chatunread/0
    folders https://ns.another.im/folders/0}
proc chatpins_moved {} {
    lmap {type node} $::chatpins_olds {
        list [$::_client sync moved $type] [$::_client sync was_moved open $type] [::drafts_srv has $::acc $node]
    }
}

test chatpins-move-waits-for-an-old-node-read-that-failed {a read of the old nodes that fails (refused, or failed with the stream mid-read) moves nothing: the pins here stay out of the store, no type marked, no moved/<type>, no node deleted; the next session reads them again and the newer list there wins} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        ::drafts_h::verify $::_client $acc $o
        chatpins_settle
        chatpins_roster alice@example.com bob@example.com
        set t0 [expr {[tacky::clock microseconds] - 50000000}]
        chatpins_as_before {alice@example.com} $t0
        foreach {type node} $::chatpins_olds {
            $::_client setting set -key sync_moved:$type -value 0
            $::_client setting set -key sync_old_deleted:$type -value ""
            [chatpins_T] own_delete moved/$type
            ::drafts_srv put $acc $node current [::drafts_h::pteFromOther $::_client $o $node current $t0 \
                [::tacky::core::xml::write [j chats -ns $node]]]
        }
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o [expr {$t0 + 1000000}] {bob@example.com}]
        $::_client chatlist DeclareOld
        foreach {type node} $::chatpins_olds { ::drafts_srv refuse_read $node internal-server-error }
        $::_client conn clear
        $::_client conn fire_ready 0
        chatpins_settle
        set out [list [chatpins_old_reads] [chatpins_moved] [chatpins_entry alice@example.com]]
        foreach {type node} $::chatpins_olds { ::drafts_srv accept $node; ::drafts_srv mute $node }
        $::_client conn clear
        $::_client conn fire_ready 0
        chatpins_settle
        $::_client iq failAll "the stream is gone"
        chatpins_settle
        lappend out [chatpins_old_reads] [chatpins_moved] [chatpins_entry alice@example.com]
        foreach {type node} $::chatpins_olds { ::drafts_srv unmute $node }
        $::_client conn clear
        $::_client conn fire_ready 0
        chatpins_settle
        lappend out [chatpins_old_reads] [chatpins_moved] [$::_client setting get -key chatlist_pinned] [chatpins_store]
    } -result {1 {{0 0 1} {0 0 1} {0 0 1}} {} 1 {{0 0 1} {0 0 1} {0 0 1}} {} 1 {{1 1 0} {1 1 0} {1 1 0}} bob@example.com {bob@example.com 1024}}

test chatpins-move-keeps-the-old-signer-rule {an old list signed by an own device the user has not verified is not taken by the move: the pins here go into the store as they were, at their stamp} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        set t0 [expr {[tacky::clock microseconds] - 50000000}]
        chatpins_as_before {alice@example.com} $t0
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o [expr {$t0 + 1000000}] {bob@example.com}]
        $::_client conn fire_ready 0
        chatpins_settle
        list [$::_client setting get -key chatlist_pinned] [chatpins_store] \
            [expr {[dict get [chatpins_entry alice@example.com] ts] == $t0}] \
            [chatpins_logged "pte_seal: a pinned chats list on the server was ignored: *"]
    } -result {alice@example.com {alice@example.com 1024} 1 1}

test chatpins-move-a-newer-store-entry-wins {an entry the store holds newer than the old list (another device's unpin since) wins over that list's pin, here too} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        ::drafts_h::verify $::_client $acc $o
        chatpins_settle
        chatpins_roster bob@example.com cy@example.com
        set t1 [expr {[tacky::clock microseconds] - 50000000}]
        chatpins_as_before {cy@example.com} [expr {$t1 - 10}]
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o $t1 {bob@example.com cy@example.com}]
        chatpins_remote $o [list [list chatpin/bob@example.com "" [expr {$t1 + 5}] 1]]
        $::_client conn fire_ready 0
        chatpins_settle
        list [$::_client setting get -key chatlist_pinned] [chatpins_store] \
            [dict get [chatpins_entry bob@example.com] del]
    } -result {cy@example.com {cy@example.com 2048} 1}

test chatpins-a-fresh-device-on-a-moved-account-skips-the-old-node {a device with no pins of its own whose store holds moved/chatpin (another device moved) does not read the old node, which is stale by then} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_roster bob@example.com
        $::_client sync put tacky moved/chatpin "{}" 1000 777
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o [chatpins_later] {bob@example.com}]
        chatpins_up
        list [chatpins_old_reads] [$::_client setting get -key chatlist_pinned] [$::_client sync moved chatpin]
    } -result {0 {} 1}

test chatpins-a-fresh-device-on-an-account-not-moved-reads-the-old-node {a device with no pins whose store holds no moved/chatpin reads the old node once; a list signed by an own device not verified here is not taken, so the device has moved but the account is not told so and the node stays for a device that can read it} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_roster bob@example.com
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o [chatpins_later] {bob@example.com}]
        chatpins_up
        list [chatpins_old_reads] [$::_client sync moved chatpin] [$::_client sync was_moved open chatpin] \
            [::drafts_srv has $acc $NS_PINS]
    } -result {1 1 0 1}

test chatpins-pins-made-before-the-sync-move-at-the-lowest-stamp {pins kept with no stamp go into the store at the lowest stamp, so an entry another device wrote wins over them} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        chatpins_roster alice@example.com bob@example.com
        chatpins_remote $o [list [list chatpin/bob@example.com "" [expr {[tacky::clock microseconds] - 1000000000}] 1]]
        chatpins_as_before {alice@example.com bob@example.com} 0
        $::_client conn fire_ready 0
        chatpins_settle
        list [dict get [chatpins_entry alice@example.com] ts] [$::_client setting get -key chatlist_pinned]
    } -result {1 alice@example.com}

# Issue 86 follow-up: list stamps far ahead.

test chatpins-a-far-stamp-kept-heals-and-a-real-old-list-wins {pins kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp here is lowered (to 1, saved), so the old node's real list of a minute ago replaces the pins at the move} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        ::drafts_h::verify $::_client $acc $o
        chatpins_settle
        chatpins_roster alice@example.com bob@example.com
        set t1 [expr {[tacky::clock microseconds] - 60000000}]
        chatpins_as_before {alice@example.com} 253402300800000000
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o $t1 {bob@example.com}]
        $::_client conn fire_ready 0
        chatpins_settle
        list [expr {[$::_client setting get -key chatlist_pinned_ts] == $t1}] \
            [$::_client setting get -key chatlist_pinned] \
            [expr {[dict get [chatpins_entry bob@example.com] ts] == $t1}]
    } -result {1 bob@example.com 1}

test chatpins-an-old-list-sealed-far-ahead-is-refused {an old list sealed in the year 10000 is refused at the move (logged, its stamp not taken): the pins here stay and go into the store at their own stamp} \
    {*}$chatpins_env -body {
        set o [chatpins_other]
        chatpins_up
        ::drafts_h::verify $::_client $acc $o
        chatpins_settle
        chatpins_roster alice@example.com bob@example.com
        set t0 [expr {[tacky::clock microseconds] - 60000000}]
        chatpins_as_before {alice@example.com} $t0
        ::drafts_srv put $acc $NS_PINS current [chatpins_old $o 253402300799000000 {bob@example.com}]
        $::_client conn fire_ready 0
        chatpins_settle
        list [$::_client setting get -key chatlist_pinned] [chatpins_entry bob@example.com] \
            [expr {[dict get [chatpins_entry alice@example.com] ts] == $t0}]
    } -result {alice@example.com {} 1}

cleanupTests
