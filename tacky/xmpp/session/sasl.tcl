# Authentication: RFC 6120 SASL and XEP-0388 SASL2, and the policy that picks
# a mechanism (R1-R4, R8 and R9 of the stream-core design; the tests are
# in tests/client/test_session_sasl.tcl).
#
# The policy, in order, and not negotiable:
#
#   1. a FAST token (XEP-0484), SASL2 only, under the HT-* mechanism it was
#      issued for (fast.tcl decides whether this stream can present it);
#   2. an OAuth token (XEP-0493): OAUTHBEARER, else ejabberd's X-OAUTH2, only
#      under TLS, since both put the token on the wire as it is;
#   3. SCRAM-SHA-256-PLUS, then SCRAM-SHA-1-PLUS: bound to this TLS channel,
#      so a proxy holding a valid certificate still cannot relay the login;
#   4. SCRAM-SHA-256, then SCRAM-SHA-1, with gs2 `y` when this stream could
#      bind but was not offered -PLUS (RFC 5802 §6), `n` otherwise, and `n`
#      on every WebSocket stream (below);
#   5. PLAIN, only under TLS.
#
# An anonymous session (-anonymous 1, since 1.3.0-rc1) takes none of
# these: it signs in with ANONYMOUS (RFC 4505) or not at all -- its message
# empty ("=" in RFC 6120's <auth/>, 6.4.2; no text in XEP-0388's
# <initial-response/>) or the proof of work's trace (below) -- and
# the JID it is bound to is the server's choice (session.tcl's Ready checks
# the domain alone). Its header carries no `from` (stream.tcl). Since
# 1.3.0-rc1 it signs in over XEP-0388 SASL2 with an inline XEP-0386 Bind 2
# when the SASL2 offer lists ANONYMOUS (XEP-0388 1.0.4: to a stream naming
# no user a server offers what it can provide without one; ejabberd with
# the anotherim-server patch, upstream after 26.09), the <success/> naming
# the JID it bound, and over RFC 6120 SASL with the bind after the restart
# otherwise (ejabberd 26.09 offers SASL2 only to a header naming a user).
# Never FAST (no token is presented or asked for), no XEP-0480 upgrade, no
# resume, no <device/>, and a <user-agent/> id new at each sign-in; the
# XEP-0440 rules of SASL2 are not applied (no credential to bind), nor
# XEP-0509 pipelining (the proof of work's prefix is the stream's own).
#
# Proof of work before an anonymous session (mux docs/guests.md G2a,
# `https://ns.another.im/pow/0`, since 1.3.0-rc1). Features carrying
# `<pow xmlns='https://ns.another.im/pow/0' algo='sha-256' prefix='PREFIX'>SUFFIX</pow>`
# beside the mechanisms ask for mod_register_pow's SHA-256 hashcash: the
# digest of PREFIX followed by a decimal COUNTER must end with the hex
# SUFFIX (the server issues PREFIX for that stream alone). The
# session solves it with ::tacky::hashcash (event-loop slices, so the
# thread answers throughout; the browser build runs the same in its
# worker), at most POW_DEADLINE_MS, the connect watchdog held meanwhile,
# and sends ANONYMOUS with the trace `pow:PREFIX:SUFFIX:COUNTER` (RFC 4505,
# UTF-8);
# without <pow/> the trace stays empty. Progress goes up as `pow`
# events (state solving, progress, solved, failed). What ends it: a label
# this client will not solve (past POW_MAX_DIGITS, 8 hex digits), an
# algorithm other than sha-256, the
# deadline, or no solver loaded, the condition `pow-required`; a
# not-authorized <failure/> (or one whose text names the proof of work)
# after a solution was sent, `pow-rejected`, any other failure there its
# own condition, retried when passing; a <failure/> whose text says
# "proof of work required" to a session that sent none, `pow-required`
# (connection.tcl's codes POW_REQUIRED and POW_REJECTED). It proves nothing
# and sends no secret, so neither the clear-text rule nor the exception
# rule below has anything to keep from it; a server that offers no
# ANONYMOUS ends the authentication with the condition `no-anonymous`, a
# credential never being tried.
#
# Channel binding (XEP-0440). A server naming its types gets -PLUS bound to
# one of them this stream can compute: the exporter when named, else
# tls-server-end-point when that is -- ejabberd names the end point alone,
# and a wrong gs2 header there fails every login. A stream that can bind,
# offered -PLUS under a list naming no type it has, is refused rather than
# answered with `n`: the list is whoever terminates TLS's to write. Over
# SASL2 the list must come with -PLUS and -PLUS with the list (rules 4 and
# 5, Sasl2Rules); over RFC 6120 SASL a server naming no types is taken at
# its mechanism list, the exporter being RFC 5802's meaning there; the end
# point alone (TLS 1.2) is not guessed at. A
# stream under TLS counts as one that can bind even when its end point cannot
# be computed (a certificate signed with a hash RFC 5929 gives no binding),
# but only when this client runs that TLS itself: the browser build's wss://
# is the browser's TLS, which gives the page no binding and names no version,
# so there the stream binds to nothing and says `n` (ejabberd behind a TLS
# proxy refuses `y` with "Invalid channel binding").
#
# A WebSocket stream (RFC 7395) says `n` when it is not offered -PLUS, even
# where this client runs the TLS itself: that TLS is the HTTP server's, and
# the XMPP server behind it is handed no binding of it (ejabberd's
# WebSocket listener, a TLS proxy in front of any server). A server that
# offers no -PLUS there is not one an attacker took -PLUS away from, it is
# one that never could bind; `y` would claim a downgrade, and ejabberd
# refuses it so ("Invalid channel binding"), every login over wss:// with
# it. Offered -PLUS there, the stream binds as anywhere else. `y` stays the
# word of a TCP stream (STARTTLS or direct TLS), whose TLS ends at the XMPP
# server, so a missing -PLUS there is the downgrade RFC 5802 means it for.
#
# The exception rule (R3). A certificate accepted only by the user's
# time-limited exception (`exception` in the link, a pin not counting) may be
# anyone's on the path: such a stream gets SCRAM-*-PLUS or a bound HT token
# and nothing else -- no PLAIN, no unbound SCRAM proof over a salt the peer
# chose, no bearer token, no HT-SHA-256-NONE, no OAuth discovery; and a
# server-first asking for fewer than 4096 SCRAM iterations (RFC 7677's floor)
# ends the authentication before any proof is sent. Since 1.3.8 that floor
# holds whatever the certificate (MIN_ITERATIONS): a verified or pinned one
# answers 4096 to MAX_ITERATIONS, no fewer (a server may relay a SCRAM
# exchange as any other may, and a proof over a few iterations is cheap to
# guess the password from offline).
#
# The certificate-pin rule (since 1.3.8; not the SASL pin below). A
# certificate pin is the user's "trust this certificate"
# of one leaf the normal verification refused, taken on first sight (TOFU):
# the leaf the user was shown may have been an attacker's already, so a
# pin does not count as verified either. A stream whose certificate only a
# pin let through (`pinned` in the link) gets SCRAM -- -PLUS when it can
# bind, plain SCRAM (4096 iterations at least) when it cannot, which a
# self-hosted server without -PLUS needs -- or a FAST token bound to the
# channel, and nothing else: no PLAIN, no bearer token (OAUTHBEARER,
# X-OAUTH2), no HT-SHA-256-NONE, no OAuth discovery. Looser than the
# exception rule by unbound SCRAM alone: a pin is the user's lasting word
# on one key, whose handshake signature is checked as always, and what an
# impostor holding that key gets from SCRAM is a proof to guess the
# password from offline at 4096 iterations or more, never the password.
# One exception (owner's ruling 2026-12-08): an account whose modern
# sign-in protocol is off (`-sasl2 off`, account `sasl2` 0, which the user
# turned off past the PLAIN warning) takes PLAIN under a pin as well, after
# SCRAM: the self-hosted LDAP-backed server on a LAN (ejabberd offering
# PLAIN alone) with its self-signed certificate pinned. A bearer token,
# HT-SHA-256-NONE and OAuth discovery stay refused there too; with `sasl2`
# unset or 1, PLAIN under a pin is refused (its CA, `tls_ca_file`, is the
# way then). Pins are kept per use since 1.3.8 (certificates.tcl `pin_use`): one
# taken for an HTTPS transfer does not let an XMPP connection through.
#
# XEP-0474: the first SCRAM challenge's h= must be the hash of what this
# client saw offered (the mechanisms sorted and joined by U+001E, then U+001F
# and the XEP-0440 types the same way when named), under the mechanism's own
# hash; a server sending none has nothing to check. The iteration count is
# checked there too, before PBKDF2 runs on the event loop's thread.
#
# XEP-0515: the same server-first's t= is the TLS version the server's end of
# the connection runs, four lowercase hex digits (0304 for TLS 1.3); one that
# is not this stream's own ends the authentication before any proof goes out
# -- somebody terminates TLS on each side with another version, so that the
# server names the channel-binding types of a version this client is not on
# and the binding falls back to the end point or to none. A server sending
# no t= has nothing to check, as with h=; the proof signs the server-first,
# so a t= rewritten to match is refused by the server.
#
# Which SASL (`-sasl2`, since 1.3.7). `auto` takes SASL2 when the
# features offer it and RFC 6120 SASL otherwise; alone, that leaves rules 4
# and 5 above to whoever can strip the SASL2 offer (the same server reached
# without it gets RFC 6120 SASL, where rule 5 is a SHOULD and PLAIN under
# TLS is taken), and `require` alone does not help either: whoever can strip
# the offer can as well offer SASL2 with PLAIN alone and no channel-binding
# types, which rules 4 and 5 pass. The pin (below) is what holds. `require`
# signs in over SASL2 or not at all: features offering no SASL2 end the
# authentication before any credential goes out, the condition
# `sasl2-required` (connection.tcl's code SASL2_REQUIRED). `off` signs in
# over RFC 6120 SASL even when SASL2 is offered -- a server whose only
# mechanism is PLAIN (an LDAP backend has no SCRAM) but whose TLS layer
# names its channel-binding types anyway fails rule 5 over SASL2 every
# time -- with the policy above unchanged (-PLUS, then SCRAM, then PLAIN
# under TLS; the exception rule) and so no FAST, no Bind 2 and no inline
# resume; features offering SASL2 alone end it with the condition
# `sasl2-only` (code SASL2_ONLY), nothing sent. Neither touches an
# anonymous or OAuth-discovery dial (no credential goes out), which stay
# `auto`; XEP-0509 pipelining (pipelining.tcl) is SASL2's and never runs under
# `off`. `require` is `auto` on a WebSocket stream (RFC 7395) the account
# names (-url) or whose TLS is not this client's (the browser's wss://):
# ejabberd 26.09 offers no SASL2 over its WebSocket listener at all, and
# that TLS is the HTTP server's and binds to nothing (the header's `n`). A
# TCP account (no -url) that the resolver's host-meta fallback put on a
# WebSocket is held to an explicit `require` there (since 1.3.8). `off`
# holds everywhere.
#
# The pin (`-sasl-pin`, since 1.3.8; account.tcl's `sasl_pin`): what the
# account signed in with before, {sasl2 0|1 mechanism plain|scram|plus cb
# tls-exporter|tls-server-end-point ssdp 0|1} -- SASL2 used; the strongest
# mechanism class the offer gave this stream (OfferClass: PLAIN under TLS <
# SCRAM < SCRAM-*-PLUS it can bind), whatever credential went out; the
# channel binding -PLUS would bind to; a SCRAM challenge carrying XEP-0474's
# h=. Before anything is sent an offer is held to it (PinCheck): no SASL2
# where SASL2 was used (`off` aside, the host's explicit word), a class
# below the pinned one, the exporter gone on a stream that computes it,
# and, at the first SCRAM challenge, h= gone, each end the authentication
# with the condition `downgrade` (connection.tcl's code DOWNGRADE_REFUSED),
# a reason saying the server offers less than before and that this may be
# an attack, and no advice to lower anything. An OAuth or FAST token is held
# to the offer too: the token goes out only on an offer that still holds
# what the pin says. A success joins what it reached to the pin
# (PinRecord, never lowering any part), and a pin that grew is the
# session's from then on and the host's `sasl_pin` event, for the account's
# row. "" is no pin yet: the first sign-in records on trust, which is how an
# account stored before the pin, or on a server without SASL2, goes on
# signing in. Neither an anonymous dial nor an OAuth discovery is pinned.
# On a resolver's WebSocket fallback (Fallback: a TCP account, no -url, the
# XMPP ports blocked on the way) the pin holds as far as that transport
# can: a WebSocket binds to nothing and ejabberd 26.09 offers no SASL2
# there, so its mechanism floor is capped at SCRAM (a pin of SCRAM or
# -PLUS still refuses PLAIN, and a PLAIN pin takes PLAIN), and SASL2, the
# channel binding and h= are not asked (FALLBACK_SSDP); nothing a fallback
# sign-in reaches is recorded, so it neither raises nor lowers the pin.
# The price, known: whoever blocks the XMPP ports and holds a certificate
# valid for the WebSocket's host gets SCRAM unbound from an account pinned to
# -PLUS, and an HT-SHA-256-NONE token shown or asked for (fast.tcl BoundHere).
# `nofast 1` in a pin (since 1.5-rc3, left out otherwise): the server took a
# FAST token without the proof that it knows it (fast.tcl's Unproven), so no
# token is shown to it or asked of it until the pin is forgotten.
#
# SASL2 is one round trip after TLS: the <authenticate/> carries the first
# message, the <user-agent/>, Bind 2 with its inline requests (bind.tcl), the
# XEP-0198 <resume/> when one is held and the offer has room for it, and the
# FAST token or token request; the <success/> binds or resumes and nothing
# restarts. A token refused as dead, or an OAuth token refused, is followed
# on the same stream by the next credential, the server still holding its
# offer. XEP-0480 upgrade tasks are asked for on a password login and
# answered with the salted password, at most 1,000,000 iterations and, since
# 1.3.8, at least 4096 and no fewer than the SCRAM exchange just used (the
# upgrade's offer is outside XEP-0474's hash).
#
# A discovery dial (-oauth-discover 1) presents OAUTHBEARER with an empty
# token, reports the RFC 7628 error's openid-configuration (https, or http
# to this machine) as oauth_discovery, and ends with an auth error saying
# "OAuth discovery complete"; it never signs in and never sends a credential.
# A server offering ejabberd's X-OAUTH2 and no OAUTHBEARER has nothing to
# discover: the dial reports oauth_discovery with no URL (mechanism
# X-OAUTH2) and ends the same way before sending anything.
#
# No credential reaches a log line or an error text: not the password, not a
# token, not a SCRAM message.
#
# The `sasl` key holds this file's state for the dial: mech kind sasl2 offer
# offered cbtypes ssdp scram (hash clientfirst cb serversig) bearer (errored
# status discovered) verified upgrades task done, after_token (the FAST
# token was refused on this stream), the pin's pin_seen and ssdp_seen,
# scram_iterations, and oauth_dead -- the OAuth
# token refused, kept across dials so that none presents it again. The
# session's `scramkeys` key holds {hash salt iterations raw} -> {ClientKey
# ServerKey} for the configured password, raw 1 for its unprepared bytes
# (ForgetKeys drops it when the password changes; the session's state goes
# with destroy), and `scram_raw` 1 when the account signs in with its
# password and username as they are, not SASLprepped (ScramText, RawRetry);
# `scram_raw_trial` 1 while that word is the raw retry's and not yet borne
# out by a Ready (session.tcl drops an unborne one).

