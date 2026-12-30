# tacky/xmpp/session/sasl.tcl: RFC 6120 SASL and XEP-0388 SASL2, the mechanism
# policy and what rides on it (R1-R4, R8 and R9 of the stream-core design).
# The cases are the Tcl ports of the Rust session's: the transcript ones
# (sasl2_stream.rs, spec_stream.rs, negotiate.rs, stream_edges.rs) against a
# scripted server over mock_stream.tcl, PLAIN on an encrypted stream keeping
# them deterministic as there; the exchange ones (sasl2.rs, tls.rs's policy
# cases) against fakepeer.tcl linked over loopback, which checks SCRAM and
# -PLUS for real against the binding bytes both ends are given. Each case
# names the Rust test it ports.
package require tcltest
namespace import ::tcltest::*
source [file join [file dirname [file normalize [info script]]] session_auth_rig.tcl]

namespace eval ::arig {
    namespace export out feats el child attr body initial shape of notable types events st \
        peer linked until wait cut sasl2 bound_success token_success ht
}
namespace import ::arig::*

set NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
set NS_SASL2 urn:xmpp:sasl:2
set NS_BIND2 urn:xmpp:bind:0
set NS_SM urn:xmpp:sm:3
set NS_FAST urn:xmpp:fast:0
set NS_CARBONS urn:xmpp:carbons:2
set NS_CSI urn:xmpp:csi:0
set NS_UPGRADE urn:xmpp:sasl:upgrade:0
set NS_SCRAM_UPGRADE urn:xmpp:scram-upgrade:0

# The pre-auth features with only an RFC 6120 list.
proc mechs {args} {
    set m ""
    foreach x $args { append m "<mechanism>$x</mechanism>" }
    return "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>$m</mechanisms>"
}

proc cbtypes {args} {
    set x "<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'>"
    foreach t $args { append x "<channel-binding type='$t'/>" }
    return "$x</sasl-channel-binding>"
}

# The reason of the auth_error among the events, "" when none.
proc auth_reason {events} {
    set e [lindex [of $events auth_error] 0]
    if {$e eq ""} { return "" }
    return [dict get $e reason]
}

# What a session picks for FEATURES (XML) on a stream opened with LINK and
# BINDINGS, without sending anything: sasl::Mechanisms.
proc pick {features {link {}} {bindings {}} args} {
    arig::new {*}$args
    tacky::xmpp::session::connect $::arig::S
    set h [arig::h]
    dict for {t b} $bindings { mockstream::binding $h $t $b }
    mockstream::opened $h [arig::link $link]
    arig::drain
    set node [mockstream::Parse "<stream:features>$features</stream:features>"]
    return [::tacky::xmpp::session::sasl::Mechanisms $::arig::S $node]
}

# -- R1: SASL2 in one round trip -------------------------------------------------

test sasl2-one-element-binds-and-asks-for-a-token {a password login authenticates, binds and asks for a token in one <authenticate/> (sasl2_stream.rs a_password_login_authenticates_binds_and_asks_for_a_token_in_one_element)} -body {
    arig::new
    arig::open
    arig::feats [sasl2 1]
    set w [out]
    set a [lindex $w 0]
    set ua [child $a user-agent $NS_SASL2]
    set bind [child $a bind $NS_BIND2]
    set r [list [llength $w] [dict get $a tag] [attr $a mechanism] [initial $a] \
        [string length [attr $ua id]] [regexp -all -- - [attr $ua id]] \
        [body [child $ua software $NS_SASL2]] [body [child $bind tag $NS_BIND2]] \
        [attr [child $bind enable $NS_SM] resume] [expr {[child $bind enable $NS_CARBONS] ne ""}] \
        [attr [child $a request-token $NS_FAST] mechanism] [child $a fast $NS_FAST] [child $a resume $NS_SM]]
    el [bound_success]
    set ev [notable]
    lappend r [lmap e $ev {dict get $e type}] [dict get [lindex [of $ev ready] 0] jid] \
        [dict get [lindex [of $ev ready] 0] inline] [dict get [lindex [of $ev fast_token] 0] mechanism] \
        [st sm_enabled] [st resumable] [dict get [st link] sasl2] [dict get [st link] bind2]
} -result [list 1 authenticate PLAIN "\x00me\x00secret" 36 4 libtacky libtacky true 1 HT-SHA-256-NONE {} {} \
    {ready fast_token} me@example.test/abc {urn:xmpp:sm:3 urn:xmpp:carbons:2} HT-SHA-256-NONE 1 1 1 1]

test sasl2-user-agent-id-stable-and-the-hosts {the user-agent id is a UUID derived from the account and resource, the same every time, the host's when it gives one (sasl2_stream.rs the_user_agent_id_is_stable_and_the_hosts_when_given)} -body {
    set ids {}
    foreach {res given} {desk "" desk "" phone "" desk 11111111-2222-4333-8444-555555555555} {
        arig::new -resource $res -user-agent-id $given
        arig::open
        arig::feats [sasl2 0]
        lappend ids [attr [child [lindex [out] 0] user-agent $NS_SASL2] id]
    }
    list [expr {[lindex $ids 0] eq [lindex $ids 1]}] [expr {[lindex $ids 0] ne [lindex $ids 2]}] [lindex $ids 3] \
        [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} [lindex $ids 0]]
} -result {1 1 11111111-2222-4333-8444-555555555555 1}

