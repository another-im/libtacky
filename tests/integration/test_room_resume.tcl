# A room's chat stays in the chat list across a resumed stream (interop
# #44, runs 20261118-175012 and -183513: after a SASL2 inline resume on
# ejabberd the app's open room vanished from its chat list and search,
# though the account stayed in the room). The account joins a room the
# way the app does (a bookmark with autojoin, a MUC/Sub subscription),
# speaks in it, then its link is cut and the session resumes; the room's
# row must stay in `chatlist get` and no chatlist <Remove> may name it.
#
# roomresa dials through a proxy that cuts the link; roomresb owns the
# rooms. Accounts no other suite uses (tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

tacky::type ResumeProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0
    variable conns 0

    constructor {shost sport} {
        set serverHost $shost
        set serverPort $sport
        set listenSock [socket -server [mymethod OnAccept] 0]
        set localPort [lindex [fconfigure $listenSock -sockname] 2]
    }

    method port {} { return $localPort }
    method conns {} { return $conns }

    method OnAccept {chan addr port} {
        if {$clientSock ne ""} { $self kill }
        incr conns
        set clientSock $chan
        set serverSock [socket $serverHost $serverPort]
        foreach s [list $clientSock $serverSock] {
            fconfigure $s -blocking 0 -buffering none -translation binary
        }
        fileevent $clientSock readable [mymethod Fwd clientSock serverSock]
        fileevent $serverSock readable [mymethod Fwd serverSock clientSock]
    }

    method Fwd {fromVar toVar} {
        set from [set $fromVar]
        set to [set $toVar]
        if {[catch {set data [read $from]}]} {
            $self kill
            return
        }
        if {$data ne ""} { catch {puts -nonewline $to $data; flush $to} }
        if {[eof $from]} { $self kill }
    }

    method kill {} {
        foreach sock {clientSock serverSock} {
            if {[set $sock] ne ""} {
                catch {fileevent [set $sock] readable {}}
                catch {close [set $sock]}
                set $sock ""
            }
        }
    }

    destructor {
        $self kill
        if {$listenSock ne ""} { catch {close $listenSock} }
    }
}

