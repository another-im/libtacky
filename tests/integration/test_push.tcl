# Integration tests for tacky_push (XEP-0357) against a real server.
#
# Like test_blocking.tcl: starts by asserting the server actually advertises
# urn:xmpp:push:0 at all -- with_ejabberd.sh enables mod_push specifically
# for this suite (mod_push ships in ejabberd core, unlike Prosody's
# community-only mod_cloud_notify, so this suite runs there, not against
# with_prosody.sh). Registration only: mod_push accepts enable/disable for
# any syntactically valid service JID regardless of whether anything answers
# there, which is exactly the tacky_push <-> server contract this checks --
# actual delivery to a Push Service is mod_apush/apushd's contract, tested
# nowhere near this in-process suite.
#
# Not on MongooseIM (`notMongoose`): its mod_event_pusher lists
# urn:xmpp:push:0 in the server's disco#info, not in the account's bare
# JID's, where XEP-0357 §5 has a client look (and libtacky does), so the
# client takes push for unsupported and enables nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::push_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    # Somebody else's push service: anotherim-server's own, push.<domain>,
    # takes its apps' registrations alone.
    variable SERVICE_JID "push.example.org"

    # tacky_push's disco#info runs on <Ready>, independently of message.tcl's
    # catchup -- bringUp's wait_events already covers the latter, so poll for
    # this one rather than race it. "unknown" is the not-yet-answered state,
    # not a real answer, so waiting past it (rather than for "supported"
    # specifically) still lets the vacuous-if-unsupported test below fail
    # loudly against a server that genuinely lacks mod_push.
    proc waitPushSettled {acc} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {[[tacky client $acc] push supported] eq "unknown"} {
            if {[clock milliseconds] > $deadline} {
                error "push supported never resolved for $acc\
                    -- does the test server enable mod_push?"
            }
            update
            after 50
        }
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO

        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account enable -acc $ROMEO

        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        } 30000
        waitPushSettled $ROMEO
    }

    proc cleanup {} {
        variable ROMEO
        variable SERVICE_JID
        catch {
            [tacky client $ROMEO] push remove_target \
                -serviceJid $SERVICE_JID -node int-test
        }
        catch {tacky destroy}
    }

    # Polls $varName (a fully-qualified global) until it is non-empty, or
    # fails -- push enable/disable answer through a plain -command/-onerror
    # callback, not the tacky event bus, so there is no event to wait_events
    # for here.
    proc waitSet {varName {ms 5000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[set $varName] ne ""} { return [set $varName] }
            update
            after 50
        }
        error "$varName was never set"
    }

    set common {
        -constraints {withServer notMongoose}
        -setup { ::test::push_int::bringUp }
        -cleanup { ::test::push_int::cleanup }
    }

    test push-int-server-supports-push \
        {the test server actually advertises urn:xmpp:push:0 -- if this fails, every other test here is vacuous} \
        {*}$common \
        -body {
            variable ROMEO
            [tacky client $ROMEO] push supported
        } -result supported

    test push-int-enable-is-accepted \
        {a real server accepts enable for a syntactically valid service JID} \
        {*}$common \
        -body {
            variable ROMEO
            variable SERVICE_JID
            set ::_push_int_result ""
            [tacky client $ROMEO] push enable -serviceJid $SERVICE_JID -node int-test \
                -command {apply {{_} { set ::_push_int_result ok }}} \
                -onerror {apply {{msg} { set ::_push_int_result "error: $msg" }}}
            set result [waitSet ::_push_int_result]
            unset ::_push_int_result
            set result
        } -result ok

    test push-int-disable-is-accepted \
        {a real server accepts disable for the same target} \
        {*}$common \
        -body {
            variable ROMEO
            variable SERVICE_JID
            set ::_push_int_result ""
            [tacky client $ROMEO] push enable -serviceJid $SERVICE_JID -node int-test \
                -command {apply {{_} { set ::_push_int_result enabled }}}
            waitSet ::_push_int_result
            set ::_push_int_result ""
            [tacky client $ROMEO] push disable -serviceJid $SERVICE_JID -node int-test \
                -command {apply {{_} { set ::_push_int_result ok }}} \
                -onerror {apply {{msg} { set ::_push_int_result "error: $msg" }}}
            set result [waitSet ::_push_int_result]
            unset ::_push_int_result
            set result
        } -result ok

    test push-int-settarget-is-accepted-and-reflected-in-targets \
        {set_target succeeds against a vanilla server even carrying an
         apush-only option (pushModule) it has never heard of -- the
         reverse-compat fallback this suite exists to check, since neither
         mod_apush nor apushd is anywhere near this rig} \
        {*}$common \
        -body {
            variable ROMEO
            variable SERVICE_JID
            [tacky client $ROMEO] push set_target -serviceJid $SERVICE_JID -node int-test \
                -options {pushModule exampleTest}
            set targets [[tacky client $ROMEO] push targets]
            list [llength $targets] [dict get [lindex $targets 0] node]
        } -result {1 int-test}
}
