# The process's clock (tacky/core/clock.tcl, `tacky::clock`): real time by
# default and mapped straight onto `clock` and `after`; frozen, it moves
# only by advance and shift, runs its timers in the order they fall due,
# keeps `microseconds` rising, and hands what is left to the real loop when thawed.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::clock

namespace eval ::tt { variable log {} }
proc ::tt::note {args} { lappend ::tt::log $args }
proc ::tt::reset {} { tacky::clock thaw -drop; set ::tt::log {} }

set ::tt::common {-setup ::tt::reset -cleanup ::tt::reset}

test clock-real-time-reads-the-real-clock \
    {unfrozen, milliseconds, microseconds and seconds are the real clock's readings} \
    {*}$::tt::common -body {
        set before [clock microseconds]
        set us [tacky::clock microseconds]
        set ms [tacky::clock milliseconds]
        set s [tacky::clock seconds]
        set after [clock microseconds]
        list [expr {$us >= $before && $us <= $after}] \
            [expr {$ms >= $before / 1000 && $ms <= $after / 1000}] \
            [expr {abs($s - $after / 1000000) <= 1}] [tacky::clock frozen]
    } -result {1 1 1 0}

test clock-real-time-maps-straight-onto-clock-and-after \
    {unfrozen with no offset the ensemble calls clock and after themselves, no proc between} \
    {*}$::tt::common -body {
        set map [namespace ensemble configure ::tacky::clock -map]
        list [dict get $map microseconds] [dict get $map after] [dict get $map format]
    } -result {{::clock microseconds} ::after {::clock format}}

test clock-real-timers-run-on-the-event-loop \
    {unfrozen, after runs its script on the real loop and after cancel stops one} \
    {*}$::tt::common -body {
        set a [tacky::clock after 1 ::tt::note a]
        set b [tacky::clock after 1 ::tt::note b]
        tacky::clock after cancel $b
        set ::tt::done 0
        after 30 {set ::tt::done 1}
        vwait ::tt::done
        set ::tt::log
    } -result {a}

test clock-frozen-stands-still \
    {frozen at a time, ms and s answer it whatever the real clock does} \
    {*}$::tt::common -body {
        tacky::clock freeze 5000000000
        after 5
        list [tacky::clock milliseconds] [tacky::clock seconds] [tacky::clock frozen]
    } -result {5000000 5000 1}

test clock-frozen-microseconds-keep-rising-in-one-instant \
    {two microseconds readings in one frozen instant differ, so stamps taken then still order} \
    {*}$::tt::common -body {
        tacky::clock freeze 1000
        set a [tacky::clock microseconds]
        set b [tacky::clock microseconds]
        set c [tacky::clock microseconds]
        tacky::clock advance 1
        list $a $b $c [tacky::clock microseconds]
    } -result {1000 1001 1002 2000}

test clock-freeze-without-a-time-starts-at-the-real-time \
    {freeze with no argument stops the clock at the real time now} \
    {*}$::tt::common -body {
        set before [clock microseconds]
        tacky::clock freeze
        set at [tacky::clock microseconds]
        expr {$at >= $before && $at <= [clock microseconds]}
    } -result {1}

test clock-advance-runs-what-falls-due-in-order \
    {advance runs the timers due within it in their order, each at its own time, and leaves the rest} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 300 {::tt::note c [tacky::clock milliseconds]}
        tacky::clock after 100 {::tt::note a [tacky::clock milliseconds]}
        tacky::clock after 200 {::tt::note b [tacky::clock milliseconds]}
        tacky::clock after 900 {::tt::note late}
        tacky::clock advance 500
        list $::tt::log [tacky::clock milliseconds] [lindex [tacky::clock pending] 1]
    } -result {{{a 100} {b 200} {c 300}} 500 900}

test clock-advance-runs-equal-times-in-the-order-set \
    {two timers due at the same time run in the order they were set} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        foreach n {1 2 3} { tacky::clock after 50 ::tt::note $n }
        tacky::clock advance 50
        set ::tt::log
    } -result {1 2 3}

test clock-advance-runs-a-timer-set-by-a-timer \
    {a timer a fired timer sets within the advance runs in the same advance} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 100 {
            ::tt::note first [tacky::clock milliseconds]
            tacky::clock after 100 {::tt::note second [tacky::clock milliseconds]}
        }
        tacky::clock advance 250
        set ::tt::log
    } -result {{first 100} {second 200}}

test clock-advance-runs-idle-work-between-timers \
    {idle work a timer queues runs before the next timer, as on the real loop} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 10 { tacky::clock after idle ::tt::note idle }
        tacky::clock after 20 ::tt::note second
        tacky::clock advance 20
        set ::tt::log
    } -result {idle second}

test clock-frozen-cancel-stops-a-timer \
    {after cancel takes a frozen timer back} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        set t [tacky::clock after 10 ::tt::note no]
        tacky::clock after cancel $t
        tacky::clock after cancel $t
        tacky::clock advance 20
        list $::tt::log [tacky::clock pending]
    } -result {{} {}}

