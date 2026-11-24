# conn and bareconn end to end: the real `tackycore` extension, the real Rust
# session, a real socket on loopback, against the in-process transcript peer
# (fakepeer.tcl). This is where "a message goes out and comes back" is shown
# rather than reasoned about, with nothing external.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::fakepeer

# Block in the event loop until $script is true or $timeout ms pass.
proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}

set common {
    -setup {
        fakepeer create ::peer
        set _tready {}
        set _tbound 0
        set _tauth_err {}
        set _tdisconnect {}
        set _tstanzas {}
        set _temitted {}
        set _tsm {}
        set _peer_seen 0
        jlog configure -logproc {apply {{msg} {}}}
        conn c \
            -host 127.0.0.1 -port [peer port] \
            -username me -password secret -resource desk \
            -connect-timeout 5000 \
            -allow-plain 1 \
            -emit         {apply {{args} {lappend ::_temitted $args}}} \
            -onacked      {apply {{stanzas} {lappend ::_tsm [list sm <Ack> -stanzas $stanzas]}}} \
            -onrefused    {apply {{st tl err cond} {
                lappend ::_tsm [list sm <Refused> -stanzas [list $st] -too_large $tl -error $err -condition $cond]
            }}} \
            -onbound      {apply {{} {incr ::_tbound}}} \
            -onready      {apply {{resumed} {lappend ::_tready $resumed}}} \
            -onautherror  {apply {{message} {lappend ::_tauth_err $message}}} \
            -ondisconnect {apply {{message} {lappend ::_tdisconnect $message}}} \
            -onstanza     {apply {{stanza} {lappend ::_tstanzas $stanza}}}
        # The peer's domain is example.test; the account must be me@example.test
        # for the bound-JID check, so -host is the dial address and the domain
        # comes from -username@-host... which is 127.0.0.1. Configure the peer
        # to claim that domain instead.
        peer configure -domain 127.0.0.1
    }
    -cleanup {
        catch {c destroy}
        catch {peer destroy}
        jlog configure -logproc ""
    }
}

proc states {} {
    set out {}
    foreach ev $::_temitted {
        if {[lindex $ev 1] eq "<State>"} { lappend out [lindex $ev 3] }
    }
    return $out
}

test connpeer-full-session {connect negotiates for real and reaches ready with the bound jid} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        list $_tready $_tbound [c cget -bound-jid] [c state] [states]
    } -result {0 1 me@127.0.0.1/desk connected {connecting authenticating binding connected}}

test connpeer-bound-jid-live-then-cleared {against the peer: bound_jid and conn <Bound> are the JID the real bind gave, and "" once closed} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        set live [c bound_jid]
        c close
        list $live [c bound_jid] [lmap ev $::_temitted {
            if {[lindex $ev 1] ne "<Bound>"} continue
            lindex $ev 3
        }]
    } -result {me@127.0.0.1/desk {} {me@127.0.0.1/desk {}}}

# The -features the conn reported, each conn <Features> in order.
proc features_said {} {
    set out {}
    foreach ev $::_temitted {
        if {[lindex $ev 1] eq "<Features>"} { lappend out [lsort [lindex $ev 3]] }
    }
    return $out
}

test connpeer-bind2-preauth-features-are-the-sessions {ejabberd's shape: pre-approval and roster versioning offered before a SASL2 + Bind 2 sign-in, nothing after it: conn features names both from the ready on, beside the inline list} \
    {*}$common \
    -body {
        peer configure -offer-sasl2 1 \
            -features "<sub xmlns='urn:xmpp:features:pre-approval'/><ver xmlns='urn:xmpp:features:rosterver'/>"
        c connect
        until {[llength $::_tready] > 0}
        set f [c features]
        list [expr {"urn:xmpp:features:pre-approval" in $f}] [expr {"urn:xmpp:features:rosterver" in $f}] \
            [expr {"urn:xmpp:sasl:2" in $f}] [dict get [c status] link bind2]
    } -result {1 1 0 1}

