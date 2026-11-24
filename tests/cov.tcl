# Procedure-level coverage of tacky/ for one suite's interpreter.
#
# tests/run.tcl sources this file in each suite's child before the suite
# when TACKY_COVER names a directory (deps.mk `coverage-tcl` does that).
# Every procedure created while a file under tacky/ is being sourced -- a
# plain proc, or a type's proc -- gets an enter trace that records its first
# call and then removes itself, so the suite runs at nearly its usual speed;
# a tacky::type's methods, typemethods, constructor and destructor, which
# are TclOO's and no procs, are recorded by OnType below, and a plain TclOO
# class's (`oo::class create`, `oo::define`, ...) by OnClass. At the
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
    # 1 while this file defines methods itself (OnClass hears its own).
    variable busy 0
}

# The file being sourced, relative to tacky/, or "" when it is none of
# tacky/'s.
proc ::tacky_cov::Rel {} {
    variable root
    set script [info script]
    if {$script eq ""} { return "" }
    set file [file normalize $script]
    if {[string first $root/ $file] != 0} { return "" }
    return [string range $file [string length $root]+1 end]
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
    variable defined
    variable busy
    set rel [Rel]
    if {$rel eq ""} return
    set busy 1
    set public [info class methods $cls]
    # A method defined twice is one method (the later body).
    set methods [dict keys [dict create {*}[concat {*}[lmap m $methods { list $m 1 }]]]]
    foreach {m fq} [list <tacky-init> ${cls}::constructor {*}[concat {*}[lmap m $methods { list $m ${cls}::$m }]]] {
        dict set defined $fq $rel
        Recorder [list oo::define $cls] $m $fq [expr {$m in $public ? "export" : "unexport"}]
    }
    foreach m $typemethods {
        dict set defined ${cls}::$m $rel
        Recorder [list oo::objdefine $cls] $m ${cls}::$m export
    }
    if {$hasDtor} {
        dict set defined ${cls}::destructor $rel
        oo::define $cls destructor "[list ::tacky_cov::OnEnter ${cls}::destructor];[info class destructor $cls]"
    }
    set busy 0
}

# A plain TclOO class (or object) made or changed while a file under tacky/
# is sourced: every method it has that is neither recorded nor called yet,
# its constructor and its destructor, as OnType does a type's, the methods
# defined on the class object itself (`self method`) among them. A method
# defined again after its recorder went on loses the recorder, and gets a new
# one here. A tacky::type is OnType's.
proc ::tacky_cov::OnClass {cmd code result op} {
    variable busy
    variable defined
    variable hit
    if {$code != 0 || $busy} return
    set rel [Rel]
    if {$rel eq ""} return
    if {[lindex $cmd 1] eq "create"} {
        set obj $result
    } else {
        set obj [uplevel 1 [list namespace which [lindex $cmd 1]]]
    }
    if {$obj eq "" || ![info object isa object $obj]} return
    if {![catch {info object isa typeof $obj ::tacky::type::Class} isType] && $isType} return
    set busy 1
    try {
        set lists [list [list oo::objdefine $obj] [info object methods $obj -private] \
            [list oo::objdefine $obj] [info object methods $obj -scope private]]
        if {[info object isa class $obj]} {
            lappend lists [list oo::define $obj] [info class methods $obj -private] \
                [list oo::define $obj] [info class methods $obj -scope private]
            foreach {kind body} [list constructor [lindex [info class constructor $obj] 1] \
                    destructor [info class destructor $obj]] {
                set fq ${obj}::$kind
                if {$body eq "" || [string match {::tacky_cov::OnEnter *} $body]
                        || [dict exists $hit $fq]} continue
                dict set defined $fq $rel
                if {$kind eq "constructor"} {
                    oo::define $obj constructor [lindex [info class constructor $obj] 0] \
                        "[list ::tacky_cov::OnEnter $fq];$body"
                } else {
                    oo::define $obj destructor "[list ::tacky_cov::OnEnter $fq];$body"
                }
            }
        }
        foreach {define names} $lists {
            set isClass [expr {[lindex $define 0] eq "oo::define"}]
            set exported [expr {$isClass ? [info class methods $obj] : [info object methods $obj]}]
            set private [expr {$isClass ? [info class methods $obj -scope private]
                                        : [info object methods $obj -scope private]}]
            set all [concat $private [expr {$isClass ? [info class methods $obj -private]
                                                    : [info object methods $obj -private]}]]
            foreach m $names {
                set fq ${obj}::$m
                if {[string match {<*} $m] || [string match {* <cov>} $m]
                        || [dict exists $hit $fq]} continue
                if {$isClass} {
                    if {[info class methodtype $obj $m] ne "method"} continue
                    set body [lindex [info class definition $obj $m] 1]
                } else {
                    if {[info object methodtype $obj $m] ne "method"} continue
                    set body [lindex [info object definition $obj $m] 1]
                }
                if {[string match {*::tacky_cov::OnEnter *} $body]} continue
                if {"$m <cov>" in $all} {
                    {*}$define deletemethod "$m <cov>"
                }
                dict set defined $fq $rel
                Recorder $define $m $fq [expr {$m in $private ? "private"
                    : $m in $exported ? "export" : "unexport"}]
            }
        }
    } finally {
        set busy 0
    }
}
foreach ::tacky_cov::c {::oo::class ::oo::singleton ::oo::abstract ::oo::configurable
        ::oo::define ::oo::objdefine} {
    trace add execution $::tacky_cov::c leave ::tacky_cov::OnClass
}
unset ::tacky_cov::c

# Method M (defined by the prefix DEFINE: oo::define CLS or oo::objdefine
# OBJ) replaced by its first-call recorder; VIS (export, unexport or
# private) is what M was and is again.
proc ::tacky_cov::Recorder {define m fq vis} {
    set real "$m <cov>"
    {*}$define renamemethod $m $real
    if {$vis ne "private"} { {*}$define unexport $real }
    set body [string map [list %FQ% [list $fq] %DEFINE% [list $define] \
            %REAL% [list $real] %VIS% $vis] {
        ::tacky_cov::OnEnter %FQ%
        set __cov [self method]
        set ::tacky_cov::busy 1
        try {
            {*}%DEFINE% deletemethod $__cov
            {*}%DEFINE% renamemethod %REAL% $__cov
            if {"%VIS%" ne "private"} { {*}%DEFINE% %VIS% $__cov }
        } finally {
            set ::tacky_cov::busy 0
        }
        tailcall my $__cov {*}$args
    }]
    if {$vis eq "private"} {
        {*}$define private method $m args $body
    } else {
        {*}$define method $m args $body
        {*}$define $vis $m
    }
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
