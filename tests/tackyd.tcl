# dist/tackyd-json's ends: how it stops, and frames that do not arrive in
# one piece. examples/tackyd-json/test.tcl speaks the protocol to it; this
# file checks the framing embed/tackyd.c does itself.
#
#   tclsh9.0 tests/tackyd.tcl path-to-tackyd-json
#
# Each case starts a daemon of its own and waits for its exit status.

set bin [lindex $argv 0]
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

proc start {} {
    set p [open "|[list $::bin --transient 1 --media-backend remote --data-dir $::dir \
                       --cache-dir $::dir --config-dir $::dir] 2>@stderr" r+]
    fconfigure $p -translation binary -buffering none -blocking 1
    return $p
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

# SIGTERM, with stdin still open.
set p [start]
puts -nonewline $p [frame {["account","list",{},1]}]
check "the daemon answers" {[reply $p 1] ne ""}
exec kill -TERM [pid $p]
check "SIGTERM stops it" {[ends_by_itself $p 10000]}
check "SIGTERM exits 0" {[status $p] == 0}

# Length lines out of step: not a number, and no newline where one must be.
foreach {name bytes} {
    "a length line that is not a number exits 1" "12x\n{}"
    "a length line with no end exits 1"          "1234567890123"
} {
    set p [start]
    puts -nonewline $p $bytes
    check $name {[ends_by_itself $p 10000] && [status $p] == 1}
}

file delete -force $dir
if {$fails} {
    puts "FAILED: $fails"
    exit 1
}
puts "tackyd-json ends: all checks passed"