test connpeer-bind2-own-features-after-ready-reach-the-conn {Prosody's shape: the server's own features right behind the Bind 2 <success/> come after the ready, and conn features and a second conn <Features> name them} \
    {*}$common \
    -body {
        peer configure -offer-sasl2 1 -features-after-bound 1 \
            -post-features "<sub xmlns='urn:xmpp:features:pre-approval'/>"
        c connect
        until {[llength $::_tready] > 0}
        until {"urn:xmpp:features:pre-approval" in [c features]} 2000
        list [lsort [c features]] [llength [features_said]] [lindex [features_said] end]
    } -result {{urn:xmpp:features:pre-approval urn:xmpp:features:rosterver} 2 {urn:xmpp:features:pre-approval urn:xmpp:features:rosterver}}

test connpeer-stanzas-both-ways {a written stanza reaches the peer, the peer's reaches -onstanza, and the ack comes back} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        c write [j message -to you@127.0.0.1 -id out1 {j body -body hello}]
        set got [peer wait stanza]
        peer send message -from you@127.0.0.1/p -id in1 {j body -body hi}
        until {[llength $::_tstanzas] > 0}
        set acks {}
        until {[llength [set acks [lsearch -all -inline -index 1 $::_tsm <Ack>]]] > 0}
        list [xsearch [lindex $got 1] -get @id] [xsearch [lindex $::_tstanzas 0] -get @id] \
            [xsearch [lindex [lindex [lindex $acks 0] 3] 0] -get @id]
    } -result {out1 in1 out1}

test connpeer-inbound-is-acked-after-durable {the peer's <r/> is answered with the stanza once -onstanza has run and the host said durable, not before} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        peer send message -from you@127.0.0.1/p {j body -body a}
        until {[llength $::_tstanzas] > 0}
        # Handled (connection.tcl reports it as -onstanza returns), but the
        # host has not said it is on disk: the <r/> is answered with 0.
        peer request-ack
        set before [lindex [peer wait ack] 1]
        c durable
        peer request-ack
        set after [lindex [peer wait ack] 1]
        list $before $after
    } -result {0 1}

test connpeer-durable-all-releases-the-ack {the host that owns the receipt (the browser worker) releases it with tacky::xmpp::session::durable_all, which reaches every open session's core} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        peer send message -from you@127.0.0.1/p {j body -body a}
        until {[llength $::_tstanzas] > 0}
        peer request-ack
        set before [lindex [peer wait ack] 1]
        tacky::xmpp::session::durable_all
        peer request-ack
        set after [lindex [peer wait ack] 1]
        list $before $after
    } -result {0 1}

test connpeer-write-before-ready-is-delivered {a stanza written before ready goes out once the session is up} \
    {*}$common \
    -body {
        c write [j message -to you@127.0.0.1 -id early]
        c connect
        set got [peer wait stanza]
        xsearch [lindex $got 1] -get @id
    } -result {early}

test connpeer-auth-failure {a wrong password fires -onautherror with the condition and does not retry} \
    {*}$common \
    -body {
        c configure -password wrong -autoreconnect 1
        c connect
        until {[llength $::_tauth_err] > 0}
        peer forget
        list [string match *not-authorized* [lindex $_tauth_err 0]] [c state] \
            [lsearch -inline -index 1 $::_temitted <AuthError>] \
            [expr {[peer wait connected 300] eq ""}]
    } -match glob -result {1 disconnected {conn <AuthError> -message *not-authorized*} 1}

# The four knobs reach the session through conn, and the
# modules hear an interruption the session retries by itself.

test connpeer-idle-keepalive {with nothing sent, -ping-interval has the session ask the peer for an <a/>} \
    {*}$common \
    -body {
        c configure -ping-interval 300
        c connect
        until {[llength $::_tready] > 0}
        set t0 [clock milliseconds]
        set r [peer wait ack-requested 3000]
        set dt [expr {[clock milliseconds] - $t0}]
        list [lindex $r 0] [expr {$dt >= 200 && $dt < 2500}] [c state]
    } -result {ack-requested 1 connected}

