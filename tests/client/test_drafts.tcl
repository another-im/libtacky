# Tests for drafts synced over PEP (chatsync.tcl): publish on
# change only, retraction, the event and the row fields, a remote draft
# applied when newer, `message send` clearing the draft. The account comes
# up with an OMEMO identity, so what it publishes is sealed to this device
# (test_drafts_sealed.tcl has the sealing itself); the items fed in from
# "another device" are sealed to this one and signed by a second device of
# the account, the phone (777), whose identity the client holds.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_DRAFT https://ns.another.im/drafts/0

set drafts_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::draft_events {}
    tacky listen chats <Draft> {apply {{ev} {
        lappend ::draft_events [list [dict get $ev -jid] [dict get $ev -text] \
            [expr {[dict get $ev -ts] > 0}]]
    }}}
    set ::phone [::drafts_h::other $::acc 777]
    ::drafts_h::up $::_client $::acc laptop
    $::_client conn clear
} -extra-cleanup {
    ::drafts_h::cleanup
}]

# {kind id text} per pubsub IQ written for the drafts node: publish|retract,
# a published draft opened with this device's own drafts key.
proc draft_iqs {} {
    set out {}
    set me [::drafts_h::self $::_client]
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_DRAFT} {
            set id [xsearch $st pubsub publish item -get @id]
            set draft [lindex [dict get [lindex [xsearch $st pubsub publish item] 0] children] 0]
            lappend out [list publish $id [::drafts_h::open $id $draft $me]]
        } elseif {[xsearch $st pubsub retract -get @node] eq $::NS_DRAFT} {
            lappend out [list retract [xsearch $st pubsub retract item -get @id] ""]
        }
    }
    return $out
}

# The draft the phone would publish for $jid, stamped $secs and $usec:
# sealed to this device under PTE, signed by the phone. A usec that is not
# 0-999999 goes on the item as given, signed over the whole second, which
# is what a reader counts such a stamp as.
proc draft_from_phone {jid text secs usec} {
    set ts [expr {$secs * 1000000}]
    if {[regexp {^[0-9]{1,6}$} $usec]} { incr ts [scan $usec %d] }
    set draft [::drafts_h::draftFromOther $::_client $::phone $jid $ts $text]
    set inner [::drafts_h::inner $draft]
    dict set inner attrs usec $usec
    return [::drafts_h::withInner $draft $inner]
}

# The item fed as an event, stamped the second and its microseconds.
proc draft_remote_us {jid text secs usec} {
    ::drafts_h::event $::_client $::acc $::NS_DRAFT $jid [draft_from_phone $jid $text $secs $usec]
}

proc draft_remote {jid text {stamp ""}} {
    if {$stamp eq ""} {
        set secs [expr {[clock seconds] + 5}]
    } else {
        set secs [clock scan $stamp -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    }
    draft_remote_us $jid $text $secs 0
}

proc draft_remote_retract {jid} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_DRAFT {
                j retract -id $jid
            }
        }
    }]
    # The burst settles at idle, as drafts_h::event's does.
    update idletasks
}

proc draft_texts {} {
    set out {}
    dict for {jid d} [tacky chats drafts -acc $::acc] { lappend out $jid [dict get $d text] }
    return $out
}

proc draft_ready {} {
    $::_client conn configure -bound-jid $::acc/laptop
    $::_client conn fire_ready 0
    update
}

test draft-publishes-once-per-change {a draft is published, the same text again is not} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        tacky chats draft -acc $acc -jid alice@example.com -text "hello there"
        list [draft_iqs] [draft_texts] $::draft_events
    } -result {{{publish alice@example.com hello} {publish alice@example.com {hello there}}} {alice@example.com {hello there}} {{alice@example.com hello 1} {alice@example.com {hello there} 1}}}

