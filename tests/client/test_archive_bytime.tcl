# An archive that does not vouch for its ids (mam:2 without sid:0): a page
# that does not go on from its cursor's place is asked by the stamp (mam.tcl
# Astray). The archive here is as
# Openfire's: numbers for ids, stamps of a millisecond, a page `id past the
# cursor, in the order of the stamps, the first N`.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::mock

set acc user@test.example.com
set bt_common [tacky_env -mock conn -account $acc]
set bt_room room@muc.example.com

namespace eval bt {
    variable Rows {}    ;# {id us} in the order of the ids
    variable Strays {}  ;# {cursor id}: taken for the place of that id
    variable Cap 5000   ;# the most a page brings
    variable Asked {}   ;# the queries that named a cursor or a start
    variable Room ""
    variable Read 0     ;# of the client's stanzas, how many were looked at
    variable Knobs {}
    variable Counts whole ;# <count/>: the whole's, the page's `own` size, those `left` after it, `none`
    variable Whole 0      ;# 1: it stamps whole seconds
    variable Done ""      ;# what every page says of `complete`, "" the truth

    # An archive of $n lines from an hour ago, $step apart; line $from is
    # what the store holds already, the walk's place, with $past after it.
    proc setup {n step {room ""}} {
        variable Rows {}; variable Strays {}; variable Cap 5000; variable Asked {}
        variable Room $room; variable Knobs {}
        variable Counts whole; variable Done ""; variable Whole 0
        variable Read [llength [$::_client conn get_written]]
        foreach k {ForwardPageMax PeekPageMax} {
            lappend Knobs $k [set ::tacky_message::$k]
            set ::tacky_message::$k 10
        }
        # Never on a whole second: stamps with no fraction are another archive's.
        set us [expr {[clock microseconds] / 1000000 * 1000000 + 123000 - 3600000000}]
        for {set i 1} {$i <= $n} {incr i} { lappend Rows [list $i [expr {$us + $i * $step}]] }
    }
    proc cleanup {} { variable Knobs; foreach {k v} $Knobs { set ::tacky_message::$k $v } }

    proc body {id} { return line-$id }
    proc chat {} { variable Room; expr {$Room ne "" ? "$Room?join" : "bob@example.com"} }

