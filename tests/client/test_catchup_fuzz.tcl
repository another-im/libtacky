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
# server's clock (serverBound); the default events never reached that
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

# The archive's whole-second stamps beside our arrival times, the two clocks
# up to two seconds apart: a line stood above the one before it.
test catchup-fuzz-lines-of-one-second-keep-their-order {with an archive of whole seconds, the seeds whose chats showed a line above the one before it show none} -body {
    lmap seed {3 8 18 21 23 27} { dict get [sim::seed $seed 80 {-sec 1}] inversions }
} -result {0 0 0 0 0 0}

# Queries refused with the link up, rushes of messages within a second across
# a page's edge: a walk refused beside the peek's page was taken for complete
# by its stamps, and what lay between them was asked for by nothing.
test catchup-fuzz-refused-pages-lose-nothing {with an archive of whole seconds that refuses four queries in ten, the seeds that lost messages lose none} -body {
    ::catchupFuzz::losses {35 68 92 120} {-sec 1 -fail 0.4}
} -result {}

# A walk cut short, a line read live after it, the link gone again: what the
# offline store held is newer than that line, though it stands above the anchor.
test catchup-fuzz-offline-lines-after-a-live-one-keep-their-order {with queries refused and walks cut short, the seeds whose offline lines stood above the one read live before them show none so} -body {
    lmap seed {76 142 195} { dict get [sim::seed $seed 80 {-sec 0 -fail 0.2}] inversions }
} -result {0 0 0}

# An archive that does not say whose its ids are, of whole seconds, and more
# lines in one than its page holds: after one id it refused every page went by
# the stamp, which does not get past such a second.
test catchup-fuzz-refused-ids-of-whole-seconds-lose-nothing {with ids no archive vouches for, whole seconds and rushes, the seeds that lost messages lose none} -body {
    concat [::catchupFuzz::losses {4 36 43} {-loose 1 -sec 1 -fail 0.4}] \
        [::catchupFuzz::losses {47} {-loose 1 -sec 1 -fail 0.2}]
} -result {}

# A first walk that ends inside a second of which the offline store brought a
# message: the hole lay on the wrong side of it (message.tcl AddSeam).
test catchup-fuzz-first-walk-cut-in-a-second-loses-nothing {the first walk's end inside a second with an offline copy: the seed that lost messages loses none} -body {
    ::catchupFuzz::losses {210} {-sec 1 -fail 0.15}
} -result {}

# A server that names no archive id on what it delivers: a page of the
# archive's copies of rows with none marked nothing below it, and a chat all
# below a first walk's end was marked only where a row had an id.
test catchup-fuzz-rows-with-no-archive-id-lose-nothing {with live messages that name no archive id and queries refused, the seeds that lost messages lose none, and no walk is anchored at a row without one} -body {
    concat [::catchupFuzz::losses {1 39 79 131 136 209 294 334 427} {-idless 1 -fail 0.3 -sec 0}] \
        [::catchupFuzz::losses {58 79 210} {-idless 1 -fail 0.3 -sec 1}]
} -result {}

# An account that says mam:2 and not sid:0: its walks go on from what its
# own pages named.
test catchup-fuzz-ids-nobody-vouches-for-lose-nothing {with live ids that are not the archive's, on an account that does not vouch for its ids, no message is lost} -body {
    ::catchupFuzz::losses {5} {-loose 1 -sec 1}
} -result {}

# Openfire's archive: a page is `id past the cursor, ordered by the
# millisecond, the first N`, so a page's end inside a burst left out a
# message with a lower id than the last one's, and the walk after the last
# never had it (mam.tcl PageEdge): the account's messages and a room's,
# with no hole left. Seeds that lost some before.
test catchup-fuzz-an-archive-of-milliseconds-loses-nothing {with an archive that gives one millisecond's messages in any order, the seeds that lost messages at a page's edge lose none} -body {
    concat [::catchupFuzz::losses {1 4 28 42 67 101 141 162 304 328} {-ms 20}] \
        [::catchupFuzz::losses {31 42 66 101 162 273} {-ms 8}]
} -result {}

