# child.tcl - the package `tacky::core::child`: a link to a child process that
# speaks JSON lines, one object a line each way over its stdin and stdout.
# Requests are matched to answers by `id`; every other line is a frame for the
# host. What the lines say (a hello, versions, accounts, error codes) is the
# host's business, and so is starting the child again. A link has one child and
# ends with it: a second program, or the same one started again, is a new link.
# Not in a browser build, nor on a phone: it takes a system with processes.
#
#   tacky::core::child new -command {PROGRAM ?ARG ..?} -onframe CMD -onend CMD
#       ?-max-line 1048576? ?-max-pending 10000? ?-max-unsent 16777216?
#       ?-burst 200? ?-timeout 60000?                    -> LINK
#       Starts the child; an error when it cannot be started. Its stderr is
#       ours.
#   tacky::core::child call LINK FIELDS CMD ?-timeout MS?   -> the id
#       Writes {FIELDS.., "id": N}. FIELDS is {KEY JSON KEY JSON ..}, the
#       values encoded already (tacky::core::json); `id` is the link's.
#       {*}CMD RESULT follows once, from the event loop, always:
#         {status answer frame DICT line TEXT}   the line with that id
#         {status timeout text T}       none in MS; one that comes later is
#                                       dropped
#         {status limit text T}         not written: over a bound (below)
#         {status unavailable text T}   the link is over or cannot write; what
#                                       the child had been told it may have done
#   tacky::core::child send LINK FIELDS      -> 1, or 0 when it was not written
#       A line with no answer (FIELDS without `id`).
#   tacky::core::child stop LINK ?-timeout 10000? ?-input close|keep?
#       An orderly end: the child's stdin is closed once all is written, and
#       what the child still says is delivered until it has gone; after the
#       time it is killed. With `keep` its stdin stays open, for a child told
#       by a line of the host's own that is to be answered meanwhile. A second
#       stop sets the time anew.
#   tacky::core::child status LINK
#       -> {state up|stopping|ending pid P pending N unsent BYTES stray N}
#   tacky::core::child links                 -> the links there are
#
# {*}ONFRAME FRAME LINE is a line without `id`: the parsed object, and the
# text as it came. {*}ONEND REASON TEXT comes once, last, when the child has
# gone, so that a new one never meets the old one alive: every request has had
# its result by then, and LINK is no more. REASON:
#   stopped     it went after `stop`
#   killed      it did not, in time
#   exited      it went by itself, or closed its stdout
#   line        a line longer than -max-line bytes
#   json        a line that is no JSON object
# After the last three nothing more of the child's is delivered, and it is
# killed if it has not gone: a child that breaks the form is not one to go on
# with. An empty line is nothing, and what it wrote behind its last line end
# is dropped.
#
# The bounds. -max-line holds for both ways (the line end not counted).
# -max-pending: requests waiting for an answer at once. -max-unsent: bytes the
# child has not taken; a child that hangs is known by it and by the timeouts,
# and what to do then is the host's to say. -burst: lines one turn of the
# event loop takes; while more wait nothing is read, so a child that floods
# blocks on its own pipe. An `id` that is not waiting (answered already, timed
# out, never asked) is counted in `stray` and dropped, never a frame.
#
# A callback may call anything here; an error in one goes to bgerror and the
# link goes on. A child is ended by SIGTERM and, KILL_MS later, SIGKILL. Its
# own children are not looked after.

package require tacky::core
package require tacky::core::clock
package provide tacky::core::child 0.1

