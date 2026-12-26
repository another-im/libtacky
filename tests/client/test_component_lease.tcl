# tacky::xmpp::component::lease (tacky/xmpp/services/component/lease.tcl): the lease
# deciding which instance of a component holds its connection. The file and
# SQLite backends on a fake clock (acquire, renew, expiry, release, two
# holders racing), the lease object driven step by step (`tick`) on the same
# clock (<Acquired>, <Standby> once, renewals, <Lost> on a renew answered
# lost, on a renew too late and on a failing store, release), and a
# standby component handle under it against fakepeer.tcl's component
# listener: never dialled before <Acquired>, closed before <Lost> arrives.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::xmpp::component::lease
package require tacky::fakepeer

set ::D comp.example.test
set ::SERVER example.test
set ::SECRET s3cret
set ::DIR [makeDirectory lease]

# -- the rig ---------------------------------------------------------------------

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

# The next event of TYPE after the cursor, or "" after TIMEOUT ms.
proc next {type {timeout 3000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            set ev [lindex $::events $i]
            if {[dict get $ev type] eq $type} {
                set ::cursor [expr {$i + 1}]
                return $ev
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}
proc forget {} { set ::cursor [llength $::events] }

# Turn the event loop for MS ms.
proc settle {{ms 100}} {
    set ::settled 0
    after $ms {set ::settled 1}
    vwait ::settled
}

# The types and states of the events from FROM (the cursor by default),
# logs left out; the cursor moves to the end.
proc seen {{from ""}} {
    if {$from eq ""} { set from $::cursor }
    set out {}
    foreach ev [lrange $::events $from end] {
        switch -- [dict get $ev type] {
            log {}
            state { lappend out [dict get $ev state] }
            default { lappend out [dict get $ev type] }
        }
    }
    forget
    return $out
}

proc logs {level} {
    set out {}
    foreach ev $::events {
        if {[dict get $ev type] eq "log" && [dict get $ev level] eq $level} {
            lappend out [dict get $ev text]
        }
    }
    return $out
}

proc mk {args} {
    set ::events {}
    set ::cursor 0
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set secret $::SECRET
    if {[dict exists $args -secret]} { set secret [dict get $args -secret]; dict unset args -secret }
    set ::H [tacky::xmpp::component new -domain $::D -secret $secret -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50} {*}$args]
    return $::H
}

# A component that is ready, with what came before forgotten.
proc up {args} {
    mk {*}$args
    tacky::xmpp::component connect $::H
    if {[next ready] eq ""} { error "the component never became ready" }
    peer wait ready 2000
    peer forget
    forget
    return $::H
}

# Turn the event loop until the peer has seen N footers, or MS ms went by.
proc footers {n {ms 2000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[peer footers] < $n && [clock milliseconds] < $end} { settle 20 }
    return [peer footers]
}

# -- the fake clock and the backends ----------------------------------------------

set ::NOW 1000000
proc now {} { return $::NOW }
proc advance {ms} { incr ::NOW $ms }

set ::FN 0
# A fresh store of KIND (file or sqlite) and a backend command for it; a
# second `backend KIND SAME` is another instance's backend on the same store.
proc store {kind} {
    set path [file join $::DIR lease[incr ::FN].$kind]
    file delete -force $path $path.lock
    return $path
}
proc backend {kind path} {
    set b [tacky::xmpp::component::lease $kind $path -clock now]
    lappend ::backends $b
    return $b
}

# A case may set ::hook to take the events itself.
set ::hook ""
proc onLease {l ev info} {
    if {$::hook ne ""} { tailcall {*}$::hook $l $ev $info }
    lappend ::levents [list $l $ev [dict get $info holder] [dict getdef $info reason ""]]
}
# Deliver what is queued.
proc flush {} { settle 0 }
proc lev {} {
    flush
    set out [lmap e $::levents { lrange $e 1 2 }]
    set ::levents {}
    return $out
}
# One step of lease L, and its events delivered (so that the order of two
# leases' events is the order of their steps).
proc step {l} {
    tacky::xmpp::component::lease tick $l
    flush
}
proc mklease {b holder args} {
    set l [tacky::xmpp::component::lease new -backend $b -holder $holder -command onLease \
        -ttl 3000 -renew 1000 -clock now {*}$args]
    lappend ::leases $l
    return $l
}

proc cleanup {} {
    foreach l $::leases { catch {tacky::xmpp::component::lease destroy $l} }
    foreach b $::backends { catch {{*}$b close} }
    set ::leases {}
    set ::backends {}
    set ::levents {}
    set ::hook ""
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
    set ::H ""
}
set ::leases {}
set ::backends {}
set ::levents {}
set ::H ""
set common {-cleanup cleanup}

# -- new -----------------------------------------------------------------------------

test lease-new-checks-its-options {new wants a backend and a command, a ttl at least three times the renew, positive numbers, a boolean -warm, a real handle, and no unknown option} -body {
    set out {}
    foreach a {
        {-command c}
        {-backend b}
        {-backend b -command c -ttl 2999 -renew 1000}
        {-backend b -command c -renew 0}
        {-backend b -command c -poll x}
        {-backend b -command c -warm maybe}
        {-backend b -command c -bogus 1}
        {-backend b -command c -handle tackycomponent999999}
    } {
        catch {tacky::xmpp::component::lease new {*}$a} e
        lappend out $e
    }
    set out
} -result {{-backend is required} {-command is required} {-ttl must be at least three times -renew (2999 < 3 * 1000)} {-renew: expected a positive integer but got "0"} {-poll: expected a positive integer but got "x"} {-warm: expected boolean value but got "maybe"} {unknown option -bogus} {no such component: tackycomponent999999}}

test lease-new-is-idle-until-start-and-names-a-holder {a new lease does nothing until start; without -holder it names one of host, pid and random hex} {*}$common -body {
    set b [backend file [store file]]
    set l [tacky::xmpp::component::lease new -backend $b -command onLease]
    lappend ::leases $l
    settle 50
    set st [tacky::xmpp::component::lease status $l]
    list [dict get $st state] [regexp {^.+:[0-9]+:[0-9a-f]{16}$} [dict get $st holder]] [lev]
} -result {idle 1 {}}

test lease-sqlite-refuses-a-table-that-is-no-identifier {the table name goes into SQL text, so only an identifier is taken} -body {
    catch {tacky::xmpp::component::lease sqlite [store sqlite] -table {x; DROP TABLE y}} e
    set e
} -result {-table must be an SQL identifier, not "x; DROP TABLE y"}

# -- the backends ------------------------------------------------------------------------

foreach kind {file sqlite} {
    test lease-$kind-acquire-renew-and-expiry {$kind: the first holder acquires, another is told held, the holder acquires its own again and renews; past its ttl a renew is lost and the other acquires} {*}$common -body {
        set p [store $kind]
        set a [backend $kind $p]
        set b [backend $kind $p]
        set out [list [{*}$a acquire A 3000] [{*}$b acquire B 3000] [{*}$a acquire A 3000]]
        advance 2000
        lappend out [{*}$a renew A 3000] [{*}$b acquire B 3000]
        advance 3000
        lappend out [{*}$a renew A 3000] [{*}$b acquire B 3000] [{*}$a acquire A 3000] [{*}$b renew B 3000]
    } -result {ok held ok ok held lost ok held ok}

    test lease-$kind-release-hands-it-over-at-once {$kind: a release by the holder lets the other acquire before the expiry; a release by a non-holder changes nothing} {*}$common -body {
        set p [store $kind]
        set a [backend $kind $p]
        set b [backend $kind $p]
        set out [list [{*}$a acquire A 3000]]
        {*}$b release B
        lappend out [{*}$b acquire B 3000]
        {*}$a release A
        lappend out [{*}$b acquire B 3000] [{*}$a renew A 3000]
    } -result {ok held ok lost}

    test lease-$kind-two-holders-racing-on-an-expired-lease-one-wins {$kind: after the holder's expiry two contenders acquiring at the same instant get one ok and one held, whichever asks first} {*}$common -body {
        set p [store $kind]
        set a [backend $kind $p]
        set b [backend $kind $p]
        set c [backend $kind $p]
        {*}$a acquire A 3000
        advance 3001
        list [{*}$b acquire B 3000] [{*}$c acquire C 3000] [{*}$c acquire C 3000] [{*}$b renew B 3000]
    } -result {ok held held ok}
}

test lease-file-a-stale-lock-is-broken {a lock file left by a holder that died more than 10 s ago does not block the store} {*}$common -body {
    set p [store file]
    close [open $p.lock w]
    file mtime $p.lock [expr {[clock seconds] - 60}]
    set a [backend file $p]
    list [{*}$a acquire A 3000] [file exists $p.lock]
} -result {ok 0}

test lease-file-processes-breaking-one-stale-lock-hold-it-one-at-a-time {four processes that find the same dead holder's lock at once each break it and take the lock, but never two of them hold it together: the first to claim the dead lock breaks it, the others wait for the lock it then takes} -setup {
    set p [store file]
    set ch [open $p.lock w]; puts $ch dead; close $ch
    file mtime $p.lock [expr {[clock seconds] - 60}]
    set start [expr {[clock milliseconds] + 1000}]
    set child [makeFile [subst -nocommands {
        set auto_path [list $::auto_path]
        package require tacky::xmpp::component::lease
        while {[clock milliseconds] < $start} {}
        set out {}
        for {set i 0} {\$i < 4} {incr i} {
            set l [::tacky::xmpp::component::lease::Lock [list $p]]
            if {[catch {close [open [list $p.owner] {WRONLY CREAT EXCL}]}]} { lappend out overlap }
            after 20
            file delete [list $p.owner]
            ::tacky::xmpp::component::lease::Unlock \$l
            lappend out ok
        }
        puts \$out
    }] lease-race.tcl]
} -body {
    set chans [lmap i {1 2 3 4} { open |[list [info nameofexecutable] $child 2>@1] r }]
    set out [lmap ch $chans { string trim [read $ch] }]
    foreach ch $chans { catch {close $ch} }
    list [lsort -unique [concat {*}$out]] [llength [concat {*}$out]] [file exists $p.lock] \
        [llength [glob -nocomplain $p.lock.*]]
} -cleanup {
    removeFile lease-race.tcl
} -result {ok 16 0 0}

# Two breakers of one dead lock, interleaved by hand: between our look at
# its age and our break, the other broke it and took the lock anew (a
# tacky::clock in the lease's namespace runs the other's turn).
test lease-file-a-breaker-never-breaks-the-lock-another-took-meanwhile {a stale lock that another process broke and took again while we judged it stays the other's: we do not take it, and the other's lock is still there with its token} -setup {
    set p [store file]
    set ch [open $p.lock w]; puts -nonewline $ch dead; close $ch
    file mtime $p.lock [expr {[clock seconds] - 60}]
    set ::turn [list apply {{lock} {
        ::file delete $lock
        set ch [open $lock {WRONLY CREAT EXCL}]; puts -nonewline $ch other; close $ch
    }} $p.lock]
    namespace eval ::tacky::xmpp::component::lease::tacky {}
    proc ::tacky::xmpp::component::lease::tacky::clock {args} {
        if {[lindex $args 0] eq "seconds" && $::turn ne ""} {
            set t $::turn
            set ::turn ""
            {*}$t
        }
        ::tacky::clock {*}$args
    }
} -body {
    set took [expr {![catch {::tacky::xmpp::component::lease::Lock $p}]}]
    set ch [open $p.lock r]; set held [read $ch]; close $ch
    list $took $held [llength [glob -nocomplain $p.lock.*]]
} -cleanup {
    namespace delete ::tacky::xmpp::component::lease::tacky
    file delete -force $p.lock
} -result {0 other 0}

test lease-file-a-garbled-file-is-no-holder {a lease file that does not read as holder and expiry is taken as free} {*}$common -body {
    set p [store file]
    set ch [open $p w]; puts $ch "\{ not a list"; close $ch
    set a [backend file $p]
    {*}$a acquire A 3000
} -result ok

# -- the lease object -------------------------------------------------------------------

foreach kind {file sqlite} {
    test lease-$kind-the-first-to-step-acquires-the-other-stands-by-once {$kind: two instances started on one store: the first to step is told <Acquired>, the other <Standby>, once however often it polls} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        set lb [mklease [backend $kind $p] B]
        tacky::xmpp::component::lease start $la
        tacky::xmpp::component::lease start $lb
        step $la
        step $lb
        step $lb
        list [lev] [dict get [tacky::xmpp::component::lease status $la] state] \
            [dict get [tacky::xmpp::component::lease status $lb] state]
    } -result {{{<Acquired> A} {<Standby> B}} active standby}

    test lease-$kind-a-renewing-holder-keeps-it {$kind: the holder renewing every renew keeps the lease well past its ttl and the standby never wins} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        set lb [mklease [backend $kind $p] B]
        tacky::xmpp::component::lease start $la
        tacky::xmpp::component::lease start $lb
        step $la
        for {set i 0} {$i < 10} {incr i} {
            advance 1000
            step $la
            step $lb
        }
        list [lev] [dict get [tacky::xmpp::component::lease status $la] state] \
            [dict get [tacky::xmpp::component::lease status $la] confirmed]
    } -result {{{<Acquired> A} {<Standby> B}} active 0}

    test lease-$kind-a-stalled-holder-loses-it-and-the-standby-takes-over {$kind: a holder that does not step for longer than its ttl finds itself late at its next step and is <Lost>, the standby having acquired the expired lease; the old holder then stands by} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        set lb [mklease [backend $kind $p] B]
        tacky::xmpp::component::lease start $la
        tacky::xmpp::component::lease start $lb
        step $la
        step $lb
        advance 3001
        step $lb
        step $la
        step $la
        set ev [lev]
        list $ev [string match "no renew confirmed for * ms" [lindex $::lastReason 0]] \
            [dict get [tacky::xmpp::component::lease status $la] state] \
            [dict get [tacky::xmpp::component::lease status $lb] state]
    } -setup {
        set ::lastReason {}
        set ::hook [list apply {{l ev info} {
            lappend ::levents [list $l $ev [dict get $info holder]]
            if {$ev eq "<Lost>"} { lappend ::lastReason [dict get $info reason] }
        }}]
    } -result {{{<Acquired> A} {<Standby> B} {<Acquired> B} {<Lost> A} {<Standby> A}} 1 standby active}

    test lease-$kind-late-by-half-the-ttl-gives-up-and-releases {$kind: a holder whose renew is late by more than ttl/2 gives the lease up at its next step, before it expires, and releases it so the standby wins at once} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        set lb [mklease [backend $kind $p] B]
        tacky::xmpp::component::lease start $la
        tacky::xmpp::component::lease start $lb
        step $la
        step $lb
        advance 2501
        step $la
        step $lb
        list [lev] [dict get [tacky::xmpp::component::lease status $lb] state]
    } -result {{{<Acquired> A} {<Standby> B} {<Lost> A} {<Acquired> B}} active}

    test lease-$kind-a-renew-answered-lost-is-lost {$kind: when the store says the lease is another's at a renew, the holder is <Lost> at once with that reason} {*}$common -body {
        set p [store $kind]
        set ba [backend $kind $p]
        set la [mklease $ba A]
        tacky::xmpp::component::lease start $la
        step $la
        {*}$ba release A
        {*}[backend $kind $p] acquire B 3000
        advance 1000
        step $la
        flush
        list [lmap e $::levents {lindex $e 1}] [lindex $::levents end 3] \
            [dict get [tacky::xmpp::component::lease status $la] state]
    } -result {{<Acquired> <Lost>} {the lease expired or was taken} standby}

    test lease-$kind-release-gives-it-up-and-stops {$kind: release by the holder is <Lost> released, stops its polling, and the standby acquires at its next step} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        set lb [mklease [backend $kind $p] B]
        tacky::xmpp::component::lease start $la
        tacky::xmpp::component::lease start $lb
        step $la
        step $lb
        tacky::xmpp::component::lease release $la
        flush
        step $lb
        step $la
        flush
        list [lmap e $::levents {lrange $e 1 3}] [dict get [tacky::xmpp::component::lease status $la] state]
    } -result {{{<Acquired> A {}} {<Standby> B {}} {<Lost> A released} {<Acquired> B {}}} idle}

    test lease-$kind-destroy-of-the-holder-releases-it {$kind: destroying the active lease releases the row so another acquires before the expiry} {*}$common -body {
        set p [store $kind]
        set la [mklease [backend $kind $p] A]
        tacky::xmpp::component::lease start $la
        step $la
        tacky::xmpp::component::lease destroy $la
        {*}[backend $kind $p] acquire B 3000
    } -result ok
}