test draft-a-character-xml-cannot-carry-is-left-out-of-the-published-copy \
    {a draft holding U+0001 is kept here as typed and published without it, as a sent body is (interop issue 1, C3.1: the write refused it and the draft never left)} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hi\x01\x02 there"
        list [draft_iqs] [string equal [dict get [draft_texts] alice@example.com] "hi\x01\x02 there"]
    } -result {{{publish alice@example.com {hi there}}} 1}

test draft-item-shape {the item is keyed by the chat JID, private, with an RFC 3339 stamp} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        set st [lindex [$::_client conn get_written] end]
        set fields {}
        xsearch $st pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set stamp [xsearch $st pubsub publish item encrypted sealed -get @ts]
        list [dict get $fields pubsub#access_model] [dict get $fields pubsub#max_items] \
            [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} $stamp]
    } -result {whitelist max 1}

test draft-empty-retracts {an empty text retracts the item and clears the draft} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        $::_client conn clear
        set ::draft_events {}
        tacky chats draft -acc $acc -jid alice@example.com -text ""
        tacky chats draft -acc $acc -jid alice@example.com -text ""
        list [draft_iqs] [draft_texts] $::draft_events
    } -result {{{retract alice@example.com {}}} {} {{alice@example.com {} 0}}}

test draft-survives-in-settings {the draft is kept in the account's settings} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid alice@example.com -text "kept"
        lindex [$::_client setting get -key draft:alice@example.com] 1
    } -result {kept}

test draft-chatlist-row-fields {the chat row carries the draft and its stamp} \
    {*}$drafts_env -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body "hi"
        }]
        tacky chats draft -acc $acc -jid alice@example.com -text "typing…"
        set row ""
        foreach e [tacky chatlist get -acc $acc] {
            if {[dict get $e jid] eq "alice@example.com"} { set row $e }
        }
        list [dict get $row draft] [expr {[dict get $row draft_ts] > 0}]
    } -result {typing… 1}

test draft-remote-applied-when-newer {a draft from another device replaces an older local one} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid bob@example.com -text "old"
        $::_client conn clear
        set ::draft_events {}
        draft_remote bob@example.com "typed elsewhere"
        list [draft_texts] $::draft_events [draft_iqs]
    } -result {{bob@example.com {typed elsewhere}} {{bob@example.com {typed elsewhere} 1}} {}}

test draft-remote-older-is-ignored {a remote draft older than the local one is ignored} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        draft_remote bob@example.com "stale" 2001-01-01T00:00:00Z
        draft_texts
    } -result {bob@example.com mine}

test draft-remote-retract-clears {a retraction from another device clears the draft} \
    {*}$drafts_env -body {
        draft_remote bob@example.com "typed elsewhere"
        set ::draft_events {}
        draft_remote_retract bob@example.com
        list [draft_texts] $::draft_events
    } -result {{} {{bob@example.com {} 0}}}

test draft-ready-reads-the-node {connecting reads the drafts node and applies its items} \
    {*}$drafts_env -body {
        $::_client conn clear
        draft_ready
        set asked 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $::NS_DRAFT} {
                set asked 1
                $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -to $acc/laptop {
                    j pubsub -ns http://jabber.org/protocol/pubsub {
                        j items -node $::NS_DRAFT {
                            j item -id carol@example.com {
                                j #as-is [draft_from_phone carol@example.com "from the phone" \
                                    [clock scan 2030-01-01T00:00:00Z -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] 0]
                            }
                        }
                    }
                }]
            }
        }
        list $asked [draft_texts]
    } -result {1 {carol@example.com {from the phone}}}

test draft-send-clears {sending a message clears and retracts the chat's draft} \
    {*}$drafts_env -body {
        draft_ready
        tacky chats draft -acc $acc -jid alice@example.com -text "on its way"
        $::_client conn clear
        $::_client message send -chat alice@example.com -body "on its way"
        list [draft_texts] [draft_iqs]
    } -result {{} {{retract alice@example.com {}}}}


