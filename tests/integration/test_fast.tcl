# XEP-0388 SASL2 + XEP-0484 FAST against a real server: the token a
# password sign-in is issued, a sign-in by that token alone, and the QR
# device link (`account link_device` on one device, `account add_from_uri`
# on another).
#
# Both rigs offer FAST: with_ejabberd.sh enables mod_auth_fast (SASL2 and
# Bind 2 are ejabberd's own), with_prosody.sh loads the community
# mod_sasl2, mod_sasl2_bind2 and mod_sasl2_fast. The token exchange itself
# is the session's and is tested against the peer in tests/client/test_session_fast.tcl; what
# only a real server shows is that its offer, its proofs and its rotations
# agree with ours. The second device is a second `tacky` made after the
# first is destroyed, with a store of its own (server_tacky is transient),
# as after an install on another phone: it holds nothing but what the link
# carried.
#
# MongooseIM's mod_fast_auth_token (to 6.13.0) answers a token sign-in with
# no responder proof, the HT mechanism's server message
# (draft-schmaus-kitten-sasl-ht §3.2), which the client does not take for a
# sign-in: a token alone signs nobody in there (`notMongoose`), and with the
# password beside it the password does (`unprovenFast`). Not on Openfire (`notOpenfire`): it
# has no SASL2 at all (5.1.2), so no FAST.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

::tcltest::testConstraint unprovenFast \
    [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "mongoose"}]

namespace eval ::test::fast_int {

    variable HOST "example.local"
    variable TEST "test@example.local"
    variable TIMEOUT 20000

