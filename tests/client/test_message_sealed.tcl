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
    # `once` opens one time in order, its key then used, and has nothing to
    # show when read again; ahead of its turn it is sealed as `later` is.
    set ::_modes {}
    set ::_read {}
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
            once {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} "1001 keys" 1] }
                set id [xsearch $msgNode -get @id]
                if {$id in $::_read} { return [$self SynthesiseBodyless $msgNode legacy] }
                lappend ::_read $id
                return [$self SynthesisePlain $msgNode "opened text" "" legacy]
            }
            crypto {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} crypto 1] }
                return [$self SynthesisePlain $msgNode \
                    [dict get $::xmpp::client::omemo::DECRYPT_FAILED crypto] "" legacy {} crypto]
            }
            nothing {
                if {$peek} { return [$self SynthesisePlain $msgNode "" "" legacy {} crypto 1] }
                return [$reader SynthesiseBodyless $msgNode legacy]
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
    tacky_mam_last
}

# The archive answering the last MAM query with $results ({id stamp what}
# each, sealed_result's), complete or not.
proc sealed_answer {results complete {iq ""}} {
    if {$iq eq ""} { set iq [sealed_iq] }
    tacky_mam_answer $iq [lmap r $results { sealed_result {*}$r }] $complete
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
    tacky_mam_until_quiet sealed_peek_query {apply {{iq} { sealed_answer {} true $iq }}} 4
    set iq [sealed_iq]
    if {$iq eq "" || ![sealed_is_walk $iq]} { error "sealed_to_walk: no walk followed the peek" }
}

# The last MAM query while it is the peek's (not a walk's), else "".
proc sealed_peek_query {} {
    set iq [sealed_iq]
    expr {$iq eq "" || [sealed_is_walk $iq] ? "" : $iq}
}

# The run under way ends short of now: each query errors until none follows.
proc sealed_stop_short {} {
    tacky_mam_until_quiet sealed_iq {apply {{iq} { tacky_mam_fail $iq remote-server-timeout cancel }}}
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

# BODY with the carriers failing to say whether the message $id is let in, with
# the error $says.
proc sealed_unadmitted {id says body} {
    set ::_unadmitted [list o-$id $says]
    mock_rename ::tacky_message Admitted Admitted.real
    mock_proc ::tacky_message Admitted {chat node} {
        if {[xsearch $node -get @id] eq [lindex $::_unadmitted 0]} { error [lindex $::_unadmitted 1] }
        $self Admitted.real $chat $node
    }
    try { uplevel 1 $body } finally {
        mock_rename ::tacky_message Admitted {}
        mock_rename ::tacky_message Admitted.real Admitted
    }
}

foreach {what says result} {
    a-fault {a fault of ours} {{{} fault {}} {{archive result s2}}}
    the-store {database is locked} {{} {}}
} {
test sealed-a-page-with-a-result-that-fails-$what \
    {a page a host asked for, whether its second result is let in fails to be said: a fault of ours costs that one alone, the others are rows, a placeholder stands for it, the call is answered; a store that failed is the page's, and nothing of it is a fault} \
    {*}$sealed_common -body [string map [list @SAYS@ [list $says]] {
        sealed_connect
        sealed_answer {} true
        ::tacky_messagestore TakeFaults
        set ::_page {}
        sealed_unadmitted s2 @SAYS@ {
            $::_client message goto -chat alice@example.com -date [ParseTimestamp 2024-01-01T00:00:00Z] -source remote \
                -command {apply {{rows} { set ::_page [lmap m [dict get $rows messages] { dict getdef [dict getdef $m notice {}] type [expr {[dict exists $m fault] ? "fault" : ""}] }] }}}
            catch { sealed_answer {{s1 2024-01-01T00:00:00Z plain} {s2 2024-01-01T00:01:00Z plain} {s3 2024-01-01T00:02:00Z plain}} true }
        }
        list $::_page [lmap f [::tacky_messagestore TakeFaults] { dict get $f what }]
    }] -result $result
}

test sealed-settle-with-a-row-that-fails-ends-the-run \
    {whether one of two sealed rows is let in fails to be said at the end of the run: it stays sealed, the other opens, the run ends and says so, the fault logged; the next run opens it} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_peek {{s1 2024-01-01T00:00:00Z later} {s2 2024-01-01T00:01:00Z later}}
        sealed_stop_short
        set ::_done {}
        tacky listen message <CatchupDone> {apply {{ev} { lappend ::_done [dict get $ev -jid] }}}
        ::tacky_messagestore TakeFaults
        set out {}
        sealed_unadmitted s1 "a fault of ours" {
            sealed_reconnect
            sealed_answer {} false
            sealed_answer {} true
            update
        }
        lappend out [sealed_row s1] [sealed_row s2] [expr {"" in $::_done}] \
            [lmap f [::tacky_messagestore TakeFaults] { dict get $f what }]
        sealed_reconnect
        sealed_answer {} false
        sealed_answer {} true
        lappend out [sealed_row s1]
    } -result [list {sealed {} 1 s1} {{} {opened text} 0 s2} 1 {{sealed row s1}} {{} {opened text} 0 s1}]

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

