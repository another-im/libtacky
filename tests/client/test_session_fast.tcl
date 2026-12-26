# tacky/xmpp/session/fast.tcl: XEP-0484 FAST, the HT-SHA-256-* mechanisms and
# which token is presented or asked for (R6 of the stream-core design), and
# the lifecycle of the stored and issued tokens (R7). Ported from the Rust
# session's cases, each naming its test: the transcript ones (sasl2_stream.rs,
# auth.rs, session.rs's lifecycle units) against a scripted server over
# mock_stream.tcl, the exchange ones (sasl2.rs, tls.rs) against fakepeer.tcl
# linked over loopback, which checks the HT proofs against the binding bytes
# both ends are given and rotates tokens as ejabberd does.
package require tcltest
namespace import ::tcltest::*
source [file join [file dirname [file normalize [info script]]] session_auth_rig.tcl]

namespace eval ::arig {
    namespace export out feats el child attr body initial shape of notable types events st \
        peer linked until wait cut sasl2 bound_success token_success ht redial
}
namespace import ::arig::*

set NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
set NS_SASL2 urn:xmpp:sasl:2
set NS_BIND2 urn:xmpp:bind:0
set NS_SM urn:xmpp:sm:3
set NS_FAST urn:xmpp:fast:0
set NS_CARBONS urn:xmpp:carbons:2

proc failure2 {{cond not-authorized}} {
    return "<failure xmlns='urn:xmpp:sasl:2'><$cond xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>"
}

# The session's stored token: {token count invalidate} from its config.
proc stored {} {
    set cfg [::tacky::xmpp::session::Get $::arig::S config]
    return [list [dict get $cfg -fast-token] [dict get $cfg -fast-token-count] [dict get $cfg -fast-token-invalidate]]
}

proc issued {} {
    set t [::tacky::xmpp::session::Dget $::arig::S fast issued]
    if {$t eq ""} { return "" }
    return [dict get $t token]
}

# The SASL2 requests the peer saw, oldest first.
proc peer_sasl2 {p} {
    return [lmap e [lsearch -all -inline -index 0 [$p events] sasl2] {lindex $e 1}]
}

proc without_used {events} {
    return [lsearch -all -inline -not -index 1 $events fast_token_used]
}

# -- R6: the HT mechanisms -------------------------------------------------------------

test ht-hmacs-known-answers {HMAC-SHA-256 initiator and responder proofs match an independent implementation, with and without binding bytes (auth.rs ht_hmacs_match_an_independent_implementation)} -body {
    set cb [binary format cu* [lseq 32]]
    list [binary encode hex [ht secret-token Initiator]] [binary encode hex [ht secret-token Responder]] \
        [binary encode hex [ht secret-token Initiator $cb]] [binary encode hex [ht secret-token Responder $cb]]
} -result {3f6de92b45cddc50c601ad166458f7b5874565e399f3006b1afb03f0bb03ff88 5572a63e0496195609273c23be8a50b9bee64e0369324079e73245bf4472a5b1 ab6e3bb5c4f3d34b47daaff873868dc5de6e8de8c3481a25bc777b828430fb33 47e298013b0ab49dc75ef21fdbf377b0ee4b42b55d4102d8cfe98152a7ebe4de}

test ht-none-signs-in-and-checks-the-proof {a token signs in under HT-SHA-256-NONE: authcid NUL the initiator proof (the known answer), <fast count=1/>, a request for its replacement (since 1.3.8: -NONE again, the stream having no binding), Bind 2 inline; the right responder proof is accepted, the token event's mechanism the one issued for (sasl2_stream.rs a_token_signs_in_with_ht_sha_256_none_and_checks_the_servers_proof; auth.rs the_initial_response_is_authcid_nul_hmac)} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [sasl2 1]
    set a [lindex [out] 0]
    set used [notable]
    el [token_success secret-token]
    set ev [notable]
    list [attr $a mechanism] [binary encode base64 [initial $a]] [attr [child $a fast $NS_FAST] count] \
        [attr [child $a fast $NS_FAST] invalidate] [attr [child $a request-token $NS_FAST] mechanism] [expr {[child $a bind $NS_BIND2] ne ""}] \
        [lmap e $used {dict get $e type}] [dict get [lindex $used 0] count] \
        [lmap e $ev {dict get $e type}] [st sm_enabled] [dict get [lindex $ev 0] inline] [dict get [st link] fast]
} -result {HT-SHA-256-NONE bWUAP23pK0XN3FDGAa0WZFj3tYdFZeOZ8wBrGvsD8LsD/4g= 1 {} HT-SHA-256-NONE 1 fast_token_used 1 ready 0 urn:xmpp:carbons:2 1}

test ht-none-token-login-asks-for-a-bound-replacement {since 1.3.8 (audit 2026-12-07 I4): a -NONE token's proof is the same bytes at every sign-in, so a login with one asks for its replacement, bound where the stream can bind (-EXPR with the exporter); a login with a bound token asks for none} -body {
    set out {}
    foreach m {HT-SHA-256-NONE HT-SHA-256-EXPR} {
        arig::new -password "" -fast-token secret-token -fast-token-mechanism $m
        arig::open {} [dict create exporter $::arig::EX]
        feats [sasl2 1]
        set a [lindex [out] 0]
        lappend out [attr $a mechanism] [attr [child $a request-token $NS_FAST] mechanism]
    }
    set out
} -result {HT-SHA-256-NONE HT-SHA-256-EXPR HT-SHA-256-EXPR {}}

test ht-pinned-presents-no-none-token {since 1.3.8, under a certificate only a pin let through: a -NONE token is not presented (the same proof each time, which whoever holds the pinned key could replay), the password is proved with SCRAM instead and no -NONE token is asked for; an -EXPR one is presented} -body {
    set out {}
    foreach m {HT-SHA-256-NONE HT-SHA-256-EXPR} {
        arig::new -fast-token the-token -fast-token-mechanism $m
        arig::open {pinned 1} [dict create exporter $::arig::EX]
        feats [sasl2 1 "" {SCRAM-SHA-256 PLAIN}]
        set a [lindex [out] 0]
        lappend out [attr $a mechanism] [expr {[attr [child $a request-token $NS_FAST] mechanism] ne "HT-SHA-256-NONE"}]
    }
    set out
} -result {SCRAM-SHA-256 1 HT-SHA-256-EXPR 1}

