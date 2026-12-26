# msglimit.tcl - `::tacky::xmpp::msglimit::*`: how large a received message may
# be and still be read. Pure; loaded with tacky::xmpp.
#
# RFC 6120 13.12 has servers bound a stanza, at no less than 10000 bytes; most
# take 256 KiB from a client. The stream refuses what is over 1 MiB or 65536
# elements (tacky-core xml.rs). This is the bound for a <message/>, below
# those: what it carries is walked many times by the modules that read it. A
# client has no way to announce it (XEP-0478 11 leaves that out on purpose), so
# docs/using.md "Large messages" says it.
#
#   ::tacky::xmpp::msglimit::over NODE KIB   -> 0, or the size in KiB found (at
#                            least) when NODE is over KIB or over ELEMENTS
#   ::tacky::xmpp::msglimit::take NODE KIB   -> NODE; or, over the bound, what is
#                            left of it: its addresses, ids and stamps, and in
#                            place of its words a notice, with the key
#                            `unreadable` as a message that cannot be opened
#                            has it. A carbon's, an archive result's or a room
#                            event's message is judged inside its wrapper,
#                            which stays, so a walk of the archive goes on.
#                            Any other pubsub event: over ELEMENTS alone,
#                            and then no notice.
#
# KIB 0 is no bound here. One under 10 is taken for 10 (RFC 6120's floor).
# The size counts names, values and text (bytes, or characters without the
# core): never more than the bytes the same element has on the wire, so a stanza that a server's limit of
# KIB let through is not over the size here.

namespace eval ::tacky::xmpp::msglimit {
    # Elements of one message. An OMEMO message to a thousand devices has two
    # thousand.
    variable ELEMENTS 8192
    # The notice's `unreadable`, which a row shows as its encryption.
    variable MARK unreadable:too-large
    # What is kept of a message over the bound, and how many of each.
    variable KEPT {
        delay urn:xmpp:delay stanza-id urn:xmpp:sid:0 origin-id urn:xmpp:sid:0
        occupant-id urn:xmpp:occupant-id:0
    }
}

proc ::tacky::xmpp::msglimit::over {node kib} {
    variable ELEMENTS
    if {$kib <= 0} { return 0 }
    set max [expr {max(10, $kib) * 1024}]
    # The core's walk (ext/core/xml.c), where there is one; a tenth of the
    # time, and in bytes.
    if {[info commands ::tacky::core::xml::over] ne ""} {
        set size [::tacky::core::xml::over $node $max $ELEMENTS]
        return [expr {$size ? max(1, $size / 1024) : 0}]
    }
    set size 0
    set n 0
    set line [list $node]
    while {[llength $line]} {
        set next {}
        foreach e $line {
            incr n
            incr size [expr {[string length [dict get $e tag]] + [string length [dict getdef $e body ""]]
                + [string length [dict getdef $e tail ""]]}]
            dict for {k v} [dict getdef $e attrs {}] { incr size [expr {[string length $k] + [string length $v]}] }
            if {$size > $max || $n > $ELEMENTS} { return [expr {max(1, $size / 1024)}] }
            set kids [dict getdef $e children {}]
            # Counted before they are gathered.
            if {$n + [llength $next] + [llength $kids] > $ELEMENTS} { return [expr {max(1, $size / 1024)}] }
            lappend next {*}$kids
        }
        set line $next
    }
    return 0
}

proc ::tacky::xmpp::msglimit::take {node kib} {
    set size [over $node $kib]
    if {!$size} { return $node }
    # A node's news (XEP-0060) is nobody's message: a sticker pack or a
    # large list is held to the count of elements alone, the stream's 1 MiB
    # standing over it. A room's message in one (MUC/Sub) is a message.
    if {[Event $node]} {
        set in [Within $node {event items item message} $kib]
        if {$in ne ""} { return $in }
        if {![over $node 1048576]} { return $node }
        return [Left $node]
    }
    # A message inside: it is the large one, the wrapper keeps its place.
    foreach path {
        {result forwarded message} {sent forwarded message} {received forwarded message}
        {mentions forwarded message}
    } {
        set in [Within $node $path $kib]
        if {$in ne ""} { return $in }
    }
    Left $node
}

# NODE with the message at PATH below it bounded, "" when there is none. The
# first of each step alone: a wrapper has one.
proc ::tacky::xmpp::msglimit::Within {node path kib} {
    set path [lassign $path tag]
    set i -1
    foreach c [dict getdef $node children {}] {
        incr i
        if {[dict get $c tag] ne $tag} continue
        if {[llength $path]} { set c [Within $c $path $kib] } else { set c [take $c $kib] }
        if {$c eq ""} { return "" }
        # What stands beside it in the wrapper is the server's; not kept where
        # that is what is large.
        set kids [lreplace [dict get $node children] $i $i $c]
        dict set node children $kids
        if {[over $node $kib]} { dict set node children [list {*}[Few $node] $c] }
        return $node
    }
    return ""
}

proc ::tacky::xmpp::msglimit::Event {node} {
    foreach c [lrange [dict getdef $node children {}] 0 63] {
        if {[dict get $c tag] eq "event" && [dict getdef $c ns ""] eq "http://jabber.org/protocol/pubsub#event"} { return 1 }
    }
    return 0
}

# The children of NODE that say who, when and which.
proc ::tacky::xmpp::msglimit::Few {node} {
    variable KEPT
    set out {}
    foreach c [lrange [dict getdef $node children {}] 0 255] {
        if {[dict getdef $KEPT [dict get $c tag] ""] ne [dict getdef $c ns ""] || [dict getdef $c ns ""] eq ""} continue
        dict set c children {}
        dict set c body [string range [dict getdef $c body ""] 0 255]
        lappend out $c
        if {[llength $out] == 8} break
    }
    return $out
}

proc ::tacky::xmpp::msglimit::Left {node} {
    variable MARK
    set kids [Few $node]
    # Something was said: a body, or a sealed one. A receipt or an event of
    # that size says nothing to anybody.
    set said 0
    foreach c [lrange [dict getdef $node children {}] 0 255] {
        if {[dict get $c tag] in {body encrypted openpgp mail event}} { set said 1; break }
    }
    if {[dict getdef [dict getdef $node attrs {}] type ""] in {error headline} || [Event $node]} { set said 0 }
    if {$said} {
        lappend kids [dict create tag body attrs {} children {} \
            body "\[A message here was too large to be read.\]" tail {} ns jabber:client]
        dict set node unreadable $MARK
    }
    dict set node children $kids
    dict set node body ""
    return $node
}
