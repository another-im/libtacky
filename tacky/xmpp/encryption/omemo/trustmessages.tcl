# trustmessages.tcl - XEP-0434 Trust Messages (version 0.6.0, 2021-10-04, Experimental),
# as plain procs over node dicts: the namespace, the
# <trust-message/> element both ways, and the Trust Message URI (the
# `trust-message` XMPP URI query type) both ways. Since 1.2.0 the omemo
# module reads and writes them: XEP-0450 (autotrust.tcl) trust messages sealed in
# an OMEMO 2 SCE envelope (§5.2.1: <rpad/> and <time/> affixes, <from/> and
# <to/> too), and the URI as `omemo trust_uri` and `apply_trust_uri`; this
# file knows nothing of the sealing. urn:xmpp:tm:1 and urn:xmpp:atm:1 are
# advertised (since 1.3.0) while the account's auto trust is on (omemo
# AtmAdvertise).
#
# An owner is a dict {jid J trust {ID ..} distrust {ID ..}}, an ID a key
# identifier as raw bytes (for OMEMO 2 the identity key's 32 bytes): the
# element carries them in base64, the URI in base16.
#
#   ::tacky::tm::element USAGE ENCRYPTION OWNERS
#                                    -> <trust-message xmlns='urn:xmpp:tm:1'
#                                       usage= encryption=> with a <key-owner/>
#                                       per owner; an error for no owner or an
#                                       owner with no key
#   ::tacky::tm::parse NODE          -> {usage U encryption E owners OWNERS} of
#                                       a <trust-message/> (the node itself or
#                                       the one among its children, or its
#                                       <content/>'s), {} when there is none;
#                                       an error (errorcode {TACKY TM
#                                       MALFORMED}) for more than one (§4:
#                                       exactly one) and for one the schema of
#                                       §9 refuses (no usage, no encryption,
#                                       no owner, an owner with no jid or no
#                                       key, a key not in base64)
#   ::tacky::tm::uri OWNER ENCRYPTION
#                                    -> xmpp:JID?trust-message;encryption=E;trust=HEX;..;distrust=HEX;..
#   ::tacky::tm::parse_uri URI       -> {encryption E owner OWNER}; an error for
#                                       a URI that is not a Trust Message URI
#
# The URI's first pair is the encryption (§8.1.1); the others are trust and
# distrust in any order, kept in the order they come.

namespace eval ::tacky {}
namespace eval ::tacky::tm {
    variable NS urn:xmpp:tm:1
    # XEP-0334: a trust message has no <body/>, so it asks to be archived.
    variable NS_HINTS urn:xmpp:hints
}

proc ::tacky::tm::Malformed {msg} {
    return -code error -level 2 -errorcode {TACKY TM MALFORMED} $msg
}

proc ::tacky::tm::element {usage encryption owners} {
    variable NS
    if {$usage eq "" || $encryption eq ""} { error "a trust message needs its usage and encryption" }
    if {![llength $owners]} { error "a trust message needs a key owner" }
    foreach o $owners {
        if {[dict getdef $o jid ""] eq ""} { error "a key owner needs its jid" }
        if {![llength [dict getdef $o trust {}]] && ![llength [dict getdef $o distrust {}]]} {
            error "a key owner needs a key"
        }
    }
    j trust-message -ns $NS -usage $usage -encryption $encryption {
        foreach o $owners {
            j key-owner -jid [dict get $o jid] {
                foreach k [dict getdef $o trust {}] {
                    j trust -body [binary encode base64 $k]
                }
                foreach k [dict getdef $o distrust {}] {
                    j distrust -body [binary encode base64 $k]
                }
            }
        }
    }
}

proc ::tacky::tm::parse {node} {
    variable NS
    if {[dict get $node tag] eq "trust-message" && [dict get $node ns] eq $NS} {
        set tm $node
    } else {
        # Beside the message's other children, or inside an SCE envelope's
        # <content/>, one level further down. XEP-0434 §4 allows exactly one:
        # a node with more is refused whole.
        set tms [concat [xsearch $node trust-message -ns $NS] \
            [xsearch $node content trust-message -ns $NS]]
        if {![llength $tms]} { return {} }
        if {[llength $tms] > 1} { Malformed "[llength $tms] trust messages in one message" }
        set tm [lindex $tms 0]
    }
    set usage [xsearch $tm -get @usage]
    set encryption [xsearch $tm -get @encryption]
    if {$usage eq "" || $encryption eq ""} { Malformed "a trust message with no usage or encryption" }
    set owners {}
    foreach ko [xsearch $tm key-owner] {
        set jid [xsearch $ko -get @jid]
        if {$jid eq ""} { Malformed "a key owner with no jid" }
        set o [dict create jid $jid trust {} distrust {}]
        foreach k [dict get $ko children] {
            set tag [dict get $k tag]
            if {$tag ni {trust distrust}} continue
            set b64 [string map {" " "" "\n" "" "\r" "" "\t" ""} [dict get $k body]]
            if {$b64 eq "" || [catch {binary decode base64 -strict $b64} bytes]} {
                Malformed "a key identifier that is not base64"
            }
            dict lappend o $tag $bytes
        }
        if {![llength [dict get $o trust]] && ![llength [dict get $o distrust]]} {
            Malformed "a key owner with no key"
        }
        lappend owners $o
    }
    if {![llength $owners]} { Malformed "a trust message with no key owner" }
    return [dict create usage $usage encryption $encryption owners $owners]
}

proc ::tacky::tm::uri {owner encryption} {
    set jid [dict get $owner jid]
    if {$jid eq "" || $encryption eq ""} { error "a trust message URI needs its jid and encryption" }
    set q [list trust-message "encryption=$encryption"]
    foreach k [dict getdef $owner trust {}] { lappend q "trust=[binary encode hex $k]" }
    foreach k [dict getdef $owner distrust {}] { lappend q "distrust=[binary encode hex $k]" }
    if {[llength $q] < 3} { error "a trust message URI needs a key" }
    return "xmpp:[::tacky::XmppUriPath $jid]?[join $q {;}]"
}

proc ::tacky::tm::parse_uri {u} {
    if {![regexp {^xmpp:([^?]+)\?trust-message;(.*)$} [string trim $u] -> jid query]} {
        error "not a trust message URI"
    }
    set pairs [split $query {;}]
    if {![regexp {^encryption=(.+)$} [lindex $pairs 0] -> encryption]} {
        error "a trust message URI whose first pair is not its encryption"
    }
    if {[catch {::tacky::LinkJid [::tacky::XmppUriPathJid $jid]} jid]} {
        error "a trust message URI that names no JID"
    }
    set owner [dict create jid $jid trust {} distrust {}]
    foreach p [lrange $pairs 1 end] {
        if {![regexp {^(trust|distrust)=([0-9A-Fa-f]+)$} $p -> kind hex] || [string length $hex] % 2} {
            error "a trust message URI with a pair that is no key: $p"
        }
        dict lappend owner $kind [binary decode hex $hex]
    }
    if {![llength [dict get $owner trust]] && ![llength [dict get $owner distrust]]} {
        error "a trust message URI with no key"
    }
    return [dict create encryption $encryption owner $owner]
}
