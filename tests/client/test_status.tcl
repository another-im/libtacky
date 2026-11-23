# Tests for tacky_status (status.tcl): one status per person, set as our
# XEP-0107 mood and mirrored into presence, read as a contact's mood, else
# activity, else the presence status of the device used last that has
# one; the emoji split, the <Changed> event and the chat list's `status`.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_MOOD http://jabber.org/protocol/mood

set status_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::status_events {}
    tacky listen status <Changed> {apply {{ev} {
        lappend ::status_events [list [dict get $ev -jid] [dict get $ev -emoji] \
            [dict get $ev -text] [dict get $ev -source]]
    }}}
}]

proc st_mood_push {from mood {text ""}} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/mood {
                j item -id current {
                    j mood -ns http://jabber.org/protocol/mood {
                        if {$mood ne ""} { j $mood }
                        if {$text ne ""} { j text -body $text }
                    }
                }
            }
        }
    }
}

# An available presence from a full JID: show, status, idle since (ISO).
proc st_presence {from show status {since ""}} {
    j presence -from $from {
        if {$show ne "available"} { j show -body $show }
        if {$status ne ""} { j status -body $status }
        j priority -body 0
        if {$since ne ""} { j idle -ns urn:xmpp:idle:1 -since $since }
    }
}

proc st_last_publish {} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq pubsub publish -get @node] eq $::NS_MOOD} { return $iq }
    }
    return ""
}

proc st_answer {iq} {
    c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com]
    update
}

proc st_last_presence {} {
    foreach st [lreverse [c.conn get_written]] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""
                && [xsearch $st -get @type] eq ""} {
            return $st
        }
    }
    return ""
}

test status-set-publishes-an-undefined-mood-with-the-emoji-and-text {status set publishes <mood><undefined/><text>EMOJI TEXT</text></mood>, nothing of our own} \
    {*}$status_common -body {
        c status set -emoji "🌴" -text "On vacation"
        set iq [st_last_publish]
        set m [lindex [xsearch $iq pubsub publish item mood -ns $::NS_MOOD] 0]
        ::tacky::core::xml::write $m
    } -result "<mood xmlns='http://jabber.org/protocol/mood'><undefined/><text>🌴 On vacation</text></mood>"

