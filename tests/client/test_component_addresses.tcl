# The several addresses of a component (component.tcl -host a list, session.tcl
# -addresses and NextAddress), against two fakepeers on two loopback ports:
# the list read, the next address tried at once and the backoff only after
# the round, the failover of a ready stream, the refusals that do not move
# on, -reconnect 0, close in the middle of a round, and the status's address.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

set ::D comp.example.test
set ::SECRET s3cret

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

# The next event of TYPE after the cursor, or "" after TIMEOUT ms.
proc next {type {timeout 3000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            if {[dict get [lindex $::events $i] type] eq $type} {
                set ::cursor [expr {$i + 1}]
                return [lindex $::events $i]
            }
        }
        if {[clock milliseconds] >= $end} { return "" }
        set tid [after 20 {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}

proc settle {{ms 100}} {
    after $ms {set ::settled 1}
    vwait ::settled
}

# A loopback port nothing listens on.
proc deadport {} {
    set s [socket -server {apply {args {}}} -myaddr 127.0.0.1 0]
    set p [lindex [fconfigure $s -sockname] 2]
    close $s
    return $p
}

# Two peers, one and two, and a component whose addresses are HOSTS (a
# script: $p1 and $p2 their ports).
proc mk {hosts args} {
    set ::events {}
    set ::cursor 0
    fakepeer create ::one -domain $::D -component-secret $::SECRET
    fakepeer create ::two -domain $::D -component-secret $::SECRET
    set p1 [one port]
    set p2 [two port]
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host [subst $hosts] \
        -command onEvent -backoff {150} {*}$args]
}

proc address {} {
    set a [dict get [tacky::xmpp::component status $::H] address]
    foreach p {one two} { if {[dict get $a port] == [$p port]} { return $p } }
    return other
}
proc dials {p} { llength [lsearch -all -index 0 [$p events] connected] }
# {fatal retry_in_ms} of every error event so far.
proc errors {} {
    set out {}
    foreach ev $::events {
        if {[dict get $ev type] eq "error"} { lappend out [dict get $ev fatal] [dict get $ev retry_in_ms] }
    }
    return $out
}

proc cleanup {} {
    catch {tacky::xmpp::component destroy $::H}
    catch {one destroy}
    catch {two destroy}
}
set common {-cleanup cleanup}

test component-addresses-are-read-from-the-host-list {HOST, HOST:PORT and [V6]:PORT, -port for the rest; an IPv6 literal without brackets is all host, as a single host always was; an empty address and a bad port are refused} -body {
    set out {}
    foreach h {a {a b:1} {[::1]:7 [::2]} ::1 {a {}} a: a:x a:0} {
        lappend out [catch {
            set H [tacky::xmpp::component new -domain c.x -secret s -host $h -port 5 -command c]
            set cfg [::tacky::xmpp::session::Get [::tacky::xmpp::component::Get $H session] config]
            tacky::xmpp::component destroy $H
            lmap e [dict getdef $cfg endpoints [list [dict get $cfg endpoint]]] {
                list [dict get $e host] [dict get $e port]
            }
        } e] $e
    }
    set out
} -result {0 {{a 5}} 0 {{a 5} {b 1}} 0 {{::1 7} {::2 5}} 0 {{::1 5}} 1 {-host: an address is empty} 1 {-host: "a:" has no usable port} 1 {-host: "a:x" has no usable port} 1 {-port out of range}}

test component-addresses-the-next-is-tried-at-once {an address nothing listens on is followed by the next with no wait, and the status names the one in use} {*}$common -body {
    mk {127.0.0.1:[deadport] 127.0.0.1:$p2} -backoff {60000}
    tacky::xmpp::component connect $::H
    list [expr {[next ready] ne ""}] [errors] [address] [dict get [tacky::xmpp::component status $::H] attempt]
} -result {1 {0 0} two 0}

test component-addresses-the-backoff-is-over-the-list {two addresses down: one wait per round, the attempts counted by the round} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2}
    one configure -refuse-dials 2
    two configure -refuse-dials 2
    tacky::xmpp::component connect $::H
    next error; next error; next error
    # After three of the four failed dials: the first round's end, or, on a
    # slow machine, already the second's.
    set attempt [dict get [tacky::xmpp::component status $::H] attempt]
    list [expr {[next ready] ne ""}] [errors] [expr {$attempt in {1 2}}] [address]
} -result {1 {0 0 0 150 0 0 0 150} 1 one}

test component-addresses-a-lost-stream-goes-to-the-other-node {a ready stream that ends waits as ever, then dials the next address; when that one goes, back to the first} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2}
    tacky::xmpp::component connect $::H
    next ready
    set out [address]
    one drop
    next ready
    lappend out [address] [dials one] [dials two]
    two drop
    next ready
    lappend out [address] [errors]
} -result {one two 1 1 one {0 150 0 150}}

test component-addresses-the-one-lost-is-tried-again-in-the-round {the stream's own node back while the other is down: after the wait, the other, then it at once} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2}
    two configure -refuse-dials 1
    tacky::xmpp::component connect $::H
    next ready
    one drop
    next ready
    list [address] [errors]
} -result {one {0 150 0 0}}

test component-addresses-a-refusal-does-not-move-on {a wrong secret is fatal at the address that said so, the next never dialled} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2}
    one configure -refuse-handshake-with not-authorized
    tacky::xmpp::component connect $::H
    set e [next error]
    settle 300
    list [dict get $e fatal] [dict get $e condition] [dials one] [dials two] [address]
} -result {1 not-authorized 1 0 one}

test component-addresses-a-refusal-behind-a-dead-one-is-fatal-too {the second address refuses: fatal, and the list is not gone round again} {*}$common -body {
    mk {127.0.0.1:[deadport] 127.0.0.1:$p2}
    two configure -refuse-handshake-with host-unknown
    tacky::xmpp::component connect $::H
    next disconnected
    settle 300
    list [errors] [dials two]
} -result {{0 0 1 {}} 1}

test component-addresses-a-conflict-stays-at-its-address {a conflict is redialled where it was} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2}
    one configure -refuse-handshake-with conflict
    tacky::xmpp::component connect $::H
    next error
    one configure -refuse-handshake-with ""
    list [expr {[next ready] ne ""}] [address] [dials two]
} -result {1 one 0}

test component-addresses-under-reconnect-0-each-is-tried-once {with -reconnect 0 a connect goes through the list once and says disconnected} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2} -reconnect 0
    one configure -refuse-dials 9
    two configure -refuse-dials 9
    tacky::xmpp::component connect $::H
    set d [next disconnected]
    settle 300
    list [expr {$d ne ""}] [errors] [llength [lsearch -all -index 0 [one events] refused]] \
        [llength [lsearch -all -index 0 [two events] refused]] [dict get [tacky::xmpp::component status $::H] state]
} -result {1 {0 0} 1 1 disconnected}

test component-addresses-close-ends-the-round {a close between two addresses dials nothing more, and a connect starts a whole round} {*}$common -body {
    mk {127.0.0.1:$p1 127.0.0.1:$p2} -standby 1
    one configure -refuse-dials 1
    tacky::xmpp::component connect $::H
    # The close from the error's own delivery, before the second dial lands.
    next error
    tacky::xmpp::component close $::H
    settle 300
    set out [list [dict get [tacky::xmpp::component status $::H] state] [expr {"ready" in [lmap e $::events {dict get $e type}]}]]
    two configure -refuse-dials 1
    tacky::xmpp::component connect $::H
    lappend out [expr {[next ready] ne ""}] [address] [lrange [errors] end-1 end]
} -result {standby 0 1 one {0 0}}
