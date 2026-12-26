# The entity a shared XEP module under tacky/xmpp/ runs on: the
# component's (tacky/xmpp/services/component/entity.tcl), driven against fakepeer.tcl's
# component listener as test_component.tcl drives the handle (its kind and
# address, write and its default `from`, iq handlers and respond, requests
# with their answer stanzas and the error stanza of a timeout or of the
# stream's end, the shared failure rule of tacky/xmpp/base/fail.tcl, the bus
# events, emit, timers gone on destroy, log, and a module loaded on it and
# reached through it); the rule itself (::tacky::xmpp::fail, error_node,
# stanza_error); and the client's side of the same interface (iq.tcl's
# failure rule, tacky_client's kind, after/cancel and log).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::xmpp::component
package require tacky::fakepeer

set ::D comp.example.test
set ::SERVER example.test
set ::SECRET s3cret

# -- the rig (test_component.tcl's) ------------------------------------------------

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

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

proc settle {{ms 100}} {
    set ::settled 0
    after $ms {set ::settled 1}
    vwait ::settled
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
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50} {*}$args]
    set ::E [::tacky::xmpp::component::Entity $::H]
    return $::H
}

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
    set ::E ""
}

proc got {{timeout 2000}} {
    set e [peer wait stanza $timeout]
    if {$e eq ""} { return "" }
    return [lindex $e 1]
}
proc attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}
proc condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] ne "text"} { return [list [attr $c type] [dict get $k tag]] }
        }
    }
    return ""
}

