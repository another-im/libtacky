# tacky::xmpp::component (tacky/xmpp/services/component/component.tcl): the XEP-0114 component
# host over tacky::xmpp::session, against fakepeer.tcl's component listener
# (-component-secret) on a real loopback socket through the stream core:
# the options new checks, the lifecycle and its events, the refusal that
# stops the redials, `send` and its addressing, requests with their answers,
# timeouts and the end of the stream, the handler table and its error rule,
# the addressing check on inbound requests, messages and presences, the
# reconnect, close (and connect right after it), the conflict retried under
# -backoff, and destroy closing politely and leaving no timer behind.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

set ::D comp.example.test
set ::SERVER example.test
set ::SECRET s3cret

# -- the rig ---------------------------------------------------------------------

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

# The next event of TYPE after the cursor, or "" after TIMEOUT ms.
proc next {type {timeout 3000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            set ev [lindex $::events $i]
            if {[dict get $ev type] eq $type} {
                set ::cursor [expr {$i + 1}]
                return $ev
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}
proc forget {} { set ::cursor [llength $::events] }

# Turn the event loop for MS ms.
proc settle {{ms 100}} {
    set ::settled 0
    after $ms {set ::settled 1}
    vwait ::settled
}

# The types and states of the events from FROM (the cursor by default),
# logs left out; the cursor moves to the end.
proc seen {{from ""}} {
    if {$from eq ""} { set from $::cursor }
    set out {}
    foreach ev [lrange $::events $from end] {
        switch -- [dict get $ev type] {
            log {}
            state { lappend out [dict get $ev state] }
            default { lappend out [dict get $ev type] }
        }
    }
    forget
    return $out
}

proc logs {level} {
    set out {}
    foreach ev $::events {
        if {[dict get $ev type] eq "log" && [dict get $ev level] eq $level} {
            lappend out [dict get $ev text]
        }
    }
    return $out
}

proc mk {args} {
    set ::events {}
    set ::cursor 0
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set secret $::SECRET
    if {[dict exists $args -secret]} { set secret [dict get $args -secret]; dict unset args -secret }
    set ::H [tacky::xmpp::component new -domain $::D -secret $secret -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50} {*}$args]
    return $::H
}

# A component that is ready, with what came before forgotten.
proc up {args} {
    mk {*}$args
    tacky::xmpp::component connect $::H
    if {[next ready] eq ""} { error "the component never became ready" }
    peer wait ready 2000
    peer forget
    forget
    return $::H
}

proc cleanup {} {
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
    set ::H ""
    set ::tacky::xmpp::session::stream::DYING_MS $::DYING_MS
}
set ::DYING_MS $::tacky::xmpp::session::stream::DYING_MS

# The scripts in `after info` that belong to the handle H or to its session
# S, or to the package without naming another handle or session (an
# earlier case's session still in its grace is that case's): H and S are
# matched as whole words of the script taken as a list, so a timer whose
# script ends with the session's name (`... Deliver $S`) is seen too.
proc leftTimers {H S} {
    set left {}
    foreach a [tacky::clock after info] {
        set script [lindex [tacky::clock after info $a] 0]
        if {[catch {llength $script}]} { lappend left $script; continue }
        if {[lsearch -exact $script $H] >= 0 || [lsearch -exact $script $S] >= 0} {
            lappend left $script
        } elseif {[string match *::tacky::xmpp::* $script]
                && [lsearch -regexp $script {^tacky(component|session)[0-9]+$}] < 0} {
            lappend left $script
        }
    }
    return $left
}

# Turn the event loop until the peer has seen N footers, or MS ms went by.
proc footers {n {ms 2000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[peer footers] < $n && [clock milliseconds] < $end} { settle 20 }
    return [peer footers]
}

# The next stanza the peer received from the component.
proc got {{timeout 2000}} {
    set e [peer wait stanza $timeout]
    if {$e eq ""} { return "" }
    return [lindex $e 1]
}
proc attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}
# The condition of an iq error node.
proc condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] ne "text"} { return [list [attr $c type] [dict get $k tag]] }
        }
    }
    return ""
}
proc errtext {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "text"} { return [dict get $k body] }
        }
    }
    return ""
}