    proc features {list} {
        variable Room
        if {$Room ne ""} {
            $::_client message OnMucRoomInfo -jid $Room -info [list fetched 1 archived 1 features $list]
            return
        }
        $::_client message OnOwnFeatures [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info { foreach f $list { j feature -var $f } }
        }]
    }

    # The store holds the archive's first $n lines; the walk's place is line
    # $at, with the lines after it known or not.
    proc holds {n at {past 1}} {
        variable Rows; variable Room
        set rows {}
        foreach r [lrange $Rows 0 $n-1] {
            lassign $r id us
            lappend rows [list timestamp $us chat_jid [chat] from_jid [expr {$Room ne "" ? "$Room/bob" : "bob@example.com/pc"}] \
                to_jid $::acc server_id $id body [body $id] kind message server_status received]
        }
        $::_client message messagestore store $rows
        set us [lindex $Rows $at-1 1]
        set key [expr {$Room ne "" ? "/[chat]" : ""}]
        set ops [list [::tacky::core::storage::op_module_put_text [$::_client account_id] message walk_frontier$key \
            [expr {$Room ne "" ? [list after $at $us] : [list "" $at $us $us]}]]]
        if {$past} {
            lappend ops [::tacky::core::storage::op_module_put_text [$::_client account_id] message walk_past$key \
                [lmap r [lrange $Rows $at $n-1] { lindex $r 0 }]]
        }
        lappend ops [::tacky::core::storage::op_module_put_text [$::_client account_id] message server_offset 0]
        [$::_client store] commit $ops
    }

    proc page {q} {
        variable Rows; variable Strays; variable Cap
        dict with q {}
        set rows {}
        foreach dir {after before} {
            if {[dict exists $Strays [set $dir]]} { set $dir [dict get $Strays [set $dir]] }
        }
        foreach r $Rows {
            lassign $r id us
            if {$after ne "" && $id <= $after || $before ne "" && $id >= $before} continue
            if {$start ne "" && $us < [ParseTimestamp $start] || $end ne "" && $us > [ParseTimestamp $end]} continue
            lappend rows $r
        }
        set all [lsort -integer -index 1 $rows]
        set n [expr {min($max, $Cap)}]
        set page [expr {$back ? [lrange $all end-[expr {$n - 1}] end] : [lrange $all 0 $n-1]}]
        list $page [expr {[llength $page] == [llength $all]}] [llength $all]
    }

    # Every query out is answered, and what comes of the answers, 300 at most.
    proc serve {} {
        variable Asked; variable Room; variable Read
        set rsm http://jabber.org/protocol/rsm
        for {set k 0} {$k < 300} {incr k} {
            update
            set iq ""
            # (a page asked again keeps its query's id)
            set written [$::_client conn get_written]
            while {$iq eq "" && $Read < [llength $written]} {
                set s [lindex $written $Read]
                incr Read
                if {[xsearch $s query -ns urn:xmpp:mam:2] ne ""} { set iq $s }
            }
            if {$iq eq ""} return
            set to [xsearch $iq -get @to]
            if {$to ne $Room} { tacky_mam_answer $iq {}; continue }
            set x [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
            set q [dict create \
                start [xsearch $x x field @var start value -get body] end [xsearch $x x field @var end value -get body] \
                after [xsearch $x set -ns $rsm after -get body] before [xsearch $x set -ns $rsm before -get body] \
                back [tacky_mam_rsm $iq before] max [xsearch $x set -ns $rsm max -get body]]
            lappend Asked $q
            # (a place that is "gone" is one the archive refuses)
            if {[dict getdef $::bt::Strays [dict get $q after] ""] eq "gone"} {
                $::_client iq feed [j iq -type error -id [dict get $iq attrs id] {*}[if {$Room ne ""} { list -from $Room }] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
                continue
            }
            lassign [page $q] rows complete count
            switch -- $::bt::Counts { own { set count [llength $rows] } left { incr count -[llength $rows] } none { set count "" } }
            if {$::bt::Done ne "" && ![dict get $q back]} { set complete $::bt::Done }
            answer $iq $rows $complete $count
        }
        lappend Asked runaway
    }

    proc answer {iq rows complete count} {
        variable Room
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        foreach r $rows {
            lassign $r id us
            $::_client mam onResultMessage [j message -from [expr {$Room ne "" ? $Room : $::acc}] {
                j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [string range [FormatTimestampISO $us] 0 [expr {$::bt::Whole ? 18 : 22}]]Z
                        if {$Room ne ""} {
                            j message -type groupchat -from $Room/bob { j body -body [body $id] }
                        } else {
                            j message -type chat -from bob@example.com/pc -to $::acc { j body -body [body $id] }
                        }
                    }
                }
            }]
        }
        $::_client iq feed [j iq -type result -id [dict get $iq attrs id] {*}[if {$Room ne ""} { list -from $Room }] {
            j fin -ns urn:xmpp:mam:2 -complete [expr {$complete ? "true" : "false"}] {
                j set -ns http://jabber.org/protocol/rsm {
                    if {[llength $rows]} { j first -body [lindex $rows 0 0]; j last -body [lindex $rows end 0] }
                    if {$count ne ""} { j count -body $count }
                }
            }
        }]
    }

    proc connect {} {
        variable Room
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        if {$Room ne ""} {
            serve
            $::_client muc join -jid $Room -nick me
            features {urn:xmpp:mam:2}
            $::_client conn feed [j presence -from $Room/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role participant -affiliation member
                    j status -code 110
                }
            }]
        }
        serve
    }
    proc reconnect {} {
        $::_client conn fire_interrupted "connection reset"
        connect
    }

    # {lines missing, lines twice, holes above the place, by the stamp or not}
    proc verdict {} {
        variable Rows; variable Asked
        set n [dict create]
        foreach r [$::_client message messagestore rows [chat]] {
            if {[dict get $r kind] eq "message"} { dict incr n [dict get $r body] }
        }
        set missing [lmap r $Rows { if {[dict exists $n [body [lindex $r 0]]]} continue; lindex $r 0 }]
        list [llength $missing] [llength [lsearch -all -not [dict values $n] 1]] \
            [llength [$::_client message messagestore hole list [chat]]] [expr {"runaway" in $Asked}]
    }
}

