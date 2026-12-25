# Integration tests for tacky_blocking (XEP-0191) against a real server.
#
# Unlike test_muc_edit.tcl and friends, this one starts by asserting the
# server actually advertises urn:xmpp:blocking at all -- with_prosody.sh
# enables "blocklist" and with_ejabberd.sh enables mod_blocking specifically
# for this suite; without either, every other test here would pass
# vacuously (romeo never blocks anyone, so of course juliet's message
# doesn't arrive... because nothing here does anything).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::blocking_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    variable _awaitCounter 0

    # Same shape as test_muc_edit.tcl's: register a listener, run $script,
    # return the event's argument list once it fires.
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]

        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""

        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]

        uplevel 1 $script

        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }

        tacky unlisten $tag
        return [set $var]
    }

    # tacky_blocking's disco#info + blocklist refresh runs on <Ready>,
    # independently of message.tcl's catchup -- bringUp's wait_events
    # already covers the latter, so poll for this one rather than race it.
    proc waitBlockingReady {acc} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {![[tacky client $acc] blocking supported]} {
            if {[clock milliseconds] > $deadline} {
                error "blocking supported never became true for $acc\
                    -- does the test server enable urn:xmpp:blocking?"
            }
            update
            after 50
        }
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable JULIET

        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass \
            -domain $HOST -username juliet

        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET

        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        }
        # Plain chat both ways: what is asserted is the server's silence,
        # and OMEMO brings rows of its own into it (a session notice is a
        # <New>; a first message not yet encrypted for romeo's device reads
        # "[OMEMO] Message not encrypted for this device": 2026-11-07, both
        # servers).
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        waitBlockingReady $ROMEO
        clearBlocklist
    }

    # The blocklist lives on the server, so it outlives the front end: a test
    # that ends with juliet blocked would silence her for every suite after
    # this one (test_message.tcl runs juliet -> romeo throughout). Cleared
    # going in as well, against a run that died mid-test.
    proc clearBlocklist {} {
        variable ROMEO
        if {[llength [[tacky client $ROMEO] blocking list]] == 0} return
        [tacky client $ROMEO] blocking unblock_all
        blocklistBecomes $ROMEO {}
    }

    # Poll until $acc's cached blocklist equals $want (a sorted list of bare
    # JIDs), or fail. The server pushes every change to the requesting
    # resource as well as answering it, and the module then re-fetches, so
    # one operation yields two or three <Changed> events; waiting for "the"
    # event after an operation picks up the previous one's tail.
    proc blocklistBecomes {acc want {ms 5000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[[tacky client $acc] blocking list] eq $want} return
            update
            after 50
        }
        error "blocklist of $acc is {[[tacky client $acc] blocking list]},\
            wanted {$want}"
    }

    proc cleanup {} {
        catch {clearBlocklist}
        catch {tacky destroy}
    }

    # juliet -> romeo, plain chat. `message send -chat` names the peer.
    proc julietSays {body} {
        variable ROMEO
        variable JULIET
        [tacky client $JULIET] message send -chat $ROMEO -body $body
    }

    # 1 when romeo's <New> from juliet arrives within $ms, else 0. Leaves
    # nothing armed behind, so a late arrival cannot leak into the next wait.
    # A positive expectation gets the suite's budget: the first message to a
    # contact waits for OMEMO device lists and bundles before it goes out. A
    # negative one is a bounded silence.
    #
    # Only a <New> carrying $body counts: another row of the chat can come
    # in the silence after the block (an OMEMO session notice did,
    # 2026-11-05 and 2026-11-07, Prosody), and that is not her new message
    # arriving. Any other <New> goes to stderr.
    proc romeoHears {body {ms 10000}} {
        variable ROMEO
        variable JULIET
        set flag [testwait::Flag]
        set tag [namespace tail $flag]
        tacky listen -tag $tag message <New> -acc $ROMEO -jid $JULIET \
            [list ::test::blocking_int::Heard $flag $body]
        julietSays $body
        set got [expr {![catch {testwait::Block $flag $ms "message <New>"}]}]
        tacky unlisten $tag
        unset -nocomplain $flag
        return $got
    }

    proc Heard {flag body ev} {
        set text [expr {[dict exists $ev -message] ? [::test::helpers::msgText [dict get $ev -message]] : ""}]
        if {$text eq $body} {
            ::testwait::Seen $flag $ev
        } else {
            puts stderr "blocking: a <New> waiting for \"$body\": \"$text\" ($ev)"
        }
    }

    set common {
        -constraints withServer
        -setup { ::test::blocking_int::bringUp }
        -cleanup { ::test::blocking_int::cleanup }
    }

    test blocking-int-server-supports-blocking \
        {the test server actually advertises urn:xmpp:blocking -- if this fails, every other test here is vacuous} \
        {*}$common \
        -body {
            variable ROMEO
            list [[tacky client $ROMEO] blocking supported] \
                [[tacky client $ROMEO] blocking list]
        } -result {1 {}}

    # Not on Openfire (`notOpenfire`): 5.1.2 takes the block (the result,
    # the push, the blocklist after it name juliet) and still delivers her
    # next message to the session that blocked her.
    test blocking-int-block-then-message-is-not-delivered \
        {once romeo blocks juliet, her message to him never arrives; a control message before proves the path} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            variable ROMEO
            variable JULIET

            # Control: the path juliet -> romeo works before the block, so
            # the silence after it is the server's doing.
            set before [romeoHears "before the block"]

            [tacky client $ROMEO] blocking block -jid $JULIET
            blocklistBecomes $ROMEO $JULIET
            set after [romeoHears "should not arrive" 3000]

            list $before [[tacky client $ROMEO] blocking list] $after
        } -result {1 juliet@example.local 0}

    test blocking-int-unblock-restores-delivery \
        {unblocking juliet lets her messages back in} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET

            [tacky client $ROMEO] blocking block -jid $JULIET
            blocklistBecomes $ROMEO $JULIET
            [tacky client $ROMEO] blocking unblock -jid $JULIET
            blocklistBecomes $ROMEO {}

            romeoHears "after the unblock"
        } -result 1

    test blocking-int-list-survives-reconnect \
        {the blocklist is the server's: a fresh session fetches it back} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET

            [tacky client $ROMEO] blocking block -jid $JULIET
            blocklistBecomes $ROMEO $JULIET
            tacky account disable -acc $ROMEO
            set seen [expect_events {{blocking <Changed> -acc romeo@example.local}}]
            tacky account enable -acc $ROMEO
            wait_expected $seen
            [tacky client $ROMEO] blocking list
        } -result {juliet@example.local}
}
