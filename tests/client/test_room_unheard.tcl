# A room that has never said what it is on this device (since 1.5.0-rc1),
# seen from the wire.
#
# A fresh device of an account knows a room by its bookmark alone: nothing
# stored says whether it is a private room (members-only, every address
# shown: OMEMO on by default), an encrypted MUX lobby, or a public room.
# Until 1.5.0-rc1 what was written before the room's first disco#info
# was stamped in the clear, its files went up unencrypted, and the line
# left so once the room had us. Now such a room is pending as a MUX lobby
# whose mode is not known (test_mux_lobby.tcl, whose harness this suite
# takes): nothing with content leaves, no upload starts, until the room
# has said, and a row is judged again when it leaves.
#
# Juliet is the client; lab@chat.capulet.lit is played by hand, on a
# service nothing here knows (no `mux NoteService`), the store fresh.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness
package require tacky::core::wire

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
        set answered($id) 1
        incr n
        set want [xsearch $q item -get @affiliation]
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
                if {$::t::SVCMUX} { j feature -var $::t::NS } else { j feature -var http://jabber.org/protocol/muc }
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
    set dir [file join /tmp room_unheard_[pid]]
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
        set ::t::SVCMUX 0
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

# -- a plain room's answers -----------------------------------------------------

namespace eval ::t {
    variable PUBLIC {http://jabber.org/protocol/muc muc_open muc_semianonymous muc_public
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
}

# The disco#info questions to the room still open.
proc ::t::asked {} {
    variable ROOM; variable answered
    lmap st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $ROOM
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""
                || [info exists answered([xsearch $st -get @id])]} continue
        set st
    }
}

# The room answers them as a XEP-0045 room with $features: no word of MUX.
proc ::t::plainSays {features} {
    variable ROOM; variable answered
    set n 0
    foreach st [asked] {
        set answered([xsearch $st -get @id]) 1
        incr n
        c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Lab
                foreach f $features { j feature -var $f }
            }
        }]
    }
    settle
    return $n
}

