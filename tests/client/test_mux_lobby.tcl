# A MUX room's own address before, and after, it has said whether its lobby
# is encrypted (mux-0 §6.4, since 1.5.0-rc1), seen from the wire.
#
# Juliet is the client, as in test_omemo_muc.tcl (whose way of playing the
# room by hand this suite takes): the room lab@chat.capulet.lit on a service
# known as a MUX one, its disco#info answered by the suite when and how a
# case wants. What is asked of the library is a negative: nothing with
# content leaves for the room in the clear unless the room is known to be in
# the clear. So the cases send everything a host can send, in every state of
# the room and of the connection, and then read what was written: every
# stanza for words that should not be there (canaries), and every message to
# the room against the list of what an OMEMO channel lets pass (mux-0 §6.1
# item 6), written out here again, not taken from the library.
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
    set dir [file join /tmp mux_lobby_[pid]]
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

# -- the negative ---------------------------------------------------------------

# One round of everything in each state of the connection, the room never
# saying what it is unless $says is given (then it says so at the end, and
# the wire is read once more).
proc ::t::sweep {mode} {
    variable PRIVATE; variable ROOM
    set out {}
    people
    known
    if {$mode eq "kept"} {
        # As a restored store has it: the mode kept, nothing else.
        c mux LearnRoom $ROOM omemo
    }
    tacky::clock freeze
    try {
        # Before the first connection.
        everything offline
        tacky::clock advance 90000
        settle
        lappend out [wire]
        up
        # Connected, not in the room.
        everything unjoined
        lappend out [wire]
        # The join out, the room silent.
        joinOut
        everything joining
        lappend out [wire]
        if {$mode eq "answers"} { roomSays omemo $PRIVATE }
        if {$mode eq "odd"} { roomSays mls $PRIVATE }
        joinIn
        everything joined
        lappend out [wire]
        # The wait runs out on a live stream.
        tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
        settle
        everything late
        lappend out [wire]
        # The stream drops, and is resumed.
        c conn fire_disconnect "link lost"
        settle
        everything dropped
        tacky::clock advance 90000
        settle
        up 1
        everything resumed
        lappend out [wire]
        # And a fresh one.
        c conn fire_disconnect "link lost"
        settle
        up
        joinOut
        if {$mode eq "answers"} { roomSays omemo $PRIVATE }
        joinIn
        everything fresh
        lappend out [wire]
    } finally {
        tacky::clock thaw -drop
    }
    return $out
}

set ::t::CLEAN [lrepeat 7 {{} {}}]

test mux-lobby-pending-takes-nothing-in-any-state {a room on a MUX service that never says whether its lobby is encrypted: everything a host can send, before the first connection, connected, joining, joined, after the wait ran out, over a dropped and resumed stream and on a fresh one, puts no word, name or place on the wire and nothing to the room that an encrypted room would refuse} \
    {*}$::t::common -body {
        ::t::sweep silent
    } -result $::t::CLEAN

test mux-lobby-encrypted-takes-nothing-in-the-clear-in-any-state {the same when the room says at each join that its lobby is encrypted: what goes to the room is OMEMO or on the list of what passes, and some of it did go} \
    {*}$::t::common -body {
        set r [::t::sweep answers]
        list $r [expr {[::t::sealed] > 0}]
    } -result [list $::t::CLEAN 1]

test mux-lobby-kept-as-encrypted-takes-nothing-in-the-clear-in-any-state {the same for a lobby kept as encrypted that says nothing this time (a restored store, a service that does not answer)} \
    {*}$::t::common -body {
        ::t::sweep kept
    } -result $::t::CLEAN

test mux-lobby-of-an-unknown-encryption-takes-nothing-at-all {a lobby that names an encryption this version does not know: nothing with content is written there, in OMEMO neither} \
    {*}$::t::common -body {
        set r [::t::sweep odd]
        list $r [::t::sealed]
    } -result [list $::t::CLEAN 0]

