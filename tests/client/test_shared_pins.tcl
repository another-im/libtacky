# Tests for shared pins, "pin for everyone" (https://ns.another.im/pin/0, chats.tcl,
# docs/protocol/pin-0.md; the user, 2026-11-08): the marker sent bodiless
# (since 1.3.0) in the clear and under OMEMO (inside the OMEMO 2 envelope,
# its clear copy beside where a 0.3 device is reached too, in the clear
# where no OMEMO 2 device is), a clear marker never counting for a
# message read under OMEMO 2 (issue #91), 1.2.x's form with its
# fallback body still read, who may pin (a 1:1 peer with a mutual subscription, our own
# devices, a room's moderator live, an admin or owner now from history),
# unpin by the other party, the newest marker deciding, a marker seen twice
# changing nothing, a target not stored here, and the fallback body never a
# row.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_PIN https://ns.another.im/pin/0
set ROOM room@muc.example.com
set RCHAT room@muc.example.com?join

set sp_env [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
    $::_client roster StoreItem [j item -jid bob@example.com -subscription from]
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client omemo set_enabled -jid room@muc.example.com -value 0
    $::_client conn clear
    set ::spEvents {}
    tacky listen -tag sp chats <SharedPins> {apply {{ev} {
        lappend ::spEvents [list [dict get $ev -jid] [lmap p [dict get $ev -pins] { dict get $p id }]]
    }}}
}]

proc sp_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc sp_written {} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }
}
proc sp_pins {chat} {
    lmap p [tacky chats shared_pins -acc $::acc -jid $chat] {
        list [dict get $p id] [dict get $p by] [dict get $p own]
    }
}
# A stored message of alice's in her chat, origin-id $oid; its stamp.
proc sp_store {chat oid {ts 1000000} {sid ""}} {
    $::_client message messagestore store [list [dict create timestamp $ts \
        chat_jid $chat from_jid alice@example.com body "hello $oid" \
        origin_id $oid server_id $sid own_id ""]]
    return $ts
}
# A live marker from $from (type chat), naming $target: bodiless as 1.3.0
# sends it, or with $old as 1.2.3 to 1.2.x did (the fallback body
# "pinned a message" marked by XEP-0428).
proc sp_marker {from target action {id ""} {type chat} {old 0}} {
    if {$id eq ""} { set id m[incr ::spSeq] }
    $::_client conn feed [j message -type $type -id $id -from $from -to user@test.example.com/res {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j pin -ns $::NS_PIN -id $target -action $action
        if {$old} {
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_PIN { j body }
            j body -body "pinned a message"
        }
        j store -ns urn:xmpp:hints
    }]
    update
}
# A carbon of a marker our other device sent to $to.
proc sp_sent_carbon {to target action id} {
    $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id $id -from user@test.example.com/pc -to $to {
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                    j pin -ns $::NS_PIN -id $target -action $action
                    j body -body "pinned a message"
                }
            }
        }
    }]
    update
}

# --- 1:1 -------------------------------------------------------------------

test sharedpin-send-in-the-clear \
    {pin_shared to a mutual contact sends a chat message with <pin id=origin-id action=pin/> and <store/>, no body and no fallback (since 1.3.0: nothing for a client that does not read the namespace to show), and answers the pin as ours} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        set pins [tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]]
        set m [lindex [sp_written] end]
        list [xsearch $m -get @to] [xsearch $m -get @type] \
            [xsearch $m pin -ns $NS_PIN -get @id] [xsearch $m pin -ns $NS_PIN -get @action] \
            [llength [xsearch $m fallback -ns urn:xmpp:fallback:0]] [llength [xsearch $m body]] \
            [llength [xsearch $m store -ns urn:xmpp:hints]] \
            [expr {[xsearch $m origin-id -ns urn:xmpp:sid:0 -get @id] eq [xsearch $m -get @id]}] \
            [lmap p $pins { list [dict get $p id] [dict get $p by] [dict get $p own] [dict get $p timestamp] }] \
            $::spEvents [llength [sp_rows alice@example.com]]
    } -result {alice@example.com chat o1 pin 0 0 1 1 {{o1 user@test.example.com 1 1000000}} {{alice@example.com o1}} 1}

test sharedpin-send-refused-without-mutual-subscription \
    {pin_shared to a contact whose subscription is not both is refused and sends nothing} \
    {*}$sp_env -body {
        $::_client message messagestore store [list [dict create timestamp 2000000 \
            chat_jid bob@example.com from_jid bob@example.com body "hi" origin_id b1 server_id "" own_id ""]]
        set code [catch {tacky chats pin_shared -acc $acc -jid bob@example.com \
            -id [$::_client message messagestore idAt bob@example.com 2000000]} err]
        list $code [string match "not allowed:*mutual*" $err] [llength [sp_written]] [sp_pins bob@example.com]
    } -result {1 1 0 {}}

