# Shared by the bench_perf_*.tcl files: one timed case per algorithmic
# finding, each at three sizes (small: a real small account; big: a real
# big one; insane: beyond what an account holds), so the same file run on
# two trees shows what a fix bought. Benchmarks, not suites: named bench_*,
# so `run.tcl` never picks them up, and nothing is asserted about time
# (ROBOTS.md). tests/client/perfbench.sh runs every case of every file,
# each measurement in an interpreter of its own under a time limit.
#
#   perf::case ID TITLE {small N big N insane N} SETUP BODY ?CLEANUP?
#
# SETUP, BODY and CLEANUP run at the caller's level with `n` set to the
# size; only BODY is timed (wall clock, one run, after SETUP). A BODY that
# is too short to time once sets `perf::reps` in SETUP: it then runs that
# many times and the figure is the time of one.
#
# Environment: PERF_LIST=1 prints `ID<TAB>TITLE` per case and runs nothing;
# PERF_ONLY (a glob on ID) and PERF_SIZE (small|big|insane) choose what
# runs. Each measurement prints one line on stdout:
#
#   perf<TAB>ID<TAB>SIZE<TAB>N<TAB>MEDIAN_MS<TAB>TITLE<TAB>MIN_MS<TAB>MAX_MS<TAB>RUNS
namespace eval ::perf {
    variable reps 1
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }

    proc case {id title sizes setup body {cleanup ""}} {
        variable reps
        if {[env PERF_LIST 0]} {
            puts "$id\t$title"
            return
        }
        if {![string match [env PERF_ONLY *] $id]} return
        foreach {label size} $sizes {
            if {[env PERF_SIZE $label] ne $label} continue
            # Several runs (SETUP, BODY, CLEANUP each time) and their
            # median, so a small size's few milliseconds are steady enough
            # to show a slowdown: PERF_RUNS, default 5 small, 3 big, 1 insane.
            set runs [env PERF_RUNS [dict get {small 5 big 3 insane 1} $label]]
            set times {}
            for {set r 0} {$r < $runs} {incr r} {
                set reps 1
                uplevel 1 [list set n $size]
                uplevel 1 $setup
                set t0 [clock microseconds]
                for {set i 0} {$i < $reps} {incr i} { uplevel 1 $body }
                lappend times [expr {([clock microseconds] - $t0) / 1000.0 / $reps}]
                uplevel 1 $cleanup
            }
            set times [lsort -real $times]
            set ms [lindex $times [expr {[llength $times] / 2}]]
            puts [format "perf\t%s\t%s\t%s\t%.3f\t%s\t%.3f\t%.3f\t%d" $id $label $size $ms $title \
                [lindex $times 0] [lindex $times end] $runs]
            flush stdout
        }
    }
}
