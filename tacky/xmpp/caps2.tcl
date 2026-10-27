# caps2.tcl - XEP-0390 Entity Capabilities 2.0 (version 0.3.2, 2018-03-05,
# Deferred), as plain procs over node dicts. A skeleton since 1.1.6: the
# namespaces, the Hash Function Input of §4.1, a Capability Hash Set over
# it, the <c/> element and the Capability Hash Node both ways. Nothing
# calls it: libtacky advertises no urn:xmpp:caps, sends no <c
# xmlns='urn:xmpp:caps'/> in presence, never reads one and asks nobody for
# a caps2 node; XEP-0115 (modules/caps.tcl) is what is spoken.
#
#   ::tacky::caps2::input QUERY ?LANG?   -> the octet string §4.1 builds from a
#                                           disco#info <query/> node; an error
#                                           (errorcode {TACKY CAPS2 MALFORMED})
#                                           for a query §4.1 1-3 refuses. LANG
#                                           is the xml:lang an identity without
#                                           its own inherits (the query's, the
#                                           iq's, the stream's)
#   ::tacky::caps2::hashset QUERY ?ALGOS? ?LANG?
#                                        -> {ALGO BASE64 ..}, one Capability Hash
#                                           per function, sha-256 and sha3-256
#                                           unless ALGOS names others
#   ::tacky::caps2::element HASHSET      -> <c xmlns='urn:xmpp:caps'> with a
#                                           <hash xmlns='urn:xmpp:hashes:2'/> each
#   ::tacky::caps2::parse NODE           -> {ALGO BASE64 ..} of a <c/> (the node
#                                           itself or any stanza carrying one),
#                                           {} when there is none; a hash with
#                                           no algo or no value is skipped
#   ::tacky::caps2::node ALGO BASE64     -> urn:xmpp:caps#ALGO.BASE64 (§4.3)
#   ::tacky::caps2::split_node NODE      -> {ALGO BASE64}, split at the last
#                                           full stop; an error for a node that
#                                           is not a Capability Hash Node
#   ::tacky::caps2::verify QUERY ALGO BASE64 ?LANG?
#                                        -> 1 when QUERY hashes to BASE64 under
#                                           ALGO (§4.4 steps 3-4), else 0
#
# The state and store hooks (empty; documented for the implementation):
#
#   ::tacky::caps2::Learn ACC FROM HASHSET   a peer's presence carried a set
#   ::tacky::caps2::Cached ALGO BASE64       -> the cached query, "" when none
#   ::tacky::caps2::Store ALGO BASE64 QUERY  keep a verified query
#
# The hash functions are tacky::crypto::digest's (XEP-0300 names: sha-256,
# sha-512, sha3-256, sha3-512, blake2b-256, blake2b-512 as it has them),
# loaded on first use as bob.tcl does; sha-1 is refused (XEP-0300 says it
# MUST NOT be used for this).

namespace eval ::tacky {}
namespace eval ::tacky::caps2 {
    variable NS urn:xmpp:caps
    variable NS_HASHES urn:xmpp:hashes:2
    # §6.1: a server that lets clients send hashes once per stream feature
    # (optimisation), and one that takes gratuitous caps by iq.
    variable NS_OPTIMIZE urn:xmpp:caps:optimize
    variable NS_GRATUITOUS urn:xmpp:caps:gratuitous
    variable NS_DISCO http://jabber.org/protocol/disco#info
    variable NS_DATA jabber:x:data
    variable DEFAULT_ALGOS {sha-256 sha3-256}
}

proc ::tacky::caps2::Malformed {msg} {
    return -code error -level 2 -errorcode {TACKY CAPS2 MALFORMED} $msg
}

proc ::tacky::caps2::Attr {node key} {
    if {[dict exists $node attrs $key]} { return [dict get $node attrs $key] }
    return ""
}

proc ::tacky::caps2::Utf8 {s} { encoding convertto utf-8 $s }