# A request's callback: the answer stanza.
proc answered {stanza} {
    lappend ::answers $stanza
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

# A module as the parts load them: a snit type tacky_NAME taking -client.
tacky::type tacky_etest {
    option -client
    option -x ""
    constructor args {
        $self configurelist $args
        lappend ::etest made [$options(-client) kind] $options(-x)
        $options(-client) bus subscribe $self <Ready> [list lappend ::etest ready]
    }
    destructor {
        lappend ::etest gone
        catch {$options(-client) bus unsubscribe $self}
    }
    method hello {a} { return "hi $a" }
    method describe {} { return described }
}

set common {-cleanup cleanup}
set ::H ""

# -- the entity's address, write --------------------------------------------------------

test entity-kind-and-jid {the handle's entity is a component whose -jid is the domain, made by new with no module of its own} {*}$common -body {
    mk
    list [$::E kind] [$::E cget -jid] [expr {[info commands $::E] ne ""}]
} -result {component comp.example.test 1}

test entity-write-defaults-from-and-refuses-spoofing {write sends with the domain as from when none is given, keeps an address at the domain, and refuses one elsewhere or a stanza without to} {*}$common -body {
    up
    $::E write [j message -to u@example.test -id w1]
    $::E write [j message -to u@example.test -from bot@comp.example.test/r -id w2]
    set a [got]; set b [got]
    list [attr $a from] [attr $b from] \
        [catch {$::E write [j message -to u@example.test -from u@example.test]} e1] \
        $::errorCode \
        [catch {$::E write [j message -id nobody]}]
} -result {comp.example.test bot@comp.example.test/r 1 {TACKY COMPONENT ARG} 1}

# -- iq: handlers and respond ---------------------------------------------------------------

test entity-iq-handler-and-respond {a module's handler gets the stanza alone, and respond answers it from the address asked, to the sender, with the payload} {*}$common -body {
    up
    set ::seen {}
    $::E iq handler get urn:test:e [list apply {{st} {
        lappend ::seen [dict get $st attrs id]
        $::E iq respond -for $st -payload [j pong -ns urn:test:e]
    }}]
    peer send-xml "<iq type='get' id='h1' from='u@example.test/r' to='bot@comp.example.test'><q xmlns='urn:test:e'/></iq>"
    set r [got]
    list $::seen [attr $r type] [attr $r id] [attr $r to] [attr $r from] \
        [dict get [lindex [dict get $r children] 0] tag]
} -result {h1 result h1 u@example.test/r bot@comp.example.test pong}

test entity-iq-respond-error-and-bare-result {respond -type error sends the error node given, and a result with no payload is bare} {*}$common -body {
    up
    $::E iq handler set urn:test:e [list apply {{st} {
        $::E iq respond -for $st -type error \
            -payload [::tacky::xmpp::fail::error_node not-allowed -text nope]
    }}]
    $::E iq handler get urn:test:e [list apply {{st} { $::E iq respond -for $st }}]
    peer send-xml "<iq type='set' id='r1' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    peer send-xml "<iq type='get' id='r2' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    set a [got]; set b [got]
    list [attr $a type] [condition $a] [dict get [::tacky::xmpp::stanza_error $a] text] \
        [attr $b type] [llength [dict get $b children]] \
        [catch {$::E iq respond -for $a -type weird}]
} -result {error {cancel not-allowed} nope result 0 1}

test entity-iq-unhandler {unhandler takes the route away: the next request is service-unavailable} {*}$common -body {
    up
    $::E iq handler get urn:test:e [list apply {{st} { $::E iq respond -for $st }}]
    $::E iq unhandler get urn:test:e
    peer send-xml "<iq type='get' id='u1' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    condition [got]
} -result {cancel service-unavailable}

test entity-iq-handler-addressing-stays-the-routers {a request to an address not at the domain is bad-request before the module's handler is reached} {*}$common -body {
    up
    set ::seen 0
    $::E iq handler get urn:test:e [list apply {{st} { incr ::seen }}]
    peer send-xml "<iq type='get' id='a1' from='u@example.test' to='other.example.test'><q xmlns='urn:test:e'/></iq>"
    list [condition [got]] $::seen
} -result {{modify bad-request} 0}

# -- the failure rule ------------------------------------------------------------------------

test entity-fail-answers-its-condition {::tacky::xmpp::fail raised from a module's handler is answered with its condition, type, text and application condition, with no error logged} {*}$common -body {
    up
    $::E iq handler get urn:test:e [list apply {{st} { ::tacky::xmpp::fail item-not-found -text "no such thing" }}]
    $::E iq handler set urn:test:e [list apply {{st} {
        ::tacky::xmpp::fail not-acceptable -type modify -app [j too-big -ns urn:test:app]
    }}]
    peer send-xml "<iq type='get' id='f1' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    peer send-xml "<iq type='set' id='f2' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    set a [got]; set b [got]
    settle 50
    set err [lindex [dict get $b children] 0]
    list [condition $a] [dict get [::tacky::xmpp::stanza_error $a] text] \
        [condition $b] [dict get [lindex [dict get $err children] end] tag] [llength [logs error]]
} -result {{cancel item-not-found} {no such thing} {modify not-acceptable} too-big 0}

test entity-fail-by-hand-and-the-component-fail {the errorcode raised by hand and the component's own fail are the same rule} {*}$common -body {
    up
    $::E iq handler get urn:test:e [list apply {{st} {
        return -code error -errorcode {TACKY XMPP FAIL forbidden auth {} {}} no
    }}]
    $::E iq handler set urn:test:e [list apply {{st} { tacky::xmpp::component fail conflict }}]
    peer send-xml "<iq type='get' id='b1' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    peer send-xml "<iq type='set' id='b2' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    list [condition [got]] [condition [got]] \
        [catch {tacky::xmpp::component fail conflict} m o] [lrange [dict get $o -errorcode] 0 3]
} -result {{auth forbidden} {cancel conflict} 1 {TACKY XMPP FAIL conflict}}

test entity-throw-is-internal-server-error-once {another throw is internal-server-error with the message logged, not sent; a handler that responded and then threw is not answered twice} {*}$common -body {
    up
    $::E iq handler get urn:test:e [list apply {{st} { error "secret detail 7" }}]
    $::E iq handler set urn:test:e [list apply {{st} { $::E iq respond -for $st; error late }}]
    peer send-xml "<iq type='get' id='t1' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    set a [got]
    peer send-xml "<iq type='set' id='t2' from='u@example.test' to='comp.example.test'><q xmlns='urn:test:e'/></iq>"
    set b [got]
    settle 50
    list [condition $a] [string match *secret* [dict get [::tacky::xmpp::stanza_error $a] text]] \
        [llength [lsearch -all [logs error] "*secret detail 7*"]] [attr $b type] [got 300]
} -result {{cancel internal-server-error} 0 1 result {}}

# -- iq: requests ------------------------------------------------------------------------------

test entity-iq-request-result-and-error {request sends the payload to J and returns the id; CB gets the answer stanza, a result or an error} {*}$common -body {
    up
    set ::answers {}
    set id [$::E iq request -type get -to u@example.test/r -payload [j q -ns urn:test:e] -command answered]
    set out [got]
    peer send-xml "<iq type='result' id='$id' from='u@example.test/r' to='comp.example.test'><a xmlns='urn:test:e'/></iq>"
    set r [answer]
    $::E iq request -type set -to u@example.test -id mine -payload [j q -ns urn:test:e] -command answered
    got
    peer send-xml "<iq type='error' id='mine' from='u@example.test' to='comp.example.test'><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
    set e [answer]
    list [expr {$id eq [attr $out id]}] [attr $out type] [attr $out from] \
        [dict get [lindex [dict get $out children] 0] ns] \
        [attr $r type] [dict get [lindex [dict get $r children] 0] tag] \
        [attr $e type] [dict get [::tacky::xmpp::stanza_error $e] condition]
} -result {1 get comp.example.test urn:test:e result a error item-not-found}

test entity-iq-request-without-to-asks-the-server {a request with no -to goes to the server, whose answer with no from counts} {*}$common -body {
    up
    set ::answers {}
    set id [$::E iq request -type get -payload [j q -ns urn:test:e] -command answered]
    set out [got]
    peer send-xml "<iq type='result' id='$id' to='comp.example.test'/>"
    list [attr $out to] [attr [answer] type]
} -result {example.test result}

test entity-iq-request-timeout-is-an-error-stanza {no answer in -timeout ms is a remote-server-timeout error stanza from J with the request's id, as the client's iq.tcl gives} {*}$common -body {
    up
    set ::answers {}
    set id [$::E iq request -type get -to u@example.test -payload [j q -ns urn:test:e] -command answered -timeout 100]
    set a [answer 2000]
    list [attr $a type] [expr {[attr $a id] eq $id}] [attr $a from] [condition $a] \
        [catch {$::E iq request -type get -to u@example.test -payload [j q -ns x] -timeout -1}] \
        [catch {$::E iq request -type result -to u@example.test -payload [j q -ns x]}]
} -result {error 1 u@example.test {wait remote-server-timeout} 1 1}

test entity-iq-request-at-the-streams-end {a request pending when the stream is closed gets the same error stanza; -timeout 0 has no timer of its own} {*}$common -body {
    up
    set ::answers {}
    $::E iq request -type get -to u@example.test -id z0 -payload [j q -ns urn:test:e] -command answered -timeout 0
    set timer [dict get [::tacky::xmpp::component::Dget $::H pending z0] timer]
    tacky::xmpp::component close $::H
    set a [answer]
    list $timer [attr $a id] [condition $a]
} -result {{} z0 {wait remote-server-timeout}}

# -- the bus, emit, log ---------------------------------------------------------------------------

test entity-bus-ready-and-disconnect {the bus has <Ready> when the stream is ready and <Disconnect> when the ready stream is closed, once} {*}$common -body {
    mk
    set ::bus {}
    $::E bus subscribe t <Ready> [list lappend ::bus ready]
    $::E bus subscribe t <Disconnect> [list lappend ::bus disconnect]
    tacky::xmpp::component connect $::H
    next ready
    tacky::xmpp::component close $::H
    tacky::xmpp::component close $::H
    settle 50
    set ::bus
} -result {ready disconnect}

test entity-bus-disconnect-when-the-stream-drops {a ready stream the server drops is <Disconnect> on the bus} {*}$common -body {
    up
    set ::bus {}
    $::E bus subscribe t <Disconnect> [list lappend ::bus disconnect]
    peer drop
    next error
    set ::bus
} -result {disconnect}

test entity-bus-message-and-presence-unless-a-host-handler-wins {a message and a presence no host handler takes are on the bus and still events; with a host message handler the bus does not see it} {*}$common -body {
    up
    set ::bus {}
    $::E bus subscribe t <Message> [list apply {{n} { lappend ::bus m:[dict get $n attrs id] }}]
    $::E bus subscribe t <Presence> [list apply {{n} { lappend ::bus p:[dict get $n attrs from] }}]
    peer send-xml "<message from='u@example.test' to='comp.example.test' id='m1'/>"
    peer send-xml "<presence from='u@example.test/r' to='comp.example.test'/>"
    set ev [next message]
    next presence
    tacky::xmpp::component handle $::H message [list apply {{h n} { lappend ::bus host:[dict get $n attrs id] }}]
    peer send-xml "<message from='u@example.test' to='comp.example.test' id='m2'/>"
    settle 200
    list $::bus [attr [dict get $ev node] id]
} -result {{m:m1 p:u@example.test/r host:m2} m1}

test entity-bus-subscriber-error-is-logged {a subscriber's error is logged at error and the stanza still reaches the host} {*}$common -body {
    up
    $::E bus subscribe t <Message> [list apply {{n} { error "bus boom" }}]
    peer send-xml "<message from='u@example.test' to='comp.example.test' id='m3'/>"
    set ev [next message]
    settle 50
    list [attr [dict get $ev node] id] [llength [lsearch -all [logs error] "*bus boom*"]]
} -result {m3 1}

test entity-emit-is-a-module-event-and-a-bus-event {emit gives the host {type module module M event E key value ..} and the bus M:E with the arguments} {*}$common -body {
    mk
    set ::bus {}
    $::E bus subscribe t adhoc:<Done> [list apply {{args} { lappend ::bus $args }}]
    $::E emit adhoc <Done> -node n1 -status completed
    set ev [next module]
    list $::bus [dict get $ev module] [dict get $ev event] [dict get $ev node] [dict get $ev status] \
        [catch {$::E emit adhoc <Done> -odd}]
} -result {{{-node n1 -status completed}} adhoc <Done> n1 completed 1}

test entity-log-is-a-log-event {log LEVEL TEXT is a log event; a level outside debug info warn error is a Tcl error} {*}$common -body {
    mk
    $::E log warn "careful"
    settle 20
    list [logs warn] [catch {$::E log loud x}]
} -result {careful 1}

# -- timers ------------------------------------------------------------------------------------------

test entity-after-and-cancel {after runs its script once at global level; cancel stops one; an error in one is logged} {*}$common -body {
    mk
    set ::fired {}
    $::E after 20 {lappend ::fired a}
    set t [$::E after 20 {lappend ::fired b}]
    $::E after 20 {error "timer boom"}
    $::E cancel $t
    $::E cancel no-such-token
    settle 100
    list $::fired [llength [lsearch -all [logs error] "*timer boom*"]]
} -result {a 1}

test entity-timers-go-with-destroy {destroy cancels the entity's timers: none is left in tacky::clock after info and none fires} {*}$common -body {
    mk
    set ::fired 0
    $::E after 100 {incr ::fired}
    $::E after 60000 {incr ::fired}
    set E $::E
    tacky::xmpp::component destroy $::H
    set left [lmap a [tacky::clock after info] {
        set s [lindex [tacky::clock after info $a] 0]
        if {[string match *entity* $s]} { set s } else continue
    }]
    settle 200
    list $left $::fired [info commands $E]
} -result {{} 0 {}}

# -- modules -----------------------------------------------------------------------------------------

test entity-load-a-module {LoadModule makes tacky_NAME once with -client the entity and the options; the entity reaches it as a method, `info` its describe; a second load returns it as it is} {*}$common -body {
    mk
    set ::etest {}
    set m [::tacky::xmpp::component::LoadModule $::H etest -x 7]
    set again [::tacky::xmpp::component::LoadModule $::H etest -x 8]
    list $::etest [expr {$m eq $again}] [$::E etest hello you] [$::E etest info] [lrange [$::E modules] end-[expr {[llength [lsearch -all [$::E modules] etest]] - 1}] end] \
        [catch {$::E nosuch x}] [catch {::tacky::xmpp::component::LoadModule $::H no_such_module}]
} -result {{made component 7} 1 {hi you} described etest 1 1}

test entity-a-module-hears-the-bus-and-goes-with-destroy {a loaded module hears the entity's <Ready>, and destroy destroys it before the handle goes} {*}$common -body {
    set ::etest {}
    up
    ::tacky::xmpp::component::LoadModule $::H etest
    tacky::xmpp::component close $::H
    tacky::xmpp::component connect $::H
    next ready
    set E $::E
    tacky::xmpp::component destroy $::H
    list $::etest [info commands $E.etest]
} -result {{made component {} ready gone} {}}

test entity-a-part-that-fails-takes-the-handle {a part whose New fails makes new fail with its error, and the handle, its entity and the modules the part loaded are gone} -body {
    set ::etest {}
    namespace eval ::tacky::xmpp::component::zzpart {}
    proc ::tacky::xmpp::component::zzpart::New {H} {
        set ::zzH $H
        ::tacky::xmpp::component::LoadModule $H etest -x z
        error "the part refused"
    }
    set saved $::tacky::xmpp::component::Parts
    lappend ::tacky::xmpp::component::Parts zzpart
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    try {
        set code [catch {tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
            -port [peer port] -command onEvent} msg]
    } finally {
        set ::tacky::xmpp::component::Parts $saved
        namespace delete ::tacky::xmpp::component::zzpart
        peer destroy
    }
    list $code $msg $::etest [::tacky::xmpp::component::Exists $::zzH] \
        [info commands ::tacky::xmpp::component::entity::$::zzH*]
} -result {1 {the part refused} {made component z gone} 0 {}}

# -- the rule itself ---------------------------------------------------------------------------------

test entity-fail-checks-its-arguments {fail raises the rule's errorcode with the condition's own type by default, its text as the message; a condition outside RFC 6120, a type outside its five and an odd option are TACKY XMPP ARG} -body {
    catch {::tacky::xmpp::fail service-unavailable} m1 o1
    catch {::tacky::xmpp::fail bad-request -type cancel -text "why"} m2 o2
    list $m1 [dict get $o1 -errorcode] $m2 [dict get $o2 -errorcode] \
        [catch {::tacky::xmpp::fail nope} m3 o3] [dict get $o3 -errorcode] \
        [catch {::tacky::xmpp::fail gone -type sometimes}] \
        [catch {::tacky::xmpp::fail gone -text}] \
        [catch {::tacky::xmpp::fail gone -app notanode}]
} -result {service-unavailable {TACKY XMPP FAIL service-unavailable cancel {} {}} why {TACKY XMPP FAIL bad-request cancel why {}} 1 {TACKY XMPP ARG} 1 1 1}

test entity-stanza-error-reads-an-answer {stanza_error gives the condition (in the stanzas namespace, or the first child of a sender that left it off), the type and the text; unknown for none} -body {
    set NS urn:ietf:params:xml:ns:xmpp-stanzas
    set a [j iq -type error { j error -type wait { j text -ns $NS -body later; j resource-constraint -ns $NS } }]
    set b [j iq -type error { j error -type cancel { j gone } }]
    set c [j iq -type result]
    list [::tacky::xmpp::stanza_error $a] [dict get [::tacky::xmpp::stanza_error $b] condition] \
        [dict get [::tacky::xmpp::stanza_error $c] condition]
} -result {{condition resource-constraint type wait text later} gone unknown}

# -- the client's side: iq.tcl's failure rule -----------------------------------------------------

proc iqSent {stanza} { lappend ::iqSent $stanza }
set iqcommon {-setup {
    set ::iqSent {}
    iq .iq -send-command iqSent -own-jid-command {return user@example.org/res}
} -cleanup {
    .iq destroy
}}

test entity-client-iq-fail-answers-its-condition {a client handler raising ::tacky::xmpp::fail is answered with that error and raises nothing further} {*}$iqcommon -body {
    .iq handler get urn:test:e {apply {{st} { ::tacky::xmpp::fail item-not-found -text gone -app [j nope -ns urn:test:app] }}}
    set code [catch {.iq feed [j iq -type get -id 1 -from peer@example.org/r { j q -ns urn:test:e }]}]
    set r [lindex $::iqSent 0]
    set err [lindex [dict get $r children] 0]
    list $code [llength $::iqSent] [xsearch $r -get {@type @id @to}] [condition $r] \
        [dict get [::tacky::xmpp::stanza_error $r] text] [dict get [lindex [dict get $err children] end] tag]
} -result {0 1 {error 1 peer@example.org/r} {cancel item-not-found} gone nope}

test entity-client-iq-throw-is-internal-server-error-and-raised {another throw is answered internal-server-error and still raised to feed's caller, as before the rule} {*}$iqcommon -body {
    .iq handler get urn:test:e {apply {{st} { error "client boom" }}}
    set code [catch {.iq feed [j iq -type get -id 2 -from peer@example.org { j q -ns urn:test:e }]} msg]
    list $code $msg [llength $::iqSent] [condition [lindex $::iqSent 0]]
} -result {1 {client boom} 1 {cancel internal-server-error}}

test entity-client-iq-answered-then-threw-is-not-answered-twice {a client handler that responded and then failed sends one answer, its own} {*}$iqcommon -body {
    .iq handler get urn:test:e {apply {{st} { .iq respond -for $st; ::tacky::xmpp::fail conflict }}}
    .iq handler set urn:test:e {apply {{st} { .iq respond -for $st; error late }}}
    .iq feed [j iq -type get -id 3 -from peer@example.org { j q -ns urn:test:e }]
    catch {.iq feed [j iq -type set -id 4 -from peer@example.org { j q -ns urn:test:e }]}
    lmap s $::iqSent { xsearch $s -get @type }
} -result {result result}

test entity-client-iq-plain-handler-unchanged {a handler that returns normally sends nothing of the rule's} {*}$iqcommon -body {
    .iq handler get urn:test:e {apply {{st} { return ok }}}
    .iq feed [j iq -type get -id 5 -from peer@example.org { j q -ns urn:test:e }]
    llength $::iqSent
} -result {0}

# -- the client's side: tacky_client as an entity ------------------------------------------------

set ccommon [tacky_env -capture-emit 1 -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

test entity-client-kind-and-jid {tacky_client is the client kind of entity, its -jid the account's} {*}$ccommon -body {
    list [c kind] [c cget -jid]
} -result {client user@test.example.com}

test entity-client-after-cancel-and-destroy {the client's after runs its script once, cancel stops one, an error in one is logged not raised, and destroy cancels the rest} {*}$ccommon -body {
    set ::fired {}
    c after 10 {lappend ::fired a}
    set t [c after 10 {lappend ::fired b}]
    c after 10 {error "client timer boom"}
    c cancel $t
    c cancel bogus
    settle 80
    c after 60000 {lappend ::fired late}
    set before [llength [lmap a [tacky::clock after info] { if {[string match *FireTimer* [lindex [tacky::clock after info $a] 0]]} { set a } else continue }]]
    c destroy
    set after_ [llength [lmap a [tacky::clock after info] { if {[string match *FireTimer* [lindex [tacky::clock after info $a] 0]]} { set a } else continue }]]
    tacky_client c -host test.example.com -port 5222 -username user -password pass -resource res
    list $::fired $before $after_
} -result {a 1 0}

test entity-client-log {log takes debug info warn error and refuses the rest} {*}$ccommon -body {
    list [catch {c log debug "a debug line"}] [catch {c log warn "a warning"}] [catch {c log loud x}]
} -result {0 0 1}

test entity-client-bus-message-and-presence {the client's bus has <Message> (a carbon unwrapped) and <Presence> for inbound stanzas, a subscriber's error logged and the chain going on} {*}$ccommon -body {
    set ::bus {}
    c bus subscribe t <Message> {apply {{n} { lappend ::bus m:[dict get $n attrs id]:[c IsCarbon] }}}
    c bus subscribe t <Presence> {apply {{n} { lappend ::bus p:[dict get $n attrs from] }}}
    c bus subscribe u <Message> {apply {{n} { error "sub boom" }}}
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    c.conn feed [j message -from peer@example.org/r -to user@test.example.com/res -id m1 { j body -body hi }]
    c.conn feed [j message -from user@test.example.com -to user@test.example.com/res -id wrap {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -from user@test.example.com/other -to peer@example.org -id m2 { j body -body yo }
            }
        }
    }]
    c.conn feed [j presence -from peer@example.org/r -to user@test.example.com/res]
    set ::bus
} -result {m:m1: m:m2:sent p:peer@example.org/r}