test sasl2-user-agent-id-is-the-rust-sessions {the derived id for me@example.test/desk is the one the Rust session derived but for its version nibble, pinned (SHA-256 over the seed UserAgent in sasl.tcl spells out, the Rust crate's name and user@domain/resource), as a UUID v4, which XEP-0388 requires and MongooseIM enforces} -body {
    arig::new
    ::tacky::xmpp::session::sasl::UserAgent $::arig::S
} -result ae321a48-2d7e-49f9-b623-4ac67ce7d25e

test sasl2-device-and-software-named {-device-name and -software go into <user-agent/> and the Bind 2 tag} -body {
    arig::new -device-name "Ann's phone" -software anotherim
    arig::open
    arig::feats [sasl2 0]
    set a [lindex [out] 0]
    set ua [child $a user-agent $NS_SASL2]
    list [body [child $ua software $NS_SASL2]] [body [child $ua device $NS_SASL2]] \
        [body [child [child $a bind $NS_BIND2] tag $NS_BIND2]]
} -result {anotherim {Ann's phone} anotherim}

test sasl2-a-chosen-resource-is-the-bind-2-tag {-bind-tag, the resource the user chose (account set -resource), goes as the Bind 2 tag; <software/> stays the client's name} -body {
    arig::new -software anotherim -bind-tag "my desk"
    arig::open
    arig::feats [sasl2 0]
    set a [lindex [out] 0]
    list [body [child [child $a user-agent $NS_SASL2] software $NS_SASL2]] \
        [body [child [child $a bind $NS_BIND2] tag $NS_BIND2]]
} -result {anotherim {my desk}}

test sasl2-success-without-bound-continues-with-features {a <success/> that binds nothing is followed by the features on the same stream and the RFC 6120 bind, no header between (sasl2_stream.rs a_success_without_bound_continues_with_the_features_and_no_restart)} -body {
    arig::new
    arig::open
    arig::feats [sasl2 0]
    out
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test</authorization-identifier></success>"
    set w1 [out]
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='$NS_SM'/>"
    set w2 [out]
    list [llength $w1] [shape $w2] [llength [mockstream::headers [arig::h]]] [::tacky::xmpp::session::Get $::arig::S phase] [types]
} -result {0 iq 1 bind {}}

test sasl2-resume-goes-inline-and-resumed-is-ready-at-once {a held id rides inside the <authenticate/> with a bind behind it, and <resumed/> is Ready at once; a refusal keeps the bind (sasl2_stream.rs a_resume_goes_inline_and_a_resumed_stream_is_ready_at_once; sasl2.rs a_dropped_session_resumes_inside_the_next_authenticate)} -body {
    set p [peer -offer-sasl2 1 -answer-r 0 -tls 1]
    linked $p
    until {[st ready]}
    tacky::xmpp::session::send $::arig::S [dict create tag message ns jabber:client attrs {id m1 to you@example.test} body {} tail {} children {}]
    tacky::xmpp::session::send $::arig::S [dict create tag message ns jabber:client attrs {id m2 to you@example.test} body {} tail {} children {}]
    until {[llength [lsearch -all -index 0 [$p events] stanza]] == 2}
    $p drop 1
    until {![st connected] || [st state] in {waiting disconnected}}
    set resumable [st resumable]
    events
    linked $p
    until {[st ready]}
    set s2 [lindex [lsearch -all -inline -index 0 [$p events] sasl2] end]
    set d [lindex $s2 1]
    set ev [notable]
    set acked [lindex [of $ev acked] 0]
    list $resumable [dict get $d resume] [dict get $d bind] \
        [dict get [lindex [of $ev ready] 0] resumed] [dict get [lindex [of $ev ready] 0] inline] \
        [lmap n [dict get $acked stanzas] {dict get $n attrs id}] [dict get [st link] resumed] \
        [until {[lsearch -index 0 -all [$p events] stanza] ne "" && [llength [lsearch -all -index 0 [$p events] stanza]] >= 3}]
} -cleanup {
    cut
} -result {1 sid-2 1 1 {} m1 1 1}

test sasl2-refused-inline-resume-binds-and-keeps-failed-h {an inline resume the server refuses with <failed h/> beside <bound/> is a fresh bind, the count confirming what it had (sasl2_stream.rs, the refusal half)} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id prev-1
    ::tacky::xmpp::session::Dset $::arig::S sm durable_h 5
    arig::open
    arig::feats [sasl2 0]
    set a [lindex [out] 0]
    set r [child $a resume $NS_SM]
    set before [list [attr $r previd] [attr $r h] [attr [child [child $a bind $NS_BIND2] enable $NS_SM] resume]]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>\
        <failed xmlns='$NS_SM' h='0'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>\
        <bound xmlns='$NS_BIND2'><enabled xmlns='$NS_SM' id='resume-2' resume='true'/></bound></success>"
    set ev [notable]
    list {*}$before [dict get [lindex [of $ev ready] 0] resumed] [::tacky::xmpp::session::Dget $::arig::S sm id]
} -result {prev-1 5 true 0 resume-2}

test sasl2-resume-without-room-goes-out-after-success {a server whose offer has no inline <sm/> is not asked about the resume inside the <authenticate/>; it goes out once the post-auth features offer <sm/> (sasl2_stream.rs a_resume_the_sasl2_offer_had_no_room_for_goes_out_after_the_success)} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id sid-1
    ::tacky::xmpp::session::Dset $::arig::S sm durable_h 7
    arig::open
    feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>"
    set a [lindex [out] 0]
    set inline [child $a resume $NS_SM]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test</authorization-identifier></success>"
    set w1 [out]
    set ev1 [types]
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='$NS_SM'/>"
    set w2 [out]
    list $inline [llength $w1] $ev1 [shape $w2] [attr [lindex $w2 0] previd] [attr [lindex $w2 0] h] [st resumable]
} -result {{} 0 {} resume sid-1 7 1}

test sasl2-server-without-sasl2-gets-rfc-6120 {a server without SASL2 gets the RFC 6120 <auth/> (sasl2_stream.rs a_server_without_sasl2_gets_the_rfc_6120_login)} -body {
    arig::new
    arig::open
    feats [mechs PLAIN]
    shape [out]
} -result auth:PLAIN

test sasl2-peer-without-sasl2-binds-the-old-way {against the peer: RFC 6120 SCRAM for real, the restart, the bind with the resource asked for, SM, and no <authenticate/> (sasl2.rs a_peer_without_sasl2_still_binds_the_old_way)} -body {
    set p [peer]
    linked $p
    until {[st ready]}
    set ev [notable]
    set r [lindex [of $ev ready] 0]
    list [dict get $r jid] [dict get $r resumed] [dict get $r inline] [st sm_enabled] \
        [llength [lsearch -all -index 0 [$p events] sasl2]] [lindex [lsearch -inline -index 0 [$p events] auth] 1] \
        [dict get [st link] sasl_mechanism]
} -cleanup {
    cut
} -result {me@example.test/desk 0 {} 1 0 SCRAM-SHA-256 SCRAM-SHA-256}

test sasl2-peer-scram-plus-binds-inline-and-gets-an-expr-token {against the peer over TLS 1.3: SCRAM-SHA-256-PLUS over the exporter checked for real, Bind 2 with SM and carbons, a token asked for -EXPR, stanzas both ways (sasl2.rs a_password_login_binds_inline_and_receives_an_exporter_bound_token, and over STARTTLS)} -body {
    set out {}
    foreach direct {1 0} {
        arig::new
        set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings [dict create exporter $::arig::EX end-point $::arig::EP]]
        linked $p [dict create direct_tls $direct] [dict create exporter $::arig::EX end-point $::arig::EP]
        until {[st ready]}
        set tok [wait fast_token]
        set d [lindex [lsearch -inline -index 0 [$p events] sasl2] 1]
        set ev [notable]
        tacky::xmpp::session::send $::arig::S [dict create tag message ns jabber:client attrs {id out to you@example.test} body {} tail {} children {}]
        set got [until {[llength [lsearch -all -index 0 [$p events] stanza]] == 1}]
        $p send message -to me@example.test/peer-res -id in
        set in [wait stanza]
        lappend out [list [dict get $d mechanism] [dict get $d bind] [dict get $d sm_inline] [dict get $d carbons_inline] \
            [dict get $d request_token] [lindex [lsearch -inline -index 0 [$p events] scram] 1] \
            [dict get $tok mechanism] [expr {[dict get $tok token] in [$p tokens]}] \
            [dict get [st link] channel_binding] $got [dict get $in node attrs id]]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result [lrepeat 2 {SCRAM-SHA-256-PLUS 1 1 1 HT-SHA-256-EXPR tls-exporter HT-SHA-256-EXPR 1 tls-exporter 1 in}]


# A SCRAM server-first answering the client-first in NODE (an <auth/> or an
# <authenticate/>), as a challenge in NS, with EXTRA after i=.
proc challenge {node ns {i 4096} {extra ""}} {
    set first [encoding convertfrom utf-8 [initial $node]]
    regexp {r=([^,]+)} $first -> nonce
    set sf "r=${nonce}srv,s=[binary encode base64 salt],i=$i$extra"
    return "<challenge xmlns='$ns'>[binary encode base64 $sf]</challenge>"
}

# -- R2: the mechanism policy ------------------------------------------------------

test policy-order-plus-then-plain-scram-then-plain {-PLUS (SHA-256, then SHA-1) before any unbound SCRAM, SHA-1 after every SHA-256, PLAIN last; y when bindable and not offered -PLUS (auth.rs scram_sha_1_is_taken_after_every_sha_256_and_its_plus_before_them_unbound)} -body {
    set ex [dict create exporter $::arig::EX]
    list [pick [mechs PLAIN SCRAM-SHA-1 SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS] {} $ex] \
         [pick [mechs SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-1] {} $ex] \
         [pick [mechs SCRAM-SHA-1-PLUS SCRAM-SHA-256] {} {}] \
         [pick [mechs SCRAM-SHA-1 PLAIN] {} $ex] \
         [pick [mechs PLAIN] {} {}]
} -result {SCRAM-SHA-256-PLUS SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-1 PLAIN}

test policy-gs2-flags {the gs2 flag: p=tls-exporter for -PLUS, y for a bindable stream not offered -PLUS, n with nothing to bind (a stream in the clear), y on a stream under TLS whose binding cannot be computed, since it can bind in principle, n on the browser's wss:// whose TLS is the browser's (auth.rs, the same case's headers)} -body {
    set out {}
    foreach {offer link bindings} [list [mechs SCRAM-SHA-1-PLUS SCRAM-SHA-1] {} [dict create exporter $::arig::EX] \
                                   [mechs SCRAM-SHA-1 PLAIN] {} [dict create exporter $::arig::EX] \
                                   [mechs SCRAM-SHA-1 PLAIN] {encrypted 0 tls_version ""} {} \
                                   [mechs SCRAM-SHA-1 PLAIN] {} {} \
                                   [mechs SCRAM-SHA-1 PLAIN] {tls_version ""} {}] {
        arig::new
        arig::open $link $bindings
        feats $offer
        lappend out [lindex [split [encoding convertfrom utf-8 [initial [lindex [out] 0]]] ,] 0]
    }
    set out
} -result {p=tls-exporter y n y n}

test policy-gs2-websocket-says-n {RFC 7395: a WebSocket stream not offered -PLUS says n though this client runs its TLS and has the exporter, since the XMPP server behind the HTTP layer is handed no binding (ejabberd refuses y there with Invalid channel binding); offered -PLUS it binds as a TCP stream does; the same offer over TCP, STARTTLS or direct TLS, says y} -body {
    set ex [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    set ws {-url wss://example.test/xmpp-websocket}
    foreach {offer cfg link} [list [mechs SCRAM-SHA-512 SCRAM-SHA-256 PLAIN] $ws {transport websocket} \
                                   [mechs SCRAM-SHA-1 PLAIN] $ws {transport websocket} \
                                   [mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256] $ws {transport websocket} \
                                   [mechs SCRAM-SHA-256 PLAIN] {} {transport tcp} \
                                   [mechs SCRAM-SHA-256 PLAIN] {-tls direct} {transport tcp direct_tls 1}] {
        arig::new {*}$cfg
        arig::open $link $ex
        feats $offer
        set a [lindex [out] 0]
        lappend out [list [attr $a mechanism] [lindex [split [encoding convertfrom utf-8 [initial $a]] ,] 0]]
    }
    set out
} -result {{SCRAM-SHA-256 n} {SCRAM-SHA-1 n} {SCRAM-SHA-256-PLUS p=tls-exporter} {SCRAM-SHA-256 y} {SCRAM-SHA-256 y}}

test policy-plus-only-for-a-named-type {XEP-0440: -PLUS for the exporter when named; tls-server-end-point alone (ejabberd) binds -PLUS to the certificate's hash, signed into c=; that list without the hash, or naming only tls-unique, is refused before anything is sent; no types named takes the list at its word (spec_stream.rs plus_is_taken_only_for_a_channel_binding_type_the_server_named)} -body {
    set plus [mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256]
    set both [dict create exporter $::arig::EX end-point $::arig::EP]
    set r [list [pick "$plus[cbtypes tls-exporter]" {} [dict create exporter $::arig::EX]]]
    arig::new
    arig::open {} $both
    feats "$plus[cbtypes tls-server-end-point]"
    set a [lindex [out] 0]
    set first [encoding convertfrom utf-8 [initial $a]]
    el [challenge $a $NS_SASL]
    set resp [lindex [out] 0]
    set final [encoding convertfrom utf-8 [binary decode base64 [dict get $resp body]]]
    regexp {^c=([^,]+),} $final -> c
    lappend r [attr $a mechanism] [string range $first 0 23] \
        [expr {[binary decode base64 $c] eq "p=tls-server-end-point,,$::arig::EP"}]
    foreach {feat bindings} [list "$plus[cbtypes tls-server-end-point]" [dict create exporter $::arig::EX] \
                                  "$plus[cbtypes tls-unique]" $both "$plus[cbtypes tls-unique]" [dict create exporter $::arig::EX]] {
        arig::new
        arig::open {} $bindings
        feats $feat
        set w [out]
        set reason [auth_reason [notable]]
        lappend r [llength $w] [regexp {binds SCRAM only to (tls-server-end-point|tls-unique)} $reason]
    }
    lappend r [pick $plus {} [dict create exporter $::arig::EX]]
} -result {SCRAM-SHA-256-PLUS SCRAM-SHA-256-PLUS p=tls-server-end-point,, 1 0 1 0 1 0 1 SCRAM-SHA-256-PLUS}

test policy-end-point-select-with-cases {the end-point rules beside the exporter: both named takes the exporter; TLS 1.2 with the end point named binds to it; TLS 1.2 naming nothing is n; not offered -PLUS is y; an empty list is refused; TLS 1.2 naming the end point alone on a stream that cannot compute it (a certificate signed with a hash RFC 5929 names no binding for) is refused, not answered with n (auth.rs a_server_binding_only_to_tls_server_end_point_gets_scram_plus_bound_to_its_certificate)} -body {
    set offer [mechs SCRAM-SHA-1-PLUS SCRAM-SHA-1 PLAIN]
    set tls12 {tls_version TLSv1.2}
    set out {}
    foreach {link feat bindings} [list \
            {} "$offer[cbtypes tls-server-end-point tls-exporter]" [dict create exporter $::arig::EX end-point $::arig::EP] \
            $tls12 "$offer[cbtypes tls-server-end-point]" [dict create end-point $::arig::EP] \
            $tls12 $offer [dict create end-point $::arig::EP] \
            $tls12 [mechs SCRAM-SHA-1 PLAIN] [dict create end-point $::arig::EP] \
            {} "$offer[cbtypes]" [dict create exporter $::arig::EX end-point $::arig::EP] \
            $tls12 "$offer[cbtypes tls-server-end-point]" {}] {
        arig::new
        arig::open $link $bindings
        feats $feat
        set w [out]
        if {[llength $w]} {
            lappend out [attr [lindex $w 0] mechanism]:[lindex [split [encoding convertfrom utf-8 [initial [lindex $w 0]]] ,] 0]
        } else {
            set r [auth_reason [notable]]
            lappend out [expr {[string match *only*no\ type* $r] ? "no-type"
                : [string match *only\ to\ tls-server-end-point*offer\ no\ channel\ binding* $r] ? "no-binding" : $r}]
        }
    }
    set out
} -result {SCRAM-SHA-1-PLUS:p=tls-exporter SCRAM-SHA-1-PLUS:p=tls-server-end-point SCRAM-SHA-1:n SCRAM-SHA-1:y no-type no-binding}

test policy-plain-refused-in-the-clear {PLAIN offered on an unencrypted stream is refused, the password never sent (negotiate.rs plain_is_refused_on_an_unencrypted_stream)} -body {
    arig::new
    arig::open {encrypted 0 tls_version ""}
    feats [mechs PLAIN]
    list [llength [out]] [auth_reason [notable]]
} -result {0 {authentication failed: server offered only PLAIN on an unencrypted stream}}

test policy-nothing-usable {an offer of nothing this client speaks is "no supported SASL mechanism offered"} -body {
    arig::new
    arig::open
    feats [mechs DIGEST-MD5 CRAM-MD5]
    list [llength [out]] [auth_reason [notable]]
} -result {0 {no supported SASL mechanism offered}}

test policy-peer-tls12-scram-y-and-an-endp-token {against the peer over TLS 1.2 (no exporter) offering no -PLUS: plain SCRAM with y, the token asked for -ENDP, and that token signs in over TLS 1.2 checked against the peer's certificate hash (sasl2.rs over_tls_1_2_nothing_is_bound_to_the_exporter_and_the_token_to_the_certificate; a SASL2 peer offering -PLUS there names its types, XEP-0440 rule 4)} -body {
    set b [dict create end-point $::arig::EP]
    arig::new
    set p [peer -offer-sasl2 1 -offer-fast 1 -tls 1 -bindings $b -password-mechanisms SCRAM-SHA-256]
    linked $p {tls_version TLSv1.2} [dict create end-point $::arig::EP tls12-exporter $::arig::EX]
    until {[st ready]}
    set tok [wait fast_token]
    set d [lindex [lsearch -inline -index 0 [$p events] sasl2] 1]
    set r [list [dict get $d mechanism] [lindex [lsearch -inline -index 0 [$p events] scram] 1] [dict get $d request_token] [dict get $tok mechanism]]
    cut
    set ::arig::Peer ""
    arig::new -password "" -fast-token [dict get $tok token] -fast-token-mechanism [dict get $tok mechanism]
    set ::arig::Peer $p
    linked $p {tls_version TLSv1.2} [dict create end-point $::arig::EP tls12-exporter $::arig::EX]
    lappend r [until {[st ready]}] [dict get [lindex [lsearch -inline -all -index 0 [$p events] sasl2] end 1] mechanism]
} -cleanup {
    cut
} -result {SCRAM-SHA-256 {} HT-SHA-256-ENDP HT-SHA-256-ENDP 1 HT-SHA-256-ENDP}

test policy-peer-end-point-only-gets-plus-on-its-certificate {against the peer naming tls-server-end-point alone: -PLUS bound to the certificate's hash over TLS 1.3 and 1.2, checked by the peer; naming the exporter as well takes the exporter (sasl2.rs a_server_naming_only_tls_server_end_point_gets_scram_plus_bound_to_its_certificate)} -body {
    set out {}
    foreach {types bindings} [list tls-server-end-point [dict create exporter $::arig::EX end-point $::arig::EP] \
                                   tls-server-end-point [dict create end-point $::arig::EP] \
                                   {tls-server-end-point tls-exporter} [dict create exporter $::arig::EX end-point $::arig::EP]] {
        arig::new
        set p [peer -offer-sasl2 1 -tls 1 -channel-binding-types $types -bindings $bindings]
        linked $p {} $bindings
        lappend out [until {[st ready]}] [lindex [lsearch -inline -index 0 [$p events] scram] 1]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {1 tls-server-end-point 1 tls-server-end-point 1 tls-exporter}

test policy-peer-naming-a-binding-the-stream-lacks-is-refused {against the peer naming only tls-unique: refused before any <authenticate/> goes out, the reason naming it (sasl2.rs a_server_naming_only_a_binding_this_stream_lacks_is_refused)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new
    set p [peer -offer-sasl2 1 -tls 1 -channel-binding-types tls-unique -bindings $b]
    linked $p {} $b
    set e [wait auth_error]
    list [string match *tls-unique* [dict get $e reason]] [llength [lsearch -all -index 0 [$p events] sasl2]] [st ready]
} -cleanup {
    cut
} -result {1 0 0}

# A SASL2 offer alone: MECHS in <authentication/>, Bind 2 and FAST inline,
# and TYPES as XEP-0440's list ("absent" for none).
proc offer2 {mechs types} {
    set m ""
    foreach x $mechs { append m "<mechanism>$x</mechanism>" }
    set cb [expr {$types eq "absent" ? "" : [cbtypes {*}$types]}]
    return "<authentication xmlns='$::NS_SASL2'>$m<inline><bind xmlns='$::NS_BIND2'/>\
        <fast xmlns='$::NS_FAST'><mechanism>HT-SHA-256-EXPR</mechanism></fast></inline></authentication>$cb"
}

test policy-sasl2-cb-rules-abort-before-anything {XEP-0440 rules 4 and 5 on SASL2, a stream that can bind: -PLUS with no types named, or types named with no -PLUS (only SCRAM-SHA-256, or it and PLAIN), sends no <authenticate/> and ends in an auth error naming the rule, the session disconnected and not redialling; with a FAST token held or under an exception the same} -body {
    set ex [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    foreach {mechs types args link} [list \
            {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} absent {} {} \
            {SCRAM-SHA-256} {tls-exporter tls-server-end-point} {} {} \
            {SCRAM-SHA-256 PLAIN} {tls-exporter} {} {} \
            {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} absent {-password "" -fast-token tok -fast-token-mechanism HT-SHA-256-EXPR} {} \
            {SCRAM-SHA-256} {tls-exporter tls-server-end-point} {-fast-token tok -fast-token-mechanism HT-SHA-256-EXPR} {} \
            {SCRAM-SHA-256-PLUS} absent {} {exception 1}] {
        arig::new -autoreconnect 1 {*}$args
        arig::open $link $ex
        feats [offer2 $mechs $types]
        set w [out]
        set ev [notable]
        set e [lindex [of $ev auth_error] 0]
        set rule [expr {$e eq "" ? "" : [lindex [regexp -inline {rule [45]} [dict get $e reason]] 0]}]
        mockstream::advance 600000
        lappend out [llength $w] $rule [st state] [llength [mockstream::handles]]
    }
    set out
} -result [list 0 {rule 4} disconnected 0 0 {rule 5} disconnected 0 0 {rule 5} disconnected 0 \
                0 {rule 4} disconnected 0 0 {rule 5} disconnected 0 0 {rule 4} disconnected 0]

test policy-sasl2-cb-rules-passing-shapes {what XEP-0440 rules 4 and 5 leave alone: on SASL2 types named with -PLUS bind it (p=tls-exporter), no types and no -PLUS is SCRAM with y, an empty list without -PLUS the same; a stream in the clear or the browser's wss:// (no TLS of its own) offered -PLUS without types or types without -PLUS says n; on RFC 6120 SASL -PLUS without types binds to the exporter and types without -PLUS get y, the XEP leaving rule 4 undefined there and rule 5 a SHOULD} -body {
    set ex [dict create exporter $::arig::EX]
    set out {}
    foreach {feat link bindings} [list \
            [offer2 {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} {tls-exporter tls-server-end-point}] {} $ex \
            [offer2 {SCRAM-SHA-256 PLAIN} absent] {} $ex \
            [offer2 {SCRAM-SHA-256} {}] {} $ex \
            [offer2 {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} absent] {encrypted 0 tls_version ""} {} \
            [offer2 {SCRAM-SHA-256} {tls-exporter}] {tls_version ""} {} \
            "[mechs SCRAM-SHA-256 SCRAM-SHA-256-PLUS]" {} $ex \
            "[mechs SCRAM-SHA-256 PLAIN][cbtypes tls-exporter tls-server-end-point]" {} $ex] {
        arig::new -allow-plain 1
        arig::open $link $bindings
        feats $feat
        set a [lindex [out] 0]
        lappend out [dict get $a tag]:[attr $a mechanism]:[lindex [split [encoding convertfrom utf-8 [initial $a]] ,] 0]
    }
    set out
} -result {authenticate:SCRAM-SHA-256-PLUS:p=tls-exporter authenticate:SCRAM-SHA-256:y authenticate:SCRAM-SHA-256:y authenticate:SCRAM-SHA-256:n authenticate:SCRAM-SHA-256:n auth:SCRAM-SHA-256-PLUS:p=tls-exporter auth:SCRAM-SHA-256:y}

test policy-sasl2-cb-rules-pick {sasl::Mechanisms reports the SASL2 refusals by rule, the passing shapes by mechanism} -body {
    set ex [dict create exporter $::arig::EX]
    list [lindex [regexp -inline {rule [45]} [pick [offer2 {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} absent] {} $ex]] 0] \
         [lindex [regexp -inline {rule [45]} [pick [offer2 {SCRAM-SHA-256} {tls-exporter}] {} $ex]] 0] \
         [pick [offer2 {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} {tls-exporter}] {} $ex]
} -result {{rule 4} {rule 5} SCRAM-SHA-256-PLUS}

test policy-peer-sasl2-cb-rules {against the peer over TLS 1.3 and SASL2: offering -PLUS with no types named (XEP-0440 rule 4) or naming tls-exporter and tls-server-end-point beside SCRAM-SHA-256 alone (rule 5) gets no <authenticate/>, an auth error naming the rule, no redial; naming them beside -PLUS signs in bound to the exporter} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    foreach {mechs types} {{SCRAM-SHA-256-PLUS SCRAM-SHA-256} absent SCRAM-SHA-256 {tls-exporter tls-server-end-point}
                           {SCRAM-SHA-256-PLUS SCRAM-SHA-256} {tls-exporter tls-server-end-point}} {
        arig::new -autoreconnect 1
        set p [peer -offer-sasl2 1 -tls 1 -bindings $b -password-mechanisms $mechs -channel-binding-types $types]
        linked $p {} $b
        until {[st ready] || [of [events] auth_error] ne "" || [st state] eq "disconnected"}
        set e [lindex [lsearch -all -inline -index 0 [$p events] scram] 0]
        lappend out [st ready] [llength [lsearch -all -index 0 [$p events] sasl2]] [lindex $e 1] [st state] \
            [lindex [regexp -inline {rule [45]} [st last_error]] 0]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {0 0 {} disconnected {rule 4} 0 0 {} disconnected {rule 5} 1 1 tls-exporter connected {}}

# -- R3: a certificate an exception let through ---------------------------------

proc refused_for_exception {} {
    set e [lindex [of [notable] auth_error] 0]
    expr {$e ne "" && [string match "*accepted only by an exception*" [dict get $e reason]]}
}

test exception-only-plain-is-not-sent-the-password {under an exception, a server offering only PLAIN is refused with the reason and sent nothing, direct TLS or STARTTLS (tls.rs a_peer_trusted_by_an_exception_that_offers_only_plain_is_not_sent_the_password)} -body {
    set out {}
    foreach direct {1 0} {
        arig::new
        arig::open [dict create exception 1 direct_tls $direct] [dict create exporter $::arig::EX end-point $::arig::EP]
        feats [mechs PLAIN]
        lappend out [llength [out]] [refused_for_exception]
    }
    set out
} -result {0 1 0 1}

test exception-scram-without-plus-gets-no-proof {under an exception, SCRAM without -PLUS (gs2 y or n alike) is refused before any proof (tls.rs a_peer_trusted_by_an_exception_that_offers_scram_without_plus_gets_no_proof)} -body {
    arig::new
    arig::open {exception 1} [dict create exporter $::arig::EX end-point $::arig::EP]
    feats [mechs SCRAM-SHA-256 SCRAM-SHA-1 PLAIN]
    list [llength [out]] [refused_for_exception]
} -result {0 1}

test exception-oauth-token-not-sent {under an exception, OAUTHBEARER and X-OAUTH2 are not sent the token, on SASL2 or RFC 6120 (tls.rs a_peer_trusted_by_an_exception_that_offers_an_oauth_mechanism_is_not_sent_the_token)} -body {
    set out {}
    foreach f [list [mechs OAUTHBEARER X-OAUTH2 SCRAM-SHA-256] [sasl2 0 "" {OAUTHBEARER X-OAUTH2}]] {
        arig::new -password "" -oauth-token the-token
        arig::open {exception 1} [dict create exporter $::arig::EX]
        feats $f
        lappend out [llength [out]] [refused_for_exception]
    }
    set out
} -result {0 1 0 1}

test oauth-token-that-reads-as-a-number {an OAuth token of digits goes out in OAUTHBEARER as it is, its zeros too, as in X-OAUTH2} -body {
    set out {}
    foreach t {0012345 0x10 1e5} {
        set S [arig::new -password "" -oauth-token $t]
        foreach kind {bearer xoauth2} {
            set first [::tacky::xmpp::session::sasl::Initial $S [dict create kind $kind mech X]]
            lappend out [regexp "(?:Bearer |\0)$t\\M" $first]
        }
    }
    set out
} -result {1 1 1 1 1 1}

test exception-select-bound-cases {the exception's other refusals and passes: nothing offered; -PLUS with nothing to bind; the end point alone with no types named (n would follow, refused); no password for -PLUS; an OAuth token held beside a password is left unsent and -PLUS proves the password; a pin is no exception (auth.rs a_stream_an_exception_let_through_uses_only_scram_plus)} -body {
    set both [dict create exporter $::arig::EX end-point $::arig::EP]
    list \
        [string match *offers\ nothing* [pick "" {exception 1} $both]] \
        [string match {*nothing to bind*} [pick [mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256] {exception 1} {}]] \
        [string match {*nothing to bind*} [pick [mechs SCRAM-SHA-1-PLUS SCRAM-SHA-1] {exception 1} [dict create end-point $::arig::EP]]] \
        [string match {*no password*} [pick [mechs OAUTHBEARER SCRAM-SHA-256-PLUS] {exception 1} $both -password "" -oauth-token tok]] \
        [pick [mechs OAUTHBEARER SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN] {exception 1} $both -oauth-token tok] \
        [pick "[mechs OAUTHBEARER SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN][cbtypes tls-server-end-point]" {exception 1} [dict create end-point $::arig::EP]] \
        [pick [mechs SCRAM-SHA-256] {exception 1 pinned 1} $both] \
        [pick [mechs PLAIN] {} $both] \
        [pick [mechs OAUTHBEARER SCRAM-SHA-256-PLUS] {} $both -oauth-token tok]
} -result {1 1 1 1 SCRAM-SHA-256-PLUS SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN OAUTHBEARER}

# The redirected dial, opened over LINK2 after the first stream (opened over
# LINK1) was sent elsewhere by see-other-host or <close see-other-uri/>.
proc redirected_open {how link1 link2} {
    if {$how eq "uri"} {
        arig::new -url wss://example.test/xmpp-websocket
        arig::open [dict merge {transport websocket} $link1]
        mockstream::footer [arig::h] {tag close ns urn:ietf:params:xml:ns:xmpp-framing attrs {see-other-uri wss://elsewhere.example/x} body {} tail {} children {}}
    } else {
        arig::new
        arig::open $link1
        arig::el "<stream:error><see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'>elsewhere.example</see-other-host></stream:error>"
    }
    arig::drain
    set h [arig::h]
    mockstream::opened $h [arig::link [expr {$how eq "uri" ? [dict merge {transport websocket} $link2] : $link2}]]
    mockstream::header $h
    arig::drain
    mockstream::take $h
    arig::notable
}

test exception-survives-a-redirect {a stream accepted only by an exception that the server redirects (see-other-host or <close see-other-uri/>) keeps the exception's rules on the redialled stream even when that one's certificate verifies: PLAIN gets no password there; a verified stream redirected stays verified, and the next dial of the configured endpoint starts from its own link} -body {
    set out {}
    foreach how {host uri} {
        redirected_open $how {exception 1} {}
        feats [mechs PLAIN]
        lappend out [llength [out]] [refused_for_exception]
        redirected_open $how {} {}
        feats [mechs PLAIN]
        lappend out [shape [out]]
    }
    redirected_open host {exception 1} {}
    arig::open {}
    feats [mechs PLAIN]
    lappend out [shape [out]]
} -result {0 1 auth:PLAIN 0 1 auth:PLAIN auth:PLAIN}

test exception-scram-few-iterations-gets-no-proof {under an exception, a server-first asking for fewer than 4096 SCRAM iterations ends the authentication with the reason and no proof goes out, so whoever holds the stream cannot have a proof that is cheap to guess the password from; 4096 is answered (since 1.2.11; since 1.3.8 the floor holds whatever the certificate, scram-few-iterations-refused-whatever-the-certificate)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set out {}
    foreach {link offer i} [list \
            {exception 1} [mechs SCRAM-SHA-256-PLUS] 1 \
            {exception 1} [mechs SCRAM-SHA-256-PLUS] 4095 \
            {exception 1} [mechs SCRAM-SHA-256-PLUS] 4096] {
        arig::new
        arig::open $link $b
        feats $offer
        el [challenge [lindex [out] 0] $NS_SASL $i]
        set reason [auth_reason [notable]]
        lappend out [shape [out]] [string match "*asks for $i SCRAM iterations*fewer than 4096*" $reason]
    }
    set out
} -result {{} 1 {} 1 response 0}

test exception-peer-scram-plus-signs-in-bound {under an exception, a peer offering -PLUS gets the login bound to the exporter, checked by the peer (tls.rs a_peer_trusted_by_an_exception_that_offers_scram_plus_is_signed_in_to_bound)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new
    set p [peer -tls 1 -bindings $b -iterations 4096]
    linked $p {exception 1 direct_tls 1} $b
    list [until {[st ready]}] [lindex [lsearch -inline -index 0 [$p events] scram] 1] [dict get [st link] sasl_mechanism]
} -cleanup {
    cut
} -result {1 tls-exporter SCRAM-SHA-256-PLUS}

test exception-peer-pinned-is-not-held-to-binding {a pinned certificate is trusted as a verified one: SCRAM without -PLUS is used (tls.rs a_pinned_certificate_is_not_held_to_channel_bound_mechanisms)} -body {
    arig::new
    set p [peer -tls 1 -password-mechanisms SCRAM-SHA-256]
    linked $p {exception 0 pinned 1} [dict create exporter $::arig::EX]
    list [until {[st ready]}] [dict get [st link] sasl_mechanism]
} -cleanup {
    cut
} -result {1 SCRAM-SHA-256}

# -- the certificate-pin rule (since 1.3.8, audit 2026-12-07 I1) -------------------

proc refused_for_pin {} {
    set e [lindex [of [notable] auth_error] 0]
    expr {$e ne "" && [string match "*accepted only by a pin*" [dict get $e reason]]}
}

test pin-rule-select-cases {a certificate only a pin let through: PLAIN alone is refused; SCRAM is taken, -PLUS where it binds and plain SCRAM where it cannot; an OAuth token held beside a password is left unsent; an OAuth token alone, OAUTHBEARER or X-OAUTH2, is not sent; OAuth discovery is not run; a verified stream is not held to any of it} -body {
    set both [dict create exporter $::arig::EX end-point $::arig::EP]
    list \
        [string match {*accepted only by a pin*offers PLAIN*} [pick [mechs PLAIN] {pinned 1} $both]] \
        [pick [mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN] {pinned 1} $both] \
        [pick [mechs SCRAM-SHA-1 PLAIN] {pinned 1} {}] \
        [pick [mechs OAUTHBEARER SCRAM-SHA-256 PLAIN] {pinned 1} $both -oauth-token tok] \
        [string match {*accepted only by a pin*no password*} [pick [mechs OAUTHBEARER X-OAUTH2 SCRAM-SHA-256] {pinned 1} $both -password "" -oauth-token tok]] \
        [string match {*accepted only by a pin*OAuth discovery*} [pick [mechs OAUTHBEARER] {pinned 1} $both -oauth-discover 1]] \
        [pick [mechs PLAIN] {pinned 0} $both] \
        [pick [mechs OAUTHBEARER SCRAM-SHA-256] {} $both -oauth-token tok]
} -result {1 SCRAM-SHA-256-PLUS SCRAM-SHA-1 SCRAM-SHA-256 1 1 PLAIN OAUTHBEARER}

test pin-rule-plain-is-not-sent-the-password {under a pin, a server offering only PLAIN is refused with the reason and sent nothing, direct TLS or STARTTLS, RFC 6120 SASL or SASL2} -body {
    set out {}
    foreach direct {1 0} f [list [mechs PLAIN] [sasl2 0 "" {PLAIN}]] {
        arig::new
        arig::open [dict create pinned 1 direct_tls $direct] [dict create exporter $::arig::EX end-point $::arig::EP]
        feats $f
        lappend out [llength [out]] [refused_for_pin]
    }
    set out
} -result {0 1 0 1}

test pin-rule-plain-with-sasl2-off {owner's ruling 2026-12-08: an account whose modern sign-in protocol is off (-sasl2 off) takes PLAIN under a pin when the server offers nothing better (ejabberd with LDAP auth on a LAN, its self-signed certificate pinned), SCRAM still first; unset (auto) or require refuse that PLAIN-only offer with the condition pinned-certificate, nothing sent; an OAuth token stays unsent under off too} -body {
    set out {}
    foreach which {off auto require} {
        arig::new -sasl2 $which
        arig::open {pinned 1} [dict create exporter $::arig::EX end-point $::arig::EP]
        feats [sasl2 0 "" {PLAIN}]
        set e [lindex [of [notable] auth_error] 0]
        lappend out $which [shape [out]] [expr {$e eq "" ? "" : [dict get $e condition]}]
    }
    set both [dict create exporter $::arig::EX end-point $::arig::EP]
    lappend out [pick [mechs SCRAM-SHA-256 PLAIN] {pinned 1} $both -sasl2 off] \
        [string match {*accepted only by a pin*} [pick [mechs OAUTHBEARER] {pinned 1} $both -sasl2 off -password "" -oauth-token tok]]
} -result {off auth:PLAIN {} auto {} pinned-certificate require {} pinned-certificate SCRAM-SHA-256 1}

test pin-rule-survives-a-redirect {a stream a pin let through that the server redirects keeps the pin's rule on the redialled stream even when that one's certificate verifies; the next dial of the configured endpoint starts from its own link} -body {
    set out {}
    redirected_open host {pinned 1} {}
    feats [mechs PLAIN]
    lappend out [llength [out]] [refused_for_pin]
    arig::open {}
    feats [mechs PLAIN]
    lappend out [shape [out]]
} -result {0 1 auth:PLAIN}

test pin-rule-peer-plain-only-refused {against the peer: a pinned certificate and a server offering only PLAIN, the password never goes out and nothing becomes ready} -body {
    arig::new
    set p [peer -tls 1 -password-mechanisms PLAIN]
    linked $p {exception 0 pinned 1} [dict create exporter $::arig::EX]
    list [until {[st ready]} 500] [refused_for_pin]
} -cleanup {
    cut
} -result {0 1}

test exception-peer-verified-plain-still-plain {a certificate that verifies: a server offering only PLAIN gets PLAIN on the encrypted stream, checked by the peer (tls.rs a_verified_peer_that_offers_only_plain_still_gets_plain)} -body {
    arig::new
    set p [peer -tls 1 -password-mechanisms PLAIN]
    linked $p {} [dict create exporter $::arig::EX]
    list [until {[st ready]}] [lindex [lsearch -inline -index 0 [$p events] auth] 1]
} -cleanup {
    cut
} -result {1 PLAIN}

# -- R4: XEP-0474 -------------------------------------------------------------------

test ssdp-hash-matches-the-xep-example {XEP-0474's own example hashes to its value (auth.rs the_downgrade_hash_matches_the_xep_example)} -body {
    binary encode base64 [::tacky::xmpp::session::sasl::SsdpHash SCRAM-SHA-1 {SCRAM-SHA-1-PLUS SCRAM-SHA-1} {tls-server-end-point tls-exporter}]
} -result G6k/rBLDqgOhRRaCuuatSDFkJ08=

test ssdp-matching-hash-is-answered {a server-first whose h= is the hash of the offer seen is answered; the peer signs in (spec_stream.rs a_server_first_whose_downgrade_hash_matches_the_offer_is_answered)} -body {
    arig::new
    set p [peer -ssdp 1 -password-mechanisms {SCRAM-SHA-256 SCRAM-SHA-1 PLAIN} -tls 1]
    linked $p
    until {[st ready]}
} -cleanup {
    cut
} -result 1

test ssdp-hash-of-another-offer-ends-the-authentication {an h= over another list (somebody took -PLUS out) ends the authentication, naming XEP-0474, as a downgrade, and no proof goes out (spec_stream.rs a_server_first_whose_downgrade_hash_names_another_offer_ends_the_authentication)} -body {
    arig::new
    set p [peer -ssdp 1 -password-mechanisms {SCRAM-SHA-256 SCRAM-SHA-1 PLAIN} -tls 1 \
        -ssdp-offer {SCRAM-SHA-256-PLUS SCRAM-SHA-256 SCRAM-SHA-1 PLAIN}]
    linked $p
    set e [wait auth_error]
    list [string match *XEP-0474* [dict get $e reason]] [dict getdef $e condition ""] \
        [llength [lsearch -all -index 0 [$p events] scram]] [st ready]
} -cleanup {
    cut
} -result {1 downgrade 0 0}

test ssdp-no-hash-is-answered-as-before {a server-first without h= is answered as before (spec_stream.rs a_server_first_without_a_downgrade_hash_is_answered_as_before)} -body {
    arig::new
    arig::open
    feats [mechs SCRAM-SHA-256 SCRAM-SHA-1 PLAIN]
    el [challenge [lindex [out] 0] $NS_SASL]
    shape [out]
} -result response

test ssdp-hash-covers-the-channel-binding-types {the types named are part of what is hashed: a hash without them is refused, one with them answered (spec_stream.rs the_downgrade_hash_covers_the_channel_binding_types_the_server_named)} -body {
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set offer "[mechs SCRAM-SHA-1-PLUS SCRAM-SHA-1][cbtypes tls-exporter tls-server-end-point]"
    set out {}
    foreach types [list absent {tls-exporter tls-server-end-point}] {
        arig::new
        arig::open {} $b
        feats $offer
        set a [lindex [out] 0]
        set h [binary encode base64 [fpeer::SsdpHash SCRAM-SHA-1-PLUS {SCRAM-SHA-1-PLUS SCRAM-SHA-1} $types]]
        el [challenge $a $NS_SASL 4096 ",h=$h"]
        lappend out [attr $a mechanism] [shape [out]] [string match *XEP-0474* [auth_reason [notable]]]
    }
    set out
} -result {SCRAM-SHA-1-PLUS {} 1 SCRAM-SHA-1-PLUS response 0}

# -- XEP-0515: the TLS version in the server-first ----------------------------------

test tdp-version-as-the-xep-writes-it {XEP-0515's encoding of the stream core's tls_version: four lowercase hex digits, nothing for a stream in the clear or a version not known} -body {
    lmap link {{tls_version TLSv1.3} {tls_version TLSv1.2} {tls_version TLSv1_1} {tls_version TLSv1.0}
               {tls_version ""} {tls_version Unknown(0x7f1c)} {}} {
        ::tacky::xmpp::session::sasl::TlsVersionHex $link
    }
} -result {0304 0303 0302 0301 {} {} {}}

test tdp-own-version-is-answered {a server-first whose t= is this stream's TLS version is answered and signed in, beside XEP-0474's h=, on RFC 6120 and SASL2, over TLS 1.3 and TLS 1.2, unbound and -PLUS bound to the exporter} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach {version t} {TLSv1.3 0304 TLSv1.2 0303} {
            arig::new
            set p [peer -offer-sasl2 $sasl2 -ssdp 1 -tdp $t -password-mechanisms {SCRAM-SHA-256 SCRAM-SHA-1 PLAIN} -tls 1]
            linked $p [list tls_version $version]
            lappend out [until {[st ready]}]
            cut
        }
    }
    arig::new
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    set p [peer -offer-sasl2 1 -ssdp 1 -tdp 0304 -tls 1 -bindings $b -channel-binding-types {tls-exporter tls-server-end-point}]
    linked $p {} $b
    lappend out [until {[st ready]}] [lindex [lsearch -inline -index 0 [$p events] scram] 1]
} -cleanup {
    cut
} -result {1 1 1 1 1 tls-exporter}

test tdp-other-version-ends-the-authentication {the spec's attack: TLS 1.3 to this client and TLS 1.2 to the server, which names tls-unique and the end point and says t=0303 -- XEP-0474's hash matches, the end point would be taken, but the version is not this stream's: the authentication ends naming XEP-0515 and both versions, as a downgrade, no proof goes out, on RFC 6120 and SASL2; and the other way round, TLS 1.2 here and t=0304} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach {version t types own} [list TLSv1.3 0303 {tls-unique tls-server-end-point} exporter \
                                           TLSv1.2 0304 {tls-exporter tls-server-end-point} tls12-exporter] {
            arig::new
            set p [peer -offer-sasl2 $sasl2 -ssdp 1 -tdp $t -tls 1 -bindings [dict create end-point $::arig::EP] -channel-binding-types $types]
            linked $p [list tls_version $version] [dict create $own $::arig::EX end-point $::arig::EP]
            set e [wait auth_error]
            set ours [::tacky::xmpp::session::sasl::TlsVersionHex [list tls_version $version]]
            lappend out [string match "*XEP-0515*server's end of the connection runs TLS version $t, this one TLS version $ours*" [dict get $e reason]] \
                [dict getdef $e condition ""] [llength [lsearch -all -index 0 [$p events] scram]] [st ready]
            cut
        }
    }
    set out
} -cleanup {
    cut
} -result [lrepeat 4 1 downgrade 0 0]

test tdp-malformed-version-ends-the-authentication {a t= that is not four lowercase hex digits (empty, upper case, a name, five digits) is not this stream's version: refused, and the server's text is not repeated in the reason} -body {
    set out {}
    foreach t {{} 03O4 TLSv1.3 03040} {
        arig::new
        arig::open
        feats [mechs SCRAM-SHA-256 SCRAM-SHA-1 PLAIN]
        el [challenge [lindex [out] 0] $NS_SASL 4096 ",t=$t"]
        set reason [auth_reason [notable]]
        lappend out [shape [out]] [string match "*XEP-0515*not four lowercase hex digits*" $reason] \
            [expr {$t eq "" || [string first $t $reason] < 0}]
    }
    set out
} -result {{} 1 1 {} 1 1 {} 1 1 {} 1 1}

test tdp-version-on-a-stream-in-the-clear-ends-the-authentication {a server-first naming a TLS version on a stream this client sees in the clear: somebody took TLS off this side, refused} -body {
    arig::new
    arig::open {encrypted 0 tls_version ""}
    feats [mechs SCRAM-SHA-256 SCRAM-SHA-1]
    el [challenge [lindex [out] 0] $NS_SASL 4096 ",t=0304"]
    list [shape [out]] [string match "*XEP-0515*TLS version 0304, this one no TLS*" [auth_reason [notable]]]
} -result {{} 1}

test tdp-version-the-browser-does-not-tell-is-not-compared {a stream encrypted by the browser, which names no TLS version: a server-first with t= is answered, one with an h= of another offer still refused} -body {
    set out {}
    foreach more [list ",t=0304" ",h=AAAA,t=0304"] {
        arig::new
        arig::open {encrypted 1 tls_version ""}
        feats [mechs SCRAM-SHA-256 SCRAM-SHA-1]
        el [challenge [lindex [out] 0] $NS_SASL 4096 $more]
        lappend out [shape [out]]
    }
    lappend out [string match *XEP-0474* [auth_reason [notable]]]
} -result {response {} 1}

test tdp-no-version-is-answered-as-before {a server without XEP-0515 (ejabberd 26.09, Prosody 13 with mod_sasl_ssdp) sends no t=: the server-first is answered as before, with or without h=, on TLS 1.3 and TLS 1.2, on RFC 6120 and SASL2} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach version {TLSv1.3 TLSv1.2} {
            arig::new
            set p [peer -offer-sasl2 $sasl2 -ssdp $sasl2 -password-mechanisms {SCRAM-SHA-256 SCRAM-SHA-1 PLAIN} -tls 1]
            linked $p [list tls_version $version]
            lappend out [until {[st ready]}]
            cut
        }
    }
    arig::new
    arig::open {tls_version TLSv1.2}
    feats [mechs SCRAM-SHA-256 SCRAM-SHA-1 PLAIN]
    el [challenge [lindex [out] 0] $NS_SASL]
    lappend out [shape [out]]
} -cleanup {
    cut
} -result {1 1 1 1 response}

test tdp-version-taken-out-on-the-path-fails-at-the-server {a t= taken out of the server-first on the path leaves this client nothing to check, but the proof signs the server-first it saw, which is not the server's: the server refuses it and the session does not come up} -body {
    arig::new
    set p [peer -ssdp 1 -tdp 0303 -tdp-stripped 1 -password-mechanisms {SCRAM-SHA-256 SCRAM-SHA-1 PLAIN} -tls 1]
    linked $p
    set e [wait auth_error]
    list [string match *XEP-0515* [dict get $e reason]] [lsearch -index 0 [$p events] scram] [st ready]
} -cleanup {
    cut
} -result {0 -1 0}

test tdp-relay-version-of-the-real-link {over the relay, the real stream core's TLS version: a peer saying the version of its own channel signs in over TLS 1.3 and TLS 1.2, one saying 0304 behind a TLS 1.2 channel is refused naming XEP-0515} -constraints relay -body {
    set out {}
    foreach {args tdp} {{} auto --tls12 auto --tls12 0304} {
        set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
            -relay 1 -offer-sasl2 1 -ssdp 1 -tdp $tdp]
        arig::relayed $p direct $args
        if {$tdp eq "auto"} {
            lappend out [until {[st ready]} 10000] [dict get [st link] tls_version]
        } else {
            set e [wait auth_error 10000]
            lappend out [string match "*XEP-0515*TLS version 0304, this one TLS version 0303*" [dict get $e reason]] [st ready]
        }
        arig::unrelay
        $p destroy
    }
    set out
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 TLSv1.3 1 TLSv1.2 1 0}

# -- R5 at the SASL level: the iteration count on both paths ----------------------

test iterations-refused-at-once-on-both-paths {a server-first asking for 2^32-1, 1000001 or 0 iterations ends the authentication at once, on RFC 6120 and SASL2, naming the count, with no proof (spec_stream.rs a_server_first_asking_for_too_many_or_no_iterations_ends_the_authentication_at_once)} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach i {4294967295 1000001 0} {
            arig::new
            arig::open
            if {$sasl2} {
                feats "<authentication xmlns='$NS_SASL2'><mechanism>SCRAM-SHA-256</mechanism></authentication>"
                set ns $NS_SASL2
            } else {
                feats [mechs SCRAM-SHA-256 SCRAM-SHA-1 PLAIN]
                set ns $NS_SASL
            }
            set t0 [clock milliseconds]
            el [challenge [lindex [out] 0] $ns $i]
            lappend out [llength [out]] [string match "*asks for $i SCRAM iterations*" [auth_reason [notable]]] \
                [expr {[clock milliseconds] - $t0 < 2000}]
        }
    }
    set out
} -result [lrepeat 6 0 1 1]

test iterations-missing-or-not-a-number-refused {a count that is missing, not a number or past any integer is refused on both paths (spec_stream.rs a_server_first_whose_iteration_count_is_missing_or_not_a_number_is_still_refused)} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach i {"" many 99999999999} {
            arig::new
            arig::open
            if {$sasl2} {
                feats "<authentication xmlns='$NS_SASL2'><mechanism>SCRAM-SHA-256</mechanism></authentication>"
                set ns $NS_SASL2
            } else {
                feats [mechs SCRAM-SHA-256]
                set ns $NS_SASL
            }
            el [challenge [lindex [out] 0] $ns $i]
            lappend out [llength [out]] [expr {[of [notable] auth_error] ne ""}]
        }
    }
    set out
} -result [lrepeat 6 0 1]