test ht-wrong-or-missing-responder-proof-refused {a <success/> with another token's responder proof, or none, is refused and nothing is ready (sasl2_stream.rs a_wrong_or_missing_responder_proof_is_refused)} -body {
    set out {}
    foreach data [list [binary encode base64 [ht other-token Responder]] ""] {
        arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats [sasl2 1]
        el "<success xmlns='$NS_SASL2'><additional-data>$data</additional-data><authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$NS_BIND2'/></success>"
        set ev [without_used [notable]]
        lappend out [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] reason] [st ready]
    }
    set out
} -result {auth_error {authentication failed: server signature rejected} 0 auth_error {authentication failed: server signature rejected} 0}

test ht-unproven-token-gives-way-to-the-password {a <success/> to a token with no responder proof (MongooseIM's) or a wrong one, a password held: nothing is ready on that stream, the token is dropped and reported, and the dial that follows at once signs in by SCRAM, no token shown or asked for, at this one and at the next} -body {
    set out {}
    foreach data [list "" "<additional-data>[binary encode base64 [ht other-token Responder]]</additional-data>"] {
        arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -autoreconnect 1 -backoff {20}
        arig::open
        feats [sasl2 1]
        lappend out [attr [lindex [out] 0] mechanism]
        el "<success xmlns='$NS_SASL2'>$data<authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$NS_BIND2'/></success>"
        lappend out [lmap e [without_used [notable]] {expr {[dict get $e type] eq "fast_token_rejected" ? [dict get $e condition] : [dict get $e type]}}] \
            [st ready] [lindex [stored] 0]
        set b [dict create exporter $::arig::EX end-point $::arig::EP]
        set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b]
        foreach again {0 1} {
            if {$again} { $p drop }
            lappend out [redial $p {} $b] [until {[st ready]}]
            set d [lindex [peer_sasl2 $p] end]
            lappend out [dict get $d mechanism] [dict get $d fast] [dict get $d request_token]
        }
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result [lrepeat 2 HT-SHA-256-NONE {unproven conn_error} 0 {} {*}[lrepeat 2 1 1 SCRAM-SHA-256-PLUS 0 {}]]

# The stream that took the token and proved nothing, as MongooseIM answers.
proc unproven {args} {
    arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -autoreconnect 1 -backoff {20} {*}$args
    arig::open
    feats [sasl2 1 "" {SCRAM-SHA-256 PLAIN}]
    out
    el "<success xmlns='$::NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$::NS_BIND2'/></success>"
    return [dict get [lindex [of [events] sasl_pin] end] pin]
}

# The next dial, offered MECHS (and MORE beside them) with FAST: what it
# writes, and the condition it ended with.
proc offered_next {mechs {more ""} {bindings {}}} {
    set old [arig::h]
    events
    for {set i 0} {$i < 100 && [mockstream::last] eq $old} {incr i} { mockstream::advance 250; arig::drain }
    set h [arig::h]
    dict for {t v} $bindings { mockstream::binding $h $t $v }
    mockstream::opened $h [arig::link]
    mockstream::header $h
    arig::drain
    mockstream::take $h
    feats [sasl2 1 "" $mechs]$more
    return [list [expr {$h ne $old}] [shape [out]] [lmap e [of [events] auth_error] {dict get $e condition}]]
}

test ht-unproven-is-kept-with-the-account {after an unproven token the pin the host stores says nofast, so a new session with that pin (the app started again) neither shows a token nor asks for one, though the server offers FAST; with the pin forgotten (reset, another endpoint) it asks again} -body {
    set pin [unproven]
    set out [list [dict get $pin nofast]]
    foreach p [list $pin ""] {
        arig::new -sasl-pin $p -fast-token old-token -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats [sasl2 1 "" {SCRAM-SHA-256}]
        lappend out [attr [lindex [out] 0] mechanism]
        arig::new -sasl-pin $p
        arig::open
        feats [sasl2 1 "" {SCRAM-SHA-256}]
        lappend out [attr [child [lindex [out] 0] request-token $NS_FAST] mechanism]
    }
    set out
} -result {1 SCRAM-SHA-256 {} HT-SHA-256-NONE HT-SHA-256-NONE}

test ht-unproven-session-is-closed {the stream given up over an unproven token is closed with the footer when the server bound a session on it (left open, the server holds it for a resume: online, taking the messages), cut when it resumed one, which the redial resumes again; the log's word on it is at a level the log has} -body {
    set out {}
    foreach inner [list "<bound xmlns='$NS_BIND2'/>" "<resumed xmlns='$NS_SM' previd='x' h='0'/>"] {
        arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -autoreconnect 1 -backoff {20}
        arig::open
        feats [sasl2 1 "" SCRAM-SHA-256]
        events
        set ::closes {}
        set spy [list apply {{cmd op} { if {[lindex $cmd 1] eq "close"} { lappend ::closes [lindex $cmd 3] } }}]
        trace add execution ::mockstream::Cmd enter $spy
        el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>$inner</success>"
        set levels [lsort -unique [lmap e [of [events] log] {dict get $e level}]]
        trace remove execution ::mockstream::Cmd enter $spy
        lappend out $::closes \
            [expr {"warning" in $levels}] [lsearch -all -inline -not -regexp $levels {^(verbose|debug|info|warning|error)$}]
    }
    set out
} -result {1 1 {} 0 1 {}}

test ht-unproven-redial-is-held-to-the-pin {who took the token and proved nothing may be somebody in the middle, so the redial is held to the pin: PLAIN alone ends it as a downgrade with nothing sent, for an account with no pin too; where channel-bound SCRAM was used, unbound SCRAM does as well, and -PLUS signs in; the token goes out on none of them} -body {
    set plus {sasl2 1 mechanism plus cb tls-exporter ssdp 0}
    set cb "<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'><channel-binding type='tls-exporter'/></sasl-channel-binding>"
    set out {}
    unproven
    lappend out [offered_next PLAIN]
    unproven
    lappend out [offered_next {SCRAM-SHA-256 PLAIN}]
    foreach {mechs more} [list PLAIN "" {SCRAM-SHA-256 PLAIN} "" {SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN} $cb] {
        arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-EXPR -autoreconnect 1 -backoff {20} -sasl-pin $plus
        arig::open {} [dict create exporter $::arig::EX]
        feats [sasl2 1 "" {SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN}]$cb
        set first [shape [out]]
        el "<success xmlns='$::NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$::NS_BIND2'/></success>"
        lappend out $first [offered_next $mechs $more [dict create exporter $::arig::EX]]
    }
    set out
} -result {{1 {} downgrade} {1 authenticate:SCRAM-SHA-256 {}} authenticate:HT-SHA-256-EXPR {1 {} downgrade} authenticate:HT-SHA-256-EXPR {1 {} downgrade} authenticate:HT-SHA-256-EXPR {1 authenticate:SCRAM-SHA-256-PLUS {}}}

test ht-none-not-presented-in-the-clear {a -NONE token is not presented on a cleartext stream: the password is proved with SCRAM, and no unbound token is asked for (sasl2_stream.rs a_none_token_is_not_presented_on_a_cleartext_stream)} -body {
    arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -allow-plain 1
    arig::open {encrypted 0 tls_version ""}
    feats "<mechanisms xmlns='$NS_SASL'><mechanism>SCRAM-SHA-256</mechanism></mechanisms><authentication xmlns='$NS_SASL2'>\
        <mechanism>SCRAM-SHA-256</mechanism><inline><fast xmlns='$NS_FAST'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline></authentication>"
    set a [lindex [out] 0]
    list [attr $a mechanism] [child $a request-token $NS_FAST] [child $a fast $NS_FAST]
} -result {SCRAM-SHA-256 {} {}}

test ht-token-for-a-binding-the-stream-lacks-is-an-explicit-error {an -EXPR token on a stream with no exporter, and no password: an error naming the mechanism and the missing password, nothing sent (sasl2_stream.rs a_token_for_a_binding_the_stream_lacks_is_an_explicit_error)} -body {
    arig::new -password "" -fast-token t -fast-token-mechanism HT-SHA-256-EXPR
    arig::open
    feats [sasl2 1]
    set reason [dict get [lindex [notable] 0] reason]
    list [llength [out]] [string match *HT-SHA-256-EXPR* $reason] [string match *no\ password* $reason]
} -result {0 1 1}

test ht-token-requests-prefer-the-strongest-binding {the mechanism asked for: nothing in the clear, -NONE under TLS with no binding, -EXPR with the exporter (and with the end point beside it), -ENDP over TLS 1.2 and never the 1.2 exporter, -NONE with only a 1.2 exporter; with -ENDP offered and no end point to compute (a certificate signed with a hash RFC 5929 names no binding for) nothing, under TLS 1.2 or not, rather than an unbound token, except on the browser's wss://, whose TLS this client never binds to (auth.rs token_requests_prefer_the_strongest_binding_this_stream_has)} -body {
    set all "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><fast xmlns='$NS_FAST'>\
        <mechanism>HT-SHA-256-NONE</mechanism><mechanism>HT-SHA-256-EXPR</mechanism><mechanism>HT-SHA-256-ENDP</mechanism></fast></inline></authentication>"
    set noEndp "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><fast xmlns='$NS_FAST'>\
        <mechanism>HT-SHA-256-NONE</mechanism><mechanism>HT-SHA-256-EXPR</mechanism></fast></inline></authentication>"
    set out {}
    foreach {offer link b} [list $all {encrypted 0 tls_version ""} {} $noEndp {} {} $all {} [dict create exporter $::arig::EX] \
            $all {} [dict create exporter $::arig::EX end-point $::arig::EP] \
            $all {tls_version TLSv1.2} [dict create end-point $::arig::EP tls12-exporter $::arig::EX] \
            $noEndp {tls_version TLSv1.2} [dict create tls12-exporter $::arig::EX] \
            $all {tls_version TLSv1.2} [dict create tls12-exporter $::arig::EX] \
            $all {tls_version TLSv1.2} {} $all {} {} \
            $all {tls_version ""} {}] {
        arig::new -allow-plain 1
        arig::open $link $b
        feats $offer
        lappend out [attr [child [lindex [out] 0] request-token $NS_FAST] mechanism]
    }
    set out
} -result {{} HT-SHA-256-NONE HT-SHA-256-EXPR HT-SHA-256-EXPR HT-SHA-256-ENDP HT-SHA-256-NONE {} {} {} HT-SHA-256-NONE}

test ht-none-not-presented-where-the-password-binds {an account pinned to -PLUS that holds a -NONE token (issued on the WebSocket the resolver fell back to): on TCP the password signs in with -PLUS and a bound token is asked for, none where only -NONE is offered; on the fallback the token goes out; a device with the token alone presents it on TCP too, and so does an account whose pin says plain SCRAM} -body {
    set cb "<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'><channel-binding type='tls-exporter'/></sasl-channel-binding>"
    set out {}
    foreach {pinned password link mechs} {
        plus secret {} {HT-SHA-256-NONE HT-SHA-256-EXPR}
        plus secret {} HT-SHA-256-NONE
        plus secret {transport websocket} HT-SHA-256-NONE
        plus "" {} {HT-SHA-256-NONE HT-SHA-256-EXPR}
        scram secret {} {HT-SHA-256-NONE HT-SHA-256-EXPR}
    } {
        arig::new -password $password -fast-token t -fast-token-mechanism HT-SHA-256-NONE \
            -sasl-pin [dict create sasl2 1 mechanism $pinned cb "" ssdp 0]
        tacky::xmpp::session::connect $::arig::S
        set h [arig::h]
        if {$link ne ""} { dict set ::mockstream::H($h) config endpoint websocket }
        mockstream::binding $h exporter $::arig::EX
        mockstream::opened $h [arig::link $link]
        mockstream::header $h
        arig::drain
        mockstream::take $h
        set plus [expr {$link eq "" ? "<mechanism>SCRAM-SHA-256-PLUS</mechanism>" : ""}]
        feats "<authentication xmlns='$NS_SASL2'>$plus<mechanism>SCRAM-SHA-256</mechanism><inline><fast xmlns='$NS_FAST'>[join \
            [lmap m $mechs { string cat <mechanism> $m </mechanism> }] ""]</fast></inline></authentication>[expr {$plus ne "" ? $cb : ""}]"
        set a [lindex [out] 0]
        lappend out [list [attr $a mechanism] [attr [child $a request-token $NS_FAST] mechanism]]
    }
    set out
} -result {{SCRAM-SHA-256-PLUS HT-SHA-256-EXPR} {SCRAM-SHA-256-PLUS {}} {HT-SHA-256-NONE HT-SHA-256-NONE} {HT-SHA-256-NONE HT-SHA-256-EXPR} {HT-SHA-256-NONE HT-SHA-256-EXPR}}

test ht-browser-websocket {the browser's own wss:// (encrypted, no TLS version named, nothing to bind), offered SASL2 and FAST there: the password signs in with SCRAM and asks for a -NONE token, and the next dial presents it and asks for the one after, under -sasl2 require too} -body {
    set out {}
    foreach which {auto require} {
        foreach held {{} {-fast-token t -fast-token-mechanism HT-SHA-256-NONE}} {
            arig::new -url wss://example.test/ws -sasl2 $which {*}$held
            tacky::xmpp::session::connect $::arig::S
            set h [arig::h]
            mockstream::opened $h [arig::link {transport websocket tls_version ""}]
            mockstream::header $h
            arig::drain
            mockstream::take $h
            feats [sasl2 1 "" SCRAM-SHA-256]
            set a [lindex [out] 0]
            lappend out [attr $a mechanism] [attr [child $a request-token $NS_FAST] mechanism]
        }
    }
    set out
} -result [lrepeat 2 SCRAM-SHA-256 HT-SHA-256-NONE HT-SHA-256-NONE HT-SHA-256-NONE]

test ht-binding-data {an -EXPR token is unusable without an exporter, bound to the exporter with one, and presented with the TLS 1.2 exporter when that is all there is (auth.rs, the same case's data_for)} -body {
    set out {}
    foreach b [list {} [dict create exporter $::arig::EX] [dict create end-point $::arig::EP tls12-exporter $::arig::EP]] {
        arig::new
        tacky::xmpp::session::connect $::arig::S
        dict for {t v} $b { mockstream::binding [arig::h] $t $v }
        lappend out [::tacky::xmpp::session::fast::Binding $::arig::S HT-SHA-256-EXPR]
    }
    list [lindex $out 0] [expr {[lindex $out 1] eq [list 1 $::arig::EX]}] [expr {[lindex $out 2] eq [list 1 $::arig::EP]}]
} -result [list [list 0 {}] 1 1]

test ht-peer-expr-signs-in-bound-to-the-exporter {against the peer: an -EXPR token and no password signs in under -EXPR, checked against the peer's exporter, with the bind and no request, over direct TLS and STARTTLS (sasl2.rs a_token_signs_in_bound_to_the_tls_exporter and _over_starttls)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    foreach direct {1 0} {
        arig::new -password "" -fast-token pre-issued -fast-token-mechanism HT-SHA-256-EXPR
        set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens pre-issued]
        linked $p [dict create direct_tls $direct] $b
        set ok [until {[st ready]}]
        set d [lindex [peer_sasl2 $p] 0]
        lappend out $ok [dict get $d mechanism] [dict get $d fast] [dict get $d bind] [dict get $d request_token] \
            [dict get [st link] sasl_mechanism] [dict get [st link] channel_binding]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result [lrepeat 2 1 HT-SHA-256-EXPR 1 1 {} HT-SHA-256-EXPR tls-exporter]

test ht-peer-token-from-direct-tls-signs-in-over-starttls {against the peer: a token issued on one connection is presented, bound, on the next (another endpoint), the token and not the password, no replacement asked (sasl2.rs a_token_issued_over_direct_tls_signs_in_bound_over_starttls)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b]
    linked $p {direct_tls 1} $b
    until {[st ready]}
    set tok [wait fast_token]
    cut
    set ::arig::Peer ""
    arig::new -fast-token [dict get $tok token] -fast-token-mechanism [dict get $tok mechanism]
    set ::arig::Peer $p
    set b2 [dict create exporter [binary format cu* [lrepeat 32 7]] end-point $::arig::EP]
    $p configure -bindings $b2
    linked $p {direct_tls 0} $b2
    set ok [until {[st ready]}]
    set d [lindex [peer_sasl2 $p] end]
    list [dict get $tok mechanism] $ok [dict get $d mechanism] [dict get $d fast] [dict get $d request_token] [st encrypted]
} -cleanup {
    cut
} -result {HT-SHA-256-EXPR 1 HT-SHA-256-EXPR 1 {} 1}

test ht-peer-unbound-token-not-presented-in-the-clear {against the peer on a cleartext stream: a -NONE token is not offered; the password is proved with SCRAM and no token is asked for (sasl2.rs an_unbound_token_is_not_presented_in_the_clear)} -body {
    arig::new -fast-token pre-issued -fast-token-mechanism HT-SHA-256-NONE -allow-plain 1
    set p [peer -offer-sasl2 1 -offer-fast 1 -fast-tokens pre-issued]
    linked $p {encrypted 0 tls_version ""}
    set ok [until {[st ready]}]
    set d [lindex [peer_sasl2 $p] 0]
    list $ok [dict get $d mechanism] [dict get $d fast] [dict get $d request_token] \
        [expr {"urn:xmpp:carbons:2" in [dict get [lindex [of [notable] ready] 0] inline]}] [st sm_enabled]
} -cleanup {
    cut
} -result {1 SCRAM-SHA-256 0 {} 1 1}

test ht-peer-expr-token-over-tls12 {against the peer speaking TLS 1.2 alone: an -EXPR token held from before is presented with the 1.2 exporter, not reported unusable (sasl2.rs an_exporter_bound_token_held_from_before_still_signs_in_over_tls_1_2)} -body {
    arig::new -password "" -fast-token pre -fast-token-mechanism HT-SHA-256-EXPR
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings [dict create exporter $::arig::EX end-point $::arig::EP] -fast-tokens pre]
    linked $p {tls_version TLSv1.2} [dict create tls12-exporter $::arig::EX end-point $::arig::EP]
    list [until {[st ready]}] [dict get [lindex [peer_sasl2 $p] 0] mechanism]
} -cleanup {
    cut
} -result {1 HT-SHA-256-EXPR}

test ht-peer-token-for-another-device {-fast-request-mechanism HT-SHA-256-NONE asks for an unbound token though the stream could bind stronger, under the user-agent id given; that token signs in from a second session that never saw this binding (sasl2.rs a_token_for_another_device_is_requested_unbound_under_its_user_agent_id)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -user-agent-id 7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d -fast-request-mechanism HT-SHA-256-NONE
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b]
    linked $p {} $b
    until {[st ready]}
    set tok [wait fast_token]
    set d [lindex [peer_sasl2 $p] 0]
    cut
    set ::arig::Peer ""
    arig::new -password "" -fast-token [dict get $tok token] -fast-token-mechanism [dict get $tok mechanism] \
        -user-agent-id 7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d
    set ::arig::Peer $p
    set b2 [dict create exporter [binary format cu* [lrepeat 32 3]]]
    $p configure -bindings $b2
    linked $p {} $b2
    set ok [until {[st ready]}]
    set d2 [lindex [peer_sasl2 $p] end]
    list [dict get $d user_agent_id] [dict get $d request_token] [dict get $tok mechanism] $ok [dict get $d2 mechanism] [dict get $d2 fast]
} -cleanup {
    cut
} -result {7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d HT-SHA-256-NONE HT-SHA-256-NONE 1 HT-SHA-256-NONE 1}

