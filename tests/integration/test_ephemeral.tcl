# XEP-0466 Ephemeral Messages and XEP-0441 MAM Preferences against a real
# server. romeo's device A (the `tacky` account) and device B (a second
# libtacky client of romeo with a store of its own), and juliet. A sets a
# timer in the chat with juliet: juliet's client and B follow it (the
# negotiation, B through its carbon); a message sent under it reaches both
# with its timer, B and A count down from the send, juliet from her read,
# and each deletes it at the end. MAM preferences: romeo's archive answers
# them, takes default never and gives them back.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::eph_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ROMEO epha@example.local
    variable JULIET ephb@example.local
    variable B ""
    variable Seq 0

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username epha \
            -password ephapass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable B
        variable TIMEOUT
        server_tacky
        tacky account add -acc $ROMEO -password ephapass -domain $HOST -username epha
        tacky account add -acc $JULIET -password ephbpass -domain $HOST -username ephb
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        server_befriend $ROMEO $JULIET
        foreach acc [list $ROMEO $JULIET] peer [list $JULIET $ROMEO] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        set B [twin devb devb]
        $B omemo set_enabled -jid $JULIET -value 0
        settle 1500
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    # OMEMO on both ways between romeo and juliet, every device of the case
    # on the lists the others hold: each case's devices are new, and what is
    # sealed before a list has come is not sealed for the new device (seen
    # on MongooseIM, whose publish of a list takes five round trips).
    proc omemoBoth {} {
        variable ROMEO
        variable JULIET
        variable B
        set ro [tacky client $ROMEO]
        set ju [tacky client $JULIET]
        $ro omemo set_enabled -jid $JULIET -value 1
        $ju omemo set_enabled -jid $ROMEO -value 1
        # Asked for, not only waited for: Openfire sends our second device no
        # list its contact published before, and a client reads one it lacks
        # when it writes to the chat.
        $B omemo prepare_chat -jid $JULIET
        foreach {c peer jid} [list $ro $ju $JULIET $ju $ro $ROMEO $B $ju $JULIET $ju $B $ROMEO $ro $B $ROMEO $B $ro $ROMEO] {
            waitUntil {[$peer omemo device_id] ni {"" 0}
                && [$peer omemo device_id] in [$c omemo device_list -jid $jid]} 40000
        }
    }

    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    proc timer {c chat} { $c ephemeral get_timer -jid $chat }

    # A synchronous mam prefs / set_prefs of client $c: {ok R} or {error E}.
    proc prefs {c args} {
        variable TIMEOUT
        set v [namespace current]::_p[incr [namespace current]::Seq]
        set $v ""
        $c mam {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        set $v
    }

    set common {
        -setup { ::test::eph_int::setup }
        -cleanup { ::test::eph_int::cleanup }
    }

    test ephemeral-int-a-timer-reaches-the-peer-and-our-other-device \
        {A's set_timer is juliet's chat timer and B's, each with the notice, through the bodiless negotiation and its carbon} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            set a [tacky client $ROMEO]
            set ju [tacky client $JULIET]
            tacky ephemeral set_timer -acc $ROMEO -jid $JULIET -seconds 3600
            waitUntil {[timer $ju $ROMEO] == 3600 && [timer $B $JULIET] == 3600}
            set notices {}
            foreach {c chat} [list $ju $ROMEO $B $JULIET] {
                foreach m [dict get [$c message messagestore get latest $chat] messages] {
                    if {[dict get $m content type] eq "ephemeral_timer"} {
                        lappend notices [list [dict get $m content by] [dict get $m content own]]
                    }
                }
            }
            list [timer $a $JULIET] [timer $ju $ROMEO] [timer $B $JULIET] $notices
        } -result {3600 3600 3600 {{epha@example.local 0} {epha@example.local 1}}}

    test ephemeral-int-a-message-under-the-timer-carries-it-and-goes \
        {a message A sends under a 3 s timer reaches juliet and B with ttl 3 (juliet's chat timer is romeo's 3 s as named); A and B end it about 3 s after the send, juliet 3 s after her read (retracted with preserve_history on, deleted with it off: gone from view either way)} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            set a [tacky client $ROMEO]
            set ju [tacky client $JULIET]
            tacky ephemeral set_timer -acc $ROMEO -jid $JULIET -seconds 3
            # The delta audit of 2026-10-27, D3: a timer another party names
            # is the chat's as named, however short (XEP-0466 3.3), so juliet's
            # is romeo's 3 s; MIN_TIMER only counts her own rows down 60 s.
            waitUntil {[timer $ju $ROMEO] == 3 && [timer $B $JULIET] == 3}
            set body "vanishing [clock milliseconds]"
            tacky message send -acc $ROMEO -chat $JULIET -body $body
            waitUntil {[row $ju $ROMEO $body] ne "" && [row $B $JULIET $body] ne ""}
            set rj [row $ju $ROMEO $body]
            set rb [row $B $JULIET $body]
            set got [list [dict get $rj ttl] [dict exists $rj expires_at] \
                [dict get $rb ttl] [dict exists $rb expires_at]]
            # A and B: ended on their own, from the send (a retracted tombstone
            # shows no text, so row finds it no more).
            waitUntil {[row $a $JULIET $body] eq "" && [row $B $JULIET $body] eq ""} 8000
            # juliet: still there until she reads it, then gone.
            settle 3500
            lappend got [expr {[row $ju $ROMEO $body] ne ""}]
            tacky message mark_own_read -acc $JULIET -chat $ROMEO -id [row_id $JULIET $ROMEO [dict get $rj timestamp]]
            waitUntil {[row $ju $ROMEO $body] eq ""} 8000
            lappend got gone
        } -result {3 0 3 1 1 gone}

    test ephemeral-int-juliet-turning-it-off-reaches-both-of-romeos-devices \
        {juliet's timer 0 turns it off at A and at B} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            set a [tacky client $ROMEO]
            tacky ephemeral set_timer -acc $ROMEO -jid $JULIET -seconds 600
            waitUntil {[timer [tacky client $JULIET] $ROMEO] == 600 && [timer $B $JULIET] == 600}
            tacky ephemeral set_timer -acc $JULIET -jid $ROMEO -seconds 0
            waitUntil {[timer $a $JULIET] == 0 && [timer $B $JULIET] == 0}
            list [timer $a $JULIET] [timer $B $JULIET]
        } -result {0 0}

    # The final audit of 2026-10-27, H1: under OMEMO (the default) the
    # timer beside the ciphertext reaches the receiver's row too.
    test ephemeral-int-under-omemo-the-timer-reaches-the-receiver \
        {with OMEMO on both ways, a message A sends under a 600 s timer reaches juliet encrypted with ttl 600 and juliet's chat timer follows it} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set ju [tacky client $JULIET]
            omemoBoth
            tacky ephemeral set_timer -acc $ROMEO -jid $JULIET -seconds 600
            waitUntil {[timer $ju $ROMEO] == 600}
            set body "sealed and vanishing [clock milliseconds]"
            tacky message send -acc $ROMEO -chat $JULIET -body $body
            waitUntil {[row $ju $ROMEO $body] ne ""} [expr {3 * $TIMEOUT}]
            set rj [row $ju $ROMEO $body]
            list [dict get $rj encryption] [dict getdef $rj ttl 0] [timer $ju $ROMEO]
        } -result {omemo 600 600}

    # XEP-0466 section 5 under OMEMO 2: a message romeo's device writes to
    # juliet (session send, traced) under the timer never has it beside the
    # ciphertext, juliet taking it from the envelope; nor has the negotiation
    # (issue #17).
    variable Wire {}
    proc onSend {cmd op} {
        variable Wire
        variable JULIET
        set node [lindex $cmd 2]
        if {[dict get $node tag] ne "message"} return
        if {[catch {jid bare [dict get [dict get $node attrs] to]} to] || $to ne $JULIET} return
        lappend Wire $node
    }

    test ephemeral-int-under-omemo-2-the-timer-is-sealed \
        {with OMEMO on both ways, A's negotiation and a message under its 600 s timer go out sealed, with no <ephemeral/> beside the ciphertext; juliet and B take the timer, and the message reaches juliet with ttl 600} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            variable TIMEOUT
            variable Wire
            set ju [tacky client $JULIET]
            omemoBoth
            set Wire {}
            trace add execution ::tacky::xmpp::session::send enter ::test::eph_int::onSend
            try {
                tacky ephemeral set_timer -acc $ROMEO -jid $JULIET -seconds 600
                waitUntil {[timer $ju $ROMEO] == 600 && [timer $B $JULIET] == 600} [expr {3 * $TIMEOUT}]
                set body "sealed timer [clock milliseconds]"
                tacky message send -acc $ROMEO -chat $JULIET -body $body
                waitUntil {[row $ju $ROMEO $body] ne ""} [expr {3 * $TIMEOUT}]
            } finally {
                trace remove execution ::tacky::xmpp::session::send enter ::test::eph_int::onSend
            }
            set rj [row $ju $ROMEO $body]
            set sealed [lmap m $Wire {
                if {![llength [xsearch $m encrypted -ns urn:xmpp:omemo:2]]} continue
                set m
            }]
            set clear [lmap m $Wire {
                if {[llength [xsearch $m encrypted]] || ![llength [xsearch $m ephemeral]]} continue
                set m
            }]
            list [expr {[llength $sealed] >= 2}] \
                [lsort -unique [lmap m $sealed { llength [xsearch $m ephemeral] }]] \
                [llength $clear] \
                [dict get $rj encryption] [dict getdef $rj ttl 0] \
                [timer $ju $ROMEO] [timer $B $JULIET]
        } -result {1 0 0 omemo 600 600 600}

    # Not on Openfire: its archive answers <prefs xmlns='urn:xmpp:mam:2'/>,
    # get and set, with <feature-not-implemented/>: it keeps no XEP-0313
    # archiving preferences.
    test mamprefs-int-the-archive-takes-default-never-and-back \
        {romeo's archive answers its preferences, takes default never with a list, answers that when asked again, and goes back to always} \
        {*}$common -constraints {withServer notOpenfire} -body {
            variable ROMEO
            variable JULIET
            set a [tacky client $ROMEO]
            set first [prefs $a prefs]
            set set1 [prefs $a set_prefs -default never -always [list $JULIET]]
            set again [prefs $a prefs]
            set back [prefs $a set_prefs -default always]
            list [lindex $first 0] [lsearch -exact {always never roster} [dict get [lindex $first 1] default]] \
                [dict get [lindex $set1 1] default] [dict get [lindex $again 1] default] \
                [dict get [lindex $again 1] always] [dict get [lindex $back 1] default]
        } -result {ok 0 never never ephb@example.local always}
}
