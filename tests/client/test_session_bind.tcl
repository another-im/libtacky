# tacky/xmpp/session/bind.tcl: RFC 6120 bind and XEP-0386 Bind 2 (R10 of the
# stream-core design, and the provisional features of R16 that Bind 2 sets).
# Ported from the Rust session's cases, each naming its test: the bound JID
# checked lowercase against the account, a <conflict/> as an auth error that
# names its condition and is never retried, only the bind's own iq taken for
# its answer, and Bind 2's request and inline answers.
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
set NS_BIND urn:ietf:params:xml:ns:xmpp-bind
set NS_BIND2 urn:xmpp:bind:0
set NS_SM urn:xmpp:sm:3
set NS_CARBONS urn:xmpp:carbons:2
set NS_CSI urn:xmpp:csi:0

# Through PLAIN and the restart to the post-auth features, which offer bind
# and SM; the bind iq the session wrote.
proc to_bind {args} {
    set post "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>"
    if {[dict exists $args -post]} {
        set post [dict get $args -post]
        dict unset args -post
    }
    arig::new {*}$args
    arig::open
    feats "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms>"
    out
    el "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"
    mockstream::header [arig::h] {id s2}
    feats $post
    return [lindex [out] 0]
}

proc sasl2_csi {} {
    return [sasl2 0 "<feature var='urn:xmpp:csi:0'/>"]
}

# -- R10: RFC 6120 bind -------------------------------------------------------------------

test bind-iq-asks-for-the-resource {the bind iq carries the resource asked for and its own id; none when no resource is configured} -body {
    set iq [to_bind]
    set r [list [dict get $iq tag] [attr $iq type] [string match bind-* [attr $iq id]] \
        [body [child [child $iq bind $NS_BIND] resource $NS_BIND]] [::tacky::xmpp::session::Get $::arig::S phase]]
    set iq [to_bind -resource ""]
    lappend r [child [child $iq bind $NS_BIND] resource]
} -result {iq set 1 desk bind {}}

test bind-only-its-own-iq-answers-it {an iq other than the answer to the bind is not taken for it: nothing follows it; the real answer is, and <enable/> goes out (spec_stream.rs an_iq_other_than_the_answer_to_the_bind_is_not_taken_for_it)} -body {
    set iq [to_bind]
    el "<iq type='result' id='other'><bind xmlns='$NS_BIND'><jid>me@example.test/x</jid></bind></iq>"
    set w1 [out]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/r</jid></bind></iq>"
    list [llength $w1] [shape [out]] [types]
} -result {0 enable {}}

test bind-a-session-listed-without-optional-is-established-after-the-bind {post-auth features listing RFC 3921's <session/> without <optional/>: the session iq follows the bind's answer, and <enable/> and Ready follow its result; listed with <optional/>, or not at all, no session iq (PA2 L2)} -body {
    set NS_SESSION urn:ietf:params:xml:ns:xmpp-session
    set iq [to_bind -post "<bind xmlns='$NS_BIND'/><session xmlns='$NS_SESSION'/><sm xmlns='urn:xmpp:sm:3'/>"]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/desk</jid></bind></iq>"
    set w [out]
    set sess [lindex $w 0]
    set r [list [shape $w] [attr $sess type] [expr {[child $sess session $NS_SESSION] ne ""}] [st ready]]
    el "<iq type='result' id='[attr $sess id]'/>"
    lappend r [shape [out]]
    el "<enabled xmlns='urn:xmpp:sm:3' id='s' resume='true'/>"
    lappend r [st ready]
    set iq [to_bind -post "<bind xmlns='$NS_BIND'/><session xmlns='$NS_SESSION'><optional/></session><sm xmlns='urn:xmpp:sm:3'/>"]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/desk</jid></bind></iq>"
    lappend r [shape [out]]
} -result {iq set 1 0 enable 1 enable}

test bind-a-refused-session-iq-goes-on {a session iq the server answers with an error is no end: RFC 6120 dropped the step and a redial would be refused the same way under the backoff for ever, so the session goes on to <enable/> and Ready as after a result (RV26 L3)} -body {
    set NS_SESSION urn:ietf:params:xml:ns:xmpp-session
    set iq [to_bind -post "<bind xmlns='$NS_BIND'/><session xmlns='$NS_SESSION'/><sm xmlns='urn:xmpp:sm:3'/>"]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/desk</jid></bind></iq>"
    set sess [lindex [out] 0]
    el "<iq type='error' id='[attr $sess id]'><error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
    set r [list [shape [out]] [llength [of [notable] disconnected]]]
    el "<enabled xmlns='urn:xmpp:sm:3' id='s' resume='true'/>"
    lappend r [st ready]
} -result {enable 0 1}

