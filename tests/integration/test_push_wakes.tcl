# What an account's server wakes a phone for, by XEP-0357 as a stock server
# has it (the owner's goal: on every server no worse than another client). The
# rig's external component stands in for the App Server and its push service:
# it answers libtacky's registration, takes each publish and writes down when
# it came and for which node. romeo is the phone, registered with
# `push set_public_target` as on a server that is not ours; he goes away one
# of three ways, juliet does something, and once he is back everything she
# wrote must be there, once.
#
#   held   the link is lost, the server still holds the session (XEP-0198)
#   gone   the link is lost and the held session was ended by the server
#   out    signed out in order
#
# Each case answers {woken N lost L twice T}, N the publishes for the node
# while he was away; and `late` when the first took over SOON ms. What N is on
# a server is that server's word (Want below, with the reason where it is not
# what one would want). PUSH_WAKES_LOG=FILE appends a line a case with the
# milliseconds, for a table.
#
# Not on MongooseIM: its push is the server's, not the account's (test_push).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require http

::tcltest::testConstraint ejabberdRig [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "ejabberd"}]
# No rig of Openfire's can end a held session for us.
::tcltest::testConstraint kickRig [expr {![info exists ::env(TACKY_SERVER)] || $::env(TACKY_SERVER) ne "openfire"}]

namespace eval ::test::push_wakes {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "pushromeo@example.local"
    variable JULIET "pushjuliet@example.local"
    variable NODE_CMD "https://ns.another.im/push/register/0"
    variable SOON 5000
    variable C ""
    variable Desk ""
    variable Events {}
    # {ms node} of each publish taken; what the service does with one: ok,
    # or an error's condition.
    variable Publishes {}
    variable Answer ok
    variable _counter 0
    variable tick 0

    proc onEvent {h ev} {
        variable Events
        lappend Events [list $h $ev]
        set [namespace current]::tick 1
    }

    proc register {h req} {
        set values [dict get $req values]
        set form [dict create type result title "" instructions "" fields [list \
            [dict create var FORM_TYPE type hidden label "" required 0 desc "" value [list $::test::push_wakes::NODE_CMD]] \
            [dict create var secret type text-single label "" required 0 desc "" value [list s3cret]]]]
        return [dict create status completed form $form notes {} state done]
    }

    proc publish {h req} {
        variable Publishes
        variable Answer
        lappend Publishes [list [clock milliseconds] [xsearch $req pubsub publish -get @node]]
        logLine .frames [list [clock milliseconds] $Answer [::tacky::core::xml::write $req]]
        set [namespace current]::tick 1
        if {$Answer ne "ok"} { tacky::xmpp::component fail $Answer }
        tacky::xmpp::component reply $h $req ""
    }

    # FIELDS as a line of PUSH_WAKES_LOG's file, or of the one beside it
    # named so with SUFFIX.
    proc logLine {suffix fields} {
        if {![info exists ::env(PUSH_WAKES_LOG)] || $::env(PUSH_WAKES_LOG) eq ""} return
        set f [open $::env(PUSH_WAKES_LOG)$suffix a]
        fconfigure $f -encoding utf-8
        puts $f [join $fields \t]
        close $f
    }