package require tacky::core

namespace eval ::tacky::xmpp::session::sasl {
    namespace path ::tacky::xmpp::session
    variable NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
    variable NS_SASL2 urn:xmpp:sasl:2
    variable NS_SASL_CB urn:xmpp:sasl-cb:0
    variable NS_FAST urn:xmpp:fast:0
    variable NS_BIND2 urn:xmpp:bind:0
    variable NS_SM urn:xmpp:sm:3
    variable NS_UPGRADE urn:xmpp:sasl:upgrade:0
    variable NS_SCRAM_UPGRADE urn:xmpp:scram-upgrade:0
    variable NS_STREAM http://etherx.jabber.org/streams
    variable NS_POW https://ns.another.im/pow/0
    # The proof of work's cap, registration's PowDeadlineMs (register.tcl);
    # under the server's 120 s for its challenge.
    variable POW_DEADLINE_MS 90000
    # How often a solve in progress is reported.
    variable POW_PROGRESS_MS 500
    # The hardest login proof solved: 8 hex digits (16^8 digests, seconds
    # natively), below hashcash's own 20, so that a hostile server cannot
    # have a guest burn POW_DEADLINE_MS of a core on every attempt (review
    # GR L2); the server's default is registration's plus one digit.
    variable POW_MAX_DIGITS 8
    variable UPGRADES {UPGR-SCRAM-SHA-256 UPGR-SCRAM-SHA-1}
    variable EXCEPTION_ONLY "the server's certificate is accepted only by an exception; only a channel-bound mechanism is used on it"
    variable PINNED_ONLY "the server's certificate is accepted only by a pin; no password or token goes out over it as it is, only SCRAM or a channel-bound token"
    # The floor on SCRAM's iteration count and on an XEP-0480 upgrade's
    # (RFC 7677's 4096, a server SHOULD there), whatever the certificate
    # (since 1.3.8; under an exception alone before): a proof or a salted
    # password over few iterations is cheap to guess the password from
    # offline, and a server that relays a SCRAM exchange can ask for one.
    variable MIN_ITERATIONS 4096
    # The pin's mechanism classes, weakest first (the header).
    variable PIN_RANK {"" 0 plain 1 scram 2 plus 3}
    variable PIN_CB_RANK {"" 0 tls-server-end-point 1 tls-exporter 2}
    variable DOWNGRADE "the server now offers less than this account signed in with before"
    # Whether a resolver's WebSocket fallback is held to the pin's XEP-0474
    # h= (Fallback): only when every server the rigs run sends it over
    # their WebSocket listeners (the header). 2026-12-08: ejabberd 26.09
    # does, Prosody 13 does not (test_sasl2_switch's fallback case).
    variable FALLBACK_SSDP 0
    # The <failure/> conditions that are no verdict on the credential
    # (Refused), and how many in a row are retried of those that are not
    # an account's temporary-auth-failure.
    variable TRANSIENT {temporary-auth-failure aborted malformed-request}
    variable TRANSIENT_MAX 3
}

# -- small things ------------------------------------------------------------

proc ::tacky::xmpp::session::sasl::E {tag ns {attrs {}} {children {}} {body ""}} {
    return [dict create tag $tag ns $ns attrs $attrs children $children body $body tail ""]
}

proc ::tacky::xmpp::session::sasl::Child {node tag {ns ""}} {
    if {$node eq ""} { return "" }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { return $c }
    }
    return ""
}

proc ::tacky::xmpp::session::sasl::Children {node tag {ns ""}} {
    set out {}
    if {$node eq ""} { return $out }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { lappend out $c }
    }
    return $out
}

proc ::tacky::xmpp::session::sasl::Cfg {S key} { return [dict get [Get $S config] $key] }

proc ::tacky::xmpp::session::sasl::Put {S key value} { Dset $S sasl $key $value }
proc ::tacky::xmpp::session::sasl::Take {S key {default ""}} { return [Dget $S sasl $key $default] }

# Raise a refusal: the reason the auth error carries.
proc ::tacky::xmpp::session::sasl::Refuse {reason} {
    return -code error -level 2 -errorcode {TACKY SASL REFUSED} $reason
}

# Refuse for the certificate-pin rule: the dial ends with the condition
# `pinned-certificate` (connection.tcl's code CERT_PINNED_ONLY).
proc ::tacky::xmpp::session::sasl::RefusePinned {reason} {
    return -code error -level 2 -errorcode {TACKY SASL PINNED} $reason
}

# The policy refused PICK (its error options POPTS): the dial ends. A
# discovery dial that found ejabberd's X-OAUTH2 in place of OAUTHBEARER
# first reports it as oauth_discovery with no URL and the mechanism, so the
# host's sign-in can go on by ejabberd's own page.
proc ::tacky::xmpp::session::sasl::PickFailed {S pick popts} {
    if {[dict get $popts -errorcode] eq {TACKY SASL XOAUTH2}} {
        session::Emit $S [dict create type oauth_discovery url "" scope "" mechanism X-OAUTH2]
    }
    # An anonymous session on a server without ANONYMOUS: the condition
    # `no-anonymous` (this session's word, no RFC 6120 one) tells a host to
    # say guests cannot sign in there (connection.tcl's -code NO_ANONYMOUS).
    if {[dict get $popts -errorcode] eq {TACKY SASL NO_ANONYMOUS}} {
        Fail $S $pick no-anonymous
        return
    }
    if {[dict get $popts -errorcode] eq {TACKY SASL PINNED}} {
        Fail $S $pick pinned-certificate
        return
    }
    Fail $S $pick
}

# One key of the bearer mechanism's state: errored status discovered.
proc ::tacky::xmpp::session::sasl::Bearer {S key} {
    set b [Take $S bearer]
    if {$b eq "" || ![dict exists $b $key]} { return [expr {$key eq "status" ? "" : 0}] }
    return [dict get $b $key]
}

proc ::tacky::xmpp::session::sasl::Encrypted {S} { return [expr {[Get $S encrypted] eq "1"}] }

# A certificate accepted only by an exception; a pin is not one. fast.tcl
# asks this too. A stream that a stream accepted by an exception redirected
# to is held to the same rules, whatever its own certificate (stream.tcl
# Redirect).
proc ::tacky::xmpp::session::sasl::Exception {S} {
    if {[Get $S excepted_origin 0]} { return 1 }
    set link [Get $S link]
    return [expr {[dict exists $link exception] && [string is true -strict [dict get $link exception]]
                  && !([dict exists $link pinned] && [string is true -strict [dict get $link pinned]])}]
}

# A certificate accepted by one of the user's pins, after the normal
# verification refused it (the certificate-pin rule, since 1.3.8; an exception is
# Exception's). fast.tcl asks this too. A stream that a pinned stream
# redirected to is held to the same rules (stream.tcl Redirect).
proc ::tacky::xmpp::session::sasl::Pinned {S} {
    if {[Exception $S]} { return 0 }
    if {[Get $S pinned_origin 0]} { return 1 }
    set link [Get $S link]
    return [expr {[dict exists $link pinned] && [string is true -strict [dict get $link pinned]]}]
}

# The bytes of a channel binding this stream has, or "" (tacky::core::stream says
# UNAVAILABLE for one it has not).
proc ::tacky::xmpp::session::sasl::Binding {S type} {
    set h [Get $S stream]
    if {$h eq "" || [catch {tacky::core::stream binding $h $type} bytes]} { return "" }
    return $bytes
}

# The OAuth token to present: the configured one, unless it is the one a
# server refused.
proc ::tacky::xmpp::session::sasl::OAuth {S} {
    set t [Cfg $S -oauth-token]
    if {$t eq "" || $t eq [Take $S oauth_dead]} { return "" }
    return $t
}

proc ::tacky::xmpp::session::sasl::B64 {bytes} { return [binary encode base64 $bytes] }

proc ::tacky::xmpp::session::sasl::Unb64 {text} {
    set text [string map {" " "" "\n" "" "\r" "" "\t" ""} $text]
    if {$text eq "" || $text eq "="} { return "" }
    return [binary decode base64 -strict $text]
}

proc ::tacky::xmpp::session::sasl::Log {S text} { session::Log $S debug $text }

# Fail the authentication: an auth error, the connection over.
proc ::tacky::xmpp::session::sasl::Fail {S reason {condition ""} {relink ""}} {
    Put $S mech ""
    session::End $S auth $reason $condition $relink
}

# The account's FAST token, its only credential, cannot be used on this
# stream; nothing was sent, so nothing was said against the token. On the
# resolver's WebSocket fallback (Fallback) that is the road's fault, not the
# account's: under -autoreconnect it ends as a transport failure, whose
# backoff dials the XMPP ports first again. Anywhere else it is final. A
# token the server refused never comes here (fast.tcl Rejected).
proc ::tacky::xmpp::session::sasl::Unusable {S reason} {
    if {[Fallback $S] && [Cfg $S -autoreconnect]} {
        Put $S mech ""
        session::End $S transport $reason token-unusable
        return
    }
    Fail $S $reason token-unusable
}

# The server refused the authentication with CONDITION. RFC 6120 §6.5's
# temporary-auth-failure (§6.5.12: "try again later"), aborted and
# malformed-request say nothing against the credential: an auth backend's
# hiccup, a cluster node restarting, a request the server could not read.
# Under -autoreconnect they end the connection as a transport failure, so
# the reconnect backoff tries again (without it nothing would, and they are
# the auth end they always were). temporary-auth-failure is retried for as
# long as the server says it: its database may be away for longer than a few
# waits. The other two, and any of them for a guest (a full guest server
# says it too, and each dial may cost a proof of work), up to TRANSIENT_MAX
# in a row (session.tcl's Ready starts the count over, and so does the
# host's connect): a server that keeps refusing that way is final then, not
# dialled for ever. Every other
# condition (not-authorized, credentials-expired, account-disabled,
# invalid-mechanism, mechanism-too-weak, encryption-required, ...) is final
# at once.
proc ::tacky::xmpp::session::sasl::Refused {S cond {relink ""}} {
    variable TRANSIENT
    variable TRANSIENT_MAX
    set reason "authentication failed: $cond"
    if {$cond in $TRANSIENT && [dict get [Get $S config] -autoreconnect]} {
        set lasting [expr {$cond eq "temporary-auth-failure" && ![Cfg $S -anonymous]}]
        set n [expr {[Get $S auth_transient 0] + !$lasting}]
        Set $S auth_transient $n
        if {$lasting || $n <= $TRANSIENT_MAX} {
            Put $S mech ""
            session::Log $S info "the server refused the sign-in with $cond, a passing condition: retrying[expr {$lasting ? "" : " ($n of $TRANSIENT_MAX)"}]"
            session::End $S transport $reason $cond
            return
        }
        append reason " ($n times in a row)"
    }
    Fail $S $reason $cond $relink
}

# The server's words in a <failure/>, for the auth error's `text`: one line
# of at most 300 characters, the peer's text and nothing we vouch for.
proc ::tacky::xmpp::session::sasl::FailureText {node} {
    set t [Child $node text]
    if {$t eq ""} { return "" }
    return [string range [string trim [regsub -all {[[:space:][:cntrl:]]+} [dict get $t body] " "]] 0 299]
}