namespace eval ::tacky::core::child {
    # The public words, and the state of each link: LINK -> dict.
    namespace export new call send stop status links
    namespace ensemble create
    variable N 0
    variable Links
    array set Links {}
    # From SIGTERM to SIGKILL, and how often a child that is to go is looked at.
    variable KILL_MS 2000
    variable LOOK_MS 20
    # The most one read takes: with -burst the measure of a turn.
    variable CHUNK 65536
    # What one write takes: no more than a pipe takes whole or not at all.
    variable PIECE [expr {$::tcl_platform(os) eq "Linux" ? 4096 : 512}]
    # How long the pipe is asked whether it takes a write, and how long not.
    variable ASK_MS 10
    variable PAUSE_MS 100
    # Requests expire within this of their time: one timer for all of them.
    variable TICK_MS 20
    variable Defaults {-command "" -onframe "" -onend "" -max-line 1048576 -max-pending 10000
        -max-unsent 16777216 -burst 200 -timeout 60000}
}

proc ::tacky::core::child::Arg {msg} {
    return -code error -level 2 -errorcode {TACKY CHILD ARG} $msg
}

proc ::tacky::core::child::Check {link} {
    variable Links
    if {![info exists Links($link)]} {
        return -code error -level 2 -errorcode {TACKY CHILD LINK} "no such link: $link"
    }
}

# A count or a time of the host's.
proc ::tacky::core::child::Positive {k v} {
    if {[string length $v] > 18 || ![string is entier -strict $v] || $v < 1} {
        return -code error -level 2 -errorcode {TACKY CHILD ARG} "$k: expected a positive integer but got \"$v\""
    }
}

proc ::tacky::core::child::new {args} {
    variable Links
    variable Defaults
    variable CHUNK
    variable N
    if {[llength $args] % 2} { Arg "wrong # args: should be \"new -command LIST -onframe CMD -onend CMD ?-option value ..?\"" }
    set o $Defaults
    foreach {k v} $args {
        if {![dict exists $o $k]} { Arg "unknown option $k" }
        dict set o $k $v
    }
    foreach k {-command -onframe -onend} {
        if {[catch {llength [dict get $o $k]} n] || !$n} { Arg "$k is required, a list" }
    }
    foreach k {-max-line -max-pending -max-unsent -burst -timeout} { Positive $k [dict get $o $k] }
    # Tcl's `open |` would read these words as a pipeline's, not the program's.
    foreach w [dict get $o -command] {
        if {$w in {| |& &} || [regexp {^(?:2?>|<)} $w]} { Arg "-command: \"$w\" would be read as a redirection" }
    }
    set chan [open |[list {*}[dict get $o -command] 2>@stderr] r+]
    chan configure $chan -blocking 0 -buffering full -buffersize $CHUNK -translation binary
    set link tackychild[incr N]
    # part: the pieces of a line without its end yet, partn their bytes;
    # lines: whole ones not handled yet, at: the next of them; wait: id ->
    # {cmd due}; due: when the timer fires. out: the pieces to write, outat:
    # the next of them, unsent: their bytes, asking: whether the pipe is asked.
    set Links($link) [dict create o $o chan $chan pid [lindex [pid $chan] 0] state up seq 0 wait {} \
        part {} partn 0 lines {} at 0 more "" timer "" due 0 stray 0 eof 0 keep 0 late "" \
        reason "" text "" killat 0 signals 0 out {} outat 0 unsent 0 asking 0 pause "" deaf 0]
    chan event $chan readable [list ::tacky::core::child::Read $link]
    return $link
}

proc ::tacky::core::child::links {} {
    variable Links
    return [lsort -dictionary [array names Links]]
}

proc ::tacky::core::child::status {link} {
    variable Links
    Check $link
    set l $Links($link)
    dict create state [dict get $l state] pid [dict get $l pid] pending [dict size [dict get $l wait]] \
        unsent [dict get $l unsent] stray [dict get $l stray]
}

# -- out -----------------------------------------------------------------------------

