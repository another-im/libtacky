# OMEMO in group chats (XEP-0384 §5.7) under a real tacky_client.
#
# Juliet is the client; the room's other members are omemo_test_peers --
# another client's devices on the same ratchet -- one per device, which
# publish their keys to `omemo_fake_server` and read what Juliet sends. The
# room is played by hand: its disco#info, its presences, its affiliation
# lists (answerAdmin) and its archive, each fed at the connection so the
# client's own dispatch decides where they go (test_omemo_client.tcl's
# approach, with test_muc.tcl's stanzas).
# protocols: omemo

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
    variable GUESTS {}
    variable refuse 0
    # The room's service's identities (answerService), or silent.
    variable SERVICE {conference text}
    # 1 leaves every list unanswered (answerAdmin).
    variable hold 0
    variable answered
    array set answered {}
    # jid,dev -> omemo_test_peer of that device
    variable H
    array set H {}
    variable Owner
    array set Owner {}
}

# The profile a room is written in (omemo.tcl PROFILES). The tests about
# rooms rather than about a profile run under it.
set ::t::P [lindex $::xmpp::client::omemo::PROFILES 0]

tacky::type omemo_client_probe {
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
    variable answered; variable MEMBERS; variable refuse; variable ROOM; variable hold
    if {$hold} { return 0 }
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
                    if {$affil ne $want} continue
                    if {$jid in $::t::GUESTS} {
                        j item -affiliation $affil -jid $jid { j guest -ns https://ns.another.im/mux/0 }
                    } else {
                        j item -affiliation $affil -jid $jid
                    }
                }
            }
        }]
    }
    return $n
}

# The room's service answering whether it is a gateway (omemo RoomGateway,
# through roster IfGateway's disco#info), with SERVICE's identities
# {category type ...}; none while SERVICE is "silent".
proc ::t::answerService {} {
    variable SERVICE; variable ROOM; variable answered
    if {$SERVICE eq "silent"} { return 0 }
    set domain [jid domain $ROOM]
    set n 0
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $domain
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set id [xsearch $st -get @id]
        if {[info exists answered($id)]} continue
        set answered($id) 1
        incr n
        c conn feed [j iq -type result -from $domain -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                foreach {cat type} $SERVICE { j identity -category $cat -type $type }
            }
        }]
    }
    return $n
}

proc ::t::settle {} {
    variable JBARE
    for {set i 0} {$i < 20} {incr i} {
        update
        set n [expr {[srv answer probe $JBARE] + [answerAdmin] + [answerService]}]
        if {$n == 0} {
            update
            if {[srv answer probe $JBARE] + [answerAdmin] + [answerService] == 0} return
        }
    }
}

# A device of $jid, as another client would have it.
proc ::t::device {jid dev} {
    variable H
    set h [omemo_peer $jid $dev]
    set H($jid,$dev) $h
    set ::t::Owner($h) $jid
    return $h
}

# $jid publishes $devs (each a device made by `device`) under profile $p.
proc ::t::publish {jid p devs} {
    variable H
    srv put $jid [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p $devs]
    foreach dev $devs {
        srv put $jid [::xmpp::client::omemo::bundlesNode $p $dev] \
            [expr {$p eq "v2" ? $dev : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$H($jid,$dev) bundle $p]]
    }
}

# Device $h learns Juliet's device from what she published under $p.
proc ::t::learnJuliet {h p} {
    variable JBARE
    set dev [c omemo device_id]
    # Its own list names itself alone, so it encrypts to no other device.
    $h set_device_list $::t::Owner($h) $p [list [$h device_id]]
    $h set_device_list $JBARE $p [list $dev]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $dev] \
                    [expr {$p eq "v2" ? $dev : "current"}]]
    $h set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle $p]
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
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $ROOM
            j from -jid $affixFrom
        }]]
    } else {
        set pt $text
    }
    set r [$h encrypt $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    set n [incr ::t::seq]
    return [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns $p] -name OMEMO
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        foreach o $outer { j #as-is $o }
    }]
}

# The room's stored rows, oldest first, without tacky's notices (an OMEMO
# 0.3 session started with a member's device is one).
proc ::t::rows {} {
    variable ROOM
    lmap r [c message messagestore rows $ROOM?join] {
        if {[dict get $r notice] ne ""} continue
        set r
    }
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
    foreach k [dict get [::xmpp::client::omemo::encFromNode $enc] keys] {
        lappend out [dict get $k device]
    }
    lsort -integer $out
}

# What device $h reads of a message Juliet sent.
proc ::t::readAs {h stanza} {
    variable JBARE
    set enc [lindex [xsearch $stanza encrypted] 0]
    set d [$h decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    set text [encoding convertfrom utf-8 [dict get $d plaintext]]
    if {[dict get $enc ns] eq "urn:xmpp:omemo:2"} {
        set env [::tacky::core::xml::parse $text]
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
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::t::MEMBERS {}
        set ::t::GUESTS {}
        set ::t::refuse 0
        set ::t::SERVICE {conference text}
        set ::t::hold 0
        array unset ::t::answered *
    } -extra-cleanup {
        foreach k [array names ::t::H] { catch {$::t::H($k) destroy} }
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

# The bare JIDs room_status counts the keys of, in its order.
proc ::t::memberJids {} {
    variable ROOM
    lmap m [dict get [c omemo room_status -jid $ROOM] members] { dict get $m jid }
}

proc ::t::say {text} {
    variable ROOM
    c message send -chat $ROOM?join -body $text
    settle
    lindex [sent] end
}

# Leaving and joining again, as the room says each time.
proc ::t::leave {} {
    variable ROOM; variable JFULL
    c muc leave -jid $ROOM
    c conn feed [presence juliet $JFULL owner occ-juliet 1 unavailable]
    settle
}

# -- MUX channels (the OM round, 2026-11-28) ----------------------------------

# Join ROOM as a MUX channel of the room LOBBY (its disco#info naming the
# MUX feature and its #channel form), with FEATURES beside; LOBBY ROOM
# itself makes it the room's lobby.
proc ::t::joinChannel {features occupants {lobby lab-r@chat.capulet.lit} {requires {}}} {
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
            foreach f [list https://ns.another.im/mux/0 {*}$features] { j feature -var $f }
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                j field -var room { j value -body $lobby }
                j field -var kind { j value -body text }
                if {[llength $requires]} { j field -var requires { foreach r $requires { j value -body $r } } }
            }
        }
    }]
    foreach o $occupants {
        lassign $o nick real affil occ
        c conn feed [presence $nick $real $affil $occ]
    }
    c conn feed [presence juliet $JFULL owner occ-juliet 1]
    settle
}

proc ::t::channelRoom {{features ""}} {
    variable ROMEO; variable MERC; variable PRIVATE; variable JBARE
    if {$features eq ""} { set features $PRIVATE }
    up
    device $ROMEO 11; device $MERC 21
    publish $ROMEO v2 {11}
    publish $MERC v2 {21}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member $MERC member]
    joinChannel $features [list [list romeo $ROMEO/garden member occ-romeo]]
}

test omemo-muc-mux-channel-is-always-encrypted {a MUX channel is an OMEMO room with no switch: on, refused when switched off, told as a channel} \
    {*}$::t::common -body {
        ::t::channelRoom
        set st [c omemo room_status -jid $::t::ROOM]
        set r [catch {c omemo set_enabled -jid $::t::ROOM -value 0} err opts]
        set on [c omemo set_enabled -jid $::t::ROOM -value 1]
        list [dict get $st channel] [dict get $st enabled] [dict get $st offered] \
            [c omemo is_enabled -jid $::t::ROOM] $r [lrange [dict get $opts -errorcode] 0 1] $on \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason] \
            [llength [xsearch [::t::say "to the channel"] encrypted]]
    } -result {1 1 0 1 1 {OMEMO CHANNEL_ENCRYPTED} 1 channel 1}

test omemo-muc-mux-channel-ignores-an-old-off-switch {a channel switched off before it was known as one (a setting kept, or synced from another device) is encrypted all the same} \
    {*}$::t::common -body {
        c setting set -key omemo.enabled.$::t::ROOM -value 0
        ::t::channelRoom
        set s [::t::say "still sealed"]
        list [c omemo is_enabled -jid $::t::ROOM] [llength [xsearch $s encrypted]] \
            [expr {[xsearch $s body -get body] eq "still sealed"}]
    } -result {1 1 0}

test omemo-muc-mux-channel-of-an-open-service-fails-closed {a channel its service does not make private (a service not yet migrated) fails its send rather than writing it in the clear} \
    {*}$::t::common -body {
        ::t::channelRoom {http://jabber.org/protocol/muc muc_open muc_semianonymous}
        set s [::t::say "never plain"]
        set row [lindex [::t::rows] end]
        list [c omemo is_enabled -jid $::t::ROOM] $s [dict get $row server_status] [dict get $row fail_reason]
    } -result {1 {} failed encrypt}

test omemo-muc-mux-channel-refuses-a-plaintext-resend {since 1.3.0 (FR13 A1): a channel's failed message sent again with -plaintext 1 goes nowhere: the service would refuse it having read it; the row stays failed and says why} \
    {*}$::t::common -body {
        ::t::channelRoom {http://jabber.org/protocol/muc muc_open muc_semianonymous}
        ::t::say "never plain"
        set row [lindex [::t::rows] end]
        c conn clear
        c message resend -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join [dict get $row timestamp]] -plaintext 1
        ::t::settle
        set m [c message messagestore lastMessage $::t::ROOM?join]
        list [llength [::t::sent]] [dict get $m server_status] [dict get $m encryption] [dict get $m error]
    } -result {0 failed omemo {a channel takes no message without encryption}}

test omemo-muc-mux-channel-not-yet-known-waits {a send to a channel known from its room's node, before its disco#info said who reads it, waits instead of going in the clear} \
    {*}$::t::common -body {
        ::t::up
        c mux KeepChannel $::t::ROOM [dict create room lab-r@chat.capulet.lit kind text]
        c message send -chat $::t::ROOM?join -body "early"
        ::t::settle
        set row [lindex [::t::rows] end]
        list [c omemo is_enabled -jid $::t::ROOM] [llength [::t::sent]] [dict get $row encryption] \
            [expr {[dict get $row server_status] ne "failed"}] \
            [dict get [c omemo room_status -jid $::t::ROOM] reasons]
    } -result {1 0 omemo 1 unknown}

# The room as a clear channel (https://ns.another.im/mux/clear/0), members
# only and with everyone's JID shown: what OMEMO would be on in by default.
proc ::t::clearRoom {} {
    variable ROMEO; variable MERC; variable PRIVATE; variable JBARE
    up
    device $ROMEO 11; device $MERC 21
    publish $ROMEO v2 {11}
    publish $MERC v2 {21}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member $MERC member]
    joinChannel [list {*}$PRIVATE https://ns.another.im/mux/clear/0] \
        [list [list romeo $ROMEO/garden member occ-romeo]] lab-r@chat.capulet.lit https://ns.another.im/mux/clear/0
}

test omemo-muc-clear-channel-is-never-encrypted-into {since 1.5.0-beta1: a MUX channel made without encryption, members-only and with everyone's JID shown: OMEMO is off and refused, no switch offered, also with a switch stored on after; a line, a correction, a forward and a -plaintext resend go in the clear} \
    {*}$::t::common -body {
        ::t::clearRoom
        set st [c omemo room_status -jid $::t::ROOM]
        set out [list [dict get $st enabled] [dict get $st offered] [dict get $st channel] [dict get $st reasons] \
            [catch {c omemo set_enabled -jid $::t::ROOM -value 1} err opts] [dict get $opts -errorcode]]
        c setting set -key omemo.enabled.$::t::ROOM -value 1
        lappend out [c omemo is_enabled -jid $::t::ROOM] [dict get [c omemo chat_state -jid $::t::ROOM] reason]
        set s [::t::say "in the open"]
        lappend out [llength [xsearch $s encrypted]] [xsearch $s body -get body]
        set ts [dict get [lindex [::t::rows] end] timestamp]
        set id [row_id_of c $::t::ROOM?join $ts]
        c conn clear
        c message edit -chat $::t::ROOM?join -id $id -body "in the open air"
        c message forward -chat $::t::ROOM?join -id $id -to $::t::ROOM?join
        ::t::settle
        lappend out [lmap m [::t::sent] { list [llength [xsearch $m encrypted]] [expr {[xsearch $m body] ne ""}] }]
        c message messagestore markFailed $::t::ROOM?join [dict get [lindex [::t::rows] 0] own_id] delivery
        c conn clear
        c message resend -chat $::t::ROOM?join -id $id -plaintext 1
        ::t::settle
        lappend out [lmap m [::t::sent] { llength [xsearch $m encrypted] }]
    } -result {0 0 0 clear_channel 1 {OMEMO ROOM_NOT_ELIGIBLE clear_channel} 0 room_not_eligible 0 {in the open} {{0 1} {0 1}} 0}

test omemo-muc-a-line-goes-by-the-mode-at-its-sending {since 1.5.0-beta1: a line written in the clear while nothing was known of the room, the room then an encrypted channel, goes encrypted and never in the clear; one written for a channel thought encrypted that is clear fails, and goes only when sent again without encryption} \
    {*}$::t::common -body {
        # Stored as a line in the clear, waiting; then the channel says what it is.
        set store [list c message messagestore store]
        set row [list timestamp 1700000000000000 chat_jid $::t::ROOM?join from_jid $::t::ROOM from_resource juliet \
            server_id "" raw_xml "" server_status pending]
        {*}$store [list [dict create {*}$row body "written before" own_id w1 encryption ""]]
        ::t::channelRoom
        c conn clear
        c message RetrySend [dict create chat_jid $::t::ROOM?join body "written before" own_id w1 encryption "" reply_id "" reply_to ""]
        ::t::settle
        set s [lindex [::t::sent] end]
        set out [list [llength [::t::sent]] [llength [xsearch $s encrypted]] \
            [string first "written before" [::tacky::core::xml::write $s]] \
            [dict get [c message messagestore rowByOwnId $::t::ROOM?join w1] encryption]]
        # A stanza already built in the clear is not written either.
        c conn clear
        {*}$store [list [dict create {*}$row timestamp 1700000000000001 body "built before" own_id w2 encryption ""]]
        c message WriteOrFail $::t::ROOM?join w2 [j message -to $::t::ROOM -type groupchat -id w2 { j body -body "built before" }]
        ::t::settle
        lappend out [llength [::t::sent]] [lmap m [::t::sent] { llength [xsearch $m encrypted] }]
        set out
    } -result {1 1 -1 omemo 1 1}

test omemo-muc-a-line-written-as-encrypted-fails-in-a-clear-channel {since 1.5.0-beta1: a line that waited as encrypted, the channel then in the clear, is neither encrypted into it nor sent in the clear by itself: it fails, and goes when the user sends it again without encryption} \
    {*}$::t::common -body {
        c message messagestore store [list [dict create timestamp 1700000000000000 chat_jid $::t::ROOM?join \
            from_jid $::t::ROOM from_resource juliet server_id "" raw_xml "" server_status pending \
            body "sealed words" own_id w1 encryption omemo]]
        ::t::clearRoom
        c conn clear
        c message RetrySend [dict create chat_jid $::t::ROOM?join body "sealed words" own_id w1 encryption omemo reply_id "" reply_to ""]
        ::t::settle
        set row [c message messagestore rowByOwnId $::t::ROOM?join w1]
        set out [list [llength [::t::sent]] [dict get $row server_status] [dict get $row fail_reason]]
        c message resend -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join [dict get $row timestamp]] -plaintext 1
        ::t::settle
        lappend out [lmap m [::t::sent] { list [llength [xsearch $m encrypted]] [xsearch $m body -get body] }]
    } -result {0 failed encrypt {{0 {sealed words}}}}

test omemo-muc-no-answer-is-no-permission-to-send-in-the-clear {since 1.5.0-beta1: when whether a chat takes lines in the clear cannot be told (the mux module fails), a clear channel's line does not go in the clear; a contact's chat is not touched by it} \
    {*}$::t::common -body {
        ::t::clearRoom
        mock_rename ::tacky_mux MustEncrypt MustEncrypt.real
        mock_proc ::tacky_mux MustEncrypt {jid} { error "the store is gone" }
        c conn clear
        catch {c message send -chat $::t::ROOM?join -body "not now"}
        ::t::settle
        set out [list [llength [lmap m [::t::sent] { if {[llength [xsearch $m encrypted]]} continue; set m }]] \
            [c message MustEncrypt $::t::ROOM?join] [c message MustEncrypt tybalt@capulet.lit]]
        mock_rename ::tacky_mux MustEncrypt {}
        mock_rename ::tacky_mux MustEncrypt.real MustEncrypt
        set s [::t::say "now it goes"]
        lappend out [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {0 1 0 0 {now it goes}}

test omemo-muc-an-error-of-mux-is-no-leave-to-send-in-the-clear {since 1.5.0-beta1: when mux cannot say whether a room is an encrypted channel, OMEMO is on there and nothing beside the messages (a WebXDC update, a call's invitation, a meeting, a room's timer or pin) takes it for a chat in the clear; an error of the omemo module the same; a contact is made no room by it} \
    {*}$::t::common -body {
        ::t::clearRoom
        set chat $::t::ROOM?join
        set ask {{chat} {
            list [c omemo is_enabled -jid $chat] [c message OutgoingEncMode $chat groupchat] \
                [expr {[catch {c webxdc Seal send_update $chat} r] ? "refused" : $r}] [c webxdc ClearAccepted $chat] \
                [expr {[catch {c groupcall Seal $chat} r] ? "refused" : $r}]
        }}
        set out [list [apply $ask $chat]]
        mock_rename ::tacky_mux SealedByOmemo SealedByOmemo.real
        mock_proc ::tacky_mux SealedByOmemo {jid} { error "the store is gone" }
        lappend out [lrange [apply $ask $chat] 0 1] [expr {"clear" in [apply $ask $chat]}] \
            [c webxdc ClearAccepted $chat] [c omemo IsRoom tybalt@capulet.lit]
        mock_rename ::tacky_mux SealedByOmemo {}
        mock_rename ::tacky_mux SealedByOmemo.real SealedByOmemo
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled {jid} { error "the store is gone" }
        lappend out [expr {"clear" in [list [expr {[catch {c webxdc Seal send_update $chat} r] ? "refused" : $r}] \
            [expr {[catch {c groupcall Seal $chat} r] ? "refused" : $r}]]}] [c webxdc ClearAccepted $chat] \
            [catch {c message OutgoingEncMode $chat groupchat}] [catch {c meetings RefuseEncrypted invite $chat}]
        mock_rename ::tacky_omemo IsEnabled {}
        mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        set out
    } -result {{0 {} clear 1 clear} {1 omemo} 0 0 0 0 0 1 1}

test omemo-muc-an-encrypted-channel-that-says-clear-is-sealed-still {since 1.5.0-beta1: an encrypted channel whose disco#info says it is clear now: lines, corrections and a plaintext resend never leave in the clear} \
    {*}$::t::common -body {
        c mux KeepChannel $::t::ROOM [dict create room lab-r@chat.capulet.lit kind text]
        ::t::clearRoom
        set s [::t::say "sealed all the same"]
        set out [list [c omemo is_enabled -jid $::t::ROOM] [llength [xsearch $s encrypted]] \
            [string first "sealed all" [::tacky::core::xml::write $s]]]
        # Its record gone, and no encryption in this build: nothing goes.
        c mux KeepChannel $::t::ROOM ""
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled {jid} { return 0 }
        c conn clear
        catch {c message send -chat $::t::ROOM?join -body "never plain"}
        ::t::settle
        mock_rename ::tacky_omemo IsEnabled {}
        mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        lappend out [llength [lmap m [::t::sent] { if {[llength [xsearch $m encrypted]]} continue; set m }]]
    } -result {1 1 -1 0}

test omemo-muc-mux-lobby-stays-in-the-clear {a MUX room's lobby (its own JID) is no channel: semi-anonymous, in the clear, switch refused as for any open room} \
    {*}$::t::common -body {
        ::t::up
        ::t::joinChannel {http://jabber.org/protocol/muc muc_open muc_semianonymous} {} $::t::ROOM
        set s [::t::say "hello lobby"]
        list [c omemo is_enabled -jid $::t::ROOM] [dict get [c omemo room_status -jid $::t::ROOM] channel] \
            [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {0 0 0 {hello lobby}}

test omemo-muc-mux-channel-member-without-keys-is-left-out {a channel member with no OMEMO device (a guest without a bundle) is left out and named, the others get the send, as in any OMEMO room} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11
        ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member 1234567890123456@guest.capulet.lit member]
        ::t::joinChannel $::t::PRIVATE {}
        set s [::t::say "hi guest"]
        list [llength [xsearch $s encrypted]] [dict get [lindex [::t::rows] end] omemo_left_out] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result {1 1234567890123456@guest.capulet.lit {{jid 1234567890123456@guest.capulet.lit reason no_devices}}}

test omemo-muc-empty-member-list-is-asked-again-before-a-send {a member whose device list was empty when read (not a contact: no +notify of a change) has it asked again by the next send, which waits for it and reaches the device listed since} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        set before [lindex [lsearch -inline -index 1 [lmap m [dict get [c omemo room_status -jid $::t::ROOM] members] { list [dict get $m keys] [dict get $m jid] }] $::t::MERC] 0]
        ::t::device $::t::MERC 21; ::t::publish $::t::MERC v2 {21}
        set s [::t::say "you are listed now"]
        list $before [::t::keyed $s] [dict get [lindex [::t::rows] end] omemo_left_out]
    } -result {0 {11 21} {}}

test omemo-muc-mux-channel-followed-over-mucsub-alone-is-encrypted {a MUX channel followed over MUC/Sub without a join (the native subscription alone) has its member lists asked once it described itself, and a send to it goes out encrypted to its members (interop IO-2)} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE member $::t::ROMEO owner]
        c muc SubRoom $::t::ROOM
        set q ""
        foreach st [c conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::t::ROOM
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
        }
        c conn feed [j iq -type result -from $::t::ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f [list https://ns.another.im/mux/0 {*}$::t::PRIVATE] { j feature -var $f }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                    j field -var room { j value -body lab-r@chat.capulet.lit }
                    j field -var kind { j value -body text }
                }
            }
        }]
        ::t::settle
        set s [::t::say "over mucsub"]
        list [c muc is_joined -jid $::t::ROOM] [dict get [c omemo room_status -jid $::t::ROOM] member_list] \
            [::t::keyed $s]
    } -result {0 complete 11}

test omemo-muc-mux-channel-with-the-native-join-alone-is-followed-and-encrypted {a send to a MUX channel known from its room (the native join and subscription alone: no XEP-0045 join, no MUC/Sub event yet) follows the channel, asks what it is and its member lists, and goes out encrypted (interop IO-2)} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE member $::t::ROMEO owner]
        c mux KeepChannel $::t::ROOM [dict create room lab-r@chat.capulet.lit kind text]
        c message send -chat $::t::ROOM?join -body "native only"
        ::t::settle
        set held [llength [::t::sent]]
        set q ""
        foreach st [c conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::t::ROOM
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
        }
        c conn feed [j iq -type result -from $::t::ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f [list https://ns.another.im/mux/0 {*}$::t::PRIVATE] { j feature -var $f }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                    j field -var room { j value -body lab-r@chat.capulet.lit }
                    j field -var kind { j value -body text }
                }
            }
        }]
        ::t::settle
        list $held [expr {$q ne ""}] [llength [::t::sent]] [::t::keyed [lindex [::t::sent] end]]
    } -result {0 1 1 11}

test omemo-muc-mux-channel-copy-of-a-member-no-longer-listed-is-read {a channel's copy of a message from someone not on the member list as this client has it now (left since; at a catch-up the list is not in yet) whose occupant-id it never paired is read as the JID the service's item names instead of being filed unreadable, and the pairing is kept (interop IO-3)} \
    {*}$::t::common -body {
        ::t::channelRoom
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        # Romeo's keys known (a send to him), then he is no member any more.
        ::t::say "hello romeo"
        c conn feed [j message -from $::t::ROOM {
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation none -jid $::t::ROMEO }
        }]
        ::t::settle
        set listed [expr {$::t::ROMEO in [::t::memberJids]}]
        # His message from before he left, under an occupant-id never seen.
        set item [j x -ns http://jabber.org/protocol/muc#user { j item -jid $::t::ROMEO }]
        c conn feed [::t::groupchat $h $::t::ROMEO romeo-was-here occ-unseen "written before he left" v2 "" [list $item]]
        ::t::settle
        list $listed [expr {"written before he left" in [::t::bodies]}] [c omemo OccupantJid $::t::ROOM occ-unseen]
    } -result [list 0 1 $::t::ROMEO]

test omemo-muc-mux-channel-that-never-answers-fails-the-send {a send to a channel that never says what it is (its disco#info unanswered) waits CHANNEL_WAIT_MS, then fails `encrypt` and is never written in the clear; one written after that fails at once} \
    {*}$::t::common -body {
        ::t::up
        c mux KeepChannel $::t::ROOM [dict create room lab-r@chat.capulet.lit kind text]
        tacky::clock freeze
        try {
            c message send -chat $::t::ROOM?join -body "into the void"
            ::t::settle
            set waiting [dict get [lindex [::t::rows] end] server_status]
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS - 1000}]
            ::t::settle
            set still [dict get [lindex [::t::rows] end] server_status]
            tacky::clock advance 1000
            ::t::settle
            set row [lindex [::t::rows] end]
            c message send -chat $::t::ROOM?join -body "again"
            ::t::settle
            set row2 [lindex [::t::rows] end]
        } finally {
            tacky::clock thaw -drop
        }
        list [expr {$waiting ne "failed"}] [expr {$still ne "failed"}] \
            [dict get $row server_status] [dict get $row fail_reason] \
            [dict get $row2 server_status] [llength [::t::sent]]
    } -result {1 1 failed encrypt failed 0}

