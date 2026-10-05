# Loads the freshly-built rtcmv.so by absolute path (arg 1) and exercises
# the ::another_rtc::video:: lifecycle surface. No network - a full loopback lives in
# the C test_loopback. Run under RTCMV_CAMERA=test.

if {[llength $argv] != 1} { puts stderr "usage: $argv0 /path/to/rtcmv.so"; exit 2 }
set so [lindex $argv 0]
load $so Anotherrtcvideo

proc check {cond msg} {
    if {!$cond} { puts stderr "FAIL: $msg"; exit 1 }
    puts "ok: $msg"
}

check [expr {[package require another_rtc::video] eq "0.1.0"}] "package require another_rtc::video -> 0.1.0"

::another_rtc::video::set-log-level warning

set cams [::another_rtc::video::enumerate-cameras]
check [expr {[llength $cams] >= 1}] "enumerate-cameras returns >= 1 (RTCMV_CAMERA=test)"
set seen_test 0
foreach c $cams { if {[dict get $c id] eq "test"} { set seen_test 1 } }
check $seen_test "test camera present in enumeration"

set s [::another_rtc::video::sender::new -device-id test -width 320 -height 240 -fps 15 -preview 1]
check [string is integer -strict $s] "sender::new -> handle"
check [expr {[::another_rtc::video::sender::set-enabled $s 0] == 0}] "sender::set-enabled"
check [expr {[::another_rtc::video::sender::request-keyframe $s] == 0}] "sender::request-keyframe"

set dir [file tempdir rtcmv-tcl]
set r [::another_rtc::video::receiver::new -stream-dir $dir]
check [string is integer -strict $r] "receiver::new -> handle"
check [catch {::another_rtc::video::receiver::stream $r}] "no stream before attach"
check [catch {::another_rtc::video::sender::preview-stream $s}] "no preview stream before attach"

set st [::another_rtc::video::stream::create -dir $dir]
set name [dict get $st name]
check [expr {[file dirname $name] eq $dir}] "stream::create -> a socket in -dir"
check [expr {[::another_rtc::video::stream::publish [dict get $st handle] 16 8] == 0}] "stream::publish"
check [catch {::another_rtc::video::stream::publish [dict get $st handle] 16 8 -y abc}] "short plane errors"
check [expr {[::another_rtc::video::stream::sweep $dir] == 0}] "sweep leaves a live stream alone"
::another_rtc::video::stream::close [dict get $st handle]
check [expr {![file exists $name]}] "stream::close removes the socket"
file delete $dir

check [catch {::another_rtc::video::sender::start 99999}] "unknown sender handle errors"

# The calls that fail in the library come back as RTCMV failure errors.
set V ::another_rtc::video
check [expr {[catch {${V}::sender::attach $s 99999} m opts] && $m eq "rtcmv error"
             && [dict get $opts -errorcode] eq {RTCMV failure}}] "attach to no track -> RTCMV failure"
check [catch {${V}::sender::set-bitrate $s 300000}] "set-bitrate before any frame (no encoder) errors"
check [catch {${V}::sender::set-bitrate $s fast}] "set-bitrate takes an integer"
check [expr {[${V}::sender::reopen $s -device-id test] == 0}] "sender::reopen onto the test camera"
check [expr {[${V}::sender::reopen $s] == 0}] "sender::reopen with no id (RTCMV_CAMERA=test)"
check [catch {${V}::sender::reopen $s -device-id}] "sender::reopen wrong # args"
check [expr {[${V}::sender::detach $s] == 0}] "sender::detach of a detached sender"
check [expr {[${V}::receiver::detach $r] == 0}] "receiver::detach of a detached receiver"
check [catch {${V}::receiver::attach $r 99999}] "receiver::attach to no track errors"
check [catch {${V}::receiver::attach $r x}] "receiver::attach takes an integer track"
check [expr {[${V}::receiver::start $r] == 0}] "receiver::start"
check [catch {${V}::stream::create -dir /[string repeat d 300]}] "stream::create in a too-deep dir errors"
set st [${V}::stream::create]
check [catch {${V}::stream::publish [dict get $st handle] 16 8 -v abc}] "short v plane errors"
check [catch {${V}::stream::publish [dict get $st handle] 0 8}] "zero width errors"
${V}::stream::close [dict get $st handle]
check [catch {${V}::set-log-level loud}] "unknown log level errors"

# Log events queued for a callback that is then cleared are dropped, not
# delivered to it later.
set ::logged {}
proc logcb {id level msg} { lappend ::logged $level $msg }
${V}::set-log-level error logcb
catch {${V}::sender::attach $s 99998}
${V}::set-log-level none
update
check [expr {$::logged eq {}}] "queued log events are dropped with the callback"

# A callback that is not a well-formed list is called as one command word.
proc "odd \{" {id level msg} { lappend ::logged $level $msg }
${V}::set-log-level error "odd \{"
catch {${V}::sender::attach $s 99997}
update
${V}::set-log-level warning
check [expr {[llength $::logged] == 2 && [lindex $::logged 0] eq "error"
             && [string match "*no VP8 payload type on track 99997*" [lindex $::logged 1]]}] \
    "a callback that is no list is one command word"

# A sink set by an interpreter that is then deleted is dropped with it:
# the lines rtc-mv logs afterwards go nowhere near the dead interpreter
# (nor the sink it had, reached here through an alias), and a sink set by
# a live interpreter afterwards hears them as usual.
set ::reached {}
proc reached {args} { lappend ::reached $args }
interp create child
child alias reached reached
child eval [list load $so Anotherrtcvideo]
child eval {::another_rtc::video::set-log-level error reached}
catch {${V}::sender::attach $s 99996}
update
check [expr {[llength $::reached] > 0}] "the child's sink hears lines while it lives"
set ::reached {}
# A line queued for the child and not yet dispatched when it goes.
catch {${V}::sender::attach $s 99995}
interp delete child
catch {${V}::sender::attach $s 99994}
after 50
update
check [expr {[llength $::reached] == 0}] "no line reaches a deleted interpreter's sink"
set ::heard {}
proc heard {id level msg} { lappend ::heard $level $msg }
${V}::set-log-level error heard
catch {${V}::sender::attach $s 99993}
update
${V}::set-log-level warning
check [expr {[string match "*no VP8 payload type on track 99993*" [lindex $::heard 1]]}] \
    "a live interpreter's sink hears lines after the child was deleted"

check [expr {[::another_rtc::video::sender::destroy $s] == 0}] "sender::destroy"
check [expr {[::another_rtc::video::receiver::destroy $r] == 0}] "receiver::destroy"
check [catch {::another_rtc::video::sender::destroy $s}] "double destroy errors"

puts "test_tcl_rtcmv: OK"
