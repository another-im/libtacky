# OMEMO in group chats (XEP-0384 §5.7) under a real taco_client.
#
# Juliet is the client; the room's other members are bare tackyomemo
# accounts -- the library another client would use -- one per device, which
# publish their keys to `omemo_fake_server` and read what Juliet sends. The
# room is played by hand: its disco#info, its presences, its affiliation
# lists (answerAdmin) and its archive, each fed at the connection so the
# client's own dispatch decides where they go (test_omemo_client.tcl's
# approach, with test_muc.tcl's stanzas).

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::t {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROOM   lab@chat.capulet.lit
    variable ROMEO  romeo@montague.lit
    variable MERC   mercutio@verona.lit
    variable MAL    mallory@evil.lit
    variable PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
    variable seq 0
    # The room's affiliation lists: {jid affiliation ...}; `refuse` answers
    # every list forbidden.
    variable MEMBERS {}
    variable refuse 0
    variable answered
    array set answered {}
    # jid,dev -> library handle of that device
    variable H
    array set H {}
    variable Owner
    array set Owner {}
}

# The profile a room of members on both stacks is written in: :2, or 0.3
# while :2 is off (omemo.tcl V2_ENABLED). The tests about rooms rather than
# about a profile run under it.
set ::t::P [lindex $::taco::omemo::PROFILES 0]

snit::type omemo_client_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

proc ::t::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

# The room answering its owner, admin and member lists from MEMBERS.
proc ::t::answerAdmin {} {
    variable answered; variable MEMBERS; variable refuse; variable ROOM
    set n 0
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        set id [xsearch $s -get @id]
        if {[info exists answered($id)]} continue
        set q [lindex [xsearch $s query -ns http://jabber.org/protocol/muc#admin] 0]
        if {$q eq "" || [xsearch $s -get @type] ne "get"} continue
        set answered($id) 1
        incr n
        set want [xsearch $q item -get @affiliation]
        if {$refuse} {
            c conn feed [j iq -type error -id $id -from $ROOM {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            continue
        }
        c conn feed [j iq -type result -id $id -from $ROOM {
            j query -ns http://jabber.org/protocol/muc#admin {
                foreach {jid affil} $MEMBERS {
                    if {$affil eq $want} { j item -affiliation $affil -jid $jid }
                }
            }
        }]
    }
    return $n
}

proc ::t::settle {} {
    variable JBARE
    for {set i 0} {$i < 20} {incr i} {
        update
        set n [expr {[srv answer probe $JBARE] + [answerAdmin]}]
        if {$n == 0} {
            update
            if {[srv answer probe $JBARE] + [answerAdmin] == 0} return
        }
    }
}

# A device of $jid, as another client would have it.
proc ::t::device {jid dev} {
    variable H
    set h [tacky::omemo::new $jid $dev 10 [clock seconds]]
    tacky::omemo::pending_clear $h
    set H($jid,$dev) $h
    set ::t::Owner($h) $jid
    return $h
}

# $jid publishes $devs (each a device made by `device`) under profile $p.
proc ::t::publish {jid p devs} {
    variable H
    srv put $jid [tacky::omemo::devices_node $p] current \
        [::taco::omemo::deviceListToNode $p $devs]
    foreach dev $devs {
        srv put $jid [tacky::omemo::bundles_node $p $dev] \
            [expr {$p eq "v2" ? $dev : "current"}] \
            [::taco::omemo::bundleToNode [tacky::omemo::bundle $H($jid,$dev) $p]]
    }
}

# Device $h learns Juliet's device from what she published under $p.
proc ::t::learnJuliet {h p} {
    variable JBARE
    set dev [c omemo device_id]
    # Its own list names itself alone, so it encrypts to no other device.
    tacky::omemo::set_device_list $h $::t::Owner($h) $p [list [tacky::omemo::device_id $h]]
    tacky::omemo::set_device_list $h $JBARE $p [list $dev]
    set bundle [srv item $JBARE [tacky::omemo::bundles_node $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    tacky::omemo::set_bundle $h $JBARE $dev [::taco::omemo::bundleFromNode $bundle $p]
}

proc ::t::presence {nick real affil {occ ""} {self 0} {type ""} {codes {}}} {
    variable ROOM
    set attrs [list -from $ROOM/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    set item [list -role [expr {$type eq "unavailable" ? "none" : "participant"}] -affiliation $affil]
    if {$real ne ""} { lappend item -jid $real }
    j presence {*}$attrs {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {$self} { j status -code 110 }
            foreach c $codes { j status -code $c }
        }
    }
}

# Join the room: its disco#info says $features, then the occupants' presences
# ({nick realJid affiliation occupantId} each), then ours; then settle, which
# answers the member lists and the key fetches.
proc ::t::join {features occupants} {
    variable ROOM; variable JFULL
    c muc join -jid $ROOM -nick juliet
    set q ""
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Lab
            foreach f $features { j feature -var $f }
        }
    }]
    foreach o $occupants {
        lassign $o nick real affil occ
        c conn feed [presence $nick $real $affil $occ]
    }
    c conn feed [presence juliet $JFULL owner occ-juliet 1]
    settle
}

# The groupchat message device $h (of $real, as occupant $nick) sends the
# room, encrypted to Juliet under $p. `affixFrom` is the :2 envelope's
# <from/>, `outer` extra nodes beside the ciphertext.
proc ::t::groupchat {h real nick occ text p {affixFrom ""} {outer {}}} {
    variable ROOM; variable JBARE; variable JFULL
    if {$affixFrom eq ""} { set affixFrom $real }
    if {$p eq "v2"} {
        set pt [::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $ROOM
            j from -jid $affixFrom
        }]]
    } else {
        set pt $text
    }
    set r [tacky::omemo::encrypt $h $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    tacky::omemo::pending_clear $h
    set n [incr ::t::seq]
    return [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j #as-is [::taco::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace [tacky::omemo::profile_namespace $p] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        foreach o $outer { j #as-is $o }
    }]
}

