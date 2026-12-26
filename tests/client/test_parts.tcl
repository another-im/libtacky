# test_parts.tcl - no method of a tacky::type touches a variable that is not
# its object's. A module is cut into parts, each a type that owns its
# variables (tacky/xmpp/README.md), and a line that moved without its
# variable, or that took a component's name for a local, fails without a
# word: `array unset Asked *` on another type's table empties nothing, `info
# exists Asked($x)` is 0 for ever, `set senders [...]` leaves the object
# without its part.
#
# Read as text, by how this tree is laid out: a type at the margin, what it
# declares and its methods at four; state is written with a capital, a local
# without one.

package require tcltest
namespace import ::tcltest::*

namespace eval ::parts {
    variable Root [file normalize [file join [file dirname [file normalize [info script]]] .. .. tacky]]

    # How a command takes the name of a variable (NAME: which), by what it
    # does with it. \x5b \x5d \x7b \x7d are brackets and braces.
    variable Start {(?:^|[\x5b\x7b;\n])\s*}
    variable Written [list \
        "${Start}(?:set|incr|append|lappend|lset|lpop) (NAME)(?!\\w)" \
        "${Start}dict (?:set|unset|incr|append|lappend|update|with) (NAME)(?!\\w)" \
        "${Start}array (?:set|unset|default \\w+) (?:-nocomplain )?(NAME)(?!\\w)" \
        "${Start}unset(?: -nocomplain)?(?: \[\\w():\$\]+)*? (NAME)(?!\\w)" \
        "${Start}DropOldestKey (NAME)(?!\\w)"]
    variable Asked [list \
        {\m(?:info exists|array (?:exists|names|get|size|statistics|for \x7b[^\x7d]*\x7d)) (NAME)(?!\w)}]
    # What makes a local of it: the names a loop, lassign, a catch and their
    # kin fill.
    variable Filled {
        {\m(?:foreach|lmap|dict for|dict map) (?:\x7b(?:[^\x7b\x7d\n]* )?)?(NAME)(?=[ \x7d])}
        {\m(?:lassign|regexp|regsub|scan|upvar|gets|binary scan)\s[^\n]* (NAME)(?=[ \x5d\n]|$)}
        {\mcatch\s[^\n]*\x7d (NAME)(?=[ \x5d])}
        {\m(?:on \w+|trap [^\n\x7b]*) \x7b(NAME)(?=[ \x7d])}
    }
}

proc ::parts::Read {path} {
    set ch [open $path r]
    fconfigure $ch -encoding utf-8
    try { return [read $ch] } finally { close $ch }
}

proc ::parts::Scripts {dir} {
    set out {}
    foreach f [lsort [glob -nocomplain -directory $dir *]] {
        if {[file isdirectory $f]} { lappend out {*}[Scripts $f] } elseif {[file extension $f] eq ".tcl"} { lappend out $f }
    }
    return $out
}

# What a macro of a source (tacky::type::macro) declares in the type that
# calls it, by itself or by a loop over a list: macro -> {names}.
proc ::parts::Macros {text} {
    set out [dict create]
    set name ""
    foreach line [split $text \n] {
        if {[regexp {^(\s*)tacky::type::macro (\w+) } $line -> margin name]} {
            dict set out $name {}
        } elseif {$name ne "" && $line eq "$margin\x7d"} {
            set name ""
        } elseif {$name ne ""} {
            foreach {- list} [regexp -all -inline {foreach \w+ \x7b([\w ]+)\x7d \x7b variable} $line] { dict lappend out $name {*}$list }
            foreach {- n} [regexp -all -inline {\m(?:type)?variable (\w+)} $line] { dict lappend out $name $n }
        }
    }
    return $out
}

