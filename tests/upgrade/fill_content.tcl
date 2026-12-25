# fill_content.tcl -- what fill.tcl puts in the installation, step by step.
# A step this version cannot do is recorded (::STEPS) and skipped, never
# fatal: the manifest says what was written.

set ::STEPS {}
proc step {name script} {
    if {[catch {uplevel #0 $script} e opts]} {
        upg_log "step $name FAILED: $e"
        lappend ::STEPS $name [list FAILED $e]
        return 0
    }
    lappend ::STEPS $name ok
    return 1
}

set ::MSEQ 0
proc clear_from {from acc body args} {
    set id cm[incr ::MSEQ]
    set extra $args
    set to $acc/$::RES($acc)
    return [j message -from $from -to $to -type chat -id $id {
        j body -body $body
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$id -by $acc
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach n $extra { j #as-is $n }
    }]
}
proc send_msg {acc chat body args} {
    set ts [acall message send -acc $acc -chat $chat -body $body {*}$args]
    settle 6
    return [row_id $acc $chat $ts]
}
proc ack_all {acc} {
    # The server's ack of everything written so far (SM).
    set c [client_of $acc]
    catch {$c conn fire_acked [lmap s [$c conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }]}
    settle 4
}

# ---- 1:1 in the clear, juliet <-> mercutio ---------------------------------
step clear-incoming {
    feed $::JUL [clear_from $::MER/phone $::JUL "hello juliet, from mercutio"]
    feed $::JUL [clear_from $::MER/phone $::JUL "a thread starts here" \
        [j thread -body T-mer-1]]
    feed $::JUL [clear_from $::MER/phone $::JUL "and a reply in the thread" \
        [j thread -parent T-mer-1 -body T-mer-1a]]
    feed $::JUL [clear_from $::MER/phone $::JUL "tpyo here"]
    set ::MER_TYPO_ID cm$::MSEQ
    feed $::JUL [clear_from $::MER/phone $::JUL "typo here" \
        [j replace -ns urn:xmpp:message-correct:0 -id $::MER_TYPO_ID]]
    feed $::JUL [clear_from $::MER/phone $::JUL "this one he takes back"]
    set rid cm$::MSEQ
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id rt$rid {
        j retract -ns urn:xmpp:message-retract:1 -id $rid
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
        j body -body "/me retracted a message"
        j store -ns urn:xmpp:hints
    }]
}
step clear-outgoing {
    set ::J_OUT1 [send_msg $::JUL $::MER "hi mercutio, from juliet"]
    set ::J_EDIT [send_msg $::JUL $::MER "an edit is coming"]
    acall message edit -acc $::JUL -chat $::MER -id $::J_EDIT -body "an edit came"
    set ::J_RETR [send_msg $::JUL $::MER "I take this back"]
    acall message retract -acc $::JUL -chat $::MER -id $::J_RETR
    ack_all $::JUL
}
step clear-reaction {
    set first [row_id $::JUL $::MER [lindex [lsort -integer \
        [[store_db $::JUL] eval {SELECT timestamp FROM chat_message WHERE chat_jid = $::MER AND from_jid = $::MER ORDER BY timestamp LIMIT 1}]] 0]]
    set ::MER_FIRST $first
    acall message react -acc $::JUL -chat $::MER -id $first -emoji 👍
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id rx1 {
        j reactions -ns urn:xmpp:reactions:0 -id $::J_OUT1 { j reaction -body ❤ }
        j store -ns urn:xmpp:hints
    }]
}
step shared-pin {
    acall chats pin_shared -acc $::JUL -jid $::MER -id $::MER_FIRST
}
proc poll_id_at {acc chat ts} {
    foreach m [acall message history -acc $acc -chat $chat -limit 50] {
        if {[dict get $m timestamp] == $ts} {
            return [dict get $m content poll id]
        }
    }
    error "no poll row at $ts"
}
step polls {
    set ts [acall polls send -acc $::JUL -jid $::MER -question "open poll?" -options {yes no}]
    settle 6
    set ::POLL_OPEN [poll_id_at $::JUL $::MER $ts]
    set ts [acall polls send -acc $::JUL -jid $::MER -question "closed poll?" -options {a b c}]
    settle 6
    set ::POLL_CLOSED [poll_id_at $::JUL $::MER $ts]
    acall polls vote -acc $::JUL -jid $::MER -id $::POLL_CLOSED -choices {0}
    acall polls close -acc $::JUL -jid $::MER -id $::POLL_CLOSED
    # mercutio votes in the open one (a XEP-0444 reaction with its emoji)
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id pv1 {
        j reactions -ns urn:xmpp:reactions:0 -id $::POLL_OPEN { j reaction -body 2️⃣ }
        j store -ns urn:xmpp:hints
    }]
}
step call-invite {
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id ci1 {
        j invite -ns urn:xmpp:call-invites:0 -video true {
            j jingle -sid ci-sid-1 -jid $::MER/phone
        }
        j body -body "Join my call"
        j store -ns urn:xmpp:hints
    }]
}