proc ::t::rows {} {
    variable ROOM
    c message messagestore rows $ROOM?join
}

proc ::t::bodies {} {
    lmap row [rows] { dict get $row body }
}

# The groupchat messages Juliet wrote to the room.
proc ::t::sent {} {
    variable ROOM
    lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @type] ne "groupchat"
                || [xsearch $s -get @to] ne $ROOM} continue
        set s
    }
}

# {jid dev ...} of the keys in a sent message's <encrypted/>, sorted.
proc ::t::keyed {stanza} {
    set enc [lindex [xsearch $stanza encrypted] 0]
    set out {}
    foreach k [dict get [::taco::omemo::encFromNode $enc] keys] {
        lappend out [dict get $k device]
    }
    lsort -integer $out
}

# What device $h reads of a message Juliet sent.
proc ::t::readAs {h stanza} {
    variable JBARE
    set enc [lindex [xsearch $stanza encrypted] 0]
    set d [tacky::omemo::decrypt $h $JBARE [::taco::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    set text [encoding convertfrom utf-8 [dict get $d plaintext]]
    if {[dict get $enc ns] eq "urn:xmpp:omemo:2"} {
        set env [::tacky::xml::parse $text]
        return [list [xsearch $env content body -get body] [xsearch $env to -get @jid] \
            [xsearch $env from -get @jid]]
    }
    return [list $text]
}

proc ::t::events {name} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "omemo" && [lindex $e 1] eq $name} {
            lappend out [dict remove [lrange $e 2 end] -acc]
        }
    }
    return $out
}

set ::t::common [tacky_env \
    -mock conn -capture-emit 1 \
    -taco-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::t::MEMBERS {}
        set ::t::refuse 0
        array unset ::t::answered *
    } -extra-cleanup {
        foreach k [array names ::t::H] { catch {tacky::omemo::close $::t::H($k)} }
        array unset ::t::H *
        array unset ::t::Owner *
        catch {probe destroy}
        catch {srv destroy}
    }]

# A private room with romeo (two devices) and mercutio (one), all under $p.
proc ::t::privateRoom {p {mercP ""}} {
    variable ROMEO; variable MERC; variable PRIVATE; variable JBARE
    if {$mercP eq ""} { set mercP $p }
    up
    device $ROMEO 11; device $ROMEO 12; device $MERC 21
    publish $ROMEO $p {11 12}
    publish $MERC $mercP {21}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member $MERC admin]
    join $PRIVATE [list [list romeo $ROMEO/garden member occ-romeo]]
}

proc ::t::say {text} {
    variable ROOM
    c conn clear
    c message send -chat $ROOM?join -body $text
    settle
    lindex [sent] end
}

# -- Eligibility --------------------------------------------------------------

test omemo-muc-private-room-is-eligible-and-on {a members-only, non-anonymous room can use OMEMO and does by default} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set st [c omemo room_status -jid $::t::ROOM]
        list [dict get $st eligible] [dict get $st reasons] [dict get $st enabled] \
            [c omemo is_enabled -jid $::t::ROOM] [dict get $st member_list] [dict get $st members]
    } -result [list 1 {} 1 1 complete [list $::t::MERC $::t::ROMEO]]

