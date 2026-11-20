# Procedure-level coverage of tacky/ for one suite's interpreter.
#
# tests/run.tcl sources this file in each suite's child before the suite
# when TACKY_COVER names a directory (deps.mk `coverage-tcl` does that).
# Every procedure created while a file under tacky/ is being sourced -- a
# plain proc, or a type's proc -- gets an enter trace that records its first
# call and then removes itself, so the suite runs at nearly its usual speed;
# a tacky::type's methods, typemethods, constructor and destructor, which
# are TclOO's and no procs, are recorded by OnType below. At the
# end the child writes TACKY_COVER/<suite>.tsv, one line per procedure:
#
#   <file relative to tacky/> TAB <fully qualified name> TAB <1 if called, else 0>
#
# tools/stats.py coverage takes the union over every suite: a procedure counts
# as covered when any suite called it. This is the measure the 2026-09-19
# review's "82 % of Tacky's procedures" was (ROBOTS §10.113), now repeatable;
# a line-level measure needs an instrumenter that parses Tcl 9 and the types'
# bodies, which the build image has not got.

#
# A suite's backend does not always run in the suite's interpreter: the JSON
# daemon runs it in a child tclsh (examples/tackyd-json), which does not load
# this file by itself. So the record follows it: the daemon script sources it
# when TACKY_COVER_SCRIPT is in its environment, which the child inherits. A
# child has no moment it is sure to reach before it goes (it is killed at a
# pipe's end), so there every first call is appended to the record as it
# happens rather than dumped at the end: <suite>-<pid>-main.tsv, lines of the
# same shape, whose union with the suite's own is what the summary counts.

namespace eval ::tacky_cov {
    variable root [file normalize [file join [file dirname [info script]] .. tacky]]
    variable out $::env(TACKY_COVER)
    variable defined [dict create]
    variable hit [dict create]
    variable dumped 0
    # "" in the suite's own interpreter; an open channel in a daemon child,
    # where each first call is written at once.
    variable stream ""
}

proc ::tacky_cov::OpenStream {} {
    variable out
    variable stream
    file mkdir $out
    set suite [expr {[info exists ::env(TACKY_SUITE)]
        ? [file rootname [file tail $::env(TACKY_SUITE)]] : "child"}]
    set name [string map {: _} "$suite-[pid]-main"]
    set stream [open [file join $out $name.tsv] a]
    chan configure $stream -buffering line
}

# A leave trace on `proc`: the new procedure's file is whatever is being
# sourced right now, and its full name is resolved in the caller's namespace.
proc ::tacky_cov::OnProc {cmd code result op} {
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
    catch {trace add execution $fq enter [list ::tacky_cov::OnEnter $fq]}
}

proc ::tacky_cov::OnEnter {fq args} {
    variable hit
    variable defined
    variable stream
    if {[dict exists $hit $fq]} return
    dict set hit $fq 1
    if {$stream ne ""} {
        catch {puts $stream [join [list [dict get $defined $fq] $fq 1] \t]}
    }
    catch {trace remove execution $fq enter [list ::tacky_cov::OnEnter $fq]}
}

proc ::tacky_cov::dump {} {
    variable out
    variable defined
    variable hit
    variable dumped
    if {$dumped} return
    set dumped 1
    file mkdir $out
    set name [file rootname [file tail $::env(TACKY_SUITE)]]
    set f [open [file join $out $name.tsv] w]
    dict for {fq file} $defined {
        puts $f [join [list $file $fq [dict exists $hit $fq]] \t]
    }
    close $f
}

trace add execution proc leave ::tacky_cov::OnProc

# A tacky::type's methods are no procs (tacky/core/type.tcl tells of each
# type it builds): each method, typemethod, constructor and destructor of
# one built while a file under tacky/ is sourced is recorded as TYPE::NAME,
# its file the one being sourced. A method is replaced by a recorder that,
# on its first call, records it, puts the real method back under the name
# it was called by (a suite may have renamed it meanwhile) and calls it, so
# the rest of the run pays nothing; the constructor is recorded by the
# instance's start (<tacky-init>, every instance's first call), the
# destructor by a line before its body.
proc ::tacky_cov::OnType {cls methods hasDtor typemethods} {
    variable root
    variable defined
    set script [info script]
    if {$script eq ""} return
    set file [file normalize $script]
    if {[string first $root/ $file] != 0} return
    set rel [string range $file [string length $root]+1 end]
    set public [info class methods $cls]
    # A method defined twice is one method (the later body).
    set methods [dict keys [dict create {*}[concat {*}[lmap m $methods { list $m 1 }]]]]
    foreach {m fq} [list <tacky-init> ${cls}::constructor {*}[concat {*}[lmap m $methods { list $m ${cls}::$m }]]] {
        dict set defined $fq $rel
        Recorder [list oo::define $cls] $m $fq [expr {$m in $public}]
    }
    foreach m $typemethods {
        dict set defined ${cls}::$m $rel
        Recorder [list oo::objdefine $cls] $m ${cls}::$m 1
    }
    if {$hasDtor} {
        dict set defined ${cls}::destructor $rel
        oo::define $cls destructor "[list ::tacky_cov::OnEnter ${cls}::destructor];[info class destructor $cls]"
    }
}

# Method M (defined by the prefix DEFINE: oo::define CLS or oo::objdefine
# OBJ) replaced by its first-call recorder.
proc ::tacky_cov::Recorder {define m fq public} {
    set real "$m <cov>"
    {*}$define renamemethod $m $real
    {*}$define method $m args [string map [list %FQ% [list $fq] %DEFINE% [list $define] \
            %REAL% [list $real] %EXPORT% [expr {$public ? "export" : "unexport"}]] {
        ::tacky_cov::OnEnter %FQ%
        set __cov [self method]
        {*}%DEFINE% deletemethod $__cov
        {*}%DEFINE% renamemethod %REAL% $__cov
        {*}%DEFINE% %EXPORT% $__cov
        tailcall my $__cov {*}$args
    }]
    {*}$define [expr {$public ? "export" : "unexport"}] $m
}
namespace eval ::tacky::type {
    variable OnBuild
    lappend OnBuild ::tacky_cov::OnType
}

if {[info exists ::env(TACKY_COVER_CHILD_OF)] && $::env(TACKY_COVER_CHILD_OF) ne [pid]} {
    # A daemon child: stream, and nothing to dump.
    ::tacky_cov::OpenStream
    set ::tacky_cov::dumped 1
    return
}
# A daemon the suite spawns inherits the environment: tell it it is a child.
set ::env(TACKY_COVER_CHILD_OF) [pid]

# A suite that ends with `exit` of its own still leaves its record.
rename exit ::tacky_cov::RealExit
proc exit {args} {
    catch {::tacky_cov::dump}
    ::tacky_cov::RealExit {*}$args
}
