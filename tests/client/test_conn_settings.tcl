# The installation settings a session dials by (backend connSettings):
# `happy_eyeballs` (XEP-0495) and `iap` (XEP-0509) reach the session's
# configure at `account enable`, read then rather than when the client was
# built, so a setting changed while an account is enabled counts from its
# next connect. The real backend, account, client and conn over the
# recording stand-in for the session (mock_session.tcl); what the session
# does with -happy-eyeballs and -iap is test_stubs_conn.tcl's and
# test_session_iap.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession

set common {
    -modes direct
    -setup {
        mocksession::install
        tacky account add -acc user@example.com -password secret
        wait_call tacky account exists -acc user@example.com
    }
    -cleanup {
        catch {tacky account disable -acc user@example.com}
        mocksession::uninstall
    }
}

proc dialled {} {
    set cfg [mocksession::config [mocksession::last]]
    list [dict getdef $cfg -happy-eyeballs ""] [dict getdef $cfg -iap ""]
}

tacky_test conn-settings-unset-dial-without-either {with neither setting the session is configured -happy-eyeballs 0 -iap 0} \
    {*}$common \
    -body {
        tacky account enable -acc user@example.com
        dialled
    } -result {0 0}

tacky_test conn-settings-on-reach-the-session {happy_eyeballs 1 and iap 1 set before the account is enabled reach the session's configure} \
    {*}$common \
    -body {
        tacky setting set -key happy_eyeballs -value 1
        tacky setting set -key iap -value 1
        tacky account enable -acc user@example.com
        dialled
    } -result {1 1}

tacky_test conn-settings-changed-while-enabled-count-from-the-next-connect {set while the account is enabled, the settings are what the next enable dials with, on and then off again} \
    {*}$common \
    -body {
        tacky account enable -acc user@example.com
        set first [dialled]
        tacky setting set -key happy_eyeballs -value 1
        tacky setting set -key iap -value 1
        tacky account disable -acc user@example.com
        tacky account enable -acc user@example.com
        set on [dialled]
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value ""
        tacky account disable -acc user@example.com
        tacky account enable -acc user@example.com
        list $first $on [dialled]
    } -result {{0 0} {1 1} {0 0}}

tacky_test conn-settings-read-again-at-enable {account enable reads the settings itself: one written while no change reached the client still counts} \
    {*}$common \
    -body {
        set backend [info object namespace ::tacky]::backend
        $backend setting configure -onchange {}
        tacky setting set -key happy_eyeballs -value 1
        tacky setting set -key iap -value 1
        tacky account enable -acc user@example.com
        dialled
    } -result {1 1}