test iterations-ordinary-count-answered-on-both-paths {an ordinary count is answered on both paths (spec_stream.rs a_server_first_asking_for_an_ordinary_count_is_answered_on_both_paths)} -body {
    set out {}
    foreach sasl2 {0 1} {
        arig::new
        arig::open
        if {$sasl2} {
            feats "<authentication xmlns='$NS_SASL2'><mechanism>SCRAM-SHA-256</mechanism></authentication>"
            set ns $NS_SASL2
        } else {
            feats [mechs SCRAM-SHA-256]
            set ns $NS_SASL
        }
        el [challenge [lindex [out] 0] $ns 4096]
        lappend out [shape [out]]
    }
    set out
} -result {response response}

test scram-peer-sha-1-and-escaped-name {SCRAM-SHA-1 against the peer, with a localpart holding , and = escaped in n= (auth.rs a_scram_username_with_a_comma_or_an_equals_sign_is_escaped_in_n)} -body {
    arig::new -username "x,y=z"
    set p [fakepeer create ::arig::thepeer -username "x,y=z" -password secret -domain example.test \
        -password-mechanisms SCRAM-SHA-1 -iterations 4096]
    set ::arig::Peer $p
    linked $p
    list [until {[st ready]}] [lindex [lsearch -inline -index 0 [$p events] auth] 1]
} -cleanup {
    cut
} -result {1 SCRAM-SHA-1}

test scram-wrong-server-signature-refused {a <success/> whose v= is not the server signature is refused: SCRAM proves the server too} -body {
    arig::new
    arig::open
    feats [mechs SCRAM-SHA-256]
    el [challenge [lindex [out] 0] $NS_SASL]
    out
    set h [arig::h]
    el "<success xmlns='$NS_SASL'>[binary encode base64 v=AAAA]</success>"
    list [auth_reason [notable]] [expr {![mockstream::exists $h] || [llength [mockstream::headers $h]] == 1}]
} -result {{authentication failed: server signature rejected} 1}


# -- R8: OAuth (XEP-0493) -------------------------------------------------------------

# ejabberd's offer with MECHS beside PLAIN in both lists, FAST inline.
proc oauth_features {mechs sasl2} {
    set m "<mechanism>PLAIN</mechanism>"
    foreach x $mechs { append m "<mechanism>$x</mechanism>" }
    set a ""
    if {$sasl2} {
        set a "<authentication xmlns='urn:xmpp:sasl:2'>$m<inline><bind xmlns='urn:xmpp:bind:0'/>\
            <fast xmlns='urn:xmpp:fast:0'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline></authentication>"
    }
    return "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>$m</mechanisms>$a"
}

# RFC 7628 §3.2.2's error challenge, as Prosody sends it.
proc oauth_challenge {ns} {
    set json {{"status":"invalid_token","scope":"xmpp","openid-configuration":"https:\/\/example.com\/.well-known\/oauth-authorization-server"}}
    return "<challenge xmlns='$ns'>[binary encode base64 $json]</challenge>"
}

proc failure {ns {cond not-authorized}} {
    if {$ns eq "urn:xmpp:sasl:2"} {
        return "<failure xmlns='urn:xmpp:sasl:2'><$cond xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>"
    }
    return "<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><$cond/></failure>"
}

test oauth-bearer-signs-in-and-asks-for-a-fast-token {an OAuth token signs in with OAUTHBEARER (the GS2 header naming the bare JID) and asks for a FAST token, so the device stops needing OAuth (sasl2_stream.rs an_oauth_token_signs_in_with_oauthbearer_and_asks_for_a_fast_token)} -body {
    arig::new -password "" -oauth-token oauth-tok
    arig::open
    feats [oauth_features {OAUTHBEARER X-OAUTH2} 1]
    set a [lindex [out] 0]
    el [bound_success]
    list [attr $a mechanism] [initial $a] [attr [child $a request-token $NS_FAST] mechanism] \
        [child $a fast $NS_FAST] [expr {[child $a bind $NS_BIND2] ne ""}] [types]
} -result [list OAUTHBEARER "n,a=me@example.test,\x01auth=Bearer oauth-tok\x01\x01" HT-SHA-256-NONE {} 1 {ready fast_token}]

test oauth-x-oauth2-when-no-oauthbearer {X-OAUTH2 is PLAIN's shape with the token, used when the server has no OAUTHBEARER, on both paths, and an OAuth login asks for no SCRAM upgrade (sasl2_stream.rs x_oauth2_is_used_when_the_server_has_no_oauthbearer)} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -oauth-token oauth-tok
        arig::open
        feats [oauth_features X-OAUTH2 $sasl2]
        set a [lindex [out] 0]
        lappend out [attr $a mechanism] [expr {[initial $a] eq "\x00me\x00oauth-tok"}] [child $a upgrade $NS_UPGRADE]
    }
    set out
} -result {X-OAUTH2 1 {} X-OAUTH2 1 {}}

