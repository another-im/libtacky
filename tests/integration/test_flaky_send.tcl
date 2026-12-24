# Sends on a bad link: what a message sent while the connection is failing
# looks like once it is back, on both ends (the user's report of 2026-11-02:
# "when internet, during sending message, is bad, then on reconnecting the
# message may be duplicated (or even with some edit)").
#
# Romeo dials through a FlakyProxy, Juliet straight. The proxy forwards
# bytes both ways and can, per direction, drop what it reads (a link that
# lost its way back: the server has the message, Romeo never hears the
# <a/>) or hold it (a link that stalls), and kill the connection. The
# resume after a drop either works (the server's <resumed h/> says what it
# had) or does not come in time: a stall during the resume past
# -resume-timeout (5 s by default, here a few ms to stand for that stall)
# and the session gives the id up and binds afresh, replaying everything
# the old stream never had acknowledged -- which the server may well have
# delivered already. What is counted: the rows each side's store holds for
# the message, by history, and the copies the peer read off the wire.
#
# The cases: 1:1 in the clear and under OMEMO, resumed and fresh; the app
# restarting while the send was out; a correction made while the link was
# down, and one whose own <a/> was lost (each must leave one edit in the
# message's history, on both ends -- until 2026-11-02 the sender kept its
# own correction twice once the archive brought it back, and the peer a
# replayed one twice); a room message whose reflection was lost; a burst of
# twenty, half of it never off the dying link. FLAKY_MATCH (passed into the
# image with LIBTACKY_RUN_ARGS="-e FLAKY_MATCH=...") runs some of them.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
# FLAKY_MATCH runs only the tests it names (a tcltest -match pattern list).
if {[info exists ::env(FLAKY_MATCH)] && $::env(FLAKY_MATCH) ne ""} {
    ::tcltest::configure -match $::env(FLAKY_MATCH)
}

# A byte proxy with a fault per direction: `mode c2s|s2c pass|drop|hold`,
# `release` (what a hold kept goes on), `kill` (both sides cut, as a drop
# of the network), and `conns`, how many connections it has accepted.
tacky::type FlakyProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0
    variable Mode
    variable Held
    variable conns 0

    constructor {shost sport} {
        set serverHost $shost
        set serverPort $sport
        array set Mode {c2s pass s2c pass}
        array set Held {c2s "" s2c ""}
        set listenSock [socket -server [mymethod OnAccept] 0]
        set localPort [lindex [fconfigure $listenSock -sockname] 2]
    }

    method port {} { return $localPort }
    method conns {} { return $conns }
    method live {} { expr {$clientSock ne ""} }

    method mode {dir m} { set Mode($dir) $m }

    method OnAccept {chan addr port} {
        if {$clientSock ne ""} { $self kill }
        incr conns
        set clientSock $chan
        set serverSock [socket $serverHost $serverPort]
        foreach s [list $clientSock $serverSock] {
            fconfigure $s -blocking 0 -buffering none -translation binary
        }
        fileevent $clientSock readable [mymethod Fwd c2s clientSock serverSock]
        fileevent $serverSock readable [mymethod Fwd s2c serverSock clientSock]
    }

    method Fwd {dir fromVar toVar} {
        set from [set $fromVar]
        set to [set $toVar]
        if {[catch {set data [read $from]}]} {
            $self kill
            return
        }
        switch -- $Mode($dir) {
            pass { if {$data ne ""} { catch {puts -nonewline $to $data; flush $to} } }
            hold { append Held($dir) $data }
            drop {}
        }
        if {[eof $from]} { $self kill }
    }

    method release {} {
        foreach {dir var} {c2s serverSock s2c clientSock} {
            set Mode($dir) pass
            if {$Held($dir) ne "" && [set $var] ne ""} {
                catch {puts -nonewline [set $var] $Held($dir); flush [set $var]}
            }
            set Held($dir) ""
        }
    }

    method drain {{ms 5000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {$clientSock ne "" && [clock milliseconds] < $deadline} {
            set tick [namespace current]::drainTick
            set $tick 0
            after 20 [list set $tick 1]
            vwait $tick
        }
    }

    method kill {} {
        foreach sock {clientSock serverSock} {
            if {[set $sock] ne ""} {
                catch {fileevent [set $sock] readable {}}
                catch {close [set $sock]}
                set $sock ""
            }
        }
        array set Held {c2s "" s2c ""}
    }

    destructor {
        $self kill
        if {$listenSock ne ""} { catch {close $listenSock} }
    }
}

