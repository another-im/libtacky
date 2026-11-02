# A benchmark, not a suite: the CPU `chatlist get` spends on a list of
# BENCH_CHATS (60) chats, the call a host makes to draw its chat list at
# start. Named bench_*, so `run.tcl` never picks it up by itself:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_chatlist_get.tcl'
#
# The account's store is a file on disk under a raw key, as a real one is,
# holding BENCH_HISTORY (20000) rows over the chats: two thirds of them
# roster contacts, a sixth bookmarked rooms, the rest strangers, each with
# some unread rows. The first `get` is timed apart (cold), then BENCH_REPS
# (20) more (warm). BENCH_PROF=1 prints the CPU by method (exclusive of
# the wrapped methods it called) and the store's statements by text over
# the warm calls. Figures go to stderr as `bench: ...` lines; nothing is
# asserted about time (ROBOTS.md).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::bench::cl {
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    proc say {args} { puts stderr "bench: [join $args]" }
    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }
    variable rec 0
    variable stack {}
    proc wrapProf {} {
        set cmds {}
        foreach ns [namespace children ::] {
            if {[string match ::tacky_* $ns]} {
                lappend cmds {*}[info commands ${ns}::Snit_method*]
            }
        }
        foreach c $cmds {
            if {[string match *__prof $c]} continue
            set label [string trimleft [namespace qualifiers $c] :]::[string range [namespace tail $c] 11 end]
            rename $c ${c}__prof
            proc $c args [string map [list @O@ [list ${c}__prof] @L@ [list $label]] {
                if {!$::bench::cl::rec} { tailcall @O@ {*}$args }
                set t0 [clock microseconds]
                lappend ::bench::cl::stack 0
                set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
                set el [expr {[clock microseconds] - $t0}]
                set inner [lindex $::bench::cl::stack end]
                set ::bench::cl::stack [lrange $::bench::cl::stack 0 end-1]
                if {[llength $::bench::cl::stack]} {
                    lset ::bench::cl::stack end [expr {[lindex $::bench::cl::stack end] + $el}]
                }
                incr ::bench::cl::self(@L@) [expr {$el - $inner}]
                incr ::bench::cl::incl(@L@) $el
                incr ::bench::cl::calls(@L@)
                dict incr o -level
                return -options $o $r
            }]
        }
        set db [[$::_client store] db]
        set cmd [namespace which -command $db]
        rename $cmd ${cmd}__prof
        proc $cmd {sub args} [string map [list @O@ [list ${cmd}__prof]] {
            if {!$::bench::cl::rec || $sub ni {eval onecolumn exists}} { tailcall @O@ $sub {*}$args }
            set t0 [clock microseconds]
            set c [catch {uplevel 1 [list @O@ $sub {*}$args]} r o]
            set el [expr {[clock microseconds] - $t0}]
            set k [string range [regsub -all {\s+} [string trim [lindex $args 0]] " "] 0 110]
            incr ::bench::cl::sql($k) $el
            incr ::bench::cl::sqln($k)
            if {[llength $::bench::cl::stack]} {
                lset ::bench::cl::stack end [expr {[lindex $::bench::cl::stack end] + $el}]
            }
            dict incr o -level
            return -options $o $r
        }]
    }
    proc profReport {} {
        set tot 0
        foreach k [array names ::bench::cl::self] { incr tot $::bench::cl::self($k) }
        set sqlt 0
        foreach k [array names ::bench::cl::sql] { incr sqlt $::bench::cl::sql($k) }
        say [format "-- exclusive, wrapped methods %.0f ms, sql %.0f ms" [expr {$tot / 1e3}] [expr {$sqlt / 1e3}]]
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::cl::self($b) - $::bench::cl::self($a)}}}} [array names ::bench::cl::self]] {
            if {[incr i] > [env BENCH_TOP 40]} break
            say [format "  %8.1f ms excl %8.1f ms incl %7d  %s" [expr {$::bench::cl::self($k) / 1e3}] [expr {$::bench::cl::incl($k) / 1e3}] $::bench::cl::calls($k) $k]
        }
        say "-- sql by text"
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::cl::sql($b) - $::bench::cl::sql($a)}}}} [array names ::bench::cl::sql]] {
            if {[incr i] > 25} break
            say [format "  %8.1f ms %6d  %s" [expr {$::bench::cl::sql($k) / 1e3}] $::bench::cl::sqln($k) $k]
        }
    }
}

