# session_auth_rig.tcl - what test_session_sasl, test_session_fast and
# test_session_bind share: the Tcl session of tacky/xmpp/session/ with its real
# sign-in (sasl.tcl, scram.tcl, fast.tcl, bind.tcl), over mock_stream.tcl,
# against either a scripted server (the suite writes each element, as the
# Rust session's transcript tests did) or tests/client/fakepeer.tcl linked over
# loopback (fakepeer_link), which checks SCRAM, -PLUS and the HT proofs for
# real against the binding bytes the suite gives both ends.
#
#   arig::new ?-option value ...?  a fresh session (example.test, me/secret,
#                                  resource desk, STARTTLS 127.0.0.1:1)
#   arig::open ?LINK? ?BINDINGS?   connect, the core's `open` with LINK over
#                                  an encrypted TLS 1.3 link, BINDINGS
#                                  ({exporter BYTES end-point BYTES ...}) for
#                                  `tacky::core::stream binding`, the server's header
#   arig::feats XML                <stream:features>XML</stream:features>
#   arig::el XML                   one element from the server
#   arig::out                      the elements the session wrote since the
#                                  last call (nodes), events delivered first
#   arig::events / arig::notable / arig::types   as session_rig.tcl's
#   arig::peer ?opts?              a fakepeer for the session's account
#   arig::linked PEER ?LINK? ?BINDINGS?  connect and link to PEER
#   arig::until SCRIPT ?MS?        run the loop until SCRIPT is true
#   arig::wait TYPE ?MS?           the next delivered event of TYPE, or ""
#   arig::child NODE TAG ?NS?      a child, "" when none
#   arig::initial NODE             an <auth/>'s or <authenticate/>'s first
#                                  message, decoded
#   arig::st KEY                   a key of `status`
#   arig::relay                    the stream core's relay binary, "" when none
#                                  is built ($STREAM_RELAY, else target/'s)
#   arig::relayed PEER MODE ?RELAYARGS? ?OPTIONS?
#                                  the real tacky::core::stream (the mock put
#                                  aside), a new session dialling a relay in
#                                  MODE (direct|starttls) in front of PEER
#                                  (which gets the relay's line), connected;
#                                  RELAYARGS go to the relay (--tls12 ...),
#                                  OPTIONS to configure (@CA@ stands for the
#                                  relay's certificate)
#   arig::redial PEER ?LINK? ?BINDINGS?  move the clock until the session's
#                                  own redial makes a new stream, and link
#                                  that one to PEER
package require tacky::xmpp::client
package require tacky::mockstream
package require tacky::fakepeer
package require tacky::crypto

namespace eval arig {
    variable S ""
    variable Events {}
    variable Seen {}
    variable Peer ""
    variable NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
    variable NS_SASL2 urn:xmpp:sasl:2
    variable NS_BIND urn:ietf:params:xml:ns:xmpp-bind
    variable NS_BIND2 urn:xmpp:bind:0
    variable NS_SM urn:xmpp:sm:3
    variable NS_FAST urn:xmpp:fast:0
    variable NS_CARBONS urn:xmpp:carbons:2
    variable NS_CSI urn:xmpp:csi:0
    variable EX [binary format cu* [lrepeat 32 5]]
    variable EP [binary format cu* [lrepeat 32 9]]
}

proc arig::new {args} {
    variable S
    variable Events
    variable Seen
    variable Peer
    if {$S ne "" && [::tacky::xmpp::session::Exists $S]} { catch {tacky::xmpp::session::destroy $S} }
    if {$Peer ne ""} { catch {$Peer destroy}; set Peer "" }
    foreach h [mockstream::handles] { fakepeer_unlink $h }
    mockstream::install
    mockstream::clock virtual
    mockstream::orphans
    set Events {}
    set Seen {}
    set S [tacky::xmpp::session::open -command ::arig::OnEvent]
    tacky::xmpp::session::configure $S -domain example.test -host 127.0.0.1 -port 1 \
        -username me -password secret -resource desk {*}$args
    return $S
}

proc arig::OnEvent {h ev} {
    variable Events
    lappend Events $ev
}

proc arig::drain {} {
    for {set i 0} {$i < 5} {incr i} { update }
}

proc arig::events {} {
    variable Events
    drain
    set e $Events
    set Events {}
    return $e
}

# The events but the chatter, and the sign-in pin (sasl.tcl's `sasl_pin`,
# which the pin's own cases read from `events`).
proc arig::notable {} {
    set out {}
    foreach e [events] {
        if {[dict get $e type] ni {log console state sasl_pin}} { lappend out $e }
    }
    return $out
}

proc arig::types {} { return [lmap e [notable] { dict get $e type }] }

proc arig::h {} {
    variable S
    return [::tacky::xmpp::session::Get $S stream]
}

