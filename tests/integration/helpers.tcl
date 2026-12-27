# Helpers shared by the integration suites: the ones that dial a real server.
#
# Backported from legacy-tacky/tests/tacky_integration (2026-09-18). The
# servers come from tests/servers/with_prosody.sh and with_ejabberd.sh, which
# put the server's name in XMPP_SERVER and the PEM of the certificate they
# generated for it in SPOOF_SSL_CERT; tests/run.tcl -integration turns the
# first into the `withServer`/`notProsody`/`notEjabberd` constraints, and
# `server_tacky` below turns the second into `backend -tls-ca`, which is how the
# client comes to trust a certificate no store has heard of. Nothing in the
# backend reads either variable.
package provide tacky::testhelpers::integration 0.1

package require tacky::testwait
package require tacky::testhelpers::mock

# The id (Message.id) of the row at stamp $ts of chat $chat in account
# $acc's store, "" when there is none: what `-id` takes, the one way to
# name a message since 1.3.0 removed `-timestamp`. row_id_of asks a client
# command directly.
proc row_id {acc chat ts} { row_id_of [tacky client $acc] $chat $ts }
proc row_id_of {client chat ts} { $client message messagestore idAt $chat $ts }

namespace eval ::test::helpers {}

# The server every suite talks to, as with_*.sh sets it up.
namespace eval ::test::server {
    variable HOST   example.local
    # The launcher's port (tests/servers/_lib.sh exports XMPP_PORT), 5222
    # when none is set.
    variable PORT   [expr {[info exists ::env(XMPP_PORT)] && $::env(XMPP_PORT) ne "" ? $::env(XMPP_PORT) : 5222}]
    # And its HTTP port (XMPP_HTTP_PORT: Prosody's OAuth endpoints), 5280.
    variable HTTP_PORT [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne "" ? $::env(XMPP_HTTP_PORT) : 5280}]
    variable DOMAIN example.local
    # The XEP-0114 component listener (_lib.sh exports XMPP_COMPONENT_PORT
    # and XMPP_COMPONENT_SECRET), 5347 and the rig's fixed secret when unset.
    variable COMPONENT_PORT [expr {[info exists ::env(XMPP_COMPONENT_PORT)] && $::env(XMPP_COMPONENT_PORT) ne "" ? $::env(XMPP_COMPONENT_PORT) : 5347}]
    variable COMPONENT_SECRET [expr {[info exists ::env(XMPP_COMPONENT_SECRET)] && $::env(XMPP_COMPONENT_SECRET) ne "" ? $::env(XMPP_COMPONENT_SECRET) : "tacky-component-secret"}]
    # The domain the listener accepts a component for (XMPP_COMPONENT_DOMAIN),
    # component.<domain> when unset: Openfire keeps that one for itself
    # (with_openfire.sh), so its rig names another.
    variable COMPONENT_DOMAIN [expr {[info exists ::env(XMPP_COMPONENT_DOMAIN)] && $::env(XMPP_COMPONENT_DOMAIN) ne "" ? $::env(XMPP_COMPONENT_DOMAIN) : "component.$DOMAIN"}]
}

# The binding (tacky::media::rtc) is built with libtackymedia linked in.
proc server_datachannel {} {
    return [expr {![catch {package require tacky::media::rtc}] && $::tacky::media::rtc::linked}]
}
::tcltest::testConstraint datachannel [server_datachannel]

# This build's libtackymedia_webrtc.so: $TACKY_WEBRTC_LIB, else dist/,
# where `make webrtc` puts it; "" when there is none or no binding to open
# it.
namespace eval ::test::server {
    variable WEBRTC_LIB [expr {[info exists ::env(TACKY_WEBRTC_LIB)]
        ? $::env(TACKY_WEBRTC_LIB)
        : [file join [file dirname [file dirname [file dirname \
            [file normalize [info script]]]]] dist libtackymedia_webrtc.so]}]
}
proc server_webrtc_lib {} {
    set lib $::test::server::WEBRTC_LIB
    expr {[file exists $lib] && ![catch {package require tacky::media::rtc}] ? $lib : ""}
}

