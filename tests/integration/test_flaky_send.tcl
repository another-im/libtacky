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
# the message, by history.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# A byte proxy with a fault per direction: `mode c2s|s2c pass|drop|hold`,
# `release` (what a hold kept goes on), `kill` (both sides cut, as a drop
# of the network), and `conns`, how many connections it has accepted.
snit::type FlakyProxy {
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
            [list message <CatchupDone> -acc $ROMEO] \
            [list message <CatchupDone> -acc $JULIET]] 30000
        if {!$omemo} {
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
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
        $proxy mode s2c drop
        set got [expect_events [list [list message <New> -acc $JULIET -jid $ROMEO]]]
        tacky message send -acc $ROMEO -chat $JULIET -body $body
        wait_expected $got 15000
        sleep 300
        uplevel 1 $before
        $proxy kill
        $proxy mode s2c pass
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

    proc dumpRows {acc chat} {
        set v [namespace current]::_dump[incr [namespace current]::Seq]
        set ${v}_done 0
        tacky message history -acc $acc -chat $chat -limit 30 \
            -command [list apply {{dv rv result} { set $rv $result; set $dv 1 }} ${v}_done $v]
        wait_var ${v}_done 10000
        foreach m [set $v] {
            puts stderr "  $acc row: ts=[dict get $m timestamp] out=[dict get $m is_outgoing] enc=[dict get $m encryption] status=[dict get $m server_status] origin=[dict get $m origin_id] content=[dict get $m content] notice=[dict getdef $m notice {}] unreadable=[dict getdef $m unreadable {}]"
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
            }
            waitConnected $ROMEO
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

namespace delete ::test::flaky