# A room's sealed rows are the room's settle's to read: the settle after its
# peek when no gap is left, and after its walk (SettleSealed with the room's
# chat). Both run while the room's own sync is still counted as running.

set ::sealed_room room@conf.example.com

# The room's archive result $id, stamped $stamp, from its occupant bob,
# whose payload is $what (the stand-in's word); in the clear for "".
proc sealed_room_result {id stamp what} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type groupchat -from $::sealed_room/bob -id o-$id {
                if {$what eq ""} {
                    j body -body "in the clear"
                } else {
                    j encrypted -ns eu.siacs.conversations.axolotl {
                        j header -sid 4242 { j key -rid 1 -body AAAA }
                        j payload -body $what
                    }
                    j body -body "I sent you an OMEMO encrypted message"
                }
            }
        }
    }
}

# The room's row read last by an earlier session (r0, the anchor its peek
# must reach to leave no gap).
proc sealed_room_anchor {} {
    $::_client message messagestore store [list [dict create \
        timestamp [ParseTimestamp 2023-12-31T23:59:00Z] chat_jid $::sealed_room?join \
        from_jid $::sealed_room/bob body anchor server_id r0]]
}

# The account's own run over before the room is joined.
proc sealed_account_settled {} {
    sealed_connect
    tacky_mam_until_quiet sealed_iq {apply {{iq} { sealed_answer {} true $iq }}}
}

# The room's rows as the host sees them: {server_id unreadable body} each.
proc sealed_room_rows {} {
    lmap row [dict get [$::_client message messagestore get latest $::sealed_room?join 50] messages] {
        list [dict get $row server_id] [dict getdef $row unreadable ""] \
            [dict getdef [dict get $row content] body ""]
    }
}

test sealed-room-peek-with-no-gap-settles-its-own-rows \
    {the account's run over, a room's peek that reaches the row read last leaves no walk: what it kept sealed is read in order at once, a message opened in place, one with nothing to show (an edit met again, its key used) taken off the chat} \
    {*}$sealed_common -body {
        sealed_room_anchor
        sealed_account_settled
        set ::_events {}
        tacky_room_page $::sealed_room [list \
            [sealed_room_result r0 2023-12-31T23:59:00Z ""] \
            [sealed_room_result r1 2024-01-01T00:00:00Z later] \
            [sealed_room_result r2 2024-01-01T00:01:00Z nothing]]
        list [sealed_room_rows] [llength [$::_client message messagestore sealedRows]] \
            [lsort [lmap e $::_events {lrange $e 0 1}]]
    } -result [list {{r0 {} anchor} {r1 {} {opened text}}} 0 \
        [list [list <Edited> 1704067200000000] [list <Removed> 1704067260000000]]]

