# Tests for the sync of the chat list's pinned chats (chatlist.tcl pin /
# unpin / move, pte_seal.tcl): the pin order published to the account's private
# node https://ns.another.im/chatpins/0 sealed and signed as a draft is, on every change
# and never in clear; a newer list from another own device replacing the
# pins here and re-emitting the rows it moves, an older, unsigned, foreign
# or malformed one not, nor one not sealed to this device, which is not
# published over either; a pinned chat this device has no row for kept in
# its place; pins made before the sync stamped and published, or replaced
# by the node's list; and the closed chats never published.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_PINS https://ns.another.im/chatpins/0

proc chatpins_log {record} { lappend ::chatpins_log [dict get $record -text] }

set chatpins_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::chatpins_log {}
    set ::chatpins_savedLogproc [jlog cget -logproc]
    set ::chatpins_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc chatpins_log -defaultlevel debug
    set ::chatpins_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::chatpins_events [dict get $ev -jid] [dict get [dict get $ev -item] pinned]
    }}}
    tacky listen chatlist <Remove> {apply {{ev} {
        lappend ::chatpins_events [dict get $ev -jid] removed
    }}}
} -extra-cleanup {
    jlog configure -logproc $::chatpins_savedLogproc -defaultlevel $::chatpins_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::chatpins_events ::chatpins_log ::chatpins_savedLogproc ::chatpins_savedLevel
}]

proc chatpins_roster {args} {
    foreach jid $args {
        $::_client roster StoreItem [j item -jid $jid -name $jid -subscription both]
    }
}

# The list the fake server holds for the account, "" for none.
proc chatpins_stored {} { ::drafts_srv item $::acc $::NS_PINS current }

# The chat JIDs of the stored list as device $o opens it.
proc chatpins_opened {o} {
    set xml [::drafts_h::open $::NS_PINS [chatpins_stored] $o]
    set node [::tacky::core::xml::parse $xml]
    list [dict get $node tag] [dict get $node ns] [lmap c [dict get $node children] {xsearch $c -get @jid}]
}

# The <chats/> of $jids another device $o publishes, stamped $ts, sealed to
# this client and to $o and signed by it; $xml stands in for the list.
proc chatpins_from_other {o ts jids {xml ""}} {
    if {$xml eq ""} {
        set xml [::tacky::core::xml::write [j chats -ns $::NS_PINS {
            foreach jid $jids { j chat -jid $jid }
        }]]
    }
    ::drafts_h::pteFromOther $::_client $o $::NS_PINS current $ts $xml
}

proc chatpins_event {payload} {
    ::drafts_h::event $::_client $::acc $::NS_PINS current $payload
}

# How many publishes to the node the client wrote.
proc chatpins_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_PINS} { incr n }
    }
    return $n
}

proc chatpins_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

proc chatpins_ts {} { $::_client setting get -key chatlist_pinned_ts }

proc chatpins_places {} {
    set out {}
    foreach e [$::_client chatlist get] {
        if {[dict get $e pinned]} { lappend out [dict get $e jid] [dict get $e pinned] }
    }
    lsort -stride 2 -index 1 -integer $out
}

proc chatpins_logged {pattern} { llength [lsearch -all -glob $::chatpins_log $pattern] }

# -- publishing ---------------------------------------------------------------

