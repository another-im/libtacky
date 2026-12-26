# Two instances of one component (tacky/xmpp/services/component, its lease.tcl)
# against a real server: two handles for the rig's component domain
# (helpers.tcl: server_component), each answering a private iq with its own
# name. Without a lease ejabberd lets both on and shares the domain's
# traffic between them (its router keeps a route per stream), and Prosody
# refuses the second stream with conflict; under a
# lease over one SQLite file only the holder is connected, the standby dials
# nothing, and once the holder lets go the standby takes the connection: a
# user's iq to the domain is answered by exactly one of them before and
# after the switch.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::xmpp::component::lease

namespace eval ::test::component_lease_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable NS "https://ns.another.im/test/who"
    variable Events {}
    variable LeaseEvents {}
    variable Handles {}
    variable Leases {}
    variable _n 0

    proc onEvent {h ev} {
        variable Events
        lappend Events [list $h $ev]
        set [namespace current]::tick 1
    }
    proc onLease {l ev info} {
        variable LeaseEvents
        lappend LeaseEvents [list $l $ev]
        set [namespace current]::tick 1
    }

    # Turn the event loop until the expression COND (in the caller's
    # scope) is true, or MS ms went by; its last value.
    proc until {cond {ms 10000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![set v [uplevel 1 [list expr $cond]]] && [clock milliseconds] < $end} {
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        return $v
    }
    proc pause {ms} {
        set v [namespace current]::_pause
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc who {name h req} {
        variable NS
        tacky::xmpp::component reply $h $req [j who -ns $NS -name $name]
    }

    # A handle for the rig's component domain answering `who` with NAME.
    proc instance {name args} {
        variable Handles
        variable NS
        set c [server_component]
        set h [tacky::xmpp::component new -domain [dict get $c domain] \
            -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
            -backoff {500} -command [namespace current]::onEvent {*}$args]
        tacky::xmpp::component handle $h iq get $NS [list [namespace current]::who $name]
        lappend Handles $h
        return $h
    }

    proc ready {h} { dict get [tacky::xmpp::component status $h] ready }

    # Ask the domain `who` N times from the user; the names answering, in
    # order ("error:COND" for an error, "timeout" for none).
    proc ask {n} {
        variable ROMEO
        variable NS
        variable TIMEOUT
        set out {}
        for {set i 0} {$i < $n} {incr i} {
            set var [namespace current]::_who[incr [namespace current]::_n]
            set $var ""
            [tacky client $ROMEO] iq request -type get -to $::test::server::COMPONENT_DOMAIN \
                -payload [j who -ns $NS] \
                -command [list apply {{var stanza} { set $var $stanza }} $var]
            if {[catch {wait_var $var $TIMEOUT}]} { lappend out timeout; continue }
            set s [set $var]
            if {[xsearch $s -get @type] eq "result"} {
                lappend out [xsearch $s who -get @name]
            } else {
                lappend out error:[dict get [::tacky::xmpp::stanza_error $s] condition]
            }
            unset $var
        }
        return $out
    }

    proc bringUp {} {
        variable ROMEO
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        }
    }

    proc cleanup {} {
        variable Handles
        variable Leases
        variable Events
        variable LeaseEvents
        foreach l $Leases { catch {tacky::xmpp::component::lease destroy $l} }
        foreach h $Handles { catch {tacky::xmpp::component destroy $h} }
        set Leases {}
        set Handles {}
        set Events {}
        set LeaseEvents {}
        catch {tacky destroy}
        # The server lets go of the closed streams before the next case dials.
        pause 1500
    }

    set common {
        -constraints withServer
        -setup { ::test::component_lease_int::bringUp }
        -cleanup { ::test::component_lease_int::cleanup }
    }

    # What the server does with a second stream for a connected component
    # domain. ejabberd (ejabberd_service, ejabberd_router) accepts it and
    # adds a route, so both instances are ready and the domain's stanzas are
    # shared between them, each iq answered once, by one or the other.
    # Prosody refuses the second stream with `conflict` (mod_component).
    test component-lease-int-a-second-stream-for-the-domain-on-ejabberd-shares-the-traffic \
        {two handles for the same domain without a lease: on ejabberd both are ready, and twenty iqs from a user are each answered exactly once, by both of them between them} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { ::test::component_lease_int::bringUp } \
        -cleanup { ::test::component_lease_int::cleanup } \
        -body {
            set a [instance A]
            set b [instance B]
            tacky::xmpp::component connect $a
            until {[ready $a]}
            tacky::xmpp::component connect $b
            until {[ready $b]}
            set got [ask 20]
            list [ready $a] [ready $b] [llength $got] \
                [lsort -unique $got]
        } -result {1 1 20 {A B}}

    test component-lease-int-a-second-stream-for-the-domain-on-prosody-is-refused-conflict \
        {two handles for the same domain without a lease: on Prosody (and MongooseIM) the second is refused with the stream error conflict while the first holds the domain, and every iq is the first's} \
        -constraints {withServer notEjabberd notOpenfire} \
        -setup { ::test::component_lease_int::bringUp } \
        -cleanup { ::test::component_lease_int::cleanup } \
        -body {
            variable Events
            set a [instance A]
            set b [instance B -reconnect 0]
            tacky::xmpp::component connect $a
            until {[ready $a]}
            set from [llength $Events]
            tacky::xmpp::component connect $b
            until {[llength [lsearch -all -index 0 [lrange $Events $from end] $b]] > 0
                && [dict get [tacky::xmpp::component status $b] state] eq "disconnected"}
            set err ""
            foreach e [lrange $Events $from end] {
                lassign $e h ev
                if {$h eq $b && [dict get $ev type] eq "error"} { set err [dict get $ev condition] }
            }
            list [ready $a] [ready $b] $err [lsort -unique [ask 5]]
        } -result {1 0 conflict A}

    test component-lease-int-only-the-holder-is-connected-and-the-standby-takes-over \
        {two standby handles under one lease on a shared SQLite file: the holder alone is connected and answers every iq, the standby never dials; when the holder releases, the standby acquires, connects and answers every iq after the switch} \
        {*}$common \
        -body {
            variable Events
            variable Leases
            variable LeaseEvents
            set db [file join [makeDirectory component-lease] lease-[pid]-[clock milliseconds].db]
            set a [instance A -standby 1]
            set b [instance B -standby 1]
            set la [tacky::xmpp::component::lease new -holder A -handle $a -ttl 3000 -renew 1000 \
                -command [namespace current]::onLease \
                -backend [tacky::xmpp::component::lease sqlite $db -name $::test::server::COMPONENT_DOMAIN]]
            set lb [tacky::xmpp::component::lease new -holder B -handle $b -ttl 3000 -renew 1000 \
                -command [namespace current]::onLease \
                -backend [tacky::xmpp::component::lease sqlite $db -name $::test::server::COMPONENT_DOMAIN]]
            lappend Leases $la $lb
            tacky::xmpp::component::lease start $la
            until {[ready $a]}
            tacky::xmpp::component::lease start $lb
            until {[llength [lsearch -all -exact -index 1 $LeaseEvents <Standby>]] > 0}
            set before [ask 10]
            pause 2500
            set bDials [llength [lmap e $Events {
                lassign $e h ev
                if {$h ne $b || [dict get $ev type] ne "state" || [dict get $ev state] ne "connecting"} continue
                set e
            }]]
            set standby [list [dict get [tacky::xmpp::component status $b] state] $bDials \
                [dict get [tacky::xmpp::component::lease status $lb] state]]
            tacky::xmpp::component::lease release $la
            until {[ready $b]}
            set states [list [dict get [tacky::xmpp::component status $a] state] \
                [dict get [tacky::xmpp::component::lease status $lb] state]]
            # The server may still hold the old stream's route an instant.
            pause 500
            set after [ask 10]
            list [lsort -unique $before] [llength $before] $standby $states \
                [lsort -unique $after] [llength $after] [lmap e $LeaseEvents { lindex $e 1 }]
        } -result {A 10 {standby 0 standby} {standby active} B 10 {<Acquired> <Standby> <Lost> <Acquired>}}
}