# The room, or a server on the way, answers them with an error.
proc ::t::roomRefuses {condition {type cancel}} {
    variable ROOM; variable answered
    set n 0
    foreach st [asked] {
        set answered([xsearch $st -get @id]) 1
        incr n
        c conn feed [j iq -type error -from $ROOM -id [xsearch $st -get @id] {
            j error -type $type { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
    settle
    return $n
}

# A fresh device: the room is known by its bookmark alone.
proc ::t::bookmarked {} {
    variable ROOM
    c bookmarks item -jid $ROOM -autojoin 0 -nick juliet
    settle
}

# The bodies of the clear lines written to the room, in the order written.
proc ::t::clearBodies {} {
    lmap s [toRoom] {
        set b [xsearch $s body -get body]
        if {$b eq "" || [llength [xsearch $s encrypted]]} continue
        set b
    }
}

# The ids of the messages to the room that carry OMEMO, in the order
# written, and the own ids of our rows in the order they were made.
proc ::t::sealedIds {} {
    lmap s [toRoom] { if {![llength [xsearch $s encrypted]]} continue; xsearch $s -get @id }
}
proc ::t::rowIds {} {
    lmap r [lsort -integer -index 0 [lmap r [rows] {
        if {[dict get $r own_id] eq ""} continue
        list [dict get $r timestamp] [dict get $r own_id]
    }]] { lindex $r 1 }
}
# Whether $some keeps the order of $all (each of $some in $all, none before
# one that came before it).
proc ::t::inOrder {some all} {
    set at -1
    foreach id $some {
        set i [lsearch -exact $all $id]
        if {$i < 0} continue
        if {$i < $at} { return 0 }
        set at $i
    }
    return 1
}

proc ::t::fileTo {name} {
    variable ROOM
    set dir [file join /tmp room_unheard_f_[pid]]
    file mkdir $dir
    set f [open $dir/$name w]; puts -nonewline $f data; close $f
    c message send_file -chat $ROOM?join -path $dir/$name
    settle
    file delete -force $dir
}

# -- the negative, by kind --------------------------------------------------------

# Everything a host can send, in each state of the connection, the room
# never saying what it is; then, when $says is not "", it says so and has us.
# {wire per state} {uploads begun while silent} {slots granted while silent}
proc ::t::fresh {says} {
    variable PRIVATE; variable PUBLIC; variable ROOM
    set out {}
    people
    bookmarked
    tacky::clock freeze
    try {
        everything offline
        tacky::clock advance 90000
        settle
        lappend out [wire]
        up
        everything unjoined
        lappend out [wire]
        joinOut
        everything joining
        lappend out [wire]
        # (A host's own upload_file asked for before the first connection
        # is answered as an encrypted chat's, upload_encrypt saying at the
        # send whether it still fits: never in the clear.)
        set silent [list [llength [lmap u $::t::uploads {
            if {[string is true -strict [dict getdef $u -encrypt 0]]} continue; set u }]] [llength $::t::slots]]
        switch -- $says {
            private { plainSays $PRIVATE }
            public { plainSays $PUBLIC }
            mux { set ::t::SVCMUX 1; roomSays omemo $PRIVATE }
        }
        joinIn
        if {$says eq ""} {
            everything joined
            lappend out [wire]
        }
    } finally {
        tacky::clock thaw -drop
    }
    list $out $silent
}

test room-unheard-silent-takes-nothing-of-any-kind {a fresh store, the room known by its bookmark, its service silent: a line, a reply, an edit, a place, a card, a file, an album, a poll, a webxdc update, a meeting, a host's own upload, a call, a forward, a pin, a reaction, sent before the first connection, connected, joining and joined, put no word, name or place on the wire, nothing a private room would refuse, and no upload begins in the clear and no slot is given} \
    {*}$::t::common -body {
        ::t::fresh ""
    } -result [list [lrepeat 4 {{} {}}] {0 0}]

test room-unheard-private-answer-sends-all-encrypted-in-order {the same, and then the room says it is members-only and shows every address: what waited goes under OMEMO, in the order written, the files go up encrypted, and nothing was or is in the clear} \
    {*}$::t::common -body {
        lassign [::t::fresh private] out silent
        ::t::settle
        list $out $silent [::t::wire] [expr {[llength [::t::sealedIds]] >= 6}] \
            [::t::inOrder [::t::sealedIds] [::t::rowIds]] \
            [lsort -unique [lmap u $::t::uploads { string is true -strict [dict getdef $u -encrypt 0] }]] \
            [expr {[llength $::t::uploads] > 0}] [::t::clearBodies] \
            [lsort -unique [lmap r [::t::rows] { dict get $r fail_reason }]]
    } -result [list [lrepeat 3 {{} {}}] {0 0} {{} {}} 1 1 1 1 {} {{}}]

test room-unheard-public-answer-sends-all-in-the-clear-in-order {the same, and then the room says it is open: what waited goes in the clear as it would have, in the order written (the first line was retracted on the way), the files go up unencrypted, no row is left stamped encrypted or failed for the room's being unknown} \
    {*}$::t::common -body {
        variable ::t::CANARIES {}
        lassign [::t::fresh public] out silent
        ::t::settle
        set bodies [::t::clearBodies]
        set lines [lmap b $bodies { if {![string match "XYZZY-line *" $b]} continue; set b }]
        list $out $silent [llength [::t::sealedIds]] \
            [lsort -unique [lmap u $::t::uploads {
                if {[dict get $u -id] == -7} continue; string is true -strict [dict getdef $u -encrypt 0] }]] \
            [expr {[llength $::t::uploads] > 1}] $lines \
            [lsort -unique [lmap r [::t::rows] { dict get $r encryption }]] \
            [expr {"room_unknown" in [lmap r [::t::rows] { dict get $r fail_reason }]}]
    } -result [list [lrepeat 3 {{} {}}] {0 0} 0 0 1 \
        {{XYZZY-line said offline} {XYZZY-line unjoined} {XYZZY-line said unjoined} {XYZZY-line joining} {XYZZY-line said joining}} \
        {{}} 0]

test room-unheard-on-a-service-not-known-as-mux-goes-encrypted-into-its-lobby {the room turns out to be a MUX room whose lobby is encrypted, on a service this device never saw: what waited goes under OMEMO, nothing in the clear for the room to refuse} \
    {*}$::t::common -body {
        lassign [::t::fresh mux] out silent
        ::t::settle
        list $out $silent [::t::wire] [expr {[llength [::t::sealedIds]] >= 6}] [::t::clearBodies] \
            [c mux EncryptionOf $::t::ROOM?join]
    } -result [list [lrepeat 3 {{} {}}] {0 0} {{} {}} 1 {} omemo]

# -- the order it was seen in ------------------------------------------------------

test room-unheard-line-written-while-the-service-is-silent-leaves-encrypted {as seen live: a fresh device signs in, the room's bookmark joins it, the conference service does not answer; a line is written; then the service answers (members-only, addresses shown) and lets us in: the line leaves under OMEMO, never as a body} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        set st [c omemo chat_state -jid $::t::ROOM]
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-line]]
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        list [dict get $st enabled] [dict get $st reason] [dict get $st peer_supports] $held \
            [::t::sealed] [::t::clearBodies] [::t::state XYZZY-line] [::t::wire] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {1 mode_pending unknown {0 {pending omemo {}}} 1 {} {pending omemo {}} {{} {}} default}

test room-unheard-album-and-file-wait-and-go-up-encrypted {an album and a file sent while the service is silent: no upload begins; the room says it is private: each goes up encrypted} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        set dir [file join /tmp room_unheard_a_[pid]]
        file mkdir $dir
        foreach name {XYZZY-album-1.png XYZZY-album-2.png XYZZY-album-3.png XYZZY-file.png} {
            set f [open $dir/$name w]; puts -nonewline $f data-$name; close $f
        }
        try {
            c message send_album -chat $::t::ROOM?join -caption "XYZZY-caption" -files [list \
                [dict create path $dir/XYZZY-album-1.png] [dict create path $dir/XYZZY-album-2.png] \
                [dict create path $dir/XYZZY-album-3.png]]
            c message send_file -chat $::t::ROOM?join -path $dir/XYZZY-file.png
            ::t::settle
            set held [list [llength $::t::uploads] [lmap r [::t::rows] { dict get $r server_status }]]
            ::t::plainSays $::t::PRIVATE
            ::t::joinIn
        } finally { file delete -force $dir }
        list [list [lindex $held 0] [lsort -unique [lindex $held 1]]] [expr {[llength $::t::uploads] >= 2}] \
            [lsort -unique [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]] [::t::wire]
    } -result {{0 uploading} 1 1 {{} {}}}

test room-unheard-host-uploads-wait {upload_slot and upload_file asked for a room that has not said what it is, on a live stream: no slot is given and nothing goes up; the room says private: the file goes up encrypted, the slot is an encrypted file's} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        set dir [file join /tmp room_unheard_h_[pid]]
        file mkdir $dir
        set f [open $dir/a.png w]; puts -nonewline $f data; close $f
        try {
            c message upload_slot -chat $::t::ROOM?join -name XYZZY-file.png -size 4 \
                -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
            c message upload_file -chat $::t::ROOM?join -path $dir/a.png -id -7 \
                -command {apply {{d} {lappend ::t::slots $d}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
            ::t::settle
            set slotAsked [llength [lmap s [c conn get_written] {
                if {![llength [xsearch $s request -ns urn:xmpp:http:upload:0]]} continue; set s }]]
            set held [list [llength $::t::uploads] [llength $::t::slots] $::t::slotErrors $slotAsked]
            ::t::plainSays $::t::PRIVATE
            ::t::joinIn
        } finally { file delete -force $dir }
        list $held [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] $::t::slotErrors
    } -result {{0 0 {} 0} 1 {}}

# -- a room that never says ----------------------------------------------------------

test room-unheard-silent-room-fails-with-a-word-at-the-bound {a room that lets us in and never answers its disco#info, not when the request times out either: a line waits, is never written, and fails room_unknown after CHANNEL_WAIT_MS of a live stream with words that say why; a file's row the same, a host's upload_slot is answered an error whose words end in {MESSAGE ROOM_UNKNOWN}; offline nothing fails} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        tacky::clock freeze
        try {
            c message send -chat $::t::ROOM?join -body "written offline"
            tacky::clock advance 600000
            ::t::settle
            set offline [::t::state "written offline"]
            ::t::up
            ::t::joinOut
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "written online"
            ::t::fileTo XYZZY-file.png
            c message upload_slot -chat $::t::ROOM?join -name XYZZY-file.png -size 4 \
                -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
            ::t::settle
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS - 1000}]
            ::t::settle
            set waiting [::t::state "written online"]
            tacky::clock advance 2000
            ::t::settle
            set failed [::t::state "written online"]
            set words [dict get [::t::row "written online"] fail_text]
            set file [lindex [::t::rows] end]
            # The request's own timeout: an answer of nobody's.
            tacky::clock advance 120000
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        list $offline $waiting $failed [string match "*did not say whether it is encrypted*" $words] \
            [dict get $file server_status] [dict get $file fail_reason] \
            [string match "*did not say whether it is encrypted* {MESSAGE ROOM_UNKNOWN}" [lindex $::t::slotErrors 0]] \
            [llength $::t::uploads] [llength $::t::slots] [::t::clearBodies] [::t::sealed] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {{pending omemo {}} {pending omemo {}} {failed omemo room_unknown} 1 failed room_unknown 1 0 0 {} 0 mode_pending}

test room-unheard-a-room-that-does-not-do-disco-goes-in-the-clear {a room that has us and answers its disco#info feature-not-implemented or service-unavailable (an old service, a transport's room) can tell nobody that it is private: its answer is an answer, the line that waited goes in the clear, the next at once; before the room has us the same error settles nothing, then or later (it may be our own server's word), and the room is asked again the moment it lets us in} \
    {*}$::t::common -body {
        set out {}
        foreach cond {feature-not-implemented service-unavailable} {
            ::t::people; ::t::bookmarked; ::t::up
            ::t::joinOut
            c message send -chat $::t::ROOM?join -body "words $cond"
            ::t::settle
            ::t::roomRefuses $cond
            lappend out [c mux ModePending $::t::ROOM?join] [::t::clearBodies]
            ::t::joinIn
            # Asked again at once now that the room has us: the same word.
            ::t::roomRefuses $cond
            c message send -chat $::t::ROOM?join -body "more $cond"
            ::t::settle
            lappend out [c mux ModePending $::t::ROOM?join] [::t::clearBodies] \
                [dict get [c omemo chat_state -jid $::t::ROOM] reason]
            c conn fire_disconnect "link lost"
            ::t::settle
            c muc leave -jid $::t::ROOM
            c conn clear
        }
        set out
    } -result {1 {} 0 {{words feature-not-implemented} {more feature-not-implemented}} room_not_eligible 1 {} 0 {{words service-unavailable} {more service-unavailable}} room_not_eligible}

test room-unheard-an-error-that-is-no-answer-keeps-the-line {item-not-found (what a room hidden from those it does not know says), forbidden, and our own server's word that the service is out of reach are no answer: the line stays unwritten while we are in the room, and fails room_unknown at the bound} \
    {*}$::t::common -body {
        set out {}
        ::t::people; ::t::bookmarked; ::t::up
        tacky::clock freeze
        try {
            ::t::joinOut
            ::t::roomRefuses item-not-found
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            foreach {cond type} {forbidden auth remote-server-not-found cancel remote-server-timeout wait item-not-found cancel} {
                tacky::clock advance 6000
                ::t::settle
                ::t::roomRefuses $cond $type
                lappend out [c mux ModePending $::t::ROOM?join]
            }
            lappend out [::t::state XYZZY-line] [llength [::t::toRoom]]
            tacky::clock advance $::xmpp::client::omemo::CHANNEL_WAIT_MS
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        lappend out [::t::state XYZZY-line] [::t::wire]
    } -result {1 1 1 1 {pending omemo {}} 0 {failed omemo room_unknown} {{} {}}}

test room-unheard-written-offline-goes-when-the-room-answers-inside-the-wait {a line and a file written before the first connection, then a live stream with the room silent for ten seconds, then its answer (private): the line leaves under OMEMO and the file goes up encrypted, nothing fails; the wait began with the stream} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        tacky::clock freeze
        try {
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::fileTo XYZZY-file.png
            tacky::clock advance 600000
            ::t::settle
            ::t::up
            c message RetryPending "" 1
            ::t::joinOut
            tacky::clock advance 10000
            ::t::settle
            set held [list [llength [::t::toRoom]] [llength $::t::uploads] [::t::state XYZZY-line]]
            ::t::plainSays $::t::PRIVATE
            ::t::joinIn
        } finally {
            tacky::clock thaw -drop
        }
        list $held [::t::sealed] [::t::state XYZZY-line] \
            [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] \
            [lsort -unique [lmap r [::t::rows] { dict get $r fail_reason }]] [::t::wire]
    } -result {{0 0 {pending omemo {}}} 1 {pending omemo {}} 1 {{}} {{} {}}}

test room-unheard-a-lost-answer-is-asked-for-again-inside-the-wait {the room's first disco#info goes unanswered (lost on the way); while a line waits the room is asked again 5, 10 and 20 s into the wait, not first after it; the second question is answered and the line goes, before the bound} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        tacky::clock freeze
        try {
            ::t::joinOut
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            # The first question is lost: never answered.
            foreach st [::t::asked] { set ::t::answered([xsearch $st -get @id]) 1 }
            set asks {}
            foreach step {4000 2000 5000 10000} {
                tacky::clock advance $step
                ::t::settle
                lappend asks [llength [::t::asked]]
                foreach st [::t::asked] { set ::t::answered([xsearch $st -get @id]) 1 }
            }
            c message send -chat $::t::ROOM?join -body "XYZZY-line two"
            ::t::settle
            tacky::clock advance 3000
            ::t::settle
            set before [list [::t::state XYZZY-line] [llength [::t::toRoom]]]
            # One of the questions is answered after all.
            array unset ::t::answered *
            ::t::plainSays $::t::PRIVATE
        } finally {
            tacky::clock thaw -drop
        }
        list $asks $before [::t::sealed] [::t::wire] [lsort -unique [lmap r [::t::rows] { dict get $r fail_reason }]]
    } -result {{0 1 1 1} {{pending omemo {}} 0} 2 {{} {}} {{}}}

test room-unheard-asked-at-once-when-the-room-lets-us-in {the room's disco#info was lost while the join was out; a line waits; the room lets us in: it is asked again in that turn, answers, and the line goes} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        foreach st [::t::asked] { set ::t::answered([xsearch $st -get @id]) 1 }
        ::t::joinIn
        set asked [llength [::t::asked]]
        ::t::plainSays $::t::PRIVATE
        list $asked [::t::sealed] [::t::wire]
    } -result {1 1 {{} {}}}

# -- a room's own address --------------------------------------------------------------

test room-unheard-a-room-s-bare-address-is-refused-as-a-chat {what is written to the bare address of a room known by its bookmark, its membership, its record as a channel or what it said of itself is refused with words that name the chat, <room>?join, a line, a file, an album, a card, a forward, and an edit or a reaction in a chat that was kept under it; no row, no stanza. omemo chat_state of the bare address answers as the room's chat. A person at the same domain, a contact kept in the roster though a room's list names them, a room nothing here knows, and a private chat in the room go on as before} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        set dom [jid domain $::t::ROOM]
        c mux SetMember member@$dom member
        c mux KeepChannel channel@$dom [dict create room channel@$dom kind text] omemo
        c mux KeepChannel person@$dom [dict create room other@$dom kind text] omemo
        c conn feed [j iq -type set -id r1 -to $::t::JFULL {
            j query -ns jabber:iq:roster { j item -jid person@$dom -subscription both }
        }]
        c muc KeepFeatures heard@$dom {http://jabber.org/protocol/muc muc_open}
        set f [file join /tmp room_unheard_b_[pid].png]
        set ch [open $f w]; puts -nonewline $ch data; close $ch
        set out {}
        try {
            foreach room [list $::t::ROOM member@$dom channel@$dom heard@$dom] {
                set said {}
                foreach call {
                    {c message send -chat $room -body XYZZY-line}
                    {c message send_file -chat $room -path $f}
                    {c message send_album -chat $room -files [list [dict create path $f] [dict create path $f]]}
                    {c message send_contact -jid $room -name XYZZY-card -tel +15550100}
                } {
                    catch $call err eopts
                    lappend said [string match "*$room is a room*$room?join*" $err] [dict getdef $eopts -errorcode ""]
                }
                lappend out [lsort -unique $said] [llength [c message messagestore rows $room]] \
                    [expr {[c omemo chat_state -jid $room] eq [c omemo chat_state -jid $room?join]}]
            }
            foreach chat [list bob@$dom person@$dom unknown@$dom $::t::ROOM/romeo] {
                lappend out [catch {c message send -chat $chat -body hello}] [llength [c message messagestore rows $chat]]
            }
            # A row an earlier version left in the bare address's chat, and a
            # forward to it.
            c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::t::ROOM \
                from_jid $::t::JBARE body old server_id "" own_id old1 origin_id old1 raw_xml "" server_status ""]]
            set id [row_id_of c $::t::ROOM [dict get [lindex [c message messagestore rows $::t::ROOM] 0] timestamp]]
            foreach call {
                {c message edit -chat $::t::ROOM -id $id -body XYZZY-edit}
                {c message react -chat $::t::ROOM -id $id -emoji 👍}
                {c message forward -chat $::t::ROOM -id $id -to member@$dom}
            } {
                set err ""
                catch $call err eopts
                lappend out [dict getdef $eopts -errorcode ""]
            }
        } finally { file delete $f }
        ::t::settle
        lappend out [llength [::t::toRoom]] [llength $::t::uploads]
    } -result [list {*}[lrepeat 4 {1 {TACKY_MESSAGE ROOM_ADDRESS}} 0 1] {*}[lrepeat 4 0 1] {*}[lrepeat 3 {TACKY_MESSAGE ROOM_ADDRESS}] 0 0]

# -- the user's switch comes first -----------------------------------------------------

test room-unheard-switched-off-by-the-user-goes-in-the-clear-at-once {the user's own switch for the chat is before the rule: OMEMO switched off in a room that has not said what it is, the line that waited goes in the clear and the next one too, the room still silent; a file goes up unencrypted} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "waits"
        ::t::settle
        set held [list [llength [::t::toRoom]] [c mux ModePending $::t::ROOM?join]]
        set r [c omemo set_enabled -jid $::t::ROOM -value 0]
        ::t::settle
        c message send -chat $::t::ROOM?join -body "at once"
        ::t::fileTo plain.png
        list $held $r [c mux ModePending $::t::ROOM?join] [::t::clearBodies] [::t::state waits] \
            [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] \
            [dict get [c omemo chat_state -jid $::t::ROOM] enabled]
    } -result {{0 1} 0 0 {waits {at once}} {pending {} {}} 0 0}

test room-unheard-switched-on-elsewhere-is-not-overruled-by-a-first-public-answer {the chat's switch synced from another device of ours says OMEMO on (omemo-chat/<room>), the room never heard here: a line is under OMEMO by that choice and waits; the room's first answer says it is open: the line fails, never written in the clear, and chat_state says room_was_encrypted} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c setting set -key omemo.enabled.$::t::ROOM -value 1
        ::t::up
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-line] [c mux ModePending $::t::ROOM?join]]
        ::t::plainSays $::t::PUBLIC
        ::t::joinIn
        list $held [lindex [::t::state XYZZY-line] 0] [lindex [::t::state XYZZY-line] 1] [::t::wire] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {{0 {pending omemo {}} 0} failed omemo {{} {}} room_was_encrypted}

test room-unheard-switched-on-by-hand-and-silent-fails-at-the-bound {OMEMO switched on by the user (here before, or on another device) in a room that lets us in and never says what it is: a line waits, the room asked again meanwhile, and fails room_unknown after CHANNEL_WAIT_MS of a live stream with words that name the switch; offline it waits however long; nothing leaves in the clear, also when the switch is turned off afterwards and the line retried} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c setting set -key omemo.enabled.$::t::ROOM -value 1
        tacky::clock freeze
        try {
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            tacky::clock advance 600000
            ::t::settle
            set offline [::t::state XYZZY-line]
            ::t::up
            ::t::joinOut
            ::t::joinIn
            set asked [llength [::t::asked]]
            c message send -chat $::t::ROOM?join -body "XYZZY-again"
            ::t::settle
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS - 1000}]
            ::t::settle
            set waiting [::t::state XYZZY-again]
            set asked [expr {[llength [::t::asked]] > $asked}]
            tacky::clock advance 2000
            ::t::settle
            set failed [list [::t::state XYZZY-line] [::t::state XYZZY-again]]
            set words [dict get [::t::row XYZZY-again] fail_text]
            c omemo set_enabled -jid $::t::ROOM -value 0
            c message retry -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join [dict get [::t::row XYZZY-line] timestamp]]
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        list $offline $waiting $asked $failed [string match "*did not say what it is*switched on*" $words] \
            [::t::state XYZZY-line] [::t::wire] [::t::sealed]
    } -result {{pending omemo {}} {pending omemo {}} 1 {{failed omemo room_unknown} {failed omemo room_unknown}} 1 {failed omemo encrypt} {{} {}} 0}