test chatpins-change-is-published-sealed {a pin goes to the node as one private item, sealed to this device and a trusted own device and signed, in pin order, never in clear, stamped as the list here} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster secret-friend@hidden.example alice@example.com
        $::_client conn clear
        $::_client chatlist pin -jid secret-friend@hidden.example
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set item [chatpins_stored]
        set me [::drafts_h::self $::_client]
        list [dict get [::drafts_h::inner $item] ns] [chatpins_on_wire secret-friend] \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [chatpins_opened $other] \
            [expr {[::drafts_h::stamp $item] == [chatpins_ts]}]
    } -result {https://ns.another.im/sealed/1 0 1 {chats https://ns.another.im/chatpins/0 {secret-friend@hidden.example alice@example.com}} 1}

test chatpins-publish-is-private {the item goes with XEP-0223's publish-options: whitelist, persistent, one item} \
    {*}$chatpins_env -body {
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com
        $::_client conn clear
        $::_client chatlist pin -jid alice@example.com
        set found ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_PINS} { set found $st }
        }
        set fields {}
        xsearch $found pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $found pubsub publish item -get @id] \
            [dict get $fields pubsub#access_model] [dict get $fields pubsub#persist_items] \
            [dict get $fields pubsub#max_items]
    } -result {current whitelist true 1}

test chatpins-unpin-is-published {an unpin publishes the list without the chat} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        $::_client chatlist unpin -jid alice@example.com
        ::drafts_h::settle $acc
        lindex [chatpins_opened $other] 2
    } -result {bob@example.com}

test chatpins-no-change-publishes-nothing {pinning a pinned chat again or unpinning one that is not pinned publishes nothing and keeps the stamp} \
    {*}$chatpins_env -body {
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        set ts [chatpins_ts]
        $::_client conn clear
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist unpin -jid bob@example.com
        ::drafts_h::settle $acc
        list [chatpins_publishes] [expr {[chatpins_ts] == $ts}]
    } -result {0 1}

test chatpins-move-is-published {a move publishes the list in its new order, sealed, stamped as the list here} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com cy@example.com
        foreach j {alice bob cy} { $::_client chatlist pin -jid $j@example.com }
        ::drafts_h::settle $acc
        set ts [chatpins_ts]
        $::_client conn clear
        $::_client chatlist move -jid cy@example.com -place 1
        ::drafts_h::settle $acc
        list [chatpins_publishes] [lindex [chatpins_opened $other] 2] [expr {[chatpins_ts] > $ts}] \
            [expr {[::drafts_h::stamp [chatpins_stored]] == [chatpins_ts]}]
    } -result {1 {cy@example.com alice@example.com bob@example.com} 1 1}

test chatpins-move-to-the-same-place-publishes-nothing {a move to the place the chat has, a clamp included, publishes nothing and keeps the stamp} \
    {*}$chatpins_env -body {
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        ::drafts_h::settle $acc
        set ts [chatpins_ts]
        $::_client conn clear
        $::_client chatlist move -jid alice@example.com -place 1
        $::_client chatlist move -jid bob@example.com -place 9
        ::drafts_h::settle $acc
        list [chatpins_publishes] [expr {[chatpins_ts] == $ts}]
    } -result {0 1}

test chatpins-closed-chats-are-never-published {closing a chat publishes nothing, and the published pins name no closed chat that is not pinned} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com closed-one@example.com
        $::_client conn clear
        $::_client chatlist close -jid closed-one@example.com
        set afterClose [chatpins_publishes]
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set xml [::drafts_h::open $NS_PINS [chatpins_stored] $other]
        list $afterClose [chatpins_publishes] [string first closed-one $xml] [chatpins_on_wire closed-one]
    } -result {0 1 -1 0}

test chatpins-stay-local-without-an-identity {without an OMEMO identity nothing is published, said once, and the pins are kept here} \
    {*}$chatpins_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_PINS} {
                $::_client conn feed [j iq -type error -id [xsearch $st -get @id] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        chatpins_roster alice@example.com bob@example.com
        $::_client conn clear
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        update
        list [chatpins_publishes] [$::_client setting get -key chatlist_pinned] \
            [chatpins_logged "pte_seal: pinned chats stay on this device: no OMEMO identity*"]
    } -result {0 {alice@example.com bob@example.com} 1}

# -- reading ------------------------------------------------------------------

test chatpins-newer-list-from-another-device-is-applied {a newer list another own device sealed to this one and signed replaces the pins here, takes its stamp, and is not published back} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com cy@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client conn clear
        set ts [expr {[chatpins_ts] + 5000000}]
        chatpins_event [chatpins_from_other $other $ts {cy@example.com bob@example.com}]
        ::drafts_h::settle $acc
        list [$::_client setting get -key chatlist_pinned] [expr {[chatpins_ts] == $ts}] \
            [chatpins_places] [chatpins_publishes]
    } -result {{cy@example.com bob@example.com} 1 {cy@example.com 1 bob@example.com 2} 0}