proc ::tacky::core::child::call {link fields cmd args} {
    variable Links
    Check $link
    set ms [dict get $Links($link) o -timeout]
    foreach {k v} $args {
        if {$k ne "-timeout"} { Arg "unknown option $k" }
        Positive $k $v
        set ms $v
    }
    if {[catch {llength $cmd} n] || !$n} { Arg "call: a command prefix is required" }
    CheckFields $fields
    set id [dict get [dict incr Links($link) seq] seq]
    if {[dict size [dict get $Links($link) wait]] >= [dict get $Links($link) o -max-pending]} {
        set not [list limit "[dict get $Links($link) o -max-pending] requests are waiting already"]
    } else {
        set not [Write $link [list {*}$fields id $id]]
    }
    if {[llength $not]} {
        # (from the event loop, as every result: the caller may be a
        # coroutine that has not yielded yet)
        tacky::clock after 0 [list ::tacky::core::child::Run $cmd \
            [dict create status [lindex $not 0] text [lindex $not 1]]]
        return $id
    }
    set due [expr {[tacky::clock milliseconds] + $ms}]
    dict set Links($link) wait $id [list $cmd $due $ms]
    Arm $link $due
    return $id
}

proc ::tacky::core::child::send {link fields} {
    Check $link
    CheckFields $fields
    if {[dict exists $fields id]} { Arg "`id` is the link's own" }
    expr {![llength [Write $link $fields]]}
}

proc ::tacky::core::child::CheckFields {fields} {
    if {[catch {llength $fields} n] || $n % 2} {
        return -code error -level 2 -errorcode {TACKY CHILD ARG} "FIELDS must be a list of keys and encoded values"
    }
    if {[dict exists $fields id]} {
        return -code error -level 2 -errorcode {TACKY CHILD ARG} "`id` is the link's own"
    }
}

# {} when the line of FIELDS was taken, else {limit|unavailable TEXT}.
proc ::tacky::core::child::Write {link fields} {
    variable Links
    variable PIECE
    set l $Links($link)
    if {[dict get $l deaf]} { return {unavailable "the child takes nothing more"} }
    if {[dict get $l state] eq "ending" || [dict get $l eof]
            || ([dict get $l state] eq "stopping" && ![dict get $l keep])} {
        return {unavailable "the link is ending"}
    }
    # A value with a line end in it is still one line's: no JSON text needs a
    # raw one, whoever wrote it.
    set line [encoding convertto -profile replace utf-8 \
        [string map {\n " " \r " "} [::tacky::core::json::object {*}$fields]]]
    set n [string length $line]
    if {$n > [dict get $l o -max-line]} {
        return [list limit "a line of $n bytes is over the bound of [dict get $l o -max-line]"]
    }
    if {[dict get $l unsent] + $n >= [dict get $l o -max-unsent]} {
        return [list limit "the child has not taken what was written before"]
    }
    unset l
    append line \n
    incr n
    for {set i 0} {$i < $n} {incr i $PIECE} {
        dict lappend Links($link) out [string range $line $i [expr {$i + $PIECE - 1}]]
    }
    dict incr Links($link) unsent $n
    Ask $link
    return {}
}

# The writing. The pieces are kept here and Tcl's channel is given one only
# when the pipe is ready for it, which it then takes whole: Tcl's event loop
# spins for ever over a channel with output left when the pipe is full and its
# reader gone (the system reports an error there, not that it may be written).
# For the same reason a pipe that does not answer is asked at times only.
proc ::tacky::core::child::Ask {link} {
    variable Links
    variable ASK_MS
    if {![info exists Links($link)] || [dict get $Links($link) asking] || ![dict get $Links($link) unsent]} return
    dict set Links($link) asking 1
    chan event [dict get $Links($link) chan] writable [list ::tacky::core::child::Put $link]
    tacky::clock after cancel [dict get $Links($link) pause]
    dict set Links($link) pause [tacky::clock after $ASK_MS [list ::tacky::core::child::Pause $link]]
}

proc ::tacky::core::child::Pause {link} {
    variable Links
    variable PAUSE_MS
    if {![info exists Links($link)] || [dict get $Links($link) state] eq "ending"} return
    Quiet $link
    dict set Links($link) pause [tacky::clock after $PAUSE_MS [list ::tacky::core::child::Ask $link]]
}