test room-unheard-switched-on-by-hand-goes-when-the-room-says {the same, and the room answers inside the wait that it is private: the line leaves under OMEMO; the wait does not count against a later one} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c setting set -key omemo.enabled.$::t::ROOM -value 1
        tacky::clock freeze
        try {
            ::t::up
            ::t::joinOut
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            tacky::clock advance 12000
            ::t::settle
            ::t::plainSays $::t::PRIVATE
            set sent [::t::sealed]
            tacky::clock advance 60000
            ::t::settle
            c message send -chat $::t::ROOM?join -body "XYZZY-again"
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        list $sent [::t::sealed] [::t::state XYZZY-line] [::t::state XYZZY-again] [::t::wire]
    } -result {1 2 {pending omemo {}} {pending omemo {}} {{} {}}}

test room-unheard-encrypted-here-before-is-not-overruled-by-a-first-public-answer {a room this account's store remembers as encrypted (omemo_muc encrypted/<room>, as a backup carries it) and nothing else: the line waits under OMEMO; the room says it is open: it fails, never in the clear} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c omemo NoteEncrypted $::t::ROOM
        ::t::up
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        ::t::plainSays $::t::PUBLIC
        ::t::joinIn
        list [lindex [::t::state XYZZY-line] 0] [lindex [::t::state XYZZY-line] 1] [::t::wire] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {failed omemo {{} {}} room_was_encrypted}

# -- what the host is told -------------------------------------------------------------

test room-unheard-chat-state-says-pending-and-tells-when-it-ends {chat_state of a room that has not said what it is: enabled, reason mode_pending, peer_supports unknown, so no open padlock is drawn; <ChatState> comes when the room has said} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        ::t::joinOut
        set a [c omemo chat_state -jid $::t::ROOM]
        set ::_emitted {}
        ::t::plainSays $::t::PUBLIC
        set told [lmap e $::_emitted {
            if {[lindex $e 1] ne "<ChatState>" || [dict get [lrange $e 2 end] -jid] ne $::t::ROOM} continue
            dict get [dict get [lrange $e 2 end] -state] reason
        }]
        set b [c omemo chat_state -jid $::t::ROOM]
        list [dict get $a enabled] [dict get $a reason] [dict get $a peer_supports] [lindex $told end] \
            [dict get $b enabled] [dict get $b reason] [dict getdef [c mux EncryptionOf $::t::ROOM?join] x ""]
    } -result {1 mode_pending unknown room_not_eligible 0 room_not_eligible {}}

proc ::t::statusTold {} {
    lmap e $::_emitted {
        if {[lindex $e 1] ne "<RoomStatus>" || [dict get [lrange $e 2 end] -jid] ne $::t::ROOM} continue
        set st [dict get [lrange $e 2 end] -status]
        list [dict get $st enabled] [dict get $st reasons]
    }
}

test room-unheard-room-status-says-unknown-and-is-always-told-when-it-ends {room_status of a room that has not said what it is: enabled, reasons unknown, its switch offered and no channel. <RoomStatus> is told when the room has said, private or open, when the wait ran out, and when the user switched, also where nothing else in the status changed} \
    {*}$::t::common -body {
        set out {}
        foreach how {public bound switch private} {
            ::t::people; ::t::bookmarked; ::t::up
            tacky::clock freeze
            try {
                ::t::joinOut
                ::t::joinIn
                set st [c omemo room_status -jid $::t::ROOM]
                c message send -chat $::t::ROOM?join -body "words $how"
                ::t::settle
                set ::_emitted {}
                switch -- $how {
                    private { ::t::plainSays $::t::PRIVATE }
                    public { ::t::plainSays $::t::PUBLIC }
                    bound { tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]; ::t::settle }
                    switch { c omemo set_enabled -jid $::t::ROOM -value 0; ::t::settle }
                }
            } finally {
                tacky::clock thaw -drop
            }
            lappend out [list [dict get $st enabled] [dict get $st reasons] [dict get $st offered] [dict get $st channel]] \
                [lindex [::t::statusTold] end]
            c setting set -key omemo.enabled.$::t::ROOM -value ""
            c conn fire_disconnect "link lost"
            ::t::settle
            c muc leave -jid $::t::ROOM
            c muc ForgetFeatures $::t::ROOM
            c conn clear
        }
        set out
    } -result {{1 unknown 1 0} {0 {not_members_only anonymous}} {1 unknown 1 0} {1 unknown} {1 unknown 1 0} {0 unknown} {1 unknown 1 0} {1 {}}}

# The row that says $body as a host is given it, and what the wire makes
# of its `encryption`.
proc ::t::shown {body} {
    variable ROOM
    set r [row $body]
    set m [lindex [c message messagestore get ids $ROOM?join [list [dict get $r timestamp]]] 0]
    set json [::tacky::core::wire::ToJson {} $m {dict {}}]
    list [dict get $m encryption] [dict getdef $m encryption_shown -] \
        [regexp -inline {"encryption":"[a-z]*"} $json] [string match *encryption_shown* $json]
}
proc ::t::encTold {} {
    lmap e $::_emitted {
        if {[lindex $e 1] ne "<Status>" || ![dict exists [lrange $e 2 end] -encryption]} continue
        list [dict get [lrange $e 2 end] -server_status] [dict get [lrange $e 2 end] -encryption]
    }
}

test room-unheard-a-waiting-row-names-no-encryption-to-the-host {a row written while the room has not said what it is: the library keeps it stamped omemo, so that nothing of it leaves in the clear, and a host is given `encryption` `unknown` for it (no lock drawn that may never be true); when the room has said, <Status> names what it goes under, omemo in a private room and none in an open one, and the row says the same} \
    {*}$::t::common -body {
        set out {}
        foreach how {public private} {
            ::t::people; ::t::bookmarked; ::t::up
            ::t::joinOut
            ::t::joinIn
            c message send -chat $::t::ROOM?join -body "words $how"
            ::t::settle
            lappend out [::t::shown "words $how"]
            set ::_emitted {}
            ::t::plainSays [expr {$how eq "public" ? $::t::PUBLIC : $::t::PRIVATE}]
            lappend out [lindex [::t::encTold] 0] [::t::shown "words $how"]
            c conn fire_disconnect "link lost"
            ::t::settle
            c muc leave -jid $::t::ROOM
            c muc ForgetFeatures $::t::ROOM
            c conn clear
        }
        set out
    } -result {{omemo unknown {{"encryption":"unknown"}} 0} {pending {}} {{} - {{"encryption":""}} 0} {omemo unknown {{"encryption":"unknown"}} 0} {pending omemo} {omemo - {{"encryption":"omemo"}} 0}}

test room-unheard-a-row-failed-at-the-bound-is-sent-again-by-what-the-room-is {a line failed room_unknown, the room says later that it is open: the user's retry sends it in the clear as the room's lines go, not failed for good as a line written under OMEMO; in a private room the retry goes under OMEMO} \
    {*}$::t::common -body {
        set out {}
        foreach how {public private} {
            ::t::people; ::t::bookmarked; ::t::up
            tacky::clock freeze
            try {
                ::t::joinOut
                ::t::joinIn
                c message send -chat $::t::ROOM?join -body "late $how"
                ::t::settle
                tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
                ::t::settle
                set failed [::t::state "late $how"]
                array unset ::t::answered *
                ::t::plainSays [expr {$how eq "public" ? $::t::PUBLIC : $::t::PRIVATE}]
                set row [::t::row "late $how"]
                c message retry -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join [dict get $row timestamp]]
                ::t::settle
            } finally {
                tacky::clock thaw -drop
            }
            lappend out $failed [::t::clearBodies] [::t::sealed] [::t::state "late $how"]
            c conn fire_disconnect "link lost"
            ::t::settle
            c muc leave -jid $::t::ROOM
            c muc ForgetFeatures $::t::ROOM
            c conn clear
        }
        set out
    } -result {{failed omemo room_unknown} {{late public}} 0 {pending {} {}} {failed omemo room_unknown} {} 1 {pending omemo {}}}

# A line written while the switch is on, failed because the room never said what
# it is; then the room says it is open and the switch goes off: the user's plain
# retry. MUX 1: on a service known as MUX, whose rooms are waited for by another
# way, with other words. WORDS replaced meanwhile by a refused resend.
proc ::t::heldThenOpen {mux refused} {
    variable ROOM; variable PUBLIC
    people; bookmarked
    if {$mux} { c mux NoteService $ROOM }
    c setting set -key omemo.enabled.$ROOM -value 1
    up
    tacky::clock freeze
    try {
        joinOut; joinIn
        c message send -chat $ROOM?join -body "XYZZY-line"
        settle
        tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
        settle
        set out [list [state XYZZY-line]]
        set id [row_id_of c $ROOM?join [dict get [row XYZZY-line] timestamp]]
        if {$refused} {
            mock_rename ::tacky_message_sealing mustEncrypt mustEncrypt.real
            mock_proc ::tacky_message_sealing mustEncrypt {chat} { return 1 }
            c message resend -chat $ROOM?join -id $id -plaintext 1
            mock_rename ::tacky_message_sealing mustEncrypt {}
            mock_rename ::tacky_message_sealing mustEncrypt.real mustEncrypt
        }
        array unset ::t::answered *
        set ::t::SVCMUX $mux
        if {$mux} { roomSays none $PUBLIC } else { plainSays $PUBLIC }
        settle
        c omemo set_enabled -jid $ROOM -value 0
        settle
        c message retry -chat $ROOM?join -id $id
        settle
    } finally { tacky::clock thaw -drop }
    lappend out [state XYZZY-line] [clearBodies]
}
foreach {what mux refused} {
    said-by-the-room 0 0
    waited-for-as-a-mux-room 1 0
    refused-a-resend-since 0 1
} {
    test room-unheard-a-line-written-under-the-switch-stays-under-omemo-$what \
        "a line written with OMEMO switched on by the user, failed room_unknown ($what); the room open by now, the switch off: the plain retry does not send it in the clear" \
        {*}$::t::common -body [list ::t::heldThenOpen $mux $refused] \
        -result {{failed omemo room_unknown} {failed omemo encrypt} {}}
}