test chatpins-remote-list-re-emits-the-rows-it-moves {a remote list re-emits every row in the old order or the new, with its new place, each once} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com cy@example.com dan@example.com
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        set ::chatpins_events {}
        set ts [expr {[chatpins_ts] + 5000000}]
        chatpins_event [chatpins_from_other $other $ts {cy@example.com bob@example.com}]
        set ::chatpins_events
    } -result {alice@example.com 0 bob@example.com 2 cy@example.com 1}

test chatpins-newer-remote-list-replaces-a-moved-one {a newer list from another device replaces an order moved here, re-emitting the rows it moves; an older one does not} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com cy@example.com
        foreach j {alice bob cy} { $::_client chatlist pin -jid $j@example.com }
        $::_client chatlist move -jid cy@example.com -place 1
        set moved [chatpins_ts]
        # A list another device made before the move here is older: kept out.
        ::drafts_h::settle $acc
        $::_client conn clear
        chatpins_event [chatpins_from_other $other [expr {$moved - 1}] {bob@example.com}]
        set kept [$::_client setting get -key chatlist_pinned]
        set ::chatpins_events {}
        chatpins_event [chatpins_from_other $other [expr {$moved + 5000000}] {bob@example.com alice@example.com cy@example.com}]
        list $kept [chatpins_places] [lsort -stride 2 $::chatpins_events] [chatpins_publishes]
    } -result {{cy@example.com alice@example.com bob@example.com} {bob@example.com 1 alice@example.com 2 cy@example.com 3} {alice@example.com 2 bob@example.com 1 cy@example.com 3} 0}

test chatpins-list-from-an-own-device-not-verified-is-ignored {a newer list signed by an own device that blind trust alone takes (one the server may have added to our device list) is ignored, said at debug, and changes nothing; once the user verified that device, the same list applies} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        set before [chatpins_ts]
        set ::chatpins_events {}
        set item [::drafts_h::pteFromOther $::_client $other $NS_PINS current [expr {$before + 5000000}] \
            [::tacky::core::xml::write [j chats -ns $NS_PINS { j chat -jid bob@example.com }]]]
        chatpins_event $item
        set ignored [list [$::_client setting get -key chatlist_pinned] $::chatpins_events \
            [expr {[chatpins_ts] == $before}] \
            [chatpins_logged "pte_seal: a pinned chats list on the server was ignored: signed by a device of ours the user has not decided to trust"]]
        ::drafts_h::verify $::_client $acc $other
        chatpins_event $item
        list $ignored [$::_client setting get -key chatlist_pinned]
    } -result {{alice@example.com {} 1 1} bob@example.com}

# A device that cannot verify the list's signer takes its stamp as the
# node's all the same: it does not publish its own list over a newer one
# at every connect, which the verified devices would miss in between (the
# audit of 2026-10-26 #8).
test chatpins-an-unverified-newer-list-is-not-published-over-at-connect {at a connect the node holds a newer list signed by an own device not verified here: ignored, and this device's older list does not go up over it} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set item [chatpins_from_other $other [expr {[chatpins_ts] + 5000000}] {bob@example.com}]
        ::drafts_srv put $acc $NS_PINS current $item
        $::_client conn fire_disconnect "link lost"
        $::_client conn clear
        ::drafts_h::up $::_client $acc laptop
        list [chatpins_publishes] [expr {[chatpins_stored] eq $item}] \
            [$::_client setting get -key chatlist_pinned]
    } -result {0 1 alice@example.com}

