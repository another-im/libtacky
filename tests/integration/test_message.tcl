# Backported from legacy-tacky/tests/tacky_integration/test_message.tcl on
# 2026-09-18. The one change: both `tacky_init` calls (setup, and the restart
# inside message-int-catchup-populates) became `server_tacky`, which makes the
# front end transient and hands it the test server's certificate
# (`-tls-ca $::env(SPOOF_SSL_CERT)`); without it no connection completes
# against the launcher's self-signed server. `tacky message send/history/
# search`, the message events, `messagestore get latest` and `hole add|list`
# are unchanged in this tree, so every test body is as it was.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::message_int {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    variable _awaitCounter 0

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

    # awaitEvent's, for the first event $test (an expression over the
    # event's dict, `ev`) holds for: a catch-up of earlier cases' rows may
    # bring their events into the window too (2026-11-07, both servers:
    # an <Edited> of another row, with another text, taken for this one).
    proc awaitEventWhere {test args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]
        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""
        set tag [tacky listen {*}$listenerArgs [list apply {{var test ev} {
            if {[set $var] eq "" && [expr $test]} { set $var $ev } \
            else { puts stderr "awaitEventWhere: passed over $ev" }
        }} $var $test]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1] where $test: $msg"
        }
        tacky unlisten $tag
        return [set $var]
    }

    # Helper: call tacky message history with -command and wait for result
    proc historyWait {args} {
        variable TIMEOUT
        set var [namespace current]::_hist_[incr [namespace current]::_awaitCounter]
        set ${var}_done 0

        tacky message history {*}$args \
            -command [list apply {{dv rv result} {
                set $rv $result
                set $dv 1
            }} ${var}_done $var]

        wait_var ${var}_done $TIMEOUT
        return [set $var]
    }

    # Helper: call tacky message search with -command and wait for result
    proc searchWait {args} {
        variable TIMEOUT
        set var [namespace current]::_search_[incr [namespace current]::_awaitCounter]
        set ${var}_done 0

        # A failure answers as {error TEXT}.
        tacky message search {*}$args \
            -command [list apply {{dv rv result} {
                set $rv $result
                set $dv 1
            }} ${var}_done $var] \
            -onerror [list apply {{dv rv err} {
                set $rv [list error $err]
                set $dv 1
            }} ${var}_done $var]

        wait_var ${var}_done $TIMEOUT
        return [set $var]
    }

    # $romeoSm 0 brings Romeo up without stream management (conn -sm 0), on
    # the same server. $pair names the two accounts (user and password each)
    # that play Romeo and Juliet: romeo and juliet unless a case asks for a
    # pair of its own; cleanup gives the names back.
    proc setup {{romeoSm 1} {pair {romeo romeopass juliet julietpass}}} {
        variable HOST
        variable ROMEO
        variable JULIET

        lassign $pair ruser rpass juser jpass
        set ROMEO $ruser@$HOST
        set JULIET $juser@$HOST

        server_tacky
        tacky account add -acc $ROMEO -password $rpass \
            -domain $HOST -username $ruser
        tacky account add -acc $JULIET -password $jpass \
            -domain $HOST -username $juser

        if {!$romeoSm} {
            [tacky client $ROMEO] conn configure -sm 0
        }
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET

        # Wait for both connections to be ready and catchup done
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]]
    }

    proc cleanup {} {
        variable HOST
        catch {tacky destroy}
        set [namespace current]::ROMEO romeo@$HOST
        set [namespace current]::JULIET juliet@$HOST
    }

    # Send a message from juliet to romeo and wait for it to be received
    proc sendAndReceive {body} {
        variable ROMEO
        variable JULIET

        # The <New> of this body: another row of the chat (an OMEMO session
        # notice is one) can come first and would be taken for it
        # (2026-11-07, Prosody: a forward of the notice's row, a search
        # before the needle was stored).
        variable Want $body
        set ev [awaitEventWhere {[::test::helpers::msgText [dict get $ev -message]] eq $::test::message_int::Want} \
                message <New> -acc $ROMEO -jid $JULIET {
            set client [tacky client $JULIET]
            $client conn writeImmediate [j message \
                -type chat -to $ROMEO {
                    j body -body $body
                }]
        }]
        return $ev
    }

    set common {
        -constraints withServer
        -setup { ::test::message_int::setup }
        -cleanup { ::test::message_int::cleanup }
    }

    # -- A host's spelling of a JID is not a second account or chat ---
    #
    # RFC 7622 compares the localpart and the domain without case: an
    # account added as Casea@EXAMPLE.local signs in, its events carry
    # casea@example.local before and after the bind, and a send to
    # CASEB@Example.Local and the reply are one chat whichever spelling
    # history asks by. The pair is this case's own (_lib.sh): romeo's and
    # juliet's sessions and devices of earlier suites stay out of it.

    test message-int-mixed-case-acc-and-chat \
        {an account and a chat named in capitals are the server's one account and one chat} \
        -constraints withServer \
        -setup {
            server_tacky
            set ::test::message_int::accs {}
            set ::test::message_int::tag [tacky listen conn <State> [list apply {{argsL} {
                lappend ::test::message_int::accs [dict get $argsL -acc]
            }}]]
        } \
        -cleanup {
            catch {tacky unlisten $::test::message_int::tag}
            ::test::message_int::cleanup
        } \
        -body {
            variable HOST
            tacky account add -acc Casea@EXAMPLE.local -password caseapass
            tacky account add -acc caseb@$HOST -password casebpass
            tacky account enable -acc CASEA@example.LOCAL
            tacky account enable -acc caseb@$HOST
            wait_events [list \
                [list conn <State> -acc casea@$HOST -state connected] \
                [list conn <State> -acc caseb@$HOST -state connected] \
                [list message <CatchupDone> -acc casea@$HOST -jid ""] \
                [list message <CatchupDone> -acc caseb@$HOST -jid ""]]
            tacky omemo set_enabled -acc Casea@Example.Local -jid CASEB@Example.Local -value 0
            tacky omemo set_enabled -acc caseb@$HOST -jid Casea@Example.Local -value 0
            set heard [awaitEvent message <New> -acc caseb@$HOST -jid casea@$HOST {
                tacky message send -acc Casea@Example.Local -chat CASEB@Example.Local -body "to juliet"
            }]
            set back [awaitEvent message <New> -acc casea@$HOST -jid caseb@$HOST {
                tacky message send -acc caseb@$HOST -chat CASEA@EXAMPLE.LOCAL -body "to romeo"
            }]
            # Only this case's bodies are counted, and every chat stored
            # must be in one spelling, caseb's among them.
            set bodies {}
            foreach m [historyWait -acc CASEA@example.local -chat Caseb@EXAMPLE.local -limit 50] {
                set text [::test::helpers::msgText $m]
                if {$text in {{to juliet} {to romeo}}} { lappend bodies $text }
            }
            set chats [lsort -unique [lmap r [[tacky client casea@$HOST] message messagestore rows] {
                dict get $r chat_jid }]]
            list [tacky account list] [lsort -unique $::test::message_int::accs] \
                [::test::helpers::msgText [dict get $heard -message]] \
                [::test::helpers::msgText [dict get $back -message]] \
                [lsort $bodies] \
                [expr {"caseb@$HOST" in $chats}] \
                [lmap c $chats { if {$c eq [string tolower $c]} continue; set c }]
        } -result {{casea@example.local caseb@example.local} {casea@example.local caseb@example.local} {to juliet} {to romeo} {{to juliet} {to romeo}} 1 {}}

    # -- Basic: history returns messages after send ---

    test message-int-history-after-send \
        {history returns messages sent between contacts} \
        {*}$common \
        -body {
            sendAndReceive "hello from juliet"

            set result [historyWait -acc $ROMEO -chat $JULIET -limit 50]

            set found 0
            foreach msg $result {
                if {[::test::helpers::msgText $msg] eq "hello from juliet"} {
                    set found 1
                }
            }
            set found
        } -result {1}

    # -- Without stream management a 1:1 send is confirmed in the session ---
    #
    # No SM ack and no echo: the ping the session sends behind the send is
    # what confirms it (RFC 6120 §10.1, in-order processing). Before, the
    # row stayed pending until the next reconnect's catch-up.

    test message-int-send-confirmed-without-sm \
        {without SM a 1:1 send is confirmed by the server in the same session} \
        -constraints withServer \
        -setup { ::test::message_int::setup 0 } \
        -cleanup { ::test::message_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            set romeo [tacky client $ROMEO]
            $romeo omemo set_enabled -jid $JULIET -value 0
            # The confirmation comes from Romeo's server and may come before
            # Juliet has the message, so wait for both.
            set heard [awaitEvent message <New> -acc $JULIET -jid $ROMEO {
                set confirmed [awaitEvent message <Confirmed> -acc $ROMEO -jid $JULIET {
                    $romeo message send -chat $JULIET -body "sent without sm"
                }]
            }]
            list [dict get [$romeo conn status] sm_enabled] \
                [dict get $confirmed -server_status] \
                [::test::helpers::msgText [dict get $heard -message]]
        } -result {0 {} {sent without sm}}

    # -- MAM backfill works when local data is insufficient ---

    test message-int-mam-backfill \
        {history triggers MAM backfill and returns results via callback} \
        {*}$common \
        -body {
            for {set i 0} {$i < 3} {incr i} {
                sendAndReceive "msg $i"
            }

            set result [historyWait -acc $ROMEO -chat $JULIET -limit 50]

            set count 0
            foreach msg $result {
                if {[string match "msg *" [::test::helpers::msgText $msg]]} {
                    incr count
                }
            }
            expr {$count >= 3}
        } -result {1}

    # -- Search against a real archive ---
    #
    # Prosody advertises no fulltext field, so a remote search must say so
    # rather than dropping the term and returning the tail of the archive.

    test message-int-search-local-finds-stored-body \
        {source local matches a body already in the store} \
        {*}$common \
        -body {
            sendAndReceive "a distinctive needle"
            historyWait -acc $ROMEO -chat $JULIET -limit 50

            set r [searchWait -acc $ROMEO -chat $JULIET -query "distinctive needle"]
            set found 0
            foreach msg [dict get $r messages] {
                if {[::test::helpers::msgText $msg] eq "a distinctive needle"} {
                    set found 1
                }
            }
            set found
        } -result {1}

    # Not on ejabberd nor Openfire: their archives search (Openfire's
    # monitoring plugin offers XEP-0431's {urn:xmpp:fulltext:0}fulltext in
    # its form and answers a search by it), so the premise fails there.
    test message-int-search-remote-reports-unsupported \
        {an archive advertising no fulltext field fails the search saying so, not answering the whole archive} \
        {*}$common -constraints {withServer notEjabberd notPlainOpenfire} \
        -body {
            sendAndReceive "another needle"
            historyWait -acc $ROMEO -chat $JULIET -limit 50

            set r [searchWait -acc $ROMEO -chat $JULIET \
                       -query "no-such-text-anywhere" -source remote]
            set r
        } -result {error {This server cannot search its archive}}

    test message-int-search-both-falls-back-to-store \
        {both still answers from the store when the archive cannot search} \
        {*}$common \
        -body {
            sendAndReceive "fallback needle"
            historyWait -acc $ROMEO -chat $JULIET -limit 50

            set r [searchWait -acc $ROMEO -chat $JULIET \
                       -query "fallback needle" -source both]
            set found 0
            foreach msg [dict get $r messages] {
                if {[::test::helpers::msgText $msg] eq "fallback needle"} {
                    set found 1
                }
            }
            list $found [dict exists $r error]
        } -result {1 0}

    # -- server_id is a valid archive ID ---
    #
    # Not on Openfire: a 1:1 message reaches the recipient with no XEP-0359
    # <stanza-id by='account'/> (Openfire stamps a room's messages only,
    # StanzaIDUtil being called by its MUC service alone), though the
    # account advertises urn:xmpp:mam:2, so the live row has no archive id.

    test message-int-server-id-valid \
        {stored server_id is a valid MAM archive ID} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            sendAndReceive "server id test"

            set result [historyWait -acc $ROMEO -chat $JULIET -limit 50]

            set msg [lindex $result end]
            set sid [dict get $msg server_id]
            expr {$sid ne ""}
        } -result {1}

    # -- Catchup on reconnect populates local store ---

    test message-int-catchup-populates \
        {DoCatchup on connect populates the local message store} \
        {*}$common \
        -body {
            sendAndReceive "catchup test msg"

            # Destroy and recreate — simulates app restart
            cleanup
            server_tacky
            tacky account add -acc $ROMEO -password romeopass \
                -domain $HOST -username romeo
            tacky account enable -acc $ROMEO

            wait_events {
                {message <CatchupDone> -acc romeo@example.local -jid ""}
            }

            set result [historyWait -acc $ROMEO -chat $JULIET -limit 50]

            set found 0
            foreach msg $result {
                if {[::test::helpers::msgText $msg] eq "catchup test msg"} {
                    set found 1
                }
            }
            set found
        } -result {1}

    # -- Holes ---

    # `message messagestore` is a snit -public component delegate: you
    # always have to call a subcommand on the same line. ms forwards
    # the subcommand inline so tests can stay readable.
    proc ms {acc args} {
        [tacky client $acc] message messagestore {*}$args
    }

    test message-int-reconnect-overlap-clears-hole \
        {reconnect places a hole; catchup overlap (preserved DB) sweeps it} \
        -constraints withServer \
        -setup { ::test::message_int::setup 1 {mamholea mamholeapass mamholeb mamholebpass} } \
        -cleanup { ::test::message_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET

            # Baseline: one message exchanged with both connected.
            sendAndReceive "before disconnect"
            if {[llength [dict get [ms $ROMEO get latest $JULIET] messages]] == 0} {
                error "baseline message not stored"
            }

            # Disable romeo (preserves DB + client; just disconnects).
            tacky account disable -acc $ROMEO

            # Juliet sends another message while romeo is offline. The
            # server archives it for romeo's account.
            set jclient [tacky client $JULIET]
            $jclient conn writeImmediate [j message \
                -type chat -to $ROMEO {
                    j body -body "during disconnect"
                }]
            after 300

            # Re-enable romeo. OnReady places a reconnect hole for
            # juliet, then DoCatchup pulls both messages; overlap on
            # "before disconnect" proves the bracket empty so the
            # hole sweeps.
            tacky account enable -acc $ROMEO
            wait_events {
                {message <CatchupDone> -acc romeo@example.local -jid ""}
            }

            llength [ms $ROMEO hole list $JULIET]
        } -result {0}

    # (This case's pair as the next one's: romeo's archive can hold more than
    # the first walk's pages, 1102 items late in a run on MongooseIM's rig,
    # and the hole such a walk rightly leaves at its far end was counted.)

    # The pair is one of its own, mamholea and mamholeb (tests/servers/
    # _lib.sh), which no other suite writes to: the case needs an archive with
    # nothing older than its anchor, or at least fewer than the 50 one page
    # takes, and romeo's archive with juliet holds what every suite before
    # this one left there (the calls' JMI, and since the sealed Muji legs of
    # d57c925d an empty OMEMO 0.3 key-exchange answer from each group-call
    # case), past 50 by now, so the page came back incomplete and the hole
    # moved to its far edge instead of going.
    test message-int-history-mam-complete-removes-hole \
        {history MAM with empty result + complete=true clears the bounding hole} \
        -constraints withServer \
        -setup { ::test::message_int::setup 1 {mamholea mamholeapass mamholeb mamholebpass} } \
        -cleanup { ::test::message_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET

            # Anchor: one message exchanged so we have a citizen to bound.
            set ev [sendAndReceive "anchor"]
            set ts [dict get $ev -message timestamp]

            # Manually place an older-side hole.
            ms $ROMEO hole add $JULIET older $ts
            if {[llength [ms $ROMEO hole list $JULIET]] != 1} {
                error "hole not placed; got [ms $ROMEO hole list $JULIET]"
            }

            # history -before $ts: local is empty older than the anchor
            # and bounded by the hole, so MAM fires. Server has
            # nothing older and returns empty + complete=true, so
            # OnFetch removes the bounding hole.
            historyWait -acc $ROMEO -chat $JULIET -before $ts -limit 50

            llength [ms $ROMEO hole list $JULIET]
        } -result {0}

    # -- A message named by its id (Message.id) across the wire ---
    #
    # Romeo's send is confirmed under the id it was stored with, and every
    # change after goes by id: his edit and retraction, Juliet's reaction,
    # each told on the other side under the id of that side's own row.

    test message-int-edit-react-retract-by-id \
        {edit, react and retract by -id reach the other side, each event naming its row by id} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            set romeo [tacky client $ROMEO]
            set juliet [tacky client $JULIET]
            $romeo omemo set_enabled -jid $JULIET -value 0
            $juliet omemo set_enabled -jid $ROMEO -value 0
            set heard [awaitEvent message <New> -acc $JULIET -jid $ROMEO {
                set confirmed [awaitEvent message <Confirmed> -acc $ROMEO -jid $JULIET {
                    set sent [awaitEvent message <New> -acc $ROMEO -jid $JULIET {
                        $romeo message send -chat $JULIET -body "by id"
                    }]
                }]
            }]
            set rid [dict get $sent -message id]
            set jid [dict get $heard -message id]
            set edited [awaitEventWhere {[::test::helpers::msgText [dict get $ev -message]] eq "by id, edited"} \
                    message <Edited> -acc $JULIET -jid $ROMEO {
                tacky message edit -acc $ROMEO -chat $JULIET -id $rid -body "by id, edited"
            }]
            set reacted [awaitEvent message <Reactions> -acc $ROMEO -jid $JULIET {
                tacky message react -acc $JULIET -chat $ROMEO -id $jid -emoji 👍
            }]
            set retracted [awaitEvent message <Retracted> -acc $JULIET -jid $ROMEO {
                tacky message retract -acc $ROMEO -chat $JULIET -id $rid
            }]
            list [expr {[dict get $confirmed -id] eq $rid}] \
                [expr {[dict get $edited -message id] eq $jid}] \
                [::test::helpers::msgText [dict get $edited -message]] \
                [expr {[dict get $reacted -id] eq $rid}] [dict keys [dict get $reacted -reactions]] \
                [expr {[dict get $retracted -id] eq $jid}]
        } -result {1 1 {by id, edited} 1 👍 1}

    # -- A forward's inner message keeps jabber:client on the wire ---------
    #
    # XEP-0297 §3.2: with no xmlns of its own the forwarded <message/> is
    # in urn:xmpp:forward:0, which a reader that goes by namespace
    # (slixmpp, Conversations) takes for no message. The server passes it
    # as written; the receiver's row keeps the stanza as it came.

    test message-int-forward-inner-message-is-jabber-client \
        {a forward crosses the server with its inner message in jabber:client} \
        {*}$common \
        -body {
            set romeo [tacky client $ROMEO]
            $romeo omemo set_enabled -jid $JULIET -value 0
            set ev [sendAndReceive "to be forwarded"]
            set ts [dict get $ev -message timestamp]
            set got [awaitEvent message <New> -acc $JULIET -jid $ROMEO {
                tacky message forward -acc $ROMEO -chat $JULIET -id [row_id $ROMEO $JULIET $ts] -to $JULIET
            }]
            set row [ms $JULIET rowAt $ROMEO [dict get $got -message timestamp]]
            list [dict get $got -message forward_from] \
                [regexp {<forwarded xmlns=.urn:xmpp:forward:0.>.*<message xmlns=.jabber:client.} \
                    [dict get $row raw_xml]]
        } -result [list $JULIET 1]

    # -- A stanza-id by the recipient that the sender wrote is not taken ---
    #
    # XEP-0359 §3: the recipient's server strips it, or (Prosody) delivers
    # it ahead of its own; either way the row's id is the server's. Not on
    # Openfire: it stamps no 1:1 message and strips nothing, so Juliet's
    # <stanza-id by='romeo@example.local' id='forged-me'/> reaches Romeo
    # as she wrote it, from an account advertising urn:xmpp:mam:2, whose
    # stanza-ids by the account a client takes.

    test message-int-forged-stanza-id-not-taken \
        {a stanza-id by Romeo that Juliet wrote is not the row's server_id} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            # The <New> of this body, not another row of the chat (an
            # OMEMO session notice, a line an earlier suite left).
            variable Want "sid forged"
            set ev [awaitEventWhere {[::test::helpers::msgText [dict get $ev -message]] eq $::test::message_int::Want} \
                    message <New> -acc $ROMEO -jid $JULIET {
                [tacky client $JULIET] conn writeImmediate [j message \
                    -type chat -to $ROMEO -id forged-1 {
                        j body -body "sid forged"
                        j stanza-id -ns urn:xmpp:sid:0 -id forged-me -by $ROMEO
                    }]
            }]
            set sid [dict get [ms $ROMEO rowAt $JULIET [dict get $ev -message timestamp]] server_id]
            list [expr {$sid ne ""}] [expr {$sid ne "forged-me"}]
        } -result {1 1}
}