namespace eval ::test::flaky {
    variable HOST example.local
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable TIMEOUT 15000
    variable proxy ""
    variable Seq 0
    # Each run's bodies are its own: the rig's archive keeps earlier runs'.
    variable Run [clock milliseconds]
    proc body {text} { variable Run; return "$text $Run" }

    proc sleep {ms} {
        set v [namespace current]::_sleep[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    # Spin until $script (evaluated in the caller) is true, or fail.
    proc until {script {ms 15000} {what ""}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} {
                error "timeout after ${ms}ms waiting for [expr {$what eq "" ? $script : $what}]"
            }
            sleep 20
        }
    }

    variable OmemoNow 0
    proc setup {{omemo 0}} {
        variable OmemoNow
        set OmemoNow $omemo
        variable HOST
        variable ROMEO
        variable JULIET
        variable proxy
        server_tacky
        set proxy [FlakyProxy [namespace current]::proxy [server_address] $::test::server::PORT]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo \
            -port [$proxy port]
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        [tacky client $ROMEO] conn configure -backoff {50 100 200 400} -ack-timeout 3000
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] 30000
        if {!$omemo} {
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        }
        # No XEP-0466 timer on the chat: one an earlier suite left in the
        # archive (test_ephemeral.tcl's 3 s, on a server that archives the
        # message sent under it but not the bodiless one that turned it
        # off -- Openfire, which ignores XEP-0334's <store/>) would take
        # the cases' messages away before they are counted.
        foreach {a b} [list $ROMEO $JULIET $JULIET $ROMEO] {
            if {[[tacky client $a] ephemeral get_timer -jid $b] != 0} {
                tacky ephemeral set_timer -acc $a -jid $b -seconds 0
                until {[[tacky client $a] ephemeral get_timer -jid $b] == 0
                    && [[tacky client $b] ephemeral get_timer -jid $a] == 0} 15000 "no timer"
            }
        }
        variable Wire
        array unset Wire
        foreach acc [list $ROMEO $JULIET] {
            [tacky client $acc] conn configure -ondebugstanza \
                [list ::test::flaky::Tap $acc]
        }
    }

    # Every <message> each account wrote or read, as {dir id body}.
    variable Wire
    proc Tap {acc dir node} {
        variable Wire
        if {[dict get $node tag] ne "message"} return
        catch {lappend Wire($acc) [list $dir [::tacky::core::xml::write $node] \
            [dict getdef [dict get $node attrs] id ""]]}
    }

    # How many <message>s $acc saw go $dir with the id $id (OMEMO's body is
    # not on the wire).
    proc wireId {acc dir id} {
        variable Wire
        if {![info exists Wire($acc)]} { return 0 }
        set n 0
        foreach w $Wire($acc) {
            if {[lindex $w 0] eq $dir && [lindex $w 2] eq $id} { incr n }
        }
        return $n
    }

    # The id Romeo's row for $body went with.
    proc oid {body} {
        variable ROMEO
        variable JULIET
        dict get [lindex [rows $ROMEO $JULIET $body] 0] own_id
    }

    # How many <message>s $acc saw go $dir with $body anywhere in them.
    proc wire {acc dir body} {
        variable Wire
        if {![info exists Wire($acc)]} { return 0 }
        set n 0
        foreach w $Wire($acc) {
            if {[lindex $w 0] eq $dir && [string first $body [lindex $w 1]] >= 0} { incr n }
        }
        return $n
    }

    proc cleanup {} {
        variable proxy
        catch {$proxy release}
        server_tacky_destroy
        catch {$proxy drain}
        catch {$proxy destroy}
        set proxy ""
    }

    # The rows of $chat in $acc's store whose text is $body.
    proc rows {acc chat body} {
        set v [namespace current]::_hist[incr [namespace current]::Seq]
        set ${v}_done 0
        tacky message history -acc $acc -chat $chat -limit 200 \
            -command [list apply {{dv rv result} { set $rv $result; set $dv 1 }} ${v}_done $v]
        wait_var ${v}_done 10000
        set out {}
        foreach m [set $v] {
            if {[::test::helpers::msgText $m] eq $body} { lappend out $m }
        }
        unset $v ${v}_done
        return $out
    }

    proc count {acc chat body} { llength [rows $acc $chat $body] }

    proc resource {acc} { jid resource [[tacky client $acc] cget -jid] }

    proc sessions {} {
        variable ROMEO
        set c [tacky client $ROMEO]
        return [dict create jid [$c cget -jid] status [$c conn status]]
    }

    # Romeo sends $body while the way back is lost: the server takes it
    # and Juliet gets it, Romeo hears nothing of it. Then the link dies.
    proc sendIntoTheVoid {body {before ""}} {
        variable ROMEO
        variable JULIET
        variable proxy
        # What Romeo wrote since the sign-in acknowledged first: else the
        # start's burst still fills
        # stream management's byte window (sm.tcl WINDOW_BYTES), and the
        # send waits for an <a/> the drop below would lose.
        until {[dict get [[tacky client $ROMEO] conn status] unacked] == 0} 15000 "romeo's start acknowledged"
        $proxy mode s2c drop
        set got [expect_events [list [list message <New> -acc $JULIET -jid $ROMEO]]]
        tacky message send -acc $ROMEO -chat $JULIET -body $body
        wait_expected $got 15000
        sleep 300
        uplevel 1 $before
        $proxy kill
        $proxy mode s2c pass
    }

    # The stall a resume meets, made one: from the moment Romeo writes his
    # <resume/> (seen on his console) the proxy holds what the server says
    # on that link, so its <resumed/> comes after -resume-timeout however
    # fast the server is, and lets the bytes go once Romeo has given the
    # id up and dialled again (the proxy's next connection, whose own
    # bytes the hold kept). Without it the case raced the server's answer
    # against the timer: Openfire's resume, on a plain stream rather than
    # inline in SASL2, answered within the few milliseconds.
    variable HoldResume 0
    proc holdNextResume {} {
        variable ROMEO
        variable HoldResume
        set HoldResume 1
        set c [tacky client $ROMEO]
        $c conn configure -onconsole ::test::flaky::OnRomeoConsole
        $c conn console 1
    }
    proc OnRomeoConsole {dir xml args} {
        variable HoldResume
        variable proxy
        if {!$HoldResume || $dir ne "out" || ![regexp {<resume\M} $xml]} return
        set HoldResume 0
        $proxy mode s2c hold
        releaseOnDial [$proxy conns]
    }
    proc releaseOnDial {n} {
        variable proxy
        if {$proxy eq ""} return
        if {[$proxy conns] > $n} {
            $proxy release
            return
        }
        after 5 [list ::test::flaky::releaseOnDial $n]
    }

    proc waitConnected {acc {n 1}} {
        until {[[tacky client $acc] conn state] eq "connected"} 30000 "$acc connected"
        # The catch-up and replays settle.
        sleep 2000
    }

    set common {
        -constraints withServer
        -setup { ::test::flaky::setup }
        -cleanup { ::test::flaky::cleanup }
    }

    test flaky-ack-lost-resumed {the <a/> for a send is lost and the link dies; the session resumes: Juliet has the message once, Romeo one row} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set r1 [resource $ROMEO]
            sendIntoTheVoid [body "lost ack, resumed"]
            waitConnected $ROMEO
            set b [body "lost ack, resumed"]
            puts stderr "wire: romeo out [wire $ROMEO out $b], juliet in [wire $JULIET in $b]"
            list [dict get [[tacky client $ROMEO] conn status] link resumed] \
                [count $JULIET $ROMEO [body "lost ack, resumed"]] \
                [count $ROMEO $JULIET [body "lost ack, resumed"]]
        } -result {1 1 1}

    test flaky-ack-lost-fresh-session {the <a/> for a send is lost, the link dies, and the resume stalls past -resume-timeout: a fresh session replays the send, and Juliet must still show it once} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set r1 [resource $ROMEO]
            # The resume's answer comes too late: the session gives the id up.
            sendIntoTheVoid [body "lost ack, fresh"] {
                set c [tacky client $ROMEO]
                $c conn configure -resume-timeout 1
                $c conn ConfigureSession 0
                ::test::flaky::holdNextResume
            }
            waitConnected $ROMEO
            [tacky client $ROMEO] conn configure -resume-timeout 5000
            [tacky client $ROMEO] conn ConfigureSession 0
            set r2 [resource $ROMEO]
            puts stderr "romeo resource before=$r1 after=$r2 status=[[tacky client $ROMEO] conn status]"
            foreach m [rows $JULIET $ROMEO [body "lost ack, fresh"]] { puts stderr "juliet row: $m" }
            set b [body "lost ack, fresh"]
            puts stderr "wire: romeo out [wire $ROMEO out $b], juliet in [wire $JULIET in $b]"
            list [dict get [[tacky client $ROMEO] conn status] link resumed] \
                [count $JULIET $ROMEO [body "lost ack, fresh"]] \
                [count $ROMEO $JULIET [body "lost ack, fresh"]]
        } -result {0 1 1}
}