test chatpins-older-list-from-another-device-is-ignored {a list stamped no newer than ours changes nothing} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        set ts [chatpins_ts]
        set ::chatpins_events {}
        chatpins_event [chatpins_from_other $other [expr {$ts - 1}] {bob@example.com}]
        chatpins_event [chatpins_from_other $other $ts {bob@example.com}]
        list [$::_client setting get -key chatlist_pinned] [expr {[chatpins_ts] == $ts}] $::chatpins_events
    } -result {alice@example.com 1 {}}

test chatpins-unsigned-list-is-refused {a sealed list without a signature -- the server's own, say -- is refused and logged, never applied} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [::drafts_h::unsigned [chatpins_from_other $other $ts {alice@example.com}]]
        list [$::_client chatlist pinsSnapshot] \
            [chatpins_logged "pte_seal: a pinned chats list on the server was refused: not signed"]
    } -result {{0 {}} 1}

test chatpins-foreign-or-clear-list-is-refused {a list published by another account, or a <chats/> in clear, is refused with a fixed reason and never applied} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [::drafts_h::pteFromOther $::_client $other $NS_PINS current $ts \
            [::tacky::core::xml::write [j chats -ns $NS_PINS { j chat -jid alice@example.com }]] \
            mallory@evil.example]
        chatpins_event [j chats -ns $NS_PINS { j chat -jid alice@example.com }]
        list [$::_client chatlist pinsSnapshot] \
            [chatpins_logged "pte_seal: a pinned chats list on the server was refused: published by another account"] \
            [chatpins_logged "pte_seal: a pinned chats list on the server was refused: not sealed"] \
            [chatpins_logged "*alice@example.com*"]
    } -result {{0 {}} 1 1 0}

test chatpins-malformed-remote-list-is-not-read {a signed, newer item whose text is no list of ours, or no XML, is logged without its content and changes nothing} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com
        $::_client chatlist pin -jid alice@example.com
        set ::chatpins_events {}
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [chatpins_from_other $other $ts {} {<chats xmlns='https://ns.another.im/chatpins/0'><chat jid=}]
        chatpins_event [chatpins_from_other $other [incr ts] {} {<chats xmlns='urn:other:0'><chat jid='zed@example.com'/></chats>}]
        list [$::_client setting get -key chatlist_pinned] $::chatpins_events \
            [chatpins_logged "pte_seal: a pinned chats list on the server was not read: not a list of https://ns.another.im/chatpins/0"] \
            [chatpins_logged "*zed@example.com*"]
    } -result {alice@example.com {} 2 0}

test chatpins-remote-list-junk-is-left-out {from another device: an entry whose jid is no chat JID is left out, a repeated one kept once, a room and a room PM kept} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [chatpins_from_other $other $ts {
            alice@example.com {} https://ns.another.im/tags/0 room@muc.example.com?join
            alice@example.com {bad jid@x} room@muc.example.com/nick
        }]
        $::_client setting get -key chatlist_pinned
    } -result {alice@example.com room@muc.example.com?join room@muc.example.com/nick}

test chatpins-pinned-chat-without-a-row-is-kept {a chat the remote list names that has no row here is kept in its place, counted in the places, re-emitted as nothing, and published on in order} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        set ::chatpins_events {}
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [chatpins_from_other $other $ts {ghost@example.com alice@example.com}]
        set events $::chatpins_events
        set places [chatpins_places]
        $::_client chatlist pin -jid bob@example.com
        ::drafts_h::settle $acc
        list $events $places [lindex [chatpins_opened $other] 2]
    } -result {{alice@example.com 2} {alice@example.com 2} {ghost@example.com alice@example.com bob@example.com}}

test chatpins-row-appearing-later-takes-its-place {a chat pinned elsewhere whose row appears here afterwards shows its place} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com
        set ts [expr {[clock microseconds] + 60000000}]
        chatpins_event [chatpins_from_other $other $ts {ghost@example.com alice@example.com}]
        chatpins_roster ghost@example.com
        chatpins_places
    } -result {ghost@example.com 1 alice@example.com 2}

