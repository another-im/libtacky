package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

# ::tacky::prolog::trim against the cut it made before it took each prolog
# line apart once per trim (Lines): the same bodies, method by method.

# The cut as it was, line by line (prolog.tcl before 1.2.0-beta1's start
# work): every pair of the line tested against the method's body.
proc ::_ref_cut {line rest} {
    if {[catch {llength $line} n] || $n < 3
            || [lindex $line 0] ne "namespace" || [lindex $line 1] ne "upvar"} {
        return $line
    }
    set keep {}
    foreach {other mine} [lrange $line 3 end] {
        if {[string first $mine $rest] >= 0} { lappend keep $other $mine }
    }
    if {![llength $keep]} { return "" }
    set head [lindex [regexp -inline {^\s*namespace\s+upvar\s+(\S+)} $line] 1]
    return "namespace upvar $head [join [lmap w $keep {list $w}]]"
}

# What trim made of one method body before: the same steps with _ref_cut.
proc ::_ref_body {body} {
    set mark $::tacky::prolog::MARK
    set at [string first $mark $body]
    if {$at < 0} { return $body }
    set prolog [string range $body 0 [expr {$at - 1}]]
    set rest [string range $body [expr {$at + [string length $mark]}] end]
    if {[regexp $::tacky::prolog::DYNAMIC $rest]} { return $body }
    set lines {}
    foreach line [split $prolog \n] {
        if {[string trim $line] eq ""} continue
        set l [::_ref_cut [string trim $line] $rest]
        if {$l ne ""} { lappend lines $l }
    }
    return "\n\t[join $lines "\n\t"]\n$mark$rest"
}

proc ::_define_types {} {
    # Names inside other words, in a comment, in a string, a typevariable,
    # an option, a method that computes a name, defaults on the arguments.
    snit::type ::_prolog_a {
        option -id ""
        variable id 0
        variable jid ""
        variable idle 0
        variable count 0
        variable unused {}
        variable seen -array {}
        typevariable instances 0
        typevariable kinds {}
        method plain {} { return $jid }
        method inword {} { return "valid" }
        method comment {} {
            # count
            return 1
        }
        method typevar {x {y 2}} { incr instances; list $x $y }
        method array {k} { set seen($k) 1 }
        method computed {name} { set $name 1 }
        method upvars {} { upvar 1 x x; return $idle }
        method none {} { return 0 }
        method opt {} { return $options(-id) }
    }
    # A second type sharing some names, so one type's lines never answer
    # for the other's.
    snit::type ::_prolog_b {
        variable id 0
        variable count 0
        variable other ""
        typevariable kinds {}
        method both {} { list $id $other $kinds }
        method none {} { return 0 }
    }
}

test prolog-trim-cuts-as-the-reference-does {trim gives every method the body the line-by-line cut gave it, across two types sharing names} \
    -setup { ::_define_types } \
    -body {
        set types {::_prolog_a ::_prolog_b}
        set want {}
        set changed 0
        foreach type $types {
            foreach p [lsort [info procs ${type}::Snit_method*]] {
                set body [info body $p]
                dict set want $p [::_ref_body $body]
                if {[dict get $want $p] ne $body} { incr changed }
            }
        }
        set cut [::tacky::prolog::trim $types]
        set diff {}
        dict for {p body} $want {
            if {[info body $p] ne $body} { lappend diff $p }
        }
        # And the instances still work: the linked variables are the ones
        # the bodies read.
        set a [::_prolog_a %AUTO% -id 7]
        set b [::_prolog_b %AUTO%]
        set r [list [$a plain] [$a inword] [$a typevar q] [$a opt] [$b both] \
            [info exists ::tacky::prolog::Lines]]
        $a destroy; $b destroy
        list [expr {$cut == $changed}] $diff [dict size $want] $changed $r
    } -cleanup {
        catch {::_prolog_a destroy}
        catch {::_prolog_b destroy}
    } -result {1 {} 11 9 {{} valid {q 2} 7 {0 {} {}} 0}}

cleanupTests