test omemo-muc-mux-channel-copy-names-its-sender-by-item {a channel's copy of a message whose occupant-id this client never paired with a JID is read as the member its muc#user item names (the service's mark, interop IO-1); one naming another JID than the device that wrote it does not open} \
    {*}$::t::common -body {
        ::t::channelRoom
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set item [j x -ns http://jabber.org/protocol/muc#user { j item -jid $::t::ROMEO }]
        c conn feed [::t::groupchat $h $::t::ROMEO ghost occ-unpaired "by item" v2 "" [list $item]]
        ::t::settle
        set bad [j x -ns http://jabber.org/protocol/muc#user { j item -jid stranger@evil.lit }]
        c conn feed [::t::groupchat $h $::t::ROMEO ghost2 occ-unpaired2 "by a stranger" v2 "" [list $bad]]
        ::t::settle
        list [expr {"by item" in [::t::bodies]}] [expr {"by a stranger" in [::t::bodies]}]
    } -result {1 0}

test omemo-muc-mux-guest-device-is-encrypted-to-unasked {blind trust off, a channel member the room marks a guest (its item's <guest/>, presence or member list) has its undecided device encrypted to there, is named a guest, is never asked about as a new device (no contact of ours); the mark goes when an item without it comes, and a member's undecided device is still left out} \
    {*}$::t::common -body {
        set G 7777777777777777@guest.capulet.lit
        ::t::up
        c omemo set_blind_trust -value 0
        ::t::device $G 31; ::t::device $::t::MERC 21
        ::t::publish $G v2 {31}; ::t::publish $::t::MERC v2 {21}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::MERC member $G member]
        set ::t::GUESTS [list $G]
        ::t::joinChannel $::t::PRIVATE {}
        c conn feed [j presence -from $::t::ROOM/visitor {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-g
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid $G/web { j guest -ns https://ns.another.im/mux/0 }
            }
        }]
        ::t::settle
        set s [::t::say "hello guest"]
        set keys [::t::keyed $s]
        set st [c omemo room_status -jid $::t::ROOM]
        set guestRow [lsearch -inline -index 1 [lmap m [dict get $st members] { list [dict get $m guest] [dict get $m jid] }] $G]
        set newDev [lmap e [::t::events <NewDevice>] { dict get $e -jid }]
        c conn feed [::t::presence visitor $G/web member occ-g]
        ::t::settle
        list $keys [dict get [lindex [::t::rows] end] omemo_left_out] $guestRow \
            [expr {$G in $newDev}] [c muc IsGuest $::t::ROOM $G]
    } -result [list 31 $::t::MERC [list 1 7777777777777777@guest.capulet.lit] 0 0]

test omemo-muc-mux-a-verified-guest-is-weighed-as-anyone {a guest of a channel one of whose devices the user verified is a guest no more: another device of theirs is not encrypted to unasked} \
    {*}$::t::common -body {
        set G 7777777777777777@guest.capulet.lit
        ::t::up
        ::t::device $G 31; ::t::device $G 32; ::t::device $::t::MERC 21
        ::t::publish $G v2 {31 32}; ::t::publish $::t::MERC v2 {21}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::MERC member $G member]
        set ::t::GUESTS [list $G]
        ::t::joinChannel $::t::PRIVATE {}
        ::t::settle
        set out [list [::t::keyed [::t::say "hello guest"]]]
        c omemo trust -jid $G -device 31 -state trusted
        list {*}$out [::t::keyed [::t::say "hello you"]] [c omemo IsGuestIn $::t::ROOM $G]
    } -result {{21 31 32} {21 31} 0}

test omemo-muc-guest-mark-of-a-plain-room-makes-no-guest {blind trust off, a room that is no MUX channel marking a member a guest (its member list's <guest/>) makes no guest: their undecided device is left out, asked about, still an untrusted sender's, and they are named no guest} \
    {*}$::t::common -body {
        ::t::up
        c omemo set_blind_trust -value 0
        ::t::device $::t::MERC 21; ::t::publish $::t::MERC v2 {21}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::MERC member]
        set ::t::GUESTS [list $::t::MERC]
        ::t::join $::t::PRIVATE {}
        set s [::t::say "hello plain room"]
        set row [lsearch -inline -index 1 [lmap m [dict get [c omemo room_status -jid $::t::ROOM] members] {
            list [dict get $m guest] [dict get $m jid] }] $::t::MERC]
        set fp [dict get [c omemo Row $::t::MERC 21] key]
        list [llength [::t::sent]] [lindex $row 0] [c muc IsGuest $::t::ROOM $::t::MERC] \
            [c omemo Usable $::t::MERC 21 0] [c omemo senderUntrusted $::t::MERC $fp] \
            [expr {$::t::MERC in [lmap e [::t::events <NewDevice>] { dict get $e -jid }]}]
    } -result {0 0 0 0 1 1}

test omemo-muc-mux-guest-mark-never-silences-a-contact {blind trust off, a roster contact a channel marks a guest still has a new device of theirs asked about} \
    {*}$::t::common -body {
        set G 7777777777777777@guest.capulet.lit
        ::t::up
        c omemo set_blind_trust -value 0
        c conn feed [j iq -type set -id push1 -from $::t::JBARE {
            j query -ns jabber:iq:roster { j item -jid $G -subscription both }
        }]
        ::t::settle
        ::t::device $G 31; ::t::publish $G v2 {31}
        set ::t::MEMBERS [list $::t::JBARE owner $G member]
        set ::t::GUESTS [list $G]
        ::t::joinChannel $::t::PRIVATE {}
        ::t::say "hello contact"
        list [c muc IsGuest $::t::ROOM $G] [expr {[c roster itemOf $G] ne ""}] \
            [expr {$G in [lmap e [::t::events <NewDevice>] { dict get $e -jid }]}]
    } -result {1 1 1}

test omemo-muc-mux-guest-mark-stays-in-its-channel {blind trust off, a channel's guest mark does not reach a one-to-one chat (a chat with the guest is encrypted to no undecided device of theirs, a key of theirs is an untrusted sender's) nor holds once a device of theirs is verified (an undecided one is left out of the channel's send)} \
    {*}$::t::common -body {
        set G 7777777777777777@guest.capulet.lit
        ::t::up
        c omemo set_blind_trust -value 0
        ::t::device $G 31; ::t::device $G 32; ::t::device $::t::MERC 21
        ::t::publish $G v2 {31}; ::t::publish $::t::MERC v2 {21}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::MERC member $G member]
        set ::t::GUESTS [list $G]
        ::t::joinChannel $::t::PRIVATE {}
        c omemo trust -jid $::t::MERC -device 21 -state trusted
        set inChannel [::t::keyed [::t::say "hello guest"]]
        set plan [c omemo Plan [list $G] v2]
        set fp [dict get [c omemo Row $G 31] key]
        set untrusted [c omemo senderUntrusted $G $fp]
        set usable [c omemo Usable $G 31 0]
        # A device of the guest's verified: the mark no longer speaks for
        # their other devices.
        ::t::publish $G v2 {31 32}
        c omemo trust -jid $G -device 31 -state trusted
        c omemo FetchDevicelist $G v2
        ::t::settle
        set after [::t::keyed [::t::say "after the check"]]
        list $inChannel [dict get $plan status] $untrusted $usable $after
    } -result {{21 31} no_recipients 1 0 {21 31}}

test omemo-muc-voice-binding-signs-and-vouches {a call key's binding is signed by this device and vouched for under its own key (ok, trusted); a tampered one is bad; a device whose key is not held is unknown} \
    {*}$::t::common -body {
        ::t::up
        set dev [c omemo VoiceDevice]
        set bytes "another.im voice omemo 0 test"
        set signed [c omemo VoiceSign $bytes]
        set ok [c omemo VoiceVouch $::t::JBARE $dev $bytes [dict get $signed sig]]
        set bad [c omemo VoiceVouch $::t::JBARE $dev "$bytes!" [dict get $signed sig]]
        set unknown [c omemo VoiceVouch $::t::ROMEO 99 $bytes [dict get $signed sig]]
        list [expr {$dev > 0}] [dict get $signed jid] [expr {[dict get $signed device] == $dev}] \
            [string length [dict get $signed sig]] [dict get $ok verify] [dict get $ok trust] \
            [dict get $bad verify] [dict get $unknown verify]
    } -result [list 1 $::t::JBARE 1 64 ok trusted bad unknown]

# -- Eligibility --------------------------------------------------------------

test omemo-muc-private-room-is-eligible-and-on {a members-only, non-anonymous room can use OMEMO and does by default} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set st [c omemo room_status -jid $::t::ROOM]
        list [dict get $st eligible] [dict get $st reasons] [dict get $st enabled] \
            [c omemo is_enabled -jid $::t::ROOM] [dict get $st member_list] [::t::memberJids] \
            [dict get $st offered]
    } -result [list 1 {} 1 1 complete [list $::t::MERC $::t::ROMEO] 1]

test omemo-muc-public-room-is-refused {a room anyone may join, or that hides real JIDs, cannot be switched on, and its messages go in the clear} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_open muc_semianonymous} {}
        set st [c omemo room_status -jid $::t::ROOM]
        set r [catch {c omemo set_enabled -jid $::t::ROOM -value 1} err]
        set s [::t::say "hello all"]
        list [dict get $st eligible] [dict get $st reasons] [c omemo is_enabled -jid $::t::ROOM] \
            $r $err [llength [xsearch $s encrypted]] [xsearch $s body -get body] [dict get $st offered]
    } -result {0 {not_members_only anonymous} 0 1 {OMEMO needs a members-only, non-anonymous room; lab@chat.capulet.lit is not (not_members_only, anonymous)} 0 {hello all} 0}

test omemo-muc-anonymous-room-refused {a room that hides real JIDs cannot be switched on} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_membersonly muc_semianonymous} {}
        list [dict get [c omemo room_status -jid $::t::ROOM] reasons] \
            [catch {c omemo set_enabled -jid $::t::ROOM -value 1}]
    } -result {anonymous 1}

test omemo-muc-unknown-room-refused {a room that has never said what it is cannot be switched on} \
    {*}$::t::common -body {
        ::t::up
        list [dict get [c omemo room_status -jid $::t::ROOM] reasons] \
            [catch {c omemo set_enabled -jid $::t::ROOM?join -value 1}]
    } -result {unknown 1}

test omemo-muc-remembers-an-open-room {a room seen open is still known as one after leaving it} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_open muc_semianonymous} {}
        ::t::leave
        dict get [c omemo room_status -jid $::t::ROOM] reasons
    } -result {not_members_only anonymous}

# A "room" joined at $jid, a contact's bare JID: its server answers the
# disco#info for an account, the contact's own presence (nick juliet, 110)
# completes the join, and the leave.
proc ::t::joinContact {jid} {
    c muc join -jid $jid -nick juliet
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $jid
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c conn feed [j iq -type result -from $jid -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
            j feature -var http://jabber.org/protocol/disco#info
        }
    }]
    foreach type {"" unavailable} role {moderator none} {
        if {$type eq "unavailable"} { c muc leave -jid $jid }
        set attrs [list -from $jid/juliet]
        if {$type ne ""} { lappend attrs -type $type }
        c conn feed [j presence {*}$attrs {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role $role -affiliation owner
                j status -code 110
            }
        }]
        settle
    }
}

test omemo-muc-contact-joined-as-a-room-keeps-its-chat-choice {a contact's bare JID joined as a room, its server answering for an account, is no room once left: its 1:1 chat keeps the user's OMEMO choice, and nothing of it is kept as a room's} \
    {*}$::t::common -body {
        ::t::up
        c omemo set_enabled -jid $::t::ROMEO -value 0
        ::t::joinContact $::t::ROMEO
        set st [c omemo chat_state -jid $::t::ROMEO]
        list [dict get $st enabled] [dict get $st explicit] [dict get $st reason] \
            [[c store] module_prefix [c account_id] muc_features $::t::ROMEO]
    } -result {0 1 off_by_user {}}

test omemo-muc-contact-kept-as-a-room-before-is-forgotten-when-it-answers-as-none {what an older build kept of a contact's JID joined as a room (its chat then refusing OMEMO) goes once the JID answers as no room, and the chat can be switched on again} \
    {*}$::t::common -body {
        [c store] commit [list [::tacky::core::storage::op_module_put_text \
            [c account_id] muc_features $::t::ROMEO -]]
        ::t::up
        set before [dict get [c omemo chat_state -jid $::t::ROMEO] reason]
        set refused [catch {c omemo set_enabled -jid $::t::ROMEO -value 1}]
        ::t::joinContact $::t::ROMEO
        set again [catch {c omemo set_enabled -jid $::t::ROMEO -value 1}]
        list $before $refused $again [dict get [c omemo chat_state -jid $::t::ROMEO] reason] \
            [[c store] module_prefix [c account_id] muc_features $::t::ROMEO]
    } -result {room_not_eligible 1 0 explicit {}}

test omemo-muc-room-turning-public-is-told {a room that stops being private, or becomes so, says <Enabled> once, against what it said the time before} \
    {*}$::t::common -body {
        ::t::up
        ::t::join $::t::PRIVATE {}
        ::t::leave
        ::t::join $::t::PRIVATE {}
        ::t::leave
        ::t::join {http://jabber.org/protocol/muc muc_open muc_nonanonymous} {}
        lmap e [::t::events <Enabled>] {
            if {[dict get $e -jid] ne $::t::ROOM} continue
            dict get $e -value
        }
    } -result {1 0}

test omemo-muc-room-memory-handed-to-muc {what this module kept of a room's eligibility before muc kept it is muc's at the next connection, and gone from here} \
    {*}$::t::common -body {
        set other open@chat.capulet.lit
        [c store] commit [list \
            [::tacky::core::storage::op_module_put_text [c account_id] omemo_muc eligible/$::t::ROOM ok] \
            [::tacky::core::storage::op_module_put_text [c account_id] omemo_muc eligible/$other not_members_only]]
        ::t::up
        list [dict get [c omemo room_status -jid $::t::ROOM] reasons] \
            [dict get [c omemo room_status -jid $other] reasons] [c omemo is_enabled -jid $::t::ROOM] \
            [[c store] module_prefix [c account_id] omemo_muc eligible/]
    } -result {{} not_members_only 1 {}}

# Audit S13: a room that cannot use OMEMO drives no key fetches and keeps
# no occupant-ids, whoever it names; an eligible room's are forgotten when we
# leave it on purpose.
proc ::t::fetchedFrom {jid} {
    llength [lmap s [c conn get_written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @to] ne $jid} continue
        set s
    }]
}
proc ::t::occRows {} {
    lmap {k v} [[c store] module_prefix [c account_id] omemo_muc occ/] { set k }
}

test omemo-muc-public-room-fetches-and-keeps-nothing {a non-anonymous public room's occupants are not fetched from, and their occupant-ids are not kept} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_open muc_nonanonymous urn:xmpp:occupant-id:0} \
            [list [list mal $::t::MAL/x member occ-mal] [list romeo $::t::ROMEO/garden owner occ-romeo]]
        list [::t::fetchedFrom $::t::MAL] [::t::fetchedFrom $::t::ROMEO] [::t::occRows] \
            [::t::memberJids]
    } -result {0 0 {} {}}

test omemo-muc-left-room-forgets-occupant-ids {leaving an eligible room on purpose drops the occupant-ids kept for it} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set before [::t::occRows]
        c muc leave -jid $::t::ROOM
        c conn feed [::t::presence juliet $::t::JFULL none occ-juliet 1 unavailable]
        list $before [::t::occRows]
    } -result [list [list occ/$::t::ROOM/occ-juliet occ/$::t::ROOM/occ-romeo] {}]

test omemo-muc-occupant-ids-are-capped {a room's occupant-ids are kept up to MAX_ROOM_OCCUPANT_IDS} \
    {*}$::t::common -body {
        set ::tacky_omemo_roomsender::MAX_ROOM_OCCUPANT_IDS 2
        try {
            ::t::privateRoom v2
            c conn feed [::t::presence mal $::t::MAL/x member occ-mal]
            ::t::occRows
        } finally { set ::tacky_omemo_roomsender::MAX_ROOM_OCCUPANT_IDS 2000 }
    } -result [list occ/$::t::ROOM/occ-juliet occ/$::t::ROOM/occ-romeo]

test omemo-muc-switched-off-and-on {a private room can be switched off, and back on} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c omemo set_enabled -jid $::t::ROOM -value 0
        set off [c omemo is_enabled -jid $::t::ROOM]
        set s [::t::say "in the clear"]
        c omemo set_enabled -jid $::t::ROOM -value 1
        list $off [llength [xsearch $s encrypted]] [c omemo is_enabled -jid $::t::ROOM]
    } -result {0 0 1}

# A gateway serving its network's groups as rooms relays their text there
# and could not read it encrypted: OMEMO is impossible in such a room, as in
# a 1:1 chat with a gateway's user, whatever the room says of itself, and
# the user cannot switch it on.
test omemo-muc-gateway-room-cannot-use-omemo {an eligible room whose service is a gateway is no room for OMEMO: off, refused when switched on, told as not eligible, the answer kept} \
    {*}$::t::common -body {
        set ::t::SERVICE {gateway telegram conference text}
        ::t::privateRoom v2
        set st [c omemo room_status -jid $::t::ROOM]
        set cs [c omemo chat_state -jid $::t::ROOM]
        set r [catch {c omemo set_enabled -jid $::t::ROOM -value 1} err]
        set s [::t::say "in the clear"]
        set kept [[c store] module_get_text [c account_id] omemo_muc gateway/$::t::ROOM]
        list [c omemo is_enabled -jid $::t::ROOM] [dict get $st eligible] [dict get $st reasons] \
            [dict get $cs reason] [dict get $cs peer_supports] \
            $r $err [llength [xsearch $s encrypted]] [xsearch $s body -get body] $kept
    } -result {0 0 gateway room_not_eligible no 1 {OMEMO is not possible in lab@chat.capulet.lit: a gateway serves it, and could not read an encrypted message} 0 {in the clear} 1}

# In the room, OMEMO switched off in it, then the link down: what is written
# goes into the session's queue, the stay being still ours.
proc ::t::offThenDown {} {
    variable ROOM
    privateRoom v2
    c omemo set_enabled -jid $ROOM -value 0
    say "before"
    {*}[c.conn cget -onacked] [sent]
    c conn fire_interrupted reset
    settle
    c conn clear
}
# What the resumed stream carries to $to of the queue $queued, less what was
# withdrawn, and of what is written since: {words sealed} each.
proc ::t::leaves {queued to} {
    set gone [c conn get_withdrawn]
    lmap s [concat $queued [c conn get_written]] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $to} continue
        if {$s in $queued && [list [xsearch $s -get @id] $to] in $gone} continue
        list [xsearch $s body -get body] [llength [xsearch $s encrypted]]
    }
}
proc ::t::resume {} {
    c conn fire_ready 1
    settle
    for {set n 0} {$n < 8} {incr n} {
        set open [lmap s [c conn get_written] {
            if {[xsearch $s query -ns urn:xmpp:mam:2] eq "" || [tacky_mam_answered $s]} continue
            set s
        }]
        if {![llength $open]} return
        foreach iq $open { tacky_mam_answer $iq {} true ::c }
        settle
    }
}

foreach {what jid went} {bare {$::t::ROOM} 0 chat {$::t::ROOM?join} 0 written-before {$::t::ROOM} 1} {
    test omemo-muc-a-line-in-the-clear-then-omemo-on-while-the-link-is-down-$what \
        "a room's line and correction in the clear in the session's queue, OMEMO switched on in the room ($what) before the stream resumes: neither leaves in the clear, both go sealed once, under their ids, and a refusal is of the line's only copy unless one was written before" \
        {*}$::t::common -body [string map [list @JID@ $jid @WENT@ $went] {
            ::t::offThenDown
            c message send -chat $::t::ROOM?join -body "not for all"
            c message edit -chat $::t::ROOM?join -id [dict get [lindex [::t::rows] 0] id] -body "corrected"
            ::t::settle
            set queued [::t::sent]
            set ids [lmap s $queued { xsearch $s -get @id }]
            if {@WENT@} { c conn went $ids }
            c conn clear
            c omemo set_enabled -jid "@JID@" -value 1
            ::t::settle
            ::t::resume
            set left [::t::leaves $queued $::t::ROOM]
            list [llength $queued] [lmap l $left { lindex $l 1 }] [string match "*not for all*" $left] \
                [expr {[lsort [lmap s [::t::sent] { xsearch $s -get @id }]] eq [lsort $ids]}] \
                [dict get [lindex [::t::rows] end] encryption] [dict get [lindex [::t::rows] end] server_status] \
                [c message RefusedInRoom $::t::ROOM [dict get [lindex [::t::rows] end] own_id] "not in"]
        }] -result [list 2 {1 1} 0 1 omemo pending [expr {!$went}]]
}

test omemo-muc-a-line-in-the-clear-while-the-link-is-down-goes-as-it-was \
    {the same line with no switch: it stays in the session's queue and goes once, in the clear} \
    {*}$::t::common -body {
        ::t::offThenDown
        c message send -chat $::t::ROOM?join -body "for all"
        ::t::settle
        set queued [::t::sent]
        c conn clear
        ::t::resume
        list [::t::leaves $queued $::t::ROOM] [c conn get_withdrawn]
    } -result {{{{for all} 0}} {}}

test omemo-muc-omemo-on-in-a-room-takes-nothing-back-of-another-or-of-a-private-chat \
    {OMEMO switched on in a room while the link is down: lines and corrections in the clear to another room, to an occupant and to a contact stay in the session's queue} \
    {*}$::t::common -body {
        ::t::offThenDown
        set lab $::t::ROOM
        foreach jid {tybalt@capulet.lit other@chat.capulet.lit?join} { c omemo set_enabled -jid $jid -value 0 }
        foreach chat {other@chat.capulet.lit?join lab@chat.capulet.lit/romeo tybalt@capulet.lit} {
            c message send -chat $chat -body one
            c message edit -chat $chat -id [dict get [lindex [c message messagestore rows $chat] end] id] -body two
        }
        ::t::settle
        set queued [lmap s [c conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }]
        c omemo set_enabled -jid $lab -value 1
        ::t::settle
        list [llength $queued] [lmap s $queued { llength [xsearch $s encrypted] }] [c conn get_withdrawn]
    } -result {6 {0 0 0 0 0 0} {}}

# The first time a room is seen its service has not said yet whether it is a
# gateway: a send waits for that answer and then goes as the room does.
proc ::t::waitingSend {text} {
    variable ROOM
    c message send -chat $ROOM?join -body $text
    set held [llength [::t::sent]]
    set ::t::SERVICE $::t::later
    ::t::settle
    list $held [lindex [::t::sent] end] [dict get [lindex [::t::rows] end] encryption] \
        [dict get [lindex [::t::rows] end] server_status]
}

test omemo-muc-send-waits-for-the-service-then-goes-in-the-clear-to-a-gateway {a send to a room whose service has not answered waits; the service a gateway, it goes in the clear, unstamped} \
    {*}$::t::common -body {
        set ::t::SERVICE silent
        set ::t::later {gateway telegram conference text}
        ::t::privateRoom v2
        set before [c omemo is_enabled -jid $::t::ROOM]
        lassign [::t::waitingSend "hello gateway"] held s enc status
        list $before $held [llength [xsearch $s encrypted]] [xsearch $s body -get body] $enc \
            [c omemo is_enabled -jid $::t::ROOM]
    } -result {1 0 0 {hello gateway} {} 0}

test omemo-muc-send-waits-for-the-service-then-goes-encrypted-to-a-room {a send to a room whose service has not answered waits; the service no gateway, it goes encrypted} \
    {*}$::t::common -body {
        set ::t::SERVICE silent
        set ::t::later {conference text}
        ::t::privateRoom v2
        lassign [::t::waitingSend "hello lab"] held s enc status
        list $held [llength [xsearch $s encrypted]] $enc
    } -result {0 1 omemo}

test omemo-muc-switched-on-send-to-a-gateway-room-fails-closed {a send the user switched the room on for, waiting when the service turns out a gateway, fails and never goes in the clear} \
    {*}$::t::common -body {
        set ::t::SERVICE silent
        set ::t::later {gateway telegram conference text}
        ::t::privateRoom v2
        c omemo set_enabled -jid $::t::ROOM -value 1
        lassign [::t::waitingSend "secret"] held s enc status
        list $held [llength [::t::sent]] $status [c omemo is_enabled -jid $::t::ROOM] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {0 0 failed 1 room_was_encrypted}

test omemo-muc-a-silent-service-is-no-gateway {a service whose disco#info errors is taken as no gateway: the waiting send goes encrypted} \
    {*}$::t::common -body {
        set ::t::SERVICE silent
        ::t::privateRoom v2
        c message send -chat $::t::ROOM?join -body "still private"
        set held [llength [::t::sent]]
        foreach st [c conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq [jid domain $::t::ROOM]} {
                c conn feed [j iq -type error -from [jid domain $::t::ROOM] -id [xsearch $st -get @id] {
                    j error -type cancel { j remote-server-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        ::t::settle
        list $held [llength [xsearch [lindex [::t::sent] end] encrypted]]
    } -result {0 1}

test omemo-muc-room-of-a-plain-service-stays-on {an eligible room whose service is no gateway stays on, the answer kept} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        list [c omemo is_enabled -jid $::t::ROOM] \
            [[c store] module_get_text [c account_id] omemo_muc gateway/$::t::ROOM]
    } -result {1 0}

# -- Sending ------------------------------------------------------------------

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-sends-to-every-device-of-every-member-$::p \
        "a room message is encrypted to each device of each member, not to this device ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            set s [::t::say "to the lab"]
            set me [c omemo device_id]
            set out [list [dict get [lindex [xsearch $s encrypted] 0] ns] \
                [expr {[::t::keyed $s] eq [lsort -integer [list 11 12 21]]}]]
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
        list [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::xmpp::client::omemo::FALLBACK_BODY]}] \
            [lmap e [xsearch $s encryption -ns urn:xmpp:eme:0] {
                list [expr {[xsearch $e -get @namespace] eq [::xmpp::client::omemo::ns $::t::P]}] [xsearch $e -get @name]
            }] \
            [llength [xsearch $s store -ns urn:xmpp:hints]] \
            [string first "fair verona" [::tacky::core::xml::write $s]] \
            [::t::bodies]
    } -result {1 {{1 {}}} 1 -1 {{fair verona}}}

# Issue 12 (bmt, app 0.7.18): one member none of whose devices can be
# encrypted to no longer stops the room; the others get it, the row names
# whom it left out and <MembersUnreachable> says it went out (-sent 1).
test omemo-muc-member-without-devices-is-left-out {a member with no OMEMO device is left out of the send, which goes to the others, and the row, the event and the room status name him} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11
        ::t::publish $::t::ROMEO $::t::P {11}
        set ::t::MEMBERS [list $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        set s [::t::say "anyone?"]
        set row [lindex [::t::rows] end]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        set msg [c message messagestore lastMessage $::t::ROOM?join]
        list [lindex [::t::readAs $::t::H($::t::ROMEO,11) $s] 0] [dict get $row server_status] \
            [dict get $row omemo_left_out] [dict get $msg omemo_left_out] \
            [::t::events <MembersUnreachable>] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list anyone? pending [list $::t::MERC] [list $::t::MERC] \
        [list [list -jid $::t::ROOM -members [list [list jid $::t::MERC reason no_devices]] -sent 1]] \
        [list [list jid $::t::MERC reason no_devices]]]

test omemo-muc-no-member-reachable-fails-closed {a send that reaches no member but us still fails, and names who stopped it} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        set s [::t::say "anyone?"]
        set row [lindex [::t::rows] end]
        list $s [dict get $row server_status] [dict get $row fail_reason] \
            [dict get $row omemo_left_out] [::t::events <MembersUnreachable>] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable_sent]
    } -result [list {} failed encrypt {} \
        [list [list -jid $::t::ROOM -members [list [list jid $::t::MERC reason no_devices]] -sent 0]] \
        [list [list jid $::t::MERC reason no_devices]] 0]

test omemo-muc-everyone-reached-leaves-no-one-out {a send that reaches every member names no one on its row, and clears what the last one left out} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo trust -jid $::t::MERC -device 21 -state untrusted
        ::t::say "first"
        set before [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
        c omemo trust -jid $::t::MERC -device 21 -state trusted
        set s [::t::say "second"]
        set msg [c message messagestore lastMessage $::t::ROOM?join]
        list $before [expr {21 in [::t::keyed $s]}] [dict get [lindex [::t::rows] end] omemo_left_out] \
            [dict exists $msg omemo_left_out] [dict get [c omemo room_status -jid $::t::ROOM] unreachable] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable_sent]
    } -result [list [list [list jid $::t::MERC reason no_usable_device]] 1 {} 0 {} 0]



test omemo-muc-untrusted-member-is-left-out {a member whose every device is untrusted gets no key, and the send goes to the others, naming him} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo trust -jid $::t::MERC -device 21 -state untrusted
        set s [::t::say "secret"]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        list [::t::keyed $s] [lindex [::t::readAs $::t::H($::t::ROMEO,11) $s] 0] \
            [dict get [lindex [::t::rows] end] omemo_left_out] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list {11 12} secret [list $::t::MERC] [list [list jid $::t::MERC reason no_usable_device]]]

# The rule of a room send (issue 12), as Conversations keeps it under BTBV:
# a key never verified nor refused is encrypted to under blind trust, a
# refused, compromised or (past a verification) undecided one is not, and a
# member left with no usable device is left out while the others get it.
test omemo-muc-undecided-member-gets-the-send-under-blind-trust {under blind trust a member whose keys were never verified nor refused is encrypted to, and no one is left out} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set s [::t::say "blind"]
        ::t::learnJuliet $::t::H($::t::MERC,21) $::t::P
        list [c omemo trustOf $::t::MERC 21] [::t::keyed $s] \
            [lindex [::t::readAs $::t::H($::t::MERC,21) $s] 0] \
            [dict get [lindex [::t::rows] end] omemo_left_out] [::t::events <MembersUnreachable>]
    } -result [list undecided {11 12 21} blind {} {}]

test omemo-muc-strict-trust-leaves-an-undecided-member-out {blind trust off, a member with only undecided keys is left out and named, and the members with trusted keys get the send} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo set_blind_trust -value 0
        c omemo trust -jid $::t::ROMEO -device 11 -state trusted
        c omemo trust -jid $::t::ROMEO -device 12 -state trusted
        set s [::t::say "strict"]
        set row [lindex [::t::rows] end]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        list [::t::keyed $s] [lindex [::t::readAs $::t::H($::t::ROMEO,11) $s] 0] \
            [dict get $row server_status] [dict get $row omemo_left_out] \
            [::t::events <MembersUnreachable>] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable_sent]
    } -result [list {11 12} strict pending [list $::t::MERC] \
        [list [list -jid $::t::ROOM -members [list [list jid $::t::MERC reason no_usable_device]] -sent 1]] 1]

test omemo-muc-new-device-of-a-verified-member-is-skipped {a member who verified a device has his undecided one skipped, and is not left out: the verified device gets the send} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo trust -jid $::t::ROMEO -device 11 -state trusted
        set s [::t::say "verified"]
        list [::t::keyed $s] [dict get [lindex [::t::rows] end] omemo_left_out] \
            [::t::events <MembersUnreachable>]
    } -result [list {11 21} {} {}]

test omemo-muc-member-whose-key-changed-is-left-out {a member whose only device came back under another key while unverified (compromised) gets no key, blind trust or not, and the send goes to the others, naming him} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::say "first"
        # Strict while the key changes, so it is recorded, not taken
        # (AutoAcceptKey); blind trust back on does not undo that.
        c omemo set_blind_trust -value 0
        set h [omemo_peer $::t::MERC 21]
        srv put $::t::MERC [::xmpp::client::omemo::bundlesNode $::t::P 21] \
            [expr {$::t::P eq "v2" ? 21 : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$h bundle $::t::P]]
        c omemo FetchBundle $::t::MERC 21 $::t::P [list apply {args {}}]
        ::t::settle
        c omemo set_blind_trust -value 1
        set ::_emitted {}
        set s [::t::say "second"]
        list [c omemo trustOf $::t::MERC 21] [::t::keyed $s] \
            [dict get [lindex [::t::rows] end] omemo_left_out] \
            [::t::events <MembersUnreachable>]
    } -result [list compromised {11 12} [list $::t::MERC] \
        [list [list -jid $::t::ROOM -members [list [list jid $::t::MERC reason no_usable_device]] -sent 1]]]

