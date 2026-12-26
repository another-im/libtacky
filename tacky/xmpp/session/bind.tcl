# Resource binding: RFC 6120 §7's <bind/> iq, and XEP-0386 Bind 2, which
# rides inside the SASL2 <authenticate/> sasl.tcl writes (R1, R10 and the
# provisional features of R16 in the stream-core design).
#
# Bind 2 is asked for with the <tag/> a server prefixes generated resources
# with, and inline what the server's offer says it will do inside the bind:
# XEP-0198's <enable/> (sm.tcl's, or a plain one behind an inline <resume/>
# so that a refused resume still gets a session that can be resumed), XEP-0280
# carbons, and XEP-0352's <inactive/> when the host has said the user is not
# looking (csi.tcl's). A <success/> that resumes is followed by no
# <stream:features/>, and one that binds by the server's own only after
# Ready, so the offer's word on what a bound session has stands in for
# them: `features` becomes that list of namespaces and `provisional` 1,
# until the server's own features arrive (Features), which may say more or
# less: ejabberd's inline list leaves CSI out, and Prosody's community
# mod_sasl2_bind2 lists urn:xmpp:csi:0 whether or not mod_csi is loaded
# (csi.tcl holds its word back while provisional, and goes by what the
# server's own said earlier in the session).
#
# The bound JID is the session's to check (session.tcl's Ready compares it,
# lowercase, with user@domain): this file sets `jid` and hands over. A bind
# refused with <conflict/> is an auth error naming the condition, never
# retried with the same resource; only the answer to the bind's own iq is
# taken for it.
#
# A SASL2 sign-in has no restart, so what the server offered before it is
# still the stream's: the namespaces there that are not negotiation's own
# (TLS, SASL, SASL2, register, the IAP version), such as roster versioning
# and pre-approval, are `carried` (sasl.tcl's Begin; pipelining.tcl's Features on
# a pipelined stream), and session::Features adds them to whatever list is
# in force, the inline one or the server's own after it. ejabberd
# advertises those before authentication, and its own features after the
# bind may come after the roster is fetched.
#
# The `bind` key holds {carbons 0|1 csi 0|1 bound {NS ...} id ID session ID},
# the last the RFC 3921 session iq's while it is out (SessionRequired).

namespace eval ::tacky::xmpp::session::bind {
    namespace path ::tacky::xmpp::session
    variable NS_BIND urn:ietf:params:xml:ns:xmpp-bind
    variable NS_BIND2 urn:xmpp:bind:0
    variable NS_SESSION urn:ietf:params:xml:ns:xmpp-session
    variable NS_SASL2 urn:xmpp:sasl:2
    variable NS_SM urn:xmpp:sm:3
    variable NS_CARBONS urn:xmpp:carbons:2
    variable NS_CSI urn:xmpp:csi:0
    variable DEFAULT_SOFTWARE libtacky
    # What only negotiation reads among the pre-authentication features.
    variable NEGOTIATION {
        urn:ietf:params:xml:ns:xmpp-tls urn:ietf:params:xml:ns:xmpp-sasl
        urn:xmpp:sasl:2 urn:xmpp:sasl-cb:0 urn:ietf:params:xml:ns:xmpp-bind
        urn:ietf:params:xml:ns:xmpp-session http://jabber.org/features/iq-register
        http://jabber.org/features/compress urn:xmpp:iap:0
    }
}

# The node builder and lookup are sasl.tcl's.
proc ::tacky::xmpp::session::bind::E {args} { tailcall sasl::E {*}$args }
proc ::tacky::xmpp::session::bind::Child {args} { tailcall sasl::Child {*}$args }

# The text of NODE, "" for no node.
proc ::tacky::xmpp::session::bind::Body {node} {
    if {$node eq ""} { return "" }
    return [string trim [dict get $node body]]
}

proc ::tacky::xmpp::session::bind::Software {S} {
    variable DEFAULT_SOFTWARE
    set s [dict get [Get $S config] -software]
    return [if {$s eq ""} {string cat $DEFAULT_SOFTWARE} else {string cat $s}]
}

# The namespaces a SASL2 offer says the bind will do inline (XEP-0386 §3.1:
# <feature var='...'/> under the bind's own <inline/>).
proc ::tacky::xmpp::session::bind::OfferedInline {offer} {
    variable NS_SASL2
    variable NS_BIND2
    set bind2 [Child [Child $offer inline $NS_SASL2] bind $NS_BIND2]
    set out {}
    set inline [Child $bind2 inline $NS_BIND2]
    if {$inline eq ""} { return $out }
    foreach f [dict get $inline children] {
        if {[dict get $f tag] eq "feature" && [dict exists $f attrs var]} {
            lappend out [dict get $f attrs var]
        }
    }
    return $out
}

# The namespaces of the pre-authentication FEATURES (the node) that are the
# session's rather than negotiation's.
proc ::tacky::xmpp::session::bind::Carried {features} {
    variable NEGOTIATION
    set out {}
    if {$features eq "" || [catch {dict get $features children} kids]} { return $out }
    foreach c $kids {
        set ns [dict get $c ns]
        if {$ns ni $NEGOTIATION && $ns ni $out} { lappend out $ns }
    }
    return $out
}

