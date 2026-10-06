# Peer handles and the camera's preview: a second createPeer under a live
# handle is refused (it used to replace the first peer, destroying one whose
# connection was never closed), and the handle is free again after
# closePeer. The camera is shared (one capture, one preview stream, held by
# every sender): attachVideoSender twice on one peer keeps the camera and its
# one preview stream, announces no second one and keeps publishing into it
# (a replaced stream used to be freed while the camera still wrote to it);
# and closing one sender leaves the stream open and alive for the other.
# OpenPreview with the backend closed is refused. AddTrack and the video
# attach ops without a track are refused.
#
#   TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/peer_handles.tcl ?lib?

set here [file dirname [file normalize [info script]]]
set tackyLib [expr {[info exists env(TACKY_LIB)] ? $env(TACKY_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] .. tacky_t lib]}]
lappend auto_path $tackyLib
package require tackymedia

set lib [expr {$argc > 0 ? [lindex $argv 0]
                         : [file join [file dirname $here] build libtacky_webrtc.so]}]
load $lib Tackymediawebrtc

set failures {}
array set previews {}

proc check {ok sentence} {
    global failures
    puts "[expr {$ok ? "ok  " : "FAIL"}] $sentence"
    if {!$ok} { lappend failures $sentence }
}

proc onEvent {pc ev} {
    global previews
    if {[dict get $ev type] eq "videoChannel" && [dict get $ev direction] eq "preview"} {
        lappend previews($pc) [dict get $ev channel name]
    }
}

# Frames published into the peer's preview, from the backend's test hook.
proc previewCount {pc} {
    return [dict get [::tacky::media::webrtc::Op test-streams $pc] preview]
}

proc waitUntil {script {ms 5000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        if {[uplevel 1 [list expr $script]]} { return 1 }
        update
        after 20
    }
    return 0
}

set frameDir [file tempdir rtc-webrtc-handles]
::tacky::media open webrtc -frame-dir $frameDir

::tacky::media createPeer p -command [list onEvent p]
check [catch {::tacky::media createPeer p -command [list onEvent p]} err] \
    "a second createPeer under a live handle is an error"
check [string match "*already exists*" $err] \
    "and the error says so ($err)"
::tacky::media closePeer p
set err ""
check [expr {![catch {::tacky::media createPeer p -command [list onEvent p]} err]}] \
    "after closePeer the handle can be created again ($err)"

::tacky::media addTrack p video -kind video
::tacky::media attachVideoSender p video -device-id test
check [waitUntil {[info exists previews(p)] && [llength $previews(p)] == 1}] \
    "attachVideoSender announces a preview stream"
check [waitUntil {[previewCount p] > 0}] "and the camera publishes frames into it"

# Again, on the same peer: the shared camera stays as it is, and so does
# its one preview stream.
set first [lindex $previews(p) 0]
set opens [dict get [::tacky::media::webrtc::Op test-camera] opens]
::tacky::media attachVideoSender p video -device-id test
update
after 300
update
check [expr {[llength $previews(p)] == 1}] \
    "a second attachVideoSender on the same peer announces no second preview stream ($previews(p))"
check [expr {[lindex $previews(p) 0] eq $first}] \
    "the one stream is still the first one"
check [expr {[dict get [::tacky::media::webrtc::Op test-camera] opens] == $opens}] \
    "and the camera was not reopened for it"
set before [previewCount p]
check [waitUntil {[previewCount p] > $before}] \
    "and the camera keeps publishing into it"

# A second peer sending video shares that stream; closing the first leaves
# it open, and alive, for the second.
::tacky::media createPeer q -command [list onEvent q]
::tacky::media addTrack q video -kind video
::tacky::media attachVideoSender q video -device-id test
check [waitUntil {[info exists previews(q)] && [llength $previews(q)] == 1}] \
    "a second peer's sender is told of the preview stream"
check [expr {[lindex $previews(q) 0] eq $first}] \
    "and it is the same stream"
::tacky::media closePeer p
set cam [::tacky::media::webrtc::Op test-camera]
check [expr {[dict get $cam open] == 1 && [dict get $cam users] == 1}] \
    "closing one sender leaves the shared camera open for the other ($cam)"
set before [previewCount q]
check [waitUntil {[previewCount q] > $before}] \
    "and the stream it shares still publishes"

::tacky::media closePeer q
::tacky::media close

# The backend's own OpenPreview, called past the dispatcher with the backend
# closed, is refused: nothing would close a camera opened then.
::tacky::media::webrtc::Op OpenPreview closed-preview -device-id test
update
set cam [::tacky::media::webrtc::Op test-camera]
check [expr {[dict get $cam open] == 0 && [dict get $cam users] == 0}] \
    "OpenPreview with the backend closed opens no camera ($cam)"

# The ops that take a track refuse a call without one instead of reading past
# their arguments (review 2026-10-05 L3).
foreach op {AddTrack AttachVideoSender AttachVideoReceiver} {
    set err ""
    check [catch {::tacky::media::webrtc::Op $op p} err] \
        "$op without a track is an error ($err)"
}
file delete -force $frameDir

if {[llength $failures]} {
    puts "FAILURES:"
    foreach f $failures { puts "  - $f" }
    exit 1
}
puts "OK"