test omemo-muc-public-room-is-refused {a room anyone may join, or that hides real JIDs, cannot be switched on, and its messages go in the clear} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_open muc_semianonymous} {}
        set st [c omemo room_status -jid $::t::ROOM]
        set r [catch {c omemo set_enabled -jid $::t::ROOM -value 1} err]
        set s [::t::say "hello all"]
        list [dict get $st eligible] [dict get $st reasons] [c omemo is_enabled -jid $::t::ROOM] \
            $r $err [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {0 {not_members_only anonymous} 0 1 {OMEMO needs a members-only, non-anonymous room; lab@chat.capulet.lit is not (not_members_only, anonymous)} 0 {hello all}}

test omemo-muc-switched-off-and-on {a private room can be switched off, and back on} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c omemo set_enabled -jid $::t::ROOM -value 0
        set off [c omemo is_enabled -jid $::t::ROOM]
        set s [::t::say "in the clear"]
        c omemo set_enabled -jid $::t::ROOM -value 1
        list $off [llength [xsearch $s encrypted]] [c omemo is_enabled -jid $::t::ROOM]
    } -result {0 0 1}

# -- Sending ------------------------------------------------------------------

foreach ::p {legacy v2} {
    test omemo-muc-sends-to-every-device-of-every-member-$::p \
        "a room message is encrypted to each device of each member, and ours ($::p)" \
        -constraints [expr {$::p eq "v2" ? "omemoV2" : ""}] {*}$::t::common -body {
            ::t::privateRoom $::p
            set s [::t::say "to the lab"]
            set me [c omemo device_id]
            set out [list [dict get [lindex [xsearch $s encrypted] 0] ns] \
                [expr {[::t::keyed $s] eq [lsort -integer [list 11 12 21 $me]]}]]
            foreach k [list $::t::ROMEO,11 $::t::ROMEO,12 $::t::MERC,21] {
                ::t::learnJuliet $::t::H($k) $::p
                lappend out [::t::readAs $::t::H($k) $s]
            }
            lappend out [dict get [c omemo room_status -jid $::t::ROOM] profile]
            lappend out [lsort -unique [lmap r [::t::rows] {dict get $r encryption}]]
        } -result [expr {$::p eq "v2"
            ? [list urn:xmpp:omemo:2 1 {{to the lab} lab@chat.capulet.lit juliet@capulet.lit} \
                  {{to the lab} lab@chat.capulet.lit juliet@capulet.lit} \
                  {{to the lab} lab@chat.capulet.lit juliet@capulet.lit} v2 omemo]
            : [list eu.siacs.conversations.axolotl 1 {{to the lab}} {{to the lab}} {{to the lab}} legacy omemo]}]
}
unset ::p

# The user's ruling of 2026-10-01: a room with a member on OMEMO 0.3 alone
# goes out in 0.3 as a whole, to devices proven to speak OMEMO 2 as well --
# the room is 0.3 for everyone, as every dual-stack client writes it. Until
# then it failed closed, naming romeo `downgrade`.
test omemo-muc-mixed-room-goes-out-legacy-to-everyone {a member on OMEMO 0.3 alone makes the room 0.3, sent to every member's devices, those proven to speak OMEMO 2 included} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO v2 {11}
        ::t::publish $::t::ROMEO legacy {11}
        ::t::publish $::t::MERC legacy {21}
        set ::t::MEMBERS [list $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        set proven [lsort -unique [lmap r [tacky::omemo::peer_devices [c omemo handle] $::t::ROMEO] {
            expr {"v2" in [dict get $r proven]}
        }]]
        set s [::t::say "old and new"]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        ::t::learnJuliet $::t::H($::t::MERC,21) legacy
        set me [c omemo device_id]
        list $proven [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [expr {[::t::keyed $s] eq [lsort -integer [list 11 21 $me]]}] \
            [::t::readAs $::t::H($::t::ROMEO,11) $s] [::t::readAs $::t::H($::t::MERC,21) $s] \
            [llength [xsearch $s encryption]] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable] \
            [dict get [c omemo room_status -jid $::t::ROOM] profile]
    } -result {1 eu.siacs.conversations.axolotl 1 {{old and new}} {{old and new}} 1 {} legacy}

test omemo-muc-legacy-room-goes-out-legacy {a room whose members speak only OMEMO 0.3 is written in 0.3} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        set s [::t::say "old school"]
        ::t::learnJuliet $::t::H($::t::MERC,21) legacy
        list [dict get [lindex [xsearch $s encrypted] 0] ns] [::t::readAs $::t::H($::t::MERC,21) $s]
    } -result {eu.siacs.conversations.axolotl {{old school}}}

