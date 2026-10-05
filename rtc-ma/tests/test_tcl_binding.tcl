# The ::tacky::media::datachannel::audio:: commands on miniaudio's null
# backend: every command's argument checking, the handle registry, and the
# logger's hop from rtc-ma's threads to this one.
#
# Loads the module by absolute path (argv 0), as test_tcl_device_id.tcl does:
# rtcma_testnull.so, the binding over the test-only rtcma_testnull, since the
# shipped rtcma has no null backend.
# Runs only where the null device is the active backend (a container, a CI
# box: no sound card, nothing opened, nothing heard) and exits 77 -- ctest's
# skip -- elsewhere, where test_tcl_device_id (audible) covers the real one.

if {[llength $argv] < 1} {
    puts stderr "usage: tclsh test_tcl_binding.tcl <path-to-rtcma.so>"
    exit 2
}
load [lindex $argv 0] Tackymediaaudio
namespace path ::tacky::media::datachannel::audio

set devs [enumerate-devices]
set pb [dict get $devs playback]
if {[llength $pb] == 0 || ![string match null:* [dict get [lindex $pb 0] id]]} {
    puts stderr "skip: a real audio backend is active"
    exit 77
}

set failures 0
proc fail {msg} { global failures; puts stderr "FAIL: $msg"; incr failures }

# Expect an error whose message matches the glob (and, given, the errorCode).
proc refuses {script pattern {code {}}} {
    if {![catch {uplevel 1 $script} msg opts]} {
        fail "no error from: $script (got $msg)"
        return
    }
    if {![string match $pattern $msg]} {
        fail "$script: message '$msg' does not match '$pattern'"
    }
    if {$code ne {} && [dict get $opts -errorcode] ne $code} {
        fail "$script: errorCode [dict get $opts -errorcode], want $code"
    }
}