test ht-request-mechanism-not-offered-asks-for-nothing {a -fast-request-mechanism the server does not list asks for no token at all: one under another mechanism would be useless where it is going} -body {
    arig::new -fast-request-mechanism HT-SHA-256-ENDP
    arig::open {} [dict create exporter $::arig::EX end-point $::arig::EP]
    feats [sasl2 1]
    child [lindex [out] 0] request-token $NS_FAST
} -result {}

test ht-exception-presents-a-bound-token-never-a-none-one {under an exception: an -EXPR token is presented; a -NONE one is not, the password is proved with -PLUS instead, and no -NONE token is asked for (tls.rs a_peer_trusted_by_an_exception_gets_a_bound_fast_token_and_never_a_none_one)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    foreach m {HT-SHA-256-EXPR HT-SHA-256-NONE} {
        arig::new -fast-token the-token -fast-token-mechanism $m
        set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens the-token -iterations 4096]
        linked $p {exception 1 direct_tls 1} $b
        set ok [until {[st ready]}]
        set d [lindex [peer_sasl2 $p] 0]
        lappend out $ok [dict get $d mechanism] [dict get $d fast] [expr {[dict get $d request_token] ne "HT-SHA-256-NONE"}]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {1 HT-SHA-256-EXPR 1 1 1 SCRAM-SHA-256-PLUS 0 1}

# -- R7: the lifecycle --------------------------------------------------------------------

test life-rotated-token-keeps-the-mechanism {a token login's <success/> with a new token: Ready, then the token, under the mechanism the old one was issued for, held as issued and not yet stored (sasl2_stream.rs a_rotated_token_arrives_with_the_mechanism_it_was_issued_for)} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [sasl2 1]
    el [token_success secret-token "<token xmlns='$NS_FAST' token='tok-2' expiry='2036-02-01T00:00:00Z'/>"]
    set ev [without_used [notable]]
    list [lmap e $ev {dict get $e type}] [dict get [lindex $ev 1] token] [dict get [lindex $ev 1] expiry] \
        [dict get [lindex $ev 1] mechanism] [lindex [stored] 0] [issued]
} -result {{ready fast_token} tok-2 2036-02-01T00:00:00Z HT-SHA-256-NONE secret-token tok-2}

test life-count-and-invalidate-travel-with-the-token {count is one more than the host's, invalidate goes out and asks for a replacement; Used reports the count and clears invalidate (sasl2_stream.rs count_and_invalidate_travel_with_the_token_and_invalidate_asks_for_a_replacement)} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE \
        -fast-token-count 3 -fast-token-invalidate 1
    arig::open
    feats [sasl2 1]
    set a [lindex [out] 0]
    set used [lindex [notable] 0]
    list [attr [child $a fast $NS_FAST] count] [attr [child $a fast $NS_FAST] invalidate] \
        [attr [child $a request-token $NS_FAST] mechanism] [dict get $used count] [dict get $used token] [stored]
} -result {4 true HT-SHA-256-NONE 4 secret-token {secret-token 4 0}}

test life-refused-token-falls-back-on-the-same-stream {a token refused as dead with a password held: reported, dropped, and the password signs in on the same stream asking for a replacement (sasl2_stream.rs a_refused_token_falls_back_to_the_password_on_the_same_stream)} -body {
    arig::new -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [sasl2 1]
    set w1 [out]
    el [failure2]
    set w2 [out]
    set ev [without_used [notable]]
    el [bound_success]
    list [shape $w1] [shape $w2] [child [lindex $w2 0] fast $NS_FAST] [expr {[child [lindex $w2 0] request-token $NS_FAST] ne ""}] \
        [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] condition] [dict get [lindex $ev 0] token] \
        [lindex [stored] 0] [lindex [types] 0]
} -result {authenticate:HT-SHA-256-NONE authenticate:PLAIN {} 1 fast_token_rejected not-authorized secret-token {} ready}

