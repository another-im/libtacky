# An account's `sasl2` (since 1.3.7, account.tcl's header) against a real
# server: 1 (the default) signs in over XEP-0388 SASL2 only, 0 over RFC
# 6120 SASL only. On a rig with SASL2 (ejabberd; Prosody with mod_sasl2)
# both sign in, each over its own; on a rig without it (with_prosody.sh
# --no-sasl2, Openfire: XMPP_NO_SASL2=1) an account that requires SASL2 is
# refused before any credential is sent (conn <AuthError> code
# SASL2_REQUIRED), and set to 0 it signs in at once. The policy's cases are
# the session's, against the scripted server (test_session_sasl.tcl).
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
        {an account added without a word on it requires SASL2 (sasl2 1) and signs in over it, with Bind 2} \
        {*}$common -constraints {withServer sasl2Rig} -body {
            variable TEST
            up
            set l [link]
            list [tacky account get -acc $TEST -field sasl2] [dict get $l sasl2] [dict get $l bind2] \
                [expr {[dict get $l sasl_mechanism] ne ""}]
        } -result {1 1 1 1}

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
}

cleanupTests