test sharedpin-send-unknown-message \
    {pin_shared naming no stored message is an error} \
    {*}$sp_env -body {
        list [catch {tacky chats pin_shared -acc $acc -jid alice@example.com -id nope} err] \
            [string match "no message*" $err] [llength [sp_written]]
    } -result {1 1 0}

test sharedpin-mutual-peer-accepted-fallback-not-a-row \
    {a mutual contact's marker in 1.2.x's form pins the message, by their bare JID, and its fallback body is no row} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        sp_marker alice@example.com/phone o1 pin "" chat 1
        list [sp_pins alice@example.com] [llength [sp_rows alice@example.com]] $::spEvents
    } -result {{{o1 alice@example.com 0}} 1 {{alice@example.com o1}}}

test sharedpin-mutual-peer-bodiless-accepted \
    {a mutual contact's bodiless marker (1.3.0's form) pins the message live, and its archive copy read later changes nothing and is no row} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        sp_marker alice@example.com/phone o1 pin b1
        set node [j message -type chat -id b1 -from alice@example.com/phone -to $acc {
            j origin-id -ns urn:xmpp:sid:0 -id b1
            j pin -ns $NS_PIN -id o1 -action pin
            j store -ns urn:xmpp:hints
        }]
        dict set node archived 1
        set r [$::_client message ParsePatch alice@example.com $node 7000000 [list "" "" b1]]
        $::_client message ApplyPatchVerdict alice@example.com $r 1
        list [dict get $r verdict] [sp_pins alice@example.com] [llength [sp_rows alice@example.com]] $::spEvents
    } -result {sharedpin {{o1 alice@example.com 0}} 1 {{alice@example.com o1}}}

test sharedpin-non-mutual-peer-dropped \
    {a marker from a contact without a mutual subscription is dropped: no pin, no row, no event} \
    {*}$sp_env -body {
        sp_marker bob@example.com/phone x1 pin
        list [sp_pins bob@example.com] [llength [sp_rows bob@example.com]] $::spEvents
    } -result {{} 0 {}}

test sharedpin-own-device-carbon-counts \
    {a marker our other device sent (a carbon) counts as ours, even to a contact without a mutual subscription} \
    {*}$sp_env -body {
        sp_sent_carbon bob@example.com x1 pin c1
        list [sp_pins bob@example.com] [llength [sp_rows bob@example.com]]
    } -result {{{x1 user@test.example.com 1}} 0}

test sharedpin-unpin-by-the-other-party \
    {our pin is unpinned by the contact's marker; the message stays} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]
        sp_marker alice@example.com/phone o1 unpin
        list [sp_pins alice@example.com] $::spEvents [llength [sp_rows alice@example.com]]
    } -result {{} {{alice@example.com o1} {alice@example.com {}}} 1}

test sharedpin-unpin-shared-sends-unpin \
    {unpin_shared sends action=unpin for a pin the contact set} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        sp_marker alice@example.com/phone o1 pin
        set left [tacky chats unpin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]]
        list $left [xsearch [lindex [sp_written] end] pin -ns $NS_PIN -get @action]
    } -result {{} unpin}

test sharedpin-dedup-and-newest-wins \
    {a marker seen again (its archive copy) changes nothing, and an older pin read after a newer unpin does not bring it back} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        set pin [j message -type chat -id p1 -from alice@example.com/phone -to $acc {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j pin -ns $NS_PIN -id o1 -action pin
            j body -body "pinned a message"
        }]
        set unpin [j message -type chat -id u1 -from alice@example.com/phone -to $acc {
            j origin-id -ns urn:xmpp:sid:0 -id u1
            j pin -ns $NS_PIN -id o1 -action unpin
            j body -body "unpinned a message"
        }]
        foreach {node ts} [list $pin 5000000 $pin 5000001 $unpin 6000000 $pin 5000000] {
            dict set node archived 1
            set r [$::_client message ParsePatch alice@example.com $node $ts \
                [list "" "" [xsearch $node -get @id]]]
            $::_client message ApplyPatchVerdict alice@example.com $r 1
        }
        list [sp_pins alice@example.com] $::spEvents
    } -result {{} {{alice@example.com o1} {alice@example.com {}}}}