test oauth-no-mechanism-and-no-password-says-so {a token the server has no mechanism for, and no password, is an explicit error (sasl2_stream.rs an_oauth_token_with_no_mechanism_for_it_and_no_password_is_an_explicit_error)} -body {
    arig::new -password "" -oauth-token oauth-tok
    arig::open
    feats [oauth_features {} 1]
    list [llength [out]] [string match *neither\ OAUTHBEARER\ nor\ X-OAUTH2* [auth_reason [notable]]]
} -result {0 1}

test oauth-refused-answers-the-challenge-and-falls-back {a refused token's challenge is answered with a lone ^A, the failure reports it dead, and the password signs in on the same stream asking for a token (sasl2_stream.rs a_refused_oauth_token_answers_the_challenge_and_falls_back_to_the_password)} -body {
    arig::new -oauth-token oauth-tok
    arig::open
    feats [oauth_features OAUTHBEARER 1]
    out
    el [oauth_challenge $NS_SASL2]
    set w1 [out]
    set e1 [types]
    el [failure $NS_SASL2]
    set w2 [out]
    set e2 [notable]
    el [bound_success]
    list [shape $w1] [binary decode base64 [dict get [lindex $w1 0] body]] $e1 \
        [lmap e $e2 {dict get $e type}] [dict get [lindex $e2 0] condition] \
        [attr [lindex $w2 0] mechanism] [initial [lindex $w2 0]] [expr {[child [lindex $w2 0] request-token $NS_FAST] ne ""}] \
        [lindex [types] 0] [::tacky::xmpp::session::sasl::OAuth $::arig::S]
} -result [list response "\x01" {} oauth_token_rejected not-authorized PLAIN "\x00me\x00secret" 1 ready {}]

test oauth-refused-without-password-is-final {a refused token with no password: the rejection, then the auth error, on both paths (sasl2_stream.rs a_refused_oauth_token_with_no_password_is_final)} -body {
    set out {}
    foreach sasl2 {1 0} {
        set ns [expr {$sasl2 ? $NS_SASL2 : $NS_SASL}]
        arig::new -password "" -oauth-token oauth-tok
        arig::open
        feats [oauth_features OAUTHBEARER $sasl2]
        el [oauth_challenge $ns]
        set w [out]
        el [failure $ns]
        set ev [notable]
        lappend out [llength $w] [lmap e $ev {dict get $e type}] [dict get [lindex $ev end] reason]
    }
    set out
} -result {2 {oauth_token_rejected auth_error} {authentication failed: not-authorized} 2 {oauth_token_rejected auth_error} {authentication failed: not-authorized}}

test oauth-rfc-6120-and-retry-with-the-password {over RFC 6120: OAUTHBEARER, a refusal answered and followed by another <auth/> with the password (§6.4.5); accepted, the stream restarts (sasl2_stream.rs an_oauth_token_signs_in_over_rfc_6120_sasl_and_a_refused_one_retries_with_the_password)} -body {
    arig::new -oauth-token oauth-tok
    arig::open
    feats [oauth_features OAUTHBEARER 0]
    set a [lindex [out] 0]
    el [oauth_challenge $NS_SASL]
    el [failure $NS_SASL]
    set w [out]
    set r [list [shape [list $a]] [shape $w] [lmap e [notable] {dict get $e type}]]
    arig::new -password "" -oauth-token oauth-tok
    arig::open
    feats [oauth_features OAUTHBEARER 0]
    out
    set h [arig::h]
    el "<success xmlns='$NS_SASL'/>"
    lappend r [llength [mockstream::headers $h]] [::tacky::xmpp::session::Get $::arig::S phase]
} -result {auth:OAUTHBEARER {response auth:PLAIN} oauth_token_rejected 2 header}