# The same archive, not vouching for its ids, its pages held to the place
# their cursor was given for (mam.tcl Astray): the account's and the room's.
# 452 has pages by the stamp that begin below the walk's own cursor, 334 a
# room read on from a place kept beside a hole (unreadspans.tcl AskSeam), the
# last three a cursor refused.
test catchup-fuzz-an-archive-that-goes-on-elsewhere-loses-nothing {an archive that does not vouch for its ids and answers some cursors from another place: no message is lost} -body {
    concat [::catchupFuzz::losses {4 7 8 9 13 21 22 24 32 36 42 52 53 156 195} {-ms 10 -loose 1 -astray 1}] \
        [::catchupFuzz::losses {452} {-ms 20 -loose 1 -astray 1 -wake 1}] \
        [::catchupFuzz::losses {334 1029 1037 1050} {-ms 10 -loose 1 -astray 1 -fail 0.3}]
} -result {}

# Its <count/> the size of each page, or none, and a page cut below what was
# asked for (mam.tcl Ends): the first are seeds that lost some to a count
# believed.
test catchup-fuzz-a-count-of-the-page-is-not-the-end {such an archive whose <count/> is its page's own size, or left out, and whose pages are cut at fifty: no message is lost} -body {
    concat [::catchupFuzz::losses {3001 3003 3004 3008 3010 3014} {-ms 10 -loose 1 -astray 1 -count own}] \
        [::catchupFuzz::losses {3601 3602} {-ms 100 -loose 1 -astray 1 -count own -cap 50}] \
        [::catchupFuzz::losses {4101 4102} {-ms 60 -loose 1 -astray 1 -count none -cap 50 -fail 0.3}]
} -result {}

# What the overlap costs: 100 messages a minute apart come in as many pages
# as they fill, each page's edge read twice; a burst of 100, ten to the
# millisecond, in no more, with 257 messages sent for the 100.
test catchup-fuzz-an-archive-of-milliseconds-is-read-once {the walk through such an archive asks no more pages than there are and repeats a message a page; one through a burst asks no more either, for longer pages} -body {
    set out {}
    set ::acc $::ACC
    foreach step {60000000 100} {
        set ::sim::now 1767225600000000
        set archive {}
        for {set i 1} {$i <= 100} {incr i} {
            lappend archive [dict create id s$i ts [incr ::sim::now $step] peer a@x]
        }
        set tenv [tacky_env -mock conn -account $::ACC]
        uplevel #0 [dict get $tenv -setup]
        set ::sim::force {-ms 20}
        ::sim::reset 1
        set ::sim::archive $archive
        set after ""
        set asked 0
        set queries 0
        set seen {}
        while 1 {
            incr asked
            set ::gotPage ""
            $::_client mam query -max 20 {*}[if {$after ne ""} {list -after $after}] \
                -command {apply {{r} { set ::gotPage $r }}}
            while {$::gotPage eq ""} {
            set iq [tacky_mam_last]
            incr queries
            lassign [::sim::selectPage 0 [::sim::parseQuery $iq]] _ page complete
            tacky_mam_answer $iq [lmap m $page {
                j result -ns urn:xmpp:mam:2 -id [dict get $m id] {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [::sim::stamp [dict get $m ts]]
                    }
                }
            }] [expr {$complete ? "true" : "false"}]
            foreach m $page { lappend seen [dict get $m id] }
            }
            if {[dict get $::gotPage complete] || $asked > 50} break
            set after [dict get $::gotPage last]
        }
        uplevel #0 [dict get $tenv -cleanup]
        lappend out $queries [llength [lsort -unique $seen]] [llength $seen]
    }
    set out
} -result {6 100 105 6 100 257}

cleanupTests