test chatpins-server-list-is-read-on-ready {connecting reads the node, and a newer list there is the one in front} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        set ts [expr {[clock microseconds] + 60000000}]
        ::drafts_srv put $acc $NS_PINS current [chatpins_from_other $other $ts {bob@example.com alice@example.com}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [chatpins_places] [expr {[chatpins_ts] == $ts}]
    } -result {{bob@example.com 1 alice@example.com 2} 1}

test chatpins-local-list-goes-up-when-the-server-has-an-older-one {connecting with a newer list here than the node holds publishes ours} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        # The node fell behind (a server restored from a backup, say).
        ::drafts_srv put $acc $NS_PINS current [chatpins_from_other $other 1000000 {bob@example.com}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [$::_client setting get -key chatlist_pinned] [lindex [chatpins_opened $other] 2]
    } -result {alice@example.com alice@example.com}

test chatpins-change-while-offline-goes-up-on-ready {a pin made while the session is down is published by the next session's read} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com
        $::_client bus publish <Disconnect>
        $::_client conn clear
        $::_client chatlist pin -jid alice@example.com
        set offline [chatpins_publishes]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list $offline [lindex [chatpins_opened $other] 2]
    } -result {0 alice@example.com}

test chatpins-local-change-after-a-future-stamp-stays-newer {a list from a device whose clock runs ahead is applied, and a change here afterwards still stamps past it} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        set ts [expr {[clock microseconds] + 3600 * 1000000}]
        chatpins_event [chatpins_from_other $other $ts {alice@example.com}]
        $::_client chatlist pin -jid bob@example.com
        list [expr {[chatpins_ts] > $ts}] [$::_client setting get -key chatlist_pinned]
    } -result {1 {alice@example.com bob@example.com}}

# -- pins made before the sync ------------------------------------------------

test chatpins-unstamped-pins-go-up-when-the-node-is-empty {pins kept without a stamp are stamped and published by the first read that finds the node empty} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatpins_roster alice@example.com bob@example.com
        $::_client setting set -key chatlist_pinned -value {bob@example.com alice@example.com}
        set before [$::_client chatlist pinsTs]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list $before [expr {[chatpins_ts] > 0}] [lindex [chatpins_opened $other] 2] \
            [expr {[::drafts_h::stamp [chatpins_stored]] == [chatpins_ts]}]
    } -result {0 1 {bob@example.com alice@example.com} 1}

test chatpins-unstamped-pins-give-way-to-the-node-list {pins kept without a stamp are replaced by the list the node holds, however old, and nothing is published} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        $::_client setting set -key chatlist_pinned -value {alice@example.com}
        ::drafts_srv put $acc $NS_PINS current [chatpins_from_other $other 1000000 {bob@example.com}]
        $::_client conn clear
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [$::_client setting get -key chatlist_pinned] [chatpins_ts] [chatpins_publishes] [chatpins_places]
    } -result {bob@example.com 1000000 0 {bob@example.com 1}}

test chatpins-no-pins-publish-nothing-on-ready {a device with no pins and no stamp publishes nothing to an empty node} \
    {*}$chatpins_env -body {
        ::drafts_h::up $::_client $acc laptop
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [chatpins_publishes] [chatpins_stored] [$::_client chatlist pinsTs]
    } -result {0 {} 0}

# Read at <Ready> and read again when this device's own announcement changes
# our device list (omemo <TrustList> for our JID, tacky_pte_list OnTrustList):
# "not readable here" is logged once per read, so at least once.
test chatpins-newer-list-sealed-to-other-devices-is-not-overwritten {a newer list on the node that is not sealed to this device changes nothing here, however often it is read, and the older list here is not published over it} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set ts [expr {[chatpins_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j chats -ns $NS_PINS { j chat -jid bob@example.com }]]
        ::drafts_srv put $acc $NS_PINS current [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_PINS current] $ts $xml \
                [list [list [dict get $other dev] [dict get $other pub]]] [dict get $other h] https://ns.another.im/sealed/1]]
        $::_client conn clear
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [$::_client setting get -key chatlist_pinned] [chatpins_publishes] \
            [expr {[::drafts_h::stamp [chatpins_stored]] == $ts}] \
            [expr {[chatpins_logged "pte_seal: a pinned chats list on the server is not readable here: *"] >= 1}]
    } -result {alice@example.com 0 1 1}