proc ::tacky::core::child::Quiet {link} {
    variable Links
    dict set Links($link) asking 0
    tacky::clock after cancel [dict get $Links($link) pause]
    catch {chan event [dict get $Links($link) chan] writable {}}
}

proc ::tacky::core::child::Put {link} {
    variable Links
    if {![info exists Links($link)] || [dict get $Links($link) state] eq "ending"} return
    set at [dict get $Links($link) outat]
    set piece [lindex [dict get $Links($link) out] $at]
    incr at
    set chan [dict get $Links($link) chan]
    if {[catch {
        chan puts -nonewline $chan $piece
        chan flush $chan
    }]} {
        # The child has closed its stdin: what it has to say is still heard.
        Quiet $link
        set Links($link) [dict replace $Links($link) out {} outat 0 unsent 0 deaf 1]
    } else {
        dict incr Links($link) unsent -[string length $piece]
        if {$at >= [llength [dict get $Links($link) out]]} {
            Quiet $link
            set Links($link) [dict replace $Links($link) out {} outat 0]
        } else {
            # (the written ones go once they are half of the list)
            if {$at >= 256 && 2 * $at >= [llength [dict get $Links($link) out]]} {
                dict set Links($link) out [lrange [dict get $Links($link) out] $at end]
                set at 0
            }
            dict set Links($link) outat $at
            dict set Links($link) asking 0
            Ask $link
        }
    }
    if {[dict get $Links($link) state] eq "stopping" && ![dict get $Links($link) keep]} { CloseInput $link }
}

# -- the requests' time ----------------------------------------------------------------

proc ::tacky::core::child::Arm {link due} {
    variable Links
    variable TICK_MS
    if {[dict get $Links($link) timer] ne ""} {
        if {[dict get $Links($link) due] <= $due} return
        tacky::clock after cancel [dict get $Links($link) timer]
    }
    set ms [expr {max($TICK_MS, $due - [tacky::clock milliseconds])}]
    dict set Links($link) due $due
    dict set Links($link) timer [tacky::clock after $ms [list ::tacky::core::child::Expire $link]]
}

proc ::tacky::core::child::Expire {link} {
    variable Links
    if {![info exists Links($link)]} return
    dict set Links($link) timer ""
    set now [tacky::clock milliseconds]
    set next ""
    set over {}
    dict for {id w} [dict get $Links($link) wait] {
        set due [lindex $w 1]
        if {$due <= $now} {
            lappend over $id
        } elseif {$next eq "" || $due < $next} {
            set next $due
        }
    }
    if {$next ne ""} { Arm $link $next }
    foreach id $over { Result $link $id timeout "no answer in %s ms" }
}

# The request ID is over without an answer.
proc ::tacky::core::child::Result {link id status text} {
    variable Links
    if {![info exists Links($link)] || ![dict exists $Links($link) wait $id]} return
    lassign [dict get $Links($link) wait $id] cmd - ms
    dict unset Links($link) wait $id
    Run $cmd [dict create status $status text [string map [list %s $ms] $text]]
}

