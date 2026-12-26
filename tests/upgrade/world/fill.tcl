# fill.tcl DIR plain|split -- run by an old tree's library: five accounts of
# one installation talk to each other and to two contacts played by hand,
# through the library's own API, until the store holds every kind of thing a
# store holds. Then the links drop, the archives grow, and the first walk
# after it is cut after two pages: the process ends there, as if killed.
source [file join [file dirname [info script]] server.tcl]
source [file join [file dirname [info script]] .. peers.tcl]
lassign $::UPG_ARGV DIR TIER
foreach f [glob -nocomplain -directory $DIR *] { file delete -force $f }
set ::STEPS {}
proc step {name script} {
    set t0 [clock milliseconds]
    if {[catch {uplevel #0 $script} e]} {
        lappend ::STEPS $name [list FAILED $e]
        upg_log "step $name FAILED: $e"
        return
    }
    lappend ::STEPS $name ok
}

world_backend $DIR
if {$TIER eq "split"} {
    tacky storage encrypt -passphrase $::PASS
    tacky storage set_device_key -key [string repeat 1 32]
    tacky storage split -passphrase $::PASS -mainKey [string repeat 2 32]
}
foreach {k v} {matrix_e2e_enabled 1 otr_enabled 1 messages_from_strangers 1 link_previews never attachment_autofetch never} {
    tacky setting set -key $k -value $v
}

# ---- who knows whom, and the rooms --------------------------------------------
foreach acc $::ACCS {
    set items {}
    foreach o [concat $::ACCS $::TYB $::PAR $::LAE] {
        if {$o ne $acc} { lappend items [list $o both [string totitle [jid username $o]]] }
    }
    set ::Roster($acc) $items
    tacky account add -acc $acc -password secret-[jid username $acc]
}
set private {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous muc_persistent
    urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2 urn:xmpp:message-moderate:1}
set open {http://jabber.org/protocol/muc muc_public muc_open muc_semianonymous muc_persistent
    urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2 urn:xmpp:message-moderate:1}
foreach {room features members subject} [list \
    $::HALL $open [list $::TYB owner] "The great hall" \
    $::ORCHARD $private [list $::JUL owner $::ROM member $::BEN member] "By moonlight" \
    $::CRYPT $private [list $::JUL owner $::MER member $::NUR member] "Quiet"] {
    dict set ::RoomFeatures $room $features
    dict set ::RoomMembers $room $members
    dict set ::Subject $room $subject
}
foreach d {4242 4343} { peer_new paris$d $::PAR $d }
peer_publish paris4242 {legacy v2}
peer_new laertes4545 $::LAE 4545
peer_new laertes4646 $::LAE 4646
peer_publish laertes4545 {legacy v2}
world_up $::ACCS 4500

proc say {acc chat body args} { must message send -acc $acc -chat $chat -body $body {*}$args; run 60 }

# ---- in the clear, with a contact ----------------------------------------------
step clear {
    line $::TYB "good den"
    say $::JUL $::TYB "good den to you"
    set typo [line $::TYB "a tpyo"]
    line $::TYB "a typo" [j replace -ns urn:xmpp:message-correct:0 -id $typo]
    line $::TYB "and once more" [j thread -body T1]
    set back [line $::TYB "he takes this back"]
    line $::TYB "" [j retract -ns urn:xmpp:message-retract:1 -id $back]
    say $::JUL $::TYB "an edit is comin"
    must message edit -acc $::JUL -chat $::TYB -id [id_of $::JUL $::TYB "an edit is comin"] -body "an edit came"
    say $::JUL $::TYB "I take this back"
    must message retract -acc $::JUL -chat $::TYB -id [id_of $::JUL $::TYB "I take this back"]
    say $::JUL $::TYB "a reply" -reply_to_id [id_of $::JUL $::TYB "good den"]
    must message react -acc $::JUL -chat $::TYB -id [id_of $::JUL $::TYB "good den"] -emoji 👍
    set mine [dict get [row_with $::JUL $::TYB "good den to you"] origin_id]
    line $::TYB "" [j reactions -ns urn:xmpp:reactions:0 -id $mine { j reaction -body ❤ }]
    run 100
}
step files {
    file mkdir [file join $DIR made]
    set png [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==]
    foreach n {one two three} {
        set f [open [file join $DIR made $n.png] wb]; puts -nonewline $f $png$n; close $f
    }
    must message send_file -acc $::JUL -chat $::TYB -path [file join $DIR made one.png] -caption "one file"
    run 600
    must message send_file -acc $::JUL -chat $::ROM -path [file join $DIR made two.png] -caption "a sealed file"
    run 800
    line $::TYB https://upload.verona.lit/x/his.jpg [j x -ns jabber:x:oob { j url -body https://upload.verona.lit/x/his.jpg }]
    run 100
}
step album {
    foreach {chat words} [list $::TYB "an album" $::ROM "a sealed album"] {
        must message send_album -acc $::JUL -chat $chat -caption $words -files [list \
            [dict create url https://up.example/a.jpg name a.jpg size 10 mime image/jpeg hash [binary encode base64 [string repeat A 32]]] \
            [dict create url https://up.example/b.png name b.png size 20 mime image/png hash [binary encode base64 [string repeat B 32]]]]
        run 200
    }
}

# ---- each encryption, both ways -------------------------------------------------
step omemo2 {
    must omemo set_enabled -acc $::JUL -jid $::ROM -value 1
    must omemo set_enabled -acc $::ROM -jid $::JUL -value 1
    say $::JUL $::ROM "sealed one"
    say $::ROM $::JUL "sealed two"
    say $::JUL $::ROM "sealed thre"
    must message edit -acc $::JUL -chat $::ROM -id [id_of $::JUL $::ROM "sealed thre"] -body "sealed three"
    say $::ROM $::JUL "sealed and taken back"
    must message retract -acc $::ROM -chat $::JUL -id [id_of $::ROM $::JUL "sealed and taken back"]
    must message react -acc $::ROM -chat $::JUL -id [id_of $::ROM $::JUL "sealed one"] -emoji 🎉
    run 100
}
step omemo03 {
    foreach {a b} [list $::JUL $::BEN $::BEN $::JUL] {
        must omemo set_mode -acc $a -jid $b -mode legacy
        must omemo set_enabled -acc $a -jid $b -value 1
    }
    say $::JUL $::BEN "old seal one"
    say $::BEN $::JUL "old seal two"
    say $::JUL $::BEN "old seal three"
}
step megolm {
    must matrix state -acc $::JUL -jid $::MER
    must matrix state -acc $::MER -jid $::JUL
    run 200
    must matrix set_encrypted -acc $::JUL -jid $::MER
    run 600
    say $::JUL $::MER "megolm one"
    must matrix set_encrypted -acc $::MER -jid $::JUL
    run 600
    say $::MER $::JUL "megolm two"
    say $::JUL $::MER "megolm three"
}
step megolm-waits {
    # nurse's key to juliet is held by the server: her lines wait for it.
    must matrix state -acc $::NUR -jid $::JUL
    run 200
    lappend ::HoldKeysFrom [list $::NUR $::JUL]
    must matrix set_encrypted -acc $::NUR -jid $::JUL
    must matrix set_encrypted -acc $::JUL -jid $::NUR
    run 600
    say $::NUR $::JUL "waits for its key"
    say $::NUR $::JUL "waits as well"
    upg_log "held keys: [llength $::HeldKeys]"
}
step otr {
    tacky otr start -acc $::BEN -jid [full $::NUR]
    run 200
    must otr accept -acc $::NUR -jid [full $::BEN]
    run 400
    say $::BEN [full $::NUR] "off the record one"
    say $::NUR [full $::BEN] "off the record two"
    set st [must otr state -acc $::BEN -jid [full $::NUR]]
    must otr verify -acc $::BEN -jid [full $::NUR] -fingerprint [dict get $st fingerprint] -value 1
}
step omemo-known {
    foreach d {paris4242 paris4343 laertes4646} { foreach p {legacy v2} { peer_learn $d $::JUL $p } }
    deliver [peer_message paris4242 $::JUL v2 "paris, known device"]
    run 200
}

# ---- rooms -----------------------------------------------------------------------
step rooms {
    foreach {room accs} [list $::HALL [list $::JUL $::ROM] $::ORCHARD [list $::JUL $::ROM $::BEN] $::CRYPT [list $::JUL $::MER $::NUR]] {
        foreach acc $accs { must muc join -acc $acc -jid $room -nick [string totitle [jid username $acc]]; run 100 }
    }
    run 500
    room_line "good morrow, hall"
    set r [room_line "a room tpyo"]
    room_line "a room typo" [j replace -ns urn:xmpp:message-correct:0 -id $r]
    set r [room_line "taken back in the hall"]
    room_line "" [j retract -ns urn:xmpp:message-retract:1 -id $r]
    say $::JUL $::HALL?join "juliet speaks"
    say $::ROM $::HALL?join "romeo speaks"
    must message react -acc $::ROM -chat $::HALL?join -id [id_of $::ROM $::HALL?join "juliet speaks"] -emoji 🌹
    run 100
}
step room-omemo {
    foreach acc [list $::JUL $::ROM $::BEN] { must omemo set_enabled -acc $acc -jid $::ORCHARD?join -value 1; run 200 }
    say $::JUL $::ORCHARD?join "under the trees"
    say $::ROM $::ORCHARD?join "by yonder moon"
    say $::BEN $::ORCHARD?join "he is hid among them"
}
step room-megolm {
    foreach acc [list $::JUL $::MER $::NUR] { ask matrix set_encrypted -acc $acc -jid $::CRYPT?join; run 600 }
    say $::JUL $::CRYPT?join "in the crypt"
    say $::MER $::CRYPT?join "a grave man"
}

# ---- calls, pins, drafts, read and unread --------------------------------------------
step calls {
    foreach {sid end} {missed1 retract busy1 ""} {
        deliver [j message -from $::TYB/phone -to $::JUL -type chat -id $sid {
            j propose -ns urn:xmpp:jingle-message:0 -id $sid { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
            j store -ns urn:xmpp:hints
        }]
        run 100
        if {$end ne ""} {
            deliver [j message -from $::TYB/phone -to $::JUL -type chat -id $sid-r {
                j retract -ns urn:xmpp:jingle-message:0 -id $sid
                j store -ns urn:xmpp:hints
            }]
        } else { must calls reject -acc $::JUL -sid $sid }
        run 200
    }
}
step pins {
    must chatlist pin -acc $::JUL -jid $::ROM
    must chatlist pin -acc $::JUL -jid $::HALL?join
    must chats pin_shared -acc $::JUL -jid $::TYB -id [id_of $::JUL $::TYB "good den"]
    must chats mute -acc $::JUL -jid $::BEN -until never
    must sync set -acc $::JUL -ns org.example.host -key pins/$::TYB -value "\[1\]"
}
step drafts {
    must sync set -acc $::JUL -ns org.example.host -key draft/$::ROM -value {{"text":"half a line"}}
    must sync set -acc $::JUL -ns org.example.host -key draft/gone -value x
    must sync delete -acc $::JUL -ns org.example.host -key draft/gone
}
step read {
    foreach {acc chat} [list $::JUL $::TYB $::JUL $::ROM $::JUL $::HALL?join $::ROM $::JUL] {
        set rows [chat_rows $acc $chat]
        must message mark_displayed -acc $acc -chat $chat -id [dict get [lindex $rows end] id]
    }
    run 100
    line $::TYB "unread one"
    line $::TYB "unread two"
    say $::ROM $::JUL "sealed and unread"
    room_line "unread in the hall"
    must chatlist mark_unread -acc $::JUL -jid $::MER -on 1
    run 200
}
step lost {
    # What romeo's store fails to keep, with a line stored above it: acked
    # by 1.4.6, a mark of where the next walk starts since 1.5-rc3.
    set ::LineTo $::ROM
    line $::TYB "to romeo, kept"
    run 100
    store_fails { line $::TYB "to romeo, the store failing" }
    store_fails { room_line "in the hall, romeo's store failing" }
    line $::TYB "to romeo, kept after it"
    room_line "in the hall, after it"
    set ::LineTo $::JUL
    run 300
    dict set ::Notes lost_marks [module_rows $::ROM message]
}

dict set ::Notes steps $::STEPS
dict set ::Notes version [expr {[info exists env(LIBTACKY_DESCRIBE)] ? $env(LIBTACKY_DESCRIBE) : "?"}]
dict set ::Notes tier $TIER
write_tcl [file join $DIR snap-0-whole.tcl] [world_snapshot]

# ---- away, and a walk cut in the middle -------------------------------------------------
world_cut $::ACCS
for {set i 1} {$i <= 130} {incr i} { line $::TYB "away $i" }
for {set i 1} {$i <= 70} {incr i} { room_line "hall away $i" }
set ::PageBudget 2
set ::LOG {}
world_up [list $::JUL] 1500
# A line on top of the walk that is not whole.
line $::TYB "live over the hole"
room_line "live in the hall over the hole"
run 400
write_tcl [file join $DIR log-0.tcl] $::LOG
upg_log "lost marks: [llength [dict get $::Notes lost_marks]]"
upg_log "after the cut: [llength [chat_rows $::JUL $::TYB]] rows of tybalt's, [llength [chat_rows $::JUL $::HALL?join]] of the hall"
# Two write from devices their lists do not name, and their server is slow.
# laertes's line has waited its ten seconds: a row that waits (since 1.5) or
# a placeholder. That of paris is held (in memory alone until 1.5-rc3) as the
# process is killed.
lists_told $::PAR
lists_told $::LAE
run 100
set ::Silent [list $::PAR $::LAE]
deliver [peer_message laertes4646 $::JUL v2 "laertes, a device not listed" {} {} omwait]
run 12000
write_tcl [file join $DIR snap-0.tcl] [world_snapshot]
deliver [peer_message paris4343 $::JUL v2 "paris, held as the app died" {} {} omheld]
update idletasks; update
dict set ::Notes held_rows [llength [module_rows $::JUL omemo_held]]
upg_log "held rows: [dict get $::Notes held_rows]"
world_save $DIR
peer_save $DIR
write_tcl [file join $DIR errors-0.tcl] $::Errors
upg_log "errors: [lmap e $::Errors { lrange $e 0 1 }]"
# Killed: nothing is closed.
exit 0
