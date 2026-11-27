# A MUX Megolm channel (https://ns.another.im/mux-megolm/0, the MUX
# component's mux-megolm-0.md; tacky/xmpp/modules/mux.tcl's Megolm channels):
# a channel of a MUX room that is a Matrix room on the account's own
# gateway. On the Matrix fixture (matrix_fixture.tcl: juliet's device c, the
# fake gateway at mx.example, bob's devices with real Olm and Megolm) with a
# fake MUX service at mux.capulet.lit: the channel listed, the room joined
# with the invite race, its events live and from the channel's archive, the
# forged results dropped, the leave, the Matrix guests' verbs and what is
# not supported.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::mm {
    variable NS https://ns.another.im/mux/0
    variable MM https://ns.another.im/mux-megolm/0
    variable SVC mux.capulet.lit
    variable ROOM proj@mux.capulet.lit
    variable C proj.sec@mux.capulet.lit
    variable M #proj.sec%capulet.lit@mx.example
    variable ALIAS #proj.sec:capulet.lit
}

# The fake service and the fake room at the gateway, reset per test.
proc ::mm::reset {} {
    variable M
    variable C
    # The channel items of the room's node: {jid C m M requires {..}}.
    set ::mm::Items [list [dict create jid $C m $M requires [list $::mm::MM]]]
    # The archive of C: {id stanza ...}.
    set ::mm::Archive {}
    # The rooms at the gateway that let us in; the presences we sent there.
    set ::mm::Invited {}
    set ::mm::Presences {}
    set ::mm::Asked {}
    set ::mm::RoomId ""
    # Our affiliation in the room, as its <permissions/> say it.
    set ::mm::Affiliation member
}

proc ::mm::up {} {
    ::mm::reset
    ::mxg::up c
    set ::mm::RoomId [::mxg::newRoom $::mm::M 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
}

proc ::mm::item {it} {
    j item -id [dict get $it jid] {
        j conference -ns urn:xmpp:bookmarks:1 -name Secret {
            j extensions {
                j channel -ns $::mm::NS -kind text -position 1
                j requires -ns $::mm::NS { foreach f [dict get $it requires] { j feature -var $f } }
                if {[dict get $it m] ne ""} {
                    j megolm -ns $::mm::MM -jid [dict get $it m] -room !sec:capulet.lit -alias $::mm::ALIAS
                }
            }
        }
    }
}

proc ::mm::answer {s {payload ""}} {
    c conn feed [j iq -type result -id [xsearch $s -get @id] -from [xsearch $s -get @to] -to [::mxg::full c] {
        if {$payload ne ""} { j #as-is $payload }
    }]
}

proc ::mm::refuse {s cond} {
    c conn feed [j iq -type error -id [xsearch $s -get @id] -from [xsearch $s -get @to] -to [::mxg::full c] {
        j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# The MUX service's iqs.
proc ::mm::mux {s} {
    set q [lindex [dict get $s children] 0]
    set to [xsearch $s -get @to]
    lappend ::mm::Asked [list $to $s]
    switch -- [dict get $q ns]/[dict get $q tag] {
        http://jabber.org/protocol/pubsub/pubsub {
            set items [lmap it $::mm::Items { ::mm::item $it }]
            answer $s [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::mm::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name Lobby -autojoin true {
                            j extensions { j channel -ns $::mm::NS -kind text -position 0 }
                        }
                    }
                    foreach it $items { j #as-is $it }
                }
            }]
        }
        https://ns.another.im/mux/0/join {
            answer $s [j joined -ns $::mm::NS {
                j nick -ns http://jabber.org/protocol/nick -body Juliet
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-j
            }]
        }
        https://ns.another.im/mux/0/leave { answer $s }
        https://ns.another.im/mux/0/create {
            answer $s [j created -ns $::mm::NS -room $::mm::ROOM {
                j channel -jid $::mm::ROOM -kind text -name Lobby
            }]
        }
        https://ns.another.im/mux/perm/0/permissions {
            answer $s [j permissions -ns https://ns.another.im/mux/perm/0 -version v1 \
                -affiliation $::mm::Affiliation -allow "send invite"]
        }
        urn:xmpp:mam:2/query { ::mm::mam $s $q }
        https://ns.another.im/mux-megolm/0/members {
            answer $s [j members -ns $::mm::MM {
                j member -user @juliet:capulet.lit -membership join -local 1
                j member -user @bob:matrix.org -membership invite -local 0
                j member -user not-an-mxid -membership join
            }]
        }
        https://ns.another.im/mux-megolm/0/invite - https://ns.another.im/mux-megolm/0/remove { answer $s }
        default { refuse $s feature-not-implemented }
    }
}

