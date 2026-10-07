# tacky::media::view against a real Tk photo image: the binding's preview
# stream of rtc-mv's synthetic camera (RTCMV_CAMERA=test) is opened in a
# view, and the pixels the view blitted are read back with `$photo get` to
# confirm the CPU I420->RGBA path is exact.
#
# Needs a display: deps.mk's test-media runs it under xvfb-run, where the
# viewer was built (Tk's headers).
#   RTCMV_CAMERA=test wish9.0 test_view.tcl <dir with tackymedia.so and tackymedia_view.so>
#
# Until 2026-10-07 the frames came from another_rtc::video's stream writer,
# published by hand; the binding has no writer of its own, so the frames are
# the camera's, whose pattern is known (rtc-mv/src/rtcmv_camera_test.c).

package require Tk

if {[llength $argv] != 1} {
    puts stderr "usage: $argv0 <dir with tackymedia.so and tackymedia_view.so>"
    exit 2
}
lappend auto_path [file normalize [lindex $argv 0]]
package require tacky::media::rtc
package require tacky::media::view

set failed 0
proc check {cond msg} {
    if {!$cond} { puts stderr "FAIL: $msg"; set ::failed 1; return }
    puts "ok: $msg"
}

# Same BT.601 integer math as view.c's i420_to_rgba, so the expected value is
# derived, not eyeballed.
proc expect_rgb {y u v} {
    set c [expr {$y - 16}]
    set d [expr {$u - 128}]
    set e [expr {$v - 128}]
    set clamp {x {expr {$x < 0 ? 0 : ($x > 255 ? 255 : $x)}}}
    set r [apply $clamp [expr {(298*$c + 409*$e + 128) >> 8}]]
    set g [apply $clamp [expr {(298*$c - 100*$d - 208*$e + 128) >> 8}]]
    set b [apply $clamp [expr {(298*$c + 516*$d + 128) >> 8}]]
    return [list $r $g $b]
}

# The test camera's frame $t at row 0, columns 0 and 1: Y is a diagonal
# sweep with the bar of column 0 inverted on odd frames, U alternates per
# frame, V grows by two a frame. Both columns share one chroma sample.
proc camera_pixels {t} {
    set flip [expr {($t & 1) ? 0x80 : 0}]
    set u [expr {($t & 1) ? 192 : 64}]
    set v [expr {(128 + 2*$t) & 0xFF}]
    return [list [expect_rgb [expr {((4*$t) & 0xFF) ^ $flip}] $u $v] \
                 [expect_rgb [expr {((1 + 4*$t) & 0xFF) ^ $flip}] $u $v]]
}

# Is what the photo shows at (0,0) and (1,0) one of the camera's frames?
proc shows_a_frame {photo} {
    if {[image width $photo] < 2} { return 0 }
    set got [list [lrange [$photo get 0 0] 0 2] [lrange [$photo get 1 0] 0 2]]
    for {set t 0} {$t < 4096} {incr t} {
        if {[camera_pixels $t] eq $got} { return 1 }
    }
    return 0
}

proc wait_for {script} {
    for {set i 0} {$i < 400} {incr i} {
        update
        if {[uplevel 1 [list expr $script]]} { return 1 }
        after 10
    }
    return 0
}

# A pc with a video sender on the test camera: its preview stream is the
# videoChannel the binding reports.
proc on_event {pc type args} {
    if {$type eq "videoChannel"} { set ::stream [dict get $args channel name] }
}
set dir [file tempdir tackymedia-view]
set h [::tacky::media::rtc::open -command on_event -frame-dir $dir]
::tacky::media::rtc::create-peer $h p -bind-address 127.0.0.1
::tacky::media::rtc::add-track $h p cam -kind video -direction sendonly
::tacky::media::rtc::attach-video-sender $h p cam -device-id test
check [wait_for {[info exists ::stream]}] "the preview stream is reported"

image create photo view_test
set view [::tacky::media::view::open $::stream view_test]
check [string is integer -strict $view] "view::open -> handle"
check [wait_for {[shows_a_frame view_test]}] \
    "the camera's frames reach the photo without polling, converted exactly"
check [expr {[image width view_test] > 0 && [image height view_test] > 0}] \
    "the photo takes the frame's size ([image width view_test]x[image height view_test])"

# A reopened view is sent the last frame at once.
::tacky::media::view::close $view
image delete view_test
image create photo view_test
set view [::tacky::media::view::open $::stream view_test]
check [wait_for {[shows_a_frame view_test]}] "a reopened view shows the stream again"
::tacky::media::view::close $view

check [expr {[catch {::tacky::media::view::close $view} err] && $::errorCode eq {TACKY tacky::media::view -1 INVALID}}] \
    "a closed view's handle is refused, INVALID ($err)"
check [expr {[catch {::tacky::media::view::open [file join $dir tv-none.sock] view_test}] && $::errorCode eq {TACKY tacky::media::view -8 FAILURE}}] \
    "a stream nobody serves is refused, FAILURE"

# A view opened by an interpreter that is then deleted is closed with it: its
# stream (the socket the view opened, seen in /proc/self/fd) is gone, so the
# frames that keep coming run no channel handler against the dead
# interpreter; and this interpreter's own view still works.
proc sockets {} {
    set out {}
    foreach fd [glob -nocomplain -directory /proc/self/fd *] {
        if {![catch {file readlink $fd} l] && [string match socket:* $l]} { lappend out $l }
    }
    return $out
}
interp create viewchild
viewchild eval [list set auto_path $auto_path]
viewchild eval {package require Tk; package require tacky::media::view; image create photo childphoto}
set before [sockets]
viewchild eval [list ::tacky::media::view::open $::stream childphoto]
set opened [lmap s [sockets] {expr {$s in $before ? [continue] : $s}}]
check [wait_for {[viewchild eval {image width childphoto}] > 0}] "the child's view shows the stream"
interp delete viewchild
after 300
update
set now [sockets]
set gone [lmap s $opened {expr {$s in $now ? [continue] : $s}}]
check [expr {[llength $opened] >= 1 && [llength $gone] >= 1}] \
    "deleting the view's interpreter closes the view's stream: no frame after it runs anything against that interpreter"
image delete view_test
image create photo view_test
set view [::tacky::media::view::open $::stream view_test]
check [wait_for {[shows_a_frame view_test]}] "a view of this interpreter still shows the stream"
::tacky::media::view::close $view

::tacky::media::rtc::close $h
image delete view_test
file delete -force $dir

if {$failed} { puts stderr "test_view: FAILED"; exit 1 }
puts "test_view: OK"
exit 0
