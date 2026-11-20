# Tests for tacky_extdisco (XEP-0215): credentials, expiry and the cache
# below; first, a server that never answers resolves
# the fetch with no ICE servers once the module's own timer runs out, and a
# late answer is then dropped.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set extdisco_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    set ::ed_savedTimeout $::tacky_extdisco::TIMEOUT_MS
    set ::tacky_extdisco::TIMEOUT_MS 30
    set ::ed_got {}
} -extra-cleanup {
    set ::tacky_extdisco::TIMEOUT_MS $::ed_savedTimeout
    unset -nocomplain ::ed_savedTimeout ::ed_got
}]

proc ed_wait {script {ms 2000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]] && [clock milliseconds] < $end} {
        set ::_ed_tick 0
        after 10 {set ::_ed_tick 1}
        vwait ::_ed_tick
    }
    uplevel 1 [list expr $script]
}

test extdisco-timeout-resolves-empty {a fetch the server never answers resolves once, with no servers} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got [list servers $s] }}}
        set req [lindex [c.conn get_written] end]
        set done [ed_wait {[llength $::ed_got] > 0}]
        list [xsearch $req -get @to] [llength [xsearch $req services -ns urn:xmpp:extdisco:2]] \
             $done $::ed_got
    } -result {test.example.com 1 1 {{servers {}}}}

test extdisco-late-answer-after-timeout-dropped {an answer arriving after the timeout does not call back a second time} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_wait {[llength $::ed_got] > 0}
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $req -get @id] {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -host stun.example.com -port 3478
            }
        }]
        set ::ed_got
    } -result {{}}

test extdisco-answer-before-timeout-wins {an answer in time resolves with its servers and the timer stays quiet} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $req -get @id] {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -host stun.example.com -port 3478
            }
        }]
        # Past the timer: it must not add an empty second answer.
        ed_wait 0 100
        set ::ed_got
    } -result {stun:stun.example.com:3478}

test extdisco-a-service-without-a-port-is-at-its-types-default \
    {XEP-0215 only recommends a port: a stun or turn service without one is handed out at 3478, a stuns or turns one at 5349, its transport kept; a port that is not one still leaves the service out} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $req -get @id] {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -host stun.example.com
                j service -type turn -host turn.example.com -transport udp -username u -password p
                j service -type turns -host turn.example.com -transport tcp -username u -password p
                j service -type stuns -host stun.example.com
                j service -type stun -host bad.example.com -port x
            }
        }]
        lindex $::ed_got 0
    } -result {stun:stun.example.com:3478 turn:u:p@turn.example.com:3478?transport=udp turns:u:p@turn.example.com:5349?transport=tcp stuns:stun.example.com:5349}

# -- Credentials (XEP-0215 §3.3), expiry and the cache --

proc ed_services {req script} {
    c.conn feed [j iq -type result -from test.example.com -id [xsearch $req -get @id] [list \
        j services -ns urn:xmpp:extdisco:2 $script]]
}

proc ed_stamp {secondsFromNow} {
    clock format [expr {[clock seconds] + $secondsFromNow}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

test extdisco-restricted-service-gets-credentials {a restricted service listed without credentials has them asked for, and the fetch answers once they are in} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_services $req {
            j service -type stun -host stun.example.com -port 3478
            j service -type turn -host turn.example.com -port 3478 -transport udp -restricted true
        }
        set creq [lindex [c.conn get_written] end]
        set before $::ed_got
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $creq -get @id] {
            j credentials -ns urn:xmpp:extdisco:2 {
                j service -type turn -host turn.example.com -username u1 -password p1 \
                    -expires [ed_stamp 3600]
            }
        }]
        list $before [xsearch $creq credentials service -get {@host @type @port}] $::ed_got
    } -result {{} {turn.example.com turn 3478} {{stun:stun.example.com:3478 turn:u1:p1@turn.example.com:3478?transport=udp}}}

test extdisco-credentials-refused-leaves-the-service-out {a restricted service whose credentials are refused is left out, the others kept} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_services $req {
            j service -type stun -host stun.example.com -port 3478
            j service -type turn -host turn.example.com -port 3478 -restricted 1
        }
        set creq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -from test.example.com -id [xsearch $creq -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set ::ed_got
    } -result {stun:stun.example.com:3478}

test extdisco-expired-credentials-are-left-out {a service whose credentials' expires has passed is not handed out} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_services $req [list j service -type turn -host turn.example.com -port 3478 \
            -username u -password p -expires [ed_stamp -60]]
        set ::ed_got
    } -result {{}}

test extdisco-answer-kept-until-expiry {a second fetch before the credentials expire is answered from the cache, without asking; past expiry, or after a fresh stream, it asks again} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_services $req [list j service -type turn -host turn.example.com -port 3478 \
            -username u -password p -expires [ed_stamp 3600]]
        set n [llength [c.conn get_written]]
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set cached [expr {[llength [c.conn get_written]] == $n}]
        c bus publish <Ready>
        c.conn clear
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        list $cached [llength $::ed_got] [lindex $::ed_got 0] \
            [llength [xsearch [lindex [c.conn get_written] end] services -ns urn:xmpp:extdisco:2]]
    } -result {1 2 turn:u:p@turn.example.com:3478 1}

test extdisco-credentials-without-expires-are-not-kept {credentials with no expires are asked for again on every fetch} \
    {*}$extdisco_common \
    -body {
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        set req [lindex [c.conn get_written] end]
        ed_services $req {
            j service -type turn -host turn.example.com -port 3478 -username u -password p
        }
        c.conn clear
        c extdisco fetch -command {apply {{s} { lappend ::ed_got $s }}}
        llength [c.conn get_written]
    } -result 1
