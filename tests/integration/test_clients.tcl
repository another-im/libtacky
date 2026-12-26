# XEP-0494 Client Access Management against a real server: `clients list`
# and `clients revoke` from one device, about two others.
#
# Two servers. Prosody's community mod_client_management still speaks its
# pre-XEP namespace (xmpp:prosody.im/protocol/manage-clients), which
# clientaccess.tcl falls back to; it keys a SASL2 client by its user-agent id
# ("client/<id>") and lists how it signed in since the last password
# change: password, grant (an OAuth token) or fast. ejabberd runs
# anotherim-server's mod_client_access on urn:xmpp:cam:0 when the rig has
# it (with_ejabberd.sh: XMPP_CLIENT_ACCESS=1, `clientAccess`); the release
# has no such module. Its ids are hashes of the user-agent id ("c...",
# `entry` computes them). The listing and the unknown id are the same on
# both; a revoke's answer differs: Prosody refuses one of a client that
# signed in with the password (password-reset-required, the XEP's answer),
# ejabberd's module revokes it all the same (its FAST tokens deleted, its
# sessions ended, the client forgotten), and the revoke cases expect each
# server's. MongooseIM has none, nor has Openfire 5.1.2
# (`notPlainOpenfire`: anotherim-server's image of it has it).
#
# The device asking is a `tacky` signed in with the password. The others
# are bare `conn` sessions beside it, as another phone would be: one linked
# by `link_device` and signed in by the FAST token alone, one signed in with
# the password under a user-agent id of its own.
#
# A device is revoked after it has signed out. Prosody's revoke of a client
# that is connected closes its session and then gives up: the module takes
# the close's return value for success, and a session's close returns
# nothing, so the answer is <undefined-condition/> and the client's FAST
# token and grant are left as they were (prosody-modules e96e6c840788,
# revoke_client_access); the phone then signs straight back in.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require sha256

namespace eval ::test::clients_int {

    variable HOST "example.local"
    variable TEST "test@example.local"
    # A server that manages clients: Prosody's module, or ejabberd's when
    # the rig turned anotherim-server's on (see the header).
    ::tcltest::testConstraint clientAccess [expr {
        ![info exists ::env(XMPP_SERVER)] || $::env(XMPP_SERVER) ne "ejabberd"
        || ([info exists ::env(XMPP_CLIENT_ACCESS)] && $::env(XMPP_CLIENT_ACCESS) eq "1")}]
    variable TIMEOUT 20000
    variable PHONE "Integration phone"
    variable DESKTOP "Integration desktop"
    variable Seq 0
    # Per bare conn: {ready 0|1 autherror msg disconnected msg token t}
    variable Dev
    array set Dev {}

    proc bringUp {} {
        variable HOST
        variable TEST
        variable TIMEOUT
        variable DESKTOP
        server_tacky -device-name $DESKTOP
        tacky account add -acc $TEST -password testpass -domain $HOST -username test
        tacky account enable -acc $TEST
        wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
    }

    proc cleanup {} {
        variable Dev
        foreach c [array names Dev] {
            catch {$c close}
            catch {$c destroy}
        }
        array unset Dev *
        catch {tacky destroy}
    }

    proc field {acc name} {
        wait_call tacky account get -acc $acc -field $name
    }

    # A bare session for test@ beside the tacky one; $args are conn options
    # (the credentials and the user-agent id). Answers its command name.
    proc device {args} {
        variable HOST
        variable Seq
        variable Dev
        set c [namespace current]::dev[incr Seq]
        set Dev($c) [dict create ready 0 autherror "" disconnected "" token ""]
        conn $c {*}[server_args] -host $HOST -username test -autoreconnect 0 \
            -onready [list [namespace current]::On $c ready] \
            -onautherror [list [namespace current]::On $c autherror] \
            -ondisconnect [list [namespace current]::On $c disconnected] \
            -onfasttoken [list [namespace current]::OnToken $c] \
            {*}$args
        return $c
    }

    proc On {c what args} {
        variable Dev
        if {$what eq "ready"} { set v 1 } else { set v [lindex $args 0] }
        if {$v eq ""} { set v "(no reason)" }
        dict set Dev($c) $what $v
    }