test sharedpin-unknown-target-kept-by-id \
    {a marker naming a message not stored here is kept by its id, timestamp 0, and resolves once it is} \
    {*}$sp_env -body {
        sp_marker alice@example.com/phone later pin
        set a [lmap p [tacky chats shared_pins -acc $acc -jid alice@example.com] { list [dict get $p id] [dict get $p timestamp] }]
        sp_store alice@example.com later 3000000
        set b [lmap p [tacky chats shared_pins -acc $acc -jid alice@example.com] { list [dict get $p id] [dict get $p timestamp] }]
        list $a $b
    } -result {{{later 0}} {{later 3000000}}}

test sharedpin-kept-across-a-reload \
    {the pins are module state: a fresh read of the store answers them} \
    {*}$sp_env -body {
        sp_marker alice@example.com/phone o9 pin
        set v [[$::_client store] module_get_text [$::_client account_id] chats shared_pins:alice@example.com]
        list [dict keys $v] [dict get $v o9 action] [dict get $v o9 by]
    } -result {o9 pin alice@example.com}

# --- OMEMO -------------------------------------------------------------------

# pin_shared with the ratchet stood in for: encrypt_bodiless answers an
# OMEMO 2 element ($p v2) or "" (a device on 0.3 alone is reached, $p
# legacy). What it was handed and the stanza written.
# $p mixed: an OMEMO 2 element for the OMEMO 2 devices, a device on 0.3
# alone left out of it (last_bodiless_legacy); then what it was handed
# ends with how far 0.3 devices were left out.
proc sp_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    mock_rename ::tacky_omemo encrypt_bodiless encrypt_bodiless.real
    mock_rename ::tacky_omemo last_bodiless_legacy last_bodiless_legacy.real
    mock_proc ::tacky_omemo encrypt_bodiless {chatJid content {ownLegacyOk 0}} {
        set ::_enc_seen [list $content]
        if {$::_enc_profile eq "mixed"} { lappend ::_enc_seen $ownLegacyOk }
        if {$::_enc_profile ni {v2 mixed}} { return "" }
        return [j encrypted -ns [::xmpp::client::omemo::ns v2] { j payload -body ZmFrZQ== }]
    }
    mock_proc ::tacky_omemo last_bodiless_legacy {} {
        expr {$::_enc_profile eq "mixed"}
    }
    try {
        $::_client omemo set_enabled -jid alice@example.com -value 1
        sp_store alice@example.com o1
        $::_client conn clear
        tacky chats pin_shared -acc $::acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]
        return [list {*}$::_enc_seen [lindex [sp_written] end]]
    } finally {
        mock_rename ::tacky_omemo encrypt_bodiless {}
        mock_rename ::tacky_omemo encrypt_bodiless.real encrypt_bodiless
        mock_rename ::tacky_omemo last_bodiless_legacy {}
        mock_rename ::tacky_omemo last_bodiless_legacy.real last_bodiless_legacy
    }
}

test sharedpin-omemo-2-inside-the-envelope \
    {under OMEMO 2 the marker alone rides inside the envelope, no body there or beside it; beside the ciphertext only the eme hint, origin-id and <store/>} -constraints omemoBuilt \
    {*}$sp_env -body {
        lassign [sp_under_omemo v2] content stanza
        list [lmap n $content { dict get $n tag }] [xsearch [lindex $content 0] -get @id] \
            [llength [xsearch $stanza pin -ns $NS_PIN]] [llength [xsearch $stanza body]] \
            [llength [xsearch $stanza encrypted]] \
            [xsearch $stanza encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [llength [xsearch $stanza store -ns urn:xmpp:hints]]
    } -result {pin o1 0 0 1 urn:xmpp:omemo:2 1}

test sharedpin-omemo-legacy-in-the-clear \
    {where the chat reaches a device on OMEMO 0.3 alone the marker goes in the clear, bodiless: what 1.2.x's 0.3 form showed beside its ciphertext, and no ciphertext of a fallback text} -constraints omemoBuilt \
    {*}$sp_env -body {
        lassign [sp_under_omemo legacy] content stanza
        list [xsearch $stanza pin -ns $NS_PIN -get @id] [llength [xsearch $stanza encrypted]] \
            [llength [xsearch $stanza body]] [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]] \
            [llength [xsearch $stanza store -ns urn:xmpp:hints]]
    } -result {o1 0 0 0 1}

