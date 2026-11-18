# One account on two devices (a PC, the `tacky` account, and a phone, a
# second libtacky client of it beside it) in a captcha-protected room both
# follow over MUC/Sub, as anotherim-js runs them with "Follow rooms for
# push" (the report of 2026-11-18, discuss@conference.another.im): one
# device, or both, out of the room without having heard of it. ejabberd
# gives a subscriber no MUC/Sub event while any resource of its account is
# an occupant (mod_muc_room get_users_and_subscribers_aux), and takes its
# groupchat as a subscriber's although it is no occupant: the device out
# hears nothing, and what it sends reaches everyone but itself.
#
# How a device is put out unheard: its session sets a privacy list
# (XEP-0016, mod_privacy) that keeps the room's presences from it, writes
# its unavailable presence to the room raw, past the muc module, and drops
# the list once the room's answer was kept from it: the room no longer has
# it, the library still thinks it in, as after a room process that died and
# came back from the database, or a removal whose presence was lost.
#
# ejabberd only (MUC/Sub). The room's CAPTCHA must be a proof of work the
# library solves (anotherim-server's patched ejabberd, as production runs:
# with_ejabberd.sh XMPP_IMAGE=<that image> XMPP_NO_CAPTCHA_CMD=1); the
# cases skip on a server whose rooms ask an image (`roomPow`, probed at
# load as test_muc_captcha.tcl does). The account's subscription is made
# through the admin API (subscribe_room), as a subscribe that passed the
# CAPTCHA before 1.2.15 left it: the library no longer subscribes through
# a room's CAPTCHA.
#
# Accounts no other suite uses: ghosta (both devices), ghostb (the room's
# owner, who talks in it). The self-ping's clock is shortened here
# (tacky_muc PingIdleMs, PingTickMs). GHOST_MATCH (LIBTACKY_RUN_ARGS="-e
# GHOST_MATCH=...") runs some of the cases.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require http
if {[info exists ::env(GHOST_MATCH)] && $::env(GHOST_MATCH) ne ""} {
    ::tcltest::configure -match $::env(GHOST_MATCH)
}

# GHOST_DEBUG=1: the library's debug log in _build/ghost-debug.log.
if {[info exists ::env(GHOST_DEBUG)] && $::env(GHOST_DEBUG) ne ""} {
    jlog configureDebug -debug-level debug -debug-file /src/_build/ghost-debug.log
}

