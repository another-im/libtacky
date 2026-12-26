# XEP-0484 FAST: the HT-SHA-256-* mechanisms of draft-schmaus-kitten-sasl-ht
# (one HMAC each way), which token a sign-in presents and which mechanism it
# asks a new one for (R6 of the stream-core design), and the lifecycle of the
# tokens the server issues (R7). sasl.tcl calls in here; nothing here writes
# to the stream.
#
# Two tokens are kept apart, as the Rust session kept them:
#
#   stored   the token the host has on disk: the config's -fast-token with
#            -fast-token-mechanism, -fast-token-count, -fast-token-expiry and
#            -fast-token-invalidate. The only one a dial presents.
#   issued   the newest token the server issued that the host has not said it
#            stored (fast_token_stored). Never presented: ejabberd keeps a
#            current and a next token per user agent and retires the current
#            one the first time the next is used, so a redial that presented a
#            token the host had not stored yet retired the only one the host
#            had, and a process killed in between came back with a dead
#            credential (commit 4107db45).
#
# The transitions:
#
#   <token/> in a <success/>   issued := it (count 0), the latest issue
#                              replacing an earlier unacknowledged one; stored
#                              stays and the redials go on presenting it. A
#                              sign-in that presented stored with invalidate
#                              spent it, so the new token is stored at once.
#   Stored S T                 T is issued: stored := issued. Anything else is
#                              stale (since replaced, or stored already) and
#                              changes nothing.
#   Configure S NEW            a configure naming the issued token
#                              acknowledges it; one naming neither token is the
#                              host's own decision (a device linked again) and
#                              drops issued; the same stored token keeps the
#                              higher of the two counts.
#   Used S                     the token presented went out with count N: the
#                              stored token counts on from N (while it is still
#                              that token) and invalidate is asked once only.
#   Rejected S COND SOLE       only not-authorized, credentials-expired and
#                              account-disabled kill a token (Dead). A dead
#                              token that is the account's only credential is
#                              kept and the sign-in ends with relink 1; one
#                              with a password or an OAuth token behind it is
#                              dropped and reported (fast_token_rejected).
#                              Any other condition keeps the token.
#   Unproven S                 the server took the token and did not prove it
#                              knows it (no responder proof, as MongooseIM up
#                              to 6.13.0, or a wrong one): that stream is not
#                              signed in. With a password or an OAuth token
#                              behind it the token is dropped and reported, and
#                              the account's pin says `nofast` (sasl.tcl
#                              PinNoFast): no token is presented or asked for
#                              again until the pin is forgotten. The redial
#                              signs in with the other credential, held to the
#                              pin. As the account's only credential it ends
#                              the sign-in, kept (sasl.tcl Success2).
#
# The `fast` key of the session's state holds {issued TOKEN presented TOKEN
# requested MECH}, a TOKEN being a dict {token mechanism count expiry
# invalidate cb} or "". A token is a credential: it reaches the host in the
# events made for it and nowhere else, never a log line or an error text.

namespace eval ::tacky::xmpp::session::fast {
    namespace path ::tacky::xmpp::session
    variable NONE HT-SHA-256-NONE
    variable EXPR HT-SHA-256-EXPR
    variable ENDP HT-SHA-256-ENDP
    variable NS urn:xmpp:fast:0
}

# The fast dict, made on first use.
proc ::tacky::xmpp::session::fast::Dict {S} {
    if {[catch {Get $S fast} d] || $d eq ""} {
        set d [dict create issued "" presented "" requested ""]
    }
    return $d
}

proc ::tacky::xmpp::session::fast::Put {S key value} {
    set d [Dict $S]
    dict set d $key $value
    Set $S fast $d
}

proc ::tacky::xmpp::session::fast::Opt {cfg key {default ""}} {
    if {[dict exists $cfg $key]} { return [dict get $cfg $key] }
    return $default
}