test life-password-refused-unasked-behind-a-token-is-tried-again {a dead token refused and the password's SCRAM behind it refused on the same stream with no challenge (MongooseIM): no auth error, a new dial at once signs in with the password; refused there too it is the auth error; refused after a challenge, or with no token before it, it is final at once} -body {
    set out {}
    foreach case {signs-in refused asked no-token} {
        arig::new -autoreconnect 1 -backoff {20} {*}[if {$case ne "no-token"} {list -fast-token dead -fast-token-mechanism HT-SHA-256-NONE}]
        arig::open
        feats [sasl2 1 "" SCRAM-SHA-256]
        if {$case ne "no-token"} { el [failure2] }
        set a [lindex [out] end]
        if {$case eq "asked"} {
            regexp {r=([^,]*)} [initial $a] - nonce
            el "<challenge xmlns='$NS_SASL2'>[binary encode base64 "r=${nonce}srv,s=[binary encode base64 salt],i=4096"]</challenge>"
        }
        el [failure2]
        lappend out $case [lmap e [without_used [notable]] {dict get $e type}]
        if {$case in {signs-in refused}} {
            set r [offered_next SCRAM-SHA-256]
            if {$case eq "refused"} {
                el [failure2]
                lappend r [lmap e [notable] {dict get $e type}]
            }
            lappend out $r
        }
    }
    set out
} -result {signs-in {fast_token_rejected conn_error} {1 authenticate:SCRAM-SHA-256 {}} refused {fast_token_rejected conn_error} {1 authenticate:SCRAM-SHA-256 {} auth_error} asked {fast_token_rejected auth_error} no-token auth_error}