test mux-lobby-with-omemo-off-takes-nothing-in-the-clear {a build without OMEMO, or OMEMO answering "off" for the chat: the last gates alone keep a pending and an encrypted lobby clean, every sender's clear path refused or held} \
    {*}$::t::common -body {
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled {args} { return 0 }
        try {
            ::t::people
            ::t::known
            ::t::up
            ::t::joinOut
            ::t::joinIn
            ::t::everything pending
            set out [list [::t::wire]]
            ::t::roomSays omemo $::t::PRIVATE
            ::t::everything encrypted
            lappend out [::t::wire]
        } finally {
            mock_rename ::tacky_omemo IsEnabled {}
            mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        }
        set out
    } -result {{{} {}} {{} {}}}

# -- what waits goes by the mode --------------------------------------------------

test mux-lobby-line-waits-for-the-mode-and-goes-encrypted {a line written while the room has not said its mode is stored pending and not written; the room says omemo: it goes out encrypted, at once} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-line] [c mux ModePending $::t::ROOM?join]]
        ::t::roomSays omemo $::t::PRIVATE
        list $held [::t::sealed] [::t::state XYZZY-line] [::t::wire]
    } -result {{0 {pending omemo {}} 1} 1 {pending omemo {}} {{} {}}}

test mux-lobby-line-waits-for-the-mode-and-goes-in-the-clear {the room says its lobby is not encrypted, and it is no room for OMEMO (semi-anonymous): the line that waited goes in the clear as it would have, its row's stamp falls to the clear and the host is told; the next line goes at once} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "plain words"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state "plain words"]]
        set ::_emitted {}
        ::t::roomSays none $::t::SEMI
        set told [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Status>" || [dict getdef [lrange $e 2 end] -encryption x] ne ""} continue
            dict get [lrange $e 2 end] -server_status
        }]
        set s [lindex [::t::toRoom] end]
        c message send -chat $::t::ROOM?join -body "more words"
        list $held [xsearch $s body -get body] [llength [xsearch $s encrypted]] [::t::state "plain words"] $told \
            [xsearch [lindex [::t::toRoom] end] body -get body] [[c store] module_prefix [c account_id] message_lobby]
    } -result {{0 {pending omemo {}}} {plain words} 0 {pending {} {}} pending {more words} {}}

test mux-lobby-clear-but-private-goes-encrypted {a lobby in the clear whose room is members-only and shows its addresses is a room for OMEMO like any other: the line that waited goes encrypted} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "XYZZY-line"
        ::t::settle
        ::t::roomSays "" $::t::PRIVATE
        list [c mux EncryptionOf $::t::ROOM?join] [::t::sealed] [::t::wire]
    } -result {none 1 {{} {}}}

test mux-lobby-silent-room-fails-the-line-online-and-not-offline {a room that never says its mode: offline the line waits however long; on a live stream it fails `room_unknown` after CHANNEL_WAIT_MS with words that say why, never written; a line written after that fails at once, and a reconnect starts the wait again} \
    {*}$::t::common -body {
        ::t::people; ::t::known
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
            ::t::settle
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS - 1000}]
            ::t::settle
            set waiting [::t::state "written online"]
            tacky::clock advance 2000
            ::t::settle
            set failed [::t::state "written online"]
            set words [dict get [::t::row "written online"] fail_text]
            c message send -chat $::t::ROOM?join -body "written late"
            ::t::settle
            set late [::t::state "written late"]
            c conn fire_disconnect "link lost"
            ::t::settle
            c message send -chat $::t::ROOM?join -body "written after"
            tacky::clock advance 600000
            ::t::settle
            set after [::t::state "written after"]
        } finally {
            tacky::clock thaw -drop
        }
        list $offline $waiting $failed [string match "*did not say whether it is encrypted*" $words] $late $after \
            [llength [::t::toRoom]]
    } -result {{pending omemo {}} {pending omemo {}} {failed omemo room_unknown} 1 {failed omemo room_unknown} {pending omemo {}} 0}

test mux-lobby-row-written-in-the-clear-before-waits-and-goes-by-the-mode {a row an older version left pending, written in the clear, for a room whose mode is not known after the update: not sent on the next connection while the room is silent; the room says omemo and it goes encrypted, its stamp with it} \
    {*}$::t::common -body {
        ::t::people; ::t::known
        set oid [::t::oldClearRow "XYZZY-old"]
        ::t::up
        ::t::joinOut
        ::t::joinIn
        ::t::again $oid
        set held [list [llength [::t::toRoom]] [::t::state XYZZY-old]]
        ::t::roomSays omemo $::t::PRIVATE
        list $held [::t::sealed] [::t::state XYZZY-old] [::t::wire]
    } -result {{0 {pending {} {}}} 1 {pending omemo {}} {{} {}}}

