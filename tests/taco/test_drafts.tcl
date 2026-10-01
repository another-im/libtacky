# Tests for drafts synced over PEP (chatsync.tcl, NOTIFY.md 3): publish on
# change only, retraction, the event and the row fields, a remote draft
# applied when newer, `message send` clearing the draft. The account comes
# up with an OMEMO identity, so what it publishes is sealed to this device
# (test_drafts_sealed.tcl has the sealing itself); the items fed in from
# "another device" are the plaintext :0 ones older clients still write.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_DRAFT urn:another-im:drafts:0

set drafts_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::draft_events {}
    tacky listen chats <Draft> {apply {{ev} {
        lappend ::draft_events [list [dict get $ev -jid] [dict get $ev -text] \
            [expr {[dict get $ev -ts] > 0}]]
    }}}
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
            set draft [lindex [xsearch $st pubsub publish item draft] 0]
            lappend out [list publish $id [::drafts_h::open $id $draft $me]]
        } elseif {[xsearch $st pubsub retract -get @node] eq $::NS_DRAFT} {
            lappend out [list retract [xsearch $st pubsub retract item -get @id] ""]
        }
    }
    return $out
}

proc draft_remote {jid text {stamp ""}} {
    if {$stamp eq ""} {
        set stamp [clock format [expr {[clock seconds] + 5}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    }
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_DRAFT {
                j item -id $jid {
                    j draft -ns $::NS_DRAFT -ts $stamp {
                        j body -body $text
                    }
                }
            }
        }
    }]
}

proc draft_remote_retract {jid} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_DRAFT {
                j retract -id $jid
            }
        }
    }]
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

test draft-item-shape {the item is keyed by the chat JID, private, with an RFC 3339 stamp} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        set st [lindex [$::_client conn get_written] end]
        set fields {}
        xsearch $st pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set stamp [xsearch $st pubsub publish item draft -get @ts]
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
                                j draft -ns $::NS_DRAFT -ts 2030-01-01T00:00:00Z {
                                    j body -body "from the server"
                                }
                            }
                        }
                    }
                }]
            }
        }
        list $asked [draft_texts]
    } -result {1 {carol@example.com {from the server}}}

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
        set stamp ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $::NS_DRAFT} {
                set stamp [xsearch $st pubsub publish item draft -get @ts]
            }
        }
        $::_client message send -chat alice@example.com -body "on its way"
        # The publish's own notification, with the stamp it went out with,
        # lands now.
        draft_remote alice@example.com "on its way" $stamp
        set afterEcho [draft_texts]
        # A draft another device writes later still arrives.
        draft_remote alice@example.com "from the phone"
        list $afterEcho [draft_texts]
    } -result {{} {alice@example.com {from the phone}}}

test drafts-node-purge-clears-every-draft \
    {a purge of the drafts node from our own account clears every draft here without retracting anything} \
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
    } -result {{} {}}

# The stamp a draft carries, as an item would: the second and its microseconds.
proc draft_remote_us {jid text secs usec} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_DRAFT {
                j item -id $jid {
                    j draft -ns $::NS_DRAFT \
                            -ts [clock format $secs -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] \
                            -usec $usec {
                        j body -body $text
                    }
                }
            }
        }
    }]
}

test draft-item-carries-its-microseconds \
    {the published item carries the microseconds within its second beside the RFC 3339 stamp} \
    {*}$drafts_env -body {
        $::_client conn clear
        tacky chats draft -acc $acc -jid alice@example.com -text "hello"
        set st [lindex [$::_client conn get_written] end]
        set ts [dict get [tacky chats drafts -acc $acc] alice@example.com ts]
        set node [xsearch $st pubsub publish item draft -get node]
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
        $::_client conn feed [j message -from mallory@example.com -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NS_DRAFT {
                    j item -id alice@example.com {
                        j draft -ns $::NS_DRAFT -ts 2030-01-01T00:00:00Z {
                            j body -body "planted"
                        }
                    }
                }
            }
        }]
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
