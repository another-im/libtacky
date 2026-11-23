# Anonymous accounts against a real server (account.tcl's "Anonymous
# accounts", since 1.3.0-beta7; the guests of 2026-11-23): a guest signs
# in with SASL ANONYMOUS on the server's own domain, is told the JID the
# server assigned, joins a room juliet made under the nick it was added
# with, writes there, and is forgotten at logout.
#
# The rig names its anonymous domain in XMPP_ANON_DOMAIN (with_ejabberd.sh:
# its own domain, auth_method [mnesia, anonymous]); a rig that exports none
# runs no case of it (`anonymousRig`). Prosody's rig exports none: Prosody
# cannot offer ANONYMOUS beside the users' method on one host, and
# anonymous sign-in there is unsupported. There the other side is proved
# instead: its domain offers no ANONYMOUS, and the account is refused with
# conn <AuthError> code NO_ANONYMOUS, nothing else tried (`noAnonymousRig`,
# Prosody alone: what MongooseIM and Openfire offer is theirs to say).
#
# A rig whose server asks an anonymous login for a proof of work first
# (XMPP_ANON_POW: with_ejabberd.sh loads anotherim-server's mod_guests from
# EJABBERD_SERVER_IMAGE with `anonymous_pow`) runs `anonymousPowRig`: the
# challenge is solved, conn <PowProgress> says so, and the guest signs in.
# Without that image the case skips; the wire is also proved in-process
# (tests/client/test_session_sasl.tcl's anonymous-pow-* cases).
#
# A rig whose server offers SASL2 to a stream naming no user (ejabberd with
# anotherim-server's SASL2-anonymous patch, upstream after 26.09: run it as
# XMPP_IMAGE and say so with XMPP_ANON_SASL2=1) runs `anonymousSasl2Rig`:
# the guest signs in over SASL2 with Bind 2, never FAST. Every other case
# runs over whichever the server offers; on 26.09 that is RFC 6120 SASL.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require http

