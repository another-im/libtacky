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
                                # An entry {ID ALSO...}: a pin carrying the message's other ids.
                                foreach id $ids {
                                    j message -id [lindex $id 0] -at 2026-10-05T12:00:00Z {
                                        foreach a [lrange $id 1 end] { j also -id $a }
                                    }
                                }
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
        set out [tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $ts]
        list [lmap p $out { list [dict get $p id] [expr {[dict get $p timestamp] == $ts}] }] \
            [pins_published] $::pinEvents
    } -result {{{s1 1}} {{alice@example.com s1}} {{alice@example.com s1}}}

test pins-pin-twice-is-one {pinning a pinned message changes nothing} \
    {*}$pins_env -body {
        set ts [pins_incoming s1 hello]
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $ts
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $ts
        list [llength [pins_publishes]] [llength [tacky chats pinned_messages -acc $acc -jid alice@example.com]]
    } -result {1 1}

test pins-unpin {unpin_message takes it off, republishes, and an emptied chat leaves the list} \
    {*}$pins_env -body {
        set a [pins_incoming s1 one]
        set b [pins_incoming s2 two]
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $a
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $b
        tacky chats unpin_message -acc $acc -jid alice@example.com -timestamp $a
        set one [pins_published]
        tacky chats unpin_message -acc $acc -jid alice@example.com -timestamp $b
        list $one [pins_published] [tacky chats pinned_messages -acc $acc -jid alice@example.com]
    } -result {{{alice@example.com s2}} {} {}}

test pins-unknown-message-refused {a stamp with no message is an error, and nothing is published} \
    {*}$pins_env -body {
        set code [catch {tacky chats pin_message -acc $acc -jid alice@example.com -timestamp 12345} err]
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
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $ts
        set ::pinEvents {}
        pins_remote {}
        list [tacky chats pinned_messages -acc $acc -jid alice@example.com] $::pinEvents
    } -result {{} {{alice@example.com {}}}}


# --- a pin naming a message not stored here (yet) ----------------------------

# Rows stored the way a catch-up or a history page stores them: no
# message <New>, messagestore:<Inserted> alone.
proc pins_store_quietly {ts sid origin} {
    $::_client message messagestore store [list [dict create timestamp $ts chat_jid alice@example.com \
        from_jid alice@example.com/phone body late server_id $sid origin_id $origin own_id ""]]
}