# The condition a <failure/> names: its first child that is not <text/>.
proc ::tacky::xmpp::session::sasl::Condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "text"} { return [dict get $c tag] }
    }
    return undefined-condition
}

# -- the policy ----------------------------------------------------------------

# What this stream can bind: {exporter BYTES end-point BYTES own-tls 0|1
# websocket 0|1}, the bytes either "". The TLS 1.2 exporter is not among
# them: SCRAM never binds to it. websocket: an RFC 7395 stream, whose
# server is not taken to see its TLS (the header).
proc ::tacky::xmpp::session::sasl::Bindable {S} {
    return [dict create exporter [Binding $S exporter] end-point [Binding $S end-point] own-tls [OwnTls $S] \
        websocket [expr {[Get $S framed] eq "1"}]]
}

# Whether this client runs the stream's TLS itself, and so could bind to it
# in principle. Every TLS link of its own names its version; the browser
# build's wss:// is encrypted by the browser, which names none.
proc ::tacky::xmpp::session::sasl::OwnTls {S} {
    set link [Get $S link]
    return [expr {[Encrypted $S] && [dict exists $link tls_version] && [dict get $link tls_version] ne ""}]
}

# Whether a token or username would move a SASL message's field boundaries
# (RFC 7628 §3.1: ^A ends an OAUTHBEARER field, NUL an X-OAUTH2 one).
proc ::tacky::xmpp::session::sasl::Controlled {s} {
    return [regexp {[\x00-\x1f\x7f]} $s]
}

# The bare JID OAUTHBEARER names as the authorization identity, "" without a
# username or a domain, escaped as RFC 5801 §4 escapes it.
proc ::tacky::xmpp::session::sasl::Authzid {user domain} {
    if {$user eq "" || $domain eq ""} { return "" }
    return [string map {= =3D , =2C} $user@$domain]
}

proc ::tacky::xmpp::session::sasl::BearerInitial {authzid token} {
    set a [expr {$authzid eq "" ? "" : "a=$authzid"}]
    return [encoding convertto utf-8 "n,$a,\x01auth=Bearer $token\x01\x01"]
}

# The mechanism the policy picks out of OFFERED for credentials CREDS (a dict
# username password oauth domain) on a stream that is ENCRYPTED, can bind
# BINDABLE (Bindable's dict) and was told CBTYPES (the XEP-0440 list, or
# "absent" when the features named none): a dict {mech kind gs2 cbtype cb},
# or a Refuse with the reason. auth.rs's select_with, rule for rule.
proc ::tacky::xmpp::session::sasl::SelectWith {offered creds encrypted bindable cbtypes} {
    set user [dict get $creds username]
    set password [dict get $creds password]
    set oauth [dict get $creds oauth]
    if {$oauth ne ""} {
        if {[Controlled $oauth] || [Controlled $user]} {
            Refuse "authentication failed: the OAuth token or username holds a control character, which RFC 7628 does not allow"
        }
        set bearer [expr {"OAUTHBEARER" in $offered}]
        set x [expr {"X-OAUTH2" in $offered}]
        if {$encrypted && $bearer} { return [dict create mech OAUTHBEARER kind bearer gs2 "" cbtype "" cb ""] }
        if {$encrypted && $x} { return [dict create mech X-OAUTH2 kind xoauth2 gs2 "" cbtype "" cb ""] }
        if {$password eq ""} {
            if {$bearer || $x} {
                Refuse "authentication failed: the OAuth token is not sent on an unencrypted stream, and no password is held"
            }
            Refuse "authentication failed: an OAuth token is held, the server offers neither OAUTHBEARER nor X-OAUTH2, and no password is held"
        }
    }
    set exporter [dict get $bindable exporter]
    set endPoint [dict get $bindable end-point]
    set ours [expr {$exporter ne "" ? "tls-exporter" : ""}]
    # A stream under TLS can bind in principle even when this cannot compute
    # its end point (a certificate signed with a hash RFC 5929 names no
    # binding for): -PLUS under a list naming no type it has is refused
    # there too, not answered with `n`.
    set ownTls [expr {[dict exists $bindable own-tls] ? [dict get $bindable own-tls] : $encrypted}]
    set websocket [expr {[dict exists $bindable websocket] && [dict get $bindable websocket]}]
    set bindable [expr {$ours ne "" || $endPoint ne "" || ($encrypted && $ownTls)}]
    set plusOffered [expr {"SCRAM-SHA-256-PLUS" in $offered || "SCRAM-SHA-1-PLUS" in $offered}]
    set named [expr {$cbtypes ne "absent"}]

    # What -PLUS binds to on this stream, if anything.
    set cbtype ""
    set cb ""
    if {$named} {
        if {$ours ne "" && $ours in $cbtypes} {
            lassign [list tls-exporter $exporter] cbtype cb
        } elseif {$endPoint ne "" && "tls-server-end-point" in $cbtypes} {
            lassign [list tls-server-end-point $endPoint] cbtype cb
        }
    } elseif {$ours ne ""} {
        lassign [list tls-exporter $exporter] cbtype cb
    }

    if {$plusOffered && $bindable && $cbtype eq "" && $named} {
        # The server binds -PLUS to types of which this stream has none: an
        # edited list, or a server this client cannot bind to. `n` here is
        # what the edit would be for.
        set have {}
        if {$ours ne ""} { lappend have $ours }
        if {$endPoint ne ""} { lappend have tls-server-end-point }
        set list [if {[llength $cbtypes]} {join $cbtypes ", "} else {string cat "no type"}]
        if {[llength $have]} {
            Refuse "authentication failed: the server binds SCRAM only to $list, and this stream can offer [join $have { and }] alone"
        }
        Refuse "authentication failed: the server binds SCRAM only to $list, and this stream can offer no channel binding (its certificate is signed with a hash tls-server-end-point names none for)"
    }
    if {$cbtype ne ""} {
        foreach m {SCRAM-SHA-256-PLUS SCRAM-SHA-1-PLUS} {
            if {$m in $offered} {
                return [dict create mech $m kind scram gs2 p=$cbtype cbtype $cbtype cb $cb]
            }
        }
    }
    # `y` claims a server that could bind took -PLUS away; a WebSocket
    # server never could (the header).
    set gs2 [expr {$bindable && !$plusOffered && !$websocket ? "y" : "n"}]
    foreach m {SCRAM-SHA-256 SCRAM-SHA-1} {
        if {$m in $offered} {
            return [dict create mech $m kind scram gs2 $gs2 cbtype "" cb ""]
        }
    }
    if {"PLAIN" in $offered} {
        if {!$encrypted} {
            # PLAIN in the clear puts the password on the wire; a server
            # offering it there is misconfigured or not the server you think.
            Refuse "authentication failed: server offered only PLAIN on an unencrypted stream"
        }
        return [dict create mech PLAIN kind plain gs2 "" cbtype "" cb ""]
    }
    Refuse "no supported SASL mechanism offered"
}

# SelectWith on a stream an exception let through: SCRAM-*-PLUS or nothing,
# the OAuth token left unsent whatever is held (auth.rs's select_bound).
proc ::tacky::xmpp::session::sasl::SelectBound {offered creds bindable cbtypes} {
    variable EXCEPTION_ONLY
    set plus [lsearch -all -inline -glob $offered SCRAM-*-PLUS]
    if {![llength $plus]} {
        set listed [if {[llength $offered]} {join $offered ", "} else {string cat "nothing"}]
        Refuse "authentication failed: $EXCEPTION_ONLY, and the server offers $listed"
    }
    if {[dict get $creds password] eq ""} {
        Refuse "authentication failed: $EXCEPTION_ONLY, and no password is held to prove with SCRAM-PLUS"
    }
    dict set creds oauth ""
    if {[catch {SelectWith $plus $creds 1 $bindable $cbtypes} pick opts]} {
        if {$pick ne "no supported SASL mechanism offered"} {
            return -options $opts $pick
        }
        set pick ""
    }
    if {$pick eq "" || ![string match *-PLUS [dict get $pick mech]]} {
        Refuse "authentication failed: $EXCEPTION_ONLY, and this stream has nothing to bind [join $plus {, }] to"
    }
    return $pick
}

# SelectWith on a stream a pin let through (the certificate-pin rule): SCRAM, bound or
# not, and nothing else -- no PLAIN, no OAuth token, whatever is held.
# PLAIN 1 (the account's `-sasl2 off`, owner's ruling 2026-12-08) takes
# PLAIN too, after SCRAM: the LDAP-backed server on a LAN that offers PLAIN
# alone under a self-signed certificate the user pinned.
proc ::tacky::xmpp::session::sasl::SelectPinned {offered creds bindable cbtypes {plain 0}} {
    variable PINNED_ONLY
    set scram [lsearch -all -inline -glob $offered SCRAM-*]
    if {$plain && "PLAIN" in $offered} { lappend scram PLAIN }
    if {![llength $scram]} {
        set listed [if {[llength $offered]} {join $offered ", "} else {string cat "nothing"}]
        RefusePinned "authentication failed: $PINNED_ONLY, and the server offers $listed"
    }
    if {[dict get $creds password] eq ""} {
        RefusePinned "authentication failed: $PINNED_ONLY, and no password is held to prove with SCRAM"
    }
    dict set creds oauth ""
    return [SelectWith $scram $creds 1 $bindable $cbtypes]
}

# XEP-0440's rules 4 and 5 for an SASL2 OFFERED with CBTYPES, on a stream
# that can bind: -PLUS with no types named, or types named and no -PLUS, is
# refused before anything is sent, whatever credential is held. Over SASL2
# the server MUST name its types beside -PLUS, so either shape is a list
# edited on the way (types stripped to steer -PLUS to the exporter, -PLUS
# stripped for a `y` over a salt somebody else chose) or a broken server,
# and the XEP has the client abort rather than guess. A stream that cannot
# bind (in the clear, or the browser's wss://) says `n` and is not held to
# them; RFC 6120 SASL is not either, the XEP leaving rule 4 undefined there
# and rule 5 a SHOULD that `y` already answers.
proc ::tacky::xmpp::session::sasl::Sasl2Rules {S offered cbtypes} {
    # An anonymous sign-in sends no credential for a binding to keep: an
    # offer of ANONYMOUS alone beside the server's types (ejabberd names
    # them for its -PLUS on every stream) is no stripped one to refuse.
    if {[Cfg $S -anonymous]} return
    set b [Bindable $S]
    if {[dict get $b exporter] eq "" && [dict get $b end-point] eq "" && ![dict get $b own-tls]} return
    set plus [lsearch -all -inline -glob $offered *-PLUS]
    if {[llength $plus] && $cbtypes eq "absent"} {
        Refuse "authentication failed: the server offers [join $plus {, }] over SASL2 and names no channel-binding type (XEP-0440 rule 4): the types were stripped on the way, or the server is broken"
    }
    if {![llength $plus] && $cbtypes ne "absent" && [llength $cbtypes]} {
        Refuse "authentication failed: the server names the channel-binding types [join $cbtypes {, }] over SASL2 and offers no mechanism to bind with (XEP-0440 rule 5): -PLUS was stripped on the way, or the server is broken"
    }
}

# The credentials the policy reads.
proc ::tacky::xmpp::session::sasl::Creds {S} {
    return [dict create username [Cfg $S -username] password [Cfg $S -password] \
        oauth [OAuth $S] domain [Cfg $S -domain]]
}

# The XEP-0440 types the features carrying the mechanisms name, "absent"
# when they have no <sasl-channel-binding/>.
proc ::tacky::xmpp::session::sasl::CbTypes {features} {
    variable NS_SASL_CB
    set cb [Child $features sasl-channel-binding $NS_SASL_CB]
    if {$cb eq ""} { return absent }
    set out {}
    foreach c [Children $cb channel-binding $NS_SASL_CB] {
        if {[dict exists $c attrs type]} { lappend out [dict get $c attrs type] }
    }
    return $out
}

# The policy's pick for OFFERED on this stream, OAuth discovery and the
# exception rule included.
proc ::tacky::xmpp::session::sasl::Pick {S offered cbtypes} {
    variable EXCEPTION_ONLY
    if {[Cfg $S -anonymous]} {
        if {"ANONYMOUS" ni $offered} {
            return -code error -level 1 -errorcode {TACKY SASL NO_ANONYMOUS} \
                "authentication failed: the server offers no ANONYMOUS (RFC 4505), and this account signs in anonymously"
        }
        return [dict create mech ANONYMOUS kind anonymous gs2 "" cbtype "" cb ""]
    }
    set creds [Creds $S]
    if {[Cfg $S -oauth-discover]} {
        # The URL the challenge names is where the user signs in: on a
        # stream anyone on the path could rewrite, or under a certificate
        # anyone could have presented, it would be theirs to choose.
        if {![Encrypted $S]} {
            Refuse "authentication failed: OAuth discovery needs TLS, and this stream is not encrypted"
        }
        if {[Exception $S]} {
            Refuse "authentication failed: $EXCEPTION_ONLY, and OAuth discovery is not"
        }
        if {[Pinned $S]} {
            variable PINNED_ONLY
            RefusePinned "authentication failed: $PINNED_ONLY, and OAuth discovery is not"
        }
        if {"OAUTHBEARER" ni $offered} {
            # ejabberd: its own X-OAUTH2 and no XEP-0493 discovery. That is
            # an answer too: the host's sign-in goes through ejabberd's
            # authorization page (account.tcl's implicit flow), which the
            # dial reports (PickFailed) before it ends.
            if {"X-OAUTH2" in $offered} {
                return -code error -level 1 -errorcode {TACKY SASL XOAUTH2} \
                    "authentication failed: OAuth discovery complete: the server offers X-OAUTH2 (ejabberd's own OAuth) and no OAUTHBEARER"
            }
            Refuse "authentication failed: the server offers no OAUTHBEARER (XEP-0493)"
        }
        return [dict create mech OAUTHBEARER kind bearer gs2 "" cbtype "" cb "" discover 1]
    }
    if {[Exception $S]} {
        return [SelectBound $offered $creds [Bindable $S] $cbtypes]
    }
    if {[Pinned $S]} {
        return [SelectPinned $offered $creds [Bindable $S] $cbtypes [expr {[Which $S] eq "off"}]]
    }
    return [SelectWith $offered $creds [Encrypted $S] [Bindable $S] $cbtypes]
}

