# tacky::xmpp::component's standby and warm-up (tacky/xmpp/services/component/README.md:
# Standby and warming up), against fakepeer.tcl's component listener on a
# real loopback socket: a standby handle that never dials on its own and
# goes back to standby when closed, requests answered wait while warming
# unless their handler is marked or their namespace passes, presences
# dropped or refused as a MUC join's passing error, messages held up to a
# bound and delivered in order once warming ends, and the options new checks.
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
# {type condition text} of the <error/> of NODE.
proc err {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        set cond ""
        set text ""
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "text"} { set text [dict get $k body] } else { set cond [dict get $k tag] }
        }
        return [list [attr $c type] $cond $text]
    }
    return ""
}
proc tags {node} {
    set out {}
    foreach c [dict get $node children] { lappend out [list [dict get $c tag] [dict get $c ns]] }
    return $out
}

proc handlerEcho {h req} {
    lappend ::handled [attr $req id]
    tacky::xmpp::component reply $h $req [j pong -ns urn:test:x]
}
proc onMessageBody {h node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq "body"} { lappend ::messages [dict get $c body] }
    }
}

set common {-cleanup cleanup -setup {set ::handled {}; set ::messages {}}}
set ::H ""
set ::WAIT "The service is starting; try again shortly."

# -- new -------------------------------------------------------------------------

test warming-new-checks-the-standby-and-warming-options {new refuses a -standby or -warming that is no boolean, a -warming-presence other than drop or refuse, and a -warming-hold that is negative or no integer} -body {
    set out {}
    foreach a {{-standby x} {-warming maybe} {-warming-presence bounce} {-warming-hold -1} {-warming-hold x}} {
        catch {tacky::xmpp::component new -domain c.x -secret s -host h -command c {*}$a} e
        lappend out $e
    }
    set out
} -result {{-standby: expected boolean value but got "x"} {-warming: expected boolean value but got "maybe"} {-warming-presence must be drop or refuse, not "bounce"} {-warming-hold: expected a non-negative integer but got "-1"} {-warming-hold: expected a non-negative integer but got "x"}}

test warming-status-says-standby-warming-and-held {status carries standby, warming and held; a handle made with -warming 1 starts warming and `warming H` answers it} {*}$common -body {
    mk -standby 1 -warming 1
    set st [tacky::xmpp::component status $::H]
    list [dict get $st state] [dict get $st standby] [dict get $st warming] [dict get $st held] \
        [tacky::xmpp::component warming $::H] [tacky::xmpp::component warming $::H 0] \
        [tacky::xmpp::component warming $::H]
} -result {standby 1 1 0 1 0 0}