test oauth-discovery-reports-the-url-and-sends-no-credential {a discovery dial presents an empty token and nothing else, reports the URL and scope, and ends with "OAuth discovery complete"; the password, the OAuth token and the FAST token never go out, on both paths (sasl2_stream.rs a_discovery_dial_reports_the_providers_url_and_never_sends_a_credential)} -body {
    set out {}
    foreach sasl2 {1 0} {
        set ns [expr {$sasl2 ? $NS_SASL2 : $NS_SASL}]
        arig::new -oauth-token oauth-tok -oauth-discover 1 -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats [oauth_features {OAUTHBEARER X-OAUTH2} $sasl2]
        set w [out]
        el [oauth_challenge $ns]
        lappend w {*}[out]
        el [failure $ns]
        set ev [notable]
        set text [string map {\x00 . \x01 .} "$w"]
        set leaked 0
        foreach secret [list secret oauth-tok [binary encode base64 secret]] {
            if {[string first $secret $text] >= 0} { incr leaked }
        }
        lappend out [llength $w] [attr [lindex $w 0] mechanism] [initial [lindex $w 0]] \
            [lmap c [dict get [lindex $w 0] children] {dict get $c tag}] \
            [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] url] [dict get [lindex $ev 0] scope] \
            [string match "*OAuth discovery complete: the server answered not-authorized" [dict get [lindex $ev 1] reason]] \
            $leaked
    }
    set out
} -result [list \
    2 OAUTHBEARER "n,a=me@example.test,\x01auth=Bearer \x01\x01" initial-response {oauth_discovery auth_error} \
        https://example.com/.well-known/oauth-authorization-server xmpp 1 0 \
    2 OAUTHBEARER "n,a=me@example.test,\x01auth=Bearer \x01\x01" {} {oauth_discovery auth_error} \
        https://example.com/.well-known/oauth-authorization-server xmpp 1 0]

test oauth-discovery-url-only-https-or-loopback {the URL a discovery dial reports is https, or http to this machine, with no control character (sasl2_stream.rs a_discovery_dial_reports_only_an_https_or_loopback_url; stream.rs a_discovery_url_is_https_or_http_to_this_machine)} -body {
    set out {}
    foreach url {https://example.com/m http://127.0.0.1:5280/.well-known/oauth-authorization-server http://localhost/m
                 http://example.com/m javascript:alert(1) file:///etc/passwd "https://example.com/\nforged log line"
                 http://127.0.0.1.evil.com/m} {
        arig::new -password "" -oauth-token "" -oauth-discover 1
        arig::open
        feats [oauth_features OAUTHBEARER 1]
        set json "{\"status\":\"invalid_token\",\"openid-configuration\":\"[string map {\n \\n} $url]\"}"
        el "<challenge xmlns='$NS_SASL2'>[binary encode base64 $json]</challenge>"
        el [failure $NS_SASL2]
        lappend out [expr {[of [notable] oauth_discovery] ne ""}]
    }
    set p ::tacky::xmpp::session::sasl::DiscoveryUrlOk
    lappend out [$p {http://[::1]:5280/x}] [$p {http://[::1]/x}] [$p http://127.0.0.1:8080/x] [$p {http://[::2]:5280/x}] [$p https://]
} -result {1 1 1 0 0 0 0 0 1 1 1 0 0}

test oauth-discovery-without-oauthbearer-ends-before-sending {a discovery dial to a server without OAUTHBEARER ends before anything is sent, on both paths (sasl2_stream.rs a_discovery_dial_to_a_server_without_oauthbearer_ends_before_sending_anything); with ejabberd's X-OAUTH2 offered it first reports oauth_discovery with no URL and the mechanism, and ends as a discovery that is complete} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -oauth-token oauth-tok -oauth-discover 1
        arig::open
        feats [oauth_features X-OAUTH2 $sasl2]
        set ev [notable]
        set d [lindex [of $ev oauth_discovery] 0]
        lappend out [llength [out]] [dict get $d url] [dict get $d scope] [dict get $d mechanism] \
            [lmap e $ev {dict get $e type}] [auth_reason $ev]
        arig::new -oauth-token oauth-tok -oauth-discover 1
        arig::open
        feats [oauth_features SCRAM-SHA-256 $sasl2]
        set ev [notable]
        lappend out [llength [out]] [of $ev oauth_discovery] [auth_reason $ev]
    }
    set out
} -result [lrepeat 2 0 {} {} X-OAUTH2 {oauth_discovery auth_error} \
    {authentication failed: OAuth discovery complete: the server offers X-OAUTH2 (ejabberd's own OAuth) and no OAUTHBEARER} \
    0 {} {authentication failed: the server offers no OAUTHBEARER (XEP-0493)}]

test oauth-failure-saying-nothing-against-the-token-keeps-it {temporary-auth-failure, aborted, account-disabled and malformed-request say nothing against the token: no rejection, the password not tried; credentials-expired is dead and the password follows; an unnamed failure after an invalid_token challenge is named by the status (sasl2_stream.rs a_failure_that_says_nothing_against_the_oauth_token_keeps_it_and_tries_nothing_else)} -body {
    set out {}
    foreach cond {temporary-auth-failure aborted account-disabled malformed-request} {
        arig::new -oauth-token oauth-tok
        arig::open
        feats [oauth_features OAUTHBEARER 1]
        out
        el [failure $NS_SASL2 $cond]
        lappend out [types] [llength [out]] [::tacky::xmpp::session::sasl::OAuth $::arig::S]
    }
    arig::new -oauth-token oauth-tok
    arig::open
    feats [oauth_features OAUTHBEARER 1]
    out
    el [failure $NS_SASL2 credentials-expired]
    set ev [notable]
    lappend out [lmap e $ev {dict get $e type}] [dict get [lindex $ev 0] condition] [attr [lindex [out] 0] mechanism]
    arig::new -password "" -oauth-token oauth-tok
    arig::open
    feats [oauth_features OAUTHBEARER 1]
    el [oauth_challenge $NS_SASL2]
    el "<failure xmlns='$NS_SASL2'/>"
    set ev [notable]
    lappend out [dict get [lindex $ev 0] condition] [dict get [lindex $ev 1] reason]
} -result {auth_error 0 oauth-tok auth_error 0 oauth-tok auth_error 0 oauth-tok auth_error 0 oauth-tok oauth_token_rejected credentials-expired PLAIN invalid_token {authentication failed: undefined-condition}}

# -- SASLprep (RFC 5802 §2.2, RFC 4013) -----------------------------------------

test saslprep-the-rfc-4013-examples {tacky::core::text::saslprep prepares as RFC 4013 §3 says: the soft hyphen dropped, U+00AA to a, U+2168 to IX, U+0007 refused; a no-break space is a space, a ligature and a decomposed letter NFKC; printable ASCII unchanged (PA2 M1)} -body {
    set out {}
    foreach in [list "I\u00ADX" user USER "\u00AA" "\u2168" "pass\u00A0word" "\uFB01x" "e\u0301" "p@ss w0rd!~"] {
        lappend out [tacky::core::text::saslprep $in]
    }
    lappend out [catch {tacky::core::text::saslprep "\u0007"} msg] [lindex $::errorCode 3] [string match *U+0007* $msg]
} -result [list IX user USER a IX {pass word} fix "\u00E9" {p@ss w0rd!~} 1 ARG 1]

test sasl-peer-scram-hashes-the-saslprepped-password {against a peer that stored the prepared password ("pass word" for "pass\u00A0word", "IX" for "I\u00ADX"): SCRAM signs in at the first try, on both paths; an ASCII password is hashed as it is (RFC 5802 §2.2, PA2 M1)} -body {
    set out {}
    foreach {mine theirs sasl2} [list "pass\u00A0word" "pass word" 0 "I\u00ADX" IX 1 "s3cret pw" "s3cret pw" 0] {
        arig::new -password $mine
        set p [peer -password $theirs -offer-sasl2 $sasl2]
        linked $p
        lappend out [until {[st ready]}] [llength [lsearch -all -index 0 [$p events] [expr {$sasl2 ? "sasl2" : "auth"}]]]
        cut
    }
    set out
} -cleanup {
    cut
} -result {1 1 1 1 1 1}

test sasl-peer-scram-tries-the-raw-password-once-for-an-account-from-before {against a peer that stored the password unprepared ("I\u00ADX" as it is): the prepared one is refused, the raw bytes are tried once on the same stream and sign in, and the session's next dial uses them at once; a password refused both ways is the auth error after two tries (PA2 M1)} -body {
    arig::new -password "I\u00ADX"
    set p [peer -password "I\u00ADX"]
    linked $p
    set out [list [until {[st ready]}] [llength [lsearch -all -index 0 [$p events] auth]]]
    cut
    $p destroy
    set p [peer -password "I\u00ADX"]
    linked $p
    lappend out [until {[st ready]}] [llength [lsearch -all -index 0 [$p events] auth]]
    cut
    arig::new -password "I\u00ADX"
    set p [peer -password "wrong"]
    linked $p
    set e [wait auth_error]
    lappend out [dict get $e condition] [llength [lsearch -all -index 0 [$p events] auth]]
} -cleanup {
    cut
} -result {1 2 1 1 not-authorized 2}

# -- -check-only: does the server take the password (issue #130) ----------------

test check-only-says-authenticated-and-binds-nothing \
    {-check-only over both paths, everything offered (Bind 2, SM, FAST, an XEP-0480 upgrade): the server's proof checked, `authenticated` alone is emitted and the stream closed; no user agent, bind, resume, token request or upgrade was sent, and no resource bound (issue #130)} -body {
    set out {}
    foreach sasl2 {0 1} {
        arig::new -check-only 1 -device-name desk -software Tacky
        set p [peer -offer-sasl2 $sasl2 -offer-fast 1 -offer-upgrades UPGR-SCRAM-SHA-512]
        linked $p
        set e [wait authenticated]
        set types [lsort -unique [lmap ev [$p events] { lindex $ev 0 }]]
        set req [lindex [lsearch -inline -index 0 [$p events] sasl2] 1]
        lappend out [dict get $e type] [types] [st state] \
            [lsearch -all -inline -regexp $types {^(ready|bind|token-issued|upgraded|stanza)$}] \
            [expr {$req eq "" ? "" : [lmap k {user_agent_id software device bind request_token upgrades} {dict get $req $k}]}]
        cut
    }
    set out
} -cleanup {
    cut
} -result {authenticated {} disconnected {} {} authenticated {} disconnected {} {{} {} {} 0 {} {}}}

test check-only-tries-the-password-as-a-sign-in-does \
    {-check-only takes a password the server stored unprepared ("I\u00ADX" as it is) at the second try, as a sign-in does; one refused both ways is the auth error after two, and one SASLprep leaves alone after one (issue #130)} -body {
    set out {}
    foreach {mine theirs} [list "I\u00ADX" "I\u00ADX" "I\u00ADX" wrong plain wrong] {
        arig::new -check-only 1 -password $mine
        set p [peer -password $theirs]
        linked $p
        until {[st state] eq "disconnected"}
        lappend out [types] [llength [lsearch -all -index 0 [$p events] auth]]
        cut
    }
    set out
} -cleanup {
    cut
} -result {authenticated 2 auth_error 2 auth_error 1}

test auth-error-text-is-the-last-refusals \
    {an auth_error carries no words of an earlier refusal: not of the one another mechanism followed, nor of a passing one an earlier dial ended with} -body {
    set out {}
    # The SCRAM refusal is followed by the raw password, which ends here.
    arig::new -password "I\u00ADX"
    arig::open
    feats [mechs SCRAM-SHA-256]
    el "<failure xmlns='$NS_SASL'><not-authorized/><text>First</text></failure>"
    el "<success xmlns='$NS_SASL'>[binary encode base64 v=AAAA]</success>"
    set e [lindex [of [notable] auth_error] 0]
    lappend out [dict get $e reason] [dict getdef $e text none]
    # A passing refusal, retried; the next dial offers nothing we take.
    arig::new -autoreconnect 1
    arig::open
    feats [mechs PLAIN]
    el "<failure xmlns='$NS_SASL'><temporary-auth-failure/><text>Busy</text></failure>"
    set old [mockstream::last]
    for {set i 0} {$i < 200 && [mockstream::last] eq $old} {incr i} { mockstream::advance 250; update }
    mockstream::opened [arig::h] [arig::link]
    mockstream::header [arig::h]
    feats [mechs X-UNKNOWN]
    set e [lindex [of [notable] auth_error] 0]
    lappend out [expr {$e ne ""}] [dict getdef $e text none]
} -cleanup {
    cut
} -result {{authentication failed: server signature rejected} none 1 none}

test auth-error-carries-the-servers-words \
    {an auth_error names the <failure/>'s <text/> beside its condition, on one line, on both paths; none without one} -body {
    set out {}
    foreach sasl2 {0 1} {
        foreach text [list "" "<text>Locked\n  out</text>"] {
            arig::new
            arig::open
            if {$sasl2} { feats [sasl2] } else { feats [mechs PLAIN] }
            set ns [expr {$sasl2 ? $NS_SASL2 : $NS_SASL}]
            el "<failure xmlns='$ns'><account-disabled xmlns='$NS_SASL'/>$text</failure>"
            set e [lindex [notable] 0]
            lappend out [dict get $e condition] [dict getdef $e text none]
        }
    }
    set out
} -result {account-disabled none account-disabled {Locked out} account-disabled none account-disabled {Locked out}}

test sasl-peer-scram-a-refused-raw-retry-is-not-kept {a raw retry refused as well leaves nothing behind: the host's next dial, to a peer that stored the prepared password, signs in with it at the first try, where the raw bytes stuck for the life of the session (RV26 M1)} -body {
    arig::new -password "I\u00ADX"
    set p [peer -password "wrong"]
    linked $p
    set e [wait auth_error]
    set out [list [dict get $e condition] [llength [lsearch -all -index 0 [$p events] auth]]]
    cut
    $p destroy
    set p [peer -password IX]
    linked $p
    lappend out [until {[st ready]}] [llength [lsearch -all -index 0 [$p events] auth]]
} -cleanup {
    cut
} -result {not-authorized 2 1 1}

# The redial the backoff started, opened and up to its pre-auth features.
proc redialled {ms features} {
    mockstream::advance $ms
    arig::drain
    set h [arig::h]
    mockstream::opened $h [arig::link]
    mockstream::header $h
    arig::drain
    mockstream::take $h
    feats $features
}

test sasl-a-passing-refusal-is-retried-under-the-backoff {temporary-auth-failure, aborted and malformed-request say nothing against the password: under -autoreconnect a conn_error naming the condition and a redial after the backoff, on both paths; temporary-auth-failure for as long as it is said; of the others the fourth in a row is the auth error, and a sign-in that gets through starts the count over (RFC 6120 §6.5.12, PA2 M4)} -body {
    set out {}
    foreach {cond f ns} [list temporary-auth-failure [mechs PLAIN] $NS_SASL \
            aborted [mechs PLAIN] $NS_SASL \
            malformed-request "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>" $NS_SASL2] {
        arig::new -autoreconnect 1 -backoff {100}
        arig::open
        feats $f
        el [failure $ns $cond]
        set e [lindex [of [notable] conn_error] 0]
        lappend out [dict get $e condition] [dict get $e retry_in_ms] [st state]
    }
    # Three in a row are retried, the fourth is final.
    arig::new -autoreconnect 1 -backoff {100}
    arig::open
    feats [mechs PLAIN]
    el [failure $NS_SASL aborted]
    for {set i 0} {$i < 3} {incr i} {
        redialled 100 [mechs PLAIN]
        el [failure $NS_SASL aborted]
    }
    set ev [notable]
    lappend out [lmap e $ev {dict get $e type}] [auth_reason $ev] [st state]
    mockstream::advance 1000
    lappend out [st state]
    # The server's database away: retried past any count, and a wrong
    # password said afterwards is final at once.
    arig::new -autoreconnect 1 -backoff {100}
    arig::open
    feats [mechs PLAIN]
    el [failure $NS_SASL temporary-auth-failure]
    for {set i 0} {$i < 12} {incr i} {
        redialled 100 [mechs PLAIN]
        el [failure $NS_SASL temporary-auth-failure]
    }
    lappend out [lsort -unique [lmap e [notable] {dict get $e type}]] [st state]
    redialled 100 [mechs PLAIN]
    el [failure $NS_SASL not-authorized]
    lappend out [types] [st state]
    # Credentials that are wrong are final at once, retries or not.
    arig::new -autoreconnect 1 -backoff {100}
    arig::open
    feats [mechs PLAIN]
    el [failure $NS_SASL not-authorized]
    lappend out [types] [st state]
    # Without -autoreconnect nothing retries: the auth end it always was.
    arig::new
    arig::open
    feats [mechs PLAIN]
    el [failure $NS_SASL temporary-auth-failure]
    lappend out [types]
} -result {temporary-auth-failure 100 waiting aborted 100 waiting malformed-request 100 waiting {conn_error conn_error conn_error auth_error} {authentication failed: aborted (4 times in a row)} disconnected disconnected conn_error waiting auth_error disconnected auth_error disconnected auth_error}

test sasl-a-sign-in-that-gets-through-starts-the-passing-refusals-over {two aborted, a sign-in, and three more are all retried: the count is of refusals in a row (PA2 M4)} -body {
    arig::new -autoreconnect 1 -backoff {100}
    arig::open
    feats [mechs PLAIN]
    el [failure $NS_SASL aborted]
    redialled 100 [mechs PLAIN]
    el [failure $NS_SASL aborted]
    redialled 100 [mechs PLAIN]
    el "<success xmlns='$NS_SASL'/>"
    mockstream::header [arig::h] {id s2}
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set id [attr [lindex [of [out] iq] 0] id]
    el "<iq type='result' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>me@example.test/desk</jid></bind></iq>"
    set r [st ready]
    notable
    mockstream::element [arig::h] "<stream:error><system-shutdown xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    arig::drain
    for {set i 0} {$i < 3} {incr i} {
        redialled 100 [mechs PLAIN]
        el [failure $NS_SASL aborted]
    }
    lappend r [lmap e [notable] {dict get $e type}]
} -result {1 {conn_error conn_error conn_error conn_error}}

test oauth-discovery-refused-in-the-clear {a discovery dial is refused on an unencrypted stream, on both paths (sasl2_stream.rs a_discovery_dial_is_refused_on_an_unencrypted_stream)} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -password "" -oauth-discover 1
        arig::open {encrypted 0 tls_version ""}
        feats [oauth_features OAUTHBEARER $sasl2]
        lappend out [llength [out]] [string match *OAuth\ discovery\ needs\ TLS* [auth_reason [notable]]]
    }
    set out
} -result {0 1 0 1}

test oauth-refusal-reported-before-the-retry-error {a refused credential is reported even when the retry behind it cannot start: a refused FAST token then an OAuth token with no mechanism; a refused OAuth token then a password no mechanism takes (sasl2_stream.rs a_refusal_is_reported_before_the_error_of_a_retry_that_cannot_start)} -body {
    arig::new -password "" -oauth-token oauth-tok -fast-token secret-token -fast-token-mechanism HT-SHA-256-NONE
    arig::open
    feats [oauth_features {} 1]
    el [failure $NS_SASL2]
    set ev [lsearch -all -inline -not -index 1 [notable] fast_token_used]
    set r [list [lmap e $ev {dict get $e type}] [string match *neither* [dict get [lindex $ev 1] reason]]]
    arig::new -oauth-token oauth-tok
    arig::open
    feats [mechs OAUTHBEARER]
    el [failure $NS_SASL]
    set ev [notable]
    lappend r [lmap e $ev {dict get $e type}] [dict get [lindex $ev 1] reason]
} -result {{fast_token_rejected auth_error} 1 {oauth_token_rejected auth_error} {no supported SASL mechanism offered}}

test oauth-discovery-never-signs-in {a discovery dial never signs in, even when the server takes the empty token: no Ready, no restart (sasl2_stream.rs a_discovery_dial_never_signs_in_even_when_the_server_takes_the_empty_token)} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -password "" -oauth-discover 1
        arig::open
        feats [oauth_features OAUTHBEARER $sasl2]
        set h [arig::h]
        el [expr {$sasl2 ? [bound_success] : "<success xmlns='$NS_SASL'/>"}]
        set ev [notable]
        lappend out [lmap e $ev {dict get $e type}] [string match *accepted\ an\ empty\ token* [dict get [lindex $ev 0] reason]] \
            [expr {![mockstream::exists $h] || [llength [mockstream::headers $h]] == 1}]
    }
    set out
} -result {auth_error 1 1 auth_error 1 1}

test oauth-token-and-username-control-characters {a control character in the token or the username is refused (RFC 7628 §3.1); what servers hand out is taken (auth.rs an_oauth_token_or_username_that_would_split_the_message_is_refused)} -body {
    set out {}
    foreach bad [list "tok\x01host=evil" "tok\x00x" "tok\x7f" "tok\n"] {
        lappend out [string match *RFC\ 7628* [pick [mechs OAUTHBEARER X-OAUTH2] {} {} -oauth-token $bad]]
    }
    foreach good {secret-token:abc.def-ghi_jkl aZ09-._~+/== "a b" tök} {
        lappend out [pick [mechs OAUTHBEARER] {} {} -oauth-token $good]
    }
    lappend out [string match *RFC\ 7628* [pick [mechs X-OAUTH2] {} {} -username "me\x00x" -oauth-token tok]]
} -result {1 1 1 1 OAUTHBEARER OAUTHBEARER OAUTHBEARER OAUTHBEARER 1}

test oauth-before-the-password-never-in-the-clear {no token: the password; a token with no mechanism for it: the password, or an error saying so; in the clear never the token; an empty token is none (auth.rs the_oauth_token_comes_before_the_password_and_never_in_the_clear)} -body {
    set clear {encrypted 0 tls_version ""}
    list [pick [mechs OAUTHBEARER SCRAM-SHA-256] {} {}] \
         [pick [mechs SCRAM-SHA-256] {} {} -oauth-token tok] \
         [string match *neither* [pick [mechs SCRAM-SHA-256 PLAIN] {} {} -password "" -oauth-token tok]] \
         [pick [mechs OAUTHBEARER SCRAM-SHA-256] $clear {} -oauth-token tok -allow-plain 1] \
         [string match *unencrypted* [pick [mechs OAUTHBEARER X-OAUTH2] $clear {} -password "" -oauth-token tok]] \
         [pick [mechs OAUTHBEARER SCRAM-SHA-256] {} {} -oauth-token ""] \
         [::tacky::xmpp::session::sasl::Authzid a,b=c d]
} -result {SCRAM-SHA-256 SCRAM-SHA-256 1 SCRAM-SHA-256 1 SCRAM-SHA-256 a=2Cb=3Dc@d}

test oauth-error-challenge-json {the error object read for status, scope and the URL, escaped slashes and all; what is not an object gives nothing (auth.rs the_error_challenge_is_read_for_status_scope_and_discovery_url, the_error_challenge_reads_json_escapes_...)} -body {
    set j ::tacky::xmpp::session::sasl::JsonObject
    set c [$j "\{ \"status\":\"invalid_token\", \"scope\":\"example_scope\", \"n\": 3, \"x\": \{\"a\":\[1,\"\x7d\"\]\}, \"openid-configuration\":\"https://example.com/.well-known/openid-configuration\" \}"]
    set d [$j {{"status":"invalid_token","openid-configuration":"https:\/\/x.test\/.well-known\/oauth-authorization-server"}}]
    list [dict get $c status] [dict get $c scope] [dict get $c openid-configuration] [dict get $d openid-configuration] \
        [$j ""] [$j {[]}] [$j {{"a"}}] [$j "\{\"a\":1"] [$j "\xff"]
} -result {invalid_token example_scope https://example.com/.well-known/openid-configuration https://x.test/.well-known/oauth-authorization-server {} {} {} {} {}}

test oauth-bearer-refuses-success-after-the-error-challenge {after RFC 7628's error challenge only a failure may follow: a <success/> is refused (auth.rs oauthbearer_refuses_a_success_after_the_error_challenge)} -body {
    arig::new -oauth-token tok
    arig::open
    feats [mechs OAUTHBEARER]
    el [oauth_challenge $NS_SASL]
    el "<success xmlns='$NS_SASL'/>"
    auth_reason [notable]
} -result {authentication failed: server signature rejected}

test oauth-peer-sasl2-signs-in-and-gets-a-fast-token {against the peer: the OAuth token under SASL2 (the authzid the bare JID), the bind, a FAST token in the same <success/>, stanzas both ways; X-OAUTH2 where there is no OAUTHBEARER; RFC 6120 OAuth (sasl2.rs an_oauth_token_signs_in_under_sasl2_and_gets_a_fast_token_inline, x_oauth2_signs_in_when_the_server_has_no_oauthbearer, an_oauth_token_signs_in_over_rfc_6120_sasl)} -body {
    set b [dict create exporter $::arig::EX]
    set out {}
    foreach {sasl2 offer} {1 {OAUTHBEARER X-OAUTH2} 1 X-OAUTH2 0 OAUTHBEARER} {
        arig::new -password "" -oauth-token sso-token
        set p [peer -offer-sasl2 $sasl2 -offer-fast 1 -tls 1 -bindings $b -offer-oauth $offer -oauth-tokens sso-token]
        linked $p {} $b
        set ok [until {[st ready]}]
        set o [lindex [lsearch -inline -index 0 [$p events] oauth] 1 end]
        lappend out $ok [lrange [lsearch -inline -index 0 [$p events] oauth] 1 end] [dict get [lindex [of [notable] ready] 0] jid]
        if {$sasl2 && [llength $offer] == 2} {
            set d [lindex [lsearch -inline -index 0 [$p events] sasl2] 1]
            lappend out [dict get $d request_token] [llength [lsearch -all -index 0 [$p events] token-issued]]
        }
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {1 {OAUTHBEARER sso-token me@example.test} me@example.test/peer-res HT-SHA-256-EXPR 1 1 {X-OAUTH2 sso-token me} me@example.test/peer-res 1 {OAUTHBEARER sso-token me@example.test} me@example.test/desk}

test oauth-peer-refused-falls-back-and-is-forgotten {against the peer: a stale token is refused, reported, the password signs in, and no redial presents the token again, on both paths (sasl2.rs a_refused_oauth_token_falls_back_to_the_password_and_is_forgotten)} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -oauth-token stale
        set p [peer -offer-sasl2 $sasl2 -tls 1 -offer-oauth OAUTHBEARER]
        linked $p
        lappend out [until {[st ready]}] [dict get [wait oauth_token_rejected] condition] \
            [::tacky::xmpp::session::sasl::OAuth $::arig::S]
        $p drop
        until {[st state] ne "connected"}
        linked $p
        lappend out [until {[st ready]}] [llength [lsearch -all -index 0 [$p events] oauth]]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {1 not-authorized {} 1 1 1 not-authorized {} 1 1}

test oauth-peer-refused-without-password-is-an-auth-error-after-the-event {against the peer: no password behind a refused token: the rejection, then the auth error with its condition (sasl2.rs a_refused_oauth_token_without_a_password_is_an_auth_error_after_the_event)} -body {
    arig::new -password "" -oauth-token stale
    set p [peer -offer-sasl2 1 -tls 1 -offer-oauth OAUTHBEARER]
    linked $p
    set r [wait oauth_token_rejected]
    set e [wait auth_error]
    list [dict get $e condition] [dict get $r condition]
} -cleanup {
    cut
} -result {not-authorized not-authorized}

test oauth-peer-discovery-sends-no-credential {against the peer: the discovery dial reports the peer's URL with no scope, ends saying discovery is complete, and the peer saw one empty token and no sign-in, on both paths (sasl2.rs a_discovery_dial_reports_the_providers_url_and_sends_no_credential)} -body {
    set out {}
    foreach sasl2 {1 0} {
        arig::new -oauth-token sso-token -oauth-discover 1 -fast-token pre-issued -fast-token-mechanism HT-SHA-256-EXPR
        set p [peer -offer-sasl2 $sasl2 -offer-fast 1 -tls 1 -bindings [dict create exporter $::arig::EX] \
            -offer-oauth OAUTHBEARER -fast-tokens pre-issued]
        linked $p {} [dict create exporter $::arig::EX]
        set d [wait oauth_discovery]
        set e [wait auth_error]
        set oauth [lsearch -all -inline -index 0 [$p events] oauth]
        lappend out [dict get $d url] [dict get $d scope] [string match *OAuth\ discovery\ complete* [dict get $e reason]] \
            [llength $oauth] [lindex $oauth 0 2] [llength [lsearch -all -index 0 [$p events] authenticated]]
        cut
        $p destroy
        set ::arig::Peer ""
    }
    set out
} -result {https://example.test/.well-known/oauth-authorization-server {} 1 1 {} 0 https://example.test/.well-known/oauth-authorization-server {} 1 1 {} 0}

# -- R9: XEP-0480 upgrade tasks ----------------------------------------------------------

proc upgrade_features {} {
    return "<authentication xmlns='urn:xmpp:sasl:2'><mechanism>PLAIN</mechanism>\
        <upgrade xmlns='urn:xmpp:sasl:upgrade:0'>UPGR-SCRAM-SHA-256</upgrade>\
        <upgrade xmlns='urn:xmpp:sasl:upgrade:0'>UPGR-SCRAM-SHA-512</upgrade></authentication>"
}

proc continue_with {task} {
    return "<continue xmlns='urn:xmpp:sasl:2'><tasks><task>$task</task></tasks></continue>"
}

test upgrade-asked-and-salt-answered {the upgrades this client can compute are asked for, <next/> names the one the <continue/> chose, the salt is answered with PBKDF2-HMAC-SHA-256 of the password, and the <success/> after binds (sasl2_stream.rs an_upgrade_is_asked_for_and_its_salt_answered_with_the_salted_password)} -body {
    arig::new
    arig::open
    feats [upgrade_features]
    set a [lindex [out] 0]
    set ups [lmap c [dict get $a children] {if {[dict get $c tag] ne "upgrade"} continue; dict get $c body}]
    el [continue_with UPGR-SCRAM-SHA-256]
    set n [lindex [out] 0]
    el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='4096'>[binary encode base64 salt]</salt></task-data>"
    set td [lindex [out] 0]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier><bound xmlns='$NS_BIND2'/></success>"
    list $ups [dict get $n tag] [attr $n task] [body [child $td hash $NS_SCRAM_UPGRADE]] [types]
} -result {UPGR-SCRAM-SHA-256 next UPGR-SCRAM-SHA-256 YJpitbaHumWSsSpVLHn+O/GeThRaFnt5W3rKteifoPY= ready}

test upgrade-too-many-iterations-refused {task data asking for 2000000 iterations is refused, naming the bound, with no hash sent (sasl2_stream.rs an_upgrade_that_would_cost_too_many_iterations_is_refused)} -body {
    arig::new
    arig::open
    feats [upgrade_features]
    el [continue_with UPGR-SCRAM-SHA-256]
    out
    el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='2000000'>c2FsdA==</salt></task-data>"
    list [llength [out]] [string match "*more than the 1000000*" [auth_reason [notable]]]
} -result {0 1}

test upgrade-unknown-task-is-a-failure {a <continue/> naming a task this client did not ask for ends the authentication, naming it (sasl2_stream.rs a_continue_with_an_unknown_task_is_a_failure)} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    el [continue_with UPGR-SCRAM-SHA-512]
    auth_reason [notable]
} -result {authentication failed: server requires a SASL2 task this client does not support: UPGR-SCRAM-SHA-512}

test upgrade-task-data-before-any-task-refused {task data before a task was started is refused, nothing salted (stream_edges.rs task_data_before_any_task_is_refused)} -body {
    arig::new
    arig::open
    feats [upgrade_features]
    out
    el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='4096'>c2FsdA==</salt></task-data>"
    list [llength [out]] [auth_reason [notable]]
} -result {0 {authentication failed: task data for no task under way}}

test upgrade-second-continue-and-empty-salt {a second <continue/> starts its task again without checking the proof twice; an empty salt is refused rather than salted with nothing (stream_edges.rs a_second_continue_starts_its_task_and_an_empty_salt_is_refused)} -body {
    arig::new
    arig::open
    feats [upgrade_features]
    out
    el [continue_with UPGR-SCRAM-SHA-256]
    set a [shape [out]]
    el [continue_with UPGR-SCRAM-SHA-256]
    set b [shape [out]]
    el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='4096'></salt></task-data>"
    list $a $b [llength [out]] [auth_reason [notable]]
} -result {next next 0 {authentication failed: UPGR-SCRAM-SHA-256: an empty salt}}

test upgrade-task-answered-once {a second <task-data/> for an answered task, or a <continue/> naming it again, fails the sign-in with nothing salted again (audit c3fbc76e, sasl N2)} -body {
    set out {}
    foreach again [list \
            "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='4096'>[binary encode base64 salt2]</salt></task-data>" \
            [continue_with UPGR-SCRAM-SHA-256]] {
        arig::new
        arig::open
        feats [upgrade_features]
        out
        el [continue_with UPGR-SCRAM-SHA-256]
        out
        el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='4096'>[binary encode base64 salt]</salt></task-data>"
        set first [shape [out]]
        el $again
        lappend out [list $first [llength [out]] [auth_reason [notable]]]
    }
    set out
} -result {{task-data 0 {authentication failed: task data for no task under way}} {task-data 0 {authentication failed: server requires a SASL2 task this client does not support: UPGR-SCRAM-SHA-256}}}

test upgrade-peer-performed-inside-the-login {against the peer: a SCRAM login asking for UPGR-SCRAM-SHA-256 checks the proof in the <continue/>, sends the salted password the peer computes, and is signed in (sasl2.rs a_scram_upgrade_task_is_performed_inside_the_login)} -body {
    arig::new
    set p [peer -offer-sasl2 1 -offer-upgrades {UPGR-SCRAM-SHA-256 UPGR-UNKNOWN}]
    linked $p
    list [until {[st ready]}] [lrange [lsearch -inline -index 0 [$p events] upgraded] 1 end] \
        [dict get [lindex [of [notable] ready] 0] jid]
} -cleanup {
    cut
} -result {1 {UPGR-SCRAM-SHA-256 1} me@example.test/peer-res}


# -- over the stream core's relay: real TLS, real channel bindings -------------------
#
# The real tacky::core::stream dials the relay (tacky-core/examples/
# stream_relay.rs), which terminates TLS with a test certificate for
# example.test and forwards the plaintext to the peer, telling it the
# exporter, the TLS 1.2 exporter and the end point of the connection: the
# peer checks -PLUS's c= against the channel itself.

test relay-scram-plus-over-the-exporter {over the relay, direct TLS and STARTTLS: SCRAM-SHA-256-PLUS bound to the connection's own exporter, checked by the peer, Bind 2 and an -EXPR token (sasl2.rs a_password_login_binds_inline_and_receives_an_exporter_bound_token, over the real stream)} -constraints relay -body {
    set out {}
    foreach mode {direct starttls} {
        set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
            -relay 1 -offer-sasl2 1 -offer-fast 1]
        arig::relayed $p $mode
        set ok [until {[st ready]} 10000]
        set tok [wait fast_token]
        lappend out $mode $ok [lindex [lsearch -inline -index 0 [$p events] scram] 1] \
            [dict get $tok mechanism] [dict get [st link] channel_binding] [dict get [st link] tls_version] \
            [string match "relay * tls=TLSv1.3 exporter=* *" [lindex [lsearch -inline -index 0 [$p events] relay] 1]]
        arig::unrelay
        $p destroy
    }
    set out
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {direct 1 tls-exporter HT-SHA-256-EXPR tls-exporter TLSv1.3 1 starttls 1 tls-exporter HT-SHA-256-EXPR tls-exporter TLSv1.3 1}

test relay-scram-plus-over-the-end-point {over the relay, a server naming tls-server-end-point alone gets -PLUS bound to the certificate's hash, over TLS 1.3 and TLS 1.2; the peer checks c= against the relay's own end point (sasl2.rs a_server_naming_only_tls_server_end_point_gets_scram_plus_bound_to_its_certificate, over the real stream)} -constraints relay -body {
    set out {}
    foreach args {{} --tls12} {
        set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
            -relay 1 -offer-sasl2 1 -channel-binding-types tls-server-end-point]
        arig::relayed $p direct $args
        lappend out [until {[st ready]} 10000] [lindex [lsearch -inline -index 0 [$p events] scram] 1] [dict get [st link] tls_version]
        arig::unrelay
        $p destroy
    }
    set out
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 tls-server-end-point TLSv1.3 1 tls-server-end-point TLSv1.2}

test relay-tls12-plain-scram-and-an-endp-token {over the relay speaking TLS 1.2, no -PLUS offered: plain SCRAM (no exporter), the token asked for -ENDP, and that token signing in over TLS 1.2 (sasl2.rs over_tls_1_2_nothing_is_bound_to_the_exporter_and_the_token_to_the_certificate, over the real stream; a SASL2 peer offering -PLUS there names its types, XEP-0440 rule 4)} -constraints relay -body {
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test \
        -relay 1 -offer-sasl2 1 -offer-fast 1 -password-mechanisms SCRAM-SHA-256]
    arig::relayed $p direct --tls12
    set r [list [until {[st ready]} 10000]]
    set tok [wait fast_token]
    set d [lindex [lsearch -inline -index 0 [$p events] sasl2] 1]
    lappend r [dict get $d mechanism] [dict get $d request_token] [dict get $tok mechanism]
    arig::unrelay
    arig::relayed $p direct --tls12 [list -password "" -fast-token [dict get $tok token] -fast-token-mechanism [dict get $tok mechanism]]
    lappend r [until {[st ready]} 10000] [dict get [lindex [lsearch -all -inline -index 0 [$p events] sasl2] end 1] mechanism]
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 SCRAM-SHA-256 HT-SHA-256-ENDP HT-SHA-256-ENDP 1 HT-SHA-256-ENDP}

test relay-exception-gets-only-plus {over the relay with its certificate untrusted and an exception for it: the core reports the exception, a server offering only PLAIN is refused for it, one offering -PLUS is signed in bound (tls.rs, the exception cases over the real stream)} -constraints relay -body {
    set until [expr {[clock seconds] + 3600}]
    set over [list -tls-ca-pem "" -tls-overrides [list [list host example.test ignore_until $until ignore_sha256 @SHA256@] [list host 127.0.0.1 ignore_until $until ignore_sha256 @SHA256@]]]
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test -relay 1 \
        -password-mechanisms PLAIN]
    arig::relayed $p direct {} $over
    set e [wait auth_error 10000]
    set r [list [string match "*accepted only by an exception*" [dict get $e reason]] [lsearch -index 0 [$p events] auth]]
    arig::unrelay
    $p destroy
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test -relay 1 \
        -iterations 4096]
    arig::relayed $p direct {} $over
    lappend r [until {[st ready]} 10000] [lindex [lsearch -inline -index 0 [$p events] scram] 1]
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 -1 1 tls-exporter}

test relay-exception-for-another-certificate-sends-nothing {over the relay, an exception for a certificate other than the one it presents (an attacker's in the middle of the user's exception), the server offering -PLUS: the certificate is refused and reported, the session disconnects, and no authentication reaches the server, on either TLS path} -constraints relay -body {
    set until [expr {[clock seconds] + 3600}]
    set other [join [lrepeat 32 00] :]
    set over [list -tls-ca-pem "" -tls-overrides [list [list host example.test ignore_until $until ignore_sha256 $other] [list host 127.0.0.1 ignore_until $until ignore_sha256 $other]]]
    set out {}
    foreach mode {direct starttls} {
        set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test -relay 1]
        arig::relayed $p $mode {} $over
        set c [wait certificate_untrusted 10000]
        set fail [wait disconnected 10000]
        lappend out $mode [expr {$c ne "" && [dict get $c sha256] ne $other}] [expr {$fail ne ""}] \
            [st ready] [lsearch -index 0 [$p events] auth] [lsearch -index 0 [$p events] scram] \
            [lsearch -index 0 [$p events] sasl2]
        arig::unrelay
        $p destroy
    }
    set out
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {direct 1 1 0 -1 -1 -1 starttls 1 1 0 -1 -1 -1}

# -- the review of 2026-10-07 ------------------------------------------------------------

test sasl2-unanswered-inline-resume-is-refused {an inline <resume/> answered by a <success/> that neither resumes nor binds, with no <failed/>, is refused all the same: the id is dropped and the features behind get a bind, never a second <resume/> (stream.rs on_sasl2_success, `asked`)} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id sid-1
    ::tacky::xmpp::session::Dset $::arig::S sm durable_h 3
    arig::open
    feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><sm xmlns='$NS_SM'/></inline></authentication>"
    set a [lindex [out] 0]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test</authorization-identifier></success>"
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='$NS_SM'/>"
    list [attr [child $a resume $NS_SM] previd] [shape [out]] [st resumable]
} -result {sid-1 iq 0}

