# One dial of the Tcl session (tacky/xmpp/session/stream.tcl) over
# mock_stream.tcl: redirects (R19), the server's header and ours (R21), the
# component and bare modes (R22), and the rest of what a dial is made of --
# stream errors, the footer, a refused certificate, the generation guard,
# the link the status reports, the stream opened in the clear by the core.
# The Tcl ports of the Rust session's session.rs tests (until 2026-10-07)
# (see_other_host_redials_the_named_host_at_once_with_the_same_domain_and_policy,
# a_redirect_loop_is_followed_only_so_far,
# a_redirect_to_something_that_is_not_a_host_is_not_followed,
# see_other_uri_moves_a_websocket_and_never_from_wss_to_ws,
# a_redirect_keeps_the_kind_of_the_endpoint_it_replaces_and_refuses_what_is_not_one,
# see_other_host_on_a_websocket_stream_is_not_followed,
# the_status_says_what_the_connection_is_made_of,
# before_the_shell_speaks_the_link_is_the_endpoint_dialled,
# a_websocket_url_names_its_host_and_port, a_url_without_a_scheme...,
# a_second_opened_for_the_same_dial_does_not_start_the_stream_over) and of
# spec_stream.rs's header cases and negotiate.rs's component and bare ones.
package require tcltest
namespace import ::tcltest::*
package require tacky::sessionrig

# The server's header on the dial under way (the host's connect when none
# is), then a redirect in place of features.
proc redirected {to} {
    if {[rig::h] eq ""} { tacky::xmpp::session::connect $rig::S }
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h]
    rig::el "<stream:error><see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'>$to</see-other-host></stream:error>"
}
proc first {type} {
    foreach e [rig::notable] { if {[dict get $e type] eq $type} { return $e } }
    return ""
}
proc dialled {} {
    set c [mockstream::config [rig::h]]
    set out [list [dict get $c endpoint]]
    foreach k {host port url direct_tls tls} { if {[dict exists $c $k]} { lappend out $k [dict get $c $k] } }
    return $out
}
# Connect only, with the server's header given as ATTRS.
proc header {attrs args} {
    set S [rig::new {*}$args]
    rig::events
    rig::open {} $attrs
    return $S
}

# -- R19: redirects -------------------------------------------------------------------

test stream-r19-see-other-host-redials-at-once {see-other-host redials the named host at once, STARTTLS kept, no error said; no port is 5222; the header still names the domain} -body {
    set S [rig::new]
    rig::events
    redirected xmpp2.example.test:5999
    set out [list [dialled] [lsearch -all -inline [rig::types] *error*] [lsearch -inline -all [rig::types] disconnected]]
    redirected {[2001:db8::7]}
    lappend out [dialled]
    rig::wire
    mockstream::opened [rig::h] {encrypted 0}
    lappend out [dict get [lindex [mockstream::headers [rig::h]] end] to] \
        [dict get [mockstream::config [rig::h]] domain]
} -result {{tcp host xmpp2.example.test port 5999 direct_tls 0 tls required} {} {} {tcp host 2001:db8::7 port 5222 direct_tls 0 tls required} example.test example.test}

test stream-r19-a-loop-is-followed-only-so-far {five redirects in a row are followed, the sixth ends the connection with see-other-host; the host's next connect starts the count over} -body {
    set S [rig::new]
    for {set i 0} {$i < 5} {incr i} { redirected loop.example.test }
    rig::events
    redirected loop.example.test
    set e [first disconnected]
    set out [list [string match "*6 times in a row*" [dict get $e reason]] [dict get $e condition]]
    tacky::xmpp::session::connect $S
    lappend out [dialled]
    redirected loop.example.test
    lappend out [lindex [dialled] 2]
} -result {1 see-other-host {tcp host 127.0.0.1 port 1 direct_tls 0 tls required} loop.example.test}

test stream-r19-a-server-named-target-is-dialled-on-the-public-internet-only {a host a redirect names is dialled with public_only (the core dials none of its private, loopback, link-local or unique-local addresses), unless the configured endpoint is itself private or a proxy carries the dial; the configured endpoint never is (audit 2026-12-07 B6)} -body {
    set out {}
    foreach {configured to} {
        {-host xmpp.example.test -port 5222} 10.0.0.1
        {-host xmpp.example.test -port 5222} {[fd00::1]:5222}
        {-host xmpp.example.test -port 5222} xmpp2.example.test
        {-host ""} 127.0.0.1:6379
        {-host 192.168.1.10 -port 5222} 192.168.1.11
        {-host xmpp.local -port 5222} 10.0.0.1
        {-host xmpp.example.test -port 5222 -proxy {host 127.0.0.1 port 9050}} 10.0.0.1
    } {
        set S [rig::new {*}$configured]
        rig::events
        tacky::xmpp::session::connect $S
        lappend out [dict getdef [mockstream::config [rig::h]] public_only 0]
        redirected $to
        lappend out [dict getdef [mockstream::config [rig::h]] public_only 0]
    }
    set out
} -result {0 1 0 1 0 1 0 1 0 0 0 0 0 0}

