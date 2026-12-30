# Room joins across a bad link: every room an account is in, or is joining,
# when the link fails is in again once it is back, and no join of it ends
# in "the room did not answer" (muc <Error> remote-server-timeout) on a
# healthy server (the user's report of 2026-11-08). The cases: a drop with
# the session resumed and with a fresh session (the resume stalls past
# -resume-timeout); a join whose answer the dying link lost; a join asked
# while the link is down, briefly and for longer than the join's wait
# (shortened to 4 s here); a link gone silent with a join on its way, for
# longer than that wait; rooms and nicks with capitals; a join while the
# client says it is inactive (XEP-0352). Until 1.2.2 the long cases failed:
# the join's wait ran while the link was down, and the room was given up
# as silent when the link came back.
#
# mucjoina dials through a proxy that can drop or hold what it reads per
# direction, refuse new connections (`down`), and cut the link; mucjoinb
# owns the rooms. Accounts no other suite uses (tests/servers/_lib.sh).
# MUCJ_MATCH (passed into the image with LIBTACKY_RUN_ARGS="-e
# MUCJ_MATCH=...") runs some of the cases.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
if {[info exists ::env(MUCJ_MATCH)] && $::env(MUCJ_MATCH) ne ""} {
    ::tcltest::configure -match $::env(MUCJ_MATCH)
}