# What the policy would choose for FEATURES (a <stream:features/> node), for
# the suites: the mechanism's name, or "error: REASON".
proc ::tacky::xmpp::session::sasl::Mechanisms {S features} {
    variable NS_SASL
    variable NS_SASL2
    set offer [Child $features authentication $NS_SASL2]
    if {$offer ne ""} {
        set offered [Offered $offer mechanism $NS_SASL2]
        if {[catch {Sasl2Rules $S $offered [CbTypes $features]} why]} { return [list error $why] }
    } else {
        set offered [Offered [Child $features mechanisms $NS_SASL] mechanism $NS_SASL 0]
    }
    if {[catch {Pick $S $offered [CbTypes $features]} pick]} { return [list error $pick] }
    return [dict get $pick mech]
}

# The mechanisms an offer lists: SASL2's trimmed, RFC 6120's as the server
# wrote them, as the Rust session read each -- XEP-0474's hash is over these
# bytes, so a server that pads its names is hashed as it padded them.
proc ::tacky::xmpp::session::sasl::Offered {node tag ns {trim 1}} {
    set out {}
    foreach m [Children $node $tag $ns] {
        set b [dict get $m body]
        lappend out [if {$trim} {string trim $b} else {string cat $b}]
    }
    return $out
}

# The first message of the mechanism PICK: the bytes, with the SCRAM state
# kept for the challenge.
proc ::tacky::xmpp::session::sasl::Initial {S pick} {
    set user [Cfg $S -username]
    switch -- [dict get $pick kind] {
        plain {
            return [encoding convertto utf-8 "\x00$user\x00[Cfg $S -password]"]
        }
        bearer {
            set token [if {[dict exists $pick discover]} {string cat ""} else {OAuth $S}]
            return [BearerInitial [Authzid $user [Cfg $S -domain]] $token]
        }
        xoauth2 {
            return [encoding convertto utf-8 "\x00$user\x00[OAuth $S]"]
        }
        anonymous {
            # RFC 4505's trace token is optional; none is sent.
            return ""
        }
        scram {
            set hash [scram::Hash [dict get $pick mech]]
            set first [scram::ClientFirst $hash [ScramText $S $user] [scram::Nonce] [dict get $pick gs2]]
            Put $S scram [dict create hash $hash clientfirst $first cb [dict get $pick cb] \
                serversig ""]
            Put $S ssdp 1
            return [encoding convertto utf-8 $first]
        }
    }
}

# Record what was chosen, for `status`'s link.
proc ::tacky::xmpp::session::sasl::Note {S mech cbtype sasl2} {
    set auth [Get $S auth]
    dict set auth sasl_mechanism $mech
    set ht {HT-SHA-256-EXPR tls-exporter HT-SHA-256-ENDP tls-server-end-point}
    if {$cbtype eq "" && [dict exists $ht $mech]} { set cbtype [dict get $ht $mech] }
    dict set auth channel_binding $cbtype
    dict set auth sasl2 $sasl2
    Set $S auth $auth
}

# -- the pin (since 1.3.8) -------------------------------------------------------

# A WebSocket the resolver's host-meta fallback put a TCP account on (no
# -url), its TLS this client's own: the XMPP ports blocked on the way (a
# hotel's, an office's network). Such a stream cannot bind (the HTTP
# server's TLS) and ejabberd 26.09 offers no SASL2 there, so the pin a TCP
# sign-in recorded holds as far as the transport can: its mechanism floor
# capped at SCRAM, no SASL2, -PLUS or channel binding asked, and nothing
# recorded from it (the header).
proc ::tacky::xmpp::session::sasl::Fallback {S} {
    return [expr {[Get $S framed] eq "1" && [Cfg $S -url] eq "" && [OwnTls $S]}]
}

# The session's -sasl-pin as a full dict {sasl2 0|1 mechanism ""|plain|scram|plus
# cb ""|tls-server-end-point|tls-exporter ssdp 0|1}, or "" for a dial no pin
# holds: an anonymous one, an OAuth discovery (neither sends a credential).
proc ::tacky::xmpp::session::sasl::Pin {S} {
    if {[Cfg $S -anonymous] || [Cfg $S -oauth-discover]} { return "" }
    return [PinNorm [Cfg $S -sasl-pin]]
}

proc ::tacky::xmpp::session::sasl::PinNorm {pin} {
    set out [dict create sasl2 0 mechanism "" cb "" ssdp 0]
    foreach k {sasl2 mechanism cb ssdp} {
        if {[dict exists $pin $k]} { dict set out $k [dict get $pin $k] }
    }
    foreach k {sasl2 ssdp} {
        dict set out $k [expr {[string is true -strict [dict get $out $k]] ? 1 : 0}]
    }
    if {[string is true -strict [dict getdef $pin nofast 0]]} { dict set out nofast 1 }
    return $out
}

# The union of two pins: each part the stronger of the two. A pin is never
# lowered by what a server offers; only the host lowers one.
proc ::tacky::xmpp::session::sasl::PinMerge {a b} {
    variable PIN_RANK
    variable PIN_CB_RANK
    set a [PinNorm $a]
    set b [PinNorm $b]
    set out $a
    foreach k {sasl2 ssdp} { dict set out $k [expr {max([dict get $a $k], [dict get $b $k])}] }
    if {[dict get $PIN_RANK [dict get $b mechanism]] > [dict get $PIN_RANK [dict get $a mechanism]]} {
        dict set out mechanism [dict get $b mechanism]
    }
    if {[dict get $PIN_CB_RANK [dict get $b cb]] > [dict get $PIN_CB_RANK [dict get $a cb]]} {
        dict set out cb [dict get $b cb]
    }
    if {[dict exists $b nofast]} { dict set out nofast 1 }
    return $out
}

# The strongest mechanism class OFFERED (with CBTYPES) lets this stream
# sign in with a password: plus when it offers -PLUS this stream can bind
# under the types named, scram for unbound SCRAM, plain for PLAIN under
# TLS, "" for none of them. What the pin compares, whatever credential is
# held: an OAuth token or a FAST token goes out on an offer that still
# holds what was reached before, never on one stripped below it.
proc ::tacky::xmpp::session::sasl::OfferClass {S offered cbtypes} {
    if {[OfferCb $S $offered $cbtypes] ne ""} { return plus }
    if {"SCRAM-SHA-256" in $offered || "SCRAM-SHA-1" in $offered} { return scram }
    if {"PLAIN" in $offered && [Encrypted $S]} { return plain }
    return ""
}

# The channel binding -PLUS in OFFERED would bind to on this stream (as
# SelectWith picks it), "" when none is offered or none fits.
proc ::tacky::xmpp::session::sasl::OfferCb {S offered cbtypes} {
    if {![llength [lsearch -all -inline -glob $offered SCRAM-*-PLUS]]} { return "" }
    set b [Bindable $S]
    set exporter [expr {[dict get $b exporter] ne ""}]
    set endPoint [expr {[dict get $b end-point] ne ""}]
    if {$cbtypes eq "absent"} {
        return [expr {$exporter ? "tls-exporter" : ""}]
    }
    if {$exporter && "tls-exporter" in $cbtypes} { return tls-exporter }
    if {$endPoint && "tls-server-end-point" in $cbtypes} { return tls-server-end-point }
    return ""
}

# The pin's check of an offer (OFFERED with CBTYPES, SASL2 when SASL2 is 1),
# before anything is sent, and what the offer reaches, kept for the record
# at the success (PinRecord). 0 when the authentication ended: an offer
# below the pin ends it with the condition `downgrade`.
proc ::tacky::xmpp::session::sasl::PinCheck {S offered cbtypes sasl2} {
    set pin [Pin $S]
    if {$pin eq ""} { Put $S pin_seen ""; return 1 }
    set class [OfferClass $S $offered $cbtypes]
    set cb [OfferCb $S $offered $cbtypes]
    Put $S ssdp_seen 0
    set fallback [Fallback $S]
    if {$fallback} {
        # Held as far as the transport can (Fallback), recorded never.
        Put $S pin_seen ""
    } else {
        Put $S pin_seen [dict create sasl2 $sasl2 mechanism $class cb $cb]
    }
    set why [PinBelow $S $pin $class $cb $fallback]
    if {$why ne ""} {
        PinFail $S $why
        return 0
    }
    return 1
}

# Why an offer reaching the mechanism class CLASS and the binding CB is
# below PIN (a full one), "" when it is not; FALLBACK as Fallback says.
proc ::tacky::xmpp::session::sasl::PinBelow {S pin class cb fallback} {
    variable PIN_RANK
    variable PIN_CB_RANK
    variable DOWNGRADE
    set want [dict get $pin mechanism]
    if {$fallback && $want eq "plus"} { set want scram }
    if {[dict get $PIN_RANK $class] < [dict get $PIN_RANK $want]} {
        set best [expr {$class eq "" ? "nothing it can use" : [PinWord $class]}]
        return "$DOWNGRADE: the best mechanism it offers this stream is $best, where [PinWord $want] was used"
    }
    # The binding pinned, where this stream could compute it again: an
    # end point taken where the exporter was is a weaker binding.
    set pcb [dict get $pin cb]
    if {!$fallback && [dict get $PIN_CB_RANK $cb] < [dict get $PIN_CB_RANK $pcb] && [Binding $S [PinBindingType $pcb]] ne ""} {
        return "$DOWNGRADE: it no longer names the $pcb channel binding"
    }
    return ""
}

# Why the pre-authentication FEATURES offer this stream less than the pin
# says, "" when they do not (or no pin holds, or a fallback's transport
# could not): XEP-0509 pipelining's check (pipelining.tcl) of the offer it kept
# before it signs in from it, and of the server's live one, which the
# pipelined <authenticate/> never answered. Sets nothing.
proc ::tacky::xmpp::session::sasl::PinShort {S features} {
    variable NS_SASL
    variable NS_SASL2
    variable DOWNGRADE
    set pin [Pin $S]
    if {$pin eq "" || [Fallback $S]} { return "" }
    set offer [Child $features authentication $NS_SASL2]
    if {$offer eq ""} {
        if {[dict get $pin sasl2] && [Which $S] ne "off"} {
            return "$DOWNGRADE: it offers no SASL2 (XEP-0388), which this account signed in with"
        }
        set offered [Offered [Child $features mechanisms $NS_SASL] mechanism $NS_SASL 0]
    } else {
        set offered [Offered $offer mechanism $NS_SASL2]
    }
    set cbtypes [CbTypes $features]
    return [PinBelow $S $pin [OfferClass $S $offered $cbtypes] [OfferCb $S $offered $cbtypes] 0]
}

proc ::tacky::xmpp::session::sasl::PinWord {class} {
    return [dict get {plain PLAIN scram SCRAM plus "channel-bound SCRAM (-PLUS)"} $class]
}

# tacky::core::stream binding's word for an XEP-0440 type.
proc ::tacky::xmpp::session::sasl::PinBindingType {cb} {
    return [dict get {tls-exporter exporter tls-server-end-point end-point} $cb]
}

proc ::tacky::xmpp::session::sasl::PinFail {S why {sent 0}} {
    set what [expr {$sent ? "nothing more is sent" : "nothing was sent"}]
    Fail $S "authentication failed: $why; this may be an attack on the connection, and $what" downgrade
}

# The success: what this sign-in reached joins the pin. A pin that grew is
# the session's from now on (its own redials) and goes to the host as
# `sasl_pin`, for the account's row.
proc ::tacky::xmpp::session::sasl::PinRecord {S} {
    set seen [Take $S pin_seen]
    if {$seen eq "" || [Pin $S] eq ""} return
    dict set seen ssdp [Take $S ssdp_seen 0]
    set old [PinNorm [Cfg $S -sasl-pin]]
    set new [PinMerge $old $seen]
    if {$new eq $old && [Cfg $S -sasl-pin] ne ""} return
    Dset $S config -sasl-pin $new
    session::Emit $S [dict create type sasl_pin pin $new]
}