test bind-stanzas-before-sm-enabled-reach-the-host {a message and an iq routed to the bound JID after the bind's answer and before <enabled/> are held and handed to the host once ready, uncounted (the review's A-L1)} -body {
    set iq [to_bind]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/r</jid></bind></iq>"
    out
    el "<message from='you@example.test/p' to='me@example.test/r' id='early1' type='chat'><body>hi</body></message>"
    el "<iq type='set' from='me@example.test' id='push1'><query xmlns='jabber:iq:roster'/></iq>"
    set before [lmap e [notable] { dict get $e type }]
    el "<enabled xmlns='$NS_SM' id='sm-1' resume='true'/>"
    set evs [lmap e [notable] {
        if {[dict get $e type] eq "ready"} { list ready } elseif {[dict get $e type] eq "stanza"} {
            list [attr [dict get $e node] id] [dict get $e h]
        } else continue
    }]
    list $before $evs
} -result {{} {ready {early1 0} {push1 0}}}

test bind-server-chosen-resource-is-the-ready-jid {the server binds another resource than the one asked for: the ready carries the JID it bound (conn's bound_jid), not the resource asked for} -body {
    set iq [to_bind]
    el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/desk.x9Qa</jid></bind></iq>"
    el "<enabled xmlns='$NS_SM' id='sm-1' resume='true'/>"
    set ev [lindex [of [notable] ready] 0]
    list [body [child [child $iq bind $NS_BIND] resource $NS_BIND]] [dict get $ev resumed] [dict get $ev jid]
} -result {desk 0 me@example.test/desk.x9Qa}

test bind-answer-neither-result-nor-error-refused {an answer to the bind of type set is refused, naming the type (spec_stream.rs an_answer_to_the_bind_that_is_neither_result_nor_error_is_refused)} -body {
    set iq [to_bind]
    el "<iq type='set' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>me@example.test/r</jid></bind></iq>"
    set e [lindex [notable] 0]
    list [dict get $e type] [string match {*type set*} [dict get $e reason]]
} -result {disconnected 1}

test bind-refused-names-the-stanza-error-condition {a bind refused with <conflict/> inside <error/> (the request echoed before it) is an auth error naming conflict, not bind or error (negotiate.rs a_refused_bind_names_the_stanza_error_condition)} -body {
    set iq [to_bind]
    el "<iq type='error' id='[attr $iq id]'><bind xmlns='$NS_BIND'><resource>desk</resource></bind>\
        <error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>\
        <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>taken</text></error></iq>"
    set e [lindex [notable] 0]
    list [dict get $e type] [dict get $e condition] [dict get $e reason]
} -result {auth_error conflict {resource binding failed: conflict}}

test bind-peer-foreign-jid-refused {against the peer binding someone else's JID: an auth error saying so, never ready (runner.rs a_foreign_bound_jid_is_refused)} -body {
    arig::new
    set p [peer -bind-as victim@other.test]
    linked $p
    set e [wait auth_error]
    list [string match *unexpected\ JID* [dict get $e reason]] [st ready]
} -cleanup {
    cut
} -result {1 0}

test bind-peer-conflict-is-an-auth-error-never-retried {against the peer refusing the bind with <conflict/>: an auth error naming the condition, disconnected, not retried even with autoreconnect (runner.rs a_bind_conflict_names_its_condition)} -body {
    arig::new -autoreconnect 1 -backoff {20}
    set p [peer -refuse-bind conflict]
    linked $p
    set e [wait auth_error]
    set before [llength [lsearch -all -index 0 [$p events] connected]]
    mockstream::advance 5000
    arig::drain
    list [dict get $e condition] [string match *resource\ binding\ failed* [dict get $e reason]] [st ready] [st state] \
        [llength [mockstream::handles]] $before
} -cleanup {
    cut
} -result {conflict 1 0 disconnected 0 1}

test bind-peer-case-difference-is-fine {against the peer binding Me@Example.TEST: the same account, ready (runner.rs a_case_difference_in_the_bound_jid_is_fine)} -body {
    arig::new
    set p [peer -bind-as Me@Example.TEST]
    linked $p
    list [until {[st ready]}] [string tolower [dict get [lindex [of [notable] ready] 0] jid]]
} -cleanup {
    cut
} -result {1 me@example.test/desk}

test bind-nodeprep-case-folding-is-the-same-account {a server preparing with nodeprep folds case fully (RFC 3454 B.2): an account typed straße, οδυσσευς or İzmir bound as strasse, οδυσσευσ or i\u0307zmir is ready, the server's JID adopted; a localpart that differs beyond the folding is still refused} -body {
    set r {}
    foreach {user bound} [list straße strasse \u03bf\u03b4\u03c5\u03c3\u03c3\u03b5\u03c5\u03c2 \u03bf\u03b4\u03c5\u03c3\u03c3\u03b5\u03c5\u03c3 \
            \u0130zmir i\u0307zmir strase strasse] {
        set iq [to_bind -username $user]
        el "<iq type='result' id='[attr $iq id]'><bind xmlns='$NS_BIND'><jid>$bound@example.test/desk</jid></bind></iq>"
        el "<enabled xmlns='$NS_SM' id='sm-1' resume='true'/>"
        set ev [lindex [notable] 0]
        lappend r [dict get $ev type]
        if {[dict get $ev type] eq "ready"} {
            lappend r [expr {[dict get $ev jid] eq "$bound@example.test/desk"}]
        }
    }
    set r
} -result {ready 1 ready 1 ready 1 auth_error}

test bind-conflict-stream-error-is-retried-under-the-backoff {a <conflict/> stream error is the server closing this stream for another that took its place: a conn_error naming it, retried under the backoff (PA2 M3: no instant reroll that kicks another device); any other stream error is a conn_error with its condition, retried} -body {
    arig::new -autoreconnect 1 -backoff {20}
    set p [peer]
    linked $p
    until {[st ready]}
    events
    $p send-xml "<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    set e [wait conn_error]
    set r [list [dict get $e condition] [string match *conflict* [dict get $e reason]]]
    lappend r [st state]
    cut
    $p destroy
    arig::new -autoreconnect 1 -backoff {20}
    set p [peer]
    linked $p
    until {[st ready]}
    events
    $p send-xml "<stream:error><policy-violation xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    set e [wait conn_error]
    lappend r [dict get $e condition] [st state]
} -cleanup {
    cut
} -result {conflict 1 waiting policy-violation waiting}

test bind-no-bind-offered-ends {post-auth features offering neither a resume nor <bind/> end the stream: no usable features} -body {
    arig::new
    arig::open
    feats "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms>"
    el "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"
    mockstream::header [arig::h] {id s2}
    feats "<ver xmlns='urn:xmpp:features:rosterver'/>"
    string match *no\ usable\ stream\ features* [dict get [lindex [notable] 0] reason]
} -result 1

# -- Bind 2 ---------------------------------------------------------------------------------

test bind2-request-shape {the Bind 2 request: the tag, SM's <enable resume='true'/> and carbons inside, as the offer's inline features name them; none of them when not named (sasl2_stream.rs, the bind half of a_password_login_authenticates_binds_...)} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    set b [child [lindex [out] 0] bind $NS_BIND2]
    set r [list [lmap c [dict get $b children] {list [dict get $c tag] [dict get $c ns]}] [attr [child $b enable $NS_SM] resume]]
    arig::new
    arig::open
    feats "<authentication xmlns='$NS_SASL2'><mechanism>PLAIN</mechanism><inline><bind xmlns='$NS_BIND2'/></inline></authentication>"
    set b [child [lindex [out] 0] bind $NS_BIND2]
    lappend r [lmap c [dict get $b children] {dict get $c tag}]
} -result {{{tag urn:xmpp:bind:0} {enable urn:xmpp:sm:3} {enable urn:xmpp:carbons:2}} true tag}

