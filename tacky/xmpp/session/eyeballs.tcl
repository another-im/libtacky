# XEP-0495 Happy Eyeballs (version 0.1.0, 2024-10-17, Experimental): RFC 8305
# dual-stack dialing applied to XMPP's SRV resolution. The SRV targets are
# taken one priority group at a time (lowest priority first; the next group
# only once every address of this one failed), AAAA and A asked for every
# target of the group at once, the addresses sorted IPv6 first and
# interleaved by family, the SRV weight order kept as a destination rule,
# and the connection attempts staggered (RFC 8305 §5's Connection Attempt
# Delay) rather than each waiting for the last to fail.
#
# A skeleton since 1.1.6: the two orderings as pure procs and the knob
# `-happy-eyeballs` (0 by default, session.tcl's Defaults), which nothing
# reads yet. Nothing here is called from a dial: the resolution and the
# dial are the stream core's (tacky-core's dial, native), which tries the
# addresses in the resolver's order one after another, and a session
# behaves the same whatever `-happy-eyeballs` says. Racing the attempts is
# a native change left for the implementation; this file is where the Tcl
# side will order what it hands down.
#
#   eyeballs::Groups SRVS    -> the SRV records grouped by priority, lowest
#                               first, a group a list of its records with
#                               the heavier weight first (RFC 2782's
#                               weighted choice made deterministic); a
#                               record is a dict {priority P weight W
#                               target T port N}
#   eyeballs::Interleave ADDRS ?FIRST?
#                            -> ADDRS (each an address, or a list whose
#                               first element is one) in RFC 8305 §4's
#                               order: FIRST (1, the First Address Family
#                               Count) IPv6 addresses, then alternately one
#                               of each family, each family's own order
#                               kept; an address with a colon is IPv6
#
# The hook (identity; documented for the implementation):
#
#   eyeballs::Plan S TARGETS -> the targets to dial, in order; TARGETS
#                               unchanged now
#
# RFC 8305's recommended timers, for the implementation.

namespace eval ::tacky::xmpp::session::eyeballs {
    namespace path ::tacky::xmpp::session
    # §3: wait this long for the AAAA answer once the A answer is in.
    variable RESOLUTION_DELAY_MS 50
    # §5: start the next attempt this long after the last one began.
    variable CONNECTION_ATTEMPT_DELAY_MS 250
    variable MIN_CONNECTION_ATTEMPT_DELAY_MS 100
    variable MAX_CONNECTION_ATTEMPT_DELAY_MS 2000
}

proc ::tacky::xmpp::session::eyeballs::Groups {srvs} {
    set byPrio {}
    foreach r $srvs {
        dict lappend byPrio [dict get $r priority] $r
    }
    set out {}
    foreach p [lsort -integer [dict keys $byPrio]] {
        set group [dict get $byPrio $p]
        set keyed [lmap r $group { list [dict get $r weight] $r }]
        # lsort is stable: equal weights keep the order they came in.
        lappend out [lmap k [lsort -integer -decreasing -index 0 $keyed] { lindex $k 1 }]
    }
    return $out
}

proc ::tacky::xmpp::session::eyeballs::Interleave {addrs {first 1}} {
    set v6 {}
    set v4 {}
    foreach a $addrs {
        if {[string first : [lindex $a 0]] >= 0} { lappend v6 $a } else { lappend v4 $a }
    }
    set out [lrange $v6 0 $first-1]
    set v6 [lrange $v6 $first end]
    set turn 4
    while {[llength $v6] || [llength $v4]} {
        if {($turn == 4 && [llength $v4]) || ![llength $v6]} {
            lappend out [lindex $v4 0]
            set v4 [lrange $v4 1 end]
            set turn 6
        } else {
            lappend out [lindex $v6 0]
            set v6 [lrange $v6 1 end]
            set turn 4
        }
    }
    return $out
}

# -- hook, the identity until XEP-0495 is spoken -------------------------------------

proc ::tacky::xmpp::session::eyeballs::Plan {S targets} { return $targets }