test warming-refuses-a-bad-flag-and-an-unknown-option {warming takes a boolean and only -pass} {*}$common -body {
    mk
    list [catch {tacky::xmpp::component warming $::H perhaps} a] $a \
        [catch {tacky::xmpp::component warming $::H 1 -bogus x} b] $b \
        [catch {tacky::xmpp::component handle $::H iq get urn:x handlerEcho -while-warming x} c] $c \
        [catch {tacky::xmpp::component handle $::H iq get urn:x handlerEcho -other 1} d] $d
} -result {1 {warming: expected boolean value but got "perhaps"} 1 {unknown option -bogus} 1 {-while-warming: expected boolean value but got "x"} 1 {wrong # args: should be "handle H iq get|set NS CMD ?-while-warming 1?"}}

# -- standby -----------------------------------------------------------------------

test standby-a-standby-handle-never-dials-until-connect {a handle made with -standby 1 stays in standby and the server sees no connection until the host connects it; then it is ready as any handle} {*}$common -body {
    mk -standby 1
    settle 300
    set before [list [peer wait connected 0] [dict get [tacky::xmpp::component status $::H] state] [seen]]
    tacky::xmpp::component connect $::H
    set r [next ready]
    list $before [expr {$r ne ""}] [dict get [tacky::xmpp::component status $::H] state]
} -result {{{} standby {}} 1 connected}

test standby-close-puts-it-back-in-standby-and-it-does-not-redial {closing a ready standby handle emits disconnected then state standby, its status says standby, nothing dials again by itself, and a later connect is ready again} {*}$common -body {
    up -standby 1
    peer forget
    tacky::xmpp::component close $::H
    settle 400
    set after [list [seen] [dict get [tacky::xmpp::component status $::H] state] [peer wait connected 0]]
    tacky::xmpp::component connect $::H
    list $after [expr {[next ready] ne ""}]
} -result {{{disconnected standby} standby {}} 1}

test standby-a-closed-standby-handle-stays-standby-after-the-session-settles {the session's own late state events do not turn a closed standby handle into disconnected} {*}$common -body {
    up -standby 1
    tacky::xmpp::component close $::H
    settle 300
    tacky::xmpp::component close $::H
    settle 100
    list [dict get [tacky::xmpp::component status $::H] state] [seen]
} -result {standby {disconnected standby}}

test standby-a-plain-handle-still-says-disconnected-when-closed {without -standby a close is disconnected as before} {*}$common -body {
    up
    tacky::xmpp::component close $::H
    settle 200
    list [seen] [dict get [tacky::xmpp::component status $::H] state]
} -result {{disconnected disconnected} disconnected}

# -- requests while warming ---------------------------------------------------------

test warming-a-request-to-a-handler-is-answered-wait-resource-constraint {while warming, an iq to a namespace with a handler gets an error of type wait with resource-constraint and the warming text, from the address asked, and the handler is not called} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='w1' from='u@example.test/r' to='room@comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    set a [got]
    list [attr $a type] [attr $a id] [attr $a to] [attr $a from] [err $a] $::handled
} -result [list error w1 u@example.test/r room@comp.example.test [list wait resource-constraint $::WAIT] {}]

test warming-the-text-is-the-hosts-or-none {-warming-text replaces the text; empty sends no text} {*}$common -body {
    up -warming 1 -warming-text ""
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='w2' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    set a [got]
    list [err $a] [llength [dict get [lindex [lmap c [dict get $a children] {
        if {[dict get $c tag] ne "error"} continue; set c }] 0] children]]
} -result {{wait resource-constraint {}} 1}

test warming-a-handler-marked-while-warming-answers-as-ever {a handler registered with -while-warming 1 answers while warming; one registered again without it is answered wait} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho -while-warming 1
    peer send-xml "<iq type='get' id='m1' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    set a [got]
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='m2' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    set b [got]
    list [attr $a type] [attr $b type] [lindex [err $b] 1] $::handled
} -result {result error resource-constraint m1}

test warming-unhandle-forgets-the-mark {a marked handler unhandled and handled again without the mark is answered wait} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H iq set urn:test:x handlerEcho -while-warming 1
    tacky::xmpp::component unhandle $::H iq set urn:test:x
    tacky::xmpp::component handle $::H iq set urn:test:x handlerEcho
    peer send-xml "<iq type='set' id='u1' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    lindex [err [got]] 1
} -result resource-constraint

test warming-a-namespace-passed-is-answered-as-ever {warming -pass lets the disco namespaces answer while warming: disco#info of the domain is its result, while another namespace is still wait} {*}$common -body {
    up
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    tacky::xmpp::component warming $::H 1 -pass {http://jabber.org/protocol/disco#info}
    peer send-xml "<iq type='get' id='d1' from='u@example.test/r' to='comp.example.test'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"
    set a [got]
    peer send-xml "<iq type='get' id='d2' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    set b [got]
    list [attr $a type] [attr $b type] [lindex [err $b] 1]
} -result {result error resource-constraint}

test warming-disco-is-answered-wait-too-unless-passed {without -pass even the domain's disco#info is answered wait while warming} {*}$common -body {
    up -warming 1
    peer send-xml "<iq type='get' id='d3' from='u@example.test/r' to='comp.example.test'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"
    lrange [err [got]] 0 1
} -result {wait resource-constraint}

test warming-a-request-nobody-handles-is-still-service-unavailable {a namespace with no handler is service-unavailable, type cancel, while warming as ever} {*}$common -body {
    up -warming 1
    peer send-xml "<iq type='get' id='n1' from='u@example.test/r' to='comp.example.test'><x xmlns='urn:nobody'/></iq>"
    lrange [err [got]] 0 1
} -result {cancel service-unavailable}

test warming-a-request-to-another-address-is-still-bad-request {the addressing check comes first} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    peer send-xml "<iq type='get' id='b1' from='u@example.test/r' to='other.example.test'><ping xmlns='urn:test:x'/></iq>"
    lrange [err [got]] 0 1
} -result {modify bad-request}