namespace eval ::test::flaky {
    set omemoCommon {
        -constraints withServer
        -setup { ::test::flaky::setup 1 }
        -cleanup { ::test::flaky::cleanup }
    }

    # The two have OMEMO sessions both ways: a first message each, which
    # parks for keys and then goes.
    proc warmOmemo {} {
        variable ROMEO
        variable JULIET
        foreach {a b} [list $ROMEO $JULIET $JULIET $ROMEO] {
            set got [expect_events [list [list message <New> -acc $b -jid $a]]]
            tacky message send -acc $a -chat $b -body [body "warm from $a"]
            wait_expected $got 30000
        }
        sleep 500
    }

    # Romeo's row for $body and Juliet's both there: the replay or the
    # resumption has run its course, however long the rig takes to decrypt
    # (2026-11-05: a fixed two seconds was short on a loaded rig). The
    # sleep after it is the window a second copy would show in.
    proc arrived {body} {
        variable ROMEO
        variable JULIET
        until {[count $JULIET $ROMEO $body] >= 1 && [count $ROMEO $JULIET $body] >= 1} \
            30000 "both rows of \"$body\""
    }

    proc dumpRows {acc chat} {
        set v [namespace current]::_dump[incr [namespace current]::Seq]
        set ${v}_done 0
        tacky message history -acc $acc -chat $chat -limit 30 \
            -command [list apply {{dv rv result} { set $rv $result; set $dv 1 }} ${v}_done $v]
        wait_var ${v}_done 10000
        foreach m [set $v] {
            # A row with no content (a retracted one, or one whose end a
            # disappearing timer passed) is printed as such rather than
            # throwing out of the diagnostic (seen 2026-11-02 on the whole
            # set: eight cases lost their result to this line).
            puts stderr "  $acc row: ts=[dict get $m timestamp] out=[dict get $m is_outgoing] enc=[dict get $m encryption] status=[dict get $m server_status] origin=[dict get $m origin_id] retracted=[dict getdef $m retracted {}] ttl=[dict getdef $m ttl {}] content=[dict getdef $m content {NO CONTENT}] notice=[dict getdef $m notice {}] unreadable=[dict getdef $m unreadable {}]"
        }
    }

