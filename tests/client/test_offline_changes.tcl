# Corrections, reactions and retractions made while there is no connection:
# they are no message, so no row of the history keeps them for the next one.
# Each is shown here at once and leaves once, in order with the messages
# around it, over a restart of the app too; not twice when the server had it
# already, never in the clear in a chat encrypted by then, and not when the
# message was taken back or deleted meanwhile.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::oc {
    variable BOB bob@example.com
    variable JUL juliet@capulet.lit
    variable ROM romeo@montague.lit
}
if {[info commands omemo_client_probe] eq ""} {
    tacky::type omemo_client_probe {
        option -client -default ""
        method written {} { return [$options(-client) conn get_written] }
        method feed {stanza} { $options(-client) conn feed $stanza }
        method clear {} { $options(-client) conn clear }
    }
}
set oc_opts {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony}
set oc_env [tacky_env -mock conn -backend-client $oc_opts -extra-setup {
    # On a file, for a second client to open it.
    set ::oc::dir [file tempdir]
    ::oc::restart
    omemo_fake_server create srv
    omemo_client_probe create probe -client c
    set ::_client c
    set ::acc juliet@capulet.lit
    set ::oc::refused {}
    tacky listen message <EditRefused> {apply {{ev} { lappend ::oc::refused [dict get $ev -condition] }}}
} -extra-cleanup {
    probe destroy
    srv destroy
    ::c destroy
    uplevel #0 [list tacky_client c {*}$::oc_opts]
    file delete -force $::oc::dir
}]