test omemo-muc-member-bundle-published-after-its-list-still-gets-the-send {a member's device whose bundle was not there when its list was read, and is published just after, is fetched again by the send that finds the member unreachable, and the send goes out to it} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO $::t::P {11}
        srv put $::t::MERC [::xmpp::client::omemo::devicesNode $::t::P] current \
            [::xmpp::client::omemo::deviceListToNode $::t::P {21}]
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member $::t::MERC admin]
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        ::t::publish $::t::MERC $::t::P {21}
        set s [::t::say "late keys"]
        ::t::learnJuliet $::t::H($::t::MERC,21) $::t::P
        list [lindex [::t::readAs $::t::H($::t::MERC,21) $s] 0] [::t::events <MembersUnreachable>]
    } -result {{late keys} {}}

# The member list queries written since the last clear.
proc ::t::adminQueries {} {
    set out {}
    foreach s [c conn get_written] {
        if {[xsearch $s query -ns http://jabber.org/protocol/muc#admin] ne ""} { lappend out $s }
    }
    return $out
}

test omemo-muc-members-stale-reply-ignored {a list answered for an earlier join does not land in the next} \
    {*}$::t::common -body {
        ::t::up
        set ::t::hold 1
        c conn clear
        ::t::join $::t::PRIVATE {}
        set old [::t::adminQueries]
        ::t::leave
        ::t::join $::t::PRIVATE {}
        foreach q $old {
            c conn feed [j iq -type result -id [xsearch $q -get @id] -from $::t::ROOM {
                j query -ns http://jabber.org/protocol/muc#admin {
                    j item -affiliation member -jid $::t::MAL
                }
            }]
        }
        ::t::settle
        list [llength $old] [dict get [c omemo room_status -jid $::t::ROOM] member_list] [::t::memberJids]
    } -result {3 pending {}}

# Our own affiliation change, once the room takes it, is in the member list
# at once: a room need not tell its occupants of one made to someone out of
# it (MongooseIM's does not), and a member missing from the list is not
# encrypted to. One the room refuses changes nothing.
proc ::t::answerAffiliation {type} {
    variable ROOM
    foreach s [c conn get_written] {
        if {[xsearch $s -get @type] ne "set"
                || [xsearch $s query -ns http://jabber.org/protocol/muc#admin] eq ""} continue
        set id [xsearch $s -get @id]
        if {$type eq "result"} {
            c conn feed [j iq -type result -id $id -from $ROOM]
        } else {
            c conn feed [j iq -type error -id $id -from $ROOM {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
    }
    settle
}

test omemo-muc-own-affiliation-change-is-a-member-at-once {a member we add to a room, out of it and never announced by the room, is in its member list once the room answers; a refused one is not} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::join $::t::PRIVATE {}
        set before [::t::memberJids]
        c conn clear
        c muc affiliation -jid $::t::ROOM -target $::t::MAL -affiliation member
        ::t::answerAffiliation error
        set refused [::t::memberJids]
        c conn clear
        c muc affiliation -jid $::t::ROOM -target $::t::MERC -affiliation member
        ::t::answerAffiliation result
        list $before $refused [::t::memberJids]
    } -result [list {} {} [list $::t::MERC]]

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
        list [dict get $st member_list] [lmap m [dict get $st members] {dict get $m jid}] \
            [expr {[::t::keyed $s] eq [lsort -integer [list 11]]}]
    } -result [list presence [list $::t::ROMEO] 1]

test omemo-muc-trust-list-of-a-room {trust_list with a room's JID lists every member's devices, each naming its member} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        lsort [lmap row [c omemo trust_list -jid $::t::ROOM] {
            list [dict get $row jid] [dict get $row device]
        }]
    } -result [list [list $::t::MERC 21] [list $::t::ROMEO 11] [list $::t::ROMEO 12]]

test omemo-muc-rejoin-tells-the-room-trust-list {a room joined again tells its trust_list once the member list is in, though every member's device list is known already and no fetch tells it} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c muc leave -jid $::t::ROOM
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1 unavailable]
        ::t::settle
        set ::_emitted {}
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        set told [lmap e [::t::events <TrustList>] {
            if {[dict get $e -jid] ne $::t::ROOM} continue
            lsort [lmap row [dict get $e -trustList] { list [dict get $row jid] [dict get $row device] }]
        }]
        lindex $told end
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
            [::t::memberJids]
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
            [::t::memberJids]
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

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-receives-from-an-occupant-$::p \
        "a member's room message is decrypted as the real JID its presence gave ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            ::t::learnJuliet $::t::H($::t::ROMEO,11) $::p
            c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo \
                "hello lab" $::p]
            ::t::settle
            set row [lindex [::t::rows] end]
            list [dict get $row body] [dict get $row encryption] \
                [expr {[dict get $row sender_fp] eq [$::t::H($::t::ROMEO,11) fingerprint]}]
        } -result {{hello lab} omemo 1}
}
unset ::p

test omemo-muc-legacy-reaction-and-retraction-beside-the-ciphertext {in a room on OMEMO 0.3 a member's reaction and his retraction of his own message, in the clear beside a ciphertext that opened, are applied, and neither fallback text is a row (issue 75)} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        set first [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "hello lab" legacy]
        c conn feed $first
        ::t::settle
        set target [xsearch $first stanza-id -get @id]
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "👍" legacy "" [list \
            [j reactions -ns urn:xmpp:reactions:0 -id $target { j reaction -body 👍 }]]]
        ::t::settle
        set ts [dict get [lindex [::t::rows] 0] timestamp]
        set out [list [::t::bodies] \
            [dict keys [c message messagestore reactionsForMessage $::t::ROOM?join $ts]]]
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo \
            "This message was retracted." legacy "" [list \
            [j retract -ns urn:xmpp:message-retract:1 -id $target] \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1]]]
        ::t::settle
        lappend out [lmap r [::t::rows] { dict get $r retracted }]
    } -result {{{hello lab}} 👍 1}

test omemo-muc-legacy-own-retraction-goes-as-a-correction-does {our retraction in a room on OMEMO 0.3 goes as a correction does: its fallback body sealed to the members under 0.3, the <retract/> and its <fallback/> beside the ciphertext, never the whole retraction in the clear (issue 75)} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::say "mango"
        set ts [dict get [lindex [::t::rows] end] timestamp]
        c conn clear
        c message retract -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join $ts]
        ::t::settle
        set s [lindex [::t::sent] end]
        list [lmap e [xsearch $s encrypted] { ::xmpp::client::omemo::profileOf $e }] \
            [lmap c [dict get $s children] { dict get $c tag }] \
            [xsearch $s fallback -get @for] [::t::readAs $::t::H($::t::ROMEO,11) $s]
    } -result {legacy {origin-id encrypted retract body fallback encryption store} urn:xmpp:message-retract:1 {{This message was retracted.}}}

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

test omemo-muc-two-elements-of-one-namespace-leave-a-placeholder {a room message carrying two <encrypted/> of one namespace is refused unread, and the room gets the malformed placeholder and a <DecryptFailed> rather than nothing} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        set one [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "one" $::t::P]
        set two [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "two" $::t::P]
        dict lappend one children [lindex [xsearch $two encrypted] 0]
        c conn feed $one
        ::t::settle
        list [::t::bodies] [lmap e [::t::events <DecryptFailed>] { dict get $e -reason }]
    } -result {{{[OMEMO] Could not read message payload}} malformed}

test omemo-muc-occupant-id-mismatch-is-not-decrypted {a message under a nick whose presence carried another occupant-id is not read as that occupant's} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-someone-else "not me" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] \
            [dict get [lindex [::t::events <DecryptFailed>] end] -reason]
    } -result {{[OMEMO] Could not decrypt message: the room did not say who sent it} unknown_sender}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-own-reflection-confirms-the-row-$::p \
        "our own message coming back from the room confirms its row and keeps its text ($::p)" \
        {*}$::t::common -body {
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
        # On our list with its bundle, as a device of ours is.
        srv put $::t::JBARE [::xmpp::client::omemo::devicesNode $::t::P] current \
            [::xmpp::client::omemo::deviceListToNode $::t::P [list [c omemo device_id] 77]]
        srv put $::t::JBARE [::xmpp::client::omemo::bundlesNode $::t::P 77] \
            [expr {$::t::P eq "v2" ? 77 : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$h bundle $::t::P]]
        c omemo FetchDevicelist $::t::JBARE $::t::P [list apply {args {}}]
        ::t::settle
        ::t::learnJuliet $h $::t::P
        c conn feed [::t::presence juliet-phone $::t::JBARE/phone owner occ-juliet]
        c conn feed [::t::groupchat $h $::t::JBARE juliet-phone occ-juliet "from my phone" $::t::P]
        ::t::settle
        dict get [lindex [::t::rows] end] body
    } -result {from my phone}

# -- What a room says is no key (the audit of 2026-10-27, H1) -----------------
#
# A room names the real JID of who wrote a message, and nothing else vouches
# for it: anyone running a room service can claim a member wrote a key
# exchange of its own making. Such a message never moves a pin, a trust or a
# session, and never sends anything to the JID it named.

# A device under $jid's id $dev that is not $jid's: another identity key.
proc ::t::impostor {jid dev} {
    variable H
    set h [omemo_peer $jid $dev]
    set H(impostor,$jid,$dev) $h
    set ::t::Owner($h) $jid
    return $h
}

# {key trust new_key} of the row of $jid/$dev, its key told as whose it is.
proc ::t::rowOf {jid dev {real ""}} {
    set row [c omemo Row $jid $dev]
    if {$row eq ""} { return {} }
    set key [dict get $row key]
    if {$real ne ""} { set key [expr {$key eq [$real fingerprint] ? "real" : "other"}] }
    list $key [dict get $row trust] [expr {[dict get $row new_key] eq "" ? "" : "new_key"}]
}

# The messages Juliet wrote to $jid (bare, or any of its resources).
proc ::t::messagesTo {jid} {
    llength [lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [catch {jid bare [xsearch $s -get @to]} to]
                || $to ne $jid} continue
        set s
    }]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-forged-key-exchange-changes-no-pin-$::p \
        "a room message a room says a member's listed device wrote, under another identity than that device's bundle, is refused: the pin, the trust and the session stay, blind trust takes nothing, nothing is told but the claimed key ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            set real $::t::H($::t::ROMEO,11)
            set fake [::t::impostor $::t::ROMEO 11]
            ::t::learnJuliet $fake $::p
            set ::_emitted {}
            c conn clear
            c conn feed [::t::groupchat $fake $::t::ROMEO romeo occ-romeo "forged" $::p]
            ::t::settle
            # The real device still reads what Juliet sends, and is read.
            ::t::learnJuliet $real $::p
            c conn feed [::t::groupchat $real $::t::ROMEO romeo occ-romeo "real" $::p]
            ::t::settle
            list [::t::bodies] [::t::rowOf $::t::ROMEO 11 $real] \
                [llength [::t::events <TrustChanged>]] [llength [::t::events <FingerprintChanged>]] \
                [::t::messagesTo $::t::ROMEO]
        } -result [list [list {[OMEMO] Sender's identity key changed - possible MITM} real] \
            {real undecided new_key} 0 0 1]

    test omemo-muc-forged-key-exchange-over-a-session-is-refused-$::p \
        "a forged key exchange for a device we hold a session with is refused under blind trust, and the session goes on ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            set real $::t::H($::t::ROMEO,11)
            ::t::learnJuliet $real $::p
            c conn feed [::t::groupchat $real $::t::ROMEO romeo occ-romeo "one" $::p]
            ::t::settle
            set fake [::t::impostor $::t::ROMEO 11]
            ::t::learnJuliet $fake $::p
            set ::_emitted {}
            c conn feed [::t::groupchat $fake $::t::ROMEO romeo occ-romeo "forged" $::p]
            ::t::settle
            c conn feed [::t::groupchat $real $::t::ROMEO romeo occ-romeo "two" $::p]
            ::t::settle
            list [::t::bodies] [::t::rowOf $::t::ROMEO 11 $real] [llength [::t::events <TrustChanged>]]
        } -result [list [list one {[OMEMO] Sender's identity key changed - possible MITM} two] \
            {real undecided new_key} 0]
}
unset ::p

test omemo-muc-forged-key-exchange-compromises-nothing {blind trust off, a forged key exchange a room gives a member's or our own listed device leaves each undecided, never compromised} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo set_blind_trust -value 0
        set mine [::t::device $::t::JBARE 77]
        srv put $::t::JBARE [::xmpp::client::omemo::devicesNode $::t::P] current \
            [::xmpp::client::omemo::deviceListToNode $::t::P [list [c omemo device_id] 77]]
        srv put $::t::JBARE [::xmpp::client::omemo::bundlesNode $::t::P 77] \
            [expr {$::t::P eq "v2" ? 77 : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$mine bundle $::t::P]]
        c omemo FetchDevicelist $::t::JBARE $::t::P [list apply {args {}}]
        ::t::settle
        set fake [::t::impostor $::t::ROMEO 12]
        ::t::learnJuliet $fake $::t::P
        set fakeMe [::t::impostor $::t::JBARE 77]
        ::t::learnJuliet $fakeMe $::t::P
        c conn feed [::t::presence juliet-phone $::t::JBARE/phone owner occ-phone]
        set ::_emitted {}
        c conn feed [::t::groupchat $fake $::t::ROMEO romeo occ-romeo "forged" $::t::P]
        c conn feed [::t::groupchat $fakeMe $::t::JBARE juliet-phone occ-phone "forged too" $::t::P]
        ::t::settle
        list [::t::rowOf $::t::ROMEO 12 $::t::H($::t::ROMEO,12)] [::t::rowOf $::t::JBARE 77 $mine] \
            [llength [::t::events <TrustChanged>]]
    } -result {{real undecided new_key} {real undecided new_key} 0}

test omemo-muc-unlisted-device-is-refused-with-no-row {a key exchange a room says comes from a device the member's own list does not name is refused, with no row} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set fake [::t::impostor $::t::ROMEO 13]
        ::t::learnJuliet $fake $::t::P
        c conn feed [::t::groupchat $fake $::t::ROMEO romeo occ-romeo "who" $::t::P]
        ::t::settle
        list [::t::bodies] [c omemo Row $::t::ROMEO 13]
    } -result {{{[OMEMO] Message from a device the sender does not list}} {}}

test omemo-muc-no-pin-for-an-occupant-whose-list-is-unknown {a key exchange from an occupant who is no member, whose device list was never read, is not pinned (no provisional device from a room), and nothing is fetched from it} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set h [::t::device $::t::MAL 31]
        ::t::learnJuliet $h $::t::P
        c conn feed [::t::presence mallory $::t::MAL/x none occ-mal]
        c conn clear
        c conn feed [::t::groupchat $h $::t::MAL mallory occ-mal "hi" $::t::P]
        ::t::settle
        list [::t::bodies] [c omemo Row $::t::MAL 31] [::t::fetchedFrom $::t::MAL]
    } -result {{{[OMEMO] Waiting for the key of the sender's device}} {} 0}

test omemo-muc-listed-device-without-a-bundle-is-read-once-its-bundle-is-in {a key exchange from a member's listed device whose bundle is not in yet is not pinned from the message: it waits, the bundle is asked for, and it and the device's later messages are read under the bundle's key} \
    {*}$::t::common -body {
        ::t::up
        set h11 [::t::device $::t::ROMEO 11]
        set h13 [::t::device $::t::ROMEO 13]
        ::t::device $::t::MERC 21
        ::t::publish $::t::ROMEO $::t::P {11}
        ::t::publish $::t::MERC $::t::P {21}
        # 13 on the list, its bundle not published yet.
        srv put $::t::ROMEO [::xmpp::client::omemo::devicesNode $::t::P] current \
            [::xmpp::client::omemo::deviceListToNode $::t::P {11 13}]
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member $::t::MERC admin]
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        ::t::learnJuliet $h13 $::t::P
        c conn feed [::t::groupchat $h13 $::t::ROMEO romeo occ-romeo "early" $::t::P]
        ::t::settle
        set first [c omemo Row $::t::ROMEO 13]
        ::t::publish $::t::ROMEO $::t::P {11 13}
        c conn feed [::t::groupchat $h13 $::t::ROMEO romeo occ-romeo "still early" $::t::P]
        ::t::settle
        set second [::t::rowOf $::t::ROMEO 13 $h13]
        c conn feed [::t::groupchat $h13 $::t::ROMEO romeo occ-romeo "now" $::t::P]
        ::t::settle
        list [::t::bodies] $first $second
    } -result {{early {still early} now} {} {real undecided {}}}

test omemo-muc-no-heal-on-a-rooms-word {an unreadable room message a room says a member's device wrote, where we hold no session with it, sends that member nothing} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set h $::t::H($::t::ROMEO,12)
        ::t::learnJuliet $h $::t::P
        set s [::t::groupchat $h $::t::ROMEO romeo occ-romeo "x" $::t::P]
        # Its key garbled: no key exchange, so no session to read it with.
        set kids [lmap c [dict get $s children] {
            if {[dict get $c tag] eq "encrypted"} {
                set enc [::xmpp::client::omemo::encFromNode $c]
                dict set enc keys [lmap k [dict get $enc keys] {
                    dict replace $k data [string repeat \x01 48] kex 0
                }]
                set c [::xmpp::client::omemo::encToNode $enc]
            }
            set c
        }]
        dict set s children $kids
        c conn clear
        c conn feed $s
        ::t::settle
        list [lindex [::t::bodies] end] [::t::messagesTo $::t::ROMEO]
    } -result {{[OMEMO] Could not decrypt message} 0}

# A device-list +notify from $jid naming $devs under $p.
proc ::t::listPush {jid p devs} {
    j message -from $jid -to $::t::JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode $p] {
                j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode $p $devs] }
            }
        }
    }
}

test omemo-muc-device-list-events-of-members-only {a room member's device-list +notify is taken though the member is no contact; a non-member occupant's is ignored, with nothing fetched from it (the audit of 2026-10-27, M1)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::device $::t::ROMEO 14
        ::t::publish $::t::ROMEO $::t::P {11 12 14}
        ::t::device $::t::MAL 31
        ::t::publish $::t::MAL $::t::P {31}
        c conn feed [::t::presence mallory $::t::MAL/x none occ-mal]
        ::t::settle
        c conn clear
        c conn feed [::t::listPush $::t::ROMEO $::t::P {11 12 14}]
        c conn feed [::t::listPush $::t::MAL $::t::P {31}]
        ::t::settle
        list [lsort -integer [c omemo device_list -jid $::t::ROMEO]] [::t::rowOf $::t::ROMEO 14 $::t::H($::t::ROMEO,14)] \
            [c omemo Row $::t::MAL 31] [::t::fetchedFrom $::t::MAL]
    } -result {{11 12 14} {real undecided {}} {} 0}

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
    # Minutes ago, in order: an OMEMO 2 envelope's <time/> is checked against
    # the archive's stamp (XEP-0420), and the envelopes are written now.
    set base [expr {[clock seconds] - 600}]
    foreach m $msgs {
        incr i
        set stamp [clock format [expr {$base + 60 * $i}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c mam onResultMessage [j message -from $ROOM {
            j result -ns urn:xmpp:mam:2 -id arch$i -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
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

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-archive-is-read-by-occupant-id-$::p \
        "the room's archive is decrypted by the occupant-id the room vouched for, never the nick ($::p)" \
        {*}$::t::common -body {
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
            # The one with no occupant-id is nobody's: counted in the day's
            # run as unknown_sender, not a placeholder row of its own.
            lmap m [dict get [c message messagestore get latest $::t::ROOM?join 100] messages] {
                if {[dict get $m content type] eq "omemo_session"} continue
                expr {[dict getdef $m unreadable ""] eq "run"
                    ? "run:[dict get $m content unknown_sender]" : [dict get $m content body]}
            }
        } -result {archived run:1}
}
unset ::p

# -- Reactions sealed in a room (since 1.5.0) ----------------------------------

# A device's groupchat message with $content in its :2 envelope and no body
# on either side, as occupant $nick ($occ); $claims the envelope's <from/>.
proc ::t::bodiless {h real nick occ content {claims ""}} {
    variable ROOM; variable JBARE; variable JFULL
    if {$claims eq ""} { set claims $real }
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { foreach n $content { j #as-is $n } }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $ROOM
        j from -jid $claims
    }]]
    set r [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    set n [incr ::t::seq]
    return [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j origin-id -ns urn:xmpp:sid:0 -id g$n
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
    }]
}
proc ::t::reactionNode {id args} {
    j reactions -ns urn:xmpp:reactions:0 -id $id { foreach e $args { j reaction -body $e } }
}
# Romeo's "mango" in the room, stored; its stanza-id. The peers read :2.
proc ::t::mango {} {
    variable H; variable ROMEO; variable MERC
    # Its stanza-id is looked for in what goes out: one as short as `rs1`
    # comes up in some base64 by chance, once in some fifty runs.
    set ::t::seq 9900000000
    learnJuliet $H($ROMEO,11) v2
    learnJuliet $H($MERC,21) v2
    set s [groupchat $H($ROMEO,11) $ROMEO romeo occ-romeo "mango" v2]
    c conn feed $s
    settle
    return [xsearch $s stanza-id -get @id]
}
proc ::t::react {emoji} {
    variable ROOM
    set ts [dict get [lindex [rows] 0] timestamp]
    c message react -chat $ROOM?join -id [row_id_of c $ROOM?join $ts] -emoji $emoji
    settle
}
# {emoji {reactors} ...} on the mango.
proc ::t::onMango {} {
    variable ROOM
    set out {}
    dict for {e r} [c message messagestore reactionsForMessage $ROOM?join [dict get [lindex [rows] 0] timestamp]] {
        lappend out $e [dict get $r reactors]
    }
    return $out
}
# What $h reads in the :2 envelope of $stanza: {target emojis}, or why not.
proc ::t::reactionAs {h stanza} {
    variable JBARE
    set d [$h decrypt $JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch $stanza encrypted] 0]]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    set env [::tacky::core::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
    set r [xsearch $env content reactions -ns urn:xmpp:reactions:0 -get node]
    list [xsearch $r -get @id] [xsearch $r reaction -gather body] [xsearch $env to -get @jid] [xsearch $env from -get @jid]
}

foreach ::t::where {room channel} {
    test omemo-muc-a-reaction-is-sealed-in-a-$::t::where "our reaction in a $::t::where whose members are all on OMEMO 2 goes in one envelope every member's device reads, changed and taken back alike; the server sees neither the emoji nor the message" \
        {*}$::t::common -body {
            if {$::t::where eq "room"} { ::t::privateRoom v2 } else { ::t::channelRoom }
            set id [::t::mango]
            ::t::say "warm"
            c conn clear
            foreach e {👍 🎉 👍 🎉} { ::t::react $e }
            set out [::t::sent]
            list [lsort -unique [lmap s $out { lmap k [dict get $s children] { dict get $k tag } }]] \
                [lmap s $out { set x [::tacky::core::xml::write $s]
                    expr {[string first $id $x] >= 0 || [string first 👍 $x] >= 0 || [string first 🎉 $x] >= 0} }] \
                [lmap s $out { set got [::t::reactionAs $::t::H($::t::ROMEO,11) $s]
                    list [expr {[lindex $got 0] eq $id}] {*}[lrange $got 1 end] }] \
                [lindex [::t::reactionAs $::t::H($::t::MERC,21) [lindex $out 1]] 1] [::t::onMango]
        } -result {{{origin-id encrypted encryption store}} {0 0 0 0} {{1 👍 lab@chat.capulet.lit juliet@capulet.lit} {1 {👍 🎉} lab@chat.capulet.lit juliet@capulet.lit} {1 🎉 lab@chat.capulet.lit juliet@capulet.lit} {1 {} lab@chat.capulet.lit juliet@capulet.lit}} {👍 🎉} {}}
}
unset ::t::where

test omemo-muc-a-reaction-stays-clear-with-a-member-on-0.3 {a room where one member is on 0.3 alone: a message goes under both, a reaction once, in the clear, as before, since that member could read it nowhere else} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) v2
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "mango" v2]
        ::t::settle
        set m [::t::say "both"]
        c conn clear
        ::t::react 👍
        list [lsort [lmap e [xsearch $m encrypted] { ::xmpp::client::omemo::profileOf $e }]] \
            [lmap s [::t::sent] { lmap k [dict get $s children] { dict get $k tag } }]
    } -result {{legacy v2} {{origin-id reactions store}}}

test omemo-muc-a-sealed-reaction-changed-past-a-member-on-0.3 {our sealed reaction in a room, changed once a member on 0.3 alone came: one stanza, sealed for the others with the same set in the clear beside it} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set id [::t::mango]
        ::t::say "warm"
        ::t::react 👍
        # Both archives read: a reaction that waits, waits for that too.
        ::t::mamPage {}
        set ::_client c
        tacky_mam_answer [tacky_account_query] {}
        ::t::device $::t::MAL 31
        ::t::publish $::t::MAL legacy {31}
        c conn feed [::t::presence mal $::t::MAL/x member occ-mal]
        lappend ::t::MEMBERS $::t::MAL member
        ::t::say "both"
        c conn clear
        ::t::react 🎉
        set out [::t::sent]
        set s [lindex $out 0]
        set r [lindex [xsearch $s reactions -ns urn:xmpp:reactions:0] 0]
        list [lmap s $out { lmap k [dict get $s children] { dict get $k tag } }] \
            [lindex [::t::reactionAs $::t::H($::t::ROMEO,11) $s] 1] [expr {[xsearch $r -get @id] eq $id}] [xsearch $r reaction -gather body]
    } -result {{{origin-id encrypted reactions store}} {👍 🎉} 1 {👍 🎉}}

test omemo-muc-a-reaction-goes-to-a-member-who-came-later {a member added after the message is keyed for the next reaction, as for a message; none of it goes in the clear while their devices are fetched} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::mango
        ::t::say "warm"
        # Both archives read: a reaction that waits, waits for that too.
        ::t::mamPage {}
        set ::_client c
        tacky_mam_answer [tacky_account_query] {}
        set h [::t::device $::t::MAL 31]
        ::t::publish $::t::MAL v2 {31}
        ::t::learnJuliet $h v2
        c conn feed [::t::presence mal $::t::MAL/x member occ-mal]
        lappend ::t::MEMBERS $::t::MAL member
        c conn clear
        ::t::react 👍
        set out [::t::sent]
        list [lmap s $out { lmap k [dict get $s children] { dict get $k tag } }] \
            [lindex [::t::reactionAs $h [lindex $out 0]] 1]
    } -result {{{origin-id encrypted encryption store}} 👍}

test omemo-muc-a-sealed-reaction-is-applied {members' sealed reactions land on the message by who sealed them and make no row; an empty set takes one back; romeo's envelope handed on as mercutio's is dropped} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set id [::t::mango]
        c conn feed [::t::presence mercutio $::t::MERC/x admin occ-merc]
        set r $::t::H($::t::ROMEO,11)
        c conn feed [::t::bodiless $r $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 👍 🎉]]]
        c conn feed [::t::bodiless $::t::H($::t::MERC,21) $::t::MERC mercutio occ-merc [list [::t::reactionNode $id 👍]]]
        ::t::settle
        set out [list [::t::onMango]]
        c conn feed [::t::bodiless $r $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id]]]
        ::t::settle
        lappend out [::t::onMango]
        c conn feed [::t::bodiless $r $::t::ROMEO mercutio occ-merc [list [::t::reactionNode $id 🙈]]]
        ::t::settle
        lappend out [::t::onMango] [llength [::t::rows]]
    } -result {{👍 {romeo mercutio} 🎉 romeo} {👍 mercutio} {👍 mercutio} 1}

# $nick's clear set on $id as occupant $occ; $at as the archive's, seconds
# from now.
proc ::t::clearSet {id nick occ emojis {at ""}} {
    variable ROOM; variable JFULL
    set n [incr ::t::seq]
    set m [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j #as-is [reactionNode $id {*}$emojis]
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
    }]
    if {$at eq ""} {
        c conn feed $m
    } else {
        dict unset m attrs to
        set v [c message ParseResultNode [j result -ns urn:xmpp:mam:2 -id rs$n {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] + $at}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                j #as-is $m
            }
        }] $ROOM?join]
        c message ApplyPatchVerdict $ROOM?join $v 1
    }
    settle
}
# {emoji {reactors} {unsealed}} ... on the mango.
proc ::t::sealsOnMango {} {
    variable ROOM
    set out {}
    dict for {e r} [c message messagestore reactionsForMessage $ROOM?join [dict get [lindex [rows] 0] timestamp]] {
        lappend out $e [dict get $r reactors] [dict getdef $r unsealed -]
    }
    return $out
}

foreach ::t::where {room channel} {
    test omemo-muc-a-clear-reaction-does-not-replace-a-sealed-one-in-a-$::t::where "in a $::t::where a clear set under romeo's occupant id, live or archived, neither changes nor takes back the one his device sealed; mercutio, whose device seals none, reacts in the clear, changes it, and it is told as unsealed" \
        {*}$::t::common -body {
            if {$::t::where eq "room"} { ::t::privateRoom v2 } else { ::t::channelRoom }
            set id [::t::mango]
            c conn feed [::t::presence mercutio $::t::MERC/x admin occ-merc]
            c conn feed [::t::bodiless $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 👍]]]
            ::t::settle
            foreach at {"" 60} {
                ::t::clearSet $id romeo occ-romeo 🙈 $at
                ::t::clearSet $id romeo occ-romeo {} $at
            }
            set out [list [::t::sealsOnMango]]
            ::t::clearSet $id mercutio occ-merc 👍
            lappend out [::t::sealsOnMango]
            ::t::clearSet $id mercutio occ-merc 🎉
            lappend out [::t::sealsOnMango]
        } -result {{👍 romeo -} {👍 {romeo mercutio} mercutio} {👍 romeo - 🎉 mercutio mercutio}}
}
unset ::t::where