    proc componentUp {} {
        variable C
        variable Answer ok
        variable Events
        variable NODE_CMD
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name "Push stand-in" -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity pubsub push -name "Push stand-in"
            tacky::xmpp::component adhoc $C command $NODE_CMD -name "Register" \
                -command [namespace current]::register
            tacky::xmpp::component handle $C iq set http://jabber.org/protocol/pubsub \
                [namespace current]::publish
        }
        set from [llength $Events]
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + 10000}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the component never became ready" }
            after 50 [list set [namespace current]::tick 0]
            vwait [namespace current]::tick
        }
    }

    proc waitFor {script {timeout ""}} {
        variable TIMEOUT
        if {$timeout eq ""} { set timeout $TIMEOUT }
        set end [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            set id [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $id
        }
        return 1
    }

    proc ask {script} {
        variable TIMEOUT
        set var [namespace current]::_ask_[incr [namespace current]::_counter]
        set $var ""
        set ok [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var]
        set err [list apply {{var args} { set $var [list error [lindex $args 0]] }} $var]
        uplevel 1 [string map [list %OK [list $ok] %ERR [list $err]] $script]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    proc settle {ms} { waitFor 0 $ms }

    proc romeo {} { variable ROMEO; tacky client $ROMEO }
    proc juliet {} { variable JULIET; tacky client $JULIET }

    proc up {acc} {
        variable HOST
        set u [jid username $acc]
        tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
        tacky account enable -acc $acc
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] 30000
    }

    proc register_phone {node args} {
        set svc $::test::server::COMPONENT_DOMAIN
        set r [ask {
            [romeo] push set_public_target -serviceJid $svc -node $node -module fcm \
                {*}$args -command %OK -onerror %ERR
        }]
        if {[lindex $r 0] ne "ok"} { error "the phone was not registered: $r" }
        # The enable's answer.
        if {![waitFor {[lsearch -glob [[romeo] push target_states] "*node $node*state registered*"] >= 0} 10000]} {
            error "the enable was not taken: [[romeo] push target_states]"
        }
    }

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable Publishes {}
        componentUp
        server_tacky
        up $ROMEO
        up $JULIET
        if {![waitFor {[[romeo] push supported] ne "unknown"}]} { error "push supported never resolved" }
        [romeo] setting set -key notify_grace_ms -value 0
        foreach {c peer} [list [romeo] $JULIET [juliet] $ROMEO] { $c omemo set_enabled -jid $peer -value 0 }
        register_phone phone1
    }

    proc cleanup {} {
        variable Desk
        # A case that failed half-way may have left him away.
        catch {if {[[romeo] conn state] ne "connected"} { back held }}
        catch {foreach t [[romeo] push targets] {
            [romeo] push remove_target -serviceJid [dict get $t serviceJid] -node [dict get $t node]
        }}
        settle 500
        if {$Desk ne ""} { catch {$Desk destroy}; set Desk "" }
        catch {server_tacky_destroy}
    }

    proc away {how} {
        variable ROMEO
        variable HOST
        set full [[romeo] cget -jid]
        if {$how eq "out"} {
            # The stream closed and the registration kept (an account turned
            # off takes it away).
            [romeo] conn close
            settle 1500
            return
        }
        [romeo] conn suspend
        if {![waitFor {[[romeo] conn state] eq "suspended"}]} { error "romeo was not suspended" }
        settle 1000
        if {$how eq "gone"} {
            set port [expr {[info exists ::env(XMPP_HTTP_PORT)] ? $::env(XMPP_HTTP_PORT) : 5280}]
            set tok [::http::geturl http://127.0.0.1:$port/api/kick_session -type application/json -timeout 10000 \
                -query [format {{"user":"%s","host":"%s","resource":"%s","reason":"test"}} \
                    [jid username $full] $HOST [jid resource $full]]]
            set code [::http::ncode $tok]
            ::http::cleanup $tok
            if {$code != 200} { error "the held session was not ended: $code" }
            settle 1000
        }
    }

    proc back {how} {
        variable ROMEO
        if {$how eq "out"} { [romeo] conn connect } else { [romeo] conn resume }
        if {![waitFor {[[romeo] conn state] eq "connected" && [[romeo] conn isReady]} 30000]} { error "romeo did not come back" }
    }

    # The rows of CHAT saying one of BODIES: {lost L twice T}.
    proc held {chat bodies} {
        set count {{chat bodies} {
            set have [lmap m [dict get [[::test::push_wakes::romeo] message messagestore get latest $chat 300] messages] { ::test::helpers::msgText $m }]
            set lost 0; set twice 0
            foreach b $bodies {
                set n [llength [lsearch -all -exact $have $b]]
                if {!$n} { incr lost } elseif {$n > 1} { incr twice }
            }
            list $lost $twice
        }}
        waitFor {[lindex [apply $count $chat $bodies] 0] == 0} 20000
        settle 1000
        apply $count $chat $bodies
    }

    # romeo goes away as HOW, SCRIPT is what happens to him meanwhile, and he
    # comes back: BODIES are what CHAT must hold then. NODES: whose publishes
    # count. The first wake is waited for, then 3 s for more.
    proc cell {name how chat bodies script {nodes phone1}} {
        variable Publishes
        variable SOON
        away $how
        set Publishes {}
        logLine .frames [list "== $name $how"]
        set t0 [clock milliseconds]
        uplevel 1 $script
        waitFor {[llength $Publishes] > 0} 8000
        settle 3000
        set got [lmap p $Publishes { if {[lindex $p 1] ni $nodes} continue; expr {[lindex $p 0] - $t0} }]
        set other [expr {[llength $Publishes] - [llength $got]}]
        back $how
        lassign [held $chat $bodies] lost twice
        logLine "" [list $::env(TACKY_SERVER) $name $how [llength $got] [lindex $got 0] $lost $twice $other]
        set out [list woken [llength $got] lost $lost twice $twice]
        if {$other} { lappend out other $other }
        if {[llength $got] && [lindex $got 0] > $SOON} { lappend out late [lindex $got 0] }
        return $out
    }

    proc say {body} { variable ROMEO; tacky message send -acc $::test::push_wakes::JULIET -chat $ROMEO -body $body }
    # A call message of juliet's (XEP-0353), as any client writes it.
    proc jmi {what sid} {
        variable ROMEO
        [juliet] write [j message -to $ROMEO -type chat -id $what-$sid {
            j $what -ns urn:xmpp:jingle-message:0 -id $sid {
                if {$what eq "propose"} { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
            }
            j store -ns urn:xmpp:hints
        }]
    }
    proc uniq {what} { return "$what [clock microseconds]" }

    proc omemo {mode} {
        variable ROMEO
        variable JULIET
        foreach {c peer} [list [juliet] $ROMEO [romeo] $JULIET] {
            $c omemo set_enabled -jid $peer -value 1
            $c omemo set_mode -jid $peer -mode $mode
        }
        waitFor {[[romeo] omemo device_id] != 0 && [[juliet] omemo device_id] != 0}
        foreach {c peer} [list [juliet] $ROMEO [romeo] $JULIET] {
            set v [namespace current]::_prep[incr [namespace current]::_counter]
            set $v 0
            $c omemo prepare_chat -jid $peer -command [list apply {{v args} { set $v 1 }} $v]
            waitFor {[set $v]}
        }
        # The first message both ways, so what comes later is one stanza.
        set b [uniq warm]
        say $b
        held $JULIET [list $b]
    }

    # A room of juliet's that romeo is a member of and stands in.
    proc room {} {
        variable ROMEO
        set room "pushroom[clock microseconds]@conference.example.local"
        [juliet] muc join -jid $room -nick juliet
        waitFor {[[juliet] muc is_joined -jid $room]}
        wait_call [juliet] muc create_instant -jid $room
        wait_call [juliet] muc affiliation -jid $room -target $ROMEO -affiliation member
        [romeo] muc join -jid $room -nick romeo
        waitFor {[[romeo] muc is_joined -jid $room]}
        # Bookmarked, as an app's rooms are: a fresh session joins it again.
        wait_call [romeo] bookmarks item -jid $room -autojoin 1 -nick romeo
        settle 500
        return $room
    }

    # Another device of romeo's, online.
    proc desk {} {
        variable HOST
        variable Desk
        set Desk [tacky_client [namespace current]::desk[incr [namespace current]::_counter] -username pushromeo \
            -password pushromeopass -host $HOST -resource desk -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Desk omemo set_enabled -jid $::test::push_wakes::JULIET -value 0
        $Desk connect
        waitFor {[$Desk conn isReady]}
        settle 1500
        return $Desk
    }

    # What a case answers on a server where it is not {woken N lost 0 twice 0}
    # as wanted, by "SERVER CASE": the server's own word.
    # Seen on the stock servers on 2026-12-25 (ejabberd 26.12's mod_push,
    # Prosody 13's mod_cloud_notify, Openfire 5.1.2's pushnotification 1.1.1
    # with its offline store on):
    #   a room's line wakes nobody whose session is over, on any: it is in no
    #     archive of his own. ejabberd's MUC/Sub is the way there.
    #   ejabberd wakes a held session for typing too, and forgets the
    #     registration for good when one publish fails (the client renews it
    #     when it resumes, push.tcl RENEW_MS).
    #   Prosody wakes for typing in either state, and a held session twice for
    #     a call: at once and a second later.
    #   Openfire wakes for no call.
    variable Known
    array set Known {
        {ejabberd room-gone}      {woken 0 lost 0 twice 0}
        {ejabberd room-out}       {woken 0 lost 0 twice 0}
        {ejabberd typing-held}    {woken 2 lost 0 twice 0}
        {ejabberd service-away}   {woken 0 lost 0 twice 0}
        {ejabberd service-fails}  {woken 1 lost 0 twice 0}
        {prosody room-gone}       {woken 0 lost 0 twice 0}
        {prosody room-out}        {woken 0 lost 0 twice 0}
        {prosody call-held}       {woken 3 lost 0 twice 0}
        {prosody typing-held}     {woken 1 lost 0 twice 0}
        {prosody typing-gone}     {woken 2 lost 0 twice 0}
        {openfire room-out}       {woken 0 lost 0 twice 0}
        {openfire call-held}      {woken 0 lost 0 twice 0}
        {openfire call-out}       {woken 0 lost 0 twice 0}
    }
    proc want {case n} {
        variable Known
        set k "[expr {[info exists ::env(TACKY_SERVER)] ? $::env(TACKY_SERVER) : ""}] $case"
        # anotherim-server's own Openfire wakes for a room and for a call.
        if {[info exists ::env(XMPP_OPENFIRE_OURS)] && $::env(XMPP_OPENFIRE_OURS) eq "1"} { set k ours }
        expr {[info exists Known($k)] ? $Known($k) : [list woken $n lost 0 twice 0]}
    }

    set common {
        -constraints {withServer notMongoose}
        -setup { ::test::push_wakes::setup }
        -cleanup { ::test::push_wakes::cleanup }
    }

    proc needs {how} { list withServer notMongoose {*}[if {$how eq "gone"} {string cat kickRig}] }
    foreach how {held gone out} {
        test push-wakes-clear-$how "a message in the clear, $how: one wake, the message there" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set b [uniq clear]
            cell clear %H $JULIET [list $b] { say $b }
        }] -result [want clear-$how 1]

        test push-wakes-burst-$how "twenty messages at once, $how: woken, and all twenty there once" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set bs [lmap i {1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20} { uniq "b$i" }]
            # How many wakes twenty messages make is the server's (one to
            # twenty); the App Server holds them together.
            set r [cell burst %H $JULIET $bs { foreach b $bs { say $b } }]
            dict set r woken [expr {[dict get $r woken] >= 1 && [dict get $r woken] <= 20}]
        }] -result [want burst-$how 1]

        test push-wakes-room-$how "a line in a members' room he stood in, $how" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set room [room]
            set b [uniq room]
            cell room %H $room?join [list $b] { tacky message send -acc $JULIET -chat $room?join -body $b }
        }] -result [want room-$how 1]

        test push-wakes-call-$how "a call proposed and taken back three seconds later, $how: woken for the call" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set sid [uniq sid]
            cell call %H $JULIET {} { jmi propose $sid; settle 3000; jmi retract $sid }
        }] -result [want call-$how 2]
    }
    foreach mode {legacy modern} {
        foreach how {held gone out} {
            test push-wakes-omemo-$mode-$how "an encrypted message (OMEMO, $mode), $how: one wake, the message read" {*}$common -constraints [needs $how] -body [string map [list %H $how %M $mode] {
                omemo %M
                set b [uniq sealed]
                cell omemo-%M %H $JULIET [list $b] { say $b }
            }] -result [want omemo-$mode-$how 1]
        }
    }
    foreach how {held gone} {
        test push-wakes-typing-$how "juliet types and stops, $how: no wake" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            cell typing %H $JULIET {} {
                foreach st {composing paused} {
                    [juliet] write [j message -to $ROMEO -type chat { j $st -ns http://jabber.org/protocol/chatstates }]
                }
            }
        }] -result [want typing-$how 0]

        test push-wakes-read-$how "his other device is online, gets the message and reads it, $how: woken, and the message there once" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set d [desk]
            set b [uniq both]
            # A held session is woken for the reading too: by ejabberd for
            # what the other device's stream copies here (four in all), by
            # Prosody twice more; not by Openfire.
            set r [cell read %H $JULIET [list $b] {
                say $b
                waitFor {[set at [lindex [lmap m [dict get [$d message messagestore get latest $JULIET 20] messages] {
                    if {[::test::helpers::msgText $m] ne $b} continue
                    dict get $m timestamp }] 0]] ne ""}
                set id [row_id_of $d $JULIET $at]
                $d message mark_own_read -chat $JULIET -id $id
                $d message mark_displayed -chat $JULIET -id $id
            }]
            dict set r woken [expr {[dict get $r woken] >= 1 && [dict get $r woken] <= 6}]
        }] -result [want read-$how 1]
    }
    test push-wakes-room-followed-gone "the same room followed over MUC/Sub (ejabberd's), gone: its line wakes" {*}$common \
        -constraints {withServer ejabberdRig} -body {
            set room [room]
            wait_call [romeo] mucsub subscribe -jid $room -nick romeo
            set b [uniq followed]
            cell room-followed gone $room?join [list $b] { tacky message send -acc $JULIET -chat $room?join -body $b }
        } -result [want room-followed-gone 1]

    test push-wakes-new-token "the phone's token changed: the new node is woken, the old one is not" {*}$common -body {
        register_phone phone2 -replaces phone1
        settle 1000
        set b [uniq token]
        cell token held $JULIET [list $b] { say $b } phone2
    } -result [want new-token 1]

    test push-wakes-service-away "the push service away for a message and back for the next: the next wakes, nothing is lost" {*}$common -body {
        variable C
        set b1 [uniq away]
        set b2 [uniq again]
        # (`late` counts from the first message.)
        dict remove [cell service-away held $JULIET [list $b1 $b2] {
            tacky::xmpp::component close $C
            settle 1500
            say $b1
            settle 5000
            componentUp
            settle 1000
            say $b2
        }] late
    } -result [want service-away 1]

    test push-wakes-service-fails "the push service refuses one publish for the moment (internal-server-error): the next message wakes" {*}$common -body {
        variable Answer
        set b1 [uniq failed]
        set b2 [uniq next]
        cell service-fails held $JULIET [list $b1 $b2] {
            set Answer internal-server-error
            say $b1
            settle 3000
            set Answer ok
            say $b2
        }
    } -result [want service-fails 2]

    test push-wakes-registration-renewed "a publish failed and the server may have dropped the registration unsaid: the session, resumed ten minutes and more after its enable, is woken again" {*}$common -body {
        variable Answer
        set b1 [uniq failed]
        cell renewed-before held $JULIET [list $b1] {
            set Answer internal-server-error
            say $b1
            settle 2000
            set Answer ok
        }
        set was $::tacky_push::RENEW_MS
        set ::tacky_push::RENEW_MS 0
        try {
            [romeo] conn suspend
            waitFor {[[romeo] conn state] eq "suspended"}
            back held
            settle 2000
        } finally { set ::tacky_push::RENEW_MS $was }
        set b2 [uniq renewed]
        cell renewed held $JULIET [list $b2] { say $b2 }
    } -result [want registration-renewed 1]

    test push-wakes-component-goes {the stand-in goes} -constraints {withServer notMongoose} -body {
        variable C
        catch {tacky::xmpp::component destroy $C}
        set C ""
    } -result ""
}

cleanupTests