proc ::oc::settle {} {
    for {set i 0} {$i < 20} {incr i} {
        update
        if {![srv answer probe $::oc::JUL]} return
    }
}
# The archive's answers to the run's end: $results to each query.
proc ::oc::catchup {{results {}}} {
    set ::_client c
    for {set n 0} {$n < 8} {incr n} {
        set iq [tacky_account_query]
        if {$iq eq "" || [tacky_mam_answered $iq]} return
        tacky_mam_answer $iq $results true ::c
        settle
    }
}
proc ::oc::up {{sm 1}} {
    c.conn configure -bound-jid $::oc::JUL/balcony
    c.conn set_sm $sm
    c.conn fire_ready 0
    settle
}
# No connection; what the client writes from here is in the session's queue.
proc ::oc::down {} {
    c.conn fire_interrupted "connection reset"
    update
    c.conn clear
}
# The same, and the device lists of the last session forgotten with it, as
# `account disconnect` leaves them: nothing can be sealed until the next.
proc ::oc::cold {} {
    c.conn fire_disconnect gone
    update
    c.conn clear
}
# The app ends and starts again on the same store, with no connection yet.
proc ::oc::restart {} {
    ::c destroy
    uplevel #0 [list tacky_client c {*}$::oc_opts -store-path $::oc::dir/s.db]
    catch {srv forget_answered}
    set ::_tackyMamAnswered {}
    update
    c.conn clear
}
# Plain chat with bob, one line of ours and one of his, both settled.
proc ::oc::plain {{sm 1}} {
    up $sm
    c omemo set_enabled -jid $::oc::BOB -value 0
    catchup
    c message send -chat $::oc::BOB -body mine
    c.conn feed [j message -type chat -from $::oc::BOB/r -id his1 { j body -body his }]
    update
    ack
    c.conn clear
}
proc ::oc::ack {} { {*}[c.conn cget -onacked] [c.conn get_written]; update }
proc ::oc::romeoKeys {} {
    set h [omemo_peer $::oc::ROM 11]
    foreach P {v2} {
        srv put $::oc::ROM [::xmpp::client::omemo::devicesNode $P] current [::xmpp::client::omemo::deviceListToNode $P 11]
        srv put $::oc::ROM [::xmpp::client::omemo::bundlesNode $P 11] 11 [::xmpp::client::omemo::bundleToNode [$h bundle $P]]
    }
}
# The same with romeo, under OMEMO 2.
proc ::oc::sealed {} {
    romeoKeys
    up
    c omemo set_enabled -jid $::oc::ROM -value 1
    catchup
    c message send -chat $::oc::ROM -body mine
    settle
    ack
    c.conn clear
}
proc ::oc::id {body {chat ""}} {
    if {$chat eq ""} { set chat [expr {[llength [c message messagestore rows $::oc::ROM]] ? $::oc::ROM : $::oc::BOB}] }
    foreach r [c message messagestore rows $chat] { if {[dict get $r body] eq $body} { return [dict get $r id] } }
    error "no row says $body"
}
# What went to CHAT: the body (- under a seal), then what it is.
proc ::oc::sent {{chat ""}} {
    if {$chat eq ""} { set chat $::oc::BOB }
    set out {}
    foreach s [c.conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $chat} continue
        set sealed [llength [xsearch $s encrypted]]
        set what [if {$sealed} {string cat -} else {xsearch $s body -get body}]
        foreach k {replace retract reactions} { if {[llength [xsearch $s $k]]} { append what <$k> } }
        lappend out $what
    }
    return $out
}
proc ::oc::wire {chat} {
    lmap s [c.conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $chat} continue
        set s
    }
}
proc ::oc::ids {chat} { lmap s [wire $chat] { xsearch $s -get @id } }
proc ::oc::bodies {chat} { lmap r [c message messagestore rows $chat] { dict get $r body } }
# The archive's copy of STANZA, one of ours.
proc ::oc::archived {stanza n} {
    dict set stanza attrs from $::oc::JUL/balcony
    j result -ns urn:xmpp:mam:2 -id arc-$n {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j #as-is $stanza
        }
    }
}
# The same, stamped $off seconds from now.
proc ::oc::archivedAt {stanza n off} {
    set r [archived $stanza $n]
    set at [clock format [expr {[clock seconds] + $off}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    j result -ns urn:xmpp:mam:2 -id arc-$n {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $at
            j #as-is [lindex [xsearch $r forwarded message] 0]
        }
    }
}
# Our set on his message, and the sets that went to $chat.
proc ::oc::mySet {chat} { c message messagestore ownReactions $chat his1 $::oc::JUL }
proc ::oc::setsSent {chat} {
    set out {}
    foreach s [wire $chat] {
        foreach r [xsearch $s reactions] { lappend out [xsearch $r reaction -gather body] }
    }
    return $out
}
# Our thumb up acknowledged on line, then, off line, the one of $then put in
# its place (none given: taken back): the thumb's stanza.
proc ::oc::reactedThenOff {{then ""}} {
    c message react -chat $::oc::BOB -id [id his] -emoji "\U1F44D"
    update
    set st [lindex [wire $::oc::BOB] end]
    ack
    down
    c message react -chat $::oc::BOB -id [id his] -emoji "\U1F44D"
    if {$then ne ""} { c message react -chat $::oc::BOB -id [id his] -emoji $then }
    return $st
}
proc ::oc::changes {chat} {
    c message edit -chat $chat -id [id mine] -body "mine, corrected"
    c message react -chat $chat -id [id his] -emoji "\U1F44D"
    c message send -chat $chat -body after
    c message retract -chat $chat -id [id "mine, corrected"]
}
proc ::oc::kept {} {
    set n 0
    foreach m {message_ops message_room_ops reactions_held} {
        incr n [expr {[llength [[c store] module_prefix [c account_id] $m ""]] / 2}]
    }
    return $n
}

# -- under OMEMO, in one process -------------------------------------------

test offline-changes-a-sealed-correction-waits \
    {a correction in an OMEMO chat made off line is no error: the row shows it at once, and it leaves once, sealed, when the keys are here, before the line written after it} \
    {*}$oc_env -body {
        ::oc::sealed
        ::oc::cold
        set err [catch {c message edit -chat $::oc::ROM -id [::oc::id mine] -body corrected}]
        c message send -chat $::oc::ROM -body after
        update
        set off [list $err [::oc::bodies $::oc::ROM] [::oc::sent $::oc::ROM]]
        ::oc::up
        ::oc::catchup
        ::oc::settle
        set ids [::oc::ids $::oc::ROM]
        set after [dict get [lindex [c message messagestore rows $::oc::ROM] end] own_id]
        c message OnOmemoSessionReady -jid $::oc::ROM
        ::oc::ack
        ::oc::settle
        list $off [::oc::sent $::oc::ROM] [expr {[lindex $ids end] eq $after}] [::oc::kept] $::oc::refused \
            [dict get [lindex [c message messagestore rows $::oc::ROM] 0] encryption]
    } -result {{0 {corrected after} {}} {- -} 1 0 {} omemo}

test offline-changes-a-sealed-correction-nobody-can-read-is-put-back \
    {one that waited and can never be sealed: the row says what it said before, told as <EditRefused>, and what waited behind it is not held up} \
    {*}$oc_env -body {
        ::oc::sealed
        ::oc::cold
        c message edit -chat $::oc::ROM -id [::oc::id mine] -body one
        c message edit -chat $::oc::ROM -id [::oc::id one] -body two
        # Romeo's devices are gone.
        srv put $::oc::ROM [::xmpp::client::omemo::devicesNode v2] current [::xmpp::client::omemo::deviceListToNode v2 {}]
        ::oc::up
        ::oc::catchup
        ::oc::settle
        list [::oc::bodies $::oc::ROM] $::oc::refused [::oc::sent $::oc::ROM] [::oc::kept]
    } -result {mine encrypt {} 0}

test offline-changes-encryption-switched-off-puts-the-correction-back \
    {a correction waiting for keys in a chat the user then switches to the clear is not sent in the clear: put back, as a line parked so fails} \
    {*}$oc_env -body {
        ::oc::sealed
        ::oc::cold
        c message edit -chat $::oc::ROM -id [::oc::id mine] -body secret
        c omemo set_enabled -jid $::oc::ROM -value 0
        update
        ::oc::up
        ::oc::catchup
        list [::oc::bodies $::oc::ROM] $::oc::refused [::oc::sent $::oc::ROM]
    } -result {mine encrypt {}}

test offline-changes-a-line-that-never-left \
    {a line still waiting for keys, corrected: it leaves as it reads now, with no correction; one taken back never leaves} \
    {*}$oc_env -body {
        ::oc::sealed
        ::oc::cold
        foreach b {first second} { c message send -chat $::oc::ROM -body $b }
        c message edit -chat $::oc::ROM -id [::oc::id first] -body better
        c message retract -chat $::oc::ROM -id [::oc::id second]
        update
        ::oc::up
        ::oc::catchup
        ::oc::settle
        list [::oc::sent $::oc::ROM] [lindex [::oc::bodies $::oc::ROM] 1] [::oc::kept]
    } -result {- better 0}

test offline-changes-a-sealed-retraction-waits-for-the-connection \
    {a retraction in an OMEMO chat made off line waits for the connection however long, and goes sealed: the time it has for its keys runs only while there is one} \
    {*}$oc_env -body {
        ::oc::sealed
        ::oc::cold
        tacky::clock freeze
        c message retract -chat $::oc::ROM -id [::oc::id mine]
        tacky::clock advance 600000
        update
        set off [::oc::sent $::oc::ROM]
        tacky::clock thaw
        ::oc::up
        ::oc::catchup
        ::oc::settle
        list $off [::oc::sent $::oc::ROM]
    } -result {{} -<retract>}

# -- over a restart ---------------------------------------------------------

test offline-changes-kept-over-a-restart \
    {a correction, a reaction and a retraction made off line leave after the app was started again, each once, in the order they were made with the line between them, and nothing is kept once the server has them} \
    {*}$oc_env -body {
        ::oc::plain
        ::oc::down
        ::oc::changes $::oc::BOB
        # Taken back: its correction does not go any more.
        ::oc::restart
        ::oc::up
        set before [::oc::sent]
        ::oc::catchup
        set sent [::oc::sent]
        ::oc::ack
        set kept [::oc::kept]
        ::oc::down
        ::oc::restart
        ::oc::up
        ::oc::catchup
        list $before $sent $kept [::oc::sent]
    } -result {{} {<reactions> after {This message was retracted.<retract>}} 0 {}}

test offline-changes-a-correction-kept-over-a-restart \
    {two corrections of one message: the newest leaves, once, naming the message, before the line written after it} \
    {*}$oc_env -body {
        ::oc::plain
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body one
        c message edit -chat $::oc::BOB -id [::oc::id one] -body two
        c message send -chat $::oc::BOB -body after
        ::oc::restart
        ::oc::up
        ::oc::catchup
        set own [dict get [lindex [c message messagestore rows $::oc::BOB] 0] own_id]
        list [::oc::sent] [expr {[xsearch [lindex [::oc::wire $::oc::BOB] 0] replace -get @id] eq $own}] \
            [::oc::bodies $::oc::BOB]
    } -result {{two<replace> after} 1 {two his after}}

test offline-changes-under-omemo-kept-over-a-restart \
    {the same under OMEMO: sealed once the keys are here, nothing in the clear, in order} \
    {*}$oc_env -body {
        ::oc::sealed
        c message send -chat $::oc::ROM -body other
        ::oc::settle
        ::oc::ack
        ::oc::down
        c message edit -chat $::oc::ROM -id [::oc::id mine] -body corrected
        c message react -chat $::oc::ROM -id [::oc::id other] -emoji "\U1F44D"
        c message send -chat $::oc::ROM -body after
        set after [dict get [lindex [c message messagestore rows $::oc::ROM] end] own_id]
        c message retract -chat $::oc::ROM -id [::oc::id other]
        ::oc::restart
        ::oc::up
        ::oc::catchup
        ::oc::settle
        list [::oc::sent $::oc::ROM] [lsearch [::oc::ids $::oc::ROM] $after] [lindex [::oc::bodies $::oc::ROM] 0]
    } -result {{- - -<retract>} 1 corrected}

test offline-changes-the-server-had-already \
    {changes whose ack was lost with the app are not sent again when the archive shows them, and are sent under the same ids when it does not} \
    {*}$oc_env -body {
        set out {}
        ::oc::plain
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected
        c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
        update
        set went [::oc::wire $::oc::BOB]
        set ids [::oc::ids $::oc::BOB]
        ::oc::restart
        ::oc::up
        ::oc::catchup [lmap s [lrange $went 0 0] { ::oc::archived $s 1 }]
        lappend out [llength $ids] [expr {[::oc::ids $::oc::BOB] eq [lrange $ids 1 1]}] [::oc::sent]
        # Acknowledged now.
        ::oc::ack
        lappend out [::oc::kept]
    } -result {2 1 <reactions> 0}

test offline-changes-a-resumed-stream-writes-nothing-twice \
    {changes in the session's queue are the session's: a resumed stream and a fresh one of the same process do not write them again} \
    {*}$oc_env -body {
        ::oc::plain
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected
        c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
        update
        c.conn fire_ready 1
        ::oc::catchup
        set resumed [::oc::sent]
        c.conn fire_interrupted "connection reset"
        ::oc::up
        ::oc::catchup
        list $resumed [::oc::sent] [::oc::kept]
    } -result {{corrected<replace> <reactions>} {corrected<replace> <reactions>} 2}

test offline-changes-without-stream-management \
    {on a stream without XEP-0198 a change is gone as it is written: nothing is kept, nothing goes again} \
    {*}$oc_env -body {
        ::oc::plain 0
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected
        c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
        update
        list [::oc::sent] [::oc::kept]
    } -result {{corrected<replace> <reactions>} 0}

test offline-changes-encrypted-by-then \
    {made off line in a chat in the clear that is encrypted when they can leave: sealed, in the same process (taken out of the session's queue) and over a restart} \
    {*}$oc_env -body {
        ::oc::romeoKeys
        ::oc::up
        c omemo set_enabled -jid $::oc::ROM -value 0
        ::oc::catchup
        foreach b {mine other} { c message send -chat $::oc::ROM -body $b }
        update
        ::oc::ack
        set out {}
        ::oc::down
        c message edit -chat $::oc::ROM -id [::oc::id mine] -body one
        c message retract -chat $::oc::ROM -id [::oc::id other]
        set queued [::oc::ids $::oc::ROM]
        c omemo set_enabled -jid $::oc::ROM -value 1
        update
        lappend out [expr {[lsort [lmap w [c.conn get_withdrawn] { lindex $w 0 }]] eq [lsort $queued]}]
        ::oc::restart
        ::oc::up
        ::oc::catchup
        ::oc::settle
        lappend out [::oc::sent $::oc::ROM]
    } -result {1 {- -<retract>}}

foreach shown {1 0} {
    # (Sorted: the archive's stamp is of whole seconds, ours is not.)
    test offline-changes-written-to-a-stream-that-died-then-encrypted-$shown \
        "a line and a correction written in the clear to a stream that died before the server's ack, the chat put under OMEMO since: neither goes again before the archive was read, and then only what it does not show (it shows the line: $shown), sealed, under the same id" \
        {*}$oc_env -body [string map [list @SHOWN@ $shown] {
            ::oc::romeoKeys
            ::oc::up
            c omemo set_enabled -jid $::oc::ROM -value 0
            ::oc::catchup
            c message send -chat $::oc::ROM -body mine
            update
            ::oc::ack
            c.conn clear
            c message send -chat $::oc::ROM -body line
            c message edit -chat $::oc::ROM -id [::oc::id mine] -body corrected
            update
            set went [::oc::wire $::oc::ROM]
            set ids [::oc::ids $::oc::ROM]
            c.conn went $ids
            ::oc::down
            c omemo set_enabled -jid $::oc::ROM -value 1
            ::oc::settle
            set out [list [::oc::sent $::oc::ROM]]
            ::oc::up
            lappend out [::oc::sent $::oc::ROM]
            ::oc::catchup [if {@SHOWN@} { list [::oc::archived [lindex $went 0] 1] }]
            ::oc::settle
            lappend out [::oc::sent $::oc::ROM] [expr {[::oc::ids $::oc::ROM] eq [lrange $ids @SHOWN@ end]}] \
                [lsort [lmap r [c message messagestore rows $::oc::ROM] { list [dict get $r body] [dict get $r encryption] }]]
        }] -result [if {$shown} {list {} {} - 1 {{corrected omemo} {line {}}}} else {list {} {} {- -} 1 {{corrected omemo} {line omemo}}}]
}

foreach {went back} {1 {first 👍} 0 {mine {}}} {
    test offline-changes-refused-past-one-that-may-have-left-$went \
        "a correction and a reaction, then, off line, newer ones, which are refused: the row goes back to the earlier ones where those were written to the stream that died ($went), else past both" \
        {*}$oc_env -body [string map [list @WENT@ $went] {
            ::oc::plain
            if {!@WENT@} { ::oc::down }
            c message edit -chat $::oc::BOB -id [::oc::id mine] -body first
            c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
            update
            if {@WENT@} {
                c.conn went [::oc::ids $::oc::BOB]
                ::oc::down
            }
            c.conn clear
            c message edit -chat $::oc::BOB -id [::oc::id first] -body second
            c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F389"
            update
            foreach id [::oc::ids $::oc::BOB] {
                c.conn feed [j message -type error -from $::oc::BOB -id $id {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            update
            list [lindex [::oc::bodies $::oc::BOB] 0] [::oc::mySet $::oc::BOB]
        }] -result $back
}

test offline-changes-of-a-message-taken-back-or-deleted \
    {a correction and a reaction of a message the user then deletes here do not leave; a retraction does, its row deleted or not} \
    {*}$oc_env -body {
        ::oc::plain
        c message send -chat $::oc::BOB -body second
        update
        ::oc::ack
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected
        c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
        set second [::oc::id second]
        c message retract -chat $::oc::BOB -id $second
        set queued [lrange [::oc::ids $::oc::BOB] 0 1]
        c message delete -chat $::oc::BOB -ids [list [::oc::id corrected] [::oc::id his] $second]
        update
        set out [list [expr {[lsort [lmap w [c.conn get_withdrawn] { lindex $w 0 }]] eq [lsort $queued]}]]
        ::oc::restart
        ::oc::up
        ::oc::catchup
        lappend out [::oc::sent]
    } -result {1 {{This message was retracted.<retract>}}}

test offline-changes-overtaken-by-another-device \
    {a correction another device of ours made of the message meanwhile stands: the waiting older one is dropped} \
    {*}$oc_env -body {
        ::oc::plain
        set own [dict get [lindex [c message messagestore rows $::oc::BOB] 0] own_id]
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body old
        ::oc::restart
        ::oc::up
        set newer [::oc::archived [j message -type chat -to $::oc::BOB -id other-dev {
            j body -body newer
            j replace -ns urn:xmpp:message-correct:0 -id $own
        }] 9]
        set stamp [clock format [expr {[clock seconds] + 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        ::oc::catchup [list [j result -ns urn:xmpp:mam:2 -id arc-9 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $stamp
                j #as-is [lindex [xsearch $newer forwarded message] 0]
            }
        }]]
        list [::oc::sent] [lindex [::oc::bodies $::oc::BOB] 0] [::oc::kept]
    } -result {{} newer 0}

test offline-changes-refused-after-a-restart \
    {a correction sent after the restart and refused by the peer's server: the row as it was before it, told as <EditRefused>} \
    {*}$oc_env -body {
        ::oc::plain
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected
        ::oc::restart
        ::oc::up
        ::oc::catchup
        set id [lindex [::oc::ids $::oc::BOB] 0]
        c.conn feed [j message -type error -from $::oc::BOB -id $id {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list [lindex [::oc::bodies $::oc::BOB] 0] $::oc::refused [::oc::kept]
    } -result {mine service-unavailable 0}

foreach {name what restart sm keep} {
    live "after the server's ack" 0 1 1
    no-sm "on a stream without XEP-0198" 0 0 1
    resumed "after a drop and a resume" 2 1 1
    offline "having waited for a connection over a restart of the app" 1 1 1
    kept-nothing "preserve_history off" 0 1 0
} {
    test offline-changes-a-retraction-refused-$name \
        "a retraction refused by the peer's server, $what: the row as it was, told as <EditRefused>; the error twice, one from another, and our archive's copy of it change nothing; a new one stands" \
        {*}$oc_env -body [string map [list @R@ $restart @SM@ $sm @KEEP@ $keep] {
            if {!@KEEP@} { tacky setting set -key preserve_history -value 0 }
            ::oc::plain @SM@
            if {@R@ == 1} { ::oc::down }
            c message retract -chat $::oc::BOB -id [::oc::id mine]
            if {@R@ == 1} { ::oc::restart; ::oc::up; ::oc::catchup }
            set st [lindex [::oc::wire $::oc::BOB] end]
            if {@SM@} { ::oc::ack }
            if {@R@ == 2} { c.conn fire_interrupted reset; update; c.conn fire_ready 1; update }
            set out [list [lindex [::oc::bodies $::oc::BOB] 0]]
            set id [xsearch $st -get @id]
            foreach from {mallory@example.com bob@example.com bob@example.com} {
                c.conn feed [j message -type error -from $from -id $id {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
                update
                lappend out [lindex [::oc::bodies $::oc::BOB] 0] [llength $::oc::refused]
            }
            # The next session reads our archive, which has the retraction.
            ::oc::restart
            ::oc::up
            ::oc::catchup [list [::oc::archived $st 7]]
            lappend out [lindex [::oc::bodies $::oc::BOB] 0]
            c message retract -chat $::oc::BOB -id [::oc::id mine]
            update
            lappend out [lindex [::oc::bodies $::oc::BOB] 0] [::oc::kept]
        }] -cleanup "catch {tacky setting set -key preserve_history -value 1}; [dict get $oc_env -cleanup]" \
        -result {{} {} 0 mine 1 mine 1 mine {} 1}
}

# -- what the archive brings back meanwhile ---------------------------------

foreach {name what then off restart} {
    taken-back "taken back" "" 0 1
    changed "changed to another" "\U1F389" 0 1
    stamped-ahead "taken back, the server's clock some seconds ahead (known by its id)" "" 4 1
    no-restart "taken back, with no restart" "" 0 0
} {
    test offline-changes-a-reaction-$name-stands-against-its-archived-copy \
        "our reaction off line $what: the archive's copy of the earlier one, past the chat's mark, does not put it back, and the change goes" \
        {*}$oc_env -body [string map [list @THEN@ [list $then] @OFF@ $off @RESTART@ $restart] {
            ::oc::plain
            set st [::oc::reactedThenOff @THEN@]
            if {@RESTART@} { ::oc::restart }
            ::oc::up
            set copy [::oc::archivedAt $st 1 @OFF@]
            set at [clock scan [xsearch $copy forwarded delay -get @stamp] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            ::oc::catchup [list $copy]
            set out [list [::oc::setsSent $::oc::BOB] [::oc::mySet $::oc::BOB]]
            ::oc::ack
            # Nor when the archive is read again.
            c message ApplyPatchVerdict $::oc::BOB [c message ReadPatch $::oc::BOB \
                [dict replace $st attrs [dict replace [dict get $st attrs] from $::oc::JUL/balcony]] \
                [expr {$at * 1000000}] {} server]
            lappend out [::oc::mySet $::oc::BOB] [::oc::kept]
        }] -result [list [list $then] $then $then 0]
}

test offline-changes-a-reaction-of-another-device \
    {one another device of ours made after ours off line stands, one it made before does not} \
    {*}$oc_env -body {
        ::oc::plain
        set out {}
        foreach off {60 -30} {
            ::oc::reactedThenOff
            ::oc::restart
            ::oc::up
            ::oc::catchup [list [::oc::archivedAt [j message -type chat -to $::oc::BOB -id other$off {
                j reactions -ns urn:xmpp:reactions:0 -id his1 { j reaction -body "\U1F389" }
            }] $off $off]]
            lappend out [::oc::setsSent $::oc::BOB] [::oc::mySet $::oc::BOB] [::oc::kept]
            ::oc::ack
            foreach e [::oc::mySet $::oc::BOB] { c message react -chat $::oc::BOB -id [::oc::id his] -emoji $e }
            ::oc::ack
            c.conn clear
        }
        set out
    } -result [list {} "\U1F389" 0 {{}} {} 1]

test offline-changes-a-correction-another-device-made-before \
    {a correction another device of ours made before ours off line, and our own earlier one, do not take its place: ours goes and is shown} \
    {*}$oc_env -body {
        ::oc::plain
        set own [dict get [lindex [c message messagestore rows $::oc::BOB] 0] own_id]
        c message edit -chat $::oc::BOB -id [::oc::id mine] -body first
        update
        set st [lindex [::oc::wire $::oc::BOB] end]
        ::oc::ack
        ::oc::down
        c message edit -chat $::oc::BOB -id [::oc::id first] -body ours
        ::oc::restart
        ::oc::up
        ::oc::catchup [list [::oc::archivedAt $st 1 0] [::oc::archivedAt [j message -type chat -to $::oc::BOB -id other-dev {
            j body -body theirs
            j replace -ns urn:xmpp:message-correct:0 -id $own
        }] 2 -10]]
        list [::oc::sent] [lindex [::oc::bodies $::oc::BOB] 0]
    } -result {ours<replace> ours}

# -- behind a line that cannot leave ----------------------------------------

test offline-changes-a-retraction-passes-a-line-with-no-keys \
    {behind a line whose keys do not come a retraction made on line leaves after the time it has for its own, whatever waits between; the line stays} \
    {*}$oc_env -body {
        ::oc::sealed
        c message send -chat $::oc::ROM -body other
        ::oc::settle
        ::oc::ack
        ::oc::cold
        # No answer to what is asked of the peer's devices.
        c.conn configure -bound-jid $::oc::JUL/balcony
        c.conn set_sm 1
        c.conn fire_ready 0
        update
        for {set n 0} {$n < 8 && [set iq [tacky_account_query]] ne "" && ![tacky_mam_answered $iq]} {incr n} {
            tacky_mam_answer $iq {} true ::c
            update
        }
        c.conn clear
        tacky::clock freeze
        c message send -chat $::oc::ROM -body parked
        c message edit -chat $::oc::ROM -id [::oc::id other] -body corrected
        c message retract -chat $::oc::ROM -id [::oc::id mine]
        update
        set out [list [::oc::sent $::oc::ROM]]
        tacky::clock advance 31000
        update
        lappend out [::oc::sent $::oc::ROM]
        tacky::clock thaw
        lappend out [dict get [lindex [c message messagestore pendingSends "" $::oc::ROM] 0] body]
    } -result {{} <retract> parked}

# -- one that can never leave ------------------------------------------------

foreach {name keep restart words} {
    kept 1 1 {mine 0}
    not-kept 0 0 {mine 0}
    not-kept-restarted 0 1 {{} 1}
} {
    test offline-changes-a-retraction-that-never-left-is-undone-$name \
        "a retraction nobody can read, with retract_hint off (preserve_history $keep, app started again: $restart): the message is as it was, and it is told; with no words kept a new process can but tell" \
        {*}$oc_env -body [string map [list @KEEP@ $keep @RESTART@ $restart] {
            mock_rename ::tacky_messagestore preserving preserving.real
            mock_proc ::tacky_messagestore preserving {} { return @KEEP@ }
            try {
                ::oc::sealed
                c setting set -key retract_hint -value 0
                ::oc::cold
                set ::oc::told {}
                tacky listen message <EditRefused> {apply {{ev} {
                    lappend ::oc::told [dict get $ev -change] [dict get $ev -condition]
                }}}
                set id [::oc::id mine]
                c message retract -chat $::oc::ROM -id $id
                set off [dict get [lindex [c message messagestore rows $::oc::ROM] 0] retracted]
                # Romeo's devices are gone.
                srv put $::oc::ROM [::xmpp::client::omemo::devicesNode v2] current [::xmpp::client::omemo::deviceListToNode v2 {}]
                if {@RESTART@} { ::oc::restart }
                ::oc::up
                ::oc::catchup
                ::oc::settle
                set row [lindex [c message messagestore rows $::oc::ROM] 0]
                list $off [list [dict get $row body] [dict get $row retracted]] $::oc::told [::oc::sent $::oc::ROM] [::oc::kept] \
                    [llength [c message revisions -chat $::oc::ROM -id $id]]
            } finally {
                mock_rename ::tacky_messagestore preserving {}
                mock_rename ::tacky_messagestore preserving.real preserving
            }
        }] -result [list 1 $words {retract encrypt} {} 0 0]
}

test offline-changes-a-rooms-stanza-of-the-old-session-is-kept \
    {what the old session held for a room we are out of and no row or change knows (muc ReplayPm): a marker is kept as it was written, a retraction in the clear as the change it says, both over a restart} \
    {*}$oc_env -body {
        ::oc::plain
        set room room@conference.capulet.lit
        c message HoldRoomOp $room mark1 [j message -to $room -type groupchat -id mark1 {
            j displayed -ns urn:xmpp:chat-markers:0 -id m7 }]
        c message HoldRoomOp $room ret1 [j message -to $room -type groupchat -id ret1 {
            j retract -ns urn:xmpp:message-retract:1 -id m8 }]
        set kept {{} { lmap {k v} [[c store] module_prefix [c account_id] message_ops ""] {
            set v [encoding convertfrom utf-8 $v]
            list [lindex $k 0] [dict get $v kind] [dict get $v target] [dict exists $v stanza] [dict get $v chat]
        } }}
        set out [list [lsort [apply $kept]]]
        lappend out [lmap w [c message ChangesWaiting $room?join] { lrange $w 1 2 }]
        ::oc::restart
        lappend out [expr {[lsort [apply $kept]] eq [lindex $out 0]}] \
            [lmap w [c message ChangesWaiting $room?join] { lrange $w 1 2 }]
    } -result {{{mark1 stanza {} 1 room@conference.capulet.lit?join} {ret1 retract m8 0 room@conference.capulet.lit?join}} {{stanza mark1} {retract ret1}} 1 {{stanza mark1} {retract ret1}}}

# -- a refusal names one thing ------------------------------------------------
# An error with an id of ours is asked of each thing it may name in turn
# (message.tcl OnMessage): a change of ours first, the line last. What each
# claims no other does.

proc ::oc::refuse {from id} {
    c.conn feed [j message -type error -from $from -id $id {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}
proc ::oc::statuses {chat} { lmap r [c message messagestore rows $chat] { dict get $r server_status } }

foreach {kind how} {
    edit { c message edit -chat $::oc::BOB -id [::oc::id mine] -body corrected }
    retract { c message retract -chat $::oc::BOB -id [::oc::id mine] }
    reaction { c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D" }
} {
    test offline-changes-a-refusal-of-a-$kind-fails-no-line \
        "a refusal naming our $kind, acknowledged by our server: the change is put back and told once as <EditRefused>; no line of the chat fails for it, though the id names the line too once it changed it; one from another address, and the same again, change nothing" \
        {*}$oc_env -body [string map [list @HOW@ $how] {
            ::oc::plain
            set ::oc::failed {}
            tacky listen message <Status> {apply {{ev} {
                if {[dict getdef $ev -server_status ""] eq "failed"} { lappend ::oc::failed [dict get $ev -fail_reason] }
            }}}
            @HOW@
            update
            set id [lindex [::oc::ids $::oc::BOB] end]
            ::oc::ack
            ::oc::refuse mallory@example.com $id
            set out [list [llength $::oc::refused]]
            ::oc::refuse $::oc::BOB $id
            ::oc::refuse $::oc::BOB $id
            lappend out $::oc::refused [::oc::bodies $::oc::BOB] [::oc::statuses $::oc::BOB] $::oc::failed \
                [::oc::mySet $::oc::BOB] [::oc::kept]
        }] -result {0 service-unavailable {mine his} {{} {}} {} {} 0}
}

test offline-changes-a-refusal-of-the-line-undoes-no-change \
    {a refusal naming a line of ours that we corrected and reacted beside: the line fails with the server's condition, and neither the correction nor the reaction is put back or told as refused} \
    {*}$oc_env -body {
        ::oc::plain
        c message send -chat $::oc::BOB -body second
        update
        set line [lindex [::oc::ids $::oc::BOB] end]
        c message edit -chat $::oc::BOB -id [::oc::id second] -body "second, corrected"
        c message react -chat $::oc::BOB -id [::oc::id his] -emoji "\U1F44D"
        update
        ::oc::ack
        ::oc::refuse $::oc::BOB $line
        list $::oc::refused [::oc::bodies $::oc::BOB] [::oc::statuses $::oc::BOB] [::oc::mySet $::oc::BOB] \
            [dict get [lindex [c message messagestore rows $::oc::BOB] end] fail_reason]
    } -result [list {} {mine his {second, corrected}} {{} {} failed} "\U1F44D" service-unavailable]

cleanupTests
