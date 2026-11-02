# tacky/xmpp/session/iap.tcl: XEP-0509 Initial Authentication Pipelining,
# spoken since 1.2.0 under -iap 1. A first stream's features with a
# <config-version/> are kept; the next dial writes its SASL2 <authenticate/>
# with the stream open, the version in it, before the server's header and
# features; a <config-version-mismatch/> authenticates again from the
# features just read, on the same stream. Against a scripted server over
# mock_stream.tcl (session_auth_rig.tcl): no rig server advertises a config
# version (Prosody 13, ejabberd 26.09).
package require tcltest
namespace import ::tcltest::*
source [file join [file dirname [file normalize [info script]]] session_auth_rig.tcl]

namespace eval ::arig {
    namespace export out feats el child attr body initial shape of notable types events st sasl2 bound_success token_success
}
namespace import ::arig::*

set NS_SASL2 urn:xmpp:sasl:2
set NS_IAP urn:xmpp:iap:0
set NS_FAST urn:xmpp:fast:0

proc cv {value {scheme opaque}} {
    set s [expr {$scheme eq "" ? "" : " scheme='$scheme'"}]
    return "<config-version xmlns='$::NS_IAP'$s value='$value'/>"
}

proc mismatch {} {
    return "<failure xmlns='$::NS_SASL2'><aborted xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>\
        <config-version-mismatch xmlns='$::NS_IAP'/><text>Configuration version mismatch</text></failure>"
}

# A first stream signed in with features carrying VERSION (none for ""),
# then lost; the session ready to dial again.
proc first {version args} {
    arig::new {*}$args
    arig::open
    feats "[sasl2 1][expr {$version eq "" ? "" : [cv $version]}]"
    out
    el [bound_success]
    events
    mockstream::closed [arig::h] eof "the link went away"
    events
}

# The next dial up to the connection's open, before the server's header:
# what the session wrote.
proc redial_open {{link {}}} {
    tacky::xmpp::session::connect $::arig::S
    set h [arig::h]
    mockstream::opened $h [arig::link $link]
    arig::drain
    mockstream::take $h
}

proc carried {node} {
    set c [child $node config-version $::NS_IAP]
    if {$c eq ""} { return "" }
    list [attr $c scheme] [attr $c value]
}

test iap-first-stream-is-not-pipelined {a session with nothing kept authenticates after the features, as without IAP, and its authenticate names no config version} -body {
    arig::new -iap 1
    set early [arig::open]
    feats "[sasl2 1][cv V1]"
    set a [lindex [out] 0]
    list [llength $early] [shape [list $a]] [carried $a] [dict get [::tacky::xmpp::session::iap::Kept $::arig::S] value]
} -result {0 authenticate:PLAIN {} V1}

test iap-next-dial-authenticates-with-the-stream-open {the next dial writes the authenticate right behind its header, before the server's header or features, carrying the kept version; the server's features then change nothing and its success makes the session ready} -body {
    first V1 -iap 1
    set early [redial_open]
    mockstream::header [arig::h]
    feats "[sasl2 1][cv V1]"
    set late [out]
    el [bound_success]
    list [shape $early] [carried [lindex $early 0]] [llength $late] [types] \
        [::tacky::xmpp::session::iap::Pipelining $::arig::S]
} -result {authenticate:PLAIN {opaque V1} 0 {ready fast_token} 0}

test iap-mismatch-authenticates-again-from-the-new-features {a config-version-mismatch failure: the session authenticates again on the same stream from the features it read (here with no FAST, so no token is asked for), with no version in it, keeps the new version and signs in; nothing is reported as an auth error} -body {
    first V1 -iap 1
    set early [redial_open]
    mockstream::header [arig::h]
    feats "[sasl2 0][cv V2]"
    el [mismatch]
    set again [out]
    set ev [types]
    el [bound_success]
    list [carried [lindex $early 0]] [expr {[child [lindex $early 0] request-token $::NS_FAST] ne ""}] \
        [shape $again] [carried [lindex $again 0]] [child [lindex $again 0] request-token $::NS_FAST] \
        $ev [lindex [types] 0] [dict get [::tacky::xmpp::session::iap::Kept $::arig::S] value]
} -result {{opaque V1} 1 authenticate:PLAIN {} {} {} ready V2}

test iap-another-failure-is-a-failure {a pipelined attempt refused for another reason is an ordinary authentication failure} -body {
    first V1 -iap 1
    redial_open
    mockstream::header [arig::h]
    feats "[sasl2 1][cv V1]"
    el "<failure xmlns='$::NS_SASL2'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>"
    set e [lindex [of [notable] auth_error] 0]
    list [dict get $e condition] [::tacky::xmpp::session::iap::Pipelining $::arig::S]
} -result {not-authorized 0}

test iap-fast-token-is-pipelined-and-presented-again-after-a-mismatch {a FAST token goes out with the stream open, and after a mismatch again with the next count} -body {
    first V1 -iap 1 -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    set early [redial_open]
    mockstream::header [arig::h]
    feats "[sasl2 1][cv V9]"
    el [mismatch]
    set again [out]
    list [shape $early] [carried [lindex $early 0]] \
        [attr [child [lindex $early 0] fast $::NS_FAST] count] \
        [shape $again] [attr [child [lindex $again 0] fast $::NS_FAST] count]
} -result {authenticate:HT-SHA-256-NONE {opaque V1} 2 authenticate:HT-SHA-256-NONE 3}

test iap-off-a-version-dropped-or-a-clear-stream-pipelines-nothing {with -iap 0, after a stream that advertised no version, an unknown scheme, or on a link that is not encrypted, the next dial waits for the features} -body {
    set r {}
    first V1 -iap 0
    lappend r [llength [redial_open]]
    first "" -iap 1
    lappend r [llength [redial_open]]
    arig::new -iap 1
    arig::open
    feats "[sasl2 1][cv V1 v2-hash]"
    out
    lappend r [::tacky::xmpp::session::iap::Kept $::arig::S]
    first V1 -iap 1 -allow-plain 1
    lappend r [llength [redial_open {encrypted 0 tls_version {}}]]
    set r
} -result {0 0 {} 0}

test iap-config-version-without-scheme-is-taken {a <config-version/> with no scheme attribute is kept and sent back without one} -body {
    arig::new -iap 1
    arig::open
    feats "[sasl2 1][cv V7 {}]"
    out
    el [bound_success]
    events
    mockstream::closed [arig::h] eof "the link went away"
    events
    set early [redial_open]
    carried [lindex $early 0]
} -result {{} V7}

cleanupTests
