# The stranger rule against a real server (anotherim-js issue 85): with
# `messages_from_strangers` at 0, someone the account wrote to is no
# stranger, so their answer is kept, live and by the catch-up.
#
# "Alice writes to Bob, who is not in her contacts. Bob gets it. Bob
# answers 'tset', corrects it to 'test'. Alice sees nothing": both stanzas
# were dropped as a stranger's, and the catch-up dropped them the same way.
#
# Alice and Bob are strangera and strangerb, accounts no other suite signs
# in to: no roster item between them, archives holding this suite's
# messages alone. Bob's words go on the wire as written (writeImmediate),
# as the issue's Gajim sent them; this process's own Bob is under the same
# installation-wide rule and is not what is tested.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::strangers_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ALICE strangera@example.local
    variable BOB strangerb@example.local
    # The strangers-allowed case's pair: Alice's archive must hold nothing
    # she wrote to Bob, and the first pair's cases leave it there.
    variable CAROL strangerc@example.local
    variable DAVE strangerd@example.local

    variable _n 0

    # Run $script and wait for the event the listener names; its args.
    proc await {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set var [namespace current]::_ev[incr [namespace current]::_n]
        set $var ""
        set tag [tacky listen {*}[lrange $args 0 end-1] \
            [list apply {{var ev} { set $var $ev }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        set $var
    }

    # Bob's stream answers a ping once what he wrote before it is through:
    # the server handles one stream's stanzas in order, so by then each is
    # archived.
    proc flushBob {} {
        variable BOB
        variable HOST
        variable TIMEOUT
        set ::test::strangers_int::pinged 0
        [tacky client $BOB] iq request -type get -to $HOST \
            -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{args} { set ::test::strangers_int::pinged 1 }}}
        wait_var ::test::strangers_int::pinged $TIMEOUT
    }

    proc bobWrites {id body {replaces ""}} {
        variable ALICE
        [tacky client $::test::strangers_int::BOB] conn writeImmediate \
            [j message -type chat -to $ALICE -id $id {
                j body -body $body
                if {$replaces ne ""} {
                    j replace -ns urn:xmpp:message-correct:0 -id $replaces
                }
            }]
    }

    # Alice's 1:1 chat with Bob as text, oldest first: the rows of this
    # case's $tag, with the tag cut (the server keeps the archive across
    # the cases, and each case's store is fresh).
    proc aliceSees {tag} {
        variable ALICE
        variable BOB
        set out {}
        foreach m [dict get [[tacky client $ALICE] message messagestore get latest $BOB] messages] {
            set text [::test::helpers::msgText $m]
            if {[string match "* $tag" $text]} { lappend out [string range $text 0 end-[string length " $tag"]] }
        }
        return $out
    }

    # Alice writes to Bob in the clear, and the server takes it.
    proc aliceWrites {body} {
        variable ALICE
        variable BOB
        set alice [tacky client $ALICE]
        $alice omemo set_enabled -jid $BOB -value 0
        await message <Confirmed> -acc $ALICE -jid $BOB {
            $alice message send -chat $BOB -body $body
        }
    }

    # Wait until $script is true, polling; an error past $ms.
    proc waitUntil {script {ms 60000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "timed out waiting for $script" }
            set ::test::strangers_int::tick 0
            after 200 {set ::test::strangers_int::tick 1}
            vwait ::test::strangers_int::tick
        }
    }

    # Alice writes to Bob under OMEMO (the issue's first message): the
    # send waits for his keys, fetched though he is no contact; her row's
    # encryption. Bob's device is on both his lists on the server first:
    # his catch-up can be done before his fresh device is published, and a
    # list Alice reads then names no device (an earlier case's, retired),
    # so her send fails at once as one to a peer with no OMEMO, and as a
    # stranger's his list's +notify never reaches her (2 runs in 4 on a
    # loaded host, Prosody mostly).
    proc aliceWritesSealed {body} {
        variable ALICE
        variable BOB
        set bob [tacky client $BOB]
        waitUntil {[llength [$bob omemo ListedProfiles $BOB [$bob omemo device_id]]] == 2} 30000
        set alice [tacky client $ALICE]
        $alice omemo set_enabled -jid $BOB -value 1
        await message <Confirmed> -acc $ALICE -jid $BOB {
            $alice message send -chat $BOB -body $body
        }
        foreach m [dict get [$alice message messagestore get latest $BOB] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return [dict get $m encryption] }
        }
        return ""
    }

    proc setup {} {
        variable ALICE
        variable BOB
        variable HOST
        variable TIMEOUT
        server_tacky
        # server_tacky opens the door for the rig's accounts; this suite is
        # about it shut, as it is unless a host sets it.
        tacky setting set -key messages_from_strangers -value 0
        foreach acc [list $ALICE $BOB] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        }
        tacky account enable -acc $ALICE
        tacky account enable -acc $BOB
        wait_events [list \
            [list message <CatchupDone> -acc $ALICE -jid ""] \
            [list message <CatchupDone> -acc $BOB -jid ""]] $TIMEOUT
    }

    proc cleanup {} {
        catch {server_tacky_destroy}
        catch {tacky destroy}
    }

    set common {
        -setup { ::test::strangers_int::setup }
        -cleanup { ::test::strangers_int::cleanup }
    }

    test strangers-int-reply-to-what-we-wrote-is-kept \
        {Bob, not in Alice's roster, is dropped until she writes to him; then what he had written comes, and his answer and its correction are stored and shown} \
        {*}$common -constraints withServer -body {
            variable ALICE
            variable BOB
            set tag [clock milliseconds]
            set blocked [await message <Blocked> -acc $ALICE {
                bobWrites before-$tag "unasked $tag"
            }]
            aliceWrites "hi bob $tag"
            set new [await message <New> -acc $ALICE -jid $BOB {
                bobWrites tset-$tag "tset $tag"
            }]
            set edited [await message <Edited> -acc $ALICE -jid $BOB {
                bobWrites test-$tag "test $tag" tset-$tag
            }]
            # What was held back comes from the archive, in its own time.
            waitUntil {"unasked" in [aliceSees $tag]} 15000
            list [dict get $blocked -from] [dict get $blocked -reason] \
                [expr {[::test::helpers::msgText [dict get $new -message]] eq "tset $tag"}] \
                [expr {[::test::helpers::msgText [dict get $edited -message]] eq "test $tag"}] \
                [aliceSees $tag]
        } -result {strangerb@example.local stranger 1 1 {unasked {hi bob} test}}

    test strangers-int-reply-while-away-comes-by-the-catchup \
        {Bob answers while Alice is signed out; her catch-up stores his answer, corrected, rather than dropping it as a stranger's} \
        {*}$common -constraints withServer -body {
            variable ALICE
            variable BOB
            variable TIMEOUT
            set tag [clock milliseconds]
            aliceWrites "hi bob $tag"
            tacky account disable -acc $ALICE
            bobWrites tset-$tag "tset $tag"
            bobWrites test-$tag "test $tag" tset-$tag
            flushBob
            await message <CatchupDone> -acc $ALICE -jid "" {
                tacky account enable -acc $ALICE
            }
            aliceSees $tag
        } -result {{hi bob} test}

    test strangers-int-omemo-first-message-plain-reply-is-kept \
        {the issue's exact case: Alice's first message to Bob is OMEMO; his plain answer and its correction are kept, nothing blocked} \
        {*}$common -constraints withServer -body {
            variable ALICE
            variable BOB
            set tag [clock milliseconds]
            set enc [aliceWritesSealed "hi bob $tag"]
            set btag [tacky listen message <Blocked> -acc $ALICE \
                [list apply {{ev} { lappend ::test::strangers_int::blocked $ev }}]]
            set ::test::strangers_int::blocked {}
            try {
                set new [await message <New> -acc $ALICE -jid $BOB {
                    bobWrites tset-$tag "tset $tag"
                }]
                set edited [await message <Edited> -acc $ALICE -jid $BOB {
                    bobWrites test-$tag "test $tag" tset-$tag
                }]
            } finally {
                tacky unlisten $btag
            }
            list $enc [llength $::test::strangers_int::blocked] \
                [expr {[::test::helpers::msgText [dict get $new -message]] eq "tset $tag"}] \
                [expr {[::test::helpers::msgText [dict get $edited -message]] eq "test $tag"}] \
                [aliceSees $tag]
        } -result {omemo 0 1 1 {{hi bob} test}}

    test strangers-int-dropped-then-strangers-allowed \
        {what the rule dropped before Alice wrote: allowing strangers and reading the chat again does not bring it back; Bob becoming a contact does (59fbe51d)} \
        -setup {
            namespace eval ::test::strangers_int {
                variable ALICE $CAROL
                variable BOB $DAVE
                setup
            }
        } -cleanup {
            namespace eval ::test::strangers_int {
                cleanup
                variable ALICE strangera@example.local
                variable BOB strangerb@example.local
            }
        } -constraints withServer -body {
            variable ALICE
            variable BOB
            set tag [clock milliseconds]
            await message <Blocked> -acc $ALICE {
                bobWrites before-$tag "unasked $tag"
            }
            tacky setting set -key messages_from_strangers -value 1
            await message <New> -acc $ALICE -jid $BOB {
                bobWrites after-$tag "after $tag"
            }
            flushBob
            # What opening the chat asks: its newest page.
            set ::test::strangers_int::hist 0
            tacky message history -acc $ALICE -chat $BOB -limit 50 \
                -command {apply {{args} { set ::test::strangers_int::hist 1 }}}
            wait_var ::test::strangers_int::hist 30000
            after 2000 {set ::test::strangers_int::tick 1}
            vwait ::test::strangers_int::tick
            set open [aliceSees $tag]
            tacky setting set -key messages_from_strangers -value 0
            server_befriend $ALICE $BOB
            set ok [catch {waitUntil {"unasked" in [aliceSees $tag]} 30000}]
            list $open [aliceSees $tag]
        } -result {after {unasked after}}

    # The request waits, the user looks into the chat, more is written, and
    # the user says yes: by a word of theirs, or by the roster.
    foreach {how a b yes said} {
        word strangere strangerf { aliceWrites "who is it? $tag" } {{who is it?}}
        roster strangerg strangerh { server_befriend $ALICE $BOB } {}
    } {
        test strangers-int-a-strangers-chat-opened-and-then-the-yes-$how \
            "a stranger's words, dropped live, are not read from the archive by opening the chat, twice; the yes ($how) brings them all, in order" \
            -setup [string map [list @A@ $a @B@ $b] {
                namespace eval ::test::strangers_int {
                    variable ALICE @A@@example.local
                    variable BOB @B@@example.local
                    setup
                }
            }] -cleanup {
                namespace eval ::test::strangers_int {
                    cleanup
                    variable ALICE strangera@example.local
                    variable BOB strangerb@example.local
                }
            } -constraints withServer -body [string map [list @YES@ $yes @N@ [expr {3 + [llength $said]}]] {
                variable ALICE
                variable BOB
                set tag [clock milliseconds]
                set open {}
                foreach n {one two three} {
                    await message <Blocked> -acc $ALICE { bobWrites $n-$tag "$n $tag" }
                    if {$n eq "two"} continue
                    flushBob
                    set ::test::strangers_int::hist -
                    tacky message history -acc $ALICE -chat $BOB -limit 50 \
                        -command {set ::test::strangers_int::hist}
                    waitUntil {$::test::strangers_int::hist ne "-"} 30000
                    lappend open $::test::strangers_int::hist [aliceSees $tag]
                }
                @YES@
                catch {waitUntil {[llength [aliceSees $tag]] >= @N@} 30000}
                lappend open [aliceSees $tag]
            }] -result [list {} {} {} {} [concat {one two three} $said]]
    }
}