tacky::type RejoinProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0
    variable Mode
    variable Held
    variable conns 0
    variable Down 0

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
    method mode {dir m} { set Mode($dir) $m }
    # While down a new connection is closed at once, as a network that is
    # not there.
    method down {} { set Down 1 }
    method up {} { set Down 0 }

    method OnAccept {chan addr port} {
        if {$Down} { catch {close $chan}; return }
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

# REJOIN_MATCH (LIBTACKY_RUN_ARGS="-e REJOIN_MATCH=...") runs only the
# tests it names (a tcltest -match pattern list).
if {[info exists ::env(REJOIN_MATCH)] && $::env(REJOIN_MATCH) ne ""} {
    ::tcltest::configure -match $::env(REJOIN_MATCH)
}

namespace eval ::test::muc_rejoin {
    variable HOST example.local
    variable ME mucjoina@example.local
    variable OWNER mucjoinb@example.local
    variable TIMEOUT 30000
    variable proxy ""
    variable Seq 0
    variable Made {}
    # muc <Error>s mucjoina heard: {room condition}.
    variable Errors {}
    variable Console {}

    proc sleep {ms} {
        set v [namespace current]::_sleep[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc until {script {ms 30000} {what ""}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} {
                error "timeout after ${ms}ms waiting for [expr {$what eq "" ? $script : $what}]"
            }
            sleep 50
        }
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    proc c {acc} { tacky client $acc }

    proc setup {} {
        variable HOST
        variable ME
        variable OWNER
        variable proxy
        variable Errors
        variable Console
        set Errors {}
        set Console {}
        server_tacky
        set proxy [RejoinProxy [namespace current]::proxy [server_address] $::test::server::PORT]
        tacky account add -acc $ME -password mucjoinapass -domain $HOST -username mucjoina \
            -port [$proxy port]
        tacky account add -acc $OWNER -password mucjoinbpass -domain $HOST -username mucjoinb
        [c $ME] conn configure -backoff {50 100 200 400} -ack-timeout 3000
        tacky account enable -acc $ME
        tacky account enable -acc $OWNER
        wait_events [list \
            [list conn <State> -acc $ME -state connected] \
            [list conn <State> -acc $OWNER -state connected] \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $OWNER -jid ""]] 30000
        [c $ME] bus subscribe ::test::muc_rejoin muc:<Error> ::test::muc_rejoin::OnError
        [c $ME] conn configure -onconsole ::test::muc_rejoin::OnConsole
        [c $ME] conn console 1
    }

    proc OnError {args} {
        variable Errors
        lappend Errors [list [dict getdef $args -jid ""] [dict getdef $args -error ""]]
    }

    variable HoldResume 0
    variable OnDial ""
    proc OnConsole {dir xml args} {
        variable Console
        variable HoldResume
        variable proxy
        lappend Console [list [clock milliseconds] $dir $xml]
        if {[llength $Console] > 4000} { set Console [lrange $Console end-3000 end] }
        if {!$HoldResume || $dir ne "out" || ![regexp {<resume\M} $xml]} return
        set HoldResume 0
        $proxy mode s2c hold
        releaseOnDial [$proxy conns]
    }
    proc releaseOnDial {n} {
        variable proxy
        variable OnDial
        if {$proxy eq ""} return
        if {[$proxy conns] > $n} {
            $proxy release
            return
        }
        set OnDial [after 5 [list ::test::muc_rejoin::releaseOnDial $n]]
    }

    # The resume after the next drop answers too late: a fresh session.
    proc stallNextResume {} {
        variable HoldResume
        set HoldResume 1
        [c $::test::muc_rejoin::ME] conn configure -resume-timeout 1
        [c $::test::muc_rejoin::ME] conn ConfigureSession 0
    }
    proc unstall {} {
        [c $::test::muc_rejoin::ME] conn configure -resume-timeout 5000
        [c $::test::muc_rejoin::ME] conn ConfigureSession 0
    }

    proc cleanup {} {
        variable ME
        variable OWNER
        variable Made
        variable proxy
        catch {[c $ME] bus unsubscribe ::test::muc_rejoin}
        catch {[c $ME] conn console 0}
        catch {$proxy up}
        catch {$proxy release}
        catch {
            foreach row [tacky bookmarks get -acc $ME] {
                catch {call [c $ME] bookmarks remove -jid [dict get $row jid]}
            }
        }
        catch {
            foreach room $Made {
                catch {call [c $OWNER] muc destroy_room -jid $room}
            }
        }
        set Made {}
        server_tacky_destroy
        catch {$proxy drain 2000}
        catch {$proxy destroy}
        set proxy ""
        # Not for the next case's proxy, whose hold it would lift.
        variable OnDial
        variable HoldResume 0
        after cancel $OnDial
    }

    # A persistent room mucjoinb makes and stays in; its local part is
    # $local as given (capitals and all) when one is given.
    proc room {tag {local ""}} {
        variable HOST
        variable OWNER
        variable TIMEOUT
        variable Made
        if {$local eq ""} { set local "rj$tag-[clock microseconds]" }
        set jid "$local@conference.$HOST"
        set norm [jid norm $jid]
        set seen [expect_events [list [list muc <Joined> -acc $OWNER -jid $norm]]]
        [c $OWNER] muc join -jid $jid -nick owner
        wait_expected $seen $TIMEOUT
        lassign [call [c $OWNER] muc get_config -jid $norm] ok form
        if {$ok ne "ok"} { error "no configuration form for $jid: $form" }
        lassign [call [c $OWNER] muc set_config -jid $norm -form [::tacky::forms::apply $form \
            {muc#roomconfig_persistentroom 1}]] ok err
        if {$ok ne "ok"} { error "$jid was not configured: $err" }
        lappend Made $norm
        return $jid
    }

    proc joined {rooms} {
        variable ME
        foreach r $rooms {
            if {![[c $ME] muc is_joined -jid [jid norm $r]]} { return 0 }
        }
        return 1
    }

    proc ownerSees {room nick} {
        variable OWNER
        expr {[[c $OWNER] muc occupant -jid [jid norm $room] -nick $nick] ne ""}
    }

    # Bookmarked with autojoin, and in.
    proc bookmarkIn {room nick} {
        variable ME
        [c $ME] bookmarks item -jid $room -autojoin 1 -nick $nick
        until {[joined [list $room]] && [ownerSees $room $nick]} 30000 "$room joined"
    }

    proc timeouts {} {
        variable Errors
        set out {}
        foreach e $Errors {
            if {[lindex $e 1] eq "remote-server-timeout"} { lappend out $e }
        }
        return $out
    }

    # Wait until every room is in again, at most $ms; then what is not,
    # and the joins' wire for the record.
    proc settle {rooms {ms 75000}} {
        variable Errors
        catch {until {[joined $rooms]} $ms "rooms joined"}
        set out {}
        foreach r $rooms {
            if {![joined [list $r]]} { lappend out [jid norm $r] }
        }
        if {[llength $out] || [llength [timeouts]]} { dumpWire $rooms }
        return $out
    }

    proc dumpWire {rooms} {
        variable Console
        variable Errors
        puts stderr "muc errors: $Errors"
        set pats [lmap r $rooms { string tolower [jid username $r] }]
        foreach e $Console {
            lassign $e t dir xml
            set low [string tolower $xml]
            foreach p $pats {
                if {[string first $p $low] >= 0 && [regexp {^<(presence|iq|resume|enable|resumed|failed)} $xml]} {
                    puts stderr "  [clock format [expr {$t / 1000}] -format %T].[format %03d [expr {$t % 1000}]] $dir [string range $xml 0 400]"
                    break
                }
            }
            if {[regexp {^<(resume|resumed|failed|enable|enabled|bind|stream:stream)} $xml]} {
                puts stderr "  [clock format [expr {$t / 1000}] -format %T].[format %03d [expr {$t % 1000}]] $dir [string range $xml 0 200]"
            }
        }
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_rejoin::setup }
        -cleanup { ::test::muc_rejoin::cleanup }
    }

    test muc-rejoin-drop-resumed {three rooms joined, the link drops and the session resumes: all three in, no join timed out} \
        {*}$common -body {
            variable proxy
            set rooms [lmap t {a b c} { room $t }]
            foreach r $rooms { bookmarkIn $r me }
            $proxy kill
            until {[[c $::test::muc_rejoin::ME] conn state] eq "connected"} 30000
            sleep 2000
            list [settle $rooms] [timeouts]
        } -result {{} {}}

    test muc-rejoin-drop-fresh {three rooms joined, the link drops and the resume stalls: the fresh session has all three in, no join timed out} \
        {*}$common -body {
            variable proxy
            set rooms [lmap t {a b c} { room $t }]
            foreach r $rooms { bookmarkIn $r me }
            stallNextResume
            $proxy kill
            until {[[c $::test::muc_rejoin::ME] conn state] eq "connected"} 30000
            unstall
            list [settle $rooms] [timeouts] [dict get [[c $::test::muc_rejoin::ME] conn status] link resumed]
        } -result {{} {} 0}

    foreach {tag fresh} {resumed 0 fresh 1} {
        test muc-rejoin-join-answer-lost-$tag "a join whose answer the dying link lost ($tag): the room is in, no join timed out" \
            {*}$common -body [string map [list @F@ $fresh] {
                variable proxy
                variable ME
                set keep [room k]
                bookmarkIn $keep me
                set r [room lost]
                # What we wrote acknowledged first, as test_flaky_send has
                # it: a start's burst past stream management's byte window
                # would hold the join for an <a/> the drop loses.
                until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
                $proxy mode s2c drop
                [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
                until {[ownerSees $r me]} 15000 "the server took the join"
                sleep 300
                if {@F@} stallNextResume
                $proxy kill
                $proxy mode s2c pass
                until {[[c $ME] conn state] eq "connected"} 30000
                if {@F@} unstall
                list [settle [list $keep $r]] [timeouts]
            }] -result {{} {}}
    }

    foreach {tag fresh} {resumed 0 fresh 1} {
        test muc-rejoin-join-while-down-$tag "a room joined while the link is down ($tag): in once it is back, no join timed out" \
            {*}$common -body [string map [list @F@ $fresh] {
                variable proxy
                variable ME
                set keep [room k]
                bookmarkIn $keep me
                set r [room down]
                if {@F@} stallNextResume
                $proxy down
                $proxy kill
                until {[[c $ME] conn state] ne "connected"} 15000
                [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
                sleep 3000
                $proxy up
                until {[[c $ME] conn state] eq "connected"} 30000
                if {@F@} unstall
                list [settle [list $keep $r]] [timeouts]
            }] -result {{} {}}
    }

    foreach {tag fresh} {resumed 0 fresh 1} {
        test muc-rejoin-capitals-$tag "a room JID and a nick with capitals, the link drops ($tag): in again, no join timed out" \
            {*}$common -body [string map [list @F@ $fresh] {
                variable proxy
                variable ME
                set r [room cap "RjCaps[clock microseconds]"]
                bookmarkIn $r "Big Nick"
                if {@F@} stallNextResume
                $proxy kill
                until {[[c $ME] conn state] eq "connected"} 30000
                if {@F@} unstall
                sleep 2000
                list [settle [list $r]] [timeouts] [[c $ME] muc my_nick -jid [jid norm $r]]
            }] -result {{} {} {Big Nick}}
    }

    test muc-rejoin-silent-link-fresh {a link gone silent with a room join on its way, the session given up: the fresh session has the rooms in, no join timed out} \
        {*}$common -body {
            variable proxy
            variable ME
            set keep [room k]
            bookmarkIn $keep me
            set r [room silent]
            $proxy mode s2c hold
            $proxy mode c2s hold
            [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
            sleep 500
            stallNextResume
            $proxy kill
            $proxy mode s2c pass
            $proxy mode c2s pass
            until {[[c $ME] conn state] ne "connected"} 15000 "the link down"
            until {[[c $ME] conn state] eq "connected"} 30000 "a fresh session"
            unstall
            list [settle [list $keep $r]] [timeouts]
        } -result {{} {}}

    test muc-rejoin-inactive-join {a room joined while the client says it is inactive (XEP-0352): in, no join timed out} \
        {*}$common -body {
            variable ME
            [c $ME] conn set_active 0
            sleep 1000
            set r [room inactive]
            set t0 [clock milliseconds]
            [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
            catch {until {[joined [list $r]]} 20000}
            set took [expr {[clock milliseconds] - $t0}]
            set in [joined [list $r]]
            set saidInactive [llength [lsearch -all -regexp [lmap e $::test::muc_rejoin::Console {lindex $e 2}] {<inactive}]]
            puts stderr "inactive nonzas: $saidInactive"
            puts stderr "inactive join: in=$in after ${took} ms; owner sees: [ownerSees $r me]; errors [timeouts]"
            [c $ME] conn set_active 1
            set out [settle [list $r] 10000]
            list $in $out [timeouts]
        } -result {1 {} {}}

    # interop #52 (after 1.3.0-rc5): a room's private message goes only
    # from a client in the room. Every room refuses one from outside it
    # (ejabberd not-acceptable "Only occupants ..." or forbidden under
    # allowpm, Prosody not-acceptable with no muc#user <x/>), so a PM that
    # leaves ahead of the rejoin is refused on both servers.

    # The rows of $acc's chat $chat whose text is $body: {server_status
    # fail_reason} each.
    proc pmRows {acc chat body} {
        set out {}
        foreach m [[c $acc] message messagestore rows $chat] {
            if {[dict get $m body] eq $body} {
                lappend out [list [dict get $m server_status] [dict get $m fail_reason]]
            }
        }
        return $out
    }

    # Whether a <message> to $to went out on mucjoina's wire.
    proc pmOnWire {to} {
        variable Console
        foreach e $Console {
            lassign $e - dir xml
            if {$dir eq "out" && [regexp {^<message} $xml]
                    && [string first "to='$to'" $xml] >= 0} { return 1 }
        }
        return 0
    }

    # mucjoinb, the owner, got $body privately from room/me, once; and
    # mucjoina's row of it is sent ("" status) -- both within $ms.
    proc pmArrived {room body {ms 30000}} {
        variable ME
        variable OWNER
        set r [jid norm $room]
        catch {until {[llength [pmRows $OWNER $r/me $body]] >= 1
            && [pmRows $ME $r/owner $body] eq {{{} {}}}} $ms "the PM delivered"}
        list [llength [pmRows $OWNER $r/me $body]] [pmRows $ME $r/owner $body]
    }

    # notMongoose for the resumed case: MongooseIM 6.10.0 ends the old
    # stream's process with "Shutdown by reason: resumed" and its rooms
    # take that for the occupant leaving, so the resumed stream gets its
    # own unavailable presence (status 110) right behind <resumed/>. The
    # PM, written as the resume is answered, reaches the room after that
    # and is refused (not-acceptable, "Only occupants are allowed ..."):
    # its row fails not-in-room with Retry, while the client is back in
    # the room 60 ms later (rig, rc11 lane T3). The server's fault, as
    # test_groupcall.tcl's resumed call case found.
    # The case's body; @F@ 1 for a fresh session (the resume stalled).
    set pmWhileDown {
        variable proxy
        variable ME
        set r [room pmdown]
        bookmarkIn $r me
        if {@F@} stallNextResume
        $proxy down
        $proxy kill
        until {[[c $ME] conn state] ne "connected"} 15000
        [c $ME] message send -chat [jid norm $r]/owner -body "pm while down"
        sleep 2000
        $proxy up
        until {[[c $ME] conn state] eq "connected"} 30000
        if {@F@} unstall
        list [pmArrived $r "pm while down"] [dict get [[c $ME] conn status] link resumed]
    }

    test muc-rejoin-pm-while-down-resumed {a private message written while the link is down (resumed): it reaches the occupant once the client is in the room again, its row sent (interop #52)} \
        {*}$common -constraints {withServer notMongoose} \
        -body [string map {@F@ 0} $pmWhileDown] -result {{1 {{{} {}}}} 1}

    test muc-rejoin-pm-while-down-fresh {a private message written while the link is down (fresh): it reaches the occupant once the client is in the room again, its row sent (interop #52)} \
        {*}$common -body [string map {@F@ 1} $pmWhileDown] -result {{1 {{{} {}}}} 0}

    test muc-rejoin-pm-into-a-dying-link-fresh {a private message written into a link that dies before the server has it, the session not resumed: replayed after the rejoin, it reaches the occupant, its row sent (interop #52)} \
        {*}$common -body {
            variable proxy
            variable ME
            set r [room pmdying]
            bookmarkIn $r me
            until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
            $proxy mode c2s drop
            [c $ME] message send -chat [jid norm $r]/owner -body "pm into a dying link"
            sleep 300
            stallNextResume
            $proxy kill
            $proxy mode c2s pass
            until {[[c $ME] conn state] eq "connected"} 30000
            unstall
            pmArrived $r "pm into a dying link"
        } -result {1 {{{} {}}}}

    test muc-rejoin-pm-to-a-room-left {a private message to an occupant of a room the client joined and left (no bookmark): joined again under the old nick, then delivered (interop #52)} \
        {*}$common -body {
            variable ME
            set r [room pmleft]
            set norm [jid norm $r]
            lassign [call [c $ME] muc join -jid $norm -nick me] ok
            until {[ownerSees $r me]} 15000 "joined"
            [c $ME] muc leave -jid $norm
            until {![[c $ME] muc IsKnown $norm] && ![ownerSees $r me]} 15000 "left"
            [c $ME] message send -chat $norm/owner -body "pm after leaving"
            list $ok [pmArrived $r "pm after leaving"] [joined [list $r]]
        } -result {ok {1 {{{} {}}}} 1}

    test muc-rejoin-pm-to-a-room-never-joined {a private message to an occupant of a room the client has nothing of fails not-in-room, and nothing goes to the room (interop #52)} \
        {*}$common -body {
            variable ME
            set r [room pmnever]
            set norm [jid norm $r]
            [c $ME] message send -chat $norm/owner -body "pm from outside"
            catch {until {[lindex [pmRows $ME $norm/owner "pm from outside"] 0 0] eq "failed"} 15000}
            sleep 1000
            list [pmRows $ME $norm/owner "pm from outside"] [pmOnWire $norm/owner] \
                [llength [pmRows $::test::muc_rejoin::OWNER $norm/me "pm from outside"]]
        } -result {{{failed not-in-room}} 0 0}

    test muc-rejoin-muc-pm-has-a-row {muc pm to an occupant of a room the client is in: delivered, with a row of ours (interop #52)} \
        {*}$common -body {
            variable ME
            set r [room pmapi]
            bookmarkIn $r me
            [c $ME] muc pm -jid [jid norm $r]/owner -body "pm by muc pm"
            pmArrived $r "pm by muc pm"
        } -result {1 {{{} {}}}}

    # The app's path (interop #52, comment 3512): the host holds no send of
    # its own; it calls `message send` (or `message retry`, the failed row's
    # Retry) when the user presses Send, and that may be just as a fresh
    # session comes up -- the account's <State> connected, while the room
    # is still marked joined by the session gone. An in-process host hears
    # the <State> before the modules have the session's <Ready> ("now"); an
    # app over IPC answers a turn later ("later"). Either way the PM waits
    # for the rejoin.
    proc atConnected {how cmd} {
        variable ME
        tacky listen -tag pvconn conn <State> -acc $ME -state connected \
            [list ::test::muc_rejoin::AtConnected $how $cmd]
    }
    proc AtConnected {how cmd args} {
        tacky unlisten pvconn
        if {$how eq "now"} {
            uplevel #0 $cmd
        } else {
            after 0 $cmd
        }
    }

    # The link down for a fresh session; $cmd issued at its <State> connected.
    proc freshWithSendAt {how cmd} {
        variable proxy
        variable ME
        until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
        stallNextResume
        $proxy down
        $proxy kill
        until {[[c $ME] conn state] ne "connected"} 15000
        atConnected $how $cmd
        sleep 500
        $proxy up
        until {[[c $ME] conn state] eq "connected"} 30000
        unstall
        dict get [[c $ME] conn status] link resumed
    }

    foreach how {now later} {
        test muc-rejoin-pm-at-connected-fresh-$how "a private message sent as a fresh session comes up ($how), the room still marked joined by the old one: it waits for the rejoin and reaches the occupant, its row sent (interop #52)" \
            {*}$common -body [string map [list @H@ $how] {
                variable ME
                set r [room pmconn]
                set norm [jid norm $r]
                bookmarkIn $r me
                set resumed [freshWithSendAt @H@ \
                    [list tacky message send -acc $ME -chat $norm/owner -body "pm at connected @H@"]]
                list [pmArrived $r "pm at connected @H@"] $resumed
            }] -result {{1 {{{} {}}}} 0}
    }

    # The owner sets who may send private messages in $room (allowpm):
    # `none`, or `anyone` (Prosody's word for it is `visitor`, its
    # restrict_pm ignoring any other). MongooseIM's form has no allowpm
    # but its own boolean allow_private_messages (6.10.0), which is set
    # instead; a form with neither fails here, not later as a PM that
    # was never refused.
    proc allowPm {room who} {
        variable OWNER
        if {$who eq "anyone" && [info exists ::env(XMPP_SERVER)] && $::env(XMPP_SERVER) eq "prosody"} {
            set who visitor
        }
        lassign [call [c $OWNER] muc get_config -jid $room] ok form
        if {$ok ne "ok"} { error "no configuration form for $room: $form" }
        set vars [lmap f [dict get $form fields] { dict get $f var }]
        if {"muc#roomconfig_allowpm" in $vars} {
            set values [list muc#roomconfig_allowpm $who]
        } elseif {"allow_private_messages" in $vars} {
            set values [list allow_private_messages [expr {$who ne "none"}]]
        } else {
            error "$room: the room's form has no field for private messages"
        }
        lassign [call [c $OWNER] muc set_config -jid $room \
            -form [::tacky::forms::apply $form $values]] ok err
        if {$ok ne "ok"} { error "$room: allowpm $who not set: $err" }
    }

    # Retry on a PM the room refused, pressed as a fresh session comes up:
    # through the gate as a first send is (rejoin, then the PM).
    foreach how {now later} {
        test muc-rejoin-pm-retry-at-connected-fresh-$how "Retry on a refused private message pressed as a fresh session comes up ($how): it waits for the rejoin and reaches the occupant (interop #52)" \
            {*}$common -body [string map [list @H@ $how] {
                variable ME
                variable OWNER
                set r [room pmretry]
                set norm [jid norm $r]
                bookmarkIn $r me
                allowPm $norm none
                [c $ME] message send -chat $norm/owner -body "pm retried @H@"
                until {[lindex [pmRows $ME $norm/owner "pm retried @H@"] 0 0] eq "failed"} 15000 "refused"
                allowPm $norm anyone
                set id ""
                foreach m [[c $ME] message messagestore rows $norm/owner] {
                    if {[dict get $m body] eq "pm retried @H@"} { set id [dict get $m id] }
                }
                set resumed [freshWithSendAt @H@ \
                    [list tacky message retry -acc $ME -chat $norm/owner -id $id]]
                set got [pmArrived $r "pm retried @H@"]
                if {[lindex $got 0] != 1} {
                    puts stderr "retried PM $id not delivered; the wire:"
                    foreach e $::test::muc_rejoin::Console {
                        lassign $e t dir xml
                        if {[string first "pm retried" $xml] >= 0 || [regexp {^<(presence|resume|resumed|failed|enable|enabled)} $xml]} {
                            puts stderr "  $t $dir [string range $xml 0 700]"
                        }
                    }
                }
                list $got $resumed
            }] -result {{1 {{{} {}}}} 0}
    }

    # How many <message>s to $to with $body went out on mucjoina's wire.
    proc pmWrites {to body} {
        variable Console
        set n 0
        foreach e $Console {
            lassign $e - dir xml
            if {$dir eq "out" && [regexp {^<message} $xml]
                    && [string first "to='$to'" $xml] >= 0
                    && [string first $body $xml] >= 0} { incr n }
        }
        return $n
    }

    # interop #52 after 1.3.0-rc6 (0045-3 step 7a): the room made
    # members-only while the link was down, a PM written then, the session
    # back fresh. The autojoin rejoin is refused (registration-required):
    # the held PM fails not-in-room at once, nothing written. Retry once
    # the owner has let us in: joined, the PM written once, delivered.
    test muc-rejoin-pm-while-down-shut-out-fresh {a private message written while the link is down to a room made members-only meanwhile, the session fresh: the refused rejoin fails it not-in-room; once let in, Retry writes it once and it is delivered (interop #52)} \
        {*}$common -body {
            variable proxy
            variable ME
            variable OWNER
            set r [room pmshut]
            set norm [jid norm $r]
            bookmarkIn $r me
            until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
            stallNextResume
            $proxy down
            $proxy kill
            until {[[c $ME] conn state] ne "connected"} 15000
            lassign [call [c $OWNER] muc get_config -jid $norm] ok form
            if {$ok ne "ok"} { error "no configuration form for $norm: $form" }
            lassign [call [c $OWNER] muc set_config -jid $norm \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]] ok err
            if {$ok ne "ok"} { error "$norm: not made members-only: $err" }
            [c $ME] message send -chat $norm/owner -body "pm shut out"
            sleep 1000
            $proxy up
            until {[[c $ME] conn state] eq "connected"} 30000
            unstall
            set resumed [dict get [[c $ME] conn status] link resumed]
            catch {until {[lindex [pmRows $ME $norm/owner "pm shut out"] 0 0] eq "failed"} 20000 "failed"}
            set refused [list [pmRows $ME $norm/owner "pm shut out"] [pmWrites $norm/owner "pm shut out"]]
            lassign [call [c $OWNER] muc affiliation -jid $norm -target $ME -affiliation member] ok err
            if {$ok ne "ok"} { error "$ME not made a member of $norm: $err" }
            set id ""
            foreach m [[c $ME] message messagestore rows $norm/owner] {
                if {[dict get $m body] eq "pm shut out"} { set id [dict get $m id] }
            }
            tacky message retry -acc $ME -chat $norm/owner -id $id
            set got [pmArrived $r "pm shut out"]
            sleep 2000
            set writes [pmWrites $norm/owner "pm shut out"]
            if {$writes != 1 || [lindex $got 0] != 1} { dumpWire [list $r] }
            list $resumed $refused $got $writes [llength [pmRows $OWNER $norm/me "pm shut out"]]
        } -result {0 {{{failed not-in-room}} 0} {1 {{{} {}}}} 1 1}

    # FX's leftover of interop #52 (since 1.3.0): the same for a GROUPCHAT
    # line. The refused rejoin fails the held line not-in-room, nothing
    # written; once let in, Retry joins the room (its bookmark) and writes
    # the line once, and the owner has it once.
    test muc-rejoin-line-while-down-shut-out-fresh {a groupchat line written while the link is down to a room made members-only meanwhile, the session fresh: the refused rejoin fails it not-in-room, unwritten; once let in, Retry joins and writes it once and it is delivered once} \
        {*}$common -body {
            variable proxy
            variable ME
            variable OWNER
            set r [room lineshut]
            set norm [jid norm $r]
            bookmarkIn $r me
            until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
            stallNextResume
            $proxy down
            $proxy kill
            until {[[c $ME] conn state] ne "connected"} 15000
            lassign [call [c $OWNER] muc get_config -jid $norm] ok form
            if {$ok ne "ok"} { error "no configuration form for $norm: $form" }
            lassign [call [c $OWNER] muc set_config -jid $norm \
                -form [::tacky::forms::apply $form {muc#roomconfig_membersonly 1}]] ok err
            if {$ok ne "ok"} { error "$norm: not made members-only: $err" }
            [c $ME] message send -chat $norm?join -body "line shut out"
            sleep 1000
            $proxy up
            until {[[c $ME] conn state] eq "connected"} 30000
            unstall
            set resumed [dict get [[c $ME] conn status] link resumed]
            catch {until {[lindex [pmRows $ME $norm?join "line shut out"] 0 0] eq "failed"} 40000 "failed"}
            set refused [list [pmRows $ME $norm?join "line shut out"] [pmWrites $norm "line shut out"]]
            lassign [call [c $OWNER] muc affiliation -jid $norm -target $ME -affiliation member] ok err
            if {$ok ne "ok"} { error "$ME not made a member of $norm: $err" }
            set id ""
            foreach m [[c $ME] message messagestore rows $norm?join] {
                if {[dict get $m body] eq "line shut out"} { set id [dict get $m id] }
            }
            tacky message retry -acc $ME -chat $norm?join -id $id
            catch {until {[llength [pmRows $OWNER $norm?join "line shut out"]] >= 1
                && [pmRows $ME $norm?join "line shut out"] eq {{{} {}}}} 30000 "the line delivered"}
            sleep 2000
            set writes [pmWrites $norm "line shut out"]
            set got [list [llength [pmRows $OWNER $norm?join "line shut out"]] [pmRows $ME $norm?join "line shut out"]]
            if {$writes != 1 || [lindex $got 0] != 1} { dumpWire [list $r] }
            list $resumed $refused $got $writes
        } -result {0 {{{failed not-in-room}} 0} {1 {{{} {}}}} 1}

    # The link down for longer than a join may wait for its room: the join
    # asked meanwhile is not the room's to answer until the link is back.
    foreach {tag fresh} {resumed 0 fresh 1} {
        test muc-rejoin-join-while-down-long-$tag "a room joined while the link is down for longer than the join's wait ($tag): in once it is back, no join timed out" \
            {*}$common -body [string map [list @F@ $fresh] {
                variable proxy
                variable ME
                set was $::tacky_muc::JoinTimeoutMs
                set ::tacky_muc::JoinTimeoutMs 4000
                try {
                    set keep [room k]
                    bookmarkIn $keep me
                    set r [room downlong]
                    if {@F@} stallNextResume
                    $proxy down
                    $proxy kill
                    until {[[c $ME] conn state] ne "connected"} 15000
                    [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
                    sleep 6000
                    $proxy up
                    until {[[c $ME] conn state] eq "connected"} 30000
                    if {@F@} unstall
                    list [settle [list $keep $r] 20000] [timeouts]
                } finally {
                    set ::tacky_muc::JoinTimeoutMs $was
                }
            }] -result {{} {}}
    }

    # The link gone silent with a join on its way, longer than the join's
    # wait, before the client notices and dials again.
    test muc-rejoin-silent-link-long {a link gone silent with a room join on its way for longer than the join's wait: in once the link is back, no join timed out} \
        {*}$common -body {
            variable proxy
            variable ME
            set was $::tacky_muc::JoinTimeoutMs
            set ::tacky_muc::JoinTimeoutMs 4000
            try {
                set keep [room k]
                bookmarkIn $keep me
                set r [room silentlong]
                $proxy mode s2c hold
                $proxy mode c2s hold
                [c $ME] bookmarks item -jid $r -autojoin 1 -nick me
                sleep 6000
                $proxy kill
                $proxy mode s2c pass
                $proxy mode c2s pass
                until {[[c $ME] conn state] eq "connected"} 30000
                list [settle [list $keep $r] 20000] [timeouts]
            } finally {
                set ::tacky_muc::JoinTimeoutMs $was
            }
        } -result {{} {}}

    # -- What else a new stream finds ------------------------------------

    # Down, SCRIPT, and up again with a fresh session.
    proc whileDownFresh {script} {
        variable proxy
        variable ME
        stallNextResume
        $proxy down
        $proxy kill
        until {[[c $ME] conn state] ne "connected"} 15000 "the link down"
        uplevel 1 $script
        $proxy up
        until {[[c $ME] conn state] eq "connected"} 30000 "a fresh session"
        unstall
    }

    test muc-rejoin-left-while-down-fresh {a room left while the link is down, the session fresh: we are out of it for the others too, nothing joins it again, and a later join is in} \
        {*}$common -body {
            variable ME
            set keep [room k]
            bookmarkIn $keep me
            set r [jid norm [room gone]]
            [c $ME] muc join -jid $r -nick me
            until {[joined [list $r]] && [ownerSees $r me]} 30000 "in"
            whileDownFresh { [c $ME] muc leave -jid $r }
            set out [settle [list $keep]]
            # Where the server keeps the session given up (MongooseIM does),
            # he is in the room by it until it ends: a minute on that rig.
            until {![ownerSees $r me]} 75000 "out for the others"
            sleep 2000
            lappend out [joined [list $r]] [ownerSees $r me]
            [c $ME] muc join -jid $r -nick me
            until {[joined [list $r]] && [ownerSees $r me]} 30000 "in again"
            lappend out [timeouts]
        } -result {0 0 {}}

    test muc-rejoin-a-nick-the-server-writes-its-own-way {full-width letters in the nick of a join and of a change: in, renamed, and out, with no wait running out} \
        {*}$common -body {
            variable ME
            set r [jid norm [room wide]]
            set began [clock milliseconds]
            [c $ME] muc join -jid $r -nick "ｗｉｄｅ"
            until {[joined [list $r]]} 30000 "in"
            set first [[c $ME] muc my_nick -jid $r]
            [c $ME] muc nick -jid $r -nick "ｏｔｈｅｒ"
            until {[[c $ME] muc my_nick -jid $r] ne $first} 30000 "renamed"
            set second [[c $ME] muc my_nick -jid $r]
            until {[ownerSees $r $second] && ![ownerSees $r $first]} 30000 "the owner sees the new nick"
            [c $ME] muc leave -jid $r
            until {![ownerSees $r $second] && ![joined [list $r]]} 30000 "out"
            list [expr {$second in {other ｏｔｈｅｒ}}] [joined [list $r]] [timeouts] \
                [expr {[clock milliseconds] - $began < 30000}]
        } -result {1 0 {} 1}

    test muc-rejoin-unsent-line-goes-by-the-chats-new-setting {a line written in the clear while the link is down, OMEMO switched on for the chat before it is back: it goes encrypted, once, and its words are on no wire} \
        {*}$common -constraints withServer -body {
            variable ME
            variable OWNER
            variable Console
            [c $ME] omemo set_enabled -jid $OWNER -value 0
            set words "unsent [clock microseconds]"
            whileDownFresh {
                [c $ME] message send -chat $OWNER -body $words
                sleep 300
                [c $ME] omemo set_enabled -jid $OWNER -value 1
            }
            set got {list}
            until {[llength [set got [lmap m [dict get [[c $OWNER] message messagestore get latest $ME] messages] {
                if {[::test::helpers::msgText $m] ne $words} continue
                dict get $m encryption
            }]]]} 45000 "the owner has it"
            sleep 1000
            list $got [llength [lsearch -all -glob $Console "*$words*"]]
        } -result {omemo 0}

    # mucjoinb calls mucjoina: the sid once it rings there.
    variable Rang {}
    variable CallEnds {}
    proc ringMe {} {
        variable ME
        variable OWNER
        variable Rang {}
        variable CallEnds {}
        tacky listen -tag newstream calls <Incoming> -acc $ME \
            {apply {{argsL} { lappend ::test::muc_rejoin::Rang [dict get $argsL -sid] }}}
        foreach acc [list $ME $OWNER] {
            foreach ev {<Ended> <Failed>} {
                tacky listen -tag newstream calls $ev -acc $acc [list apply {{who argsL} {
                    lappend ::test::muc_rejoin::CallEnds [list $who [dict getdef $argsL -outcome failed]]
                    if {[dict getdef $argsL -reason ""] ne ""} { puts stderr "CALL $who $argsL" }
                }} [jid username $acc]]
            }
        }
        set sid [tacky calls start -acc $OWNER -to $ME]
        until {$sid in $::test::muc_rejoin::Rang} 30000 "it rings"
        return $sid
    }
    proc callState {acc sid} {
        foreach call [[c $acc] calls list] { if {[dict get $call sid] eq $sid} { return [dict get $call state] } }
        return ""
    }

    test muc-rejoin-a-ringing-call-rings-on-over-a-fresh-session {a call that rings as the link drops and the session is a fresh one: it rings on, one call to the host, and hangup declines it at the caller's} \
        {*}$common -cleanup {
            catch {tacky unlisten newstream}
            ::test::muc_rejoin::cleanup
        } -body {
            variable ME
            variable OWNER
            variable Rang
            variable CallEnds
            set sid [ringMe]
            whileDownFresh {}
            sleep 3000
            set out [list [callState $ME $sid] [llength $Rang] $CallEnds]
            tacky calls hangup -acc $ME -sid $sid
            until {[llength $CallEnds] >= 2} 20000 "ended on both sides"
            sleep 1000
            lappend out [lsort $CallEnds]
        } -result {ringing 1 {} {{mucjoina declined} {mucjoinb declined}}}

    test muc-rejoin-a-ringing-call-is-answered-over-a-fresh-session {the same, answered: the caller's session comes to the new stream, and both are in the call} \
        {*}$common -constraints {withServer realMedia} -cleanup {
            catch {tacky unlisten newstream}
            ::test::muc_rejoin::cleanup
        } -body {
            variable ME
            variable OWNER
            variable CallEnds
            set sid [ringMe]
            whileDownFresh {}
            tacky calls accept -acc $ME -sid $sid
            if {[catch {until {[callState $ME $sid] eq "active" && [callState $OWNER $sid] eq "active"} 40000}]} {
                foreach e $::test::muc_rejoin::Console {
                    if {[string first $sid [lindex $e 2]] >= 0 || [regexp {^<(bind|resume|enabled|failed|success)} [lindex $e 2]]} {
                        puts stderr "CALL [string range $e 0 600]"
                    }
                }
                error "not both active: [callState $ME $sid], [callState $OWNER $sid], ends $CallEnds"
            }
            set before $CallEnds
            tacky calls hangup -acc $OWNER -sid $sid
            until {[llength $CallEnds] >= 2} 20000 "ended on both sides"
            list $before [llength $CallEnds]
        } -result {{} 2}

    test muc-rejoin-a-call-answered-as-the-link-drops-over-a-fresh-session {answered while the link is down, the session a fresh one: the caller's session is taken, and both are in the call (issue #197)} \
        {*}$common -constraints {withServer realMedia} -cleanup {
            catch {tacky unlisten newstream}
            ::test::muc_rejoin::cleanup
        } -body {
            variable ME
            variable OWNER
            variable CallEnds
            set sid [ringMe]
            whileDownFresh { tacky calls accept -acc $ME -sid $sid }
            if {[catch {until {[callState $ME $sid] eq "active" && [callState $OWNER $sid] eq "active"} 40000}]} {
                error "not both active: [callState $ME $sid], [callState $OWNER $sid], ends $CallEnds"
            }
            set before $CallEnds
            tacky calls hangup -acc $OWNER -sid $sid
            until {[llength $CallEnds] >= 2} 20000 "ended on both sides"
            list $before [llength $CallEnds]
        } -result {{} 2}

    # Which it is is the server's doing: Bind 2 lets it name the resource.
    test muc-rejoin-a-call-under-way-over-a-fresh-session {a call under way as the link drops, the session a fresh one: under the address we had it goes on, and the peer's hang-up ends it here; under another it is over} \
        {*}$common -constraints {withServer realMedia} -cleanup {
            catch {tacky unlisten newstream}
            ::test::muc_rejoin::cleanup
        } -body {
            variable ME
            variable OWNER
            variable CallEnds
            set sid [ringMe]
            tacky calls accept -acc $ME -sid $sid
            until {[callState $ME $sid] eq "active" && [callState $OWNER $sid] eq "active"} 40000 "both active"
            set was [[c $ME] cget -jid]
            whileDownFresh {}
            sleep 2000
            set same [expr {[[c $ME] cget -jid] eq $was}]
            puts "    the address on the fresh session: [expr {$same ? "the same" : "another"}]"
            set goes [expr {[callState $ME $sid] eq "active"}]
            tacky calls hangup -acc $OWNER -sid $sid
            until {[llength $CallEnds] >= 2} 20000 "ended on both sides"
            list [expr {$goes == $same}] [callState $ME $sid] [llength $CallEnds]
        } -result {1 {} 2}
}

cleanupTests
