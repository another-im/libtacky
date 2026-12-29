# fail.tcl - the one failure rule of an iq handler, shared by every router
# of an inbound iq request: the client's (tacky/xmpp/client/iq.tcl) and the
# component's (tacky/xmpp/services/component/component.tcl).
#
#   ::tacky::xmpp::fail CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?
#       raised from an iq handler: the router answers the request with this
#       stanza error (RFC 6120 8.3), CONDITION one of 8.3.3's, -type its
#       section's type unless given, -text a human text, -app an
#       application-specific condition node. -uri, for `gone` and `redirect`
#       alone, is the new address, the text of the condition element itself
#       (8.3.3.5, 8.3.3.14): a JID, written as its xmpp: URI, or a URI as it
#       is; what is neither is refused (since 1.5.0). It is
#           return -code error -errorcode {TACKY XMPP FAIL CONDITION TYPE TEXT APPNODE ?URI?} MESSAGE
#       (MESSAGE the text, or the condition when there is none), which a
#       module may also raise by hand. A handler that throws anything else
#       is answered internal-server-error. A handler that answered the
#       request itself before it threw is not answered twice.
#   ::tacky::xmpp::fail::error_node CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?
#       the <error/> node of that answer.
#   ::tacky::xmpp::fail::is OPTS
#       whether the return options of a caught error carry the rule's code;
#       `::tacky::xmpp::fail::args OPTS` then gives
#       {CONDITION TYPE TEXT APPNODE URI}.
#   ::tacky::xmpp::stanza_error STANZA
#       {condition C type T text X} of an error stanza: C the defined
#       condition (`unknown` when there is none), T the error's type, X its
#       text ("" when none); what a shared module reads an answer with.
#   ::tacky::xmpp::refusal::current
#       {condition C type T} of the stanza error being handled right now, {}
#       when none is: what a caller's -onerror may read beside the text it is
#       called with, and what the wire puts beside the message of an error
#       reply (issue #156). It is a dynamic scope, so no module has to pass
#       it on: whatever hands an answer to the code that waits for it calls
#       that code by `::tacky::xmpp::refusal::during STANZA CMD ?ARG ..?`
#       (iq.tcl for every iq answer, the client for an error presence or
#       message). A request that fails there failed on that refusal.
#       With an error of the library's own it is {code W}, W its errorcode's
#       words (`code` below); a refusal passed on with a code has all three.
#       With them `text`, the error's <text/> as whoever refused wrote it, cut
#       to TextMax characters, absent when there was none: a stranger's
#       words, for the host to show and never for a log.
#   ::tacky::xmpp::refusal::ours STANZA CMD ?ARG ..?
#       the same for an error stanza libtacky made itself for a request
#       nobody answered (iq.tcl): no text, its words are the message's.
#   ::tacky::xmpp::refusal::thrown OPTS CMD ?ARG ..?
#       CMD for an error a call itself threw (OPTS its return options), with
#       that error's code and outside any refusal: thrown while the refusal
#       of another request was handled, it has nothing to do with it.
#   ::tacky::xmpp::refusal::coded ERRORCODE CMD ?ARG ..?
#       CMD with that code beside the refusal of now: for an -onerror a
#       module calls itself for what it would else throw with ERRORCODE.
#   ::tacky::xmpp::refusal::code ERRORCODE
#       the words of an errorcode a host may see, joined by spaces ("CHATS
#       ENCRYPT", "TACKY MODULE_OFF ox"), "" for one that is not the
#       library's. Only a family in Families counts, and of it the leading
#       words in capitals; after those in WordAfter also plain lower-case
#       words, which are the library's own there (a module's or protocol's
#       name, a reason). The first word that is neither ends it, so no text,
#       path, key or address of the tail gets out, nor Tcl's own codes
#       (POSIX, TCL, ARITH ...). A new errorcode that ends in a word not
#       from a fixed set must not be added to WordAfter.
#   ::tacky::xmpp::refusal::flags STANZA
#       -condition, -type and -text of an error stanza, for an event.
#   ::tacky::xmpp::refusal::kept CMD
#       CMD as a command prefix that runs under the refusal of now whenever
#       it is called: for an -onerror called later than the answer it
#       reports (from a timer).
#
# Arguments that are not a stanza error are a Tcl error with errorcode
# {TACKY XMPP ARG}: the caller's bug.

namespace eval ::tacky::xmpp::fail {
    variable NS urn:ietf:params:xml:ns:xmpp-stanzas
    # RFC 6120 8.3.3: every defined condition and the type its section gives.
    variable Conditions {
        bad-request modify          conflict cancel
        feature-not-implemented cancel forbidden auth
        gone cancel                 internal-server-error cancel
        item-not-found cancel       jid-malformed modify
        not-acceptable modify       not-allowed cancel
        not-authorized auth         policy-violation modify
        recipient-unavailable wait  redirect modify
        registration-required auth  remote-server-not-found cancel
        remote-server-timeout wait  resource-constraint wait
        service-unavailable cancel  subscription-required auth
        undefined-condition cancel  unexpected-request wait
    }
    variable Types {auth cancel continue modify wait}
}