# The server took the FAST token and did not prove it knows it: kept with
# the pin (the header's `nofast`), so that neither this session nor the
# account's next ones show or ask for a token there. Who answered may have
# been anyone, so what signs in next is held to the pin; an account with
# none is held to SCRAM (never PLAIN on the strength of this).
proc ::tacky::xmpp::session::sasl::PinNoFast {S} {
    set pin [PinMerge [Cfg $S -sasl-pin] {nofast 1}]
    if {[dict get $pin mechanism] eq ""} { dict set pin mechanism scram }
    Dset $S config -sasl-pin $pin
    session::Emit $S [dict create type sasl_pin pin $pin]
}

# -- the start ---------------------------------------------------------------

# The pre-authentication FEATURES: SASL2 when offered, else RFC 6120 SASL
# (`phase sasl`, the host's `authenticating`, once a mechanism is chosen). 0
# when they offer neither, for the caller to hand them over (bare mode) or
# end the stream (a client that cannot authenticate is not given a session).
proc ::tacky::xmpp::session::sasl::Begin {S features} {
    variable NS_SASL
    variable NS_SASL2
    set dead [Take $S oauth_dead]
    Set $S sasl [dict create mech "" kind "" sasl2 0 offer "" offered {} cbtypes absent \
        ssdp 0 scram "" bearer "" upgrades {} task "" verified 0 done 0 \
        oauth_dead $dead]
    variable NS_POW
    set offer [Child $features authentication $NS_SASL2]
    # The proof of work an anonymous session is asked for (the header).
    Put $S pow [Child $features pow $NS_POW]
    Put $S pow_sent 0
    # An anonymous session takes SASL2 (with Bind 2, never FAST) only from
    # an offer that lists ANONYMOUS: ejabberd 26.09 offers SASL2 only to a
    # stream whose header names a user (an anonymous one names none) and
    # lists ANONYMOUS under <mechanisms/> alone, so RFC 6120 SASL and the
    # bind after the restart stay its way in there. An offer without
    # ANONYMOUS beside a <mechanisms/> is left for that one; with nothing
    # else offered, SASL2 is where the session says no-anonymous.
    if {[Cfg $S -anonymous] && $offer ne ""
            && "ANONYMOUS" ni [Offered $offer mechanism $NS_SASL2]
            && [Child $features mechanisms $NS_SASL] ne ""} {
        set offer ""
    }
    switch -- [Which $S] {
        off {
            if {$offer ne "" && [Child $features mechanisms $NS_SASL] eq ""} {
                Fail $S "authentication failed: the server offers only SASL2 (XEP-0388), and this account signs in with RFC 6120 SASL (its modern sign-in protocol is off)" \
                    sasl2-only
                return 1
            }
            set offer ""
        }
        require {
            if {$offer eq ""} {
                Fail $S "authentication failed: the server offers no SASL2 (XEP-0388), which this account requires; nothing was sent" \
                    sasl2-required
                return 1
            }
        }
    }
    # The pin (the header): an account that signed in over SASL2 before is
    # not moved off it by an offer without it, `off` aside (the host's
    # explicit word, which lowered the pin).
    if {$offer eq "" && [Which $S] ne "off" && ![Fallback $S]} {
        set pin [Pin $S]
        if {$pin ne "" && [dict get $pin sasl2]} {
            variable DOWNGRADE
            PinFail $S "$DOWNGRADE: it offers no SASL2 (XEP-0388), which this account signed in with"
            return 1
        }
    }
    set cbtypes [CbTypes $features]
    Put $S cbtypes $cbtypes
    # No restart follows a SASL2 sign-in: what else these offer stays the
    # stream's (bind.tcl).
    Set $S carried [expr {$offer eq "" ? {} : [bind::Carried $features]}]
    if {$offer ne ""} {
        Start2 $S $offer 1
        return 1
    }
    set mechs [Child $features mechanisms $NS_SASL]
    if {$mechs eq ""} { return 0 }
    Start $S [Offered $mechs mechanism $NS_SASL 0]
    return 1
}

# The SASL this dial signs in with: the session's -sasl2, `auto` for an
# anonymous or OAuth-discovery dial, and `require` as `auto` on a WebSocket
# stream the account was configured with (-url) or whose TLS is not this
# client's (the browser's), never on one the resolver's host-meta fallback
# moved a TCP account to (the header).
proc ::tacky::xmpp::session::sasl::Which {S} {
    if {[Cfg $S -anonymous] || [Cfg $S -oauth-discover]} { return auto }
    set which [Cfg $S -sasl2]
    if {$which eq "require" && [Get $S framed] eq "1" && ([Cfg $S -url] ne "" || ![OwnTls $S])} {
        return auto
    }
    return $which
}

# Answer an RFC 6120 <mechanisms/> offer with one <auth/>.
proc ::tacky::xmpp::session::sasl::Start {S offered} {
    variable NS_SASL
    Put $S sasl2 0
    Put $S offered $offered
    if {[Get $S framed] eq "1" && [Get $S ws_unbound ""] ne ""} {
        set offered [lsearch -all -inline -not -glob $offered *-PLUS]
    }
    # The pin first: an offer below what the account signed in with is said as
    # that, and no host is told to ask for a password on such a stream.
    if {![PinCheck $S $offered [Take $S cbtypes absent] 0]} return
    # A device linked by a FAST token holds nothing RFC 6120 SASL can
    # present, whether the account's -sasl2 or the server's offer left SASL2
    # out: say so rather than run SCRAM with an empty password to a
    # not-authorized, which reads as a wrong password. An account with no
    # credential at all ends as it does over SASL2 (Start2).
    if {![Cfg $S -anonymous] && ![Cfg $S -oauth-discover]
            && [Cfg $S -password] eq "" && [OAuth $S] eq ""} {
        if {[fast::Held $S] eq ""} {
            Fail $S "authentication failed: no password and no FAST token"
        } elseif {[Which $S] eq "off"} {
            Fail $S "authentication failed: this account holds a FAST token alone, which needs SASL2 (XEP-0388), and signs in with RFC 6120 SASL (its modern sign-in protocol is off)" \
                token-unusable
        } else {
            Unusable $S "authentication failed: this account holds a FAST token alone, which needs SASL2 (XEP-0388), and the server offers none; nothing was sent"
        }
        return
    }
    if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick popts]} {
        PickFailed $S $pick $popts
        return
    }
    # Authenticating from the moment a mechanism is chosen: a refusal by the
    # policy says no such state, as in the Rust session.
    stream::Phase $S sasl
    if {[dict get $pick kind] eq "anonymous" && [Take $S pow] ne ""} {
        PowBegin $S $pick
        return
    }
    set initial [Initial $S $pick]
    Begun $S $pick
    Note $S [dict get $pick mech] [dict get $pick cbtype] 0
    session::Send $S [E auth $NS_SASL [dict create mechanism [dict get $pick mech]] {} [Response $initial]]
}

# -- proof of work before an anonymous session (the header) -----------------

# {PREFIX SUFFIX} of a <pow/> node, or an error saying why not.
proc ::tacky::xmpp::session::sasl::PowLabel {S node} {
    set attrs [dict get $node attrs]
    set algo [string tolower [dict getdef $attrs algo sha-256]]
    if {$algo ne "sha-256"} {
        error "the server's proof of work is $algo, which this client cannot solve"
    }
    if {![dict exists $attrs prefix] || [dict get $attrs prefix] eq ""} {
        error "the server's proof of work names no prefix"
    }
    return [list [dict get $attrs prefix] [string trim [dict get $node body]]]
}

proc ::tacky::xmpp::session::sasl::PowBegin {S pick} {
    variable POW_DEADLINE_MS
    variable POW_PROGRESS_MS
    if {[catch {PowLabel $S [Take $S pow]} parts]} {
        Fail $S "authentication failed: $parts" pow-required
        return
    }
    lassign $parts prefix suffix
    if {[info commands ::tacky::hashcash::solve] eq ""} {
        Fail $S "authentication failed: the server asks for a proof of work and no solver is loaded" pow-required
        return
    }
    variable POW_MAX_DIGITS
    set why [::tacky::hashcash::problem $suffix $prefix]
    if {$why eq "" && [string length $suffix] > $POW_MAX_DIGITS} {
        set why "too hard: [string length $suffix] hex digits, at most $POW_MAX_DIGITS for a login"
    }
    if {$why ne ""} {
        Fail $S "authentication failed: the server's proof of work is $why" pow-required
        return
    }
    Begun $S $pick
    Note $S ANONYMOUS "" [Take $S sasl2 0]
    # The connect watchdog waits for the solve (its own deadline bounds it).
    liveness::P $S dial_deadline ""
    set gen [Get $S generation]
    set n [string length $suffix]
    set started [tacky::clock milliseconds]
    Put $S pow_started $started
    set token [::tacky::hashcash::solve $prefix $suffix $POW_DEADLINE_MS \
        [list ::tacky::xmpp::session::sasl::PowSolved $S $gen $prefix $suffix $n] \
        [list ::tacky::xmpp::session::sasl::PowFailed $S $gen $n] \
        [list ::tacky::xmpp::session::sasl::PowProgress $S $gen $n $started] $POW_PROGRESS_MS]
    Put $S pow_token $token
    Log $S "the server asks for a proof of work ($n hex digits); solving it"
    session::Emit $S [dict create type pow state solving difficulty $n tries 0 elapsed_ms 0]
}

# The token's callbacks: for this session's dial still, else nothing.
proc ::tacky::xmpp::session::sasl::PowLive {S gen} {
    if {![Exists $S] || [Get $S generation] != $gen || [Get $S stream] eq ""} { return 0 }
    return [expr {[Take $S pow_token] ne ""}]
}

proc ::tacky::xmpp::session::sasl::PowProgress {S gen n started tries} {
    if {![PowLive $S $gen]} return
    session::Emit $S [dict create type pow state progress difficulty $n tries $tries \
        elapsed_ms [expr {[tacky::clock milliseconds] - $started}]]
}

proc ::tacky::xmpp::session::sasl::PowSolved {S gen prefix suffix n solution} {
    variable NS_SASL
    if {![PowLive $S $gen]} return
    Put $S pow_token ""
    set counter [string range $solution [string length $prefix] end]
    set elapsed [expr {[tacky::clock milliseconds] - [Take $S pow_started 0]}]
    Log $S "proof of work solved in ${elapsed}ms"
    set tries [expr {[string is entier -strict $counter] ? $counter + 1 : 0}]
    session::Emit $S [dict create type pow state solved difficulty $n tries $tries elapsed_ms $elapsed]
    set ct [dict get [Get $S config] -connect-timeout]
    liveness::P $S dial_deadline [expr {$ct > 0 ? [tacky::core::stream now] + $ct : ""}]
    Put $S pow_sent 1
    set trace [encoding convertto utf-8 "pow:$prefix:$suffix:$counter"]
    if {[Take $S sasl2 0]} {
        Authenticate2 $S [Take $S offer] [dict create mech ANONYMOUS kind anonymous gs2 "" cbtype "" cb ""] \
            $trace "" {}
        return
    }
    session::Send $S [E auth $NS_SASL [dict create mechanism ANONYMOUS] {} [Response $trace]]
}

proc ::tacky::xmpp::session::sasl::PowFailed {S gen n why} {
    if {![PowLive $S $gen]} return
    Put $S pow_token ""
    lassign $why kind detail
    set text [expr {$kind eq "deadline"
        ? "the server's proof of work was not solved within $detail seconds"
        : "the server's proof of work is malformed: $detail"}]
    session::Emit $S [dict create type pow state failed difficulty $n tries 0 \
        elapsed_ms [expr {[tacky::clock milliseconds] - [Take $S pow_started 0]}]]
    Fail $S "authentication failed: $text" pow-required
}

# A solve under way stops: the stream it was for has ended.
proc ::tacky::xmpp::session::sasl::PowCancel {S} {
    if {![Exists $S]} return
    set token [Take $S pow_token]
    if {$token eq ""} return
    Put $S pow_token ""
    catch {::tacky::hashcash::cancel $token}
}

# An initial response as RFC 6120 6.4.2 writes it in <auth/>: base64, and
# "=" for an empty one (no text at all would mean no initial response, and
# the server would answer with an empty challenge first). XEP-0388 has no
# such case: an <initial-response/> with no text is the empty one
# (Authenticate2), and "=" is refused as badly encoded (Openfire).
proc ::tacky::xmpp::session::sasl::Response {bytes} {
    if {$bytes eq ""} { return = }
    return [B64 $bytes]
}

proc ::tacky::xmpp::session::sasl::Begun {S pick} {
    # The words of a refusal another mechanism follows are not this one's.
    Set $S auth_text ""
    Put $S mech [dict get $pick mech]
    Put $S kind [dict get $pick kind]
    Put $S discover [dict exists $pick discover]
    Put $S bearer [dict create errored 0 status "" discovered 0]
    Put $S verified 0
    if {[dict get $pick kind] ne "scram"} { Put $S ssdp 0 }
}