test omemo-muc-another-occupant-id-is-no-way-round-a-sealed-reaction {a room that gives romeo a second occupant id and pairs his JID with it: a clear set under it neither replaces nor takes back his sealed one; under an id it pairs with nobody it is another reactor's, told as unsealed} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set id [::t::mango]
        c conn feed [::t::bodiless $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 👍]]]
        ::t::settle
        c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-new]
        ::t::settle
        ::t::clearSet $id romeo occ-new 🙈
        ::t::clearSet $id romeo occ-new {}
        set out [list [::t::sealsOnMango]]
        ::t::clearSet $id romeo occ-none 🙈
        lappend out [::t::sealsOnMango]
    } -result {{👍 romeo -} {👍 romeo - 🙈 romeo romeo}}

test omemo-muc-a-sealed-reaction-from-the-archive {a room's sealed reaction read first from its archive is applied and is no row; one opened live, its chain left since, is nothing to show in the catch-up's peek, where it was a sealed placeholder in the chat until the walk came} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set id [::t::mango]
        set r $::t::H($::t::ROMEO,11)
        # A round trip each side of it: the ratchet leaves its chain.
        foreach text {one two three} {
            set s [::t::say $text]
            $r decrypt $::t::JBARE [::xmpp::client::omemo::encFromNode [lindex [xsearch $s encrypted] 0]]
            if {$text eq "two"} {
                set live [::t::bodiless $r $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 👍]]]
                c conn feed $live
            } else {
                c conn feed [::t::groupchat $r $::t::ROMEO romeo occ-romeo "re $text" v2]
            }
            ::t::settle
        }
        set away [::t::bodiless $r $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 🎉]]]
        set rows [llength [::t::rows]]
        set peeked [c omemo decryptForwarded $live "" peek]
        set out [list [dict exists $peeked omemo_sealed] [llength [xsearch $peeked body]]]
        foreach m [list $live $away] {
            dict unset m attrs to
            set v [c message ParseResultNode [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    j #as-is $m
                }
            }] $::t::ROOM?join]
            lappend out [dict get $v verdict]
            c message ApplyPatchVerdict $::t::ROOM?join $v 1
        }
        list $out [dict size [set [c.omemo.spent info vars PostponedHeals]]] [::t::onMango] \
            [expr {[llength [::t::rows]] - $rows}]
    } -result {{0 0 drop reaction} 0 {🎉 romeo} 0}

test omemo-muc-an-occupant-hides-no-other-members-signal {a sealed signal naming another message's stanza-id (a room that does not strip one) hides that device's own copies alone} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set id [::t::mango]
        set mine [::t::bodiless $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo [list [::t::reactionNode $id 👍]]]
        set other [::t::bodiless $::t::H($::t::MERC,21) $::t::MERC mercutio occ-merc [list [::t::reactionNode $id 👍]]]
        c omemo NoteSignal $mine "" $::t::ROOM
        set forged $other
        dict set forged children [lmap k [dict get $other children] {
            if {[dict get $k tag] eq "stanza-id"} { set k [lindex [xsearch $mine stanza-id] 0] }
            set k
        }]
        list [c omemo SignalSeen $mine "" $::t::ROOM] [c omemo SignalSeen $forged "" $::t::ROOM]
    } -result {1 0}

# -- A message from our archive's MUC/Sub copy, then the room's (issue #78) --
#
# ejabberd archives a subscribed room's message under our JID too, as the
# room's MUC/Sub event round the groupchat, with the room's stanza-id. Its
# occupant-id (where the room stamps one) is believed only once the room's
# disco#info has said it vouches for them, which at a reconnect comes with
# the join, after the account's archive was read: so the copy names no
# sender (here it carries no occupant-id), is not decrypted
# (unknown_sender) and is counted in the day's run. The room's archive
# brings the same message under the same stanza-id with the occupant-id
# the room vouches for, and that copy is read.

# Five minutes ago, the stamp both archives give a message of these tests.
proc ::t::awayStamp {} {
    clock format [expr {[clock seconds] - 300}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

# The room's archive answering its query with {stanza-id stanza ...}, all
# stamped $stamp: each result's id the message's stanza-id, as ejabberd's
# are.
proc ::t::mamPageIds {pairs stamp} {
    variable ROOM
    set iq ""
    foreach st [c conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $ROOM} {
            set iq $st
        }
    }
    if {$iq eq ""} { error "no MAM query to the room" }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    foreach {id m} $pairs {
        c mam onResultMessage [j message -from $ROOM {
            j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $m
                }
            }
        }]
    }
    c iq feed [j iq -type result -id [xsearch $iq -get @id] -from $ROOM {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body [lindex $pairs 0]
                j last -body [lindex $pairs end-1]
            }
        }
    }]
    settle
}

# The groupchat $m as ejabberd keeps it in our own archive for a MUC/Sub
# subscriber (message.tcl MucsubArchived): no occupant-id, no `to`, inside
# the room's event, stamped $stamp, read by the account's catch-up.
proc ::t::mucsubArchived {m stamp} {
    variable ROOM; variable JBARE
    dict unset m attrs to
    dict set m children [lmap c [dict get $m children] {
        if {[dict get $c tag] eq "occupant-id"} continue
        set c
    }]
    set sid [xsearch $m stanza-id -get @id]
    set res [j result -ns urn:xmpp:mam:2 -id own-$sid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -from $ROOM -to $JBARE -id own-$sid {
                j stanza-id -ns urn:xmpp:sid:0 -id own-$sid -by $JBARE
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:mucsub:nodes:messages {
                        j item -id $sid { j #as-is $m }
                    }
                }
            }
        }
    }]
    c message CatchupPage [dict create messages [list $res] complete 1] ""
    settle
}

# {rows runs counted}: the room's rows as body or run:<unknown_sender
# count>, and how many messages chat_unreadable_msg holds for it.
proc ::t::roomState {} {
    variable ROOM
    set rows [lmap m [dict get [c message messagestore get latest $ROOM?join 100] messages] {
        if {[dict get $m content type] eq "omemo_session"} continue
        expr {[dict getdef $m unreadable ""] eq "run"
            ? "run:[dict get $m content unknown_sender]" : [dict get $m content body]}
    }]
    set db [[c store] db]
    set acc [c account_id]
    set chat $ROOM?join
    list $rows [$db eval {SELECT count(*) FROM chat_unreadable_msg
        WHERE account_id=$acc AND chat_jid=$chat}]
}

# The message events told for the room since $from in ::_emitted, as
# {event unreadable} ({event timestamp} for a <Removed>).
proc ::t::roomMessageEvents {from} {
    variable ROOM
    set out {}
    foreach e [lrange $::_emitted $from end] {
        if {[lindex $e 0] ne "message"} continue
        set a [lrange $e 2 end]
        if {[dict getdef $a -jid ""] ne "$ROOM?join"} continue
        set ev [lindex $e 1]
        if {$ev ni {<New> <Edited> <Removed>}} continue
        set m [dict getdef $a -message ""]
        lappend out [list $ev [expr {$m eq "" ? [dict get $a -timestamp] : [dict getdef $m unreadable ""]}]]
    }
    return $out
}

test omemo-muc-mucsub-copy-in-our-archive-is-read-from-the-rooms-archive {a room message whose MUC/Sub copy in our own archive names no sender is counted unknown_sender, and the room's archive copy of it, naming its sender by occupant-id, is decrypted: the row stored once, the run gone and told, the message the chat's preview and unread (issue #78)} \
    {*}$::t::common -body {
        # (a device that was here before: what it missed is news)
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message first_up \
            [expr {[clock microseconds] - 3600000000}]]]
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        mockmucsub::install
        try {
            mockmucsub::subscribe $::t::ROOM juliet
            set s [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "while away" $::t::P]
            dict unset s attrs to
            set stamp [::t::awayStamp]
            ::t::mucsubArchived $s $stamp
            set first [::t::roomState]
            set run [dict get [lindex [dict get [c message messagestore get latest $::t::ROOM?join 100] messages] end] timestamp]
            set cursor [c message messagestore newestArchived $::t::ROOM?join]
            set mark [llength $::_emitted]
            ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] $stamp
            set tail [c message messagestore lastMessage $::t::ROOM?join]
            list $first [::t::roomState] \
                [string map [list $run RUN] [::t::roomMessageEvents $mark]] \
                [dict getdef [dict getdef $tail content {}] body ""] \
                [c message messagestore unreadCount $::t::ROOM?join] \
                [expr {[lindex [c message messagestore newestArchived $::t::ROOM?join] 1] >= [lindex $cursor 1]}] \
                [expr {[c message messagestore cursorServerId $::t::ROOM?join after \
                    [tacky::clock microseconds]] eq [xsearch $s stanza-id -get @id]}]
        } finally {
            mockmucsub::uninstall
        }
    } -result {{run:1 1} {{{while away}} 0} {{<Removed> RUN}} {while away} 1 1 1}

# -- The first message of a device not known yet (since 1.5.0-rc1) -----------
#
# It waits, sealed, for its sender's list and bundle (omemo.tcl KeyWait;
# message.tcl ReadKeyWaits), and is read then as if for the first time.

set ::t::WAITS {[OMEMO] Waiting for the key of the sender's device}
set ::t::NOKEY {[OMEMO] Could not decrypt message: no key for this device yet}

# {body unreadable} of the room's rows, and the alerts told so far.
proc ::t::states {} {
    lmap r [rows] {
        if {[dict get $r kind] ne "message"} continue
        list [dict get $r body] [dict get $r unreadable]
    }
}
# (Messages the notify module is handed as news it can read.)
proc ::t::alerts {} { return $::t::news }

# Juliet in a room romeo comes into as a member just now: his list is asked
# for and not answered yet, and his device $dev, with nothing published,
# knows hers.
proc ::t::newcomer {{dev 13} {p ""}} {
    variable ROMEO; variable MERC; variable PRIVATE; variable JBARE; variable P
    if {$p eq ""} { set p $P }
    set ::t::news 0
    mock_proc ::tacky_notify OnNew {args} {
        set m [dict get $args -message]
        if {[dict getdef $m unreadable ""] eq "" && [dict get $m content type] eq "text"} { incr ::t::news }
    }
    up
    device $MERC 21
    publish $MERC $p {21}
    set ::t::MEMBERS [list $JBARE owner $MERC admin]
    join $PRIVATE {}
    set h [device $ROMEO $dev]
    learnJuliet $h $p
    lappend ::t::MEMBERS $ROMEO member
    c conn feed [presence romeo $ROMEO/garden member occ-romeo]
    return $h
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-first-message-of-an-unknown-device-is-read-once-its-key-is-in-$::p \
        "messages a room brings from a member's device neither whose list nor bundle is in wait, sealed, unalerted; once both are they are read in place, in their order, with one alert each and the store's pre-keys spent once ($::p)" \
        {*}$::t::common -body {
            set h [::t::newcomer 13 $::p]
            c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "one" $::p]
            c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "two" $::p]
            set out [list [::t::states] [::t::alerts] [llength [::t::events <DecryptFailed>]]]
            ::t::publish $::t::ROMEO $::p {13}
            ::t::settle
            c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "three" $::p]
            ::t::settle
            # A second look at nothing: read once.
            c message ReadKeyWaits
            lappend out [::t::states] [::t::alerts] [llength [::t::events <DecryptFailed>]] \
                [::t::rowOf $::t::ROMEO 13 $h] [dict size [c message KeyWaitTable]]
        } -result [list [list [list $::t::WAITS sealed] [list $::t::WAITS sealed]] 0 0 \
            {{one {}} {two {}} {three {}}} 3 0 {real undecided {}} 0]
}
unset ::p

# Romeo's list and bundle up, and read again.
proc ::t::published {{devs 13}} {
    publish $::t::ROMEO $::t::P $devs
    settle
}
# As the next start has it: nothing in memory, the store as it is.
proc ::t::forgetWaits {} {
    set [c.message info vars KeyWaits] ""
    foreach v {KeyWaits ListReads Lists} { set [c.omemo info vars $v] {} }
}

test omemo-muc-first-message-waits-over-a-restart {the wait is kept in the store: a start later the message is read when the device is known, and asked for on its own by then} \
    {*}$::t::common -body {
        set h [::t::newcomer]
        c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "kept" $::t::P]
        set before [::t::states]
        ::t::forgetWaits
        ::t::publish $::t::ROMEO $::t::P 13
        c conn fire_interrupted reset
        c conn fire_ready 0
        ::t::settle
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        c message ReadKeyWaits
        ::t::settle
        list [expr {$before eq [list [list $::t::WAITS sealed]]}] [::t::states]
    } -result {1 {{kept {}}}}

test omemo-muc-first-message-waits-over-a-restart-for-a-jid-outside-ascii {the same for a member whose address has letters outside ASCII} \
    {*}$::t::common -body {
        set was $::t::ROMEO
        set ::t::ROMEO "ромео@montague.lit"
        try {
            set h [::t::newcomer]
            c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "kept" $::t::P]
            set before [::t::states]
            ::t::forgetWaits
            ::t::publish $::t::ROMEO $::t::P 13
            c conn fire_interrupted reset
            c conn fire_ready 0
            ::t::settle
            ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
            c message ReadKeyWaits
            ::t::settle
            list [expr {$before eq [list [list $::t::WAITS sealed]]}] [::t::states]
        } finally { set ::t::ROMEO $was }
    } -result {1 {{kept {}}}}

test omemo-muc-first-message-from-the-archive-waits-too {the room's archive brings the message first: it waits, a second copy changes nothing, and it is read once the key is in} \
    {*}$::t::common -body {
        set h [::t::newcomer]
        # His list is there, his bundle not yet.
        srv put $::t::ROMEO [::xmpp::client::omemo::devicesNode $::t::P] current \
            [::xmpp::client::omemo::deviceListToNode $::t::P 13]
        set s [::t::groupchat $h $::t::ROMEO romeo occ-romeo "from the archive" $::t::P]
        dict unset s attrs to
        ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] [clock seconds]
        set before [::t::states]
        c conn feed $s
        set twice [::t::states]
        ::t::published
        # The bundle was asked for once in vain: the next try finds it.
        c message ReadKeyWaits
        ::t::settle
        list [expr {$before eq [list [list $::t::WAITS sealed]] && $twice eq $before}] [::t::states] [::t::alerts]
    } -result {1 {{{from the archive} {}}} 1}

test omemo-muc-first-message-whose-key-never-comes {a day later the message is the placeholder it would have been, told as a failure once, and nothing waits any more} \
    {*}$::t::common -body {
        set h [::t::newcomer]
        c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "lost" $::t::P]
        set key [lindex [c message KeyWaitTable] 0]
        dict set [c.message info vars KeyWaits] $key since [expr {[tacky::clock seconds] - 86401}]
        c message ReadKeyWaits
        c message ReadKeyWaits
        list [expr {[::t::states] eq [list [list $::t::NOKEY {}]]}] [::t::alerts] \
            [lmap e [::t::events <DecryptFailed>] { dict get $e -reason }] [dict size [c message KeyWaitTable]]
    } -result {1 1 no_key 0}

# -- What opens a live message fails (message.tcl Unopened) ------------------
#
# An error in the opener, not a missing key: the message is filed unopened and
# read again, as one that waits for a key is.

set ::t::UNOPENED {Message not opened yet: something went wrong here}
set ::t::NEVER {Message could not be opened}

# A line of romeo's while DoDecrypt raises, once he is known here.
proc ::t::openerFails {} {
    set h [newcomer]
    published
    c conn feed [groupchat $h $::t::ROMEO romeo occ-romeo "first" $::t::P]
    settle
    mock_rename ::tacky_omemo_read DoDecrypt DoDecrypt.real
    mock_proc ::tacky_omemo_read DoDecrypt {args} { error "a fault of ours" }
    catch {c conn feed [groupchat $h $::t::ROMEO romeo occ-romeo "second" $::t::P]}
    settle
}
proc ::t::openerWorks {} {
    mock_rename ::tacky_omemo_read DoDecrypt {}
    mock_rename ::tacky_omemo_read DoDecrypt.real DoDecrypt
}

test omemo-muc-a-message-whose-opener-fails-is-filed-and-opened-later \
    {the opener of a room's live message raises: the message has its row, from its sender, unalerted, and says that it is not opened; the next try fails too and changes nothing; the one after reads it in place, with one alert, and nothing waits any more} \
    {*}$::t::common -body {
        ::t::openerFails
        try {
            set out [list [::t::states] [::t::alerts] [jid resource [dict get [lindex [::t::rows] end] from_jid]]]
            c message ReadKeyWaits
            lappend out [lindex [::t::states] end] [dict size [c message KeyWaitTable]]
        } finally { ::t::openerWorks }
        c message ReadKeyWaits
        ::t::settle
        lappend out [::t::states] [::t::alerts] [dict size [c message KeyWaitTable]] \
            [expr {[llength [::tacky_messagestore TakeFaults]] > 0}]
    } -result [list [list {first {}} [list $::t::UNOPENED sealed]] 1 romeo [list $::t::UNOPENED sealed] 1 \
        {{first {}} {second {}}} 2 0 1]

test omemo-muc-a-message-whose-opener-fails-for-good-keeps-its-row \
    {the same, a day long, over a restart: the row says that it could not be opened, counts as unread from then on, once and without an alert, and is read no more} \
    {*}$::t::common -body {
        ::t::openerFails
        try {
            set [c.message info vars KeyWaits] ""
            set key [lindex [c message KeyWaitTable] 0]
            if {$key ne ""} { dict set [c.message info vars KeyWaits] $key since [expr {[tacky::clock seconds] - 86401}] }
            set unread {{} { c message messagestore unreadCount $::t::ROOM?join }}
            set out [list [apply $unread] [::t::alerts]]
            c message ReadKeyWaits
            lappend out [apply $unread] [::t::alerts]
        } finally { ::t::openerWorks }
        c message ReadKeyWaits
        ::tacky_messagestore TakeFaults
        lappend out [apply $unread] [::t::states] [dict size [c message KeyWaitTable]]
    } -result [list 1 1 2 1 2 [list {first {}} [list $::t::NEVER crypto]] 0]

test omemo-muc-first-message-forged-gains-nothing-by-waiting {a message a room says romeo's device wrote, under another key, waits as his would; once his bundle is in it is refused: no words of it, the device pinned from the bundle, its real owner read} \
    {*}$::t::common -body {
        set h [::t::newcomer]
        set fake [::t::impostor $::t::ROMEO 13]
        ::t::learnJuliet $fake $::t::P
        c conn feed [::t::groupchat $fake $::t::ROMEO romeo occ-romeo "forged" $::t::P]
        set session [c omemo Session $::t::ROMEO 13 $::t::P]
        ::t::published
        c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "real" $::t::P]
        ::t::settle
        list $session [lsearch [::t::bodies] forged] [lindex [::t::bodies] end] \
            [::t::rowOf $::t::ROMEO 13 $h] [dict size [c message KeyWaitTable]]
    } -result {{} -1 real {real undecided new_key} 0}

test omemo-muc-first-message-from-a-device-newer-than-the-list {a member's list was read before he added the device he writes from: the message waits for the list read again and then for the bundle} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set h [::t::device $::t::ROMEO 13]
        ::t::learnJuliet $h $::t::P
        ::t::publish $::t::ROMEO $::t::P {11 12 13}
        c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "from the new one" $::t::P]
        set held [lindex [::t::states] end 1]
        ::t::settle
        list $held [::t::states]
    } -result {sealed {{{from the new one} {}}}}

test omemo-muc-first-messages-that-wait-are-bounded {one sender has KeyWaitPerJid messages waiting at most; one more is the placeholder at once} \
    {*}$::t::common -body {
        set h [::t::newcomer]
        set was $::tacky_message::KeyWaitPerJid
        set ::tacky_message::KeyWaitPerJid 2
        try {
            foreach n {1 2 3} { c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "m$n" $::t::P] }
            set r [lmap x [::t::states] { lindex $x 1 }]
            ::t::published
            list $r [lrange [::t::bodies] 0 1]
        } finally { set ::tacky_message::KeyWaitPerJid $was }
    } -result {{sealed sealed {}} {m1 m2}}

test omemo-muc-mucsub-copy-still-unreadable-from-the-room-counts-once {a room message whose MUC/Sub copy in our archive and the room's archive copy both name no sender is counted once in the day's run, never a row beside it (issue #78)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        mockmucsub::install
        try {
            mockmucsub::subscribe $::t::ROOM juliet
            set s [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "" "nobody's" $::t::P]
            dict unset s attrs to
            set stamp [::t::awayStamp]
            ::t::mucsubArchived $s $stamp
            set first [::t::roomState]
            ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] $stamp
            list $first [::t::roomState]
        } finally {
            mockmucsub::uninstall
        }
    } -result {{run:1 1} {run:1 1}}

test omemo-muc-unknown-sender-placeholder-is-opened-by-the-rooms-archive {a live room message from an occupant the room did not name is its placeholder, and the room's archive copy naming the sender by occupant-id opens that row in place: one row, readable (issue #78)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        # Romeo is gone; his message comes as a MUC/Sub copy does, without
        # the occupant-id.
        c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-romeo 0 unavailable]
        set s [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "late news" $::t::P]
        set live $s
        dict set live children [lmap c [dict get $live children] {
            if {[dict get $c tag] eq "occupant-id"} continue
            set c
        }]
        c conn feed $live
        ::t::settle
        set first [lmap r [::t::rows] { dict get $r unreadable }]
        dict unset s attrs to
        set mark [llength $::_emitted]
        ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] [::t::awayStamp]
        list $first [lmap r [::t::rows] { list [dict get $r unreadable] [dict get $r body] }] \
            [::t::roomMessageEvents $mark] [lindex [::t::roomState] 1]
    } -result {unknown_sender {{{} {late news}}} {{<Edited> {}}} 0}

# $m with its key for us moved to a device that is not ours: a copy the
# sender wrote before it knew this device (not_for_us).
proc ::t::notForUs {m} {
    dict set m children [lmap c [dict get $m children] {
        if {[dict get $c tag] eq "encrypted"} {
            set enc [::xmpp::client::omemo::encFromNode $c]
            dict set enc keys [lmap k [dict get $enc keys] { dict replace $k device 999 }]
            set c [::xmpp::client::omemo::encToNode $enc]
        }
        set c
    }]
    return $m
}

# The room's archive walked once more over the stanza $m under its
# stanza-id, stamped $stamp, as a page paged back reads it: how often
# OMEMO was asked to open a forwarded message meanwhile.
proc ::t::rewalk {m stamp} {
    variable ROOM
    set ::t::opens 0
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode args} {
        incr ::t::opens
        $self decryptForwarded.real $msgNode {*}$args
    }
    try {
        set res [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $stamp
                j #as-is $m
            }
        }]
        c message CatchupPage [dict create messages [list $res] complete 1] $ROOM?join
        settle
    } finally {
        mock_rename ::tacky_omemo decryptForwarded {}
        mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
    }
    return $::t::opens
}

# {not_for_us unknown_sender} of the room's run.
proc ::t::runReasons {} {
    variable ROOM
    foreach m [dict get [c message messagestore get latest $ROOM?join 100] messages] {
        if {[dict getdef $m unreadable ""] ne "run"} continue
        return [list [dict get $m content not_for_us] [dict get $m content unknown_sender]]
    }
    return {}
}

test omemo-muc-mucsub-copy-then-a-room-copy-not-for-us-is-counted-not-for-us {a room message counted unknown_sender from its MUC/Sub copy whose room archive copy names the sender but was not encrypted for this device is counted not_for_us from then on, told as the run's <Edited>, and the archive walked again does not open it again (issue #78)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        mockmucsub::install
        try {
            mockmucsub::subscribe $::t::ROOM juliet
            set s [::t::notForUs [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "not yours" $::t::P]]
            dict unset s attrs to
            set stamp [::t::awayStamp]
            ::t::mucsubArchived $s $stamp
            set first [::t::runReasons]
            set mark [llength $::_emitted]
            ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] $stamp
            set second [::t::runReasons]
            set told [::t::roomMessageEvents $mark]
            list $first $second $told [::t::rewalk $s $stamp] [::t::runReasons] [::t::roomState]
        } finally {
            mockmucsub::uninstall
        }
    } -result {{0 1} {1 0} {{<Edited> run}} 0 {1 0} {run:0 1}}

test omemo-muc-unknown-sender-placeholder-then-a-room-copy-not-for-us-is-a-not-for-us-placeholder {a live placeholder of a room message from an occupant the room did not name, whose room archive copy names the sender but was not encrypted for this device, becomes the not_for_us placeholder, told as <Edited>, and the archive walked again does not open it again (issue #78)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        ::t::learnJuliet $::t::H($::t::ROMEO,11) $::t::P
        c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-romeo 0 unavailable]
        set s [::t::notForUs [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "not yours" $::t::P]]
        set live $s
        dict set live children [lmap c [dict get $live children] {
            if {[dict get $c tag] eq "occupant-id"} continue
            set c
        }]
        c conn feed $live
        ::t::settle
        set first [lmap r [::t::rows] { dict get $r unreadable }]
        dict unset s attrs to
        set stamp [::t::awayStamp]
        set mark [llength $::_emitted]
        ::t::mamPageIds [list [xsearch $s stanza-id -get @id] $s] $stamp
        set rows [lmap r [::t::rows] {
            list [dict get $r unreadable] [string match {*not encrypted for this device*} [dict get $r body]]
        }]
        list $first $rows [::t::roomMessageEvents $mark] [::t::rewalk $s $stamp] \
            [lmap r [::t::rows] { dict get $r unreadable }]
    } -result {unknown_sender {{not_for_us 1}} {{<Edited> not_for_us}} 0 not_for_us}

# -- OMEMO 2 devices in a room ------------------------------------------------

test omemo-muc-legacy-from-a-v2-device-in-a-mixed-room {where a member speaks only 0.3, the room is written in 0.3 by everyone and a v2 device's 0.3 message is read} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        # The device writing 0.3 is on Romeo's 0.3 list too: a key exchange
        # from a device no list names is not read.
        ::t::publish $::t::ROMEO legacy {11}
        c omemo FetchDevicelist $::t::ROMEO legacy [list apply {args {}}]
        ::t::settle
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "for everyone" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] [::t::events <DecryptFailed>]
    } -result {{for everyone} {}}

# Romeo's :2 list emptied by his server, his 0.3 one naming both his
# devices: what a server withholding his :2 keys would serve.
proc ::t::withholdRomeoV2 {} {
    ::t::publish $::t::ROMEO legacy {11 12}
    c conn feed [j message -from $::t::ROMEO -to $::t::JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode v2] {
                j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode v2 {}] }
            }
        }
    }]
    c conn feed [j message -from $::t::ROMEO -to $::t::JFULL -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode legacy] {
                j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode legacy {11 12}] }
            }
        }
    }]
    ::t::settle
}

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

test omemo-muc-parked-send-names-whom-it-left-out {a room message written before the join, sent once the members are known, names on its row and in its <Status> the member it left out; so does one held behind it (FlushHeld)} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c omemo trust -jid $::t::MERC -device 21 -state untrusted
        c muc leave -jid $::t::ROOM
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1 unavailable]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "while away"
        ::t::settle
        set ts [dict get [lindex [::t::rows] end] timestamp]
        c message send -chat $::t::ROOM?join -body "and after"
        ::t::settle
        set ts2 [dict get [lindex [::t::rows] end] timestamp]
        set ::_emitted {}
        c conn clear
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        set st [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {message <Status>}} continue
            set a [lrange $e 2 end]
            if {![dict exists $a -omemo_left_out]} continue
            list [dict get $a -timestamp] [dict get $a -omemo_left_out]
        }]
        list [::t::bodies] [llength [::t::sent]] [lmap r [::t::rows] { dict get $r omemo_left_out }] \
            [expr {$st eq [list [list $ts [list $::t::MERC]] [list $ts2 [list $::t::MERC]]]}]
    } -result [list {{while away} {and after}} 2 [list [list $::t::MERC] [list $::t::MERC]] 1]

# -- The room's own profile, when it is 0.3 ------------------------------------

test omemo-muc-withheld-v2-keys-are-no-downgrade-in-a-room {a member proven to speak OMEMO 2 whose :2 keys are withheld is not written in 0.3 beside a 0.3-only member: he is left out and named while the 0.3 member gets it; the room set to 0.3, the user's choice, reaches him} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        ::t::withholdRomeoV2
        set w [::t::say "withheld"]
        set unreachable [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
        ::t::learnJuliet $::t::H($::t::MERC,21) legacy
        set merc [::t::readAs $::t::H($::t::MERC,21) $w]
        c omemo set_mode -jid $::t::ROOM -mode legacy
        set s [::t::say "all in 0.3"]
        ::t::learnJuliet $::t::H($::t::ROMEO,12) legacy
        list [::t::keyed $w] $merc $unreachable [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [::t::readAs $::t::H($::t::ROMEO,12) $s]
    } -result [list 21 withheld [list [list jid $::t::ROMEO reason no_usable_device]] \
        eu.siacs.conversations.axolotl {{all in 0.3}}]

test omemo-muc-modern-room-leaves-a-legacy-only-member-unreachable {a room set to modern does not reach a member whose devices speak only 0.3: he is left out and named, the others get it under :2} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        c omemo set_mode -jid $::t::ROOM -mode modern
        set s [::t::say "only :2"]
        list [lmap e [xsearch $s encrypted] {dict get $e ns}] [::t::keyed $s] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable]
    } -result [list urn:xmpp:omemo:2 {11 12} [list [list jid $::t::MERC reason no_devices]]]

