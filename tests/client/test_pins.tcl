# Tests for pinned messages synced over PEP (chatsync.tcl, the account's own
# pins, the user: "Implement 'pinned messages' at least for myself using
# existing chatstate sync"): the verbs, the published list, a remote list
# applied without republishing, the event.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set NS_PINS urn:tacky:pins:0

set pins_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::pinEvents {}
    tacky listen chats <PinnedMessages> {apply {{ev} {
        lappend ::pinEvents [list [dict get $ev -jid] [lmap p [dict get $ev -pins] { dict get $p id }]]
    }}}
}]

# A message from alice with a server stanza-id; answers its stamp.
proc pins_incoming {sid body} {
    $::_client conn feed [j message -from alice@example.com/phone -to $::acc -type chat -id o-$sid {
        j body -body $body
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::acc
    }]
    $::_client message max_timestamp -chat alice@example.com
}

proc pins_publishes {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_PINS} { lappend out $st }
    }
    return $out
}

# {jid {id...}} per <chat/> of the newest published list.
proc pins_published {} {
    set st [lindex [pins_publishes] end]
    if {$st eq ""} { return {} }
    set out {}
    xsearch $st pubsub publish item pins chat -script c {
        set ids {}
        xsearch $c message -script m { lappend ids [xsearch $m -get @id] }
        lappend out [list [xsearch $c -get @jid] $ids]
    }
    return $out
}

proc pins_remote {chats} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_PINS {
                j item -id current {
                    j pins -ns $::NS_PINS {
                        foreach c $chats {
                            lassign $c jid ids
                            j chat -jid $jid {
                                foreach id $ids { j message -id $id -at 2026-10-05T12:00:00Z }
                            }
                        }
                    }
                }
            }
        }
    }]
}

test pins-pin-publishes-by-stanza-id {pin_message keeps the message by its server stanza-id, publishes the list and tells the chat} \
    {*}$pins_env -body {
        set ts [pins_incoming s1 hello]
        set out [tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $ts]]
        list [lmap p $out { list [dict get $p id] [expr {[dict get $p timestamp] == $ts}] }] \
            [pins_published] $::pinEvents
    } -result {{{s1 1}} {{alice@example.com s1}} {{alice@example.com s1}}}

test pins-pin-twice-is-one {pinning a pinned message changes nothing} \
    {*}$pins_env -body {
        set ts [pins_incoming s1 hello]
        tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $ts]
        tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $ts]
        list [llength [pins_publishes]] [llength [tacky chats pinned_messages -acc $acc -jid alice@example.com]]
    } -result {1 1}

test pins-unpin {unpin_message takes it off, republishes, and an emptied chat leaves the list} \
    {*}$pins_env -body {
        set a [pins_incoming s1 one]
        set b [pins_incoming s2 two]
        tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $a]
        tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $b]
        tacky chats unpin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $a]
        set one [pins_published]
        tacky chats unpin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $b]
        list $one [pins_published] [tacky chats pinned_messages -acc $acc -jid alice@example.com]
    } -result {{{alice@example.com s2}} {} {}}

test pins-unknown-message-refused {a stamp with no message is an error, and nothing is published} \
    {*}$pins_env -body {
        set code [catch {tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com 12345]} err]
        list $code [llength [pins_publishes]]
    } -result {1 0}

test pins-remote-applied-without-republish {another device's list is applied, told, kept, and not published back} \
    {*}$pins_env -body {
        set ts [pins_incoming s7 hi]
        pins_remote {{alice@example.com {s7 s-unknown}}}
        set got [lmap p [tacky chats pinned_messages -acc $acc -jid alice@example.com] {
            list [dict get $p id] [expr {[dict get $p timestamp] == $ts}] [dict get $p timestamp]
        }]
        list [lrange [lindex $got 0] 0 1] [lindex $got 1] [llength [pins_publishes]] $::pinEvents \
            [expr {[$::_client setting get -key chatsync_pins] ne ""}]
    } -result {{s7 1} {s-unknown 0 0} 0 {{alice@example.com {s7 s-unknown}}} 1}

test pins-remote-empties {a remote list without a chat clears its pins and tells it} \
    {*}$pins_env -body {
        set ts [pins_incoming s1 hello]
        tacky chats pin_message -acc $acc -jid alice@example.com -id [row_id $acc alice@example.com $ts]
        set ::pinEvents {}
        pins_remote {}
        list [tacky chats pinned_messages -acc $acc -jid alice@example.com] $::pinEvents
    } -result {{} {{alice@example.com {}}}}