    # A rotated token is what the device presents next.
    proc OnToken {c token mechanism expiry} {
        variable Dev
        dict set Dev($c) token $token
        $c configure -fast-token $token -fast-token-mechanism $mechanism
    }

    # Block until the device's $what is set, or fail naming what it got.
    proc waitDev {c what {ms 20000}} {
        variable Dev
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[dict get $Dev($c) $what] ni {"" 0}} { return [dict get $Dev($c) $what] }
            after 100 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
        error "device $c: no $what within ${ms}ms ($Dev($c))"
    }

    # The phone: linked from the tacky device, signed in by the token alone.
    proc linkPhone {} {
        variable TEST
        variable PHONE
        set link [wait_call tacky account link_device -acc $TEST -device-name $PHONE]
        set c [device -password "" -user-agent-id [dict get $link ua] -device-name $PHONE \
            -fast-token [dict get $link token] -fast-token-mechanism [dict get $link mech]]
        $c connect
        waitDev $c ready
        return [dict create conn $c ua [dict get $link ua]]
    }

    # The device signs out (see the header for why before a revoke).
    proc signOut {c} {
        $c close
        after 300 [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    proc newUa {} {
        set h [format %08x%08x%08x%08x [expr {int(rand()*2**32)}] [expr {int(rand()*2**32)}] \
            [expr {int(rand()*2**32)}] [expr {int(rand()*2**32)}]]
        set h [string replace $h 12 12 4]
        set h [string replace $h 16 16 [string index 89ab [expr {int(rand()*4)}]]]
        return [join [list [string range $h 0 7] [string range $h 8 11] \
            [string range $h 12 15] [string range $h 16 19] [string range $h 20 31]] -]
    }

    # The entry for user-agent id $ua in `clients list`, or "": Prosody's id
    # is "client/<ua>"; ejabberd's module's is "c" and nine bytes of
    # SHA-256(user NUL domain NUL SHA-256(ua)), base64url without padding.
    proc entry {clients ua} {
        set h [::sha2::sha256 -bin "test\0example.local\0[::sha2::sha256 -bin $ua]"]
        set cam c[string map {+ - / _} [binary encode base64 [string range $h 0 8]]]
        # Its Openfire plugin's: the agent itself, each of the three with a NUL.
        set h [::sha2::sha256 -bin "test\0example.local\0$ua\0"]
        set of c[string map {+ - / _} [binary encode base64 [string range $h 0 8]]]
        foreach c $clients {
            if {[dict get $c id] in [list "client/$ua" $ua $cam $of]} { return $c }
        }
        return ""
    }

    # A call whose error should fail the test with the server's words
    # rather than time out (wait_call arms no -onerror).
    proc call {args} {
        variable Seq
        set v [namespace current]::call[incr Seq]
        set $v ""
        {*}$args -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v m} { set $v [list error $m] }} $v]
        wait_var $v 15000
        set r [set $v]
        unset $v
        return $r
    }

    test clients-int-list-shows-both-devices \
        {clients list shows the asking device and a linked phone under their user-agent ids, connected, with their device names, by password and by fast} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            variable PHONE
            variable DESKTOP
            set phone [linkPhone]
            set clients [wait_call tacky clients list -acc $TEST]
            set me [entry $clients [field $TEST user_agent_id]]
            set it [entry $clients [dict get $phone ua]]
            if {$me eq "" || $it eq ""} { error "missing from the list: $clients" }
            list [dict get $me connected] [dict get $me device] \
                [expr {"password" in [dict get $me auth]}] [expr {[dict get $me software] ne ""}] \
                [dict get $it connected] [dict get $it device] \
                [expr {"fast" in [dict get $it auth]}]
        } -result [list 1 $DESKTOP 1 1 1 $PHONE 1]

    # A revoke's answer, by server (see the header): Prosody's "error" with
    # the password-reset-required words, ejabberd's module's "ok" with the
    # client gone from the list; $1 is the second of those.
    proc revoked {status msg ua} {
        variable TEST
        if {[server_cam]} {
            return [list $status [expr {[entry [wait_call tacky clients list -acc $TEST] $ua] eq ""}]]
        }
        list $status [string match "*signed in with the account's password*" $msg]
    }
    # ejabberd (anotherim-server's module) and that image's Openfire list
    # sessions, under ids of their own.
    proc server_cam {} { expr {([info exists ::env(XMPP_SERVER)] && $::env(XMPP_SERVER) eq "ejabberd") || [info exists ::env(XMPP_OPENFIRE_OURS)]} }
    # The id the server lists the agent $ua under.
    proc clientId {ua} {
        variable TEST
        if {![server_cam]} { return "client/$ua" }
        set it [entry [wait_call tacky clients list -acc $TEST] $ua]
        if {$it eq ""} { error "$ua is not listed" }
        dict get $it id
    }
    variable RevokeAnswer [expr {[server_cam] ? "ok" : "error"}]

    test clients-int-revoke-of-the-linked-phone-kills-its-token \
        {clients revoke of a linked phone that signed out: Prosody answers the password-reset-required error, since link_device's session signed in with the password under the phone's user-agent id and the server records the phone as password-authenticated; ejabberd's module answers success and forgets it; either way the phone's FAST token is revoked and its next sign-in is refused} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            set phone [linkPhone]
            set c [dict get $phone conn]
            signOut $c
            lassign [call tacky clients revoke -acc $TEST -id [clientId [dict get $phone ua]]] status msg
            set answer [revoked $status $msg [dict get $phone ua]]
            dict set ::test::clients_int::Dev($c) ready 0
            $c connect
            set refused [waitDev $c autherror]
            list {*}$answer [expr {$refused ne ""}] [dict get $::test::clients_int::Dev($c) ready]
        } -result [list $RevokeAnswer 1 1 0]

    test clients-int-revoke-of-a-password-session \
        {clients revoke of a device that signed in with the password and signed out: Prosody fails it with the password-reset-required answer; ejabberd's module answers success and forgets it, and the password still signs it in} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            set ua [newUa]
            set c [device -password testpass -user-agent-id $ua -device-name "Integration laptop"]
            $c connect
            waitDev $c ready
            signOut $c
            lassign [call tacky clients revoke -acc $TEST -id [clientId $ua]] status msg
            set answer [revoked $status $msg $ua]
            if {![server_cam]} { return $answer }
            dict set ::test::clients_int::Dev($c) ready 0
            $c connect
            list {*}$answer [waitDev $c ready]
        } -result [expr {[server_cam] ? {ok 1 1} : {error 1}}]

    test clients-int-list-marks-this-device \
        {clients list marks the asking device self (2 by its bound resource where the server lists sessions, 1 by its user agent elsewhere), the linked phone and every other row 0} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            set phone [linkPhone]
            set clients [wait_call tacky clients list -acc $TEST]
            set me [entry $clients [field $TEST user_agent_id]]
            set it [entry $clients [dict get $phone ua]]
            if {$me eq "" || $it eq ""} { error "missing from the list: $clients" }
            # Other suites' clients may be listed too: one row alone is this device.
            list [dict get $me self] [dict get $it self] \
                [llength [lsearch -all -not -exact [lmap c $clients { dict get $c self }] 0]]
        } -result [list [expr {[server_cam] ? 2 : 1}] 0 1]

    test clients-int-revoke-of-this-device-is-refused \
        {clients revoke of the asking device's own id, without force, is refused in words and the device stays connected} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            set me [entry [wait_call tacky clients list -acc $TEST] [field $TEST user_agent_id]]
            if {$me eq ""} { error "this device is not listed" }
            lassign [call tacky clients revoke -acc $TEST -id [dict get $me id]] status msg
            list $status [string match "This is the device you are using now*" $msg] \
                [tacky conn state -acc $TEST]
        } -result {error 1 connected}

    test clients-int-revoke-of-an-unknown-client-fails \
        {clients revoke of an id the server never saw answers an error} \
        -constraints {withServer clientAccess notMongoose notPlainOpenfire} \
        -setup { ::test::clients_int::bringUp } \
        -cleanup { ::test::clients_int::cleanup } \
        -body {
            variable TEST
            lindex [call tacky clients revoke -acc $TEST -id "client/[newUa]"] 0
        } -result error
}