# The types of a source: name -> {vars {..} statics {..} components {..}
# methods {{kind name arguments line body first} ..}}, FIRST the line before
# the body's, the comments of the bodies left out, their lines not.
# MACROS are every source's. Components are declared by name, or by a loop
# over a list the type wrote before (tacky_client's modules).
proc ::parts::Types {text {macros {}}} {
    set out [dict create]
    set lines [split $text \n]
    set count [llength $lines]
    set type ""
    set lists [dict create]
    for {set i 0} {$i < $count} {incr i} {
        set line [lindex $lines $i]
        if {$type eq ""} {
            set lists [dict create]
            if {[regexp {^(?:::)?tacky::type (\S+) \x7b} $line -> type]} {
                dict set out $type {vars options statics {} components {} methods {}}
            }
            continue
        }
        if {$line eq "\x7d"} {
            set type ""
        } elseif {[regexp {^    (variable|typevariable|component) (\w+)} $line -> kind name]} {
            dict update out $type t {
                dict lappend t [dict get {variable vars typevariable statics component components} $kind] $name
            }
        } elseif {[regexp {^    set (\w+) \x7b$} $line -> name]} {
            while {[incr i] < $count && [set l [lindex $lines $i]] ne "    \x7d"} {
                dict lappend lists $name {*}[regexp -all -inline {\w+} $l]
            }
        } elseif {[regexp {^    foreach (\w+) \$(\w+) \x7b$} $line -> each name]
                && [string match "        component \$$each*" [lindex $lines $i+1]]} {
            dict update out $type t { dict lappend t components {*}[dict get $lists $name] }
        } elseif {[regexp {^    (\w+)} $line -> word] && [dict exists $macros $word] && $word ne "tackymethod"} {
            dict update out $type t { dict lappend t vars {*}[dict get $macros $word] }
        } elseif {[regexp {^    (\w*method|constructor|destructor|proc|typeconstructor)\M(.*)$} $line -> kind rest]} {
            set name [if {$kind in {constructor destructor typeconstructor}} {string cat $kind} else {lindex [split [string trimleft $rest]] 0}]
            set at [expr {$i + 1}]
            set first $at
            set body {}
            if {![regexp {\x7d$} $line]} {
                while {[incr i] < $count && [set l [lindex $lines $i]] ne "    \x7d"} {
                    lappend body [if {[string index [string trimleft $l] 0] eq "#"} {string cat ""} else {string cat $l}]
                }
            } elseif {[regexp {^\s*(\S+ (?:\w+|\x7b.*?\x7d)) \x7b (.*)\x7d$} $rest -> head one]} {
                set rest $head
                incr first -1
                lappend body $one
            }
            dict update out $type t { dict lappend t methods [list $kind $name $rest $at [join $body \n] $first] }
        }
    }
    return $out
}

# The names in BODY that match one of PATTERNS, NAME being WHAT: name -> the
# place of the first.
proc ::parts::Names {body patterns what} {
    set out [dict create]
    foreach re $patterns {
        foreach {whole at} [regexp -all -inline -indices -- [string map [list NAME $what] $re] $body] {
            set name [string range $body {*}$at]
            if {![dict exists $out $name] || [lindex $at 0] < [dict get $out $name]} { dict set out $name [lindex $at 0] }
        }
    }
    return $out
}

proc ::parts::Line {body from place} {
    expr {$from + 1 + [regexp -all \n [string range $body 0 $place]]}
}

# {type method component line} of each method that has a local, or an
# argument, of a component's name. The constructor makes them.
proc ::parts::Overwritten {types} {
    variable Written
    variable Filled
    set out {}
    dict for {type t} $types {
        set components [dict get $t components]
        if {![llength $components]} continue
        set what [join $components |]
        foreach m [dict get $t methods] {
            lassign $m kind name arguments line body first
            if {$kind ni {method tackymethod destructor}} continue
            foreach c $components {
                if {[regexp "\[ \x7b\]$c\[ \x7d\]" $arguments]} { lappend out [list $type $name $c $line] }
            }
            dict for {c place} [Names $body [concat $Written $Filled] $what] {
                lappend out [list $type $name $c [Line $body $first $place]]
            }
        }
    }
    return $out
}