test bind2-sm-off-asks-for-none {-sm 0: neither the Bind 2 request nor the SASL2 one carries an <enable/> or a <resume/>, though the offer names SM} -body {
    arig::new -sm 0
    arig::open
    feats [sasl2 0]
    set a [lindex [out] 0]
    set b [child $a bind $NS_BIND2]
    list [lmap c [dict get $b children] {dict get $c ns}] [child $a resume $NS_SM] [child $a enable $NS_SM]
} -result {{urn:xmpp:bind:0 urn:xmpp:carbons:2} {} {}}

test bind2-foreign-jid-refused {a Bind 2 <success/> whose authorization-identifier is another account is refused as the RFC 6120 bind is} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>victim@other.test/abc</authorization-identifier><bound xmlns='$NS_BIND2'/></success>"
    set e [lindex [notable] 0]
    list [dict get $e type] [dict get $e reason]
} -result {auth_error {Server bound an unexpected JID}}

test bind2-csi-named-inline-is-offered-once-bound {CSI named among Bind 2's inline features: an active host says nothing inside the bind; bound, the provisional features are the inline list (the pre-auth list gone) and CSI is offered (sasl2_stream.rs csi_named_inline_in_bind_2_is_offered_once_bound)} -body {
    arig::new
    arig::open
    feats [sasl2_csi]
    set b [child [lindex [out] 0] bind $NS_BIND2]
    el [bound_success]
    set ev [lindex [of [notable] ready] 0]
    list [lsearch -index 1 [dict get $b children] $NS_CSI] [dict get $ev features] [::tacky::xmpp::session::Get $::arig::S provisional] \
        [expr {$NS_CSI in [dict get $ev inline]}]
} -result {-1 {urn:xmpp:carbons:2 urn:xmpp:sm:3 urn:xmpp:csi:0} 1 0}

