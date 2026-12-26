# tacky::core::child (tacky/core/child.tcl): the link to a child process in
# JSON lines, against children that answer, die, hang, flood, answer twice and
# write what is no line; its bounds, its orderly stop, and that nothing of a
# link is left behind. The children are scripts written here; beside tclsh they
# need /bin/sh alone.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::child

# A child is a tclsh with this in front of the case's own lines: `say TEXT`
# writes a line, `ids` gives the requests' ids as they come.
set ::PRELUDE {
    fconfigure stdin -translation lf -encoding utf-8
    fconfigure stdout -translation lf -encoding utf-8 -buffering line
    proc say {s} { puts stdout $s }
    proc id {line} { regexp {"id":([0-9]+)} $line -> n; return $n }
}
set ::nr 0

proc link {script args} {
    set ::frames {}
    set ::ended {}
    set f [makeFile "$::PRELUDE\n$script" child[incr ::nr].tcl]
    set ::L [tacky::core::child new -command [list [info nameofexecutable] $f] \
        -onframe onFrame -onend onEnd {*}$args]
}
proc onFrame {frame line} { lappend ::frames $frame; set ::tick 1 }
proc onEnd {reason text} { lappend ::ended $reason; set ::tick 1 }
proc onAnswer {name result} { lappend ::answers $name $result; set ::tick 1 }

# Until SCRIPT is true, or MS went by.
proc until {script {ms 8000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel #0 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set t [after 20 {set ::tick 0}]
        vwait ::tick
        after cancel $t
    }
    return 1
}
proc status {name} { dict get [dict get $::answers $name] status }

testConstraint linux [expr {$::tcl_platform(os) eq "Linux"}]
set S {-setup { set ::answers {}; set ::frames {}; set ::ended {} } -cleanup {
    foreach l [tacky::core::child links] { tacky::core::child stop $l -timeout 1 }
    until {![llength [tacky::core::child links]]}
    # (the end itself is told a turn later)
    update
}}

test child-answers {a request is written with an id and answered with the parsed frame and its line; a line without an id is a frame; UTF-8 both ways} {*}$S -body {
    link {
        while {[gets stdin line] >= 0} {
            say {{"ev":"heard"}}
            say "{\"id\":[id $line],\"ok\":[string range $line 0 end]}"
        }
    }
    tacky::core::child call $::L {m "\"grüß\u4e00\""} {onAnswer a}
    set quiet $::answers
    until {[dict exists $::answers a]}
    set r [dict get $::answers a]
    list $quiet $::frames [dict get $r status] [dict get $r frame ok m] [string range [dict get $r line] 1 6] \
        [dict get [tacky::core::child status $::L] pending]
} -result "{} {{ev heard}} answer grüß\u4e00 {\"id\":1} 0"

test child-answers-out-of-order {answers are matched by id, whatever their order} {*}$S -body {
    link {
        gets stdin a; gets stdin b
        say "{\"id\":[id $b],\"v\":\"b\"}"
        say "{\"id\":[id $a],\"v\":\"a\"}"
        gets stdin
    }
    tacky::core::child call $::L {} {onAnswer a}
    tacky::core::child call $::L {} {onAnswer b}
    until {[dict size $::answers] == 2}
    list [dict keys $::answers] [dict get $::answers a frame v] [dict get $::answers b frame v]
} -result {{b a} a b}

test child-twice {an id answered twice, or never asked, or not a number, reaches nobody and is counted} {*}$S -body {
    link {
        gets stdin a
        say "{\"id\":[id $a]}"
        say "{\"id\":[id $a]}"
        say {{"id":99}}
        say {{"id":"1e0"}}
        say {{"id":{"x":[1]}}}
        say {{"ev":1}}
        gets stdin
    }
    tacky::core::child call $::L {} {onAnswer a}
    until {[llength $::frames]}
    list $::answers $::frames [dict get [tacky::core::child status $::L] stray] $::ended
} -match glob -result {{a {status answer *}} {{ev 1}} 4 {}}