# {type method variable line} of each use of a variable that the method's type
# does not declare: a name with a capital, as state is written, or a small one
# that another type of the same module declares (`tacky_muc` and
# `tacky_muc_people` are one). A name is the method's own where it is an
# argument, is linked, or is filled by a loop, a catch and the like; and
# where the method sets it first and reads it after. One set and never read
# is state that moved away. As a table (`X(..)`, `array`, `info exists`) no
# method has a local by a state's name, so there it counts even then.
proc ::parts::Undeclared {types} {
    variable Written
    variable Asked
    variable Filled
    set module [dict create]
    foreach type [lsort [dict keys $types]] {
        set m $type
        foreach t [dict keys $types] { if {[string match ${t}_* $type] && [string length $t] < [string length $m]} { set m $t } }
        dict set module $type $m
    }
    set declared [dict create]
    dict for {type t} $types {
        foreach n [concat [dict get $t vars] [dict get $t components]] { dict set declared [dict get $module $type] $n 1 }
    }
    set out {}
    dict for {type t} $types {
        set own [concat [dict get $t vars] [dict get $t statics] [dict get $t components]]
        set what {[A-Z]\w*}
        set small [lmap n [dict keys [dict getdef $declared [dict get $module $type] {}]] {
            if {$n in $own || ![string is lower [string index $n 0]]} continue
            set n
        }]
        if {[llength $small]} { append what | [join $small |] }
        foreach m [dict get $t methods] {
            lassign $m kind name arguments line body first
            set given [regexp -all -inline {\w+} $arguments]
            set has [concat $given [if {$kind in {proc typeconstructor}} {dict get $t statics} else {set own}]]
            foreach {- names} [regexp -all -inline {(?:^|[\x7b;\n])\s*(?:variable|global|upvar|namespace upvar)\M([^\n;]*)} $body] {
                lappend has {*}[regexp -all -inline {\w+} $names]
            }
            set tables [Names $body [concat $Asked [list \
                "${::parts::Start}array (?:set|unset|default \\w+) (?:-nocomplain )?(NAME)(?!\\w)" \
                {(?:^|[^\\])\$(NAME)\(} \
                "${::parts::Start}(?:set|incr|append|lappend|unset(?: -nocomplain)?) (NAME)\\("]] $what]
            set reads [Names $body {{(?:^|[^\\])\$\x7b?(NAME)(?![\w:])}} $what]
            set sets [Names $body [list "${::parts::Start}set (NAME) (?=\\S)" "${::parts::Start}(?:append|lappend|incr|dict set) (NAME)(?!\\w)"] $what]
            set filled [Names $body $Filled $what]
            dict for {n place} [dict merge [Names $body $Written $what] $reads $tables] {
                if {$n in $has} continue
                if {![dict exists $tables $n]} {
                    if {[dict exists $filled $n]} continue
                    if {[dict exists $sets $n] && [dict exists $reads $n]} continue
                }
                lappend out [list $type $name $n [Line $body $first $place]]
            }
        }
    }
    return $out
}

proc ::parts::All {} {
    variable Root
    variable Kept
    if {![info exists Kept]} {
        set Kept [dict create]
        set texts [dict create]
        set macros [dict create]
        foreach f [Scripts $Root] {
            dict set texts $f [Read $f]
            set macros [dict merge $macros [Macros [dict get $texts $f]]]
        }
        dict for {f text} $texts {
            dict for {type t} [Types $text $macros] { dict set Kept $type [dict replace $t file [string range $f [string length $Root]+1 end]] }
        }
    }
    return $Kept
}

# What is meant to be so, {type method name}.
namespace eval ::parts {
    # A connection handed from one client to another, and an installation's
    # store opened: the component itself is given away or taken.
    variable HandedOver {{tacky_client Adopt conn} {tacky_client HandOver conn} {tacky_type CompleteUnlock db}}
}

proc ::parts::Told {found {meant {}}} {
    lmap w $found {
        if {[lrange $w 0 2] in $meant} continue
        string cat [dict get [All] [lindex $w 0] file]:[lindex $w 3] ": " [join [lrange $w 0 2] " "]
    }
}

test parts-sees-a-component-written-over "a local, a loop's name and an argument that are a component's name are seen; what only names it, and the constructor, are not" -body {
    lmap w [::parts::Overwritten [::parts::Types {
tacky::type t {
    component box -public box
    component ids
    constructor {args} {
        set box 1
    }
    method given {a ids} { return $ids }
    method written {x} {
        # set box 2
        set ids [$box get]
        $box set key 1
        [$self client] box set -key $ids
        foreach id $ids { $id go }
        foreach a {ids box} { $a go }
        list "set box"
    }
    method filled {x} {
        foreach {k ids} $x { incr n }
        lassign $x a box
    }
    method caught {} {
        if {[catch {$self go} ids]} { dict set box a 1 }
    }
}
}]] { lrange $w 1 3 }
} -result {{given ids 8} {written ids 11} {filled ids 19} {filled box 20} {caught box 23} {caught ids 23}}

test parts-sees-a-component-a-loop-declares "a list written in the type, and a component of each of its names: a local by one of them is seen" -body {
    lmap w [::parts::Overwritten [::parts::Types {
tacky::type t {
    set mods {
        box pin
        ids
    }
    foreach mod $mods {
        component $mod -public $mod
    }
    method filled {x} {
        dict for {k pin} $x { puts $pin }
        set mod [$box get]
    }
}
}]] { lrange $w 1 3 }
} -result {{filled pin 11}}

test parts-sees-another-type-s-variable "a variable of the module's other type is seen where a part empties it, asks whether it is there, writes and never reads it, or reads it; a local by its name, set first and read, is one" -body {
    lmap w [::parts::Undeclared [::parts::Types {
tacky::type m {
    variable Asked -array {}
    variable Live 0
    variable conn ""
    typevariable MAX 5
    proc Bound {n} { expr {$n > $MAX} }
    method own {} {
        array unset Asked *
        set Live 1
        return $conn
    }
}
tacky::type m_part {
    method down {} {
        array unset Asked *
    }
    method asks {room} {
        if {[info exists Asked($room)]} { return 1 }
    }
    method writes {} {
        set Live 0
    }
    method reads {} {
        catch { $conn write x }
        return $Live
    }
    method local {} {
        set Live [$m IsLive]
        if {!$Live} return
        set conn [$m conn]
        $conn write {array unset}
        foreach MAX {1 2} { puts $MAX }
    }
    method table {} {
        set Asked [$m asked]
        puts $Asked
        set Asked(room) 1
    }
}
}]] { lrange $w 1 3 }
} -result {{down Asked 16} {asks Asked 19} {writes Live 22} {reads conn 25} {reads Live 26} {table Asked 38}}

test parts-components "no method has a local or an argument of the name of a component of its object" -body {
    ::parts::Told [::parts::Overwritten [::parts::All]] $::parts::HandedOver
} -result {}

test parts-variables "no method touches a variable its type does not declare" -body {
    ::parts::Told [::parts::Undeclared [::parts::All]]
} -result {}

namespace delete ::parts
::tcltest::cleanupTests
