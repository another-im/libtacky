# exprtext.tcl - finds the expressions of a Tcl source that would make a
# number of a text (test_expr_text.tcl keeps the tree free of them).
#
# expr answers a result that reads as a number as that number: `007` comes
# out as 7, `0x10` as 16, `1e3` as 1000.0, " 5 " as 5; and `==` takes two
# different texts for one that way ("1.0" == "1"). So the result of an expr,
# through every branch of ?:, may be a literal or something computed, never a
# bare variable, a command's answer or a string with either in it, unless
# that is surely a number; and == != < > <= >= compare numbers, eq ne lt gt
# texts (ROBOTS.md, "expr's ?: is for numbers").
#
#   ::exprtext::scan TEXT -> {{LINE KIND EXPRESSION OPERAND ..} ..}
#       every such expression of a source: KIND `result`, OPERAND the parts
#       that may be text; or `compare`, OPERAND the two sides of a comparison
#       of which neither is a number's by its shape
#
# An expression is read where Tcl reads one: the braced word after `expr`,
# `if`, `elseif`, `while` and `for`'s second. What is a number by its shape:
# a literal, arithmetic, a comparison, a function, a command of NUMERIC.

namespace eval ::exprtext {
    # Commands that answer a number (or a flag) whatever they are given:
    # their first words.
    # Names that hold a number (or a flag) wherever this tree uses them, of a
    # variable, a dict's key or a method: times and positions, counts and
    # sizes, serials and generations, device ids.
    variable NUMBERS {
        ts now ms us at n i j k len start end begin b e lo hi count total max min gen serial seq
        dev device device_id Device own_device timestamp Generation ReadSerial StreamSerial ProxyGen PoolGen ProbeGen
        level secs seconds ttl run page tries gc floor size length duration video muted enabled expires
        most top diag pass epoch Epoch ask Asking priority port acc on deaf hand screen index
    }
    # ... and the endings of names that say so.
    variable NUMBER_ENDS {(?:Ts|Ms|Us|At|_ts|_ms|_at|Off|Count|Rows|Tries|Size)$}
    # Commands that answer a tree, a dict, a list of them or bytes: their
    # first words after `$self` or a namespace.
    variable TREES {
        {dict remove} {dict keys} {dict merge} rsm::parse {ratchet session} PutOp DelOp jparse jtext jobj
        ParseTimestamp ParseStamp ParseGeoloc FromServerClock stamp {string index} Row rowAt MessageRowAt
        listElementOf deviceListFromNode
    }
    variable NUMERIC {
        expr llength incr {string length} {string first} {string last} {string is}
        {string equal} {string match} {string compare} {dict exists} {dict size}
        {info exists} {info complete} {array size} {array exists} regexp catch
        {clock seconds} {clock milliseconds} {clock microseconds} {clock scan} {clock clicks}
        {tacky::clock milliseconds} {tacky::clock seconds} {tacky::clock microseconds}
        {tacky::core::stream now} {file exists} {file isfile} {file isdirectory} {file size}
        {file mtime} {package vsatisfies} {package vcompare} eof {namespace exists} {jid valid}
        {jid matches-bare} {string bytelength} {lsearch -exact} regsub
    }
}