    test flaky-omemo-ack-lost-fresh-session {OMEMO: the <a/> is lost, the resume stalls, a fresh session replays the encrypted send: Juliet shows it once, and nothing else appears} \
        {*}$omemoCommon -body {
            variable ROMEO
            variable JULIET
            warmOmemo
            set b [body "omemo lost ack, fresh"]
            sendIntoTheVoid $b {
                set c [tacky client $ROMEO]
                $c conn configure -resume-timeout 1
                $c conn ConfigureSession 0
                ::test::flaky::holdNextResume
            }
            waitConnected $ROMEO
            arrived $b
            sleep 2000
            puts stderr "wire: juliet in [wireId $JULIET in [oid $b]] copies"
            dumpRows $JULIET $ROMEO
            dumpRows $ROMEO $JULIET
            list [dict get [[tacky client $ROMEO] conn status] link resumed] \
                [count $JULIET $ROMEO $b] [count $ROMEO $JULIET $b]
        } -result {0 1 1}

    test flaky-omemo-ack-lost-resumed {OMEMO: the <a/> is lost and the session resumes: Juliet shows it once} \
        {*}$omemoCommon -body {
            variable ROMEO
            variable JULIET
            warmOmemo
            set b [body "omemo lost ack, resumed"]
            sendIntoTheVoid $b
            waitConnected $ROMEO
            arrived $b
            sleep 2000
            dumpRows $JULIET $ROMEO
            list [dict get [[tacky client $ROMEO] conn status] link resumed] \
                [count $JULIET $ROMEO $b] [count $ROMEO $JULIET $b]
        } -result {1 1 1}
}

