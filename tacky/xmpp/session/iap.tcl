# XEP-0509 Initial Authentication Pipelining (version 0.2.0, 2026-04-03,
# Experimental): the SASL2 <authenticate/> sent with the stream open, before
# the features are read, on the strength of a <config-version/> the server
# advertised on an earlier stream and the client kept; a server whose
# config changed since refuses it without prejudice (<aborted/> with
# <config-version-mismatch/>) and the client authenticates again from the
# features it has just read. With XEP-0484 FAST it saves the mobile
# reconnect one round trip.
#
# Spoken since 1.2.0 under the session's `-iap 1` (0 by default): the
# pre-authentication features of a client stream that carry a
# <config-version/> and a SASL2 offer are kept (Learn) for the session's
# later dials; on such a dial, once the core says the connection is up and
# encrypted, stream.tcl's Open writes our header and at once the
# <authenticate/> sasl.tcl's Start2 builds from the kept offer, with the
# kept version in it (Pipeline). The server's header then leaves the phase
# at sasl, its features are taken as they come (Features: the new version
# kept, the limits read) and the answer is sasl.tcl's as on any stream; a
# <config-version-mismatch/> failure (Refused) drops what was kept and
# authenticates again from the features just read, on the same stream. A
# FAST token is presented again with the next count. What is kept lives in
# the session (across its redials, not across processes), is dropped when
# the server stops advertising a version, and is never used on a stream
# that is not encrypted, nor by a component, bare or OAuth-discovery dial.
# Neither Prosody 13 nor ejabberd 26.09 advertises a config version, so the
# rigs never pipeline.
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
#   iap::Wanted S            -> 1 when this dial should pipeline: `-iap` on,
#                               a client stream, encrypted, a version and an
#                               offer kept
#   iap::Learn S FEATURES    keep (or drop) the features' version and offer
#   iap::Pipeline S          send the pipelined <authenticate/>
#   iap::Pipelining S        -> 1 while a pipelined attempt awaits its answer
#   iap::Features S FEATURES the server's features on a pipelined stream
#   iap::Refused S           the pipelined attempt was refused: authenticate
#                            again from the features just read
#   iap::Done S              the attempt is answered (success or another
#                            failure): nothing is pipelined any more
#
# The session keys: `iap` {kept {scheme S value V features F} pipelining 0|1
# features F retry 0|1}.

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

# -- the session's side ---------------------------------------------------------

proc ::tacky::xmpp::session::iap::Kept {S} { return [Dget $S iap kept] }

proc ::tacky::xmpp::session::iap::Pipelining {S} { return [Dget $S iap pipelining 0] }

proc ::tacky::xmpp::session::iap::Wanted {S} {
    set cfg [Get $S config]
    if {![dict get $cfg -iap] || [dict get $cfg -mode] ne "client"} { return 0 }
    if {[dict get $cfg -oauth-discover]} { return 0 }
    if {[Get $S encrypted] ne "1" || [Get $S authenticated]} { return 0 }
    return [expr {[Kept $S] ne ""}]
}

# Pre-authentication features of a client stream: their version and SASL2
# offer kept for the next dial, or what was kept dropped when they carry
# none (or no SASL2 to pipeline into).
proc ::tacky::xmpp::session::iap::Learn {S features} {
    variable NS_SASL2
    if {![dict get [Get $S config] -iap]} return
    set v [Feature $features]
    set scheme [expr {$v eq "" ? "" : [dict get $v scheme]}]
    if {$v eq "" || $scheme ni {"" opaque}
            || [sasl::Child $features authentication $NS_SASL2] eq ""
            || [Get $S encrypted] ne "1"} {
        if {[Kept $S] ne ""} { session::Log $S verbose "XEP-0509: no config version on this stream; nothing kept" }
        Dset $S iap kept ""
        return
    }
    Dset $S iap kept [dict merge $v [dict create features $features]]
}

# The header is written: the <authenticate/> follows it, from the kept
# offer, with the kept version.
proc ::tacky::xmpp::session::iap::Pipeline {S} {
    set kept [Kept $S]
    Dset $S iap pipelining 1
    Dset $S iap features ""
    Dset $S iap retry 0
    session::Log $S verbose "XEP-0509: authenticating with the stream open (config version [dict get $kept value])"
    if {![sasl::Begin $S [dict get $kept features]]} {
        Done $S
        Dset $S iap kept ""
    }
}

# The <config-version/> the pipelined <authenticate/> carries, "" when the
# attempt is not pipelined.
proc ::tacky::xmpp::session::iap::Carried {S} {
    if {![Pipelining $S]} { return "" }
    set kept [Kept $S]
    if {$kept eq ""} { return "" }
    return [Element [dict get $kept scheme] [dict get $kept value]]
}

proc ::tacky::xmpp::session::iap::Features {S features} {
    Set $S features $features
    Set $S provisional 0
    Set $S carried [bind::Carried $features]
    stream::Limits $S $features
    Dset $S iap features $features
    Learn $S $features
    if {[Dget $S iap retry 0]} {
        Dset $S iap retry 0
        Again $S
    }
}

proc ::tacky::xmpp::session::iap::Refused {S} {
    session::Log $S verbose "XEP-0509: the server's config changed; authenticating again from its features"
    Dset $S iap pipelining 0
    if {[Dget $S iap features] eq ""} {
        # Not read yet: the features come before the answer on the wire, so
        # this is a server out of order; they are waited for. What was kept
        # is stale either way (the features just read replaced it when they
        # came first).
        Dset $S iap kept ""
        Dset $S iap retry 1
        return
    }
    Again $S
}

proc ::tacky::xmpp::session::iap::Again {S} {
    set features [Dget $S iap features]
    Dset $S iap features ""
    Dset $S iap pipelining 0
    if {![sasl::Begin $S $features]} {
        stream::Fail $S "no SASL mechanisms offered"
    }
}

proc ::tacky::xmpp::session::iap::Done {S} {
    Dset $S iap pipelining 0
    Dset $S iap retry 0
    Dset $S iap features ""
}