namespace eval ::test::room_resume {
    variable HOST example.local
    variable ME roomresa@example.local
    variable OWNER roomresb@example.local
    variable TIMEOUT 30000
    variable proxy ""
    variable Seq 0
    variable Made {}
    # chatlist events roomresa heard: {kind jid}.
    variable Heard {}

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
            -command [list apply {{var args} { set $var [list ok $args] }} $var] \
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
        variable Heard
        set Heard {}
        server_tacky
        set proxy [ResumeProxy [namespace current]::proxy [server_address] $::test::server::PORT]
        tacky account add -acc $ME -password roomresapass -domain $HOST -username roomresa \
            -port [$proxy port]
        tacky account add -acc $OWNER -password roomresbpass -domain $HOST -username roomresb
        [c $ME] conn configure -backoff {50 100 200 400} -ack-timeout 3000
        tacky account enable -acc $ME
        tacky account enable -acc $OWNER
        wait_events [list \
            [list conn <State> -acc $ME -state connected] \
            [list conn <State> -acc $OWNER -state connected] \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $OWNER -jid ""]] 30000
        foreach ev {<Remove> <Changed> <Item>} {
            [c $ME] bus subscribe ::test::room_resume chatlist:$ev \
                [list ::test::room_resume::OnList $ev]
        }
    }

    proc OnList {ev args} {
        variable Heard
        set item [dict getdef $args -item ""]
        lappend Heard [list $ev [dict getdef $args -jid ""] [clock milliseconds] [Shown $item]]
    }

    # What a host's list goes by (anotherim-js isListed): a row with
    # activity, or a room it is in or set to join; "" for no row.
    proc Shown {e} {
        if {$e eq ""} { return "" }
        expr {[dict getdef $e last_activity 0] > 0 || [dict getdef $e last_message ""] ne ""
            || [dict getdef $e room_state ""] in {joined joining}
            || [string is true -strict [dict getdef $e autojoin 0]]}
    }

    proc cleanup {} {
        variable ME
        variable OWNER
        variable Made
        variable proxy
        catch {[c $ME] bus unsubscribe ::test::room_resume}
        catch {
            foreach room $Made {
                catch {call tacky mucsub unsubscribe -acc $ME -jid $room}
                catch {call [c $ME] bookmarks remove -jid $room}
                catch {call [c $OWNER] muc destroy_room -jid $room}
            }
        }
        set Made {}
        set ::tacky::xmpp::session::liveness::WallCmd {tacky::clock milliseconds}
        server_tacky_destroy
        catch {$proxy destroy}
        set proxy ""
    }

    # A persistent room roomresb makes and stays in.
    proc room {tag {extra {}}} {
        variable HOST
        variable OWNER
        variable ME
        variable TIMEOUT
        variable Made
        set jid "rr[string map {- {}} $tag]-[clock microseconds]@conference.$HOST"
        set seen [expect_events [list [list muc <Joined> -acc $OWNER -jid $jid]]]
        [c $OWNER] muc join -jid $jid -nick owner
        wait_expected $seen $TIMEOUT
        lassign [call [c $OWNER] muc get_config -jid $jid] ok form
        if {$ok ne "ok"} { error "no configuration form for $jid: $form" }
        set form [lindex $form 0]
        lassign [call [c $OWNER] muc set_config -jid $jid -form [::tacky::forms::apply $form \
            [dict merge {muc#roomconfig_persistentroom 1 muc#roomconfig_allow_subscription 1} $extra]]] ok err
        if {$ok ne "ok"} { error "$jid was not configured: $err" }
        lappend Made $jid
        if {[dict exists $extra muc#roomconfig_membersonly]} {
            call [c $OWNER] muc affiliation -jid $jid -affiliation member -target $ME
        }
        return $jid
    }

    # The app's join: a bookmark with autojoin, then a MUC/Sub subscription.
    proc appJoin {room} {
        variable ME
        [c $ME] bookmarks item -jid $room -autojoin 1 -nick me
        until {[[c $ME] muc is_joined -jid $room]} 30000 "$room joined"
        lassign [call tacky mucsub subscribe -acc $ME -jid $room -nick me] ok err
        if {$ok ne "ok"} { error "$room: no subscription: $err" }
        until {[tacky mucsub subscribed -acc $ME -jid $room]} 10000 "$room subscribed"
    }

    proc says {acc room body} {
        variable ME
        set seen [expect_events [list [list message <New> -acc $ME -jid $room?join]]]
        [c $acc] message send -chat $room?join -body $body
        wait_expected $seen 15000
    }

    # 1 when `chatlist get` has the room's row as one a host lists.
    proc listed {room} {
        variable ME
        foreach e [tacky chatlist get -acc $ME] {
            if {[dict get $e jid] eq "$room?join"} { return [Shown $e] }
        }
        return 0
    }

    proc removes {room} {
        variable Heard
        set out {}
        foreach h $Heard {
            if {[lindex $h 0] eq "<Remove>" && [lindex $h 1] eq "$room?join"} { lappend out $h }
            if {[lindex $h 0] eq "<Item>" && [lindex $h 1] eq "$room?join" && ![lindex $h 3]} { lappend out $h }
            if {[lindex $h 0] eq "<Changed>"} { lappend out $h }
        }
        return $out
    }

    # The link cut, the session resumed; `chatlist get` asked at the
    # first moment the state is connected again (the app's reseed) and
    # again once the catch-up is done.
    proc cutAndResume {{slept 0}} {
        variable ME
        variable proxy
        until {[dict get [[c $ME] conn status] unacked] == 0} 15000 "acknowledged"
        set seen [expect_events [list [list message <CatchupDone> -acc $ME -jid ""]]]
        if {$slept} {
            # The machine slept (a laptop's lid, a paused VM as in the
            # interop runs): the wall clock is ahead of the monotonic one.
            set ::tacky::xmpp::session::liveness::WallCmd \
                {apply {{} { expr {[clock milliseconds] + 600000} }}}
        }
        $proxy kill
        until {[[c $ME] conn state] ne "connected"} 15000
        until {[[c $ME] conn state] eq "connected"} 30000
        return $seen
    }

    set common {
        -constraints {withServer notProsody notMongoose notOpenfire}
        -setup { ::test::room_resume::setup }
        -cleanup { ::test::room_resume::cleanup }
    }

    foreach {tag extra slept} {open {} 0 private {muc#roomconfig_membersonly 1} 0 open-slept {} 1 private-slept {muc#roomconfig_membersonly 1} 1} {
        test room-resume-listed-$tag "a $tag room the account joined and spoke in stays listed across a resumed stream" \
            {*}$common -body [string map [list @E@ $extra @T@ $tag @S@ $slept] {
                variable ME
                variable OWNER
                set r [room @T@ {@E@}]
                appJoin $r
                says $ME $r "kiwi"
                says $OWNER $r "plum"
                set before [listed $r]
                set seen [cutAndResume @S@]
                set atConnect [listed $r]
                set caught [expr {![catch {wait_expected $seen 20000}]}]
                sleep 3000
                list $before $atConnect [listed $r] [removes $r] \
                    [dict get [[c $ME] conn status] link resumed]
            }] -result {1 1 1 {} 1}
    }
}

cleanupTests
