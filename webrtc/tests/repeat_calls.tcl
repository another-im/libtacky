# Three audio calls, one after another, on one open backend and the real audio
# device: libwebrtc terminates the device module after each, and a module that
# cannot start again leaves every later call waiting out 10 s timeouts.
#
#   tclsh tests/repeat_calls.tcl ?lib?
#
# Skips without a PulseAudio server (pactl info), since the dummy device never
# had the problem.

set tackyLib [expr {[info exists env(TACKY_LIB)] ? $env(TACKY_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] .. tacky_t lib]}]
lappend auto_path $tackyLib
package require tackymedia

set here [file dirname [file normalize [info script]]]
set lib [expr {$argc > 0 ? [lindex $argv 0]
                         : [file join [file dirname $here] build libtacky_webrtc.so]}]
if {[catch {exec pactl info}]} {
    puts "skipped: no PulseAudio server"
    exit 0
}
unset -nocomplain env(TACKY_WEBRTC_DUMMY_AUDIO)
load $lib Tackymediawebrtc

set failures {}
::tacky::media::webrtc::set-log-level warning {apply {{args} {
    if {[string match "*failed to activate*" [join $args]]} {
        lappend ::failures "call $::i: [lindex $args end]"
    }
}}}

proc other {pc} { expr {$pc eq "a" ? "b" : "a"} }
proc onEvent {pc ev} {
    switch -- [dict get $ev type] {
        localDescription {
            ::tacky::media setRemoteDescription [other $pc] \
                -sdp [dict get $ev sdp] -type [dict get $ev sdpType]
            if {[dict get $ev sdpType] eq "offer"} {
                ::tacky::media setLocalDescription [other $pc] -type answer
            }
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate [other $pc] \
                -candidate [dict get $ev candidate] -mid [dict get $ev mid]
        }
        connectionState {
            if {[dict get $ev state] eq "connected"} { set ::conn($pc) 1 }
        }
        track {
            if {[dict get $ev kind] eq "audio"} {
                ::tacky::media attachAudio $pc [dict get $ev track]
            }
        }
    }
}

::tacky::media open webrtc -frame-dir [file tempdir repeat-calls]
for {set i 1} {$i <= 3} {incr i} {
    array set conn {a 0 b 0}
    set t0 [clock milliseconds]
    foreach pc {a b} {
        ::tacky::media createPeer $pc -command [list onEvent $pc]
        ::tacky::media addTrack $pc audio-$pc -kind audio
        ::tacky::media attachAudio $pc audio-$pc
    }
    ::tacky::media setLocalDescription a
    set deadline [expr {$t0 + 15000}]
    while {!($conn(a) && $conn(b)) && [clock milliseconds] < $deadline} {
        update
        after 20
    }
    set ms [expr {[clock milliseconds] - $t0}]
    puts "call $i: connected in $ms ms"
    # Loopback connects in well under a second; a stalled device takes 10 s.
    if {$ms > 5000} { lappend failures "call $i: took $ms ms to connect" }
    after 1000 {set ::tick 1}
    vwait ::tick
    foreach pc {a b} { ::tacky::media closePeer $pc }
}
::tacky::media close

if {[llength $failures]} {
    puts "FAILURES:"
    foreach f $failures { puts "  - $f" }
    exit 1
}
puts "OK"
