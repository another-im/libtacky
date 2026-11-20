# driver.tcl - the package `tacky::driver`: backend driven in-process from a
# Tcl program: the global `tacky` object every backend module emits through,
# and the event routing and callback tokens a caller's -command and listen
# go through. The test suites and the
# reference Tk client (examples/tacky-tk) use it; a real host speaks the JSON
# contract (tacky/core/wire.tcl) instead.
#
#   tacky_base   Pub/sub event bus + callback token plumbing. A subclass
#                provides _send and a constructor.
#   tacky_driver   backend in this interpreter.
#
# The package was `tackydriver` (this file tackydriver.tcl) until 2026-10-07.
# Named libtacky, after the repository, before that, with a front end
# for backend in a Tcl thread beside this one; that went with the Thread package.
#
# Event flow:
#   Backend fires:  tacky emit $module $event ...
#   GUI side:       emit → dispatch → matching _listeners entries
#
# Callback flow:
#   GUI calls:      tacky $module $method -command $cmd -tag $tag
#   unknown:        stores $cmd in Callbacks(token), replaces -command with
#                     {tacky emit callback <Result> -token $token -result}
#   _send:          delivers rewritten command to backend
#   Backend:        executes method, on success calls the rewritten -command
#                     → tacky emit callback <Result> -token N -result $data
#   GUI emit:       sees module "callback", calls _callback
#   _callback:      looks up token in Callbacks, removes entry, invokes
#                   the original command with the result.  One-shot: no
#                   dead listener accumulation.
#
# Cancellation:
#   tacky unlisten $tag  →  removes _listeners entries,
#                            then purges Callbacks entries tagged $tag.
#
#   tacky_init ?OPTION VALUE ..?        ::tacky, a tacky_driver over a new backend
#                                       (tacky_type's options), and backend's
#                                       background-error reporter
#   tacky MODULE METHOD ?-opt v ..? ?-command CMD? ?-tag TAG?
#                                       a backend call; CMD gets the result once
#   tacky listen ?-tag TAG? MODULE <Event> ?-field VALUE ..? CMD   -> TAG
#   tacky observe ?-tag TAG? MODULE <Event> ?-field VALUE ..? CMD  -> TAG
#                                       listen, then the module's current value
#                                       as a first event (its `pull`)
#   tacky unlisten TAG                  drop TAG's listeners and pending callbacks
#   tacky listening TAG                 -> 1 while TAG has either
#   tacky emit MODULE <Event> ?-key value ..?   what backend's modules emit through
#   tacky log LEVEL ARGS | tacky log METHOD ?-opt v?   jlog, by level or method

package provide tacky::driver 0.1

