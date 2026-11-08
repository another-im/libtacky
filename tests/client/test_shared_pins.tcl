# Tests for shared pins, "pin for everyone" (urn:tacky:pin:0, chats.tcl,
# docs/protocol/pin-0.md; the user, 2026-11-08): the marker sent in the
# clear and under OMEMO (inside the OMEMO 2 envelope, beside a 0.3
# ciphertext), who may pin (a 1:1 peer with a mutual subscription, our own
# devices, a room's moderator live, an admin or owner now from history),
# unpin by the other party, the newest marker deciding, a marker seen twice
# changing nothing, a target not stored here, and the fallback body never a
# row.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_PIN urn:tacky:pin:0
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
# A live marker from $from (type chat), naming $target.
proc sp_marker {from target action {id ""} {type chat}} {
    if {$id eq ""} { set id m[incr ::spSeq] }
    $::_client conn feed [j message -type $type -id $id -from $from -to user@test.example.com/res {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j pin -ns $::NS_PIN -id $target -action $action
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_PIN { j body }
        j body -body "pinned a message"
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
    {pin_shared to a mutual contact sends a chat message with <pin id=origin-id action=pin/>, its fallback, a body and <store/>, and answers the pin as ours} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        set pins [tacky chats pin_shared -acc $acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]]
        set m [lindex [sp_written] end]
        list [xsearch $m -get @to] [xsearch $m -get @type] \
            [xsearch $m pin -ns $NS_PIN -get @id] [xsearch $m pin -ns $NS_PIN -get @action] \
            [xsearch $m fallback -ns urn:xmpp:fallback:0 -get @for] [xsearch $m body -get body] \
            [llength [xsearch $m store -ns urn:xmpp:hints]] \
            [lmap p $pins { list [dict get $p id] [dict get $p by] [dict get $p own] [dict get $p timestamp] }] \
            $::spEvents [llength [sp_rows alice@example.com]]
    } -result {alice@example.com chat o1 pin urn:tacky:pin:0 {pinned a message} 1 {{o1 user@test.example.com 1 1000000}} {{alice@example.com o1}} 1}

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
    {a mutual contact's marker pins the message, by their bare JID, and its fallback body is no row} \
    {*}$sp_env -body {
        sp_store alice@example.com o1
        sp_marker alice@example.com/phone o1 pin
        list [sp_pins alice@example.com] [llength [sp_rows alice@example.com]] $::spEvents
    } -result {{{o1 alice@example.com 0}} 1 {{alice@example.com o1}}}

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

# pin_shared with the ratchet stood in for under profile $p: what encrypt
# was handed ({plaintext extra}) and the stanza written.
proc sp_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    rename ::tacky_omemo::Snit_methodencrypt_message ::tacky_omemo::Snit_methodencrypt_message.real
    proc ::tacky_omemo::Snit_methodencrypt_message {type selfns win self chatJid plaintext {extra {}}} {
        set ::_enc_seen [list $plaintext $extra]
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    }
    try {
        $::_client omemo set_enabled -jid alice@example.com -value 1
        sp_store alice@example.com o1
        $::_client conn clear
        tacky chats pin_shared -acc $::acc -jid alice@example.com -id [$::_client message messagestore idAt alice@example.com 1000000]
        return [list {*}$::_enc_seen [lindex [sp_written] end]]
    } finally {
        rename ::tacky_omemo::Snit_methodencrypt_message {}
        rename ::tacky_omemo::Snit_methodencrypt_message.real ::tacky_omemo::Snit_methodencrypt_message
    }
}

test sharedpin-omemo-2-inside-the-envelope \
    {under OMEMO 2 the marker and its fallback ride inside the envelope with the fallback text; nothing of it beside the ciphertext} \
    {*}$sp_env -body {
        lassign [sp_under_omemo v2] plain extra stanza
        list $plain [lmap n $extra { dict get $n tag }] [xsearch [lindex $extra 0] -get @id] \
            [llength [xsearch $stanza pin -ns $NS_PIN]] [llength [xsearch $stanza encrypted]] \
            [xsearch $stanza encryption -ns urn:xmpp:eme:0 -get @namespace]
    } -result {{pinned a message} {pin fallback} o1 0 1 urn:xmpp:omemo:2}

test sharedpin-omemo-legacy-marker-beside \
    {under OMEMO 0.3 the marker goes in the clear beside the ciphertext (the message id alone), the text encrypted} \
    {*}$sp_env -body {
        lassign [sp_under_omemo legacy] plain extra stanza
        list $plain [xsearch $stanza pin -ns $NS_PIN -get @id] \
            [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]] \
            [string match "*OMEMO*" [xsearch $stanza body -get body]]
    } -result {{pinned a message} o1 0 1}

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
proc sp_room_marker_node {nick occ target action id {history 0}} {
    set n [j message -type groupchat -id $id -from $::ROOM/$nick {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j pin -ns $::NS_PIN -id $target -action $action
        j body -body "pinned a message"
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
    {in a room a moderator's live marker pins, by nick, and is no row} \
    {*}$sp_env -body {
        sp_join participant member {bob moderator member bob-occ}
        $::_client conn feed [sp_room_marker_node bob bob-occ s1 pin g1]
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
    {the client advertises urn:tacky:pin:0} \
    {*}$sp_env -body {
        expr {"urn:tacky:pin:0" in [dict get [$::_client caps own] features]}
    } -result 1

cleanupTests