test mux-lobby-row-written-in-the-clear-before-goes-in-the-clear-to-a-clear-lobby {the same row when the room says its lobby is not encrypted: sent as it was written} \
    {*}$::t::common -body {
        ::t::people; ::t::known
        set oid [::t::oldClearRow "old plain words"]
        ::t::up
        ::t::joinOut
        ::t::joinIn
        ::t::again $oid
        set held [llength [::t::toRoom]]
        ::t::roomSays none $::t::SEMI
        list $held [xsearch [lindex [::t::toRoom] end] body -get body]
    } -result {0 {old plain words}}

test mux-lobby-old-session-s-clear-line-is-not-replayed-to-a-pending-room {a line the old session wrote in the clear, handed back on a fresh stream for a room whose mode is not known: not written again, its row waits for the mode} \
    {*}$::t::common -body {
        ::t::people; ::t::known
        set oid [::t::oldClearRow "XYZZY-again"]
        ::t::up
        ::t::joinOut
        ::t::joinIn
        set took [c message PmReplay [j message -to $::t::ROOM -type groupchat -id $oid { j body -body "XYZZY-again" }]]
        ::t::settle
        list $took [llength [::t::toRoom]] [::t::state XYZZY-again] [::t::wire]
    } -result {1 0 {pending {} {}} {{} {}}}

test mux-lobby-line-the-room-s-own-rule-encrypts-fails-closed-in-a-clear-lobby {a room whose last word here was members-only and non-anonymous (OMEMO on by the chat's own rule), pending after the update: a line written then is under OMEMO by that rule, not by the pending mode; the room answers that its lobby is in the clear and semi-anonymous, and the line fails `encrypt` as in a plain room that changed so, never written in the clear} \
    {*}$::t::common -body {
        ::t::people; ::t::known
        c muc KeepFeatures $::t::ROOM $::t::PRIVATE
        ::t::up
        ::t::joinOut
        ::t::joinIn
        c message send -chat $::t::ROOM?join -body "XYZZY-line under my rule"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state "XYZZY-line under my rule"] \
            [[c store] module_prefix [c account_id] message_lobby]]
        ::t::roomSays none $::t::SEMI
        list $held [::t::state "XYZZY-line under my rule"] [::t::wire]
    } -result {{0 {pending omemo {}} {}} {failed omemo encrypt} {{} {}}}

test mux-lobby-reaction-made-while-pending-goes-by-the-mode {a reaction made while the room has not said its mode waits; the lobby turns out in the clear and no room for OMEMO: it goes in the clear as the room's reactions do, not refused} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message messagestore store [list [dict create timestamp [expr {[tacky::clock microseconds] - 60000000}] \
            chat_jid $::t::ROOM?join from_jid $::t::ROOM from_resource romeo body "react to me" server_id sid-1 \
            own_id "" origin_id o-1 encryption "" server_status ""]]
        set id [row_id_of c $::t::ROOM?join [dict get [lindex [::t::rows] 0] timestamp]]
        set r [catch {c message react -chat $::t::ROOM?join -id $id -emoji 👍} err]
        ::t::settle
        set held [llength [::t::toRoom]]
        ::t::roomSays none $::t::SEMI
        # The room's archive read, and the account's: a held reaction waits for both.
        for {set i 0} {$i < 5} {incr i} {
            foreach st [c conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] eq "" || [info exists ::t::answered([xsearch $st -get @id])]} continue
                set ::t::answered([xsearch $st -get @id]) 1
                tacky_mam_answer $st {} true c
            }
            ::t::settle
        }
        set dbg [list [c message Quiet $::t::ROOM?join] [[c store] module_prefix [c account_id] reactions_held]]
        list $r $held [llength [lmap s [::t::toRoom] {
            if {![llength [xsearch $s reactions -ns urn:xmpp:reactions:0]]} continue; set s }]] [::t::wire] $dbg
    } -result {0 0 1 {{} {}} {0 {}}}