# The stored token as a dict, "" when the config holds none (a token without
# its mechanism is none: it could not be presented).
proc ::tacky::xmpp::session::fast::StoredOf {cfg} {
    set token [Opt $cfg -fast-token]
    set mechanism [Opt $cfg -fast-token-mechanism]
    if {$token eq "" || $mechanism eq ""} { return "" }
    return [dict create token $token mechanism $mechanism \
        count [Opt $cfg -fast-token-count] expiry [Opt $cfg -fast-token-expiry] \
        invalidate [string is true -strict [Opt $cfg -fast-token-invalidate 0]]]
}

proc ::tacky::xmpp::session::fast::Stored {S token} {
    set issued [dict get [Dict $S] issued]
    if {$issued ne "" && [dict get $issued token] eq $token} {
        StoreConfig $S $issued
        Put $S issued ""
        Log $S "the host stored the FAST token issued: the redials present it from now on"
    } else {
        Log $S "the host stored a FAST token that is not the one pending: nothing changes"
    }
}

# Put TOKEN (a dict, or "" for none) in the config as the stored token.
proc ::tacky::xmpp::session::fast::StoreConfig {S token} {
    set cfg [Get $S config]
    if {$token eq ""} {
        foreach k {-fast-token -fast-token-mechanism -fast-token-count -fast-token-expiry} {
            dict set cfg $k ""
        }
        dict set cfg -fast-token-invalidate 0
    } else {
        dict set cfg -fast-token [dict get $token token]
        dict set cfg -fast-token-mechanism [dict get $token mechanism]
        dict set cfg -fast-token-count [dict get $token count]
        dict set cfg -fast-token-expiry [dict get $token expiry]
        dict set cfg -fast-token-invalidate [dict get $token invalidate]
    }
    Set $S config $cfg
}

# The higher of two counts, "" being none at all.
proc ::tacky::xmpp::session::fast::Higher {a b} {
    if {$a eq ""} { return $b }
    if {$b eq ""} { return $a }
    return [expr {max($a, $b)}]
}

proc ::tacky::xmpp::session::fast::Configure {S new} {
    # Not the token's, but the configure's one hook: SCRAM keys derived from
    # a password that has changed are of no use and are dropped (sasl.tcl).
    set before [Get $S config]
    if {$before ne "" && [dict exists $new -password]
            && (![dict exists $before -password] || [dict get $before -password] ne [dict get $new -password])} {
        sasl::ForgetKeys $S
    }
    set old [StoredOf [Get $S config]]
    set want [StoredOf $new]
    if {$want eq ""} {
        # No token configured: what is pending stays pending, as in the Rust
        # session (only a token that is neither drops it).
        return $new
    }
    set token [dict get $want token]
    if {$old ne "" && [dict get $old token] eq $token} {
        # A host a step behind must not make the session send a count twice.
        dict set new -fast-token-count [Higher [dict get $old count] [dict get $want count]]
    }
    set issued [dict get [Dict $S] issued]
    if {$issued ne ""} {
        if {[dict get $issued token] eq $token} {
            # The host handed back the token issued: it has it.
            dict set new -fast-token-count [Higher [dict get $issued count] [Opt $new -fast-token-count]]
            Put $S issued ""
        } elseif {$old eq "" || [dict get $old token] ne $token} {
            # Neither: the host's own decision, which the issued token does
            # not outrank.
            Put $S issued ""
        }
    }
    return $new
}

# The bytes the mechanism binds to on this stream: {1 BYTES}, or {0 ""} when
# the stream cannot honour it. REQUEST is 1 when a new token is to be asked
# for under it, which a TLS 1.2 exporter never is: only a token issued for
# -EXPR before is presented with it, as the Rust session did (a device holding
# nothing else would otherwise lose its account on a server that exports
# under TLS 1.2, ejabberd's).
proc ::tacky::xmpp::session::fast::Binding {S mechanism {request 0}} {
    switch -- $mechanism {
        HT-SHA-256-NONE { return [list 1 ""] }
        HT-SHA-256-EXPR { set types [expr {$request ? {exporter} : {exporter tls12-exporter}}] }
        HT-SHA-256-ENDP { set types end-point }
        default { return [list 0 ""] }
    }
    foreach type $types {
        set bytes [sasl::Binding $S $type]
        if {$bytes ne ""} { return [list 1 $bytes] }
    }
    return [list 0 ""]
}