# Every element written since the last call, on any handle.
proc arig::out {} {
    drain
    set out {}
    foreach h [mockstream::handles] { lappend out {*}[mockstream::take $h] }
    return $out
}

proc arig::link {{link {}}} {
    return [dict merge [dict create encrypted 1 tls_version TLSv1.3 exception 0 pinned 0] $link]
}

proc arig::open {{link {}} {bindings {}}} {
    variable S
    tacky::xmpp::session::connect $S
    set h [h]
    dict for {type bytes} $bindings { mockstream::binding $h $type $bytes }
    mockstream::opened $h [link $link]
    mockstream::header $h
    drain
    mockstream::take $h
}

proc arig::feats {xml} { mockstream::features [h] $xml; drain }
proc arig::el {xml} { mockstream::element [h] $xml; drain }
proc arig::st {key} { variable S; return [dict get [tacky::xmpp::session::status $S] $key] }

proc arig::peer {args} {
    variable Peer
    set Peer [fakepeer create ::arig::thepeer -username me -password secret -domain example.test {*}$args]
    return $Peer
}

proc arig::linked {peer {link {}} {bindings {}}} {
    variable S
    tacky::xmpp::session::connect $S
    set h [h]
    dict for {type bytes} $bindings { mockstream::binding $h $type $bytes }
    fakepeer_link $h $peer [link $link]
}

proc arig::until {script {ms 5000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        after 5 [list set ::arig::tick 1]
        vwait ::arig::tick
    }
    return 1
}

# The next delivered event of TYPE (a glob), kept apart from `events`.
proc arig::wait {type {ms 5000}} {
    variable Events
    set end [expr {[clock milliseconds] + $ms}]
    while 1 {
        drain
        set i 0
        foreach e $Events {
            if {[string match $type [dict get $e type]]} {
                set Events [lreplace $Events 0 $i]
                return $e
            }
            incr i
        }
        if {[clock milliseconds] > $end} { return "" }
        after 5 [list set ::arig::tick 1]
        vwait ::arig::tick
    }
}

proc arig::child {node tag {ns ""}} {
    if {$node eq ""} { return "" }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { return $c }
    }
    return ""
}

proc arig::attr {node name} {
    if {$node eq "" || ![dict exists $node attrs $name]} { return "" }
    return [dict get $node attrs $name]
}

proc arig::body {node} {
    if {$node eq ""} { return "" }
    return [dict get $node body]
}

proc arig::initial {node} {
    variable NS_SASL2
    if {[dict get $node tag] eq "authenticate"} {
        return [binary decode base64 [body [child $node initial-response $NS_SASL2]]]
    }
    return [binary decode base64 [dict get $node body]]
}

# The tag (and the mechanism attribute, if any) of each node.
proc arig::shape {nodes} {
    return [lmap n $nodes {
        set m [attr $n mechanism]
        expr {$m eq "" ? [dict get $n tag] : "[dict get $n tag]:$m"}
    }]
}

# The events of a type among EVENTS.
proc arig::of {events type} {
    return [lsearch -all -inline -index 1 $events $type]
}

# The SASL2 offer ejabberd makes: PLAIN in both lists, Bind 2 with carbons
# and SM inline, inline resume, and FAST when asked (sasl2_stream.rs's).
proc arig::sasl2 {{fast 1} {extraBind ""} {mechs PLAIN}} {
    variable NS_SASL
    variable NS_SASL2
    variable NS_BIND2
    variable NS_SM
    variable NS_FAST
    variable NS_CARBONS
    set m ""
    foreach x $mechs { append m "<mechanism>$x</mechanism>" }
    set f ""
    if {$fast} {
        set f "<fast xmlns='$NS_FAST'><mechanism>HT-SHA-256-NONE</mechanism><mechanism>HT-SHA-256-EXPR</mechanism></fast>"
    }
    return "<mechanisms xmlns='$NS_SASL'>$m</mechanisms><authentication xmlns='$NS_SASL2'>$m<inline>\
        <bind xmlns='$NS_BIND2'><inline><feature var='$NS_CARBONS'/><feature var='$NS_SM'/>$extraBind</inline></bind>\
        <sm xmlns='$NS_SM'/>$f</inline></authentication>"
}

proc arig::bound_success {} {
    variable NS_SASL2
    variable NS_BIND2
    variable NS_SM
    variable NS_FAST
    return "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>\
        <bound xmlns='$NS_BIND2'><enabled xmlns='$NS_SM' id='resume-1' resume='true'/></bound>\
        <token xmlns='$NS_FAST' token='tok-1' expiry='2036-01-01T00:00:00Z'/></success>"
}

