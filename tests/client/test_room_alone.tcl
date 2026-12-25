# A room's line is sealed for its members: "who the members are is not
# known" is not "nobody else is here" (since 1.5.0-rc1).
#
# A member list asked before the room has us is refused, or not answered
# yet; a line that waited for the room then went out sealed for our own
# devices alone, which nobody else can ever read. Juliet is the client, the
# room played by hand as in test_mux_lobby.tcl, whose harness this is; the
# room's affiliation lists are answered, refused or left unanswered as a
# case says.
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
    variable NS     https://ns.another.im/mux/0
    # An encrypted lobby's face, a clear one's, and a clear one whose owner
    # shows every address (OMEMO on by default there, as in any such room).
    variable PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
    variable SEMI {http://jabber.org/protocol/muc muc_membersonly muc_semianonymous
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
    variable seq 0
    variable MEMBERS {}
    variable answered
    array set answered {}
    variable H
    array set H {}
    variable uploads {}
    # Words no stanza may carry in the clear.
    variable CANARIES {XYZZY-line XYZZY-reply XYZZY-edit XYZZY-place XYZZY-card XYZZY-file XYZZY-album
        XYZZY-caption XYZZY-poll XYZZY-xdc XYZZY-meet XYZZY-old XYZZY-again XYZZY-off 51.4778}
}

set ::t::P [lindex $::xmpp::client::omemo::PROFILES 0]

tacky::type omemo_client_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

proc ::t::up {{resumed 0}} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready $resumed
    settle
}

proc ::t::answerAdmin {} {
    variable answered; variable MEMBERS; variable ROOM
    set n 0
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        set id [xsearch $s -get @id]
        if {[info exists answered($id)]} continue
        set q [lindex [xsearch $s query -ns http://jabber.org/protocol/muc#admin] 0]
        if {$q eq "" || [xsearch $s -get @type] ne "get"} continue
        if {$::t::LISTS eq "silent"} continue
        set answered($id) 1
        incr n
        set want [xsearch $q item -get @affiliation]
        if {$::t::LISTS eq "refused" || ($::t::LISTS eq "one" && $want ne "owner")} {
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

# The service says it is no gateway.
proc ::t::answerService {} {
    variable ROOM; variable answered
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
                j identity -category conference -type text
                j feature -var $::t::NS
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

proc ::t::device {jid dev} {
    variable H
    set H($jid,$dev) [omemo_peer $jid $dev]
}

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

proc ::t::presence {nick real affil {occ ""} {self 0}} {
    variable ROOM
    j presence -from $ROOM/$nick {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            if {$real ne ""} {
                j item -role participant -affiliation $affil -jid $real
            } else {
                j item -role participant -affiliation $affil
            }
            if {$self} { j status -code 110 }
        }
    }
}

# The service is known as a MUX one (a room of it was seen before): the
# room's own address has no mode yet.
proc ::t::known {} {
    variable ROOM
    c mux NoteService $ROOM
}

# The room answers every disco#info still open: a MUX room whose lobby
# says $enc ("" for no field), with $features.
proc ::t::roomSays {enc features} {
    variable ROOM; variable answered; variable NS
    set n 0
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $ROOM
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set id [xsearch $st -get @id]
        if {[info exists answered($id)]} continue
        set answered($id) 1
        incr n
        c conn feed [j iq -type result -from $ROOM -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f [list $NS {*}$features] { j feature -var $f }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${NS}#room }
                    j field -var join-model { j value -body invite }
                }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${NS}#channel }
                    j field -var room { j value -body $ROOM }
                    j field -var kind { j value -body text }
                    if {$enc ne ""} { j field -var encryption { j value -body $enc } }
                }
            }
        }]
    }
    settle
    return $n
}

# The join goes out (its disco#info with it, unanswered); joinIn: the room
# has us, romeo beside us.
proc ::t::joinOut {} {
    variable ROOM
    c muc join -jid $ROOM -nick juliet
    settle
}
proc ::t::joinIn {} {
    variable ROOM; variable JFULL; variable ROMEO
    c conn feed [presence romeo $ROMEO/garden member occ-romeo]
    c conn feed [presence juliet $JFULL owner occ-juliet 1]
    settle
}