# A room with an OMEMO 2-only member (Kaidan) and an OMEMO 0.3-only one
# (Gajim): each reads the room, through its own element.
test omemo-muc-mixed-room-gets-the-double-envelope {a room whose members speak only :2 and only 0.3 gets both elements, 0.3 first, and each member reads its own; this device is in neither} \
    {*}$::t::common -body {
        ::t::privateRoom v2 legacy
        set s [::t::say "to everyone"]
        lassign [xsearch $s encrypted] l v
        ::t::learnJuliet $::t::H($::t::ROMEO,11) v2
        ::t::learnJuliet $::t::H($::t::MERC,21) legacy
        set me [c omemo device_id]
        set d [$::t::H($::t::ROMEO,11) decrypt $::t::JBARE [::xmpp::client::omemo::encFromNode $v]]
        set envd [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $::t::JBARE -to $::t::ROOM -groupchat 1]
        set m [$::t::H($::t::MERC,21) decrypt $::t::JBARE [::xmpp::client::omemo::encFromNode $l]]
        list [dict get $l ns] [dict get $v ns] \
            [lsort -integer [xsearch $l header key -gather @rid]] \
            [expr {[lsort -integer [xsearch $v header keys key -gather @rid]] eq [lsort -integer [list 11 12]]}] \
            [xsearch [lindex [dict get $envd content] 0] -get body] \
            [encoding convertfrom utf-8 [dict get $m plaintext]] \
            [dict get [c omemo room_status -jid $::t::ROOM] profile]
    } -result {eu.siacs.conversations.axolotl urn:xmpp:omemo:2 21 1 {to everyone} {to everyone} v2}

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
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body $text }
            j rpad -body abc
            j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j to -jid $JBARE
            j from -jid $real
        }]]
    } else {
        set pt $text
    }
    set r [$h encrypt $p [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    # The fallback body every OMEMO message carries (XEP-0384 §4.7, what
    # Conversations and Gajim send and what BuildMessageStanza writes).
    return [j message -from $ROOM/$nick -to $JFULL -type chat -id pm[incr ::t::seq] {
        j body -body $::xmpp::client::omemo::FALLBACK_BODY
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j store -ns urn:xmpp:hints
        j x -ns http://jabber.org/protocol/muc#user
    }]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-private-message-is-read-as-the-occupant-$::p \
        "a room's private message is decrypted as the occupant's real JID and filed under room/nick, and nothing is pinned or answered under the room's JID ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            ::t::learnJuliet $::t::H($::t::ROMEO,11) $::p
            c conn clear
            c conn feed [::t::pm $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "psst" $::p]
            ::t::settle
            list [lmap r [c message messagestore rows $::t::ROOM/romeo] {
                    if {[dict get $r notice] ne ""} continue
                    list [dict get $r body] [dict get $r encryption]
                }] \
                [c omemo Devices $::t::ROOM] \
                [lsort -unique [lmap s [c conn get_written] {
                    if {[xsearch $s -get @to] ne $::t::ROOM} continue
                    dict get $s tag
                }]] \
                [::t::events <DecryptFailed>]
        } -result {{{psst omemo}} {} {} {}}
}
unset ::p

test omemo-muc-forged-private-message-changes-no-pin {a room's private message a room says a member's listed device wrote, under another identity, is refused and the pin stays, blind trust or not} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set fake [::t::impostor $::t::ROMEO 11]
        ::t::learnJuliet $fake $::t::P
        set ::_emitted {}
        c conn feed [::t::pm $fake $::t::ROMEO romeo "psst" $::t::P]
        ::t::settle
        list [lmap r [c message messagestore rows $::t::ROOM/romeo] {
                if {[dict get $r notice] ne ""} continue
                dict get $r body
            }] [::t::rowOf $::t::ROMEO 11 $::t::H($::t::ROMEO,11)] [llength [::t::events <TrustChanged>]]
    } -result {{{[OMEMO] Sender's identity key changed - possible MITM}} {real undecided new_key} 0}

foreach ::p $::xmpp::client::omemo::PROFILES { foreach ::kept {0 1} {
    test omemo-muc-unlisted-device-opens-no-room-message-$::p-$::kept \
        "a room message and a room's private message of a device the member's list, read again, does not name are not opened ($::p), [expr {$::kept ? "though it wrote one-to-one and is kept" : "nor is it kept"}]" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            set h [::t::impostor $::t::ROMEO 13]
            ::t::learnJuliet $h $::p
            if {$::kept} {
                # The member's list may be asked for again at once.
                set [${::_client}.omemo.listing info vars InboundListAt] {}
                set pm [::t::pm $h $::t::ROMEO romeo "direct" $::p]
                dict set pm attrs from $::t::ROMEO/x
                c conn feed [dict replace $pm children [lsearch -all -inline -not [dict get $pm children] *muc#user*]]
                ::t::settle
            }
            c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "room" $::p]
            c conn feed [::t::pm $h $::t::ROMEO romeo "private" $::p]
            ::t::settle
            set all {}
            foreach chat [list $::t::ROOM $::t::ROOM/romeo $::t::ROMEO] {
                foreach r [c message messagestore rows $chat] { lappend all [dict get $r body] }
            }
            list [lsearch -all -inline -regexp $all {room$|private$|direct$}] \
                [expr {[c omemo UnlistedOf $::t::ROMEO 13] ne ""}] [c omemo Row $::t::ROMEO 13]
        } -result [list [if {$::kept} {string cat direct}] $::kept {}]
}}
unset -nocomplain ::p ::kept

test omemo-muc-private-message-key-is-found-under-the-real-jid {a room's private message names its key by sender_fp, which find_key finds among the occupant's real JID's devices with its trust, case, spaces and colons ignored; an unknown key finds nothing} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::pm $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "psst" legacy]
        ::t::settle
        set row [lindex [lmap r [c message messagestore rows $::t::ROOM/romeo] {
            if {[dict get $r notice] ne ""} continue
            set r
        }] end]
        set fp [dict get $row sender_fp]
        set found [lmap r [c omemo find_key -fingerprint $fp] {
            list [dict get $r jid] [dict get $r device] [dict get $r trust]
        }]
        c omemo trust -jid $::t::ROMEO -device 11 -state untrusted
        set spaced [join [regexp -all -inline .. [string toupper $fp]] :]
        set refused [lmap r [c omemo find_key -fingerprint $spaced] {
            list [dict get $r jid] [dict get $r device] [dict get $r trust]
        }]
        list [expr {$fp eq [$::t::H($::t::ROMEO,11) fingerprint]}] $found $refused \
            [c omemo find_key -fingerprint [string repeat ab 32]] [c omemo find_key -fingerprint ""]
    } -result [list 1 [list [list $::t::ROMEO 11 undecided]] [list [list $::t::ROMEO 11 untrusted]] {} {}]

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
            [lmap r [c message messagestore rows $::t::ROOM/romeo] {
                if {[dict get $r notice] ne ""} continue
                dict get $r body
            }] \
            [::t::events <DecryptFailed>] \
            [expr {[llength [c conn get_written]] > 0}]
    } -result [list $::xmpp::client::omemo::FALLBACK_BODY {psst} {} 1]

test omemo-muc-unknown-real-jid-messages-fold-into-the-run {a second live message from an occupant the room never named folds the first one's placeholder and itself into the day's run, counted as unknown_sender} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO ghost "" "boo" legacy]
        ::t::settle
        set first [lmap m [dict get [c message messagestore get latest $::t::ROOM?join 100] messages] {
            dict getdef $m unreadable ""
        }]
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO ghost "" "boo again" legacy]
        ::t::settle
        set rows [dict get [c message messagestore get latest $::t::ROOM?join 100] messages]
        set c [dict get [lindex $rows end] content]
        list $first [llength $rows] [dict get [lindex $rows end] unreadable] \
            [dict get $c count] [dict get $c unknown_sender] [dict get $c not_for_us] [dict get $c crypto] \
            [lmap e [::t::events <DecryptFailed>] { dict get $e -reason }]
    } -result {unknown_sender 1 run 2 2 0 0 {unknown_sender unknown_sender}}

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
            [c omemo Devices $::t::ROOM] \
            [c omemo Devices $::t::MAL]
    } -result {{{[OMEMO] Could not decrypt message: the room did not say who sent it}} unknown_sender lab@chat.capulet.lit {} {}}

# -- A proof kept from before ---------------------------------------------------
#
# A member's device once proven to speak :2 (a proof kept with its row) is
# held to it: in a room it is not written in 0.3 when its :2 list does not
# name it, though its 0.3 messages are read.

# Device $dev of $jid proven to speak :2 in Juliet's stored rows.
proc ::t::provenV2 {jid dev} {
    variable H
    c.omemo.bundling SetBundle $jid $dev [$H($jid,$dev) bundle legacy]
    c omemo PutRow $jid $dev [dict replace [c omemo Row $jid $dev] proven {v2 legacy}]
}

test omemo-muc-proven-v2-device-without-a-v2-list-is-left-out {a member's device proven to speak :2 that no :2 list names is left out of the room's 0.3 message; his other device, and everyone else, get it} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::provenV2 $::t::ROMEO 11
        set s [::t::say "still in the room"]
        ::t::learnJuliet $::t::H($::t::ROMEO,12) legacy
        set me [c omemo device_id]
        list [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [expr {[::t::keyed $s] eq [lsort -integer [list 12 21]]}] \
            [::t::readAs $::t::H($::t::ROMEO,12) $s] \
            [dict get [c omemo room_status -jid $::t::ROOM] unreachable] \
            [lmap r [c omemo trust_list -jid $::t::ROMEO] {
                if {[dict get $r device] != 11} continue
                dict get $r downgrade
            }]
    } -result {eu.siacs.conversations.axolotl 1 {{still in the room}} {} 1}

test omemo-muc-proven-v2-member-0.3-message-is-read {a 0.3 room message from a device proven to speak :2 is read} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::provenV2 $::t::ROMEO 11
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "as ever" legacy]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] [::t::events <DecryptFailed>]
    } -result {{as ever} {}}

test omemo-muc-untrusted-member-device-is-read-and-flagged {a room message from a member's device the user marked untrusted is read and stored, the row flagged untrusted_sender} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::settle
        c omemo trust -jid $::t::ROMEO -device 11 -state untrusted
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "still read" legacy]
        ::t::settle
        set m [lindex [dict get [c message messagestore get latest $::t::ROOM?join] messages] end]
        list [dict get $m content body] [dict getdef $m untrusted_sender 0] [::t::events <DecryptFailed>]
    } -result {{still read} 1 {}}

test omemo-muc-legacy-sessions-we-start-are-no-notices {a room message under mode auto to members whose devices speak 0.3 alone starts a session with each and writes no notice in the room} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::say "first"
        ::t::say "second"
        set out {}
        foreach r [c message messagestore rows $::t::ROOM?join] {
            if {[dict get $r notice] eq ""} continue
            lappend out [list [dict get $r notice direction] [dict get $r notice jid] [dict get $r notice device]]
        }
        list [lsort $out] [::t::bodies]
    } -result {{} {first second}}

test omemo-muc-legacy-devices-writing-are-one-notice-per-member {members' devices writing to the room in new OMEMO 0.3 sessions under mode auto give one notice per member in the room, for each one's first device, direction in} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        c conn feed [::t::presence merc $::t::MERC/home member occ-merc]
        ::t::settle
        foreach {who nick occ dev} [list $::t::ROMEO romeo occ-romeo 11 $::t::ROMEO romeo occ-romeo 12 \
                $::t::MERC merc occ-merc 21] {
            ::t::learnJuliet $::t::H($who,$dev) legacy
            c conn feed [::t::groupchat $::t::H($who,$dev) $who $nick $occ "from $dev" legacy]
            ::t::settle
        }
        set out {}
        foreach r [c message messagestore rows $::t::ROOM?join] {
            if {[dict get $r notice] eq ""} continue
            lappend out [list [dict get $r notice direction] [dict get $r notice jid] [dict get $r notice device]]
        }
        list $out [::t::bodies]
    } -result [list [list [list in $::t::ROMEO 11] [list in $::t::MERC 21]] {{from 11} {from 12} {from 21}}]

test omemo-muc-legacy-private-message-is-told-in-its-chat {a room's private message in a new OMEMO 0.3 session is told in the room/nick chat it is filed in, never in the occupant's 1:1 chat} \
    {*}$::t::common -body {
        ::t::privateRoom legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) legacy
        c conn feed [::t::pm $::t::H($::t::ROMEO,11) $::t::ROMEO romeo "psst" legacy]
        ::t::settle
        lmap chat [list $::t::ROOM/romeo $::t::ROMEO] {
            lmap r [c message messagestore rows $chat] {
                if {[dict get $r notice] eq ""} continue
                list [dict get $r notice jid] [dict get $r notice device]
            }
        }
    } -result [list [list [list $::t::ROMEO 11]] {}]

test omemo-muc-v2-envelope-without-to-is-refused {a :2 room message whose envelope names no <to/> is refused: a group message must say the room (XEP-0384)} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body "no room named" }
            j rpad -body abc
            j from -jid $::t::ROMEO
        }]]
        set r [$h encrypt v2 [list $::t::JBARE] [encoding convertto utf-8 $pt]]
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id gx {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }]
        ::t::settle
        list [dict get [lindex [::t::rows] end] body] \
            [dict get [lindex [::t::events <DecryptFailed>] end] -reason]
    } -result {{[OMEMO] Message refused: written for another conversation} sce}

test omemo-muc-v2-archived-envelope-without-to-is-told {an archived :2 room message whose envelope names no <to/> is the sce placeholder and told as <DecryptFailed> with the room, as a live one is (interop#29 B7-4)} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
            j content { j body -ns jabber:client -body "no room named" }
            j rpad -body abc
            j from -jid $::t::ROMEO
        }]]
        set r [$h encrypt v2 [list $::t::JBARE] [encoding convertto utf-8 $pt]]
        set out [c omemo decryptForwarded [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id gy {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j body -body $::xmpp::client::omemo::FALLBACK_BODY
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }] [clock microseconds]]
        set e [lindex [::t::events <DecryptFailed>] end]
        list [xsearch $out body -get body] [dict get $e -reason] [dict get $e -jid] [dict get $e -room]
    } -result [list {[OMEMO] Message refused: written for another conversation} sce $::t::ROMEO $::t::ROOM]

# -- Each member's keys, and the room's people (tacky a937890) ----------------

# {jid keys trusted undecided untrusted attention reason} of each member, in
# room_status's order.
proc ::t::memberKeys {} {
    variable ROOM
    lmap m [dict get [c omemo room_status -jid $ROOM] members] {
        list [dict get $m jid] [dict get $m keys] [dict get $m trusted] \
            [dict get $m undecided] [dict get $m untrusted] [dict get $m attention] \
            [dict get $m reason]
    }
}

test omemo-muc-member-keys {each member's keys are counted by trust, those needing attention first} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set blind [::t::memberKeys]
        # Verifying one of Romeo's ends blind trust for his other, which
        # would then hold a send up.
        c omemo trust -jid $::t::ROMEO -device 11 -state trusted
        set verified [::t::memberKeys]
        set count [dict get [c omemo room_status -jid $::t::ROOM] attention]
        c omemo trust -jid $::t::ROMEO -device 12 -state trusted
        list $blind $verified $count [::t::memberKeys] \
            [dict get [c omemo room_status -jid $::t::ROOM] attention]
    } -result [list \
        [list [list $::t::MERC 1 0 1 0 0 {}] [list $::t::ROMEO 2 0 2 0 0 {}]] \
        [list [list $::t::ROMEO 2 1 1 0 1 {}] [list $::t::MERC 1 0 1 0 0 {}]] 1 \
        [list [list $::t::MERC 1 0 1 0 0 {}] [list $::t::ROMEO 2 2 0 0 0 {}]] 0]

test omemo-muc-member-keys-of-a-member-without-devices {a member with no key at all needs attention} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11
        ::t::publish $::t::ROMEO $::t::P {11}
        set ::t::MEMBERS [list $::t::ROMEO member $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        ::t::memberKeys
    } -result [list [list $::t::MERC 0 0 0 0 1 {}] [list $::t::ROMEO 1 0 1 0 0 {}]]

test omemo-muc-member-keys-name-who-stopped-a-send {a member who stopped the last send says why} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::MERC member]
        ::t::join $::t::PRIVATE {}
        ::t::say "anyone?"
        ::t::memberKeys
    } -result [list [list $::t::MERC 0 0 0 0 1 no_devices]]

test omemo-muc-member-keys-follow-trust {a trust change tells the room's status again, and its people} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        update idletasks
        set ::_emitted {}
        c omemo trust -jid $::t::MERC -device 21 -state untrusted
        set st [dict get [lindex [::t::events <RoomStatus>] end] -status]
        update idletasks
        list [lmap m [dict get $st members] {
            list [dict get $m jid] [dict get $m untrusted] [dict get $m attention]
        }] [dict get $st attention] \
            [llength [lsearch -all -index 1 -exact $::_emitted <PeopleChanged>]]
    } -result [list [list [list $::t::MERC 1 1] [list $::t::ROMEO 0 0]] 1 1]

test omemo-muc-member-keys-follow-blind-trust {switching blind trust off tells which undecided keys now hold a send up} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set ::_emitted {}
        c omemo set_blind_trust -value 0
        list [llength [::t::events <RoomStatus>]] [::t::memberKeys]
    } -result [list 1 [list [list $::t::MERC 1 0 1 0 1 {}] [list $::t::ROMEO 2 0 2 0 1 {}]]]

# {key nick jid present group affiliation} of each person, in order.
proc ::t::people {} {
    variable ROOM
    lmap p [dict get [c muc people -jid $ROOM] people] {
        list [dict get $p key] [dict get $p nick] [dict get $p jid] \
            [dict get $p present] [dict get $p group] [dict get $p affiliation]
    }
}

test omemo-muc-people {a room's people are those in it, then the members who are not} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set p [c muc people -jid $::t::ROOM]
        list [::t::people] [dict get $p list] [dict get $p groups] \
            [dict get [lindex [dict get $p people] 0] self] \
            [dict get [lindex [dict get $p people] 1] occupant] \
            [dict get [lindex [dict get $p people] 2] occupant]
    } -result [list [list \
            [list $::t::JBARE juliet $::t::JBARE 1 participant owner] \
            [list $::t::ROMEO romeo $::t::ROMEO 1 participant member] \
            [list $::t::MERC {} $::t::MERC 0 absent admin]] \
        complete {participant 2 absent 1} 1 $::t::ROOM/romeo {}]

test omemo-muc-people-keys {a member's keys ride on their person; ours do not} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        lmap p [dict get [c muc people -jid $::t::ROOM] people] {
            set k [dict get $p keys]
            expr {$k eq "" ? "-" : [list [dict get $k keys] [dict get $k attention]]}
        }
    } -result {- {2 0} {1 0}}

test omemo-muc-people-anonymous {an occupant the room shows no JID for is listed by nick, with no keys} \
    {*}$::t::common -body {
        ::t::up
        ::t::join {http://jabber.org/protocol/muc muc_open muc_semianonymous} \
            [list [list romeo "" none ""]]
        list [::t::people] [dict get [c muc people -jid $::t::ROOM] list] \
            [lmap p [dict get [c muc people -jid $::t::ROOM] people] { dict get $p keys }]
    } -result [list [list [list $::t::JBARE juliet $::t::JBARE 1 participant owner] \
        [list nick:romeo romeo {} 1 participant none]] none {{} {}}]

# -- XEP-0466's timer under OMEMO 2 ------------------------------------------
#
# Section 5 puts the timer in the wrapper when there is one: in a room written
# in :2 every message under the timer carries it inside its envelope alone;
# so does the negotiation, with no body in it (issue #17).
# A sealed negotiation (an envelope holding the timer and no body) from the
# room's moderator sets the room's timer as one in the clear does; a
# member's does not.

# The <content/> of a message Juliet sent, as device $h reads it.
proc ::t::contentAs {h stanza} {
    variable JBARE
    set enc [lindex [xsearch $stanza encrypted] 0]
    set d [$h decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    lindex [xsearch [::tacky::core::xml::parse \
        [encoding convertfrom utf-8 [dict get $d plaintext]]] content] 0
}
proc ::t::timersIn {node} {
    lmap c [dict get $node children] {
        if {[dict get $c tag] ne "ephemeral" || [dict get $c ns] ne "urn:xmpp:ephemeral:0"} continue
        dict get $c attrs timer
    }
}
# A sealed negotiation of $seconds from device $h (of $real, occupant $nick):
# a :2 envelope holding the timer alone, nothing beside the ciphertext but the
# marker, the hint and the room's ids.
proc ::t::sealedTimer {h real nick occ seconds} {
    variable ROOM; variable JBARE; variable JFULL
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j ephemeral -ns urn:xmpp:ephemeral:0 -timer $seconds }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $ROOM
        j from -jid $real
    }]]
    set r [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    set n [incr ::t::seq]
    return [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
    }]
}

test omemo-muc-ephemeral-timer-sealed-in-a-v2-room \
    {in a room written in :2, set_timer seals its bodiless negotiation for every member's device, the room's echo of it changing nothing, and a message under it carries the timer inside its envelope and nothing of it beside the ciphertext} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c conn clear
        c ephemeral set_timer -jid $::t::ROOM?join -seconds 600
        ::t::settle
        set neg [lindex [::t::sent] end]
        set echo $neg
        dict set echo attrs from $::t::ROOM/juliet
        dict set echo attrs to $::t::JFULL
        dict lappend echo children [j stanza-id -ns urn:xmpp:sid:0 -id echo1 -by $::t::ROOM]
        c conn feed $echo
        ::t::settle
        set rows [::t::bodies]
        set msg [::t::say "under the timer"]
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set c1 [::t::contentAs $h $neg]
        set c2 [::t::contentAs $h $msg]
        list $rows [::t::keyed $neg] [::t::timersIn $c1] [llength [xsearch $c1 body]] [llength [::t::sent]] \
            [llength [xsearch $neg encrypted]] [::t::timersIn $neg] [llength [xsearch $neg body]] \
            [::t::timersIn $msg] [::t::timersIn $c2] [xsearch $c2 body -get body] \
            [c ephemeral get_timer -jid $::t::ROOM?join]
    } -result {{} {11 12 21} 600 0 2 1 {} 0 {} 600 {under the timer} 600}

test omemo-muc-ephemeral-sealed-negotiation-from-an-admin-sets-the-room-timer \
    {a sealed negotiation from an occupant who administers the room sets the room's timer and stores no message; the same from a member does not} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c conn feed [::t::presence mercutio $::t::MERC/den admin occ-merc]
        ::t::settle
        set m $::t::H($::t::MERC,21)
        set r $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $m v2
        ::t::learnJuliet $r v2
        c conn feed [::t::sealedTimer $r $::t::ROMEO romeo occ-romeo 120]
        ::t::settle
        set byMember [c ephemeral get_timer -jid $::t::ROOM?join]
        c conn feed [::t::sealedTimer $m $::t::MERC mercutio occ-merc 900]
        ::t::settle
        list $byMember [c ephemeral get_timer -jid $::t::ROOM?join] [::t::bodies]
    } -result {0 900 {}}

# A set_timer of the room's left waiting for keys.
proc ::t::heldTimer {seconds} {
    mock_rename ::tacky_omemo encrypt_bodiless encrypt_bodiless.real
    mock_proc ::tacky_omemo encrypt_bodiless {args} {
        return -code error -errorcode TACKY_OMEMO_NOT_READY wait
    }
    try {
        c ephemeral set_timer -jid $::t::ROOM?join -seconds $seconds
    } finally {
        mock_rename ::tacky_omemo encrypt_bodiless {}
        mock_rename ::tacky_omemo encrypt_bodiless.real encrypt_bodiless
    }
}

test omemo-muc-ephemeral-a-waiting-room-timer-goes-once-we-are-back-in \
    {a room's timer waiting for keys over a new stream is not written before we are in the room again; joined and its history read, it goes, once} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::heldTimer 600
        c OnDisconnect gone
        c conn clear
        c conn fire_ready 0
        ::t::settle
        set ::_client c
        tacky_mam_answer [tacky_account_query] {} true ::c
        ::t::settle
        set out [llength [::t::sent]]
        ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        c conn feed [j message -type groupchat -from $::t::ROOM { j subject }]
        ::t::settle
        lappend out [llength [::t::sent]]
        tacky_mam_answer [tacky_room_query $::t::ROOM] {} true ::c
        ::t::settle
        list {*}$out [llength [::t::sent]] [c ephemeral get_timer -jid $::t::ROOM?join]
    } -result {0 0 1 600}

test omemo-muc-ephemeral-a-waiting-timer-of-a-room-left-is-dropped \
    {leaving a room drops its timer still waiting for keys; a link lost does not} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::heldTimer 600
        set held {{} { llength [[c store] module_prefix [c account_id] ephemeral held:] }}
        c emit muc <Left> -jid $::t::ROOM -nick juliet -involuntary 1 -codes {}
        set out [apply $held]
        c emit muc <Left> -jid $::t::ROOM -nick juliet -involuntary 0 -codes {}
        lappend out [apply $held]
    } -result {2 0}

# -- XEP-0491 WebXDC in an OMEMO room (webxdc.tcl, since 1.3.0) -------------

set ::t::APP 018fe972-ea89-7f4b-90f8-729b85b7f32d

test omemo-muc-webxdc-update-goes-sealed-to-the-members {a WebXDC update to a room whose OMEMO 2 is on is a groupchat sealed for every member's :2 device, nothing of the app beside the ciphertext; a member reads its thread and <x/>; realtime data goes the same way with <no-store/>} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c webxdc send_update -jid $::t::ROOM -app_id $::t::APP -payload {{"n":1}}
        ::t::settle
        set s [lindex [::t::sent] end]
        c webxdc send_realtime -jid $::t::ROOM -app_id $::t::APP -data hi
        ::t::settle
        set r [lindex [::t::sent] end]
        set h $::t::H($::t::MERC,21)
        ::t::learnJuliet $h v2
        set out {}
        foreach m [list $s $r] {
            set enc [lindex [xsearch $m encrypted] 0]
            set d [$h decrypt $::t::JBARE [::xmpp::client::omemo::encFromNode $enc]]
            set sce [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $::t::JBARE -to $::t::ROOM]
            lappend out [lmap c [dict get $m children] { dict get $c tag }] \
                [expr {[::t::keyed $m] eq {11 12 21}}] [lmap c [dict get $sce content] { dict get $c tag }]
        }
        set out
    } -result {{encrypted encryption origin-id store} 1 {thread x} {encrypted encryption no-store} 1 {thread x}}

test omemo-muc-webxdc-sealed-update-of-a-member-is-filed-under-its-occupant-id {a member's update inside a :2 envelope in the room is filed under room?join with the occupant id as its sender, and makes no row} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list \
            [j thread -ns jabber:client -body $::t::APP] \
            [j x -ns urn:xmpp:webxdc:0 { j json -ns urn:xmpp:json:0 -body {{"move":"e4"}} }]] \
            -to $::t::ROOM -from $::t::ROMEO]]
        set r [$h encrypt v2 [list $::t::JBARE] $envb]
        set before [llength [::t::rows]]
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id gwx1 {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
            j stanza-id -ns urn:xmpp:sid:0 -id rswx1 -by $::t::ROOM
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }]
        ::t::settle
        list [lmap u [c webxdc updates -jid $::t::ROOM?join -app_id $::t::APP] {
                list [dict get $u sender] [dict get $u payload]
            }] [expr {[llength [::t::rows]] - $before}]
    } -result {{{occ-romeo {{"move":"e4"}}}} 0}

test omemo-muc-webxdc-a-clear-update-in-an-encrypted-room-is-dropped {a member's update and realtime data in the clear in a room whose OMEMO 2 is on are neither filed nor told (where ours would go sealed)} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set before [llength [::t::rows]]
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id gcx1 {
            j thread -body $::t::APP
            j x -ns urn:xmpp:webxdc:0 { j json -ns urn:xmpp:json:0 -body {{"move":"clear"}} }
            j stanza-id -ns urn:xmpp:sid:0 -id rscx1 -by $::t::ROOM
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }]
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id gcx2 {
            j thread -body $::t::APP
            j no-store -ns urn:xmpp:hints
            j x -ns urn:xmpp:webxdc:0 { j data -ns urn:xmpp:webxdc:0 -body aGk= }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
        }]
        ::t::settle
        set realtime [lmap e $::_emitted { if {[lrange $e 0 1] ne {webxdc <Realtime>}} continue; set e }]
        list [c webxdc updates -jid $::t::ROOM?join -app_id $::t::APP] [llength $realtime] \
            [expr {[llength [::t::rows]] - $before}]
    } -result {{} 0 0}

# The app itself in the room (AppSource, Origin): what came in the clear is
# no widget where the room's clear updates are dropped (libtacky#85). GOOD
# is romeo's sealed app, EVIL a clear .xdc under its thread.
set ::t::WX_GOOD https://up.example/romeo/chess.xdc
set ::t::WX_EVIL https://evil.example/app.xdc