# The address U of a gone or redirect as RFC 6120 has it: the xmpp: URI (RFC
# 5122) of a JID, or a URI as it is. "" for "", an error for what is neither.
proc ::tacky::xmpp::fail::Address {u} {
    if {$u eq ""} { return "" }
    if {[string length $u] <= 8192} {
        # (a JID's domain may hold more than a host's name does, a scheme's
        # colon too, so that a broken URI would pass for one)
        if {[regexp {^[A-Za-z][A-Za-z0-9+.-]*:[^\s\x00-\x1f\x7f<>"{}|\\^`]+$} $u]} { return $u }
        if {[jid valid $u] && [jid query $u] eq ""
                && [regexp {^(?:[^:<>"&'\\%]+|\[[0-9A-Fa-f:.]+\])$} [jid domain $u]]} {
            jid explode $u e
            set out xmpp:
            if {$e(username) ne ""} { append out [Pct $e(username)] @ }
            append out $e(domain)
            if {$e(resource) ne ""} { append out / [Pct $e(resource)] }
            return $out
        }
    }
    error "-uri is no JID and no URI: \"[string range $u 0 80]\""
}

# The ASCII characters RFC 5122's nodeid and resid do not take, escaped; what
# is not ASCII stands (an IRI).
proc ::tacky::xmpp::fail::Pct {s} {
    set out ""
    foreach c [split $s ""] {
        if {[string is ascii $c] && ![regexp {^[A-Za-z0-9._~!$()*+,;=-]$} $c]} { set c [format %%%02X [scan $c %c]] }
        append out $c
    }
    return $out
}

# {TYPE TEXT APP URI} of CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?,
# checked.
proc ::tacky::xmpp::fail::Parse {condition argv} {
    variable Conditions
    variable Types
    if {![dict exists $Conditions $condition]} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} \
            "\"$condition\" is not a stanza error condition (RFC 6120 8.3.3)"
    }
    if {[llength $argv] % 2} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} \
            "wrong # args: should be \"CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?\""
    }
    set type ""
    set text ""
    set app ""
    set uri ""
    foreach {k v} $argv {
        switch -- $k {
            -type { set type $v }
            -text { set text $v }
            -app  { set app $v }
            -uri  { set uri $v }
            default {
                return -code error -level 2 -errorcode {TACKY XMPP ARG} "unknown option $k"
            }
        }
    }
    if {$type eq ""} { set type [dict get $Conditions $condition] }
    if {$type ni $Types} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} \
            "-type must be one of [join $Types {, }], not \"$type\""
    }
    if {$app ne "" && ([catch {dict size $app}] || ![dict exists $app tag])} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} "-app must be a node dict"
    }
    if {$uri ne "" && $condition ni {gone redirect}} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} "-uri is for gone and redirect, not $condition"
    }
    if {[catch {Address $uri} uri]} { return -code error -level 2 -errorcode {TACKY XMPP ARG} $uri }
    return [list $type $text $app $uri]
}

proc ::tacky::xmpp::fail {condition args} {
    lassign [::tacky::xmpp::fail::Parse $condition $args] type text app uri
    return -code error -errorcode [list TACKY XMPP FAIL $condition $type $text $app {*}[if {$uri ne ""} {list $uri}]] \
        [if {$text eq ""} {string cat $condition} else {string cat $text}]
}

proc ::tacky::xmpp::fail::error_node {condition args} {
    variable NS
    lassign [Parse $condition $args] type text app uri
    set kids [list [dict create tag $condition ns $NS attrs {} body $uri tail {} children {}]]
    if {$text ne ""} {
        lappend kids [dict create tag text ns $NS attrs {} body $text tail {} children {}]
    }
    if {$app ne ""} {
        foreach k {ns attrs body tail children} {
            if {![dict exists $app $k]} { dict set app $k {} }
        }
        lappend kids $app
    }
    return [dict create tag error ns {} attrs [dict create type $type] body {} tail {} \
        children $kids]
}

proc ::tacky::xmpp::fail::is {opts} {
    return [expr {[dict exists $opts -errorcode]
        && [lrange [dict get $opts -errorcode] 0 2] eq {TACKY XMPP FAIL}}]
}

proc ::tacky::xmpp::fail::args {opts} {
    return [lrange [dict get $opts -errorcode] 3 7]
}