namespace eval ::test::flaky {
    # What a restart of the app while the send was out loses: the session's
    # queue and resume id, and the message module's note of what is on the
    # wire. The store keeps the row, pending; the next session judges it by
    # the archive (RetryPending).
    proc forgetInFlight {body} {
        variable ROMEO
        variable JULIET
        set c [tacky client $ROMEO]
        set h [$c conn Handle]
        ::tacky::xmpp::session::sm::TakeUnacked $h
        ::tacky::xmpp::session::sm::Drop $h
        ::tacky::xmpp::session::Set $h pending {}
        foreach r [rows $ROMEO $JULIET $body] { $c message ClearWired [dict get $r own_id] }
    }

    foreach omemo {0 1} {
        set name [expr {$omemo ? "flaky-omemo-restart-while-out" : "flaky-restart-while-out"}]
        test $name "[expr {$omemo ? {OMEMO: } : {}}]the <a/> is lost and the app restarts before the link is back: the archive says the server has it, so it is not sent again" \
            -constraints withServer -setup [list ::test::flaky::setup $omemo] \
            -cleanup { ::test::flaky::cleanup } -body {
                variable ROMEO
                variable JULIET
                variable OmemoNow
                if {$OmemoNow} { warmOmemo }
                set b [body "restart while out $OmemoNow"]
                sendIntoTheVoid $b { ::test::flaky::forgetInFlight $b }
                waitConnected $ROMEO
                sleep 3000
                set row [lindex [rows $ROMEO $JULIET $b] 0]
                puts stderr "wire: juliet in [wireId $JULIET in [oid $b]]; romeo row status=[dict get $row server_status]"
                dumpRows $JULIET $ROMEO
                list [count $JULIET $ROMEO $b] [wireId $JULIET in [oid $b]] [dict get $row server_status]
            } -result {1 1 {}}
    }
}

namespace eval ::test::flaky {
    proc revisions {acc chat body} {
        set r [lindex [rows $acc $chat $body] 0]
        if {$r eq ""} { return "" }
        tacky message revisions -acc $acc -chat $chat -id [row_id $acc $chat [dict get $r timestamp]]
    }