proc ::tacky::core::child::Run {cmd args} {
    if {[catch {uplevel #0 [list {*}$cmd {*}$args]} err opts] == 1} {
        catch {{*}[interp bgerror {}] $err $opts}
    }
}

# -- in ------------------------------------------------------------------------------------

# One read a turn, cut into lines here: `gets` would look through a long line
# from its start again at every piece of it.
proc ::tacky::core::child::Read {link} {
    variable Links
    variable CHUNK
    if {![info exists Links($link)]} return
    # (a callback that entered the event loop: the lines it holds up first)
    if {[dict get $Links($link) at] < [llength [dict get $Links($link) lines]]} { return [Lines $link] }
    set chan [dict get $Links($link) chan]
    if {[catch {chan read $chan $CHUNK} data]} {
        set data ""
        dict set Links($link) eof 1
    } elseif {[chan eof $chan]} {
        dict set Links($link) eof 1
    }
    set max [dict get $Links($link) o -max-line]
    set pieces [split $data \n]
    set last [lindex $pieces end]
    if {[llength $pieces] > 1} {
        set lines [lrange $pieces 0 end-1]
        lset lines 0 [join [list {*}[dict get $Links($link) part] [lindex $lines 0]] ""]
        dict set Links($link) lines $lines
        dict set Links($link) at 0
        dict set Links($link) part [list $last]
        dict set Links($link) partn [string length $last]
    } elseif {$last ne ""} {
        # in place: the pieces of a line are as many as the child likes
        dict lappend Links($link) part $last
        dict incr Links($link) partn [string length $last]
    }
    if {[dict get $Links($link) partn] > $max} { dict set Links($link) toolong 1 }
    Lines $link
}

# The lines read, -burst of them; with more to come the reading waits.
proc ::tacky::core::child::Lines {link} {
    variable Links
    if {![info exists Links($link)]} return
    if {[dict get $Links($link) more] ne ""} {
        tacky::clock after cancel [dict get $Links($link) more]
        dict set Links($link) more ""
    }
    set chan [dict get $Links($link) chan]
    set burst [dict get $Links($link) o -burst]
    for {set n 0} {$n < $burst} {incr n} {
        if {![info exists Links($link)] || [dict get $Links($link) state] eq "ending"} return
        set i [dict get $Links($link) at]
        if {$i >= [llength [dict get $Links($link) lines]]} {
            dict set Links($link) lines {}
            dict set Links($link) at 0
            if {[dict exists $Links($link) toolong]} {
                End $link line "a line of the child's is longer than [dict get $Links($link) o -max-line] bytes"
            } elseif {[dict get $Links($link) eof]} {
                End $link exited "the child has gone"
            } else {
                chan event $chan readable [list ::tacky::core::child::Read $link]
            }
            return
        }
        dict set Links($link) at [expr {$i + 1}]
        Line $link [lindex [dict get $Links($link) lines] $i]
    }
    if {![info exists Links($link)] || [dict get $Links($link) state] eq "ending"} return
    if {[dict get $Links($link) more] ne ""} return
    chan event $chan readable {}
    dict set Links($link) more [tacky::clock after 0 [list ::tacky::core::child::Lines $link]]
}

proc ::tacky::core::child::Line {link bytes} {
    variable Links
    if {[string length $bytes] > [dict get $Links($link) o -max-line]} {
        End $link line "a line of the child's is longer than [dict get $Links($link) o -max-line] bytes"
        return
    }
    set line [string trim [encoding convertfrom -profile replace utf-8 $bytes] " \t\r"]
    if {$line eq ""} return
    if {[string index $line 0] ne "\{" || [catch {::tacky::core::json::parse $line} frame]} {
        End $link json "a line of the child's is no JSON object"
        return
    }
    if {![dict exists $frame id]} {
        Run [dict get $Links($link) o -onframe] $frame $line
        return
    }
    set id [dict get $frame id]
    if {![dict exists $Links($link) wait $id]} {
        dict incr Links($link) stray
        return
    }
    set cmd [lindex [dict get $Links($link) wait $id] 0]
    dict unset Links($link) wait $id
    Run $cmd [dict create status answer frame $frame line $line]
}

# -- the end -----------------------------------------------------------------------------------

proc ::tacky::core::child::stop {link args} {
    variable Links
    Check $link
    set ms 10000
    set input close
    if {[llength $args] % 2} { Arg "wrong # args: should be \"stop LINK ?-timeout MS? ?-input close|keep?\"" }
    foreach {k v} $args {
        switch -- $k {
            -timeout { Positive $k $v; set ms $v }
            -input {
                if {$v ni {close keep}} { Arg "-input must be close or keep, not \"$v\"" }
                set input $v
            }
            default { Arg "unknown option $k" }
        }
    }
    if {[dict get $Links($link) state] eq "ending"} return
    dict set Links($link) state stopping
    dict set Links($link) keep [expr {$input eq "keep"}]
    tacky::clock after cancel [dict get $Links($link) late]
    dict set Links($link) late [tacky::clock after $ms [list ::tacky::core::child::Late $link $ms]]
    if {$input eq "close"} { CloseInput $link }
    return
}

# The child's stdin closed, once it has taken what was written.
proc ::tacky::core::child::CloseInput {link} {
    variable Links
    if {![info exists Links($link)] || [dict get $Links($link) state] ne "stopping"} return
    if {[dict get $Links($link) unsent]} return
    catch {chan close [dict get $Links($link) chan] write}
}

proc ::tacky::core::child::Late {link ms} {
    End $link killed "the child did not end in $ms ms"
}

# Nothing more of the child's is taken, every request is over; the link
# itself once the child has gone (Look).
proc ::tacky::core::child::End {link reason text} {
    variable Links
    variable KILL_MS
    if {![info exists Links($link)] || [dict get $Links($link) state] eq "ending"} return
    set stopping [expr {[dict get $Links($link) state] eq "stopping"}]
    if {$stopping && $reason eq "exited"} { set reason stopped }
    dict set Links($link) state ending
    dict set Links($link) reason $reason
    dict set Links($link) text $text
    foreach t {late timer more} { tacky::clock after cancel [dict get $Links($link) $t] }
    set chan [dict get $Links($link) chan]
    # (not waited for: the channel does not block; Look sees the child go)
    catch {chan event $chan readable {}}
    catch {chan event $chan writable {}}
    set held [dict get $Links($link) wait]
    dict set Links($link) wait {}
    # A child that has closed its stdout may be about to go by itself.
    dict set Links($link) killat [expr {[tacky::clock milliseconds] + ($reason in {stopped exited} ? $KILL_MS : 0)}]
    dict set Links($link) out {}
    tacky::clock after cancel [dict get $Links($link) pause]
    catch {chan close $chan}
    dict for {id w} $held { Run [lindex $w 0] [dict create status unavailable text $text] }
    Look $link
}

proc ::tacky::core::child::Look {link} {
    variable Links
    variable KILL_MS
    variable LOOK_MS
    if {![info exists Links($link)]} return
    set pid [dict get $Links($link) pid]
    if {[Gone $pid]} {
        set l $Links($link)
        unset Links($link)
        tacky::clock after 0 [list ::tacky::core::child::Run [dict get $l o -onend] [dict get $l reason] [dict get $l text]]
        return
    }
    set now [tacky::clock milliseconds]
    if {$now >= [dict get $Links($link) killat]} {
        set n [dict get [dict incr Links($link) signals] signals]
        dict set Links($link) killat [expr {$now + $KILL_MS}]
        # The shell's own `kill`: an image need not have the program.
        catch {exec /bin/sh -c {kill -s "$0" "$1"} [expr {$n == 1 ? "TERM" : "KILL"}] $pid 2>@1}
        if {$n == 1 && [dict get $Links($link) reason] in {stopped exited}} {
            dict append Links($link) text "; it had to be killed"
        }
    }
    tacky::clock after $LOOK_MS [list ::tacky::core::child::Look $link]
}

# Whether the child PID, whose channel is closed, has ended. Tcl keeps the
# status of what it started until it is asked for: asked for and purged here,
# a number is not the child's any more.
proc ::tacky::core::child::Gone {pid} {
    if {[catch {tcl::process status $pid} st]} { return 1 }
    if {![dict exists $st $pid]} { return 1 }
    expr {[dict get $st $pid] ne ""}
}
