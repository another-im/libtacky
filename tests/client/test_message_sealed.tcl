# Unit tests for the rows the catch-up's peek stores sealed (message.tcl
# Open, ApplyOpened, SettleSealed, DecryptPhase; messagestore sealedOpened,
# sealedHide, sealedRows): an archived OMEMO message read ahead of its turn
# that the ratchet may not open yet is a placeholder with the stanza as it
# came, never a verdict on what this device can read, and the walk's copy
# of it, in order, opens it in place or takes it off the chat.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set sealed_common [tacky_env -mock conn -account $acc -extra-setup {
    set ::_events {}
    foreach ev {<New> <Edited> <Removed>} {
        tacky listen message $ev [list apply {{name ev} {
            set m [dict getdef $ev -message ""]
            lappend ::_events [list $name \
                [expr {$m eq "" ? [dict get $ev -timestamp] : [dict get $m timestamp]}] \
                [expr {$m eq "" ? "" : [dict getdef $m unreadable ""]}] \
                [expr {$m eq "" ? "" : [dict getdef [dict getdef $m content {}] body ""]}]]
        }} $ev]
    }
    # decryptForwarded stands in for the ratchet. The payload names what
    # the message is: `plain` opens in any mode; `later` opens in order
    # (mode walk) and is sealed ahead of its turn (mode peek), as a message
    # past the ratchet's bound is; `crypto` is sealed ahead of its turn and
    # unreadable in order; `nothing` is a key transport, nothing to show.
    # Each call's mode is recorded.
    set ::_modes {}
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {mode 0}} {
        set enc [lindex [xsearch $msgNode encrypted] 0]
        if {$enc eq ""} { return $msgNode }
        lappend ::_modes $mode
        set what [xsearch $enc payload -get body]
        set peek [expr {$mode eq "peek"}]
        switch -- $what {
            plain { return [$self SynthesisePlain $msgNode "opened text" "" legacy] }
            later {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} "1001 keys" 1] }
                return [$self SynthesisePlain $msgNode "opened text" "" legacy]
            }
            crypto {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} crypto 1] }
                return [$self SynthesisePlain $msgNode \
                    [dict get $::xmpp::client::omemo::DECRYPT_FAILED crypto] "" legacy {} crypto]
            }
            nothing {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} crypto 1] }
                return [$self SynthesiseBodyless $msgNode legacy]
            }
        }
        error "unknown payload $what"
    }
} -extra-cleanup {
    mock_rename ::tacky_omemo decryptForwarded {}
    mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
}]

# The archive's result $id, stamped $stamp, of an OMEMO message from alice
# whose payload is $what (the stand-in's word).
proc sealed_result {id stamp what} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type chat -from alice@example.com/phone -to $::acc -id o-$id {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 4242 { j key -rid 1 -body AAAA }
                    j payload -body $what
                }
                j body -body "I sent you an OMEMO encrypted message"
            }
        }
    }
}

# The account's anchor from an earlier session: a row of alice's just
# before the archive's results, so a connect's run asks the newest page
# first (the peek, read ahead of its turn) and walks forward from the anchor.
proc sealed_anchor {} {
    $::_client message messagestore store [list [dict create \
        timestamp [ParseTimestamp 2023-12-31T23:59:00Z] chat_jid alice@example.com \
        from_jid alice@example.com body anchor server_id s0]]
}

proc sealed_connect {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
}

# The last MAM query written.
proc sealed_iq {} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set found $st }
    }
    return $found
}

# The archive answering the last MAM query with $results ({id stamp what}
# each, sealed_result's), complete or not.
proc sealed_answer {results complete {iq ""}} {
    if {$iq eq ""} { set iq [sealed_iq] }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set ids {}
    foreach r $results {
        set rn [sealed_result {*}$r]
        dict set rn attrs queryid $qid
        lappend ids [lindex $r 0]
        $::_client mam onResultMessage [j message -from $::acc { j #as-is $rn }]
    }
    $::_client iq feed [j iq -type result -id [dict get $iq attrs id] {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
            }
        }
    }]
    update
}

# A connect's peek page holding $results, the walk not yet answered: a
# peek that drew nothing readable asks the page before it, which the
# archive answers as its start, empty.
proc sealed_peek {results} {
    sealed_connect
    sealed_answer $results false
    sealed_to_walk
}

# Whether $iq is a forward walk's query (an RSM <after/>).
proc sealed_is_walk {iq} {
    expr {[xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm after] ne ""}
}

# Answer the peek's further pages empty, as the archive's start, until the
# walk's query is the one out.
proc sealed_to_walk {} {
    for {set n 0} {$n < 4} {incr n} {
        set iq [sealed_iq]
        if {$iq eq "" || [sealed_is_walk $iq]} return
        sealed_answer {} true $iq
        if {[sealed_iq] eq $iq} return
    }
}

# The run under way ends short of now: each query errors until none follows.
proc sealed_stop_short {} {
    for {set n 0} {$n < 4} {incr n} {
        set iq [sealed_iq]
        $::_client iq feed [j iq -type error -id [dict get $iq attrs id] {
            j error -type cancel {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update
        if {[sealed_iq] eq $iq} return
    }
}

# The link drops and the next session starts its run.
proc sealed_reconnect {} {
    $::_client conn fire_interrupted "connection reset"
    sealed_connect
}

# The row of the archive id $sid as the host sees it: {unreadable body
# sealed-stanza-kept server_id}, or `gone` (a hidden row leaves the pages).
proc sealed_row {sid} {
    foreach row [dict get [$::_client message messagestore get latest alice@example.com 50] messages] {
        if {[dict get $row server_id] ne $sid} continue
        return [list [dict getdef $row unreadable ""] [dict getdef [dict get $row content] body ""] \
            [expr {[string first "<encrypted" [dict get $row raw_xml]] >= 0}] [dict get $row server_id]]
    }
    return gone
}

# The stamp of the row of $sid, "" when none.
proc sealed_ts {sid} {
    foreach row [dict get [$::_client message messagestore get latest alice@example.com 50] messages] {
        if {[dict get $row server_id] eq $sid} { return [dict get $row timestamp] }
    }
    return ""
}

test sealed-peek-stores-a-placeholder \
    {ahead of its turn, a message the stand-in cannot open yet is a new row marked sealed: a placeholder with the stanza as it came, its ids kept, not an arrival} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z later}}
        list [sealed_row s1] $::_modes [lmap e $::_events {lindex $e 0}]
    } -result {{sealed {} 1 s1} peek {}}

