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
        [dict get $caps autoAnswer] [dict get $caps sdpSanitize] \
        [dict get $caps sharedCapture] [dict get $caps preview]
} -result {1 1 0 0 1 1}

# One camera for the process: every sender holds the same one, and it closes
# with the last of them.
proc webrtc_camera {} {
    return [::tacky::media::webrtc::Op test-camera]
}

proc webrtc_video_pc {pc {cb {apply {ev {}}}}} {
    ::tacky::media createPeer $pc -command $cb
    ::tacky::media addTrack $pc video -kind video
    ::tacky::media attachVideoSender $pc video
}

proc webrtc_preview_grows {} {
    set before [dict get [webrtc_camera] preview]
    after 300
    expr {[dict get [webrtc_camera] preview] > $before}
}

test media-webrtc-one-camera-for-two-senders {two pcs sending video open the camera once and share its preview stream} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
    set ::wEvents {}
} -cleanup {
    ::tacky::media close
    unset -nocomplain ::wEvents
} -body {
    set opens [dict get [webrtc_camera] opens]
    webrtc_video_pc a {apply {ev {lappend ::wEvents $ev}}}
    webrtc_video_pc b {apply {ev {lappend ::wEvents $ev}}}
    set cam [webrtc_camera]
    set names [lmap ev $::wEvents {
        if {[dict get $ev type] ne "videoChannel"} continue
        dict get $ev channel name
    }]
    list [expr {[dict get $cam opens] - $opens}] [dict get $cam users] \
        [dict get $cam open] [webrtc_preview_grows] \
        [llength $names] [llength [lsort -unique $names]]
} -result {1 2 1 1 2 1}

test media-webrtc-camera-closes-with-the-last-sender {the shared camera stays open while one pc still sends and closes with it} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    webrtc_video_pc a
    webrtc_video_pc b
    ::tacky::media closePeer a
    set one [list [dict get [webrtc_camera] users] [dict get [webrtc_camera] open] \
        [webrtc_preview_grows]]
    ::tacky::media closePeer b
    list {*}$one [dict get [webrtc_camera] users] [dict get [webrtc_camera] open]
} -result {1 1 1 0 0}

test media-webrtc-one-camera {two senders and a preview open the camera once} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    set opens [dict get [webrtc_camera] opens]
    webrtc_video_pc a
    webrtc_video_pc b
    ::tacky::media openPreview pv -command {apply {ev {}}}
    set cam [webrtc_camera]
    list [expr {[dict get $cam opens] - $opens}] [dict get $cam users] \
        [dict get $cam open] [webrtc_preview_grows]
} -result {1 3 1 1}

test media-webrtc-preview-outlives-senders {the self-view keeps going once every pc closes} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    webrtc_video_pc a
    ::tacky::media openPreview pv -command {apply {ev {}}}
    ::tacky::media closePeer a
    set alone [list [dict get [webrtc_camera] users] [webrtc_preview_grows]]
    ::tacky::media closePreview pv
    list {*}$alone [dict get [webrtc_camera] open]
} -result {1 1 0}

test media-webrtc-preview-then-sender {a sender joining a live preview shares its stream} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
    set ::wEvents {}
} -cleanup {
    ::tacky::media close
    unset -nocomplain ::wEvents
} -body {
    ::tacky::media openPreview pv -command {apply {ev {lappend ::wEvents $ev}}}
    set first [lindex $::wEvents 0]
    webrtc_video_pc a {apply {ev {lappend ::wEvents $ev}}}
    set names [lmap ev $::wEvents {
        if {[dict get $ev type] ne "videoChannel"} continue
        dict get $ev channel name
    }]
    list [dict get $first pc] [dict get $first track] [dict get $first direction] \
        [dict get $first mid] [llength $names] [llength [lsort -unique $names]]
} -result {pv {} preview {} 2 1}

test media-webrtc-preview-alone-closes-the-camera {a preview with no pc opens the camera and closePreview closes it} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    ::tacky::media openPreview pv -command {apply {ev {}}}
    set open [list [dict get [webrtc_camera] open] [dict get [webrtc_camera] users] \
        [webrtc_preview_grows]]
    ::tacky::media closePreview pv
    ::tacky::media closePreview pv
    list {*}$open [dict get [webrtc_camera] open] [dict get [webrtc_camera] users]
} -result {1 1 1 0 0}

