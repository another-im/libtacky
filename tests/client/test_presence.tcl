# Unit tests for tacky_presence (per-resource presence, XEP-0319, XEP-0115)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set presence_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# The disco#info a contact's caps hash resolves to.
proc disco_query {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category pubsub -type pep
        j identity -category client -type phone -name Conversations
        j feature -var urn:xmpp:omemo:2
        j feature -var urn:xmpp:receipts
    }
}

proc caps_ver {} {
    c.caps HashDiscoQuery [disco_query]
}

# Available presence, optionally idle and/or advertising caps.
proc presence_available {from args} {
    set opts [dict merge {since "" ver "" node http://conversations.im} $args]
    set since [dict get $opts since]
    set ver [dict get $opts ver]
    set node [dict get $opts node]
    j presence -from $from {
        j show -body away
        j priority -body 3
        if {$since ne ""} {
            j idle -ns urn:xmpp:idle:1 -since $since
        }
        if {$ver ne ""} {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 \
                -node $node -ver $ver
        }
    }
}

# Answer the disco#info query the last presence provoked.
proc answer_disco {from} {
    set id [xsearch [lindex [c.conn get_written] end] -get @id]
    c.conn feed [j iq -type result -from $from -id $id {
        j #as-is [disco_query]
    }]
}

test presence-resource-cap {resources past the cap are dropped, not tracked} \
    {*}$presence_common -body {
        set ::tacky_presence::MaxResources 3
        try {
            for {set i 0} {$i < 6} {incr i} {
                c.conn feed [presence_available peer@example.com/res$i]
            }
            dict size [c presence resources -jid peer@example.com]
        } finally {
            set ::tacky_presence::MaxResources 50
        }
    } -result 3

# S26 (the audit of 2026-10-08): JIDs nothing vouches for are tracked up to
# MaxStrangers; past it a new one is not, a roster contact always is, and a
# stranger that goes unavailable makes room.
test presence-stranger-cap {presence from strangers past the cap is not tracked; contacts are; an unavailable stranger frees its slot} \
    {*}$presence_common -body {
        set saved $::tacky_presence::MaxStrangers
        set ::tacky_presence::MaxStrangers 3
        try {
            c roster StoreItem [j item -jid friend@example.com -subscription both]
            for {set i 0} {$i < 5} {incr i} {
                c.conn feed [presence_available s$i@example.com/r]
            }
            c.conn feed [presence_available friend@example.com/r]
            set first [lmap i {0 1 2 3 4} {c presence is_online -jid s$i@example.com}]
            set friend [c presence is_online -jid friend@example.com]
            c.conn feed [j presence -type unavailable -from s0@example.com/r]
            c.conn feed [presence_available s4@example.com/r]
            list $first $friend [c presence is_online -jid s4@example.com]
        } finally {
            set ::tacky_presence::MaxStrangers $saved
        }
    } -result {{1 1 1 0 0} 1 1}

test presence-room-occupant-is-not-a-resource {a room occupant's presence is the room's (muc.tcl), not a device of a contact} \
    {*}$presence_common -body {
        set events {}
        tacky listen presence <Changed> {apply {{ev} { lappend ::events $ev }}}
        c.conn feed [j presence -from room@muc.example.com/alice {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role participant
            }
        }]
        list [c presence is_online -jid room@muc.example.com] \
            [dict size [c presence resources -jid room@muc.example.com]] \
            [llength $events]
    } -result {0 0 0}

test presence-idle-since {XEP-0319 idle timestamp lands as microseconds} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone \
            since 2026-08-15T10:00:00Z]
        dict get [c presence get -jid peer@example.com] idle_since
    } -result [ParseTimestamp 2026-08-15T10:00:00Z]

test presence-idle-absent {a resource that claims no idle time reports 0} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone]
        dict get [c presence get -jid peer@example.com] idle_since
    } -result 0

test presence-idle-unparsable {a malformed idle timestamp reports 0, not ""} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone since yesterday]
        dict get [c presence get -jid peer@example.com] idle_since
    } -result 0

test presence-idle-xep0256 {an older client's XEP-0256 seconds count back from now} \
    {*}$presence_common -body {
        c.conn feed [j presence -from peer@example.com/pc {
            j query -ns jabber:iq:last -seconds 600
        }]
        set idle [dict get [c presence get -jid peer@example.com] idle_since]
        expr {abs(([clock microseconds] - $idle) - 600000000) < 5000000}
    } -result 1

