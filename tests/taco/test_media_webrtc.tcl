# Conformance against libtacky_webrtc.so when it is built ($TACKY_WEBRTC_LIB,
# default dist/), on the fake camera and dummy audio device.
package require tcltest
namespace import ::tcltest::*
package require tackymedia
package require tacky::mediaconformance

set webrtcLib [expr {[info exists ::env(TACKY_WEBRTC_LIB)] ? $::env(TACKY_WEBRTC_LIB)
    : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] \
        dist libtacky_webrtc.so]}]

testConstraint webrtcBackend 0
if {[file exists $webrtcLib]} {
    set ::env(TACKY_WEBRTC_FAKE_CAMERA) 1
    set ::env(TACKY_WEBRTC_DUMMY_AUDIO) 1
    if {![catch {load $webrtcLib Tackymediawebrtc}]
            && "webrtc" in [::tacky::media available]} {
        testConstraint webrtcBackend 1
    }
}

# test-drive plays the peer, as mock_rtc.tcl does for rtc.
proc conform_drive_webrtc {what pc args} {
    return [::tacky::media::webrtc::Op test-drive $pc $what {*}$args]
}

test media-conformance-webrtc {the webrtc backend conforms to tacky::media} \
        -constraints webrtcBackend -body {
    mediaconform::run webrtc -drive conform_drive_webrtc
} -result {}

test media-webrtc-capabilities {the webrtc backend owns devices and video} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    set caps [::tacky::media capabilities]
    list [dict get $caps audioDevices] [dict get $caps videoChannel] \
        [dict get $caps autoAnswer] [dict get $caps sdpSanitize]
} -result {1 1 0 0}

# -- The data channel (JINGLE-FT.md §2.5) --------------------------------
#
# Two data-only pcs in one process, connected over the loopback with no
# server in the way: dc-a offers with a channel it opened, dc-b answers, the
# descriptions and candidates cross through this file, and 1 MiB goes from a
# to b in 16 KiB messages under the contract's window (256 KiB handed over per
# dataLow). The ops are called through the backend's Op command directly, as
# the media API's verbs for them (openDataChannel, sendData, closeData) belong
# to lib/media/media.tcl and are another stream's; what is checked here is the
# backend beneath them.

namespace eval ::dctest {
    variable ev {}
    variable got ""
    variable data ""
    variable pos 0
    variable window 0
    variable open {}
    variable closed {}
    variable errors {}
    variable CHUNK 16384
    variable WINDOW 262144
}

proc ::dctest::reset {} {
    variable ev {}; variable got ""; variable pos 0; variable window 0
    variable open {}; variable closed {}; variable errors {}
    variable data
    set pattern [binary format c* [lseq 0 255]]
    set data [binary format a* [string repeat $pattern 4096]]
}

proc ::dctest::Op {args} { ::tacky::media::webrtc::Op {*}$args }

# One event of one pc: the signalling is relayed to the other pc here.
proc ::dctest::sink {which other e} {
    variable ev; variable got; variable open; variable closed; variable errors
    lappend ev [list $which [dict get $e type]]
    switch -- [dict get $e type] {
        localDescription {
            ::tacky::media setRemoteDescription $other \
                -sdp [dict get $e sdp] -type [dict get $e sdpType]
            if {[dict get $e sdpType] eq "offer"} {
                ::tacky::media setLocalDescription $other
            }
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate $other \
                -candidate [dict get $e candidate] -mid [dict get $e mid]
        }
        dataChannel {
            if {[dict get $e state] eq "open"} {
                lappend open $which
            } else {
                lappend closed $which
            }
        }
        dataMessage {
            append got [dict get $e bytes]
        }
        dataLow {
            if {$which eq "dc-a"} {
                variable window 0
                pump
            }
        }
        error {
            lappend errors [list $which [dict get $e op] [dict get $e reason]]
        }
    }
}

# Hand over up to one window, then wait for the next dataLow.
proc ::dctest::pump {} {
    variable data; variable pos; variable window; variable CHUNK; variable WINDOW
    variable open
    if {"dc-a" ni $open} return
    set total [string length $data]
    while {$pos < $total && $window < $WINDOW} {
        set chunk [string range $data $pos [expr {$pos + $CHUNK - 1}]]
        Op SendData dc-a $chunk
        incr pos [string length $chunk]
        incr window [string length $chunk]
    }
}

# Run the event loop until $cond holds; 1 if it did, 0 on timeout.
proc ::dctest::wait {cond {timeout 30000}} {
    set deadline [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::dctest::tick 1}
        vwait ::dctest::tick
    }
    return 1
}

test media-webrtc-datachannel-capability {the backend declares dataChannel} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    dict get [::tacky::media capabilities] dataChannel
} -result 1

test media-webrtc-datachannel-loopback {1 MiB crosses a data channel between two pcs, then a close is seen by the other side} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
    ::dctest::reset
    ::tacky::media createPeer dc-a -command {::dctest::sink dc-a dc-b} -data 1
    ::tacky::media createPeer dc-b -command {::dctest::sink dc-b dc-a} -data 1
} -cleanup {
    catch {::tacky::media closePeer dc-a}
    catch {::tacky::media closePeer dc-b}
    ::tacky::media close
} -body {
    ::dctest::Op OpenDataChannel dc-a -label file
    ::tacky::media setLocalDescription dc-a
    set opened [::dctest::wait {"dc-a" in $::dctest::open && "dc-b" in $::dctest::open}]
    # The open on a is followed by one dataLow, which starts the pump.
    set done [::dctest::wait {[string length $::dctest::got] >= [string length $::dctest::data]}]
    ::dctest::Op CloseData dc-a
    set closedSeen [::dctest::wait {"dc-b" in $::dctest::closed}]
    list $opened $done \
        [expr {$::dctest::got eq $::dctest::data}] \
        [string length $::dctest::got] \
        $closedSeen \
        [expr {[llength $::dctest::errors] == 0 ? "" : $::dctest::errors}]
} -result {1 1 1 1048576 1 {}}

test media-webrtc-datachannel-drive {the synthetic data events reach the pc's callback} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
    ::dctest::reset
    ::tacky::media createPeer dc-d -command {::dctest::sink dc-d dc-d} -data 1
} -cleanup {
    catch {::tacky::media closePeer dc-d}
    ::tacky::media close
} -body {
    ::dctest::Op test-drive dc-d dataChannel open
    ::dctest::Op test-drive dc-d dataMessage [binary format H* 00ff10]
    ::dctest::Op test-drive dc-d dataLow
    ::dctest::Op test-drive dc-d dataChannel closed
    list $::dctest::open [binary encode hex $::dctest::got] $::dctest::closed \
        [lmap e $::dctest::ev {lindex $e 1}]
} -result {dc-d 00ff10 dc-d {dataChannel dataMessage dataLow dataChannel}}

