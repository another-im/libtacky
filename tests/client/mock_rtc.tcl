# Stand-in for tacky::media::rtc, the native media binding (ext/media):
# install swaps its commands for recorders, so the datachannel backend's
# adapter (tacky/media/media_native.tcl) -- and through it tacky_calls and
# tacky_jinglefile -- can be driven without a peer connection or a device.
#
# What the suites see is the binding's conversation:
#
#   mockrtc::calls add-remote-candidate  -> {pc -candidate c -mid m} per call
#   mockrtc::fire $pc localDescription sdp $sdp sdpType offer
#                                        -> the event, as the binding delivers it
#   mockrtc::fail attach-audio "why" ?pattern?
#                                        -> that call refuses, as the binding does
#
# Each recorded call is the command's name and its arguments without the
# backend handle. What the implementation does with them (the fallback to a
# default device, the teardown order, the data channel's pacing) is
# libtackymedia's, proven by its own suite (tacky-media's test_tacky_media)
# and over the real binding by ext/media/tests; a suite here proves
# what backend does with the calls it makes and the events it is given.
package provide tacky::mockrtc 0.1
# The adapter the mock sits under, loaded first so nothing sources it later
# over the mock. backend requires it only when datachannel is asked for.
package require tacky::media::native

namespace eval mockrtc {
    variable Log {}
    variable Fail {}
    variable Command ""       ;# the event callback `open` was given
    variable Installed 0
    variable WasHave {0 0}
    # What buffered-amount answers: a full buffer unless a suite says
    # otherwise (mockrtc::buffered).
    variable Buffered 1048576
    variable Stats            ;# pc -> what stats answers (mockrtc::stats)
    array set Stats {}
    # What capabilities answers: libtackymedia's, unless a suite plays
    # another implementation (mockrtc::caps, e.g. webrtc's renegotiate 1
    # autoAnswer 0).
    variable DEFAULT_CAPS {audioDevices 1 audioVolume 1 cameras 1 videoDevice 1
        videoChannel 1 autoAnswer 1 sdpSanitize 1 trickleIce 1
        sharedCapture 1 dataChannel 1 audioCalls 1 videoCalls 1
        iceRestart 0 preview 0 dataBackpressure 1}
    variable Caps $DEFAULT_CAPS

    variable COMMANDS {
        open close status capabilities codecs payload-types
        enumerate-audio-devices enumerate-cameras log-level
        create-peer close-peer add-track set-local-description
        set-remote-description add-remote-candidate open-data-channel
        send-data buffered-amount close-data attach-audio set-audio-device
        set-audio-volume attach-video-sender attach-video-receiver
        set-video-enabled set-video-device open-preview close-preview stats
        set-frame-transform set-codec-preference set-screen-parent restart-ice
        republish-track remove-track set-screen-enabled
        generate-certificate
    }
    # What generate-certificate answers (the `certificate` capability, off
    # unless a suite plays it with mockrtc::caps): a fingerprint per call,
    # in order, the last one again once they run out (mockrtc::certs).
    variable Certs {AA:BB:CC}
}

proc mockrtc::install {} {
    variable COMMANDS
    variable Installed
    variable WasHave
    if {$Installed} { reset; return }
    namespace eval ::tacky::media::rtc {}
    foreach name $COMMANDS {
        set cmd ::tacky::media::rtc::$name
        if {[info commands $cmd] ne ""} { rename $cmd ${cmd}__real }
        proc $cmd args [format {return [mockrtc::Dispatch %s {*}$args]} [list $name]]
    }
    # The adapter counts the binding, with libtackymedia linked in, as in
    # the build while the mock stands in for it, as it would the real one.
    set WasHave [list $::tacky::media::native::Binding $::tacky::media::native::Have]
    set ::tacky::media::native::Binding 1
    set ::tacky::media::native::Have 1
    set Installed 1
    reset
}

proc mockrtc::uninstall {} {
    variable COMMANDS
    variable Installed
    variable WasHave
    if {!$Installed} return
    foreach name $COMMANDS {
        set cmd ::tacky::media::rtc::$name
        catch {rename $cmd ""}
        catch {rename ${cmd}__real $cmd}
    }
    lassign $WasHave ::tacky::media::native::Binding ::tacky::media::native::Have
    set Installed 0
    reset
}

proc mockrtc::reset {} {
    variable Log
    variable Fail
    variable Buffered
    variable Caps
    variable DEFAULT_CAPS
    set Log {}
    set Fail {}
    set Buffered 1048576
    set Caps $DEFAULT_CAPS
    variable Stats
    array unset Stats
    variable Certs
    set Certs {AA:BB:CC}
}