# What a room message carries in the clear (the user, 2026-10-01: "OMEMO
# message should carry a fallback body"): XEP-0384's fallback text, the
# XEP-0380 marker named OMEMO and the <store/> hint -- never the text. The
# room's echo of it, the fallback body and all, leaves the row as typed.
test omemo-muc-room-message-carries-the-fallback-body {an OMEMO room message goes out with the fallback body, the marker for its profile named OMEMO and a <store/> hint, and its echo from the room leaves the row as typed} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set s [::t::say "fair verona"]
        set echo [dict replace $s attrs [dict create from $::t::ROOM/juliet to $::t::JFULL \
            type groupchat id [xsearch $s -get @id]]]
        dict lappend echo children [j stanza-id -ns urn:xmpp:sid:0 -id rs-echo -by $::t::ROOM] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
        c conn feed $echo
        ::t::settle
        list [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::taco::omemo::FALLBACK_BODY]}] \
            [lmap e [xsearch $s encryption -ns urn:xmpp:eme:0] {
                list [expr {[xsearch $e -get @namespace] eq [::taco::omemo::ns $::t::P]}] [xsearch $e -get @name]
            }] \
            [llength [xsearch $s store -ns urn:xmpp:hints]] \
            [string first "fair verona" [::tacky::xml::write $s]] \
            [::t::bodies]
    } -result {1 {{1 OMEMO}} 1 -1 {{fair verona}}}

test omemo-muc-member-without-devices-fails-closed {a member with no OMEMO device stops the send, and is named} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11
        ::t::publish $::t::ROMEO $::t::P {11}
        set ::t::MEMBERS [list $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        set s [::t::say "anyone?"]
        set row [lindex [::t::rows] end]
        list $s [dict get $row server_status] [::t::events <MembersUnreachable>] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list {} failed \
        [list [list -jid $::t::ROOM -members [list [list jid $::t::MERC reason no_devices]]]] \
        [list [list jid $::t::MERC reason no_devices]]]

test omemo-muc-no-common-profile-fails-closed {members on OMEMO 2 alone and on 0.3 alone share no profile: nothing is sent} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO v2 {11}
        ::t::publish $::t::MERC legacy {21}
        set ::t::MEMBERS [list $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        list [::t::say "hm"] [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list {} [list [list jid $::t::MERC reason no_common_profile]]]

test omemo-muc-untrusted-member-fails-closed {a member whose every device is untrusted is not reached, and the send fails} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo trust -jid $::t::MERC -device 21 -state untrusted
        list [::t::say "secret"] [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list {} [list [list jid $::t::MERC reason no_usable_device]]]

test omemo-muc-refused-member-list-uses-the-occupants {a room that will not show its affiliation lists is encrypted to the members it shows in it} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO $::t::P {11}
        ::t::publish $::t::MERC $::t::P {21}
        set ::t::refuse 1
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo] \
                                      [list stranger $::t::MERC/x none occ-merc]]
        set st [c omemo room_status -jid $::t::ROOM]
        set s [::t::say "who is here"]
        set me [c omemo device_id]
        list [dict get $st member_list] [dict get $st members] \
            [expr {[::t::keyed $s] eq [lsort -integer [list 11 $me]]}]
    } -result [list presence [list $::t::ROMEO] 1]

test omemo-muc-trust-list-of-a-room {trust_list with a room's JID lists every member's devices, each naming its member} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        lsort [lmap row [c omemo trust_list -jid $::t::ROOM] {
            list [dict get $row jid] [dict get $row device]
        }]
    } -result [list [list $::t::MERC 21] [list $::t::ROMEO 11] [list $::t::ROMEO 12]]

# -- Membership changes -------------------------------------------------------

test omemo-muc-removed-member-stops-receiving {a member whose affiliation is taken away (status 321) is not encrypted to again} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c conn feed [::t::presence merc $::t::MERC/home member occ-merc]
        set before [::t::keyed [::t::say "before"]]
        c conn feed [::t::presence merc $::t::MERC/home none occ-merc 0 unavailable {321}]
        set after [::t::keyed [::t::say "after"]]
        list [expr {21 in $before}] [expr {21 in $after}] [expr {11 in $after}] \
            [dict get [c omemo room_status -jid $::t::ROOM] members]
    } -result [list 1 0 1 [list $::t::ROMEO]]

test omemo-muc-affiliation-notice-removes-an-absent-member {the room's notice that a member not in it lost the affiliation drops them} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c conn feed [j message -from $::t::ROOM -to $::t::JFULL {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -jid $::t::MERC
            }
        }]
        list [expr {21 in [::t::keyed [::t::say "after"]]}] \
            [dict get [c omemo room_status -jid $::t::ROOM] members]
    } -result [list 0 [list $::t::ROMEO]]