test presence-idle-across-resources {the contact's idle time: the newest a resource reports; an available one reporting none makes it 0} \
    {*}$presence_common -body {
        c.conn feed [j presence -from peer@example.com/phone {
            j show -body away
            j idle -ns urn:xmpp:idle:1 -since 2026-08-15T10:00:00Z
        }]
        c.conn feed [j presence -from peer@example.com/pc {
            j idle -ns urn:xmpp:idle:1 -since 2026-08-15T12:00:00Z
        }]
        set newest [c presence idle -jid peer@example.com]
        c.conn feed [j presence -from peer@example.com/tablet { j show -body xa }]
        set xa [c presence idle -jid peer@example.com]
        c.conn feed [j presence -from peer@example.com/web]
        list [expr {$newest == [ParseTimestamp 2026-08-15T12:00:00Z]}] \
            [expr {$xa == $newest}] [c presence idle -jid peer@example.com] \
            [c presence idle -jid nobody@example.com]
    } -result {1 1 0 0}

test presence-changed-carries-idle {<Changed> carries the contact's idle time} \
    {*}$presence_common -body {
        set ::evs {}
        tacky listen presence <Changed> {apply {{ev} { lappend ::evs [dict get $ev -idle_since] }}}
        c.conn feed [j presence -from peer@example.com/phone {
            j idle -ns urn:xmpp:idle:1 -since 2026-08-15T10:00:00Z
        }]
        expr {[lindex $::evs end] == [ParseTimestamp 2026-08-15T10:00:00Z]}
    } -result 1

test presence-priority-not-an-integer-is-zero {a priority that is not an integer in -128..127 reports 0, so the int the wire promises is an int} \
    {*}$presence_common -body {
        set out {}
        foreach p {high 1e9 300 -129 0x10 "" " +5 "} {
            c.conn feed [j presence -from peer@example.com/phone {
                j priority -body $p
            }]
            lappend out [dict get [c presence resources -jid peer@example.com] phone priority]
        }
        c.conn feed [j presence -from peer@example.com/phone { j priority -body -128 }]
        lappend out [dict get [c presence resources -jid peer@example.com] phone priority]
    } -result {0 0 0 0 0 0 5 -128}

test presence-client-resolves {client details fill in once disco answers} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone ver [caps_ver]]
        set pending [dict get [c presence resources -jid peer@example.com] \
            phone client]
        answer_disco peer@example.com/phone
        set resolved [dict get [c presence resources -jid peer@example.com] \
            phone client]
        list $pending [dict get $resolved name] [dict get $resolved type] \
            [dict get $resolved node] [dict get $resolved features]
    } -result {{} Conversations phone http://conversations.im {urn:xmpp:omemo:2 urn:xmpp:receipts}}

test presence-client-none {a resource advertising no caps keeps client empty} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone]
        dict get [c presence resources -jid peer@example.com] phone client
    } -result {}

test presence-caps-resolved-notifies {a late disco reply re-announces the JID} \
    {*}$presence_common -body {
        set ::presence_changed {}
        tacky listen presence <Changed> {apply {{ev} {
            lappend ::presence_changed [dict getdef $ev -jid ""]
        }}}
        c.conn feed [presence_available peer@example.com/phone ver [caps_ver]]
        set beforeReply $::presence_changed
        answer_disco peer@example.com/phone
        list $beforeReply $::presence_changed
    } -result {peer@example.com {peer@example.com peer@example.com}}

test presence-unavailable-one-resource {going offline drops only that resource} \
    {*}$presence_common -body {
        c.conn feed [presence_available peer@example.com/phone ver [caps_ver]]
        answer_disco peer@example.com/phone
        c.conn feed [presence_available peer@example.com/desktop]
        c.conn feed [j presence -from peer@example.com/phone -type unavailable]
        set left [c presence resources -jid peer@example.com]
        list [dict keys $left] [dict get $left desktop client]
    } -result {desktop {}}

test presence-resourceless-is-online {a bare JID's presence (a gateway's or a component's, no resource) reports it online, not offline} \
    {*}$presence_common -body {
        c.conn feed [presence_available telegram.example]
        dict get [c presence get -jid telegram.example] show
    } -result away