    # Any row of $chat in $acc whose text starts with $prefix.
    proc rowsLike {acc chat prefix} {
        set v [namespace current]::_like[incr [namespace current]::Seq]
        set ${v}_done 0
        tacky message history -acc $acc -chat $chat -limit 200 \
            -command [list apply {{dv rv result} { set $rv $result; set $dv 1 }} ${v}_done $v]
        wait_var ${v}_done 10000
        set out {}
        foreach m [set $v] {
            if {[string first $prefix [::test::helpers::msgText $m]] >= 0} {
                lappend out [::test::helpers::msgText $m]
            }
        }
        unset $v ${v}_done
        return $out
    }

    foreach {omemo resumeTimeout} {0 1 0 5000 1 1 1 5000} {
        set tag [expr {$omemo ? "omemo-" : ""}][expr {$resumeTimeout == 1 ? "fresh" : "resumed"}]
        # E1 ($tag): the message's ack is lost, the user edits it while the link is
        # down, then the link comes back.
        test flaky-edit-while-down-$tag "edit while the link is down, after a send whose <a/> was lost ($tag): Juliet has one row, edited once" \
            -constraints withServer -setup [list ::test::flaky::setup $omemo] \
            -cleanup { ::test::flaky::cleanup } -body [string map [list @RT@ $resumeTimeout] {
                variable ROMEO
                variable JULIET
                variable OmemoNow
                if {$OmemoNow} { warmOmemo }
                set tagb [body "e1 @RT@ $OmemoNow"]
                set b "$tagb original"
                set e "$tagb edited"
                set c [tacky client $ROMEO]
                sendIntoTheVoid $b {
                    $c conn configure -resume-timeout @RT@
                    $c conn ConfigureSession 0
                }
                # The link is down now (the proxy killed it); the edit goes
                # into the session's queue.
                set row [lindex [rows $ROMEO $JULIET $b] 0]
                tacky message edit -acc $ROMEO -chat $JULIET -id [row_id $ROMEO $JULIET [dict get $row timestamp]] -body $e
                waitConnected $ROMEO
                $c conn configure -resume-timeout 5000
                $c conn ConfigureSession 0
                sleep 2000
                dumpRows $JULIET $ROMEO
                puts stderr "juliet revisions: [revisions $JULIET $ROMEO $e]"
                puts stderr "romeo revisions: [revisions $ROMEO $JULIET $e]"
                set j [rowsLike $JULIET $ROMEO $tagb]
                set r [rowsLike $ROMEO $JULIET $tagb]
                list [llength $j] [llength [revisions $JULIET $ROMEO $e]] [expr {[llength $j] == 1 && [string match {*edited} [lindex $j 0]]}] \
                    [llength $r] [llength [revisions $ROMEO $JULIET $e]] [expr {[llength $r] == 1 && [string match {*edited} [lindex $r 0]]}]
            }] -result {1 2 1 1 2 1}
    }
}

