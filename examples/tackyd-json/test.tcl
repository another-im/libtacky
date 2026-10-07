# dist/tackyd-json boots, answers the JSON protocol and stops on EOF.
#
#   tclsh9.0 examples/tackyd-json/test.tcl ?path-to-tackyd-json?
#
# The daemon is embed/tackyd.c, a plain C host of tacky.h linking
# libtacky.a, speaking length-prefixed frames on stdin/stdout. The Tcl suites
# drive backend from a checkout and never touch the archive, so this is the one
# check that the binary a GTK client spawns actually comes up: that every
# extension it needs is registered, that its image carries the scripts, and
# that it frames replies the way a host reads them. The Makefile saying
# "dist/tackyd-json ready" proves none of that.
#
# Frames are `<decimal-byte-length>\n<utf8-json>`, not newline-delimited.

set here [file normalize [file dirname [info script]]]
# examples/tackyd-json/ -> the repository root
set root [file dirname [file dirname $here]]
set bin [expr {[llength $argv] ? [lindex $argv 0] : [file join $root dist tackyd-json]}]

if {![file executable $bin]} {
    puts "skip: $bin is not built (make tackyd-json)"
    exit 0
}

set dir [file join [file tempdir] tackyd-smoke-[pid]]
file mkdir $dir

set pipe [open "|[list $bin --transient 1 --media-backend remote --data-dir $dir --cache-dir $dir \
                       --config-dir $dir] 2>@stderr" r+]
fconfigure $pipe -translation binary -buffering none -blocking 0

# The length is the frame's UTF-8 byte count, not its character count.
proc send {json} {
    set bytes [encoding convertto utf-8 $json]
    puts -nonewline $::pipe "[string length $bytes]\n$bytes"
    flush $::pipe
}

set ::buf ""
set ::frames {}
set ::done ""

fileevent $pipe readable {
    append ::buf [read $::pipe]
    while {[set nl [string first "\n" $::buf]] >= 0} {
        set len [string range $::buf 0 $nl-1]
        if {![string is entier -strict $len]} { set ::done "garbled frame header" ; break }
        set start [expr {$nl + 1}]
        if {[string length $::buf] < $start + $len} break
        lappend ::frames [encoding convertfrom utf-8 [string range $::buf $start [expr {$start + $len - 1}]]]
        set ::buf [string range $::buf $start+$len end]
    }
    if {[eof $::pipe]} { set ::done "the daemon exited" }
}

# One of each kind the protocol has: a request that answers from the store, a
# notify with no reply, a request whose answer proves the store took the write,
# and one answered from a callback rather than a return (the media backend's).
send {["storage","status",{},1]}
send {["account","add",{"acc":"alice@example.com","password":"s"}]}
send {["account","list",{},2]}
send {["audio","enumerate_devices",{},3]}
# The media browser's two calls (message media, media_counts) answer typed and empty for an
# account with no history: proof the request reaches the store's v12 vocabulary.
send {["message","media",{"acc":"alice@example.com","chat":"","kind":"media"},4]}
send {["message","media_counts",{"acc":"alice@example.com","chat":""},5]}
# A lone surrogate (JSON.stringify of a string cut inside a pair) and a real
# non-ASCII character, stored and read back: the reply has to be UTF-8 JSON
# with U+FFFD where the half pair was, not a frame the daemon failed to write.
send {["setting","set",{"key":"smoke_text","value":"\ud83d-é"}]}
send {["setting","get",{"key":"smoke_text"},6]}

set timer [after 15000 {set ::done "timed out waiting for replies"}]
proc waited {} {
    foreach want {1 2 3 4 5 6} {
        set seen 0
        foreach f $::frames {
            if {[regexp "^\\\[\"(result|error)\",$want," $f]} { set seen 1; break }
        }
        if {!$seen} { return 0 }
    }
    return 1
}
while {$::done eq "" && ![waited]} { vwait ::frames }
after cancel $timer

# The daemon's stop is EOF on stdin: backend destroyed, every session closed
# politely, exit status 0. The reader above sees the EOF and says so.
set answered [expr {$::done eq ""}]
if {$answered} {
    chan close $pipe write
    set timer [after 15000 {set ::done "still running 15 s after EOF on stdin"}]
    vwait ::done
    after cancel $timer
}
fconfigure $pipe -blocking 1
set exitError [expr {[catch {close $pipe} exitMsg] ? $exitMsg : ""}]
file delete -force $dir

set fails 0
# The replies carry U+FFFD; a container's stdout need not be UTF-8.
fconfigure stdout -encoding utf-8
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} {
        puts "ok   $name"
    } else {
        puts "FAIL $name"
        incr ::fails
    }
}

proc reply {token} {
    foreach f $::frames {
        if {[regexp "^\\\[\"(result|error)\",$token,(.*)\\\]$" $f -> kind body]} {
            return [list $kind $body]
        }
    }
    return {}
}

check "the daemon started and answered" {$answered}
if {!$answered} {
    puts "     $::done"
    puts "     frames seen: $::frames"
    exit 1
}
check "storage reports a plaintext store" {[lindex [reply 1] 1] eq {"plaintext"}}
check "the account it was told to add comes back" \
    {[lindex [reply 2] 1] eq {["alice@example.com"]}}
check "adding an account emitted <Added>" \
    {[lsearch -glob $::frames {*"event","account","Added"*}] >= 0}
# The remote backend (--media-backend remote) leaves devices to the page and
# answers empty lists, through the callback a tokened request carries: an
# answer proves a method that replies late still reaches its token.
check "the remote media backend answers the device query with empty lists" \
    {[lindex [reply 3] 0] eq "result" && [string match {*"playback":\[\]*} [lindex [reply 3] 1]]}

check "message media answers an empty typed page" {[lindex [reply 4] 1] eq {[]}}
check "message media_counts answers every kind at zero" \
    {[lindex [reply 5] 0] eq "result" && [string match {*"media":0*} [lindex [reply 5] 1]]
     && [string match {*"image":0*} [lindex [reply 5] 1]]}

check "a lone surrogate comes back as U+FFFD beside the real character" \
    {[lindex [reply 6] 1] eq "\"\ufffd-\u00e9\""}
check "EOF on stdin ends the daemon with status 0" \
    {$::done eq "the daemon exited" && $exitError eq ""}

if {$fails} {
    puts "FAILED: $fails"
    foreach t {1 2 3 4 5 6} { puts "     reply $t: [string range [reply $t] 0 300]" }
    puts "     after EOF: $::done $exitError"
    exit 1
}
puts "tackyd-json smoke: all checks passed"