# Romeo with one device, a member beside us.
proc ::t::people {} {
    variable ROMEO; variable JBARE
    device $ROMEO 11
    publish $ROMEO v2 {11}
    set ::t::MEMBERS [list $JBARE owner $ROMEO member]
}

proc ::t::rows {} {
    variable ROOM
    lmap r [c message messagestore rows $ROOM?join] {
        if {[dict get $r notice] ne ""} continue
        set r
    }
}
proc ::t::row {body} {
    foreach r [rows] { if {[dict get $r body] eq $body} { return $r } }
    return ""
}
# {server_status encryption fail_reason} of the row that says $body.
proc ::t::state {body} {
    set r [row $body]
    if {$r eq ""} { return none }
    list [dict get $r server_status] [dict get $r encryption] [dict get $r fail_reason]
}

# The messages written to the room's address.
proc ::t::toRoom {} {
    variable ROOM
    lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $ROOM
                || [jid resource [xsearch $s -get @to]] ne ""} continue
        set s
    }
}

# What an OMEMO channel lets pass without <encrypted/> (mux-0 §6.1 item 6),
# as this suite reads the text: namespace -> the tags of it, * for any.
set ::t::PASS {
    http://jabber.org/protocol/chatstates *
    urn:xmpp:receipts *
    urn:xmpp:chat-markers:0 *
    urn:xmpp:reactions:0 reactions
    urn:xmpp:message-retract:1 retract
    urn:xmpp:fasten:0 apply-to
    urn:xmpp:ephemeral:0 *
    urn:xmpp:call-invites:0 *
    urn:xmpp:jingle-message:0 *
    urn:xmpp:hints *
    https://ns.another.im/hints/0 *
    urn:xmpp:sid:0 *
    urn:xmpp:occupant-id:0 *
    urn:xmpp:reply:0 reply
    urn:xmpp:fallback:0 fallback
    urn:xmpp:message-correct:0 replace
    urn:xmpp:eme:0 encryption
}

# Why the room would refuse $stanza, "" when it would not: no OMEMO
# <encrypted/>, and words in a body, or an element not on the list. A call
# message that names an address or a meeting is content.
proc ::t::refused {stanza} {
    variable PASS
    set kids [dict get $stanza children]
    foreach n $kids { if {[dict get $n tag] eq "encrypted"} { return "" } }
    set why {}
    set retract 0
    set words ""
    set subject 0
    foreach n $kids {
        set tag [dict get $n tag]
        set ns [dict getdef $n ns ""]
        if {$ns in {"" jabber:client}} {
            switch -- $tag {
                body { set words [dict getdef $n body ""] }
                thread {}
                subject { set subject 1 }
                default { lappend why <$tag> }
            }
            continue
        }
        if {![dict exists $PASS $ns] || ([dict get $PASS $ns] ne "*" && $tag ni [dict get $PASS $ns])} {
            lappend why "<$tag xmlns='$ns'>"
            continue
        }
        if {$tag in {retract apply-to}} { set retract 1 }
        if {$ns eq "urn:xmpp:call-invites:0"} {
            foreach k [dict getdef $n children {}] {
                if {[dict get $k tag] ni {muji jingle}} { lappend why "<$tag><[dict get $k tag]>" }
            }
        }
    }
    if {$words ne "" && !$retract} { lappend why body }
    if {$subject && [llength $kids] > 1} { lappend why subject+ }
    return $why
}

# Everything written to the room that it would refuse, and every canary
# found anywhere on the wire. {} {} is the pass.
proc ::t::wire {} {
    variable CANARIES
    set bad {}
    foreach s [toRoom] {
        set why [refused $s]
        if {[llength $why]} { lappend bad $why }
    }
    set seen {}
    foreach s [c conn get_written] {
        set xml [::tacky::core::xml::write $s]
        foreach w $CANARIES {
            if {[string first $w $xml] >= 0 && $w ni $seen} { lappend seen $w }
        }
    }
    # A file's bytes or name on their way up in the clear count as well.
    foreach u $::t::uploads {
        if {![string is true -strict [dict getdef $u -encrypt 0]]} { lappend seen upload:[file tail [dict getdef $u -path ?]] }
    }
    list $bad $seen
}