# HMAC-SHA-256(token, ROLE || cb), as the HT mechanisms compute it.
proc arig::ht {token role {cb ""}} {
    return [tacky::crypto::hmac sha-256 [encoding convertto utf-8 $token] $role$cb]
}

# A token login's <success/>, carrying the right responder proof.
proc arig::token_success {token {extra ""} {cb ""}} {
    variable NS_SASL2
    variable NS_BIND2
    return "<success xmlns='$NS_SASL2'><additional-data>[binary encode base64 [ht $token Responder $cb]]</additional-data>\
        <authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$NS_BIND2'/>$extra</success>"
}

# Cut the link and the session's stream, as a lost connection.
proc arig::cut {} {
    foreach h [mockstream::handles] {
        fakepeer_unlink $h
        catch {mockstream::closed $h eof "the link went away"}
    }
    drain
}

proc arig::redial {peer {link {}} {bindings {}}} {
    set old [mockstream::last]
    for {set i 0} {$i < 200 && [mockstream::last] eq $old} {incr i} {
        mockstream::advance 250
        drain
    }
    set h [mockstream::last]
    if {$h eq $old} { return 0 }
    dict for {type bytes} $bindings { mockstream::binding $h $type $bytes }
    fakepeer_link $h $peer [link $link]
    return 1
}

proc arig::relay {} {
    if {[info exists ::env(STREAM_RELAY)] && [file executable $::env(STREAM_RELAY)]} {
        return $::env(STREAM_RELAY)
    }
    set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    foreach p [list [file join $root target release examples stream-relay] \
                    [file join $root target debug examples stream-relay]] {
        if {[file executable $p]} { return $p }
    }
    return ""
}
set ::arig::RelayBin [arig::relay]

# Whether the real stream and the relay are both here. Under REQUIRE=1 (the
# gate, make test-tacky) their absence fails the suite rather than skipping
# the relay's cases.
set ::arig::HaveRelay [expr {$::arig::RelayBin ne ""
    && ![catch {package require tacky::core}] && [info commands ::tacky::core::stream] ne ""}]
if {!$::arig::HaveRelay && [info exists ::env(REQUIRE)] && $::env(REQUIRE) eq "1"} {
    error "REQUIRE=1: the stream core's relay (STREAM_RELAY) or the real tacky::core::stream is missing"
}
::tcltest::testConstraint relay $::arig::HaveRelay

proc arig::relayed {peer mode {relayArgs {}} {options {}} {pemVar ""}} {
    variable S
    variable Relays
    variable Events
    variable RelayBin
    mockstream::uninstall
    if {$S ne "" && [::tacky::xmpp::session::Exists $S]} { catch {tacky::xmpp::session::destroy $S} }
    set pem [file join [::tcltest::temporaryDirectory] relay-[pid]-[clock microseconds].pem]
    set chan [::open |[list $RelayBin --mode $mode --peer 127.0.0.1:[$peer port] --cert $pem \
        --name example.test --domain example.test {*}$relayArgs] r+]
    fconfigure $chan -blocking 0
    set end [expr {[clock milliseconds] + 10000}]
    while {[gets $chan line] < 0} {
        if {[eof $chan] || [clock milliseconds] > $end} { error "the relay printed no port within 10 s" }
        after 5
    }
    regexp {^port (\d+)$} $line -> port
    lappend Relays $chan
    set f [::open $pem]
    set ca [read $f]
    close $f
    file delete $pem
    set Events {}
    set S [tacky::xmpp::session::open -command ::arig::OnEvent]
    tacky::xmpp::session::configure $S -domain example.test -host 127.0.0.1 -port $port \
        -tls [expr {$mode eq "direct" ? "direct" : "starttls"}] -tls-ca-pem $ca \
        -username me -password secret -resource desk \
        {*}[string map [list @CA@ $ca @SHA256@ [arig::pem_sha256 $ca]] $options]
    tacky::xmpp::session::connect $S
    return $S
}

# The SHA-256 of the first certificate of a PEM text, AB:CD:..., as the
# verifier's report spells it: what an override names the relay's leaf by.
proc arig::pem_sha256 {pem} {
    package require sha256
    if {![regexp -- {-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----} $pem -> b64]} {
        error "no certificate in the relay's PEM"
    }
    set hex [string toupper [::sha2::sha256 -hex [binary decode base64 [string map {"\n" "" "\r" ""} $b64]]]]
    return [join [regexp -all -inline {..} $hex] :]
}

# Stop the relays and put the mock back.
proc arig::unrelay {} {
    variable Relays
    variable S
    if {$S ne "" && [::tacky::xmpp::session::Exists $S]} { catch {tacky::xmpp::session::destroy $S} }
    set S ""
    if {[info exists Relays]} {
        foreach chan $Relays { catch {close $chan} }
    }
    set Relays {}
    mockstream::install
}