proc ::tacky::xmpp::stanza_error {stanza} {
    set NS urn:ietf:params:xml:ns:xmpp-stanzas
    set condition ""
    set type ""
    set text ""
    if {![catch {dict get $stanza children} kids]} {
        foreach c $kids {
            if {[dict getdef $c tag ""] ne "error"} continue
            if {[dict exists $c attrs type]} { set type [dict get $c attrs type] }
            set first ""
            foreach k [dict getdef $c children {}] {
                set tag [dict get $k tag]
                if {$first eq ""} { set first $tag }
                if {$tag eq "text"} {
                    if {[dict getdef $k ns ""] eq $NS && $text eq ""} { set text [dict getdef $k body ""] }
                } elseif {$condition eq "" && [dict getdef $k ns ""] eq $NS} {
                    set condition $tag
                }
            }
            # A sender that left the namespace off: the first child.
            if {$condition eq "" && $first ne "text"} { set condition $first }
            break
        }
    }
    if {$condition eq ""} { set condition unknown }
    return [dict create condition $condition type $type text $text]
}

namespace eval ::tacky::xmpp::refusal {
    variable Current {}
    # The most characters of a refusal's <text/> handed on.
    variable TextMax 500
    variable Families {TACKY TACKY_MESSAGE TACKY_OMEMO TACKY_OMEMO_TERMINAL
        TACKY_OMEMO_NOT_READY TACKY_PTE TACKY_PTE_SEAL CHATMAIL CHATS MATRIX
        MEETINGS MEGOLM MESSAGE MTPROTO OMEMO OTR OX VERIFY WEBXDC}
    variable WordAfter {
        "TACKY MODULE_OFF" "TACKY NOT_BUILT" "TACKY TIER"
        "TACKY MESSAGE SEND_DIRECT" "MESSAGE CARRIER_OFF" "MESSAGE CARRIER_REFUSED"
        "MATRIX REFUSED" "MTPROTO REFUSED" "OTR REFUSED" "OMEMO ROOM_NOT_ELIGIBLE"
    }
}

proc ::tacky::xmpp::refusal::current {} {
    variable Current
    return $Current
}

proc ::tacky::xmpp::refusal::during {stanza args} {
    variable TextMax
    set refusal {}
    if {[dict getdef [dict getdef $stanza attrs {}] type ""] eq "error"} {
        set refusal [::tacky::xmpp::stanza_error $stanza]
        set text [string trim [string range [string trim [dict get $refusal text]] 0 $TextMax-1]]
        if {$text eq ""} { dict unset refusal text } else { dict set refusal text $text }
    }
    Under $refusal {*}$args
}

# -error (the condition) and -text of an error stanza, the text cut as above,
# "" for none: for an event that has both (muc <SubjectFailed>).
proc ::tacky::xmpp::refusal::told {stanza} {
    during $stanza ::apply {{} {
        set refusal [::tacky::xmpp::refusal::current]
        list -error [dict get $refusal condition] -text [dict getdef $refusal text ""]
    }}
}

proc ::tacky::xmpp::refusal::ours {stanza args} {
    set refusal {}
    if {[dict getdef [dict getdef $stanza attrs {}] type ""] eq "error"} {
        set refusal [dict remove [::tacky::xmpp::stanza_error $stanza] text]
    }
    Under $refusal {*}$args
}

proc ::tacky::xmpp::refusal::thrown {opts args} {
    set code [code [dict getdef $opts -errorcode {}]]
    Under [if {$code ne ""} { dict create code $code }] {*}$args
}

proc ::tacky::xmpp::refusal::coded {errorcode args} {
    set refusal [current]
    set code [code $errorcode]
    if {$code ne ""} { dict set refusal code $code }
    Under $refusal {*}$args
}

proc ::tacky::xmpp::refusal::code {errorcode} {
    variable Families
    variable WordAfter
    if {![string is list -strict $errorcode] || [lindex $errorcode 0] ni $Families} { return "" }
    set words {}
    set lower 0
    foreach w $errorcode {
        if {!$lower && [regexp {^[A-Z][A-Z0-9_]{0,31}$} $w]} {
            lappend words $w
            continue
        }
        if {!$lower && [join $words] ni $WordAfter} break
        set lower 1
        if {![regexp {^[a-z][a-z0-9_-]{0,31}$} $w]} break
        lappend words $w
    }
    # A family alone says nothing.
    if {[llength $words] < 2} { return "" }
    return [join $words]
}

proc ::tacky::xmpp::refusal::flags {stanza} {
    set out {}
    dict for {k v} [::tacky::xmpp::stanza_error $stanza] { lappend out -$k $v }
    return $out
}

proc ::tacky::xmpp::refusal::kept {cmd} {
    list ::tacky::xmpp::refusal::Under [current] {*}$cmd
}

proc ::tacky::xmpp::refusal::Under {refusal args} {
    variable Current
    set saved $Current
    set Current $refusal
    try {
        uplevel #0 $args
    } finally {
        set Current $saved
    }
}