    # A device of the rig's account `test`, signed in with its password.
    proc bringUp {} {
        variable HOST
        variable TEST
        variable TIMEOUT
        server_tacky
        tacky account add -acc $TEST -password testpass -domain $HOST -username test
        tacky account enable -acc $TEST
        wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    proc field {acc name} {
        wait_call tacky account get -acc $acc -field $name
    }

    # The token arrives in the <success/> beside the ready, and is stored by
    # its own event, so `connected` may be seen a moment before the row has
    # it: poll the row until $name is not $old.
    proc waitField {acc name {old ""} {ms 10000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [field $acc $name]
            if {$v ne $old} { return $v }
            after 100 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
        error "the account's $name never changed from \"$old\""
    }

    test fast-int-password-sign-in-stores-a-fast-token \
        {a password sign-in asks the server for a FAST token inline, and the account row holds it with an HT-SHA-256 mechanism} \
        -constraints {withServer notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            set token [waitField $TEST fast_token]
            set mech [field $TEST fast_token_mechanism]
            list [expr {$token ne ""}] [string match HT-SHA-256-* $mech]
        } -result {1 1}

    test fast-int-token-alone-signs-in \
        {with the password blanked from the row, the account signs in again by its FAST token alone} \
        -constraints {withServer notMongoose notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            waitField $TEST fast_token
            tacky account disable -acc $TEST
            tacky account set -acc $TEST -password ""
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            list [field $TEST password] [expr {[field $TEST fast_token] ne ""}]
        } -result {{} 1}

    test fast-int-an-unproven-token-gives-way-to-the-password \
        {on a server that takes the token and proves nothing the account signs in again by its password, the token gone and none asked for from then on, by a client started anew neither; a link for another device, which a token alone would sign in, is refused} \
        -constraints {withServer unprovenFast} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            waitField $TEST fast_token
            set out {}
            foreach again {1 2} {
                tacky account disable -acc $TEST
                set seen [expect_events [list [list conn <State> -acc $TEST -state connected]]]
                tacky account enable -acc $TEST
                wait_expected $seen $TIMEOUT
                # (A token issued comes just behind the sign-in.)
                after 1000 [list set [namespace current]::tick 1]
                vwait [namespace current]::tick
                lappend out [field $TEST fast_token] [dict get [[tacky client $TEST] conn status] link sasl_mechanism]
            }
            lappend out [catch {wait_call tacky account link_device -acc $TEST -device-name "Integration phone"}]
        } -result {{} SCRAM-SHA-256-PLUS {} SCRAM-SHA-256-PLUS 1}

    test fast-int-link-device-answers-a-login-uri \
        {link_device answers a token for a fresh user-agent id under HT-SHA-256-NONE, as an xmpp:...?login URI that parses back to the same} \
        -constraints {withServer notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            set link [wait_call tacky account link_device -acc $TEST -device-name "Integration phone"]
            set parsed [::tacky_account::LoginUri parse [dict get $link uri]]
            list [dict get $link jid] [dict get $link mech] \
                [expr {[dict get $link token] ne ""}] \
                [expr {[dict get $link ua] ne [field $TEST user_agent_id]}] \
                [expr {[dict get $parsed token] eq [dict get $link token]}] \
                [expr {[dict get $parsed ua] eq [dict get $link ua]}]
        } -result {test@example.local HT-SHA-256-NONE 1 1 1 1}

    test fast-int-linked-device-signs-in-with-no-password \
        {a second device given the link by add_from_uri signs in with no password and holds a FAST token of its own} \
        -constraints {withServer notMongoose notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set firstToken [waitField $TEST fast_token]
            set link [wait_call tacky account link_device -acc $TEST -device-name "Integration phone"]

            # The other phone: a new store, nothing but the link.
            cleanup
            server_tacky
            set jid [wait_call tacky account add_from_uri -uri [dict get $link uri]]
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            # The server may rotate the token at this sign-in (XEP-0484
            # §3.3); either way the row holds one, bound to the link's id.
            set token [field $jid fast_token]
            list $jid [field $jid password] [expr {$token ne ""}] \
                [expr {$token ne $firstToken}] \
                [expr {[field $jid user_agent_id] eq [dict get $link ua]}]
        } -result {test@example.local {} 1 1 1}

    test fast-int-linked-device-signs-in-again \
        {the linked device signs in a second time with whatever token the first sign-in left on its row} \
        -constraints {withServer notMongoose notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set link [wait_call tacky account link_device -acc $TEST -device-name "Integration phone"]
            cleanup
            server_tacky
            set jid [wait_call tacky account add_from_uri -uri [dict get $link uri]]
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            tacky account disable -acc $jid
            tacky account enable -acc $jid
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            list [field $jid password] [expr {[field $jid fast_token] ne ""}]
        } -result {{} 1}

    test fast-int-a-refused-token-asks-for-a-relink-and-a-new-link-signs-in \
        {a linked device whose token the server refuses keeps it and is told to link again (<AuthError> -relink 1); add_from_uri with a new link for the same account replaces the token and signs in} \
        -constraints {withServer notMongoose notPlainOpenfire} \
        -setup { ::test::fast_int::bringUp } \
        -cleanup { ::test::fast_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set link [wait_call tacky account link_device -acc $TEST -device-name "Integration phone"]
            cleanup
            server_tacky
            # A token the server never issued, under the link's id: what a
            # device holds whose token the server has forgotten.
            set bad [::tacky_account::LoginUri build [dict replace \
                [::tacky_account::LoginUri parse [dict get $link uri]] token never-issued]]
            set jid [wait_call tacky account add_from_uri -uri $bad]
            set ::test::fast_int::autherr {}
            tacky listen -tag fastrelink conn <AuthError> -acc $jid \
                {apply {{ev} {lappend ::test::fast_int::autherr $ev}}}
            tacky account enable -acc $jid
            wait_var ::test::fast_int::autherr $TIMEOUT
            tacky unlisten fastrelink
            set relink [dict get [lindex $::test::fast_int::autherr 0] -relink]
            set kept [field $jid fast_token]
            tacky account add_from_uri -uri [dict get $link uri] -command {apply {{r} {}}}
            wait_events [list [list conn <State> -acc $jid -state connected]] $TIMEOUT
            list $relink $kept [expr {[field $jid user_agent_id] eq [dict get $link ua]}] \
                [expr {[field $jid fast_token] ni {"" never-issued}}]
        } -result {1 never-issued 1 1}
}