# How many messages to the room carry OMEMO.
proc ::t::sealed {} {
    llength [lmap s [toRoom] { if {![llength [xsearch $s encrypted]]} continue; set s }]
}

# Each call a host can make that sends something to the chat, one after
# another; a refusal is an answer like any other. $tag keeps the words of
# two rounds apart in the rows, never on the wire (the canaries are prefixes).
proc ::t::everything {{tag a}} {
    variable ROOM
    set chat $ROOM?join
    set dir [file join /tmp room_alone_[pid]]
    file mkdir $dir
    foreach name {XYZZY-file.png XYZZY-album-1.png XYZZY-album-2.png} {
        set f [open $dir/$name w]; puts -nonewline $f data-$name; close $f
    }
    set calls {}
    foreach {what script} {
        send        {c message send -chat $chat -body "XYZZY-line $tag"}
        say         {c muc say -jid $ROOM -body "XYZZY-line said $tag"}
        location    {c message send_location -jid $chat -lat 51.4778 -lon 0.0015 -name "XYZZY-place $tag"}
        contact     {c message send_contact -jid $chat -name "XYZZY-card $tag" -tel +15550100}
        file        {c message send_file -chat $chat -path $dir/XYZZY-file.png -caption "XYZZY-caption $tag"}
        album       {c message send_album -chat $chat -caption "XYZZY-caption album $tag" \
                        -files [list [dict create path $dir/XYZZY-album-1.png] [dict create path $dir/XYZZY-album-2.png]]}
        poll        {c polls send -jid $chat -question "XYZZY-poll $tag" -options {yes no}}
        xdc         {c webxdc send_update -jid $chat -app_id app-1 -payload {{"XYZZY-xdc":1}} -info "XYZZY-xdc $tag"}
        meeting     {c meetings invite -jid $chat -type jitsi -url https://meet.example/XYZZY-meet -desc "XYZZY-meet $tag"}
        slot        {c message upload_slot -chat $chat -name XYZZY-file.png -size 4 \
                        -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}}
        upfile      {c message upload_file -chat $chat -path $dir/XYZZY-file.png -id -7 \
                        -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}}
        timer       {c ephemeral set_timer -jid $chat -seconds 3600}
        typing      {c message chat_state -chat $chat -state composing}
        call        {c groupcall start -chat $chat -allow_clear 1}
    } {
        lappend calls $what [catch {uplevel 0 $script} err]
        settle
    }
    # What needs a message to point at: the oldest row there is.
    set first [lindex [rows] 0]
    if {$first ne ""} {
        set id [row_id_of c $chat [dict get $first timestamp]]
        foreach {what script} {
            reply       {c message send -chat $chat -body "XYZZY-reply $tag" -reply_to_id $id}
            edit        {c message edit -chat $chat -id $id -body "XYZZY-edit $tag"}
            react       {c message react -chat $chat -id $id -emoji 👍}
            forward     {c message forward -chat $chat -id $id -to $chat}
            pin         {c chats pin_shared -jid $chat -id $id}
            plain       {c message resend -chat $chat -id $id -plaintext 1}
            retry       {c message retry -chat $chat -id $id}
            read        {c message mark_displayed -chat $chat -id $id}
            retract     {c message retract -chat $chat -id $id}
        } {
            lappend calls $what [catch {uplevel 0 $script} err]
            settle
        }
    }
    file delete -force $dir
    return $calls
}

# A row of our own as an older version left it: written in the clear, never
# confirmed, waiting for the next connection.
proc ::t::oldClearRow {body} {
    variable ROOM; variable JBARE
    set oid old-[incr ::t::seq]
    c message messagestore store [list [dict create \
        timestamp [expr {[tacky::clock microseconds] - 60000000}] chat_jid $ROOM?join \
        from_jid $JBARE from_resource balcony body $body server_id "" own_id $oid origin_id $oid \
        encryption "" server_status pending]]
    return $oid
}