test draft-own-echo-after-send-does-not-return \
    {our own draft's PEP event arriving after the message went does not bring the draft back} \
    {*}$drafts_env -body {
        draft_ready
        tacky chats draft -acc $acc -jid alice@example.com -text "on its way"
        set item ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $::NS_DRAFT} {
                set item [lindex [xsearch $st pubsub publish item encrypted] 0]
            }
        }
        $::_client message send -chat alice@example.com -body "on its way"
        # The publish's own notification, the item as it went out, lands now.
        ::drafts_h::event $::_client $::acc $::NS_DRAFT alice@example.com $item
        set afterEcho [draft_texts]
        # A draft another device writes later still arrives.
        draft_remote alice@example.com "from the phone"
        list $afterEcho [draft_texts]
    } -result {{} {alice@example.com {from the phone}}}

test draft-own-echo-after-a-restart-does-not-return \
    {our own sealed draft read back from the node after the message went and the client started again does not bring the draft back} \
    {*}$drafts_env -body {
        draft_ready
        tacky chats draft -acc $acc -jid alice@example.com -text "on its way"
        set item ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $::NS_DRAFT} {
                set item [lindex [xsearch $st pubsub publish item encrypted] 0]
            }
        }
        $::_client message send -chat alice@example.com -body "on its way"
        # A restart: what was only in memory is gone, the store is read again.
        set [$::_client chatsync info vars Cleared] {}
        $::_client chatsync Load
        # The retraction never reached the server: the next connect reads
        # the item back.
        $::_client chatsync OnDraftResult [j iq -type result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::NS_DRAFT { j item -id alice@example.com { j #as-is $item } }
            }
        }]
        set afterReplay [draft_texts]
        draft_remote alice@example.com "from the phone"
        list $afterReplay [draft_texts]
    } -result {{} {alice@example.com {from the phone}}}

test drafts-node-purge-keeps-what-is-typed-here \
    {a purge of the drafts node, which the server can send unsigned, clears no draft here and retracts nothing: only a newer signed draft or clear of another device replaces what was typed (the audit of 2026-10-26 #25)} \
    {*}$drafts_env -body {
        draft_remote alice@example.com "one"
        draft_remote bob@example.com "two"
        $::_client conn clear
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node $::NS_DRAFT
            }
        }]
        list [draft_texts] [draft_iqs]
    } -result {{alice@example.com one bob@example.com two} {}}

test draft-item-carries-its-microseconds \
    {the published item carries the microseconds within its second beside the RFC 3339 stamp} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        set st [lindex [$::_client conn get_written] end]
        set ts [dict get [tacky chats drafts -acc $acc] alice@example.com ts]
        set node [xsearch $st pubsub publish item encrypted sealed -get node]
        set secs [clock scan [xsearch $node -get @ts] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        list [expr {[xsearch $node -get @usec] == $ts % 1000000}] \
            [expr {$secs == $ts / 1000000}]
    } -result {1 1}

test draft-remote-later-in-the-same-second-wins \
    {a draft another device wrote later within the same second replaces ours} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        set ts [dict get [tacky chats drafts -acc $acc] bob@example.com ts]
        set ::draft_events {}
        draft_remote_us bob@example.com "theirs" [expr {$ts / 1000000}] 999999
        list [draft_texts] $::draft_events
    } -result {{bob@example.com theirs} {{bob@example.com theirs 1}}}

test draft-remote-earlier-in-the-same-second-loses \
    {a draft another device wrote earlier within the same second does not replace ours} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        set ts [dict get [tacky chats drafts -acc $acc] bob@example.com ts]
        set ::draft_events {}
        draft_remote_us bob@example.com "theirs" [expr {$ts / 1000000}] 0
        list [draft_texts] $::draft_events
    } -result {{bob@example.com mine} {}}