test sasl2-token-dropped-when-ready-refuses-the-jid {a <success/> binding a foreign JID and carrying a token: the auth error ends it, and no fast_token follows it} -body {
    arig::new
    arig::open
    feats [sasl2 1]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>victim@other.test/abc</authorization-identifier>\
        <bound xmlns='$NS_BIND2'/><token xmlns='$NS_FAST' token='tok-x' expiry='2036-01-01T00:00:00Z'/></success>"
    types
} -result {auth_error}

test sasl2-inline-sm-without-bind2-is-provisional {an offer with inline <sm/> and no Bind 2: a resumed <success/> leaves XEP-0198 among the provisional features} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id sid-1
    arig::open
    feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><sm xmlns='$NS_SM'/></inline></authentication>"
    out
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>\
        <resumed xmlns='$NS_SM' previd='sid-1' h='0'/></success>"
    set r [lindex [of [notable] ready] 0]
    list [dict get $r resumed] [dict get $r features] [::tacky::xmpp::session::Get $::arig::S provisional]
} -result {1 urn:xmpp:sm:3 1}

test ssdp-hash-over-the-names-as-written {RFC 6120 mechanism names go into XEP-0474's hash as the server wrote them, padding and all, as the Rust session read them} -body {
    arig::new
    arig::open
    feats "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>SCRAM-SHA-256</mechanism><mechanism> PLAIN </mechanism></mechanisms>"
    set a [lindex [out] 0]
    set h [binary encode base64 [fpeer::SsdpHash SCRAM-SHA-256 [list SCRAM-SHA-256 " PLAIN "] absent]]
    el [challenge $a $NS_SASL 4096 ",h=$h"]
    list [attr $a mechanism] [shape [out]] [types]
} -result {SCRAM-SHA-256 response {}}

test policy-refusal-says-no-authenticating {a policy refusal ends the sign-in with no `authenticating` state before it, on both paths; a mechanism chosen does say it (the Rust session set it from the stream's state, which a refusal never reached). sasl::Begin is called on the features directly, its own part of the change} -body {
    set out {}
    foreach f [list [mechs PLAIN] [sasl2 0 "" PLAIN] [mechs SCRAM-SHA-256]] {
        arig::new
        arig::open {encrypted 0 tls_version ""}
        events
        ::tacky::xmpp::session::sasl::Begin $::arig::S [mockstream::Parse "<stream:features>$f</stream:features>"]
        set ev [events]
        lappend out [lmap e [lsearch -all -inline -index 1 $ev state] {dict get $e state}] \
            [llength [of $ev auth_error]]
    }
    set out
} -result {disconnected 1 disconnected 1 authenticating 0}

# -- the audit of 2026-10-07 ----------------------------------------------------------------

test oauth-challenge-not-utf-8 {an OAUTHBEARER error challenge that is not UTF-8 reads as no object: the lone ^A still goes out, and the failure follows as for any refused token} -body {
    arig::new -oauth-token tok
    arig::open
    feats [mechs OAUTHBEARER]
    out
    el "<challenge xmlns='$NS_SASL'>[binary encode base64 \xff\xfe\x80]</challenge>"
    set w [out]
    el "<failure xmlns='$NS_SASL'><not-authorized/></failure>"
    list [shape $w] [binary decode base64 [dict get [lindex $w 0] body]] [lmap e [notable] {dict get $e type}]
} -result [list response \x01 {oauth_token_rejected auth_error}]

test scram-keys-kept-per-session-and-dropped-with-the-password {the SCRAM keys are kept in the session's state under {hash salt iterations}: a second sign-in derives nothing new and proves the same; a configure with another password drops them} -body {
    arig::new
    set p [peer -iterations 4096]
    linked $p
    until {[st ready]}
    set k1 [::tacky::xmpp::session::Get $::arig::S scramkeys]
    $p drop
    until {[st state] ne "connected"}
    linked $p
    set ok [until {[st ready]}]
    set k2 [::tacky::xmpp::session::Get $::arig::S scramkeys]
    tacky::xmpp::session::configure $::arig::S -domain example.test -host 127.0.0.1 -port 1 -username me -password secret -resource desk
    set same [::tacky::xmpp::session::Get $::arig::S scramkeys]
    tacky::xmpp::session::configure $::arig::S -domain example.test -host 127.0.0.1 -port 1 -username me -password other -resource desk
    list [dict size $k1] [lindex [dict keys $k1] 0 0] [lindex [dict keys $k1] 0 2] $ok [expr {$k1 eq $k2}] \
        [expr {$same eq $k1}] [::tacky::xmpp::session::Get $::arig::S scramkeys]
} -cleanup {
    cut
} -result {1 sha-256 4096 1 1 1 {}}

# -- SASL ANONYMOUS (RFC 4505), since 1.3.0-rc1 ------------------------------

test anonymous-rfc-6120-signs-in-and-takes-the-servers-jid {an anonymous session offered PLAIN, SCRAM and ANONYMOUS over RFC 6120 says ANONYMOUS with the empty message "=", no username anywhere, and the JID the bind answers, a localpart the server chose, is the ready one} -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [mechs SCRAM-SHA-256 PLAIN ANONYMOUS]
    set a [lindex [out] 0]
    set r [list [shape [list $a]] [dict get $a body]]
    el "<success xmlns='$NS_SASL'/>"
    mockstream::header [arig::h] {id s2}
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set iq [lindex [out] 0]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>17a3f0c2@example.test/desk</jid></bind></iq>"
    set ready [lindex [of [notable] ready] 0]
    lappend r [dict get $ready jid] [dict get [st link] sasl_mechanism]
} -result {auth:ANONYMOUS = 17a3f0c2@example.test/desk ANONYMOUS}

# The pre-auth features of a server that offers SASL2 to a stream naming no
# user (ejabberd with the anotherim-server patch, upstream after 26.09):
# RFC 6120's list MECHS, SASL2's list SASL2 with Bind 2 (carbons and SM
# inline), inline SM and FAST, and the channel-binding types ejabberd names
# for its -PLUS on every stream.
proc anon_sasl2 {sasl2 {mechs {SCRAM-SHA-256-PLUS PLAIN ANONYMOUS}} {extra ""}} {
    global NS_SASL NS_SASL2 NS_BIND2 NS_SM NS_FAST NS_CARBONS
    set m2 ""
    foreach x $sasl2 { append m2 "<mechanism>$x</mechanism>" }
    return "[mechs {*}$mechs][cbtypes tls-server-end-point]<authentication xmlns='$NS_SASL2'>$m2<inline>\
        <bind xmlns='$NS_BIND2'><inline><feature var='$NS_CARBONS'/><feature var='$NS_SM'/></inline></bind>\
        <sm xmlns='$NS_SM'/><fast xmlns='$NS_FAST'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline></authentication>$extra"
}

# The SASL2 <success/> of an anonymous sign-in bound to JID, SM enabled
# without resumption.
proc anon_bound {jid {extra ""}} {
    global NS_SASL2 NS_BIND2 NS_SM
    return "<success xmlns='$NS_SASL2'><authorization-identifier>$jid</authorization-identifier>\
        <bound xmlns='$NS_BIND2'><enabled xmlns='$NS_SM'/></bound>$extra</success>"
}

# What an anonymous <authenticate/> carries besides its mechanism: the
# children's tags, the initial response decoded, the user agent's id and
# whether it names a device, the bind's children with the SM enable's
# resume attribute.
proc anon_authenticate {a} {
    global NS_SASL2 NS_BIND2 NS_SM
    set ua [child $a user-agent $NS_SASL2]
    set bind [child $a bind $NS_BIND2]
    list [lmap c [dict get $a children] {dict get $c tag}] [initial $a] [attr $ua id] \
        [expr {[child $ua device] ne ""}] [lmap c [dict get $bind children] {dict get $c tag}] \
        [attr [child $bind enable $NS_SM] resume]
}

test anonymous-sasl2-signs-in-with-bind-2 {an anonymous session offered ANONYMOUS over SASL2 (a server that offers it to a header naming no user) signs in there in one round trip: its header names no from, the <authenticate/> is ANONYMOUS with an empty message, a user agent with a fresh UUID v4 and no device, and an inline Bind 2 with SM enabled without resumption; no FAST token is presented or asked for (one is held) nor kept from the <success/>, no resume, no upgrade; the channel-binding types beside ANONYMOUS alone are no stripped -PLUS; the <success/>'s JID, a localpart the server chose, is the ready one, with no restart and no RFC 6120 bind} -body {
    arig::new -anonymous 1 -username "" -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE \
        -device-name "Ann's phone" -user-agent-id 0b8f6c7e-3c1a-4d2e-9f00-1234567890ab
    arig::open
    set hdr [lindex [mockstream::headers [arig::h]] 0]
    feats [anon_sasl2 ANONYMOUS]
    set w [out]
    lassign [anon_authenticate [lindex $w 0]] kids init uaid device bindkids resume
    set r [list [dict exists $hdr from] [shape $w] $kids $init \
        [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} $uaid] \
        [expr {$uaid ne "0b8f6c7e-3c1a-4d2e-9f00-1234567890ab"}] $device $bindkids $resume]
    el [anon_bound guest-0123456789abcdef@example.test/abc "<token xmlns='$NS_FAST' token='tok-9' expiry='2036-01-01T00:00:00Z'/>"]
    set ev [notable]
    lappend r [lmap e $ev {dict get $e type}] [dict get [lindex [of $ev ready] 0] jid] \
        [dict get [st link] sasl2] [dict get [st link] sasl_mechanism] [llength [out]]
} -result {0 authenticate:ANONYMOUS {initial-response user-agent bind} {} 1 1 0 {tag enable enable} {} ready guest-0123456789abcdef@example.test/abc 1 ANONYMOUS 0}

test anonymous-an-empty-first-message-per-sasl-version {an anonymous sign-in with no trace says the empty message as each protocol has it: "=" in RFC 6120's <auth/> (6.4.2), an <initial-response/> with no text in XEP-0388's <authenticate/>, where "=" is no encoding of anything (Openfire: incorrect-encoding)} -body {
    set r {}
    foreach f [list [mechs PLAIN ANONYMOUS] [anon_sasl2 ANONYMOUS]] {
        arig::new -anonymous 1 -username "" -password ""
        arig::open
        feats $f
        set a [lindex [out] 0]
        if {[dict get $a tag] eq "auth"} {
            lappend r [dict get $a body]
        } else {
            set ir [child $a initial-response $NS_SASL2]
            lappend r [expr {$ir ne ""}] [dict get $ir body]
        }
    }
    set r
} -result {= 1 {}}

test anonymous-sasl2-user-agent-id-is-new-at-each-sign-in {two anonymous sign-ins of one session over SASL2 name two user-agent ids, neither the device's: the server cannot tie a guest's throwaway JIDs together by it} -body {
    set ids {}
    foreach i {1 2} {
        arig::new -anonymous 1 -username "" -password "" -user-agent-id 0b8f6c7e-3c1a-4d2e-9f00-1234567890ab
        arig::open
        feats [anon_sasl2 ANONYMOUS]
        lappend ids [attr [child [lindex [out] 0] user-agent $NS_SASL2] id]
    }
    list [llength [lsort -unique $ids]] [expr {"0b8f6c7e-3c1a-4d2e-9f00-1234567890ab" in $ids}]
} -result {2 0}

test anonymous-takes-sasl2-only-when-it-lists-anonymous {a SASL2 offer without ANONYMOUS beside an RFC 6120 list with it (ejabberd 26.09, which offers SASL2 only to a header naming a user, would offer none; a server listing ANONYMOUS under <mechanisms/> alone) leaves the anonymous session on RFC 6120 SASL: <auth/> ANONYMOUS with "=", the bind after the restart; with no SASL2 offer at all the same} -body {
    set r {}
    foreach f [list [anon_sasl2 {SCRAM-SHA-256-PLUS PLAIN}] [mechs PLAIN ANONYMOUS]] {
        arig::new -anonymous 1 -username "" -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats $f
        set w [out]
        lappend r [shape $w] [dict get [lindex $w 0] body]
        el "<success xmlns='$NS_SASL'/>"
        mockstream::header [arig::h] {id s2}
        feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
        set iq [lindex [out] 0]
        el "<iq type='result' id='[attr $iq id]'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>guest-00ff@example.test/abc</jid></bind></iq>"
        lappend r [dict get [lindex [of [notable] ready] 0] jid] [dict get [st link] sasl2]
    }
    set r
} -result {auth:ANONYMOUS = guest-00ff@example.test/abc 0 auth:ANONYMOUS = guest-00ff@example.test/abc 0}

test anonymous-sasl2-bound-to-another-domain-is-refused {over SASL2 too the server picks only the localpart of an anonymous session: a <success/> naming a JID on another domain is refused as an unexpected bind} -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [anon_sasl2 ANONYMOUS]
    out
    el [anon_bound guest-01@other.test/abc]
    set e [lindex [of [notable] auth_error] 0]
    list [dict get $e type] [dict get $e reason]
} -result {auth_error {Server bound an unexpected JID}}

test anonymous-sasl2-never-pipelines {an anonymous session under -iap 1 keeps no SASL2 offer for XEP-0509 and never pipelines one: the proof of work it may be asked for is the stream's own} -body {
    arig::new -anonymous 1 -username "" -password "" -iap 1
    arig::open
    feats "[anon_sasl2 ANONYMOUS]<config-version xmlns='urn:xmpp:iap:0'>v1</config-version>"
    ::tacky::xmpp::session::Dset $::arig::S iap kept [dict create value v1 scheme "" features [anon_sasl2 ANONYMOUS] for x]
    list [::tacky::xmpp::session::iap::Wanted $::arig::S]
} -result {0}

test anonymous-without-anonymous-offered-sends-nothing {a server offering no ANONYMOUS ends an anonymous session's authentication with the reason and the condition no-anonymous, over RFC 6120 and SASL2, and no credential is tried} -body {
    set r {}
    foreach f [list [mechs SCRAM-SHA-256 PLAIN] [sasl2 0 "" {PLAIN}]] {
        arig::new -anonymous 1 -username "" -password ""
        arig::open
        feats $f
        set e [lindex [of [notable] auth_error] 0]
        lappend r [llength [out]] [dict get $e reason] [dict get $e condition]
    }
    set r
} -result {0 {authentication failed: the server offers no ANONYMOUS (RFC 4505), and this account signs in anonymously} no-anonymous 0 {authentication failed: the server offers no ANONYMOUS (RFC 4505), and this account signs in anonymously} no-anonymous}

test anonymous-bound-to-another-domain-is-refused {the server picks the localpart of an anonymous session, not the domain: a JID on another domain, or one without a localpart, is refused as an unexpected bind} -body {
    set r {}
    foreach got {someone@other.test/abc example.test/abc} {
        arig::new -anonymous 1 -username "" -password ""
        arig::open
        feats [mechs ANONYMOUS]
        out
        el "<success xmlns='$NS_SASL'/>"
        mockstream::header [arig::h] {id s2}
        feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
        set iq [lindex [out] 0]
        el "<iq type='result' id='[attr $iq id]'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>$got</jid></bind></iq>"
        set e [lindex [of [notable] auth_error] 0]
        lappend r [dict get $e type] [dict get $e reason]
    }
    set r
} -result {auth_error {Server bound an unexpected JID} auth_error {Server bound an unexpected JID}}

test anonymous-pick-in-the-clear-and-under-an-exception {ANONYMOUS sends no secret, so it is taken on a stream in the clear and under a certificate exception, where PLAIN and unbound SCRAM are not; a session that is not anonymous never picks it, even when it is all there is} -body {
    list [pick [mechs PLAIN ANONYMOUS] {encrypted 0 tls_version ""} {} -anonymous 1] \
        [pick [mechs SCRAM-SHA-256 ANONYMOUS] {exception 1} {} -anonymous 1] \
        [pick [mechs ANONYMOUS]]
} -result {ANONYMOUS ANONYMOUS {error {no supported SASL mechanism offered}}}

# -- proof of work before an anonymous session (mux docs/guests.md G2a),
# since 1.3.0-rc1 ------------------------------------------------------------

proc pow_feat {suffix {attrs ""}} {
    return "<pow xmlns='https://ns.another.im/pow/0' algo='sha-256'$attrs>$suffix</pow>"
}

# The ANONYMOUS trace of the <auth/> among NODES, decoded; "" when none.
proc anon_trace {nodes} {
    foreach n $nodes {
        if {[dict get $n tag] eq "auth"} { return [arig::initial $n] }
    }
    return ""
}

# Whether the trace pow:PREFIX:SUFFIX:COUNTER solves PREFIX and SUFFIX.
proc pow_ok {trace prefix suffix} {
    set counter [lindex [split $trace :] end]
    string match "*[string tolower $suffix]" [binary encode hex [tacky::crypto::digest sha-256 [encoding convertto utf-8 "$prefix$counter"]]]
}

test anonymous-pow-solved-and-sent-as-the-trace {features offering <pow prefix='P'>SUFFIX</pow> beside ANONYMOUS have the challenge solved and the <auth/> carries pow:PREFIX:SUFFIX:COUNTER, whose digest ends with the suffix; pow events say solving and solved} -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats "[mechs ANONYMOUS][pow_feat 0a " prefix='q7Zr'"]"
    arig::until {[llength [set w [out]]] > 0}
    set trace [anon_trace $w]
    set states [lmap e [of [notable] pow] { dict get $e state }]
    list [string match "pow:q7Zr:0a:*" $trace] [pow_ok $trace q7Zr 0a] [lindex $states 0] [lindex $states end]
} -result {1 1 solving solved}

