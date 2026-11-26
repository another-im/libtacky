# clock.tcl - the package `tacky::core::clock`: the process's clock. The
# library reads the time and sets its timers through `tacky::clock` instead
# of Tcl's `clock` and `after`, so that a suite can stop time and move it on
# by hand while the harness, the mock stream and the event loop's own
# sockets keep the real one. One clock for the process: every tacky
# instance, client and component in it shares it.
#
# Its words are Tcl's, so a call is Tcl's with `tacky::` in front:
#   tacky::clock milliseconds           -> now, in milliseconds
#   tacky::clock microseconds           -> now, in microseconds
#   tacky::clock seconds                -> now, in seconds
#   tacky::clock after MS SCRIPT ?ARG ..?   -> TOKEN: SCRIPT (with the ARGs,
#                                         concatenated) at global level once
#                                         MS ms have passed on this clock,
#                                         its error to bgerror
#   tacky::clock after idle SCRIPT ?ARG ..?   -> TOKEN: once the event loop
#                                         is idle; always the real loop's
#   tacky::clock after cancel TOKEN|SCRIPT ..   the timer of TOKEN, or the
#                                         first whose script is SCRIPT, does
#                                         not run; one that has run or is
#                                         unknown is ignored
#   tacky::clock after info ?TOKEN?     -> every timer waiting, or TOKEN's
#                                         {SCRIPT timer|idle}, as Tcl's
#                                         `after info` (a frozen one's too)
#   tacky::clock format|scan|add|clicks ..   Tcl's `clock`, as it is (scan
#                                         and add with no -base read the
#                                         real time)
#
# For the suites (real time is the default, and what a host runs on):
#   tacky::clock freeze ?US?            stop the clock, at US microseconds
#                                         (by default the real time now): it
#                                         moves only by `advance` and
#                                         `shift`; a timer of a positive
#                                         delay waits on it, while `after 0`
#                                         and `after idle` stay the real
#                                         loop's (an `update` runs them);
#                                         and `microseconds` is one more
#                                         than its last answer when the
#                                         clock has not moved, so two rows
#                                         stamped in one instant still order
#   tacky::clock advance MS             move a frozen clock on by MS ms,
#                                         running every timer that falls
#                                         due, in the order they fall due
#                                         (of two due together, the one set
#                                         first), each at its own time, with
#                                         an `update` before each and after
#                                         the last; an error when the clock
#                                         is not frozen
#   tacky::clock shift MS               move the clock by MS ms (negative:
#                                         back) without running anything: a
#                                         clock that is wrong rather than
#                                         time that passed; on real time an
#                                         offset added to every reading
#   tacky::clock frozen                 -> 1 when frozen, else 0
#   tacky::clock pending                -> the frozen clock's timers not yet
#                                         run, {TOKEN DUE_MS ..} in the
#                                         order they will run
#   tacky::clock thaw ?-drop?           back to real time, no offset; each
#                                         timer still waiting is handed to
#                                         the real loop with what was left
#                                         of its delay, its TOKEN still good
#                                         for `after cancel`, or with -drop
#                                         (a suite's cleanup) dropped, with
#                                         those an earlier thaw handed over
#
# A suite that freezes this clock compares stamps with `tacky::clock
# microseconds`: Tcl's `clock` stays the real time. On real time with no
# offset the ensemble maps straight onto `clock` and `after` (Remap), so
# the library pays nothing for it.

package provide tacky::core::clock 0.1

namespace eval ::tacky::clock {
    # The frozen clock, in microseconds; "" on real time.
    variable Now ""
    # The last `microseconds` answered while frozen, so the next is above it.
    variable LastUs 0
    # The offset `shift` adds on real time, in microseconds.
    variable Offset 0
    # The frozen clock's timers: TOKEN -> {DUE_US SEQ SCRIPT}.
    variable Timers [dict create]
    variable Seq 0
    # A timer handed to the real loop by `thaw`: TOKEN -> {REAL_ID SCRIPT}.
    variable Thawed [dict create]
}