test clock-frozen-zero-delay-stays-on-the-real-loop \
    {after 0 and after idle are the real loop's while frozen: update runs them, not advance} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 0 ::tt::note zero
        tacky::clock after idle ::tt::note idle
        set pending [tacky::clock pending]
        update
        list $pending $::tt::log
    } -result {{} {zero idle}}

test clock-an-error-in-a-frozen-timer-goes-to-bgerror \
    {a frozen timer's error reaches bgerror and the timers after it still run} \
    {*}$::tt::common -body {
        set saved [interp bgerror {}]
        interp bgerror {} {apply {{msg opts} { ::tt::note error $msg }}}
        try {
            tacky::clock freeze 0
            tacky::clock after 10 {error boom}
            tacky::clock after 20 ::tt::note after
            tacky::clock advance 20
        } finally {
            interp bgerror {} $saved
        }
        set ::tt::log
    } -result {{error boom} after}

test clock-shift-moves-a-frozen-clock-without-running-anything \
    {shift moves the frozen clock and runs no timer; the next advance runs what is now due} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 100 ::tt::note due
        tacky::clock shift 500
        set during [list [tacky::clock milliseconds] $::tt::log]
        tacky::clock advance 0
        list $during $::tt::log
    } -result {{500 {}} due}

test clock-shift-on-real-time-is-an-offset \
    {unfrozen, shift adds an offset to every reading; thaw takes it off} \
    {*}$::tt::common -body {
        tacky::clock shift 3600000
        set ahead [expr {[tacky::clock milliseconds] - [clock milliseconds]}]
        set aheadS [expr {[tacky::clock seconds] - [clock seconds]}]
        tacky::clock thaw
        set back [expr {[tacky::clock milliseconds] - [clock milliseconds]}]
        list [expr {$ahead >= 3599990 && $ahead <= 3600010}] \
            [expr {$aheadS >= 3599 && $aheadS <= 3601}] [expr {abs($back) <= 10}]
    } -result {1 1 1}

test clock-advance-is-refused-on-real-time \
    {advance on a clock that is not frozen is an error} \
    {*}$::tt::common -body {
        list [catch {tacky::clock advance 10} msg] $msg
    } -result {1 {tacky::clock advance: the clock is not frozen}}

test clock-thaw-hands-waiting-timers-to-the-real-loop \
    {thaw starts each waiting timer on the real loop with what was left of its delay, and its token still cancels it} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 10 ::tt::note kept
        set gone [tacky::clock after 10 ::tt::note gone]
        set never [tacky::clock after 100000 ::tt::note never]
        tacky::clock advance 5
        tacky::clock thaw
        tacky::clock after cancel $gone
        tacky::clock after cancel $never
        set ::tt::done 0
        after 60 {set ::tt::done 1}
        vwait ::tt::done
        list $::tt::log [dict get [namespace ensemble configure ::tacky::clock -map] after]
    } -result {kept ::after}

test clock-thaw-drop-drops-every-timer-not-yet-run \
    {thaw -drop runs none of the frozen timers nor those an earlier thaw handed over} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 5 ::tt::note handed
        tacky::clock thaw
        tacky::clock freeze 0
        tacky::clock after 5 ::tt::note waiting
        tacky::clock thaw -drop
        set ::tt::done 0
        after 30 {set ::tt::done 1}
        vwait ::tt::done
        list $::tt::log [tacky::clock pending] [dict get [namespace ensemble configure ::tacky::clock -map] after]
    } -result {{} {} ::after}

test clock-after-info-names-frozen-timers \
    {after info lists the frozen timers with the real ones and gives a frozen timer's script; one run or cancelled is gone} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        set a [tacky::clock after 10 ::tt::note a]
        set b [tacky::clock after 20 ::tt::note b]
        set real [tacky::clock after 100000 ::tt::note real]
        tacky::clock after cancel $real
        set listed [expr {$a in [tacky::clock after info] && $b in [tacky::clock after info]}]
        set info [tacky::clock after info $a]
        tacky::clock advance 10
        tacky::clock after cancel $b
        list $listed $info [lsearch -inline -glob [tacky::clock after info] tacky::clock#*]
    } -result {1 {{::tt::note a} timer} {}}

test clock-after-cancel-by-script-takes-a-frozen-timer \
    {after cancel with a script takes the frozen timer that runs it, as Tcl's does} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        tacky::clock after 10 [list ::tt::note one]
        tacky::clock after 10 [list ::tt::note two]
        tacky::clock after cancel [list ::tt::note one]
        tacky::clock advance 10
        set ::tt::log
    } -result {two}

test clock-thawed-timers-stay-known-by-their-tokens \
    {after a thaw, after info and cancel by script still find a handed-over timer under its token} \
    {*}$::tt::common -body {
        tacky::clock freeze 0
        set t [tacky::clock after 100000 [list ::tt::note late]]
        tacky::clock thaw
        set seen [list [expr {$t in [tacky::clock after info]}] [tacky::clock after info $t]]
        tacky::clock after cancel [list ::tt::note late]
        lappend seen [expr {$t in [tacky::clock after info]}] \
            [dict get [namespace ensemble configure ::tacky::clock -map] after]
    } -result {1 {{::tt::note late} timer} 0 ::after}