test status-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the refused mood under a status set is an error <MethodError> naming status set, never silence} \
    {*}$status_common -body {
        set ::got NONE
        set me [method_errors {
            c status set -text "On vacation" -command {apply {{r} { set ::got $r }}}
            set iq [st_last_publish]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 status set user@test.example.com}

test status-set-goes-into-our-presence-status {once the server has it, our presence <status/> carries the same line, for clients that read only presence} \
    {*}$status_common -body {
        c status set -emoji "🌴" -text "On vacation"
        st_answer [st_last_publish]
        list [xsearch [st_last_presence] status -get body] [dict get [c status get -jid user@test.example.com] emoji] \
            [dict get [c status get -jid user@test.example.com] text] [dict get [c status get -jid user@test.example.com] source]
    } -result {{🌴 On vacation} 🌴 {On vacation} pep}

test status-set-makes-an-explicit-presence-status-follow-again {a device whose presence status was explicit follows the mood again after status set} \
    {*}$status_common -body {
        c presence set -show available -status "old explicit"
        set before [dict get [c presence own] follow_mood]
        c status set -text "Reading"
        st_answer [st_last_publish]
        list $before [dict get [c presence own] follow_mood] [xsearch [st_last_presence] status -get body]
    } -result {0 1 Reading}

test status-set-refuses-a-non-emoji-and-nothing {an -emoji with letters, or neither emoji nor text, is an error and nothing is published} \
    {*}$status_common -body {
        set n [llength [c.conn get_written]]
        set a [catch {c status set -emoji "ab" -text x} e1]
        set b [catch {c status set} e2]
        set c [catch {c status set -emoji "  "} e3]
        list $a $b $c [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 1 1 0}

test status-text-alone-and-emoji-alone {a text without emoji has emoji ""; an emoji alone has text ""} \
    {*}$status_common -body {
        c.conn feed [st_mood_push alice@example.com undefined "Busy today"]
        c.conn feed [st_mood_push bob@example.com undefined "☕"]
        update
        list [c status get -jid alice@example.com] [c status get -jid bob@example.com]
    } -result {{jid alice@example.com emoji {} text {Busy today} source pep expires 0} {jid bob@example.com emoji ☕ text {} source pep expires 0}}

test status-a-leading-word-or-number-is-no-emoji {a first token with letters, digits or plain punctuation stays in the text} \
    {*}$status_common -body {
        c.conn feed [st_mood_push alice@example.com undefined "-- at lunch"]
        c.conn feed [st_mood_push bob@example.com undefined "1 first"]
        update
        list [dict get [c status get -jid alice@example.com] emoji] [dict get [c status get -jid alice@example.com] text] \
            [dict get [c status get -jid bob@example.com] emoji]
    } -result {{} {-- at lunch} {}}

test status-a-joined-emoji-is-one-token {a ZWJ family and a flag are taken whole as the emoji} \
    {*}$status_common -body {
        c.conn feed [st_mood_push alice@example.com undefined "👨‍👩‍👧 home"]
        c.conn feed [st_mood_push bob@example.com undefined "🇪🇪 Tallinn"]
        update
        list [dict get [c status get -jid alice@example.com] emoji] [dict get [c status get -jid bob@example.com] emoji]
    } -result {👨‍👩‍👧 🇪🇪}

test status-a-keycap-is-an-emoji {a keycap (digit, # or * with U+20E3) is taken as the emoji and status set takes it as -emoji (since 1.3.0-rc1); a digit alone or before a word is no emoji} \
    {*}$status_common -body {
        c.conn feed [st_mood_push alice@example.com undefined "1\uFE0F\u20E3 First in line"]
        c.conn feed [st_mood_push bob@example.com undefined "#\u20E3 tag"]
        c.conn feed [st_mood_push carol@example.com undefined "1\uFE0F\u20E3a b"]
        update
        set got [list [dict get [c status get -jid alice@example.com] emoji] [dict get [c status get -jid alice@example.com] text] \
            [dict get [c status get -jid bob@example.com] emoji] [dict get [c status get -jid carol@example.com] emoji]]
        c status set -emoji "*\uFE0F\u20E3" -text "Starred"
        set m [lindex [xsearch [st_last_publish] pubsub publish item mood -ns $::NS_MOOD] 0]
        lappend got [xsearch $m text -get body] [catch {c status set -emoji "12" -text x}]
    } -result [list "1\uFE0F\u20E3" {First in line} "#\u20E3" {} "*\uFE0F\u20E3 Starred" 1]

test status-a-named-mood-without-text-reads-as-its-words {a mood value with no text (another client's) reads as the value in words} \
    {*}$status_common -body {
        c.conn feed [st_mood_push alice@example.com in_love]
        update
        dict get [c status get -jid alice@example.com] text
    } -result {in love}

test status-mood-outranks-every-device-status {a contact's mood is their status whatever their devices' <status/> say} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available "phone text"]
        c.conn feed [st_mood_push alice@example.com undefined "the one"]
        update
        list [dict get [c status get -jid alice@example.com] text] [dict get [c status get -jid alice@example.com] source]
    } -result {{the one} pep}

test status-without-a-mood-the-device-used-last-speaks {with no mood, the presence status of the online device not idle comes before an idle one's, whatever the show} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/desktop chat "desk text" 2020-01-01T00:00:00Z]
        c.conn feed [st_presence alice@example.com/phone away "phone text"]
        update
        list [dict get [c status get -jid alice@example.com] text] [dict get [c status get -jid alice@example.com] source]
    } -result {{phone text} presence}

test status-a-device-without-status-is-passed-over {the device used last saying nothing gives way to the next one that says something (Gajim, Conversations or Monal on another device)} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available ""]
        c.conn feed [st_presence alice@example.com/gajim available "In a meeting" 2020-01-01T00:00:00Z]
        update
        dict get [c status get -jid alice@example.com] text
    } -result {In a meeting}

test status-of-the-more-recently-used-idle-device {between two idle devices the more recently used one's status comes first} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/a available "older" 2020-01-01T00:00:00Z]
        c.conn feed [st_presence alice@example.com/b available "newer" 2021-01-01T00:00:00Z]
        update
        dict get [c status get -jid alice@example.com] text
    } -result {newer}

test status-none-is-all-empty {no mood, no activity and no device status: all '' and no event} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available ""]
        update
        list [c status get -jid alice@example.com] $::status_events
    } -result {{jid alice@example.com emoji {} text {} source {} expires 0} {}}