test sharedpin-omemo-sealed-with-its-clear-copy-beside-past-a-0.3-device \
    {where the chat reaches a device on OMEMO 0.3 alone beside OMEMO 2 ones the marker goes sealed for the OMEMO 2 devices, every 0.3 device left out of the element, with its clear copy beside the ciphertext for them and no XEP-0380 hint, which Gajim would show as a message it could not decrypt (issue #91)} -constraints omemoBuilt \
    {*}$sp_env -body {
        lassign [sp_under_omemo mixed] content how stanza
        list [lmap n $content { dict get $n tag }] $how \
            [lmap n [dict get $stanza children] { dict get $n tag }] \
            [xsearch $stanza pin -ns $NS_PIN -get @id] [xsearch $stanza pin -ns $NS_PIN -get @action] \
            [llength [xsearch $stanza body]] [llength [xsearch $stanza encryption -ns urn:xmpp:eme:0]]
    } -result {pin all {origin-id encrypted pin store} o1 pin 0 0}

test sharedpin-omemo-reader-keeps-it-beside-0.3-only \
    {a decrypting reader keeps an outer <pin/> beside a 0.3 ciphertext and drops one beside an OMEMO 2 one} \
    {*}$sp_env -body {
        set n [j pin -ns $NS_PIN -id o1 -action pin]
        list [::xmpp::client::omemo::outsideOk $n legacy] [::xmpp::client::omemo::outsideOk $n v2]
    } -result {1 0}

# --- rooms -------------------------------------------------------------------

# Join the room as "me" ($myRole/$myAffil), with occupant ids vouched for,
# and the occupants {nick role affiliation occupant-id ...} there.
proc sp_join {myRole myAffil occupants} {
    $::_client muc join -jid $::ROOM -nick me
    # The room's disco#info vouches for the ids (XEP-0421 §7).
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} { j feature -var $f }
        }
    }]
    foreach {nick role affil occ} $occupants {
        $::_client conn feed [j presence -from $::ROOM/$nick {
            j x -ns http://jabber.org/protocol/muc#user { j item -role $role -affiliation $affil }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        }]
    }
    $::_client conn feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role $myRole -affiliation $myAffil
            j status -code 110
        }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id me-occ
    }]
    update
    $::_client conn clear
}
# A room's marker: bodiless as 1.3.0 sends it, or with $old 1.2.x's
# fallback body.
proc sp_room_marker_node {nick occ target action id {history 0} {old 0}} {
    set n [j message -type groupchat -id $id -from $::ROOM/$nick {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j pin -ns $::NS_PIN -id $target -action $action
        if {$old} { j body -body "pinned a message" }
        j store -ns urn:xmpp:hints
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::ROOM
    }]
    if {$history} { dict set n archived 1 }
    return $n
}
proc sp_room_apply {node} {
    set r [$::_client message ParsePatch $::RCHAT $node [clock microseconds] \
        [list [xsearch $node stanza-id -ns urn:xmpp:sid:0 -get @id] "" [xsearch $node -get @id]]]
    $::_client message ApplyPatchVerdict $::RCHAT $r 1
    dict get $r verdict
}

test sharedpin-room-moderator-live-accepted \
    {in a room a moderator's live bodiless marker (1.3.0's form) reaches chats past the room's bodiless filter and pins, by nick, and is no row} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        $::_client conn feed [sp_room_marker_node bob bob-occ s1 pin g1]
        update
        list [sp_pins $RCHAT] [llength [sp_rows $RCHAT]]
    } -result {{{s1 bob 0}} 0}

test sharedpin-room-moderator-live-old-form \
    {in a room a moderator's live marker in 1.2.x's form (its fallback body) still pins, and its body is no row} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        $::_client conn feed [sp_room_marker_node bob bob-occ s1 pin g1 0 1]
        update
        list [sp_pins $RCHAT] [llength [sp_rows $RCHAT]]
    } -result {{{s1 bob 0}} 0}

test sharedpin-room-participant-dropped \
    {a participant's live marker is dropped} \
    {*}$sp_env -body {
        sp_join participant member {eve participant member eve-occ}
        $::_client conn feed [sp_room_marker_node eve eve-occ s1 pin g1]
        update
        list [sp_pins $RCHAT] [llength [sp_rows $RCHAT]] $::spEvents
    } -result {{} 0 {}}

test sharedpin-room-history-admin-now-accepted \
    {from history a marker counts when its sender (by the occupant id the room vouches for) is an admin now, whatever nick it had} \
    {*}$sp_env -body {
        sp_join participant member {bob participant admin bob-occ}
        list [sp_room_apply [sp_room_marker_node oldbob bob-occ s1 pin h1 1]] [sp_pins $RCHAT]
    } -result {sharedpin {{s1 oldbob 0}}}

