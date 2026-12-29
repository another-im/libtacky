# dist/tackyd-json's ends: how it stops (a parent that stopped reading
# included), stdin that ends inside a frame or was never open, frames
# that do not arrive in one piece, and the error reply with and without
# --error-detail. examples/tackyd-json/test.tcl speaks the
# protocol to it; this file checks the framing embed/tackyd.c does itself.
#
#   tclsh9.0 tests/tackyd.tcl path-to-tackyd-json ?signals 0|1?
#
# signals 0 is for the Windows daemon under wine, by a script that runs
# `wine dist/tackyd-json.exe "$@"`: no signal reaches it, nor a closed stdin.
#
# Each case starts a daemon of its own and waits for its exit status.

set bin [lindex $argv 0]
set signals [expr {[llength $argv] > 1 ? [lindex $argv 1] : 1}]
set dir [file join [file tempdir] tackyd-ends-[pid]]
file mkdir $dir
set fails 0

proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} {
        puts "ok   $name"
    } else {
        puts "FAIL $name"
        incr ::fails
    }
}

proc daemon_args {} {
    list --transient 1 --media-backend remote --data-dir $::dir --cache-dir $::dir --config-dir $::dir
}

# The daemon, its stderr to ours, or to the file `err`; args are options more.
proc start {{err ""} args} {
    set to [expr {$err eq "" ? "2>@stderr" : "2>$err"}]
    set p [open "|[list $::bin {*}[daemon_args] {*}$args] $to" r+]
    fconfigure $p -translation binary -buffering none -blocking 1
    return $p
}

# Whether process `pid` has exited (a zombie, or gone) within `ms`, read
# from /proc without reading its stdout.
proc exits_within {pid ms} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $end} {
        if {[catch {open /proc/$pid/stat} f]} { return 1 }
        set st [read $f]
        close $f
        if {[regexp {\) (\S)} $st -> state] && $state eq "Z"} { return 1 }
        after 50
    }
    return 0
}

proc slurp {path} {
    set f [open $path]
    set d [read $f]
    close $f
    return $d
}

proc frame {json} {
    set bytes [encoding convertto utf-8 $json]
    return "[string length $bytes]\n$bytes"
}

# The next frame the daemon writes, decoded; "" at its end.
proc next_frame {p} {
    if {[gets $p len] < 0} { return "" }
    return [encoding convertfrom utf-8 [read $p $len]]
}

# Frames until the one answering `token`.
proc reply {p token} {
    while {[set f [next_frame $p]] ne ""} {
        if {[regexp "^\\\[\"(result|error)\",$token," $f]} { return $f }
    }
    return ""
}

# Whether the daemon ends its stdout (exits) within `ms`, by itself: its
# stdin stays open.
proc ends_by_itself {p ms} {
    fconfigure $p -blocking 0
    set ::ended 0
    fileevent $p readable [list apply {{p} { read $p; if {[eof $p]} { set ::ended 1 } }} $p]
    set timer [after $ms {set ::ended 0}]
    vwait ::ended
    after cancel $timer
    fileevent $p readable {}
    fconfigure $p -blocking 1
    return $::ended
}

# The exit status once the daemon is gone: 0, the code, or the signal.
proc status {p} {
    if {![catch {close $p} msg opts]} { return 0 }
    lassign [dict get $opts -errorcode] kind pid code
    return [expr {$kind eq "CHILDSTATUS" ? $code : "$kind $code"}]
}

# A frame split between two writes, two frames in one write, and a frame
# larger than one read of the daemon's; then stdin's end.
set p [start]
set req [frame {["account","list",{},1]}]
puts -nonewline $p [string range $req 0 5]
after 200
puts -nonewline $p [string range $req 6 end]
set big [string repeat x 200000]
puts -nonewline $p "[frame "\[\"setting\",\"set\",{\"key\":\"big\",\"value\":\"$big\"}\]"][frame {["setting","get",{"key":"big"},2]}]"
check "a frame written in two pieces is answered" {[string match {*,1,*} [reply $p 1]]}
check "a frame larger than one read comes back whole" {[string length [reply $p 2]] > 200000}
close $p write
check "the end of stdin exits 0" {[status $p] == 0}

# A parent that stops reading and closes stdin: the replies fill the pipe, a
# write waits, and the stop bounds it all the same.
set p [start]
set big [string repeat x 300000]
puts -nonewline $p [frame "\[\"setting\",\"set\",{\"key\":\"big\",\"value\":\"$big\"}\]"]
for {set i 10} {$i < 14} {incr i} {
    puts -nonewline $p [frame "\[\"setting\",\"get\",{\"key\":\"big\"},$i\]"]
}
after 2000
set pid [pid $p]
set t0 [clock milliseconds]
close $p write
set gone [exits_within $pid 15000]
set took [expr {[clock milliseconds] - $t0}]
if {!$gone} { catch {exec kill -KILL $pid} }
check "a parent that stopped reading and closes stdin sees the daemon exit ($took ms)" {$gone && $took < 6000}
check "with 0" {[status $p] == 0}