# -- enumerate-devices -------------------------------------------------
refuses {enumerate-devices extra} {wrong # args*}
set entry [lindex $pb 0]
if {[dict get $entry id] ne "null:0" || ![dict get $entry default]} {
    fail "null playback device reported as $entry"
}
if {[llength [dict get $devs capture]] < 1} { fail "no null capture device" }

# -- player ------------------------------------------------------------
refuses {player::new -channels} {option -channels requires a value}
refuses {player::new -channels two} {expected integer*}
refuses {player::new -payload-type x} {expected integer*}
refuses {player::new -bogus 1} {unknown option: -bogus}
refuses {player::new -channels 3} {rtcma error} {RTCMA failure}
refuses {player::new -device-id alsa:default} {rtcma error} {RTCMA failure}

refuses {player::new -payload-type -1} {-payload-type must be between 0 and 127, got -1}
refuses {player::new -payload-type 128} {-payload-type must be between 0 and 127, got 128}

set p [player::new -channels 2 -payload-type 111 -device-id null:0]
set p2 [player::new -device-id ""]
set p3 [player::new -payload-type 127 -device-id null:0]
player::destroy $p3
if {$p == $p2} { fail "two players share handle $p" }

refuses {player::start} {wrong # args*}
refuses {player::start nope} {expected integer*}
refuses {player::start 424242} {invalid player handle: 424242} {RTCMA invalid-handle}
if {[player::start $p] != 0} { fail "player::start" }
if {[player::start $p] != 0} { fail "player::start twice" }

refuses {player::reopen} {wrong # args*}
refuses {player::reopen 424242} {invalid player handle*}
refuses {player::reopen $p -device-id} {option -device-id requires a value}
refuses {player::reopen $p -channels 1} {unknown option: -channels}
refuses {player::reopen $p -device-id pulse:x} {rtcma error}
player::reopen $p
player::reopen $p -device-id ""
player::reopen $p -device-id null:0

refuses {player::attach $p} {wrong # args*}
refuses {player::attach 424242 1} {invalid player handle*}
refuses {player::attach $p x} {expected integer*}
refuses {player::attach $p 987654} {rtcma error} {RTCMA failure}
refuses {player::detach} {wrong # args*}
refuses {player::detach 424242} {invalid player handle*}
player::detach $p

refuses {player::set-volume $p} {wrong # args*}
refuses {player::set-volume 424242 0.5} {invalid player handle*}
refuses {player::set-volume $p loud} {expected floating-point*}
refuses {player::set-volume $p 1.5} {rtcma error}
player::set-volume $p 0.3

refuses {player::destroy} {wrong # args*}
refuses {player::destroy x} {expected integer*}
refuses {player::destroy 424242} {invalid player handle: 424242} {RTCMA invalid-handle}

# -- capturer ----------------------------------------------------------
refuses {capturer::new -device-id} {option -device-id requires a value}
refuses {capturer::new -channels x} {expected integer*}
refuses {capturer::new -payload-type x} {expected integer*}
refuses {capturer::new -loud 1} {unknown option: -loud}
refuses {capturer::new -channels 5} {-channels must be 0, 1, or 2}
refuses {capturer::new -device-id null:mic} {rtcma error}
refuses {capturer::new -payload-type -1} {-payload-type must be between 0 and 127, got -1}
refuses {capturer::new -payload-type 200} {-payload-type must be between 0 and 127, got 200}

set c [capturer::new -channels 1 -payload-type 111 -device-id null:0]

# A handle of the other kind is not a handle of this kind.
refuses {player::start $c} "invalid player handle: $c"
refuses {capturer::start $p} "invalid capturer handle: $p"
refuses {capturer::destroy $p} "invalid capturer handle: $p"

refuses {capturer::start} {wrong # args*}
refuses {capturer::start 424242} {invalid capturer handle*}
capturer::start $c
refuses {capturer::reopen} {wrong # args*}
refuses {capturer::reopen 424242} {invalid capturer handle*}
refuses {capturer::reopen $c -device-id} {option -device-id requires a value}
refuses {capturer::reopen $c -x y} {unknown option: -x}
refuses {capturer::reopen $c -device-id null:} {rtcma error}
capturer::reopen $c
capturer::reopen $c -device-id null:0
refuses {capturer::attach $c} {wrong # args*}
refuses {capturer::attach 424242 1} {invalid capturer handle*}
refuses {capturer::attach $c x} {expected integer*}
refuses {capturer::attach $c 987654} {rtcma error}
refuses {capturer::detach} {wrong # args*}
refuses {capturer::detach 424242} {invalid capturer handle*}
capturer::detach $c
refuses {capturer::set-volume $c} {wrong # args*}
refuses {capturer::set-volume 424242 1} {invalid capturer handle*}
refuses {capturer::set-volume $c x} {expected floating-point*}
refuses {capturer::set-volume $c -1} {rtcma error}
capturer::set-volume $c 0
refuses {capturer::destroy} {wrong # args*}
refuses {capturer::destroy 424242} {invalid capturer handle*}
capturer::destroy $c
refuses {capturer::destroy $c} "invalid capturer handle: $c"

player::destroy $p2
player::destroy $p
refuses {player::destroy $p} "invalid player handle: $p"

# -- set-log-level -----------------------------------------------------
refuses {set-log-level} {wrong # args*}
refuses {set-log-level info a b} {wrong # args*}
refuses {set-log-level loud} {bad log-level "loud"*}

# A callback hears each line on this thread as {prefix 0 level message}.
set heard {}
proc sink {tag id level msg} { lappend ::heard [list $tag $id $level $msg] }
set-log-level info {sink T}
set h [player::new]
player::destroy $h
update
set backend [lsearch -inline -glob $heard {T 0 info {rtcma: player backend=Null *}}]
if {$backend eq ""} { fail "no player backend line heard: $heard" }
if {[lsearch -glob $heard {T 0 info {rtcma: player stats:*}}] < 0} {
    fail "no player stats line heard: $heard"
}

# A callback that fails goes to bgerror.
set bg {}
proc bgerror {msg} { lappend ::bg $msg }
proc badsink {args} { error "sink broke" }
set-log-level warning badsink
set h [capturer::new]
catch {capturer::reopen $h -device-id alsa:x}
update
if {[lsearch $bg "sink broke"] < 0} { fail "a failing sink did not reach bgerror: $bg" }

# A prefix that is not a list is called as one word.
set bg {}
set-log-level warning "\{unbalanced"
catch {capturer::reopen $h -device-id alsa:x}
update
if {[llength $bg] == 0} { fail "the unbalanced prefix was not tried as a command" }

# Clearing the callback drops what is still queued: nothing reaches the
# old sink after it is gone.
set heard {}
set-log-level info {sink U}
catch {capturer::reopen $h -device-id alsa:x}
set-log-level info ""
update
if {[llength $heard] != 0} { fail "lines arrived after the sink was cleared: $heard" }

# No callback: rtc-ma writes to stderr (a line is expected below).
set-log-level warning
catch {capturer::reopen $h -device-id alsa:x}
set-log-level none
capturer::destroy $h

# A sink set by an interpreter that is then deleted is dropped with it:
# the lines rtc-ma logs afterwards go nowhere near the dead interpreter
# (nor the sink it had, reached here through an alias), and a sink set
# by a live interpreter afterwards hears them as usual.
set reached {}
proc reached {args} { lappend ::reached $args }
interp create child
child alias reached reached
child eval [list load [lindex $argv 0] Tackymediaaudio]
child eval {::tacky::media::datachannel::audio::set-log-level info reached}
set h [player::new]
update
if {[llength $reached] == 0} { fail "the child's sink heard nothing while it lived" }
set reached {}
interp delete child
player::destroy $h
set h [player::new]
player::destroy $h
after 50
update
if {[llength $reached] != 0} { fail "lines reached the deleted interpreter's sink: $reached" }
set heard {}
set-log-level info {sink V}
set h [player::new]
player::destroy $h
update
if {[lsearch -glob $heard {V 0 info {rtcma: player backend=Null *}}] < 0} {
    fail "no line heard after the child was deleted: $heard"
}
set-log-level none

# A sink that clears itself while it handles a line: the line in hand is
# not freed under it, and the lines still queued are dropped, not heard.
set heard {}
proc selfclear {tag id level msg} {
    lappend ::heard $msg
    ::tacky::media::datachannel::audio::set-log-level none ""
}
set-log-level info {selfclear S}
set h [player::new]
player::destroy $h
update
if {[llength $heard] != 1} {
    fail "a sink that cleared itself heard [llength $heard] lines: $heard"
}

# An interpreter that already has another version of the package refuses
# the load: the binding reports the conflict rather than replacing it.
interp create pkgchild
pkgchild eval {package provide tackymedia::datachannel::audio 0.0.1}
if {![catch {pkgchild eval [list load [lindex $argv 0] Tackymediaaudio]} msg]} {
    fail "a load over another version of the package succeeded"
} elseif {![string match "conflicting versions provided*" $msg]} {
    fail "a load over another version failed with: $msg"
}
interp delete pkgchild

if {$failures > 0} {
    puts stderr "tcl binding test: $failures failure(s)"
    exit 1
}
puts "tcl binding test ok."
exit 0