oo::class create tacky_base {
    variable _listeners ;# dict: {module event} → list of {tag filters command}
    variable TagCounter
    variable TokenCounter 0
    variable Callbacks ;# dict: token → {tag command}

    constructor {} {
        set _listeners [dict create]
        set TagCounter 0
        set Callbacks [dict create]
    }

    # listen ?-tag $tag? module event ?-field $value ...? $command
    method listen args {
        set eventIdx [lsearch -glob $args <*>]
        set event [lindex $args $eventIdx]
        set module [lindex $args [expr {$eventIdx - 1}]]
        set command [lindex $args end]
        set filters [lrange $args [expr {$eventIdx + 1}] end-1]
        set tagIdx [lsearch -exact $args -tag]
        if {$tagIdx >= 0} {
            set tag [lindex $args [expr {$tagIdx + 1}]]
        } else {
            set tag [incr TagCounter]
        }
        set key [list $module $event]
        dict lappend _listeners $key [list $tag $filters $command]
        return $tag
    }

    # observe ?-tag $tag? module event ?-field $value ...? $command
    #
    # State-bearing counterpart of listen: registers the listener, then calls
    # the module's `pull` method as `pull -event <Event> ?-field $v ...?`,
    # which re-emits the event with the current value. The synthesized
    # "initial" event flows through dispatch like any subsequent change,
    # so callers get one uniform callback for both. Modules with multiple
    # pullable events dispatch on the -event arg.
    method observe args {
        set tag [my listen {*}$args]
        set eventIdx [lsearch -glob $args <*>]
        set module [lindex $args [expr {$eventIdx - 1}]]
        set event [lindex $args $eventIdx]
        set filters [lrange $args [expr {$eventIdx + 1}] end-1]
        my $module pull -event $event {*}$filters
        return $tag
    }

    # Remove persistent listeners and pending callbacks for $tag.
    method unlisten {tag} {
        dict for {key entries} $_listeners {
            set filtered {}
            foreach entry $entries {
                if {[lindex $entry 0] ne $tag} {
                    lappend filtered $entry
                }
            }
            if {[llength $filtered] == 0} {
                dict unset _listeners $key
            } else {
                dict set _listeners $key $filtered
            }
        }
        dict for {token entry} $Callbacks {
            if {[lindex $entry 0] eq $tag} {
                dict unset Callbacks $token
            }
        }
    }

    # Are we listening check for $tag callbacks or events
    method listening {tag} {
        dict for {_key entries} $_listeners {
            foreach entry $entries {
                if {[lindex $entry 0] eq $tag} { return 1 }
            }
        }
        dict for {_token entry} $Callbacks {
            if {[lindex $entry 0] eq $tag} { return 1 }
        }
        return 0
    }

    method dispatch {module event argsL} {
        set key [list $module $event]
        if {![dict exists $_listeners $key]} return
        foreach entry [dict get $_listeners $key] {
            lassign $entry _tag filters cmd
            set match 1
            foreach {field value} $filters {
                set idx [lsearch -exact $argsL $field]
                if {$idx < 0 || [lindex $argsL [expr {$idx + 1}]] ne $value} {
                    set match 0
                    break
                }
            }
            if {$match} {
                # A throw would skip the listeners behind it and, in direct
                # mode, surface as the emitting method's own error.
                if {[catch {{*}$cmd $argsL} res opts]} {
                    after idle [list return -options $opts $res]
                }
            }
        }
    }

    # Route incoming messages: "callback" module → one-shot _callback,
    # everything else → normal listener dispatch.
    method emit {module event args} {
        if {$module eq "callback"} {
            my _callback $event {*}$args
        } else {
            my dispatch $module $event $args
        }
    }

    # Allocate a one-shot callback token holding $entry, whose first element
    # must be the tag: unlisten and listening match on it.
    method TokenNew {entry} {
        set token [incr TokenCounter]
        dict set Callbacks $token $entry
        return $token
    }

    # Pop a token's entry, or "" if it is unknown: already fired, or cancelled
    # by unlisten.
    method TokenPop {token} {
        if {![dict exists $Callbacks $token]} { return "" }
        set entry [dict get $Callbacks $token]
        dict unset Callbacks $token
        return $entry
    }

    # Look up token, remove entry (one-shot), invoke original command.
    # Silently ignores unknown tokens (callback was cancelled).
    method _callback {event args} {
        set entry [my TokenPop [dict get $args -token]]
        if {$entry eq ""} return
        lassign $entry _tag cmd err
        set run [expr {$event eq "<Error>" ? $err : $cmd}]
        if {$run eq ""} return
        # In direct mode this runs on the emitting method's stack, so a throwing
        # -command would come back as that method's error and fire -onerror too.
        if {[catch {{*}$run [dict get $args -result]} res opts]} {
            after idle [list return -options $opts $res]
        }
    }

    # tacky log <level> <text> ?-opt v?  sugar for `write`, auto-capturing
    #                                    -obj and -acc from the caller's scope
    # tacky log <method> ?-opt v?        the rest of the module
    #
    # Naming a method `log` shadows the module for `unknown`, so this routes
    # both. No method is named after a level, which makes the first word enough
    # to tell them apart. "none" counts as a level here so a caller passing a
    # configured one reaches write, which drops it, instead of dispatching a
    # method that doesn't exist.
    method log {args} {
        set first [lindex $args 0]
        # Must match jlog_type's LEVELS.
        if {$first ni {verbose debug info warning error fatal none}} {
            # Not _send: only unknown allocates the callback token, and
            # get_level is useless without one.
            tailcall my unknown log {*}$args
        }
        array set opts [lrange $args 2 end]
        if {![info exists opts(-obj)]} {
            if {![catch {uplevel 1 {set self}} obj] || ![catch {uplevel 1 self} obj]} {
                set opts(-obj) gui.$obj
            }
        }
        if {![info exists opts(-acc)]} {
            catch {set opts(-acc) [uplevel 1 {set options(-acc)}]}
        }
        my _send log write -level $first -text [lindex $args 1] \
            {*}[array get opts]
    }

    # Subclass must override: deliver command to backend.
    method _send {module method args} {
        error "abstract: subclass must override _send"
    }

    # Token for one outgoing call's callbacks, as {token cmd err}. One token
    # for both, since only one can fire: a token apiece leaves the loser
    # behind and `listening` never goes false for that tag again.
    method CallToken {argsDict} {
        set tag [expr {[dict exists $argsDict -tag] ? [dict get $argsDict -tag] : ""}]
        set cmd [expr {[dict exists $argsDict -command] ? [dict get $argsDict -command] : ""}]
        set err [expr {[dict exists $argsDict -onerror] ? [dict get $argsDict -onerror] : ""}]
        return [list [my TokenNew [list $tag $cmd $err]] $cmd $err]
    }

    # Intercept outgoing calls: store -command/-onerror in Callbacks and
    # replace them with {tacky emit callback <Result|Error> -token N -result}
    # so the backend round-trips through emit on completion.
    method unknown {module method args} {
        if {[dict exists $args -command] || [dict exists $args -onerror]} {
            lassign [my CallToken $args] token
            foreach {opt event} {-command <Result> -onerror <Error>} {
                if {![dict exists $args $opt]} continue
                dict set args $opt \
                    [list tacky emit callback $event -token $token -result]
            }
        }
        my _send $module $method {*}$args
    }
}

# Callbacks go through the token system as they would over a wire, but the
# entire round-trip is synchronous (same stack, same thread).
oo::class create tacky_driver {
    superclass tacky_base
    variable Backend

    constructor {args} {
        next
        package require tacky::xmpp::client
        set Backend [tacky_type backend {*}$args]
    }

    destructor {
        catch {backend destroy}
    }

    method _send {module method args} {
        tacky_call $Backend $module $method {*}$args
    }
}

# The one-call boot: ::tacky over a new backend, and backend's background-error
# reporter for the whole interpreter (one ::bgerror cannot tell the caller's
# errors from backend's).
proc tacky_init {args} {
    tacky_driver create tacky {*}$args
    tacky_install_bgerror
}