test pins-message-after-pin-tells-again {a pin from another device whose message comes later (here a catch-up's batch, no message <New>) is told again with its stamp once the message is stored} \
    {*}$pins_env -body {
        pins_remote {{alice@example.com s9}}
        set before [lmap p [tacky chats pinned_messages -acc $acc -jid alice@example.com] { dict get $p timestamp }]
        set ::pinEvents {}
        set ::pinStamps {}
        tacky listen chats <PinnedMessages> {apply {{ev} {
            lappend ::pinStamps [lmap p [dict get $ev -pins] { dict get $p timestamp }]
        }}}
        pins_store_quietly 1700000000000000 s9 o-9
        list $before $::pinEvents $::pinStamps
    } -result {0 {{alice@example.com s9}} 1700000000000000}

test pins-unrelated-message-tells-nothing {a stored message no pin names tells no pins} \
    {*}$pins_env -body {
        pins_remote {{alice@example.com s9}}
        set ::pinEvents {}
        pins_store_quietly 1700000000000000 s8 o-8
        set ::pinEvents
    } -result {}

test pins-live-message-after-pin {a pin whose message arrives live later resolves and is told} \
    {*}$pins_env -body {
        pins_remote {{alice@example.com s5}}
        set ::pinEvents {}
        set ts [pins_incoming s5 hi]
        list $::pinEvents [expr {[dict get [lindex [tacky chats pinned_messages -acc $acc -jid alice@example.com] 0] timestamp] == $ts}]
    } -result {{{alice@example.com s5}} 1}

test pins-publish-carries-every-id {a pin carries the message's origin-id beside its stanza-id, so a device holding it by the origin-id alone finds it} \
    {*}$pins_env -body {
        set ts [pins_incoming s1 hello]
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp $ts
        set st [lindex [pins_publishes] end]
        set out {}
        xsearch $st pubsub publish item pins chat message -script m {
            lappend out [xsearch $m -get @id] [lmap a [xsearch $m also] { xsearch $a -get @id }]
        }
        set out
    } -result {s1 o-s1}

test pins-resolved-by-origin-id {a pin by stanza-id with the origin-id beside it names a message stored here without the stanza-id (one sent from this device: no stanza-id in 1:1), and is told when it is stored} \
    {*}$pins_env -body {
        pins_remote {{alice@example.com {{s-desk o-mine}}}}
        set ::pinEvents {}
        pins_store_quietly 1700000000000001 "" o-mine
        set p [lindex [tacky chats pinned_messages -acc $acc -jid alice@example.com] 0]
        list [dict get $p id] [dict get $p timestamp] $::pinEvents
    } -result {s-desk 1700000000000001 {{alice@example.com s-desk}}}

test pins-unpin-by-origin-id {unpinning the message here takes off the pin that named it by another device's stanza-id and its origin-id} \
    {*}$pins_env -body {
        pins_store_quietly 1700000000000001 "" o-mine
        pins_remote {{alice@example.com {{s-desk o-mine}}}}
        tacky chats unpin_message -acc $acc -jid alice@example.com -timestamp 1700000000000001
    } -result {}

test pins-pin-again-by-other-id {pinning here a message another device pinned under ids this row shares is one pin} \
    {*}$pins_env -body {
        pins_store_quietly 1700000000000001 "" o-mine
        pins_remote {{alice@example.com {{s-desk o-mine}}}}
        llength [tacky chats pin_message -acc $acc -jid alice@example.com -timestamp 1700000000000001]
    } -result 1

test pins-also-kept-and-republished {the ids a remote pin carries are kept and go up again with the list} \
    {*}$pins_env -body {
        pins_store_quietly 1700000000000002 s2 o-2
        pins_remote {{alice@example.com {{s-desk o-mine}}}}
        tacky chats pin_message -acc $acc -jid alice@example.com -timestamp 1700000000000002
        set st [lindex [pins_publishes] end]
        set out {}
        xsearch $st pubsub publish item pins chat message -script m {
            lappend out [list [xsearch $m -get @id] {*}[lmap a [xsearch $m also] { xsearch $a -get @id }]]
        }
        set out
    } -result {{s-desk o-mine} {s2 o-2}}

# The archive queries written, as {to ids-field-values}.
proc pins_mam_asks {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st query -ns urn:xmpp:mam:2] eq ""} continue
        foreach f [xsearch $st query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
            if {[string match *ids [xsearch $f -get @var]]} {
                lappend out [list [xsearch $st -get @to] [lmap v [xsearch $f value] { xsearch $v -get body }]]
            }
        }
    }
    return $out
}

# Answer the disco#info questions written so far as an archive listing
# urn:xmpp:mam:2#extended (mam asks for it before a query by id).
proc pins_archive_disco {acc} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq"
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set to [xsearch $st -get @to]
        if {$to eq ""} { set to $acc }
        $::_client conn feed [j iq -type result -from $to -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category account -type registered
                foreach f {urn:xmpp:mam:2 urn:xmpp:mam:2#extended} { j feature -var $f }
            }
        }]
    }
}

# The newest archive query written, or "".
proc pins_mam_query {} {
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set q $st }
    }
    return $q
}

test pins-unresolved-asked-of-the-archive {a pin naming a message not stored here waits for the catch-up, is then asked of the chat's archive by its ids, once; what the archive brings resolves it and tells it} \
    {*}$pins_env -body {
        # Kept from before (another device's pin), the stream not up yet.
        pins_remote {{alice@example.com {{s-old o-old}}}}
        $::_client conn configure -bound-jid $acc/res
        $::_client conn fire_ready 0
        pins_archive_disco $acc
        set catchup [pins_mam_query]
        $::_client conn clear
        set during [pins_mam_asks]
        # The catch-up ends with nothing new: the sync settles.
        $::_client conn feed [j iq -type result -from $acc -id [xsearch $catchup -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        pins_archive_disco $acc
        set settled [pins_mam_asks]
        # A second list naming it again asks nothing more.
        pins_remote {{alice@example.com {{s-old o-old}}}}
        set asks [pins_mam_asks]
        set q [pins_mam_query]
        set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
        set ::pinEvents {}
        $::_client conn feed [j message -from $acc {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id s-old {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-01-01T10:00:00Z
                    j message -type chat -id o-old -from alice@example.com/phone -to $acc {
                        j body -body "an old one"
                    }
                }
            }
        }]
        $::_client conn feed [j iq -type result -from $acc -id [xsearch $q -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        set p [lindex [tacky chats pinned_messages -acc $acc -jid alice@example.com] 0]
        list $during $settled $asks [expr {[dict get $p timestamp] > 0}] $::pinEvents
    } -result {{} {{{} {s-old o-old}}} {{{} {s-old o-old}}} 1 {{alice@example.com s-old}}}