# ---- a file with a caption (XEP-0367 attach-to) from mercutio ----------------
step caption {
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id file1 {
        j body -body https://upload.verona.lit/x/picture.jpg
        j x -ns jabber:x:oob { j url -body https://upload.verona.lit/x/picture.jpg }
        j stanza-id -ns urn:xmpp:sid:0 -id sid-file1 -by $::JUL
        j origin-id -ns urn:xmpp:sid:0 -id file1
    }]
    feed $::JUL [j message -from $::MER/phone -to $::JUL/$::RES($::JUL) -type chat -id cap1 {
        j body -body "the caption of the picture"
        j attach-to -ns urn:xmpp:message-attaching:1 -id file1
        j stanza-id -ns urn:xmpp:sid:0 -id sid-cap1 -by $::JUL
        j origin-id -ns urn:xmpp:sid:0 -id cap1
    }]
}

# ---- a scheduled message (1.1.4 to 1.3 only) ----------------------------------
step scheduled {
    set at [expr {([clock seconds] + 7200) * 1000000}]
    acall message send -acc $::JUL -chat $::MER -body "a message for later" -at $at
    settle 6
}

# ---- a room ---------------------------------------------------------------------
proc room_presence {nick occ {self 0} {jid ""}} {
    j presence -from $::ROOM/$nick -to $::JUL/$::RES($::JUL) {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j x -ns http://jabber.org/protocol/muc#user {
            if {$jid ne ""} {
                j item -role participant -affiliation member -jid $jid
            } else {
                j item -role participant -affiliation member
            }
            if {$self} { j status -code 110 }
        }
    }
}
proc room_msg {nick occ id body args} {
    set extra $args
    j message -from $::ROOM/$nick -to $::JUL/$::RES($::JUL) -type groupchat -id $id {
        j body -body $body
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j stanza-id -ns urn:xmpp:sid:0 -id rsid-$id -by $::ROOM
        j origin-id -ns urn:xmpp:sid:0 -id $id
        foreach n $extra { j #as-is $n }
    }
}
step room {
    set ::_joined pending
    tacky muc join -acc $::JUL -jid $::ROOM -nick Juliet \
        -command {apply {{r} {set ::_joined ok}}} -onerror {apply {{e} {set ::_joined [list error $e]}}}
    settle 6
    feed $::JUL [room_presence Mercutio occ-mer 0 $::MER/phone]
    feed $::JUL [room_presence Juliet occ-jul 1]
    feed $::JUL [j message -from $::ROOM -to $::JUL/$::RES($::JUL) -type groupchat -id subj1 {
        j subject -body "The great hall"
    }]
    settle 6
    upg_log "room join: $::_joined"
    feed $::JUL [room_msg Mercutio occ-mer r1 "good morrow, hall"]
    feed $::JUL [room_msg Mercutio occ-mer r2 "a room thread" [j thread -body T-room-1]]
    feed $::JUL [room_msg Mercutio occ-mer r3 "a room typo"]
    feed $::JUL [room_msg Mercutio occ-mer r3c "a room fix" \
        [j replace -ns urn:xmpp:message-correct:0 -id r3]]
    # ours, and its reflection
    set c [client_of $::JUL]
    set mark [llength [$c conn get_written]]
    acall message send -acc $::JUL -chat $::ROOM?join -body "juliet speaks in the hall"
    settle 4
    foreach s [lrange [$c conn get_written] $mark end] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @type] ne "groupchat"} continue
        set oid [xsearch $s origin-id -get @id]
        feed $::JUL [room_msg Juliet occ-jul $oid "juliet speaks in the hall"]
    }
    set first [lindex [lindex [try_call message history -acc $::JUL -chat $::ROOM?join -limit 20] 1] 0]
    catch {acall message react -acc $::JUL -chat $::ROOM?join -id [dict get $first id] -emoji 🎉}
}

# ---- a stranger -----------------------------------------------------------
step stranger {
    feed $::JUL [clear_from $::TYB/x $::JUL "a stranger writes"]
}