test stream-r19-not-a-host-is-not-followed {a redirect to something that is no host is not followed} -body {
    set out {}
    foreach bad {{} {bad host} a:b:c host:0 host:99999 {[::1}} {
        set S [rig::new]
        rig::events
        redirected $bad
        set e [first disconnected]
        lappend out [string match "*not followed*" [dict get $e reason]]
    }
    set out
} -result {1 1 1 1 1 1}

test stream-r19-the-kind-of-the-endpoint-is-kept {direct TLS stays direct and keeps its port unless one is named; a WebSocket endpoint is not moved by see-other-host; a domain looked up goes to STARTTLS 5222; an IPv6 literal ends at its bracket; see-other-uri names ws:// or wss:// without spaces or control characters} -body {
    namespace eval ::tacky::xmpp::session::stream {
        set direct {kind directtls host a.example.test port 5223}
        list [RedirectHost $direct b.example.test] [RedirectHost $direct b.example.test:443] \
            [RedirectHost {kind websocket url wss://a.example.test/ws} b.example.test] \
            [RedirectHost {kind srv} {[::1]}] [SplitHostPort {[::1]5222}] \
            [RedirectUri https://b.example.test/ws 0] [RedirectUri "wss://b.example.test/a b" 1] \
            [RedirectUri "wss://b.example.test/\x07" 1] [RedirectUri " ws://b.example.test/ws " 0]
    }
} -result {{ok {kind directtls host b.example.test port 5223}} {ok {kind directtls host b.example.test port 443}} {error {a WebSocket endpoint is redirected with see-other-uri}} {ok {kind starttls host ::1 port 5222}} {error {text after the IPv6 literal}} {error {not a ws:// or wss:// URI}} {error {the URI has spaces or control characters in it}} {error {the URI has spaces or control characters in it}} {ok {kind websocket url ws://b.example.test/ws}}}

test stream-r19-see-other-uri-moves-a-websocket {<close see-other-uri/> moves a WebSocket to the URI named; from wss never to ws} -body {
    set S [rig::new -url wss://example.test/xmpp-websocket]
    rig::open {transport websocket encrypted 1}
    mockstream::footer [rig::h] {tag close ns urn:ietf:params:xml:ns:xmpp-framing attrs {see-other-uri wss://ws2.example.test/x} body {} tail {} children {}}
    rig::drain
    set out [list [dialled]]
    set S [rig::new -url wss://example.test/xmpp-websocket]
    rig::open {transport websocket encrypted 1}
    rig::events
    mockstream::footer [rig::h] {tag close ns urn:ietf:params:xml:ns:xmpp-framing attrs {see-other-uri ws://ws2.example.test/x} body {} tail {} children {}}
    lappend out [string match *unencrypted* [dict get [first disconnected] reason]]
} -result {{websocket url wss://ws2.example.test/x tls required} 1}

test stream-r19-see-other-host-on-a-websocket {a WebSocket stream's see-other-host has no URI to dial and is not followed, its condition kept} -body {
    set S [rig::new -url wss://example.test/xmpp-websocket]
    rig::open {transport websocket encrypted 1}
    rig::events
    set h [rig::h]
    rig::el "<stream:error><see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'>ws2.example.test</see-other-host></stream:error>"
    set e [first disconnected]
    list [string match "*is not followed: a WebSocket stream is redirected with see-other-uri, not see-other-host" [dict get $e reason]] \
        [dict get $e condition] [rig::h]
} -result {1 see-other-host {}}

test stream-r19-a-redirect-keeps-the-resume-id {the session the server holds was never reached: the redirected dial still resumes} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    rig::connect
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    rig::events; rig::wire
    redirected other.example.test
    set ::rig::Server(resume_h) 0
    mockstream::onsend [rig::h] ::rig::Serve
    mockstream::opened [rig::h]
    mockstream::header [rig::h]
    rig::login
    list [rig::st resumable] [string match *<resume* [rig::wire]]
} -result {1 1}

# -- R21: the header ---------------------------------------------------------------------

test stream-r21-our-header {a client's header names the domain, version 1.0, the account as from, jabber:client} -body {
    set S [rig::new]
    rig::open
    lindex [mockstream::headers [rig::h]] 0
} -result {to example.test version 1.0 from me@example.test xmlns jabber:client}

test stream-r21-no-from-in-the-clear {over ws:// in the clear (-allow-plain) the header does not say who dials; over wss:// it does} -body {
    lmap {url encrypted} {ws://example.test/x 0 wss://example.test/x 1} {
        rig::new -allow-plain 1 -url $url
        rig::open [list transport websocket encrypted $encrypted]
        dict getdef [lindex [mockstream::headers [rig::h]] 0] from none
    }
} -result {none me@example.test}

test stream-r21-from-any-case {a header from the domain in any case is the domain; no from is accepted} -body {
    set S [header {from EXAMPLE.Test}]
    set out [::tacky::xmpp::session::Get $S phase]
    set S [header {}]
    rig::login
    lappend out [rig::st ready]
    set S [rig::new]
    rig::events
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h]
    mockstream::Deliver [rig::h] header {tag stream ns http://etherx.jabber.org/streams attrs {version 1.0 id x} body {} tail {} children {}}
    lappend out [::tacky::xmpp::session::Get $S phase]
} -result {features 1 features}

test stream-r21-another-domain-is-refused {a header from somebody else's domain ends the dial} -body {
    set S [header {from evil.test}]
    dict get [first disconnected] reason
} -result {negotiation failed: the server's stream header is from "evil.test", not "example.test"}

test stream-r21-version-one-or-later {no version, or one below 1.0, is a pre-RFC 3920 server; 1.0 and 2.0 are taken} -body {
    set out {}
    foreach v {{} 0.9 1.0 2.0} {
        set h [dict create from example.test]
        if {$v ne ""} { dict set h version $v } else { dict set h version "" }
        set S [rig::new]
        rig::events
        tacky::xmpp::session::connect $S
        mockstream::opened [rig::h]
        set a [dict create from example.test id s1 xmlns jabber:client]
        if {$v ne ""} { dict set a version $v }
        mockstream::Deliver [rig::h] header [dict create tag stream ns http://etherx.jabber.org/streams attrs $a body {} tail {} children {}]
        set e [first disconnected]
        lappend out [expr {$e eq "" ? "ok" : [dict get $e reason]}]
    }
    set out
} -result {{negotiation failed: the server's stream is version (none), and this client speaks 1.0} {negotiation failed: the server's stream is version 0.9, and this client speaks 1.0} ok ok}

test stream-r21-a-header-that-is-no-stream {a header in another element or namespace is refused} -body {
    set S [rig::new]
    rig::events
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h]
    mockstream::Deliver [rig::h] header {tag feed ns urn:x attrs {version 1.0} body {} tail {} children {}}
    dict get [first disconnected] reason
} -result {negotiation failed: the server's stream header is <feed/> in urn:x, not a stream}

test stream-r21-the-restart-opens-again {after <success/> the stream is opened again on the same handle, and the earlier features go with it} -body {
    set S [rig::new]
    rig::connect
    set hs [mockstream::headers [rig::h]]
    list [llength $hs] [expr {[lindex $hs 0] eq [lindex $hs 1]}]
} -result {2 1}

test stream-every-header-names-the-users-language {-lang puts xml:lang on the first header and on the restart's; none without it, and a value that is no language tag is refused (RFC 6120 §4.7.4, PA2 L1)} -body {
    set S [rig::new -lang pt-BR]
    rig::connect
    set out [lmap h [mockstream::headers [rig::h]] { dict getdef $h xml:lang - }]
    # The core's own preamble header is told too.
    lappend out [dict getdef [mockstream::config [rig::h]] lang -]
    set S [rig::new]
    rig::connect
    lappend out [lmap h [mockstream::headers [rig::h]] { dict exists $h xml:lang }] [dict exists [mockstream::config [rig::h]] lang]
    lappend out [catch {tacky::xmpp::session::configure $S -domain example.test -lang "en'><x"} msg] $msg
} -result {pt-BR pt-BR pt-BR {0 0} 0 1 {-lang must be a language tag such as en or pt-BR}}

test stream-r21-no-mechanisms {features with neither SASL nor SASL2 before authentication end the dial} -body {
    set S [rig::new]
    rig::events
    rig::open
    mockstream::features [rig::h] "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    dict get [first disconnected] reason
} -result {negotiation failed: no SASL mechanisms offered}

# -- R22: component and bare ---------------------------------------------------------------

test stream-r22-component {a component opens in jabber:component:accept with no from, dials without TLS, answers the stream id with SHA-1(id + secret) and is ready on <handshake/> as its domain} -body {
    set S [rig::new -mode component -domain comp.example.test -password s3cret -username {}]
    tacky::xmpp::session::connect $S
    set cfg [mockstream::config [rig::h]]
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc version {}}
    rig::drain
    set hs [lindex [mockstream::headers [rig::h]] 0]
    set hand [lindex [mockstream::sent [rig::h]] 0]
    set w [rig::wire]
    set want [binary encode hex [tacky::crypto::digest sha-1 abcs3cret]]
    rig::el "<handshake/>"
    set e [first ready]
    # The secret itself never goes on the wire, only its digest.
    list [dict get $cfg tls] $hs [dict get $hand tag] [expr {[dict get $hand body] eq $want}] \
        [string match "*s3cret*" $w] [string match "*$want*" $w] [dict get $e jid] [rig::st state]
} -result {none {to comp.example.test xmlns jabber:component:accept} handshake 1 0 1 comp.example.test connected}

test stream-r22-component-stanzas {a component's stanzas reach the host with no SM count, and features announced to it are ignored} -body {
    set S [rig::new -mode component -domain comp.example.test -password s]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<stream:features/>"
    rig::el "<handshake/>"
    rig::events
    rig::el "<message from='a@b' to='x@comp.example.test' id='c1'/>"
    set e [first stanza]
    list [dict get $e h] [dict get $e node attrs id]
} -result {0 c1}

test stream-r22-component-refused {an element other than <handshake/> during the handshake ends the dial} -body {
    set S [rig::new -mode component -domain comp.example.test -password s]
    rig::events
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<iq type='get' id='x'/>"
    dict get [first disconnected] reason
} -result {negotiation failed: unexpected <iq/> during component handshake}

test stream-r22-bare {a bare stream is ready with no JID, hands the features over as a stanza, never authenticates, and carries what the host sends} -body {
    set S [rig::new -mode bare -allow-plain 1 -username {} -password {}]
    tacky::xmpp::session::connect $S
    set cfg [mockstream::config [rig::h]]
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h]
    set hs [lindex [mockstream::headers [rig::h]] 0]
    rig::el "<stream:features><register xmlns='http://jabber.org/features/iq-register'/></stream:features>"
    set evs [rig::notable]
    set ready [lsearch -inline -index 1 $evs ready]
    set st [lsearch -inline -index 1 $evs stanza]
    tacky::xmpp::session::send $S [dict create tag iq ns jabber:client attrs {type get id reg1} body {} tail {} \
        children [list [dict create tag query ns jabber:iq:register attrs {} body {} tail {} children {}]]]
    set w [rig::wire]
    list [dict get $cfg tls] [dict exists $hs from] [dict get $ready jid] [dict get $st node tag] \
        [string match *<auth* $w] [string match *id='reg1'* $w]
} -result {prefer 0 {} features 0 1}

# -- the rest of a dial ------------------------------------------------------------------------

test stream-errors-end-with-their-condition {a stream error is a transport failure with its condition and text; <conflict/> too, retried under the backoff (RFC 6120 §4.9.3.3)} -body {
    set S [rig::new -autoreconnect 1]
    rig::connect
    rig::events
    rig::el "<stream:error><policy-violation xmlns='urn:ietf:params:xml:ns:xmpp-streams'/><text xmlns='urn:ietf:params:xml:ns:xmpp-streams'>slow down</text></stream:error>"
    set e [first conn_error]
    set out [list [dict get $e reason] [dict get $e condition]]
    set S [rig::new -autoreconnect 1]
    rig::connect
    rig::events
    rig::el "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    set e [first conn_error]
    lappend out [dict get $e reason] [dict get $e condition] [rig::st state]
} -result {{stream error: policy-violation: slow down} policy-violation {stream error: conflict} conflict waiting}

test stream-a-replaced-stream-backs-off-and-the-third-within-minutes-is-the-end {a stream the server ends with <conflict/> after the bind is redialled under the backoff with the same resource, never at once; the third such end within five minutes is an auth error saying why, not retried, and the host's next connect counts from nothing (PA2 M3)} -body {
    set S [rig::new -autoreconnect 1 -backoff {1000 2000 4000}]
    set post "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    rig::connect $post
    set out {}
    for {set i 0} {$i < 3} {incr i} {
        rig::events
        rig::advance 10000
        rig::el "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/><text xmlns='urn:ietf:params:xml:ns:xmpp-streams'>Replaced by new connection</text></stream:error>"
        set evs [rig::notable]
        set e [lsearch -inline -index 1 $evs conn_error]
        if {$e ne ""} {
            lappend out [dict get $e retry_in_ms] [rig::st state]
            rig::wire
            rig::advance [dict get $e retry_in_ms]
            set h [rig::h]
            mockstream::onsend $h ::rig::Serve
            mockstream::opened $h
            mockstream::header $h
            rig::drain
            rig::login $post
            lappend out [rig::st ready] [string match *<resource>desk</resource>* [rig::wire]]
        } else {
            set e [lsearch -inline -index 1 $evs auth_error]
            lappend out [dict get $e condition] \
                [string match "stream error: conflict*replaced by another session 3 times*" [dict get $e reason]] [rig::st state]
        }
    }
    rig::advance 60000
    lappend out [rig::st state]
    rig::connect $post
    rig::events
    rig::el "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    lappend out [rig::st state]
} -result {1000 waiting 1 1 2000 waiting 1 1 conflict 1 disconnected disconnected waiting}

# The dial after a conflict's conn_error E: its wait, the stream opened and
# the server's answers behind it, up to Ready (POST the post-auth features).
proc replaced_redial {e post} {
    rig::wire
    rig::advance [dict get $e retry_in_ms]
    set h [rig::h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h
    mockstream::header $h
    rig::drain
    rig::login $post
}

proc replaced_by_another {} {
    rig::el "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/><text xmlns='urn:ietf:params:xml:ns:xmpp-streams'>Replaced by new connection</text></stream:error>"
}

# The types of EVS, and the first of type T among them.
proc types_of {evs} { lmap e $evs { dict get $e type } }
proc first_of {evs t} { lsearch -inline -index 1 $evs $t }

test stream-a-replaced-stream-asks-for-another-resource-once-within-the-window {the first stream <conflict/> within five minutes asks the host for another resource before its conn_error, and the redial binds the one the host configured meanwhile; the second does not ask again, and the third ends with an auth error marked replaced (RV26 H1)} -body {
    set opts {-autoreconnect 1 -backoff {1000 2000 4000}}
    set S [rig::new {*}$opts]
    set post "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    rig::connect $post
    set out {}
    for {set i 0} {$i < 3} {incr i} {
        rig::events
        rig::advance 10000
        replaced_by_another
        set evs [rig::notable]
        set types [types_of $evs]
        lappend out [expr {"resource_replaced" in $types
                           && [lsearch $types resource_replaced] < [lsearch $types conn_error]}]
        set e [first_of $evs conn_error]
        if {$e ne ""} {
            if {"resource_replaced" in $types} {
                # The host's answer: another resource, for the redial.
                tacky::xmpp::session::configure $S -domain example.test -host 127.0.0.1 -port 1 \
                    -username me -password secret -resource {desk 2} {*}$opts
            }
            replaced_redial $e $post
            lappend out [rig::st ready] [string match "*<resource>desk 2</resource>*" [rig::wire]]
        } else {
            set e [first_of $evs auth_error]
            lappend out [dict get $e condition] [dict get $e replaced] [rig::st state]
        }
    }
    set out
} -result {1 1 1 0 1 1 0 conflict 1 disconnected}

test stream-a-replaced-stream-asks-again-once-the-window-has-passed {a conflict more than five minutes after the one that asked for another resource asks again (RV26 H1)} -body {
    set S [rig::new -autoreconnect 1 -backoff {1000} -ping-interval 0]
    set post "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    rig::connect $post
    set out {}
    foreach wait {10000 310000} {
        rig::events
        rig::advance $wait
        replaced_by_another
        set evs [rig::notable]
        lappend out [expr {"resource_replaced" in [types_of $evs]}]
        replaced_redial [first_of $evs conn_error] $post
    }
    set out
} -result {1 1}

test stream-a-replaced-stream-drops-its-resume-id {a stream the server ends with <conflict/> is dead on the server: the redial binds afresh with no <resume/> to be refused (RV26 L1)} -body {
    set S [rig::new -autoreconnect 1 -backoff {1000}]
    rig::connect
    set out [rig::st resumable]
    rig::events
    replaced_by_another
    set e [first_of [rig::notable] conn_error]
    lappend out [rig::st resumable]
    replaced_redial $e ""
    set w [rig::wire]
    lappend out [string match *<resume* $w] [string match *urn:ietf:params:xml:ns:xmpp-bind* $w] [rig::st ready]
} -result {1 0 0 1 1}

test stream-the-server-closes {the server's footer ends the connection: stream closed by the server, and is answered with ours (RFC 6120 4.4) before the socket goes} -body {
    set S [rig::new]
    rig::connect
    rig::events
    rig::wire
    mockstream::footer [rig::h]
    rig::drain
    list [dict get [first disconnected] reason] [rig::wire]
} -result {{stream closed by the server} </stream:stream>}

test stream-a-refused-certificate {a refused certificate is reported, then the failure it caused} -body {
    set S [rig::new]
    tacky::xmpp::session::connect $S
    rig::events
    mockstream::cert [rig::h] {host example.test reason self_signed sha256 AA:BB subject CN=x issuer CN=x not_before 1 not_after 2 detail d}
    mockstream::closed [rig::h] cert "invalid peer certificate: UnknownIssuer"
    set evs [rig::notable]
    list [lmap e $evs {dict get $e type}] [dict get [lindex $evs 0] reason] [dict get [lindex $evs 0] sha256] \
        [dict get [lindex $evs 1] reason]
} -result {{certificate_untrusted disconnected state} self_signed AA:BB {invalid peer certificate: UnknownIssuer}}

test stream-the-generation-guard {what a dial given up still says is dropped, and its handle buried once closed} -body {
    set S [rig::new -resume-timeout 600]
    tacky::xmpp::session::connect $S
    set old [rig::h]
    mockstream::closing $old manual
    rig::advance 600
    tacky::xmpp::session::network_changed $S
    rig::events
    mockstream::element $old "<message from='a@b' id='ghost'/>"
    mockstream::Deliver $old open {encrypted 1}
    set out [list [rig::notable] [mockstream::exists $old]]
    mockstream::Deliver $old closed {reason eof text bye}
    lappend out [rig::notable] [mockstream::exists $old] [rig::st state]
} -result {{} 1 {} 0 connecting}

test stream-a-second-open-is-nothing {a second `open` event for the same dial does not open the stream again} -body {
    set S [rig::new]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h]
    mockstream::opened [rig::h]
    list [llength [mockstream::headers [rig::h]]] [rig::st state]
} -result {1 connecting}

test stream-opened-in-the-clear-by-the-core {a link that says the core opened the stream itself is not opened again; its header and features follow, and the sign-in starts on them} -body {
    set S [rig::new -allow-plain 1]
    tacky::xmpp::session::connect $S
    set h [rig::h]
    rig::events
    mockstream::opened $h {encrypted 0 opened 1}
    mockstream::header $h
    set n [llength [mockstream::headers $h]]
    mockstream::features $h "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>SCRAM-SHA-256</mechanism></mechanisms>"
    list $n [dict get [mockstream::config $h] tls] [expr {"authenticating" in [rig::states]}]
} -result {0 prefer 1}

test stream-the-link-before-and-after {before the stream core speaks, the link is the endpoint dialled (direct TLS named, an SRV lookup naming none); once open, the core's word; the negotiation's own facts beside it} -body {
    set S [rig::new -host xmpp.example.test -port 5223 -tls direct]
    tacky::xmpp::session::connect $S
    set l [rig::st link]
    set out [list [dict get $l host] [dict get $l port] [dict get $l direct_tls] [dict get $l endpoint_source] [dict get $l transport]]
    set S2 [tacky::xmpp::session::open -command list]
    tacky::xmpp::session::configure $S2 -domain example.test
    tacky::xmpp::session::connect $S2
    set l [dict get [tacky::xmpp::session::status $S2] link]
    lappend out [dict get $l host] [dict get $l port] [dict get $l endpoint_source]
    tacky::xmpp::session::destroy $S2
    set S [rig::new]
    rig::connect
    set l [rig::st link]
    lappend out [dict get $l transport] [dict get $l tls_version] [dict get $l sasl_mechanism] [dict get $l resumed]
} -result {xmpp.example.test 5223 1 manual {} {} 0 {} tcp TLSv1.3 PLAIN 0}

test stream-a-websocket-url-names-its-host-and-port {wss and ws URLs, an IPv6 literal, a URL without a scheme} -body {
    namespace eval ::tacky::xmpp::session::session {
        list [UrlHostPort wss://chat.example.test/xmpp-websocket] [UrlHostPort ws://127.0.0.1:5280/ws] \
            [UrlHostPort {wss://[::1]:5443/ws}] [UrlHostPort chat.example.test:5280/ws] [UrlHostPort chat.example.test]
    }
} -result {{chat.example.test 443 1} {127.0.0.1 5280 0} {::1 5443 1} {chat.example.test 5280 0} {chat.example.test 80 0}}

test stream-connect-dicts {what tacky::core::stream connect is told for each endpoint and policy} -body {
    set out {}
    foreach opts {{} {-host h -port 5269} {-host h -tls direct} {-url wss://w/x} {-host h -allow-plain 1}} {
        set S [rig::new {*}$opts]
        if {$opts eq ""} { tacky::xmpp::session::configure $S -domain example.test }
        tacky::xmpp::session::connect $S
        lappend out [dialled]
    }
    set out
} -result {{srv tls required} {tcp host h port 5269 direct_tls 0 tls required} {tcp host h port 1 direct_tls 1 tls required} {websocket url wss://w/x tls required} {tcp host h port 1 direct_tls 0 tls prefer}}

test stream-configure-checks {configure refuses what the Rust session's settings refused, in their words} -body {
    set S [rig::new]
    set out {}
    foreach a {{-domain d -port 70000} {-domain d -backoff {1 x}} {-port 1} {-domain d -mode x} {-domain d -tls x}
               {-domain d -bogus 1} {-domain d -ack-timeout -1} {-domain d -tls-overrides {{sha256 zz}}}
               {-domain d -tls-overrides {{host h sha256 zz}}}} {
        catch {tacky::xmpp::session::configure $S {*}$a} e
        lappend out $e [lindex $::errorCode 3]
    }
    set out
} -result {{-port out of range} ARG {-backoff takes non-negative milliseconds} ARG {-domain is required} ARG {-mode must be client, bare or component} ARG {-tls must be starttls or direct} ARG {unknown option -bogus} ARG {-ack-timeout must be >= 0} ARG {-tls-overrides: an entry names no host} ARG {-tls-overrides: "zz" is not a SHA-256 fingerprint} ARG}

test stream-component-requires-a-port {configure with -mode component and no -port, or -port "", is an error: a component is never the client's c2s fallback to 5222; a port given, or a WebSocket URL instead, is fine} -body {
    set S [tacky::xmpp::session::open -command list]
    set out {}
    foreach a {{-domain comp.example.test -mode component}
               {-domain comp.example.test -mode component -port ""}
               {-domain comp.example.test -mode component -port 5347}
               {-domain comp.example.test -mode component -url wss://comp.example.test/x}} {
        set code [catch {tacky::xmpp::session::configure $S {*}$a} e]
        lappend out [expr {$code ? $e : "ok"}]
    }
    set out
} -result {{-port is required in component mode} {-port is required in component mode} ok ok}

test stream-seam-errors {an unknown handle is BAD_HANDLE; connect before configure is ERROR; a tagless node and a bad h are ARG} -body {
    set S [tacky::xmpp::session::open -command list]
    set out {}
    catch {tacky::xmpp::session::status tackysession999}; lappend out [lindex $::errorCode 3]
    catch {tacky::xmpp::session::connect $S}; lappend out [lindex $::errorCode 3]
    catch {tacky::xmpp::session::send $S {ns x}} e; lappend out $e
    catch {tacky::xmpp::session::handled $S -1}; lappend out [lindex $::errorCode 3]
    catch {tacky::xmpp::session::handled $S 4294967296} e; lappend out [string match {*h (a count)*} $e]
    catch {tacky::xmpp::session::active $S maybe}; lappend out [lindex $::errorCode 3]
    catch {tacky::xmpp::session::open -core x}; lappend out [lindex $::errorCode 3]
    tacky::xmpp::session::destroy $S
    set out
} -result {BAD_HANDLE ERROR {node has no tag} ARG 1 ARG ARG}

test stream-destroy-cancels-the-wait-for-a-dropped-stream {a stream given up politely is waited for, and destroy right after leaves no timer naming the session: the handle and the wait for it go together} -body {
    set S [rig::new]
    rig::connect
    tacky::xmpp::session::close $S
    set waiting [llength [lsearch -all -glob [lmap a [tacky::clock after info] {tacky::clock after info $a}] *Bury*$S*]]
    tacky::xmpp::session::destroy $S
    set left [lsearch -all -inline -glob [lmap a [tacky::clock after info] {lindex [tacky::clock after info $a] 0}] "*$S *"]
    list [expr {$waiting > 0}] $left
} -result {1 {}}

test stream-a-handle-buried-on-closed-takes-its-timer {a dying handle buried by its `closed` event, before its timer, leaves no timer behind for destroy to miss (audit c3fbc76e, session N3)} -body {
    set S [rig::new]
    rig::connect
    tacky::xmpp::session::close $S
    set h [lindex [tacky::xmpp::session::Get $S dying] 0]
    # What OnStream does on the handle's `closed`.
    tacky::xmpp::session::stream::Bury $S $h
    set left [llength [lsearch -all -glob [lmap a [tacky::clock after info] {tacky::clock after info $a}] *Bury*$S*]]
    tacky::xmpp::session::destroy $S
    list [expr {$h ne ""}] $left
} -result {1 0}

test stream-destroy-lets-a-polite-close-finish {destroy right behind a polite close lets it finish: the stanza sent last and the footer reach the server, not cut behind the queue (2026-10-21: the rig's ejabberd kept such sessions 300 s for a resumption)} -body {
    set S [rig::new]
    rig::connect
    rig::wire
    mockstream::finishes
    tacky::xmpp::session::send $S [tacky::core::xml::parse {<presence xmlns='jabber:client' type='unavailable'/>}]
    tacky::xmpp::session::close $S
    # No turn of the loop between the close and the destroy: the writes are
    # still queued, as a host's quit leaves them.
    tacky::xmpp::session::destroy $S
    set w [mockstream::orphans]
    list [string match {*<presence*unavailable*} $w] [string match {*</stream:stream>} $w] \
        [llength [mockstream::finishes]]
} -result {1 1 1}

test stream-destroy-bounds-the-wait {a server that reads nothing more holds destroy CLOSE_WAIT_MS at most: finish is given what is left of it, and the stream is cut after} -body {
    set S [rig::new]
    rig::connect
    mockstream::finishes
    tacky::xmpp::session::close $S
    set h [lindex [tacky::xmpp::session::Get $S dying] 0]
    mockstream::stalled $h 1
    tacky::xmpp::session::destroy $S
    set f [mockstream::finishes]
    list [llength $f] [expr {[lindex $f 0] <= $::tacky::xmpp::session::CLOSE_WAIT_MS}] \
        [mockstream::exists $h] [string match {*</stream:stream>*} [mockstream::orphans]]
} -result {1 1 0 0}

test stream-destroy-cuts-a-live-stream-at-once {a stream nobody closed is cut, not closed politely: no footer goes out, and the handle is gone} -body {
    set S [rig::new]
    rig::connect
    rig::wire
    set h [rig::h]
    tacky::xmpp::session::destroy $S
    list [string match {*</stream:stream>*} [mockstream::orphans]] [mockstream::exists $h]
} -result {0 0}

test stream-finishing-shares-one-deadline {inside `finishing` every destroy shares one deadline: the sessions closed together wait CLOSE_WAIT_MS in all, not once each, and the deadline goes with the script} -body {
    rig::new
    set ss {}
    foreach i {1 2 3} {
        set S [tacky::xmpp::session::open -command list]
        tacky::xmpp::session::configure $S -domain example.test -host 127.0.0.1 -port 1 \
            -username me -password secret -resource r$i
        tacky::xmpp::session::connect $S
        set h [tacky::xmpp::session::Get $S stream]
        mockstream::opened $h
        mockstream::header $h
        lappend ss $S
    }
    foreach S $ss {
        set h [tacky::xmpp::session::Get $S stream]
        tacky::xmpp::session::close $S
        mockstream::stalled $h 1
    }
    mockstream::finishes
    set got {}
    set ::tacky::xmpp::session::CLOSE_WAIT_MS 300
    try {
        tacky::xmpp::session::finishing {
            foreach S $ss {
                tacky::xmpp::session::destroy $S
                lappend got {*}[mockstream::finishes]
            }
        }
    } finally {
        set ::tacky::xmpp::session::CLOSE_WAIT_MS 1000
    }
    list $got $::tacky::xmpp::session::FinishBy
} -result {{300 0 0} {}}

test stream-r10-the-bound-jid-any-case {the bound JID is compared with user@domain in lower case: one in other case is the account, another account is an auth error never retried} -body {
    set S [rig::new -autoreconnect 1]
    set ::rig::Server(jid) ME@Example.TEST/desk
    rig::connect
    set out [list [rig::st ready]]
    set S [rig::new -autoreconnect 1]
    set ::rig::Server(jid) you@example.test/desk
    rig::connect
    set e [first auth_error]
    lappend out [dict get $e reason] [rig::st state]
} -result {1 {Server bound an unexpected JID} disconnected}

test stream-the-core-trace-and-log {the core's preamble shows in the console; the server's header it read in the clear is shown once, from HEADER; the core's warn is jlog's warning} -body {
    set out {}
    foreach opened {0 1} {
        set S [rig::new -allow-plain 1]
        tacky::xmpp::session::console $S 1
        tacky::xmpp::session::connect $S
        set h [rig::h]
        mockstream::Deliver $h trace {dir out text {<?xml version='1.0'?><stream:stream to='example.test'>}}
        mockstream::Deliver $h trace {dir in text {<?xml version='1.0'?><stream:stream from='example.test' id='p'>}}
        mockstream::Deliver $h log {level warn text slow}
        mockstream::opened $h [list encrypted [expr {!$opened}] opened $opened]
        mockstream::header $h
        set ins 0
        set lvl ""
        foreach e [rig::events] {
            if {[dict get $e type] eq "console" && [dict get $e dir] eq "in"} { incr ins }
            if {[dict get $e type] eq "log" && [dict get $e text] eq "slow"} { set lvl [dict get $e level] }
        }
        lappend out $ins $lvl
    }
    set out
} -result {2 warning 1 warning}

test stream-review-c1-send-refuses-at-the-call {a node the stream would refuse is refused by send itself, on a ready stream and while queued, and nothing is kept} -body {
    set bad [dict create tag {not a name} ns jabber:client attrs {} body {} tail {} children {}]
    set S [rig::new]
    set out [list [catch {tacky::xmpp::session::send $S $bad}] [lindex $::errorCode 3] [rig::st pending]]
    rig::connect
    rig::wire
    lappend out [catch {tacky::xmpp::session::send $S $bad}] [lindex $::errorCode 3] [rig::st unacked] [rig::wire]
} -result {1 ARG 0 1 ARG 0 {}}