test life-refused-sole-token-relinks-and-is-kept {a dead token that is the only credential: no rejection, an auth error with relink 1 and the condition, the token kept (sasl2_stream.rs a_refused_token_with_no_password_is_final; sasl2.rs a_refused_token_without_a_password_is_an_auth_error_that_asks_for_a_relink_and_keeps_it)} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [sasl2 1]
    out
    el [failure2]
    set ev [without_used [notable]]
    list [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] condition] [dict get [lindex $ev 0] relink] \
        [lindex [stored] 0] [st state]
} -result {auth_error not-authorized 1 secret-token disconnected}

test life-only-three-conditions-kill-a-token {not-authorized, credentials-expired and account-disabled kill a token; temporary-auth-failure, malformed-request and aborted keep it, with no relink and the password not tried behind it (stream.rs token_dead; sasl2.rs a_temporary_refusal_keeps_the_token_and_asks_for_no_relink)} -body {
    set out {}
    foreach cond {not-authorized credentials-expired account-disabled temporary-auth-failure malformed-request aborted} {
        lappend out [::tacky::xmpp::session::fast::Dead $cond]
    }
    foreach password {"" secret} {
        arig::new -password $password -fast-token good -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats [sasl2 1]
        out
        el [failure2 temporary-auth-failure]
        set ev [without_used [notable]]
        lappend out [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] relink] [llength [out]] [lindex [stored] 0]
    }
    set out
} -result {1 1 1 0 0 0 auth_error 0 0 good auth_error 0 0 good}