test omemo-muc-new-member-from-presence {an occupant the room makes a member is encrypted to from the next message} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::device $::t::MAL 31
        ::t::publish $::t::MAL $::t::P {31}
        c conn feed [::t::presence mallory $::t::MAL/x none occ-mal]
        set before [::t::keyed [::t::say "one"]]
        c conn feed [::t::presence mallory $::t::MAL/x member occ-mal]
        ::t::settle
        set after [::t::keyed [::t::say "two"]]
        list [expr {31 in $before}] [expr {31 in $after}]
    } -result {0 1}

# -- Receiving ----------------------------------------------------------------

foreach ::p {legacy v2} {
    test omemo-muc-receives-from-an-occupant-$::p \
        "a member's room message is decrypted as the real JID its presence gave ($::p)" \
        -constraints [expr {$::p eq "v2" ? "omemoV2" : ""}] {*}$::t::common -body {
            ::t::privateRoom $::p
            ::t::learnJuliet $::t::H($::t::ROMEO,11) $::p
            c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo \
                "hello lab" $::p]
            ::t::settle
            set row [lindex [::t::rows] end]
            list [dict get $row body] [dict get $row encryption] \
                [expr {[dict get $row sender_fp] eq [tacky::omemo::fingerprint $::t::H($::t::ROMEO,11)]}]
        } -result {{hello lab} omemo 1}
}
unset ::p

test omemo-muc-unknown-real-jid-is-not-decrypted {a message from an occupant whose real JID the room never gave is a placeholder and a <DecryptFailed>} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO ghost "" "boo" legacy]
        ::t::settle
        set ev [lindex [::t::events <DecryptFailed>] end]
        list [dict get [lindex [::t::rows] end] body] [dict get $ev -reason] \
            [dict get $ev -jid] [dict get $ev -room]
    } -result [list {[OMEMO] Could not decrypt message: the room did not say who sent it} \
        unknown_sender $::t::ROOM/ghost $::t::ROOM]

test omemo-muc-occupant-id-mismatch-is-not-decrypted {a message under a nick whose presence carried another occupant-id is not read as that occupant's} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-someone-else "not me" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] \
            [dict get [lindex [::t::events <DecryptFailed>] end] -reason]
    } -result {{[OMEMO] Could not decrypt message: the room did not say who sent it} unknown_sender}

test omemo-muc-spoofed-sender-is-read-as-the-occupant {an occupant claiming another's JID, beside the ciphertext and in the envelope, is read as itself and refused} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::privateRoom v2
        set h [::t::device $::t::MAL 31]
        c conn feed [::t::presence mallory $::t::MAL/x member occ-mal]
        ::t::settle
        ::t::learnJuliet $h v2
        c conn feed [::t::groupchat $h $::t::MAL mallory occ-mal "I am romeo" v2 $::t::ROMEO \
            [list [j x -ns http://jabber.org/protocol/muc#user { j item -jid $::t::ROMEO/garden }]]]
        ::t::settle
        set ev [lindex [::t::events <DecryptFailed>] end]
        list [dict get [lindex [::t::rows] end] body] [dict get $ev -reason] [dict get $ev -jid] \
            [lsearch -all -inline [::t::bodies] "I am romeo"]
    } -result [list {[OMEMO] Refused: the message names another sender or recipient} sce $::t::MAL {}]

test omemo-muc-envelope-for-another-conversation-is-refused {an OMEMO 2 envelope whose <to/> is not the room is refused} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set pt [::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body "for juliet alone" }
            j rpad -body abc
            j to -jid $::t::JBARE
            j from -jid $::t::ROMEO
        }]]
        set r [tacky::omemo::encrypt $h v2 [list $::t::JBARE] [encoding convertto utf-8 $pt]]
        tacky::omemo::pending_clear $h
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id replay {
            j #as-is [::taco::omemo::encToNode [dict get $r enc]]
            j body -body fallback
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }]
        ::t::settle
        dict get [lindex [::t::events <DecryptFailed>] end] -reason
    } -result sce