test connpeer-silent-probe-redials-at-once {a keepalive nobody answers ends the link after -probe-grace and the redial follows with no wait} \
    {*}$common \
    -body {
        peer configure -answer-r 0
        set ::_tinterrupted {}
        c configure -autoreconnect 1 -backoff {30000} -ping-interval 300 -probe-grace 200 \
            -oninterrupted {apply {{msg} {lappend ::_tinterrupted $msg}}}
        c connect
        until {[llength $::_tready] > 0}
        set t0 [clock milliseconds]
        until {[llength $::_tready] > 1} 8000
        set dt [expr {[clock milliseconds] - $t0}]
        list $_tready [expr {$dt < 6000}] [lsearch -exact [states] waiting] \
            [llength $_tinterrupted] [string match *probe* [lindex $_tinterrupted 0]] \
            [lrange [states] [expr {[lsearch -exact [states] connected] + 1}] end]
    } -result {{0 1} 1 -1 1 1 {connecting authenticating binding connected}}

test connpeer-interrupted-is-told-once {a drop under autoreconnect fires -oninterrupted once, -ondisconnect never} \
    {*}$common \
    -body {
        set ::_tinterrupted {}
        c configure -autoreconnect 1 -backoff {100} \
            -oninterrupted {apply {{msg} {lappend ::_tinterrupted $msg}}}
        c connect
        until {[llength $::_tready] > 0}
        peer drop
        until {[llength $::_tready] > 1}
        list $_tready [llength $_tinterrupted] $_tdisconnect
    } -result {{0 1} 1 {}}

test connpeer-liveness-options-are-milliseconds {the four knobs are checked on the way in} \
    {*}$common \
    -body {
        set out {}
        foreach {opt default} {-ack-timeout 60000 -probe-grace 1000 -resume-timeout 5000 -ping-interval 90000} {
            lappend out [c cget $opt]
            c configure $opt -1
            lappend out [catch {c connect} msg] [string match "*$opt*" $msg]
            c configure $opt $default
        }
        set out
    } -result {60000 1 1 1000 1 1 5000 1 1 90000 1 1}

test connpeer-drop-then-resume {a dropped connection with autoreconnect comes back resumed, with the unacked stanza replayed} \
    {*}$common \
    -body {
        peer configure -answer-r 0
        c configure -autoreconnect 1 -backoff {100}
        c connect
        until {[llength $::_tready] > 0}
        c write [j message -to you@127.0.0.1 -id keep]
        peer wait stanza
        peer drop 1
        until {[llength $::_tready] > 1}
        set replayed [peer wait stanza]
        list $_tready [lsearch -inline -index 1 $::_temitted <ConnError>] \
            [lsearch -exact [states] waiting] [xsearch [lindex $replayed 1] -get @id] $_tdisconnect
    } -match glob -result {{0 1} {conn <ConnError> -message *} 4 keep {}}

# -- SM delivery confirmation across a broken stream -------------------------
#
# The Tcl SM of legacy-tacky had these as conn-sm-* in test_conn.tcl; the
# queue is the session's now (sm.tcl, test_session_sm.tcl has the same
# cases against its own rig), and this is the check that what conn sees --
# the acks (conn -onacked) message.tcl confirms durable sends from, and what the
# peer receives -- follows one rule: a queued stanza is either confirmed by
# an h the server reported or sent again, never quietly dropped and never
# sent twice.

# The ids conn has reported as delivered so far.
proc sm_acked_ids {} {
    set ids {}
    foreach e $::_tsm {
        if {[lrange $e 0 1] ne {sm <Ack>}} continue
        foreach stanza [dict get [lrange $e 2 end] -stanzas] {
            lappend ids [xsearch $stanza -get @id]
        }
    }
    return $ids
}

# The ids of the <message/>s the peer has received, skipping the first
# $::_peer_seen events (`peer events` is everything since it was created).
set _peer_seen 0
proc peer_message_ids {} {
    set ids {}
    foreach e [lrange [peer events] $::_peer_seen end] {
        if {[lindex $e 0] ne "stanza"} continue
        set node [lindex $e 1]
        if {[dict get $node tag] eq "message"} {
            lappend ids [xsearch $node -get @id]
        }
    }
    return $ids
}

