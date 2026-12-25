# A text that reads as a number stays as written: no expr of the tree picks
# one, no == compares two (tests/exprtext.tcl says why and how it is read).
# tests/exprtext-allowed.txt lists the places that are none, by file. A place
# this names: choose the text with `if` (`[if {$c} {string cat $text}]`),
# compare it with eq; or, when it can be nothing but a number, a flag, a word
# of a fixed set, a dict or a tree, add the line it prints to that list.
package require tcltest
namespace import ::tcltest::*

set root [file normalize [file join [file dirname [info script]] .. ..]]
source [file join $root tests exprtext.tcl]

test expr-text-the-checker-finds-what-it-should {a variable, a command and a string picked by ?:, nested, over lines and inside a command; == of two texts; not a literal, arithmetic, a constant, a list of words, a string no number is, a name that says it is a number, nor a comment} -body {
    set src {
        set a [expr {$c ? $body : ""}]
        expr {$x eq "" ? "none" : $y in {a b}
            ? [xsearch $m -get @id] : "$n"}
        if {$id == $other} { set b [expr {[string cat $z]}] }
        while {[expr {$a ? [Say [expr {$k ? $nick : 1}]] : 0}]} {}
        # set a [expr {$c ? $body : ""}]
        set ok [expr {$c ? "x" : 1 + $a}]
        set ok [expr {$c ? [list -id $id] : {}}] ; set ok [expr {$c ? "$room/$nick" : $LIMIT}]
        if {$ts == $then || $a eq $b || [llength $l] == $q} {}
        set ok [expr {$word in {on off} ? $word : "off"}]
        for {set i [expr {$c ? $subject : ""}]} {$p != $r} {incr i} {}
    }
    lmap r [::exprtext::scan $src] { list [lindex $r 0] {*}[lrange $r 3 end] }
} -result {{2 {$body}} {3 {[xsearch $m -get @id]} {"$n"}} {5 == {$id} {$other}} {5 {[string cat $z]}} {6 {[Say [expr {$k ? $nick : 1}]]}} {6 {$nick}} {12 != {$p} {$r}} {12 {$subject}}}

test expr-text-no-expression-makes-a-number-of-a-text {every source of the library, the allowed places apart; and no line of the list that nothing needs} -body {
    set allowed {}
    foreach line [split [::exprtext::source_of [file join $root tests exprtext-allowed.txt]] \n] {
        if {$line eq "" || [string match #* $line]} continue
        if {[string match "    *" $line]} {
            dict set allowed $file [string range $line 4 end] 0
        } else {
            set file $line
        }
    }
    set bad {}
    foreach file [::exprtext::files $root] {
        foreach r [::exprtext::scan [::exprtext::source_of [file join $root $file]]] {
            set key [::exprtext::key $r]
            if {[dict exists $allowed $file $key]} { dict set allowed $file $key 1; continue }
            lappend bad "$file:[lindex $r 0]: $key"
        }
    }
    dict for {file keys} $allowed {
        dict for {key used} $keys { if {!$used} { lappend bad "allowed in vain: $file: $key" } }
    }
    join $bad \n
} -result {}

# jlog's levels are its methods: another word raises where the line is said.
test expr-text-a-log-line-names-a-level-there-is {every jlog of the library calls a method it has} -body {
    set bad {}
    foreach file [::exprtext::files $root] {
        set n 0
        foreach line [split [::exprtext::source_of [file join $root $file]] \n] {
            incr n
            if {[regexp {^\s*#} $line]} continue
            foreach {- word} [regexp -all -inline {(?:^|[\s\[\{;])jlog +([a-z]+) +["$\[\{]} $line] {
                if {$word ni {debug inform warn error log read write}} { lappend bad "$file:$n: $word" }
            }
        }
    }
    join $bad \n
} -result {}