test mux-lobby-chat-state-says-the-mode-is-pending {while the room has not said its mode chat_state's reason is mode_pending, not channel; then as the room is} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        set a [dict get [c omemo chat_state -jid $::t::ROOM] reason]
        ::t::roomSays none $::t::SEMI
        list $a [dict get [c omemo chat_state -jid $::t::ROOM] reason]
    } -result {mode_pending room_not_eligible}

test mux-lobby-rows-are-judged-after-a-restart-between-answer-and-judging {a line stamped while the room's mode was pending, the room's answer kept and the process ended before the line was judged: the next start finds the mark in the store, judges the row by the mode (a lobby in the clear, no room for OMEMO) and sends it, the mark gone} \
    {*}$::t::common -body {
        ::t::people
        set chat $::t::ROOM?join
        set ts [expr {[tacky::clock microseconds] - 5000000}]
        # As the last run left the store: the mode, the mark, the row.
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] mux_mode \
            [list $::t::ROOM] clear]]
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message_lobby \
            [list $chat] [expr {$ts - 1000000}]]]
        c message messagestore store [list [dict create timestamp $ts chat_jid $chat \
            from_jid $::t::JBARE from_resource balcony body "left over words" server_id "" own_id left-1 origin_id left-1 \
            encryption omemo omemo_profiles "" server_status pending]]
        set before [list [c mux ModePending $chat] [::t::state "left over words"]]
        ::t::up
        ::t::joinOut
        ::t::roomSays none $::t::SEMI
        ::t::joinIn
        c message RetryPending "" 1
        ::t::settle
        set s [lindex [::t::toRoom] end]
        list $before [xsearch $s body -get body] [llength [xsearch $s encrypted]] [::t::state "left over words"] \
            [[c store] module_prefix [c account_id] message_lobby]
    } -result {{0 {pending omemo {}}} {left over words} 0 {pending {} {}} {}}

test mux-lobby-where-the-user-must-choose-holds-the-line {a lobby in the clear of a room we encrypted in, where OMEMO is not possible any more and the user has not chosen (mux LobbyChoice required): a line waits, nothing written; "write unencrypted" sends it in the clear, its stamp with it} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::roomSays none $::t::SEMI
        ::t::joinIn
        c mux KeepChoice $::t::ROOM ask
        set state [c mux LobbyChoice $::t::ROOM?join]
        c message send -chat $::t::ROOM?join -body "XYZZY-line waits for me"
        ::t::settle
        set held [list [llength [::t::toRoom]] [::t::state "XYZZY-line waits for me"] [::t::wire]]
        c mux lobby_choice -room $::t::ROOM -choice clear
        ::t::settle
        set s [lindex [::t::toRoom] end]
        list $state $held [xsearch $s body -get body] [::t::state "XYZZY-line waits for me"]
    } -result {required {0 {pending omemo {}} {{} {}}} {XYZZY-line waits for me} {pending {} {}}}

# -- files ----------------------------------------------------------------------

proc ::t::fileTo {name} {
    variable ROOM
    set dir [file join /tmp mux_lobby_f_[pid]]
    file mkdir $dir
    set f [open $dir/$name w]; puts -nonewline $f data; close $f
    c message send_file -chat $ROOM?join -path $dir/$name
    settle
    file delete -force $dir
}

test mux-lobby-file-is-not-uploaded-before-the-mode {a file sent while the room has not said its mode is not uploaded, its row uploading; the room says omemo: it goes up encrypted} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        ::t::fileTo XYZZY-file.png
        set held [list [llength $::t::uploads] [dict get [lindex [::t::rows] end] server_status]]
        ::t::roomSays omemo $::t::PRIVATE
        list $held [llength $::t::uploads] [dict get [lindex $::t::uploads 0] -encrypt] \
            [dict get [lindex [::t::rows] end] encryption]
    } -result {{0 uploading} 1 1 omemo}