namespace eval ::test::muc_ghost_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME ghosta@example.local
    variable OWNER ghostb@example.local
    variable ROOM ""
    variable CHAT ""
    variable PHONE ""
    variable Seq 0
    variable Events {}
    variable Listeners {}
    variable Knobs {}

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc pc {} { variable ME; tacky client $ME }

    # The phone: another session of ghosta outside tacky's account table,
    # with a store of its own (test_two_devices.tcl).
    proc twin {resource} {
        variable HOST
        set c [tacky_client [namespace current]::phone[incr [namespace current]::Seq] \
            -username ghosta -password ghostapass -host $HOST -resource $resource \
            -owner ::tacky -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # ejabberd's admin API (mod_http_api, the loopback allowed every
    # command but stop and start): the JSON answer's text.
    proc api {cmd json} {
        set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
            ? $::env(XMPP_HTTP_PORT) : 5280}]
        set tok [::http::geturl http://127.0.0.1:$port/api/$cmd \
            -type application/json -query $json -timeout 20000]
        try {
            set code [::http::ncode $tok]
            set body [::http::data $tok]
        } finally {
            ::http::cleanup $tok
        }
        if {$code != 200} { error "$cmd: HTTP $code: [string range $body 0 300]" }
        return $body
    }

    # The room's occupants' JIDs as ejabberd has them.
    proc occupants {} {
        variable ROOM
        lassign [split $ROOM @] name service
        set out {}
        foreach {- jid} [regexp -all -inline {"jid"\s*:\s*"([^"]+)"} \
                [api get_room_occupants [format {{"room":"%s","service":"%s"}} $name $service]]] {
            lappend out $jid
        }
        return [lsort $out]
    }

    proc subscribers {} {
        variable ROOM
        lassign [split $ROOM @] name service
        api get_subscribers [format {{"room":"%s","service":"%s"}} $name $service]
    }

    proc vars {form} { lmap f [dict get $form fields] { dict get $f var } }

    # A fresh persistent, captcha-protected room of ghostb's: its owner
    # passes no CAPTCHA.
    proc makeRoom {} {
        variable OWNER
        variable ROOM
        variable CHAT
        variable TIMEOUT
        set ROOM "ghost-[clock microseconds]@conference.example.local"
        set CHAT $ROOM?join
        set c [tacky client $OWNER]
        $c muc join -jid $ROOM -nick owner
        wait_events [list [list muc <Joined> -acc $OWNER -jid $ROOM]] $TIMEOUT
        wait_call $c muc create_instant -jid $ROOM
        set form [wait_call $c muc get_config -jid $ROOM]
        set cap [lsearch -inline -glob [vars $form] *captcha_protected]
        if {$cap eq ""} { error "$ROOM offers no CAPTCHA protection: [vars $form]" }
        wait_call $c muc set_config -jid $ROOM -form [::tacky::forms::apply $form \
            [list $cap 1 muc#roomconfig_persistentroom 1]]
    }

    # The account follows the room (MUC/Sub), as a subscribe let through
    # the CAPTCHA before 1.2.15 left it, and each device learns it.
    proc follow {nick} {
        variable ME
        variable ROOM
        variable PHONE
        lassign [split $ROOM @] name service
        set nodes [join [lmap n {messages subject affiliations config system subscribers} {
            format {"urn:xmpp:mucsub:nodes:%s"} $n}] ,]
        api subscribe_room [format {{"user":"%s","host":"%s","nick":"%s","room":"%s","service":"%s","nodes":[%s]}} \
            [jid username $ME] [jid domain $ME] $nick $name $service $nodes]
        foreach c [list [pc] $PHONE] {
            if {$c eq ""} continue
            catch {wait_call $c mucsub subscriptions}
        }
    }

    # The device $c out of the room unheard (the header): the room's
    # presences kept from its session while its unavailable goes out raw.
    proc ghost {c} {
        variable ROOM
        set nick [$c muc my_nick -jid $ROOM]
        wait_call $c iq request -type set -payload [j query -ns jabber:iq:privacy {
            j list -name ghost {
                j item -type jid -value $ROOM -action deny -order 1 { j presence-in }
                j item -action allow -order 2
            }
        }]
        wait_call $c iq request -type set -payload [j query -ns jabber:iq:privacy {
            j active -name ghost
        }]
        $c write [j presence -to $ROOM/$nick -type unavailable]
        settle 1500
        wait_call $c iq request -type set -payload [j query -ns jabber:iq:privacy { j active }]
        wait_call $c iq request -type set -payload [j query -ns jabber:iq:privacy { j list -name ghost }]
    }

    # Every row of $c's room chat whose text is $body.
    proc rows {c body} {
        variable CHAT
        set out {}
        foreach m [dict get [$c message messagestore get latest $CHAT] messages] {
            if {[::test::helpers::msgText $m] eq $body} { lappend out $m }
        }
        return $out
    }
    proc count {c body} { llength [rows $c $body] }

    proc body {what} { return "$what [clock microseconds]" }

    # The PC's room events, in order: {ms event args}.
    proc arm {} {
        variable ME
        variable Events
        variable Listeners
        set Events {}
        foreach ev {<Joining> <Joined> <Left> <Error>} {
            lappend Listeners [tacky listen muc $ev -acc $ME [list apply {{ev argsL} {
                lappend ::test::muc_ghost_int::Events [list [clock milliseconds] $ev \
                    [dict remove $argsL -acc -stanza]]
            }} $ev]]
        }
    }

    proc disarm {} {
        variable Listeners
        foreach l $Listeners { catch {tacky unlisten $l} }
        set Listeners {}
    }

    proc eventNames {} {
        variable Events
        lmap e $Events { lindex $e 1 }
    }

    # The self-ping's clock, shortened for the case (tacky_muc's own).
    # The idle wait is the room's next ping from now on each device
    # (tacky_muc Touch reads it); the tick is set before the joins (setup),
    # the one armed then running at the default minute otherwise.
    proc fastPing {idle {clients {}}} {
        variable Knobs
        variable ROOM
        if {$Knobs eq ""} {
            set Knobs [list $::tacky_muc::PingIdleMs $::tacky_muc::PingTickMs]
        }
        set ::tacky_muc::PingIdleMs $idle
        foreach c $clients { catch {$c muc Touch $ROOM} }
    }

    proc fastReflect {ms} {
        variable Knobs
        if {$Knobs eq ""} {
            set Knobs [list $::tacky_muc::PingIdleMs $::tacky_muc::PingTickMs]
        }
        lappend ::test::muc_ghost_int::ReflectOld $::tacky_muc::ReflectWaitMs
        set ::tacky_muc::ReflectWaitMs $ms
    }

    proc fastTick {tick} {
        variable Knobs
        if {$Knobs eq ""} {
            set Knobs [list $::tacky_muc::PingIdleMs $::tacky_muc::PingTickMs]
        }
        set ::tacky_muc::PingTickMs $tick
    }

    variable ReflectOld {}
    proc restoreKnobs {} {
        variable Knobs
        variable ReflectOld
        if {$ReflectOld ne ""} {
            set ::tacky_muc::ReflectWaitMs [lindex $ReflectOld 0]
            set ReflectOld {}
        }
        if {[info exists ::test::muc_ghost_int::JoinRetryOld]} {
            set ::tacky_bookmarks::JoinRetryMs $::test::muc_ghost_int::JoinRetryOld
            unset ::test::muc_ghost_int::JoinRetryOld
        }
        if {$Knobs eq ""} return
        lassign $Knobs ::tacky_muc::PingIdleMs ::tacky_muc::PingTickMs
        set Knobs {}
    }

    proc setup {} {
        variable HOST
        variable ME
        variable OWNER
        variable ROOM
        variable PHONE
        variable TIMEOUT
        server_tacky
        fastTick 500
        tacky account add -acc $ME -password ghostapass -domain $HOST -username ghosta
        tacky account add -acc $OWNER -password ghostbpass -domain $HOST -username ghostb
        tacky account enable -acc $ME
        tacky account enable -acc $OWNER
        wait_events [list \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $OWNER -jid ""]] $TIMEOUT
        makeRoom
        arm
        # The PC bookmarks the room to autojoin, and is in (its proof of
        # work solved); the phone, connected after, joins it from the
        # bookmark.
        [pc] bookmarks item -jid $ROOM -nick ghosta -autojoin 1
        waitUntil {[[::test::muc_ghost_int::pc] muc is_joined -jid $::test::muc_ghost_int::ROOM]} $TIMEOUT
        set PHONE [twin phone-[clock microseconds]]
        waitUntil {[$::test::muc_ghost_int::PHONE muc is_joined -jid $::test::muc_ghost_int::ROOM]} $TIMEOUT
        follow ghosta
        settle 1000
    }

    proc cleanup {} {
        variable PHONE
        variable ME
        variable ROOM
        disarm
        restoreKnobs
        catch {
            lassign [split $ROOM @] name service
            api destroy_room [format {{"name":"%s","service":"%s"}} $name $service]
        }
        if {$PHONE ne ""} { catch {$PHONE destroy} }
        set PHONE ""
        server_tacky_destroy
    }

    # Whether the server's captcha-protected room asks a proof of work:
    # the owner makes one, the PC's join is tapped.
    proc probeRoomPow {} {
        variable ME
        variable OWNER
        variable HOST
        variable ROOM
        variable TIMEOUT
        server_tacky
        try {
            tacky account add -acc $ME -password ghostapass -domain $HOST -username ghosta
            tacky account add -acc $OWNER -password ghostbpass -domain $HOST -username ghostb
            tacky account enable -acc $ME
            tacky account enable -acc $OWNER
            wait_events [list \
                [list message <CatchupDone> -acc $ME -jid ""] \
                [list message <CatchupDone> -acc $OWNER -jid ""]] $TIMEOUT
            makeRoom
            set var [namespace current]::_probe
            set $var ""
            set tap [tacky debugtap on -acc $ME]
            set ttag [tacky listen debugtap <Stanza> [list apply {{var ev} {
                set st [dict get $ev -stanza]
                if {[dict get $ev -dir] ne "in"} return
                foreach c [dict get $st children] {
                    if {[dict get $c tag] ne "captcha"} continue
                    set $var [expr {[string first SHA-256 $c] >= 0 ? "pow" : "image"}]
                }
            }} $var]]
            [pc] muc join -jid $ROOM -nick ghosta
            catch {wait_var $var 15000}
            tacky unlisten $ttag
            tacky debugtap off -tap $tap
            return [set $var]
        } finally {
            catch {
                lassign [split $ROOM @] name service
                api destroy_room [format {{"name":"%s","service":"%s"}} $name $service]
            }
            server_tacky_destroy
        }
    }
    if {[::tcltest::testConstraint withServer] && [::tcltest::testConstraint notProsody]
            && [::tcltest::testConstraint notMongoose] && [::tcltest::testConstraint notOpenfire]} {
        set pow [probeRoomPow]
        puts "muc_ghost: the room's CAPTCHA is \"$pow\""
        ::tcltest::testConstraint roomPow [expr {$pow eq "pow"}]
    }

    ::tcltest::testConstraint captchaLimit [expr {[info exists ::env(XMPP_CAPTCHA_LIMIT)]
        && $::env(XMPP_CAPTCHA_LIMIT) ne ""}]
    ::tcltest::testConstraint noCaptchaLimit [expr {![::tcltest::testConstraint captchaLimit]}]

    set common {
        -constraints {withServer notProsody notMongoose notOpenfire roomPow noCaptchaLimit}
        -setup { ::test::muc_ghost_int::setup }
        -cleanup { ::test::muc_ghost_int::cleanup }
    }

    # The reporter's first state: the PC out, the phone in. What ejabberd
    # does (the PC hears nothing, not even MUC/Sub; what it sends reaches
    # the room) and how the library finds out and recovers.
    test muc-ghost-int-pc-out-phone-in \
        {the PC out of the room unheard, the phone in: the PC gets no message and no MUC/Sub event, its own message reaches the room but not itself; its self-ping finds it out, it is back in, and the catch-up fills what it missed, once} \
        {*}$common \
        -body {
            variable ME
            variable OWNER
            variable ROOM
            variable CHAT
            variable PHONE
            set c [pc]
            ghost $c
            set occ [occupants]
            set b1 [body "while the pc is out"]
            [tacky client $OWNER] message send -chat $CHAT -body $b1
            waitUntil {[::test::muc_ghost_int::count $::test::muc_ghost_int::PHONE $b1] == 1}
            settle 2000
            set pcGot [count $c $b1]
            set p1 [body "from the ghost pc"]
            $c message send -chat $CHAT -body $p1
            waitUntil {[::test::muc_ghost_int::count [tacky client $::test::muc_ghost_int::OWNER] $p1] == 1}
            waitUntil {[::test::muc_ghost_int::count $::test::muc_ghost_int::PHONE $p1] == 1}
            settle 3000
            # No reflection: the row has no stanza-id of the room's.
            set pcRow [expr {[dict getdef [lindex [rows $c $p1] 0] server_id ""] eq ""}]
            set stillIn [$c muc is_joined -jid $ROOM]
            # The self-ping, shortened: the PC learns it is out and goes back in.
            puts "muc_ghost: before the ping: pcGot=$pcGot pcRow=$pcRow stillIn=$stillIn occupants=$occ"
            set t0 [clock milliseconds]
            fastPing 3000 [list $c]
            waitUntil {"<Left>" in [::test::muc_ghost_int::eventNames]} 20000
            waitUntil {[lindex [::test::muc_ghost_int::eventNames] end] eq "<Joined>"} 60000
            set back [expr {([clock milliseconds] - $t0) / 1000}]
            settle 5000
            puts "muc_ghost: occupants while out: $occ; back after ${back} s; events: $::test::muc_ghost_int::Events"
            list $pcGot $pcRow $stillIn [count $c $b1] [count $c $p1] [count $PHONE $p1] \
                [llength [occupants]]
        } -result {0 1 1 1 1 1 3}

    # The reporter's state on production: both devices out, both
    # subscribed. Each then hears the room as a subscriber (MUC/Sub), and
    # each must find out it is out and go back in.
    test muc-ghost-int-both-out \
        {both devices out of the room unheard: the room's messages come as MUC/Sub events; both find out they are out and are back in, nothing missed or doubled} \
        {*}$common \
        -body {
            variable ME
            variable OWNER
            variable ROOM
            variable CHAT
            variable PHONE
            set c [pc]
            ghost $c
            ghost $PHONE
            set occ [occupants]
            set b1 [body "while both are out"]
            [tacky client $OWNER] message send -chat $CHAT -body $b1
            settle 4000
            set got [list [count $c $b1] [count $PHONE $b1]]
            puts "muc_ghost: before the ping: got=$got occupants=$occ"
            set t0 [clock milliseconds]
            fastPing 3000 [list $c $PHONE]
            waitUntil {[llength [::test::muc_ghost_int::occupants]] == 3} 60000
            set back [expr {([clock milliseconds] - $t0) / 1000}]
            settle 5000
            puts "muc_ghost: occupants while out: $occ; back after ${back} s; events: $::test::muc_ghost_int::Events"
            list $got [count $c $b1] [count $PHONE $b1] [llength [occupants]]
        } -result {{1 1} 1 1 3}

    # The hole (r14 question 3): the PC out while the phone is in hears
    # nothing; once the phone is out too the room's MUC/Sub events reach
    # the PC, and the PC, finding out from the first of them that it is out
    # (muc HeardAsSubscriber, no idle wait), goes back in and walks the
    # room from where it last heard it, so what came while the phone was
    # in is filled too, nothing twice.
    test muc-ghost-int-mucsub-after-the-phone-leaves-fills-the-hole \
        {the PC out unheard while the phone is in, then the phone out too: the first MUC/Sub event sends the PC back in at once, and its walk fetches what it missed before the events, once} \
        {*}$common \
        -body {
            variable OWNER
            variable ROOM
            variable CHAT
            variable PHONE
            set c [pc]
            ghost $c
            set b1 [body "while only the phone is in"]
            [tacky client $OWNER] message send -chat $CHAT -body $b1
            waitUntil {[::test::muc_ghost_int::count $::test::muc_ghost_int::PHONE $b1] == 1}
            settle 1000
            set missed [count $c $b1]
            ghost $PHONE
            set b2 [body "once nobody of ours is in"]
            [tacky client $OWNER] message send -chat $CHAT -body $b2
            waitUntil {[::test::muc_ghost_int::count [::test::muc_ghost_int::pc] $b2] == 1}
            waitUntil {[lindex [::test::muc_ghost_int::eventNames] end] eq "<Joined>"
                && "<Left>" in [::test::muc_ghost_int::eventNames]} 30000
            waitUntil {[::test::muc_ghost_int::count [::test::muc_ghost_int::pc] $b1] >= 1} 30000
            settle 3000
            list $missed [count $c $b1] [count $c $b2]
        } -result {0 1 1}

    # A message of ours that nothing from the room follows (r14 question
    # 4): the room takes a subscriber's groupchat and reflects it to no one
    # of ours while the phone is in. The PC asks the room after
    # ReflectWaitMs (shortened) rather than the idle wait, and is back in.
    test muc-ghost-int-unreflected-send-sends-the-pc-back-in \
        {the PC out unheard, the phone in: a message the PC sends comes back from nowhere, and within ReflectWaitMs the PC asks the room, finds it is out and is back in; its message is in the room once} \
        {*}$common \
        -body {
            variable OWNER
            variable ROOM
            variable CHAT
            variable PHONE
            set c [pc]
            ghost $c
            fastReflect 3000
            set p1 [body "unreflected"]
            set t0 [clock milliseconds]
            $c message send -chat $CHAT -body $p1
            waitUntil {[lindex [::test::muc_ghost_int::eventNames] end] eq "<Joined>"
                && "<Left>" in [::test::muc_ghost_int::eventNames]} 30000
            set back [expr {([clock milliseconds] - $t0) < 20000}]
            settle 3000
            list $back [count $c $p1] [count $PHONE $p1] [count [tacky client $OWNER] $p1] \
                [llength [occupants]]
        } -result {1 1 1 1 3}

    # ejabberd's CAPTCHA limiter (with_ejabberd.sh XMPP_CAPTCHA_LIMIT=1
    # with captcha_cmd: the challenge carries an image, which is what is
    # limited, beside the proof of work the library solves): the account's
    # devices ask more than one CAPTCHA a minute, and a join past it is
    # refused resource-constraint "Too many CAPTCHA requests". Until 1.2.18
    # that join stayed failed: the device was out of the room for the
    # session. Now it is joined again (bookmarks JoinRetryMs, shortened)
    # once the minute is over.
    test muc-ghost-int-captcha-limiter-join-is-retried \
        {past ejabberd's captcha_limit a device's join is refused resource-constraint, and the library joins again until the room takes it: both devices end up in} \
        -constraints {withServer notProsody notMongoose notOpenfire roomPow captchaLimit} \
        -setup {
            if {[info exists ::tacky_bookmarks::JoinRetryMs]} {
                set ::test::muc_ghost_int::JoinRetryOld $::tacky_bookmarks::JoinRetryMs
                set ::tacky_bookmarks::JoinRetryMs {5000 10000 15000}
            }
        } \
        -cleanup { ::test::muc_ghost_int::cleanup } \
        -body {
            variable ME
            variable OWNER
            variable HOST
            variable ROOM
            variable PHONE
            variable Events
            variable TIMEOUT
            server_tacky
            tacky account add -acc $ME -password ghostapass -domain $HOST -username ghosta
            tacky account add -acc $OWNER -password ghostbpass -domain $HOST -username ghostb
            tacky account enable -acc $ME
            tacky account enable -acc $OWNER
            wait_events [list \
                [list message <CatchupDone> -acc $ME -jid ""] \
                [list message <CatchupDone> -acc $OWNER -jid ""]] $TIMEOUT
            makeRoom
            arm
            [pc] bookmarks item -jid $ROOM -nick ghosta -autojoin 1
            set PHONE [twin phone-[clock microseconds]]
            waitUntil {[[::test::muc_ghost_int::pc] muc is_joined -jid $::test::muc_ghost_int::ROOM]
                && [$::test::muc_ghost_int::PHONE muc is_joined -jid $::test::muc_ghost_int::ROOM]} 150000
            set refused [llength [lsearch -all -inline -index 1 $Events <Error>]]
            puts "muc_ghost: limiter events (PC): $Events"
            list [expr {[llength [occupants]] == 3}]
        } -result {1}

    disarm
}