if {$signals} {
# SIGTERM, with stdin still open.
set p [start]
puts -nonewline $p [frame {["account","list",{},1]}]
check "the daemon answers" {[reply $p 1] ne ""}
exec kill -TERM [pid $p]
check "SIGTERM stops it" {[ends_by_itself $p 10000]}
check "SIGTERM exits 0" {[status $p] == 0}

# A parent that stops reading, so the daemon's replies fill the pipe and its
# writes wait, and then sends SIGTERM: once stopping its writes give up
# after a bound, and it exits within the reap bound (2 s) and a margin
# rather than never.
set p [start]
set big [string repeat x 300000]
puts -nonewline $p [frame "\[\"setting\",\"set\",{\"key\":\"big\",\"value\":\"$big\"}\]"]
for {set i 10} {$i < 14} {incr i} {
    puts -nonewline $p [frame "\[\"setting\",\"get\",{\"key\":\"big\"},$i\]"]
}
after 2000
set pid [pid $p]
exec kill -TERM $pid
set t0 [clock milliseconds]
set gone [exits_within $pid 15000]
set took [expr {[clock milliseconds] - $t0}]
if {!$gone} { catch {exec kill -KILL $pid} }
check "a parent that stopped reading and sends SIGTERM sees the daemon exit ($took ms)" {$gone && $took < 6000}
fconfigure $p -blocking 0
catch {read $p}
fconfigure $p -blocking 1
check "and exit 0" {[status $p] == 0}
}

# The end of stdin inside a frame: the part is dropped, said so, and the
# exit is 1.
set err [file join $dir err.txt]
set p [start $err]
puts -nonewline $p [frame {["account","list",{},1]}]
check "the daemon answers before it" {[reply $p 1] ne ""}
puts -nonewline $p "40\n\[\"account\""
close $p write
check "stdin ending inside a frame exits 1" {[status $p] == 1}
check "and says so" {[string match "*stdin ended inside a frame*" [slurp $err]]}

# Started with stdin closed: there is nothing to read, said so, exit 1 --
# not a loop on a descriptor that is not there (or one some other open took
# the number of).
if {$signals} {
set p [open "|[list sh -c {exec "$0" "$@" <&-} $bin {*}[daemon_args]] 2>$err" r]
check "a daemon started with stdin closed exits" {[exits_within [pid $p] 10000]}
catch {exec kill -KILL [pid $p]}
check "with 1, saying why" {[status $p] == 1 && [string match "*stdin is not open*" [slurp $err]]}
}

# A frame of 128 MiB arriving over two thousand reads: taken as fast as it
# arrives (each read is not followed by a copy of everything held so far).
set p [start]
set huge "[expr {128 * 1024 * 1024}]\n[string repeat x [expr {128 * 1024 * 1024}]]"
set t0 [clock milliseconds]
puts -nonewline $p $huge
set took [expr {[clock milliseconds] - $t0}]
unset huge
check "a 128 MiB frame is read as fast as it is written ($took ms)" {$took < 5000}
close $p write
catch {status $p}

# Length lines out of step: not a number, and no newline where one must be.
foreach {name bytes} {
    "a length line that is not a number exits 1" "12x\n{}"
    "a length line with no end exits 1"          "1234567890123"
} {
    set p [start]
    puts -nonewline $p $bytes
    check $name {[ends_by_itself $p 10000] && [status $p] == 1}
}

# An error reply as it stands on the pipe: three elements for a host that
# asks for no more, as before 1.5.0, whatever is behind the error; with
# --error-detail 1 a fourth, the library's own code or the condition and type
# a request was refused with (here the library's own answer for an account that
# is not enabled, which needs no server).
foreach {name options code condition} {
    "without --error-detail" {} "" ""
    "with --error-detail 0" {--error-detail 0} "" ""
    "with --error-detail 1" {--error-detail 1} {,{"code":"TACKY SYNC BAD_NS"}} {,{"condition":"undefined-condition","type":"cancel"}}
} {
    set p [start "" {*}$options]
    puts -nonewline $p [frame {["account","add",{"acc":"a@example.invalid","password":"x"},1]}]
    puts -nonewline $p [frame {["sync","set",{"acc":"a@example.invalid","ns":"tacky","key":"k","value":"v"},2]}]
    puts -nonewline $p [frame {["disco","info",{"acc":"a@example.invalid","jid":"example.invalid"},3]}]
    puts -nonewline $p [frame {["nope","nope",{},4]}]
    set got {}
    while {[dict size $got] < 3 && [set f [next_frame $p]] ne ""} {
        if {[regexp {^\["error",([234]),} $f -> token]} { dict set got $token $f }
    }
    set wants [list 2 {["error",2,"sync set: -ns must be `shared` or a name of [a-z0-9.-], at most 64, not `tacky`"} $code \
        3 {["error",3,"account disabled"} $condition 4 {["error",4,"unknown method: nope nope"} ""]
    foreach {token head tail} $wants {
        set want "$head$tail\]"
        set f [dict getdef $got $token ""]
        if {$f ne $want} { puts "     $f" }
        check "an error reply $name (request $token)" {$f eq $want}
    }
    close $p write
    check "and the daemon $name exits 0" {[status $p] == 0}
}

file delete -force $dir
if {$fails} {
    puts "FAILED: $fails"
    exit 1
}
puts "tackyd-json ends: all checks passed"