# The <bind/> to put inside the <authenticate/> answering OFFER (the SASL2
# <authentication/> node), or "" when the offer has no Bind 2.
proc ::tacky::xmpp::session::bind::Request {S offer} {
    variable NS_SASL2
    variable NS_BIND2
    variable NS_SM
    variable NS_CARBONS
    variable NS_CSI
    set inline [Child $offer inline $NS_SASL2]
    set bind2 [Child $inline bind $NS_BIND2]
    # What a bound or resumed session has, standing in for the features the
    # server sends late or not at all after such a <success/>: the bind's
    # inline list, and XEP-0198 when the offer's own <inline/> has <sm/> --
    # that one with or without Bind 2, since an inline resume needs none.
    set features [OfferedInline $offer]
    set bound $features
    if {[Child $inline sm $NS_SM] ne "" && $NS_SM ni $bound} { lappend bound $NS_SM }
    Set $S bind [dict create carbons 0 csi 0 bound $bound id ""]
    if {$bind2 eq ""} { return "" }
    # The user's own resource, where one is chosen, goes as the tag.
    set tag [dict get [Get $S config] -bind-tag]
    set kids [list [E tag $NS_BIND2 {} {} [if {$tag ne ""} {string cat $tag} else {Software $S}]]]
    if {$NS_SM in $features && [sm::Wanted $S]} {
        if {[sm::Resumable $S]} {
            # The <resume/> goes beside the bind (sasl.tcl); should the server
            # refuse it, this <enable/> gives the fresh session an id to
            # resume later (XEP-0386 §3.3).
            lappend kids [E enable $NS_SM {resume true}]
        } else {
            set enable [sm::Request $S]
            if {$enable ne ""} { lappend kids $enable }
        }
    }
    if {$NS_CARBONS in $features} {
        lappend kids [E enable $NS_CARBONS]
        Dset $S bind carbons 1
    }
    # XEP-0352 inline: a fresh session starts active, so only the other word
    # is worth saying, and only to a server that does CSI inside the bind.
    if {$NS_CSI in $features} {
        set word [csi::Inline $S]
        if {$word ne ""} {
            lappend kids $word
            Dset $S bind csi 1
        }
    }
    Dset $S auth bind2 1
    return [E bind $NS_BIND2 {} $kids]
}

# RFC 6120 bind, from the post-authentication FEATURES: the iq with the
# resource asked for, if any.
proc ::tacky::xmpp::session::bind::Begin {S features} {
    variable NS_BIND
    Set $S features $features
    Set $S provisional 0
    if {[Child $features bind $NS_BIND] eq ""} {
        session::End $S transport "negotiation failed: no usable stream features offered" ""
        return
    }
    set resource [dict get [Get $S config] -resource]
    set kids {}
    if {$resource ne ""} { lappend kids [E resource $NS_BIND {} {} $resource] }
    set id bind-[format %08x [expr {int(rand() * 0x7fffffff)}]]
    set b [Get $S bind]
    if {$b eq ""} { set b [dict create carbons 0 csi 0 bound {}] }
    dict set b id $id
    dict set b session ""
    Set $S bind $b
    # Over RFC 7395 each element is a document of its own, with no header to
    # inherit jabber:client from; on a stream the header's default
    # namespace is the stanza's.
    set ns [expr {[Get $S framed] ? "jabber:client" : ""}]
    stream::Phase $S bind
    session::Send $S [E iq $ns [dict create type set id $id] [list [E bind $NS_BIND {} $kids]]]
}

# The answer to the bind, during `phase bind`. Any other iq the server sends
# is not the bind's answer, however it is shaped: 0, and the stream holds it
# for the host with any other stanza before ready (stream.tcl HoldEarly).
proc ::tacky::xmpp::session::bind::Handle {S node} {
    variable NS_BIND
    if {[dict get $node tag] ne "iq"} { return 0 }
    set attrs [dict get $node attrs]
    set sid [Dget $S bind session]
    if {$sid ne "" && [dict exists $attrs id] && [dict get $attrs id] eq $sid} {
        return [SessionAnswer $S $node]
    }
    set id [Dget $S bind id]
    if {$id eq "" || ![dict exists $attrs id] || [dict get $attrs id] ne $id} {
        session::Log $S debug "an iq that is not the answer to the bind, held for the host"
        return 0
    }
    set type [dict getdef $attrs type ""]
    switch -- $type {
        result {}
        error {
            set cond [StanzaCondition $node]
            session::End $S auth "resource binding failed: $cond" $cond
            return 1
        }
        default {
            set shown [if {$type eq ""} {string cat "(none)"} else {string cat $type}]
            session::End $S transport \
                "negotiation failed: the answer to the bind is of type $shown, neither result nor error" ""
            return 1
        }
    }
    Dset $S bind id ""
    set jid [Body [Child [Child $node bind $NS_BIND] jid]]
    Set $S jid $jid
    Set $S inline {}
    if {[SessionRequired [Get $S features]]} {
        variable NS_SESSION
        set sid sess-[format %08x [expr {int(rand() * 0x7fffffff)}]]
        Dset $S bind session $sid
        set ns [expr {[Get $S framed] ? "jabber:client" : ""}]
        session::Send $S [E iq $ns [dict create type set id $sid] [list [E session $NS_SESSION]]]
        return 1
    }
    # XEP-0198 last, so the counters start where stanzas begin; sm.tcl says
    # Ready itself when the features offer none.
    sm::Begin $S
    return 1
}