test warming-answers-to-the-components-own-requests-pass {a result to a request of the component reaches its callback while warming} {*}$common -body {
    up -warming 1
    set ::answers {}
    set id [tacky::xmpp::component request $::H [j iq -type get -to u@example.test/r { j query -ns urn:x }] \
        -command [list apply {{r} { lappend ::answers $r; set ::tick 1 }}]]
    got
    peer send-xml "<iq type='result' id='$id' from='u@example.test/r' to='comp.example.test'/>"
    set end [expr {[clock milliseconds] + 2000}]
    while {![llength $::answers] && [clock milliseconds] < $end} { settle 20 }
    dict get [lindex $::answers 0] ok
} -result 1

test warming-off-requests-reach-the-handlers-again {warming H 0 lets the next request reach its handler} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H iq get urn:test:x handlerEcho
    tacky::xmpp::component warming $::H 0
    peer send-xml "<iq type='get' id='o1' from='u@example.test/r' to='comp.example.test'><ping xmlns='urn:test:x'/></iq>"
    list [attr [got] type] $::handled
} -result {result o1}

# -- presences while warming -----------------------------------------------------------

test warming-a-presence-is-dropped-by-default {while warming with -warming-presence drop a join presence gets no answer and reaches neither handler nor host} {*}$common -body {
    up -warming 1
    peer send-xml "<presence id='p1' from='u@example.test/r' to='room@comp.example.test/nick'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    settle 300
    list [got 0] [seen]
} -result {{} {}}