proc ::mm::mam {s q} {
    set qid [xsearch $q -get @queryid]
    set after [lindex [xsearch $q set after -get body] 0]
    set out {}
    set on [expr {$after eq ""}]
    foreach {id m} $::mm::Archive {
        if {$on} { lappend out $id $m }
        if {$id eq $after} { set on 1 }
    }
    foreach {id m} $out {
        c conn feed [j message -to [::mxg::full c] -from $::mm::C {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-11-27T10:00:00Z
                    j #as-is $m
                }
            }
        }]
    }
    set first [lindex $out 0]
    set last [lindex $out end-1]
    answer $s [j fin -ns urn:xmpp:mam:2 -complete true {
        j set -ns http://jabber.org/protocol/rsm {
            if {$first ne ""} { j first -body $first; j last -body $last }
        }
    }]
}

# Our iqs: the MUX service's to it, a Matrix room's own ones (beside the
# gateway's protocol) answered as a room that serves none, the rest to the
# fixture.
rename ::mxg::iq ::mxg::fixtureIq
proc ::mxg::iq {cl s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    if {$type in {get set} && [lindex [split [lindex [split $to /] 0] @] end] eq $::mm::SVC} {
        ::mm::mux $s
        return
    }
    if {$type in {get set} && [string match {[#!]*@mx.example*} $to]} {
        set tag [dict get [lindex [dict get $s children] 0] tag]
        if {$tag ni {room-info encryption event-id redact}} {
            ::mm::refuse $s service-unavailable
            return
        }
    }
    ::mxg::fixtureIq $cl $s
}

# Our presences to a room at the gateway: taken in when it invited us (or
# the room is any other), refused registration-required (the gateway's "not
# invited") otherwise; an unavailable one answered in kind.
proc ::mxg::presence {cl s} {
    set to [xsearch $s -get @to]
    if {![string match {[#!]*@mx.example/*} $to]} return
    lappend ::mm::Presences [list $to [xsearch $s -get @type]]
    set room [lindex [split $to /] 0]
    set full [::mxg::full $cl]
    if {[xsearch $s -get @type] eq "unavailable"} {
        $cl conn feed [j presence -from $to -to $full -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member
                j status -code 110
            }
        }]
        return
    }
    if {$room ni $::mm::Invited} {
        $cl conn feed [j presence -from $to -to $full -type error -id [xsearch $s -get @id] {
            j error -type auth {
                j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "You are not invited to this room"
            }
        }]
        return
    }
    $cl conn feed [j presence -from $to -to $full -id [xsearch $s -get @id] {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $full
            j status -code 110
        }
    }]
}

# The gateway's mediated invite to ROOM (from the room's JID, as the
# inviter joined it).
proc ::mm::invite {{room ""}} {
    if {$room eq ""} { set room $::mm::M }
    if {$room ni $::mm::Invited} { lappend ::mm::Invited $room }
    c conn feed [j message -from $room -to juliet@capulet.lit -id inv[incr ::mm::Seq] {
        j x -ns http://jabber.org/protocol/muc#user {
            j invite -from mux@capulet.lit
        }
    }]
    ::mxg::pump
}

# Natively joined to the MUX room; with JOINED the gateway lets us into M.
proc ::mm::joinRoom {{joined 1}} {
    if {$joined} { lappend ::mm::Invited $::mm::M }
    c mux join -room $::mm::ROOM -command {set ::mm::got} -onerror {set ::mm::err}
    ::mxg::pump
}

proc ::mm::joinedM {} {
    expr {![catch {c muc is_joined -jid $::mm::M} j] && $j}
}

# bob's Megolm event in M: {stanza evid}, its room key shared with us
# (SHARE 0: not), from occupant NICK.
proc ::mm::bobEvent {text {share 1} {nick bob:matrix.org} {room ""}} {
    if {$room eq ""} { set room $::mm::M }
    set g [::mxg::peer::outbound BOBPHONEAA $::mm::RoomId $share]
    ::mxg::pump
    set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $::mm::RoomId m.room.message \
        [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr $text]]]]]
    set me [::mxg::peer::id BOBPHONEAA]
    set ev [::mxg::M megolm_event [dict get $me curve25519] BOBPHONEAA [::tacky::olm group id $g] $ct]
    set evid "\$m[incr ::mm::Seq]"
    set st [j message -type groupchat -from $room/$nick -to mux@capulet.lit -id g$::mm::Seq {
        j body -body "Encrypted message (Matrix)"
        j event -ns $::mxg::NS -type m.room.encrypted -id $evid -room $::mm::RoomId -sender @$nick \
            -ts 1764237600000 -body [::mxg::M jtext $ev]
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-[string map {: -} $nick]
    }]
    list $st $evid
}