# The next connection's retry of our pending row $oid (RetryPending's, once
# the room's archive was read).
proc ::t::again {oid} {
    variable ROOM
    set row [c message messagestore rowByOwnId $ROOM?join $oid]
    c message RetrySend [dict create chat_jid $ROOM?join own_id $oid body [dict get $row body] \
        encryption [dict get $row encryption] reply_id "" reply_to "" timestamp [dict get $row timestamp]]
    settle
}

set ::t::common [tacky_env \
    -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
        set ::t::MEMBERS {}
        set ::t::LISTS answered
        set ::t::uploads {}
        set ::t::slots {}
        set ::t::slotErrors {}
        array unset ::t::answered *
        # No byte leaves: an upload is its arguments, kept.
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} { lappend ::t::uploads $args }
    } -extra-cleanup {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
        foreach k [array names ::t::H] { catch {$::t::H($k) destroy} }
        array unset ::t::H *
        catch {probe destroy}
        catch {srv destroy}
    }]


# The accounts a sealed message to the room carries keys for, per message.
proc ::t::keyed {} {
    lmap s [toRoom] {
        if {![llength [xsearch $s encrypted]]} continue
        lsort -unique [concat [xsearch $s encrypted header keys -gather @jid]]
    }
}

# An encrypted lobby whose mode is kept (its disco#info answered once
# before), not joined on this stream.
proc ::t::keptLobby {} {
    variable ROOM
    known
    c mux LearnRoom $ROOM omemo
}

test room-alone-a-list-refused-before-the-join-is-not-nobody {as seen live: an encrypted MUX lobby whose mode is kept, the join out, the room's further answers late. A line is written; its member list, asked before the room has us, is refused. The room answers and lets us in: the line must not leave sealed for our own devices alone; it waits for the list asked from inside, and goes sealed for the other member too} \
    {*}$::t::common -body {
        ::t::people; ::t::keptLobby; ::t::up
        set ::t::LISTS refused
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        set early [list [llength [::t::toRoom]] [c omemo RoomMemberList $::t::ROOM]]
        ::t::roomSays omemo $::t::PRIVATE
        set ::t::LISTS answered
        ::t::joinIn
        list $early [::t::keyed] [::t::state XYZZY-line] [::t::wire]
    } -result [list {0 none} [list $::t::ROMEO] {pending omemo {}} {{} {}}]

# A private plain room (members-only, every address shown), joined.
proc ::t::plainIn {{lists answered}} {
    variable ROOM; variable answered
    set ::t::LISTS $lists
    c muc join -jid $ROOM -nick juliet
    settle
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $ROOM
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""
                || [info exists answered([xsearch $st -get @id])]} continue
        set answered([xsearch $st -get @id]) 1
        c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f $::t::PRIVATE { j feature -var $f }
            }
        }]
    }
    settle
}

test room-alone-a-quick-line-with-nothing-kept-back {the room answers at once and lets us in; a line written right then goes once, sealed for the other member} \
    {*}$::t::common -body {
        ::t::people; ::t::keptLobby; ::t::up
        ::t::joinOut
        ::t::roomSays omemo $::t::PRIVATE
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        list [::t::keyed] [::t::wire]
    } -result [list [list $::t::ROMEO] {{} {}}]

test room-alone-known-to-be-alone-still-goes {a room whose member list is in and names nobody but us: the line goes, sealed for our own devices, as before} \
    {*}$::t::common -body {
        ::t::people; ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::plainIn
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        list [c omemo RoomOthers $::t::ROOM] [::t::keyed] [::t::state XYZZY-line] [::t::wire]
    } -result [list alone [list $::t::JBARE] {pending omemo {}} {{} {}}]