test life-expired-token-still-presented {a token past the expiry the host stored is presented all the same, with or without a password, and nothing is reported dead before the server says so (sasl2_stream.rs a_token_past_its_stored_expiry_is_still_presented; sasl2.rs a_token_past_its_stored_expiry_is_presented_and_the_server_judges_it)} -body {
    set out {}
    foreach password {secret ""} {
        arig::new -password $password -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE \
            -fast-token-expiry 2020-01-01T00:00:00Z
        arig::open
        feats [sasl2 1]
        lappend out [attr [lindex [out] 0] mechanism] [types]
    }
    set out
} -result {HT-SHA-256-NONE fast_token_used HT-SHA-256-NONE fast_token_used}

test life-invalidated-without-replacement-is-reported-dead {a token signed in with invalidate is spent: with no replacement in the <success/> the host is told it is dead and it is dropped; with one, that one is stored at once (sasl2_stream.rs an_invalidated_token_without_a_replacement_is_reported_dead)} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -fast-token-invalidate 1
    arig::open
    feats [sasl2 1]
    el [token_success secret-token]
    set ev [without_used [notable]]
    set r [list [lmap e $ev {dict get $e type}] [dict get [lindex $ev 1] condition] [lindex [stored] 0]]
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -fast-token-invalidate 1
    arig::open
    feats [sasl2 1]
    el [token_success secret-token "<token xmlns='$NS_FAST' token='tok-3'/>"]
    set ev [without_used [notable]]
    lappend r [lmap e $ev {dict get $e type}] [dict get [lindex $ev 1] token] [dict get [lindex $ev 1] mechanism] \
        [lindex [stored] 0] [issued]
} -result {{ready fast_token_rejected} invalidated {} {ready fast_token} tok-3 HT-SHA-256-NONE tok-3 {}}

test life-stored-acknowledges-only-the-issued-token {fast_token_stored naming the issued token makes it the stored one, its count fresh; a stale one changes nothing; a configure naming the issued token acknowledges it with the higher count; one naming neither is the host's own and drops it; one with the stored token a step behind keeps the higher count (session.rs's lifecycle units, 3449-3502)} -body {
    arig::new -password "" -fast-token t1 -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 5
    set S $::arig::S
    ::tacky::xmpp::session::Dset $S fast issued [dict create token t2 mechanism HT-SHA-256-NONE count 0 expiry "" invalidate 0]
    tacky::xmpp::session::fast_token_stored $S t9
    set r [list [stored] [issued]]
    tacky::xmpp::session::fast_token_stored $S t2
    lappend r [stored] [issued]
    ::tacky::xmpp::session::Dset $S fast issued [dict create token t3 mechanism HT-SHA-256-NONE count 4 expiry "" invalidate 0]
    tacky::xmpp::session::configure $S -domain example.test -username me -password "" -fast-token t2 -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 0
    lappend r [issued]
    tacky::xmpp::session::configure $S -domain example.test -username me -password "" -fast-token t3 -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 1
    lappend r [stored] [issued]
    ::tacky::xmpp::session::Dset $S fast issued [dict create token t4 mechanism HT-SHA-256-NONE count 0 expiry "" invalidate 0]
    tacky::xmpp::session::configure $S -domain example.test -username me -password "" -fast-token linked -fast-token-mechanism HT-SHA-256-NONE
    lappend r [stored] [issued]
    tacky::xmpp::session::configure $S -domain example.test -username me -password "" -fast-token linked -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 9
    tacky::xmpp::session::configure $S -domain example.test -username me -password "" -fast-token linked -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 2
    lappend r [stored]
} -result {{t1 5 0} t2 {t2 0 0} {} t3 {t3 4 0} {} {linked {} 0} {} {linked 9 0}}