foreach ::p {legacy v2} {
    test omemo-muc-own-reflection-confirms-the-row-$::p \
        "our own message coming back from the room confirms its row and keeps its text ($::p)" \
        -constraints [expr {$::p eq "v2" ? "omemoV2" : ""}] {*}$::t::common -body {
            ::t::privateRoom $::p
            set s [::t::say "echo me"]
            dict set s attrs from $::t::ROOM/juliet
            dict set s attrs to $::t::JFULL
            dict lappend s children [j stanza-id -ns urn:xmpp:sid:0 -id echo1 -by $::t::ROOM] \
                [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
            c conn feed $s
            ::t::settle
            set rows [::t::rows]
            list [llength $rows] [dict get [lindex $rows 0] body] [dict get [lindex $rows 0] server_id] \
                [::t::events <DecryptFailed>]
        } -result {1 {echo me} echo1 {}}
}
unset ::p

test omemo-muc-our-other-device-is-read {a message our other device wrote to the room is decrypted as ours} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set h [::t::device $::t::JBARE 77]
        ::t::learnJuliet $h $::t::P
        c conn feed [::t::presence juliet-phone $::t::JBARE/phone owner occ-juliet]
        c conn feed [::t::groupchat $h $::t::JBARE juliet-phone occ-juliet "from my phone" $::t::P]
        ::t::settle
        dict get [lindex [::t::rows] end] body
    } -result {from my phone}

# -- The room's archive -------------------------------------------------------

proc ::t::mamPage {msgs} {
    variable ROOM
    set iq ""
    foreach st [c conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $ROOM} {
            set iq $st
        }
    }
    if {$iq eq ""} { error "no MAM query to the room" }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set i 0
    foreach m $msgs {
        incr i
        c mam onResultMessage [j message -from $ROOM {
            j result -ns urn:xmpp:mam:2 -id arch$i -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-09-30T10:0$i:00Z
                    j #as-is $m
                }
            }
        }]
    }
    c iq feed [j iq -type result -id [xsearch $iq -get @id] -from $ROOM {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body arch1
                j last -body arch$i
            }
        }
    }]
    settle
}

foreach ::p {legacy v2} {
    test omemo-muc-archive-is-read-by-occupant-id-$::p \
        "the room's archive is decrypted by the occupant-id the room vouched for, never the nick ($::p)" \
        -constraints [expr {$::p eq "v2" ? "omemoV2" : ""}] {*}$::t::common -body {
            ::t::privateRoom $::p
            ::t::learnJuliet $::t::H($::t::ROMEO,11) $::p
            # romeo left; mallory has his nick now. The archive's ids say who wrote what.
            c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-romeo 0 unavailable]
            set h [::t::device $::t::MAL 31]
            c conn feed [::t::presence romeo $::t::MAL/x member occ-mal]
            set a [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "archived" $::p]
            set b [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "" "no id" $::p]
            foreach m [list $a $b] { dict unset m attrs to }
            ::t::mamPage [list $a $b]
            ::t::bodies
        } -result {archived {[OMEMO] Could not decrypt message: the room did not say who sent it}}
}
unset ::p

# -- Downgrade in a room ------------------------------------------------------

test omemo-muc-legacy-from-a-v2-device-is-refused {in a room whose members all speak OMEMO 2, a 0.3 message from a device proven to speak it is refused} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::privateRoom v2
        # Juliet fetched romeo's :2 bundle at the join: device 11 is proven.
        ::t::publish $::t::ROMEO legacy {11 12}
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "weaker" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] \
            [dict get [lindex [::t::events <DecryptFailed>] end] -reason]
    } -result {{[OMEMO] Refused: sent with OMEMO 0.3 by a device that speaks OMEMO 2} downgrade}

test omemo-muc-legacy-from-a-v2-device-in-a-mixed-room {where a member speaks only 0.3, the room is written in 0.3 by everyone and a v2 device's 0.3 message is read} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "for everyone" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] [::t::events <DecryptFailed>]
    } -result {{for everyone} {}}

# A member proven to speak OMEMO 2 whose :2 keys go missing, in a room where
# every other member speaks OMEMO 2 as well: nothing makes the room 0.3 but
# the missing keys, so it fails closed, for mercutio too, whom 0.3 would
# reach but who is proven to speak OMEMO 2 (he is on both stacks here;
# with a member on 0.3 alone the room would go out 0.3 to romeo's devices
# too, omemo-muc-withheld-v2-keys-in-a-mixed-room-go-out-legacy).
proc ::t::withholdRomeoV2 {} {
    ::t::publish $::t::ROMEO legacy {11 12}
    c conn feed [j message -from $::t::ROMEO -to $::t::JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [tacky::omemo::devices_node v2] {
                j item -id current { j #as-is [::taco::omemo::deviceListToNode v2 {}] }
            }
        }
    }]
    c conn feed [j message -from $::t::ROMEO -to $::t::JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [tacky::omemo::devices_node legacy] {
                j item -id current { j #as-is [::taco::omemo::deviceListToNode legacy {11 12}] }
            }
        }
    }]
    ::t::settle
}