# The item the read could not open is kept and opened again when our own
# devices change, not fetched again: the server holds the same bytes, and
# a newer item comes as the node's event. Six lists read twice at every
# connect were 74 KB of the user's desktop's 2.6 MB (2026-11-06).
test chatpins-unreadable-list-is-opened-again-not-fetched-again {a list on the node not sealed to this device is tried again when our own device list is applied, with no second request for the node; it stays unread, nothing is published} \
    {*}$chatpins_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set ts [expr {[chatpins_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j chats -ns $NS_PINS { j chat -jid bob@example.com }]]
        ::drafts_srv put $acc $NS_PINS current [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_PINS current] $ts $xml \
                [list [list [dict get $other dev] [dict get $other pub]]] [dict get $other h] https://ns.another.im/sealed/1]]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set before [chatpins_logged "pte_seal: a pinned chats list on the server is not readable here: *"]
        $::_client conn clear
        # Our own devices changed (the trust list of our JID): the kept
        # item is tried again, nothing is asked of the server.
        $::_client bus publish omemo:<TrustList> -jid $acc -trustList {}
        update
        ::drafts_h::settle $acc
        set fetches 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_PINS} { incr fetches }
        }
        list [expr {$before >= 1}] $fetches \
            [expr {[chatpins_logged "pte_seal: a pinned chats list on the server is not readable here: *"] - $before}] \
            [$::_client setting get -key chatlist_pinned] [chatpins_publishes]
    } -result {1 0 1 alice@example.com 0}

# A copy sealed again for this device can be missed as an event (MG-DV
# 2026-11-27: a second device linked to the first never heard of the
# resealed Matrix seeds): a read that found the item sealed to other
# devices only fetches the node again a while later, and a copy now sealed
# to us applies. Once readable, no more fetches.
test chatpins-list-not-sealed-here-is-fetched-again-later {a list on the node sealed to another device only is fetched again REFETCH_MS after the read; the copy sealed again for this device meanwhile, with no event, applies then; a read that opened it asks nothing more} \
    {*}$chatpins_env -body {
        tacky::clock freeze [tacky::clock microseconds]
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatpins_roster alice@example.com bob@example.com
        $::_client chatlist pin -jid alice@example.com
        ::drafts_h::settle $acc
        set ts [expr {[chatpins_ts] + 5000000}]
        set xml [::tacky::core::xml::write [j chats -ns $NS_PINS { j chat -jid bob@example.com }]]
        ::drafts_srv put $acc $NS_PINS current [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_PINS current] $ts $xml \
                [list [list [dict get $other dev] [dict get $other pub]]] [dict get $other h] https://ns.another.im/sealed/1]]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set out [list [$::_client setting get -key chatlist_pinned]]
        # The other device seals it again for us; its event never comes.
        ::drafts_srv put $acc $NS_PINS current [chatpins_from_other $other $ts {bob@example.com}]
        $::_client conn clear
        tacky::clock advance [lindex $::xmpp::client::pte_seal::REFETCH_MS 0]
        ::drafts_h::settle $acc
        set fetches 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_PINS} { incr fetches }
        }
        lappend out [expr {$fetches >= 1}] [$::_client setting get -key chatlist_pinned]
        $::_client conn clear
        tacky::clock advance [expr {[lindex $::xmpp::client::pte_seal::REFETCH_MS end] * 2}]
        ::drafts_h::settle $acc
        set fetches 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_PINS} { incr fetches }
        }
        lappend out $fetches
    } -result {alice@example.com 1 bob@example.com 0}
