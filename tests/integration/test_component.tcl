# The XEP-0114 component host (tacky/xmpp/services/component, tacky::xmpp::component)
# against a real server: the rig's external component listener
# (tests/servers/_lib.sh: component.example.local on XMPP_COMPONENT_PORT with
# XMPP_COMPONENT_SECRET; helpers.tcl: server_component) takes the component,
# and a rig user talks to it through the server -- disco#info answered from
# the registered identity, a two-stage ad-hoc command run with tacky/xmpp/client's
# adhoc client, a message echoed back with the roles swapped -- while the
# component asks the server something of its own. A wrong secret is refused
# by the server and the component stops (error fatal 1, no second dial).
#
# One component serves the whole suite: it is connected on the first test
# that needs it and destroyed at the end of the file, so no test's teardown
# races the next one's handshake for the domain (a server that still holds
# the old stream would refuse the new one with conflict).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::test::component_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    # The component's JID the user talks to, and the command it offers.
    variable BOT "bot@$::test::server::COMPONENT_DOMAIN"
    variable NODE "https://ns.another.im/test/greet"

    # The suite's component: its handle ("" until the first test brings it
    # up), and every event it has emitted, in order.
    variable C ""
    variable Events {}

    variable _awaitCounter 0

    # -- the component side -----------------------------------------------------

    proc onEvent {h ev} {
        variable Events
        lappend Events [list $h $ev]
        set [namespace current]::tick 1
    }

    # The next event of TYPE from handle H after index FROM, or "" within
    # the suite's budget; sets the caller's `at` to the index after it.
    proc nextEvent {h type from {timeout ""}} {
        variable Events
        variable TIMEOUT
        if {$timeout eq ""} { set timeout $TIMEOUT }
        set end [expr {[clock milliseconds] + $timeout}]
        while 1 {
            for {set i $from} {$i < [llength $Events]} {incr i} {
                lassign [lindex $Events $i] eh ev
                if {$eh eq $h && [dict get $ev type] eq $type} {
                    uplevel 1 [list set at [expr {$i + 1}]]
                    return $ev
                }
            }
            set left [expr {$end - [clock milliseconds]}]
            if {$left <= 0} { return "" }
            set tid [after [expr {min($left, 50)}] [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    # The two-stage greeting: a form asking for a name, then a note with
    # the greeting. The first stage's state comes back with the second, which
    # refuses to greet without it.
    proc greet {h req} {
        if {[dict get $req action] eq "cancel"} {
            return [dict create status canceled]
        }
        if {[dict get $req first]} {
            set form [dict create type form title "Greeting" instructions "Who are you?" \
                fields [list [dict create var name type text-single label "Your name" \
                    required 1 desc "" value {}]]]
            return [dict create status executing form $form actions {complete} \
                default complete notes {} state asked]
        }
        if {[dict get $req state] ne "asked"} {
            tacky::xmpp::component fail bad-request -text "the first stage's state did not come back"
        }
        set values [dict get $req values]
        set name [expr {[dict exists $values name] ? [lindex [dict get $values name] 0] : ""}]
        return [dict create status completed form "" \
            notes [list [dict create type info text "Hello, $name"]] state done]
    }

    # A message to the component comes back from the address it was sent
    # to, to its sender, with the same body.
    proc echo {h node} {
        set from [dict get $node attrs from]
        set to [dict get $node attrs to]
        set body [xsearch $node body -get body]
        if {$body eq ""} return
        tacky::xmpp::component send $h [j message -to $from -from $to -type chat \
            -id echo-[clock microseconds] { j body -body "echo: $body" }]
    }

    proc componentUp {} {
        variable C
        variable Events
        variable NODE
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name "Tacky test component" -backoff {500} \
                -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity component generic -name "Tacky test component"
            tacky::xmpp::component adhoc $C command $NODE -name "Greet me" \
                -command [namespace current]::greet
            tacky::xmpp::component handle $C message [namespace current]::echo
        }
        set from [llength $Events]
        tacky::xmpp::component connect $C
        if {[nextEvent $C ready $from] eq ""} {
            error "the component never became ready: [lrange $Events $from end]"
        }
    }

    proc componentDown {} {
        variable C
        if {$C eq ""} return
        catch {tacky::xmpp::component destroy $C}
        set C ""
    }

    # -- the user side ------------------------------------------------------------

    proc bringUp {} {
        variable HOST
        variable ROMEO
        componentUp
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # Call one of the client's callback commands (`-command`/`-onerror`)
    # and wait for whichever answers; {ok VALUE} or {error TEXT}.
    proc ask {script} {
        variable TIMEOUT
        set var [namespace current]::_ask_[incr [namespace current]::_awaitCounter]
        set $var ""
        set ok [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var]
        set err [list apply {{var args} { set $var [list error [lindex $args 0]] }} $var]
        uplevel 1 [string map [list %OK [list $ok] %ERR [list $err]] $script]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]
        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""
        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }
        tacky unlisten $tag
        return [set $var]
    }

    set common {
        -constraints withServer
        -setup { ::test::component_int::bringUp }
        -cleanup { ::test::component_int::cleanup }
    }

    test component-int-the-component-is-ready-as-its-domain \
        {the component is ready on the rig's listener as component.example.local, and its server is example.local} \
        {*}$common \
        -body {
            variable C
            set st [tacky::xmpp::component status $C]
            list [dict get $st state] [dict get $st ready] [dict get $st domain] [dict get $st server]
        } -result [list connected 1 $::test::server::COMPONENT_DOMAIN example.local]

    test component-int-a-user-discovers-the-registered-identity \
        {a user's disco#info to component.example.local, routed by the server, is answered with the identity the component registered} \
        {*}$common \
        -body {
            variable ROMEO
            lassign [ask {
                [tacky client $ROMEO] disco info -jid $::test::server::COMPONENT_DOMAIN -command %OK -onerror %ERR
            }] how info
            if {$how ne "ok"} { error "disco#info was refused: $info" }
            set ids [lmap i [dict get $info identities] {
                list [dict get $i category] [dict get $i type] [dict get $i name]
            }]
            list $ids [expr {"http://jabber.org/protocol/disco#info" in [dict get $info features]}] \
                [expr {"http://jabber.org/protocol/commands" in [dict get $info features]}]
        } -result {{{component generic {Tacky test component}}} 1 1}

    test component-int-a-user-runs-a-two-stage-command \
        {a user lists the component's commands and runs the two-stage one through tacky/xmpp/client's adhoc client: a form, then the greeting with the name the form carried} \
        {*}$common \
        -body {
            variable ROMEO
            variable NODE
            lassign [ask {
                [tacky client $ROMEO] adhoc list -jid $::test::server::COMPONENT_DOMAIN -command %OK -onerror %ERR
            }] how list
            if {$how ne "ok"} { error "the command list was refused: $list" }
            set listed [lmap c $list { list [dict get $c node] [dict get $c name] }]
            lassign [ask {
                [tacky client $ROMEO] adhoc execute -jid $::test::server::COMPONENT_DOMAIN -node $NODE \
                    -command %OK -onerror %ERR
            }] how first
            if {$how ne "ok"} { error "the first stage was refused: $first" }
            set fields [lmap f [dict get [dict get $first form] fields] { dict get $f var }]
            lassign [ask {
                [tacky client $ROMEO] adhoc execute -jid $::test::server::COMPONENT_DOMAIN -node $NODE \
                    -sessionid [dict get $first sessionid] -action complete \
                    -values {name Romeo} -command %OK -onerror %ERR
            }] how last
            if {$how ne "ok"} { error "the second stage was refused: $last" }
            list $listed [dict get $first status] $fields [dict get $first actions] \
                [dict get $last status] [lmap n [dict get $last notes] { dict get $n text }] \
                [expr {[dict get $last sessionid] eq [dict get $first sessionid]}]
        } -result {{{https://ns.another.im/test/greet {Greet me}}} executing name complete completed {{Hello, Romeo}} 1}

    test component-int-a-message-is-echoed-back-to-the-user \
        {a message from a user to bot@component.example.local reaches the component, which answers from that address, and the answer arrives at the user} \
        {*}$common \
        -body {
            variable ROMEO
            variable BOT
            set body "ping [clock microseconds]"
            set ev [awaitEvent message <New> -acc $ROMEO -jid $BOT {
                [tacky client $ROMEO] conn writeImmediate [j message -to $BOT -type chat \
                    -id m[clock microseconds] { j body -body $body }]
            }]
            list [dict get $ev -jid] [expr {[::test::helpers::msgText [dict get $ev -message]] eq "echo: $body"}]
        } -result [list bot@$::test::server::COMPONENT_DOMAIN 1]

    test component-int-the-component-asks-the-server \
        {a request from the component to the server domain (disco#info) is answered with a result} \
        {*}$common \
        -body {
            variable C
            variable TIMEOUT
            set var [namespace current]::_req
            set $var ""
            tacky::xmpp::component request $C [j iq -type get -to example.local {
                j query -ns http://jabber.org/protocol/disco#info
            }] -command [list apply {{var r} { set $var $r }} $var]
            wait_var $var $TIMEOUT
            set r [set $var]
            list [dict get $r ok] [xsearch [dict get $r node] -get @from] \
                [expr {[llength [xsearch [dict get $r node] query identity]] > 0}]
        } -result {1 example.local 1}

    # On Openfire with a domain nobody holds: it looks at the domain before
    # the secret, and with the suite's component on it, it answers a header
    # with no id and closes, with no stream error (raw socket on
    # main's, 2026-12-25), so the client sees a bare close and dials again as it
    # should: the domain is free once the other's link is gone.
    test component-int-a-wrong-secret-is-fatal-and-not-redialled \
        {the server refuses a component with the wrong secret: error fatal 1 with not-authorized, then disconnected, and no second dial} \
        -constraints withServer \
        -body {
            variable Events
            set c [server_component]
            if {$::env(TACKY_SERVER) eq "openfire"} { dict set c domain wrong-secret.example.local }
            set bad [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret not-the-secret -host [server_address] -port [dict get $c port] \
                -backoff {200} -command [namespace current]::onEvent]
            try {
                set from [llength $Events]
                tacky::xmpp::component connect $bad
                set e [nextEvent $bad error $from]
                set d [nextEvent $bad disconnected $from]
                # Five backoffs' worth: a redial would say connecting again.
                set pause [namespace current]::_pause
                set $pause 0
                after 1000 [list set $pause 1]
                vwait $pause
                set dials 0
                foreach x [lrange $Events $from end] {
                    lassign $x h ev
                    if {$h eq $bad && [dict get $ev type] eq "state"
                        && [dict get $ev state] eq "connecting"} { incr dials }
                }
                list [dict get $e fatal] [dict get $e condition] [expr {$d ne ""}] $dials \
                    [dict get [tacky::xmpp::component status $bad] state]
            } finally {
                tacky::xmpp::component destroy $bad
            }
        } -result {1 not-authorized 1 1 disconnected}

    componentDown

    # -- several addresses: two relays to the rig's one listener ------------------

    # A relay NAME on a loopback port of its own to HOST:PORT; Relay(NAME)
    # holds its port, `cut` closes it with everything through it, as a node
    # that goes away.
    variable Relay
    array set Relay {}
    proc relay {name host port} {
        variable Relay
        set l [socket -server [list [namespace current]::relayTake $name $host $port] -myaddr 127.0.0.1 0]
        set Relay($name,socks) [list $l]
        set Relay($name) [lindex [fconfigure $l -sockname] 2]
    }
    proc relayTake {name host port sock args} {
        variable Relay
        set out [socket $host $port]
        lappend Relay($name,socks) $sock $out
        foreach {a b} [list $sock $out $out $sock] {
            fconfigure $a -blocking 0 -translation binary -buffering none
            fileevent $a readable [list [namespace current]::relayPump $a $b]
        }
    }
    proc relayPump {a b} {
        if {[catch { puts -nonewline $b [read $a] }] || [catch {eof $a} e] || $e} {
            catch {close $a}
            catch {close $b}
        }
    }
    proc cut {name} {
        variable Relay
        foreach s $Relay($name,socks) { catch {close $s} }
        set Relay($name,socks) {}
    }

    test component-int-several-addresses-fail-over \
        {with two addresses the first is used; when it goes, the component is ready at the other without the first being waited for, and the wrong secret at a list is still fatal at once} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Events
            variable Relay
            set c [server_component]
            relay a [server_address] [dict get $c port]
            relay b [server_address] [dict get $c port]
            set hosts [list 127.0.0.1:$Relay(a) 127.0.0.1:$Relay(b)]
            set opts [list -domain [dict get $c domain] -host $hosts -backoff {500} \
                -command [namespace current]::onEvent]
            set from [llength $Events]
            set H [tacky::xmpp::component new -secret [dict get $c secret] {*}$opts]
            set bad ""
            try {
                tacky::xmpp::component connect $H
                set out [list [expr {[nextEvent $H ready $from] ne ""}] \
                    [expr {[dict get [tacky::xmpp::component status $H] address port] == $Relay(a)}]]
                set from [llength $Events]
                cut a
                lappend out [expr {[nextEvent $H ready $from] ne ""}] \
                    [expr {[dict get [tacky::xmpp::component status $H] address port] == $Relay(b)}]
                tacky::xmpp::component destroy $H
                set H ""
                # Openfire closes a second stream for a domain still held
                # with no word (the case above): the first one gone by then.
                if {$::env(TACKY_SERVER) eq "openfire"} {
                    after 1000 {set ::test::component_int::_gone 1}
                    vwait ::test::component_int::_gone
                }
                set from [llength $Events]
                set bad [tacky::xmpp::component new -secret not-the-secret {*}$opts]
                tacky::xmpp::component connect $bad
                set e1 [nextEvent $bad error $from]
                set e2 [nextEvent $bad error $at]
                lappend out [dict get $e1 fatal] [dict get $e2 fatal] [dict get $e2 condition]
            } finally {
                foreach h [list $H $bad] { catch {tacky::xmpp::component destroy $h} }
                cut a
                cut b
            }
        } -result {1 1 1 1 0 1 not-authorized}
}