# The real media stack this build runs calls on: datachannel when it is
# linked into the binding (MEDIA_BACKEND=datachannel), webrtc when its
# library is built (MEDIA_BACKEND=webrtc, the default), else remote, which
# needs nothing native and carries no call's media. The call suites need a
# real one (`realMedia`) and test the backend-agnostic tacky::media contract
# over it, so they run on whichever of the two this build has.
proc server_media_backend {} {
    if {[server_datachannel]} { return datachannel }
    if {[server_webrtc_lib] ne ""} { return webrtc }
    return remote
}
::tcltest::testConstraint realMedia [expr {[server_media_backend] ne "remote"}]

# The rig serves STUN/TURN and lists it by XEP-0215 (with_ejabberd.sh,
# XMPP_TURN_PORT): the ice_relay_only cases, which connect through it.
::tcltest::testConstraint turnRig [expr {[info exists ::env(XMPP_TURN_PORT)] && $::env(XMPP_TURN_PORT) ne ""}]

# The type of every ICE candidate in the elements $acc's session wrote
# since `server_watch_candidates $acc`, each with its ip: {type ip ...}, in
# the order written. A candidate is a <candidate/> with a type (XEP-0176)
# inside any element written. Kept as they are written, not read back from
# the console's backlog: that holds 2 MiB of both directions, and what a
# loaded server still answers after the sign-in (romeo's PEP nodes on a rig
# that ran for a while) pushed the call's own elements out of it
# (2026-12-24: 301 elements in it, none of them a candidate).
proc server_watch_candidates {acc} {
    set ::test::server::Written($acc) {}
    set c [tacky client $acc]
    $c conn configure -onconsole [list ::test::server::OnWritten $acc]
    $c conn console 1
}
proc ::test::server::OnWritten {acc dir xml args} {
    variable Written
    if {[string match out* $dir] && [string first "<candidate" $xml] >= 0} { lappend Written($acc) $xml }
}
proc server_written_candidates {acc} {
    set out {}
    foreach xml $::test::server::Written($acc) {
        foreach c [regexp -all -inline {<candidate\s[^>]*>} $xml] {
            if {![regexp {\stype=['"]([^'"]+)['"]} $c -> type]} continue
            regexp {\sip=['"]([^'"]+)['"]} $c -> ip
            lappend out $type [expr {[info exists ip] ? $ip : ""}]
            unset -nocomplain ip
        }
    }
    [tacky client $acc] conn console 0
    return $out
}

# Create the `tacky` front end for a suite: transient (no store on disk
# between runs), dialling the launcher's address and trusting its
# certificate, with backend's bgerror (tacky_init) so a background error fails a test
# instead of vanishing. Any further tacky_type options are passed through.
proc server_tacky {args} {
    # The media backend is the embedder's to name: `auto`, handed this
    # build's libtackymedia_webrtc.so when it has one, so a webrtc build
    # runs on webrtc and a datachannel build on datachannel; remote on a
    # build with neither, unless a suite says otherwise. webrtc runs on its
    # fake camera and dummy audio device: the container has neither a camera
    # nor a sound card, and the media still flows end to end.
    if {"-media-backend" ni $args && "-media" ni $args} {
        switch -- [server_media_backend] {
            webrtc {
                set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
                set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
                lappend args -media-backend auto -webrtc-lib [server_webrtc_lib]
            }
            datachannel  { lappend args -media-backend auto }
            default { lappend args -media-backend remote }
        }
    }
    tacky_init -transient 1 {*}[server_args backend] {*}$args
    # The chats' peeks (chatpeek.tcl StartChatPeeks) ask the archive for each
    # roster contact with no row once a fresh store's first catch-up has
    # ended, and file what comes: rows and queries no suite here counts on
    # after its <CatchupDone> (test_file's "writes no row" found 17), on
    # accounts every suite shares. Off for the rigs as for the unit
    # fixtures (tests/client/helpers.tcl); test_active_chats.tcl and
    # test_history_late_device.tcl switch them on for their own sign-ins.
    catch {set ::tacky_message::ChatPeekChatsMax 0}
    # A rig without SASL2 (XMPP_NO_SASL2: with_prosody.sh --no-sasl2,
    # Openfire) needs no word on the accounts since 1.3.8: one added without
    # `sasl2` signs in over RFC 6120 SASL where SASL2 is not offered, its pin
    # recording that (account.tcl's header; the audit's A4).
    # The stranger rule (message.tcl and calls.tcl StrangerBlocked) is
    # closed unless set, and the rig's accounts are no roster contacts of
    # each other: a message, a call propose or a room's invite between them
    # would be dropped. tacky_env opens it for the in-process fixtures; the
    # rule has suites of its own there.
    tacky setting set -key messages_from_strangers -value 1
}