# The event live in M, to us.
proc ::mm::live {st} {
    c conn feed [dict replace $st attrs [dict merge [dict get $st attrs] [dict create to [::mxg::full c]]]]
    ::mxg::pump
}

proc ::mm::catchUp {} {
    c mux MegolmCatchUp $::mm::M
    ::mxg::pump
}

proc ::mm::bodies {} { ::mxg::bodies c ${::mm::M}?join }

# How many times the MUX room's <permissions/> were asked.
proc ::mm::permAsked {} {
    llength [lsearch -all [lmap a $::mm::Asked { list [lindex $a 0] [dict get [lindex [dict get [lindex $a 1] children] 0] tag] }] [list $::mm::ROOM permissions]]
}

set ::mm::common [::mxg::makeEnv {} {::mm::reset; set ::mm::Seq 0; set ::mm::got ""; set ::mm::err ""}]

# ---- listing -----------------------------------------------------------------------

test mux-megolm-the-channel-list-names-its-matrix-room \
    {a channel item whose <requires/> names mux-megolm/0 is a Megolm channel: megolm, its room's JID, id and alias from the item's <megolm/>; the device advertises the feature once its Matrix device is up} \
    {*}$::mm::common -body {
        ::mm::up
        set ::got ""
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        set ch [lindex $::got 1]
        list [dict get $ch jid] [dict get $ch megolm] [dict get $ch matrix_jid] [dict get $ch matrix_room] \
            [dict get $ch matrix_alias] [dict get [lindex $::got 0] megolm] \
            [expr {$::mm::MM in [dict get [c caps own] features]}] [c mux Missing $::mm::C]
    } -result [list proj.sec@mux.capulet.lit 1 #proj.sec%capulet.lit@mx.example !sec:capulet.lit #proj.sec:capulet.lit 0 1 {}]

test mux-megolm-a-channel-without-a-matrix-device-is-missing-the-feature \
    {before the Matrix device is up (no gateway known): the feature is missing for the channel, which is not joined} \
    {*}$::mm::common -body {
        ::mm::reset
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        list [c mux Missing $::mm::C] [expr {$::mm::MM in [dict get [c caps own] features]}] $::mm::Presences
    } -result [list https://ns.another.im/mux-megolm/0 0 {}]

# ---- the join and the invite race -----------------------------------------------------

test mux-megolm-the-room-join-joins-its-matrix-room \
    {the MUX room's native join reads its channels and joins the Megolm channel's room at the gateway under our Matrix user id; its chat row lives under the MUX room, naming the channel} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        set e [c chatlist EntryFor ${::mm::M}?join]
        list [::mm::joinedM] [lindex $::mm::Presences 0] [c mux MegolmOf $::mm::M] \
            [dict get $e mux_room] [dict get $e mux_channel] [dict get $e mux_megolm] [dict get $e mux_kind]
    } -result [list 1 [list #proj.sec%capulet.lit@mx.example/juliet:capulet.lit ""] \
        {channel proj.sec@mux.capulet.lit room proj@mux.capulet.lit} \
        proj@mux.capulet.lit proj.sec@mux.capulet.lit 1 text]

test mux-megolm-a-join-refused-before-the-invite-is-made-again-on-the-invite \
    {the gateway refuses the join registration-required (the room's mirror has not invited us yet); its mediated invite then is taken up at once: joined, no invitation row or request} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 0
        set before [::mm::joinedM]
        set ::_emitted {}
        ::mm::invite
        list $before [::mm::joinedM] [llength $::mm::Presences] \
            [llength [::mxg::events muc <Invite>]] [llength [c message messagestore rows ${::mm::M}?join]]
    } -result {0 1 2 0 0}

test mux-megolm-the-invite-from-the-rooms-id-jid-is-taken-up-too \
    {the gateway invites from the room's id JID (!id%server@gateway) when the inviter is not in the room: the room the channel names by that id is joined} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 0
        set ::_emitted {}
        lappend ::mm::Invited $::mm::M
        ::mm::invite !sec%capulet.lit@mx.example
        list [::mm::joinedM] [llength [::mxg::events muc <Invite>]]
    } -result {1 0}

test mux-megolm-an-invite-from-a-room-no-mux-room-lists-is-left-to-muc \
    {a mediated invite from a gateway room that no MUX room of ours lists is not taken up: no join, muc's own invitation} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 0
        set ::_emitted {}
        ::mm::invite #other%capulet.lit@mx.example
        list [expr {![catch {c muc is_joined -jid #other%capulet.lit@mx.example} j] && $j}] \
            [lmap p $::mm::Presences { string match #other* [lindex $p 0] }] \
            [llength [::mxg::events muc <Invite>]]
    } -result {0 0 1}

test mux-megolm-a-room-we-are-not-a-member-of-joins-nothing \
    {a channel list read of a MUX room we never joined (no member mark): the room's own <permissions/> are asked, once a stream; they name us none, so no Matrix room is joined, and the gateway's invite to its room is not taken up} \
    {*}$::mm::common -body {
        ::mm::up
        set ::mm::Affiliation none
        lappend ::mm::Invited $::mm::M
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        set ::_emitted {}
        ::mm::invite
        list [::mm::joinedM] [llength $::mm::Presences] [llength [::mxg::events muc <Invite>]] \
            [c mux MegolmMember $::mm::ROOM] [::mm::permAsked]
    } -result {0 0 1 0 1}

test mux-megolm-a-second-device-joins-by-the-rooms-standing \
    {a device of a member that never joined the MUX room itself (the account's other device did) lists its Megolm channel: the room's own <permissions/> name us a member, so the Matrix room is joined and the channel's archive read} \
    {*}$::mm::common -body {
        ::mm::up
        lassign [::mm::bobEvent "said before this device"] st evid
        lappend ::mm::Archive $evid $st
        lappend ::mm::Invited $::mm::M
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        list [::mm::joinedM] [c mux MegolmMember $::mm::ROOM] [::mm::permAsked] [::mm::bodies]
    } -result {1 1 1 {{said before this device}}}

test mux-megolm-a-space-event-asks-the-standing-too \
    {a notification of the room's space node naming a Megolm channel, on a device that does not know its standing there: the room's <permissions/> are asked and the Matrix room joined} \
    {*}$::mm::common -body {
        ::mm::up
        lappend ::mm::Invited $::mm::M
        c pubsub Remember $::mm::ROOM urn:xmpp:spaces:0 mux
        c conn feed [j message -from $::mm::ROOM -to [::mxg::full c] {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 { j #as-is [::mm::item [lindex $::mm::Items 0]] }
            }
        }]
        ::mxg::pump
        list [::mm::joinedM] [::mm::permAsked]
    } -result {1 1}

test mux-megolm-a-fresh-stream-asks-the-standing-of-a-kept-channels-room \
    {a Megolm channel kept from a listing whose room once named us none: a fresh stream asks the room again, and now that it names us a member its Matrix room is joined} \
    {*}$::mm::common -body {
        ::mm::up
        set ::mm::Affiliation none
        lappend ::mm::Invited $::mm::M
        c mux channels -room $::mm::ROOM -command {set ::got}
        ::mxg::pump
        set before [list [::mm::joinedM] [::mm::permAsked]]
        set ::mm::Affiliation member
        c conn fire_ready 0
        ::mxg::pump
        update
        ::mxg::pump
        list $before [::mm::joinedM] [::mm::permAsked]
    } -result {{0 1} 1 2}

# ---- events, live and archived ---------------------------------------------------------

test mux-megolm-an-event-live-and-again-from-the-archive-is-one-row \
    {bob's Megolm event in the room is a row with its text; the same event from the channel's archive at the next catch-up is no second row} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        lassign [::mm::bobEvent "hello channel"] st evid
        ::mm::live $st
        set one [::mm::bodies]
        lappend ::mm::Archive $evid $st
        ::mm::catchUp
        set row [lindex [::mxg::rows c ${::mm::M}?join] 0]
        list $one [::mm::bodies] [dict get $row encryption] [dict get $row origin_id] [expr {$evid eq [dict get $row origin_id]}]
    } -match glob -result [list {{hello channel}} {{hello channel}} matrix {$m*} 1]

test mux-megolm-a-missed-event-is-read-from-the-archive \
    {an event this device was away for (its room key came, the event did not): the catch-up after the join opens it from the channel's archive, under bob's occupant, once} \
    {*}$::mm::common -body {
        ::mm::up
        lassign [::mm::bobEvent "while you were out"] st evid
        lappend ::mm::Archive $evid $st
        ::mm::joinRoom 1
        set first [::mm::bodies]
        ::mm::catchUp
        set row [lindex [::mxg::rows c ${::mm::M}?join] 0]
        list $first [::mm::bodies] [dict get $row from_jid] [dict get $row encryption] \
            [lsearch -inline -index 0 [lmap a $::mm::Asked { list [lindex $a 0] [dict get [lindex [dict get [lindex $a 1] children] 0] ns] }] proj.sec@*]
    } -result [list {{while you were out}} {{while you were out}} #proj.sec%capulet.lit@mx.example/bob:matrix.org matrix {proj.sec@mux.capulet.lit urn:xmpp:mam:2}]

test mux-megolm-the-catch-up-goes-on-after-the-last-id-read \
    {the next catch-up asks the channel's archive after the last id the previous one read} \
    {*}$::mm::common -body {
        ::mm::up
        lassign [::mm::bobEvent "one"] st evid
        lappend ::mm::Archive $evid $st
        ::mm::joinRoom 1
        ::mm::catchUp
        set qs [lmap a $::mm::Asked { if {[string match proj.sec@* [lindex $a 0]]} { lindex $a 1 } else continue }]
        list [llength $qs] [xsearch [lindex $qs end] query set after -get body] $evid
    } -match glob -result {2 {$m*} {$m*}}

test mux-megolm-forged-archive-results-are-dropped \
    {in the channel's archive: an event of another room's occupant, a chat message from bob's JID and an event under bob's key from another occupant are not filed; the genuine one is} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        lassign [::mm::bobEvent "genuine"] st evid
        lassign [::mm::bobEvent "elsewhere" 1 bob:matrix.org #other%capulet.lit@mx.example] st2 evid2
        lassign [::mm::bobEvent "mallory speaks" 1 mallory:evil.example] st3 evid3
        set st4 [dict replace $st attrs [dict create type chat from $::mxg::BOBJID id x4]]
        lappend ::mm::Archive $evid2 $st2 x4 $st4 $evid3 $st3 $evid $st
        ::mm::catchUp
        list [::mm::bodies] [::mxg::bodies c $::mxg::BOBJID] [::mxg::bodies c #other%capulet.lit@mx.example?join]
    } -result {genuine {} {}}

# ---- leaving ------------------------------------------------------------------------------

test mux-megolm-leaving-the-mux-room-leaves-its-matrix-room \
    {mux leave: the Matrix room is left (an unavailable presence to it), its channel forgotten here} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        c mux leave -room $::mm::ROOM
        ::mxg::pump
        list [lindex $::mm::Presences end] [::mm::joinedM] [c mux MegolmOf $::mm::M]
    } -result [list [list #proj.sec%capulet.lit@mx.example/juliet:capulet.lit unavailable] 0 {}]

test mux-megolm-a-channel-retracted-from-the-list-leaves-its-room \
    {the room's node retracting the channel: its Matrix room left} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        c conn feed [j message -from $::mm::ROOM -to [::mxg::full c] -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 { j retract -id $::mm::C }
            }
        }]
        ::mxg::pump
        list [lindex $::mm::Presences end 1] [c mux MegolmOf $::mm::M]
    } -result {unavailable {}}

test mux-megolm-a-fresh-stream-joins-the-room-again \
    {a fresh stream (no bookmark holds the Matrix room): joined again, then the archive read after its last id} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 1
        set n [llength $::mm::Presences]
        c conn fire_ready 0
        ::mxg::pump
        update
        ::mxg::pump
        list [expr {[llength $::mm::Presences] > $n}] [lindex $::mm::Presences end 1] [::mm::joinedM]
    } -result {1 {} 1}

# ---- the Matrix guests' verbs --------------------------------------------------------------

test mux-megolm-the-guests-verbs-on-the-wire \
    {megolm_invite, megolm_remove and megolm_members: iqs to the channel under mux-megolm/0; the list keeps well-formed rows} \
    {*}$::mm::common -body {
        ::mm::up
        set ::got NONE
        c mux megolm_invite -channel $::mm::C -user @bob:matrix.org -command {set ::got}
        ::mxg::pump
        set a $::got
        c mux megolm_remove -channel $::mm::C -user @bob:matrix.org -reason spam -command {set ::got}
        ::mxg::pump
        set b $::got
        c mux megolm_members -channel $::mm::C -command {set ::got}
        ::mxg::pump
        set iqs [lmap x [lrange $::mm::Asked end-2 end] { lindex $x 1 }]
        list $a $b $::got \
            [lmap s $iqs { list [xsearch $s -get @to] [xsearch $s -get @type] [dict get [lindex [dict get $s children] 0] tag] \
                [dict get [lindex [dict get $s children] 0] attrs] }] \
            [catch {c mux megolm_invite -channel $::mm::C -user bob} e] $e
    } -result [list {} {} {{user @juliet:capulet.lit membership join local 1} {user @bob:matrix.org membership invite local 0}} \
        [list [list proj.sec@mux.capulet.lit set invite {user @bob:matrix.org}] \
              [list proj.sec@mux.capulet.lit set remove {user @bob:matrix.org reason spam}] \
              [list proj.sec@mux.capulet.lit get members {}]] 1 {mux megolm_invite: -user is a Matrix user id (@user:server)}]

# ---- what is not supported --------------------------------------------------------------

test mux-megolm-a-room-on-another-gateway-is-unsupported \
    {a channel whose room is at another gateway, or of another Matrix server on ours, or names none: missing the feature, never joined} \
    {*}$::mm::common -body {
        ::mm::up
        set ::mm::Items [list \
            [dict create jid proj.a@mux.capulet.lit m #proj.a%capulet.lit@matrix.evil.example requires [list $::mm::MM]] \
            [dict create jid proj.b@mux.capulet.lit m #proj.b%matrix.org@mx.example requires [list $::mm::MM]] \
            [dict create jid proj.c@mux.capulet.lit m "" requires [list $::mm::MM]]]
        lappend ::mm::Invited #proj.a%capulet.lit@matrix.evil.example #proj.b%matrix.org@mx.example
        ::mm::joinRoom 0
        list [c mux Missing proj.a@mux.capulet.lit] [c mux Missing proj.b@mux.capulet.lit] \
            [c mux Missing proj.c@mux.capulet.lit] $::mm::Presences [c mux MegolmRooms]
    } -result [list https://ns.another.im/mux-megolm/0 https://ns.another.im/mux-megolm/0 \
        https://ns.another.im/mux-megolm/0 {} {}]

test mux-megolm-a-host-join-of-the-channel-joins-its-room \
    {muc join of the Megolm channel's JID (a host's Join on its row): its Matrix room is joined instead, no presence to the channel} \
    {*}$::mm::common -body {
        ::mm::up
        ::mm::joinRoom 0
        lappend ::mm::Invited $::mm::M
        set ::mm::Presences {}
        c conn clear
        c muc join -jid $::mm::C -nick Juliet
        ::mxg::pump
        list [::mm::joinedM] [llength $::mm::Presences]
    } -result {1 1}


# ---- the creator, and a member the service names (MG-DV) ------------------------------

test mux-megolm-the-creator-joins-her-channel-and-the-early-invite-row-goes \
    {the room's mirror invites us before we are a member (the invite is muc's row); our own mux create of the room then makes us its member from the answer on: its channels are read, the Megolm channel's room joined, and the invite row in its chat goes} \
    {*}$::mm::common -body {
        ::mm::up
        set ::_emitted {}
        ::mm::invite
        set before [list [::mm::joinedM] [llength [::mxg::events muc <Invite>]] \
            [llength [c message messagestore rows ${::mm::M}?join]]]
        c mux create -service $::mm::SVC -name Proj -command {set ::mm::got} -onerror {set ::mm::err}
        ::mxg::pump
        list $before [::mm::joinedM] [c mux MegolmMember $::mm::ROOM] \
            [llength [c message messagestore rows ${::mm::M}?join]] $::mm::err
    } -result {{0 1 1} 1 1 0 {}}

test mux-megolm-a-member-by-the-rooms-permissions-joins-its-channels \
    {the room's <permissions/> name us a member (no native join this session, none kept): its Megolm channels' rooms are joined; permissions naming us none leave them} \
    {*}$::mm::common -body {
        ::mm::up
        lappend ::mm::Invited $::mm::M
        c mux permissions -jid $::mm::ROOM -command {set ::mm::got}
        ::mxg::pump
        set out [list [::mm::joinedM] [c mux MegolmMember $::mm::ROOM]]
        set ::mm::Affiliation none
        c mux permissions -jid $::mm::ROOM -command {set ::mm::got}
        ::mxg::pump
        lappend out [::mm::joinedM] [c mux MegolmMember $::mm::ROOM] [c mux MegolmOf $::mm::M]
    } -result {1 1 0 0 {}}

cleanupTests
