# XEP-0352 in the Tcl session (tacky/xmpp/session/csi.tcl): the word said on
# Ready when it differs from what the server holds and on every resume, at
# once on a ready stream afterwards, never to a server that did not offer
# it, and held R_DELAY while the features are the Bind 2 inline list, to
# go only if the server's own features then offer it (R16). The Tcl ports
# of the Rust session's (until 2026-10-07)
# the_active_word_given_during_the_dial_waits_for_ready_and_later_ones_go_at_once
# (session.rs) and of the provisional-features cases of sasl2.rs and
# runner.rs (the Bind 2 side of them is bind.tcl's and test_session_bind's;
# here the session is put in the state a SASL2 success leaves it in).
package require tcltest
namespace import ::tcltest::*
package require tacky::sessionrig

set CSI "<csi xmlns='urn:xmpp:csi:0'/>"
set POST "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>$CSI"

# What a SASL2 success with Bind 2 leaves behind, then Ready: the inline
# features standing in for the server's own.
proc sasl2_ready {S features inline {resumed 0}} {
    rig::open
    rig::events; rig::wire
    ::tacky::xmpp::session::Set $S jid me@example.test/desk
    ::tacky::xmpp::session::Set $S features $features
    ::tacky::xmpp::session::Set $S provisional 1
    ::tacky::xmpp::session::Set $S inline $inline
    ::tacky::xmpp::session::session::Ready $S $resumed
    rig::drain
}

test csi-r16-the-word-waits-for-ready {a word given during the dial is recorded and said by the next Ready; later ones go at once; status says the server offers it} -body {
    set S [rig::new]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h]
    rig::wire
    tacky::xmpp::session::active $S 0
    set out [list [rig::wire]]
    mockstream::closed [rig::h]
    rig::connect $::POST
    set w [rig::wire]
    lappend out [regexp {<enable [^>]*/>.*<inactive xmlns='urn:xmpp:csi:0'/>$} $w] [string match "*<inactive xmlns='urn:xmpp:csi:0'/>" $w] [rig::st csi]
    tacky::xmpp::session::active $S 1
    lappend out [rig::wire]
} -result {{} 1 1 1 {<active xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-a-fresh-active-stream-says-nothing {a fresh stream starts active on the server: an active host says nothing at Ready} -body {
    set S [rig::new]
    rig::connect $::POST
    string match *csi:0* [rig::wire]
} -result 0

test csi-r16-never-to-a-server-without-it {a server that did not offer CSI is never told, whatever the host says} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    rig::connect
    set w [rig::wire]
    tacky::xmpp::session::active $S 1
    tacky::xmpp::session::active $S 0
    list [string match *csi:0* $w] [rig::wire] [rig::st csi]
} -result {0 {} 0}

test csi-r16-said-again-on-every-resume {a resumed stream is told the word again, active included} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    rig::connect $::POST
    rig::wire
    rig::events
    mockstream::closed [rig::h]
    rig::advance 100
    rig::open
    rig::login $::POST
    set w [rig::wire]
    set e [lsearch -inline -index 1 [rig::notable] ready]
    list [dict get $e resumed] [string match "*<resume *<active xmlns='urn:xmpp:csi:0'/>" $w]
} -result {1 1}

test csi-r16-held-while-provisional-then-said {Ready on the Bind 2 list holds the word 100 ms; with no features of the server's meanwhile it goes when the delay is up} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    sasl2_ready $S {urn:xmpp:sm:3 urn:xmpp:csi:0} {}
    set out [list [rig::wire] [::tacky::xmpp::session::Get $S state]]
    rig::advance 99
    lappend out [rig::wire]
    rig::advance 1
    lappend out [rig::wire]
} -result {{} connected {} {<inactive xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-dropped-when-the-real-features-lack-it {the server's own features arrive without CSI (Prosody's mod_sasl2_bind2 without mod_csi): the held word goes nowhere, and status stops saying CSI} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    sasl2_ready $S {urn:xmpp:sm:3 urn:xmpp:csi:0} {}
    set out [rig::st csi]
    rig::advance 50
    rig::el "<stream:features><sm xmlns='urn:xmpp:sm:3'/></stream:features>"
    rig::advance 100
    lappend out [rig::wire] [rig::st csi] [::tacky::xmpp::session::Get $S provisional]
    tacky::xmpp::session::active $S 1
    lappend out [rig::wire]
} -result {1 {} 0 0 {}}

test csi-r16-said-when-the-real-features-have-it {the server's own features arrive with CSI: the held word goes at the end of the delay; later words at once} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    sasl2_ready $S {urn:xmpp:sm:3} {}
    rig::advance 30
    rig::el "<stream:features>$::CSI</stream:features>"
    set out [list [rig::wire] [rig::st csi]]
    rig::advance 70
    lappend out [rig::wire]
    tacky::xmpp::session::active $S 1
    lappend out [rig::wire]
} -result {{} 1 {<inactive xmlns='urn:xmpp:csi:0'/>} {<active xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-a-word-during-the-hold {a word given while one is held goes as the word current when the delay is up, not twice} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    sasl2_ready $S {urn:xmpp:csi:0} {}
    tacky::xmpp::session::active $S 1
    tacky::xmpp::session::active $S 0
    set out [list [rig::wire]]
    rig::advance 100
    lappend out [rig::wire]
} -result {{} {<inactive xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-inactive-said-inside-the-bind {when Bind 2 said <inactive/> inside the bind, an inactive host has nothing to say at Ready, and an active one says <active/>} -body {
    set S [rig::new]
    tacky::xmpp::session::active $S 0
    sasl2_ready $S {urn:xmpp:csi:0} {urn:xmpp:csi:0}
    rig::advance 100
    set out [list [rig::wire]]
    set S [rig::new]
    sasl2_ready $S {urn:xmpp:csi:0} {urn:xmpp:csi:0}
    rig::advance 100
    lappend out [rig::wire]
} -result {{} {<active xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-a-provisional-resume-is-held-too {a SASL2 resume on the inline list holds its word as a bind does} -body {
    set S [rig::new]
    sasl2_ready $S {urn:xmpp:csi:0} {} 1
    set out [list [rig::wire]]
    rig::advance 100
    lappend out [rig::wire]
} -result {{} {<active xmlns='urn:xmpp:csi:0'/>}}

test csi-r16-inline {the Bind 2 request carries <inactive/> only while the host is away} -body {
    set S [rig::new]
    set out [list [::tacky::xmpp::session::csi::Inline $S]]
    tacky::xmpp::session::active $S 0
    lappend out [dict get [::tacky::xmpp::session::csi::Inline $S] tag] [::tacky::xmpp::session::csi::Word $S]
} -result {{} inactive inactive}

test csi-r16-features-after-ready-are-read {features the server sends after a ready RFC 6120 stream are what status reads} -body {
    set S [rig::new]
    rig::connect
    set out [rig::st csi]
    rig::el "<stream:features>$::CSI</stream:features>"
    lappend out [rig::st csi]
} -result {0 1}