test omemo-muc-withheld-v2-keys-fail-closed {a member proven to speak OMEMO 2 whose :2 keys are withheld gets no 0.3 in their place: the send fails} \
    -constraints omemoV2 {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::device $::t::ROMEO 12; ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO v2 {11 12}
        ::t::publish $::t::MERC v2 {21}
        ::t::publish $::t::MERC legacy {21}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member $::t::MERC admin]
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        # romeo's devices are proven :2 (their bundles verified at the join);
        # the server then withholds his :2 list and serves a 0.3 one.
        ::t::withholdRomeoV2
        list [::t::say "downgrade me"] [dict get [c omemo room_status -jid $::t::ROOM] unreachable] \
            [lsort -unique [lmap r [c omemo trust_list -jid $::t::ROMEO] {dict get $r downgrade}]]
    } -result [list {} [list [list jid $::t::MERC reason downgrade] [list jid $::t::ROMEO reason downgrade]] 1]

# -- Before the join ----------------------------------------------------------

test omemo-muc-remembers-a-private-room {a room seen private is written encrypted before the next join, and waits for it} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c muc leave -jid $::t::ROOM
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1 unavailable]
        ::t::settle
        c conn clear
        c message send -chat $::t::ROOM?join -body "while away"
        ::t::settle
        set during [llength [::t::sent]]
        set row [lindex [::t::rows] end]
        list [c omemo is_enabled -jid $::t::ROOM] $during [dict get $row encryption] [dict get $row server_status]
    } -result {1 0 omemo pending}

# -- The room's own profile, when it is 0.3 ------------------------------------

test omemo-muc-withheld-v2-keys-in-a-mixed-room-go-out-legacy {where a member speaks only 0.3, a member proven to speak OMEMO 2 whose :2 keys are withheld is sent the room's 0.3 like everyone} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        ::t::withholdRomeoV2
        set s [::t::say "all in 0.3"]
        ::t::learnJuliet $::t::H($::t::ROMEO,12) legacy
        list [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [::t::readAs $::t::H($::t::ROMEO,12) $s] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result {eu.siacs.conversations.axolotl {{all in 0.3}} {}}

# -- A room's private messages ------------------------------------------------
#
# A type=chat from room@service/nick is its occupant's, whose client
# encrypts it with the sessions of its 1:1 chat with us. It was read as the
# room's own bare JID: an identity pinned and a session built under
# lab@chat.capulet.lit, a key exchange answered to the room, and every :2
# message refused (its <from/> names the occupant). It lands in the
# room/nick chat either way (message.tcl PeerChat); the room does not say
# who wrote it only when it has not given the occupant's real JID.

# Device $h's private message to Juliet as occupant $nick, under $p; no body,
# as an OMEMO message has none now, and the room's muc#user <x/>.
proc ::t::pm {h real nick text p} {
    variable ROOM; variable JBARE; variable JFULL
    if {$p eq "v2"} {
        set pt [::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $JBARE
            j from -jid $real
        }]]
    } else {
        set pt $text
    }
    set r [tacky::omemo::encrypt $h $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    tacky::omemo::pending_clear $h
    # The fallback body every OMEMO message carries (XEP-0384 §4.7, what
    # Conversations and Gajim send and what BuildMessageStanza writes).
    return [j message -from $ROOM/$nick -to $JFULL -type chat -id pm[incr ::t::seq] {
        j body -body $::taco::omemo::FALLBACK_BODY
        j #as-is [::taco::omemo::encToNode [dict get $r enc]]
        j store -ns urn:xmpp:hints
        j x -ns http://jabber.org/protocol/muc#user
    }]
}

foreach ::p {legacy v2} {
    test omemo-muc-private-message-is-read-as-the-occupant-$::p \
        "a room's private message is decrypted as the occupant's real JID and filed under room/nick, and nothing is pinned or answered under the room's JID ($::p)" \
        -constraints [expr {$::p eq "v2" ? "omemoV2" : ""}] {*}$::t::common -body {
            ::t::privateRoom $::p
            ::t::learnJuliet $::t::H($::t::ROMEO,11) $::p
            c conn clear
            c conn feed [::t::pm $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "psst" $::p]
            ::t::settle
            list [lmap r [c message messagestore rows $::t::ROOM/romeo] {
                    list [dict get $r body] [dict get $r encryption]
                }] \
                [tacky::omemo::peer_devices [c omemo handle] $::t::ROOM] \
                [lsort -unique [lmap s [c conn get_written] {
                    if {[xsearch $s -get @to] ne $::t::ROOM} continue
                    dict get $s tag
                }]] \
                [::t::events <DecryptFailed>]
        } -result {{{psst omemo}} {} {} {}}
}
unset ::p

# A PM with the fallback body beside its ciphertext was muc's: its PM branch
# took any body for a plaintext PM, filed the fallback text as the message
# and handed the ciphertext to the archive path, which read it as an
# occupant-id-only, MAM message (no live <DecryptFailed>, heals and key
# exchange answers parked for a query end that never came).
test omemo-muc-private-message-with-the-fallback-body-is-decrypted-live {a room's private message that carries the XEP-0384 fallback body beside its ciphertext is decrypted live as the occupant's, and the fallback text is never filed} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn clear
        set s [::t::pm $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "psst" legacy]
        c conn feed $s
        ::t::settle
        list [xsearch $s body -get body] \
            [lmap r [c message messagestore rows $::t::ROOM/romeo] {dict get $r body}] \
            [::t::events <DecryptFailed>] \
            [expr {[llength [c conn get_written]] > 0}]
    } -result [list $::taco::omemo::FALLBACK_BODY {psst} {} 1]