# A solver that records what it was asked and answers when the test says.
proc pow_stub_install {} {
    rename ::tacky::hashcash::solve ::tacky::hashcash::solve__real
    proc ::tacky::hashcash::solve {prefix label deadline done fail {progress ""} {every 500}} {
        set ::pow_stub [dict create prefix $prefix label $label deadline $deadline done $done fail $fail progress $progress]
        return stubtoken
    }
}
proc pow_stub_remove {} {
    rename ::tacky::hashcash::solve {}
    rename ::tacky::hashcash::solve__real ::tacky::hashcash::solve
}

test anonymous-pow-holds-the-connect-watchdog-and-reports-progress {while the proof of work is solved nothing is written and the connect watchdog waits (its deadline cleared, set again when the <auth/> goes); progress goes up as pow events, and the solution the solver finds is the trace} -setup pow_stub_install -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    set before [::tacky::xmpp::session::Dget $::arig::S liveness dial_deadline]
    feats "[mechs ANONYMOUS][pow_feat 00 " prefix='pp'"]"
    set r [list [expr {$before ne ""}] [llength [out]] \
        [::tacky::xmpp::session::Dget $::arig::S liveness dial_deadline] [dict get $::pow_stub deadline]]
    {*}[dict get $::pow_stub progress] 4096
    {*}[dict get $::pow_stub done] pp12345
    set w [out]
    lappend r [anon_trace $w] [expr {[::tacky::xmpp::session::Dget $::arig::S liveness dial_deadline] ne ""}] \
        [lmap e [of [notable] pow] { list [dict get $e state] [dict get $e difficulty] [dict get $e tries] }]
} -cleanup pow_stub_remove -result {1 0 {} 90000 pow:pp:00:12345 1 {{solving 2 0} {progress 2 4096} {solved 2 12346}}}

test anonymous-pow-refused-after-a-solution-is-pow-rejected {a <failure/> after a solution was sent ends the authentication with the condition pow-rejected} -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats "[mechs ANONYMOUS][pow_feat 0 " prefix='z'"]"
    arig::until {[llength [out]] > 0}
    el "<failure xmlns='$NS_SASL'><not-authorized/><text>proof of work required</text></failure>"
    set e [lindex [of [notable] auth_error] 0]
    list [dict get $e condition] [string match "*refused the proof of work*" [dict get $e reason]]
} -result {pow-rejected 1}

test anonymous-pow-a-passing-refusal-after-a-solution-is-retried {a temporary-auth-failure after a solved proof (mod_guests' "too many guests, try again later", its per-address rate) is no verdict on the proof: under -autoreconnect it ends the dial as a passing failure to be dialled again, without it it is its own condition, never pow-rejected} -body {
    set r {}
    foreach auto {1 0} {
        arig::new -anonymous 1 -username "" -password "" -autoreconnect $auto
        arig::open
        feats "[mechs ANONYMOUS][pow_feat 0 " prefix='z'"]"
        arig::until {[llength [out]] > 0}
        el "<failure xmlns='$NS_SASL'><temporary-auth-failure/><text>too many guests, try again later</text></failure>"
        set ev [notable]
        set e [lindex [of $ev auth_error] 0]
        lappend r [expr {$e eq "" ? "none" : [dict get $e condition]}] \
            [expr {[llength [of $ev conn_error]] > 0}]
    }
    set r
} -result {none 1 temporary-auth-failure 0}

test anonymous-a-full-guest-server-is-not-dialled-for-ever {a guest's temporary-auth-failure (a full guest server's word) is retried three times in a row, the fourth is final: each dial may cost a proof of work} -body {
    arig::new -anonymous 1 -username "" -password "" -autoreconnect 1 -backoff {100}
    arig::open
    feats [mechs ANONYMOUS]
    el [failure $NS_SASL temporary-auth-failure]
    for {set i 0} {$i < 3} {incr i} {
        redialled 100 [mechs ANONYMOUS]
        el [failure $NS_SASL temporary-auth-failure]
    }
    list [types] [st state]
} -result {{conn_error conn_error conn_error auth_error} disconnected}

test anonymous-pow-required-by-the-refusal-text {a server that asked for no proof of work and refuses with "proof of work required" ends the authentication with pow-required; another refusal stays its own condition} -body {
    set r {}
    foreach text {{proof of work required} {go away}} {
        arig::new -anonymous 1 -username "" -password ""
        arig::open
        feats [mechs ANONYMOUS]
        out
        el "<failure xmlns='$NS_SASL'><not-authorized/><text>$text</text></failure>"
        lappend r [dict get [lindex [of [notable] auth_error] 0] condition]
    }
    set r
} -result {pow-required not-authorized}

test anonymous-pow-it-will-not-solve-sends-nothing {a challenge this client will not solve -- not hex, too hard (past 8 hex digits for a login), another algorithm, no prefix -- ends the authentication with pow-required and nothing is written} -body {
    set r {}
    foreach feat [list [pow_feat zz " prefix='p'"] [pow_feat [string repeat 0 9] " prefix='p'"] \
            "<pow xmlns='https://ns.another.im/pow/0' algo='sha-1' prefix='p'>0</pow>" [pow_feat 0]] {
        arig::new -anonymous 1 -username "" -password ""
        arig::open
        feats "[mechs ANONYMOUS]$feat"
        lappend r [llength [out]] [dict get [lindex [of [notable] auth_error] 0] condition]
    }
    set r
} -result {0 pow-required 0 pow-required 0 pow-required 0 pow-required}

test anonymous-sasl2-pow-solved-before-the-authenticate {over SASL2 too the proof of work is solved before anything is written, the connect watchdog held meanwhile; the <authenticate/> then carries the trace pow:PREFIX:SUFFIX:COUNTER as its initial response, with the user agent and the Bind 2 request, and the <success/> binds} -setup pow_stub_install -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [anon_sasl2 ANONYMOUS {SCRAM-SHA-256-PLUS PLAIN ANONYMOUS} [pow_feat 00 " prefix='pp'"]]
    set r [list [llength [out]] [::tacky::xmpp::session::Dget $::arig::S liveness dial_deadline]]
    {*}[dict get $::pow_stub done] pp12345
    set w [out]
    lassign [anon_authenticate [lindex $w 0]] kids init
    lappend r [shape $w] $kids $init \
        [expr {[::tacky::xmpp::session::Dget $::arig::S liveness dial_deadline] ne ""}]
    el [anon_bound guest-0123456789abcdef@example.test/abc]
    set ev [notable]
    lappend r [lmap e [of $ev pow] {dict get $e state}] [dict get [lindex [of $ev ready] 0] jid] [dict get [st link] sasl2]
} -cleanup pow_stub_remove -result {0 {} authenticate:ANONYMOUS {initial-response user-agent bind} pow:pp:00:12345 1 {solving solved} guest-0123456789abcdef@example.test/abc 1}

test anonymous-sasl2-pow-solved-for-real {the real solver over SASL2: the trace's digest ends with the suffix} -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [anon_sasl2 ANONYMOUS {ANONYMOUS} [pow_feat 0a " prefix='q7Zr'"]]
    arig::until {[llength [set w [out]]] > 0}
    set trace [initial [lindex $w 0]]
    list [shape $w] [string match "pow:q7Zr:0a:*" $trace] [pow_ok $trace q7Zr 0a]
} -result {authenticate:ANONYMOUS 1 1}

test anonymous-sasl2-pow-refusals {over SASL2 a not-authorized <failure/> after a solution is pow-rejected, a temporary-auth-failure after one is no verdict on the proof (its own condition, a passing one), and a challenge this client will not solve ends with pow-required before anything is written} -body {
    set r {}
    foreach cond {not-authorized temporary-auth-failure} {
        arig::new -anonymous 1 -username "" -password "" -autoreconnect 0
        arig::open
        feats [anon_sasl2 ANONYMOUS {ANONYMOUS} [pow_feat 0 " prefix='z'"]]
        arig::until {[llength [out]] > 0}
        el "<failure xmlns='$NS_SASL2'><$cond/></failure>"
        lappend r [dict get [lindex [of [notable] auth_error] 0] condition]
    }
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [anon_sasl2 ANONYMOUS {ANONYMOUS} [pow_feat [string repeat 0 9] " prefix='p'"]]
    lappend r [llength [out]] [dict get [lindex [of [notable] auth_error] 0] condition]
} -result {pow-rejected temporary-auth-failure 0 pow-required}

test anonymous-sasl2-plain-sasl-pow-too {with SASL2 offered without ANONYMOUS the proof of work goes with the RFC 6120 <auth/>, as before} -setup pow_stub_install -body {
    arig::new -anonymous 1 -username "" -password ""
    arig::open
    feats [anon_sasl2 PLAIN {PLAIN ANONYMOUS} [pow_feat 00 " prefix='pp'"]]
    set r [llength [out]]
    {*}[dict get $::pow_stub done] pp7
    set w [out]
    lappend r [shape $w] [anon_trace $w]
} -cleanup pow_stub_remove -result {0 auth:ANONYMOUS pow:pp:00:7}

