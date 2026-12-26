# What the push suites (test_push_wakes.tcl, test_push_ours.tcl) share: the
# rig's external component as the App Server and its push service, which
# writes down each publish and when it came; romeo, the phone; the three ways
# he goes away; and what he finds when he is back.
package provide tacky::testhelpers::push 0.1

package require tcltest
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require http

::tcltest::testConstraint ejabberdRig [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "ejabberd"}]
# The server's own push module, mod_apush, and the rig's component as the
# App Server it takes for this server's own (XMPP_APUSH=1 of
# tests/servers/with_ejabberd.sh and with_prosody.sh).
::tcltest::testConstraint apushRig [expr {[info exists ::env(XMPP_APUSH)] && $::env(XMPP_APUSH) eq "1"}]
# MongooseIM, whose rig ends a held session after a minute (resume_timeout).
::tcltest::testConstraint mongooseRig [expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "mongoose"}]
# The same with its push by rules (XMPP_PUSH_RULES=1 of with_mongooseim.sh).
::tcltest::testConstraint pushRules [expr {[info exists ::env(XMPP_PUSH_RULES)] && $::env(XMPP_PUSH_RULES) eq "1"}]
# The launcher starts the server again when asked (RIG_RESTARTS, a folder).
::tcltest::testConstraint restartRig [expr {[info exists ::env(RIG_RESTARTS)] && $::env(RIG_RESTARTS) ne ""}]
# No rig of Openfire's can end a held session for us. MongooseIM's
# kickUserSession ends none it holds for a resume (test_catchup_rooms), but
# its rig's resume_timeout does, a minute after the link went (`away`).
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
    # {ms node summary} of each publish taken, the summary as the phone opens
    # it ({kind K chat J ...}; {kind K} of a publish with nothing sealed, ""
    # as K where it names none); what the service does with one: ok,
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
        lappend Publishes [list [clock milliseconds] [xsearch $req pubsub publish -get @node] [opened $req]]
        logLine .frames [list [clock milliseconds] $Answer [::tacky::core::xml::write $req]]
        set [namespace current]::tick 1
        if {$Answer ne "ok"} { tacky::xmpp::component fail $Answer }
        tacky::xmpp::component reply $h $req ""
    }

    proc fieldsOf {node} {
        set out [dict create]
        if {[dict get $node tag] eq "field"} { dict set out [xsearch $node -get @var] [xsearch $node value -get body] }
        foreach k [dict get $node children] { set out [dict merge $out [fieldsOf $k]] }
        return $out
    }
    proc opened {req} {
        set f [fieldsOf $req]
        set out [dict create kind [dict getdef $f apushKind ""]]
        set sealed [dict getdef $f apushEncrypted ""]
        if {$sealed ne "" && [catch {
            set out [[romeo] push decryptEnvelope [binary decode base64 $sealed]]
        } err]} { dict set out unread $err }
        if {[dict exists $f apushSealed]} { dict set out sealed_field [dict get $f apushSealed] }
        return $out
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

    # Whether the server decides pushes itself (mod_apush).
    proc apush {} { ::tcltest::testConstraint apushRig }

    proc register_phone {node args} {
        set svc $::test::server::COMPONENT_DOMAIN
        if {[apush]} {
            # As the Android app does at its own server's push.<domain>.
            [romeo] push set_target -serviceJid $svc -node $node {*}$args -sealedMentions 1 \
                -options [list pushModule fcm apushEncryptionPublicKey [[romeo] push encryption_public_key_base64] \
                    apushCalls also apushRead 1]
            if {![waitFor {[lsearch -glob [[romeo] push target_states] "*node $node*state registered*"] >= 0} 10000]} {
                error "the enable was not taken: [[romeo] push target_states]"
            }
            return
        }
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
        catch {[romeo] notify set -chat $JULIET -muted 0}
        foreach {c peer} [list [romeo] $JULIET [juliet] $ROMEO] { $c omemo set_enabled -jid $peer -value 0 }
        register_phone phone1
    }

    proc cleanup {} {
        variable Desk
        # A case that failed half-way may have left him away.
        catch {if {[[romeo] conn state] ne "connected"} { back held }}
        catch {foreach t [[romeo] push targets] {
            push_forget $::test::push_wakes::ROMEO [dict get $t serviceJid] [dict get $t node]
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
        # An app put in the background says so (XEP-0352) before its link goes.
        if {$how eq "background"} { tacky conn set_active -active 0 -acc $ROMEO; settle 1000 }
        [romeo] conn suspend
        if {![waitFor {[[romeo] conn state] eq "suspended"}]} { error "romeo was not suspended" }
        settle 1000
        if {$how eq "gone" && [::tcltest::testConstraint mongooseRig]} {
            settle 65000
        } elseif {$how eq "gone"} {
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
        if {$how eq "background"} { tacky conn set_active -active 1 -acc $ROMEO }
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
    # With mod_apush a chat's first message wakes at once and one more push
    # follows 20 s later with the count, so a cell waits for that from the
    # cell before it, and with MORE ms for its own.
    proc cell {name how chat bodies script {nodes phone1} {more 3000}} {
        variable Publishes
        variable SOON
        if {[apush]} { settle 21000 }
        away $how
        set Publishes {}
        logLine .frames [list "== $name $how"]
        set t0 [clock milliseconds]
        uplevel 1 $script
        waitFor {[llength $Publishes] > 0} 8000
        settle $more
        set got [lmap p $Publishes { if {[lindex $p 1] ni $nodes} continue; expr {[lindex $p 0] - $t0} }]
        set other [expr {[llength $Publishes] - [llength $got]}]
        back $how
        lassign [held $chat $bodies] lost twice
        logLine "" [list $::env(TACKY_SERVER) $name $how [llength $got] [lindex $got 0] $lost $twice $other \
            [join [lmap p $Publishes { dict getdef [lindex $p 2] kind "" }] ,]]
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
    # LEVEL all, or mentions: his notices of it. CONFIG: more of the room's
    # configuration, set before he comes in.
    proc room {{level all} {config {}}} {
        variable ROMEO
        set room "pushroom[clock microseconds]@conference.example.local"
        [juliet] muc join -jid $room -nick juliet
        waitFor {[[juliet] muc is_joined -jid $room]}
        wait_call [juliet] muc create_instant -jid $room
        if {[llength $config]} {
            set form [wait_call [juliet] muc get_config -jid $room]
            wait_call [juliet] muc set_config -jid $room -form [::tacky::forms::apply $form $config]
        }
        wait_call [juliet] muc affiliation -jid $room -target $ROMEO -affiliation member
        [romeo] muc join -jid $room -nick romeo
        waitFor {[[romeo] muc is_joined -jid $room]}
        # Bookmarked, as an app's rooms are: a fresh session joins it again.
        wait_call [romeo] bookmarks item -jid $room -autojoin 1 -nick romeo
        [romeo] notify set -chat $room?join -muted [expr {$level ne "all"}] -mentions 1
        # The lists follow a change by a moment (push.tcl MuteFire).
        if {[apush]} { settle 2500 }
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
}