# The room joined (our self-presence fed back), its page asked and not answered.
proc sealed_room_join {} {
    $::_client muc join -jid $::sealed_room -nick me
    $::_client conn feed [j presence -from $::sealed_room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    update
}

test sealed-room-rows-of-an-earlier-run-settle-at-the-next-join \
    {rows a room kept sealed in an earlier session, passed over by the account's settle as the room's own sync runs, are read at the room's settle, though its page does not bring them again} \
    {*}$sealed_common -body {
        sealed_room_anchor
        foreach {sid stamp what} {r1 2024-01-01T00:00:00Z later r2 2024-01-01T00:01:00Z nothing} {
            set node [lindex [xsearch [sealed_room_result $sid $stamp $what] forwarded message] 0]
            $::_client message messagestore store [list [dict create \
                timestamp [ParseTimestamp $stamp] chat_jid $::sealed_room?join \
                from_jid $::sealed_room/bob body "" server_id $sid origin_id "" \
                unreadable sealed raw_xml [::tacky::core::xml::write $node]]]
        }
        $::_client message messagestore store [list [dict create \
            timestamp [ParseTimestamp 2024-01-01T00:02:00Z] chat_jid $::sealed_room?join \
            from_jid $::sealed_room/bob body last server_id r3]]
        sealed_connect
        sealed_room_join
        while {[set iq [tacky_account_query]] ne "" && ![tacky_mam_answered $iq]} {
            sealed_answer {} true $iq
        }
        set passed [llength [$::_client message messagestore sealedRows]]
        tacky_room_page $::sealed_room [list [sealed_room_result r3 2024-01-01T00:02:00Z ""]]
        list $passed [sealed_room_rows] [llength [$::_client message messagestore sealedRows]]
    } -result {2 {{r0 {} anchor} {r1 {} {opened text}} {r3 {} last}} 0}

test sealed-room-walk-settles-what-it-did-not-meet \
    {a room's walk read through reads the rows its peek kept sealed and the walk did not bring} \
    {*}$sealed_common -body {
        sealed_room_anchor
        sealed_account_settled
        sealed_room_join
        # The peek short of the anchor: a gap, and the walk follows.
        tacky_mam_answer [tacky_room_query $::sealed_room] [list \
            [sealed_room_result r1 2024-01-01T00:00:00Z later] \
            [sealed_room_result r2 2024-01-01T00:01:00Z nothing]] false
        set walk [tacky_room_query $::sealed_room]
        set peeked [list [tacky_mam_answered $walk] [llength [$::_client message messagestore sealedRows]]]
        tacky_mam_answer $walk {} true
        list $peeked [sealed_room_rows] [llength [$::_client message messagestore sealedRows]]
    } -result {{0 2} {{r0 {} anchor} {r1 {} {opened text}}} 0}

# ---- a remote search ----------------------------------------------------------

# The archive's search form names a fulltext field.
proc sealed_searchable {} {
    $::_client mam discover_fields
    set id [xsearch [lindex [$::_client conn get_written] end] -get @id]
    $::_client iq feed [j iq -type result -id $id {
        j query -ns urn:xmpp:mam:2 { j x -ns jabber:x:data -type form { j field -var withtext } }
    }]
}

# A remote search of alice's chat answered with $results: its hits, each
# {unreadable body}.
proc sealed_search {results} {
    set ::_hits none
    $::_client message search -chat alice@example.com -query encrypted -source remote \
        -command {apply {{r} {
            set ::_hits [lmap m [dict get $r messages] {
                list [dict getdef $m unreadable {}] [dict get [dict get $m content] body]
            }]
        }}}
    sealed_answer $results true
    return $::_hits
}

test sealed-search-reads-no-row-out-of-its-turn \
    {a remote search finds a message the catch-up's peek left sealed, before the walk comes to it: the hit is the placeholder, read ahead of its turn, and the walk opens the row} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        sealed_peek {{s1 2024-01-01T00:00:00Z once}}
        set walk [sealed_iq]
        set out [list [sealed_search {{s1 2024-01-01T00:00:00Z once}}] $::_modes [lindex [sealed_row s1] 0]]
        sealed_answer {{s1 2024-01-01T00:00:00Z once}} true $walk
        lappend out [lrange [sealed_row s1] 0 1]
    } -result {{{sealed {}}} {peek peek} sealed {{} {opened text}}}

test sealed-search-files-no-later-message-as-read-in-turn \
    {a remote search during a catch-up finds a message not stored yet: it is stored sealed, and the walk opens it} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        sealed_peek {{s2 2024-01-02T00:00:00Z plain}}
        set walk [sealed_iq]
        set out [list [sealed_search {{s1 2024-01-01T00:00:00Z once}}]]
        sealed_answer {{s1 2024-01-01T00:00:00Z once} {s2 2024-01-02T00:00:00Z plain}} true $walk
        lappend out [lrange [sealed_row s1] 0 1]
    } -result {{{sealed {}}} {{} {opened text}}}

test sealed-search-opens-a-row-no-run-is-to-read \
    {with no catch-up under way a remote search that opens a sealed row puts its words on the row, and answers with it} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        sealed_peek {{s1 2024-01-01T00:00:00Z once}}
        sealed_stop_short
        set was [lindex [sealed_row s1] 0]
        set ::_events {}
        list $was [sealed_search {{s1 2024-01-01T00:00:00Z once}}] [lrange [sealed_row s1] 0 1] [lindex $::_events 0 0]
    } -result {sealed {{{} {opened text}}} {{} {opened text}} <Edited>}

test sealed-search-counts-what-cannot-be-read \
    {a hit of a remote search this device cannot read, no catch-up under way, joins its day's run as one of a page does, and is no hit} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        sealed_connect
        sealed_stop_short
        set hits [sealed_search {{s1 2024-01-01T00:00:00Z crypto}}]
        set run [$::_client message messagestore runOf alice@example.com [ParseTimestamp 2024-01-01T00:00:00Z]]
        list $hits [sealed_row s1] [expr {$run eq "" ? "" : [dict get $run run crypto]}]
    } -result {{} gone 1}