# Answer a SASL2 <authentication/> OFFER with one <authenticate/>.
# ALLOWTOKEN is 0 on the retry after a refused FAST token, so the same token
# is not presented twice.
proc ::tacky::xmpp::session::sasl::Start2 {S offer allowToken} {
    variable NS_SASL2
    variable NS_FAST
    variable NS_SM
    variable NS_UPGRADE
    variable UPGRADES
    Put $S sasl2 1
    Put $S offer $offer
    Put $S upgrades {}
    Put $S task ""
    set offered [Offered $offer mechanism $NS_SASL2]
    Put $S offered $offered
    if {[catch {Sasl2Rules $S $offered [Take $S cbtypes absent]} why]} {
        Fail $S $why
        return
    }

    if {[Cfg $S -oauth-discover]} {
        # Nothing but the empty token: no user agent to key a FAST token on,
        # no bind and no resume id, since this stream never signs in.
        if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick popts]} {
            PickFailed $S $pick $popts
            return
        }
        stream::Phase $S sasl
        set initial [Initial $S $pick]
        Begun $S $pick
        Note $S OAUTHBEARER "" 1
        session::Send $S [E authenticate $NS_SASL2 {mechanism OAUTHBEARER} \
            [list [E initial-response $NS_SASL2 {} {} [B64 $initial]]]]
        return
    }
    if {![PinCheck $S $offered [Take $S cbtypes absent] 1]} return

    set inline [Child $offer inline $NS_SASL2]
    set fastMechs [fast::Mechanisms $offer]
    # The token first: that is what it is for.
    set token ""
    set anonymous [Cfg $S -anonymous]
    if {$allowToken && !$anonymous} { set token [fast::Present $S $fastMechs] }
    set pick ""
    if {$anonymous} {
        Dset $S fast presented ""
        if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick popts]} {
            PickFailed $S $pick $popts
            return
        }
        # The proof of work first, as over RFC 6120 SASL: the
        # <authenticate/> goes out when it is solved (PowSolved).
        if {[Take $S pow] ne ""} {
            stream::Phase $S sasl
            PowBegin $S $pick
            return
        }
        set initial [Initial $S $pick]
    } elseif {$token ne ""} {
        set m [dict get $token mechanism]
        set pick [dict create mech $m kind ht gs2 "" cbtype "" cb [dict get $token cb]]
        set initial [fast::Proof $S $token]
    } else {
        Dset $S fast presented ""
        set password [Cfg $S -password]
        if {$password eq "" && [OAuth $S] eq ""} {
            # A device signed in from a QR code has a token and nothing else:
            # say why it cannot be used rather than run SCRAM with an empty
            # password to a not-authorized.
            set held [fast::Held $S]
            if {$held ne "" && !$allowToken} {
                Fail $S "authentication failed: the FAST token for $held was refused and no password is held"
            } elseif {$held ne ""} {
                Unusable $S "authentication failed: the FAST token needs $held, which this stream cannot offer, and no password is held"
            } else {
                Fail $S "authentication failed: no password and no FAST token"
            }
            return
        }
        if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick popts]} {
            PickFailed $S $pick $popts
            return
        }
        set initial [Initial $S $pick]
    }
    stream::Phase $S sasl
    Begun $S $pick
    Authenticate2 $S $offer $pick $initial $token $fastMechs
}

# The <authenticate/> of the mechanism PICK with its first message INITIAL
# (the token TOKEN's proof for an HT one, "" when none is presented) and
# what goes inline with it, answering OFFER (FASTMECHS its XEP-0484
# mechanisms). An anonymous session's carries the trace (the proof of
# work's, or none) as its initial response, a user agent naming no device
# under a fresh id, and the bind; never a FAST token, a token request, an
# upgrade or a resume.
proc ::tacky::xmpp::session::sasl::Authenticate2 {S offer pick initial token fastMechs} {
    variable NS_SASL2
    variable NS_FAST
    variable NS_SM
    variable NS_UPGRADE
    variable UPGRADES
    set anonymous [Cfg $S -anonymous]
    set inline [Child $offer inline $NS_SASL2]
    set name [dict get $pick mech]

    # Ask for a token on every password or OAuth login the server can issue
    # one for, and on a token login only when the host wants this one
    # invalidated, or (since 1.3.8) when the token is HT-SHA-256-NONE: its
    # proof is the same bytes at every sign-in (no channel binding, and
    # XEP-0484's count is outside the HMAC), so it is rotated at each use,
    # and the new one is the most strongly bound this stream can honour
    # (fast::Request: -EXPR or -ENDP where offered). Rotation is otherwise
    # the server's call (XEP-0484 §3.3).
    set requested ""
    Dset $S fast requested ""
    if {!$anonymous && [llength $fastMechs] && ($token eq "" || [dict get $token invalidate]
            || [dict get $token mechanism] eq $::tacky::xmpp::session::fast::NONE)} {
        set requested [fast::Request $S $fastMechs]
    }

    set kids {}
    if {$initial ne "" || $anonymous} {
        lappend kids [E initial-response $NS_SASL2 {} {} [B64 $initial]]
    }
    # A check of the password (-check-only) asks for the answer alone: no
    # user agent, whose id a server keeps as a device of the account, no
    # token, no upgrade of the hashes it keeps, nothing resumed or bound.
    if {[Cfg $S -check-only]} {
        Note $S $name [dict get $pick cbtype] 1
        session::Send $S [E authenticate $NS_SASL2 [dict create mechanism $name] $kids]
        return
    }
    set ua [list [E software $NS_SASL2 {} {} [bind::Software $S]]]
    if {[Cfg $S -device-name] ne "" && !$anonymous} {
        lappend ua [E device $NS_SASL2 {} {} [Cfg $S -device-name]]
    }
    # A guest's id is new at every sign-in: the device's own would tie
    # its throwaway JIDs together on the server.
    set uaid [expr {$anonymous ? [RandomUuid] : [UserAgent $S]}]
    lappend kids [E user-agent $NS_SASL2 [dict create id $uaid] $ua]
    # Resume and bind together: the server resumes if it can and binds
    # afresh if it cannot (XEP-0386 §3.3). A resume the offer has no room
    # for (no inline <sm/>) waits for the post-authentication features.
    # Inline, the id goes before the server has proved itself, whatever the
    # mechanism (its proof is in the <success/>): no credential, a server
    # resuming only the session of the account just authenticated
    # (stream.tcl's resume comment), and one round trip saved on every
    # reconnect, which is what SASL2's inline resume is for.
    # An anonymous sign-in is a new user, with nothing to resume (sm.tcl).
    if {!$anonymous && [Child $inline sm $NS_SM] ne "" && [sm::Resumable $S]} {
        set resume [sm::Request $S]
        if {$resume ne ""} { lappend kids $resume }
    }
    set bind [bind::Request $S $offer]
    if {$bind ne ""} { lappend kids $bind }
    if {$token ne ""} {
        set a [dict create count [dict get $token count]]
        if {[dict get $token invalidate]} { dict set a invalidate true }
        lappend kids [E fast $NS_FAST $a]
    }
    if {$requested ne ""} {
        lappend kids [E request-token $NS_FAST [dict create mechanism $requested]]
    }
    # XEP-0480: with the password in hand, let the server keep the hashes it
    # offers to upgrade to. Never on a token login (no password to derive
    # from) or an OAuth one (which does not prove the password).
    if {!$anonymous && $token eq "" && [Cfg $S -password] ne "" && $name ni {OAUTHBEARER X-OAUTH2}} {
        set asked {}
        foreach u [Children $offer upgrade $NS_UPGRADE] {
            set u [string trim [dict get $u body]]
            if {$u in $UPGRADES && $u ni $asked} {
                lappend kids [E upgrade $NS_UPGRADE {} {} $u]
                lappend asked $u
            }
        }
        Put $S upgrades $asked
    }

    # XEP-0509: a pipelined attempt names the config version it assumed.
    set cv [iap::Carried $S]
    if {$cv ne ""} { lappend kids $cv }

    Note $S $name [dict get $pick cbtype] 1
    Dset $S auth fast [expr {!$anonymous && ([llength $fastMechs] || $token ne "")}]
    session::Send $S [E authenticate $NS_SASL2 [dict create mechanism $name] $kids]
    if {$token ne ""} { fast::Used $S }
}

# The XEP-0388 <user-agent id/>: the host's UUID, or one derived from the
# account and resource over SHA-256. The XEP says the id MUST be a UUID
# v4, and MongooseIM holds it to that: an id of any other version is a
# policy-violation stream error at <authenticate/>. So the derived id
# carries version 4 (random-looking bytes, which a digest's are); a FAST
# token a server keyed on an older derived id is refused once and the
# password signs in again.
# A random UUID v4 (RFC 9562), for an anonymous session's <user-agent/>.
proc ::tacky::xmpp::session::sasl::RandomUuid {} {
    binary scan [tacky::crypto::random 16] cu* b
    lset b 6 [expr {([lindex $b 6] & 0x0f) | 0x40}]
    lset b 8 [expr {([lindex $b 8] & 0x3f) | 0x80}]
    set hex [binary encode hex [binary format cu* $b]]
    return [join [list [string range $hex 0 7] [string range $hex 8 11] [string range $hex 12 15] \
        [string range $hex 16 19] [string range $hex 20 31]] -]
}

proc ::tacky::xmpp::session::sasl::UserAgent {S} {
    set id [Cfg $S -user-agent-id]
    if {$id ne ""} { return $id }
    set seed "tacky-xmpp user-agent\x00[Cfg $S -username]@[Cfg $S -domain]/[Cfg $S -resource]"
    binary scan [string range [tacky::crypto::digest sha-256 [encoding convertto utf-8 $seed]] 0 15] cu* b
    lset b 6 [expr {([lindex $b 6] & 0x0f) | 0x40}]
    lset b 8 [expr {([lindex $b 8] & 0x3f) | 0x80}]
    set hex [binary encode hex [binary format cu* $b]]
    return [join [list [string range $hex 0 7] [string range $hex 8 11] [string range $hex 12 15] \
        [string range $hex 16 19] [string range $hex 20 31]] -]
}

# -- what the server says -----------------------------------------------------

# An element during `phase sasl`: 1 when it was this file's.
proc ::tacky::xmpp::session::sasl::Handle {S node} {
    variable NS_SASL
    variable NS_SASL2
    variable NS_STREAM
    set tag [dict get $node tag]
    set ns [dict get $node ns]
    if {$tag eq "features" && $ns eq $NS_STREAM} {
        if {![Take $S done 0]} {
            # XEP-0509: the features behind a pipelined <authenticate/>.
            if {[iap::Pipelining $S] || [Dget $S iap retry 0]} {
                iap::Features $S $node
                return 1
            }
            return 0
        }
        PostAuth $S $node
        return 1
    }
    if {$ns eq $NS_SASL2 && [Take $S sasl2 0]} {
        switch -- $tag {
            challenge    { Challenge $S $node $NS_SASL2 }
            success      { Success2 $S $node }
            failure      { Failure2 $S $node }
            continue     { Continue $S $node }
            task-data    { TaskData $S $node }
            default      { return 0 }
        }
        return 1
    }
    if {$ns eq $NS_SASL && ![Take $S sasl2 0]} {
        switch -- $tag {
            challenge { Challenge $S $node $NS_SASL }
            success   { Success $S $node }
            failure   { Failure $S $node }
            default   { return 0 }
        }
        return 1
    }
    return 0
}

# The post-authentication features, after an RFC 6120 restart or a SASL2
# <success/> that bound nothing: the resume the offer had no room for, else
# the bind.
proc ::tacky::xmpp::session::sasl::PostAuth {S features} {
    variable NS_SM
    Set $S features $features
    Set $S provisional 0
    stream::Limits $S $features
    csi::Learn $S
    if {[sm::Resumable $S] && [Child $features sm $NS_SM] ne ""} {
        sm::Begin $S
        return
    }
    bind::Begin $S $features
}

# A challenge: SCRAM's server-first (checked first), RFC 7628's error report,
# or a SCRAM server-final some servers send as a challenge.
proc ::tacky::xmpp::session::sasl::Challenge {S node ns} {
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no mechanism in progress"
        return
    }
    if {[catch {Unb64 [dict get $node body]} data]} {
        Fail $S "authentication failed: bad base64 challenge"
        return
    }
    switch -- [Take $S kind] {
        scram {
            if {[catch {encoding convertfrom -profile strict utf-8 $data} text]} {
                Fail $S "authentication failed: the SCRAM challenge is not UTF-8"
                return
            }
            set sc [Take $S scram]
            if {[dict get $sc serversig] ne ""} {
                # The server-final as a challenge: proved here, answered empty.
                if {![scram::Verify $text [dict get $sc serversig]]} {
                    Fail $S "authentication failed: server signature rejected"
                    return
                }
                Put $S verified 1
                set response ""
            } else {
                if {![CheckServerFirst $S $text]} return
                set k [list [dict get $sc hash] [scram::Salt $text] [scram::Iterations $text] [Get $S scram_raw 0]]
                set cache [Get $S scramkeys]
                set keys [expr {[dict exists $cache $k] ? [dict get $cache $k] : {}}]
                if {[catch {scram::ClientFinal [dict get $sc hash] [ScramText $S [Cfg $S -password]] \
                        [dict get $sc clientfirst] $text [dict get $sc cb] $keys} result]} {
                    Fail $S "authentication failed: $result"
                    return
                }
                lassign $result final sig keys
                KeepKeys $S $k $keys
                dict set sc serversig $sig
                Put $S scram $sc
                set response [encoding convertto utf-8 $final]
            }
        }
        bearer {
            OAuthChallenge $S $data
            # RFC 7628 §3.2.3: a lone ^A ends the exchange, the failure follows.
            set response "\x01"
        }
        default {
            Fail $S "authentication failed: the server sent a challenge [Take $S mech] has no answer for"
            return
        }
    }
    session::Send $S [E response $ns {} {} [B64 $response]]
}