test child-hangs {a child that never answers: each request times out in its own time, a late answer is dropped, the link stays} {*}$S -body {
    link {
        gets stdin a; gets stdin b; gets stdin c; gets stdin go
        say "{\"id\":[id $b]}"
        say "{\"id\":[id $a]}"
        say {{"ev":1}}
        gets stdin
    }
    tacky::core::child call $::L {} {onAnswer slow} -timeout 60000
    tacky::core::child call $::L {} {onAnswer a} -timeout 300
    tacky::core::child call $::L {} {onAnswer b} -timeout 100
    until {[dict size $::answers] == 2}
    tacky::core::child send $::L {go 1}
    list [dict keys $::answers] [status a] [dict get $::answers a text] \
        [until {[dict size $::answers] == 3}] [status slow] [until {[llength $::frames]}] \
        [dict get [tacky::core::child status $::L] state] $::ended
} -result {{b a} timeout {no answer in 300 ms} 1 answer 1 up {}}

test child-dies {a child that dies: its last words are heard, then every request is unavailable, then the end, once; the link is no more} {*}$S -body {
    link {
        gets stdin a
        say {{"ev":"bye"}}
        exit 3
    }
    tacky::core::child call $::L {} {onAnswer a}
    tacky::core::child call $::L {} {onAnswer b}
    until {[llength $::ended]}
    list $::frames [status a] [status b] $::ended [tacky::core::child links] \
        [catch {tacky::core::child call $::L {} x} e o] [dict get $o -errorcode]
} -result {{{ev bye}} unavailable unavailable exited {} 1 {TACKY CHILD LINK}}

test child-no-program {a program that is not there is an error of new} {*}$S -body {
    list [catch {tacky::core::child new -command /no/such/program -onframe x -onend x}] [tacky::core::child links]
} -result {1 {}}

test child-line-in {a line over the bound ends the link, whole or never ended, without reading it to its end; one at the bound passes} {*}$S -body {
    set out {}
    foreach script {
        {say "{\"a\":\"[string repeat x 993]\"}"; say "{\"a\":\"[string repeat x 994]\"}"; gets stdin}
        {while 1 { puts -nonewline stdout [string repeat x 65536]; flush stdout }}
    } {
        link $script -max-line 1001
        until {[llength $::ended]}
        lappend out [llength $::frames] $::ended
    }
    return $out
} -result {1 line 0 line}

test child-no-json {a line that is no JSON object ends the link and what follows is not heard; an empty line is nothing} {*}$S -body {
    set out {}
    foreach bad [list hello {[1,2]} {["a",1]} 5 "\{\"a\":" {{"a":1} x}] {
        link "say {}; say {{\"ev\":1}}; say [list $bad]; say {{\"ev\":2}}; gets stdin"
        until {[llength $::ended]}
        lappend out [llength $::frames] $::ended
    }
    return $out
} -result {1 json 1 json 1 json 1 json 1 json 1 json}

test child-floods {a child that floods does not keep the event loop: a timer runs between turns of -burst lines, and every line is heard in order} {*}$S -body {
    link {
        for {set i 0} {$i < 20000} {incr i} { say "{\"n\":$i}" }
        gets stdin
    } -burst 50
    set ::ticks 0
    proc beat {} { incr ::ticks; set ::beat [after 1 beat] }
    beat
    until {[llength $::frames] == 20000} 30000
    after cancel $::beat
    list [expr {$::ticks > 20}] [expr {[lmap f $::frames { dict get $f n }] eq [lsort -integer [lmap f $::frames { dict get $f n }]]}] \
        [dict get [lindex $::frames end] n]
} -result {1 1 19999}

test child-lines-while-a-callback-waits {a callback that enters the event loop gets the lines behind its own, in order, each once} {*}$S -body {
    link {
        for {set i 0} {$i < 300} {incr i} { say "{\"n\":$i}" }
        gets stdin
    } -burst 7
    set ::seen {}
    proc onFrame {frame line} {
        lappend ::seen [dict get $frame n]
        if {[dict get $frame n] == 3} { after 200 {set ::held 1}; vwait ::held }
        set ::tick 1
    }
    until {[llength $::seen] >= 300}
    proc onFrame {frame line} { lappend ::frames $frame; set ::tick 1 }
    expr {$::seen eq [lseq 300]}
} -result 1