# Two lines into a MUX room that has not said what it is, OMEMO switched on by the
# user between them and off again AFTER or BEFORE the room says it is open; WAIT 1:
# they failed room_unknown first, and are retried plainly. The switch is set as another device of ours sets it. A line goes by the
# switch of the moment it was written, whenever the switch is changed later.
proc ::t::switchedBetween {when wait} {
    variable ROOM; variable PUBLIC
    people; bookmarked
    c mux NoteService $ROOM
    up
    tacky::clock freeze
    try {
        joinOut; joinIn
        c message send -chat $ROOM?join -body "XYZZY-line off"
        settle
        tacky::clock advance 10
        c setting set -key omemo.enabled.$ROOM -value 1
        settle
        c message send -chat $ROOM?join -body "XYZZY-line on"
        settle
        if {$wait} {
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
            settle
        }
        set out [list [state "XYZZY-line off"] [state "XYZZY-line on"]]
        if {$when eq "before"} { c setting set -key omemo.enabled.$ROOM -value 0; settle }
        array unset ::t::answered *
        set ::t::SVCMUX 1
        roomSays none $PUBLIC
        settle
        if {$when eq "after"} { c setting set -key omemo.enabled.$ROOM -value 0; settle }
        foreach w {off on} {
            if {[lindex [state "XYZZY-line $w"] 0] ne "failed"} continue
            c message retry -chat $ROOM?join -id [row_id_of c $ROOM?join [dict get [row "XYZZY-line $w"] timestamp]]
            settle
        }
    } finally { tacky::clock thaw -drop }
    lappend out [lindex [state "XYZZY-line off"] 1] [state "XYZZY-line on"] [clearBodies]
}
foreach when {before after} {
    test room-unheard-a-failed-line-goes-by-the-switch-of-its-own-moment-$when \
        "a line written with the switch off, one with it on, both failed room_unknown; the switch off again $when the room says it is open: retried plainly the first goes in the clear, the second stays under OMEMO" \
        {*}$::t::common -body [list ::t::switchedBetween $when 1] \
        -result [list {failed omemo room_unknown} {failed omemo room_unknown} {} {failed omemo encrypt} {{XYZZY-line off}}]
}
test room-unheard-a-waiting-line-goes-by-the-switch-of-its-own-moment \
    {the same while both still wait: the room says it is open, the switch off again by then} \
    {*}$::t::common -body { ::t::switchedBetween before 0 } \
    -result [list {pending omemo {}} {pending omemo {}} {} {failed omemo encrypt} {{XYZZY-line off}}]

# A file (or two, as an album) into a MUX room that has not said what it is, the
# switch SWITCH then; off before the room says it is open: {encrypt per upload}
# {the row} {clear bodies}.
proc ::t::fileSwitched {switch album} {
    variable ROOM; variable PUBLIC
    people; bookmarked
    c mux NoteService $ROOM
    up
    joinOut; joinIn
    # A line first, without the switch: the room's mark stands from here on.
    c message send -chat $ROOM?join -body "XYZZY-line"
    settle
    if {$switch} { c setting set -key omemo.enabled.$ROOM -value 1; settle }
    set dir [file join [::tcltest::temporaryDirectory] switched_[pid]]
    file mkdir $dir
    foreach n {1 2} { set f [open $dir/XYZZY-$n.png w]; puts -nonewline $f data$n; close $f }
    try {
        if {$album} {
            c message send_album -chat $ROOM?join -files [lmap n {1 2} { dict create path $dir/XYZZY-$n.png }]
        } else { c message send_file -chat $ROOM?join -path $dir/XYZZY-1.png }
        settle
        set out [llength $::t::uploads]
        c setting set -key omemo.enabled.$ROOM -value 0
        settle
        array unset ::t::answered *
        set ::t::SVCMUX 1
        roomSays none $PUBLIC
        settle
    } finally { file delete -force $dir }
    set r [lindex [rows] end]
    lappend out [lmap u $::t::uploads { string is true -strict [dict getdef $u -encrypt 0] }] \
        [list [dict get $r server_status] [dict get $r encryption]] [clearBodies]
}
foreach {what switch album result} {
    a-file-without-it 0 0 {0 0 {uploading {}} XYZZY-line}
    a-file 1 0 {0 1 {uploading omemo} XYZZY-line}
    an-album 1 1 {0 {1 1} {uploading omemo} XYZZY-line}
} {
    test room-unheard-an-upload-goes-by-the-switch-of-its-own-moment-$what \
        "$what written with OMEMO switched on or not, the switch off before the room says it is open: only what was written without the switch goes up without encryption" \
        {*}$::t::common -body [list ::t::fileSwitched $switch $album] -result $result
}

# A line into the room while an owner of the questions whether the room takes lines
# in the clear and whether it has said its mode fails to answer; the room said
# FEATURES first ("" for a room that has said nothing), KIND 1 with a kind of ours
# beside them: {sealed ones} {clear bodies} {the row}.
proc ::t::muxFails {features kind} {
    variable ROOM
    people; bookmarked; up
    joinOut; joinIn
    if {$features ne ""} {
        array unset ::t::answered *
        plainSays [list {*}$features {*}[if {$kind} {list https://ns.another.im/mux/0}]]
    }
    foreach q {mustSeal modeKnown modeUnsaid} {
        c ask answer $q broken {apply {{args} { error "the store is gone" }}}
    }
    try {
        catch {c message send -chat $ROOM?join -body "XYZZY-line"}
        settle
        list [sealed] [clearBodies] [lrange [state XYZZY-line] 0 1]
    } finally { c ask forget broken }
}
foreach {what features kind result} [list \
    an-open-ordinary-room-s-goes $::t::PUBLIC 0 {0 XYZZY-line {pending {}}} \
    a-private-ordinary-room-s-is-sealed $::t::PRIVATE 0 {1 {} {pending omemo}} \
    a-room-with-a-kind-of-ours-waits $::t::PUBLIC 1 {0 {} {pending {}}} \
    a-room-that-said-nothing-waits {} 0 {0 {} {pending omemo}}] {
    test room-unheard-a-line-while-mux-fails-$what \
        "nobody can say whether a room is an encrypted channel (who is asked fails): what the room itself said on this connection decides, and what is not known is held: $what" \
        {*}$::t::common -body [list ::t::muxFails $features $kind] -result $result
}

test room-unheard-notes-that-cannot-be-read-hold-the-line-and-are-read-again \
    {the store refuses the read of which rows the wait alone stamped: the plain retry holds the line under OMEMO; once it can be read the same retry goes as the open room's lines do} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::plainSays $::t::PUBLIC; ::t::joinIn
        set ts [expr {[tacky::clock microseconds] - 1000}]
        c message messagestore store [list [dict create timestamp $ts chat_jid $::t::ROOM?join \
            from_jid $::t::JBARE from_resource balcony body "XYZZY-old" server_id "" own_id n-1 origin_id n-1 \
            encryption omemo server_status failed fail_reason room_unknown fail_text "the room did not say"]]
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message_wait_stamps n-1 1]]
        set [c message lobby info vars Stamps] -
        set type [info object class [c store]]
        oo::objdefine [c store] method module_prefix {acct module args} {
            if {$module eq "message_wait_stamps"} { error "disk I/O error" }
            next $acct $module {*}$args
        }
        set raw [c message messagestore rowByOwnId $::t::ROOM?join n-1]
        set out [c message lobby stamped $raw]
        oo::objdefine [c store] deletemethod module_prefix
        lappend out [c message lobby stamped $raw]
    } -result {0 1}

test room-unheard-a-failed-line-of-an-earlier-version-is-read-by-its-words \
    {rows that failed room_unknown before this version first saw the store: one whose words name the switch stays under OMEMO, one whose words do not goes as the open room's lines do} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::plainSays $::t::PUBLIC; ::t::joinIn
        set ts [expr {[tacky::clock microseconds] - 60000000}]
        lmap {oid words} {old-1 "the room did not say, and encryption is switched on" old-2 "the room did not say"} {
            c message messagestore store [list [dict create timestamp [incr ts] chat_jid $::t::ROOM?join \
                from_jid $::t::JBARE from_resource balcony body "XYZZY-old $oid" server_id "" own_id $oid origin_id $oid \
                encryption omemo server_status failed fail_reason room_unknown fail_text $words]]
            c message retry -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join $ts]
            ::t::settle
            dict get [c message messagestore rowByOwnId $::t::ROOM?join $oid] encryption
        }
    } -result {omemo {}}

# The wait's stamp (`first`) as the store has it; the lobby's reading of it anew,
# as the next start's; a line of ours under OMEMO that no note is of, failed or
# PENDING, and what it is under after a retry or the room's word.
proc ::t::first {args} {
    foreach v $args { [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message_wait_stamps first $v]] }
    [c store] module_get_text [c account_id] message_wait_stamps first
}
proc ::t::anew {} {
    set [c message lobby info vars Stamps] -
    set [c message lobby info vars StampsUp] 0
    catch {set [c message lobby info vars StampsOwed] 0}
    c message lobby StampsRead
}
proc ::t::line {oid {status failed}} {
    set ts [tacky::clock microseconds]
    c message lobby written $::t::ROOM?join $oid omemo
    c message messagestore store [list [dict create timestamp $ts chat_jid $::t::ROOM?join \
        from_jid $::t::JBARE from_resource balcony body "XYZZY-$oid" server_id "" own_id $oid origin_id $oid \
        encryption omemo server_status $status {*}[if {$status eq "failed"} {
            list fail_reason room_unknown fail_text "the room did not say"}]]]
}
proc ::t::under {oid} { dict get [c message messagestore rowByOwnId $::t::ROOM?join $oid] encryption }
proc ::t::again {oid} {
    c message retry -chat $::t::ROOM?join -id [dict get [c message messagestore rowByOwnId $::t::ROOM?join $oid] id]
    ::t::settle
    ::t::under $oid
}
proc ::t::at {hours} { tacky::clock freeze [expr {$::t::noon + $hours * 3600000000}] }
set ::t::clocked [dict merge $::t::common [list -body {
    ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::plainSays $::t::PUBLIC; ::t::joinIn
    set ::t::noon [clock microseconds]
    try { eval $::t::steps } finally { tacky::clock thaw -drop }
}]]
foreach {name what steps result} {
    read-at-a-start {found later than now at a start: it is 0 from then on, in the store too, hours on and after another start} {
        ::t::at 0; ::t::first [expr {$::t::noon + 5 * 3600000000}]; ::t::anew
        set out [::t::first]
        ::t::line n1
        ::t::at 6; ::t::anew
        lappend out [::t::again n1] [::t::first]
    } {0 omemo 0}
    clock-set-as-it-runs {the clock set back while the program runs, a line written, and nothing asked until hours later} {
        ::t::at 5; ::t::first [expr {$::t::noon + 5 * 3600000000}]; ::t::anew
        ::t::at 0; ::t::line n1
        ::t::at 6
        set out [::t::again n1]
        ::t::anew
        lappend out [::t::again n1] [::t::first]
    } {omemo omemo 0}
    lines-that-wait {lines that wait for the room's word stay as they were written when it comes} {
        ::t::at 5; ::t::first [expr {$::t::noon + 5 * 3600000000}]; ::t::anew
        ::t::at 0; ::t::line n1 pending
        ::t::at 6
        c message lobby mark $::t::ROOM?join [expr {$::t::noon - 1000000}]
        c message lobby rejudge $::t::ROOM?join
        ::t::settle
        list [::t::under n1] [::t::first]
    } {omemo 0}
    store-that-refuses {the store refuses it at first: it holds in memory, and is stored with the next line} {
        ::t::at 0; ::t::first [expr {$::t::noon + 5 * 3600000000}]
        oo::objdefine [c store] method commit {ops} { error "disk I/O error" }
        ::t::anew
        oo::objdefine [c store] deletemethod commit
        set out [expr {[::t::first] > $::t::noon}]
        ::t::line n1
        lappend out [::t::first]
        ::t::at 6
        lappend out [::t::again n1]
    } {1 0 omemo}
    not-later {one that is not later stays, and a failed line of an earlier version goes as the open room's lines do, hours on and after another start as well} {
        ::t::at -1; ::t::line old1; ::t::line old2; ::t::line old3
        [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] message_wait_stamps first]]
        ::t::at 0; ::t::anew
        set out [::t::again old1]
        lappend out [::t::again old1]
        ::t::line n1
        ::t::at 6
        lappend out [::t::again old2]
        ::t::anew
        lappend out [::t::again old3] [::t::again n1] [expr {[::t::first] == $::t::noon}]
    } {{} {} {} omemo 1}
} {
    test room-unheard-the-wait-s-stamp-is-never-later-than-now-$name $what {*}[dict replace $::t::clocked \
        -body [string map [list {$::t::steps} [list $steps]] [dict get $::t::clocked -body]]] -result $result
}