# Two stanzas in flight, then the peer "loses" the second and the socket dies.
proc two_in_flight_then_drop {} {
    peer configure -answer-r 0
    c configure -autoreconnect 1 -backoff {100}
    c connect
    until {[llength $::_tready] > 0}
    c write [j message -to you@127.0.0.1 -id m1]
    c write [j message -to you@127.0.0.1 -id m2]
    until {[llength [peer_message_ids]] == 2}
    set ::_temitted {}
    set ::_tsm {}
    set ::_peer_seen [llength [peer events]]
    peer forget
    peer drop 1
}

test connpeer-ack-confirms-a-prefix {<a h=N/> confirms the first N stanzas and no more} \
    {*}$common \
    -body {
        peer configure -answer-r 0
        c connect
        until {[llength $::_tready] > 0}
        c write [j message -to you@127.0.0.1 -id m1]
        c write [j message -to you@127.0.0.1 -id m2]
        until {[llength [peer_message_ids]] == 2}
        set ::_temitted {}
        peer ack 1
        until {[llength [sm_acked_ids]] > 0}
        set first [sm_acked_ids]
        peer ack 2
        until {[llength [sm_acked_ids]] > 1}
        list $first [sm_acked_ids]
    } -result {m1 {m1 m2}}

test connpeer-resumed-confirms-what-arrived {<resumed h=N/> acks what the old stream delivered and resends the rest} \
    {*}$common \
    -body {
        two_in_flight_then_drop
        until {[llength $::_tready] > 1}
        until {[llength [peer_message_ids]] > 0}
        list [sm_acked_ids] [peer_message_ids] $_tready
    } -result {m1 m2 {0 1}}

# The h on <failed/> is the server's last word on the abandoned stream: those
# stanzas arrived, so they are confirmed rather than replayed onto the fresh
# stream, and only what the server never counted goes out again.
test connpeer-resume-failed-confirms-what-arrived {<failed h=N/> acks what the server did receive, the fresh stream gets the rest} \
    {*}$common \
    -body {
        peer configure -refuse-resume 1
        two_in_flight_then_drop
        until {[llength $::_tready] > 1}
        until {[llength [peer_message_ids]] > 0}
        # Anything sent twice would arrive by now.
        after 300 {set ::_settle 1}; vwait ::_settle
        list [sm_acked_ids] [peer_message_ids] $_tready
    } -result {m1 m2 {0 0}}

test connpeer-close-is-final {close tells the peer, reports disconnected once, and stops retrying} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -backoff {100}
        c connect
        until {[llength $::_tready] > 0}
        c close
        set closed [peer wait closed]
        after 400 {set ::_settle 1}; vwait ::_settle
        list [expr {$closed ne ""}] [c state] [states] [expr {[peer wait connected 200] eq ""}]
    } -result {1 disconnected {connecting authenticating binding connected disconnected} 1}

# -- the phone's lifecycle, for real ----------------------------------------

test connpeer-suspend-then-resume {suspend drops the socket without a footer, so the server keeps the session and resume picks it up} \
    {*}$common \
    -body {
        peer configure -answer-r 0
        c configure -autoreconnect 1 -backoff {100}
        c connect
        until {[llength $::_tready] > 0}
        c write [j message -to you@127.0.0.1 -id kept]
        peer wait stanza
        set did [c suspend]
        set closed [expr {[peer wait closed] ne ""}]
        # Auto-reconnect is on and yet nothing dials: suspended means suspended.
        set redial [expr {[peer wait connected 400] ne ""}]
        set st [c status]
        c write [j message -to you@127.0.0.1 -id later]
        set resumed [c resume]
        until {[llength $::_tready] > 1}
        set got [peer wait stanza]
        list $did $closed $redial [dict get $st resumable] [dict get $st state] $_tready \
            $resumed [xsearch [lindex $got 1] -get @id] [lindex [states] 4] [lindex [states] end]
    } -result {1 1 0 1 suspended {0 1} 1 later suspended connected}