# The ensemble's map: straight onto `clock` and `after` on real time with no
# offset and nothing thawed, through the procs otherwise.
proc ::tacky::clock::Remap {} {
    variable Now
    variable Offset
    variable Thawed
    set map [dict create \
        format {::clock format} scan {::clock scan} add {::clock add} \
        clicks {::clock clicks} \
        freeze ::tacky::clock::freeze advance ::tacky::clock::advance \
        shift ::tacky::clock::shift frozen ::tacky::clock::frozen \
        pending ::tacky::clock::pending thaw ::tacky::clock::thaw]
    foreach w {milliseconds microseconds seconds} {
        if {$Now eq "" && $Offset == 0} {
            dict set map $w [list ::clock $w]
        } else {
            dict set map $w ::tacky::clock::$w
        }
    }
    if {$Now eq "" && ![dict size $Thawed]} {
        dict set map after ::after
    } else {
        dict set map after ::tacky::clock::after
    }
    namespace ensemble configure ::tacky::clock -map $map
}

proc ::tacky::clock::microseconds {} {
    variable Now
    variable LastUs
    variable Offset
    if {$Now eq ""} { return [expr {[::clock microseconds] + $Offset}] }
    set LastUs [expr {$Now > $LastUs ? $Now : $LastUs + 1}]
    return $LastUs
}

proc ::tacky::clock::milliseconds {} {
    variable Now
    variable Offset
    if {$Now eq ""} { return [expr {[::clock milliseconds] + $Offset / 1000}] }
    return [expr {$Now / 1000}]
}

proc ::tacky::clock::seconds {} {
    variable Now
    variable Offset
    if {$Now eq ""} { return [expr {[::clock seconds] + $Offset / 1000000}] }
    return [expr {$Now / 1000000}]
}

proc ::tacky::clock::after {ms args} {
    variable Now
    variable Timers
    variable Seq
    variable Thawed
    switch -- $ms {
        cancel { tailcall ::tacky::clock::Cancel {*}$args }
        info { tailcall ::tacky::clock::Info {*}$args }
    }
    if {$Now eq "" || ![string is entier -strict $ms] || $ms <= 0 || ![llength $args]} {
        tailcall ::after $ms {*}$args
    }
    set token tacky::clock#[incr Seq]
    dict set Timers $token [list [expr {$Now + $ms * 1000}] $Seq [concat {*}$args]]
    return $token
}

# after cancel TOKEN, or after cancel SCRIPT ?ARG ..? (the first timer whose
# script it is, a frozen or handed-over one first).
proc ::tacky::clock::Cancel {args} {
    variable Timers
    variable Thawed
    if {[llength $args] == 1} {
        set token [lindex $args 0]
        if {[dict exists $Timers $token]} {
            dict unset Timers $token
            return
        }
        if {[dict exists $Thawed $token]} {
            ::after cancel [lindex [dict get $Thawed $token] 0]
            Unthaw $token
            return
        }
    }
    set script [concat {*}$args]
    foreach {token t} [pending] {
        if {[lindex [dict get $Timers $token] 2] eq $script} {
            dict unset Timers $token
            return
        }
    }
    dict for {token t} $Thawed {
        if {[lindex $t 1] eq $script} {
            ::after cancel [lindex $t 0]
            Unthaw $token
            return
        }
    }
    tailcall ::after cancel {*}$args
}

# after info ?TOKEN?: Tcl's, with the frozen timers and those thaw handed
# over under their own tokens.
proc ::tacky::clock::Info {args} {
    variable Timers
    variable Thawed
    if {[llength $args] == 1} {
        set token [lindex $args 0]
        if {[dict exists $Timers $token]} {
            return [list [lindex [dict get $Timers $token] 2] timer]
        }
        if {[dict exists $Thawed $token]} {
            return [list [lindex [dict get $Thawed $token] 1] timer]
        }
    }
    if {[llength $args]} { tailcall ::after info {*}$args }
    set real [::after info]
    dict for {token t} $Thawed {
        set i [lsearch -exact $real [lindex $t 0]]
        if {$i >= 0} { lset real $i $token }
    }
    return [concat [dict keys $Timers] $real]
}