# RFC 3921 §3's session establishment, which RFC 6120 dropped: a legacy
# server (an old Openfire, jabberd2) that lists <session/> in its
# post-authentication features without draft-cridland-xmpp-session's
# <optional/> may refuse the roster and presence until it is asked for.
# Asked then, right after the bind; a server that marks it optional, or
# lists none (every modern one), is not asked. Bind 2
# has no such step.
proc ::tacky::xmpp::session::bind::SessionRequired {features} {
    variable NS_SESSION
    set s [Child $features session $NS_SESSION]
    if {$s eq ""} { return 0 }
    return [expr {[Child $s optional $NS_SESSION] eq ""}]
}

# The answer to the session iq: a result goes on as a bind result does, and
# so does an error: the step is RFC 6120's no longer, and ending on it
# redialled into the same refusal under the backoff for ever; a
# server that truly needs it refuses what follows, which the host sees. An
# answer of any other type ends the connection.
proc ::tacky::xmpp::session::bind::SessionAnswer {S node} {
    Dset $S bind session ""
    set type [if {[dict exists $node attrs type]} {dict get $node attrs type}]
    if {$type eq "error"} {
        session::Log $S warning "the server refused the RFC 3921 session iq ([StanzaCondition $node]); going on without it"
        set type result
    }
    if {$type eq "result"} {
        sm::Begin $S
        return 1
    }
    set cond [if {$type eq "error"} {StanzaCondition $node} elseif {$type eq ""} {string cat "the answer is of type (none)"} else {string cat "the answer is of type $type"}]
    session::End $S transport "session establishment failed: $cond" [if {$type eq "error"} {string cat $cond}]
    return 1
}

# The condition of a stanza error (RFC 6120 §8.3): the first child of its
# <error/> that is not <text/>. The stanza's own first child may be the
# request echoed back, as ejabberd does.
proc ::tacky::xmpp::session::bind::StanzaCondition {node} {
    set err [Child $node error]
    if {$err ne ""} {
        foreach c [dict get $err children] {
            if {[dict get $c tag] ne "text"} { return [dict get $c tag] }
        }
    }
    return undefined-condition
}

# A SASL2 <success/> that resumed or bound (SUCCESS is the whole element):
# the inline answers in order -- a refused resume, the resume, the bind with
# the <enabled/> inside it -- and the provisional features.
proc ::tacky::xmpp::session::bind::Inline {S success} {
    variable NS_SASL2
    variable NS_BIND2
    variable NS_SM
    variable NS_CARBONS
    variable NS_CSI
    set resumed [Child $success resumed $NS_SM]
    set bound [Child $success bound $NS_BIND2]
    if {$resumed eq "" && $bound eq ""} return
    Set $S features [Dget $S bind bound]
    Set $S provisional 1
    set failed [Child $success failed $NS_SM]
    if {$failed ne ""} { sm::Inline $S $failed }
    if {![Get $S conn]} return
    if {$resumed ne ""} {
        # The bind was not used: nothing is enabled anew, and the host says
        # its CSI word again over the resumed stream (csi.tcl). A <resumed/>
        # for another session, or without a count, ends the connection in
        # sm.tcl.
        Set $S inline {}
        sm::Inline $S $resumed
        if {![Get $S conn]} return
        session::Ready $S 1
        return
    }
    # A fresh session: what an earlier one's server features said of CSI is
    # not this one's to go by.
    csi::Forget $S
    Set $S jid [Body [Child $success authorization-identifier $NS_SASL2]]
    set inline {}
    set enabled [Child $bound enabled $NS_SM]
    if {$enabled ne ""} { lappend inline $NS_SM }
    # Carbons and <inactive/> are answered with nothing inside <bound/>
    # (XEP-0386 §3.2 includes only results that exist): having asked a
    # server that offered them is what there is to record.
    if {[Dget $S bind carbons 0]} { lappend inline $NS_CARBONS }
    if {[Dget $S bind csi 0]} { lappend inline $NS_CSI }
    Set $S inline $inline
    foreach c [dict get $bound children] {
        if {[dict get $c ns] eq $NS_SM} { sm::Inline $S $c }
    }
    if {![Get $S conn]} return
    session::Ready $S 0
}

# The server's own <stream:features/> after Ready: they replace the inline
# list (stream.tcl then lets csi.tcl say or drop the word it held).
proc ::tacky::xmpp::session::bind::Features {S node} {
    Set $S features $node
    Set $S provisional 0
}
