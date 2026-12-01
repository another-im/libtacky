# fail.tcl - the one failure rule of an iq handler, shared by every router
# of an inbound iq request: the client's (tacky/xmpp/modules/iq.tcl) and the
# component's (tacky/xmpp/component/component.tcl).
#
#   ::tacky::xmpp::fail CONDITION ?-type T? ?-text T? ?-app NODE?
#       raised from an iq handler: the router answers the request with this
#       stanza error (RFC 6120 8.3), CONDITION one of 8.3.3's, -type its
#       section's type unless given, -text a human text, -app an
#       application-specific condition node. It is
#           return -code error -errorcode {TACKY XMPP FAIL CONDITION TYPE TEXT APPNODE} MESSAGE
#       (MESSAGE the text, or the condition when there is none), which a
#       module may also raise by hand. A handler that throws anything else
#       is answered internal-server-error. A handler that answered the
#       request itself before it threw is not answered twice.
#   ::tacky::xmpp::fail::error_node CONDITION ?-type T? ?-text T? ?-app NODE?
#       the <error/> node of that answer.
#   ::tacky::xmpp::fail::is OPTS
#       whether the return options of a caught error carry the rule's code;
#       `::tacky::xmpp::fail::args OPTS` then gives {CONDITION TYPE TEXT APPNODE}.
#   ::tacky::xmpp::stanza_error STANZA
#       {condition C type T text X} of an error stanza: C the defined
#       condition (`unknown` when there is none), T the error's type, X its
#       text ("" when none); what a shared module reads an answer with.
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

# {TYPE TEXT APP} of CONDITION ?-type T? ?-text T? ?-app NODE?, checked.
proc ::tacky::xmpp::fail::Parse {condition argv} {
    variable Conditions
    variable Types
    if {![dict exists $Conditions $condition]} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} \
            "\"$condition\" is not a stanza error condition (RFC 6120 8.3.3)"
    }
    if {[llength $argv] % 2} {
        return -code error -level 2 -errorcode {TACKY XMPP ARG} \
            "wrong # args: should be \"CONDITION ?-type T? ?-text T? ?-app NODE?\""
    }
    set type ""
    set text ""
    set app ""
    foreach {k v} $argv {
        switch -- $k {
            -type { set type $v }
            -text { set text $v }
            -app  { set app $v }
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
    return [list $type $text $app]
}

proc ::tacky::xmpp::fail {condition args} {
    lassign [::tacky::xmpp::fail::Parse $condition $args] type text app
    return -code error -errorcode [list TACKY XMPP FAIL $condition $type $text $app] \
        [if {$text eq ""} {string cat $condition} else {string cat $text}]
}

proc ::tacky::xmpp::fail::error_node {condition args} {
    variable NS
    lassign [Parse $condition $args] type text app
    set kids [list [dict create tag $condition ns $NS attrs {} body {} tail {} children {}]]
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
    return [lrange [dict get $opts -errorcode] 3 6]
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