proc ::tacky::clock::Unthaw {token} {
    variable Thawed
    dict unset Thawed $token
    if {![dict size $Thawed]} { Remap }
}

proc ::tacky::clock::freeze {{us ""}} {
    variable Now
    variable LastUs
    if {$us eq ""} { set us [microseconds] }
    if {![string is entier -strict $us]} {
        return -code error "tacky::clock freeze: US must be an integer, not \"$us\""
    }
    set Now $us
    set LastUs 0
    Remap
}

proc ::tacky::clock::advance {ms} {
    variable Now
    variable Timers
    if {$Now eq ""} {
        return -code error "tacky::clock advance: the clock is not frozen"
    }
    if {![string is entier -strict $ms] || $ms < 0} {
        return -code error "tacky::clock advance: MS must be a non-negative integer, not \"$ms\""
    }
    set target [expr {$Now + $ms * 1000}]
    while 1 {
        ::update
        # A timer may thaw the clock: what is left runs on real time.
        if {$Now eq ""} return
        set next [Next $target]
        if {$next eq ""} break
        lassign [dict get $Timers $next] due _ script
        dict unset Timers $next
        if {$due > $Now} { set Now $due }
        if {[catch {uplevel #0 $script} msg opts]} {
            {*}[interp bgerror {}] $msg $opts
        }
    }
    if {$target > $Now} { set Now $target }
}

# The frozen clock's timer that runs next, due at or before TARGET, or "".
proc ::tacky::clock::Next {target} {
    variable Timers
    set best ""
    dict for {token t} $Timers {
        lassign $t due seq
        if {$due > $target} continue
        if {$best eq "" || $due < $bestDue || ($due == $bestDue && $seq < $bestSeq)} {
            set best $token
            set bestDue $due
            set bestSeq $seq
        }
    }
    return $best
}

proc ::tacky::clock::shift {ms} {
    variable Now
    variable Offset
    if {![string is entier -strict $ms]} {
        return -code error "tacky::clock shift: MS must be an integer, not \"$ms\""
    }
    if {$Now ne ""} {
        set Now [expr {$Now + $ms * 1000}]
    } else {
        set Offset [expr {$Offset + $ms * 1000}]
        Remap
    }
}

proc ::tacky::clock::frozen {} {
    variable Now
    return [expr {$Now ne ""}]
}

proc ::tacky::clock::pending {} {
    variable Timers
    set rows {}
    dict for {token t} $Timers { lappend rows [list $token {*}[lrange $t 0 1]] }
    set out {}
    foreach row [lsort -integer -index 1 [lsort -integer -index 2 $rows]] {
        lappend out [lindex $row 0] [expr {[lindex $row 1] / 1000}]
    }
    return $out
}

proc ::tacky::clock::thaw {args} {
    variable Now
    variable LastUs
    variable Offset
    variable Timers
    variable Thawed
    if {$args ni {{} -drop}} {
        return -code error "tacky::clock thaw: wrong args, should be \"thaw ?-drop?\""
    }
    if {$args eq "-drop"} {
        dict for {token t} $Thawed { ::after cancel [lindex $t 0] }
        set Thawed [dict create]
    } elseif {$Now ne ""} {
        dict for {token t} $Timers {
            lassign $t due _ script
            set left [expr {max(0, ($due - $Now) / 1000)}]
            dict set Thawed $token [list \
                [::after $left [list ::tacky::clock::FireThawed $token $script]] $script]
        }
    }
    set Timers [dict create]
    set Now ""
    set LastUs 0
    set Offset 0
    Remap
}

proc ::tacky::clock::FireThawed {token script} {
    Unthaw $token
    uplevel #0 $script
}

namespace eval ::tacky::clock {
    namespace ensemble create
    Remap
}