test room-unheard-chat-state-and-room-status-say-the-same-of-a-pending-room {a room whose features are kept (members-only, addresses shown) on a service known as MUX, its lobby's mode not said yet (a restored store, an update): pending. chat_state says mode_pending with peer_supports unknown and room_status has the reason unknown and is not eligible, both, by the bare address and by the chat's; a line waits. When the room has said, both say what it is} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c muc KeepFeatures $::t::ROOM $::t::PRIVATE
        c mux NoteService $::t::ROOM
        ::t::up
        set out {}
        foreach jid [list $::t::ROOM $::t::ROOM?join] {
            set st [c omemo chat_state -jid $jid]
            set rs [c omemo room_status -jid $jid]
            lappend out [list [dict get $st enabled] [dict get $st reason] [dict get $st peer_supports] \
                [dict get $rs enabled] [dict get $rs reasons] [dict get $rs eligible]]
        }
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        lappend out [c mux ModePending $::t::ROOM?join] [llength [::t::toRoom]]
        set ::t::SVCMUX 1
        ::t::roomSays omemo $::t::PRIVATE
        ::t::joinIn
        set st [c omemo chat_state -jid $::t::ROOM]
        set rs [c omemo room_status -jid $::t::ROOM]
        lappend out [list [dict get $st reason] [dict get $st peer_supports] [dict get $rs reasons] [dict get $rs eligible]] \
            [::t::sealed] [::t::wire]
    } -result {{1 mode_pending unknown 1 unknown 0} {1 mode_pending unknown 1 unknown 0} 1 0 {channel yes {} 1} 1 {{} {}}}

test room-unheard-a-channel-known-from-a-listing-alone-is-held {an address that a room's listing names as its channel, made in the clear, and that has never said what it is itself: whoever fills a room's node could name any address so. Kept as a clear channel, it takes nothing until its own disco#info has said; then, a private room in truth, the line goes under OMEMO} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        c mux KeepChannel $::t::ROOM [dict create room hall@[jid domain $::t::ROOM] kind text \
            requires [list $::tacky::mux::NS_CLEAR]]
        set known [list [c mux IsClearChannel $::t::ROOM] [c mux ModePending $::t::ROOM?join] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]]
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::fileTo XYZZY-file.png
        ::t::settle
        set held [list [llength [::t::toRoom]] [llength $::t::uploads]]
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        list $known $held [::t::clearBodies] [::t::wire] [::t::sealed] [::t::state XYZZY-line] \
            [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] [c mux IsClearChannel $::t::ROOM]
    } -result {{1 1 mode_pending} {0 0} {} {{} {}} 1 {pending omemo {}} 1 0}

# -- no slower than before ----------------------------------------------------------------

test room-unheard-public-room-first-line-is-no-slower {a public room joined for the first time: its disco#info comes with the join. A line written once we are in is on the wire before `send` returns; one written while the join is out is written in the turn the room lets us in, no timer between (the clock stands still)} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up
        tacky::clock freeze
        try {
            ::t::joinOut
            c message send -chat $::t::ROOM?join -body "while joining"
            ::t::settle
            set before [llength [::t::toRoom]]
            ::t::plainSays $::t::PUBLIC
            ::t::joinIn
            set joining [::t::clearBodies]
            c message send -chat $::t::ROOM?join -body "once in"
            set atOnce [::t::clearBodies]
        } finally {
            tacky::clock thaw -drop
        }
        list $before $joining $atOnce
    } -result {0 {{while joining}} {{while joining} {once in}}}

test room-unheard-a-room-heard-before-waits-for-nothing {a room whose features this device kept from before (or a restored store did): a private one is not pending at any time; an open one is while the join's one question is out (it may have changed while we were away), and takes the line in the clear in the turn of the answer, an error too} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c muc KeepFeatures $::t::ROOM $::t::PUBLIC
        set out [c mux ModePending $::t::ROOM?join]
        ::t::up
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "kept words"
        ::t::joinIn
        lappend out [c mux ModePending $::t::ROOM?join] [::t::clearBodies]
        ::t::roomRefuses remote-server-timeout wait
        lappend out [c mux ModePending $::t::ROOM?join] [::t::clearBodies] \
            [dict get [c omemo chat_state -jid $::t::ROOM] reason]
        c muc CleanupRoom $::t::ROOM
        c muc KeepFeatures $::t::ROOM $::t::PRIVATE
        lappend out [c mux ModePending $::t::ROOM?join]
        ::t::joinOut
        lappend out [c mux ModePending $::t::ROOM?join]
    } -result {0 1 {} 0 {{kept words}} room_not_eligible 0 0}

# -- a row is judged when it leaves ---------------------------------------------------------

test room-unheard-row-left-in-the-clear-by-an-older-version-leaves-encrypted {a row an older version left pending, stamped in the clear, for a private room never heard here: on the next connection it waits while the room is silent, and when the room has said it leaves under OMEMO, its stamp with it and told} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        set oid [::t::oldClearRow "XYZZY-old"]
        ::t::up
        ::t::joinOut
        ::t::again $oid
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-old]]
        set ::_emitted {}
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        set told [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || [dict getdef [lrange $e 2 end] -encryption x] ne "omemo"} continue
            dict get [lrange $e 2 end] -server_status
        }]
        list $held [::t::sealed] [::t::state XYZZY-old] [::t::wire] [lindex $told 0]
    } -result {{0 {pending {} {}}} 1 {pending omemo {}} {{} {}} pending}

test room-unheard-row-written-for-a-room-known-as-public-leaves-by-what-the-room-is-then {a room this device knew as open, private now: a line written before the join waits for the join, held as one of a room that has not said; the room says at the join that it is members-only and shows every address: the line is judged when it leaves, and leaves under OMEMO} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        c muc KeepFeatures $::t::ROOM $::t::PUBLIC
        ::t::up
        ::t::joinOut
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-line]]
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        list $held [::t::sealed] [::t::state XYZZY-line] [::t::wire]
    } -result {{0 {pending omemo {}}} 1 {pending omemo {}} {{} {}}}

test room-unheard-old-session-s-clear-line-is-made-again {a line the old session wrote in the clear, handed back on a fresh stream, for a room that is private by what it says now: not written again as it was, made again under OMEMO} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        set oid [::t::oldClearRow "XYZZY-again"]
        ::t::up
        ::t::joinOut
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        set took [c message PmReplay [j message -to $::t::ROOM -type groupchat -id $oid { j body -body "XYZZY-again" }]]
        ::t::settle
        list $took [::t::sealed] [::t::state XYZZY-again] [::t::wire]
    } -result {1 1 {pending omemo {}} {{} {}}}

