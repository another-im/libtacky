# Every request with a token gets exactly one reply: a static guard over the
# modules' sources.
#
# A tackymethod (tacky/xmpp/client/installation.tcl) answers its caller with its
# return value: -command gets the result, -onerror a thrown error. A body
# that also answers the caller itself -- reads -command or -onerror and calls
# it, hands it to an iq request, or forwards its arguments with them to a
# method that answers them in turn (another tackymethod, or a plain method
# that reads them) -- answers twice. A method whose reply comes later is a
# plain `method` instead, and a refusal before its work starts is thrown, for
# tacky_call to answer once.
package require tcltest
namespace import ::tcltest::*

set reply_root [file normalize [file join [file dirname [info script]] .. ..]]

# The method definitions of the Tcl tree, as a dict
# type -> name -> {kind body file line}, kind tackymethod or method. Each
# definition is read whole with Tcl's own notion of a complete command.
proc reply_definitions {} {
    global reply_root
    set files [concat \
        [glob [file join $reply_root tacky xmpp * *.tcl] [file join $reply_root tacky xmpp * * *.tcl]] \
        [glob -nocomplain [file join $reply_root tacky media *.tcl]]]
    set out {}
    foreach f [lsort $files] {
        set fh [open $f]; set lines [split [read $fh] \n]; close $fh
        set type ""
        set n [llength $lines]
        for {set i 0} {$i < $n} {incr i} {
            set l [lindex $lines $i]
            regexp {^\s*tacky::type\s+(\S+)} $l -> type
            if {![regexp {^\s*(tackymethod|method)\s+(\S+)\s} $l -> kind name]} continue
            set start [expr {$i + 1}]
            set cmd $l
            while {![info complete $cmd] && $i < $n - 1} {
                incr i
                append cmd \n [lindex $lines $i]
            }
            if {[catch {llength $cmd}] || [llength $cmd] != 4} continue
            dict set out $type $name [list $kind [lindex $cmd 3] [file tail $f] $start]
        }
    }
    return $out
}

# The body's own code, comments left out.
proc reply_code {body} {
    join [lmap l [split $body \n] { if {[regexp {^\s*#} $l]} continue; set l }] \n
}

# Whether a body reads its caller's -command or -onerror.
proc reply_reads_callbacks {body} {
    regexp {opts\(-(command|onerror)\)|dict (get|getdef|exists) \$(args|opts) -(command|onerror)} \
        [reply_code $body]
}

# The calls in $body that pass the caller's arguments on whole, -command
# and -onerror among them, as {target-type method line}: `$self m` and
# `$client module m`, the two ways a module reaches a method.
proc reply_forwards {type body} {
    set out {}
    foreach l [split [reply_code $body] \n] {
        if {![regexp {\{\*\}(\$args\M|\$opts\M|\[array get opts\]|\[dict remove \$args([^\]]*)\])} \
                $l -> _ removed]} continue
        if {[regexp -- {-command} $removed]} continue
        if {[regexp {\$self\s+(\w+)\s} $l -> m]} {
            lappend out [list $type $m [string trim $l]]
        } elseif {[regexp {\$client\s+(\w+)\s+(\w+)\s} $l -> mod m]} {
            lappend out [list tacky_$mod $m [string trim $l]]
        }
    }
    return $out
}

# Each tackymethod that answers its caller a second time, with why.
proc reply_double_replies {} {
    set defs [reply_definitions]
    set wrong {}
    dict for {type methods} $defs {
        dict for {name def} $methods {
            lassign $def kind body file line
            if {$kind ne "tackymethod"} continue
            set where "$file:$line $type $name"
            if {[reply_reads_callbacks $body]} {
                lappend wrong "$where: answers -command/-onerror itself"
            }
            foreach fwd [reply_forwards $type $body] {
                lassign $fwd ttype tname text
                if {![dict exists $defs $ttype $tname]} continue
                lassign [dict get $defs $ttype $tname] tkind tbody
                if {$tkind eq "tackymethod" || [reply_reads_callbacks $tbody]} {
                    lappend wrong "$where: forwards its callbacks to $ttype $tname, which answers them too ($text)"
                }
            }
        }
    }
    return $wrong
}

test reply-guard-reads-the-modules {the guard finds the modules' tackymethods and plain methods} -body {
    set defs [reply_definitions]
    list [expr {[dict size $defs] > 30}] \
        [lindex [dict get $defs tacky_nick get] 0] \
        [lindex [dict get $defs tacky_nick set] 0] \
        [string match {*$client iq request*} [lindex [dict get $defs tacky_message moderate] 1]]
} -result {1 tackymethod method 1}

test reply-guard-sees-a-double-reply {the guard flags a tackymethod that answers -command itself or forwards it to one that does} -body {
    list [reply_reads_callbacks {
        $client iq request -command [mymethod Done $opts(-command)]
    }] [reply_reads_callbacks {
        # dict get $args -command, in a comment only
        return 1
    }] [reply_forwards tacky_chats {
        $client chatsync mute {*}$args
        $client chatsync drafts {*}[dict remove $args -command -onerror]
        $self Pick {*}[dict remove $args -acc]
    }]
} -result {1 0 {{tacky_chatsync mute {$client chatsync mute {*}$args}} {tacky_chats Pick {$self Pick {*}[dict remove $args -acc]}}}}

test reply-no-tackymethod-answers-twice {no tackymethod answers its caller itself on top of its return value} -body {
    join [reply_double_replies] \n
} -result {}