test bind2-inactive-host-says-inactive-inside-the-bind {an inactive host says <inactive/> inside the bind, and the bound stream names CSI among what Bind 2 enabled (sasl2_stream.rs an_inactive_host_says_inactive_inside_the_bind; sasl2.rs csi_declared_before_connect_goes_inside_the_bind)} -body {
    arig::new
    tacky::xmpp::session::active $::arig::S 0
    arig::open
    feats [sasl2_csi]
    set b [child [lindex [out] 0] bind $NS_BIND2]
    el [bound_success]
    set ev [lindex [of [notable] ready] 0]
    list [expr {[child $b inactive $NS_CSI] ne ""}] [child $b active $NS_CSI] [expr {$NS_CSI in [dict get $ev inline]}]
} -result {1 {} 1}

test bind2-csi-absent-is-neither-said-nor-offered {a server not naming CSI inline is not told inside the bind, and the bound stream does not offer it (sasl2_stream.rs csi_absent_from_bind_2_is_neither_said_inline_nor_offered)} -body {
    arig::new
    tacky::xmpp::session::active $::arig::S 0
    arig::open
    feats [sasl2 0]
    set b [child [lindex [out] 0] bind $NS_BIND2]
    el [bound_success]
    set ev [lindex [of [notable] ready] 0]
    list [lsearch -index 1 [lmap c [dict get $b children] {list [dict get $c tag] [dict get $c ns]}] $NS_CSI] \
        [dict get $ev features] [st csi]
} -result {-1 {urn:xmpp:carbons:2 urn:xmpp:sm:3} 0}

test bind2-inline-resume-enables-nothing {an inline <resumed/> keeps the offer's word on CSI, records nothing as enabled, and the resumed stream is ready at once (sasl2_stream.rs an_inline_resume_keeps_csi_offered_and_enables_nothing)} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id prev-1
    ::tacky::xmpp::session::Dset $::arig::S sm durable_h 5
    arig::open
    feats [sasl2_csi]
    set a [lindex [out] 0]
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>\
        <resumed xmlns='$NS_SM' previd='prev-1' h='0'/></success>"
    set ev [lindex [of [notable] ready] 0]
    list [attr [child $a resume $NS_SM] previd] [dict get $ev resumed] [dict get $ev inline] \
        [expr {$NS_CSI in [dict get $ev features]}] [::tacky::xmpp::session::Get $::arig::S provisional]
} -result {prev-1 1 {} 1 1}