test connpeer-network-changed-cuts-the-wait {network_changed while waiting dials at once instead of waiting out the backoff} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -backoff {30000}
        c connect
        until {[llength $::_tready] > 0}
        peer drop
        until {[c state] eq "waiting"}
        set t0 [clock milliseconds]
        set did [c network_changed]
        until {[llength $::_tready] > 1}
        list $did [expr {[clock milliseconds] - $t0 < 5000}] $_tready
    } -result {1 1 {0 1}}

test connpeer-network-changed-probes-a-live-stream {network_changed on a live stream is an <r/> the server answers, and nothing else happens} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        peer forget
        set did [c network_changed]
        set probed [expr {[peer wait ack-requested] ne ""}]
        after 300 {set ::_settle2 1}; vwait ::_settle2
        list $did $probed [c state] [expr {[peer wait connected 100] eq ""}]
    } -result {1 1 connected 1}

test connpeer-csi-follows-the-server {set_active reaches the wire when the server offers XEP-0352, and is said again on a resume} \
    {*}$common \
    -body {
        peer configure -post-features {<csi xmlns='urn:xmpp:csi:0'/>}
        c configure -autoreconnect 1 -backoff {100}
        c connect
        until {[llength $::_tready] > 0}
        set csi [c csi_supported]
        c set_active 0
        set first [dict get [lindex [peer wait stanza] 1] tag]
        peer drop
        until {[llength $::_tready] > 1}
        set again [dict get [lindex [peer wait stanza] 1] tag]
        c set_active 1
        set third [dict get [lindex [peer wait stanza] 1] tag]
        set st [c status]
        list $csi $first $again $third [dict get $st csi]
    } -result {1 inactive inactive active 1}

test connpeer-csi-is-silent-without-the-feature {set_active says nothing to a server that never offered urn:xmpp:csi:0} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        peer forget
        c set_active 0
        list [c csi_supported] [expr {[peer wait stanza 300] eq ""}]
    } -result {0 1}

test connpeer-csi-offered-after-ready-is-seen {a <stream:features/> naming XEP-0352 after the stream is ready makes csi_supported true and set_active reach the wire} \
    {*}$common \
    -body {
        c connect
        until {[llength $::_tready] > 0}
        set before [c csi_supported]
        peer send-xml "<stream:features><csi xmlns='urn:xmpp:csi:0'/></stream:features>"
        until {[c csi_supported]} 3000
        peer forget
        c set_active 0
        set tag [dict get [lindex [peer wait stanza] 1] tag]
        list $before [c csi_supported] $tag [dict get [c status] csi]
    } -result {0 1 inactive 1}

test connpeer-bareconn-registration-shape {bareconn hands the features over and exchanges iqs unauthenticated} \
    -setup {
        fakepeer create ::peer -domain 127.0.0.1 -features "<register xmlns='http://jabber.org/features/iq-register'/>"
        set _bready 0
        set _bstanzas {}
        jlog configure -logproc {apply {{msg} {}}}
        bareconn b \
            -allow-plain 1 \
            -onready  {apply {{} {incr ::_bready}}} \
            -onstanza {apply {{stanza} {lappend ::_bstanzas $stanza}}}
    } -cleanup {
        catch {b destroy}
        catch {peer destroy}
        jlog configure -logproc ""
    } -body {
        b connect 127.0.0.1 [peer port]
        until {[llength $::_bstanzas] > 0}
        b writeStanza [j iq -type get -id reg-1 {j query -ns jabber:iq:register}]
        set got [peer wait stanza]
        peer send iq -type result -id reg-1 {j query -ns jabber:iq:register {j username}}
        until {[llength $::_bstanzas] > 1}
        list $_bready [dict get [lindex $_bstanzas 0] tag] [xsearch [lindex $got 1] -get @id] \
            [xsearch [lindex $_bstanzas 1] query username -get node] \
            [expr {[peer wait authenticated 100] eq ""}]
    } -match glob -result {1 features reg-1 {tag username*} 1}