namespace eval ::test::anonymous_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable JULIET juliet@example.local
    variable ANON [expr {[info exists ::env(XMPP_ANON_DOMAIN)] ? $::env(XMPP_ANON_DOMAIN) : ""}]
    variable ROOM ""
    variable Seq 0

    ::tcltest::testConstraint anonymousRig [expr {$ANON ne ""}]
    ::tcltest::testConstraint anonymousPowRig [expr {$ANON ne ""
        && [info exists ::env(XMPP_ANON_POW)] && $::env(XMPP_ANON_POW) ne ""}]
    ::tcltest::testConstraint anonymousSasl2Rig [expr {$ANON ne ""
        && [info exists ::env(XMPP_ANON_SASL2)] && $::env(XMPP_ANON_SASL2) eq "1"}]
    ::tcltest::testConstraint noAnonymousRig [expr {$ANON eq ""
        && [info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "prosody"}]

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # juliet signed in, and a room of its own per case, made by her.
    proc setup {} {
        variable HOST
        variable JULIET
        variable ROOM
        variable TIMEOUT
        variable Seq
        set ROOM guests[clock milliseconds][incr Seq]@conference.example.local
        server_tacky
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $JULIET
        wait_events [list [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        set v [namespace current]::_joined
        set $v 0
        set t [tacky listen muc <Joined> -acc $JULIET -jid $ROOM [list apply {{v ev} { set $v 1 }} $v]]
        [tacky client $JULIET] muc join -jid $ROOM -nick juliet
        wait_var $v $TIMEOUT
        tacky unlisten $t
        set d [namespace current]::_inst
        set $d 0
        [tacky client $JULIET] muc create_instant -jid $ROOM \
            -command [list apply {{d args} { set $d 1 }} $d]
        wait_var $d $TIMEOUT
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # The guest added and enabled; answers its account <Ready>'s args.
    proc guestUp {{nick Guest}} {
        variable ANON
        variable TIMEOUT
        set v [namespace current]::_ready
        set $v ""
        set t [tacky listen account <Ready> -acc $ANON [list apply {{v ev} { set $v $ev }} $v]]
        tacky account add -acc $ANON -anonymous 1 -nick $nick
        tacky account enable -acc $ANON
        try {
            wait_var $v $TIMEOUT
        } finally {
            tacky unlisten $t
        }
        return [set $v]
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

    # The row of client $c in the room whose body is $body, or "".
    proc row {c body} {
        variable ROOM
        foreach m [dict get [$c message messagestore get latest $ROOM?join] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    set common {
        -setup { ::test::anonymous_int::setup }
        -cleanup { ::test::anonymous_int::cleanup }
    }

    test anonymous-int-signs-in-with-a-jid-the-server-picks \
        {a guest signs in with SASL ANONYMOUS and is told the JID the server assigned on the anonymous domain, the account still keyed by the domain; a second guest after a logout is given another} \
        {*}$common -constraints {withServer anonymousRig} -body {
            variable ANON
            set ev [guestUp]
            set jid [dict get $ev -jid]
            set c [tacky client $ANON]
            set r [list [jid domain $jid] [expr {[jid username $jid] ne ""}] \
                [string equal [jid bare [$c cget -jid]] $jid] [dict get $ev -nick] \
                [dict get [$c conn status] state] [lsort [tacky account list -enabled 1]]]
            tacky account remove -acc $ANON
            set ev2 [guestUp Other]
            lappend r [expr {[dict get $ev2 -jid] ne $jid}] [dict get $ev2 -nick]
            set r
        } -result [list $::test::anonymous_int::ANON 1 1 Guest connected \
            [lsort [list $::test::anonymous_int::ANON $::test::anonymous_int::JULIET]] 1 Other]

    test anonymous-int-joins-under-its-nick-and-writes \
        {the guest joins juliet's room naming no nick and is in it as the nick it was added with; what it writes there reaches juliet from that nick, and juliet's reply reaches it} \
        {*}$common -constraints {withServer anonymousRig} -body {
            variable ANON
            variable JULIET
            variable ROOM
            guestUp
            set g [tacky client $ANON]
            set j [tacky client $JULIET]
            tacky muc join -acc $ANON -jid $ROOM
            waitUntil {[$g muc is_joined -jid $ROOM]}
            waitUntil {[$j muc occupant -jid $ROOM -nick Guest] ne ""}
            set body "from the guest [clock milliseconds]"
            $g message send -chat $ROOM?join -body $body
            waitUntil {[row $j $body] ne ""}
            set reply "welcome [clock milliseconds]"
            $j message send -chat $ROOM?join -body $reply
            waitUntil {[row $g $reply] ne ""}
            list [$g muc my_nick -jid $ROOM] [dict get [row $j $body] is_outgoing] \
                [dict get [row $g $reply] is_outgoing]
        } -result {Guest 0 0}

    test anonymous-int-logout-forgets-the-guest \
        {account remove (the guest's logout) ends the session: the guest leaves juliet's room, the account is no longer listed, and the server holds neither the session nor the user (ejabberd's admin API)} \
        {*}$common -constraints {withServer anonymousRig notProsody notMongoose notOpenfire} -body {
            variable ANON
            variable JULIET
            variable ROOM
            set jid [dict get [guestUp] -jid]
            tacky muc join -acc $ANON -jid $ROOM
            set j [tacky client $JULIET]
            waitUntil {[$j muc occupant -jid $ROOM -nick Guest] ne ""}
            tacky account remove -acc $ANON
            waitUntil {[$j muc occupant -jid $ROOM -nick Guest] eq ""}
            # The server forgot the session, and the user with it: no
            # resource left (a stream cut rather than closed would be kept
            # for resumption), and no such account any more (ejabberd
            # purges an anonymous user at its session's end).
            lassign [split [jid bare $jid] @] user host
            set args [format {{"user": "%s", "host": "%s"}} $user $host]
            waitUntil {[api user_resources $args] eq {[]}} 10000
            list [tacky account list] [tacky account exists -acc $ANON] [api check_account $args]
        } -result [list $::test::anonymous_int::JULIET 0 1]

    test anonymous-int-comes-back-after-a-drop \
        {the guest's connection is cut under it: it comes back into juliet's room by itself, resumed under its JID or, where the server could not resume it, signed in afresh under a new one (account <Ready> again) and joined again under its nick; what it writes then reaches juliet} \
        {*}$common -constraints {withServer anonymousRig} -body {
            variable ANON
            variable JULIET
            variable ROOM
            variable TIMEOUT
            set proxy [TcpProxy [namespace current]::proxy [server_address] $::test::server::PORT]
            try {
                set v [namespace current]::_ready
                set $v ""
                set t [tacky listen account <Ready> -acc $ANON [list apply {{v ev} { lappend $v $ev }} $v]]
                tacky account add -acc $ANON -anonymous 1 -nick Guest -host 127.0.0.1 -port [$proxy port]
                tacky account enable -acc $ANON
                waitUntil {[llength [set $v]] >= 1}
                set g [tacky client $ANON]
                set j [tacky client $JULIET]
                tacky muc join -acc $ANON -jid $ROOM
                waitUntil {[$j muc occupant -jid $ROOM -nick Guest] ne ""}
                set before [$g cget -jid]
                $proxy kill
                waitUntil {![$g conn isReady]} 10000
                waitUntil {[$g conn isReady] && [$g muc is_joined -jid $ROOM]} 60000
                waitUntil {[$j muc occupant -jid $ROOM -nick Guest] ne ""} 30000
                set body "back again [clock milliseconds]"
                $g message send -chat $ROOM?join -body $body
                waitUntil {[row $j $body] ne ""}
                tacky unlisten $t
                set after [$g cget -jid]
                # Resumed: the same JID and one <Ready>; else a new JID and a
                # second <Ready> telling it.
                set ok [expr {$after eq $before || [llength [set $v]] >= 2}]
                list $ok [$g muc my_nick -jid $ROOM] [dict get [row $j $body] is_outgoing]
            } finally {
                catch {$proxy destroy}
            }
        } -result {1 Guest 0}

    test anonymous-int-solves-the-servers-proof-of-work \
        {a server that asks an anonymous login for a proof of work has it solved: conn <PowProgress> says solving then solved, at the rig's difficulty, and the guest signs in and is told its JID} \
        {*}$common -constraints {withServer anonymousPowRig} -body {
            variable ANON
            set v [namespace current]::_pow
            set $v {}
            set t [tacky listen conn <PowProgress> -acc $ANON [list apply {{v ev} { lappend $v $ev }} $v]]
            try {
                set jid [dict get [guestUp] -jid]
            } finally {
                tacky unlisten $t
            }
            set states [lmap e [set $v] { dict get $e -state }]
            list [lindex $states 0] [lindex $states end] \
                [dict get [lindex [set $v] 0] -difficulty] [jid domain $jid]
        } -result [list solving solved [expr {[info exists ::env(XMPP_ANON_POW)] ? $::env(XMPP_ANON_POW) : ""}] \
            $::test::anonymous_int::ANON]

    test anonymous-int-signs-in-over-sasl2-with-bind-2 \
        {on a server that offers SASL2 to a stream naming no user the guest signs in there: ANONYMOUS over SASL2 with an inline Bind 2 (no restart), no FAST token asked for, and the JID the <success/> names on the anonymous domain; a second guest after a logout the same way under another JID} \
        {*}$common -constraints {withServer anonymousSasl2Rig} -body {
            variable ANON
            set r {}
            foreach nick {Guest Other} {
                set jid [dict get [guestUp $nick] -jid]
                set link [dict get [[tacky client $ANON] conn status] link]
                lappend r [dict get $link sasl_mechanism] [dict get $link sasl2] [dict get $link bind2] \
                    [dict get $link fast] [jid domain $jid]
                lappend jids $jid
                tacky account remove -acc $ANON
            }
            lappend r [expr {[lindex $jids 0] ne [lindex $jids 1]}]
        } -result [list ANONYMOUS 1 1 0 $::test::anonymous_int::ANON ANONYMOUS 1 1 0 $::test::anonymous_int::ANON 1]

    test anonymous-int-refused-where-the-server-offers-no-anonymous \
        {on a server whose domain offers no ANONYMOUS the guest's first connect ends with conn <AuthError> code NO_ANONYMOUS, and no other mechanism is tried} \
        {*}$common -constraints {withServer noAnonymousRig} -body {
            variable HOST
            variable TIMEOUT
            set v [namespace current]::_auth
            set $v ""
            set t [tacky listen conn <AuthError> -acc $HOST [list apply {{v ev} { set $v $ev }} $v]]
            tacky account add -acc $HOST -anonymous 1 -nick Guest
            tacky account enable -acc $HOST
            try {
                wait_var $v $TIMEOUT
            } finally {
                tacky unlisten $t
            }
            set ev [set $v]
            set st [[tacky client $HOST] conn status]
            set mech [expr {[dict exists $st link sasl_mechanism] ? [dict get $st link sasl_mechanism] : ""}]
            list [dict get $ev -code] $mech
        } -result {NO_ANONYMOUS {}}
}

cleanupTests
