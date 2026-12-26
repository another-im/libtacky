# XEP-0401 against a real server (register.tcl, tacky/xmpp/account/invite.tcl):
# romeo asks his server for an invitation and for an account set aside, and
# what comes back is a XEP-0445 link `account parse_uri` reads as one.
# ejabberd 26.09's mod_invites and Prosody 13's mod_invites_adhoc both run
# the urn:xmpp:invite#* commands; the rigs let every user invite, and
# ejabberd's lets every user set an account aside (Prosody keeps that to its
# admins). Openfire has no XEP-0401 of its own (`notPlainOpenfire`; anotherim-server's image has it): the commands answer
# item-not-found. Nor has MongooseIM 6.10.0: both commands answer
# item-not-found there too (`notMongoose`); its create-account case below
# passes only because any error does.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::register_invite_int {
    variable HOST "example.local"
    variable ROMEO "romeo@example.local"

    proc setup {} {
        variable HOST
        variable ROMEO
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        } 30000
    }

    proc cleanup {} { catch {tacky destroy} }

    set common {
        -constraints {withServer notPlainOpenfire}
        -setup { ::test::register_invite_int::setup }
        -cleanup { ::test::register_invite_int::cleanup }
    }

    test register-invite-int-a-contact-invitation \
        {register invite answers a roster invitation to romeo carrying a preauth token, which account parse_uri reads} \
        {*}$common -constraints {withServer notPlainOpenfire notMongoose} -body {
            variable ROMEO
            set uri [wait_call tacky register invite -acc $ROMEO]
            set p [tacky account parse_uri -uri $uri]
            list [string match "xmpp:romeo@example.local?roster;preauth=*" $uri] \
                [expr {[dict getdef $p preauth ""] ne "" || [string match *preauth=?* $uri]}]
        } -result {1 1}

    test register-invite-int-an-account-set-aside \
        {register create_account fills ejabberd's form (username, roster-subscription) and answers a register link for that user} \
        {*}$common -constraints {withServer notProsody notPlainOpenfire notMongoose} -body {
            variable ROMEO
            set name "inv[clock microseconds]"
            set uri [wait_call tacky register create_account -acc $ROMEO -username $name -roster 1]
            string match "xmpp:$name@example.local?register;preauth=?*" $uri
        } -result 1

    test register-invite-int-create-account-is-the-admins-on-prosody \
        {Prosody keeps create-account to its admins: romeo's call fails in words} \
        {*}$common -constraints {withServer notEjabberd notOurOpenfire} -body {
            variable ROMEO
            set msg [wait_call_error tacky register create_account -acc $ROMEO -username x[clock microseconds]]
            expr {$msg ne ""}
        } -result 1
}