test sealed-walk-opens-in-place \
    {the walk's copy of a sealed row opens it in order: the row's content replaced in place, the host told <Edited>, the row's stamp and ids kept} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z later}}
        set ts [sealed_ts s1]
        set ::_events {}
        sealed_answer {{s1 2024-01-01T00:00:00Z later}} true
        list [sealed_row s1] [expr {[sealed_ts s1] == $ts}] $::_events $::_modes
    } -result [list {{} {opened text} 0 s1} 1 \
        [list [list <Edited> 1704067200000000 {} {opened text}]] {peek 0}]

test sealed-walk-copy-this-device-cannot-read-joins-the-run \
    {when the walk's copy does not open either, the placeholder leaves the chat and the message is counted in its day's run, as any archived unreadable one} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z crypto}}
        set ts [sealed_ts s1]
        set ::_events {}
        sealed_answer {{s1 2024-01-01T00:00:00Z crypto}} true
        set run [$::_client message messagestore runOf alice@example.com $ts]
        list [sealed_row s1] [lindex $::_events 0] [expr {$run ne ""}] \
            [dict get [dict get $run run] crypto]
    } -result [list gone [list <Removed> 1704067200000000 {} {}] 1 1]

test sealed-walk-copy-with-nothing-to-show-leaves-the-chat \
    {a sealed row whose stanza was a key transport is taken off the chat} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z nothing}}
        set ::_events {}
        sealed_answer {{s1 2024-01-01T00:00:00Z nothing}} true
        list [sealed_row s1] [lindex $::_events 0]
    } -result [list gone [list <Removed> 1704067200000000 {} {}]]

test sealed-peek-again-leaves-it-sealed \
    {a later connect's peek that cannot open the row either is a duplicate: the row stays sealed, nothing told} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z later}}
        sealed_stop_short
        set ::_events {}
        sealed_reconnect
        sealed_answer {{s1 2024-01-01T00:00:00Z later}} false
        list [sealed_row s1] $::_events $::_modes
    } -result {{sealed {} 1 s1} {} {peek peek}}

test sealed-peek-opens-what-it-can \
    {ahead of its turn, a message the ratchet opens from its kept keys is a row as any, and the walk's copy a plain duplicate with no second decrypt} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z plain}}
        set peeked [sealed_row s1]
        set ::_events {}
        sealed_answer {{s1 2024-01-01T00:00:00Z plain}} true
        list $peeked [sealed_row s1] $::_events [llength $::_modes]
    } -result [list {{} {opened text} 0 s1} {{} {opened text} 0 s1} {} 1]

test sealed-settle-opens-what-the-walk-did-not-meet \
    {a complete run's settle reads the rows still sealed in their order and opens them in place; a short run leaves them for the next connect's walk} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z later} {s2 2024-01-01T00:01:00Z later}}
        sealed_stop_short
        set short [list [sealed_row s1] [sealed_row s2] [llength [$::_client message messagestore sealedRows]]]
        set ::_modes {}
        set ::_events {}
        sealed_reconnect
        sealed_answer {} false
        sealed_answer {} true
        list $short [sealed_row s1] [sealed_row s2] $::_modes \
            [lmap e $::_events {lindex $e 0}] [llength [$::_client message messagestore sealedRows]]
    } -result [list [list {sealed {} 1 s1} {sealed {} 1 s2} 2] {{} {opened text} 0 s1} {{} {opened text} 0 s2} \
        {0 0} {<Edited> <Edited>} 0]

test sealed-paging-back-during-a-run-is-ahead-of-turn \
    {a page paged back into while the account run is in flight is read ahead of its turn (the walk reaches it in order later); once the run has settled it is read in order} \
    {*}$sealed_common -body {
        set oldest [ParseTimestamp 2024-01-01T12:00:00Z]
        $::_client message messagestore store [list [dict create timestamp $oldest \
            chat_jid alice@example.com from_jid alice@example.com body newer server_id s9]]
        $::_client message messagestore hole add alice@example.com older $oldest
        proc ::_sealed_back {} {
            tacky message history -acc $::acc -chat alice@example.com -before $::_sealedOldest \
                -limit 50 -command [list apply {{r} {}}]
        }
        set ::_sealedOldest $oldest
        # The run's peek is in flight (the stored row is its anchor): the
        # host pages back.
        sealed_connect
        set peekIq [sealed_iq]
        ::_sealed_back
        sealed_answer {{s1 2024-01-01T00:00:00Z plain}} true
        set during $::_modes
        # The run settles: its peek answered, then its walk from the anchor.
        set ::_modes {}
        sealed_answer {} false $peekIq
        sealed_answer {} true
        $::_client message messagestore hole add alice@example.com older $oldest
        ::_sealed_back
        sealed_answer {{s2 2024-01-01T00:01:00Z plain}} true
        rename ::_sealed_back {}
        list $during $::_modes
    } -result {peek 0}