# Whether an unbound proof may go out: under TLS, and not under a certificate
# only an exception or a pin let through (the same bytes every time could be
# collected there and replayed to the real server; sasl.tcl's exception and
# certificate-pin rules).
proc ::tacky::xmpp::session::fast::NoneOk {S} {
    return [expr {[Get $S encrypted] eq "1" && ![sasl::Exception $S] && ![sasl::Pinned $S]}]
}

# Whether the account's password signs in here bound to the channel, as its
# pin says it did: an unbound token (one from a WebSocket the resolver fell
# back to) is then neither presented nor asked for. Its proof would sign in
# whoever holds a valid certificate on the way; the password's would not.
# A device with a token alone has nothing better to show.
proc ::tacky::xmpp::session::fast::BoundHere {S} {
    set pin [sasl::Pin $S]
    return [expr {$pin ne "" && [dict get $pin mechanism] eq "plus" && ![sasl::Fallback $S]
        && [Opt [Get $S config] -password] ne ""}]
}

# The stored token's mechanism when one is held, else "".
proc ::tacky::xmpp::session::fast::Held {S} {
    set t [StoredOf [Get $S config]]
    if {$t eq ""} { return "" }
    return [dict get $t mechanism]
}

# The token to present under the <fast/> mechanisms MECHS: the stored token
# with the count it goes out with (one more than every presentation before,
# XEP-0484 §3.3) and its binding bytes, or "" when it cannot be used here.
# A token past the expiry the server gave is presented all the same: the
# expiry is read against this device's clock, which may run ahead, and the
# server whose clock set it is the judge.
proc ::tacky::xmpp::session::fast::Present {S mechs} {
    variable NONE
    set t [StoredOf [Get $S config]]
    Put $S presented ""
    if {$t eq "" || [Barred $S]} { return "" }
    set m [dict get $t mechanism]
    if {$m ni $mechs} { return "" }
    if {$m eq $NONE && (![NoneOk $S] || [BoundHere $S])} { return "" }
    lassign [Binding $S $m] ok cb
    if {!$ok} { return "" }
    set count [dict get $t count]
    if {$count eq ""} { set count 0 }
    dict set t count [expr {($count + 1) & 0xFFFFFFFF}]
    dict set t cb $cb
    Put $S presented $t
    return $t
}

# HT-SHA-256-NONE (since 1.3.8): a sign-in that presents such a token asks
# for a new one too (sasl.tcl Authenticate2), bound when this stream can
# bind: its proof is the same each time, so a token kept long is a proof
# anyone who once read it can replay. The token issued goes the usual way
# (stored once the host has it), and the NONE one is presented until then.
#
# The mechanism to ask a new token for, out of MECHS: the host's
# -fast-request-mechanism when it asked for one (a token for another device,
# which can present no binding it did not negotiate) and the server lists it,
# else the most strongly bound one this stream can honour: -EXPR (bound to
# this very connection), then -ENDP (TLS 1.2, where the exporter is not
# offered; it binds to a certificate the server may read from another file),
# then -NONE under TLS alone. A server offering -ENDP on a stream whose end
# point cannot be computed (a certificate signed with a hash RFC 5929 names
# no binding for) gets no -NONE request: that certificate is whoever
# terminates TLS's to choose, and an unbound token is what it would be for.
# "" asks for nothing.
proc ::tacky::xmpp::session::fast::Request {S mechs} {
    variable NONE
    variable EXPR
    variable ENDP
    if {[Barred $S]} {
        Put $S requested ""
        return ""
    }
    set noneOk [NoneOk $S]
    set want [Opt [Get $S config] -fast-request-mechanism]
    set m ""
    if {$want ne ""} {
        if {$want in $mechs && [lindex [Binding $S $want] 0] && ($noneOk || $want ne $NONE)} {
            set m $want
        }
    } else {
        foreach c [list $EXPR $ENDP] {
            if {$c in $mechs && [lindex [Binding $S $c 1] 0]} {
                set m $c
                break
            }
        }
        # -ENDP offered with no end point to compute is a downgrade only on
        # a TLS this client runs (sasl::OwnTls); the browser's never binds.
        if {$m eq "" && $noneOk && $NONE in $mechs && ![BoundHere $S]
                && !($ENDP in $mechs && ![lindex [Binding $S $ENDP 1] 0] && [sasl::OwnTls $S])} {
            set m $NONE
        }
    }
    Put $S requested $m
    return $m
}

