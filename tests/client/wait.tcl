# Every way a test blocks on the event loop, in one place.
#
# There used to be two vocabularies: tacky_await/_error/_methoderror here, on
# ::_await_* globals with no timeout at all, and ::test::helpers::waitVar/
# waitForState/waitEvents over in the integration helpers, each with its own
# timeout and its own sentinel. A missed callback on the first set hung the
# whole suite with no clue which test was stuck.
#
# The rule now: every wait has a deadline, and every timeout error names what
# it was waiting for. Wrappers differ only in what they arm before blocking.
package provide tacky::testwait 0.1

namespace eval testwait {
    variable Seq 0

    # A callback that never arrives is a stalled test, not a stalled suite.
    # Generous enough not to trip on a loaded machine.
    variable CallTimeout 10000
}

# A fresh global flag variable, so nested and concurrent waits cannot land on
# each other's done flag (the old waitForState reused one namespace variable).
proc testwait::Flag {{value 0}} {
    variable Seq
    set name [namespace current]::flag[incr Seq]
    set $name $value
    return $name
}

proc testwait::Truthy {val} {
    return [expr {$val ne "0" && $val ne ""}]
}

# The one blocking primitive: enter the event loop until $doneVar is truthy, or
# fail after $timeout ms naming $what. The caller arms whatever writes it.
#
# Falsy writes are ignored rather than ending the wait, so a variable that goes
# 0 -> 0 -> 1 is waited out instead of returning early on the first write.
proc testwait::Block {doneVar timeout what} {
    upvar #0 $doneVar done
    if {[info exists done] && [Truthy $done]} return

    set timer [after $timeout [list set $doneVar "\x00TIMEOUT"]]
    try {
        while 1 {
            vwait $doneVar
            if {[Truthy $done]} break
        }
    } finally {
        after cancel $timer
    }

    if {$done eq "\x00TIMEOUT"} {
        error "timeout after ${timeout}ms waiting for $what"
    }
}

# -- waiting on a variable --------------------------------------------------

# Block until a fully-qualified variable is truthy.
proc wait_var {varName {timeout 2000}} {
    testwait::Block $varName $timeout $varName
}

# Block until a fully-qualified variable equals a value.
proc wait_value {varName expected {timeout 6000}} {
    upvar #0 $varName target
    if {[info exists target] && $target eq $expected} return

    set flag [testwait::Flag]
    set watch [list apply {{var exp flag args} {
        if {[set $var] eq $exp} { set $flag 1 }
    }} $varName $expected $flag]

    trace add variable $varName write $watch
    try {
        testwait::Block $flag $timeout "$varName to become \"$expected\""
    } finally {
        trace remove variable $varName write $watch
        unset -nocomplain $flag
    }
}

# -- waiting on tacky events -----------------------------------------------

proc testwait::Counted {need flag spec args} {
    upvar #0 $need left
    if {![dict exists $left $spec]} return
    dict incr left $spec -1
    if {[dict get $left $spec] <= 0} { dict unset left $spec }
    if {![dict size $left]} { set $flag 1 }
}

# Block until each spec has had an event of its own, e.g.
#   wait_events {{roster <Push>} {message <Sent>}}
# A spec named twice waits for two. Two events of one spec never stand in for
# another's: counted together, an account whose catch-up tells more than one
# <CatchupDone> let a suite go on while the other's still ran.
# A <CatchupDone> has longer by default: an account new to its store reads up
# to a thousand messages the earlier suites left in the server's archive.
proc wait_events {specs {timeout ""}} {
    if {![llength $specs]} return
    if {$timeout eq ""} {
        set timeout [expr {[lsearch -index 1 $specs <CatchupDone>] >= 0 ? 40000 : 10000}]
    }

    set flag [testwait::Flag]
    # How many events each spec still needs, by its place in $specs.
    set need [testwait::Flag {}]
    # The flag name doubles as the listen tag: unique per wait, so a nested
    # wait_events cannot unlisten the outer one's specs.
    set tag [namespace tail $flag]

    foreach spec $specs { dict incr $need $spec }
    foreach spec [dict keys [set $need]] {
        tacky listen -tag $tag {*}$spec \
            [list ::testwait::Counted $need $flag $spec]
    }
    try {
        testwait::Block $flag $timeout "events: $specs"
    } on error {msg opts} {
        return -options $opts "$msg (still missing: [dict keys [set $need]])"
    } finally {
        tacky unlisten $tag
        unset -nocomplain $flag $need
    }
}

# Arm now, block later: for an event that may already have happened by the
# time the code that seems to cause it runs. After the first test of a suite
# the two accounts' subscription exists on the server, so a contact's
# presence arrives with the initial probe right after connect, before any
# subscribe/approve is sent; Prosody answers a redundant approve with the
# presence again, ejabberd with nothing, and a wait_events armed after the
# approve then times out there. Each spec has its own flag, so two events for
# one spec cannot stand in for the other's.
#   set seen [expect_events {{presence <Changed> -acc a -jid b} ...}]
#   ... connect, subscribe, approve ...
#   wait_expected $seen
proc testwait::Seen {flag args} { set $flag 1 }

proc expect_events {specs} {
    set tag [namespace tail [testwait::Flag]]
    set flags {}
    foreach spec $specs {
        set flag [testwait::Flag]
        lappend flags $flag
        tacky listen -tag $tag {*}$spec [list ::testwait::Seen $flag]
    }
    return [dict create tag $tag flags $flags specs $specs]
}

proc wait_expected {expectation {timeout 10000}} {
    set flags [dict get $expectation flags]
    try {
        foreach flag $flags spec [dict get $expectation specs] {
            testwait::Block $flag $timeout "event: $spec"
        }
    } finally {
        tacky unlisten [dict get $expectation tag]
        foreach flag $flags { unset -nocomplain $flag }
    }
}

# -- waiting on a tacky command's callback ---------------------------------

# Run a tacky command with -command, block for the result, return it. Works
# for both the synchronous and the async front ends.
proc wait_call {args} {
    set timeout $::testwait::CallTimeout
    set flag [testwait::Flag]
    set out [testwait::Flag]

    {*}$args -command [list apply {{r f res} {
        set $r $res
        set $f 1
    }} $out $flag]

    try {
        testwait::Block $flag $timeout "a reply to: $args"
        return [set $out]
    } finally {
        unset -nocomplain $flag $out
    }
}

# Same, for a command expected to fail: returns the -onerror message.
proc wait_call_error {args} {
    set timeout $::testwait::CallTimeout
    set flag [testwait::Flag]
    set out [testwait::Flag]

    {*}$args \
        -command {apply {{result} {}}} \
        -onerror [list apply {{r f msg} {
            set $r $msg
            set $f 1
        }} $out $flag]

    try {
        testwait::Block $flag $timeout "an error from: $args"
        return [set $out]
    } finally {
        unset -nocomplain $flag $out
    }
}

# The `error <MethodError>` event a failing call emits when it has a -command
# but no -onerror. wait_call_error can't see this path: it supplies -onerror,
# which takes the error to the callback instead.
proc wait_call_methoderror {args} {
    set timeout $::testwait::CallTimeout
    set flag [testwait::Flag]
    set out [testwait::Flag]

    set tag [tacky listen error <MethodError> [list apply {{r f eargs} {
        set $r $eargs
        set $f 1
    }} $out $flag]]

    {*}$args -command {apply {{result} {}}}

    try {
        testwait::Block $flag $timeout "a <MethodError> from: $args"
        return [set $out]
    } finally {
        tacky unlisten $tag
        unset -nocomplain $flag $out
    }
}