# The fingerprints generate-certificate answers from now on, one per call.
proc mockrtc::certs {fps} {
    variable Certs
    set Certs $fps
}

# The flags capabilities answers from now on, over libtackymedia's; the
# backend reads them when it opens, so a suite sets them before the client
# opens it (tacky_env's -extra-setup runs too late for that: the client
# opened media already), or reopens it (tacky::media init).
proc mockrtc::caps {flags} {
    variable Caps
    set Caps [dict merge $Caps $flags]
}

proc mockrtc::log {} {
    variable Log
    return $Log
}

# The calls to one command, each its arguments as recorded.
proc mockrtc::calls {name} {
    variable Log
    set out {}
    foreach entry $Log {
        if {[lindex $entry 0] eq $name} { lappend out [lrange $entry 1 end] }
    }
    return $out
}

# Index of the first call to $name in the log, or -1.
proc mockrtc::first {name} {
    variable Log
    return [lsearch -index 0 -exact $Log $name]
}

# The bytes handed to send-data on one pc, in order.
proc mockrtc::sent {pc} {
    set out {}
    foreach call [calls send-data] {
        if {[lindex $call 0] eq $pc} { lappend out [lindex $call 1] }
    }
    return $out
}

# Calls to $name whose arguments match $pattern refuse with $msg.
proc mockrtc::fail {name msg {pattern *}} {
    variable Fail
    lappend Fail [list $name $pattern $msg]
}

# What stats answers for pc $pc: a dict in the binding's names, as
# tacky::media::rtc::stats gives one (none set: an empty one).
proc mockrtc::stats {pc st} {
    variable Stats
    set Stats($pc) $st
}

proc mockrtc::buffered {bytes} {
    variable Buffered
    set Buffered $bytes
}

# One event of pc $pc, delivered to the adapter's callback as the binding's
# file handler would: `fire $pc connectionState state connected`.
proc mockrtc::fire {pc type args} {
    variable Command
    if {$Command eq ""} { error "mockrtc: the backend is not open" }
    uplevel #0 [list {*}$Command $pc $type {*}$args]
}

proc mockrtc::Dispatch {name args} {
    variable Log
    variable Fail
    variable Command
    variable Buffered
    # The backend handle is the mock's own; open and log-level take none.
    if {$name ni {open log-level}} { set args [lrange $args 1 end] }
    lappend Log [linsert $args 0 $name]
    foreach rule $Fail {
        lassign $rule failName pattern msg
        if {$name eq $failName && [string match $pattern $args]} {
            return -code error -errorcode {TACKY tacky::media::rtc -8 FAILURE} $msg
        }
    }
    # The answers are libtackymedia's, so the adapter and backend see the
    # backend they would.
    switch -- $name {
        open {
            set Command [dict get $args -command]
            return mockrtc1
        }
        close { set Command "" }
        capabilities {
            variable Caps
            return $Caps
        }
        codecs { return {audio opus video vp8} }
        payload-types {
            return {audio {{id 111 name opus clockrate 48000 channels 2}}
                video {{id 96 name VP8 clockrate 90000}}}
        }
        status { return {abi 1.1 name datachannel peers 0 frameDir {}} }
        enumerate-audio-devices {
            return [dict create \
                capture  [list [dict create name "Mock mic" id mic1 default 1]] \
                playback [list [dict create name "Mock out" id out1 default 1]]]
        }
        enumerate-cameras {
            return [list [dict create name "Mock cam" id cam1 facing 0]]
        }
        buffered-amount { return $Buffered }
        generate-certificate {
            variable Certs
            set fp [lindex $Certs 0]
            if {[llength $Certs] > 1} { set Certs [lrange $Certs 1 end] }
            return [dict create pem "MOCK PEM $fp" fingerprint $fp]
        }
        stats {
            variable Stats
            set pc [lindex $args 0]
            if {[info exists Stats($pc)]} { return $Stats($pc) }
            return {}
        }
        open-preview {
            return -code error -errorcode {TACKY tacky::media::rtc -3 UNSUPPORTED} \
                "open-preview: not supported by this backend"
        }
        set-frame-transform - set-codec-preference {
            # libtackymedia has neither (ABI 1.6's are webrtc's), unless a
            # suite plays webrtc with mockrtc::caps.
            variable Caps
            if {$name eq "set-frame-transform" && [dict exists $Caps frameTransform]
                && [dict get $Caps frameTransform]} return
            return -code error -errorcode {TACKY tacky::media::rtc -3 UNSUPPORTED} \
                "$name: not supported by this backend"
        }
    }
    return
}