# HMAC-SHA-256(token, ROLE || cb-data).
proc ::tacky::xmpp::session::fast::Hmac {token role cb} {
    return [tacky::crypto::hmac sha-256 [encoding convertto utf-8 $token] $role$cb]
}

# The initial response: authcid NUL HMAC(token, "Initiator" || cb-data). The
# authcid goes raw: no key derivation uses it.
proc ::tacky::xmpp::session::fast::Proof {S token} {
    set user [encoding convertto utf-8 [Opt [Get $S config] -username]]
    return "$user\x00[Hmac [dict get $token token] Initiator [dict get $token cb]]"
}

# The server's proof in the <success/>: HMAC(token, "Responder" || cb-data).
# A server that did not know the token cannot produce it, and skipping the
# check would let anyone who can forge a <success/> claim to be ours.
proc ::tacky::xmpp::session::fast::Check {S data} {
    set t [dict get [Dict $S] presented]
    if {$t eq "" || $data eq ""} { return 0 }
    return [tacky::crypto::equal $data [Hmac [dict get $t token] Responder [dict get $t cb]]]
}

# The token presented went out: the host hears the count to keep beside it.
proc ::tacky::xmpp::session::fast::Used {S} {
    set t [dict get [Dict $S] presented]
    if {$t eq ""} return
    set stored [StoredOf [Get $S config]]
    if {$stored ne "" && [dict get $stored token] eq [dict get $t token]} {
        dict set stored count [dict get $t count]
        # Asked once: a redial must not invalidate its successor.
        dict set stored invalidate 0
        StoreConfig $S $stored
    }
    session::Emit $S [dict create type fast_token_used count [dict get $t count] token [dict get $t token]]
}

# A <token/> in a <success/>: issued, or rotated unasked. Its mechanism is the
# one asked for, else the one presented, which a rotated token keeps.
proc ::tacky::xmpp::session::fast::Issued {S node} {
    set d [Dict $S]
    set attrs [dict get $node attrs]
    if {![dict exists $attrs token] || [dict get $attrs token] eq ""} return
    set mechanism [dict get $d requested]
    if {$mechanism eq "" && [dict get $d presented] ne ""} {
        set mechanism [dict get $d presented mechanism]
    }
    if {$mechanism eq ""} return
    set expiry ""
    if {[dict exists $attrs expiry]} { set expiry [dict get $attrs expiry] }
    set token [dict get $attrs token]
    set t [dict create token $token mechanism $mechanism count 0 expiry $expiry invalidate 0]
    set presented [dict get $d presented]
    set stored [StoredOf [Get $S config]]
    if {$presented ne "" && [dict get $presented invalidate]
            && $stored ne "" && [dict get $stored token] eq [dict get $presented token]} {
        # The token presented with invalidate is gone now that it has
        # worked: the new one is all there is.
        StoreConfig $S $t
        Put $S issued ""
        Log $S "FAST token issued for $mechanism, replacing the one invalidated"
    } else {
        Put $S issued $t
        Log $S "FAST token issued for $mechanism; presented once the host has stored it"
    }
    session::Emit $S [dict create type fast_token token $token mechanism $mechanism expiry $expiry]
}