test life-peer-refused-token-falls-back-and-gets-a-new-one {against the peer: a token it never issued is refused, reported by name, the password signs in with -PLUS and asks for a new -EXPR token (sasl2.rs a_refused_token_falls_back_to_the_password_and_gets_a_new_one)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -fast-token never-issued -fast-token-mechanism HT-SHA-256-EXPR
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b]
    linked $p {} $b
    set rej [wait fast_token_rejected]
    set ok [until {[st ready]}]
    set tok [wait fast_token]
    set reqs [peer_sasl2 $p]
    list [dict get [lindex $reqs 0] mechanism] [dict get [lindex $reqs 1] mechanism] [dict get [lindex $reqs 1] fast] \
        [dict get [lindex $reqs 1] request_token] [dict get $rej condition] [dict get $rej token] $ok \
        [dict get $tok mechanism] [st last_error]
} -cleanup {
    cut
} -result {HT-SHA-256-EXPR SCRAM-SHA-256-PLUS 0 HT-SHA-256-EXPR not-authorized never-issued 1 HT-SHA-256-EXPR {}}

test life-peer-rotation-presents-the-new-token-once-stored {against a rotating peer with autoreconnect: the token goes out with the host's count + 1, a new one comes back; once the host has stored it the redial presents it from count 1, and the session resumes inside the login (sasl2.rs after_a_rotation_the_automatic_reconnect_presents_the_new_token_with_a_fresh_count)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -password "" -fast-token first -fast-token-mechanism HT-SHA-256-EXPR -fast-token-count 6 \
        -autoreconnect 1 -backoff {20}
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens first -rotate-tokens 1]
    linked $p {} $b
    set used [wait fast_token_used]
    until {[st ready]}
    set tok [wait fast_token]
    tacky::xmpp::session::fast_token_stored $::arig::S [dict get $tok token]
    set st1 [stored]
    $p drop
    set re [redial $p {} $b]
    set ok [until {[st ready]}]
    set reqs [peer_sasl2 $p]
    set r2 [lindex [of [notable] ready] end]
    list [dict get [lindex $reqs 0] count] [dict get $used count] [dict get $used token] \
        [expr {[dict get $tok token] ne "first"}] [lindex $st1 0] $re $ok [dict get [lindex $reqs 1] count] \
        [dict get [lindex $reqs 1] mechanism] [dict get $r2 resumed]
} -cleanup {
    cut
} -match glob -result {7 7 first 1 fast-token-* 1 1 1 HT-SHA-256-EXPR 1}

test life-peer-current-and-next-presented-only-once-stored {against ejabberd's current-and-next rotation: without the host's acknowledgement the redial presents the stored token counting on; a newer issue replaces the one pending, so the older acknowledgement is stale; after the newest is stored it goes out from count 1 (sasl2.rs a_rotated_token_is_presented_only_once_the_host_has_stored_it)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -password "" -fast-token first -fast-token-mechanism HT-SHA-256-EXPR -fast-token-count 6 \
        -autoreconnect 1 -backoff {20}
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens first -rotate-tokens 1 -rotate-keeps-current 1]
    linked $p {} $b
    until {[st ready]}
    set second [dict get [wait fast_token] token]
    set r [list [dict get [lindex [peer_sasl2 $p] 0] count] [lindex [stored] 0]]
    $p drop
    redial $p {} $b
    lappend r [until {[st ready]}] [dict get [lindex [peer_sasl2 $p] end] count]
    set third [dict get [wait fast_token] token]
    lappend r [expr {$third ne $second}]
    tacky::xmpp::session::fast_token_stored $::arig::S $second
    lappend r [lindex [stored] 0]
    tacky::xmpp::session::fast_token_stored $::arig::S $third
    lappend r [expr {[lindex [stored] 0] eq $third}]
    $p drop
    redial $p {} $b
    lappend r [until {[st ready]}] [dict get [lindex [peer_sasl2 $p] end] count] [of [notable] auth_error]
} -cleanup {
    cut
} -result {7 first 1 8 1 first 1 1 1 {}}

test life-close-keeps-the-token-events {a close right after the <success/> keeps the token issued and the sign-in pin grown (since 1.3.8) for the host, ahead of the one disconnected, and drops the rest (sasl2.rs a_close_keeps_the_token_events_the_host_has_not_drained)} -body {
    arig::new
    arig::open
    feats [sasl2 1]
    events
    mockstream::element [arig::h] [bound_success]
    tacky::xmpp::session::close $::arig::S
    set ev [lsearch -all -inline -not -index 1 [events] log]
    list [lmap e [lrange $ev 0 1] {dict get $e type}] [dict get [lindex $ev end] type] [dict get [lindex $ev end] state] \
        [lsearch -index 1 $ev ready]
} -result {{sasl_pin fast_token} state disconnected -1}

test life-peer-refused-token-not-presented-again {against the peer with autoreconnect: a refused token is forgotten, so the redials after the password login present the token issued in its place and never the refused one (sasl2.rs a_refused_token_is_not_presented_again_by_the_redials_that_follow)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -fast-token never-issued -fast-token-mechanism HT-SHA-256-EXPR -autoreconnect 1 -backoff {20}
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b]
    linked $p {} $b
    set rej [wait fast_token_rejected]
    until {[st ready]}
    set tok [wait fast_token]
    tacky::xmpp::session::fast_token_stored $::arig::S [dict get $tok token]
    set r [list [dict get $rej token]]
    foreach i {1 2} {
        $p drop
        redial $p {} $b
        lappend r [until {[st ready]}]
        set d [lindex [peer_sasl2 $p] end]
        lappend r [dict get $d mechanism] [dict get $d fast]
    }
    lappend r [expr {[lindex [stored] 0] eq [dict get $tok token]}] [of [notable] fast_token_rejected]
} -cleanup {
    cut
} -result {never-issued 1 HT-SHA-256-EXPR 1 1 HT-SHA-256-EXPR 1 1 {}}

