# Procedure-level coverage of lib/ for one suite's interpreter.
#
# tests/run.tcl sources this file in each suite's child before the suite
# when TACO_COVER names a directory (deps.mk `coverage-tcl` does that).
# Every procedure created while a file under lib/ is being sourced -- a
# plain proc, and every snit method, typemethod and constructor, which snit
# compiles into procs -- gets an enter trace that records its first call and
# then removes itself, so the suite runs at nearly its usual speed. At the
# end the child writes TACO_COVER/<suite>.tsv, one line per procedure:
#
#   <file relative to lib/> TAB <fully qualified name> TAB <1 if called, else 0>
#
# tools/stats.py coverage takes the union over every suite: a procedure counts
# as covered when any suite called it. This is the measure the 2026-09-19
# review's "82 % of Tacky's procedures" was (ROBOTS §10.113), now repeatable;
# a line-level measure needs an instrumenter that parses Tcl 9 and snit's
# bodies, which the build image has not got.

#
# A suite's backend does not always run in the suite's interpreter: the
# threaded front end builds taco in a thread of its own and the JSON daemon
# runs it in a child tclsh (examples/tackyd-json), and neither loads this
# file by itself.
# So the record follows them. A thread the suite creates with a bare
# `thread::create` -- the only form lib/libtacky uses -- sources this file
# first; the daemon script sources it when TACO_COVER_SCRIPT is in its
# environment, which the child inherits. Neither has a moment it is sure to
# reach before it goes (a thread is released, a child is killed at a pipe's
# end), so there every first call is appended to the record as it happens
# rather than dumped at the end: <suite>-<pid>-<thread>.tsv, lines of the
# same shape, whose union with the suite's own is what the summary counts.

namespace eval ::taco_cov {
    variable root [file normalize [file join [file dirname [info script]] .. lib]]
    variable self [file normalize [info script]]
    variable out $::env(TACO_COVER)
    variable defined [dict create]
    variable hit [dict create]
    variable dumped 0
    # "" in the suite's own interpreter; an open channel in a thread or a
    # daemon child, where each first call is written at once.
    variable stream ""
}

proc ::taco_cov::OpenStream {} {
    variable out
    variable stream
    file mkdir $out
    set suite [expr {[info exists ::env(TACO_SUITE)]
        ? [file rootname [file tail $::env(TACO_SUITE)]] : "child"}]
    set tid [expr {[info commands ::thread::id] ne "" ? [::thread::id] : "main"}]
    set name [string map {: _} "$suite-[pid]-$tid"]
    set stream [open [file join $out $name.tsv] a]
    chan configure $stream -buffering line
}

# A leave trace on `proc`: the new procedure's file is whatever is being
# sourced right now, and its full name is resolved in the caller's namespace.
proc ::taco_cov::OnProc {cmd code result op} {
    variable root
    variable defined
    if {$code != 0} return
    set script [info script]
    if {$script eq ""} return
    set file [file normalize $script]
    if {[string first $root/ $file] != 0} return
    set name [lindex $cmd 1]
    if {[string match ::* $name]} {
        set fq $name
    } else {
        set ns [uplevel 1 {namespace current}]
        set fq [expr {$ns eq "::" ? "::$name" : "${ns}::$name"}]
    }
    if {[info commands $fq] eq ""} return
    dict set defined $fq [string range $file [string length $root]+1 end]
    catch {trace add execution $fq enter [list ::taco_cov::OnEnter $fq]}
}

proc ::taco_cov::OnEnter {fq args} {
    variable hit
    variable defined
    variable stream
    if {[dict exists $hit $fq]} return
    dict set hit $fq 1
    if {$stream ne ""} {
        catch {puts $stream [join [list [dict get $defined $fq] $fq 1] \t]}
    }
    catch {trace remove execution $fq enter [list ::taco_cov::OnEnter $fq]}
}

proc ::taco_cov::dump {} {
    variable out
    variable defined
    variable hit
    variable dumped
    if {$dumped} return
    set dumped 1
    file mkdir $out
    set name [file rootname [file tail $::env(TACO_SUITE)]]
    set f [open [file join $out $name.tsv] w]
    dict for {fq file} $defined {
        puts $f [join [list $file $fq [dict exists $hit $fq]] \t]
    }
    close $f
}

trace add execution proc leave ::taco_cov::OnProc

# A thread made with a bare `thread::create` records too: it sources this
# file and then waits, which is what the bare form does by itself.
proc ::taco_cov::WrapThreads {} {
    variable self
    if {[info commands ::taco_cov::RealThreadCreate] ne ""} return
    if {[catch {package require Thread}]} return
    rename ::thread::create ::taco_cov::RealThreadCreate
    proc ::thread::create {args} [string map [list %SELF% [list $self]] {
        if {[llength $args] == 0} {
            return [::taco_cov::RealThreadCreate {
                set ::taco_cov_child 1
                source %SELF%
                thread::wait
            }]
        }
        tailcall ::taco_cov::RealThreadCreate {*}$args
    }]
}

if {[info exists ::taco_cov_child]
        || ([info exists ::env(TACO_COVER_CHILD_OF)] && $::env(TACO_COVER_CHILD_OF) ne [pid])} {
    # A thread or a daemon child: stream, and nothing to dump.
    ::taco_cov::OpenStream
    set ::taco_cov::dumped 1
    return
}
::taco_cov::WrapThreads
# A daemon the suite spawns inherits the environment: tell it it is a child.
set ::env(TACO_COVER_CHILD_OF) [pid]

# A suite that ends with `exit` of its own still leaves its record.
rename exit ::taco_cov::RealExit
proc exit {args} {
    catch {::taco_cov::dump}
    ::taco_cov::RealExit {*}$args
}