# A sign-in that presented its token with invalidate and got no replacement:
# the token is spent, and the host is told as for a refused one.
proc ::tacky::xmpp::session::fast::Invalidated {S} {
    set t [dict get [Dict $S] presented]
    if {$t eq "" || ![dict get $t invalidate]} return
    Drop $S [dict get $t token]
    session::Emit $S [dict create type fast_token_rejected condition invalidated token [dict get $t token]]
}

# Forget the stored token if it is TOKEN (not one configured since).
proc ::tacky::xmpp::session::fast::Drop {S token} {
    set stored [StoredOf [Get $S config]]
    if {$stored ne "" && [dict get $stored token] eq $token} {
        StoreConfig $S ""
    }
}

# Whether the account's pin bars FAST (sasl.tcl PinNoFast).
proc ::tacky::xmpp::session::fast::Barred {S} {
    return [dict exists [sasl::PinNorm [Opt [Get $S config] -sasl-pin]] nofast]
}

# The server's answer to the token presented carried no valid proof, and the
# account has another credential (the header).
proc ::tacky::xmpp::session::fast::Unproven {S} {
    set token [dict get [Dict $S] presented token]
    sasl::PinNoFast $S
    Put $S issued ""
    session::Log $S warning "the server did not prove it knows the FAST token: signing in with the account's other credential, without FAST"
    Drop $S $token
    session::Emit $S [dict create type fast_token_rejected condition unproven token $token]
}

# XEP-0484 §3.4: the conditions that say the token is dead. Every other one
# (temporary-auth-failure, malformed-request, aborted, ...) is about the
# attempt, not the token.
proc ::tacky::xmpp::session::fast::Dead {condition} {
    return [expr {$condition in {not-authorized credentials-expired account-disabled}}]
}

# The token presented was refused with COND; SOLE is 1 when no password or
# OAuth token stands behind it. -> keep (not dead: end, token kept),
# relink (dead, the only credential, kept: end with relink 1), retry (dead,
# dropped and reported: sign in with the other credential) or end (dead,
# reported, a token configured since was the one held: nothing to retry with).
proc ::tacky::xmpp::session::fast::Rejected {S condition sole} {
    set t [dict get [Dict $S] presented]
    if {$t eq ""} { return keep }
    if {![Dead $condition]} {
        Log $S "FAST token refused: $condition; it says nothing against the token, which is kept"
        return keep
    }
    set token [dict get $t token]
    set stored [StoredOf [Get $S config]]
    set held [expr {$stored ne "" && [dict get $stored token] eq $token}]
    if {$held && $sole} {
        # The account's only credential: kept, a server that was wrong for
        # a moment must not cost the device its only way in.
        Log $S "FAST token refused: $condition; it is the only credential, kept"
        return relink
    }
    Log $S "FAST token refused: $condition"
    Drop $S $token
    session::Emit $S [dict create type fast_token_rejected condition $condition token $token]
    return [expr {$sole ? "end" : "retry"}]
}

# The HT mechanisms a SASL2 offer lists under <inline><fast/>, in order.
proc ::tacky::xmpp::session::fast::Mechanisms {offer} {
    variable NS
    set out {}
    foreach inline [dict get $offer children] {
        if {[dict get $inline tag] ne "inline"} continue
        foreach f [dict get $inline children] {
            if {[dict get $f tag] ne "fast" || [dict get $f ns] ne $NS} continue
            foreach m [dict get $f children] {
                if {[dict get $m tag] eq "mechanism"} { lappend out [string trim [dict get $m body]] }
            }
        }
    }
    return $out
}

proc ::tacky::xmpp::session::fast::Log {S text} { session::Log $S debug $text }