test lease-a-failing-store-is-retried-then-lost-past-half-the-ttl {a renew that throws is kept as last_error and stepped again soon; once the renew is late by more than ttl/2 the holder is <Lost>} {*}$common -body {
    set ::broken 0
    set inner [backend file [store file]]
    proc flaky {inner op args} {
        if {$::broken && $op ne "release"} { error "the store is unreachable" }
        tailcall {*}$inner $op {*}$args
    }
    set l [mklease [list flaky $inner] A]
    tacky::xmpp::component::lease start $l
    step $l
    set ::broken 1
    advance 1000
    step $l
    set mid [tacky::xmpp::component::lease status $l]
    set timer [::tacky::xmpp::component::lease::G $l timer]
    advance 1500
    step $l
    set still [dict get [tacky::xmpp::component::lease status $l] state]
    advance 100
    step $l
    list [dict get $mid state] [dict get $mid last_error] [expr {$timer ne ""}] $still \
        [lmap e [lev] {lindex $e 0}] [dict get [tacky::xmpp::component::lease status $l] state]
} -result {active {the store is unreachable} 1 active {<Acquired> <Lost>} standby}

test lease-a-standby-on-a-failing-store-keeps-polling {an acquire that throws leaves the lease standby with last_error and no event} {*}$common -body {
    set l [mklease [list apply {{args} { error "no store" }}] A]
    tacky::xmpp::component::lease start $l
    step $l
    set st [tacky::xmpp::component::lease status $l]
    list [dict get $st state] [dict get $st last_error] [lev] [expr {[::tacky::xmpp::component::lease::G $l timer] ne ""}]
} -result {standby {no store} {} 1}

