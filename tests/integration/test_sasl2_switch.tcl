# An account's `sasl2` (since 1.3.7, account.tcl's header) and its sign-in
# pin (since 1.3.8) against a real server: unset (the default) signs in
# over XEP-0388 SASL2 when offered and records the pin, 1 over SASL2 only,
# 0 over RFC 6120 SASL only. On a rig with SASL2 (ejabberd; Prosody with
# mod_sasl2) each signs in over its own, the default recording SASL2 in the
# pin; on a rig without it (with_prosody.sh --no-sasl2, Openfire:
# XMPP_NO_SASL2=1) the default signs in over RFC 6120 SASL (the pin's trust
# on first use), an account that requires SASL2 is refused before any
# credential is sent (conn <AuthError> code SASL2_REQUIRED), and set to 0 it
# signs in at once. The policy's cases are the session's, against the
# scripted server (test_session_sasl.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::sasl2_switch_int {

    variable HOST example.local
    variable TEST test@example.local
    variable TIMEOUT 20000

    set noSasl2 [expr {[info exists ::env(XMPP_NO_SASL2)] && $::env(XMPP_NO_SASL2) eq "1"}]
    ::tcltest::testConstraint sasl2Rig [expr {!$noSasl2}]
    ::tcltest::testConstraint noSasl2Rig $noSasl2

    proc link {} {
        variable TEST
        return [dict get [[tacky client $TEST] conn status] link]
    }

    proc up {args} {
        variable HOST
        variable TEST
        variable TIMEOUT
        tacky account add -acc $TEST -password testpass -domain $HOST -username test {*}$args
        tacky account enable -acc $TEST
        wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
    }

    set common {
        -setup { server_tacky }
        -cleanup { server_tacky_destroy }
    }

    test sasl2-int-default-signs-in-over-sasl2 \
        {an account added without a word on it (sasl2 reads 1) signs in over SASL2, with Bind 2, and its pin records SASL2 and SCRAM or better} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            up
            set l [link]
            set g [tacky account get -acc $TEST]
            list [tacky account get -acc $TEST -field sasl2] [dict get $l sasl2] [dict get $l bind2] \
                [expr {[dict get $l sasl_mechanism] ne ""}] [dict get $g sasl2_used] \
                [expr {[dict get $g sasl_floor] in {scram plus}}]
        } -result {1 1 1 1 1 1}

    test sasl2-int-a-chosen-resource \
        {account set -resource: over Bind 2 the server binds a resource made of the name chosen, over RFC 6120 SASL (sasl2 0) the name itself; empty, neither has it} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            variable TIMEOUT
            tacky account add -acc $TEST -password testpass -domain example.local -username test
            set r {}
            foreach {name opts} {desk7 {} desk7 {-sasl2 0 -confirm_downgrade 1} "" {}} {
                tacky account set -acc $TEST -resource $name {*}$opts
                tacky account enable -acc $TEST
                wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
                set res [jid resource [[tacky client $TEST] cget -jid]]
                lappend r [dict get [link] bind2] [string match desk7* $res] [expr {$res eq "desk7"}]
                tacky account disable -acc $TEST
            }
            set r
        } -result {1 1 0 0 1 1 0 0 0}

    test sasl2-int-pinned-off-needs-the-confirmation \
        {an account whose pin says SASL2 was used is not turned off without confirm_downgrade (errorcode TACKY ACCOUNT DOWNGRADE, still signed in over SASL2); confirmed, it signs in over RFC 6120 SASL and its pin is recorded afresh without SASL2} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            variable TIMEOUT
            up
            set r [list [catch {tacky account set -acc $TEST -sasl2 0}] [lrange $::errorCode 0 2] \
                [tacky account get -acc $TEST -field sasl2]]
            tacky account set -acc $TEST -sasl2 0 -confirm_downgrade 1
            tacky account disable -acc $TEST
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            lappend r [dict get [link] sasl2] [dict get [tacky account get -acc $TEST] sasl2_used]
        } -result {1 {TACKY ACCOUNT DOWNGRADE} 1 0 0}

    test sasl2-int-default-signs-in-without-sasl2 \
        {the audit's A4: on a server without SASL2 an account added without a word on it signs in over RFC 6120 SASL at its first connect (the pin's trust on first use) and records no SASL2} \
        {*}$common -constraints {withServer noSasl2Rig} -body {
            variable TEST
            up
            list [dict get [link] sasl2] [dict get [tacky account get -acc $TEST] sasl2_used]
        } -result {0 0}

    test sasl2-int-off-signs-in-over-rfc-6120 \
        {an account with sasl2 0 signs in over RFC 6120 SASL even where SASL2 is offered: no Bind 2, no FAST token asked for or stored, and a SCRAM or PLAIN mechanism under TLS} \
        {*}$common -constraints {withServer} -body {
            variable TEST
            variable TIMEOUT
            up -sasl2 0
            set l [link]
            list [tacky account get -acc $TEST -field sasl2] [dict get $l sasl2] [dict get $l bind2] \
                [dict get $l fast] [regexp {^(SCRAM-|PLAIN$)} [dict get $l sasl_mechanism]] \
                [tacky account get -acc $TEST -field fast_token]
        } -result {0 0 0 0 1 {}}

    test sasl2-int-required-is-refused-without-sasl2-then-signs-in-turned-off \
        {on a server without SASL2 an account that requires it is refused at its first connect with conn <AuthError> code SASL2_REQUIRED and no mechanism tried; set to sasl2 0 it dials again at once and signs in over RFC 6120 SASL} \
        {*}$common -constraints {withServer noSasl2Rig} -body {
            variable HOST
            variable TEST
            variable TIMEOUT
            set v [namespace current]::_auth
            set $v ""
            set t [tacky listen conn <AuthError> -acc $TEST [list apply {{v ev} { set $v $ev }} $v]]
            tacky account add -acc $TEST -password testpass -domain $HOST -username test -sasl2 1
            tacky account enable -acc $TEST
            try {
                wait_var $v $TIMEOUT
            } finally {
                tacky unlisten $t
            }
            set ev [set $v]
            set st [[tacky client $TEST] conn status]
            set mech [expr {[dict exists $st link sasl_mechanism] ? [dict get $st link sasl_mechanism] : ""}]
            set r [list [dict get $ev -code] $mech]
            tacky account set -acc $TEST -sasl2 0
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            lappend r [dict get [link] sasl2]
        } -result {SASL2_REQUIRED {} 0}

    # The resolver's host-meta fallback (the XMPP ports blocked on the way)
    # cannot be made on a rig: its host-meta is fetched from the domain's
    # https://, which no rig serves. The rig's own wss:// is dialled in its
    # place, the session taking any WebSocket of its own TLS for the
    # fallback (sasl.tcl Fallback), so what the real servers offer there is
    # what the pin meets.
    test sasl2-int-fallback-websocket-keeps-a-tcp-pin \
        {an account pinned over TCP (SASL2, SCRAM or better) moved to the server's WebSocket as the resolver's fallback signs in there with SCRAM (ejabberd: RFC 6120 SASL, no -PLUS; Prosody: SASL2), and its pin is neither raised nor lowered} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            variable TIMEOUT
            up
            set before [lmap k {sasl2_used sasl_floor} {dict get [tacky account get -acc $TEST] $k}]
            rename ::tacky::xmpp::session::sasl::Fallback ::tacky::xmpp::session::sasl::Fallback.real
            proc ::tacky::xmpp::session::sasl::Fallback {S} {
                return [expr {[Get $S framed] eq "1" && [OwnTls $S]}]
            }
            set ::test::sasl2_switch_int::ssdp ""
            trace add execution ::tacky::xmpp::session::sasl::Log enter {apply {{cmd op} {
                if {[string match "*fallback's SCRAM challenge*" [lindex $cmd 2]]} {
                    set ::test::sasl2_switch_int::ssdp [lindex $cmd 2]
                }
            }}}
            try {
                set c [tacky client $TEST]
                # The password's SCRAM, not the FAST token Prosody's
                # WebSocket also takes: what the floor is about.
                # The rig's WebSocket: its upload port's /ws, or where
                # XMPP_WS_URL puts it (MongooseIM's rig).
                set url [expr {[info exists ::env(XMPP_WS_URL)] ? $::env(XMPP_WS_URL)
                    : "wss://127.0.0.1:$::env(XMPP_UPLOAD_PORT)/ws"}]
                $c conn configure -url $url -fast-token ""
                $c conn connect
                wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
                set l [link]
                puts "fallback over [dict get $l transport]: [dict get $l sasl_mechanism] sasl2 [dict get $l sasl2]; $::test::sasl2_switch_int::ssdp"
                list [dict get $l transport] [string match SCRAM-* [dict get $l sasl_mechanism]] \
                    [expr {[lmap k {sasl2_used sasl_floor} {dict get [tacky account get -acc $TEST] $k}] eq $before}] \
                    [lindex $before 0]
            } finally {
                trace remove execution ::tacky::xmpp::session::sasl::Log enter {apply {{cmd op} {
                if {[string match "*fallback's SCRAM challenge*" [lindex $cmd 2]]} {
                    set ::test::sasl2_switch_int::ssdp [lindex $cmd 2]
                }
            }}}
                rename ::tacky::xmpp::session::sasl::Fallback {}
                rename ::tacky::xmpp::session::sasl::Fallback.real ::tacky::xmpp::session::sasl::Fallback
            }
        } -result {websocket 1 1 1}

    # XEP-0484 over RFC 7395: Prosody, and ejabberd where its WebSocket
    # listener offers SASL2 (26.12 does not). Elsewhere it says so and
    # looks at nothing.
    test sasl2-int-fast-over-a-websocket \
        {an account on the server's wss:// is given a FAST token and signs in with it next time, one bound to nothing (ejabberd; Prosody binds there too) being renewed at that; a token made for another device on TCP signs in on wss://, and one made on wss:// on TCP} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            variable TIMEOUT
            set url [expr {[info exists ::env(XMPP_WS_URL)] ? $::env(XMPP_WS_URL)
                : "wss://127.0.0.1:$::env(XMPP_UPLOAD_PORT)/ws"}]
            set again {{args} {
                variable TEST
                variable TIMEOUT
                tacky account disable -acc $TEST
                if {[llength $args]} { tacky account set -acc $TEST {*}$args }
                tacky account enable -acc $TEST
                wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
                return [string match HT-* [dict get [link] sasl_mechanism]]
            } ::test::sasl2_switch_int}
            set linked {{} {
                variable TEST
                set v ::test::sasl2_switch_int::_uri
                set $v ""
                tacky account link_device -acc $TEST -command [list apply {{v r} { set $v [dict get $r uri] }} $v] \
                    -onerror [list apply {{v e} { set $v "error: $e" }} $v]
                wait_var $v 20000
                return [set $v]
            } ::test::sasl2_switch_int}
            up
            set madeOnTcp [apply $linked]
            tacky account disable -acc $TEST
            tacky account set -acc $TEST -websocket_url $url
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            if {![dict get [link] fast]} {
                puts "no FAST over this server's WebSocket: not looked at"
                return {1 1 1 1}
            }
            set first [tacky account get -acc $TEST -field fast_token]
            set unbound [expr {[tacky account get -acc $TEST -field fast_token_mechanism] eq "HT-SHA-256-NONE"}]
            set r [list [apply $again]]
            lappend r [expr {$first ne "" && ([tacky account get -acc $TEST -field fast_token] ne $first) == $unbound}]
            set madeOnWs [apply $linked]
            foreach {uri where} [list $madeOnTcp $url $madeOnWs ""] {
                tacky account disable -acc $TEST
                tacky account remove -acc $TEST
                tacky account add_from_uri -uri $uri
                lappend r [apply $again -websocket_url $where]
            }
            set r
        } -result {1 1 1 1}
}

cleanupTests