test presence-resourceless-unavailable-clears {unavailable from the bare JID takes its resourceless presence away} \
    {*}$presence_common -body {
        c.conn feed [presence_available telegram.example]
        c.conn feed [j presence -from telegram.example -type unavailable]
        dict get [c presence get -jid telegram.example] show
    } -result offline

test presence-offline-shape {an unknown JID reports the full offline shape} \
    {*}$presence_common -body {
        c presence get -jid stranger@example.com
    } -result {show offline status "" priority 0 idle_since 0 client_form "" client {}}

# -- our own presence ----------------------------------------------------------
# `presence set` keeps the show, status and priority (per client and in the
# account's settings), sends them on a live stream, and the bind sends the
# stored ones; <Own> announces every set, <Changed> carries the peer's show
# and status so a host needs no `get` after it.

set capsNs http://jabber.org/protocol/caps

# The one presence stanza the mock saw last, as {type show status priority caps?}.
# A set made while the link is down is kept for the bind -- and a resumed
# stream has no bind: it goes out on
# <Resumed>, once, and a resume with nothing set writes nothing.
proc own_presences_written {} {
    lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] ne ""} continue
        list [xsearch $st show -get body] [xsearch $st status -get body]
    }
}

# The last presence of our own written on $conn (none to anyone in
# particular), "" for none: a fresh bind writes the modules' deferred
# requests after it (client.tcl OnReady), so it is not the last stanza.
proc last_own_presence {{conn c.conn}} {
    set out ""
    foreach st [$conn get_written] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} { set out $st }
    }
    return $out
}

proc own_presence_shape {} {
    set st [last_own_presence]
    if {$st eq "" || [dict get $st tag] ne "presence"} { return "no presence written" }
    list [xsearch $st -get @type] [xsearch $st show -get body] \
        [xsearch $st status -get body] [xsearch $st priority -get body] \
        [expr {[xsearch $st c -ns $::capsNs -get @ver] ne ""}]
}

test presence-own-default {a fresh client is available with no text and priority 0} \
    {*}$presence_common -body {
        c presence own
    } -result {show available status {} priority 0 idle_since 0 follow_mood 1 explicit_status {}}

test presence-set-writes-the-stanza {set on a live stream sends show, status, priority and the caps node} \
    {*}$presence_common -body {
        c.conn fire_state connected
        c.conn clear
        c presence set -show away -status "at lunch" -priority 5
        own_presence_shape
    } -result {{} away {at lunch} 5 1}

test presence-set-numeric-looking-status-verbatim {a status that reads as a number is sent as written} \
    {*}$presence_common -body {
        c.conn fire_state connected
        lmap status {0x10 007 1e5 NaN} {
            c presence set -show away -status $status
            lindex [own_presence_shape] 2
        }
    } -result {0x10 007 1e5 NaN}

test presence-set-available-omits-show {available is no <show/>, an empty status no <status/>} \
    {*}$presence_common -body {
        c.conn fire_state connected
        c presence set -show away -status "gone"
        c.conn clear
        c presence set -show available -status ""
        set st [lindex [c.conn get_written] end]
        list [own_presence_shape] [xsearch $st show -get node] [xsearch $st status -get node]
    } -result {{{} {} {} {} 1} {} {}}

test presence-set-offline-sends-nothing {set with no stream up is kept for the bind, not written} \
    {*}$presence_common -body {
        c.conn clear
        c presence set -show dnd -status "busy"
        list [llength [c.conn get_written]] [c presence own]
    } -result {0 {show dnd status busy priority 0 idle_since 0 follow_mood 0 explicit_status busy}}

test presence-set-keeps-what-is-omitted {an omitted -status or -priority keeps the current one} \
    {*}$presence_common -body {
        c presence set -show away -status "back soon" -priority 3
        c presence set -show chat
        c presence own
    } -result {show chat status {back soon} priority 3 idle_since 0 follow_mood 0 explicit_status {back soon}}

test presence-set-rejects-a-bad-show {a show outside RFC 6121's five is an error and changes nothing} \
    {*}$presence_common -body {
        set err [catch {c presence set -show busy} msg]
        set err2 [catch {c presence set -show away -priority 300} msg2]
        list $err [string match "*-show*" $msg] $err2 [string match "*-priority*" $msg2] \
            [c presence own]
    } -result {1 1 1 1 {show available status {} priority 0 idle_since 0 follow_mood 1 explicit_status {}}}

