# Two peer connections through tacky::media, audio and video both ways.
#
#   TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/loopback.tcl ?lib?

set here [file dirname [file normalize [info script]]]
set tackyLib [expr {[info exists env(TACKY_LIB)] ? $env(TACKY_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] .. tacky_t lib]}]
lappend auto_path $tackyLib
package require tackymedia

set lib [expr {$argc > 0 ? [lindex $argv 0]
                         : [file join [file dirname $here] build libtacky_webrtc.so]}]
load $lib Tackymediawebrtc

array set connected {a 0 b 0}
array set channels {}
set failures {}

proc other {pc} { return [expr {$pc eq "a" ? "b" : "a"}] }

proc onEvent {pc ev} {
    global connected channels failures
    set type [dict get $ev type]
    switch -- $type {
        localDescription {
            set peer [other $pc]
            ::tacky::media setRemoteDescription $peer \
                -sdp [dict get $ev sdp] -type [dict get $ev sdpType]
            if {[dict get $ev sdpType] eq "offer"} {
                ::tacky::media setLocalDescription $peer -type answer
            }
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate [other $pc] \
                -candidate [dict get $ev candidate] -mid [dict get $ev mid]
        }
        connectionState {
            if {[dict get $ev state] eq "connected"} { set connected($pc) 1 }
            if {[dict get $ev state] eq "failed"} {
                lappend failures "$pc: connection failed"
            }
        }
        track {
            set tr [dict get $ev track]
            if {[dict get $ev kind] eq "audio"} {
                ::tacky::media attachAudio $pc $tr
            } elseif {![info exists ::channels($pc,incoming)]} {
                ::tacky::media attachVideoReceiver $pc $tr
            }
        }
        videoChannel {
            set channels($pc,[dict get $ev direction]) [dict get $ev channel]
        }
        error {
            if {[dict get $ev fatal]} { lappend failures "$pc: [dict get $ev reason]" }
        }
    }
}

set frameDir [file tempdir rtc-webrtc-frames]
::tacky::media open webrtc -frame-dir $frameDir
puts "backend: [::tacky::media backend], caps: [::tacky::media capabilities]"

foreach pc {a b} {
    ::tacky::media createPeer $pc -command [list onEvent $pc]
    ::tacky::media addTrack $pc audio-$pc -kind audio
    ::tacky::media addTrack $pc video-$pc -kind video
    ::tacky::media attachAudio $pc audio-$pc
    ::tacky::media attachVideoSender $pc video-$pc -device-id test
}
# The caller attaches to its own track before the answer, as taco_calls does.
::tacky::media attachVideoReceiver a video-a
::tacky::media setLocalDescription a

set deadline [expr {[clock milliseconds] + 20000}]
while {[clock milliseconds] < $deadline} {
    if {($connected(a) && $connected(b)) || [llength $failures]} break
    update
    after 50
}

puts "connected: a=$connected(a) b=$connected(b)"
puts "channels: [lsort [array names channels]]"

# Counts come from the backend's test hooks.
set deadline [expr {[clock milliseconds] + 5000}]
while {[clock milliseconds] < $deadline} { update; after 50 }

foreach pc {a b} {
    puts "$pc stats: [::tacky::media::webrtc::Op test-stats $pc]"
    puts "$pc streams: [::tacky::media::webrtc::Op test-streams $pc]"
}
foreach pc {a b} {
    set streams [::tacky::media::webrtc::Op test-streams $pc]
    if {[dict get $streams incoming] == 0} {
        lappend failures "$pc: no decoded frames reached its incoming stream"
    }
}
if {[info exists channels(b,incoming)]} {
    puts "incoming stream: [dict get $channels(b,incoming) name]"
}
foreach pc {a b} { ::tacky::media closePeer $pc }
::tacky::media close
file delete -force $frameDir

if {[llength $failures]} {
    puts "FAILURES:"
    foreach f $failures { puts "  - $f" }
    exit 1
}
if {!($connected(a) && $connected(b))} {
    puts "FAILED: never connected"
    exit 1
}
puts "OK"