test sharedpin-room-history-moderator-not-admin-dropped \
    {from history a moderator who is no admin or owner now is dropped (live the same marker counts)} \
    {*}$sp_env -body {
        sp_join participant member {carol moderator member carol-occ}
        set a [sp_room_apply [sp_room_marker_node carol carol-occ s1 pin h1 1]]
        set b [sp_room_apply [sp_room_marker_node carol carol-occ s1 pin h2 0]]
        list $a $b [sp_pins $RCHAT]
    } -result {drop sharedpin {{s1 carol 0}}}

test sharedpin-room-history-unknown-occupant-dropped \
    {from history a marker whose occupant id nobody here has, nor any real JID known, is dropped} \
    {*}$sp_env -body {
        sp_join participant member {bob participant admin bob-occ}
        sp_room_apply [sp_room_marker_node ghost ghost-occ s1 pin h1 1]
    } -result drop

test sharedpin-room-own-send-refused-as-participant \
    {pin_shared in a room where we are a participant is refused} \
    {*}$sp_env -body {
        sp_join participant member {}
        sp_store $RCHAT x 1000000 s1
        list [catch {tacky chats pin_shared -acc $acc -jid $RCHAT -id [$::_client message messagestore idAt $RCHAT 1000000]} err] \
            [string match "not allowed:*moderator*" $err] [llength [sp_written]]
    } -result {1 1 0}

test sharedpin-room-own-send-as-moderator \
    {pin_shared in a room where we moderate sends groupchat naming the stanza-id, and our echo changes nothing} \
    {*}$sp_env -body {
        sp_join moderator member {}
        sp_store $RCHAT x 1000000 s1
        tacky chats pin_shared -acc $acc -jid $RCHAT -id [$::_client message messagestore idAt $RCHAT 1000000]
        set m [lindex [sp_written] end]
        set id [xsearch $m -get @id]
        $::_client conn feed [j message -type groupchat -id $id -from $ROOM/me {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j occupant-id -ns urn:xmpp:occupant-id:0 -id me-occ
            j pin -ns $NS_PIN -id s1 -action pin
            j body -body "pinned a message"
        }]
        update
        list [xsearch $m -get @to] [xsearch $m -get @type] [xsearch $m pin -ns $NS_PIN -get @id] \
            [sp_pins $RCHAT] [llength $::spEvents] [llength [sp_rows $RCHAT]]
    } -result {room@muc.example.com groupchat s1 {{s1 me 1}} 1 1}

test sharedpin-disco-feature \
    {the client advertises https://ns.another.im/pin/0} \
    {*}$sp_env -body {
        expr {"https://ns.another.im/pin/0" in [dict get [$::_client caps own] features]}
    } -result 1

# --- audit fixes (AUDIT-SHARED S1-S10) -----------------------------------------

# Join the room as "me" with no occupant ids (a room without XEP-0421) and
# the occupants {nick role affiliation ...}.
proc sp_join_anon {myRole myAffil occupants} {
    $::_client muc join -jid $::ROOM -nick me
    foreach {nick role affil} $occupants {
        $::_client conn feed [j presence -from $::ROOM/$nick {
            j x -ns http://jabber.org/protocol/muc#user { j item -role $role -affiliation $affil }
        }]
    }
    $::_client conn feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role $myRole -affiliation $myAffil
            j status -code 110
        }
    }]
    update
    $::_client conn clear
}
# A marker node from $from in $chat; archived when $history.
proc sp_node {from type target action id {history 0} {occ ""}} {
    set n [j message -type $type -id $id -from $from -to user@test.example.com/res {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j pin -ns $::NS_PIN -id $target -action $action
        j body -body "pinned a message"
    }]
    if {$history} { dict set n archived 1 }
    return $n
}
proc sp_apply {chat node {ts ""} {clock server}} {
    if {$ts eq ""} { set ts [clock microseconds] }
    set r [$::_client message ParsePatch $chat $node $ts [list "" "" [xsearch $node -get @id]] $clock]
    $::_client message ApplyPatchVerdict $chat $r 1
    dict get $r verdict
}

test sharedpin-s1-room-target-by-stanza-id-only \
    {a room pin names its message by stanza-id alone: another occupant's message whose origin-id copies it is not the pinned one} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        $::_client message messagestore store [list [dict create timestamp 4000000 \
            chat_jid $RCHAT from_jid $ROOM/eve body "fake" origin_id S-REAL server_id s-eve own_id ""]]
        $::_client conn feed [sp_room_marker_node bob bob-occ S-REAL pin g1]
        update
        set a [lmap p [tacky chats shared_pins -acc $acc -jid $RCHAT] { dict get $p timestamp }]
        sp_store $RCHAT x 5000000 S-REAL
        set b [lmap p [tacky chats shared_pins -acc $acc -jid $RCHAT] { dict get $p timestamp }]
        list $a $b
    } -result {0 5000000}