# The derived SCRAM keys under {hash salt iterations}, sixteen sets at most,
# the oldest dropped: one account has one salt per mechanism.
proc ::tacky::xmpp::session::sasl::KeepKeys {S k keys} {
    set cache [Get $S scramkeys]
    if {[dict exists $cache $k]} return
    if {[dict size $cache] >= 16} { set cache [dict remove $cache [lindex [dict keys $cache] 0]] }
    dict set cache $k $keys
    Set $S scramkeys $cache
}

# The password changed: what was derived from the old one goes, and so
# does the word that it signs in unprepared (ScramText).
proc ::tacky::xmpp::session::sasl::ForgetKeys {S} {
    Set $S scramkeys {}
    Set $S scram_raw 0
    Set $S scram_raw_trial 0
    Set $S ws_unbound ""
}

# The raw retry's word, unless a Ready bore it out: dropped when the dial
# that tried it ends short of Ready (refused both ways, or cut) and when
# the host dials, so one refusal for another reason does not leave every
# later dial hashing the raw bytes.
proc ::tacky::xmpp::session::sasl::RawUnborne {S} {
    if {[Get $S scram_raw_trial 0]} {
        Set $S scram_raw 0
        Set $S scram_raw_trial 0
    }
    if {[Get $S ws_unbound ""] eq "trial"} { Set $S ws_unbound "" }
}

# RFC 5802 §2.2 / RFC 7677: SCRAM hashes Normalize(password), the RFC 4013
# SASLprep of it as a query string, and the client SHOULD prepare the
# username it sends in n= the same way: unprepared, a password with a
# no-break space, a soft hyphen, a ligature, a fullwidth or decomposed
# character would fail every SCRAM sign-in to a server that stored the
# prepared form (Prosody, ejabberd), and on a -PLUS-only server there
# is no PLAIN to fall back to. The text SCRAM uses for TEXT: prepared
# (tacky::core::text::saslprep, Rust: stringprep's tables and NFKC), or TEXT
# itself when SASLprep refuses it (prohibited output, a bidirectional
# violation: the raw text, which a server that prepared
# nothing may hold), or when this session's `scram_raw` says the account
# signs in with its raw bytes. Printable ASCII is the same either way.
proc ::tacky::xmpp::session::sasl::ScramText {S text} {
    if {[Get $S scram_raw 0]} { return $text }
    return [Prepared $text]
}

proc ::tacky::xmpp::session::sasl::Prepared {text} {
    if {[regexp {^[\x20-\x7e]*$} $text]} { return $text }
    if {[catch {tacky::core::text::saslprep $text} prepared]} { return $text }
    return $prepared
}

# A SCRAM sign-in refused with not-authorized: when what was prepared
# differs from the raw password or username, and the raw bytes were not
# tried yet, the account may be one that signed in before SASLprep (a
# server that stored the unprepared form): 1, the session's word set to the
# raw bytes, for the caller to try once more on the same stream (RFC 6120
# §6.4.5 lets a client retry). The word stays for the session's later dials
# once that dial reaches Ready (session.tcl), and goes when it does not
# (RawUnborne); a password change drops it (ForgetKeys).
proc ::tacky::xmpp::session::sasl::RawRetry {S kind cond} {
    if {$kind ne "scram" || $cond ne "not-authorized" || [Get $S scram_raw 0]} { return 0 }
    set pw [Cfg $S -password]
    set user [Cfg $S -username]
    if {[Prepared $pw] eq $pw && [Prepared $user] eq $user} { return 0 }
    Set $S scram_raw 1
    Set $S scram_raw_trial 1
    Log $S "SCRAM refused with the SASLprepped credentials; trying once more with them as they are"
    return 1
}

# -PLUS refused with not-authorized on a WebSocket: Openfire 5.1 offers it
# there and has no binding to compare with (mended in its main, OF-2535), so
# the right password fails. 1: once more on the same stream without -PLUS.
# Nothing is given up by it: a WebSocket that offers no -PLUS is signed in to
# unbound anyway (`n`, the header), so whoever could make -PLUS fail could
# have left it out. An account pinned to -PLUS is held to it, and so is a
# certificate the rules want bound. Kept for the session once a Ready bore it
# out, as the raw retry's word is (RawUnborne): `ws_unbound` "", trial or 1.
proc ::tacky::xmpp::session::sasl::UnboundRetry {S kind cond} {
    if {$kind ne "scram" || $cond ne "not-authorized" || [Get $S framed] ne "1" || [Get $S ws_unbound ""] ne ""
            || ![string match *-PLUS [dict getdef [Get $S auth] sasl_mechanism ""]]
            || ![llength [lsearch -all -inline -regexp [Take $S offered] {^SCRAM-SHA-(1|256)$}]]
            || [Exception $S] || [Pinned $S]} { return 0 }
    set pin [Pin $S]
    if {$pin ne "" && [dict get $pin mechanism] eq "plus" && ![Fallback $S]} { return 0 }
    Set $S ws_unbound trial
    Log $S "channel-bound SCRAM refused on a WebSocket; trying once more unbound"
    return 1
}

# The first SCRAM challenge: an iteration count this client will spend,
# XEP-0474's hash of the offer and XEP-0515's TLS version, each if the server
# sent one (the version only where this client runs the TLS). 0 when it ended.
proc ::tacky::xmpp::session::sasl::CheckServerFirst {S text} {
    if {![Take $S ssdp 0]} { return 1 }
    Put $S ssdp 0
    set i [scram::Iterations $text]
    if {$i ne "" && ![scram::IterationsOk $i]} {
        Fail $S "authentication failed: the server asks for $i SCRAM iterations; this client spends between 1 and $::tacky::xmpp::session::scram::MAX_ITERATIONS"
        return 0
    }
    variable MIN_ITERATIONS
    if {$i ne "" && $i < $MIN_ITERATIONS} {
        Fail $S "authentication failed: the server asks for $i SCRAM iterations, fewer than $MIN_ITERATIONS (RFC 7677); no proof that cheap to guess the password from is sent"
        return 0
    }
    Put $S scram_iterations $i
    set ssdp 0
    foreach part [split $text ,] {
        if {[string match h=* $part]} {
            set want [B64 [SsdpHash [Take $S mech] [Take $S offered] [Take $S cbtypes absent]]]
            if {[string range $part 2 end] ne $want} {
                Fail $S "authentication failed: SCRAM downgrade protection (XEP-0474): the server saw another mechanism list than this client did" downgrade
                return 0
            }
            set ssdp 1
            break
        }
    }
    # The pin: a server that sent XEP-0474's hash before sends it again.
    set pin [Pin $S]
    variable FALLBACK_SSDP
    if {!$ssdp && $pin ne "" && [dict get $pin ssdp] && ($FALLBACK_SSDP || ![Fallback $S])} {
        variable DOWNGRADE
        Fail $S "authentication failed: $DOWNGRADE: its SCRAM challenge carries no XEP-0474 downgrade protection (h=), which it sent before; this may be an attack on the connection, and no proof was sent" downgrade
        return 0
    }
    Put $S ssdp_seen $ssdp
    if {[Fallback $S]} { Log $S "a WebSocket fallback's SCRAM challenge [expr {$ssdp ? {carries} : {carries no}}] XEP-0474 h=" }
    # A stream whose TLS is the browser's has no version of its own to compare.
    if {[Encrypted $S] && ![OwnTls $S]} { return 1 }
    foreach part [split $text ,] {
        if {[string match t=* $part]} {
            set theirs [string range $part 2 end]
            set ours [TlsVersionHex [Get $S link]]
            if {$theirs ne $ours} {
                set said [expr {[regexp {^[0-9a-f]{4}$} $theirs] ? "TLS version $theirs" : "a TLS version that is not four lowercase hex digits"}]
                set own [expr {$ours eq "" ? "no TLS" : "TLS version $ours"}]
                Fail $S "authentication failed: TLS channel-binding downgrade protection (XEP-0515): the server's end of the connection runs $said, this one $own; something between them terminates TLS" downgrade
                return 0
            }
            break
        }
    }
    return 1
}

# XEP-0515's encoding of the TLS version LINK names (the stream core's
# tls_version): the version number as four lowercase hex digits, "" when the
# stream is not under TLS or names a version this table does not know.
proc ::tacky::xmpp::session::sasl::TlsVersionHex {link} {
    if {![dict exists $link tls_version]} { return "" }
    switch -- [dict get $link tls_version] {
        TLSv1.3 - TLSv1_3 { return 0304 }
        TLSv1.2 - TLSv1_2 { return 0303 }
        TLSv1.1 - TLSv1_1 { return 0302 }
        TLSv1.0 - TLSv1_0 { return 0301 }
        default { return "" }
    }
}

# XEP-0474's hash of an offer under MECHANISM's own hash function.
proc ::tacky::xmpp::session::sasl::SsdpHash {mechanism offered cbtypes} {
    set s [join [lsort $offered] \x1e]
    if {$cbtypes ne "absent"} {
        append s \x1f [join [lsort $cbtypes] \x1e]
    }
    return [tacky::crypto::digest [scram::Hash $mechanism] [encoding convertto utf-8 $s]]
}

# RFC 7628 §3.2.2's error report: its status for the failure it announces,
# and on a discovery dial the provider's URL, which is what the dial is for.
proc ::tacky::xmpp::session::sasl::OAuthChallenge {S data} {
    # The error object is the server's text: one that is not UTF-8 reads as
    # no object at all, and the ^A that ends the exchange goes out anyway.
    if {[catch {encoding convertfrom -profile strict utf-8 $data} text]} { set text "" }
    set c [JsonObject $text]
    set status [dict getdef $c status ""]
    Put $S bearer [dict create errored 1 status $status discovered [Bearer $S discovered]]
    if {![Take $S discover 0]} return
    set url [dict getdef $c openid-configuration ""]
    if {![DiscoveryUrlOk $url]} return
    set scope [dict getdef $c scope ""]
    set b [Take $S bearer]
    dict set b discovered 1
    Put $S bearer $b
    session::Emit $S [dict create type oauth_discovery url $url scope $scope]
}

# The members of RFC 7628's error object as a dict, {} for anything that is
# not a JSON object. tacky::core::json reads it: what a server sends is JSON,
# and reading it is the session's protocol work.
proc ::tacky::xmpp::session::sasl::JsonObject {text} {
    if {[catch {::tacky::core::json::parse $text} d] || [catch {dict size $d}]
            || [string index [string trim $text] 0] ne "\{"} {
        return [dict create]
    }
    return $d
}

