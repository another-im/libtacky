# -answer-policy (component.tcl, entity.tcl Handler and Ask): the host's word
# before the package answers an iq by itself, against fakepeer.tcl's component
# listener: what it is asked with, for which requests, its refusals, its
# errors, and what is outside it (the host's own handlers, mucservice's
# rooms).
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::xmpp::mucservice
package require tacky::xmpp::mucservice::mem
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

set INFO http://jabber.org/protocol/disco#info
set ITEMS http://jabber.org/protocol/disco#items
set COMMANDS http://jabber.org/protocol/commands

proc up {args} {
    set ::events {}
    set ::cursor 0
    set ::asked {}
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent {*}$args]
    set disco [::tacky::xmpp::component::disco::Mod $::H]
    $disco serve ping
    $disco serve version -name x
    tacky::xmpp::component adhoc $::H command greet -name Greet \
        -command {apply {{h req} { dict create status completed notes {{type info text hi}} }}}
    tacky::xmpp::component handle $::H iq get urn:own {apply {{h req} { tacky::xmpp::component reply $h $req }}}
}
proc ready {} {
    tacky::xmpp::component connect $::H
    next ready
    peer wait ready 2000
    settle 50
    peer forget
}
proc policy {answer h args} {
    lappend ::asked $args
    return $answer
}

# result, or {type condition text}, of the answer to a request.
proc ask {type ns {to comp.example.test} {tag query} {attrs ""} {from "from='Ann@A.example/Desk'"}} {
    peer send-xml "<iq type='$type' id='q[incr ::qn]' $from to='$to'><$tag xmlns='$ns' $attrs/></iq>"
    set n [lindex [peer wait stanza 2000] 1]
    if {$n eq ""} { return none }
    if {[dict get $n attrs type] eq "result"} { return result }
    set e [::tacky::xmpp::stanza_error $n]
    list [dict get $e type] [dict get $e condition] [dict get $e text]
}

proc cleanup {} {
    catch {tacky::xmpp::mucservice unserve $::H}
    catch {tacky::xmpp::mucservice::mem destroy $::M}
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
}
set common {-cleanup cleanup}

test component-policy-is-asked-with-the-jids-the-namespace-and-the-type {each request the package answers is asked about once, the JIDs prepared, and served} {*}$common -body {
    up -answer-policy {policy serve}
    tacky::xmpp::component disco $::H entity {apply {{h what to node from} { dict create }}}
    ready
    set out [list [ask get urn:xmpp:ping] [ask get jabber:iq:version] [ask get $INFO] [ask get $ITEMS Bob@Comp.example.test] \
        [ask set $COMMANDS comp.example.test command "node='greet'"]]
    list $out $::asked
} -result [list {result result result result result} [list \
    {ann@a.example/Desk comp.example.test urn:xmpp:ping get} \
    {ann@a.example/Desk comp.example.test jabber:iq:version get} \
    [list ann@a.example/Desk comp.example.test $INFO get] \
    [list ann@a.example/Desk bob@comp.example.test $ITEMS get] \
    [list ann@a.example/Desk comp.example.test $COMMANDS set]]]

test component-policy-refuses-with-a-condition-and-a-text {a condition refuses with its default type, a text goes with it, and fail says all of it} {*}$common -body {
    set out {}
    foreach p {{policy forbidden} {policy {not-allowed "Register first."}}
            {apply {args { tacky::xmpp::component fail item-not-found -type wait -text gone }}}} {
        up -answer-policy $p
        ready
        lappend out [ask get urn:xmpp:ping] [ask set $COMMANDS comp.example.test command "node='greet'"]
        cleanup
    }
    set out
} -result {{auth forbidden {}} {auth forbidden {}} {cancel not-allowed {Register first.}} {cancel not-allowed {Register first.}} {wait item-not-found gone} {wait item-not-found gone}}

test component-policy-that-fails-refuses-and-is-logged {an error, an empty answer, a boolean and an unknown condition refuse with internal-server-error, each logged, the message kept off the wire} {*}$common -body {
    set out {}
    foreach p {{error boom} {policy {}} {policy 1} {policy {no-such x}} {policy {serve x}} "policy \{"} {
        if {[catch {up -answer-policy $p} e]} { lappend out $e; cleanup; continue }
        ready
        lappend out [ask get $INFO]
        settle 50
        lappend out [llength [lsearch -all -regexp $::events {level error text .*answer-policy for iq get}]]
        cleanup
    }
    set out
} -result {{cancel internal-server-error {}} 1 {cancel internal-server-error {}} 1 {cancel internal-server-error {}} 1 {cancel internal-server-error {}} 1 {cancel internal-server-error {}} 1 {-answer-policy must be a command prefix}}

test component-policy-is-not-asked-for-what-the-host-handles {the host's own handler, and a request nobody handles, are answered without asking} {*}$common -body {
    up -answer-policy {policy forbidden}
    ready
    list [ask get urn:own] [lindex [ask get urn:nobody] 1] $::asked
} -result {result service-unavailable {}}

test component-policy-hears-the-server-for-a-request-from-nobody {a request with no from is the server's} {*}$common -body {
    up -answer-policy {policy serve}
    ready
    ask get urn:xmpp:ping comp.example.test ping "" ""
    lindex $::asked 0 0
} -result example.test

test component-policy-leaves-the-rooms-to-mucservice {a room's disco#info and the list of rooms are mucservice's; the service's own disco#info is the package's} {*}$common -body {
    up -answer-policy {policy forbidden}
    set ::M [tacky::xmpp::mucservice::mem new]
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice::mem backend $::M]
    ready
    set room [ask get $INFO nowhere@comp.example.test]
    list [lindex $room 1] [ask get $ITEMS] [lindex [ask get $INFO] 1] [llength $::asked]
} -result {item-not-found result forbidden 1}

test component-policy-unset-changes-nothing {without -answer-policy the package answers as it did} {*}$common -body {
    up
    ready
    list [ask get urn:xmpp:ping] [ask get $INFO] $::asked
} -result {result result {}}
