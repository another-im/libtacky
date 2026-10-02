# Peer handles and the camera's preview, one peer at a time: a second
# createPeer under a live handle is refused (it used to replace the first
# peer, destroying one whose connection was never closed), the handle is free
# again after closePeer, and attachVideoSender twice on one peer -- the camera
# reopened, its preview stream replaced -- keeps publishing into the new
# stream (the old one used to be freed while the camera still wrote to it).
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

# Again, on the same peer: the camera restarts, the preview stream is replaced.
::tacky::media attachVideoSender p video -device-id test
check [waitUntil {[info exists previews(p)] && [llength $previews(p)] == 2}] \
    "a second attachVideoSender announces a new preview stream"
check [expr {[lindex $previews(p) 0] ne [lindex $previews(p) 1]}] \
    "which is not the first one"
set before [previewCount p]
check [waitUntil {[previewCount p] > $before}] \
    "and the camera publishes frames into the new one"

::tacky::media closePeer p
::tacky::media close
file delete -force $frameDir

if {[llength $failures]} {
    puts "FAILURES:"
    foreach f $failures { puts "  - $f" }
    exit 1
}
puts "OK"
