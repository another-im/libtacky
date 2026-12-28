# XEP-0077 §3.3 password change against a real server: the server takes the
# new password, the account's stored one follows it, a fresh sign-in with
# the new one succeeds and one with the old is refused, and the same account
# signs in again after the change whatever credential it then presents (a
# FAST token the server may have revoked with the old password, or the new
# password behind it). Until now only unit tests with a canned answer read
# client.tcl's change_password.
#
# One account no other suite uses (pwchange; tests/servers/_lib.sh). Each
# test changes its password and, in its cleanup, changes it back, so the
# next test and the next suite on the rig find pwchangepass again.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# FAST is SASL2's: a rig without SASL2 (with_prosody.sh --no-sasl2,
# Openfire) issues no token.
::tcltest::testConstraint onProsody [expr {![::tcltest::testConstraint notProsody]}]
::tcltest::testConstraint sasl2Rig [expr {!([info exists ::env(XMPP_NO_SASL2)] && $::env(XMPP_NO_SASL2) eq "1")}]

namespace eval ::test::account_password_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ACC pwchange@example.local
    variable ORIGINAL pwchangepass
    # The password the server holds now, as far as this suite knows.
    variable Current pwchangepass
    variable Seq 0

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    # A fresh front end with the account signed in by $password: 1 once
    # connected, 0 when the server refuses it. The front end stays up.
    proc signIn {password} {
        variable ACC
        variable HOST
        variable TIMEOUT
        catch {server_tacky_destroy}
        server_tacky
        set var [namespace current]::_signin[incr [namespace current]::Seq]
        set $var ""
        tacky listen -tag $var conn <State> -acc $ACC -state connected \
            [list apply {{v args} { if {[set $v] eq ""} { set $v 1 } }} $var]
        tacky listen -tag $var conn <AuthError> -acc $ACC \
            [list apply {{v args} { if {[set $v] eq ""} { set $v refused } }} $var]
        tacky account add -acc $ACC -password $password -domain $HOST -username pwchange
        tacky account enable -acc $ACC
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $var
        }
        if {[set $var] eq "refused"} {
            catch {tacky account disable -acc $ACC}
            return 0
        }
        return 1
    }

    # Change the password of the signed-in account to $new.
    proc change {new} {
        variable ACC
        variable Current
        set r [call tacky account change_password -acc $ACC -password $new]
        if {[lindex $r 0] eq "ok"} { set Current $new }
        return $r
    }

    # Change it with the current password given, as the app's form does.
    proc changeWith {new old} {
        variable ACC
        variable Current
        set r [call tacky account change_password -acc $ACC -password $new -old_password $old]
        if {[lindex $r 0] eq "ok"} { set Current $new }
        return $r
    }

    # The account signed in again from its FAST token alone: the token the
    # password sign-in stored, the stored password dropped, then a fresh
    # stream (disable, enable), which can only present the token. 1 once
    # connected on it.
    proc viaFast {} {
        variable ACC
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + 10000}]
        while {[tacky account get -acc $ACC -field fast_token] eq ""} {
            if {[clock milliseconds] > $deadline} { error "no FAST token stored" }
            after 100 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
        tacky account disable -acc $ACC
        tacky account set -acc $ACC -password ""
        set seen [expect_events [list [list conn <State> -acc $ACC -state connected]]]
        tacky account enable -acc $ACC
        wait_expected $seen $TIMEOUT
        expr {[tacky account get -acc $ACC -field password] eq ""}
    }

    proc setup {} {
        variable Current
        if {![signIn $Current]} { error "pwchange does not sign in with $Current" }
    }

    # Back to the rig's password, from a session signed in with the current
    # one.
    proc cleanup {} {
        variable Current
        variable ORIGINAL
        if {$Current ne $ORIGINAL} {
            catch {
                if {[signIn $Current]} { change $ORIGINAL }
            }
        }
        catch {server_tacky_destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::account_password_int::setup }
        -cleanup { ::test::account_password_int::cleanup }
    }

    test account-password-int-the-new-password-signs-in-the-old-does-not \
        {after a change the stored password is the new one; a fresh sign-in with it succeeds and one with the old is refused} \
        {*}$common \
        -body {
            variable ACC
            variable ORIGINAL
            set new "pw-[clock microseconds]"
            set r [change $new]
            set stored [tacky account get -acc $ACC -field password]
            set withNew [signIn $new]
            set withOld [signIn $ORIGINAL]
            list $r [expr {$stored eq $new}] $withNew $withOld
        } -result {{ok {}} 1 1 0}

    test account-password-int-the-account-signs-in-again-after-the-change \
        {the account that changed its password reconnects after the change, on whichever credential it holds} \
        {*}$common \
        -body {
            variable ACC
            variable TIMEOUT
            set r [change "pw-[clock microseconds]"]
            tacky account disable -acc $ACC
            set seen [expect_events [list [list conn <State> -acc $ACC -state connected]]]
            tacky account enable -acc $ACC
            wait_expected $seen $TIMEOUT
            list $r [[tacky client $ACC] conn isReady]
        } -result {{ok {}} 1}

    # Issue #130: once wrong only, so no server's lockout is near.
    test account-password-int-check-password-says-yes-or-no \
        {check_password beside the signed-in account: its password is valid, a wrong one not-authorized; the account's stream stays the same one, its password and FAST token as they were (issue #130)} \
        {*}$common \
        -body {
            variable ACC
            variable Current
            set conn [tacky client $ACC]
            set since [$conn conn connected_since]
            set kept [list [tacky account get -acc $ACC -field password] [$conn conn bound_jid]]
            set yes [call tacky account check_password -acc $ACC -password $Current]
            set no [call tacky account check_password -acc $ACC -password "not-$Current"]
            list [lindex $yes 0] [dict get [lindex $yes 1] valid] \
                [lindex $no 0] [dict get [lindex $no 1] valid] [dict get [lindex $no 1] condition] \
                [expr {[$conn conn connected_since] == $since}] \
                [expr {[list [tacky account get -acc $ACC -field password] [$conn conn bound_jid]] eq $kept}]
        } -result {ok 1 ok 0 not-authorized 1 1}

    # #59: ejabberd takes a change only on a stream signed in with the
    # password; on one signed in with the FAST token the change goes over a
    # stream of its own signed in with the current password.
    test account-password-int-a-change-after-a-fast-sign-in \
        {signed in again by the FAST token (a reconnect, a restart), the change with the current password given goes through, and the new password signs in (#59)} \
        -constraints {withServer notMongoose notPlainOpenfire sasl2Rig} \
        -setup { ::test::account_password_int::setup } \
        -cleanup { ::test::account_password_int::cleanup } \
        -body {
            variable ACC
            variable TIMEOUT
            variable ORIGINAL
            set fast [viaFast]
            set new "pw-[clock microseconds]"
            set r [changeWith $new $ORIGINAL]
            set stored [tacky account get -acc $ACC -field password]
            # A server may end the account's other streams at a change
            # (anotherim-server: <reset/>, "Password changed"), this one
            # among them: it is back by itself then, on the new password.
            after 1000 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
            set deadline [expr {[clock milliseconds] + $TIMEOUT}]
            while {![set ready [[tacky client $ACC] conn isReady]] && [clock milliseconds] < $deadline} {
                after 100 [list set [namespace current]::tick 1]
                vwait [namespace current]::tick
            }
            list $fast $r [expr {$stored eq $new}] $ready [signIn $new]
        } -result {1 {ok {}} 1 1 1}

    test account-password-int-a-wrong-current-password-after-a-fast-sign-in \
        {on ejabberd, after a FAST sign-in, a change with a wrong current password fails saying so, the account stays signed in, nothing is stored and the password is unchanged (#59)} \
        -constraints {withServer notProsody notMongoose notPlainOpenfire} \
        -setup { ::test::account_password_int::setup } \
        -cleanup { ::test::account_password_int::cleanup } \
        -body {
            variable ACC
            variable ORIGINAL
            set fast [viaFast]
            set r [changeWith "pw-[clock microseconds]" wrong-password]
            list $fast $r [tacky account get -acc $ACC -field password] \
                [[tacky client $ACC] conn isReady] [signIn $ORIGINAL]
        } -result {1 {error {The current password is not correct}} {} 1 1}

    # A change with no current password known: {CODE TEXT} of the refusal, or
    # {ok RESULT}.
    proc changeByToken {new} {
        variable ACC
        variable TIMEOUT
        variable Current
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        tacky account change_password -acc $ACC -password $new \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} {
                set $var [list [dict getdef [::tacky::xmpp::refusal::current] code ""] $m]
            }} $var]
        wait_var $var $TIMEOUT
        if {[lindex [set $var] 0] eq "ok"} { set Current $new }
        return [set $var]
    }

    test account-password-int-a-token-session-is-asked-for-the-password \
        {a device that knows no password, signed in by its FAST token: the change is refused with the errorcode PASSWORD_NEEDED, asked again and on a fresh token session too; the account stays signed in; given the password it goes through, and the new one signs in} \
        -constraints {withServer notProsody notMongoose notPlainOpenfire sasl2Rig} \
        -setup { ::test::account_password_int::setup } \
        -cleanup { ::test::account_password_int::cleanup } \
        -body {
            variable ACC
            variable TIMEOUT
            variable ORIGINAL
            set out [viaFast]
            set new "pw-[clock microseconds]"
            foreach again {first second fresh} {
                if {$again eq "fresh"} {
                    tacky account disable -acc $ACC
                    set seen [expect_events [list [list conn <State> -acc $ACC -state connected]]]
                    tacky account enable -acc $ACC
                    wait_expected $seen $TIMEOUT
                }
                lappend out [lindex [changeByToken $new] 0]
            }
            lappend out [tacky account get -acc $ACC -field password] [[tacky client $ACC] conn isReady]
            lappend out [lindex [changeWith $new $ORIGINAL] 0] [signIn $new]
        } -result {1 {TACKY ACCOUNT PASSWORD_NEEDED} {TACKY ACCOUNT PASSWORD_NEEDED} {TACKY ACCOUNT PASSWORD_NEEDED} {} 1 ok 1}

    test account-password-int-a-token-session-changes-it-on-prosody \
        {a stock Prosody takes the change on a session signed in by the FAST token with no password known: it is changed, stored, and signs in} \
        -constraints {withServer onProsody sasl2Rig} \
        -setup { ::test::account_password_int::setup } \
        -cleanup { ::test::account_password_int::cleanup } \
        -body {
            variable ACC
            set fast [viaFast]
            set new "pw-[clock microseconds]"
            set r [changeByToken $new]
            list $fast $r [expr {[tacky account get -acc $ACC -field password] eq $new}] [signIn $new]
        } -result {1 {ok {}} 1 1}
}