test sharedpin-s2-unknown-targets-evicted-past-the-cap \
    {past 50 pins the oldest naming no stored message go, so a chat keeps 50} \
    {*}$sp_env -body {
        for {set i 0} {$i < 60} {incr i} {
            sp_apply alice@example.com [sp_node alice@example.com/phone chat t$i pin mk$i] [expr {1000 + $i}]
        }
        set ids [lmap p [tacky chats shared_pins -acc $acc -jid alice@example.com] { dict get $p id }]
        list [llength $ids] [lindex $ids 0] [lindex $ids end]
    } -result {50 t10 t59}

test sharedpin-s2-a-pin-past-the-cap-of-stored-messages-is-refused \
    {with 50 pins of stored messages a 51st pin is refused and the 50 stay} \
    {*}$sp_env -body {
        for {set i 0} {$i < 51} {incr i} {
            sp_store alice@example.com t$i [expr {1000000 + $i}]
            sp_apply alice@example.com [sp_node alice@example.com/phone chat t$i pin mk$i] [expr {1000 + $i}]
        }
        set ids [lmap p [tacky chats shared_pins -acc $acc -jid alice@example.com] { dict get $p id }]
        list [llength $ids] [expr {"t50" in $ids}]
    } -result {50 0}

test sharedpin-s2-unpins-kept-at-most-200 \
    {kept unpins are capped at 200, the oldest going first} \
    {*}$sp_env -body {
        for {set i 0} {$i < 210} {incr i} {
            sp_apply alice@example.com [sp_node alice@example.com/phone chat t$i unpin mk$i] [expr {1000 + $i}]
        }
        set v [[$::_client store] module_get_text [$::_client account_id] chats shared_pins:alice@example.com]
        list [dict size $v] [dict exists $v t9] [dict exists $v t10]
    } -result {200 0 1}

test sharedpin-s2-warn-list-bounded \
    {refused senders are logged once each, the list capped} \
    {*}$sp_env -body {
        for {set i 0} {$i < 300} {incr i} {
            sp_apply stranger$i@example.com [sp_node stranger$i@example.com/r$i chat x pin w$i]
        }
        set v [lindex [$::_client chats info vars SharedWarned] 0]
        expr {[dict size [set $v]] <= 256}
    } -result 1

test sharedpin-s3-our-marker-takes-the-servers-stamp \
    {our pin goes out on our clock; its archive copy's server stamp replaces it, so a peer's unpin stamped after that wins} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]
        set m [lindex [sp_written] end]
        set id [xsearch $m -get @id]
        # Our copy in the archive, the server's stamp far before our clock.
        set copy [j message -type chat -id $id -from user@test.example.com/res -to alice@example.com {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j pin -ns $NS_PIN -id o1 -action pin
            j body -body "pinned a message"
        }]
        sp_apply alice@example.com [dict set copy archived 1] 2000000
        sp_apply alice@example.com [sp_node alice@example.com/phone chat o1 unpin u1 1] 3000000
        list [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} $id] [sp_pins alice@example.com]
    } -result {1 {}}

test sharedpin-s4-anonymous-room-history-not-counted \
    {in a room vouching for no occupant ids an admin's marker counts live but not from history} \
    {*}$sp_env -body {
        sp_join_anon participant member {bob participant admin}
        set h [sp_apply $RCHAT [sp_node $ROOM/bob groupchat s1 pin h1 1]]
        set l [sp_apply $RCHAT [sp_node $ROOM/bob groupchat s1 pin h2 0]]
        list $h $l
    } -result {drop sharedpin}

test sharedpin-s5-history-under-our-nick-not-ours-without-occupant-id \
    {in a room vouching for no occupant ids a marker from history under our nick, copying one of our ids, is not ours} \
    {*}$sp_env -body {
        sp_join_anon participant member {}
        $::_client message messagestore store [list [dict create timestamp 6000000 \
            chat_jid $RCHAT from_jid $ROOM/me body "mine" origin_id our-1 server_id s9 own_id our-1]]
        sp_apply $RCHAT [sp_node $ROOM/me groupchat s9 pin our-1 1]
    } -result drop

test sharedpin-s6-groupchat-typed-1to1-marker-dropped \
    {a groupchat-typed marker filed under a mutual contact's chat (a relay) is dropped} \
    {*}$sp_env -body {
        sp_apply alice@example.com [sp_node alice@example.com/someone groupchat o1 pin g1]
    } -result drop

