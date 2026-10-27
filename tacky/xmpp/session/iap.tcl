# XEP-0509 Initial Authentication Pipelining (version 0.2.0, 2026-04-03,
# Experimental): the SASL2 <authenticate/> sent with the stream open, before
# the features are read, on the strength of a <config-version/> the server
# advertised on an earlier stream and the client kept; a server whose
# config changed since refuses it without prejudice (<aborted/> with
# <config-version-mismatch/>) and the client authenticates again from the
# features it has just read. With XEP-0484 FAST it saves the mobile
# reconnect one round trip.
#
# A skeleton since 1.1.6: the namespace, the element both ways, the
# mismatch failure, and the knob `-iap` (0 by default, session.tcl's
# Defaults), which nothing reads yet. Nothing here is called from a dial:
# no <authenticate/> is pipelined, no <config-version/> is kept or sent,
# and a session behaves the same whatever `-iap` says. The authenticate is
# sasl.tcl's, the stream open stream.tcl's, and pipelining needs the stream
# core to take a first write with the header, a native change left for the
# implementation.
#
#   iap::Feature FEATURES    -> {scheme S value V} of a <stream:features/>'s
#                               <config-version/>, {} when it has none or
#                               one with no value
#   iap::Element SCHEME VALUE
#                            -> the <config-version/> to put in an
#                               <authenticate/> (no scheme attribute when
#                               SCHEME is "")
#   iap::Mismatch FAILURE    -> 1 when a SASL2 <failure/> is IAP's refusal
#                               (<config-version-mismatch/>), else 0
#
# The hooks (empty; documented for the implementation):
#
#   iap::Wanted S            -> 1 when this dial should pipeline: `-iap` on,
#                               a config version kept and a credential that
#                               needs no challenge (a FAST token); 0 always
#                               now
#   iap::Learn S FEATURES    keep the features' config version for the next
#                            dial (the host's to store across processes,
#                            as the FAST token is: an event to it)
#   iap::Refused S           the pipelined attempt was refused: authenticate
#                            again from the features just read, the kept
#                            version replaced

namespace eval ::tacky::xmpp::session::iap {
    namespace path ::tacky::xmpp::session
    variable NS urn:xmpp:iap:0
    variable NS_SASL2 urn:xmpp:sasl:2
    # §3.3: the one scheme defined, which every scheme is compatible with.
    variable OPAQUE opaque
}

proc ::tacky::xmpp::session::iap::Feature {features} {
    variable NS
    set cv [sasl::Child $features config-version $NS]
    if {$cv eq ""} { return {} }
    set attrs [dict get $cv attrs]
    set value [dict getdef $attrs value ""]
    if {$value eq ""} { return {} }
    return [dict create scheme [dict getdef $attrs scheme ""] value $value]
}

proc ::tacky::xmpp::session::iap::Element {scheme value} {
    variable NS
    set attrs {}
    if {$scheme ne ""} { lappend attrs scheme $scheme }
    lappend attrs value $value
    return [sasl::E config-version $NS $attrs]
}

proc ::tacky::xmpp::session::iap::Mismatch {failure} {
    variable NS
    variable NS_SASL2
    if {[dict get $failure tag] ne "failure" || [dict get $failure ns] ne $NS_SASL2} { return 0 }
    expr {[sasl::Child $failure config-version-mismatch $NS] ne ""}
}

# -- hooks, empty until XEP-0509 is spoken -----------------------------------------

proc ::tacky::xmpp::session::iap::Wanted {S} { return 0 }
proc ::tacky::xmpp::session::iap::Learn {S features} { return }
proc ::tacky::xmpp::session::iap::Refused {S} { return }