test draft-own-echo-with-its-stamp-is-not-applied-again \
    {our own publish coming back with its own stamp emits nothing} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid bob@example.com -text "mine"
        set ts [dict get [tacky chats drafts -acc $acc] bob@example.com ts]
        set ::draft_events {}
        draft_remote_us bob@example.com "mine" [expr {$ts / 1000000}] [expr {$ts % 1000000}]
        list [draft_texts] $::draft_events
    } -result {{bob@example.com mine} {}}

test draft-malformed-microseconds-count-as-none \
    {a usec that is not 0-999999 is ignored and the stamp is its whole second} \
    {*}$drafts_env -body {
        draft_remote_us bob@example.com "theirs" 1900000000 -5
        draft_remote_us carol@example.com "theirs" 1900000000 1234567
        set d [tacky chats drafts -acc $acc]
        list [dict get $d bob@example.com ts] [dict get $d carol@example.com ts]
    } -result {1900000000000000 1900000000000000}

test draft-from-a-contact-is-refused \
    {a drafts-node event from a contact's PEP is dropped: no draft, no event, nothing written} \
    {*}$drafts_env -body {
        $::_client conn clear
        ::drafts_h::event $::_client mallory@example.com $::NS_DRAFT alice@example.com \
            [draft_from_phone alice@example.com "planted" [expr {[clock seconds] + 5}] 0]
        list [draft_texts] $::draft_events [draft_iqs]
    } -result {{} {} {}}

test draft-retract-from-a-contact-is-refused \
    {a contact's retraction on its own drafts node does not clear our draft} \
    {*}$drafts_env -body {
        tacky chats draft -acc $acc -jid alice@example.com -text "mine"
        $::_client conn feed [j message -from mallory@example.com -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_DRAFT { j retract -id alice@example.com }
            }
        }]
        draft_texts
    } -result {alice@example.com mine}

test draft-item-not-a-chat-jid-is-ignored \
    {an item whose id is no chat JID is ignored; a room's ?join id is a chat} \
    {*}$drafts_env -body {
        draft_remote "@@not a jid" "junk"
        draft_remote "" "junk"
        draft_remote room@conference.example.com?join "for the room"
        draft_texts
    } -result {room@conference.example.com?join {for the room}}

# A suspended session's replay brings every edit our other device made of a
# draft, each a notification of the node, in one burst of inbound stanzas:
# only the last of each chat is opened, stored and told, as the burst settles
# (chatsync DraftQueue; the user, 2026-10-21: "even drafts being synced,
# however we interested only in last drafts").
test draft-burst-applies-the-last-of-each-chat \
    {a burst carrying three drafts of one chat and one of another applies only the last of each, once, when it settles} \
    {*}$drafts_env -body {
        set secs [expr {[clock seconds] + 5}]
        set feed {}
        foreach {jid text n} {alice@example.com one 0 alice@example.com two 1
                bob@example.com other 1 alice@example.com three 2} {
            $::_client conn feed [j message -from $::acc -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node $::NS_DRAFT {
                        j item -id $jid { j #as-is [draft_from_phone $jid $text [expr {$secs + $n}] 0] }
                    }
                }
            }]
        }
        set during [list $::draft_events [draft_texts]]
        update idletasks
        list $during [lsort $::draft_events] [lsort -stride 2 [draft_texts]]
    } -result {{{} {}} {{alice@example.com three 1} {bob@example.com other 1}} {alice@example.com three bob@example.com other}}

test draft-burst-retraction-last-wins \
    {a draft then its retraction in one burst leaves no draft and tells nothing of the one retracted} \
    {*}$drafts_env -body {
        set secs [expr {[clock seconds] + 5}]
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_DRAFT {
                    j item -id carol@example.com { j #as-is [draft_from_phone carol@example.com gone $secs 0] }
                }
            }
        }]
        draft_remote_retract carol@example.com
        list $::draft_events [draft_texts]
    } -result {{} {}}