# ::tacky destroyed after every account's stream has closed politely: each
# account's OMEMO device retired and the account disabled (its calls hang
# up, its transfers end, the footer goes out), and the event loop run
# until the core says each stream is closed (the server's footer back), at
# most $timeout ms. `tacky destroy` lets a close under way finish too
# (session.tcl's CLOSE_WAIT_MS), but blocked, with the loop stopped: a close
# relayed by a TcpProxy of this interpreter cannot cross it then, and until
# 2026-10-21 the destroy cut a close still under way outright -- a footer
# queued behind a hosted call's teardown never reached the server, which
# kept the session for resumption (XEP-0198, 300 s under ejabberd), a stale
# resource the later suites' romeo or juliet saw.
proc server_tacky_destroy {{timeout 5000}} {
    set handles {}
    catch {
        foreach acc [tacky account list] {
            catch {
                set c [tacky client $acc]
                lappend handles [$c conn Handle]
                # As the transient front end's own teardown does, first:
                # its OMEMO device leaves the account's lists, written
                # ahead of the close on the same stream (a disabled
                # account writes nothing more).
                catch {$c omemo retireDevice}
                tacky account disable -acc $acc
            }
        }
    }
    await_streams_closed $handles $timeout
    catch {tacky destroy}
}

# Spin the event loop until none of the sessions $handles (a client's
# `conn Handle`) has a stream still closing, or $timeout ms have passed.
proc await_streams_closed {handles {timeout 5000}} {
    set deadline [expr {[clock milliseconds] + $timeout}]
    while {[clock milliseconds] < $deadline} {
        set closing 0
        foreach h $handles {
            if {![catch {::tacky::xmpp::session::Get $h dying} d] && [llength $d]} { incr closing }
        }
        if {!$closing} return
        set tick ::test::helpers::_closeTick
        set $tick 0
        after 20 [list set $tick 1]
        vwait $tick
    }
}

# The certificate the launcher generated, as a PEM path; "" when no launcher
# set one (a load-only run, where every test is skipped anyway).
proc server_tls_ca {} {
    if {[info exists ::env(SPOOF_SSL_CERT)]} { return $::env(SPOOF_SSL_CERT) }
    return ""
}

# The address the launcher says to dial for the test domain, or "" when it
# set none (the domain is then expected to resolve by itself).
proc server_connect_host {} {
    if {[info exists ::env(XMPP_CONNECT_HOST)]} { return $::env(XMPP_CONNECT_HOST) }
    return ""
}

# The address a test's own socket dials to reach the server: the launcher's
# connect host, else the domain (for a proxy that stands between the client
# and the server, which cannot take -connect-host for it).
proc server_address {} {
    set host [server_connect_host]
    if {$host ne ""} { return $host }
    return $::test::server::HOST
}

# The rig's external component, as a dict {domain D port P secret S}: the
# domain the server accepts a component for (COMPONENT_DOMAIN), the
# listener's port and the handshake secret. The address to dial is
# server_address.
proc server_component {} {
    return [dict create domain $::test::server::COMPONENT_DOMAIN \
        port $::test::server::COMPONENT_PORT \
        secret $::test::server::COMPONENT_SECRET]
}