test status-changed-is-said-once-per-change {a presence status, the same again, a mood over it and its clear each say <Changed> once} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available "first"]
        c.conn feed [st_presence alice@example.com/phone available "first"]
        c.conn feed [st_mood_push alice@example.com undefined "🎧 music"]
        c.conn feed [st_mood_push alice@example.com ""]
        update
        set ::status_events
    } -result {{alice@example.com {} first presence} {alice@example.com 🎧 music pep} {alice@example.com {} first presence}}

test status-presence-statuses-go-with-the-session {a disconnect takes the statuses read from presence, and says so} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available "first"]
        update
        c.presence OnDisconnect
        list [lindex $::status_events end] [dict get [c status get -jid alice@example.com] source]
    } -result {{alice@example.com {} {} {}} {}}

test status-ours-from-another-device {our mood published by another device of ours is our status and an event} \
    {*}$status_common -body {
        c.conn feed [st_mood_push user@test.example.com undefined "🚲 Out riding"]
        update
        list [lindex $::status_events end] [xsearch [st_last_presence] status -get body]
    } -result {{user@test.example.com 🚲 {Out riding} pep} {🚲 Out riding}}

test status-ours-explicit-presence-status-without-a-mood {with no mood our explicit presence status is our status, source presence} \
    {*}$status_common -body {
        c presence set -show away -status "Gone fishing"
        dict get [c status get -jid user@test.example.com] text
    } -result {Gone fishing}

test status-clear-publishes-an-empty-mood {status clear publishes an empty <mood/> and our presence status empties} \
    {*}$status_common -body {
        c status set -text "Reading"
        st_answer [st_last_publish]
        c status clear
        set iq [st_last_publish]
        st_answer $iq
        list [llength [dict get [lindex [xsearch $iq pubsub publish item mood] 0] children]] \
            [xsearch [st_last_presence] status -get body] [dict get [c status get -jid user@test.example.com] source]
    } -result {0 {} {}}

test status-chat-list-row-carries-the-one-status {a contact's chat list row has `status`, and a mood change re-emits it} \
    {*}$status_common -body {
        set ::rows {}
        tacky listen chatlist <Item> {apply {{ev} {
            lappend ::rows [list [dict get $ev -jid] [dict getdef [dict get $ev -item] status ""]]
        }}}
        c.conn feed [st_mood_push alice@example.com undefined "🌴 On vacation"]
        update
        list [lindex $::rows end] [dict get [c.chatlist EntryFor alice@example.com] status]
    } -result {{alice@example.com {🌴 On vacation}} {🌴 On vacation}}

test status-a-peers-presence-status-is-cleaned-and-capped \
    {a contact's presence <status/> loses its controls and bidi or zero-width characters and is cut at 1024 characters, in the status and in its event (the final audit of 2026-10-27, L10)} \
    {*}$status_common -body {
        c.conn feed [st_presence alice@example.com/phone available "a‮cba​\x07 b"]
        update
        set a [dict get [c status get -jid alice@example.com] text]
        c.conn feed [st_presence alice@example.com/phone available [string repeat x 5000]]
        update
        set ev [lindex $::status_events end]
        list $a [string length [dict get [c status get -jid alice@example.com] text]] \
            [string length [lindex $ev 2]]
    } -result {{acba  b} 1024 1024}
