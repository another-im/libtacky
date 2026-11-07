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
}
