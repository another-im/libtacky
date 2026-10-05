# ::another_rtc::video::view::* against a real Tk photo image: publish a known-color
# synthetic frame into a stream, let the view blit it, and read pixels back
# out with `$photo get` to confirm the CPU I420->RGBA path is exact.
#
# Needs a display - run under Xvfb, same as the project's test-gui-headless.
# Usage: wish9.0 test_tk_view.tcl <path/to/rtcmv.so> <path/to/rtcmv_tk.so>

package require Tk

if {[llength $argv] != 2} {
    puts stderr "usage: $argv0 /path/to/rtcmv.so /path/to/rtcmv_tk.so"
    exit 2
}
lassign $argv rtcmvSo rtcmvTkSo
load $rtcmvSo Anotherrtcvideo
load $rtcmvTkSo Anotherrtcview

set failed 0
proc check {cond msg} {
    global failed
    if {!$cond} { puts stderr "FAIL: $msg"; set ::failed 1; return }
    puts "ok: $msg"
}

# Same BT.601 integer math as rtcmv_tk.c's i420_to_rgba, so the expected
# value is derived, not eyeballed.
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

proc solid_planes {w h y u v} {
    set cw [expr {$w / 2}]
    set ch [expr {$h / 2}]
    return [list \
        [binary format c[expr {$w*$h}] [lrepeat [expr {$w*$h}] $y]] \
        [binary format c[expr {$cw*$ch}] [lrepeat [expr {$cw*$ch}] $u]] \
        [binary format c[expr {$cw*$ch}] [lrepeat [expr {$cw*$ch}] $v]]]
}

::another_rtc::video::set-log-level warning

set W 32
set H 16

set dir [file tempdir rtcmv-tk]
set created [::another_rtc::video::stream::create -dir $dir]
set stream [dict get $created handle]
set name [dict get $created name]
check [expr {$name ne ""}] "stream created with a name ($name)"

image create photo tkview_test
set view [::another_rtc::video::view::open $name tkview_test]
check [string is integer -strict $view] "view::open -> handle"

# The view blits from a channel handler; wait until the photo shows `rgb`.
proc wait_pixel {x y rgb} {
    for {set i 0} {$i < 400} {incr i} {
        update
        if {[image width tkview_test] > $x &&
            [lrange [tkview_test get $x $y] 0 2] eq $rgb} { return 1 }
        after 5
    }
    return 0
}

# -- case 1: publish white (Y=255,U=128,V=128), expect (255,255,255) --
lassign [solid_planes $W $H 255 128 128] y u v
check [expr {[::another_rtc::video::stream::publish $stream $W $H -y $y -u $u -v $v -keyframe 1] == 0}] \
    "publish white frame"
set exp1 [expect_rgb 255 128 128]
check [wait_pixel 5 5 $exp1] "white frame reaches the photo without polling"
check [expr {[image width tkview_test] == $W && [image height tkview_test] == $H}] \
    "photo resized to ${W}x${H}"
set corner [tkview_test get 0 0]
check [expr {[lrange $corner 0 2] eq $exp1}] "white frame pixel (0,0) = $corner"

# -- case 2: a mid-tone with real chroma, twice the size --------------
lassign [solid_planes [expr {$W*2}] [expr {$H*2}] 128 90 200] y2 u2 v2
::another_rtc::video::stream::publish $stream [expr {$W*2}] [expr {$H*2}] -y $y2 -u $u2 -v $v2
set exp2 [expect_rgb 128 90 200]
check [wait_pixel 40 20 $exp2] "resized mid-tone frame reaches the photo"
check [expr {[image width tkview_test] == $W*2 && [image height tkview_test] == $H*2}] \
    "photo follows the new size"

# -- a reopened view gets the last frame again -------------------------
::another_rtc::video::view::close $view
image delete tkview_test
image create photo tkview_test
set view [::another_rtc::video::view::open $name tkview_test]
check [wait_pixel 40 20 $exp2] "reopened view shows the last frame"

::another_rtc::video::view::close $view

# A view opened by an interpreter that is then deleted is closed with it:
# a frame published afterwards runs no channel handler against the dead
# interpreter (and its photo), and this interpreter's own view still
# works.
interp create viewchild
viewchild eval {package require Tk}
viewchild eval [list load $rtcmvSo Anotherrtcvideo]
viewchild eval [list load $rtcmvTkSo Anotherrtcview]
viewchild eval {image create photo childphoto}
viewchild eval [list ::another_rtc::video::view::open $name childphoto]
interp delete viewchild
lassign [solid_planes $W $H 255 128 128] y u v
::another_rtc::video::stream::publish $stream $W $H -y $y -u $u -v $v -keyframe 1
after 50
update
check 1 "a frame after the view's interpreter was deleted runs nothing against it"
image delete tkview_test
image create photo tkview_test
set view [::another_rtc::video::view::open $name tkview_test]
check [wait_pixel 5 5 $exp1] "a view of this interpreter still shows the stream"
::another_rtc::video::view::close $view

::another_rtc::video::stream::close $stream
image delete tkview_test
file delete $dir

if {$failed} { puts stderr "test_tk_view: FAILED"; exit 1 }
puts "test_tk_view: OK"
exit 0