# Romeo's sealed widget in the room, the room's stanza-id $stanzaId beside it.
proc ::t::sealedRoomWidget {stanzaId} {
    variable ROOM; variable JBARE; variable JFULL; variable ROMEO
    set h $::t::H($ROMEO,11)
    learnJuliet $h v2
    set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list \
        [j thread -ns jabber:client -body $::t::APP] \
        [j x -ns jabber:x:oob "[list j url -body $::t::WX_GOOD]"] \
        [j body -ns jabber:client -body $::t::WX_GOOD]] -to $ROOM -from $ROMEO]]
    set r [$h encrypt v2 [list $JBARE] $envb]
    c conn feed [j message -from $ROOM/romeo -to $JFULL -type groupchat -id wg-$stanzaId {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id $stanzaId -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
    }]
    settle
}

proc ::t::clearRoomWidget {id stanzaId nick occ} {
    variable ROOM; variable JFULL
    j message -from $ROOM/$nick -to $JFULL -type groupchat -id $id \
        "[list j body -body $::t::WX_EVIL]
         [list j thread -body $::t::APP]
         j x -ns jabber:x:oob {[list j url -body $::t::WX_EVIL]}
         [list j stanza-id -ns urn:xmpp:sid:0 -id $stanzaId -by $ROOM]
         [list j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ]"
}

# The room's archive answers juliet's open query with $msgs, ten minutes
# ago onwards.
proc ::t::roomArchive {msgs} {
    variable ROOM
    set iq ""
    foreach st [c conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $ROOM} {
            set iq $st
        }
    }
    if {$iq eq ""} { error "no MAM query to the room" }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set base [expr {[clock seconds] - 600}]
    set i 0
    foreach m $msgs {
        incr i
        set stamp [clock format [expr {$base + 60 * $i}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c mam onResultMessage [j message -from $ROOM {
            j result -ns urn:xmpp:mam:2 -id rarch$i -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $m
                }
            }
        }]
    }
    c iq feed [j iq -type result -id [xsearch $iq -get @id] -from $ROOM {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm { j first -body rarch1; j last -body rarch$i }
        }
    }]
    settle
}

proc ::t::roomApp {} {
    if {[catch {c webxdc AppSource $::t::ROOM?join $::t::APP} src]} { return "no app" }
    lindex $src 0
}

proc ::t::roomOrigin {} {
    lindex [split [[c store] module_get_text [c account_id] webxdc \
        "origin:$::t::ROOM?join\n$::t::APP"] \t] 0
}

test omemo-muc-webxdc-an-archived-older-clear-app-does-not-take-the-instance-over {romeo's sealed app is the instance's; a later clear .xdc of mercutio's live, and an older clear one of another occupant's from the room's archive, leave its origin, tell no row again and serve the sealed app} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set on [c omemo IsEnabled $::t::ROOM?join]
        ::t::sealedRoomWidget rs-1
        set app [::t::roomApp]
        set before [list [::t::roomOrigin] $app]
        set ::_emitted {}
        c conn feed [::t::clearRoomWidget wc-late rs-2 mercutio occ-merc]
        ::t::settle
        ::t::roomArchive [list [::t::clearRoomWidget wc-old rs-0 mallory occ-mallory]]
        set edited [lmap e $::_emitted { if {[lrange $e 0 1] ne {message <Edited>}} continue; set e }]
        list $on $before [::t::roomOrigin] [llength $edited] [::t::roomApp]
    } -result [list 1 [list occ-romeo $::t::WX_GOOD] occ-romeo 0 $::t::WX_GOOD]

test omemo-muc-webxdc-a-moderated-app-falls-through-to-nothing {the room moderates romeo's sealed widget by its stanza-id, and a later clear .xdc carrying his occupant id comes: the instance has no app} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::sealedRoomWidget rs-m1
        set before [::t::roomApp]
        c conn feed [j message -from $::t::ROOM -to $::t::JFULL -type groupchat -id mod-1 {
            j retract -ns urn:xmpp:message-retract:1 -id rs-m1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by admin@chat.capulet.lit
            }
        }]
        c conn feed [::t::clearRoomWidget wc-after rs-m2 romeo occ-romeo]
        ::t::settle
        list $before [::t::roomApp]
    } -result [list $::t::WX_GOOD "no app"]

test omemo-muc-webxdc-a-pin-taken-from-a-clear-app-is-dropped {an origin pinned from mallory's clear widget row (by 1.4.0-rc4, or while the room was clear) neither hides romeo's sealed app nor keeps the instance: the pin is dropped, the instance is romeo's, and the widget rows are told again} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c conn feed [::t::clearRoomWidget wc-0 rs-p0 mallory occ-mallory]
        ::t::settle
        set chat $::t::ROOM?join
        set ts [[c webxdc Db] onecolumn {SELECT timestamp FROM chat_message
            WHERE chat_jid = $chat AND thread = $::t::APP AND encryption = ''}]
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] webxdc \
            "origin:$::t::ROOM?join\n$::t::APP" "occ-mallory\t$ts"]]
        set ::_emitted {}
        ::t::sealedRoomWidget rs-p1
        set app [::t::roomApp]
        set edited [lmap e $::_emitted { if {[lrange $e 0 1] ne {message <Edited>}} continue; set e }]
        list $app [::t::roomOrigin] [expr {[llength $edited] >= 2}]
    } -result [list $::t::WX_GOOD occ-romeo 1]

# -- Albums (since 1.3.0-rc1) ------------------------------------------------
#
# A room whose members all read OMEMO 2 and that can reference a message
# (stable ids and an archive) gets an album sealed: the announcement, then,
# once its reflection named its stanza-id, a source message per file and the
# caption, each in an OMEMO 2 envelope. One that cannot reference goes file
# by file, as in the clear.

proc ::t::albumFiles {} {
    lmap n {a b c} i {1 2 3} {
        dict create url "aesgcm://up.example/x/$n.jpg#[string repeat 0$i 12][string repeat cd 32]" \
            name $n.jpg size [expr {$i * 10}] mime image/jpeg \
            hash [binary encode base64 [string repeat $i 32]]
    }
}

# The :2 <content/> device $h reads of a message Juliet sent.
proc ::t::contentAs {h stanza} {
    variable JBARE
    set enc [lindex [xsearch $stanza encrypted] 0]
    set d [$h decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
    if {[dict get $d status] ne "ok"} { return [dict get $d status] }
    lindex [xsearch [::tacky::core::xml::parse \
        [encoding convertfrom utf-8 [dict get $d plaintext]]] content] 0
}

# A private room with romeo (one device) under v2, the room's features $features.
proc ::t::albumRoom {features} {
    variable ROMEO; variable JBARE
    up
    device $ROMEO 11
    publish $ROMEO v2 {11}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member]
    join $features [list [list romeo $ROMEO/garden member occ-romeo]]
}

test omemo-muc-album-sealed-in-a-room-with-stable-ids {a room that references messages gets the album sealed: the announcement alone until its reflection, then three source messages naming its stanza-id and the caption, all OMEMO 2, the shares and keys inside; the album row and the caption's row attached to it} \
    {*}$::t::common -body {
        ::t::albumRoom $::t::PRIVATE
        c conn clear
        c message send_album -chat $::t::ROOM?join -files [::t::albumFiles] -caption trip
        ::t::settle
        set before [::t::sent]
        set a [lindex $before 0]
        set echo [dict replace $a attrs [dict create from $::t::ROOM/juliet to $::t::JFULL \
            type groupchat id [xsearch $a -get @id]]]
        dict lappend echo children [j stanza-id -ns urn:xmpp:sid:0 -id rs-album -by $::t::ROOM] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
        c conn feed $echo
        ::t::settle
        set all [::t::sent]
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set cs [lmap s $all { ::t::contentAs $h $s }]
        lassign $cs ca c1 c2 c3 cc
        set rows [::t::rows]
        list [llength $before] [llength $all] \
            [lsort -unique [lmap s $all { dict get [lindex [xsearch $s encrypted] 0] ns }]] \
            [llength [xsearch $ca file-sharing -ns urn:xmpp:sfs:0]] \
            [lmap c [list $c1 $c2 $c3] { xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id }] \
            [lmap c [list $c1 $c2 $c3] { llength [xsearch $c sources encrypted -ns urn:xmpp:esfs:0] }] \
            [xsearch $cc body -get body] \
            [lsort -unique [lmap s $all { llength [xsearch $s file-sharing] }]] \
            [lmap r $rows { list [llength [dict get $r attachments]] [dict get $r encryption] \
                [expr {[dict get $r attach_to] eq ""}] }]
    } -result {1 5 urn:xmpp:omemo:2 3 {rs-album rs-album rs-album} {1 1 1} trip 0 {{3 omemo 1} {0 omemo 0}}}

# The sign of a mention beside an encrypted room message (hints-0.md §4.4).
proc ::t::signs {} {
    lmap s [::t::sent] { xsearch $s mention -ns https://ns.another.im/hints/0 -get @any }
}
test omemo-muc-the-sign-of-a-mention {an encrypted room message says beside the ciphertext whether it names somebody, never who: 1 for a person, for everyone, for a reply, 0 for plain words; on 0.3 the same; a correction of one that names somebody 0; a reaction and a retraction carry none} \
    {*}$::t::common -body {
        set out {}
        ::t::privateRoom v2 legacy
        ::t::learnJuliet $::t::H($::t::ROMEO,11) v2
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "mango" v2]
        ::t::settle
        set chat $::t::ROOM?join
        set mango [row_id_of c $chat [dict get [lindex [::t::rows] 0] timestamp]]
        set own ""
        foreach args [list \
                {-body plain} \
                [list -body "@romeo hi" -mentions [list [dict create begin 0 end 6 uri xmpp:$::t::ROMEO]]] \
                {-body "@all hi" -mentions {{begin 0 end 4 kind everyone}}} \
                [list -body yes -reply_to_id $mango]] {
            c conn clear
            set ts [c message send -chat $chat {*}$args]
            if {$own eq "" && "-mentions" in $args} { set own [row_id_of c $chat $ts] }
            ::t::settle
            lappend out [::t::signs]
        }
        foreach call [list [list c message edit -chat $chat -id $own -body "@romeo hello"] \
                [list ::t::react 👍] [list c message retract -chat $chat -id $own]] {
            c conn clear
            {*}$call
            ::t::settle
            lappend out [::t::signs]
        }
        set out
    } -result {0 1 1 1 0 {{}} {{}}}

test omemo-muc-album-in-a-room-without-stable-ids-goes-file-by-file {a room that does not say urn:xmpp:sid:0 cannot have its messages referenced: the album goes file by file, three encrypted rows} \
    {*}$::t::common -body {
        ::t::albumRoom [lsearch -all -inline -not -exact $::t::PRIVATE urn:xmpp:sid:0]
        c conn clear
        c message send_album -chat $::t::ROOM?join -files [::t::albumFiles]
        ::t::settle
        set rows [::t::rows]
        list [llength $rows] [lsort -unique [lmap r $rows { llength [dict get $r attachments] }]] \
            [lsort -unique [lmap r $rows { dict get $r encryption }]] [llength [::t::sent]]
    } -result {3 1 omemo 3}

# The review's room cases (r14 AR M2, L1, L4).

test omemo-muc-album-sources-go-once-a-new-members-keys-come {a member's new :2 device heard between the announcement and its reflection: the sources wait for its keys, then go, none left pending (r14 AR M2)} \
    {*}$::t::common -body {
        ::t::albumRoom $::t::PRIVATE
        c roster StoreItem [j item -jid $::t::ROMEO -subscription both]
        c conn clear
        c message send_album -chat $::t::ROOM?join -files [::t::albumFiles] -caption trip
        ::t::settle
        set a [lindex [::t::sent] 0]
        ::t::device $::t::ROMEO 12
        ::t::publish $::t::ROMEO v2 {11 12}
        c conn feed [j message -from $::t::ROMEO -to $::t::JFULL -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node [::xmpp::client::omemo::devicesNode v2] {
                    j item -id current { j #as-is [::xmpp::client::omemo::deviceListToNode v2 {11 12}] }
                }
            }
        }]
        update
        set echo [dict replace $a attrs [dict create from $::t::ROOM/juliet to $::t::JFULL \
            type groupchat id [xsearch $a -get @id]]]
        dict lappend echo children [j stanza-id -ns urn:xmpp:sid:0 -id rs-album -by $::t::ROOM] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
        c conn feed $echo
        ::t::settle
        set srcs [lmap s [::t::sent] {
            if {[xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind] ne "sources"} continue
            set s }]
        set row [lindex [::t::rows] 0]
        list sources [llength $srcs] \
            pending [llength [dict getdef [dict get $row attach] src_pending {}]] \
            keyed [lsort -unique [lmap s $srcs { ::t::keyed $s }]]
    } -result {sources 3 pending 0 keyed {{11 12}}}

test omemo-muc-album-file-by-file-while-the-member-list-is-pending {a room whose member list is not in yet is no envelope alone: an album there would go file by file (r14 AR L1)} \
    {*}$::t::common -body {
        set ::t::hold 1
        ::t::albumRoom $::t::PRIVATE
        set r [list [c omemo RoomMemberList $::t::ROOM] [c omemo EnvelopeAlone $::t::ROOM?join]]
        set ::t::hold 0
        ::t::settle
        lappend r [c omemo RoomMemberList $::t::ROOM] [c omemo EnvelopeAlone $::t::ROOM?join]
    } -result {pending 0 complete 1}

# A member's groupchat message whose :2 envelope holds $inner beside the body.
proc ::t::groupchatInner {h real nick occ text inner} {
    variable ROOM; variable JBARE; variable JFULL
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content {
            j body -ns jabber:client -body $text
            foreach n $inner { j #as-is $n }
        }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $ROOM
        j from -jid $real
    }]]
    set r [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    set n [incr ::t::seq]
    return [j message -from $ROOM/$nick -type groupchat -id g$n {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        j body -body [format $::xmpp::client::omemo::FALLBACK_ALBUM 3]
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
    }]
}

test omemo-muc-album-sealed-read-from-the-archive {romeo's sealed album in the room's archive -- announcement, three sources, caption -- is one encrypted row with the three files and the caption after the catch-up (r14 AR L4)} \
    {*}$::t::common -body {
        ::t::albumRoom $::t::PRIVATE
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set files [::t::albumFiles]
        set shares [lmap f $files i {1 2 3} {
            j file-sharing -ns urn:xmpp:sfs:0 -id s$i {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body [dict get $f mime]
                    j name -body [dict get $f name]
                    j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body [dict get $f hash]
                }
            }
        }]
        # The archive's ids are its result ids (arch1 the announcement).
        set msgs [list [::t::groupchatInner $h $::t::ROMEO romeo occ-romeo "" $shares]]
        foreach f $files i {1 2 3} {
            set enc [c message shares esfs [dict get $f url]]
            lappend msgs [::t::groupchatInner $h $::t::ROMEO romeo occ-romeo [dict get $f url] \
                [list [j attach-to -ns urn:xmpp:message-attaching:1 -id arch1] \
                      [j sources -ns urn:xmpp:sfs:0 -id s$i { j #as-is $enc }] \
                      [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
        }
        lappend msgs [::t::groupchatInner $h $::t::ROMEO romeo occ-romeo trip \
            [list [j attach-to -ns urn:xmpp:message-attaching:1 -id arch1] \
                  [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]]
        ::t::mamPage $msgs
        set shown [lmap m [dict get [c message messagestore get latest $::t::ROOM?join 100] messages] {
            if {[dict get $m content type] eq "omemo_session"} continue
            set m
        }]
        set m [lindex $shown 0]
        list [llength $shown] [dict get $m content type] \
            [expr {[lmap a [dict get $m content attachments] { dict get $a url }]
                eq [lmap f $files { dict get $f url }]}] \
            [dict get $m content caption] [dict get [lindex [::t::rows] 0] encryption]
    } -result {1 media 1 trip omemo}

test omemo-muc-album-source-that-cannot-be-sealed-fails-the-album {the room's only other member's device turns untrusted between the announcement and its reflection: the sources cannot be sealed, none goes, and the album row fails (encrypt, its <Status> saying why) with its sources kept; trusted again, `retry` sends the three sources, not the announcement, and the row is the server's again (r14 AR D1)} \
    {*}$::t::common -body {
        ::t::albumRoom $::t::PRIVATE
        c conn clear
        c message send_album -chat $::t::ROOM?join -files [::t::albumFiles] -caption trip
        ::t::settle
        set a [lindex [::t::sent] 0]
        c omemo trust -jid $::t::ROMEO -device 11 -state untrusted
        set ::_emitted {}
        set echo [dict replace $a attrs [dict create from $::t::ROOM/juliet to $::t::JFULL \
            type groupchat id [xsearch $a -get @id]]]
        dict lappend echo children [j stanza-id -ns urn:xmpp:sid:0 -id rs-album -by $::t::ROOM] \
            [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
        c conn feed $echo
        ::t::settle
        set sources {{all} { lmap s $all {
            if {[xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind] ne "sources"} continue
            set s }}}
        set row [lindex [::t::rows] 0]
        set ts [dict get $row timestamp]
        set st [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || [dict get [lrange $e 2 end] -timestamp] != $ts} continue
            dict remove [lrange $e 2 end] -acc -jid -timestamp -id
        }]
        set before [list sources [llength [apply $sources [::t::sent]]] \
            pending [llength [dict getdef [dict get $row attach] src_pending {}]] \
            status [dict get $row server_status] fail [dict get $row fail_reason] \
            error [dict getdef [c message messagestore lastMessage $::t::ROOM?join] error -] \
            events $st]
        # Trusted again, the user's retry.
        c omemo trust -jid $::t::ROMEO -device 11 -state trusted
        c conn clear
        set ::_emitted {}
        c message retry -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join $ts]
        ::t::settle
        set row [lindex [::t::rows] 0]
        set st [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || [dict get [lrange $e 2 end] -timestamp] != $ts} continue
            dict get [lrange $e 2 end] -server_status
        }]
        set after [list sent [llength [::t::sent]] sources [llength [apply $sources [::t::sent]]] \
            pending [llength [dict getdef [dict get $row attach] src_pending {}]] \
            status [dict get $row server_status] fail [dict get $row fail_reason] events $st]
        list $before $after
    } -result {{sources 0 pending 3 status failed fail encrypt error {a file of the album could not be encrypted: not sent to lab@chat.capulet.lit: no usable OMEMO device for romeo@montague.lit} events {{-server_status failed -fail_reason encrypt -error {a file of the album could not be encrypted: not sent to lab@chat.capulet.lit: no usable OMEMO device for romeo@montague.lit}}}} {sent 3 sources 3 pending 0 status {} fail {} events {pending {}}}}

# ---- a clear retraction of a sealed room message (since 1.4.0) ----------------

# Romeo's sealed message in the private room; {its row's server id, rows}.
proc ::t::romeoSealedInRoom {text} {
    set h $::t::H($::t::ROMEO,11)
    ::t::learnJuliet $h v2
    ::t::say "hello"
    c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo $text v2]
    ::t::settle
    return rs$::t::seq
}

test omemo-muc-a-clear-retraction-of-a-sealed-message-is-refused {in an OMEMO room romeo's message read under OMEMO 2 is not retracted by a <retract/> in the clear under his nick and occupant-id, which the room's server could write} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set sid [::t::romeoSealedInRoom "mango"]
        c conn feed [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id rr1 {
            j retract -ns urn:xmpp:message-retract:1 -id $sid
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-romeo
            j stanza-id -ns urn:xmpp:sid:0 -id rs-rr1 -by $::t::ROOM
        }]
        ::t::settle
        lmap r [::t::rows] { if {[dict get $r body] ne "mango" && ![dict get $r retracted]} continue; list [dict get $r body] [dict get $r retracted] }
    } -result {{mango 0}}

test omemo-muc-the-room-s-moderation-retracts-a-sealed-message {the room's moderation (XEP-0425, from its bare jid, <moderated/> inside the <retract/>) retracts romeo's sealed message, always in the clear as the room's own word; a <retract/> from the bare jid that says no moderation retracts nothing} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set sid [::t::romeoSealedInRoom "mango"]
        c conn feed [j message -from $::t::ROOM -to $::t::JFULL -type groupchat -id mod0 {
            j retract -ns urn:xmpp:message-retract:1 -id $sid
            j stanza-id -ns urn:xmpp:sid:0 -id rs-mod0 -by $::t::ROOM
        }]
        ::t::settle
        set out [lmap r [::t::rows] { if {[dict get $r body] ne "mango"} continue; dict get $r retracted }]
        c conn feed [j message -from $::t::ROOM -to $::t::JFULL -type groupchat -id mod1 {
            j retract -ns urn:xmpp:message-retract:1 -id $sid {
                j moderated -ns urn:xmpp:message-moderate:1 -by $::t::ROOM/juliet
                j reason -body spam
            }
            j stanza-id -ns urn:xmpp:sid:0 -id rs-mod1 -by $::t::ROOM
        }]
        ::t::settle
        lappend out [llength [lmap r [::t::rows] { if {![dict get $r retracted]} continue; set r }]]
    } -result {0 1}

# -- Answers to a sealed call invite (since 1.4.0, issue #96) -----------------
# In a room an answer reaches an invite by the invite's own id, inside the
# envelope when the invite is sealed, or by the stanza-id the room gave
# the invite's message (message.tcl callanswers.tcl Named), which the room's
# service chose and shows. An invite read under OMEMO 2 takes only an
# answer opened under OMEMO 2 (ApplyCallVerdict), and the room's archive's
# sealed answer is read as it opens (Open).

proc ::t::callInvite {id} {
    j invite -ns urn:xmpp:call-invites:0 -id $id -video false -multi true {
        j muji -ns urn:xmpp:jingle:muji:0 -room call@muc.capulet.lit
    }
}

proc ::t::callAnswer {tag id} { j $tag -ns urn:xmpp:call-invites:0 -id $id }

# The room's message of occupant $nick ($occ) carrying $node: `clear`, the
# element as it is, or `sealed`, inside a :2 envelope from romeo's device
# $h. ::t::lastSid is the stanza-id the room gave it.
proc ::t::callMessage {how node nick occ {h ""}} {
    variable ROOM; variable JFULL; variable JBARE; variable ROMEO
    set n [incr ::t::seq]
    set ::t::lastSid rs$n
    if {$how eq "clear"} {
        return [j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
            j #as-is $node
            j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        }]
    }
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j #as-is $node }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $ROOM
        j from -jid $ROMEO
    }]]
    set r [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "cannot encrypt: $r" }
    j message -from $ROOM/$nick -to $JFULL -type groupchat -id g$n {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2 -name OMEMO
        if {[dict get $node tag] eq "invite"} { j body -body $::xmpp::client::omemo::FALLBACK_BODY }
        j stanza-id -ns urn:xmpp:sid:0 -id rs$n -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
    }
}

proc ::t::feedSettle {stanza} {
    c conn feed $stanza
    settle
}

# The room as a host gets it: {call_invite state} or {type body} rows, the
# new session's notice left out.
proc ::t::callRows {} {
    variable ROOM
    lmap m [dict get [c message messagestore get latest $ROOM?join] messages] {
        if {![dict exists $m content]} continue
        set type [dict get $m content type]
        if {$type eq "omemo_session"} continue
        list $type [if {$type eq "call_invite"} {
            dict get $m content state
        } else {
            dict getdef [dict get $m content] body ""
        }]
    }
}

test omemo-muc-sealed-call-retract-takes-back-a-sealed-invite {a call invite that came to the room under OMEMO 2 is taken back by its inviter's <retract/> under OMEMO 2: a missed call} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        ::t::feedSettle [::t::callMessage sealed [::t::callInvite r1] romeo occ-romeo $h]
        ::t::feedSettle [::t::callMessage sealed [::t::callAnswer retract r1] romeo occ-romeo $h]
        ::t::callRows
    } -result {{call_invite missed}}

test omemo-muc-clear-call-retract-leaves-a-sealed-invite-pending {a call invite that came to the room under OMEMO 2 stays pending when a <retract/> in the clear from its inviter's occupant names it by the stanza-id the room gave its message} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        ::t::feedSettle [::t::callMessage sealed [::t::callInvite r2] romeo occ-romeo $h]
        ::t::feedSettle [::t::callMessage clear [::t::callAnswer retract $::t::lastSid] romeo occ-romeo]
        ::t::callRows
    } -result {{call_invite pending}}

test omemo-muc-clear-call-answer-of-ours-leaves-a-sealed-invite-pending {call invites that came to the room under OMEMO 2 stay pending when an <accept/>, then a <reject/>, in the clear from our own occupant name them by their messages' stanza-ids} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        ::t::feedSettle [::t::callMessage sealed [::t::callInvite r3] romeo occ-romeo $h]
        ::t::feedSettle [::t::callMessage clear [::t::callAnswer accept $::t::lastSid] juliet occ-juliet]
        ::t::feedSettle [::t::callMessage sealed [::t::callInvite r4] romeo occ-romeo $h]
        ::t::feedSettle [::t::callMessage clear [::t::callAnswer reject $::t::lastSid] juliet occ-juliet]
        ::t::callRows
    } -result {{call_invite pending} {call_invite pending}}

test omemo-muc-clear-call-retract-takes-back-a-clear-invite {a call invite that came to the room in the clear is taken back by its inviter's <retract/> in the clear, by the stanza-id of its message} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::feedSettle [::t::callMessage clear [::t::callInvite r5] romeo occ-romeo]
        ::t::feedSettle [::t::callMessage clear [::t::callAnswer retract $::t::lastSid] romeo occ-romeo]
        ::t::callRows
    } -result {{call_invite missed}}

test omemo-muc-archive-clear-call-invite-and-retract-are-a-missed-call {the room's archive brings a call invite and its <retract/>, both in the clear: one row, a missed call} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set a [::t::callMessage clear [::t::callInvite r6] romeo occ-romeo]
        set b [::t::callMessage clear [::t::callAnswer retract r6] romeo occ-romeo]
        foreach m {a b} { dict unset $m attrs to }
        ::t::mamPage [list $a $b]
        ::t::callRows
    } -result {{call_invite missed}}

test omemo-muc-archive-sealed-call-invite-and-retract-are-a-missed-call {the room's archive brings a call invite and its <retract/>, both under OMEMO 2: one row, a missed call, as when they come live, and no empty message for the answer} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set h $::t::H($::t::ROMEO,11)
        ::t::learnJuliet $h v2
        set a [::t::callMessage sealed [::t::callInvite r7] romeo occ-romeo $h]
        set b [::t::callMessage sealed [::t::callAnswer retract r7] romeo occ-romeo $h]
        foreach m {a b} { dict unset $m attrs to }
        ::t::mamPage [list $a $b]
        ::t::callRows
    } -result {{call_invite missed}}

# -- A file when the room changes what it is (issue #79) ----------------------
#
# A members-only room under OMEMO whose owner switches "Members only" off
# (XEP-0045 status 104, then a disco#info without muc_membersonly) sends
# its next text in the clear, and its next file must go the same way: a
# plain upload with its https url, XEP-0066 OOB and XEP-0447 share, never
# an aesgcm:// key in a plain message. Before 1.4.0-rc6 the installation
# setting file_never_plain (on by default) uploaded it encrypted with the
# key in the clear beside the link.

set ::t::OPEN {http://jabber.org/protocol/muc muc_open muc_nonanonymous
    urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}

# The room says its configuration changed ($codes on a bodyless groupchat
# of its own) and answers the disco#info that asks again with $features.
proc ::t::reconfigure {features codes} {
    variable ROOM; variable JFULL; variable answered
    c conn feed [j message -type groupchat -from $ROOM -to $JFULL -id cfg[incr ::t::seq] {
        j x -ns http://jabber.org/protocol/muc#user {
            foreach code $codes { j status -code $code }
        }
    }]
    set q ""
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && ![info exists answered([xsearch $st -get @id])]} {
            set q $st
        }
    }
    if {$q eq ""} { error "the room was not asked again" }
    set answered([xsearch $q -get @id]) 1
    c conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Lab
            foreach f $features { j feature -var $f }
        }
    }]
    settle
}

# send_file of a small picture to the room with the file module's upload
# held: answers that upload's arguments (its -encrypt, its -command).
proc ::t::sendFile {} {
    variable ROOM
    set dir [file join /tmp omemo_muc_file_[pid]]
    file mkdir $dir
    set f [open $dir/a-red-circle.png w]; puts -nonewline $f data; close $f
    set ::t::uploads {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} { lappend ::t::uploads $args }
    try {
        c message send_file -chat $ROOM?join -path $dir/a-red-circle.png
    } finally {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
        file delete -force $dir
    }
    lindex $::t::uploads 0
}

# The upload of `sendFile` done at $url: answers the room's last message.
proc ::t::uploaded {up url} {
    {*}[dict get $up -command] $url
    settle
    lindex [sent] end
}