test sealed-search-that-opens-what-a-run-counted-tells-the-run-gone \
    {a message counted as unreadable, its sender not known then, is opened by a remote search: it is a hit, and the row that counted it alone is told as <Removed>} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        set at [ParseTimestamp 2024-01-01T00:00:00Z]
        $::_client message messagestore absorbUnreadable alice@example.com [dict create timestamp $at \
            chat_jid alice@example.com from_jid alice@example.com server_id s1 origin_id "" body ""] unknown_sender
        set ::_events {}
        list [sealed_search {{s1 2024-01-01T00:00:00Z plain}}] \
            [lsearch -all -inline -index 0 $::_events <Removed>]
    } -result [list {{{} {opened text}}} [list [list <Removed> 1704067200000000 {} {}]]]

test sealed-page-that-opens-what-a-run-counted-tells-the-run-gone \
    {a message counted as unreadable, its sender not known then, is opened by a page paged back: it is on the page, and the row that counted it alone is told as <Removed>} \
    {*}$sealed_common -body {
        set at [ParseTimestamp 2024-01-01T00:00:00Z]
        $::_client message messagestore absorbUnreadable alice@example.com [dict create timestamp $at \
            chat_jid alice@example.com from_jid alice@example.com server_id s1 origin_id "" body ""] unknown_sender
        $::_client message messagestore hole add alice@example.com older [ParseTimestamp 2024-01-01T01:00:00Z]
        set ::_events {}
        $::_client message history -chat alice@example.com -before [ParseTimestamp 2024-01-01T01:00:00Z] \
            -command {apply {{rows} { set ::_page [lmap m $rows { dict get $m content body }] }}}
        sealed_answer {{s1 2024-01-01T00:00:00Z plain}} true
        list $::_page [lsearch -all -inline -index 0 $::_events <Removed>]
    } -result [list {{opened text}} [list [list <Removed> 1704067200000000 {} {}]]]

test sealed-a-page-that-opens-a-row-spans-it \
    {a page paged back to brings the archive's copy of a sealed row and opens it: the page reaches to that row, so the hole a search left above it goes and the page is answered with it, no further one asked} \
    {*}$sealed_common -body {
        sealed_anchor
        sealed_searchable
        sealed_peek {{s2 2024-01-02T00:00:00Z plain}}
        set walk [sealed_iq]
        sealed_search {{s1 2024-01-01T00:00:00Z once}}
        tacky_mam_fail $walk remote-server-timeout cancel
        sealed_stop_short
        set ::_page none
        $::_client message history -chat alice@example.com -before [ParseTimestamp 2024-01-02T00:00:00Z] \
            -command {apply {{rows} { set ::_page [lmap m $rows { list [dict get $m server_id] [dict getdef $m unreadable {}] }] }}}
        sealed_answer {{s1 2024-01-01T00:00:00Z once}} false
        set ::_page
    } -result {{s1 {}}}

# ---- the tail -----------------------------------------------------------------

# Our own account's disco#info, asked since the connect, answered with
# $features.
proc sealed_features {features} {
    foreach iq [$::_client conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] in [list "" $::acc]} { set id [xsearch $iq -get @id] }
    }
    $::_client iq feed [j iq -type result -id $id -from $::acc {
        j query -ns http://jabber.org/protocol/disco#info { foreach f $features { j feature -var $f } }
    }]
}

foreach {way ask} {
    search {$::_client message search -chat alice@example.com -query opened -source remote -command list}
    goto   {$::_client message goto -chat alice@example.com -date [ParseTimestamp 2024-01-02T00:00:00Z] -source remote -command list}
    fetch  {$::_client message fetch -jid alice@example.com -id s9 -command list
            sealed_features {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}}
} {
    test sealed-the-tail-is-told-when-a-$way-brings-the-newest \
        "a remote $way whose answer holds the chat's newest message tells the chat's tail, as a page does" \
        {*}$sealed_common -body [string map [list @ASK@ $ask] {
            sealed_anchor
            sealed_searchable
            sealed_connect
            sealed_stop_short
            set ::_tails {}
            tacky listen message <Tail> {apply {{ev} { lappend ::_tails [dict get $ev -timestamp] }}}
            @ASK@
            sealed_answer {{s9 2024-01-02T00:00:00Z plain}} true
            expr {$::_tails eq [list [ParseTimestamp 2024-01-02T00:00:00Z]]}
        }] -result 1
}