test room-alone-a-line-sealed-for-us-alone-does-not-go-where-others-read {the last gate: a stanza built for our own devices alone, written when the room's list names another member, or is not known, is not written; it is made again for the room's members} \
    {*}$::t::common -body {
        ::t::people; ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::plainIn
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "XYZZY-line first"
        ::t::settle
        set alone [lindex [::t::toRoom] end]
        # Another line, as it was built while we were alone, and then a
        # member came.
        c message messagestore store [list [dict create \
            timestamp [expr {[tacky::clock microseconds] - 1000000}] chat_jid $::t::ROOM?join \
            from_jid $::t::JBARE from_resource balcony body "XYZZY-line held" server_id "" own_id held-1 origin_id held-1 \
            encryption omemo omemo_profiles "" server_status pending]]
        c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-romeo]
        ::t::settle
        set n [llength [::t::toRoom]]
        dict set alone attrs id held-1
        c message WriteOrFail $::t::ROOM?join held-1 $alone
        ::t::settle
        set after [lrange [::t::toRoom] $n end]
        list [c omemo SealedForUsAlone $alone] [c omemo RoomOthers $::t::ROOM] [llength $after] \
            [lmap st $after { lsort -unique [xsearch $st encrypted header keys -gather @jid] }] [::t::wire]
    } -result [list 1 others 1 [list $::t::ROMEO] {{} {}}]

test room-alone-a-line-made-again-says-its-own-words {the line made again at that gate is the row's: its words, not the ones that stand beside a ciphertext for readers without OMEMO, and the message it answers} \
    {*}$::t::common -body {
        ::t::people; ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner]
        ::t::plainIn
        c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "XYZZY-line first"
        ::t::settle
        set alone [lindex [::t::toRoom] end]
        c message messagestore store [list [dict create \
            timestamp [expr {[tacky::clock microseconds] - 1000000}] chat_jid $::t::ROOM?join \
            from_jid $::t::JBARE from_resource balcony body "XYZZY-line held" server_id "" own_id held-1 origin_id held-1 \
            reply_id srv-his reply_to $::t::ROOM/romeo encryption omemo omemo_profiles "" server_status pending]]
        c conn feed [::t::presence romeo $::t::ROMEO/garden member occ-romeo]
        ::t::settle
        dict set alone attrs id held-1
        c message WriteOrFail $::t::ROOM?join held-1 $alone
        ::t::settle
        set raw [dict get [c message messagestore rowByOwnId $::t::ROOM?join held-1] raw_xml]
        set said [lindex [dict get [::tacky::core::xml::parse "<w xmlns='jabber:client'>$raw</w>"] children] 0]
        list [xsearch $said body -get body] [xsearch $said reply -get @id]
    } -result {{XYZZY-line held} srv-his}

test room-alone-private-room-with-one-list-of-three-shown {a private room that shows us one of its three affiliation lists, from inside: its members are those lists name and its presences show, and a line goes sealed for the member present; before the room has us the same refusal names nobody, and nothing is built} \
    {*}$::t::common -body {
        ::t::people; ::t::up
        ::t::plainIn one
        c message send -chat $::t::ROOM?join -body "XYZZY-line early"
        ::t::settle
        set early [list [llength [::t::toRoom]] [c omemo RoomOthers $::t::ROOM]]
        ::t::joinIn
        list $early [c omemo RoomMemberList $::t::ROOM] [::t::keyed] [::t::wire]
    } -result [list {0 unknown} partial [list $::t::ROMEO] {{} {}}]

test room-alone-a-member-who-comes-between-the-list-and-the-line {the list is in, then another member's presence comes, then a line is written: sealed for both} \
    {*}$::t::common -body {
        ::t::people; ::t::up
        ::t::device tybalt@capulet.lit 21
        ::t::publish tybalt@capulet.lit v2 {21}
        ::t::plainIn
        ::t::joinIn
        c conn feed [::t::presence tybalt tybalt@capulet.lit/hall member occ-tybalt]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        list [::t::keyed] [::t::wire]
    } -result [list [list [list $::t::ROMEO tybalt@capulet.lit]] {{} {}}]

