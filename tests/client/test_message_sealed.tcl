# Unit tests for the rows the catch-up's peek stores sealed (message.tcl
# Open, SealedOpened, SealedSettle, DecryptPhase; messagestore sealedOpened,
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
    rename ::tacky_omemo::Snit_methoddecryptForwarded ::tacky_omemo::Snit_methoddecryptForwarded.real
    proc ::tacky_omemo::Snit_methoddecryptForwarded {type selfns win self msgNode {ts ""} {mode 0}} {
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
    rename ::tacky_omemo::Snit_methoddecryptForwarded {}
    rename ::tacky_omemo::Snit_methoddecryptForwarded.real ::tacky_omemo::Snit_methoddecryptForwarded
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

proc sealed_phase {peek} {
    set [$::_client message info vars PeekLive] $peek
}

# ParseResultNode of $rn for alice's chat, stored when it is a new row:
# {verdict V stored_ts S}.
proc sealed_file {rn} {
    set r [$::_client message ParseResultNode $rn alice@example.com]
    switch [dict get $r verdict] {
        new {
            set res [$::_client message messagestore store [list [dict get $r msg]]]
            return [list new [lindex [dict get $res inserted] 0] [dict getdef $r sealed 0]]
        }
        opened {
            $::_client message SealedOpened alice@example.com $r
            return [list opened [dict get $r stored_ts] [dict get [dict get $r inner] verdict]]
        }
    }
    return [list [dict get $r verdict] [dict getdef $r stored_ts ""] ""]
}

# The row at $ts as the host sees it: {unreadable body sealed-stanza-kept
# server_id}, or `gone` (a hidden row leaves the pages).
proc sealed_row {ts} {
    set row [lindex [$::_client message messagestore get ids alice@example.com [list $ts]] 0]
    if {$row eq ""} { return gone }
    list [dict getdef $row unreadable ""] [dict getdef [dict get $row content] body ""] \
        [expr {[string first "<encrypted" [dict get $row raw_xml]] >= 0}] [dict get $row server_id]
}

test sealed-peek-stores-a-placeholder \
    {ahead of its turn, a message the stand-in cannot open yet is a new row marked sealed: a placeholder with the stanza as it came, its ids kept, not an arrival} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]] verdict ts sealed
        sealed_phase 0
        list $verdict $sealed [sealed_row $ts] $::_modes
    } -result {new 1 {sealed {} 1 s1} peek}

test sealed-walk-opens-in-place \
    {the walk's copy of a sealed row opens it in order: the row's content replaced in place, the host told <Edited>, the row's stamp and ids kept} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]] - ts -
        sealed_phase 0
        set ::_events {}
        set r [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]]
        list $r [sealed_row $ts] $::_events $::_modes
    } -result [list [list opened 1704067200000000 new] {{} {opened text} 0 s1} \
        [list [list <Edited> 1704067200000000 {} {opened text}]] {peek 0}]

test sealed-walk-copy-this-device-cannot-read-joins-the-run \
    {when the walk's copy does not open either, the placeholder leaves the chat and the message is counted in its day's run, as any archived unreadable one} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z crypto]] - ts -
        sealed_phase 0
        set ::_events {}
        set r [sealed_file [sealed_result s1 2024-01-01T00:00:00Z crypto]]
        $::_client message FlushRuns
        set run [$::_client message messagestore runOf alice@example.com $ts]
        list $r [sealed_row $ts] [lindex $::_events 0] [expr {$run ne ""}] \
            [dict get [dict get $run run] crypto]
    } -result [list [list opened 1704067200000000 unreadable] gone \
        [list <Removed> 1704067200000000 {} {}] 1 1]

test sealed-walk-copy-with-nothing-to-show-leaves-the-chat \
    {a sealed row whose stanza was a key transport is taken off the chat} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z nothing]] - ts -
        sealed_phase 0
        set ::_events {}
        set r [sealed_file [sealed_result s1 2024-01-01T00:00:00Z nothing]]
        set shown [lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
            dict get $m timestamp
        }]
        list $r $shown [lindex $::_events 0]
    } -result [list [list opened 1704067200000000 drop] {} [list <Removed> 1704067200000000 {} {}]]

test sealed-peek-again-leaves-it-sealed \
    {a later peek that cannot open the row either is a duplicate: the row stays sealed, nothing told} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]] - ts -
        set ::_events {}
        set r [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]]
        sealed_phase 0
        list $r [sealed_row $ts] $::_events $::_modes
    } -result [list [list duplicate 1704067200000000 ""] {sealed {} 1 s1} {} {peek peek}]

test sealed-peek-opens-what-it-can \
    {ahead of its turn, a message the ratchet opens from its kept keys is a row as any, and the walk's copy a plain duplicate with no second decrypt} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z plain]] verdict ts sealed
        sealed_phase 0
        set r [sealed_file [sealed_result s1 2024-01-01T00:00:00Z plain]]
        list $verdict $sealed [sealed_row $ts] $r [llength $::_modes]
    } -result [list new 0 {{} {opened text} 0 s1} [list duplicate 1704067200000000 ""] 1]

test sealed-settle-opens-what-the-walk-did-not-meet \
    {a complete run's settle reads the rows still sealed in their order and opens them in place; a short run leaves them for the next connect's walk} \
    {*}$sealed_common -body {
        sealed_phase 1
        lassign [sealed_file [sealed_result s1 2024-01-01T00:00:00Z later]] - ts1 -
        lassign [sealed_file [sealed_result s2 2024-01-01T00:01:00Z later]] - ts2 -
        sealed_phase 0
        set ::_modes {}
        $::_client message SealedSettle 0
        set short [list [sealed_row $ts1] [sealed_row $ts2] [llength [$::_client message messagestore sealedRows]]]
        set ::_events {}
        $::_client message SealedSettle 1
        list $short [sealed_row $ts1] [sealed_row $ts2] $::_modes \
            [lmap e $::_events {lindex $e 0}] [llength [$::_client message messagestore sealedRows]]
    } -result [list [list {sealed {} 1 s1} {sealed {} 1 s2} 2] {{} {opened text} 0 s1} {{} {opened text} 0 s2} \
        {0 0} {<Edited> <Edited>} 0]

test sealed-paging-back-during-a-run-is-ahead-of-turn \
    {a page paged back into while the account run is in flight is read ahead of its turn (the walk reaches it in order later); outside a run it is read in order} \
    {*}$sealed_common -body {
        set inflight [$::_client message info vars CatchupInFlight]
        dict set $inflight "" 1
        $::_client message IngestMamBatch alice@example.com \
            [dict create messages [list [sealed_result s1 2024-01-01T00:00:00Z plain]]]
        dict unset $inflight ""
        $::_client message IngestMamBatch alice@example.com \
            [dict create messages [list [sealed_result s2 2024-01-01T00:01:00Z plain]]]
        set ::_modes
    } -result {peek 0}