test mux-lobby-file-goes-up-in-the-clear-for-a-clear-lobby {the same file when the room says its lobby is not encrypted and is no room for OMEMO: uploaded in the clear as the room's files are, the row's stamp in the clear and told} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        ::t::fileTo a-red-circle.png
        set held [llength $::t::uploads]
        ::t::roomSays none $::t::SEMI
        list $held [llength $::t::uploads] [dict get [lindex $::t::uploads 0] -encrypt] \
            [dict get [lindex [::t::rows] end] encryption]
    } -result {0 1 0 {}}

test mux-lobby-file-fails-when-the-room-stays-silent {a file that waited for a room that never says its mode fails with the wait's words, nothing uploaded} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        tacky::clock freeze
        try {
            ::t::fileTo XYZZY-file.png
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        set row [lindex [::t::rows] end]
        list [llength $::t::uploads] [dict get $row server_status] \
            [string match "*did not say whether it is encrypted*" [dict get $row fail_text]]
    } -result {0 failed 1}

test mux-lobby-host-upload-waits-for-the-mode {upload_file and upload_slot asked while the room has not said its mode answer nothing yet and upload nothing; when the room has said they go on by its mode, and when it stays silent the host's -onerror has the words} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        set dir [file join /tmp mux_lobby_h_[pid]]
        file mkdir $dir
        set f [open $dir/a.png w]; puts -nonewline $f data; close $f
        set ask {
            c message upload_file -chat $::t::ROOM?join -path $dir/a.png -id -7 \
                -command {apply {{d} {lappend ::t::slots $d}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
        }
        tacky::clock freeze
        try {
            eval $ask
            ::t::settle
            set held [list [llength $::t::uploads] $::t::slotErrors]
            ::t::roomSays omemo $::t::PRIVATE
            set went [list [llength $::t::uploads] [dict get [lindex $::t::uploads 0] -encrypt]]
        } finally {
            tacky::clock thaw -drop
            file delete -force $dir
        }
        list $held $went
    } -result {{0 {}} {1 1}}

test mux-lobby-a-cancel-ends-the-wait {`file cancel` of an upload that waits for the room's mode, the host's own and a sent file's: told `cancelled`, the row failed so, and nothing goes up when the room says what it is; another one still does} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        set dir [file join /tmp mux_lobby_c_[pid]]
        file mkdir $dir
        set f [open $dir/a.png w]; puts -nonewline $f data; close $f
        try {
            foreach id {-7 -8} {
                c message upload_file -chat $::t::ROOM?join -path $dir/a.png -id $id \
                    -command {apply {{d} {lappend ::t::slots $d}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
            }
            ::t::fileTo XYZZY-file.png
            c file cancel -id -7
            c file cancel -id [dict get [lindex [::t::rows] end] timestamp]
            c file cancel -id -99
            set told $::t::slotErrors
            ::t::roomSays omemo $::t::PRIVATE
        } finally { file delete -force $dir }
        set row [lindex [::t::rows] end]
        list $told [lmap u $::t::uploads { dict get $u -id }] [dict get $row server_status] [dict get $row fail_reason]
    } -result {cancelled -8 failed cancelled}

test mux-lobby-host-upload-is-told-when-the-room-stays-silent {upload_slot for a room that never says its mode: -onerror has the wait's words after CHANNEL_WAIT_MS, no slot was asked} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        tacky::clock freeze
        try {
            c message upload_slot -chat $::t::ROOM?join -name XYZZY-file.png -size 4 \
                -command {apply {{args} {lappend ::t::slots $args}}} -onerror {apply {{w} {lappend ::t::slotErrors $w}}}
            ::t::settle
            set held [llength $::t::slotErrors]
            tacky::clock advance [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS + 1000}]
            ::t::settle
        } finally {
            tacky::clock thaw -drop
        }
        list $held [llength $::t::slots] [string match "*did not say whether it is encrypted*" [lindex $::t::slotErrors 0]] \
            [::t::wire]
    } -result {0 0 1 {{} {}}}

# -- what was known as clear is as it was -------------------------------------------

test mux-lobby-known-clear-sends-at-once {a lobby known as in the clear, and a plain MUC room on a service that is no MUX one, take a line in the same turn as before: written before `send` returns} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::roomSays none $::t::SEMI
        ::t::joinIn
        set before [llength [::t::toRoom]]
        c message send -chat $::t::ROOM?join -body "at once"
        set mux [expr {[llength [::t::toRoom]] - $before}]
        # A room of another service, never seen as MUX.
        set other den@rooms.montague.lit
        c muc join -jid $other -nick juliet
        foreach st [c conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $other} {
                c conn feed [j iq -type result -from $other -id [xsearch $st -get @id] {
                    j query -ns http://jabber.org/protocol/disco#info {
                        j identity -category conference -type text
                        foreach f {http://jabber.org/protocol/muc muc_open muc_semianonymous} { j feature -var $f }
                    }
                }]
            }
        }
        c conn feed [j presence -from $other/juliet {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none
                j status -code 110
            }
        }]
        ::t::settle
        c message send -chat $other?join -body "at once too"
        set plain [llength [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $other} continue
            set s
        }]]
        list $mux $plain [c mux ModePending $other?join]
    } -result {1 1 0}


