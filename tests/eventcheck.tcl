# Compares every event a client suite's `tacky emit` tells with the schema.
#
# tests/run.tcl sources this file in each client suite's child
# (tests/client/) before the suite; TACKY_EVENT_CHECK=0 in its environment
# leaves it out. `api.py check` reads the emits written out in the Tcl; what
# a module puts together at run time (register's FireEvent, a call's channel,
# a row's fields) only an event shows. Every fixture's ::tacky
# (tacky_fixture_create) is watched, a stubbed or captured emit too, and an
# event, an argument or a field of a typed value, however deep, that the
# schema does not have is recorded once; the runner fails the run for any.
#
# Only names are compared: a value that is no dict where the schema has an
# object is left alone, and `dict`, `any` and an enum's words are not looked
# into. A `list` or `map` has its first MAX values read.

namespace eval ::tacky_eventcheck {
    variable file [file normalize [file join [file dirname [info script]] .. schema tacky.schema.json]]
    variable types {}
    variable events {}
    variable gaps {}
    # What was compared already, by the names it had: {type keys} -> 1.
    variable seen {}
    variable MAX 20
    # Events suites make up to test the emit itself.
    variable MADE_UP {"test <Ping>" "account <Probe>"}
    # Fields a value carries inside the library that no host is given under
    # that name: `encryption_shown` goes out as the Message's `encryption`
    # (tacky::core::wire ToJson, messagestore RowToDict).
    variable NOT_TOLD {encryption_shown}

    proc load {} {
        variable file
        variable types
        variable events
        set f [open $file]
        fconfigure $f -encoding utf-8
        set schema [::tacky::core::json::parse [read $f]]
        close $f
        dict for {name t} [dict get $schema types] {
            if {[dict get $t kind] ne "object"} continue
            dict set types $name [dict map {k v} [dict getdef $t fields {}] { dict get $v type }]
        }
        dict for {name m} [dict get $schema modules] {
            dict for {ev e} [dict getdef $m events {}] {
                dict set events "$name <$ev>" [dict map {k v} [dict getdef $e args {}] { dict get $v type }]
            }
        }
    }

    proc gap {what} {
        variable gaps
        dict set gaps $what 1
    }

    # The value of a field typed TYPE, found at WHERE.
    proc value {type value where} {
        variable types
        variable MAX
        if {[regexp {^list<(.*)>$} $type -> of]} {
            if {[catch {lrange $value 0 $MAX-1} some]} return
            foreach v $some { value $of $v $where }
        } elseif {[regexp {^map<(.*)>$} $type -> of]} {
            if {[catch {dict values $value} vals]} return
            foreach v [lrange $vals 0 $MAX-1] { value $of $v $where }
        } elseif {[dict exists $types $type]} {
            fields $type [dict get $types $type] $value "type $type:"
        }
    }

    proc fields {name spec d where} {
        variable seen
        variable NOT_TOLD
        if {[catch {dict keys $d} keys]} return
        set fresh [expr {![dict exists $seen [list $name $keys]]}]
        dict set seen [list $name $keys] 1
        dict for {k v} $d {
            if {![dict exists $spec $k]} {
                if {$fresh && $k ni $NOT_TOLD} { gap "$where $k" }
                continue
            }
            value [dict get $spec $k] $v $where
        }
    }

    # `tacky ...` as it is called.
    proc OnTacky {cmd op} {
        variable events
        variable MADE_UP
        if {[lindex $cmd 1] ne "emit"} return
        lassign $cmd - - module event
        if {$module eq "callback"} return
        if {$events eq ""} { load }
        set name "$module $event"
        if {$name in $MADE_UP} return
        if {![dict exists $events $name]} { gap "event $name"; return }
        set d {}
        foreach {k v} [lrange $cmd 4 end] { dict set d [string trimleft $k -] $v }
        fields $name [dict get $events $name] $d "event $name:"
    }

    proc OnFixture {args} {
        catch {trace add execution ::tacky enter ::tacky_eventcheck::OnTacky}
    }
}

package require tacky::testhelpers
trace add execution ::tacky_fixture_create leave ::tacky_eventcheck::OnFixture