test room-unheard-row-whose-file-went-up-in-the-clear-fails-with-a-word {a pending row stamped in the clear that carries a file already uploaded without encryption, for a room that encrypts now: its link is not sent, in the clear or sealed; the row fails with words that say to send the file again} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked
        set oid old-file
        c message messagestore store [list [dict create \
            timestamp [expr {[tacky::clock microseconds] - 60000000}] chat_jid $::t::ROOM?join \
            from_jid $::t::JBARE from_resource balcony body "https://upload.capulet.lit/a/XYZZY-file.png" \
            server_id "" own_id $oid origin_id $oid encryption "" server_status pending \
            attachments [list [dict create url https://upload.capulet.lit/a/XYZZY-file.png name XYZZY-file.png size 4 mime image/png]]]]
        ::t::up
        ::t::joinOut
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        ::t::again $oid
        set row [c message messagestore rowByOwnId $::t::ROOM?join $oid]
        list [dict get $row server_status] [dict get $row fail_reason] \
            [string match "*send it again*" [dict get $row fail_text]] [llength [::t::toRoom]] [::t::wire]
    } -result {failed encrypt 1 0 {{} {}}}

test room-unheard-resend-without-encryption-is-still-the-user-s {`resend -plaintext 1` of a failed row in a room where OMEMO is on stays the one way to the clear: the row leaves as a body, not made again under OMEMO} \
    {*}$::t::common -body {
        ::t::bookmarked; ::t::up
        set ::t::MEMBERS [list $::t::JBARE owner $::t::ROMEO member]
        ::t::joinOut
        ::t::plainSays $::t::PRIVATE
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "for nobody's keys"
        ::t::settle
        tacky::clock freeze
        try {
            tacky::clock advance 600000
            ::t::settle
        } finally { tacky::clock thaw -drop }
        set row [::t::row "for nobody's keys"]
        set before [list [dict get $row encryption] [llength [::t::clearBodies]]]
        c message resend -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join [dict get $row timestamp]] -plaintext 1
        ::t::settle
        list $before [::t::clearBodies] [lindex [::t::state "for nobody's keys"] 1]
    } -result {{omemo 0} {{for nobody's keys}} {}}

cleanupTests

# -- an open room that may be a private one now ------------------------------------

# In an open room this device knows; its configuration changes ($by: ours,
# the submit out; theirs, a 104), and everything a host sends then leaves
# nothing with content before the room has said what it is. The same words
# go before it, for what points at a message. {wire while it says} {uploads
# begun, slots given} and what is on the wire once it said $says.
proc ::t::window {by says} {
    variable PRIVATE; variable PUBLIC; variable ROOM
    people
    bookmarked
    up
    joinOut
    plainSays $PUBLIC
    joinIn
    c message send -chat $ROOM?join -body "an open word"
    settle
    # The room shows it, so a change of it is a stanza of its own.
    set s [lindex [toRoom] end]
    c conn feed [j message -type groupchat -from $ROOM/juliet -id [xsearch $s -get @id] {
        j body -body "an open word"
        j origin-id -ns urn:xmpp:sid:0 -id [xsearch $s -get @id]
        j stanza-id -ns urn:xmpp:sid:0 -id srv-1 -by $ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet
    }]
    settle
    c conn clear
    set ::t::uploads {}
    if {$by eq "ours"} {
        c muc set_config -jid $ROOM -form {type submit fields {
            {var muc#roomconfig_membersonly type boolean value 1} {var muc#roomconfig_whois type list-single value anyone}}}
    } else {
        c conn feed [j message -type groupchat -from $ROOM {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
    }
    everything window
    set out [list [wire] [llength $::t::uploads] [llength $::t::slots]]
    if {$by eq "ours"} {
        foreach st [c conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/muc#owner] eq ""} continue
            c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id]]
        }
    }
    plainSays [expr {$says eq "private" ? $PRIVATE : $PUBLIC}]
    settle
    return $out
}

foreach by {ours theirs} {
    test room-unheard-open-room-made-private-$by "an open room is made private (by: $by): from then until it has said what it is now, a line, a correction, a reaction, a retraction, a file, an album, a place, a poll, an app's update, a pin leave nothing with content and no upload begins; it says private: all go under OMEMO, the files up encrypted" \
        {*}$::t::common -body {
            set out [::t::window $by private]
            list $out [::t::wire] [expr {[llength [::t::sealedIds]] >= 6}] \
                [lsort -unique [lmap u $::t::uploads { string is true -strict [dict getdef $u -encrypt 0] }]] \
                [expr {[llength $::t::uploads] > 0}]
        } -result {{{{} {}} 0 0} {{} {}} 1 1 1}
}

test room-unheard-open-room-changed-and-still-open {the configuration of an open room changes (a 104) and it is open all the same: what was sent meanwhile goes in the clear, and no row fails for it} \
    {*}$::t::common -body {
        set out [::t::window theirs open]
        list $out [llength [::t::sealedIds]] \
            [expr {"XYZZY-line said window" in [::t::clearBodies]}] \
            [lsort -unique [lmap u $::t::uploads {
                if {[dict get $u -id] == -7} continue; string is true -strict [dict getdef $u -encrypt 0] }]] \
            [lsort -unique [lmap r [::t::rows] { dict get $r encryption }]] \
            [expr {"room_unknown" in [lmap r [::t::rows] { dict get $r fail_reason }]}]
    } -result {{{{} {}} 0 0} 0 1 0 {{}} 0}

# romeo's room followed over MUC/Sub alone, never joined here, saying it is
# private. Its events, and the answers to our questions but its lists.
proc ::t::followed {features} {
    variable ROOM
    people; up
    c mucsub subscribe -jid $ROOM -nick juliet
    foreach st [c conn get_written] {
        if {[xsearch $st subscribe -ns urn:xmpp:mucsub:0] eq ""} continue
        c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] { j #as-is [xsearch $st subscribe -ns urn:xmpp:mucsub:0 -get node] }]
    }
    set word [j message -type groupchat -from $ROOM/romeo -id r1 { j body -body "a word" }]
    c conn feed [j message -from $ROOM {
        j event -ns http://jabber.org/protocol/pubsub#event { j items -node urn:xmpp:mucsub:nodes:messages { j item -id 1 { j #as-is $word } } }
    }]
    settle; plainSays $features; settle
}

test room-unheard-line-to-a-followed-private-room {a private room followed over MUC/Sub alone: a line there asks who is on its lists and goes to them, encrypted; a member taken off since gets no key of the next one} \
    {*}$::t::common -body {
        set ROOM $::t::ROOM
        ::t::followed $::t::PRIVATE
        c conn clear
        c message send -chat $ROOM?join -body "XYZZY-line"
        ::t::settle; ::t::settle
        set out [list [::t::wire] [::t::sealed] [lindex [::t::state XYZZY-line] 1]]
        set keyed {{} { lsort -unique [lmap k [xsearch [lindex [::t::toRoom] end] encrypted header keys] { xsearch $k -get @jid }] }}
        lappend out [expr {$::t::ROMEO in [apply $keyed]}]
        set ::t::MEMBERS [list $::t::JBARE owner]
        set was $::tacky_muc::MEMBERS_AGAIN_MS
        set ::tacky_muc::MEMBERS_AGAIN_MS 0
        c conn clear
        c message send -chat $ROOM?join -body "XYZZY-again"
        set ::tacky_muc::MEMBERS_AGAIN_MS $was
        ::t::settle; ::t::settle
        lappend out [::t::wire] [expr {$::t::ROMEO in [apply $keyed]}]
    } -result {{{} {}} 1 omemo 1 {{} {}} 0}

foreach joins {1 0} {
    test room-unheard-line-to-a-followed-room-with-no-occupant-ids-$joins "the same room, stamping no occupant ids, where nobody could tell who wrote from outside: the line waits; it goes once we are in it (1), or fails and says to join (0), and never leaves before" \
        {*}$::t::common -body [string map [list %J $joins] {
            set ROOM $::t::ROOM
            set was $::xmpp::client::omemo::CHANNEL_WAIT_MS
            set ::xmpp::client::omemo::CHANNEL_WAIT_MS 600
            try {
                ::t::followed [lsearch -all -inline -not -exact $::t::PRIVATE urn:xmpp:occupant-id:0]
                c conn clear
                c message send -chat $ROOM?join -body "XYZZY-line"
                ::t::settle; ::t::settle
                set out [list [lindex [::t::state XYZZY-line] 0] [::t::sealed] [::t::wire]]
                if {%J} {
                    c muc join -jid $ROOM -nick juliet
                    ::t::plainSays [lsearch -all -inline -not -exact $::t::PRIVATE urn:xmpp:occupant-id:0]
                    ::t::joinIn
                } else {
                    after 900 {set ::t::waited 1}; vwait ::t::waited
                }
                ::t::settle; ::t::settle
                lappend out [lindex [::t::state XYZZY-line] 0] [::t::sealed]
                lappend out [string match "*join the room to write*" $::_emitted]
            } finally { set ::xmpp::client::omemo::CHANNEL_WAIT_MS $was }
        }] -result [list pending 0 {{} {}} {*}[if {$joins} {list pending 1 0} else {list failed 0 1}]]
}

test room-unheard-line-to-a-followed-room-that-keeps-its-lists {the same, the room refusing its lists to who is not in it: the line fails with the reason in time, never in the clear and not left waiting without a word} \
    {*}$::t::common -body {
        set ROOM $::t::ROOM
        set was $::xmpp::client::omemo::CHANNEL_WAIT_MS
        set ::xmpp::client::omemo::CHANNEL_WAIT_MS 300
        rename ::t::answerAdmin ::t::answerAdmin.real
        proc ::t::answerAdmin {} {
            set n 0
            foreach s [c conn get_written] {
                set id [xsearch $s -get @id]
                if {[info exists ::t::answered($id)] || [xsearch $s query -ns http://jabber.org/protocol/muc#admin] eq ""} continue
                set ::t::answered($id) 1
                incr n
                c conn feed [j iq -type error -id $id -from $::t::ROOM { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }]
            }
            return $n
        }
        try {
            ::t::followed $::t::PRIVATE
            c conn clear
            c message send -chat $ROOM?join -body "XYZZY-line"
            ::t::settle
            set out [list [lindex [::t::state XYZZY-line] 0]]
            after 600 {set ::t::waited 1}; vwait ::t::waited
            ::t::settle
            lappend out {*}[::t::state XYZZY-line] [::t::wire]
        } finally {
            rename ::t::answerAdmin {}
            rename ::t::answerAdmin.real ::t::answerAdmin
            set ::xmpp::client::omemo::CHANNEL_WAIT_MS $was
        }
    } -match glob -result {pending failed omemo * {{} {}}}

foreach {says enc} {private 1 open 0} {
    test room-unheard-followed-room-changes-$says "an open room followed over MUC/Sub alone, never joined here: on its 104 a line and a file wait until it has said what it is; it says $says: they go by that" \
        {*}$::t::common -body {
            set ROOM $::t::ROOM
            ::t::people; ::t::up
            c mucsub subscribe -jid $ROOM -nick juliet
            foreach st [c conn get_written] {
                if {[xsearch $st subscribe -ns urn:xmpp:mucsub:0] eq ""} continue
                c conn feed [j iq -type result -from $ROOM -id [xsearch $st -get @id] { j #as-is [xsearch $st subscribe -ns urn:xmpp:mucsub:0 -get node] }]
            }
            set event {{node child} { c conn feed [j message -from $::t::ROOM {
                j event -ns http://jabber.org/protocol/pubsub#event { j items -node urn:xmpp:mucsub:nodes:$node { j item -id 1 { j #as-is $child } } }
            }] }}
            apply $event messages [j message -type groupchat -from $ROOM/romeo -id r1 { j body -body "an open word" }]
            ::t::settle; ::t::plainSays $::t::PUBLIC; ::t::settle
            set before [c muc Heard $ROOM]
            c conn clear
            apply $event config [j message -type groupchat -from $ROOM {
                j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
            }]
            set ::t::uploads {}
            ::t::fileTo XYZZY-file.png
            c message send -chat $ROOM?join -body "XYZZY-line"
            ::t::settle
            set held [list [::t::wire] [llength $::t::uploads] [c muc Restating $ROOM]]
            ::t::plainSays [set ::t::[expr {$says eq "private" ? "PRIVATE" : "PUBLIC"}]]
            ::t::settle; ::t::settle
            list $before $held [c muc Restating $ROOM] \
                [lmap u $::t::uploads { string is true -strict [dict getdef $u -encrypt 0] }] \
                [expr {"XYZZY-line" in [::t::clearBodies]}]
        } -result [list 1 {{{} {}} 0 1} 0 $enc [expr {!$enc}]]
}

# Every archive asked is empty: the chats' catch-ups are over.
proc ::t::archivesOver {} {
    set done {}
    for {set i 0} {$i < 5} {incr i} {
        foreach st [c conn get_written] {
            set id [xsearch $st -get @id]
            if {[xsearch $st query -ns urn:xmpp:mam:2] eq "" || $id in $done} continue
            lappend done $id
            c conn feed [j iq -type result -id $id -from [xsearch $st -get @to] {
                j fin -ns urn:xmpp:mam:2 -complete true { j set -ns http://jabber.org/protocol/rsm { j count -body 0 } }
            }]
        }
        settle
    }
}

foreach {says how} {private sealed open clear} {
    test room-unheard-change-of-a-sent-line-waits-$says "a line of ours stands in an open room; on a 104 it is corrected and reacted to, another is taken back: nothing of it leaves before the room has said; it says $says: each goes, $how, and a line written after them" \
        {*}$::t::common -body {
            set ROOM $::t::ROOM
            ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::plainSays $::t::PUBLIC; ::t::joinIn
            c conn feed [j message -type groupchat -from $ROOM { j subject }]
            ::t::archivesOver
            foreach b {one two} {
                c message send -chat $ROOM?join -body "word $b"
                ::t::settle
                set id [xsearch [lindex [::t::toRoom] end] -get @id]
                c conn feed [j message -type groupchat -from $ROOM/juliet -id $id {
                    j body -body "word $b"
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                    j stanza-id -ns urn:xmpp:sid:0 -id srv-$b -by $ROOM
                    j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet
                }]
                ::t::settle
            }
            c conn clear
            c conn feed [j message -type groupchat -from $ROOM {
                j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
            }]
            foreach {b do} {one {edit -body "XYZZY-edit"} one {react -emoji 👍} two retract} {
                c message [lindex $do 0] -chat $ROOM?join {*}[lrange $do 1 end] \
                    -id [row_id_of c $ROOM?join [dict get [lindex [::t::rows] [expr {$b eq "two"}]] timestamp]]
            }
            c message send -chat $ROOM?join -body "XYZZY-line"
            ::t::settle
            set held [llength [::t::toRoom]]
            ::t::plainSays [set ::t::[expr {$says eq "private" ? "PRIVATE" : "PUBLIC"}]]
            ::t::settle
            list $held [lmap s [::t::toRoom] {
                if {[llength [xsearch $s encrypted]]} { string cat sealed } else {
                    lindex [lmap n [dict get $s children] {
                        if {[dict get $n tag] ni {body replace reactions retract}} continue
                        dict get $n tag }] 0 }
            }]
        } -result [list 0 [expr {$how eq "sealed" ? {sealed sealed sealed sealed} : {replace reactions retract body}}]]
}

# A file's upload already on its way when the room changes: $says, then its end.
proc ::t::uploadCrosses {says early} {
    variable PRIVATE; variable PUBLIC; variable ROOM
    people; bookmarked; up; joinOut; plainSays $PUBLIC; joinIn
    fileTo XYZZY-file.png
    set u [lindex $::t::uploads end]
    c conn feed [j message -type groupchat -from $ROOM {
        j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
    }]
    set done [list {*}[dict get $u -command] https://up.example/XYZZY-file.png]
    if {$early} { {*}$done; settle }
    set held [list [string is true -strict [dict get $u -encrypt]] [lindex [wire] 0]]
    plainSays [expr {$says eq "private" ? $PRIVATE : $PUBLIC}]
    if {!$early} { {*}$done; settle }
    set r [lindex [rows] end]
    list {*}$held [dict get $r server_status] [dict get $r fail_reason] [clearBodies]
}

test room-unheard-upload-in-the-clear-crosses-the-change {a file going up in the clear when its open room changes, its upload over before the room has said; it says private: the link is told to nobody and the row fails} \
    {*}$::t::common -body {
        ::t::uploadCrosses private 1
    } -result {0 {} failed upload {}}
test room-unheard-upload-in-the-clear-ends-after-the-change {the same, the upload over once the room has said that it is private} \
    {*}$::t::common -body { ::t::uploadCrosses private 0 } -result {0 {} failed upload {}}
test room-unheard-upload-in-the-clear-of-a-room-still-open {the same, the room open all the same: the link goes} \
    {*}$::t::common -body { ::t::uploadCrosses open 1 } -result {0 {} pending {} https://up.example/XYZZY-file.png}

proc ::t::says104 {} {
    variable ROOM
    c conn feed [j message -type groupchat -from $ROOM {
        j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
    }]
}
proc ::t::inOpen {} {
    people; bookmarked; up; joinOut; plainSays $::t::PUBLIC; joinIn
}

test room-unheard-album-sources-of-a-room-private-now {an album announced in an open room, the room private before its reflection: no link of its files is told in the clear, the row fails with a word} \
    {*}$::t::common -body {
    ::t::inOpen
    c conn clear
    set h [binary encode base64 [string repeat A 32]]
    c message send_album -chat $::t::ROOM?join -files [list \
        [dict create url https://up.example/one.png name one.png size 1 mime image/png hash $h] \
        [dict create url https://up.example/two.png name two.png size 1 mime image/png hash $h]]
    ::t::settle
    set a [lindex [::t::toRoom] end]
    ::t::says104
    ::t::plainSays $::t::PRIVATE
    ::t::settle
    c conn clear
    set id [xsearch $a -get @id]
    c conn feed [j message -type groupchat -from $::t::ROOM/juliet -id $id {
        j body -body [xsearch $a body -get body]
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j stanza-id -ns urn:xmpp:sid:0 -id srv-a -by $::t::ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-juliet
    }]
    ::t::settle
    list [::t::clearBodies] [dict get [lindex [::t::rows] 0] server_status]
} -result {{} failed}

# An album with a caption sent into an open room just after its configuration
# changed (a 104, as Prosody tells one after the answer to the submit), which
# then says SAYS ("" for nothing until the wait is over). The second file is up
# first. {uploads before the room said} {rows} {-encrypt per upload} {the rows:
# files, caption, encryption} {what the room got} {whether in the rows' order}.
proc ::t::albumAfter104 {says} {
    variable ROOM
    inOpen
    c conn clear
    if {$says eq ""} { tacky::clock freeze }
    says104
    set dir [file join [::tcltest::temporaryDirectory] album_104_[pid]]
    file mkdir $dir
    foreach n {1 2} { set f [open $dir/XYZZY-album-$n.png w]; puts -nonewline $f data$n; close $f }
    set n [llength [rows]]
    set ::t::uploads {}
    try {
        c message send_album -chat $ROOM?join -caption "XYZZY-caption" -files [list \
            [dict create path $dir/XYZZY-album-1.png] [dict create path $dir/XYZZY-album-2.png]]
        settle
        set out [list [llength $::t::uploads] [expr {[llength [rows]] - $n}]]
        if {$says eq ""} {
            tacky::clock advance $::xmpp::client::omemo::CHANNEL_WAIT_MS
            settle
            set r [lindex [rows] end]
            return [list {*}$out [llength $::t::uploads] [dict get $r server_status] [dict get $r fail_reason]]
        }
        plainSays [set ::t::$says]
        settle
        # The files one after another (an album), or both at once.
        set done 0
        while {[llength $::t::uploads] > $done} {
            set todo [lrange $::t::uploads $done end]
            set done [llength $::t::uploads]
            foreach u [lreverse $todo] {
                set url https://up.example/[file tail [dict get $u -path]]
                if {[string is true -strict [dict get $u -encrypt]]} {
                    set url "aesgcm[string range $url 5 end]#[string repeat 0a 12][string repeat 1b 32]"
                }
                {*}[dict get $u -command] $url
            }
            settle
        }
    } finally {
        file delete -force $dir
        if {$says eq ""} { tacky::clock thaw -drop }
    }
    lappend out [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]
    lappend out [lmap r [dict get [c message messagestore get latest $ROOM?join] messages] {
        if {[dict getdef $r content type ""] ne "media"} continue
        list [lmap a [dict get $r content attachments] { file tail [lindex [split [dict get $a url] #] 0] }] \
            [dict get $r content caption] [dict get $r encryption]
    }]
    lappend out [lmap m [toRoom] {
        expr {[llength [xsearch $m encrypted]] ? "sealed" : [llength [xsearch $m file-sharing -ns urn:xmpp:sfs:0]]}
    }]
    # The messages are the rows' own, in the rows' order.
    lappend out [expr {[lmap m [toRoom] { xsearch $m -get @id }]
        eq [lmap r [lrange [rows] $n end] { dict get $r own_id }]}]
}
test room-unheard-album-right-after-a-change-open {an album sent right after an open room's configuration changed waits for its word: nothing goes up; still open, it is one row and one announcement of both files} \
    {*}$::t::common -body { ::t::albumAfter104 PUBLIC } \
    -result {0 1 {0 0} {{{XYZZY-album-1.png XYZZY-album-2.png} XYZZY-caption {}}} 2 1}
test room-unheard-album-right-after-a-change-private {the same, the room private now: everything goes encrypted, the first file's message first though the second was up before it} \
    {*}$::t::common -body { ::t::albumAfter104 PRIVATE } \
    -result {0 1 {1 1} {{XYZZY-album-1.png {} omemo} {XYZZY-album-2.png XYZZY-caption omemo}} {sealed sealed} 1}
test room-unheard-album-right-after-a-change-silent {the same, the room says nothing: after the bound of that wait the row fails, room_unknown, and nothing went up} \
    {*}$::t::common -body { ::t::albumAfter104 "" } -result {0 1 0 failed room_unknown}

test room-unheard-album-crosses-the-change {an album whose first file is up in the clear when its open room changes: the second does not begin before the room has said, nor after it said private; the row fails, no link told} \
    {*}$::t::common -body {
        ::t::inOpen
        set dir [file join /tmp room_unheard_c_[pid]]
        file mkdir $dir
        foreach n {1 2} { set f [open $dir/XYZZY-album-$n.png w]; puts -nonewline $f data$n; close $f }
        try {
            c message send_album -chat $::t::ROOM?join -files [list \
                [dict create path $dir/XYZZY-album-1.png] [dict create path $dir/XYZZY-album-2.png]]
            ::t::settle
            ::t::says104
            {*}[dict get [lindex $::t::uploads 0] -command] https://up.example/one.png
            ::t::settle
            set held [llength $::t::uploads]
            ::t::plainSays $::t::PRIVATE
        } finally { file delete -force $dir }
        set r [lindex [::t::rows] end]
        list $held [llength $::t::uploads] [dict get $r server_status] [dict get $r fail_reason] [llength [::t::toRoom]]
    } -result {1 1 failed upload 0}

test room-unheard-failed-upload-retried-in-a-room-private-now {a file whose upload in the clear failed in an open room, tried again once the room is private: it goes up encrypted, its row under OMEMO} \
    {*}$::t::common -body {
        ::t::inOpen
        set dir [file join /tmp room_unheard_r_[pid]]
        file mkdir $dir
        set f [open $dir/XYZZY-file.png w]; puts -nonewline $f data; close $f
        try {
            c message send_file -chat $::t::ROOM?join -path $dir/XYZZY-file.png
            ::t::settle
            {*}[dict get [lindex $::t::uploads 0] -onerror] "the server is away"
            ::t::says104
            ::t::plainSays $::t::PRIVATE
            set ts [dict get [lindex [::t::rows] end] timestamp]
            c message retry_upload -chat $::t::ROOM?join -id [row_id_of c $::t::ROOM?join $ts]
            ::t::settle
        } finally { file delete -force $dir }
        list [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] \
            [dict get [lindex [::t::rows] end] encryption]
    } -result {{0 1} omemo}

test room-unheard-forwarded-file-crosses-the-change {a forwarded file's copy in the clear, on disk or up when its open room changes: nothing more of it goes before the room has said; private: the row fails, no link told and no copy put up} \
    {*}$::t::common -body {
        ::t::inOpen
        set out {}
        ::t::says104
        foreach what {OnForwardFetched OnForwardUploaded} {
            set oid fwd-$what
            set ts [tacky::clock microseconds]
            c message messagestore store [list [dict create timestamp $ts chat_jid $::t::ROOM?join \
                from_jid $::t::JBARE from_resource balcony body "" server_id "" own_id $oid origin_id $oid \
                attachments {{url {} name XYZZY-file.png mime image/png}} encryption "" server_status uploading]]
            c message $what $::t::ROOM?join $oid $ts \
                {url {} name XYZZY-file.png mime image/png} {} "" https://up.example/f.png
            lappend out [dict get [c message messagestore rowByOwnId $::t::ROOM?join $oid] server_status]
        }
        ::t::plainSays $::t::PRIVATE
        lappend out {*}[lmap r [::t::rows] { dict get $r server_status }] [llength $::t::uploads] [llength [::t::toRoom]]
    } -result {uploading uploading failed failed 0 0}

test room-unheard-clear-lobby-made-private-is-waited-for {a MUX room whose lobby is in the clear, open, known as such: its privacy decides on OMEMO as in any room, so on a 104 a line waits, and goes under OMEMO when the room says members-only with its addresses shown} \
    {*}$::t::common -body {
        set ::t::SVCMUX 1
        ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::roomSays none $::t::PUBLIC; ::t::joinIn
        set before [list [c mux EncryptionOf $::t::ROOM?join] [c mux ModePending $::t::ROOM?join]]
        ::t::says104
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::fileTo XYZZY-file.png
        ::t::settle
        set held [list [c mux ModePending $::t::ROOM?join] [llength [::t::toRoom]] [llength $::t::uploads]]
        ::t::roomSays none $::t::PRIVATE
        ::t::settle
        list $before $held [::t::sealed] [::t::clearBodies] \
            [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]
    } -result {{none 0} {1 0 0} 1 {} 1}

# -- no word of the room is no "still open" ------------------------------------------

foreach condition {remote-server-timeout forbidden item-not-found service-unavailable} {
    test room-unheard-changed-room-answers-$condition "an open room changes (104) and its disco#info is answered $condition: that settles nothing; the line, the correction and the file stay, the room is asked again, and what it says then decides. Silent to the end of the wait, the line fails room_unknown; never in the clear" \
        {*}$::t::common -body {
            set out {}
            tacky::clock freeze
            try {
                ::t::inOpen
                ::t::says104
                c message send -chat $::t::ROOM?join -body "XYZZY-line"
                ::t::fileTo XYZZY-file.png
                ::t::roomRefuses $condition
                lappend out [::t::clearBodies] [llength $::t::uploads] [llength [::t::asked]]
                tacky::clock advance 5100
                ::t::settle
                lappend out [llength [::t::asked]]
                ::t::plainSays $::t::PRIVATE
                lappend out [::t::sealed] [lmap u $::t::uploads { dict get $u -encrypt }]
                # Private now: open again, changed again, and no word at all.
                ::t::says104
                ::t::plainSays $::t::PUBLIC
                ::t::says104
                c message send -chat $::t::ROOM?join -body "XYZZY-again"
                for {set i 0} {$i < 32} {incr i} { ::t::roomRefuses $condition; tacky::clock advance 1000; ::t::settle }
                lappend out [lindex [::t::state XYZZY-again] 0] [lindex [::t::state XYZZY-again] 2] [::t::clearBodies]
            } finally { tacky::clock thaw -drop }
            set out
        } -result {{} 0 0 1 1 1 failed room_unknown {}}
}

test room-unheard-changed-room-switched-off-goes-in-the-clear {the user's switch comes first: OMEMO off for the chat, the open room changed and answering an error: the line goes at once} \
    {*}$::t::common -body {
        ::t::inOpen
        c omemo set_enabled -jid $::t::ROOM -value 0
        ::t::says104
        c message send -chat $::t::ROOM?join -body "my word"
        ::t::settle
        set out [list [::t::clearBodies]]
        ::t::roomRefuses forbidden
        lappend out [::t::clearBodies]
    } -result {{{my word}} {{my word}}}

test room-unheard-changed-room-that-does-no-disco-goes-in-the-clear {a room that has us and says that it does no disco#info was never private here: a 104 of it holds a line for the one answer, and the same error lets it go} \
    {*}$::t::common -body {
        ::t::people; ::t::bookmarked; ::t::up; ::t::joinOut; ::t::joinIn
        ::t::roomRefuses service-unavailable
        c message send -chat $::t::ROOM?join -body "word one"
        ::t::settle
        ::t::says104
        c message send -chat $::t::ROOM?join -body "word two"
        ::t::settle
        ::t::roomRefuses service-unavailable
        ::t::clearBodies
    } -result {{word one} {word two}}

# -- back after a lost session --------------------------------------------------------

# The stream lost and a fresh one, the room not joined yet.
proc ::t::again2 {} {
    c conn fire_disconnect "the link is gone"
    settle
    c conn clear
    set ::t::uploads {}
    array unset ::t::answered *
    up
}

foreach {when} {before after} {
    test room-unheard-open-room-made-private-while-away-$when "an open room is made private while we have no session; back, a file is sent before the join is out, a line with it, the room answering $when it lets us in: nothing in the clear, no upload before its answer; both go under OMEMO" \
        {*}$::t::common -body {
            ::t::inOpen
            ::t::again2
            ::t::fileTo XYZZY-file.png
            set out [llength $::t::uploads]
            ::t::joinOut
            c message send -chat $::t::ROOM?join -body "XYZZY-line"
            ::t::settle
            if {$when eq "after"} { ::t::joinIn }
            lappend out [llength $::t::uploads] [llength [::t::toRoom]]
            ::t::plainSays $::t::PRIVATE
            if {$when eq "before"} { ::t::joinIn }
            ::t::settle
            lappend out [lmap u $::t::uploads { dict get $u -encrypt }] [::t::clearBodies] [lindex [::t::state XYZZY-line] 1]
        } -result {0 0 0 1 {} omemo}
}

test room-unheard-open-room-after-a-reconnect {an ordinary open room after a reconnect: its line and file go in the turn its one answer is in, not before; the server slow for 50 s fails nothing and is asked once; no answer at all, they go by what the room was} \
    {*}$::t::common -body {
        set out {}
        tacky::clock freeze
        try {
            ::t::inOpen
            foreach how {answer slow never} {
                ::t::again2
                ::t::joinOut
                ::t::joinIn
                c message send -chat $::t::ROOM?join -body "word $how"
                ::t::fileTo XYZZY-file.png
                if {$how ne "answer"} { for {set i 0} {$i < 50} {incr i} { tacky::clock advance 1000; ::t::settle } }
                lappend out $how [llength [::t::toRoom]] [llength $::t::uploads] [llength [::t::asked]] [lindex [::t::state "word $how"] 0]
                if {$how eq "never"} { tacky::clock advance 11000; ::t::settle } else { ::t::plainSays $::t::PUBLIC }
                lappend out [::t::clearBodies] [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]
            }
        } finally { tacky::clock thaw -drop }
        set out
    } -result {answer 0 0 1 pending {{word answer}} 0 slow 0 0 1 pending {{word slow}} 0 never 0 0 1 pending {{word never}} 0}

test room-unheard-changed-room-then-a-lost-link {a 104, and the link is lost before the answer: back in the room, an error of it settles nothing either} \
    {*}$::t::common -body {
        ::t::inOpen
        ::t::says104
        ::t::again2
        ::t::joinOut
        ::t::roomRefuses remote-server-timeout wait
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        ::t::roomRefuses remote-server-timeout wait
        set out [list [::t::clearBodies] [lindex [::t::state XYZZY-line] 0] [c muc Restating $::t::ROOM]]
        c muc AskInfoAgain $::t::ROOM
        ::t::plainSays $::t::PRIVATE
        lappend out [::t::sealed] [::t::clearBodies]
    } -result {{} pending 1 1 {}}

test room-unheard-file-for-a-room-that-will-not-have-us-back {a file for an open room we were in, sent before the join is out; the room refuses us for good: its row fails with a word, nothing went up} \
    {*}$::t::common -body {
        ::t::inOpen
        ::t::again2
        ::t::fileTo XYZZY-file.png
        ::t::joinOut
        ::t::roomRefuses item-not-found
        c conn feed [j presence -type error -from $::t::ROOM/juliet {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        ::t::settle
        set r [lindex [::t::rows] end]
        list [llength $::t::uploads] [dict get $r server_status] [dict get $r fail_reason]
    } -result {0 failed upload}

test room-unheard-rejoined-room-that-hides-from-outside {an open room was made private and unlisted while we were away: the join's question from outside is answered item-not-found, which is no "as open as before"; a line in the turn of <Joined> waits for the answer it gives us inside} \
    {*}$::t::common -body {
        ::t::inOpen
        ::t::again2
        ::t::joinOut
        ::t::roomRefuses item-not-found
        c bus subscribe ::t::inside muc:<Joined> {apply {{args} { c message send -chat $::t::ROOM?join -body "XYZZY-line" }}}
        ::t::joinIn
        c bus unsubscribe ::t::inside
        set out [list [llength [::t::toRoom]]]
        ::t::plainSays $::t::PRIVATE
        lappend out [::t::sealed] [::t::clearBodies]
    } -result {0 1 {}}

test room-unheard-changed-gateway-room-holds-nothing {a gateway's open room changes (104) and then answers errors alone: OMEMO never goes there, so a line written after that goes, and does not wait for a word that never comes} \
    {*}$::t::common -body {
        ::t::inOpen
        oo::objdefine c.omemo { method GatewayMemory {room} { return 1 }; export GatewayMemory }
        ::t::says104
        ::t::roomRefuses service-unavailable
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        list [c muc Restating $::t::ROOM] [::t::clearBodies]
    } -result {0 XYZZY-line}

test room-unheard-file-written-while-offline {a file for an open room written while there is no stream: nothing goes up before we are back in it and it has said what it is; open, it goes up in the clear, private, it does not} \
    {*}$::t::common -body {
        set out {}
        ::t::inOpen
        foreach says {PUBLIC PRIVATE} {
            c conn fire_disconnect "the link is gone"
            ::t::settle
            c conn clear
            set ::t::uploads {}
            array unset ::t::answered *
            # (The mock keeps the time of its last sign-in.)
            set ::t::since [c conn connected_since]
            oo::objdefine c.conn { method connected_since {args} { return $::t::since }; export connected_since }
            set ::t::since 0
            ::t::fileTo XYZZY-file.png
            lappend out [llength $::t::uploads]
            set ::t::since [tacky::clock milliseconds]
            ::t::up
            ::t::joinOut
            ::t::joinIn
            lappend out [llength $::t::uploads]
            ::t::plainSays [set ::t::$says]
            lappend out [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]
        }
        set out
    } -result {0 0 0 0 0 1}

test room-unheard-album-after-a-reconnect {an album sent while a rejoined open room is asked what it is: still open, it goes as an open room's album, one row, its files up in the clear after the answer; private now, it fails with a word and nothing went up} \
    {*}$::t::common -body {
        set out {}
        set dir [file join /tmp room_unheard_g_[pid]]
        file mkdir $dir
        foreach n {1 2} { set f [open $dir/XYZZY-album-$n.png w]; puts -nonewline $f data$n; close $f }
        try {
            ::t::inOpen
            foreach says {PUBLIC PRIVATE} {
                ::t::again2
                ::t::joinOut
                ::t::joinIn
                set n [llength [::t::rows]]
                c message send_album -chat $::t::ROOM?join -files [list \
                    [dict create path $dir/XYZZY-album-1.png] [dict create path $dir/XYZZY-album-2.png]]
                ::t::settle
                set held [llength $::t::uploads]
                ::t::plainSays [set ::t::$says]
                lappend out $held [expr {[llength [::t::rows]] - $n}] \
                    [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }] \
                    [dict get [lindex [::t::rows] end] server_status]
            }
        } finally { file delete -force $dir }
        set out
    } -result {0 1 0 uploading 0 1 {} failed}

test room-unheard-an-album-a-forward-and-host-uploads-before-the-rejoin {an open room we are out of after a lost session, before its join is out: an album, a forwarded file and the host's own uploads wait; the room says it is private: the album fails, the forward and the host's go up encrypted; open: all in the clear} \
    {*}$::t::common -body {
        set out {}
        set dir [file join /tmp room_unheard_w_[pid]]
        file mkdir $dir
        foreach n {1 2} { set f [open $dir/XYZZY-album-$n.png w]; puts -nonewline $f data$n; close $f }
        set key "aesgcm://up.example/k.png#[string repeat 0a 12][string repeat 1b 32]"
        try {
            foreach says {PRIVATE PUBLIC} {
                ::t::inOpen
                ::t::again2
                set ::t::slots {}
                set oid fwd-$says
                set ts [tacky::clock microseconds]
                c message messagestore store [list [dict create timestamp $ts chat_jid $::t::ROOM?join \
                    from_jid $::t::JBARE from_resource balcony body "" server_id "" own_id $oid origin_id $oid \
                    attachments {{url {} name XYZZY-file.png mime image/png}} encryption "" server_status uploading]]
                c message forwarding PutUp $::t::ROOM?join $oid $ts $dir/XYZZY-album-1.png \
                    {url {} name XYZZY-file.png mime image/png} {} ""
                c message messagestore store [list [dict create timestamp [incr ts] chat_jid $::t::ROOM?join \
                    from_jid $::t::JBARE from_resource balcony body "" server_id "" own_id alb-$says origin_id alb-$says \
                    attachments [list [dict create url {} path $dir/XYZZY-album-1.png name one.png mime image/png] \
                        [dict create url {} path $dir/XYZZY-album-2.png name two.png mime image/png]] \
                    attach {state wait form album caption {} reply_ts {} silent 0 mentions {}} \
                    encryption "" server_status uploading]]
                c message AlbumNext $::t::ROOM?join alb-$says $ts
                c message upload_slot -chat $::t::ROOM?join -name XYZZY-file.png -size 4 \
                    -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
                c message upload_file -chat $::t::ROOM?join -path $dir/XYZZY-album-1.png -id -7 \
                    -command {apply {{d} {lappend ::t::slots $d}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
                ::t::settle
                set asked {llength [lmap s [c conn get_written] {
                    if {![llength [xsearch $s request -ns urn:xmpp:http:upload:0]]} continue; set s }]}
                lappend out [llength $::t::uploads] [eval $asked]
                ::t::joinOut
                ::t::plainSays [set ::t::$says]
                ::t::joinIn
                ::t::settle
                lappend out [lsort [lmap u $::t::uploads { string is true -strict [dict get $u -encrypt] }]] \
                    [dict get [c message messagestore rowByOwnId $::t::ROOM?join $oid] server_status] \
                    [dict get [c message messagestore rowByOwnId $::t::ROOM?join alb-$says] server_status]
            }
        } finally { file delete -force $dir }
        set out
    } -result {0 0 {1 1} uploading failed 0 0 {0 0 0} uploading uploading}