test media-webrtc-close-drops-a-preview {closing the backend closes a camera a preview and a sender still hold} \
        -constraints webrtcBackend -body {
    ::tacky::media open webrtc
    ::tacky::media openPreview pv -command {apply {ev {}}}
    webrtc_video_pc a
    ::tacky::media close
    ::tacky::media open webrtc
    set cam [webrtc_camera]
    ::tacky::media close
    list [dict get $cam open] [dict get $cam users]
} -result {0 0}

test media-webrtc-close-drops-camera {closing the backend closes a camera still held} \
        -constraints webrtcBackend -body {
    ::tacky::media open webrtc
    webrtc_video_pc a
    ::tacky::media close
    ::tacky::media open webrtc
    set cam [webrtc_camera]
    ::tacky::media close
    list [dict get $cam open] [dict get $cam users]
} -result {0 0}

# A callee that adds no tracks before answering, as taco_calls' does: it
# attaches to the peer's track ids from the track events, and still sends
# audio and video on the transceivers the offer made.
namespace eval ::offered {
    variable connected {}
    variable errors {}
}

proc ::offered::sink {which other e} {
    variable connected; variable errors
    switch -- [dict get $e type] {
        localDescription {
            ::tacky::media setRemoteDescription $other \
                -sdp [dict get $e sdp] -type [dict get $e sdpType]
            if {[dict get $e sdpType] eq "offer"} {
                ::tacky::media setLocalDescription $other -type answer
            }
        }
        iceCandidate {
            ::tacky::media addRemoteCandidate $other \
                -candidate [dict get $e candidate] -mid [dict get $e mid]
        }
        connectionState {
            if {[dict get $e state] eq "connected"} { lappend connected $which }
        }
        track {
            if {$which ne "ob"} return
            set tr [dict get $e track]
            if {[dict get $e kind] eq "audio"} {
                ::tacky::media attachAudio ob $tr
            } else {
                ::tacky::media attachVideoSender ob $tr
                ::tacky::media attachVideoReceiver ob $tr
            }
        }
        error {
            lappend errors [list $which [dict get $e op] [dict get $e reason]]
        }
    }
}

test media-webrtc-callee-sends-on-offered-lines {a callee that added no tracks sends audio and video on the offer's lines} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
    set ::offered::connected {}
    set ::offered::errors {}
} -cleanup {
    catch {::tacky::media closePeer oa}
    catch {::tacky::media closePeer ob}
    ::tacky::media close
} -body {
    ::tacky::media createPeer oa -command {::offered::sink oa ob}
    ::tacky::media createPeer ob -command {::offered::sink ob oa}
    ::tacky::media addTrack oa audio-a -kind audio
    ::tacky::media addTrack oa video-a -kind video
    ::tacky::media attachAudio oa audio-a
    ::tacky::media attachVideoSender oa video-a
    ::tacky::media attachVideoReceiver oa video-a
    ::tacky::media setLocalDescription oa
    set deadline [expr {[clock milliseconds] + 20000}]
    while {[llength $::offered::connected] < 2 && [clock milliseconds] < $deadline} {
        update
        after 50
    }
    set deadline [expr {[clock milliseconds] + 3000}]
    while {[clock milliseconds] < $deadline} { update; after 50 }
    set stats [::tacky::media::webrtc::Op test-stats ob]
    set streams [::tacky::media::webrtc::Op test-streams oa]
    list [lsort $::offered::connected] \
        [expr {[dict get $stats packets_sent] > 0}] \
        [expr {[dict get $streams incoming] > 0}] \
        [expr {$::offered::errors eq "" ? "" : $::offered::errors}]
} -result {{oa ob} 1 1 {}}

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


test media-webrtc-payload-types {the webrtc backend announces libwebrtc's default ids} \
        -constraints webrtcBackend -setup {
    ::tacky::media open webrtc
} -cleanup {
    ::tacky::media close
} -body {
    ::tacky::media payloadTypes
} -result {audio {{id 111 name opus clockrate 48000 channels 2}} video {{id 96 name VP8 clockrate 90000} {id 98 name VP9 clockrate 90000} {id 35 name AV1 clockrate 90000}}}
