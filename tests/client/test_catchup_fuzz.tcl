# The message catch-up and history under catchup_fuzz.tcl's simulated
# server: the seeds that once lost messages -- at random settings, and
# with the server's clock an hour behind and an hour ahead with
# whole-second stamps -- lose none. A failure names each seed and what it
# lost; `tclsh9.0 tests/client/catchup_fuzz.tcl -seed N -v 1` (with the
# same -skew and -sec) replays it with its event log.
package require tcltest
namespace import ::tcltest::*

set ::FUZZ_LIB 1
source [file join [file dirname [info script]] catchup_fuzz.tcl]

namespace eval ::catchupFuzz {}

# The seeds of $seeds that lose anything under $force, each with its losses.
proc ::catchupFuzz::losses {seeds {force {}}} {
    set out {}
    foreach seed $seeds {
        set lost [dict get [sim::seed $seed 80 $force] lost]
        if {[llength $lost]} { lappend out $seed [lrange $lost 0 5] }
    }
    return $out
}

test catchup-fuzz-random-seeds-lose-nothing {the seeds that lost messages at random settings lose none} -body {
    ::catchupFuzz::losses {85 589 595 656 700 777 785 850 1182 1234 1262 1311
        1322 1332 1476 1544 1550 1693}
} -result {}

test catchup-fuzz-server-behind-loses-nothing {with the server an hour behind, stamping whole seconds, the seeds that lost messages lose none} -body {
    ::catchupFuzz::losses {85 106} \
        {-skew -3600000000 -sec 1}
} -result {}

test catchup-fuzz-server-ahead-loses-nothing {with the server an hour ahead, stamping whole seconds, the seeds that lost messages lose none} -body {
    ::catchupFuzz::losses {85 88} {-skew 3600000000 -sec 1}
} -result {}

test catchup-fuzz-one-page-walks-lose-nothing {with every walk capped at one page, the seeds that lost messages lose none} -body {
    ::catchupFuzz::losses {114} {-pages 1}
} -result {}

# The archive forgets the id a walk continues after -- a room's newest
# rows moderated, a contact's newest dropped -- and the walk goes on
# after a stored row before it (message.tcl ProbeIds): nothing is lost,
# at our clock or with the server an hour behind. Seeds whose walks were
# refused, several times in 8, 12, 16, 39.
test catchup-fuzz-moderated-anchor-loses-nothing {with the newest rows moderated or dropped from the archives, the seeds whose walks were refused lose none} -body {
    concat [::catchupFuzz::losses {2 8 9 12 16 39} {-moderate 1}] \
        [::catchupFuzz::losses {8 12 24 32} {-moderate 1 -skew -3600000000}]
} -result {}

# A walk from a stamp of ours -- a send the link lost, pending at the next
# connect; a wake after a sleep the link died in -- under a server clock
# behind ours: bounded by `start` on our clock it skipped what the server
# stamped below the bound, and its complete settle swept the holes
# (RVL-TCL M1). These seeds lost messages so before the walk continued
# after a stored row (message.tcl CatchupFromStart) or bounded on the
# server's clock (ServerBound); the default events never reached that
# walk at all (fromStart counts it).
test catchup-fuzz-walks-from-a-stamp-lose-nothing {with sleeps, lost sends and room trims and the server an hour behind, the seeds that lost messages to a start bound on our clock lose none, and their walks did start from a stamp} -body {
    set lost {}
    set walks 0
    foreach seed {2 4 5 9 11 15 16 28} {
        set r [sim::seed $seed 80 {-wake 1 -skew -3600000000}]
        if {[llength [dict get $r lost]]} { lappend lost $seed [lrange [dict get $r lost] 0 5] }
        incr walks [dict get $r fromStart]
    }
    list $lost [expr {$walks > 0}]
} -result {{} 1}

cleanupTests
