# A stanza's ids (XEP-0359) and whose word they are, place by place: what of
# message.tcl ExtractEnvelopeIds, ArchiveStanzaId, SidTrust, OnOwnFeatures
# and ArchivedOwnOrHold no other suite would miss if its line changed. The
# whole ways are in test_message.tcl (message-live-*stanza-id*) and
# test_muc_own_device.tcl.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ids_common [tacky_env -mock conn -account $acc -bound-jid $acc/res]

proc ids_var {name} { $::_client message stanzaids info vars $name }
proc ids_features {features} {
    j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info { foreach f $features { j feature -var $f } }
    }
}
proc ids_server {features} { set [$::_client caps info vars ServerFeatures] $features }
proc ids_room {room features {fetched 1}} {
    $::_client message OnMucRoomInfo -jid $room -info [dict create fetched $fetched features $features]
}

test message-ids-who-is-believed \
    {our archive's ids are believed when our account or our server says sid:0 or mam:2, not when the account's answer has neither, and neither yes nor no before it; a room's by its own answer alone, one that did not come saying nothing} \
    {*}$ids_common -body {
        set out {}
        foreach {own server} {"" {} "" urn:xmpp:mam:2 "" urn:xmpp:sid:0 x {} x urn:xmpp:mam:2 urn:xmpp:mam:2 {} urn:xmpp:sid:0 {}} {
            ids_server $server
            set [ids_var OwnFeaturesKnown] 0
            set [ids_var OwnFeatures] {}
            if {$own ne ""} { $::_client message OnOwnFeatures [ids_features $own] }
            lappend out [$::_client message SidTrust ""]
        }
        ids_server urn:xmpp:sid:0
        lappend out | [$::_client message SidTrust r@muc.example.com]
        ids_room r@muc.example.com {} 0
        lappend out [$::_client message SidTrust r@muc.example.com]
        foreach f {x urn:xmpp:sid:0 urn:xmpp:mam:2} {
            ids_room r@muc.example.com $f
            lappend out [$::_client message SidTrust r@muc.example.com]
        }
        set out
    } -result {{} 1 1 0 1 1 1 | {} {} 0 1 1}

test message-ids-an-archive-that-answered-is-there \
    {neither our account nor our server naming MAM, both having answered, there is no archive, unless a page of it came; an account that names it after all has its walk made then} \
    {*}$ids_common -body {
        set archive [$::_client message accountwalk info vars AccountArchive]
        ids_server urn:xmpp:ping
        set out {}
        foreach was {"" 1} {
            set $archive $was
            $::_client message OnOwnFeatures [ids_features x]
            lappend out [set $archive]
        }
        $::_client conn fire_ready 0
        tacky_mam_answer [tacky_account_query] {} true
        set asked {{} { llength [lmap s [$::_client conn get_written] { if {[xsearch $s query -ns urn:xmpp:mam:2] eq ""} continue; set s }] }}
        set n [apply $asked]
        # (the server said at the sign-in that it has none)
        foreach was {0 1} {
            set $archive $was
            $::_client message OnOwnFeatures [ids_features urn:xmpp:mam:2]
            update
            lappend out [set $archive] [expr {[apply $asked] - $n}]
            tacky_mam_answer [tacky_account_query] {} true
        }
        set out
    } -result {0 1 1 1 1 1}

test message-ids-a-relayed-invitation-is-in-our-archive \
    {in a room's chat a groupchat line has the room's stanza-id; what is none, an invitation the room relays, has our account's} \
    {*}$ids_common -body {
        ids_server urn:xmpp:sid:0
        ids_room r@muc.example.com urn:xmpp:sid:0
        lmap type {groupchat normal} {
            $::_client message ArchiveStanzaId [j message -type $type -from r@muc.example.com {
                j stanza-id -ns urn:xmpp:sid:0 -by r@muc.example.com -id room1
                j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id ours1
            }] r@muc.example.com?join
        }
    } -result {room1 ours1}

test message-ids-taken-on-trust-are-held-to-a-number \
    {before the answer an id is taken and remembered, MaxProvisionalSids an owner; past them they are taken still, by the owner's mark} \
    {*}$ids_common -body {
        set saved $::tacky_message::MaxProvisionalSids
        set ::tacky_message::MaxProvisionalSids 2
        set out {}
        try {
            foreach n {1 2 3} {
                lappend out [$::_client message ArchiveStanzaId [j message -type chat {
                    j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id s$n
                }] a@example.com]
            }
        } finally { set ::tacky_message::MaxProvisionalSids $saved }
        lappend out [dict get [set [ids_var ProvisionalSids]] ""]
    } -result {s1 s2 s3 {a@example.com s1 a@example.com s2}}

test message-ids-of-ours-sent-without-one \
    {a message from a device of ours with no id is ours by its origin-id, else by the archive's; what our server sends from the bare JID is not, nor is a contact's} \
    {*}$ids_common -body {
        ids_server urn:xmpp:sid:0
        lmap {from id origin} {
            user@test.example.com/phone i1 o1
            user@test.example.com/phone {} o1
            user@test.example.com/phone {} {}
            user@test.example.com {} o1
            user@test.example.com i1 o1
            ann@example.com/a i1 o1
            ann@example.com/a i1 {}
        } {
            $::_client message ExtractEnvelopeIds [j message -type chat -from $from {*}[if {$id ne ""} {list -id $id}] {
                if {$origin ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $origin }
                j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id s1
            }] ann@example.com
        }
    } -result {{s1 i1 o1} {s1 o1 o1} {s1 archive:s1 {}} {s1 {} o1} {s1 i1 o1} {s1 {} o1} {s1 {} i1}}

# The archive's line of a room, held until we know whether it is ours.
proc ids_archived {id args} {
    j message -type groupchat -from r@muc.example.com/x {*}$args {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-$id
        j origin-id -ns urn:xmpp:sid:0 -id o-$id
    }
}

test message-ids-what-is-held-until-the-room-says-whose \
    {a room's archived line whose author the room has not vouched for yet is held by the archive's id, its id and its occupant's, its origin-id for want of an id, a number a room; not one that is no groupchat} \
    {*}$ids_common -body {
        set saved $::tacky_message::MaxProvisionalOwn
        set ::tacky_message::MaxProvisionalOwn 3
        set chat r@muc.example.com?join
        try {
            $::_client message ArchivedOwnOrHold $chat a1 [ids_archived 1 -id i1]
            $::_client message ArchivedOwnOrHold $chat a2 [ids_archived 2]
            $::_client message ArchivedOwnOrHold $chat a3 [dict replace [ids_archived 3 -id i3] attrs {type chat from r@muc.example.com/x id i3}]
            foreach n {4 5} { $::_client message ArchivedOwnOrHold $chat a$n [ids_archived $n -id i$n] }
        } finally { set ::tacky_message::MaxProvisionalOwn $saved }
        dict get [set [$::_client message senders info vars ProvisionalOwn]] $chat
    } -result {a1 occ-1 i1 a2 occ-2 o-2 a4 occ-4 i4}

::tcltest::cleanupTests
