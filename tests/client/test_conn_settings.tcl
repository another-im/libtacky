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

tacky_test conn-settings-unset-dial-with-happy-eyeballs-only {with neither setting the session is configured -happy-eyeballs 1 -iap 0: happy eyeballs is on by default since 1.3.0, iap off} \
    {*}$common \
    -body {
        tacky account enable -acc user@example.com
        dialled
    } -result {1 0}

tacky_test conn-settings-happy-eyeballs-0-turns-it-off {happy_eyeballs 0 reaches the session as -happy-eyeballs 0, the off path kept} \
    {*}$common \
    -body {
        tacky setting set -key happy_eyeballs -value 0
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
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value 1
        tacky account disable -acc user@example.com
        tacky account enable -acc user@example.com
        set set [dialled]
        tacky setting set -key happy_eyeballs -value ""
        tacky setting set -key iap -value ""
        tacky account disable -acc user@example.com
        tacky account enable -acc user@example.com
        list $first $set [dialled]
    } -result {{1 0} {0 1} {1 0}}

tacky_test conn-settings-read-again-at-enable {account enable reads the settings itself: one written while no change reached the client still counts} \
    {*}$common \
    -body {
        set backend [info object namespace ::tacky]::backend
        $backend setting configure -onchange {}
        tacky setting set -key happy_eyeballs -value 0
        tacky setting set -key iap -value 1
        tacky account enable -acc user@example.com
        dialled
    } -result {0 1}


# The same settings through the real conn and session, as far as the core's
# connect config: what eyeballs-the-knob-reaches-the-core-on-an-srv-dial and
# session-knobs-are-off-and-change-nothing (test_stubs_conn.tcl) check from
# the session's own options, here from the setting.
tacky_test conn-settings-reach-the-core-connect-config {happy_eyeballs 1 puts happy_eyeballs 1 in an SRV dial's core config and iap 1 is the session's -iap, from the setting through the real conn} \
    -modes direct \
    -setup {
        tacky account add -acc user@example.com -password secret
        wait_call tacky account exists -acc user@example.com
    } -body {
        set backend [info object namespace ::tacky]::backend
        set conn [[$backend client user@example.com] conn Handle]
        set out {}
        foreach v {0 1} {
            tacky setting set -key happy_eyeballs -value $v
            tacky setting set -key iap -value $v
            [$backend client user@example.com] conn ConfigureSession 0
            ::tacky::xmpp::session::Set $conn dialled {kind srv}
            set d [::tacky::xmpp::session::stream::ConnectDict $conn]
            lappend out [dict getdef $d happy_eyeballs 0] \
                [dict get [::tacky::xmpp::session::Get $conn config] -iap]
        }
        set out
    } -result {0 0 1 1}

# XEP-0509's kept config version across processes (since 1.3.0): the
# session's iap_kept goes into the account's store (module state `account`
# `iap`), and each enable hands what is stored to the session as
# -iap-kept, so the first dial of a new process can pipeline.
proc iap_stored {} {
    [info object namespace ::tacky]::backend account IapKept user@example.com
}

tacky_test conn-settings-stored-iap-state-reaches-the-first-dial {what an earlier process stored is the session's -iap-kept at the first enable; nothing stored is ""} \
    {*}$common \
    -body {
        tacky account enable -acc user@example.com
        set none [dict get [mocksession::config [mocksession::last]] -iap-kept]
        tacky account disable -acc user@example.com
        [info object namespace ::tacky]::backend account StoreIapKept user@example.com {scheme opaque value V1}
        tacky account enable -acc user@example.com
        list $none [dict get [mocksession::config [mocksession::last]] -iap-kept]
    } -result {{} {scheme opaque value V1}}

tacky_test conn-settings-iap-kept-is-stored-and-dropped {the session's iap_kept is written to the account's row in the store and its "" deletes it; the conn keeps it for its next configure} \
    {*}$common \
    -body {
        tacky account enable -acc user@example.com
        set h [mocksession::last]
        mocksession::event $h [dict create type iap_kept kept {scheme opaque value V2}]
        update
        set kept [iap_stored]
        set backend [info object namespace ::tacky]::backend
        set opt [[$backend client user@example.com] cget -iap-kept]
        mocksession::event $h [dict create type iap_kept kept ""]
        update
        list $kept $opt [iap_stored]
    } -result {{scheme opaque value V2} {scheme opaque value V2} {}}
