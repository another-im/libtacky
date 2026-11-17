# XEP-0495 Happy Eyeballs (version 0.1.0, 2024-10-17, Experimental): RFC 8305
# dual-stack dialing applied to XMPP's SRV resolution. The SRV targets are
# taken one priority group at a time (lowest priority first; the next group
# only once every address of this one failed), AAAA and A asked for every
# target of the group at once, the addresses sorted IPv6 first and
# interleaved by family, the SRV weight order kept as a destination rule,
# and the connection attempts staggered (RFC 8305 §5's Connection Attempt
# Delay) rather than each waiting for the last to fail.
#
# Spoken since 1.2.0 by the stream core: the session's `-happy-eyeballs`
# (1 by default since 1.3.0, 0 before; connection.tcl's option, the
# installation setting `happy_eyeballs` on a client, on unless `0`) puts happy_eyeballs 1 in what
# tacky::core::stream connect is told (stream.tcl's ConnectDict) for an SRV
# dial, and tacky-core's dial (conn.rs, transport.rs's race_group) races
# each SRV priority group's targets: resolved together, IPv6 first and the
# families alternating, the SRV order kept within a family, each connect
# 250 ms after the one before (or at once after a failure), IPv4 held 50
# ms for AAAA answers still out (RFC 8305 §3), the winner secured, the
# next priority only once the group failed; a winner whose TLS fails
# leaves the rest of its group to be walked one by one. Without it each
# target is dialled in turn, its own addresses still raced. A manual host
# or a proxy dials as before. The procs below are the same orders in Tcl,
# the model the native code follows and its tests read.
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
# RFC 8305's recommended timers (the native ones are transport.rs's).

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