# A backend that records each operation it is asked (into ::ops) and
# forwards it to B.
proc recording {b op args} {
    lappend ::ops $op
    set ::opsTick 1
    tailcall {*}$b $op {*}$args
}
# Turn the event loop until ::ops has N entries, or MS ms went by.
proc ops {n {ms 5000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[llength $::ops] < $n && [clock milliseconds] < $end} {
        set tid [after 20 {set ::opsTick 0}]
        vwait ::opsTick
        after cancel $tid
    }
    return [lrange $::ops 0 [expr {$n - 1}]]
}

test lease-the-timers-step-on-their-own {started on the real clock, a lease acquires and keeps renewing from the event loop without any tick} {*}$common -body {
    # Waits for the renews themselves rather than measuring wall time, and
    # the ttl is long enough that a slow scheduler cannot make one late.
    set ::ops {}
    set b [tacky::xmpp::component::lease file [store file]]
    lappend ::backends $b
    set l [tacky::xmpp::component::lease new -backend [list recording $b] -holder A \
        -command onLease -ttl 60000 -renew 30]
    lappend ::leases $l
    tacky::xmpp::component::lease start $l
    set seen [ops 3]
    list $seen [lev] [dict get [tacky::xmpp::component::lease status $l] state]
} -result {{acquire renew renew} {{<Acquired> A}} active}