namespace eval ::test::flaky {
    foreach {omemo resumeTimeout} {0 1 0 5000 1 1} {
        set tag [expr {$omemo ? "omemo-" : ""}][expr {$resumeTimeout == 1 ? "fresh" : "resumed"}]
        # E2 ($tag): the message goes out fine; its correction's <a/> is lost
        # and the link dies.
        test flaky-edit-ack-lost-$tag "a correction whose <a/> was lost ($tag): Juliet has one row, edited once" \
            -constraints withServer -setup [list ::test::flaky::setup $omemo] \
            -cleanup { ::test::flaky::cleanup } -body [string map [list @RT@ $resumeTimeout] {
                variable ROMEO
                variable JULIET
                variable OmemoNow
                variable proxy
                if {$OmemoNow} { warmOmemo }
                set tagb [body "e2 @RT@ $OmemoNow"]
                set b "$tagb original"
                set e "$tagb edited"
                set c [tacky client $ROMEO]
                set got [expect_events [list [list message <New> -acc $JULIET -jid $ROMEO]]]
                tacky message send -acc $ROMEO -chat $JULIET -body $b
                wait_expected $got 15000
                sleep 500
                $proxy mode s2c drop
                set row [lindex [rows $ROMEO $JULIET $b] 0]
                set got [expect_events [list [list message <Edited> -acc $JULIET -jid $ROMEO]]]
                tacky message edit -acc $ROMEO -chat $JULIET -id [row_id $ROMEO $JULIET [dict get $row timestamp]] -body $e
                wait_expected $got 15000
                sleep 300
                $c conn configure -resume-timeout @RT@
                $c conn ConfigureSession 0
                $proxy kill
                $proxy mode s2c pass
                waitConnected $ROMEO
                $c conn configure -resume-timeout 5000
                $c conn ConfigureSession 0
                sleep 2000
                puts stderr "juliet revisions: [revisions $JULIET $ROMEO $e]"
                puts stderr "romeo revisions: [revisions $ROMEO $JULIET $e]"
                set j [rowsLike $JULIET $ROMEO $tagb]
                set r [rowsLike $ROMEO $JULIET $tagb]
                list [llength $j] [llength [revisions $JULIET $ROMEO $e]] [expr {[llength $j] == 1 && [string match {*edited} [lindex $j 0]]}] \
                    [llength $r] [llength [revisions $ROMEO $JULIET $e]] [expr {[llength $r] == 1 && [string match {*edited} [lindex $r 0]]}]
            }] -result {1 2 1 1 2 1}
    }
}

namespace eval ::test::flaky {
    variable ROOM ""
    proc joinRoom {acc nick {create 0}} {
        variable ROOM
        set got [expect_events [list [list muc <Joined> -acc $acc -jid $ROOM]]]
        [tacky client $acc] muc join -jid $ROOM -nick $nick
        wait_expected $got 15000
        if {$create} {
            set done [namespace current]::_unlock[incr [namespace current]::Seq]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done 15000
        }
    }

    proc roomSetup {} {
        variable ROOM
        variable ROMEO
        variable JULIET
        variable Run
        setup 0
        set ROOM flaky[incr [namespace current]::Seq]-$Run@conference.example.local
        joinRoom $ROMEO romeo 1
        joinRoom $JULIET juliet
        # Bookmarked to join, as the app's rooms are: a fresh session joins
        # it again (a room not bookmarked is left at a fresh <Ready>).
        tacky bookmarks item -acc $ROMEO -jid $ROOM -autojoin 1 -nick romeo -name flaky
        foreach acc [list $ROMEO $JULIET] {
            catch {[tacky client $acc] omemo set_enabled -jid $ROOM -value 0}
        }
        sleep 1000
    }

    # Romeo's room send while the way back is lost: the room has it (Juliet
    # gets it), Romeo hears neither the <a/> nor the room's reflection.
    proc roomSendIntoTheVoid {body {before ""}} {
        variable ROMEO
        variable JULIET
        variable ROOM
        variable proxy
        $proxy mode s2c drop
        set got [expect_events [list [list message <New> -acc $JULIET -jid $ROOM?join]]]
        tacky message send -acc $ROMEO -chat $ROOM?join -body $body
        wait_expected $got 15000
        sleep 300
        uplevel 1 $before
        $proxy kill
        $proxy mode s2c pass
    }