test life-token-login-asks-for-no-upgrade {a token login has no password to derive from: no XEP-0480 upgrade is asked for (sasl2.rs a_token_login_asks_for_no_upgrade)} -body {
    set b [dict create exporter $::arig::EX]
    arig::new -fast-token pre -fast-token-mechanism HT-SHA-256-EXPR
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens pre -offer-upgrades UPGR-SCRAM-SHA-256]
    linked $p {} $b
    list [until {[st ready]}] [dict get [lindex [peer_sasl2 $p] 0] upgrades] [lsearch -index 0 [$p events] upgraded]
} -cleanup {
    cut
} -result {1 {} -1}

test life-token-never-in-a-log {no log line or error text carries a token, the password or the OAuth token through a token sign-in, a rotation and a refusal} -body {
    arig::new -password s3cret-pw -oauth-token s3cret-oauth -fast-token s3cret-tok -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [sasl2 1]
    el [failure2]
    el [bound_success]
    set text ""
    foreach e [events] {
        if {[dict get $e type] in {log auth_error disconnected conn_error}} { append text $e }
    }
    list [string first s3cret $text] [string first tok-1 $text]
} -result {-1 -1}

# -- over the stream core's relay: the HT proofs against the real channel ------------

test relay-expr-token-issued-and-signing-in {over the relay: a password login is issued an -EXPR token bound to its connection; the token, and no password, signs in on the next connection, the proof checked by the peer against that connection's own exporter, over direct TLS and STARTTLS (sasl2.rs a_token_signs_in_bound_to_the_tls_exporter, _over_starttls, a_token_issued_over_direct_tls_signs_in_bound_over_starttls, over the real stream)} -constraints relay -body {
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
        -relay 1 -offer-sasl2 1 -offer-fast 1]
    arig::relayed $p direct
    set r [list [until {[st ready]} 10000]]
    set tok [wait fast_token]
    lappend r [dict get $tok mechanism]
    foreach mode {starttls direct} {
        arig::unrelay
        arig::relayed $p $mode {} [list -password "" -fast-token [dict get $tok token] -fast-token-mechanism [dict get $tok mechanism]]
        lappend r [until {[st ready]} 10000]
        set d [lindex [peer_sasl2 $p] end]
        lappend r [dict get $d mechanism] [dict get $d fast] [dict get [st link] channel_binding]
    }
    set r
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 HT-SHA-256-EXPR 1 HT-SHA-256-EXPR 1 tls-exporter 1 HT-SHA-256-EXPR 1 tls-exporter}

test relay-expr-token-over-tls12 {over the relay speaking TLS 1.2: an -EXPR token held from before is presented with the connection's TLS 1.2 exporter, which the peer checks, rather than reported unusable (sasl2.rs an_exporter_bound_token_held_from_before_still_signs_in_over_tls_1_2, over the real stream)} -constraints relay -body {
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
        -relay 1 -offer-sasl2 1 -offer-fast 1 -fast-tokens pre]
    arig::relayed $p direct --tls12 [list -password "" -fast-token pre -fast-token-mechanism HT-SHA-256-EXPR]
    list [until {[st ready]} 10000] [dict get [lindex [peer_sasl2 $p] 0] mechanism] [dict get [st link] tls_version] \
        [string match "*tls=TLSv1.2 exporter=- tls12-exporter=*" [lindex [lsearch -inline -index 0 [$p events] relay] 1]]
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 HT-SHA-256-EXPR TLSv1.2 1}

test relay-wrong-binding-refused {over the relay, a token bound to another connection's exporter cannot pass for this one: the peer computes the proof against its own channel and the login fails (what makes -EXPR a binding)} -constraints relay -body {
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
        -relay 1 -offer-sasl2 1 -offer-fast 1 -fast-tokens pre]
    # The session's binding bytes are another connection's: the real stream
    # is wrapped before the dial so that `binding` answers wrong.
    mockstream::uninstall
    rename ::tacky::core::stream ::tacky::stream__relaytest
    proc ::tacky::core::stream {sub args} {
        if {$sub eq "binding"} { return [binary format cu* [lrepeat 32 1]] }
        tailcall ::tacky::stream__relaytest $sub {*}$args
    }
    arig::relayed $p direct {} [list -password "" -fast-token pre -fast-token-mechanism HT-SHA-256-EXPR]
    set e [wait auth_error 10000]
    list [dict get $e condition] [dict get $e relink]
} -cleanup {
    if {[info commands ::tacky::stream__relaytest] ne ""} {
        rename ::tacky::core::stream {}
        rename ::tacky::stream__relaytest ::tacky::core::stream
    }
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {not-authorized 1}

# -- the audit of 2026-10-07 ----------------------------------------------------------------

test ht-peer-token-only-under-its-mechanism {against the peer: a token issued for -EXPR presented under -NONE is refused, its binding being part of what it proves; under -EXPR it signs in} -body {
    set b [dict create exporter $::arig::EX]
    set out {}
    foreach m {HT-SHA-256-NONE HT-SHA-256-EXPR} {
        arig::new -password "" -fast-token pre -fast-token-mechanism $m
        set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -fast-tokens {{pre HT-SHA-256-EXPR}}]
        linked $p {} $b
        if {$m eq "HT-SHA-256-NONE"} {
            set e [wait auth_error]
            lappend out [dict get $e condition] [dict get $e relink]
        } else {
            lappend out [until {[st ready]}]
        }
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {not-authorized 1 1}

test life-empty-token-after-invalidate-is-no-replacement {a <token/> naming no token after a login with invalidate is no replacement: the spent token is reported dead and dropped} -body {
    arig::new -password "" -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE -fast-token-invalidate 1
    arig::open
    feats [sasl2 1]
    el [token_success secret-token "<token xmlns='$NS_FAST'/>"]
    set ev [without_used [notable]]
    list [lmap e $ev {dict get $e type}] [dict get [lindex $ev 1] condition] [lindex [stored] 0]
} -result {{ready fast_token_rejected} invalidated {}}