test lease-destroy-leaves-no-timer {destroy cancels the lease's step and event timers} {*}$common -body {
    set l [mklease [backend file [store file]] A]
    tacky::xmpp::component::lease start $l
    step $l
    tacky::xmpp::component::lease destroy $l
    set left {}
    foreach a [tacky::clock after info] {
        if {[string match "*lease::* $l*" [lindex [tacky::clock after info $a] 0]]} { lappend left $a }
    }
    list $left [catch {tacky::xmpp::component::lease status $l} e] [expr {$e eq "no such lease: $l"}]
} -result {{} 1 1}

# -- with a component handle -------------------------------------------------------------

test lease-a-standby-handle-never-dials-until-acquired {a standby component under a lease that another instance holds stays standby and the server sees no connection; once the holder releases, the next step acquires and the handle connects and is ready} {*}$common -body {
    set p [store sqlite]
    {*}[backend sqlite $p] acquire OTHER 3000
    mk -standby 1
    set l [mklease [backend sqlite $p] A -handle $::H]
    tacky::xmpp::component::lease start $l
    step $l
    settle 300
    set before [list [peer wait connected 0] [dict get [tacky::xmpp::component status $::H] state] [lev]]
    {*}[lindex $::backends 0] release OTHER
    step $l
    list $before [expr {[next ready] ne ""}] [lev]
} -result {{{} standby {{<Standby> A}}} 1 {{<Acquired> A}}}

test lease-the-handle-is-closed-before-lost-is-delivered {when the lease is lost the handle is closed in the same step, so the host's <Lost> callback already sees it standby, and the server sees the stream end} {*}$common -body {
    set p [store file]
    mk -standby 1
    set l [mklease [backend file $p] A -handle $::H]
    set ::hook [list apply {{l ev info} {
        lappend ::levents [list $ev [dict get [tacky::xmpp::component status $::H] state]]
    }}]
    tacky::xmpp::component::lease start $l
    step $l
    next ready
    peer forget
    advance 2501
    step $l
    set right [dict get [tacky::xmpp::component status $::H] state]
    flush
    list $right [lindex $::levents end] [expr {[footers 1] >= 1}]
} -result {standby {<Lost> standby} 1}

test lease-warm-puts-the-handle-warming-before-it-connects {under -warm 1 the handle is warming when it connects on <Acquired>} {*}$common -body {
    mk -standby 1
    set l [mklease [backend file [store file]] A -handle $::H -warm 1]
    tacky::xmpp::component::lease start $l
    step $l
    list [tacky::xmpp::component warming $::H] [expr {[next ready] ne ""}]
} -result {1 1}