test presence-set-emits-own {every set announces <Own> with show, status and priority} \
    {*}$presence_common -body {
        set ::own_events {}
        tacky listen presence <Own> {apply {{ev} {
            lappend ::own_events [list [dict get $ev -show] [dict get $ev -status] \
                [dict get $ev -priority]]
        }}}
        c presence set -show xa -status "away for a while" -priority -1
        set ::own_events
    } -result {{xa {away for a while} -1}}

test presence-own-persists-across-clients {the own presence set on one client comes back on a fresh client sharing the store} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create pstore} \
        -extra-cleanup {catch {c2 destroy}; catch {c1 destroy}; pstore destroy}] \
    -body {
        tacky_client create c1 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c1 presence set -show dnd -status "recording" -priority 7
        c1 destroy

        tacky_client create c2 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c2 presence own
    } -result {show dnd status recording priority 7 idle_since 0 follow_mood 0 explicit_status recording}

test presence-own-garbage-settings-fall-back {a stored show outside the five or a priority outside -128..127 (another build's, a hand-edited store) comes back as the default, and the bind presence is the bare one} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create pstore} \
        -extra-cleanup {catch {c2 destroy}; catch {c1 destroy}; pstore destroy}] \
    -body {
        tacky_client create c1 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c1 setting set -key presence_show -value invisible
        c1 setting set -key presence_status -value "kept"
        c1 setting set -key presence_priority -value 999
        c1 destroy

        tacky_client create c2 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c2.conn configure -bound-jid user@test.example.com/res
        c2.conn clear
        c2.conn fire_ready 0
        set st [last_own_presence c2.conn]
        list [c2 presence own] [xsearch $st show -get node] [xsearch $st priority -get body]
    } -result {{show available status kept priority 0 idle_since 0 follow_mood 0 explicit_status kept} {} {}}

test presence-bound-sends-the-stored-presence {a fresh session sends the stored show and status with the caps node} \
    {*}$presence_common -body {
        c presence set -show xa -status "afk"
        c.conn configure -bound-jid user@test.example.com/res
        c.conn clear
        c.conn fire_ready 0
        list [llength [own_presences_written]] [own_presence_shape]
    } -result {1 {{} xa afk {} 1}}

test presence-bound-default-is-bare {with nothing set the bind presence is the bare one: no show, no status, the caps node} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn clear
        c.conn fire_ready 0
        set st [last_own_presence]
        list [own_presence_shape] [xsearch $st show -get node] [xsearch $st status -get node]
    } -result {{{} {} {} {} 1} {} {}}

test presence-changed-carries-show-and-status {<Changed> says the best resource's show and status, offline once it is gone} \
    {*}$presence_common -body {
        set ::changed {}
        tacky listen presence <Changed> {apply {{ev} {
            lappend ::changed [list [dict getdef $ev -jid ""] \
                [dict getdef $ev -show ""] [dict getdef $ev -status ""]]
        }}}
        c.conn feed [j presence -from peer@example.com/phone {
            j show -body away
            j status -body brb
        }]
        c.conn feed [j presence -from peer@example.com/phone -type unavailable]
        set ::changed
    } -result {{peer@example.com away brb} {peer@example.com offline {}}}

test presence-set-during-a-blip-goes-out-on-resume {set while the link waits is written when the stream resumes, and not again on the next resume} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_state connected
        c.conn fire_state waiting
        c.conn clear
        c presence set -show away -status "on the train"
        set whileDown [own_presences_written]
        c.conn fire_ready 1
        set onResume [own_presences_written]
        c.conn fire_state waiting
        c.conn clear
        c.conn fire_ready 1
        list $whileDown $onResume [own_presences_written] [c presence own]
    } -result {{} {{away {on the train}}} {} {show away status {on the train} priority 0 idle_since 0 follow_mood 0 explicit_status {on the train}}}

test presence-set-before-a-fresh-bind-is-not-sent-twice {a set while down that the bind then sends is not sent again on a later resume} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_state waiting
        c presence set -show dnd -status "busy"
        c.conn clear
        c.conn fire_ready 0
        set atBind [own_presences_written]
        c.conn fire_state waiting
        c.conn clear
        c.conn fire_ready 1
        list $atBind [own_presences_written]
    } -result {{{dnd busy}} {}}

# -- XEP-0153 on our own presence, and a contact's photo hash --------------------

package require sha1