test omemo-muc-private-message-from-an-unnamed-occupant {a private message from an occupant whose real JID the room never gave is a placeholder and a <DecryptFailed>, decrypted as nobody} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::device $::t::MAL 31
        ::t::learnJuliet $::t::H($::t::MAL,31) legacy
        c conn feed [::t::presence ghost "" member occ-ghost]
        ::t::settle
        c conn feed [::t::pm $::t::H($::t::MAL,31) $::t::MAL ghost "boo" legacy]
        ::t::settle
        set ev [lindex [::t::events <DecryptFailed>] end]
        list [lmap r [c message messagestore rows $::t::ROOM/ghost] {dict get $r body}] \
            [dict get $ev -reason] [dict get $ev -room] \
            [tacky::omemo::peer_devices [c omemo handle] $::t::ROOM] \
            [tacky::omemo::peer_devices [c omemo handle] $::t::MAL]
    } -result {{{[OMEMO] Could not decrypt message: the room did not say who sent it}} unknown_sender lab@chat.capulet.lit {} {}}

# -- OMEMO 2 switched off (omemo.tcl V2_ENABLED) ----------------------------------
#
# Every room is 0.3, and the downgrade rule is lifted: a member's device we
# once saw speak :2 (the proof the library keeps with its trust row) is
# written and read in 0.3 like any other, and a :2 message in the room is
# not read.

# Device $dev of $jid proven to speak :2 in Juliet's stored rows, as an
# earlier version of this client would have left it.
proc ::t::provenV2 {jid dev} {
    variable H
    tacky::omemo::set_bundle [c omemo handle] $jid $dev [tacky::omemo::bundle $H($jid,$dev) v2]
    c omemo Commit
    if {"v2" ni [c omemo Proven $jid $dev]} { error "$jid/$dev is not proven :2" }
}

test omemo-muc-legacy-only-proven-v2-member-is-sent-0.3 {with :2 off a member's device proven to speak :2 in the stored rows is sent the room's 0.3 message} \
    -constraints omemoLegacyOnly {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::provenV2 $::t::ROMEO 11
        set s [::t::say "still in the room"]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        set me [c omemo device_id]
        list [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [expr {[::t::keyed $s] eq [lsort -integer [list 11 12 21 $me]]}] \
            [::t::readAs $::t::H($::t::ROMEO,11) $s] [llength [xsearch $s encryption]] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result {eu.siacs.conversations.axolotl 1 {{still in the room}} 1 {}}

test omemo-muc-legacy-only-proven-v2-member-is-read {with :2 off a 0.3 room message from a device proven to speak :2 in the stored rows is read} \
    -constraints omemoLegacyOnly {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::provenV2 $::t::ROMEO 11
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "as ever" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] [::t::events <DecryptFailed>]
    } -result {{as ever} {}}

test omemo-muc-legacy-only-v2-message-is-not-read {with :2 off a member's :2 room message, keyed for this device, is a placeholder and a <DecryptFailed> not_for_us} \
    -constraints omemoLegacyOnly {*}$::t::common -body {
        ::t::privateRoom legacy
        set h $::t::H($::t::ROMEO,11)
        # Romeo's device still has Juliet's :2 keys from before the switch.
        set dev [c omemo device_id]
        tacky::omemo::set_device_list $h $::t::ROMEO v2 {11}
        tacky::omemo::set_device_list $h $::t::JBARE v2 [list $dev]
        tacky::omemo::set_bundle $h $::t::JBARE $dev [tacky::omemo::bundle [c omemo handle] v2]
        c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "newer" v2]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] \
            [dict get [lindex [::t::events <DecryptFailed>] end] -reason]
    } -result {{[OMEMO] Message not encrypted for this device} not_for_us}