    foreach rt {5000 1} {
        set tag [expr {$rt == 1 ? "fresh" : "resumed"}]
        test flaky-room-ack-lost-$tag "a room message whose <a/> and reflection were lost ($tag): the room shows it once, Romeo's row is confirmed and not failed" \
            -constraints withServer -setup { ::test::flaky::roomSetup } \
            -cleanup { ::test::flaky::cleanup } -body [string map [list @RT@ $rt] {
                variable ROMEO
                variable JULIET
                variable ROOM
                set b [body "room @RT@"]
                set c [tacky client $ROMEO]
                roomSendIntoTheVoid $b {
                    $c conn configure -resume-timeout @RT@
                    $c conn ConfigureSession 0
                }
                waitConnected $ROMEO
                $c conn configure -resume-timeout 5000
                $c conn ConfigureSession 0
                until {[catch {$c muc is_joined -jid $ROOM} j] == 0 && $j} 20000 "romeo back in the room"
                sleep 3000
                set rr [rows $ROMEO $ROOM?join $b]
                foreach m $rr { puts stderr "romeo room row: status=[dict get $m server_status] fail=[dict get $m fail_reason] ts=[dict get $m timestamp]" }
                foreach m [rows $JULIET $ROOM?join $b] { puts stderr "juliet room row: from=[dict get $m from_jid]/[dict get $m from_resource] origin=[dict get $m origin_id] sid=[dict get $m server_id]" }
                puts stderr "juliet wire copies: [wire $JULIET in $b]"
                list [count $JULIET $ROOM?join $b] [llength $rr] [dict get [lindex $rr 0] server_status]
            }] -result {1 1 {}}
    }
}

namespace eval ::test::flaky {
    foreach {omemo rt} {0 5000 0 1 1 1} {
        set tag [expr {$omemo ? "omemo-" : ""}][expr {$rt == 1 ? "fresh" : "resumed"}]
        test flaky-burst-$tag "a burst of twenty: ten reach the server unacknowledged, ten never leave the dying link ($tag): Juliet has each once, Romeo's all confirmed" \
            -constraints withServer -setup [list ::test::flaky::setup $omemo] \
            -cleanup { ::test::flaky::cleanup } -body [string map [list @RT@ $rt] {
                variable ROMEO
                variable JULIET
                variable OmemoNow
                variable proxy
                if {$OmemoNow} { warmOmemo }
                set c [tacky client $ROMEO]
                set tagb [body "burst @RT@ $OmemoNow"]
                until {[dict get [$c conn status] unacked] == 0} 15000 "romeo's start acknowledged"
                $proxy mode s2c drop
                for {set i 0} {$i < 10} {incr i} {
                    tacky message send -acc $ROMEO -chat $JULIET -body "$tagb #$i"
                }
                until {[llength [rowsLike $JULIET $ROMEO $tagb]]} 20000 "the first of them with juliet"
                # The rest of the ten, or as many as stream management's byte
                # window lets out unacknowledged (sm.tcl WINDOW_BYTES; to an
                # account of many devices a sealed message is long), well
                # before the -ack-timeout ends the link by itself.
                catch {until {[llength [rowsLike $JULIET $ROMEO $tagb]] >= 10} 1500}
                $proxy mode c2s drop
                for {set i 10} {$i < 20} {incr i} {
                    tacky message send -acc $ROMEO -chat $JULIET -body "$tagb #$i"
                }
                sleep 300
                $c conn configure -resume-timeout @RT@
                $c conn ConfigureSession 0
                $proxy kill
                $proxy mode s2c pass
                $proxy mode c2s pass
                waitConnected $ROMEO
                $c conn configure -resume-timeout 5000
                $c conn ConfigureSession 0
                # All twenty replayed, read and acknowledged, however long a
                # loaded server takes (2026-12-24: a fixed three seconds saw
                # 19, the last still under way): one that never comes is the
                # loss this case is for. Then the window a second copy would
                # show in.
                catch {until {[llength [lsort -unique [rowsLike $JULIET $ROMEO $tagb]]] >= 20
                    && [dict get [$c conn status] unacked] == 0} 60000}
                sleep 2000
                set j [lsort [rowsLike $JULIET $ROMEO $tagb]]
                set r [lsort [rowsLike $ROMEO $JULIET $tagb]]
                set dupJ [expr {[llength $j] - [llength [lsort -unique $j]]}]
                set statuses {}
                foreach i [lsort -unique $r] {
                    foreach m [rows $ROMEO $JULIET $i] { lappend statuses [dict get $m server_status] }
                }
                list [llength [lsort -unique $j]] $dupJ [llength $r] [lsort -unique $statuses]
            }] -result {20 0 20 {{}}}
    }
}

namespace delete ::test::flaky