# The <x xmlns='vcard-temp:x:update'/> of the last own presence written:
# none | not-ready (no <photo/>) | the photo's body.
proc own_photo {} {
    set st ""
    foreach s_ [c.conn get_written] {
        if {[dict get $s_ tag] eq "presence" && [xsearch $s_ -get @to] eq ""} { set st $s_ }
    }
    if {$st eq ""} { return "no presence" }
    set x [xsearch $st x -ns vcard-temp:x:update]
    if {$x eq ""} { return none }
    if {[xsearch $st x -ns vcard-temp:x:update photo] eq ""} { return not-ready }
    return [list photo [xsearch $st x -ns vcard-temp:x:update photo -get body]]
}

proc own_vcard_answer {children} {
    foreach iq [c.conn get_written] {
        if {[xsearch $iq vCard -ns vcard-temp] ne "" && [xsearch $iq -get @type] eq "get"} { set req $iq }
    }
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j vCard -ns vcard-temp { foreach c_ $children { j #as-is $c_ } }
    }]
    update idletasks
}

test presence-own-bind-says-not-ready-before-the-vcard \
    {before the vCard is read our presence carries an empty vcard-temp:x:update (XEP-0153 §4.1: not ready to say)} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn clear
        c.conn fire_ready 0
        own_photo
    } -result not-ready

test presence-own-photo-hash-goes-out-once-the-vcard-is-read \
    {once our vCard is read our presence is sent again with the SHA-1 of its PHOTO, and a vCard with no photo says an empty <photo/>} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_state connected
        c.conn fire_ready 0
        own_vcard_answer [list [j FN -body Me] \
            [j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 "pixels"] }]]
        set with [own_photo]
        c vcard clear_photo
        c.conn feed [j iq -type result -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        list [expr {$with eq [list photo [::sha1::sha1 -hex pixels]]}] [own_photo]
    } -result {1 {photo {}}}

test presence-own-photo-unchanged-sends-nothing-more \
    {reading the same vCard photo again does not send our presence again} \
    {*}$presence_common -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_state connected
        c.conn fire_ready 0
        set photo [list [j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 "pixels"] }]]
        own_vcard_answer $photo
        c.conn clear
        c vcard set_nick -nick Me
        # set_nick reads the vCard again first: the same photo.
        own_vcard_answer $photo
        c.conn feed [j iq -type result -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        own_photo
    } -result {no presence}