# ---- the second account ---------------------------------------------------
step nurse {
    feed $::NUR [clear_from $::JUL/balcony $::NUR "nurse, a word"]
    send_msg $::NUR $::JUL "anon, anon"
    ack_all $::NUR
}

# ---- OMEMO ----------------------------------------------------------------
step omemo-learn {
    foreach p {legacy v2} { peer_learn romeo $::JUL $p }
    peer_learn romeo2 $::JUL v2
    peer_learn benvolio $::JUL legacy
    foreach n {jverified jundecided jdeclined} {
        foreach p {legacy v2} { peer_learn $n $::JUL $p; peer_learn $n $::ROM $p }
    }
}
step omemo-incoming {
    feed $::JUL [peer_message romeo $::JUL legacy "romeo under 0.3"]
    feed $::JUL [peer_message romeo $::JUL v2 "romeo under OMEMO 2"]
    feed $::JUL [peer_message romeo $::JUL v2 "romeo, again under OMEMO 2"]
    feed $::JUL [peer_message benvolio $::JUL legacy "benvolio under 0.3"]
}
step omemo-outgoing {
    acall omemo set_enabled -acc $::JUL -jid $::ROM -value 1
    acall omemo set_enabled -acc $::JUL -jid benvolio@montague.lit -value 1
    set c [client_of $::JUL]
    $c conn clear
    set ::J_OM1 [send_msg $::JUL $::ROM "juliet to romeo, sealed"]
    set ::J_OM2 [send_msg $::JUL benvolio@montague.lit "juliet to benvolio, 0.3"]
    set ::OUT_READ {}
    foreach s [$c conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set to [jid bare [xsearch $s -get @to]]
        if {$to eq $::ROM} {
            lappend ::OUT_READ romeo-v2 [peer_reads romeo $s v2 $::JUL]
        } elseif {$to eq "benvolio@montague.lit"} {
            lappend ::OUT_READ benvolio-legacy [peer_reads benvolio $s legacy $::JUL]
        }
    }
    upg_log "peers read: $::OUT_READ"
    ack_all $::JUL
}
# romeo's devices: RDEV verified, RDEV2 declined; own devices: verified,
# declined, and one left undecided. (Since 1.4.0-rc an own device is
# verified only by comparing keys: that step fails there.)
step trust-contact-verified { acall omemo trust -acc $::JUL -jid $::ROM -device $::RDEV -state trusted }
step trust-contact-declined { acall omemo trust -acc $::JUL -jid $::ROM -device $::RDEV2 -state untrusted }
step trust-own-verified { acall omemo trust -acc $::JUL -jid $::JUL -device $::JDEV_VERIFIED -state trusted }
# The other installation of this account (the two-device scenario): verified.
step trust-own-other-installation {
    if {$::SHARED} {
        foreach d [lindex [try_call omemo own_devices -acc $::JUL] 1] {
            set dev [dict get $d device]
            if {[dict get $d this] || $dev in [list $::JDEV_VERIFIED $::JDEV_UNDECIDED $::JDEV_DECLINED]} continue
            acall omemo trust -acc $::JUL -jid $::JUL -device $dev -state trusted
            upg_log "verified the other installation's device $dev"
        }
    }
}
step trust-own-declined { acall omemo trust -acc $::JUL -jid $::JUL -device $::JDEV_DECLINED -state untrusted }
step omemo-held {
    # Messages the old peers seal now and deliver only after the upgrade.
    set ::HELD [list \
        legacy [peer_message romeo $::JUL legacy "held under 0.3" {} {} held1] \
        v2 [peer_message romeo $::JUL v2 "held under OMEMO 2" {} {} held2]]
}

# ---- chat-level choices (the 1.3 lists that move into sync/0) -------------
step mute {
    acall chats mute -acc $::JUL -jid $::MER -until never
    acall chats mute -acc $::NUR -jid $::JUL -until 86400
}
step chat-pins {
    acall chatlist pin -acc $::JUL -jid $::ROM
    acall chatlist pin -acc $::NUR -jid $::JUL
}
step unread-mark {
    acall chatlist mark_unread -acc $::JUL -jid benvolio@montague.lit -on 1
}
step autofetch-senders {
    acall file trust_sender -acc $::JUL -jid $::TYB
}
step omemo-chat-off {
    acall omemo set_enabled -acc $::JUL -jid $::MER -value 0
}
step host-sync {
    # A host's own entry in the sync store ("pin for me" and kin are hosts').
    acall sync set -acc $::JUL -ns org.example.upgrade -key pins/$::MER -value "\[\"$::MER_FIRST\"\]"
}
settle