# What a discovery challenge may hand the host: https, or http to this
# machine (localhost, [::1], 127.0.0.0/8) -- the host's own rule for what
# it fetches -- and no control character.
proc ::tacky::xmpp::session::sasl::DiscoveryUrlOk {url} {
    if {[regexp {[\x00-\x1f\x7f-\x9f]} $url]} { return 0 }
    set lower [string tolower $url]
    if {[string match https://* $lower]} { return [expr {[string length $lower] > 8}] }
    if {![string match http://* $lower]} { return 0 }
    set auth [lindex [split [string range $lower 7 end] "/?#"] 0]
    set host [lindex [split $auth @] end]
    if {[string index $host 0] eq "\["} {
        set host [string range $host 0 [string first "\]" $host]]
    } else {
        set host [lindex [split $host :] 0]
    }
    return [expr {$host in {localhost {[::1]}}
                  || [regexp {^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$} $host]}]
}

# The proof a <success/> or <continue/> carries for the mechanism under way:
# SCRAM's server signature, HT's responder proof, nothing for PLAIN and the
# bearer mechanisms (TLS proved the server) -- but after RFC 7628's error
# challenge only a failure may follow. 1 when it holds.
proc ::tacky::xmpp::session::sasl::Proved {S data} {
    switch -- [Take $S kind] {
        scram {
            if {[Take $S verified 0]} { return 1 }
            set sig [dict get [Take $S scram] serversig]
            if {$sig eq "" || [catch {encoding convertfrom -profile strict utf-8 $data} text]} { return 0 }
            return [scram::Verify $text $sig]
        }
        ht { return [fast::Check $S $data] }
        bearer { return [expr {![Bearer $S errored]}] }
        default { return 1 }
    }
}

# 1 when this dial only checks the password (-check-only) and the server has
# taken it and proved itself: said, and the stream closed with nothing bound.
proc ::tacky::xmpp::session::sasl::Checked {S} {
    if {![Cfg $S -check-only]} { return 0 }
    Log $S "the server took the password; nothing is bound"
    # Said after the close, which drops the events not delivered yet.
    session::Close $S
    session::Emit $S [dict create type authenticated]
    return 1
}

# RFC 6120 <success/>: the server proved, the stream restarts.
proc ::tacky::xmpp::session::sasl::Success {S node} {
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no mechanism in progress"
        return
    }
    if {[Take $S discover 0]} {
        Fail $S "authentication failed: OAuth discovery: the server accepted an empty token, and this dial does not sign in"
        return
    }
    if {[catch {Unb64 [dict get $node body]} data] || ![Proved $S $data]} {
        Fail $S "authentication failed: server signature rejected"
        return
    }
    Put $S mech ""
    Put $S done 1
    PinRecord $S
    # This stream is over with the <success/> (RFC 6120 6.4.6) and the next
    # one is never opened: no footer to send.
    if {[Cfg $S -check-only]} { Set $S opened 0 }
    if {[Checked $S]} return
    Log $S "authenticated with [Dget $S auth sasl_mechanism]; the stream restarts"
    stream::Restart $S
}

# RFC 6120 <failure/>. A refused OAuth token is followed by the password on
# the same stream (§6.4.5) when there is one.
proc ::tacky::xmpp::session::sasl::Failure {S node} {
    set cond [Condition $node]
    Set $S auth_text [FailureText $node]
    set kind [Take $S kind]
    if {[PowFailure $S $node $cond $kind]} return
    if {[Take $S mech] eq ""} {
        Refused $S $cond
        return
    }
    Put $S mech ""
    if {$kind in {bearer xoauth2}} {
        if {[OAuthFailure $S $cond]} {
            Start $S [Take $S offered]
        }
        return
    }
    if {[UnboundRetry $S $kind $cond] || [RawRetry $S $kind $cond]} {
        Start $S [Take $S offered]
        return
    }
    Refused $S $cond
}

# An anonymous session's proof of work (the header), from a <failure/>
# NODE (RFC 6120's or SASL2's) naming COND to a mechanism of KIND: refused
# after one was sent (not-authorized, or a text naming the proof of work),
# or asked for by the refusal's text; 1 when it ended the authentication so.
# Any other refusal after a solution -- mod_guests' temporary-auth-failure
# "too many guests, try again later", its per-address rate -- is no verdict
# on the proof and takes the usual way (Refused: a passing condition is
# retried).
proc ::tacky::xmpp::session::sasl::PowFailure {S node cond kind} {
    if {$kind ne "anonymous"} { return 0 }
    set t [Child $node text]
    set text [if {$t ne ""} {string trim [dict get $t body]}]
    if {[Take $S pow_sent 0]
            && ($cond eq "not-authorized" || [string match -nocase "*proof of work*" $text])} {
        Put $S mech ""
        Fail $S "authentication failed: the server refused the proof of work ($cond[expr {$text ne "" ? ": $text" : ""}])" pow-rejected
        return 1
    }
    if {[string match -nocase "*proof of work required*" $text]} {
        Put $S mech ""
        Fail $S "authentication failed: the server requires a proof of work ($text)" pow-required
        return 1
    }
    return 0
}

# The <failure/> that ends an OAuth mechanism. On a discovery dial it is the
# end, expected or not. A condition that says the token is bad
# (not-authorized, credentials-expired, or RFC 7628's invalid_token before
# it) makes it dead: reported, forgotten, and 1 when a password is held to
# try next. Any other condition says nothing against the token: kept, and
# the failure is the end. 0 when the attempt has ended.
proc ::tacky::xmpp::session::sasl::OAuthFailure {S cond} {
    set status [Bearer $S status]
    if {[Take $S discover 0]} {
        if {[Bearer $S discovered]} {
            Fail $S "authentication failed: OAuth discovery complete: the server answered $cond" $cond
        } else {
            Fail $S "authentication failed: OAuth discovery failed: the server named no openid-configuration ($cond)" $cond
        }
        return 0
    }
    if {$cond ni {not-authorized credentials-expired} && $status ne "invalid_token"} {
        Refused $S $cond
        return 0
    }
    set reported [if {$cond eq "undefined-condition" && $status ne ""} {string cat $status} else {string cat $cond}]
    Put $S oauth_dead [Cfg $S -oauth-token]
    Log $S "OAuth token refused: $reported"
    session::Emit $S [dict create type oauth_token_rejected condition $reported]
    if {[Cfg $S -password] ne ""} { return 1 }
    Refused $S $cond
    return 0
}

# A SASL2 <failure/>: a refused OAuth token or FAST token is followed by the
# next credential on the same stream, the server still holding its offer.
proc ::tacky::xmpp::session::sasl::Failure2 {S node} {
    # XEP-0509 §4.3: the server's config changed since the version kept;
    # refused without prejudice, and asked again from its features.
    if {[iap::Pipelining $S] && [iap::Mismatch $node]} {
        Put $S mech ""
        iap::Refused $S
        return
    }
    iap::Done $S
    set cond [Condition $node]
    Set $S auth_text [FailureText $node]
    set kind [Take $S kind]
    if {[PowFailure $S $node $cond $kind]} return
    if {[Take $S mech] eq ""} {
        Refused $S $cond
        return
    }
    Put $S mech ""
    if {$kind in {bearer xoauth2}} {
        if {[OAuthFailure $S $cond]} {
            Start2 $S [Take $S offer] 0
        }
        return
    }
    # The password refused behind a refused token before the server asked for
    # its proof (no <challenge/>): MongooseIM (to 6.13.0) answers every further
    # <authenticate/> of such a stream so. It has not looked at the password,
    # so that is no verdict on it: asked once more on a stream of its own, at
    # once, the token gone.
    if {$kind eq "scram" && [Take $S after_token 0] && $cond eq "not-authorized"
            && [dict getdef [Take $S scram] serversig ""] eq "" && [Cfg $S -autoreconnect]} {
        Log $S "the password was refused behind the FAST token and unasked: signing in on a new stream"
        liveness::P $S redial_now 1
        session::End $S transport "authentication failed: $cond" $cond
        return
    }
    if {[RawRetry $S $kind $cond]} {
        Start2 $S [Take $S offer] 0
        return
    }
    if {$kind eq "ht"} {
        set sole [expr {[Cfg $S -password] eq "" && [OAuth $S] eq ""}]
        switch -- [fast::Rejected $S $cond $sole] {
            keep   { Refused $S $cond 0 }
            relink { Fail $S "authentication failed: $cond" $cond 1 }
            end    { Refused $S $cond 0 }
            retry  {
                Put $S after_token 1
                Start2 $S [Take $S offer] 0
            }
        }
        return
    }
    Refused $S $cond
}

# XEP-0388 §2.6.3: the mechanism is done and the server wants a task before
# <success/>. The mechanism's final proof is here and is checked here. The
# one task this client performs is an XEP-0480 SCRAM upgrade it asked for;
# any other is a failed authentication.
proc ::tacky::xmpp::session::sasl::Continue {S node} {
    variable NS_SASL2
    set tasks {}
    set list [Child $node tasks $NS_SASL2]
    foreach t [expr {$list eq "" ? {} : [dict get $list children]}] {
        lappend tasks [string trim [dict get $t body]]
    }
    set task ""
    foreach t $tasks {
        if {$t in [Take $S upgrades]} { set task $t; break }
    }
    if {$task eq ""} {
        set named [if {[llength $tasks]} {join $tasks ", "} else {string cat "(unnamed)"}]
        Fail $S "authentication failed: server requires a SASL2 task this client does not support: $named"
        return
    }
    if {![Take $S verified 0]} {
        set data ""
        set ad [Child $node additional-data $NS_SASL2]
        if {$ad ne "" && [catch {Unb64 [dict get $ad body]} data]} { set data "" }
        if {![Proved $S $data]} {
            Fail $S "authentication failed: server signature rejected"
            return
        }
        Put $S verified 1
    }
    Put $S task $task
    session::Send $S [E next $NS_SASL2 [dict create task $task]]
}

# XEP-0480 §3: the salt and count of the upgrade under way, answered with
# the salted password under them.
proc ::tacky::xmpp::session::sasl::TaskData {S node} {
    variable NS_SASL2
    variable NS_SCRAM_UPGRADE
    set max $::tacky::xmpp::session::scram::MAX_ITERATIONS
    set task [Take $S task]
    if {$task eq ""} {
        Fail $S "authentication failed: task data for no task under way"
        return
    }
    set salt [Child $node salt $NS_SCRAM_UPGRADE]
    if {$salt eq ""} {
        Fail $S "authentication failed: $task: task data without a salt"
        return
    }
    set i ""
    if {[dict exists $salt attrs iterations]} { set i [dict get $salt attrs iterations] }
    if {![regexp {^[0-9]+$} $i] || [scan $i %lld] < 1} {
        Fail $S "authentication failed: $task: no iteration count"
        return
    }
    set i [scan $i %lld]
    if {$i > $max} {
        Fail $S "authentication failed: $task: $i iterations, more than the $max this client spends"
        return
    }
    # The floor (MIN_ITERATIONS), and no fewer than the SCRAM exchange just
    # used: the upgrade's offer is outside XEP-0474's hash, so a relay could
    # ask for a cheap salted password there.
    variable MIN_ITERATIONS
    set used [Take $S scram_iterations]
    if {$i < $MIN_ITERATIONS || ($used ne "" && $i < $used)} {
        set floor [expr {$used ne "" && $used > $MIN_ITERATIONS ? $used : $MIN_ITERATIONS}]
        Fail $S "authentication failed: $task: $i iterations, fewer than $floor; no salted password that cheap to guess from is sent"
        return
    }
    if {[catch {Unb64 [dict get $salt body]} bytes]} {
        Fail $S "authentication failed: $task: bad base64 salt"
        return
    }
    if {$bytes eq ""} {
        Fail $S "authentication failed: $task: an empty salt"
        return
    }
    # One answer per task: a server that sent <task-data/> again (a fresh
    # salt, a million iterations each time) had the PBKDF2 run again on the
    # event loop for every one, until the watchdog fired. The next one finds
    # no task under way and fails the sign-in, and the task leaves the
    # upgrades asked for, so a <continue/> naming it again fails too.
    Put $S task ""
    Put $S upgrades [lsearch -all -inline -not -exact [Take $S upgrades] $task]
    set hash [scram::Hash $task]
    set salted [scram::Salted $hash [ScramText $S [Cfg $S -password]] $bytes $i]
    session::Send $S [E task-data $NS_SASL2 {} [list [E hash $NS_SCRAM_UPGRADE {} {} [B64 $salted]]]]
}

# A SASL2 <success/>: the proof, then what came inline -- the resume or the
# bind (bind.tcl, which says Ready), the token -- and, when it bound
# nothing, the post-authentication features on the same stream.
proc ::tacky::xmpp::session::sasl::Success2 {S node} {
    variable NS_SASL2
    variable NS_FAST
    variable NS_SM
    variable NS_BIND2
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no SASL2 exchange in progress"
        return
    }
    if {[Take $S discover 0]} {
        Fail $S "authentication failed: OAuth discovery: the server accepted an empty token, and this dial does not sign in"
        return
    }
    set data ""
    set ad [Child $node additional-data $NS_SASL2]
    if {$ad ne "" && [catch {Unb64 [dict get $ad body]} data]} { set data "" }
    if {![Take $S verified 0] && ![Proved $S $data]} {
        set reason "authentication failed: server signature rejected"
        if {[Take $S kind] eq "ht" && ([Cfg $S -password] ne "" || [OAuth $S] ne "")} {
            # The token's stream is not signed in, but the account has its
            # password (or OAuth token): the next dial, at once, signs in by
            # that, held to the pin, with no token shown or asked for
            # (fast.tcl's Unproven).
            fast::Unproven $S
            Put $S mech ""
            liveness::P $S redial_now 1
            # A session just bound is closed (the footer): left open, the
            # server holds it for a resume that never comes, online to
            # everybody and taking the account's messages. One resumed is
            # the redial's to resume again.
            if {[Child $node bound $NS_BIND2] ne ""} { Set $S polite_end 1 }
            session::End $S transport $reason
            return
        }
        Fail $S $reason
        return
    }
    Put $S mech ""
    Put $S done 1
    Set $S authenticated 1
    iap::Done $S
    PinRecord $S
    if {[Checked $S]} return
    Log $S "authenticated with [Dget $S auth sasl_mechanism] (SASL2)"
    set token [Child $node token $NS_FAST]
    if {[Child $node resumed $NS_SM] ne "" || [Child $node bound urn:xmpp:bind:0] ne ""} {
        bind::Inline $S $node
    } else {
        # Authenticated, not bound: the post-authentication features follow
        # on the same stream (XEP-0388 §2.6.1), and the RFC 6120 bind (or
        # the resume the offer had no room for) takes it from there. A
        # refused inline resume is reported all the same.
        # A <resume/> that went inline and got no answer was refused all
        # the same: the server signed in without resuming, and the session
        # it held is gone (stream.rs's on_sasl2_success). Its id must not go
        # out again in an RFC 6120 <resume/> behind the features.
        set failed [Child $node failed $NS_SM]
        if {$failed eq "" && [sm::ResumeSent $S]} {
            set failed [E failed $NS_SM]
        }
        if {$failed ne ""} { sm::Inline $S $failed }
    }
    # A sign-in Ready refused (a foreign bound JID) ended the connection:
    # the token in its <success/> is dropped with it, as the Rust session's
    # queued event was, and never reaches the host after its auth_error.
    if {![Get $S conn]} return
    # An anonymous session asked for no token and keeps none, whatever the
    # server put in its <success/>.
    if {[Cfg $S -anonymous]} return
    # A <token/> naming no token is none: a login that presented its token
    # with invalidate is told it is spent all the same.
    if {$token ne "" && [dict exists $token attrs token] && [dict get $token attrs token] ne ""} {
        fast::Issued $S $token
    } else {
        fast::Invalidated $S
    }
}