test bind2-server-chosen-resource-is-the-ready-jid {Bind 2 binds a resource of the server's choosing (the tag asked for, desk configured): the ready carries the authorization-identifier's full JID (conn's bound_jid)} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    out
    el [bound_success]
    set ev [lindex [of [notable] ready] 0]
    list [dict get $ev resumed] [dict get $ev jid]
} -result {0 me@example.test/abc}

test bind2-inline-resume-keeps-the-jid-bound-before {an inline <resumed/> beside a bare authorization-identifier: the ready carries the full JID the resumed session was bound to} -body {
    arig::new
    ::tacky::xmpp::session::Dset $::arig::S sm id prev-1
    ::tacky::xmpp::session::Dset $::arig::S sm durable_h 0
    ::tacky::xmpp::session::Set $::arig::S bound_jid me@example.test/abc
    arig::open
    feats [sasl2 0]
    out
    el "<success xmlns='$NS_SASL2'><authorization-identifier>me@example.test</authorization-identifier>\
        <resumed xmlns='$NS_SM' previd='prev-1' h='0'/></success>"
    set ev [lindex [of [notable] ready] 0]
    list [dict get $ev resumed] [dict get $ev jid]
} -result {1 me@example.test/abc}

test bind2-features-after-bound-replace-the-inline-list {features the server sends after a SASL2 bind replace the inline list: the server's own, and no longer provisional (sasl2_stream.rs features_after_a_sasl2_bind_replace_the_inline_list)} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    el [bound_success]
    events
    feats "<csi xmlns='$NS_CSI'/><ver xmlns='urn:xmpp:features:rosterver'/>"
    list [types] [::tacky::xmpp::session::session::Features $::arig::S] [::tacky::xmpp::session::Get $::arig::S provisional] [st csi]
} -result {features {urn:xmpp:csi:0 urn:xmpp:features:rosterver} 0 1}

# The pre-authentication features in ejabberd's shape: the SASL2 offer, and
# beside it what the session will have (pre-approval, roster versioning)
# with what only negotiation reads (STARTTLS done, the SASL list, register).
proc preauth_ejabberd {} {
    return "[sasl2 0]<register xmlns='http://jabber.org/features/iq-register'/>\
        <sub xmlns='urn:xmpp:features:pre-approval'/><ver xmlns='urn:xmpp:features:rosterver'/>"
}

test bind2-preauth-features-stand-for-the-session {ejabberd's shape: pre-approval and roster versioning offered before authentication and nothing sent after the Bind 2 <success/>: the ready names them beside the inline list, and none of SASL, SASL2 or register} -body {
    arig::new
    arig::open
    feats [preauth_ejabberd]
    out
    el [bound_success]
    set ev [lindex [of [notable] ready] 0]
    lsort [dict get $ev features]
} -result {urn:xmpp:carbons:2 urn:xmpp:features:pre-approval urn:xmpp:features:rosterver urn:xmpp:sm:3}

test bind2-own-features-after-ready-are-an-event {Prosody's shape: the server's own features right after the Bind 2 <success/> come once the stream is ready, as a features event naming them; they replace the inline list, and what the pre-auth features carried is added behind them} -body {
    arig::new
    arig::open
    feats [preauth_ejabberd]
    out
    el [bound_success]
    events
    feats "<ver xmlns='urn:xmpp:features:rosterver'/><csi xmlns='$NS_CSI'/>"
    set ev [lindex [of [notable] features] 0]
    list [dict get $ev features] [::tacky::xmpp::session::session::Features $::arig::S]
} -result {{urn:xmpp:features:rosterver urn:xmpp:csi:0 urn:xmpp:features:pre-approval} {urn:xmpp:features:rosterver urn:xmpp:csi:0 urn:xmpp:features:pre-approval}}

# A SASL2 bind on OFFER, the server's own features OWN after Ready (none
# when "-"), the host away, the link lost, and an inline resume: the CSI
# words written at the resumed Ready and by the end of R16's delay, status
# csi, and whether the ready event names CSI.
proc csi_after_resume {own {offer ""}} {
    if {$offer eq ""} { set offer [sasl2 0] }
    arig::new
    arig::open
    feats $offer
    out
    el [bound_success]
    if {$own ne "-"} { feats $own }
    tacky::xmpp::session::active $::arig::S 0
    mockstream::advance 100
    out
    mockstream::closed [arig::h] eof "the link went away"
    events
    arig::open
    feats $offer
    out
    el "<success xmlns='$::NS_SASL2'><authorization-identifier>me@example.test/abc</authorization-identifier>\
        <resumed xmlns='$::NS_SM' previd='resume-1' h='0'/></success>"
    set ev [lindex [of [notable] ready] 0]
    set words {}
    foreach n [out] { if {[dict get $n ns] eq $::NS_CSI} { lappend words [dict get $n tag] } }
    mockstream::advance 100
    set later {}
    foreach n [out] { if {[dict get $n ns] eq $::NS_CSI} { lappend later [dict get $n tag] } }
    list [dict get $ev resumed] $words $later [st csi] [expr {$::NS_CSI in [dict get $ev features]}]
}

test bind2-resume-says-the-word-to-a-server-whose-own-features-offered-csi {ejabberd's shape: CSI only in the server's own features after the bind, none after the resume; the resumed stream, which starts active on the server, is told the host's word at once} -body {
    csi_after_resume "<csi xmlns='$NS_CSI'/><sm xmlns='$NS_SM'/>"
} -result {1 inactive {} 1 1}

test bind2-resume-says-nothing-to-a-server-whose-own-features-lacked-csi {the server's own features after the bind did not offer CSI: the resumed stream is told nothing} -body {
    csi_after_resume "<sm xmlns='$NS_SM'/>"
} -result {1 {} {} 0 0}

test bind2-resume-keeps-the-hold-when-csi-is-only-inline {Prosody's community mod_sasl2_bind2 without mod_csi: CSI listed inline, the server's own features without it; a resume says nothing, even when R16's delay is up} -body {
    csi_after_resume "<sm xmlns='$NS_SM'/>" [sasl2_csi]
} -result {1 {} {} 0 0}

test bind2-resume-without-the-servers-own-features-holds-as-before {no features of the server's own were seen in the session: a resume on an inline list naming CSI holds the word and says it when the delay is up (R16)} -body {
    csi_after_resume - [sasl2_csi]
} -result {1 {} inactive 1 1}

test bind2-fresh-bind-forgets-the-servers-word-on-csi {a fresh SASL2 bind is a new session: what an earlier one's server features said of CSI does not stand in its inline list} -body {
    arig::new
    arig::open
    feats [sasl2 0]
    out
    el [bound_success]
    feats "<csi xmlns='$NS_CSI'/>"
    set out [st csi]
    mockstream::closed [arig::h] eof "the link went away"
    events
    ::tacky::xmpp::session::Dset $::arig::S sm id ""
    arig::open
    feats [sasl2 0]
    out
    el [bound_success]
    lappend out [st csi] [::tacky::xmpp::session::Get $::arig::S provisional]
} -result {1 0 1}

test bind2-peer-features-after-bound {against the peer in Prosody's shape: the bound session's own features right behind the <success/> replace the inline list} -body {
    arig::new
    set p [peer -offer-sasl2 1 -offer-csi-inline 1 -features-after-bound 1 -tls 1]
    linked $p
    until {[st ready]}
    until {![::tacky::xmpp::session::Get $::arig::S provisional]}
    list [::tacky::xmpp::session::session::Features $::arig::S] [st csi]
} -cleanup {
    cut
} -result {urn:xmpp:features:rosterver 0}

test bind2-refused-enable-inside-bound {a <failed/> inside <bound/> (the server would not enable SM): ready without stream management, nothing enabled inline but carbons} -body {
    arig::new
    set p [peer -offer-sasl2 1 -refuse-enable 1 -tls 1]
    linked $p
    set ok [until {[st ready]}]
    list $ok [st sm_enabled] [dict get [lindex [of [notable] ready] 0] inline]
} -cleanup {
    cut
} -result {1 0 urn:xmpp:carbons:2}

test relay-rfc-6120-bind-over-starttls {over the relay's STARTTLS preamble and the real stream: SCRAM-SHA-256-PLUS, the restart, the RFC 6120 bind with the resource asked for, and SM (sasl2.rs a_peer_without_sasl2_still_binds_the_old_way, over the real stream)} -constraints relay -body {
    set p [fakepeer create ::arig::rpeer -username me -password secret -domain example.test -relay 1]
    arig::relayed $p starttls
    list [until {[st ready]} 10000] [dict get [lindex [of [notable] ready] 0] jid] [st sm_enabled] \
        [lindex [lsearch -inline -index 0 [$p events] scram] 1] [lindex [lsearch -inline -index 0 [$p events] bind] 1]
} -cleanup {
    arig::unrelay
    catch {::arig::rpeer destroy}
} -result {1 me@example.test/desk 1 tls-exporter desk}