foreach {name room} [list "" "" room- $bt_room] {
    foreach {what strays n past text} {
        a-later-place   {5 40}        60 1 "from a later line's place, what lies between left out"
        a-later-page    {19 45 20 45 21 45 22 45 23 45} 60 1 "from a later line's place in the middle of the walk"
        an-earlier-place {30 12 31 12 32 12 33 12 34 12 35 12} 60 1 "from a place read already"
        every-cursor    {* 33}        60 1 "from one and the same place whatever it is asked"
        refused         {* gone}      60 1 "with a refusal, whatever place it is asked from"
        no-line-known   {5 40}        60 0 "from a later line's place, with no line known after the place kept (a store of before)"
        one-page        {5 14}        18 1 "from a later line's place, in an absence of less than a page"
    } {
        test archive-by-time-$name$what "[expr {$room ne "" ? "a room's" : "the account's"}] archive answers $text: the walk goes on by the stamp and brings every line once, with no hole left" \
            {*}$bt_common -body {
                bt::setup $n 1000000 $room
                set bt::Strays $strays
                if {[lindex $strays 0] eq "*"} { set bt::Strays [concat {*}[lmap r $bt::Rows { list [lindex $r 0] [lindex $strays 1] }]] }
                if {$room eq ""} { bt::features {urn:xmpp:mam:2} } 
                bt::holds 8 5 $past
                bt::connect
                set out [bt::verdict]
                bt::cleanup
                set out
            } -result {0 0 0 0}
    }

    test archive-by-time-${name}next-connect "[expr {$room ne "" ? "a room's" : "the account's"}] walk stopped short before, a hole left: the next connect's goes on by the stamp and closes it" \
        {*}$bt_common -body {
            bt::setup 60 1000000 $room
            if {$room eq ""} { bt::features {urn:xmpp:mam:2} }
            bt::holds 8 5 0
            $::_client message messagestore hole add [bt::chat] newer [lindex $bt::Rows 7 1]
            set bt::Strays {5 3 6 3 7 3 8 3 9 3 10 3 11 3 12 3}
            bt::connect
            set out [list [bt::verdict]]
            # And a day later, nothing new: as whole.
            set bt::Asked {}
            bt::reconnect
            lappend out [bt::verdict] [expr {[llength $bt::Asked] <= 3}]
            bt::cleanup
            set out
        } -result {{0 0 0 0} {0 0 0 0} 1}
}

test archive-by-time-more-than-a-page-to-a-millisecond {60 lines of one millisecond, a page of ten, asked by the stamp: the page is asked longer until it ends past them} \
    {*}$bt_common -body {
        bt::setup 100 1000000
        set at [lindex $bt::Rows 20 1]
        for {set i 20} {$i < 80} {incr i} { lset bt::Rows $i 1 $at }
        set bt::Strays {5 40}
        bt::features {urn:xmpp:mam:2}
        bt::holds 8 5
        bt::connect
        set out [list [bt::verdict] [expr {[llength $bt::Asked] < 30}]]
        bt::cleanup
        set out
    } -result {{0 0 0 0} 1}

test archive-by-time-lines-all-within-a-second {200 lines, fifty to the second: the walk by the stamp ends, whole, and asks no more pages than it needs} \
    {*}$bt_common -body {
        bt::setup 200 20000
        set bt::Strays {5 40}
        bt::features {urn:xmpp:mam:2}
        bt::holds 8 5
        bt::connect
        set out [list [bt::verdict] [expr {[llength $bt::Asked] < 60}]]
        bt::cleanup
        set out
    } -result {{0 0 0 0} 1}

test archive-by-time-a-stamp-that-does-not-move {60 lines of one millisecond and no page of more than ten to be had: the walk stops, does not turn back to the ids, and says what is missing with a hole} \
    {*}$bt_common -body {
        bt::setup 100 1000000
        set at [lindex $bt::Rows 20 1]
        for {set i 20} {$i < 80} {incr i} { lset bt::Rows $i 1 $at }
        set bt::Strays {5 40}
        set bt::Cap 10
        bt::features {urn:xmpp:mam:2}
        bt::holds 8 5
        bt::connect
        lassign [bt::verdict] missing twice holes runaway
        set out [list [expr {$missing > 0}] $twice [expr {$holes > 0}] $runaway \
            [expr {[llength $bt::Asked] < 30}] [$::_client message walkComplete]]
        bt::cleanup
        set out
    } -result {1 0 1 0 1 0}