# A request's callback.
proc answered {result} {
    lappend ::answers $result
    set ::tick 1
}
proc answer {{timeout 2000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![llength $::answers]} {
        if {[clock milliseconds] > $end} { return "" }
        set tid [after 20 {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
    set a [lindex $::answers 0]
    set ::answers [lrange $::answers 1 end]
    return $a
}

proc handlerEcho {h req} {
    lappend ::handled $req
    tacky::xmpp::component reply $h $req [j pong -ns urn:test:x -body [attr $req id]]
}

set common {-cleanup cleanup}
set ::H ""

# -- new -------------------------------------------------------------------------

test component-new-requires-domain-secret-host-and-command {new refuses each missing required option, an unknown option, a domain that is a JID, and a parentless domain without -server} -body {
    set out {}
    foreach a {
        {-secret s -host h -command c}
        {-domain c.x -host h -command c}
        {-domain c.x -secret s -command c}
        {-domain c.x -secret s -host h}
        {-domain c.x -secret s -host h -command c -bogus 1}
        {-domain u@c.x -secret s -host h -command c}
        {-domain c.x/r -secret s -host h -command c}
        {-domain c -secret s -host h -command c}
    } {
        catch {tacky::xmpp::component new {*}$a} e opts
        lappend out [list $e [lrange [dict get $opts -errorcode] 0 2]]
    }
    set out
} -result {{{-domain is required} {TACKY COMPONENT ARG}} {{-secret is required} {TACKY COMPONENT ARG}} {{-host is required} {TACKY COMPONENT ARG}} {{-command is required} {TACKY COMPONENT ARG}} {{unknown option -bogus} {TACKY COMPONENT ARG}} {{-domain must be a domain (no local part, resource or query): "u@c.x"} {TACKY COMPONENT ARG}} {{-domain must be a domain (no local part, resource or query): "c.x/r"} {TACKY COMPONENT ARG}} {{-server is required when -domain has no parent} {TACKY COMPONENT ARG}}}

test component-new-checks-its-own-numbers-and-passes-the-session-its-words {new checks -reconnect and the timeouts itself; -port, -backoff and -ping-interval are refused in the session's words and leave no session behind} -body {
    set before [array size ::tacky::xmpp::session::State]
    set out {}
    foreach a {
        {-reconnect maybe} {-request-timeout 0} {-session-timeout x} {-max-sessions 0}
        {-port 0} {-port ""} {-backoff {1 x}} {-ping-interval -1}
    } {
        catch {tacky::xmpp::component new -domain c.x -secret s -host h -command c {*}$a} e
        lappend out $e
    }
    lappend out [expr {[array size ::tacky::xmpp::session::State] - $before}]
} -result {{-reconnect: expected boolean value but got "maybe"} {-request-timeout must be >= 1} {-session-timeout: expected integer but got "x"} {-max-sessions must be >= 1} {-port out of range} {-port is required in component mode} {-backoff takes non-negative milliseconds} {-ping-interval must be >= 0} 0}

test component-new-derives-the-server-domain-and-pings-it {the server domain is the component's domain without its first label unless -server names it, and the session is configured as a component that pings it} -body {
    set a [tacky::xmpp::component new -domain comp.example.test -secret s -host h -command c]
    set b [tacky::xmpp::component new -domain c -server example.test -secret s -host h -command c -port 6347]
    set cfg [::tacky::xmpp::session::Get [::tacky::xmpp::component::Get $a session] config]
    set out [list [dict get [tacky::xmpp::component status $a] server] [dict get [tacky::xmpp::component status $b] server] \
        [dict get $cfg -mode] [dict get $cfg -ping-to] [dict get $cfg -port] [dict get $cfg -autoreconnect] \
        [dict get $cfg -password]]
    tacky::xmpp::component destroy $a
    tacky::xmpp::component destroy $b
    set out
} -result {example.test example.test component example.test 5347 1 s}

# -- the lifecycle ------------------------------------------------------------------

test component-connect-says-connecting-connected-and-ready-with-the-domain {connect dials, the handshake succeeds, and the host hears connecting, connected and ready with the component's domain; status says ready} {*}$common -body {
    mk
    tacky::xmpp::component connect $::H
    set r [next ready]
    set st [tacky::xmpp::component status $::H]
    list [seen 0] [dict get $r domain] [dict get $st state] [dict get $st ready] [dict get $st domain] \
        [expr {[peer wait authenticated 0] ne ""}]
} -result {{connecting connected ready} comp.example.test connected 1 comp.example.test 1}

test component-connect-again-while-connected-does-nothing {a second connect on a ready component dials nothing} {*}$common -body {
    up
    tacky::xmpp::component connect $::H
    settle 200
    list [peer wait connected 0] [seen]
} -result {{} {}}

test component-a-wrong-secret-is-fatal-and-never-redialled {the server refusing the handshake with not-authorized is error fatal 1, then disconnected, once, with no waiting between; the module closes and the session does not dial again} {*}$common -body {
    mk -secret wrong
    tacky::xmpp::component connect $::H
    set e [next error]
    set d [next disconnected]
    settle 400
    set dials [llength [lsearch -all -index 0 [peer events] connected]]
    list [dict get $e fatal] [dict get $e condition] [dict get $d condition] \
        [llength [lsearch -all [lmap x $::events {dict get $x type}] error]] \
        $dials [dict get [tacky::xmpp::component status $::H] state] [dict get [tacky::xmpp::component status $::H] retry_in_ms] \
        [seen 0]
} -result {1 not-authorized not-authorized 1 1 disconnected {} {connecting error disconnected disconnected}}

test component-a-refusal-under-reconnect-0-is-fatal-too {with -reconnect 0 the refused handshake is still error fatal 1 before disconnected} {*}$common -body {
    mk -secret wrong -reconnect 0
    tacky::xmpp::component connect $::H
    set e [next error]
    set d [next disconnected]
    list [dict get $e fatal] [dict get $d condition]
} -result {1 not-authorized}

test component-connect-after-a-refusal-starts-over {after a fatal refusal a connect dials again} {*}$common -body {
    mk -secret wrong
    tacky::xmpp::component connect $::H
    next disconnected
    peer forget
    tacky::xmpp::component connect $::H
    list [expr {[peer wait connected 2000] ne ""}] [dict get [next error] fatal]
} -result {1 1}

test component-a-stream-error-after-ready-is-retried {not-authorized or improper-addressing ending a stream that was ready is error fatal 0 and the component comes back} {*}$common -body {
    up
    set out {}
    foreach cond {not-authorized improper-addressing} {
        peer send-xml "<stream:error><$cond xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error></stream:stream>"
        set e [next error]
        lappend out [dict get $e condition] [dict get $e fatal] [expr {[next ready] ne ""}]
    }
    set out
} -result {not-authorized 0 1 improper-addressing 0 1}

test component-a-dropped-link-redials-under-reconnect {a link the server drops is error fatal 0 with the wait, then waiting, and the component is ready again} {*}$common -body {
    up
    set mark $::cursor
    peer drop
    set e [next error]
    set r [next ready]
    list [dict get $e fatal] [dict get $e retry_in_ms] [seen $mark] [expr {$r ne ""}]
} -result {0 50 {error waiting connecting connected ready} 1}

test component-a-dropped-link-under-reconnect-0-is-disconnected {with -reconnect 0 a dropped link is disconnected and nothing dials again} {*}$common -body {
    up -reconnect 0
    peer drop
    set d [next disconnected]
    settle 300
    list [expr {$d ne ""}] [lsearch [lmap x $::events {dict get $x type}] error] \
        [peer wait connected 0] [dict get [tacky::xmpp::component status $::H] state]
} -result {1 -1 {} disconnected}

test component-close-says-disconnected-and-stays-down {close is a polite close: disconnected once, the state disconnected, and no redial} {*}$common -body {
    up
    tacky::xmpp::component close $::H
    set d [next disconnected]
    settle 300
    list [dict get $d reason] [seen] [peer wait connected 0] [dict get [tacky::xmpp::component status $::H] state]
} -result {{closed by the host} disconnected {} disconnected}

test component-close-then-connect-at-once-dials-again {a connect in the same call stack as the close of a ready stream dials again (the close is not waited for), and the component is ready once more} {*}$common -body {
    up
    tacky::xmpp::component close $::H
    tacky::xmpp::component connect $::H
    set r [next ready]
    list [expr {$r ne ""}] [expr {[peer wait connected 0] ne ""}] [dict get [tacky::xmpp::component status $::H] state]
} -result {1 1 connected}

test component-close-twice-says-disconnected-once {a second close right after the first adds no second disconnected} {*}$common -body {
    up
    tacky::xmpp::component close $::H
    tacky::xmpp::component close $::H
    settle 200
    set types [lmap ev [lrange $::events $::cursor end] {dict get $ev type}]
    list [llength [lsearch -all $types disconnected]] [llength [lsearch -all $types state]]
} -result {1 1}

test component-a-conflict-at-the-handshake-is-retried-under-the-backoff {a server still holding the component's old stream refuses the handshake with conflict: error fatal 0 with the backoff's wait, then waiting, a redial, and ready once the server lets go} {*}$common -body {
    mk
    peer configure -refuse-handshake-with conflict
    tacky::xmpp::component connect $::H
    set e [next error]
    peer configure -refuse-handshake-with ""
    set r [next ready]
    list [dict get $e fatal] [dict get $e condition] [dict get $e retry_in_ms] [expr {$r ne ""}] [seen 0]
} -result {0 conflict 50 1 {connecting error waiting connecting connected ready}}

test component-a-conflict-ending-a-ready-stream-is-retried {a conflict stream error on a ready stream is error fatal 0, and the component is ready again} {*}$common -body {
    up
    peer send-xml "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error></stream:stream>"
    set e [next error]
    set r [next ready]
    list [dict get $e condition] [dict get $e fatal] [expr {$r ne ""}]
} -result {conflict 0 1}

test component-conflict-three-times-in-a-row-is-fatal {three conflicts in a row are retried; the fourth is error fatal 1, then disconnected, and nothing dials after} {*}$common -body {
    mk
    peer configure -refuse-handshake-with conflict
    tacky::xmpp::component connect $::H
    set d [next disconnected 5000]
    settle 300
    set fatals {}
    foreach ev $::events {
        if {[dict get $ev type] eq "error"} { lappend fatals [dict get $ev fatal] }
    }
    list $fatals [llength [lsearch -all -index 0 [peer events] connected]] [dict get $d condition] \
        [dict get [tacky::xmpp::component status $::H] state]
} -result {{0 0 0 1} 4 conflict disconnected}

test component-close-stops-a-conflict-retry {a close while a conflict's redial waits cancels it: nothing dials again} {*}$common -body {
    mk -backoff {200}
    peer configure -refuse-handshake-with conflict
    tacky::xmpp::component connect $::H
    next error
    tacky::xmpp::component close $::H
    settle 500
    list [llength [lsearch -all -index 0 [peer events] connected]] [dict get [tacky::xmpp::component status $::H] state]
} -result {1 disconnected}

test component-pings-the-server-domain-when-idle {an idle component stream is probed with an XEP-0199 ping from its domain to the server domain} {*}$common -body {
    up -ping-interval 200
    set p [got 3000]
    list [dict get $p tag] [attr $p type] [attr $p from] [attr $p to] [dict get [lindex [dict get $p children] 0] tag]
} -result {iq get comp.example.test example.test ping}

# -- send ------------------------------------------------------------------------------

test component-send-adds-the-domain-as-from {a stanza with no from goes out from the component's domain} {*}$common -body {
    up
    tacky::xmpp::component send $::H [j message -to u@example.test -id m1 { j body -body hi }]
    set m [got]
    list [attr $m from] [attr $m to] [attr $m id]
} -result {comp.example.test u@example.test m1}

test component-send-keeps-a-from-at-the-domain {a from of a JID at the component's domain is kept} {*}$common -body {
    up
    tacky::xmpp::component send $::H [j message -to u@example.test -from bot@comp.example.test/x -id m2]
    tacky::xmpp::component send $::H [j presence -to u@example.test -from COMP.example.test]
    list [attr [got] from] [attr [got] from]
} -result {bot@comp.example.test/x COMP.example.test}

test component-send-refuses-a-foreign-from-or-no-to {a from anywhere else is refused (no spoofing), as is a stanza with no to or not a stanza, and nothing goes out} {*}$common -body {
    up
    set out {}
    foreach n [list [j message -to u@example.test -from u@example.test] \
                    [j message -to u@example.test -from comp.example.test.evil] \
                    [j message -id x] [j query -ns urn:x]] {
        catch {tacky::xmpp::component send $::H $n} e opts
        lappend out [lindex [dict get $opts -errorcode] 2]
    }
    lappend out [got 300]
} -result {ARG ARG ARG ARG {}}

test component-send-before-ready-goes-out-after {a stanza sent before connect is held and goes out once the stream is ready} {*}$common -body {
    mk
    tacky::xmpp::component send $::H [j message -to u@example.test -id early]
    tacky::xmpp::component connect $::H
    attr [got 3000] id
} -result early

# -- requests ----------------------------------------------------------------------------

test component-request-mints-an-id-and-takes-the-answer-from-the-entity-asked {a request without an id gets a random one; the result from the entity asked is the callback's ok 1 with the node} {*}$common -body {
    up
    set ::answers {}
    set id [tacky::xmpp::component request $::H [j iq -type get -to u@example.test/r { j query -ns urn:x }] -command answered]
    set q [got]
    peer send-xml "<iq type='result' id='$id' from='u@example.test/r' to='comp.example.test'><query xmlns='urn:x'/></iq>"
    set a [answer]
    list [regexp {^[0-9a-f]{32}$} $id] [expr {[attr $q id] eq $id}] [attr $q from] [dict get $a ok] \
        [expr {[attr [dict get $a node] id] eq $id}] \
        [dict get [tacky::xmpp::component status $::H] requests]
} -result {1 1 comp.example.test 1 1 0}

test component-request-ignores-an-answer-from-anyone-else {an answer with the right id from another entity, or from nobody, is not the answer; the right one still is} {*}$common -body {
    up
    set ::answers {}
    set id [tacky::xmpp::component request $::H [j iq -type get -id r1 -to u@example.test { j query -ns urn:x }] -command answered]
    got
    peer send-xml "<iq type='result' id='r1' from='mallory@example.test' to='comp.example.test'/>"
    peer send-xml "<iq type='result' id='r1' to='comp.example.test'/>"
    peer send-xml "<iq type='result' id='r1' from='example.test' to='comp.example.test'/>"
    set early [answer 300]
    peer send-xml "<iq type='result' id='r1' from='U@example.test' to='comp.example.test'/>"
    list $id $early [dict get [answer] ok]
} -result {r1 {} 1}

test component-request-to-the-server-takes-its-answer-with-or-without-from {a request to the server domain is answered by the server, with no from or its own} {*}$common -body {
    up
    set ::answers {}
    tacky::xmpp::component request $::H [j iq -type get -id s1 -to example.test { j query -ns urn:x }] -command answered
    tacky::xmpp::component request $::H [j iq -type get -id s2 -to example.test { j query -ns urn:x }] -command answered
    got; got
    peer send-xml "<iq type='result' id='s1' to='comp.example.test'/>"
    peer send-xml "<iq type='result' id='s2' from='example.test' to='comp.example.test'/>"
    list [dict get [answer] ok] [dict get [answer] ok]
} -result {1 1}

test component-request-reads-an-error-answer {an error answer is ok 0 with its condition, type and text} {*}$common -body {
    up
    set ::answers {}
    tacky::xmpp::component request $::H [j iq -type set -id e1 -to u@example.test { j query -ns urn:x }] -command answered
    got
    peer send-xml "<iq type='error' id='e1' from='u@example.test' to='comp.example.test'><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/><text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>gone away</text></error></iq>"
    set a [answer]
    list [dict get $a ok] [dict get $a condition] [dict get $a type] [dict get $a text] [attr [dict get $a node] id]
} -result {0 item-not-found cancel {gone away} e1}

test component-request-times-out {a request with no answer within -timeout is ok 0 condition timeout, and a late answer is dropped} {*}$common -body {
    up
    set ::answers {}
    tacky::xmpp::component request $::H [j iq -type get -id t1 -to u@example.test { j query -ns urn:x }] -command answered -timeout 100
    set a [answer]
    peer send-xml "<iq type='result' id='t1' from='u@example.test' to='comp.example.test'/>"
    list [dict get $a ok] [dict get $a condition] [dict get $a type] [dict get $a text] [dict get $a node] [answer 200]
} -result {0 timeout wait {no answer in 100 ms} {} {}}

test component-request-pending-when-the-stream-ends-is-disconnected {a request still pending when the link drops is ok 0 condition disconnected} {*}$common -body {
    up
    set ::answers {}
    tacky::xmpp::component request $::H [j iq -type get -id d1 -to u@example.test { j query -ns urn:x }] -command answered
    got
    peer drop
    set a [answer]
    list [dict get $a ok] [dict get $a condition] [dict get [tacky::xmpp::component status $::H] requests]
} -result {0 disconnected 0}

test component-request-refuses-what-is-not-a-request {request refuses a non-iq, an iq result, one with no to, and an id already pending} {*}$common -body {
    up
    set out {}
    tacky::xmpp::component request $::H [j iq -type get -id dup -to u@example.test { j q -ns urn:x }] -command answered
    foreach n [list [j message -to u@example.test] [j iq -type result -to u@example.test] \
                    [j iq -type get { j q -ns urn:x }] [j iq -type get -id dup -to u@example.test { j q -ns urn:x }]] {
        lappend out [catch {tacky::xmpp::component request $::H $n -command answered}]
    }
    lappend out [catch {tacky::xmpp::component request $::H [j iq -type get -to a@b] }]
} -result {1 1 1 1 1}

# -- handlers -----------------------------------------------------------------------------

test component-a-handler-answers-its-type-and-namespace {an iq get in a handled namespace reaches the handler, whose reply goes back to the sender from the address asked, with the same id} {*}$common -body {
    up
    set ::handled {}
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='h1' from='u@example.test/r' to='bot@comp.example.test'><query xmlns='urn:test:x'/></iq>"
    set r [got]
    list [llength $::handled] [attr $r type] [attr $r id] [attr $r to] [attr $r from] \
        [dict get [lindex [dict get $r children] 0] tag] [dict get [lindex [dict get $r children] 0] body]
} -result {1 result h1 u@example.test/r bot@comp.example.test pong h1}

test component-an-unhandled-request-is-service-unavailable {a get in a namespace nobody handles, a set where only get is handled, and one after unhandle are service-unavailable} {*}$common -body {
    up
    set ::handled {}
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='u1' from='u@example.test' to='comp.example.test'><query xmlns='urn:other'/></iq>"
    peer send-xml "<iq type='set' id='u2' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    set a [got]; set b [got]
    tacky::xmpp::component unhandle $::H iq get urn:test:x
    peer send-xml "<iq type='get' id='u3' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    set c [got]
    list [attr $a id] [condition $a] [attr $b id] [condition $b] [attr $c id] [condition $c] [llength $::handled] \
        [attr $a to] [attr $a from]
} -result {u1 {cancel service-unavailable} u2 {cancel service-unavailable} u3 {cancel service-unavailable} 0 u@example.test comp.example.test}

test component-a-request-to-another-address-is-bad-request {an iq addressed elsewhere, or to nobody, is bad-request and logged at warn, and no handler sees it} {*}$common -body {
    up
    set ::handled {}
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='a1' from='u@example.test' to='other.example.test'><query xmlns='urn:test:x'/></iq>"
    peer send-xml "<iq type='get' id='a2' from='u@example.test' to='comp.example.test.evil'><query xmlns='urn:test:x'/></iq>"
    peer send-xml "<iq type='get' id='a3' from='u@example.test'><query xmlns='urn:test:x'/></iq>"
    set a [got]; set b [got]; set c [got]
    settle 50
    list [condition $a] [condition $b] [condition $c] [attr $a from] [llength $::handled] [llength [logs warn]]
} -result {{modify bad-request} {modify bad-request} {modify bad-request} comp.example.test 0 3}

test component-a-request-without-one-payload-is-bad-request {an iq get with no child, or two, is bad-request} {*}$common -body {
    up
    peer send-xml "<iq type='get' id='p0' from='u@example.test' to='comp.example.test'/>"
    peer send-xml "<iq type='get' id='p2' from='u@example.test' to='comp.example.test'><a xmlns='urn:a'/><b xmlns='urn:b'/></iq>"
    list [condition [got]] [condition [got]]
} -result {{modify bad-request} {modify bad-request}}

test component-a-handler-that-throws-answers-internal-server-error {a handler's Tcl error is internal-server-error on the wire, without the message, and a log error event with it} {*}$common -body {
    up
    tacky::xmpp::component handle $::H iq get urn:test:x [list apply {{h req} { error "secret detail 42" }}]
    peer send-xml "<iq type='get' id='x1' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    set r [got]
    settle 50
    list [attr $r id] [condition $r] [string match *secret* [errtext $r]] \
        [llength [lsearch -all [logs error] "*secret detail 42*"]]
} -result {x1 {cancel internal-server-error} 0 1}

test component-fail-from-a-handler-answers-its-condition {a handler raising fail is answered with that condition, its type (the default or the one named) and its text} {*}$common -body {
    up
    tacky::xmpp::component handle $::H iq get urn:test:x [list apply {{h req} { tacky::xmpp::component fail item-not-found -text "no such thing" }}]
    tacky::xmpp::component handle $::H iq set urn:test:x [list apply {{h req} { tacky::xmpp::component fail not-acceptable -type cancel -app [j too-big -ns urn:test:app] }}]
    peer send-xml "<iq type='get' id='f1' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    peer send-xml "<iq type='set' id='f2' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    set a [got]; set b [got]
    set app [lindex [dict get [lindex [dict get $b children] 0] children] 1]
    list [condition $a] [errtext $a] [condition $b] [dict get $app tag] [llength [logs error]]
} -result {{cancel item-not-found} {no such thing} {cancel not-acceptable} too-big 0}

test component-a-handler-that-answered-then-threw-is-not-answered-twice {a handler that replied and then raised gets no second answer on the wire} {*}$common -body {
    up
    tacky::xmpp::component handle $::H iq get urn:test:x [list apply {{h req} {
        tacky::xmpp::component reply $h $req
        error boom
    }}]
    peer send-xml "<iq type='get' id='t2' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    list [attr [got] type] [got 300]
} -result {result {}}

test component-error-answers-a-request-by-hand {error writes the condition, its default type, a text and an application condition} {*}$common -body {
    up
    set ::req ""
    tacky::xmpp::component handle $::H iq get urn:test:x [list apply {{h req} { set ::req $req }}]
    peer send-xml "<iq type='get' id='g1' from='u@example.test' to='comp.example.test'><query xmlns='urn:test:x'/></iq>"
    settle 100
    tacky::xmpp::component error $::H $::req resource-constraint -text later
    set r [got]
    list [condition $r] [errtext $r] [catch {tacky::xmpp::component error $::H $::req no-such-condition}] \
        [catch {tacky::xmpp::component error $::H $::req bad-request -type sometimes}]
} -result {{wait resource-constraint} later 1 1}

test component-a-stray-answer-and-a-typeless-iq-are-dropped {a result nobody asked for and an iq with no type are dropped and logged, and nothing is answered} {*}$common -body {
    up
    peer send-xml "<iq type='result' id='nobody' from='u@example.test' to='comp.example.test'/>"
    peer send-xml "<iq id='notype' from='u@example.test' to='comp.example.test'><query xmlns='urn:x'/></iq>"
    settle 200
    list [got 200] [llength [lsearch -all [logs debug] *dropped*]]
} -result {{} 2}

# -- messages and presences -------------------------------------------------------------------

test component-messages-and-presences-are-events-without-a-handler {with no handler a message and a presence come as events with their nodes} {*}$common -body {
    up
    peer send-xml "<message from='u@example.test/r' to='bot@comp.example.test' id='m9'><body>hi</body></message>"
    peer send-xml "<presence from='u@example.test/r' to='bot@comp.example.test'/>"
    set m [next message]
    set p [next presence]
    list [attr [dict get $m node] id] [attr [dict get $p node] from]
} -result {m9 u@example.test/r}

test component-a-message-handler-takes-messages-instead {with a message handler the message goes to it and not to the events; removing it brings the events back} {*}$common -body {
    up
    set ::msgs {}
    tacky::xmpp::component handle $::H message [list apply {{h n} { lappend ::msgs [dict get $n attrs id] }}]
    peer send-xml "<message from='u@example.test' to='comp.example.test' id='a'/>"
    settle 200
    set ev [next message 0]
    tacky::xmpp::component unhandle $::H message
    peer send-xml "<message from='u@example.test' to='comp.example.test' id='b'/>"
    list $::msgs $ev [attr [dict get [next message] node] id]
} -result {a {} b}

# -- destroy ---------------------------------------------------------------------------------

test component-destroy-of-a-ready-component-ends-its-stream-politely {destroy of a ready component writes the stream's footer before the socket goes, and the handle is gone at once} {*}$common -body {
    up
    set H $::H
    tacky::xmpp::component destroy $::H
    list [footers 1] [catch {tacky::xmpp::component status $H}]
} -result {1 1}

test component-destroy-leaves-no-timer {destroy with a request pending and events queued leaves no timer naming the handle, and once the session's grace for the polite close is over, none of the package or its session either, and the session is gone} {*}$common -body {
    set ::tacky::xmpp::session::stream::DYING_MS 200
    up
    set ::answers {}
    tacky::xmpp::component request $::H [j iq -type get -id z1 -to u@example.test { j q -ns urn:x }] -command answered -timeout 60000
    tacky::xmpp::component send $::H [j message -to u@example.test]
    set H $::H
    set S [::tacky::xmpp::component::Get $H session]
    tacky::xmpp::component destroy $::H
    set atOnce [lsearch -all -inline -glob [leftTimers $H -] *$H*]
    settle 400
    list $atOnce [leftTimers $H $S] [info exists ::tacky::xmpp::session::State($S)] \
        [catch {tacky::xmpp::component status $H} e] $e
} -result {{} {} 0 1 {no such component: tackycomponent*}} -match glob

test component-destroy-before-connect-leaves-no-timer-at-once {destroy of a component that never dialled drops its session at once, leaving nothing in tacky::clock after info} {*}$common -body {
    mk
    set H $::H
    set S [::tacky::xmpp::component::Get $H session]
    tacky::xmpp::component destroy $::H
    list [leftTimers $H $S] [info exists ::tacky::xmpp::session::State($S)]
} -result {{} 0}