set ::bench::cl::path /tmp/bench-chatlist-[pid].aps
foreach f [glob -nocomplain $::bench::cl::path*] { file delete $f }

test bench-chatlist-get {chatlist get over a start-up's chat list, timed} \
    -setup {} -body {
        namespace eval ::bench::cl {}
    } -result {}

test bench-chatlist-get-run {chatlist get over a start-up's chat list, timed} \
    {*}[tacky_env -mock conn -backend-client [list \
        -host test.example.com -username user -password pass -resource res \
        -store-path $::bench::cl::path -rawkey [::tacky::crypto::random 32]] \
        -extra-setup {set ::_client c} \
        -extra-cleanup {foreach f [glob -nocomplain $::bench::cl::path*] { catch {file delete $f} }}] \
    -body {
        namespace eval ::bench::cl {
            set NC [env BENCH_CHATS 60]
            set H [env BENCH_HISTORY 20000]
            set REPS [env BENCH_REPS 20]
            set chats {}
            set nRoster [expr {$NC * 2 / 3}]
            set nRooms [expr {$NC / 6}]
            for {set i 0} {$i < $NC} {incr i} {
                if {$i < $nRoster} {
                    set jid contact$i@test.example.com
                    c roster StoreItem [j item -jid $jid -name "Contact $i" -subscription both]
                } elseif {$i < $nRoster + $nRooms} {
                    set bare room$i@muc.test.example.com
                    c bookmarks Put [dict create jid $bare name "Room $i" autojoin 1 \
                        nick me password "" extensions_xml ""]
                    set jid $bare?join
                } else {
                    set jid stranger$i@test.example.com
                }
                lappend chats $jid
            }
            set base [expr {[clock microseconds] - 30 * 86400 * 1000000}]
            set h0 [clock milliseconds]
            set batch {}
            for {set i 0} {$i < $H} {incr i} {
                set chat [lindex $chats [expr {($i / 25) % $NC}]]
                set from [expr {[string match *?join $chat] ? "[string range $chat 0 end-5]/nick[expr {$i % 7}]" : "$chat/phone"}]
                lappend batch [dict create timestamp [expr {$base + $i * 1000000}] \
                    chat_jid $chat from_jid $from body "history $i [string repeat x 40]" \
                    server_id hist$i own_id "" origin_id hist-o$i \
                    raw_xml "<message id='hist-o$i'>[string repeat r 700]</message>"]
                if {[llength $batch] >= 25} {
                    c message messagestore store $batch
                    set batch {}
                }
            }
            if {[llength $batch]} { c message messagestore store $batch }
            # Read up to all but the last few rows of each chat.
            foreach chat $chats {
                set ts [c message messagestore lastMessage $chat]
                if {$ts ne ""} {
                    c message messagestore markOwnRead $chat [expr {[dict get $ts timestamp] - 5 * 1000000}]
                }
            }
            say "store: $NC chats, $H rows in [expr {[clock milliseconds] - $h0}] ms"
            if {[env BENCH_PROF 0]} { wrapProf }
            set c0 [cpu]; set t0 [clock microseconds]
            set list [c chatlist get]
            set c1 [cpu]; set t1 [clock microseconds]
            say [format "cold: %d entries, wall %.1f ms (%.0f us a chat), cpu %d ms" \
                [llength $list] [expr {($t1 - $t0) / 1e3}] [expr {($t1 - $t0) / double([llength $list])}] [expr {$c1 - $c0}]]
            set rec [env BENCH_PROF 0]
            set c0 [cpu]; set t0 [clock microseconds]
            for {set r 0} {$r < $REPS} {incr r} { set list [c chatlist get] }
            set c1 [cpu]; set t1 [clock microseconds]
            set rec 0
            set per [expr {($t1 - $t0) / double($REPS)}]
            say [format "warm: %d calls, wall %.2f ms a call (%.0f us a chat), cpu %.2f ms a call" \
                $REPS [expr {$per / 1e3}] [expr {$per / [llength $list]}] [expr {($c1 - $c0) / double($REPS)}]]
            if {[env BENCH_DUMP 0]} { say "entry: [lindex $list 0]" }
            if {[env BENCH_PROF 0]} { profReport }
        }
        expr 1
    } -result 1

cleanupTests