test child-bounds-out {not written, and said so from the event loop: a line over the bound, a request too many, bytes the child does not take} {*}$S -body {
    link {after 600000 {set x 1}; vwait x} -max-line 300000 -max-pending 3 -max-unsent 400000
    set big "\"[string repeat x 200000]\""
    tacky::core::child call $::L [list a "\"[string repeat x 300000]\""] {onAnswer line}
    set sent [lmap i {1 2 3 4 5} { tacky::core::child send $::L [list a $big] }]
    tacky::core::child call $::L [list a $big] {onAnswer unsent}
    set now $::answers
    until {[dict size $::answers] == 2}
    set state [tacky::core::child status $::L]
    tacky::core::child stop $::L -timeout 1
    until {[llength $::ended]}
    link {while {[gets stdin line] >= 0} {}} -max-pending 3
    foreach n {1 2 3 4} { tacky::core::child call $::L {} [list onAnswer $n] }
    until {[dict exists $::answers 4]}
    list $now [status line] [status unsent] [lindex $sent 0] [lindex $sent end] [dict get $state pending] \
        [expr {[dict get $state unsent] <= 400000}] [status 4] [dict exists $::answers 3] \
        [dict get [tacky::core::child status $::L] pending]
} -result {{} limit limit 1 0 0 1 limit 0 3}

test child-stop {an orderly stop: stdin ends once all is written, what the child still says is heard, answers too, and then it is `stopped`} {*}$S -body {
    link {
        set n 0
        while {[gets stdin line] >= 0} { incr n; set last $line }
        say "{\"id\":[id $last]}"
        say "{\"lines\":$n}"
    }
    for {set i 0} {$i < 500} {incr i} { tacky::core::child send $::L [list a "\"[string repeat y 1000]\""] }
    tacky::core::child call $::L {} {onAnswer last}
    tacky::core::child stop $::L
    tacky::core::child call $::L {} {onAnswer refused}
    until {[llength $::ended]}
    list $::frames [status last] [status refused] $::ended
} -result {{{lines 501}} answer unavailable stopped}

test child-stop-keep {with -input keep the child is told by a line of the host's and heard and answered until it goes} {*}$S -body {
    link {
        while {[gets stdin line] >= 0} {
            if {[string match *stop* $line]} { say {{"flush":1}}; gets stdin ack; say "{\"got\":\"[string length $ack]\"}"; exit }
        }
    }
    proc onFrame {frame line} {
        lappend ::frames $frame
        if {[dict exists $frame flush]} { set ::acked [tacky::core::child send $::L {ack 1}] }
        set ::tick 1
    }
    tacky::core::child send $::L {m {"stop"}}
    tacky::core::child stop $::L -input keep
    until {[llength $::ended]}
    proc onFrame {frame line} { lappend ::frames $frame; set ::tick 1 }
    list $::acked $::frames $::ended
} -result {1 {{flush 1} {got 9}} stopped}

test child-stop-late {a child that does not go in time is killed, one deaf to SIGTERM too, and is gone when the end is told} -constraints unix {*}$S -body {
    set f [makeFile {trap '' TERM; echo '{"up":1}'; while :; do sleep 1; done} deaf.sh]
    set ::L [tacky::core::child new -command [list /bin/sh $f] -onframe onFrame -onend onEnd]
    until {[llength $::frames]}
    set pid [dict get [tacky::core::child status $::L] pid]
    tacky::core::child call $::L {} {onAnswer a}
    tacky::core::child stop $::L -timeout 100
    until {[llength $::ended]}
    list $::ended [status a] [catch {exec /bin/sh -c {kill -0 "$0" 2>/dev/null} $pid}]
} -result {killed unavailable 1}

