# prolog.tcl - snit method prologs cut to the instance variables a method
# names.
#
# Snit (tcllib 2.0, snit2.tcl) opens every method's body with one
# `namespace upvar $selfns v v ...` naming every instance variable of its
# type, and every typevariable the same way: a method of tacky_omemo (some
# 120 variables) links them all on each call, about 4 us before its first
# line, and tacky_client's components count too. A catch-up calls a few
# hundred methods for each archived message, and this prolog was the largest
# single share of the libtacky thread's time on the 2026-10-30 dump's mix
# (the user: "laptop was offline 1 day. when i opened it up the sync takes
# long time and took many CPU").
#
# trim rewrites each Snit_method* proc of the types it is given to link
# only the variables whose name appears anywhere in the method's own body,
# a textual test that errs towards linking (a name inside a word, a
# comment or a string still links it). A method that could reach an
# instance variable by a name it computes is left whole: one with upvar,
# uplevel, eval, subst, trace, vwait or `namespace upvar|which` in it, or
# with set, unset, incr, append, lappend, lset, info exists, array or a
# dict that writes, followed by a $ or [ where a variable's name goes.
# Arguments, defaults and the rest of the body are unchanged, and the
# prolog's end marker stays (snit's own introspection reads it).
#
# client.tcl calls trim once its modules are sourced and tacky_type is
# defined, for every snit type there is then.

namespace eval ::tacky::prolog {
    variable MARK "# END snit method prolog\n"
    variable DYNAMIC [join {
        {\m(upvar|uplevel|eval|subst|trace|vwait|tkwait)\M}
        {\mnamespace\s+(upvar|which)\M}
        {\m(set|unset|incr|append|lappend|lset)\s+[$\[]}
        {\minfo\s+exists\s+[$\[]}
        {\marray\s+\w+\s+[$\[]}
        {\mdict\s+(set|unset|append|lappend|incr|with|update)\s+[$\[]}
    } |]
}

# The snit types there are: every namespace holding a Snit_info array.
proc ::tacky::prolog::types {{parent ::}} {
    set out {}
    foreach ns [namespace children $parent] {
        if {[array exists ${ns}::Snit_info]} { lappend out $ns }
        lappend out {*}[types $ns]
    }
    return $out
}

# One `namespace upvar NS a a b b ...` line cut to the pairs $rest names;
# "" when it keeps none. A line of another shape is kept as it is. Every
# method of a type opens with the same lines, so each line is taken apart
# once per trim (Lines) rather than once per method.
proc ::tacky::prolog::Cut {line rest} {
    variable Lines
    if {![info exists Lines($line)]} { set Lines($line) [Parse $line] }
    set parsed $Lines($line)
    if {![llength $parsed]} { return $line }
    lassign $parsed head pairs
    set keep {}
    foreach {other mine} $pairs {
        if {[string first $mine $rest] >= 0} { lappend keep $other $mine }
    }
    if {![llength $keep]} { return "" }
    return "namespace upvar $head [join [lmap w $keep {list $w}]]"
}

# A prolog line's namespace word as it was written (`$selfns` stays a
# reference) and its {other mine ..} pairs; {} for a line of another shape.
proc ::tacky::prolog::Parse {line} {
    if {[catch {llength $line} n] || $n < 3
            || [lindex $line 0] ne "namespace" || [lindex $line 1] ne "upvar"} {
        return {}
    }
    set head [lindex [regexp -inline {^\s*namespace\s+upvar\s+(\S+)} $line] 1]
    return [list $head [lrange $line 3 end]]
}

proc ::tacky::prolog::trim {{types ""}} {
    variable MARK
    variable DYNAMIC
    if {$types eq ""} { set types [types] }
    set cut 0
    foreach type $types {
        foreach p [info procs ${type}::Snit_method*] {
            set body [info body $p]
            set at [string first $MARK $body]
            if {$at < 0} continue
            set prolog [string range $body 0 [expr {$at - 1}]]
            set rest [string range $body [expr {$at + [string length $MARK]}] end]
            if {[regexp $DYNAMIC $rest]} continue
            set lines {}
            foreach line [split $prolog \n] {
                if {[string trim $line] eq ""} continue
                set l [Cut [string trim $line] $rest]
                if {$l ne ""} { lappend lines $l }
            }
            set new "\n\t[join $lines "\n\t"]\n$MARK$rest"
            if {$new eq $body} continue
            set spec {}
            foreach a [info args $p] {
                if {[info default $p $a d]} {
                    lappend spec [list $a $d]
                } else {
                    lappend spec $a
                }
            }
            proc $p $spec $new
            incr cut
        }
    }
    variable Lines
    array unset Lines
    return $cut
}