# What the launcher's environment says about reaching the server: `-tls-ca
# PATH` and `-connect-host ADDR`, each only when set, and the port when it
# is not 5222 -- for a `conn` or a client as `-port`, for a backend
# (`server_args backend`: `tacky_env -backend-args`, tacky_init) as
# `-connect-port`, and not at all for a `bareconn` (`server_args bare`),
# whose port is the one its `connect HOST PORT` names.
proc server_args {{for conn}} {
    set args {}
    set ca [server_tls_ca]
    if {$ca ne ""} { lappend args -tls-ca $ca }
    set host [server_connect_host]
    if {$host ne ""} { lappend args -connect-host $host }
    if {$for ne "bare" && $::test::server::PORT != 5222} {
        lappend args [expr {$for eq "backend" ? "-connect-port" : "-port"}] $::test::server::PORT
    }
    return $args
}

# MongooseIM's GraphQL admin API, which its rig serves unprotected on the
# loopback where ejabberd's has /api (with_mongooseim.sh): the answer's text,
# an error when it is none or names errors.
proc server_graphql {query} {
    package require http
    set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
        ? $::env(XMPP_HTTP_PORT) : 5280}]
    set tok [::http::geturl http://127.0.0.1:$port/api/graphql -type application/json -timeout 20000 \
        -query [format {{"query":"%s"}} [string map {\" \\\"} $query]]]
    try {
        set code [::http::ncode $tok]
        set body [::http::data $tok]
    } finally {
        ::http::cleanup $tok
    }
    if {$code != 200 || [string match {*"errors"*} $body]} {
        error "GraphQL: HTTP $code: [string range $body 0 300]"
    }
    return $body
}

# The NODES of ACC's phone at the push service SERVICE taken away, and the
# server's word for each waited for: a registration left behind outlives the
# suite, and the next one's messages would be pushed to it too. An account
# whose link the case cut comes back for it.
proc push_forget {acc service args} {
    set c [tacky client $acc]
    if {[$c conn state] eq "suspended"} { $c conn resume }
    foreach node $args {
        catch {$c push remove_target -serviceJid $service -node $node}
        set ::test::helpers::pushForgot ""
        set say {apply {{what args} { set ::test::helpers::pushForgot [list $what {*}$args] }}}
        set late [after 20000 {set ::test::helpers::pushForgot "no answer"}]
        while {![$c conn isReady] && $::test::helpers::pushForgot eq ""} {
            after 50 {set ::test::helpers::pushTick 1}
            vwait ::test::helpers::pushTick
        }
        if {$::test::helpers::pushForgot eq ""} {
            $c push disable -serviceJid $service -node $node -command [list {*}$say ok] -onerror [list {*}$say error]
            while {$::test::helpers::pushForgot eq ""} { vwait ::test::helpers::pushForgot }
        }
        after cancel $late
        # (ejabberd has no such registration any more once remove_target's
        # disable was taken, and says so.)
        if {[lindex $::test::helpers::pushForgot 0] ne "ok" && ![string match "*not found*" $::test::helpers::pushForgot]} {
            puts stderr "$acc's $node at $service is still registered: $::test::helpers::pushForgot"
        }
    }
}

# USER's session RESOURCE ended on the server, so the client's next stream is
# a fresh one, not a resumption: ejabberd's mod_http_api kick_session,
# Prosody's stand-in for it (servers/prosody/mod_rig_api.lua), MongooseIM's
# GraphQL, Openfire's REST API (which ends every session of USER). "" when the
# server said it did, else what it answered: a case that goes on without
# looking passes on a resumption unseen.
proc server_end_session {user host resource} {
    package require http
    set server [expr {[info exists ::env(TACKY_SERVER)] ? $::env(TACKY_SERVER) : ""}]
    if {$server eq "mongoose"} {
        catch {server_graphql [format {mutation { session { kickUserSession(user: "%s@%s/%s", reason: "test") { kicked } } }} \
            $user $host $resource]} a
        return [expr {[regexp {"kicked"\s*:\s*true} $a] ? "" : "the session was not ended on the server: $a"}]
    }
    if {$server eq "openfire"} {
        if {![info exists ::env(XMPP_ADMIN_PORT)]} { return "no XMPP_ADMIN_PORT to end a session through" }
        set call [list http://127.0.0.1:$::env(XMPP_ADMIN_PORT)/plugins/restapi/v1/sessions/$user \
            -method DELETE -headers [list Authorization $::env(XMPP_ADMIN_SECRET)]]
    } else {
        set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
            ? $::env(XMPP_HTTP_PORT) : 5280}]
        set call [list http://127.0.0.1:$port/api/kick_session -type application/json \
            -query [format {{"user":"%s","host":"%s","resource":"%s","reason":"test"}} $user $host $resource]]
    }
    if {[catch {::http::geturl {*}$call -timeout 10000} tok]} { return "the session was not ended on the server: $tok" }
    set code [::http::ncode $tok]
    set body [::http::data $tok]
    ::http::cleanup $tok
    expr {$code == 200 ? "" : "the session was not ended on the server: HTTP $code [string range $body 0 200]"}
}

# Options for a bare `conn` whose case counts its dials or its states: on
# MongooseIM a redial that shows the FAST token of the first sign-in is one
# dial more (the server proves nothing, the password signs in on the next:
# test_fast.tcl), so the token is not asked for there. Nothing elsewhere.
proc server_no_fast {} {
    if {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "mongoose"} {
        return {-sasl-pin {nofast 1}}
    }
    return {}
}

# Wait until account $acc of ::tacky sees account $peer's session -- the
# one $peer's client is bound as -- with its caps resolved, and fail at
# once, naming them, when it sees another session of $peer beside it. The
# direct-transfer suites pick their target among the contact's resources,
# and a session an earlier suite left on the server (a connection dropped
# rather than closed is kept there to be resumed, XEP-0198, for minutes)
# would be picked, or have its caps asked first, instead of the live one.
proc await_sole_device {acc peer {timeout 30000}} {
    set c [tacky client $acc]
    set own [jid resource [[tacky client $peer] cget -jid]]
    set deadline [expr {[clock milliseconds] + $timeout}]
    while 1 {
        set entries [$c presence resources -jid $peer]
        if {[dict exists $entries $own]} {
            set stale [lsearch -all -inline -exact -not [dict keys $entries] $own]
            if {[llength $stale]} {
                error "$acc sees stale sessions of $peer beside $own: $stale\
                    (left on the server by an earlier suite)"
            }
            set info [dict get $entries $own client]
            if {$info ne "" && [dict exists $info features]
                    && [llength [dict get $info features]]} {
                return
            }
        }
        if {[clock milliseconds] > $deadline} {
            error "$acc never saw $peer/$own with its caps (sees: [dict keys $entries])"
        }
        set tick ::test::helpers::_soleTick
        set $tick 0
        after 50 [list set $tick 1]
        vwait $tick
    }
}

# Whether $acc has the device $peer's session here runs as on $peer's list. A
# list that names some device may name one an earlier case left, and what is
# sealed to that one alone $peer cannot read.
proc omemo_knows {acc peer} {
    set dev [[tacky client $peer] omemo device_id]
    expr {$dev != 0 && $dev in [[tacky client $acc] omemo device_list -jid $peer]}
}

# Make $a and $b (two connected accounts of the one `tacky`) subscribed to
# each other both ways: each asks, and each approves once the other's
# request has arrived, as a user would. An approval sent before the request
# is a pre-approval (RFC 6121 §3.4), which a server need not keep and
# MongooseIM drops; ejabberd and Prosody happened to take it. A side whose
# roster already says `from` or `both` (an earlier test's) has nothing to
# approve. Call it with the presence <Changed> waits already armed. It
# returns once both rosters say `both`: an approval is only written when
# `approve` returns, and a side still at `to` sees the other's presence
# (and caps) while the other does not see its own, so what goes only to a
# party that sees our presence (receipts, markers, chat states) would not
# go yet.
proc server_befriend {a b {timeout 10000}} {
    set ns ::test::helpers::befriend
    set tags {}
    foreach {acc peer} [list $a $b $b $a] {
        set ${ns}($acc) 0
        lappend tags [tacky listen roster <Subscribe> -acc $acc -jid $peer -type subscribe \
            [list apply {{var args} { set $var 1 }} ${ns}($acc)]]
    }
    try {
        tacky roster subscribe -acc $a -jid $b
        tacky roster subscribe -acc $b -jid $a
        foreach {acc peer} [list $a $b $b $a] {
            set deadline [expr {[clock milliseconds] + $timeout}]
            while {![set ${ns}($acc)]
                    && [tacky roster subscription -acc $acc -jid $peer] ni {from both}} {
                if {[clock milliseconds] > $deadline} {
                    error "no subscription request from $peer reached $acc"
                }
                after 50 [list set ${ns}(tick) 1]
                vwait ${ns}(tick)
            }
            tacky roster approve -acc $acc -jid $peer
        }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {[tacky roster subscription -acc $a -jid $b] ne "both"
                || [tacky roster subscription -acc $b -jid $a] ne "both"} {
            if {[clock milliseconds] > $deadline} {
                error "$a and $b not subscribed both ways: [tacky roster subscription -acc $a -jid $b] / [tacky roster subscription -acc $b -jid $a]"
            }
            after 50 [list set ${ns}(tick) 1]
            vwait ${ns}(tick)
        }
    } finally {
        foreach tag $tags { catch {tacky unlisten $tag} }
    }
}

# Make $a and $b (two connected accounts of the one `tacky`) strangers
# again: each removes the other's roster item (RFC 6121 2.5: the server
# cancels the subscriptions both ways and drops the item), and the call
# returns once neither client's roster lists the other at all. A suite
# that needs two strangers starts with it, since an earlier suite on the
# same rig may have left them mutual contacts (server_befriend).
proc server_unfriend {a b {timeout 10000}} {
    set ns ::test::helpers::unfriend
    set deadline [expr {[clock milliseconds] + $timeout}]
    # Each roster as the server has it now: the session's own fetch is
    # answered before this one (a c2s session answers in order).
    foreach acc [list $a $b] {
        set ${ns}($acc) 0
        [tacky client $acc] roster request -command [list apply {{var args} { set $var 1 }} ${ns}($acc)]
        while {![set ${ns}($acc)]} {
            if {[clock milliseconds] > $deadline} { error "$acc never had its roster" }
            after 50 [list set ${ns}(tick) 1]
            vwait ${ns}(tick)
        }
    }
    foreach {acc peer} [list $a $b $b $a] {
        if {[tacky roster subscription -acc $acc -jid $peer] ne ""} {
            [tacky client $acc] roster remove -jid $peer
        }
    }
    set again [expr {[clock milliseconds] + 2000}]
    foreach {acc peer} [list $a $b $b $a] {
        while {[set sub [tacky roster subscription -acc $acc -jid $peer]] ne ""} {
            if {[clock milliseconds] > $deadline} {
                error "$acc still lists $peer ($sub)"
            }
            # A push that left the item at none (the other's removal came
            # first) is removed here too.
            if {$sub eq "none"} { [tacky client $acc] roster remove -jid $peer }
            # Two removals that cross: ejabberd's push of the one may come
            # after the other's. The roster is asked for, and what is left
            # removed, every 2 s.
            if {[clock milliseconds] > $again} {
                set again [expr {[clock milliseconds] + 2000}]
                [tacky client $acc] roster request
                [tacky client $acc] roster remove -jid $peer
            }
            after 100 [list set ${ns}(tick) 1]
            vwait ${ns}(tick)
        }
    }
}

# After server_befriend: until both clients' rosters say `both`.
# server_befriend returns once each side has approved, before the roster
# pushes of the approvals reach the clients (Prosody sends the last one
# after its answer), so a check of the other as a contact waits here.
proc server_await_both {a b {timeout 10000}} {
    set ns ::test::helpers::awaitboth
    set deadline [expr {[clock milliseconds] + $timeout}]
    foreach {acc peer} [list $a $b $b $a] {
        while {[tacky roster subscription -acc $acc -jid $peer] ne "both"} {
            if {[clock milliseconds] > $deadline} {
                error "$acc never had $peer as both ways subscribed"
            }
            after 50 [list set ${ns}(tick) 1]
            vwait ${ns}(tick)
        }
    }
}

# After server_befriend: once both rosters say `both`, $a and $b each send
# the other their presence again, directed (the client does not repeat
# the broadcast one the stream carries already), each followed by a ping
# of the server, whose answer says the server has taken the presence (a
# c2s session handles its stanzas in order) and routed it to the other's
# session. A PEP +notify delivery needs it on ejabberd: mod_caps keeps a
# contact's caps in the owner's session only from an available presence
# that arrives while the owner's roster item is `from` or `both`
# (c2s_presence_in), and when the two approvals cross, the contact's first
# presence comes on `to` alone and is skipped for good -- the owner's PEP
# events never reach that contact until it sends another presence (or the
# owner signs in again). Prosody keeps caps whatever the subscription.
# Both accounts connected.
proc server_resend_presence {a b {timeout 10000}} {
    set ns ::test::helpers::resend
    set deadline [expr {[clock milliseconds] + $timeout}]
    server_await_both $a $b $timeout
    foreach {acc peer} [list $a $b $b $a] {
        set c [tacky client $acc]
        set st [$c presence ownStanza]
        dict set st attrs to $peer
        $c write $st
        set ${ns}($acc) ""
        $c iq request -type get -to [jid domain $acc] \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [list apply {{var st} { set $var [xsearch $st -get @type] }} ${ns}($acc)]
        while {[set ${ns}($acc)] eq ""} {
            if {[clock milliseconds] > $deadline} {
                error "no answer to $acc's ping after its presence"
            }
            after 50 [list set ${ns}(tick) 1]
            vwait ${ns}(tick)
        }
    }
}

# Send in room $chat from account $acc (`message send -chat $chat` and
# $args) and answer the <Confirmed> that carries the row's stanza-id (its
# -server_id), the one a reply or a thread names the message by. A room's
# send is confirmed twice when stream management acks it before the room's
# reflection comes (the ack's <Confirmed> has no server_id, the reflection's
# tells it again with it): the first <Confirmed> after a send may be the
# ack's, with no thread to open yet (`thread_id` answers ""), or the
# reflection of the send before, which a test then took for this one and
# corrected the wrong message. This waits for this row's, by its id.
proc server_room_send {acc chat args} {
    set seen [testwait::Flag ""]
    set tag [tacky listen message <Confirmed> -acc $acc -jid $chat \
        [list apply {{v argsL} { lappend $v $argsL }} $seen]]
    try {
        set ts [[tacky client $acc] message send -chat $chat {*}$args]
        set id [row_id $acc $chat $ts]
        set until [expr {[clock milliseconds] + 15000}]
        while 1 {
            foreach ev [set $seen] {
                if {[dict getdef $ev -id ""] eq $id && [dict getdef $ev -server_id ""] ne ""} {
                    return $ev
                }
            }
            if {[clock milliseconds] >= $until} {
                error "server_room_send: no <Confirmed> with a stanza-id for $id in $chat"
            }
            set tick [testwait::Flag]
            set t [after 100 [list set $tick 1]]
            vwait $tick
            after cancel $t
            unset $tick
        }
    } finally {
        tacky unlisten $tag
        unset -nocomplain $seen
    }
}

# Displayed text of a derived message dict: the text body or a media caption.
# "" for a retracted tombstone, which carries no content.
proc ::test::helpers::msgText {msg} {
    if {![dict exists $msg content]} { return "" }
    set content [dict get $msg content]
    switch -- [dict get $content type] {
        media { return [dict get $content caption] }
        text  { return [dict get $content body] }
    }
    return ""
}

# TcpProxy - transparent byte-level TCP proxy with kill switch
#
# Sits between client and server, forwarding raw bytes. TLS handshakes
# pass through end-to-end (the proxy never terminates TLS). Calling
# "kill" abruptly severs both sides, causing the client's reader to
# see EOF -- same as a real network drop from the server; "freeze" leaves
# them open and silent, as a network taken down under a phone does.
tacky::type TcpProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0
    # Connections `freeze` left open and silent.
    variable frozen {}

    constructor {shost sport} {
        set serverHost $shost
        set serverPort $sport
        set listenSock [socket -server [mymethod OnAccept] 0]
        set localPort [lindex [fconfigure $listenSock -sockname] 2]
    }

    method port {} { return $localPort }

    # 1: every connection is closed as it comes, nothing forwarded -- a
    # server out of reach (a VPN off, a firewall), the client's dials
    # failing until `refuse 0`.
    # hold: every connection is kept open and silent instead, as a route
    # that swallows the packets does (the dial waits for its timeout).
    variable refusing 0
    method refuse {on} { set refusing [expr {$on eq "hold" ? "hold" : !!$on}] }

    method OnAccept {chan addr port} {
        if {$refusing eq "hold"} {
            lappend frozen $chan
            return
        }
        if {$refusing} {
            catch {close $chan}
            return
        }
        set clientSock $chan
        set serverSock [socket $serverHost $serverPort]
        foreach s [list $clientSock $serverSock] {
            fconfigure $s -blocking 0 -buffering none -translation binary
        }
        fileevent $clientSock readable [mymethod Fwd $clientSock $serverSock]
        fileevent $serverSock readable [mymethod Fwd $serverSock $clientSock]
    }

    # The bytes read are passed on before an end of file closes both sides:
    # a stream's closing </stream> and the FIN behind it arrive in one read,
    # and dropping them leaves the server a connection that merely broke,
    # which it keeps as a session to resume (XEP-0198) for minutes -- a
    # stale resource of the account that later suites see (2026-10-21).
    # Each connection has its own pair: a client that closes one and dials
    # the next at once (an unproven FAST token, MongooseIM) has the old one
    # still ending beside the new, and forwarding by the variables alone left
    # it at its end of file for ever, readable, the event loop never idle.
    method Fwd {from to} {
        if {[catch {set data [read $from]}]} {
            $self End $from $to
            return
        }
        if {$data ne ""} { catch {puts -nonewline $to $data; flush $to} }
        if {[eof $from]} { $self End $from $to }
    }

    # One connection over: its two sockets closed.
    method End {args} {
        foreach s $args {
            catch {fileevent $s readable {}}
            catch {close $s}
            if {$s eq $clientSock} { set clientSock "" }
            if {$s eq $serverSock} { set serverSock "" }
        }
    }

    # Spin the event loop until the connection through the proxy has ended
    # (either side closed it), or $ms have passed: what a cleanup calls
    # after closing the client and before destroying the proxy, so the
    # stream's close reaches the server and its session ends there rather
    # than waiting to be resumed.
    method drain {{ms 5000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {($clientSock ne "" || $serverSock ne "") && [clock milliseconds] < $deadline} {
            set tick [namespace current]::drainTick
            set $tick 0
            after 20 [list set $tick 1]
            vwait $tick
        }
    }

    # Whether no connection is being forwarded (none accepted yet, or the
    # last one ended).
    method idle {} {
        expr {$clientSock eq "" && $serverSock eq ""}
    }

    # The connection goes silent both ways and stays open, as a phone's
    # does when its network is taken down under it: nothing is forwarded,
    # nothing is read from the server (whose writes pile up in the kernel's
    # buffers), and neither side hears an end. The next connection through
    # the proxy is forwarded as usual; kill closes the frozen ones too.
    method freeze {} {
        foreach sock {clientSock serverSock} {
            if {[set $sock] ne ""} {
                catch {fileevent [set $sock] readable {}}
                lappend frozen [set $sock]
                set $sock ""
            }
        }
    }

    method kill {} {
        foreach s $frozen { catch {close $s} }
        set frozen {}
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
        if {$listenSock ne ""} {
            catch {close $listenSock}
        }
    }
}