# PA2 L12 (the protocol audit of 2026-11-19): XEP-0153 §4.2, a hash from an
# earlier session is not said before this session's vCard answers.
test presence-own-photo-hash-waits-for-each-sessions-vcard \
    {a client built anew over the store, and a fresh session of the same client, bind with an empty vcard-temp:x:update and say the hash once this session's vCard answers} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create pstore} \
        -extra-cleanup {catch {c2 destroy}; catch {c1 destroy}; pstore destroy}] \
    -body {
        set photo [list [j PHOTO { j TYPE -body image/png; j BINVAL -body [binary encode base64 "pixels"] }]]
        set out {}
        foreach c_ {c1 c2} {
            tacky_client create $c_ -store pstore \
                -host test.example.com -port 5222 \
                -username user -password pass -resource res
            $c_.conn configure -bound-jid user@test.example.com/res
            foreach round {1 2} {
                $c_.conn clear
                $c_.conn fire_ready 0
                set bind [last_own_presence $c_.conn]
                foreach iq [$c_.conn get_written] {
                    if {[xsearch $iq vCard -ns vcard-temp] ne "" && [xsearch $iq -get @type] eq "get"} { set req $iq }
                }
                $c_.conn clear
                $c_.conn feed [j iq -type result -id [xsearch $req -get @id] {
                    j vCard -ns vcard-temp { foreach p_ $photo { j #as-is $p_ } }
                }]
                update idletasks
                lappend out [list [expr {[xsearch $bind x -ns vcard-temp:x:update] ne ""}] \
                    [xsearch $bind x -ns vcard-temp:x:update photo] \
                    [expr {[xsearch [last_own_presence $c_.conn] x -ns vcard-temp:x:update photo -get body]
                        eq [::sha1::sha1 -hex pixels]}]]
            }
            $c_ destroy
        }
        set out
    } -result {{1 {} 1} {1 {} 1} {1 {} 1} {1 {} 1}}

# PA2 M6: RFC 6121 §4.3.2, a server need not tell who went offline while we
# had no session.
test presence-a-fresh-session-forgets-the-last-sessions-contacts \
    {a fresh session (not a resume) drops every contact's presence before the bind, with <Changed> -action clear, and a resume keeps it} \
    {*}$presence_common -body {
        set ::events {}
        tacky listen presence <Changed> {apply {{ev} {
            if {[dict getdef $ev -action ""] eq "clear"} { lappend ::events clear }
        }}}
        c roster StoreItem [j item -jid friend@example.com -subscription both]
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        set ::events {}
        c.conn feed [presence_available friend@example.com/phone]
        c.conn feed [presence_available stranger@example.com/x]
        c.conn fire_state waiting
        c.conn fire_ready 1
        set resumed [list [c presence is_online -jid friend@example.com] $::events]
        c.conn fire_state waiting
        c.conn fire_ready 0
        set fresh [list [c presence is_online -jid friend@example.com] \
            [c presence is_online -jid stranger@example.com] \
            [dict size [c presence resources -jid friend@example.com]] $::events]
        c.conn fire_ready 0
        list $resumed $fresh $::events
    } -result {{1 {}} {0 0 0 clear} clear}

test presence-contact-photo-hash-asks-for-the-vcard \
    {a contact's presence with a vcard-temp:x:update photo hash makes a shown contact's vCard be fetched} \
    {*}$presence_common -body {
        c roster StoreItem [j item -jid alice@example.com -subscription both]
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [j presence -from alice@example.com/phone {
            j x -ns vcard-temp:x:update { j photo -body [::sha1::sha1 -hex pixels] }
        }]
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq -get @to] [xsearch $iq vCard -get ns]
    } -result {alice@example.com vcard-temp}

test presence-stranger-photo-hash-fetches-nothing \
    {a photo hash in the presence of someone not in the roster asks for no vCard} \
    {*}$presence_common -body {
        c avatar visible -jid mallory@example.com
        c.conn clear
        c.conn feed [j presence -from mallory@example.com/x {
            j x -ns vcard-temp:x:update { j photo -body [::sha1::sha1 -hex pixels] }
        }]
        llength [lmap s [c.conn get_written] {
            if {[xsearch $s vCard -get ns] eq ""} continue
            set s
        }]
    } -result 0

# -- XEP-0319: our own idle, and a peer's --------------------------------------------

test presence-set-idle-sends-idle-since \
    {set_idle sends our presence with <idle xmlns='urn:xmpp:idle:1' since/>, and 0 takes it away} \
    {*}$presence_common -body {
        c.conn fire_state connected
        c.conn clear
        set t [clock scan 2026-09-30T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c presence set_idle -since [expr {$t * 1000000 + 250000}]
        set st [lindex [c.conn get_written] end]
        set idle [xsearch $st idle -ns urn:xmpp:idle:1 -get @since]
        set own [dict get [c presence own] idle_since]
        c presence set_idle -since 0
        set st2 [lindex [c.conn get_written] end]
        list $idle [expr {$own == $t * 1000000}] \
            [llength [xsearch $st2 idle -ns urn:xmpp:idle:1]] [dict get [c presence own] idle_since]
    } -result {2026-09-30T10:00:00Z 1 0 0}

test presence-set-idle-in-the-future-is-now \
    {set_idle with a time ahead of the clock says now} \
    {*}$presence_common -body {
        c presence set_idle -since [expr {([clock seconds] + 3600) * 1000000}]
        expr {abs([dict get [c presence own] idle_since] / 1000000 - [clock seconds]) <= 1}
    } -result 1

test presence-set-idle-rejects-garbage \
    {set_idle refuses a -since that is not microseconds} \
    {*}$presence_common -body {
        list [catch {c presence set_idle -since yesterday}] [catch {c presence set_idle -since -5}]
    } -result {1 1}

test presence-peer-idle-in-the-future-is-now \
    {a peer's idle since ahead of our clock is taken as now} \
    {*}$presence_common -body {
        set future [clock format [expr {[clock seconds] + 86400}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c.conn feed [presence_available peer@example.com/phone since $future]
        set got [dict get [c presence get -jid peer@example.com] idle_since]
        expr {$got <= [clock microseconds] && $got > [clock microseconds] - 5000000}
    } -result 1

test presence-advertises-idle \
    {urn:xmpp:idle:1 is among our disco#info features} \
    {*}$presence_common -body {
        expr {"urn:xmpp:idle:1" in [xsearch [c caps BuildQueryNode] feature -gather @var]}
    } -result 1
