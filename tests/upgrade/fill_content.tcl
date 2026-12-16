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
step omemo-trust {
    # romeo's devices: RDEV verified, RDEV2 declined; own devices: verified,
    # declined, and one left undecided.
    acall omemo trust -acc $::JUL -jid $::ROM -device $::RDEV -state trusted
    acall omemo trust -acc $::JUL -jid $::ROM -device $::RDEV2 -state untrusted
    acall omemo trust -acc $::JUL -jid $::JUL -device $::JDEV_VERIFIED -state trusted
    acall omemo trust -acc $::JUL -jid $::JUL -device $::JDEV_DECLINED -state untrusted
}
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