test anonymous-asks-for-acks-not-resumption {an anonymous session enables stream management without resume (a resume signs in first, as a new anonymous user, so the server finds no previous session while it keeps the old one, and its rooms' nick, waiting for one); another session asks for resumption as before} -body {
    set r {}
    foreach anon {1 0} {
        if {$anon} {
            arig::new -anonymous 1 -username "" -password ""
            arig::open
            feats [mechs ANONYMOUS]
        } else {
            arig::new
            arig::open
            feats [mechs PLAIN]
        }
        out
        el "<success xmlns='$NS_SASL'/>"
        mockstream::header [arig::h] {id s2}
        feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='$NS_SM'/>"
        set iq [lindex [out] 0]
        set jid [expr {$anon ? "1234567890123456@example.test/r" : "me@example.test/r"}]
        el "<iq type='result' id='[attr $iq id]'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>$jid</jid></bind></iq>"
        set en [lindex [out] 0]
        lappend r [dict get $en tag] [attr $en resume]
    }
    set r
} -result {enable {} enable true}

# -- -sasl2: require, off (since 1.3.7) -----------------------------------------

# The auth_error's condition, "" when none.
proc auth_condition {events} {
    set e [lindex [of $events auth_error] 0]
    if {$e eq ""} { return "" }
    return [dict get $e condition]
}

test sasl2-require-refuses-a-server-without-sasl2-before-any-credential {under -sasl2 require, features offering RFC 6120 SASL alone (a server without SASL2, or one whose SASL2 offer was stripped on the way, its channel-binding types and -PLUS gone with it or left) get nothing sent: an auth error with the condition sasl2-required and a reason saying the server offers no SASL2, the session disconnected and not redialling under -autoreconnect} -body {
    set ex [dict create exporter $::arig::EX end-point $::arig::EP]
    set r {}
    foreach f [list [mechs SCRAM-SHA-256 PLAIN] \
                    "[mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN][cbtypes tls-exporter]" \
                    "[mechs PLAIN][cbtypes tls-exporter tls-server-end-point]"] {
        arig::new -sasl2 require -autoreconnect 1
        arig::open {} $ex
        feats $f
        set w [out]
        set ev [notable]
        mockstream::advance 600000
        lappend r [llength $w] [auth_condition $ev] [string match "*offers no SASL2*" [auth_reason $ev]] \
            [st state] [llength [mockstream::handles]]
    }
    set r
} -result {0 sasl2-required 1 disconnected 0 0 sasl2-required 1 disconnected 0 0 sasl2-required 1 disconnected 0}

test sasl2-require-is-auto-on-a-websocket {on a WebSocket stream (RFC 7395) -sasl2 require takes RFC 6120 SASL where SASL2 is not offered, as ejabberd's WebSocket listener offers none, and SASL2 where it is; -sasl2 off still keeps to RFC 6120 SASL there} -body {
    set r {}
    foreach {which f} [list require [mechs SCRAM-SHA-256 PLAIN] \
                            require "[offer2 {SCRAM-SHA-256 PLAIN} absent][mechs SCRAM-SHA-256 PLAIN]" \
                            off "[offer2 {SCRAM-SHA-256 PLAIN} absent][mechs SCRAM-SHA-256 PLAIN]"] {
        arig::new -sasl2 $which -url wss://example.test/xmpp-websocket
        arig::open {transport websocket}
        feats $f
        lappend r [shape [out]]
    }
    set r
} -result {auth:SCRAM-SHA-256 authenticate:SCRAM-SHA-256 auth:SCRAM-SHA-256}

test sasl2-require-signs-in-over-sasl2-with-the-rules {under -sasl2 require a SASL2 offer is signed in to as under auto (-PLUS bound to the exporter, a token asked for), and XEP-0440's rule 5 still refuses types named without -PLUS} -body {
    set ex [dict create exporter $::arig::EX]
    arig::new -sasl2 require
    arig::open {} $ex
    feats "[offer2 {SCRAM-SHA-256 SCRAM-SHA-256-PLUS} {tls-exporter}][mechs PLAIN]"
    set a [lindex [out] 0]
    set r [list [dict get $a tag]:[attr $a mechanism]:[lindex [split [encoding convertfrom utf-8 [initial $a]] ,] 0]]
    arig::new -sasl2 require
    arig::open {} $ex
    feats "[offer2 {PLAIN} {tls-exporter tls-server-end-point}][mechs PLAIN]"
    lappend r [llength [out]] [lindex [regexp -inline {rule [45]} [auth_reason [notable]]] 0]
} -result {authenticate:SCRAM-SHA-256-PLUS:p=tls-exporter 0 {rule 5}}

test sasl2-off-takes-rfc-6120-plain-beside-a-sasl2-offer-naming-types {under -sasl2 off a server offering PLAIN alone on both paths and naming tls-exporter and tls-server-end-point (ejabberd with LDAP auth, which fails XEP-0440 rule 5 over SASL2) gets the RFC 6120 <auth/> PLAIN under TLS: no <authenticate/>, the restart, the bind, ready with sasl2 0 and fast 0 in the link and no token presented though one is held} -body {
    set ex [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new -sasl2 off -fast-token tok-0 -fast-token-mechanism HT-SHA-256-EXPR
    arig::open {} $ex
    feats "[offer2 {PLAIN} {tls-exporter tls-server-end-point}][mechs PLAIN]"
    set w [out]
    set r [list [shape $w] [encoding convertfrom utf-8 [initial [lindex $w 0]]]]
    el "<success xmlns='$NS_SASL'/>"
    mockstream::header [arig::h] {id s2}
    feats "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set iq [lindex [out] 0]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>me@example.test/desk</jid></bind></iq>"
    set ev [notable]
    lappend r [lmap e $ev {dict get $e type}] [dict get [st link] sasl2] [dict get [st link] fast] \
        [dict get [st link] sasl_mechanism]
} -result [list auth:PLAIN "\x00me\x00secret" ready 0 0 PLAIN]

test sasl2-off-keeps-the-rfc-6120-policy {under -sasl2 off beside a SASL2 offer the RFC 6120 policy is the one it always was: -PLUS bound to the exporter first, SCRAM with y where -PLUS is not offered on a stream that could bind, PLAIN refused in the clear, and under an exception nothing but -PLUS} -body {
    set ex [dict create exporter $::arig::EX]
    set r {}
    foreach {mechs types link} [list \
            {SCRAM-SHA-256 SCRAM-SHA-256-PLUS PLAIN} {tls-exporter} {} \
            {SCRAM-SHA-256 PLAIN} absent {} \
            {PLAIN} absent {encrypted 0 tls_version ""} \
            {PLAIN SCRAM-SHA-256} {tls-exporter} {exception 1}] {
        arig::new -sasl2 off -allow-plain 1
        arig::open $link $ex
        set cb [expr {$types eq "absent" ? "" : [cbtypes {*}$types]}]
        feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>[mechs {*}$mechs]$cb"
        set a [lindex [out] 0]
        if {$a eq ""} {
            lappend r refused:[expr {[auth_reason [notable]] ne ""}]
        } else {
            lappend r [dict get $a tag]:[attr $a mechanism]:[lindex [split [encoding convertfrom utf-8 [initial $a]] ,] 0]
        }
    }
    set r
} -result {auth:SCRAM-SHA-256-PLUS:p=tls-exporter auth:SCRAM-SHA-256:y refused:1 refused:1}

test sasl2-off-says-a-token-alone-needs-sasl2 {under -sasl2 off an account holding a FAST token and no password sends nothing and says the token needs SASL2, beside a SASL2 offer or without one} -body {
    set r {}
    foreach f [list "[offer2 {SCRAM-SHA-256 PLAIN} absent][mechs SCRAM-SHA-256 PLAIN]" [mechs SCRAM-SHA-256 PLAIN]] {
        arig::new -sasl2 off -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE
        arig::open
        feats $f
        lappend r [llength [out]] [string match "*FAST token alone, which needs SASL2*" [auth_reason [notable]]]
    }
    set r
} -result {0 1 0 1}

# What a session that holds a FAST token and ARGS does on FEATURES: how many
# elements it sent, the auth error's condition, its relink, the state after it
# and whether a dial is pending, and the token still held.
proc token_alone {features args} {
    arig::new -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE -autoreconnect 1 {*}$args
    arig::open [expr {[dict exists $args -url] ? {transport websocket} : {}}]
    feats $features
    set n [llength [out]]
    set ev [notable]
    list $n [auth_condition $ev] [dict getdef [lindex [of $ev auth_error] 0] relink ""] [st state] [st retry_in_ms] \
        [dict get [tacky::xmpp::session::Get $::arig::S config] -fast-token]
}

test token-alone-where-it-cannot-be-used {an account holding a FAST token alone sends nothing where the server offers no SASL2 (over TCP, and over a WebSocket, whose sasl2 `require` is auto), or SASL2 without FAST: the condition token-unusable, the token kept, no retry} -body {
    set no "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>"
    list [token_alone [mechs SCRAM-SHA-256 PLAIN] -sasl2 auto] \
        [token_alone [mechs PLAIN X-OAUTH2] -sasl2 auto -url wss://capulet.lit/ws] \
        [token_alone $no -sasl2 auto]
} -result {{0 token-unusable 0 disconnected {} tok-0} {0 token-unusable 0 disconnected {} tok-0} {0 token-unusable 0 disconnected {} tok-0}}

test token-beside-a-password-goes-on {where the server offers no SASL2 an account with a password behind its FAST token signs in with the password, the token kept} -body {
    set r [token_alone [mechs SCRAM-SHA-256 PLAIN] -sasl2 auto -password secret]
    list [lindex $r 0] [lindex $r 1] [lindex $r 5]
} -result {1 {} tok-0}

test token-alone-refused-tries-no-empty-password {a FAST token that is the only credential and is refused as dead or expired is the one thing sent: relink 1, the token kept, no retry} -body {
    set r {}
    foreach cond {not-authorized credentials-expired} {
        arig::new -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE -fast-token-expiry 2020-01-01T00:00:00Z -autoreconnect 1
        arig::open
        feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><fast xmlns='$NS_FAST'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline></authentication>[mechs PLAIN]"
        lappend r [lmap a [out] { attr $a mechanism }]
        el [failure $NS_SASL2 $cond]
        set ev [notable]
        lappend r [llength [out]] [auth_condition $ev] [dict get [lindex [of $ev auth_error] 0] relink] [st state] [st retry_in_ms]
    }
    set r
} -result {HT-SHA-256-NONE 0 not-authorized 1 disconnected {} HT-SHA-256-NONE 0 credentials-expired 1 disconnected {}}

test no-credential-at-all-sends-nothing {an account with no password and no token sends no empty password where the server offers no SASL2} -body {
    arig::new -password "" -sasl2 auto
    arig::open
    feats [mechs SCRAM-SHA-256 PLAIN]
    list [llength [out]] [auth_reason [notable]]
} -result {0 {authentication failed: no password and no FAST token}}

test sasl2-off-refuses-a-server-offering-sasl2-alone {under -sasl2 off, features offering SASL2 and no RFC 6120 <mechanisms/> end the authentication with the condition sasl2-only before anything is sent} -body {
    arig::new -sasl2 off -autoreconnect 1
    arig::open
    feats [offer2 {SCRAM-SHA-256 PLAIN} absent]
    set w [out]
    set ev [notable]
    list [llength $w] [auth_condition $ev] [string match "*offers only SASL2*" [auth_reason $ev]] [st state]
} -result {0 sasl2-only 1 disconnected}

test sasl2-switch-leaves-anonymous-and-oauth-discovery-alone {an anonymous session signs in as it always did whatever -sasl2 says (RFC 6120 ANONYMOUS under require, SASL2 ANONYMOUS under off), and so does an OAuth discovery dial (RFC 6120 OAUTHBEARER under require)} -body {
    set r {}
    arig::new -anonymous 1 -username "" -password "" -sasl2 require
    arig::open
    feats [mechs PLAIN ANONYMOUS]
    lappend r [shape [out]]
    arig::new -anonymous 1 -username "" -password "" -sasl2 off
    arig::open
    feats [anon_sasl2 ANONYMOUS]
    lappend r [shape [out]]
    arig::new -password "" -oauth-token "" -oauth-discover 1 -sasl2 require
    arig::open
    feats [mechs OAUTHBEARER]
    lappend r [shape [out]]
} -result {auth:ANONYMOUS authenticate:ANONYMOUS auth:OAUTHBEARER}

test sasl2-option-takes-auto-require-or-off {configure takes -sasl2 auto, require or off, auto by default, and refuses another word} -body {
    arig::new
    set r [dict get [::tacky::xmpp::session::Get $::arig::S config] -sasl2]
    lappend r [catch {arig::new -sasl2 yes} e] $e
} -result {auto 1 {-sasl2 must be auto, require or off}}

# -- the account's sign-in pin, -sasl-pin (since 1.3.8) ------------------------------

# What the pin events said, in order.
proc pins {events} { return [lmap e [of $events sasl_pin] {dict get $e pin}] }

test pin-sasl2-plain-alone-is-a-downgrade {the audit's A1: an account that signed in over SASL2 with SCRAM (its pin) meets a SASL2 offer of PLAIN alone with no channel-binding types (rules 4 and 5 pass), under -sasl2 auto and require, a FAST token held or not: nothing is sent, the condition downgrade, a reason saying the server offers less than before, and no advice to turn anything off} -body {
    set ex [dict create exporter $::arig::EX end-point $::arig::EP]
    set r {}
    foreach {which token} {auto "" require "" auto tok-0} {
        arig::new -sasl2 $which -sasl-pin {sasl2 1 mechanism scram} -autoreconnect 1 \
            -fast-token $token -fast-token-mechanism HT-SHA-256-EXPR
        arig::open {} $ex
        feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>[mechs PLAIN]"
        set w [out]
        set ev [notable]
        mockstream::advance 600000
        set why [auth_reason $ev]
        lappend r [llength $w] [auth_condition $ev] [string match "*offers less than*before*" $why] \
            [string match "*turn*off*" $why] [st state] [llength [mockstream::handles]]
    }
    set r
} -result [lrepeat 3 0 downgrade 1 0 disconnected 0]

test pin-sasl2-gone-is-a-downgrade {an account whose pin says SASL2 was used meets features with RFC 6120 SASL alone under -sasl2 auto (the default, and what an account stored before the pin signs in with): nothing sent, the condition downgrade; under -sasl2 off (the host lowered it) the RFC 6120 <auth/> goes out} -body {
    set r {}
    foreach which {auto off} {
        arig::new -sasl2 $which -sasl-pin {sasl2 1 mechanism scram}
        arig::open
        feats [mechs SCRAM-SHA-256 PLAIN]
        lappend r [shape [out]] [auth_condition [notable]]
    }
    set r
} -result {{} downgrade auth:SCRAM-SHA-256 {}}

test pin-mechanism-below-the-record-is-a-downgrade {the offer's strongest mechanism this stream can use below the pin's (plain < scram < plus) ends the authentication before anything is sent, on SASL2 and RFC 6120 SASL; at or above it the sign-in goes on} -body {
    set ex [dict create exporter $::arig::EX]
    set r {}
    foreach {pin f} [list \
            {sasl2 0 mechanism scram} [mechs PLAIN] \
            {sasl2 0 mechanism plus} [mechs SCRAM-SHA-256 PLAIN] \
            {sasl2 1 mechanism plus} [offer2 {SCRAM-SHA-256 PLAIN} absent] \
            {sasl2 0 mechanism scram} [mechs SCRAM-SHA-1 PLAIN] \
            {sasl2 1 mechanism plus} [offer2 {SCRAM-SHA-256-PLUS SCRAM-SHA-256} {tls-exporter}] \
            {sasl2 0 mechanism plain} [mechs PLAIN]] {
        arig::new -sasl-pin $pin
        arig::open {} $ex
        feats $f
        lappend r [shape [out]] [auth_condition [notable]]
    }
    set r
} -result {{} downgrade {} downgrade {} downgrade auth:SCRAM-SHA-1 {} authenticate:SCRAM-SHA-256-PLUS {} auth:PLAIN {}}

test pin-oauth-token-held-to-the-offer {an OAuth token is a credential too: an account pinned to SCRAM offered OAUTHBEARER beside PLAIN alone sends no token (downgrade); offered it beside SCRAM the token goes as before} -body {
    set r {}
    foreach f [list [offer2 {OAUTHBEARER PLAIN} absent] [offer2 {OAUTHBEARER SCRAM-SHA-256 PLAIN} absent]] {
        arig::new -password "" -oauth-token tok -sasl-pin {sasl2 1 mechanism scram}
        arig::open
        feats $f
        lappend r [shape [out]] [auth_condition [notable]]
    }
    set r
} -result {{} downgrade authenticate:OAUTHBEARER {}}

test pin-exporter-gone-is-a-downgrade {an account pinned to tls-exporter on a stream that computes the exporter meets an offer naming tls-server-end-point alone beside -PLUS: downgrade, nothing sent; on a stream without the exporter (TLS 1.2) the end point is taken} -body {
    set r {}
    foreach b [list [dict create exporter $::arig::EX end-point $::arig::EP] [dict create end-point $::arig::EP]] {
        arig::new -sasl-pin {sasl2 1 mechanism plus cb tls-exporter}
        arig::open {} $b
        feats [offer2 {SCRAM-SHA-256-PLUS SCRAM-SHA-256} {tls-server-end-point}]
        set a [lindex [out] 0]
        lappend r [expr {$a eq "" ? "" : [lindex [split [encoding convertfrom utf-8 [initial $a]] ,] 0]}] \
            [auth_condition [notable]]
    }
    set r
} -result {{} downgrade p=tls-server-end-point {}}

test pin-ssdp-gone-is-a-downgrade {an account pinned to XEP-0474 (a server-first with h= seen before) gets a server-first without h=: no proof goes out, the condition downgrade; with h= it is answered} -body {
    set r {}
    foreach extra [list "" ssdp] {
        arig::new -sasl-pin {sasl2 0 mechanism scram ssdp 1}
        arig::open
        feats [mechs SCRAM-SHA-256]
        set first [lindex [out] 0]
        if {$extra eq ""} {
            el [challenge $first $NS_SASL]
        } else {
            set h [binary encode base64 [::tacky::xmpp::session::sasl::SsdpHash SCRAM-SHA-256 {SCRAM-SHA-256} absent]]
            el [challenge $first $NS_SASL 4096 ",h=$h"]
        }
        lappend r [shape [out]] [auth_condition [notable]]
    }
    set r
} -result {{} downgrade response {}}

test pin-anonymous-and-discovery-not-pinned {an anonymous session and an OAuth discovery dial are not held to a pin (no credential goes out)} -body {
    set r {}
    arig::new -anonymous 1 -username "" -password "" -sasl-pin {sasl2 1 mechanism plus}
    arig::open
    feats [mechs ANONYMOUS]
    lappend r [shape [out]]
    arig::new -password "" -oauth-discover 1 -sasl-pin {sasl2 1 mechanism plus}
    arig::open
    feats [mechs OAUTHBEARER]
    lappend r [shape [out]]
} -result {auth:ANONYMOUS auth:OAUTHBEARER}

test pin-recorded-at-the-first-sign-in {an account with no pin (a new one, or one stored before the pin) signs in as auto and records what it reached, the event sasl_pin after the success: RFC 6120 PLAIN alone records sasl2 0 and plain, so a server without SASL2 keeps working (the audit's A4); SASL2 SCRAM-PLUS against the peer records sasl2 1, plus, the exporter and XEP-0474's h=} -body {
    arig::new
    arig::open
    feats [mechs PLAIN]
    out
    el "<success xmlns='$NS_SASL'/>"
    set r [list [pins [arig::events]]]
    lappend r [dict get [::tacky::xmpp::session::Get $::arig::S config] -sasl-pin]
    set b [dict create exporter $::arig::EX end-point $::arig::EP]
    arig::new
    set p [peer -offer-sasl2 1 -ssdp 1 -tls 1 -bindings $b -channel-binding-types {tls-exporter tls-server-end-point}]
    linked $p {} $b
    lappend r [until {[st ready]}] [pins [arig::events]]
} -cleanup {
    cut
} -result {{{sasl2 0 mechanism plain cb {} ssdp 0}} {sasl2 0 mechanism plain cb {} ssdp 0} 1 {{sasl2 1 mechanism plus cb tls-exporter ssdp 1}}}

test pin-never-lowered-by-the-server {a sign-in reaching less than the pin in some part (no h= this time) and more in another (SASL2 now) records the union, never less; one reaching nothing new records nothing} -body {
    arig::new -sasl-pin {sasl2 0 mechanism scram ssdp 1 cb tls-server-end-point}
    arig::open
    feats [sasl2 0 "" PLAIN]
    out
    set r [list [auth_condition [notable]]]
    arig::new -sasl-pin {sasl2 0 mechanism plain cb tls-exporter}
    arig::open
    feats [sasl2 0 "" PLAIN]
    out
    el [bound_success]
    lappend r [pins [arig::events]]
    arig::new -sasl-pin {sasl2 1 mechanism plain cb {} ssdp 0}
    arig::open
    feats [sasl2 0 "" PLAIN]
    out
    el [bound_success]
    lappend r [pins [arig::events]]
} -result {downgrade {{sasl2 1 mechanism plain cb tls-exporter ssdp 0}} {}}

test pin-option-checked {configure takes -sasl-pin "" or a dict of sasl2, mechanism, cb and ssdp, and refuses another shape} -body {
    arig::new -sasl-pin {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
    set r [catch {arig::new -sasl-pin {mechanism best}} e]
    lappend r $e [catch {arig::new -sasl-pin {odd}} e] $e
} -result {1 {-sasl-pin: mechanism must be plain, scram, plus or ""} 1 {-sasl-pin must be a dict of sasl2, mechanism, cb, ssdp and nofast}}

test sasl2-require-holds-on-a-websocket-it-was-not-configured-with {the audit's A2: an account dialling TCP (no -url) moved to a WebSocket by the resolver's host-meta fallback, its TLS this client's own, is held to -sasl2 require there: RFC 6120 alone gets sasl2-required; the browser's wss:// (TLS not its own) and a configured -url stay auto} -body {
    set r {}
    foreach {url link} [list "" {transport websocket} \
                             "" {transport websocket tls_version ""} \
                             wss://example.test/xmpp-websocket {transport websocket}] {
        arig::new -sasl2 require -url $url
        tacky::xmpp::session::connect $::arig::S
        set h [arig::h]
        # The resolver's fallback: the stream core framed it (RFC 7395).
        dict set ::mockstream::H($h) config endpoint websocket
        mockstream::opened $h [arig::link $link]
        mockstream::header $h
        arig::drain
        mockstream::take $h
        feats [mechs SCRAM-SHA-256 PLAIN]
        lappend r [shape [out]] [auth_condition [notable]]
    }
    set r
} -result {{} sasl2-required auth:SCRAM-SHA-256 {} auth:SCRAM-SHA-256 {}}

test scram-few-iterations-refused-whatever-the-certificate {the audit's A5 and S4: a server-first asking for fewer than 4096 iterations (RFC 7677's floor) gets no proof under a verified or pinned certificate too, not only under an exception; 4096 is answered} -body {
    set r {}
    foreach {link i} {{} 1 {} 4095 {exception 1 pinned 1} 1 {} 4096} {
        arig::new
        arig::open $link
        feats [mechs SCRAM-SHA-256]
        el [challenge [lindex [out] 0] $NS_SASL $i]
        lappend r [shape [out]] [string match "*fewer than 4096*" [auth_reason [notable]]]
    }
    set r
} -result {{} 1 {} 1 {} 1 response 0}

test upgrade-few-iterations-refused {XEP-0480 task data asking for fewer than 4096 iterations, or fewer than the SCRAM exchange just used, is refused with no hash sent} -body {
    set r {}
    foreach i {1 4095} {
        arig::new
        arig::open
        feats [upgrade_features]
        out
        el [continue_with UPGR-SCRAM-SHA-256]
        out
        el "<task-data xmlns='$NS_SASL2'><salt xmlns='$NS_SCRAM_UPGRADE' iterations='$i'>[binary encode base64 salt]</salt></task-data>"
        lappend r [llength [out]] [string match "*fewer than*" [auth_reason [notable]]]
    }
    # The peer's upgrade asks for 4096, below the 10000 its SCRAM used.
    arig::new
    set p [peer -offer-sasl2 1 -iterations 10000 -offer-upgrades {UPGR-SCRAM-SHA-256} \
        -password-mechanisms SCRAM-SHA-1]
    linked $p
    arig::wait auth_error
    lappend r [st ready] [llength [lsearch -all -index 0 [$p events] upgraded]]
} -cleanup {
    cut
} -result {0 1 0 1 0 0}

# A stream the resolver's host-meta fallback framed (RFC 7395) for a session
# with -url URL ("" for a TCP account, whose fallback it is), its TLS this
# client's own, the server's header read.
proc framed_open {{link {}}} {
    tacky::xmpp::session::connect $::arig::S
    set h [arig::h]
    dict set ::mockstream::H($h) config endpoint websocket
    mockstream::opened $h [arig::link [dict merge {transport websocket} $link]]
    mockstream::header $h
    arig::drain
    mockstream::take $h
}

test pin-fallback-websocket-holds-the-pin-as-far-as-it-can {a TCP account pinned to SASL2, -PLUS, the exporter and h= that the resolver's host-meta fallback put on a WebSocket (the XMPP ports blocked): RFC 6120 SCRAM without -PLUS or h= signs in there; a PLAIN-only offer is refused as a downgrade; a PLAIN pin takes PLAIN; a configured WebSocket (-url) is held to the whole pin} -body {
    set pin {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
    set r {}
    foreach {url p f} [list "" $pin [mechs SCRAM-SHA-256 PLAIN] \
                            "" $pin [mechs PLAIN] \
                            "" {sasl2 0 mechanism plain} [mechs PLAIN] \
                            wss://example.test/ws $pin [mechs SCRAM-SHA-256 PLAIN]] {
        arig::new -sasl-pin $p -url $url
        framed_open
        feats $f
        set w [out]
        lappend r [shape $w] [auth_condition [notable]]
        if {[shape $w] eq "auth:SCRAM-SHA-256"} {
            el [challenge [lindex $w 0] $NS_SASL]
            lappend r [shape [out]] [auth_condition [notable]]
        }
    }
    set r
} -result {auth:SCRAM-SHA-256 {} response {} {} downgrade auth:PLAIN {} {} downgrade}

test sasl-plus-refused-on-a-websocket-is-tried-unbound {Openfire 5.1 offers SCRAM-SHA-1-PLUS on its WebSocket and cannot check a binding there: refused with not-authorized, SCRAM goes once more without it on the same stream, and at once so on the session's next dial after it has signed in; refused again it is the password's, and nothing is kept. Not over TCP, not for another condition, not for an account pinned to -PLUS, whose configured WebSocket it is} -body {
    set r {}
    set plus [mechs SCRAM-SHA-256-PLUS SCRAM-SHA-256 PLAIN]
    foreach {url pin link cond} [list wss://example.test/ws {} {transport websocket} not-authorized \
            wss://example.test/ws {sasl2 0 mechanism plus} {transport websocket} not-authorized \
            wss://example.test/ws {} {transport websocket} account-disabled \
            "" {} {} not-authorized] {
        arig::new -url $url -sasl-pin $pin
        arig::open $link {exporter EXP}
        feats $plus
        set l [shape [out]]
        el [failure $NS_SASL $cond]
        lappend l [shape [out]] [auth_condition [notable]]
        if {[lindex $l 1] ne ""} {
            el [failure $NS_SASL not-authorized]
            lappend l [shape [out]] [auth_condition [notable]] [::tacky::xmpp::session::Get $::arig::S ws_unbound ""]
        }
        lappend r $l
    }
    # The fallback of an account pinned to -PLUS, then a dial after a Ready.
    arig::new -sasl-pin {sasl2 0 mechanism plus cb tls-exporter}
    framed_open
    mockstream::binding [arig::h] exporter EXP
    feats $plus
    set l [shape [out]]
    el [failure $NS_SASL not-authorized]
    lappend l [shape [out]]
    ::tacky::xmpp::session::Set $::arig::S ws_unbound 1
    lappend r $l
    arig::new -url wss://example.test/ws
    ::tacky::xmpp::session::Set $::arig::S ws_unbound 1
    arig::open {transport websocket} {exporter EXP}
    feats $plus
    lappend r [shape [out]]
} -cleanup {
    cut
} -result {{auth:SCRAM-SHA-256-PLUS auth:SCRAM-SHA-256 {} {} not-authorized {}} {auth:SCRAM-SHA-256-PLUS {} not-authorized} {auth:SCRAM-SHA-256-PLUS {} account-disabled} {auth:SCRAM-SHA-256-PLUS {} not-authorized} {auth:SCRAM-SHA-256-PLUS auth:SCRAM-SHA-256} auth:SCRAM-SHA-256}

test token-alone-on-the-websocket-fallback-is-retried {an account holding a FAST token alone that the resolver's host-meta fallback put on a WebSocket which cannot take it (no SASL2, or SASL2 without FAST): nothing is sent, the token is kept, and it is a transport failure with the condition token-unusable, retried; final without -autoreconnect, and on a token the server refuses there} -body {
    set no "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism></authentication>"
    set fast "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><fast xmlns='$NS_FAST'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline></authentication>"
    set r {}
    foreach {f auto} [list [mechs SCRAM-SHA-256 PLAIN] 1 $no 1 [mechs PLAIN] 0 $fast 1] {
        arig::new -sasl2 auto -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE -autoreconnect $auto
        framed_open
        feats $f
        set n [llength [out]]
        if {$f eq $fast} { el "<failure xmlns='$NS_SASL2'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>" }
        set ev [notable]
        lappend r [list $n [lmap e $ev {
            if {![string match *_error [dict get $e type]]} continue
            list [dict get $e type] [dict getdef $e condition ""] [dict getdef $e relink ""]
        }] \
            [st state] [dict get [tacky::xmpp::session::Get $::arig::S config] -fast-token]]
    }
    set r
} -result {{0 {{conn_error token-unusable {}}} waiting tok-0} {0 {{conn_error token-unusable {}}} waiting tok-0} {0 {{auth_error token-unusable 0}} disconnected tok-0} {1 {{auth_error not-authorized 1}} disconnected tok-0}}

test pin-comes-before-an-unusable-token {an account holding a FAST token alone: where the offer is below its pin (no SASL2; under -sasl2 off, or on the fallback WebSocket, PLAIN where SCRAM was used) it ends with the condition downgrade, not with one that has a host ask for the password; at the pin it is token-unusable; nothing is sent} -body {
    set r {}
    foreach {which open mechs} {
        auto arig::open {SCRAM-SHA-256 PLAIN}
        off arig::open PLAIN
        auto framed_open PLAIN
        off arig::open {SCRAM-SHA-256 PLAIN}
        auto framed_open {SCRAM-SHA-256 PLAIN}
    } {
        arig::new -sasl2 $which -password "" -fast-token tok-0 -fast-token-mechanism HT-SHA-256-NONE \
            -sasl-pin {sasl2 1 mechanism scram}
        $open
        feats [mechs {*}$mechs]
        lappend r [llength [out]] [auth_condition [notable]]
    }
    set r
} -result {0 downgrade 0 downgrade 0 downgrade 0 token-unusable 0 token-unusable}

test pin-fallback-websocket-records-nothing {a sign-in over the resolver's WebSocket fallback neither raises nor lowers the pin: no sasl_pin event and the session's pin as it was, a fresh account's included (it records at its next TCP sign-in, not from the fallback's offer)} -body {
    set r {}
    foreach p [list "" {sasl2 1 mechanism plain}] {
        arig::new -sasl-pin $p
        framed_open
        feats [mechs PLAIN]
        out
        el "<success xmlns='$NS_SASL'/>"
        lappend r [pins [arig::events]] [dict get [::tacky::xmpp::session::Get $::arig::S config] -sasl-pin]
    }
    set r
} -result {{} {} {} {sasl2 1 mechanism plain}}

test pin-fallback-websocket-explicit-require-refuses {sasl2 1 set explicitly (-sasl2 require) stays the user's word on the resolver's WebSocket fallback: a server without SASL2 there is refused, sasl2-required} -body {
    arig::new -sasl2 require -sasl-pin {sasl2 1 mechanism plus}
    framed_open
    feats [mechs SCRAM-SHA-256 PLAIN]
    list [shape [out]] [auth_condition [notable]]
} -result {{} sasl2-required}