# How a file's message went: {encrypted aesgcmBody oobUrl xep0447Shares}.
proc ::t::fileShape {s} {
    list [llength [xsearch $s encrypted]] \
        [string match aesgcm://* [xsearch $s body -get body]] \
        [xsearch $s x -ns jabber:x:oob url -get body] \
        [llength [xsearch $s file-sharing -ns urn:xmpp:sfs:0]]
}

# The room's messages written in the clear that carry an aesgcm:// url.
proc ::t::plainKeys {} {
    llength [lmap s [sent] {
        if {[llength [xsearch $s encrypted]]
                || [string first aesgcm:// [::tacky::core::xml::write $s]] < 0} continue
        set s
    }]
}

test omemo-muc-room-no-longer-members-only-sends-its-file-in-the-clear {issue #79: a members-only room under OMEMO that stops being members-only (status 104, then a disco#info without muc_membersonly) sends its next text in the clear and its next file as a plain upload with the https url, OOB and the XEP-0447 share, no aesgcm:// key in a plain message} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set before [list [c omemo is_enabled -jid $::t::ROOM] \
            [c message upload_encrypt -chat $::t::ROOM?join]]
        ::t::reconfigure $::t::OPEN {104}
        set text [::t::say "in the clear now"]
        set up [::t::sendFile]
        set s [::t::uploaded $up https://up.capulet.lit/a-red-circle.png]
        list $before [dict get [c omemo room_status -jid $::t::ROOM] reasons] \
            [c omemo is_enabled -jid $::t::ROOM] [c message upload_encrypt -chat $::t::ROOM?join] \
            [llength [xsearch $text encrypted]] [xsearch $text body -get body] \
            [dict get $up -encrypt] {*}[::t::fileShape $s] [xsearch $s body -get body] \
            [dict get [lindex [::t::rows] end] encryption] [::t::plainKeys]
    } -result {{1 1} not_members_only 0 0 0 {in the clear now} 0 0 0 https://up.capulet.lit/a-red-circle.png 1 https://up.capulet.lit/a-red-circle.png {} 0}

test omemo-muc-room-members-only-again-sends-its-file-encrypted {a room that was opened and is members-only again (status 104) sends its next file encrypted, its aesgcm:// url inside the OMEMO message alone, no OOB or share in the clear} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::reconfigure $::t::OPEN {104}
        set mid [c message upload_encrypt -chat $::t::ROOM?join]
        ::t::reconfigure $::t::PRIVATE {104}
        set up [::t::sendFile]
        set s [::t::uploaded $up aesgcm://up.capulet.lit/0123abcd#[string repeat 11 44]]
        list $mid [c omemo is_enabled -jid $::t::ROOM] [dict get $up -encrypt] \
            {*}[::t::fileShape $s] [dict get [lindex [::t::rows] end] encryption] [::t::plainKeys]
    } -result {0 1 1 1 0 {} 0 omemo 0}

test omemo-muc-room-turned-semi-anonymous-sends-its-file-in-the-clear {a members-only room under OMEMO that becomes semi-anonymous (status 173) sends its next file as a plain upload with its share, no aesgcm:// key in a plain message} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::reconfigure {http://jabber.org/protocol/muc muc_membersonly muc_semianonymous
            urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} {173}
        set up [::t::sendFile]
        set s [::t::uploaded $up https://up.capulet.lit/a-red-circle.png]
        list [dict get [c omemo room_status -jid $::t::ROOM] reasons] [dict get $up -encrypt] \
            {*}[::t::fileShape $s] [::t::plainKeys]
    } -result {anonymous 0 0 0 https://up.capulet.lit/a-red-circle.png 1 0}

test omemo-muc-file-encrypted-before-the-room-opened-never-goes-in-the-clear {a file that went up encrypted while the room was members-only, the room opened before the upload ended, is never written with its aesgcm:// key in a plain message: its row fails} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set up [::t::sendFile]
        ::t::reconfigure $::t::OPEN {104}
        set s [::t::uploaded $up aesgcm://up.capulet.lit/0123abcd#[string repeat 11 44]]
        set row [lindex [::t::rows] end]
        list [dict get $up -encrypt] [::t::plainKeys] [dict get $row encryption] \
            [dict get $row server_status] [dict get $row fail_reason]
    } -result {1 0 omemo failed encrypt}

# -- upload_file -encrypt 1 when the room changes (anotherim-js issue #259) --
#
# A host that puts a file up ahead of its send asks upload_file to keep it
# encrypted: a room no longer members-only gets nothing uploaded, and one
# opened after the upload began keeps it encrypted.

# upload_file -encrypt 1 of a small picture to the room with the file
# module's upload held: answers {code errorcode upload}, the upload's
# arguments (its -encrypt, its -command) or "" when none was made.
proc ::t::uploadFileSealed {} {
    variable ROOM
    set dir [file join /tmp omemo_muc_upf_[pid]]
    file mkdir $dir
    set f [open $dir/a-red-circle.png w]; puts -nonewline $f data; close $f
    set ::t::uploads {}
    set ::t::staged NONE
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} { lappend ::t::uploads $args }
    try {
        set code [catch {c message upload_file -chat $ROOM?join -path $dir/a-red-circle.png \
            -id -7801 -encrypt 1 \
            -command [list apply {{d} {set ::t::staged $d}}] \
            -onerror [list apply {{w} {set ::t::staged [list error $w]}}]} msg opts]
    } finally {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
        file delete -force $dir
    }
    list $code [expr {$code ? [dict get $opts -errorcode] : ""}] [lindex $::t::uploads 0]
}

test omemo-muc-upload-file-encrypt-in-a-room-opened-just-before-uploads-nothing {anotherim-js issue #259: upload_file -encrypt 1 for a room that stopped being members-only a moment before is refused {TACKY MESSAGE UPLOAD_CLEAR} and makes no upload, while a members-only room under OMEMO uploads encrypted} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        lassign [::t::uploadFileSealed] code0 ec0 up0
        ::t::reconfigure $::t::OPEN {104}
        lassign [::t::uploadFileSealed] code1 ec1 up1
        list $code0 [dict get $up0 -encrypt] $code1 $ec1 $up1 $::t::staged
    } -result {0 1 1 {TACKY MESSAGE UPLOAD_CLEAR} {} NONE}

test omemo-muc-upload-file-encrypt-stays-encrypted-when-the-room-opens-during-it {a room that opens while upload_file -encrypt 1 is under way keeps the upload encrypted: answered encrypt 1 with the aesgcm:// url while upload_encrypt now says 0, which tells the host at its send that the url no longer fits the room} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        lassign [::t::uploadFileSealed] code _ up
        ::t::reconfigure $::t::OPEN {104}
        set url aesgcm://up.capulet.lit/0123abcd#[string repeat 11 44]
        {*}[dict get $up -command] $url
        list $code [dict get $up -encrypt] [dict get $::t::staged encrypt] \
            [expr {[dict get $::t::staged url] eq $url}] \
            [c message upload_encrypt -chat $::t::ROOM?join] [::t::plainKeys]
    } -result {0 1 1 1 0 0}

# -- A room that was encrypted here stays so (since 1.5.0-rc1) ---------------
#
# What a room or its service says of itself later -- no longer members-only,
# no addresses shown, a gateway's -- never turns a room in which messages
# were encrypted here to the clear: what is written fails, and the user's
# own set_enabled 0 is the one way out.

# An encrypted message of romeo's as an older version kept it: a row of the
# history, nothing else known of the room.
# $own 1: one of ours, which the server took.
proc ::t::oldEncryptedRow {{label omemo} {own 0}} {
    variable ROOM; variable ROMEO
    c message messagestore store [list [dict create \
        timestamp [expr {[tacky::clock microseconds] - 86400000000}] chat_jid $ROOM?join \
        from_jid $ROOM from_resource [expr {$own ? "juliet" : "romeo"}] body "from last year" server_id old-1 \
        own_id [expr {$own ? "o-old-1" : ""}] origin_id o-old-1 \
        encryption $label server_status ""]]
}

# A message of ours under the padlock that the room took (its reflection).
proc ::t::sayTaken {text} {
    variable ROOM; variable JFULL
    set s [say $text]
    set n [llength [xsearch $s encrypted]]
    dict set s attrs from $ROOM/juliet
    dict set s attrs to $JFULL
    dict lappend s children [j stanza-id -ns urn:xmpp:sid:0 -id taken[incr ::t::seq] -by $ROOM] \
        [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet]
    c conn feed $s
    settle
    return $n
}

# {enabled reason sent failText} after writing $text: how many groupchats
# went to the room since $before, and the row's words.
proc ::t::heldTo {text} {
    variable ROOM
    set before [llength [sent]]
    c message send -chat $ROOM?join -body $text
    settle
    set row [lindex [rows] end]
    list [c omemo is_enabled -jid $ROOM] [dict get [c omemo chat_state -jid $ROOM] reason] \
        [expr {[llength [sent]] - $before}] [dict get $row server_status] [dict get $row fail_reason] \
        [string match "*can no longer be encrypted*Switch encryption off*" [dict getdef $row fail_text ""]]
}

test omemo-muc-encrypted-room-whose-service-turns-gateway-fails-closed {a room in which a message went out encrypted, whose service names itself a gateway later: OMEMO stays on, the next message fails `encrypt` with words that name the switch, nothing goes in the clear; switched off by the user, it goes in the clear} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set first [::t::sayTaken "under the padlock"]
        c.omemo.roomrule OnRoomGateway $::t::ROOM 1
        ::t::settle
        set held [::t::heldTo "after the word"]
        c omemo set_enabled -jid $::t::ROOM -value 0
        set s [::t::say "my own choice"]
        list $first $held [c omemo is_enabled -jid $::t::ROOM] [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {1 {1 room_was_encrypted 0 failed encrypt 1} 0 0 {my own choice}}

test omemo-muc-encrypted-history-and-a-gateway-word-before-the-first-answer {a room with an encrypted message in its history (a row kept by an older version) whose service says gateway at the first answer: the message that waited for the answer fails, it is not sent in the clear as a room's never encrypted here is} \
    {*}$::t::common -body {
        set ::t::SERVICE silent
        set ::t::later {gateway telegram conference text}
        ::t::oldEncryptedRow
        ::t::privateRoom v2
        lassign [::t::waitingSend "held for the answer"] held s enc status
        list $held [llength [::t::sent]] $enc $status [c omemo is_enabled -jid $::t::ROOM] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {0 0 omemo failed 1 room_was_encrypted}

test omemo-muc-encrypted-room-reconfigured-open-fails-closed {a room in which messages were encrypted that says it is no longer members-only (status 104), or shows no addresses any more (173): the next message fails, a file is not uploaded in the clear, and upload_encrypt still says encrypted} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::sayTaken "under the padlock"
        ::t::reconfigure $::t::OPEN {104}
        set open [::t::heldTo "to an open room"]
        ::t::reconfigure {http://jabber.org/protocol/muc muc_membersonly muc_semianonymous
            urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} {173}
        set anon [::t::heldTo "to a room without addresses"]
        set up [::t::sendFile]
        list $open $anon [c message upload_encrypt -chat $::t::ROOM?join] [dict get $up -encrypt] [::t::plainKeys]
    } -result {{1 room_was_encrypted 0 failed encrypt 1} {1 room_was_encrypted 0 failed encrypt 1} 1 1 0}

test omemo-muc-encrypted-or-not-at-all {require_encryption in a private room: a line, a correction and a reaction go sealed; in the private chat with an occupant, which is in the clear, a line, a file and a forward are refused} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c message send -chat $::t::ROOM?join -body one -require_encryption 1
        ::t::settle
        set id [c message messagestore idAt $::t::ROOM?join [dict get [lindex [::t::rows] end] timestamp]]
        set out [lmap s [::t::sent] { llength [xsearch $s encrypted] }]
        set pm $::t::ROOM/romeo
        foreach cmd [list [list send -chat $pm -body words] [list send_file -chat $pm -path /etc/hostname] \
                [list forward -chat $::t::ROOM?join -id $id -to $pm]] {
            lappend out [catch {c message {*}$cmd -require_encryption 1} - o] [dict get $o -errorcode]
        }
        ::t::settle
        lappend out [llength [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $pm} continue
            set s
        }]]
    } -result {1 1 {TACKY_MESSAGE SEND NOT_ENCRYPTED} 1 {TACKY_MESSAGE SEND NOT_ENCRYPTED} 1 {TACKY_MESSAGE SEND NOT_ENCRYPTED} 0}

test omemo-muc-encrypted-or-not-at-all-and-the-room-turns-open {a line of require_encryption waits for the members' keys in a private room which then says it is open, nothing ever encrypted there: it fails `not_encrypted`, a retry too; one without the argument as it did; nothing of either in the clear} \
    {*}$::t::common -body {
        set out {}
        foreach arg {1 0} {
            set ::t::hold 1
            if {$arg} {
                ::t::up
                set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member]
                ::t::join $::t::PRIVATE [list [list romeo $::t::ROMEO/garden member occ-romeo]]
            } else { ::t::reconfigure $::t::PRIVATE {104} }
            c message send -chat $::t::ROOM?join -body words$arg -require_encryption $arg
            ::t::settle
            set row [lindex [::t::rows] end]
            lappend out [dict get $row server_status]
            set ::t::hold 0
            ::t::reconfigure $::t::OPEN {104}
            c message RetryPending "" 1
            ::t::settle
            set row [lindex [::t::rows] end]
            lappend out [dict get $row server_status] [dict get $row fail_reason]
            c message retry -chat $::t::ROOM?join -id [c message messagestore idAt $::t::ROOM?join [dict get $row timestamp]]
            ::t::settle
            set row [lindex [::t::rows] end]
            lappend out [dict get $row server_status] [dict get $row fail_reason] \
                [lmap s [::t::sent] { xsearch $s body -get body }]
        }
        set out
    } -result {pending failed not_encrypted failed not_encrypted {} pending failed encrypt failed encrypt {}}

test omemo-muc-own-encrypted-history-alone-holds-a-room-that-says-otherwise-now {as after a restart or the update: nothing known of the room but a message of ours in its history that went out encrypted, and the room says at the join that it is open: OMEMO is on, the message fails, nothing in the clear} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member]
        ::t::oldEncryptedRow omemo 1
        ::t::join $::t::OPEN [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        ::t::heldTo "after the update"
    } -result {1 room_was_encrypted 0 failed encrypt 1}

test omemo-muc-received-encrypted-history-holds-a-room-last-known-as-private {an encrypted message that came, in the history of a room whose last word of itself was members-only and non-anonymous (kept from before), holds it when it says at the join that it is open; with nothing kept of what the room was, a message that came holds nothing} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member]
        ::t::oldEncryptedRow
        c muc KeepFeatures $::t::ROOM $::t::PRIVATE
        ::t::join $::t::OPEN [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        set kept [::t::heldTo "after the update"]
        # Another room, the same row, nothing kept.
        set ::t::ROOM den@chat.capulet.lit
        try {
            ::t::oldEncryptedRow
            ::t::join $::t::OPEN [list [list romeo $::t::ROMEO/garden member occ-romeo]]
            set s [::t::say "nothing known"]
            set r [list $kept [c omemo is_enabled -jid $::t::ROOM] [llength [xsearch $s encrypted]] [xsearch $s body -get body]]
        } finally {
            set ::t::ROOM lab@chat.capulet.lit
        }
        set r
    } -result {{1 room_was_encrypted 0 failed encrypt 1} 0 0 {nothing known}}

test omemo-muc-a-stranger-s-encrypted-message-in-a-public-room-holds-nothing {a message somebody encrypts to us in a room that is not members-only holds the room to nothing: it goes on in the clear, and nobody there can stop our messages} \
    {*}$::t::common -body {
        ::t::up
        ::t::device $::t::ROMEO 11; ::t::publish $::t::ROMEO v2 {11}
        ::t::join $::t::OPEN [list [list romeo $::t::ROMEO/garden none occ-romeo]]
        ::t::learnJuliet $::t::H($::t::ROMEO,11) v2
        c conn feed [::t::groupchat $::t::H($::t::ROMEO,11) $::t::ROMEO romeo occ-romeo "sealed in public" v2]
        ::t::settle
        set s [::t::say "still in the clear"]
        list [c omemo is_enabled -jid $::t::ROOM] \
            [llength [xsearch $s encrypted]] [xsearch $s body -get body] [c omemo WasEncrypted $::t::ROOM]
    } -result {0 0 {still in the clear} 0}

test omemo-muc-a-row-of-another-encryption-holds-no-room-to-omemo {a gateway's room whose history holds messages under another encryption (a Matrix gateway room's Megolm rows, ours among them) is no room OMEMO was used in: OMEMO is off there and a message goes as the room does} \
    {*}$::t::common -constraints olmBuilt -body {
        set ::t::SERVICE {gateway matrix conference text}
        ::t::oldEncryptedRow matrix 1
        ::t::privateRoom v2
        set s [::t::say "through the gateway"]
        list [c omemo is_enabled -jid $::t::ROOM] [dict get [c omemo chat_state -jid $::t::ROOM] reason] \
            [llength [xsearch $s encrypted]] [xsearch $s body -get body] [c omemo WasEncrypted $::t::ROOM]
    } -result {0 room_not_eligible 0 {through the gateway} 0}

test omemo-muc-room-we-alone-wrote-in-is-held-without-its-echo {a room in which we wrote under OMEMO and nothing confirmed it (the reflection withheld, or the history cleared since) is remembered as encrypted from the moment the line was written: it says it is open, and the next line fails, not in the clear} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        set first [llength [xsearch [::t::say "under the padlock"] encrypted]]
        set kept [[c store] module_get_text [c account_id] omemo_muc encrypted/$::t::ROOM]
        ::t::reconfigure $::t::OPEN {104}
        list $first $kept [::t::heldTo "to an open room"]
    } -result {1 1 {1 room_was_encrypted 0 failed encrypt 1}}

test omemo-muc-switched-on-by-the-user-holds-a-room-that-opens {a room the user switched OMEMO on in, nothing written yet, that says it is open: the switch holds as an encrypted history does, the line fails and is not sent in the clear; switched off, it goes} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        c omemo set_enabled -jid $::t::ROOM -value 1
        ::t::reconfigure $::t::OPEN {104}
        set held [::t::heldTo "to an open room"]
        c omemo set_enabled -jid $::t::ROOM -value 0
        set s [::t::say "my own choice"]
        list $held [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {{1 room_was_encrypted 0 failed encrypt 1} 0 {my own choice}}

test omemo-muc-room-never-encrypted-here-goes-as-it-says {a room in which nothing was ever encrypted here that opens, or whose service is a gateway, is written to in the clear as before} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::reconfigure $::t::OPEN {104}
        set s [::t::say "nothing to protect"]
        list [c omemo is_enabled -jid $::t::ROOM] [dict get [c omemo chat_state -jid $::t::ROOM] reason] \
            [llength [xsearch $s encrypted]] [xsearch $s body -get body]
    } -result {0 room_not_eligible 0 {nothing to protect}}

test omemo-muc-encrypted-room-is-not-made-a-clear-channel {a room we wrote in under OMEMO, its history gone, whose service then says it is a MUX channel made in the clear: kept as encrypted, nothing goes there in the clear} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::say "under the padlock"
        c mux KeepChannel $::t::ROOM [dict create room lab-r@chat.capulet.lit kind text \
            requires [list https://ns.another.im/mux/clear/0]]
        list [c mux IsClearChannel $::t::ROOM] [c mux MustEncrypt $::t::ROOM?join] [c omemo is_enabled -jid $::t::ROOM]
    } -result {0 1 1}

test omemo-muc-encrypted-room-gone-ineligible-sends-nothing-else-in-the-clear {in a room that was encrypted and says it is open now, a reaction, a correction, a shared pin, a WebXDC update and a call's or meeting's message are refused: none is written in the clear} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::mango
        ::t::say "under the padlock"
        set ts [dict get [lindex [::t::rows] end] timestamp]
        set id [row_id_of c $::t::ROOM?join $ts]
        ::t::reconfigure $::t::OPEN {104}
        c conn clear
        set react [catch {::t::react 👍} e]
        set edit [catch {c message edit -chat $::t::ROOM?join -id $id -body "rewritten"} e eo]
        set pin [catch {c chats pin_shared -jid $::t::ROOM?join -id $id} e po]
        set xdc [catch {c webxdc Seal send_update $::t::ROOM?join} e xo]
        set call [catch {c groupcall Seal $::t::ROOM?join} e co]
        ::t::settle
        list [llength [::t::sent]] $react $edit [dict get $eo -errorcode] $pin [lindex [dict get $po -errorcode] 0] \
            $xdc [dict get $xo -errorcode] $call [dict get $co -errorcode]
    } -result {0 1 1 {TACKY_MESSAGE EDIT ENCRYPTION} 1 CHATS 1 {WEBXDC ENCRYPTED} 1 {TACKY GROUPCALL ENCRYPTED}}

foreach ::p $::xmpp::client::omemo::PROFILES {
    test omemo-muc-an-opened-correction-is-not-read-again-from-the-archive-$::p \
        "a member's correction, opened live, its key used and the words of his next session read since: the room's archive copy is no unreadable message, and the correction stands ($::p)" \
        {*}$::t::common -body {
            ::t::privateRoom $::p
            set h $::t::H($::t::ROMEO,11)
            ::t::learnJuliet $h $::p
            set first [::t::groupchat $h $::t::ROMEO romeo occ-romeo "first" $::p]
            c conn feed $first
            set rep [j replace -ns urn:xmpp:message-correct:0 -id [xsearch $first -get @id]]
            set m [expr {$::p eq "v2" ? [::t::groupchatInner $h $::t::ROMEO romeo occ-romeo "changed" [list $rep]]
                : [::t::groupchat $h $::t::ROMEO romeo occ-romeo "changed" $::p "" [list $rep]]}]
            c conn feed $m
            ::t::settle
            foreach n {1 2} {
                ::t::readAs $h [::t::say "turn $n"]
                c conn feed [::t::groupchat $h $::t::ROMEO romeo occ-romeo "answer $n" $::p]
                ::t::settle
            }
            set [c.omemo.signals info vars SignalsLoaded] 0
            dict unset m attrs to
            # A page of the room's archive, as one paged back into is read.
            set rn [j result -ns urn:xmpp:mam:2 -id [xsearch $m stanza-id -get @id] {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [::t::awayStamp]
                    j #as-is $m
                }
            }]
            set got [lindex [c message IngestMamBatch $::t::ROOM?join [dict create messages [list $rn]]] 0 0]
            list [dict get $got verdict] [lindex [::t::bodies] 0] [llength [lmap r [::t::rows] {
                if {[dict get $r unreadable] eq ""} continue; set r }]]
        } -result {drop changed 0}
}
unset ::p

# -- whose word is taken, where no case held it (2026-12-25) --------------------------

test omemo-muc-an-occupant-id-keeps-its-first-jid {a room that pairs an occupant-id with another real JID than before is not believed: the first stays, here and in the store; an id past 128 characters is not kept} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        c.omemo.roomsender LearnOccupant $::t::ROOM occ-x $::t::MERC
        c.omemo.roomsender LearnOccupant $::t::ROOM occ-x $::t::MAL
        set long [string repeat o 129]
        c.omemo.roomsender LearnOccupant $::t::ROOM $long $::t::MAL
        list [c omemo OccupantJid $::t::ROOM occ-x] [c omemo OccupantJid $::t::ROOM $long] \
            [[c store] module_get_text [c account_id] omemo_muc occ/$::t::ROOM/occ-x]
    } -result [list $::t::MERC {} $::t::MERC]

test omemo-muc-our-own-other-device-is-named-by-our-occupant-id {an archived room message under our own occupant-id is ours (another device's), whatever its nick says} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        # Known by the room's word on our own id, not by a pairing kept.
        c omemo ForgetOccupants $::t::ROOM
        set m [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id x1 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet
            j body -body x
        }]
        set none [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id x2 { j body -body x }]
        list [c omemo RoomSender $::t::ROOM $m 1] [c omemo RoomSender $::t::ROOM $none 1] \
            [c omemo RoomSender $::t::ROOM $none 0]
    } -result [list $::t::JBARE {} $::t::ROMEO]

test omemo-muc-an-occupant-id-counts-where-the-room-vouches {in a room that does not say it stamps occupant-ids, one in a message is anybody's word: it names nobody in the archive, and live the presence under the nick is asked alone} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member $::t::MERC admin]
        ::t::join [lsearch -all -inline -not -exact $::t::PRIVATE urn:xmpp:occupant-id:0] \
            [list [list romeo $::t::ROMEO/garden member occ-romeo]]
        c.omemo.roomsender LearnOccupant $::t::ROOM occ-x $::t::MERC
        set m [j message -from $::t::ROOM/romeo -to $::t::JFULL -type groupchat -id x1 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-x
            j body -body x
        }]
        list [c muc TrustsOccupantId $::t::ROOM] [c omemo RoomSender $::t::ROOM $m 1] [c omemo RoomSender $::t::ROOM $m 0]
    } -result [list 0 {} $::t::ROMEO]

test omemo-muc-an-item-beside-a-message-counts-in-a-channel-alone {the real JID in a muc#user item beside an archived message names its sender in a MUX channel, and nobody in any other room, where whoever wrote may have put it there} \
    {*}$::t::common -body {
        set m [j message -from $::t::ROOM/tybalt -to $::t::JFULL -type groupchat -id x1 {
            j x -ns http://jabber.org/protocol/muc#user { j item -jid $::t::MERC/x -affiliation member }
            j body -body x
        }]
        ::t::channelRoom
        set r [list [c omemo RoomSender $::t::ROOM $m 1]]
        mock_rename ::tacky_mux SealedByOmemo SealedByOmemo.real
        mock_proc ::tacky_mux SealedByOmemo {args} { return 0 }
        try {
            lappend r [c omemo RoomSender $::t::ROOM $m 1]
        } finally {
            mock_rename ::tacky_mux SealedByOmemo {}
            mock_rename ::tacky_mux SealedByOmemo.real SealedByOmemo
        }
    } -result [list $::t::MERC {}]

test omemo-muc-a-store-that-cannot-say-holds-the-room {a room whose history cannot be read is taken as encrypted before: it is not written to in the clear} \
    {*}$::t::common -body {
        ::t::up
        set before [c omemo WasEncrypted never@chat.capulet.lit]
        mock_rename ::tacky_messagestore wasEncrypted wasEncrypted.real
        mock_proc ::tacky_messagestore wasEncrypted {args} { error "disk I/O error" }
        try {
            list $before [c omemo WasEncrypted other@chat.capulet.lit]
        } finally {
            mock_rename ::tacky_messagestore wasEncrypted {}
            mock_rename ::tacky_messagestore wasEncrypted.real wasEncrypted
        }
    } -result {0 1}

test omemo-muc-an-archived-private-message-of-nobody-known {an archived private message of an occupant whose real JID the room never gave is the unknown_sender placeholder, never the room's own; one with no usable sid shows nothing} \
    {*}$::t::common -body {
        ::t::privateRoom $::t::P
        set out {}
        foreach sid {4242 x} {
            set n [c omemo decryptForwarded [j message -from $::t::ROOM/tybalt -to $::t::JFULL -type chat -id pm$sid {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid $sid { j key -rid [c omemo device_id] -body AAAA; j iv -body AAAAAAAAAAAAAAAA }
                    j payload -body AAAA
                }
                j body -body fallback
            }]]
            lappend out [xsearch $n body -get body] [dict getdef $n omemo_unreadable ""]
        }
        set out
    } -result [list {[OMEMO] Could not decrypt message: the room did not say who sent it} unknown_sender {} {}]

# -- what a room is, with nobody to ask and with one who fails -----------------------
#
# omemo asks mux what it may not know itself. Without mux in the client its
# answers are those of a client that has no channels, whatever a mux would
# say; from a mux that raises an error each question has its own answer.

# {name script} evaluated with the client without mux (HOW none) or with
# mux's METHOD raising (HOW failed); mux's METHOD says YES otherwise.
proc ::t::muxSays {how method yes script} {
    mock_rename ::tacky_mux $method $method.real
    mock_proc ::tacky_mux $method {args} [expr {$how eq "failed" ? {error "mux broke"} : [list return $yes]}]
    if {$how eq "none"} {
        mock_rename ::tacky_client has has.real
        mock_proc ::tacky_client has {mod} { if {$mod eq "mux"} { return 0 }; $self has.real $mod }
        c ask forget mux
    }
    try {
        catch $script r o
        list $r [lrange [dict getdef $o -errorcode ""] 0 1]
    } finally {
        if {$how eq "none"} {
            mock_rename ::tacky_client has {}
            mock_rename ::tacky_client has.real has
        }
        mock_rename ::tacky_mux $method {}
        mock_rename ::tacky_mux $method.real $method
    }
}

foreach {name method yes script results} {
    seals-as-a-channel       SealedByOmemo  1        { c omemo IsChannel $::t::ROOM }    {{0 {}} {0 {}} {1 {}}}
    vouches-for-a-sender     SealedByOmemo  1        { c omemo KnownChannel $::t::ROOM } {{0 {}} {0 {}} {1 {}}}
    was-made-in-the-clear    IsClearChannel 1        { c omemo IsClear $::t::ROOM }      {{0 {}} {0 {}} {1 {}}}
    has-only-not-been-heard  OnlyUnheard    1        { c omemo OnlyUnheard $::t::ROOM }  {{0 {}} {0 {}} {1 {}}}
    waits-to-say-its-mode    ModePending    1        { c omemo ModePending $::t::ROOM }  {{0 {}} {0 {}} {1 {}}}
    is-sealed-unreadably     Unwritable     1        { c omemo ModeWait $::t::ROOM }     {{{} {}} {{} {}} {{not sent to lab@chat.capulet.lit: it is encrypted in a way this version does not know} {TACKY_OMEMO_TERMINAL ROOM}}}
    waits-for-the-user       LobbyChoice    required { c omemo ModeWait $::t::ROOM }     {{{} {}} {{whether to go on encrypting in lab@chat.capulet.lit is the user's to choose first} TACKY_OMEMO_NOT_READY} {{whether to go on encrypting in lab@chat.capulet.lit is the user's to choose first} TACKY_OMEMO_NOT_READY}}
} {
    foreach how {none failed yes} result $results {
        test omemo-muc-room-question-$name-$how \
            [list whether a room $name, [dict get {none {with no mux in the client} failed {from a mux that raises an error} yes {from one that says so}} $how]] \
            {*}$::t::common -body [string map [list @H@ $how @M@ $method @Y@ $yes @S@ [list $script]] {
                ::t::privateRoom v2
                ::t::muxSays @H@ @M@ @Y@ @S@
            }] -result $result
    }
}

