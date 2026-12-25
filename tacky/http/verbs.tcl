# verbs.tcl - the one-call verbs (sourced by http.tcl): get, post and put,
# each a `start` of a spec built from its options, under an id of its own,
# on one process-wide handle opened at the first verb; and `cancel ID`
# (http.tcl's `cancel` with one argument). http.tcl's header documents
# them. Nothing here that the handle API does not do: a verb is a spec and
# a callback.

namespace eval ::tacky::http {
    # The handle every verb runs on, opened at the first; the ids minted.
    variable verbHandle ""
    variable verbSeq 0
    # Per running verb id: {command CB progress CB path FILE}.
    variable Verbs
    array set Verbs {}
}

proc ::tacky::http::get {args} { Verb get GET $args }
proc ::tacky::http::post {args} { Verb post POST $args }
proc ::tacky::http::put {args} { Verb put PUT $args }

# A verb's options -> the spec it starts; the id.
proc ::tacky::http::Verb {verb method argv} {
    variable verbHandle
    variable verbSeq
    variable Verbs
    set usage "wrong # args: should be \"tacky::http::$verb URL ?-option value ...? -command CB\""
    if {[llength $argv] < 1 || [llength $argv] % 2 == 0} {
        return -code error -level 2 -errorcode {TCL WRONGARGS} $usage
    }
    set known {-path -headers -timeout-ms -max-bytes -ca-file -tls-overrides -proxy -progress -command}
    if {$method ne "GET"} { lappend known -body -type -secret-body }
    set o [dict create -path "" -headers {} -timeout-ms 0 -max-bytes 0 -ca-file "" \
        -tls-overrides {} -proxy "" -progress "" -command "" -body "" -type "" -secret-body 0]
    set given {}
    foreach {option value} [lrange $argv 1 end] {
        if {$option ni $known} {
            Raise 1 ARG "unknown option \"$option\"; expected [join $known {, }]"
        }
        dict set o $option $value
        lappend given $option
    }
    if {"-command" ni $given} {
        return -code error -level 2 -errorcode {TCL WRONGARGS} $usage
    }
    if {$method ne "GET" && ("-body" in $given) == ("-path" in $given)} {
        Raise 1 ARG "spec: a $method needs a path or a body, not both"
    }
    if {$verbHandle eq ""} {
        set verbHandle [open -command [list [namespace current]::VerbEvents]]
    }
    set id https-[incr verbSeq]
    start $verbHandle [dict create id $id method $method url [lindex $argv 0] \
        path [dict get $o -path] type [dict get $o -type] body [dict get $o -body] \
        headers [dict get $o -headers] timeout_ms [dict get $o -timeout-ms] \
        max_bytes [dict get $o -max-bytes] ca_file [dict get $o -ca-file] \
        tls_overrides [dict get $o -tls-overrides] proxy [dict get $o -proxy] \
        secret_body [dict get $o -secret-body]]
    set Verbs($id) [dict create command [dict get $o -command] progress [dict get $o -progress] \
        path [if {$method eq "GET"} {dict get $o -path}]]
    return $id
}

proc ::tacky::http::CancelVerb {id} {
    variable verbHandle
    variable Verbs
    if {[info exists Verbs($id)]} { CancelTransfer $verbHandle $id }
    return
}

# The verbs' handle's events, each to its verb's callbacks; the done once.
# An error in a callback is the event loop's background error, and the
# other callbacks still run.
proc ::tacky::http::VerbEvents {handle events} {
    variable Verbs
    foreach event $events {
        set id [dict get $event id]
        if {![info exists Verbs($id)]} continue
        set verb $Verbs($id)
        if {[dict get $event type] eq "progress"} {
            set callback [dict get $verb progress]
            if {$callback eq ""} continue
            set call [list {*}$callback [dict create received [dict get $event received] \
                total [dict get $event total]]]
        } else {
            unset Verbs($id)
            if {[dict get $verb path] ne ""} { dict set event path [dict get $verb path] }
            set call [list {*}[dict get $verb command] $event]
        }
        if {[catch {uplevel #0 $call} msg opts]} {
            catch {{*}[interp bgerror {}] $msg $opts}
        }
    }
}