test child-closed-stdout {a child that closes its stdout and lives on is given a moment, then killed: two never run at once} -constraints unix {*}$S -body {
    set f [makeFile {echo '{"up":1}'; exec >&-; while :; do sleep 1; done} mute.sh]
    set ::L [tacky::core::child new -command [list /bin/sh $f] -onframe onFrame -onend onEnd]
    set pid [dict get [tacky::core::child status $::L] pid]
    until {[llength $::ended]}
    list $::ended [catch {exec /bin/sh -c {kill -0 "$0" 2>/dev/null} $pid}]
} -result {exited 1}

test child-unsent-costs-nothing {a child that reads nothing, closes its stdin, or is killed with bytes waiting for it does not keep the event loop busy, before its end or after it} -constraints linux {*}$S -body {
    proc cpu {} { set f [open /proc/self/stat]; set v [split [read $f]]; close $f; expr {[lindex $v 13] + [lindex $v 14]} }
    proc idle {} { set c [cpu]; after 1000 {set ::idle 1}; vwait ::idle; expr {[cpu] - $c < 30} }
    set out {}
    foreach how {{close stdin; after 600000 {set x 1}; vwait x} {after 600000 {set x 1}; vwait x}} {
        link $how
        after 300 {set ::idle 1}; vwait ::idle
        tacky::core::child send $::L [list a "\"[string repeat x 300000]\""]
        lappend out [idle]
        tacky::core::child stop $::L -timeout 1
        until {[llength $::ended]}
        lappend out [idle]
    }
    return $out
} -result {1 1 1 1}

test child-callback-errors {an error in a callback goes to bgerror and the link goes on} {*}$S -body {
    set ::bg {}
    set was [interp bgerror {}]
    interp bgerror {} {apply {{m o} { lappend ::bg $m }}}
    link {while {[gets stdin line] >= 0} { say "{\"id\":[id $line]}" }}
    tacky::core::child call $::L {} {error "my fault"}
    tacky::core::child call $::L {} {onAnswer b}
    until {[dict exists $::answers b]}
    interp bgerror {} $was
    list [llength $::bg] [status b]
} -result {1 answer}

test child-arguments {what is not a program's word, a field, a bound or an option is an error at the call} {*}$S -body {
    link {gets stdin}
    set out {}
    foreach c {
        {new -command {cat | sh} -onframe x -onend x}
        {new -command {cat >/tmp/x} -onframe x -onend x}
        {new -command {cat <in} -onframe x -onend x}
        {new -command {cat 2>err} -onframe x -onend x}
        {new -command cat -onframe x}
        {new -command cat -onframe x -onend x -burst 0}
        {new -command cat -onframe x -onend x -nope 1}
        {call $::L {id 5} x}
        {call $::L {a} x}
        {call $::L {} {}}
        {call $::L {} x -timeout never}
        {send $::L {id 1}}
        {stop $::L -input maybe}
        {status nolink}
    } { lappend out [catch {tacky::core::child {*}[subst -nocommands $c]} e o] }
    list [lsort -unique $out] [dict get $o -errorcode]
} -result {1 {TACKY CHILD LINK}}

test child-two-links {links know nothing of each other: one ends, the other answers} {*}$S -body {
    link {gets stdin; exit}
    set a $::L
    link {while {[gets stdin line] >= 0} { say "{\"id\":[id $line]}" }}
    tacky::core::child send $a {x 1}
    until {[llength $::ended]}
    tacky::core::child call $::L {} {onAnswer b}
    until {[dict exists $::answers b]}
    list [status b] [expr {[tacky::core::child links] eq $::L}]
} -result {answer 1}

test child-leaves-nothing {after the end no timer and no channel of a link is left} {*}$S -body {
    set chans [lsort [chan names]]
    link {gets stdin; exit}
    tacky::core::child call $::L {} {onAnswer a}
    until {[llength $::ended]}
    list [expr {[lsort [chan names]] eq $chans}] \
        [lsearch -all -inline [lmap t [after info] { after info $t }] *core::child*]
} -result {1 {}}