test warming-a-join-is-refused-wait-when-the-host-asks {under -warming-presence refuse an available presence is answered by a presence error from its to, its id kept, with the MUC x and a wait resource-constraint error, which a client retries} {*}$common -body {
    up -warming 1 -warming-presence refuse
    peer send-xml "<presence id='p2' from='u@example.test/r' to='room@comp.example.test/nick'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    set p [got]
    list [dict get $p tag] [attr $p type] [attr $p id] [attr $p from] [attr $p to] [tags $p] [err $p]
} -result [list presence error p2 room@comp.example.test/nick u@example.test/r {{x http://jabber.org/protocol/muc} {error jabber:component:accept}} [list wait resource-constraint $::WAIT]]

test warming-refuse-leaves-other-presences-dropped {under refuse an unavailable presence, an error presence and a presence to another domain get no answer} {*}$common -body {
    up -warming 1 -warming-presence refuse
    peer send-xml "<presence type='unavailable' from='u@example.test/r' to='room@comp.example.test/nick'/>"
    peer send-xml "<presence type='error' from='u@example.test/r' to='room@comp.example.test/nick'/>"
    peer send-xml "<presence from='u@example.test/r' to='room@elsewhere.test/nick'/>"
    settle 300
    list [got 0] [seen]
} -result {{} {}}

test warming-a-presence-after-warming-reaches-the-host {once warming is off a presence is an event again} {*}$common -body {
    up -warming 1 -warming-presence refuse
    tacky::xmpp::component warming $::H 0
    peer send-xml "<presence from='u@example.test/r' to='room@comp.example.test/nick'/>"
    expr {[next presence] ne ""}
} -result 1

# -- messages while warming ---------------------------------------------------------------

test warming-a-message-is-dropped-without-a-hold {by default (-warming-hold 0) a message while warming is dropped with no error sent and is not delivered after} {*}$common -body {
    up -warming 1
    tacky::xmpp::component handle $::H message onMessageBody
    peer send-xml "<message from='u@example.test/r' to='room@comp.example.test' type='groupchat'><body>one</body></message>"
    settle 200
    tacky::xmpp::component warming $::H 0
    settle 200
    list [got 0] $::messages [dict get [tacky::xmpp::component status $::H] held]
} -result {{} {} 0}

test warming-messages-are-held-up-to-the-bound-and-delivered-in-order {under -warming-hold 2 the first two messages are held (status held 2), the third is dropped and logged at warn; warming H 0 delivers the two in order from the event loop} {*}$common -body {
    up -warming 1 -warming-hold 2
    tacky::xmpp::component handle $::H message onMessageBody
    foreach b {one two three} {
        peer send-xml "<message from='u@example.test/r' to='room@comp.example.test' type='groupchat'><body>$b</body></message>"
    }
    set end [expr {[clock milliseconds] + 2000}]
    while {[llength [logs warn]] < 1 && [clock milliseconds] < $end} { settle 20 }
    set held [dict get [tacky::xmpp::component status $::H] held]
    tacky::xmpp::component warming $::H 0
    set now $::messages
    settle 100
    list $held $now $::messages [dict get [tacky::xmpp::component status $::H] held] \
        [string match "*while warming up was dropped: 2 held already*" [lindex [logs warn] 0]]
} -result {2 {} {one two} 0 1}

test warming-held-messages-come-as-events-without-a-handler {without a message handler the held messages are message events once warming is off} {*}$common -body {
    up -warming 1 -warming-hold 5
    peer send-xml "<message from='u@example.test/r' to='comp.example.test'><body>hi</body></message>"
    settle 200
    set before [llength [lsearch -all -index 1 $::events message]]
    tacky::xmpp::component warming $::H 0
    list $before [expr {[next message] ne ""}]
} -result {0 1}

test warming-close-drops-the-held-messages {a close drops what is held, logged at info, and nothing is delivered after} {*}$common -body {
    up -warming 1 -warming-hold 5
    tacky::xmpp::component handle $::H message onMessageBody
    peer send-xml "<message from='u@example.test/r' to='comp.example.test'><body>hi</body></message>"
    set end [expr {[clock milliseconds] + 2000}]
    while {[dict get [tacky::xmpp::component status $::H] held] < 1 && [clock milliseconds] < $end} { settle 20 }
    tacky::xmpp::component close $::H
    tacky::xmpp::component warming $::H 0
    settle 200
    list $::messages [dict get [tacky::xmpp::component status $::H] held] \
        [string match "1 message(s) held while warming up dropped: closed by the host" [lindex [logs info] end]]
} -result {{} 0 1}

test warming-again-during-the-replay-keeps-the-rest-held {a handler that turns warming back on stops the replay; the rest stay held for the next warming H 0} {*}$common -body {
    up -warming 1 -warming-hold 5
    tacky::xmpp::component handle $::H message [list apply {{h node} {
        foreach c [dict get $node children] { if {[dict get $c tag] eq "body"} { lappend ::messages [dict get $c body] } }
        tacky::xmpp::component warming $h 1
    }}]
    foreach b {one two} {
        peer send-xml "<message from='u@example.test/r' to='comp.example.test'><body>$b</body></message>"
    }
    set end [expr {[clock milliseconds] + 2000}]
    while {[dict get [tacky::xmpp::component status $::H] held] < 2 && [clock milliseconds] < $end} { settle 20 }
    tacky::xmpp::component warming $::H 0
    settle 100
    set mid [list $::messages [dict get [tacky::xmpp::component status $::H] held]]
    tacky::xmpp::component warming $::H 0
    settle 100
    list $mid $::messages
} -result {{one 1} {one two}}

test warming-destroy-leaves-no-replay-timer {destroy right after warming H 0 with messages held leaves no timer of the handle} {*}$common -body {
    up -warming 1 -warming-hold 5
    peer send-xml "<message from='u@example.test/r' to='comp.example.test'><body>hi</body></message>"
    set end [expr {[clock milliseconds] + 2000}]
    while {[dict get [tacky::xmpp::component status $::H] held] < 1 && [clock milliseconds] < $end} { settle 20 }
    set h $::H
    tacky::xmpp::component warming $h 0
    tacky::xmpp::component destroy $h
    set ::H ""
    set left {}
    foreach a [tacky::clock after info] {
        set s [lindex [tacky::clock after info $a] 0]
        if {[string match "*Fire $h *" $s]} { lappend left $s }
    }
    set left
} -result {}