test mux-lobby-a-reaction-held-for-the-mode-outlives-a-restart {a reaction made while the room's mode is pending is there at the next start, goes once the room said its mode, and leaves nothing in the store} \
    {*}$::t::common -body {
        ::t::people; ::t::known; ::t::up
        ::t::joinOut
        ::t::joinIn
        c message messagestore store [list [dict create timestamp [expr {[tacky::clock microseconds] - 60000000}] \
            chat_jid $::t::ROOM?join from_jid $::t::ROOM from_resource romeo body "react to me" server_id sid-1 \
            own_id "" origin_id o-1 encryption "" server_status ""]]
        set id [row_id_of c $::t::ROOM?join [dict get [lindex [::t::rows] 0] timestamp]]
        c message react -chat $::t::ROOM?join -id $id -emoji 👍
        ::t::settle
        set kept {{} { expr {[llength [[c store] module_prefix [c account_id] reactions_held ""]] / 2} }}
        set out [apply $kept]
        # As the next start has it.
        set [c.message.changes info vars Kept] {}
        c message ReadHeldReactions
        set gone {{} { llength [lmap s [c conn get_written] {
            if {[dict get $s tag] ne "message" || [xsearch $s reactions -ns urn:xmpp:reactions:0 -get node] eq ""} continue
            set s
        }] }}
        lappend out [apply $gone]
        ::t::roomSays none $::t::SEMI
        for {set i 0} {$i < 5} {incr i} {
            foreach st [c conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] eq "" || [info exists ::t::answered([xsearch $st -get @id])]} continue
                set ::t::answered([xsearch $st -get @id]) 1
                tacky_mam_answer $st {} true c
            }
            ::t::settle
        }
        lappend out [apply $gone] [apply $kept]
    } -result {1 0 1 0}

test mux-lobby-with-omemo-off-gives-no-slot {a build without OMEMO, the lobby known as encrypted: upload_slot and upload_file are refused, the host's file asked of no service} \
    {*}$::t::common -body {
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled {args} { return 0 }
        set dir [file join /tmp mux_lobby_slot_[pid]]
        file mkdir $dir
        set f [open $dir/a.png w]; puts -nonewline $f data; close $f
        try {
            ::t::people; ::t::known; ::t::up
            ::t::joinOut; ::t::joinIn
            ::t::roomSays omemo $::t::PRIVATE
            c conn clear
            set ::t::uploads {}
            set ::slotWords {}
            set ::slots {}
            c message upload_slot -chat $::t::ROOM?join -name a.png -size 4 \
                -command {apply {{d} { lappend ::slots $d }}} -onerror {apply {{w} { lappend ::slotWords $w }}}
            set code ""
            catch {c message upload_file -chat $::t::ROOM?join -path $dir/a.png -id -9 -command list -onerror list} - o
            ::t::settle
            list $::slots $::slotWords [dict getdef $o -errorcode ""] [llength $::t::uploads] \
                [regexp urn:xmpp:http:upload [c conn get_written]]
        } finally {
            file delete -force $dir
            mock_rename ::tacky_omemo IsEnabled {}
            mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        }
    } -result {{} {{the room is encrypted: no file goes up for it without encryption}} {TACKY MESSAGE UPLOAD_CLEAR} 0 0}

cleanupTests