test room-alone-a-list-not-answered-waits-and-fails-with-a-word {an encrypted lobby that has us and never answers its member lists: the line is not built for nobody; it waits, and fails after the wait with words that say why} \
    {*}$::t::common -body {
        ::t::people; ::t::keptLobby; ::t::up
        set ::t::LISTS silent
        tacky::clock freeze
        try {
            ::t::joinOut
            ::t::roomSays omemo $::t::PRIVATE
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            set held [list [llength [::t::toRoom]] [::t::state XYZZY-line] [c omemo RoomOthers $::t::ROOM]]
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        set row [::t::row XYZZY-line]
        list $held [dict get $row server_status] [expr {[dict get $row fail_text] ne ""}] [llength [::t::toRoom]] [::t::wire]
    } -result {{0 {pending omemo {}} unknown} failed 1 0 {{} {}}}

test room-alone-a-followed-channel-that-refuses-its-lists {an encrypted channel followed without a join (MUC/Sub), whose member lists are refused: nobody was shown, which is not nobody; the line is not sealed for us alone, it waits and fails with a word} \
    {*}$::t::common -body {
        ::t::people; ::t::keptLobby; ::t::up
        set ::t::LISTS refused
        tacky::clock freeze
        try {
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            ::t::roomSays omemo $::t::PRIVATE
            ::t::settle
            set held [list [llength [::t::toRoom]] [c omemo RoomOthers $::t::ROOM]]
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        set row [::t::row XYZZY-line]
        list $held [dict get $row server_status] [expr {[dict get $row fail_text] ne ""}] [::t::keyed] [::t::wire]
    } -result {{0 unknown} failed 1 {} {{} {}}}

test room-alone-chat-state-says-pending-while-the-room-has-not-said-who-reads-it {an encrypted lobby whose mode is kept, the join out and the room silent: room_status has the reason unknown and chat_state says mode_pending with peer_supports unknown, not default or channel; once the room has said and has us, channel} \
    {*}$::t::common -body {
        ::t::people; ::t::keptLobby; ::t::up
        ::t::joinOut
        set out {}
        foreach jid [list $::t::ROOM $::t::ROOM?join] {
            set st [c omemo chat_state -jid $jid]
            set rs [c omemo room_status -jid $jid]
            lappend out [list [dict get $st enabled] [dict get $st reason] [dict get $st peer_supports] \
                [dict get $rs reasons] [dict get $rs channel]]
        }
        ::t::roomSays omemo $::t::PRIVATE
        ::t::joinIn
        set st [c omemo chat_state -jid $::t::ROOM]
        lappend out [list [dict get $st reason] [dict get $st peer_supports] [dict get [c omemo room_status -jid $::t::ROOM] reasons]]
    } -result {{1 mode_pending unknown unknown 1} {1 mode_pending unknown unknown 1} {channel yes {}}}

test room-alone-the-maker-of-a-private-group-writes-before-the-first-guest {a new account's own encrypted group, nobody else in it yet, this its only device: its list is in and names us alone. The line goes, a proper OMEMO stanza sealed for this device, the row omemo, no failure and no holding; followed natively (no XEP-0045 join) or joined} \
    {*}$::t::common -body {
        set out {}
        foreach how {followed joined} {
            ::t::keptLobby; ::t::up
            set ::t::MEMBERS [list $::t::JBARE owner]
            if {$how eq "joined"} {
                ::t::joinOut
                ::t::roomSays omemo $::t::PRIVATE
                c conn feed [::t::presence juliet $::t::JFULL owner occ-juliet 1]
                ::t::settle
            }
            c message send -chat $::t::ROOM?join -body "XYZZY-line $how"
            ::t::settle
            ::t::roomSays omemo $::t::PRIVATE
            ::t::settle
            set row [::t::row "XYZZY-line $how"]
            lappend out [list [c omemo RoomOthers $::t::ROOM] [::t::keyed] [dict get $row server_status] \
                [dict get $row encryption] [dict get $row fail_text]]
            c conn fire_disconnect "link lost"
            ::t::settle
            catch {c muc leave -jid $::t::ROOM}
            c conn clear
            array unset ::t::answered *
        }
        lappend out [::t::wire]
    } -result [list [list alone $::t::JBARE pending omemo {}] [list alone $::t::JBARE pending omemo {}] {{} {}}]

cleanupTests
