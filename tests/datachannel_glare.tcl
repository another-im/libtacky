# Two data-only peer connections, both opening a data channel: the glare of
# review 2026-09-28 M2. The Tcl thread's SetChannel (OpenDataChannel) and the
# signaling thread's (OnDataChannel, the peer's channel arriving) used to take
# channel_mu_ around a blocking proxy call, and the two together hung the
# interpreter thread for good when they met. Two shapes, alternating:
#
#   before   both open before the offer; the peer's channel arrives on each
#            side while its own is held (the glare the rule decides by id)
#   late     a opens before the offer, b opens on `connected` -- the moment
#            a's channel is being delivered through OnDataChannel, so the two
#            SetChannels overlap and the old lock order deadlocked
#
# Each round must end with both sides holding the same open channel and a
# message across it each way. A hung round never returns, so the make target
# runs this under an external timeout.
#
#   TACKY_WEBRTC_DUMMY_AUDIO=1 tclsh tests/datachannel_glare.tcl ?lib? ?rounds?

set here [file dirname [file normalize [info script]]]
set tackyLib [expr {[info exists env(TACKY_LIB)] ? $env(TACKY_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] .. tacky_t lib]}]
lappend auto_path $tackyLib
package require tackymedia

set lib [expr {$argc > 0 ? [lindex $argv 0]
                         : [file join [file dirname $here] build libtacky_webrtc.so]}]
set rounds [expr {$argc > 1 ? [lindex $argv 1] : 30}]
load $lib Tackymediawebrtc

proc other {pc} { return [expr {$pc eq "a" ? "b" : "a"}] }

proc onEvent {pc ev} {
    global state failures shape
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
            set s [dict get $ev state]
            if {$s eq "connected"} {
                set state($pc,connected) 1
                # The late shape: b's own channel at the moment a's arrives.
                if {$shape eq "late" && $pc eq "b" && !$state(b,opened)} {
                    set state(b,opened) 1
                    ::tacky::media openDataChannel b
                }
            }
            if {$s eq "failed"} { lappend failures "$pc: connection failed" }
        }
        dataChannel {
            set state($pc,channel) [dict get $ev state]
            lappend state($pc,events) [dict get $ev state]
            set state($pc,quiet) [clock milliseconds]
        }
        dataMessage {
            lappend state($pc,messages) [encoding convertfrom utf-8 [dict get $ev bytes]]
        }
        error {
            if {[dict get $ev fatal]} { lappend failures "$pc: [dict get $ev reason]" }
        }
    }
}

proc settle {ms} {
    set until [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $until} { update; after 10 }
}

::tacky::media open webrtc -frame-dir [file tempdir rtc-webrtc-glare]
puts "backend: [::tacky::media backend], caps: [::tacky::media capabilities]"
if {![::tacky::media capability dataChannel]} { puts "skip: no dataChannel capability"; exit 0 }

set failures {}
set t0 [clock milliseconds]
for {set round 1} {$round <= $rounds} {incr round} {
    set shape [expr {$round % 2 ? "before" : "late"}]
    array unset state
    array set state {a,connected 0 b,connected 0 a,channel "" b,channel "" b,opened 0
                     a,events {} b,events {} a,messages {} b,messages {} a,quiet 0 b,quiet 0}
    foreach pc {a b} {
        ::tacky::media createPeer $pc -command [list onEvent $pc] -data 1
    }
    ::tacky::media openDataChannel a
    if {$shape eq "before"} { set state(b,opened) 1; ::tacky::media openDataChannel b }
    ::tacky::media setLocalDescription a

    # Both sides report an open channel, and then nothing more for a while:
    # a glare resolves within a few milliseconds of the second arrival.
    set deadline [expr {[clock milliseconds] + 15000}]
    while {[clock milliseconds] < $deadline && ![llength $failures]} {
        if {$state(a,channel) eq "open" && $state(b,channel) eq "open"
                && [clock milliseconds] - $state(a,quiet) > 300
                && [clock milliseconds] - $state(b,quiet) > 300} break
        update; after 10
    }
    if {[llength $failures]} break
    if {$state(a,channel) ne "open" || $state(b,channel) ne "open"} {
        lappend failures "round $round ($shape): channels a=$state(a,channel) b=$state(b,channel), events a={$state(a,events)} b={$state(b,events)}"
        break
    }
    ::tacky::media sendData a [encoding convertto utf-8 "from a, round $round"]
    ::tacky::media sendData b [encoding convertto utf-8 "from b, round $round"]
    set deadline [expr {[clock milliseconds] + 5000}]
    while {[clock milliseconds] < $deadline} {
        if {[llength $state(a,messages)] && [llength $state(b,messages)]} break
        update; after 10
    }
    if {$state(a,messages) ne [list "from b, round $round"]
            || $state(b,messages) ne [list "from a, round $round"]} {
        lappend failures "round $round ($shape): messages a={$state(a,messages)} b={$state(b,messages)}"
        break
    }
    foreach pc {a b} { ::tacky::media closePeer $pc }
    settle 20
    puts "round $round ($shape): ok, events a={$state(a,events)} b={$state(b,events)}"
}
puts "[expr {$round - 1}] rounds in [expr {[clock milliseconds] - $t0}] ms"
catch { foreach pc {a b} { ::tacky::media closePeer $pc } }
::tacky::media close

if {[llength $failures]} {
    puts "FAILURES:"
    foreach f $failures { puts "  - $f" }
    exit 1
}
puts "OK"