test sharedpin-s8-unreadable-marker-no-row \
    {an OMEMO message this device cannot open carrying an outer <pin/> makes no unreadable row} \
    {*}$sp_env -body {
        set n [sp_node alice@example.com/phone chat o1 pin z1]
        dict set n omemo_unreadable crypto
        set r [$::_client message Classify alice@example.com $n [clock microseconds] [list "" z1 z1]]
        expr {[dict get $r verdict] in {drop sharedpin}}
    } -result 1

test sharedpin-s9-refused-while-offline \
    {pin_shared with the stream down is refused and nothing is kept as pinned} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        $::_client conn fire_state disconnected
        set code [catch {tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]} err]
        list $code [string match "not connected*" $err] [sp_pins alice@example.com] [llength [sp_written]]
    } -result {1 1 {} 0}

test sharedpin-s9-a-bounce-puts-it-back \
    {an error bounce of our marker from the contact puts the pin state back} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]
        set id [xsearch [lindex [sp_written] end] -get @id]
        $::_client conn feed [j message -type error -id $id -from alice@example.com -to user@test.example.com/res {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list [sp_pins alice@example.com] $::spEvents
    } -result {{} {{alice@example.com o1} {alice@example.com {}}}}

test sharedpin-s9-a-room-s-refusal-puts-it-back \
    {a room we are in refuses our marker (MUX: no right to pin): the pin state is as before; an occupant's error says nothing} \
    {*}$sp_env -body {
        sp_join moderator member {bob moderator member bob-occ}
        $::_client message messagestore store [list [dict create timestamp 6000000 \
            chat_jid $RCHAT from_jid $ROOM/bob body "theirs" server_id s9]]
        tacky chats pin_shared -acc $acc -jid $RCHAT -id [$::_client message messagestore idAt $RCHAT 6000000]
        set id [xsearch [lindex [sp_written] end] -get @id]
        set out {}
        foreach from [list $ROOM/bob $ROOM] {
            $::_client conn feed [j message -type error -id $id -from $from -to user@test.example.com/res {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
            lappend out [sp_pins $RCHAT]
        }
        set out
    } -result {{{s9 me 1}} {}}

test sharedpin-s10-forget-drops-the-state \
    {chats Forget and chatsync forgetChat (otr, mtproto forget) drop the chat's shared pins, kept state too} \
    {*}$sp_env -body {
        sp_marker alice@example.com/phone o1 pin
        sp_sent_carbon bob@example.com x1 pin c1
        $::_client chats Forget alice@example.com
        $::_client chatsync forgetChat bob@example.com
        list [sp_pins alice@example.com] [sp_pins bob@example.com] \
            [[$::_client store] module_get_text [$::_client account_id] chats shared_pins:alice@example.com]
    } -result {{} {} {}}

test sharedpin-room-pm-and-room-jid-markers-dropped \
    {a marker in a room's private chat, and one from the room's own JID, are dropped} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        list [sp_apply $ROOM/bob [sp_node $ROOM/bob chat s1 pin p1]] \
            [sp_apply $RCHAT [sp_node $ROOM groupchat s1 pin p2]]
    } -result {drop drop}

test sharedpin-room-wrong-occupant-id-dropped \
    {in a room vouching for ids a moderator's nick with another occupant id is dropped live} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        sp_apply $RCHAT [sp_node $ROOM/bob groupchat s1 pin p1 0 not-bob]
    } -result drop

# --- a clear marker and a message read under OMEMO 2 (issue #91) ------------

# A message of alice's read under OMEMO 2 ($v2 1) or in the clear, stored
# in $chat with origin-id $oid (and stanza-id $sid); its stamp.
proc sp_store_enc {chat oid v2 {ts 1000000} {sid ""} {from alice@example.com}} {
    set row [dict create timestamp $ts chat_jid $chat from_jid $from \
        body "hello $oid" origin_id $oid server_id $sid own_id ""]
    if {$v2} { dict set row encryption omemo; dict set row omemo_profiles v2 }
    $::_client message messagestore store [list $row]
    return $ts
}
# $node as the OMEMO 2 envelope opened it (omemo.tcl SynthesisePlain).
proc sp_sealed {node} {
    dict set node decrypted 1
    dict set node sender_fp fp
    dict set node omemo_profile v2
    return $node
}

test sharedpin-a-clear-marker-of-a-v2-message-is-dropped \
    {a clear marker from the contact naming a message read under OMEMO 2 is dropped, a sealed one taken; a clear one naming a clear message still taken} \
    {*}$sp_env -body {
        sp_store_enc alice@example.com o1 1 1000000
        sp_store_enc alice@example.com o2 0 1100000
        list [sp_apply alice@example.com [sp_node alice@example.com/phone chat o1 pin k1]] \
            [sp_apply alice@example.com [sp_node alice@example.com/phone chat o2 pin k2]] \
            [lmap p [sp_pins alice@example.com] { lindex $p 0 }] \
            [sp_apply alice@example.com [sp_sealed [sp_node alice@example.com/phone chat o1 pin k3]]] \
            [lmap p [sp_pins alice@example.com] { lindex $p 0 }]
    } -result {drop sharedpin o2 sharedpin {o2 o1}}

test sharedpin-a-clear-marker-of-ours-of-a-v2-message-is-dropped \
    {a clear carbon of a marker our other device sent does not pin a message read under OMEMO 2 either: our server could write it} \
    {*}$sp_env -body {
        sp_store_enc bob@example.com x1 1 1000000 "" bob@example.com
        sp_sent_carbon bob@example.com x1 pin c1
        sp_pins bob@example.com
    } -result {}

test sharedpin-a-sealed-pin-older-than-a-clear-unpin-counts-for-a-v2-message \
    {a clear unpin and then an older sealed pin, both naming a message not stored yet: unpinned while the message is not here, pinned once it comes read under OMEMO 2} \
    {*}$sp_env -body {
        sp_apply alice@example.com [sp_node alice@example.com/phone chat o1 unpin k1] 3000000
        sp_apply alice@example.com [sp_sealed [sp_node alice@example.com/phone chat o1 pin k2]] 2000000
        set a [sp_pins alice@example.com]
        sp_store_enc alice@example.com o1 1
        list $a [sp_pins alice@example.com]
    } -result {{} {{o1 alice@example.com 0}}}

test sharedpin-a-clear-unpin-newer-than-a-sealed-pin-counts-for-a-clear-message \
    {the same markers, the message come in the clear: the newest marker decides, and it is unpinned} \
    {*}$sp_env -body {
        sp_apply alice@example.com [sp_node alice@example.com/phone chat o1 unpin k1] 3000000
        sp_apply alice@example.com [sp_sealed [sp_node alice@example.com/phone chat o1 pin k2]] 2000000
        sp_store_enc alice@example.com o1 0
        sp_pins alice@example.com
    } -result {}

test sharedpin-a-clear-pin-over-a-sealed-unpin-does-not-count-for-a-v2-message \
    {a sealed unpin and then a newer clear pin of a message not stored yet: pinned while the message is not here, not once it comes read under OMEMO 2; a newer sealed pin then counts} \
    {*}$sp_env -body {
        sp_apply alice@example.com [sp_sealed [sp_node alice@example.com/phone chat o1 unpin k1]] 1000
        sp_apply alice@example.com [sp_node alice@example.com/phone chat o1 pin k2] 2000
        set a [lmap p [sp_pins alice@example.com] { lindex $p 0 }]
        sp_store_enc alice@example.com o1 1
        set b [sp_pins alice@example.com]
        sp_apply alice@example.com [sp_sealed [sp_node alice@example.com/phone chat o1 pin k3]] 3000
        list $a $b [lmap p [sp_pins alice@example.com] { lindex $p 0 }]
    } -result {o1 {} o1}

test sharedpin-a-pin-kept-from-before-the-rule-still-counts \
    {a pin kept by an earlier version, with no word on how its marker came, still counts for a message read under OMEMO 2} \
    {*}$sp_env -body {
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] chats shared_pins:alice@example.com \
            {o1 {action pin at 1000 clock server by alice@example.com own 0 marker k1}}]]
        sp_store_enc alice@example.com o1 1
        sp_pins alice@example.com
    } -result {{o1 alice@example.com 0}}

test sharedpin-room-clear-marker-of-a-v2-message-dropped \
    {in a room a moderator's clear marker naming a message read under OMEMO 2 is dropped, a sealed one taken} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        sp_store_enc $RCHAT x 1 5000000 S1 $ROOM/eve
        list [sp_apply $RCHAT [sp_node $ROOM/bob groupchat S1 pin g1 0 bob-occ]] \
            [sp_apply $RCHAT [sp_sealed [sp_node $ROOM/bob groupchat S1 pin g2 0 bob-occ]]] \
            [lmap p [sp_pins $RCHAT] { lrange $p 0 1 }]
    } -result {drop sharedpin {{S1 bob}}}

cleanupTests