# Whether a room has yet to say its mode is answered by one who fails, for
# every room: {pending chat_state's-reason lines-written} of a line there.
proc ::t::modeBroken {} {
    c ask answer modeUnsaid broken {error "nobody knows"}
    set n [llength [sent]]
    c message send -chat $::t::ROOM?join -body "is it private?"
    settle
    set out [list [c omemo ModePending $::t::ROOM] [dict get [c omemo chat_state -jid $::t::ROOM?join] reason] \
        [expr {[llength [sent]] - $n}]]
    c ask forget broken
    return $out
}

test omemo-muc-an-ordinary-room-hangs-on-nobody-s-word {whether a room has yet to say its mode cannot be told: a line into a room that said on this connection that it is an ordinary one goes, in the clear into an open one, sealed into a private one; into a private one that named something of ours, and into one that has said nothing, it waits} \
    {*}$::t::common -body {
        set open {http://jabber.org/protocol/muc muc_open muc_semianonymous urn:xmpp:sid:0}
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::join $open {}
        set out [list open [::t::modeBroken]]
        ::t::leave
        ::t::join $::t::PRIVATE {}
        lappend out private [::t::modeBroken]
        ::t::leave
        ::t::join [linsert $::t::PRIVATE end https://ns.another.im/unknown/9] {}
        lappend out ours [::t::modeBroken]
        ::t::leave
        lappend out left [::t::modeBroken]
    } -result {open {0 room_not_eligible 1} private {0 default 1} ours {1 mode_pending 0} left {1 mode_pending 0}}

test omemo-muc-an-ordinary-room-is-no-channel-for-want-of-a-word {whether a room is an encrypted channel cannot be told: one that said on this connection that it is an ordinary one keeps its own rule and the user's switch, an open one in the clear, a private one sealed, its switch at hand; one that named something of ours, and one left, is taken for a channel, encrypted and with no switch} \
    {*}$::t::common -body {
        set how {{} {
            list [c omemo IsChannel $::t::ROOM] [c omemo is_enabled -jid $::t::ROOM?join] \
                [catch {c omemo set_enabled -jid $::t::ROOM?join -value 0}]
        }}
        set clear {{} { set s [::t::say "hello"]; expr {$s eq "" ? "waits" : [llength [xsearch $s encrypted]] ? "sealed" : "clear"} }}
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        c ask answer sealsAsChannel broken {error "nobody knows"}
        ::t::join {http://jabber.org/protocol/muc muc_open muc_semianonymous urn:xmpp:sid:0} {}
        set out [list open [apply $clear] [apply $how]]
        ::t::leave
        c setting set -key omemo.enabled.$::t::ROOM -value ""
        ::t::join $::t::PRIVATE {}
        lappend out private [apply $clear] [apply $how]
        c setting set -key omemo.enabled.$::t::ROOM -value ""
        ::t::leave
        lappend out left [apply $how]
        ::t::join [linsert $::t::PRIVATE end https://ns.another.im/unknown/9] {}
        lappend out ours [apply $how]
    } -result {open clear {0 0 0} private sealed {0 1 0} left {1 1 1} ours {1 1 1}}

test omemo-muc-a-channel-waits-while-nobody-can-say-its-mode {the same for a channel that said it is one: its line waits, and goes sealed once it can be told} \
    {*}$::t::common -body {
        ::t::channelRoom
        set out [::t::modeBroken]
        set s [::t::say "after"]
        list $out [llength [xsearch $s encrypted]]
    } -result {{1 mode_pending 0} 1}

test omemo-muc-a-choice-nobody-can-name-is-waited-for {whether to go on encrypting a lobby is answered by a word that is none of the three: a line there waits, as when the choice is required; with `ask` it goes on} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        list [::t::muxSays yes LobbyChoice perhaps { c omemo ModeWait $::t::ROOM }] \
            [::t::muxSays yes LobbyChoice ask { c omemo ModeWait $::t::ROOM }]
    } -result {{{whether to go on encrypting in lab@chat.capulet.lit is the user's to choose first} TACKY_OMEMO_NOT_READY} {{} {}}}

# -- the status made anew only when something behind it changed --------------------

# What the host was last told of the room against what is so now, after a send:
# {status-as-now versions-as-now told?}, told whether the send told a status.
proc ::t::toldIsSo {} {
    variable ROOM
    upvar #0 [info object namespace ::c.omemo.roomplan]::Rooms Rooms
    upvar #0 [info object namespace ::c.omemo.host]::ProfilesOf ProfilesOf
    set n [llength [events <RoomStatus>]]
    say "line [incr ::t::seq]"
    set told [expr {[llength [events <RoomStatus>]] > $n}]
    set had [c omemo ChatProfiles $ROOM?join]
    set ProfilesOf {}
    list [expr {[dict get $Rooms $ROOM shown] eq [c omemo RoomStatus $ROOM]}] \
        [expr {$had eq [c omemo ChatProfiles $ROOM?join]}] $told
}

test omemo-muc-a-send-tells-the-status-when-and-only-when-it-changed {a send to a room makes its status anew only when something behind it changed, and then always: after each change made with nothing told -- a device's trust, a key, a list, a member, the blind trust setting, the chat's mode -- the next send leaves the host with what is so, and one with no change tells nothing} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::say first; ::t::say second
        set R $::t::ROMEO
        set out [list none [::t::toldIsSo]]
        foreach {name script} {
            trust    { c omemo PutRow $R 11 [dict replace [c omemo Row $R 11] trust untrusted] }
            verified { c omemo PutRow $R 12 [dict replace [c omemo Row $R 12] trust trusted] }
            back     { c omemo PutRow $R 11 [dict replace [c omemo Row $R 11] trust undecided] }
            list     { mock_rename ::tacky_omemo EmitTrustList EmitTrustList.real
                       mock_proc ::tacky_omemo EmitTrustList {args} {}
                       c omemo ApplyDevicelist $::t::MERC v2 {}; c omemo ApplyDevicelist $::t::MERC v2 {21}
                       c omemo ApplyDevicelist $R v2 {12}
                       mock_rename ::tacky_omemo EmitTrustList {}
                       mock_rename ::tacky_omemo EmitTrustList.real EmitTrustList }
            listback { c omemo ApplyDevicelist $R v2 {11 12} }
            nokey    { c omemo PutRow $R 11 "" }
            blind    { c setting set -key omemo.blind_trust -value 0 }
            blindon  { c setting set -key omemo.blind_trust -value 1 }
            mode     { c setting set -key omemo.mode.$::t::ROOM -value modern }
            member   { c muc SetMember $::t::ROOM $::t::MERC none }
            again    { }
        } {
            eval $script
            lappend out $name [::t::toldIsSo]
        }
        set out
    } -result {none {1 1 0} trust {1 1 1} verified {1 1 1} back {1 1 1} list {1 1 1} listback {1 1 1} nokey {1 1 1} blind {1 1 1} blindon {1 1 1} mode {1 1 0} member {1 1 1} again {1 1 0}}

test omemo-muc-each-writer-counts-its-change {whatever a room's status or a chat's versions are made of is counted when it changes: a row, a list, a bundle taken or that could not be had, a session made and gone, a device forgotten, the connection's end; a key wrapped and a session read back are not} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::say first
        upvar #0 [info object namespace ::c.omemo.telling]::Facts Facts
        set R $::t::ROMEO
        set out {}
        foreach {name script} {
            wrap     { c.omemo.sealer Wrap [list [list $R 11 v2 [c omemo Session $R 11 v2]]] v2 [string repeat k 48] }
            row      { c omemo PutRow $R 11 [c omemo Row $R 11] }
            list     { c omemo ApplyDevicelist $R v2 {11 12} }
            bundle   { c.omemo.bundling SetBundle $R 11 [$::t::H($R,11) bundle v2] }
            timeout  { c.omemo.bundling OnBundleFetchTimeout $R 77 v2 }
            gone     { c omemo SetSession $R 11 "" v2 }
            made     { c omemo StartSession $R 11 [$::t::H($R,11) bundle v2] }
            forgot   { c omemo ForgetDevice $R 12 v2 }
            load     { c omemo LoadDevices }
            end      { c omemo OnDisconnect }
        } {
            set before $Facts
            eval $script
            lappend out $name [expr {$Facts != $before}]
        }
        set out
    } -result {wrap 0 row 1 list 1 bundle 1 timeout 1 gone 1 made 1 forgot 1 load 1 end 1}

# -- the trust list told once a batch -------------------------------------------------

# The rows with a key in the last <TrustList> told of $jid, and how many were told.
proc ::t::lastTold {jid} {
    set told {}
    foreach e [events <TrustList>] { if {[dict get $e -jid] eq $jid} { lappend told [dict get $e -trustList] } }
    list [llength [lmap r [lindex $told end] { if {[dict get $r fingerprint] eq ""} continue; set r }]] [llength $told]
}

test omemo-muc-the-last-telling-after-a-join-has-everybody-s-keys {while the lists and bundles of a room of thirty come in, its trust list is told now and then, not at every one, and the last telling, with the status, has every member's keys} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        set occ {}
        for {set i 0} {$i < 30} {incr i} {
            set j m$i@verona.lit
            ::t::device $j 11; ::t::device $j 12
            ::t::publish $j v2 {11 12}
            lappend ::t::MEMBERS $j member
            lappend occ [list n$i $j/x member occ-$i]
        }
        set ::xmpp::client::omemo::TRUST_TELL_MS 60000
        try {
            ::t::join $::t::PRIVATE $occ
            ::t::settle; ::t::settle
        } finally { set ::xmpp::client::omemo::TRUST_TELL_MS 250 }
        lassign [::t::lastTold $::t::ROOM] keys told
        set st [dict get [lindex [::t::events <RoomStatus>] end] -status]
        list $keys [expr {$told <= 6}] [llength [dict get $st members]] \
            [tcl::mathop::+ {*}[lmap m [dict get $st members] { dict get $m keys }]] \
            [lsort -unique [lmap i {0 7 29} { ::t::lastTold m$i@verona.lit }]]
    } -match glob -result {60 1 30 60 {{2 *}}}

test omemo-muc-what-is-held-is-told-after-the-bound {a list held because more is on its way is told after TRUST_TELL_MS though that never comes; and with the connection's end if that is sooner} \
    {*}$::t::common -body {
        ::t::up
        set j many@verona.lit
        foreach d {1 2 3 4} { ::t::device $j $d }
        ::t::publish $j v2 {1 2 3 4}
        set node [::xmpp::client::omemo::bundlesNode v2]
        # Two bundles answered at once, the others never.
        set ::xmpp::client::omemo::TRUST_TELL_MS 200
        try {
            c omemo FetchBundle $j 3 v2
            c.omemo.bundling TakeBundle $j 1 v2 [::xmpp::client::omemo::bundleToNode [$::t::H($j,1) bundle v2]]
            update idletasks; update
            set first [::t::lastTold $j]
            c.omemo.bundling TakeBundle $j 2 v2 [::xmpp::client::omemo::bundleToNode [$::t::H($j,2) bundle v2]]
            update
            set held [::t::lastTold $j]
            after 300 {set ::t::tick 1}; vwait ::t::tick
            set after [::t::lastTold $j]
            c.omemo.bundling TakeBundle $j 4 v2 [::xmpp::client::omemo::bundleToNode [$::t::H($j,4) bundle v2]]
            update
            set again [::t::lastTold $j]
            c omemo OnDisconnect
            list $first $held $after $again [::t::lastTold $j]
        } finally { set ::xmpp::client::omemo::TRUST_TELL_MS 250 }
    } -result {{1 1} {1 1} {2 2} {2 2} {3 3}}

test omemo-muc-a-change-of-members-is-told-at-once {who a room's members are is told in the turn it changed, though their lists are still on their way and the room was told just before; nothing more is told when they do not come} \
    {*}$::t::common -body {
        ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::join $::t::PRIVATE {}
        # From here on nobody answers.
        set told {{} { list [llength [::t::events <RoomStatus>]] [llength [lsearch -all -index 1 $::_emitted <PeopleChanged>]] }}
        set out {}
        foreach who {ann bob} {
            set before [apply $told]
            c conn feed [::t::presence $who $who@verona.lit/x member occ-$who]
            update
            set now [apply $told]
            lappend out [expr {[lindex $now 0] - [lindex $before 0]}] [expr {[lindex $now 1] - [lindex $before 1]}] \
                [expr {"$who@verona.lit" in [::t::memberJids]}]
        }
        set before [apply $told]
        after 400 {set ::t::tick 1}; vwait ::t::tick
        lappend out [expr {[apply $told] eq $before}]
    } -result {1 1 1 1 1 1 1}

test omemo-muc-a-room-s-rows-are-its-members-own {trust_list of a room is its members' trust_lists one after the other} \
    {*}$::t::common -body {
        ::t::privateRoom v2
        ::t::say first
        set each {}
        foreach m [lsort [list $::t::ROMEO $::t::MERC]] { lappend each {*}[c omemo trust_list -jid $m] }
        list [llength $each] [expr {[c omemo trust_list -jid $::t::ROOM] eq $each}] \
            [expr {[c omemo trust_list -jid $::t::ROOM?join] eq $each}]
    } -result {3 1 1}

# -- A sender who is not in the room (MUC/Sub, since 1.5.0-rc3) ---------------
#
# A subscriber writes without a join: no presence ever told his address. The
# room's list of its subscribers does, asked once such a message came.

# Juliet in a private room of a service with MUC/Sub; mercutio, a member, has
# never been in it. OCC 1: it stamps occupant ids. Mercutio's device.
proc ::t::subscriberWrites {p occ} {
    variable ROMEO; variable MERC; variable PRIVATE; variable JBARE
    up
    device $ROMEO 11; set h [device $MERC 21]
    publish $ROMEO $p {11}; publish $MERC $p {21}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member $MERC member]
    set f [concat $PRIVATE urn:xmpp:mucsub:0]
    if {!$occ} { set f [lsearch -all -inline -not -exact $f urn:xmpp:occupant-id:0] }
    join $f [list [list romeo $ROMEO/garden member [if {$occ} {string cat occ-romeo}]]]
    subscribersAre {}
    learnJuliet $h $p
    return $h
}

# The room's answer to each question for its subscribers not answered yet:
# {nick jid ...}, or `refused`. How many there were.
proc ::t::subscribersAre {subs} {
    variable ROOM; variable answered
    set n 0
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st subscriptions -ns urn:xmpp:mucsub:0] eq ""} continue
        set id [xsearch $st -get @id]
        if {[info exists answered($id)]} continue
        set answered($id) 1
        incr n
        if {$subs eq "refused"} {
            c conn feed [j iq -type error -from $ROOM -id $id {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            continue
        }
        c conn feed [j iq -type result -from $ROOM -id $id {
            j subscriptions -ns urn:xmpp:mucsub:0 {
                foreach {nick jid} $subs { j subscription -nick $nick -jid $jid }
            }
        }]
    }
    settle
    return $n
}

set ::t::frozen $::t::common
dict append ::t::frozen -setup "\ntacky::clock freeze"

foreach ::p $::xmpp::client::omemo::PROFILES {
    foreach ::occ {0 1} {
        test omemo-muc-a-subscriber-s-message-is-read-once-the-room-named-him-$::p-$::occ \
            "a private room's line ($::p, occupant ids $::occ) from a member who is subscribed and never was in it waits while the room is asked for its subscribers, and is read; the next one within the minute at once" \
            {*}$::t::frozen -body [string map [list %P $::p %O $::occ] {
                set h [::t::subscriberWrites %P %O]
                set occ [if {%O} {string cat occ-merc}]
                c conn feed [::t::groupchat $h $::t::MERC merc $occ "from outside" %P]
                ::t::settle
                set out [list [lindex [::t::states] end 1] [::t::subscribersAre [list merc $::t::MERC romeo $::t::ROMEO]] [::t::bodies]]
                c conn feed [::t::groupchat $h $::t::MERC merc $occ "and again" %P]
                ::t::settle
                lappend out [::t::bodies] [::t::subscribersAre {}]
            }] -result {sealed 1 {{from outside}} {{from outside} {and again}} 0}
    }
}

foreach {::how ::subs} {
    refused refused
    names-nobody {}
    names-two {merc mercutio@verona.lit merc mallory@evil.lit}
    names-another {merc mallory@evil.lit}
} {
    test omemo-muc-a-subscriber-s-message-stays-unread-when-the-room-$::how \
        "the same, the room's answer no use ($::how): nothing is read under a guess, no text and no key of anybody's kept, and the message does not wait on" \
        {*}$::t::frozen -body [string map [list %S $::subs] {
            set h [::t::subscriberWrites $::t::P 0]
            c conn feed [::t::groupchat $h $::t::MERC merc "" "from outside" $::t::P]
            ::t::settle
            ::t::subscribersAre {%S}
            tacky::clock advance 20000
            ::t::settle
            list [string match "*from outside*" [::t::bodies]] [dict size [c message KeyWaitTable]] \
                [llength [lsearch -all -inline [c omemo trust_list -jid mallory@evil.lit] *21*]]
        }] -result {0 0 0}
}

# A line $body of mercutio's, never in the room, as juliet's own MUC/Sub
# subscription brings it.
proc ::t::fromOutside {h body} {
    variable ROOM
    set m [groupchat $h $::t::MERC merc "" $body $::t::P]
    c conn feed [j message -from $ROOM {
        j event -ns http://jabber.org/protocol/pubsub#event { j items -node urn:xmpp:mucsub:nodes:messages { j item -id 1 { j #as-is $m } } }
    }]
    settle
}

# Juliet follows the private room without ever being in it, and reads
# mercutio's first line: its members and its subscribers were asked. His device.
proc ::t::followsAndReads {} {
    variable ROOM; variable MERC; variable JBARE; variable P; variable PRIVATE
    up
    set h [device $MERC 21]
    publish $MERC $P {21}
    set ::t::MEMBERS [list $JBARE owner $MERC member]
    c mucsub subscribe -jid $ROOM -nick juliet
    foreach st [c conn get_written] {
        if {[xsearch $st subscribe -ns urn:xmpp:mucsub:0] eq ""} continue
        c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] { j #as-is [xsearch $st subscribe -ns urn:xmpp:mucsub:0 -get node] }]
    }
    settle
    learnJuliet $h $P
    fromOutside $h "from outside"
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $ROOM
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f [concat $PRIVATE urn:xmpp:mucsub:0] { j feature -var $f }
            }
        }]
    }
    settle
    subscribersAre [list merc $MERC juliet $JBARE]
    settle
    return $h
}

test omemo-muc-a-subscriber-s-message-read-by-a-subscriber {neither of them ever in the room: juliet follows it, mercutio writes there; its members and its subscribers are asked, and she reads it} \
    {*}$::t::frozen -body {
        ::t::followsAndReads
        ::t::bodies
    } -result {{from outside}}

test omemo-muc-a-subscriber-s-message-whose-opener-failed-is-opened-later \
    {the same room, the opener of his next line raising: its row is kept with no name of its sender, whom no occupant list knows; read again once the opener works, he is found by the room's list as ever and it opens in place} \
    {*}$::t::frozen -body {
        set h [::t::followsAndReads]
        mock_rename ::tacky_omemo_read DoDecrypt DoDecrypt.real
        mock_proc ::tacky_omemo_read DoDecrypt {args} { error "a fault of ours" }
        try { ::t::fromOutside $h "and again" } finally { ::t::openerWorks }
        set out [list [lindex [::t::states] end] [lmap w [dict values [c message KeyWaitTable]] { dict get $w jid }]]
        c message ReadKeyWaits
        ::t::settle
        ::tacky_messagestore TakeFaults
        lappend out [::t::states] [dict size [c message KeyWaitTable]]
    } -result [list [list $::t::UNOPENED sealed] {{}} {{{from outside} {}} {{and again} {}}} 0]

# What the room's archive holds: the line $m, given to juliet's walk.
proc ::t::fromArchive {m} {
    dict unset m attrs to
    mamPageIds [list [xsearch $m stanza-id -get @id] $m] [awayStamp]
    settle
}

proc ::t::itemOf {jid} { j x -ns http://jabber.org/protocol/muc#user { j item -jid $jid } }

# An item beside an archived line names its sender only where the room's list, or a presence, has the same for the nick.
foreach {::how ::occ ::nick ::items ::subs ::want} {
    agrees               occ-merc  merc {MERC}      {merc MERC}  {{{while away}} 0}
    agrees-without-ids   {}        merc {MERC}      {merc MERC}  {{{while away}} 0}
    names-another        occ-merc  merc {MERC}      {merc ROMEO} {run:1 1}
    has-a-nick-of-nobody occ-merc  merc {MERC}      {jule JBARE} {run:1 1}
    has-another-s-id     occ-romeo merc {MERC}      {merc MERC}  {{{[OMEMO] Message from a device the sender does not list}} 0}
    names-one-with-another-id occ-new merc {ROMEO}  {merc ROMEO} {run:1 1}
    has-an-occupant-s-nick {}      romeo {MERC}     {merc MERC}  {run:1 1}
    is-one-of-two        occ-merc  merc {MERC MERC} {merc MERC}  {run:1 1}
    is-not-there         occ-merc  merc {}          {merc MERC}  {run:1 1}
} {
    test omemo-muc-a-subscriber-s-message-in-the-room-s-archive-whose-item-$::how \
        "the archive's copy of a subscriber's line: read where its one item and the room's own word for the nick (occupant-id '$::occ') name the same person" \
        {*}$::t::frozen -body [string map [list %O [list $::occ] %W [expr {$::occ ne ""}] %N $::nick %I [list $::items] %S [list $::subs]] {
            set h [::t::subscriberWrites $::t::P %W]
            ::t::fromArchive [::t::groupchat $h $::t::MERC %N %O "while away" $::t::P "" \
                [lmap v %I { ::t::itemOf [set ::t::$v]/phone }]]
            ::t::subscribersAre [dict map {nick v} %S { set ::t::$v }]
            ::t::roomState
        }] -result $::want
}

test omemo-muc-a-subscriber-s-message-in-the-room-s-archive-of-a-room-that-keeps-its-list \
    {the room refuses its list: the archived line that waited for it is counted, as one whose sender nobody named} \
    {*}$::t::frozen -body {
        set h [::t::subscriberWrites $::t::P 1]
        ::t::fromArchive [::t::groupchat $h $::t::MERC merc occ-merc "while away" $::t::P "" [list [::t::itemOf $::t::MERC]]]
        list [lindex [::t::states] end 1] [::t::subscribersAre refused] [::t::roomState] [dict size [c message KeyWaitTable]]
    } -result {sealed 1 {run:1 1} 0}

test omemo-muc-a-subscriber-s-message-in-the-room-s-archive-with-the-list-at-hand \
    {the room's list is known already: the archived line whose item agrees is read at once, one under a new occupant-id of romeo, who has another, is nobody's; nothing is asked} \
    {*}$::t::frozen -body {
        set h [::t::subscriberWrites $::t::P 1]
        c muc NoteSubscribers $::t::ROOM [list [dict create nick merc jid $::t::MERC] [dict create nick rom jid $::t::ROMEO]]
        ::t::fromArchive [::t::groupchat $h $::t::MERC merc occ-merc "while away" $::t::P "" [list [::t::itemOf $::t::MERC]]]
        set out [list [::t::roomState]]
        set m [::t::groupchat $h $::t::MERC rom occ-new "not his" $::t::P "" [list [::t::itemOf $::t::ROMEO]]]
        lappend out [c omemo RoomSender $::t::ROOM $m 1] [::t::subscribersAre {}]
    } -result {{{{while away}} 0} {} 0}

test omemo-muc-a-subscriber-s-message-in-the-room-s-archive-not-for-this-device \
    {an archived line with no key for this device waits for nobody's name, and the room is not asked} \
    {*}$::t::frozen -body {
        set h [::t::subscriberWrites $::t::P 1]
        set m [::t::groupchat $h $::t::MERC merc occ-merc "while away" $::t::P "" [list [::t::itemOf $::t::MERC]]]
        set dev [c omemo device_id]
        ::t::fromArchive [string map [list "rid $dev" "rid 4711"] $m]
        list [::t::subscribersAre {}] [::t::roomState]
    } -result {0 {run:1 1}}

# A line of mercutio's to juliet alone, whose envelope names no one it is for.
proc ::t::toJulietAlone {h text} {
    variable JBARE; variable JFULL; variable MERC
    set pt [::tacky::core::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j body -ns jabber:client -body $text }
        j rpad -body abc
        j from -jid $MERC
    }]]
    set r [$h encrypt v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    j message -from $MERC/phone -to $JFULL -type chat -id toher {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j body -body sealed
    }
}

# $m with the last byte of its payload another.
proc ::t::payloadAltered {m} {
    dict set m children [lmap c [dict get $m children] {
        if {[dict get $c tag] eq "encrypted"} {
            dict set c children [lmap k [dict get $c children] {
                if {[dict get $k tag] eq "payload"} {
                    set b [binary decode base64 [dict get $k body]]
                    binary scan [string index $b end] cu n
                    dict set k body [binary encode base64 [string range $b 0 end-1][binary format c [expr {$n ^ 1}]]]
                }
                set k
            }]
        }
        set c
    }]
    return $m
}

# A line not said now is named by the room alone, and an OMEMO 2 line is read
# in the room it was written for: the first room's line, met in another.
proc ::t::notOfNow {p how} {
    variable ROOM; variable MERC; variable MAL; variable ROMEO; variable JBARE; variable PRIVATE; variable MEMBERS
    set h [subscriberWrites $p 1]
    c conn feed [presence merc $MERC member occ-merc]
    settle
    set first [groupchat $h $MERC merc occ-merc "for the first room" $p]
    if {$how eq "no-to"} { set first [toJulietAlone $h "for the first room"] }
    set was $ROOM
    set ROOM other@chat.capulet.lit
    try {
        set MEMBERS [list $JBARE owner $ROMEO member $MERC member $MAL member]
        set ids [expr {$how in {archive history present}}]
        set f [concat $PRIVATE urn:xmpp:mucsub:0]
        if {!$ids} { set f [lsearch -all -inline -not -exact $f urn:xmpp:occupant-id:0] }
        join $f {}
        subscribersAre {}
        set m $first
        dict set m attrs type groupchat
        dict set m attrs from $ROOM/[if {$how eq "archive"} {string cat mal} else {string cat merc}]
        dict set m children [lmap c [dict get $m children] {
            switch [dict get $c tag] {
                occupant-id { if {!$ids} continue; j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-mal }
                stanza-id { j stanza-id -ns urn:xmpp:sid:0 -id again -by $ROOM }
                default { set c }
            }
        }]
        if {$how eq "no-to"} { dict lappend m children [j stanza-id -ns urn:xmpp:sid:0 -id again -by $ROOM] }
        if {$how eq "altered"} { set m [payloadAltered $m] }
        if {$how eq "archive"} {
            dict lappend m children [itemOf $MERC]
            fromArchive $m
            subscribersAre [list mal $MAL merc $MERC]
        } else {
            # Written before mercutio had the nick.
            dict lappend m children [j delay -ns urn:xmpp:delay -from $ROOM -stamp [awayStamp]]
            if {$how ni {history history-no-ids}} { c conn feed [presence merc $MERC member occ-merc] }
            # Past the key exchanges one may have read (KEX_BUDGET).
            for {set i 0} {$i < ($how eq "often" ? 12 : 1)} {incr i} {
                c conn feed [string map [list "id again" "id again$i"] $m]
                settle
            }
            subscribersAre [list merc $MERC]
        }
        set there [lindex [states] end]
    } finally { set ROOM $was }
    c conn feed $first
    settle
    if {$how eq "no-to"} {
        return [list [expr {[lindex $there 0] eq "for the first room" ? "opened" : "sealed"}] \
            [lmap r [c message messagestore rows $MERC] { if {[dict get $r notice] ne ""} continue; dict get $r body }]]
    }
    list [expr {[lindex $there 0] eq "for the first room" ? "opened" : "sealed"}] [bodies]
}

foreach ::p $::xmpp::client::omemo::PROFILES {
    foreach ::how {archive history history-no-ids present} {
        test omemo-muc-a-line-not-of-now-is-named-by-the-room-alone-$::how-$::p \
            "a line ($::p) from the archive or the history of a room ($::how) whose nick is another's now: nobody's, and his own line elsewhere is read" \
            {*}$::t::frozen -body [string map [list %P $::p %H $::how] { ::t::notOfNow %P %H }] \
            -result {sealed {{for the first room}}}
    }
}

foreach ::how {present-no-ids altered no-to often} {
    test omemo-muc-a-line-of-another-place-moves-nothing-$::how \
        "an OMEMO 2 line that came in a room it was not written for ($::how) is not shown there, and is read where it was" \
        {*}$::t::frozen -body [string map [list %H $::how] { ::t::notOfNow v2 %H }] \
        -result {sealed {{for the first room}}}
}