test archive-by-time-a-refused-place-turns-no-later-page-to-the-stamp \
    {the place kept is gone from an archive of whole seconds, which has more lines to a second than to a page: the page there is asked by the stamp, those after it from the ids it gave, and every line comes} \
    {*}$bt_common -body {
        bt::setup 120 20000
        set bt::Whole 1
        set bt::Cap 10
        set bt::Strays {5 gone}
        bt::features {urn:xmpp:mam:2}
        bt::holds 8 5 0
        bt::connect
        set out [bt::verdict]
        bt::cleanup
        set out
    } -result {0 0 0 0}

test archive-by-time-a-page-of-copies {the lines by the stamp are held already, all of them: known as copies, and the walk ends} \
    {*}$bt_common -body {
        bt::setup 40 1000000
        set bt::Strays {5 38}
        bt::features {urn:xmpp:mam:2}
        bt::holds 40 5
        bt::connect
        set out [bt::verdict]
        bt::cleanup
        set out
    } -result {0 0 0 0}

test archive-by-time-read-back {a chat read back page by page, the archive answering from another place: every line is there once} \
    {*}$bt_common -body {
        bt::setup 80 1000000
        lappend bt::Knobs MaxCatchupPages $::tacky_message::MaxCatchupPages
        set ::tacky_message::MaxCatchupPages 1
        bt::features {urn:xmpp:mam:2}
        bt::connect
        set out [list [expr {[lindex [bt::verdict] 0] > 0}]]
        set bt::Strays [concat {*}[lmap n {24 30 31 32 33 34 35 36 50 60 61 62 63 64 65 66 67} { list $n 12 }]]
        set args {}
        for {set k 0} {$k < 30} {incr k} {
            set ::btPage {}
            tacky message history -acc $::acc -chat bob@example.com {*}$args -limit 10 -command {set ::btPage}
            bt::serve
            if {![llength $::btPage]} break
            set args [list -before [dict get [lindex $::btPage 0] timestamp]]
        }
        lappend out [bt::verdict]
        bt::cleanup
        set out
    } -result {1 {0 0 0 0}}

# The pages by the stamp from line 5, of 100 lines asked for and 50 at most
# given, or of ten: the last holds fewer than the others ($n lines in all) or
# as many.
foreach {name max cap n} {
    short-last-page        10   5000 57
    full-last-page         10   5000 61
    capped-short-last-page 100  50   131
    capped-full-last-page  100  50   151
    capped-one-page        100  50   55
    capped-tiny            100  50   12
} {
    foreach counts {whole own left none} {
        foreach {done said} {"" "" 1 -called-complete} {
            test archive-by-time-$name-count-$counts$said "$n lines, $max asked for a page, $cap given at most, <count/> $counts[expr {$done ne "" ? ", every page of the walk called complete" : ""}]: each line is there, the run is complete, and at most one page is asked past the last" \
                {*}$bt_common -body {
                    bt::setup $n 1000000
                    foreach {k v} [list ForwardPageMax $max PeekPageMax 2] { set ::tacky_message::$k $v }
                    set bt::Cap $cap
                    set bt::Counts $counts
                    set bt::Done $done
                    set bt::Strays {5 8}
                    bt::features {urn:xmpp:mam:2}
                    bt::holds 8 5
                    bt::connect
                    # the pages after the first that reached the last line
                    set past -1
                    foreach q $bt::Asked {
                        if {[dict get $q start] eq "" || [dict get $q back]} continue
                        if {$past >= 0 || [lindex [bt::page $q] 0 end 0] == $n} { incr past }
                    }
                    set out [list {*}[bt::verdict] [$::_client message walkComplete] [expr {$past in {0 1} ? "ends" : $past}]]
                    bt::cleanup
                    set out
                } -result {0 0 0 0 1 ends}
        }
    }
}

test archive-by-time-not-where-ids-are-vouched-for {an account that says sid:0 beside mam:2: the walk names the ids it is given, whatever comes, and asks nothing by the stamp} \
    {*}$bt_common -body {
        bt::setup 60 1000000
        set bt::Strays {5 40}
        bt::features {urn:xmpp:mam:2 urn:xmpp:sid:0}
        bt::holds 8 5
        bt::connect
        set out [lmap q $bt::Asked { list [dict get $q after] [expr {[dict get $q start] ne ""}] }]
        bt::cleanup
        set out
    } -result {{{} 1} {5 0} {49 0} {58 0}}

cleanupTests