# Whether the operand T, a variable, a command or a string with a
# substitution, is surely no text that reads as a number, or a number as it
# is meant: a constant (a name in capitals), a name of NUMBERS, a tree or a
# list of two words or more, a string whose own characters no number has.
proc ::exprtext::Safe {t} {
    variable NUMBERS
    variable NUMBER_ENDS
    variable TREES
    switch -- [string index $t 0] {
        \" {
            set own [regsub -all {\[[^\[\]]*\]} [regsub -all {\$\{?[\w:]+\}?(?:\([^)]*\))?} $t {}] {}]
            return [regexp {[^\s\d.+\-_xXoObBeEaAnNiIfFtTyY"\[\]]} $own]
        }
        \$ {
            if {[regexp {^\$\{?(?:::[\w:]*::)?[A-Z][A-Z0-9_]+\}?$} $t]} { return 1 }
            if {![regexp {^\$(?:::[\w:]*::)?(?:\w+\([$\w,]*?)?-?(\w+)\)?$} $t -> name]} { return 0 }
            return [expr {$name in $NUMBERS || [regexp $NUMBER_ENDS $name]}]
        }
        \[ {
            foreach c $TREES {
                if {[regexp [string cat {^\[(?:\$\w+ (?:message )?)?(?:::)?(?:\w+::)*} $c {\M}] $t]} { return 1 }
            }
            set words [string trim [string range $t 1 end-1]]
            if {[catch {llength $words}]} { set words [split $words] }
            lassign $words first second
            if {$first in {j continue}} { return 1 }
            # A stanza's element, not a text of it.
            if {[regexp {^\[(lindex \[)?xsearch } $t] && [string first " -get" $t] < 0} { return 1 }
            if {$first eq "dict" && $second eq "create" && [llength $words] > 2} { return 1 }
            if {$first eq "list" && [llength $words] > 2 && [string first "{*}" $t] < 0} { return 1 }
            if {$first eq "dict" && $second eq "get"} { return [expr {[lindex $words end] in $NUMBERS}] }
            if {$first eq "dict" && $second eq "getdef"} { return [expr {[lindex $words end-1] in $NUMBERS}] }
            if {$first eq "Int" || [string match *::op_module_* $first]} { return 1 }
            if {$first eq "\$self" || $first eq "\$h" || $first eq "Get" || $first eq "G"} { return [expr {[lindex $words 1] in $NUMBERS || [lindex $words 2] in $NUMBERS}] }
        }
    }
    return 0
}

# The end of the braced, bracketed or quoted run of S opening at I (the index
# of its closing character), -1 when it does not close.
proc ::exprtext::Close {s i} {
    set open [string index $s $i]
    set n [string length $s]
    switch -- $open {
        \{ {
            set depth 0
            while {[regexp -indices -start $i {[\\{}]} $s m]} {
                set i [lindex $m 0]
                switch -- [string index $s $i] {
                    \\ { incr i }
                    \{ { incr depth }
                    \} { if {[incr depth -1] == 0} { return $i } }
                }
                incr i
            }
            return -1
        }
        \[ {
            incr i
            set word 1
            while {$i < $n} {
                set c [string index $s $i]
                switch -- $c {
                    \\ { incr i 2; set word 0; continue }
                    \] { return $i }
                    \[ { set i [Close $s $i] }
                    \{ { if {$word} { set i [Close $s $i] } }
                    \" { if {$word} { set i [Close $s $i] } }
                }
                if {$i < 0} { return -1 }
                set word [string is space $c]
                incr i
            }
            return -1
        }
        \" {
            incr i
            while {$i < $n} {
                switch -- [string index $s $i] {
                    \\ { incr i }
                    \" { return $i }
                    \[ { set i [Close $s $i]; if {$i < 0} { return -1 } }
                }
                incr i
            }
            return -1
        }
    }
    return -1
}

# The tokens of expression E: {op TEXT} {num TEXT} {str TEXT} (no
# substitution in it) {text TEXT} (one in it) {var TEXT} {cmd TEXT} {func NAME}.
proc ::exprtext::Tokens {e} {
    set out {}
    set i 0
    set n [string length $e]
    while {$i < $n} {
        set c [string index $e $i]
        if {[string is space $c] || $c eq "\\"} { incr i; continue }
        if {$c eq "#"} {
            set nl [string first \n $e $i]
            if {$nl < 0} break
            set i $nl
            continue
        }
        switch -- $c {
            \[ - \" - \{ {
                set j [Close $e $i]
                if {$j < 0} { error "unbalanced $c" }
                set t [string range $e $i $j]
                if {$c eq "\["} {
                    lappend out [list cmd $t]
                } elseif {$c eq "\"" && [regexp {[$\[]} [regsub -all {\\.} $t {}]]} {
                    lappend out [list text $t]
                } else {
                    lappend out [list str $t]
                }
                set i [expr {$j + 1}]
                continue
            }
            \$ {
                regexp -indices -start $i {\$(?:\{[^\}]*\}|(?:[A-Za-z0-9_]|::+)*)} $e m
                set j [expr {[lindex $m 1] + 1}]
                if {[string index $e $j] eq "("} {
                    set depth 0
                    while {$j < $n} {
                        switch -- [string index $e $j] {
                            \[ { set j [Close $e $j] }
                            ( { incr depth }
                            ) { incr depth -1 }
                        }
                        incr j
                        if {!$depth} break
                    }
                }
                lappend out [list var [string range $e $i $j-1]]
                set i $j
                continue
            }
        }
        if {[regexp -start $i {\A(?:0[xX][0-9a-fA-F_]+|0[bo][0-7_]+|\d[\d_]*(?:\.\d*)?(?:[eE][-+]?\d+)?|\.\d+)} $e t]} {
            lappend out [list num $t]
        } elseif {[regexp -start $i {\A[A-Za-z_][\w:]*} $e t]} {
            if {$t in {eq ne in ni lt gt le ge}} {
                lappend out [list op $t]
            } elseif {[regexp -start [expr {$i + [string length $t]}] {\A\s*\(} $e]} {
                lappend out [list func $t]
            } else {
                lappend out [list num $t]
            }
        } elseif {[regexp -start $i {\A(?:\*\*|<<|>>|<=|>=|==|!=|&&|\|\||[-+*/%<>&|^!~?:(),])} $e t]} {
            lappend out [list op $t]
        } else {
            error "no token at [string range $e $i $i+20]"
        }
        incr i [string length $t]
    }
    return $out
}

# The parser: each level answers {TYPE LEAVES}, TYPE number or text, LEAVES
# the parts that may be text. Toks and At are the tokens and the place.
namespace eval ::exprtext {
    variable LEVELS {|| && | ^ & {== != eq ne in ni} {< > <= >= lt gt le ge} {<< >>} {+ -} {* / %} **}
    variable Toks {}
    variable At 0
    variable Compares {}
}
proc ::exprtext::Op {ops} {
    variable Toks
    variable At
    lassign [lindex $Toks $At] kind t
    if {$kind ne "op" || $t ni $ops} { return "" }
    incr At
    return $t
}
proc ::exprtext::Ternary {} {
    variable Toks
    variable At
    set from $At
    set c [Binary 0]
    if {[Op ?] eq ""} { return $c }
    # `$v in {a b} ? $v : ..`: one of the words named.
    lassign [lrange $Toks $from $At-1] v in words
    set one [if {$in eq "op in" && [lindex $words 0] eq "str"} {lindex $v 1}]
    set a [Ternary]
    if {[lindex $a 1] eq [list $one]} { set a {number {}} }
    if {[Op :] eq ""} { error "a ? without its :" }
    set b [Ternary]
    set leaves [concat [lindex $a 1] [lindex $b 1]]
    list [if {[llength $leaves]} {string cat text} else {string cat number}] $leaves
}
proc ::exprtext::Binary {level} {
    variable LEVELS
    variable Compares
    if {$level == [llength $LEVELS]} { return [Unary] }
    set left [Binary [expr {$level + 1}]]
    while {[set op [Op [lindex $LEVELS $level]]] ne ""} {
        set right [Binary [expr {$level + 1}]]
        if {$op in {== != < > <= >=} && [lindex $left 0] ne "number" && [lindex $right 0] ne "number"} {
            set sides [concat [lindex $left 1] [lindex $right 1]]
            if {$op in {== !=} && ![llength [lsearch -all -inline -index 0 [lmap t $sides { list [Safe $t] }] 1]]} {
                lappend Compares [list $op {*}$sides]
            }
        }
        set left {number {}}
    }
    return $left
}
proc ::exprtext::Unary {} {
    variable Toks
    variable At
    variable NUMERIC
    if {[Op {! - + ~}] ne ""} { Unary; return {number {}} }
    lassign [lindex $Toks $At] kind t
    incr At
    switch -- $kind {
        num { return {number {}} }
        str { return {string {}} }
        var - text { return [list text [list $t]] }
        cmd {
            set words [string trim [string range $t 1 end-1]]
            foreach c $NUMERIC {
                if {[regexp {^(::)?} $words lead]
                        && [string range $words [string length $lead] [expr {[string length $lead] + [string length $c] - 1}]] eq $c
                        && [regexp {^(\s|$)} [string range $words [expr {[string length $lead] + [string length $c]}] end]]} {
                    return {number {}}
                }
            }
            return [list text [list $t]]
        }
        func {
            if {[Op (] eq ""} { error "a function without its (" }
            while {[Op )] eq ""} { Ternary; Op , }
            return {number {}}
        }
        op {
            if {$t ne "("} { error "unexpected $t" }
            set r [Ternary]
            if {[Op )] eq ""} { error "a ( without its )" }
            return $r
        }
    }
    error "an expression that ends early"
}

# {RESULT-LEAVES COMPARES} of expression E.
proc ::exprtext::Read {e} {
    variable Toks
    variable At
    variable Compares
    set Toks [Tokens $e]
    set At 0
    set Compares {}
    set r [Ternary]
    if {$At < [llength $Toks]} { error "text after the expression: [lindex $Toks $At]" }
    list [lmap t [lindex $r 1] { if {[Safe $t]} continue; set t }] $Compares
}

proc ::exprtext::scan {src} {
    # Comments go, their lines stay.
    regsub -all -line {^(\s*)#.*$} $src {\1} src
    set out {}
    set at 0
    set line 1
    set seen 0
    while {[regexp -indices -start $at {(?:^|[^\w$:.-])(expr|if|elseif|while|for)[ \t]+(?:\\\n\s*)?\{} $src m w]} {
        set word [string range $src {*}$w]
        set open [lindex $m 1]
        set at $open
        if {$word eq "for"} {
            set close [Close $src $open]
            if {$close < 0 || ![regexp -indices -start [expr {$close + 1}] {\A\s*\{} $src m2]} { incr at; continue }
            set open [lindex $m2 1]
        }
        set close [Close $src $open]
        incr at
        if {$close < 0} continue
        # A `for`'s test is read before what stands in its start: back again.
        if {$open >= $seen} {
            incr line [regexp -all {\n} [string range $src $seen $open-1]]
        } else {
            incr line [expr {-[regexp -all {\n} [string range $src $open $seen-1]]}]
        }
        set seen $open
        set e [string range $src $open+1 $close-1]
        # Not code: the word `if` in a string or a pattern before a brace.
        if {[catch {Read $e} got]} {
            if {$word eq "expr"} { lappend out [list $line unread $e $got] }
            continue
        }
        lassign $got leaves compares
        if {$word eq "expr" && [llength $leaves]} { lappend out [list $line result $e {*}$leaves] }
        foreach c $compares { lappend out [list $line compare $e {*}$c] }
    }
    return $out
}

# The Tcl sources under ROOT that ship, as paths from it.
proc ::exprtext::files {root} {
    set out {}
    set dirs {tacky embed tools}
    while {[llength $dirs]} {
        set dirs [lassign $dirs d]
        foreach f [glob -nocomplain -directory $root -tails $d/*.tcl] { lappend out $f }
        foreach sub [glob -nocomplain -directory $root -tails -types d $d/*] { lappend dirs $sub }
    }
    return [lsort $out]
}
proc ::exprtext::source_of {path} {
    set f [open $path]
    fconfigure $f -encoding utf-8
    set src [read $f]
    close $f
    return $src
}

# What a place found is allowed by: its operands on one line, wherever in the
# file it stands.
proc ::exprtext::key {found} {
    regsub -all {(?:\\\n|\s)+} [join [lrange $found 3 end] { | }] { }
}