proc ::tacky::caps2::input {query {lang ""}} {
    variable NS_DISCO
    variable NS_DATA
    set features {}
    set identities {}
    set forms {}
    foreach child [dict get $query children] {
        set tag [dict get $child tag]
        set ns [dict get $child ns]
        # A child with no namespace of its own is in the query's.
        if {$ns eq ""} { set ns $NS_DISCO }
        if {$ns eq $NS_DISCO && $tag eq "feature"} {
            lappend features $child
        } elseif {$ns eq $NS_DISCO && $tag eq "identity"} {
            lappend identities $child
        } elseif {$ns eq $NS_DATA && $tag eq "x"} {
            lappend forms $child
        } else {
            Malformed "a <$tag/> in the query, neither identity, feature nor form"
        }
    }

    # §4.1 4: the Features String.
    set fs [lmap f $features { string cat [Utf8 [Attr $f var]] \x1f }]
    set out [string cat [join [lsort $fs] ""] \x1c]

    # §4.1 5: the Identities String.
    set is [lmap i $identities {
        set l [Attr $i xml:lang]
        if {$l eq ""} { set l [Attr $i {http://www.w3.org/XML/1998/namespace lang}] }
        if {$l eq ""} { set l $lang }
        set s ""
        foreach v [list [Attr $i category] [Attr $i type] $l [Attr $i name]] {
            append s [Utf8 $v] \x1f
        }
        string cat $s \x1e
    }]
    append out [join [lsort $is] ""] \x1c

    # §4.1 2, 3 and 6: the Extensions String.
    set xs {}
    foreach form $forms {
        set formType 0
        set fields {}
        foreach c [dict get $form children] {
            switch -- [dict get $c tag] {
                reported - item { Malformed "a form with <[dict get $c tag]/>" }
                field {}
                default continue
            }
            set var [Attr $c var]
            if {$var eq "FORM_TYPE"} { set formType 1 }
            set vs [lmap v [xsearch $c value] { string cat [Utf8 [dict get $v body]] \x1f }]
            lappend fields [string cat [Utf8 $var] \x1f [join [lsort $vs] ""] \x1e]
        }
        if {!$formType} { Malformed "a form with no FORM_TYPE" }
        lappend xs [string cat [join [lsort $fields] ""] \x1d]
    }
    append out [join [lsort $xs] ""] \x1c
    return $out
}

proc ::tacky::caps2::Digest {algo bytes} {
    if {$algo in {sha-1 sha1 md5}} { error "$algo must not be used for a capability hash" }
    package require tacky::crypto
    return [::tacky::crypto::digest $algo $bytes]
}

proc ::tacky::caps2::hashset {query {algos ""} {lang ""}} {
    variable DEFAULT_ALGOS
    if {$algos eq ""} { set algos $DEFAULT_ALGOS }
    set in [input $query $lang]
    set out {}
    foreach a $algos {
        dict set out $a [binary encode base64 [Digest $a $in]]
    }
    return $out
}

proc ::tacky::caps2::element {hashset} {
    variable NS
    variable NS_HASHES
    j c -ns $NS {
        foreach {algo value} $hashset {
            j hash -ns $NS_HASHES -algo $algo -body $value
        }
    }
}

proc ::tacky::caps2::parse {node} {
    variable NS
    variable NS_HASHES
    if {[dict get $node tag] eq "c" && [dict get $node ns] eq $NS} {
        set c $node
    } else {
        set c [lindex [xsearch $node c -ns $NS] 0]
        if {$c eq ""} { return {} }
    }
    set out {}
    foreach h [xsearch $c hash -ns $NS_HASHES] {
        set algo [Attr $h algo]
        set value [string trim [dict get $h body]]
        if {$algo eq "" || $value eq "" || [dict exists $out $algo]} continue
        dict set out $algo $value
    }
    return $out
}

proc ::tacky::caps2::node {algo value} {
    variable NS
    return "$NS#$algo.$value"
}

proc ::tacky::caps2::split_node {n} {
    variable NS
    set prefix "$NS#"
    if {![string match "$prefix*" $n]} { error "not a capability hash node: $n" }
    set rest [string range $n [string length $prefix] end]
    set dot [string last . $rest]
    if {$dot < 1 || $dot == [string length $rest] - 1} { error "not a capability hash node: $n" }
    return [list [string range $rest 0 $dot-1] [string range $rest $dot+1 end]]
}

proc ::tacky::caps2::verify {query algo value {lang ""}} {
    if {[catch {hashset $query [list $algo] $lang} set]} { return 0 }
    return [expr {[dict get $set $algo] eq $value}]
}

# -- hooks, empty until XEP-0390 is spoken --------------------------------------

# A peer's presence carried HASHSET: look it up (Cached), else ask FROM for
# one of its nodes and Store the answer once verify says it hashes.
proc ::tacky::caps2::Learn {acc from hashset} { return }

# The disco#info query cached under ALGO and BASE64, "" when none.
proc ::tacky::caps2::Cached {algo value} { return "" }

# Keep QUERY, verified, under ALGO and BASE64 (the caps module's table, as
# XEP-0115's ver is kept).
proc ::tacky::caps2::Store {algo value query} { return }
