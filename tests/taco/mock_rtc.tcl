# Stand-in for the rtc / rtc-ma extensions: install swaps the real commands
# for recorders, so the media half of taco_calls can be driven without a peer
# connection or an audio device. Handles come from separate ranges (pc 101..,
# track 201.., rtcma 301..) so a mixed-up id shows up in a failing result.
package provide tacky::mockrtc 0.1
# The adapter the mock sits under, and through it the native packages (real,
# or lib/stubs' stand-ins) whose commands install replaces: loaded first, so
# none of them is sourced later over the mock. taco requires the adapter only
# when another-rtc is asked for, so nothing else loads it in time.
package require tackymedia::another_rtc

namespace eval mockrtc {
    variable Log {}
    variable Cb
    variable Fail {}
    variable Seq
    variable TrackMid
    variable Installed 0
    # What get-buffered-amount answers for every channel: a full buffer
    # unless a suite says otherwise (mockrtc::buffered).
    variable Buffered 1048576

    variable COMMANDS {
        ::another_rtc::rtc::pc::new
        ::another_rtc::rtc::pc::add-track
        ::another_rtc::rtc::pc::set-local-description
        ::another_rtc::rtc::pc::set-remote-description
        ::another_rtc::rtc::pc::add-remote-candidate
        ::another_rtc::rtc::pc::close
        ::another_rtc::rtc::pc::delete
        ::another_rtc::rtc::pc::on-local-description
        ::another_rtc::rtc::pc::on-local-candidate
        ::another_rtc::rtc::pc::on-gathering-state-change
        ::another_rtc::rtc::pc::on-state-change
        ::another_rtc::rtc::pc::on-track
        ::another_rtc::rtc::pc::on-data-channel
        ::another_rtc::rtc::pc::create-data-channel
        ::another_rtc::rtc::common::on-open
        ::another_rtc::rtc::common::on-closed
        ::another_rtc::rtc::common::on-error
        ::another_rtc::rtc::common::on-message
        ::another_rtc::rtc::common::on-buffered-amount-low
        ::another_rtc::rtc::common::set-buffered-amount-low-threshold
        ::another_rtc::rtc::common::send-message
        ::another_rtc::rtc::common::get-buffered-amount
        ::another_rtc::rtc::common::close
        ::another_rtc::rtc::common::is-open
        ::another_rtc::rtc::dc::delete
        ::another_rtc::rtc::dc::get-label
        ::another_rtc::rtc::track::get-mid
        ::another_rtc::rtc::track::get-description
        ::another_rtc::rtc::track::request-keyframe
        ::another_rtc::rtc::track::delete
        ::another_rtc::audio::enumerate-devices
        ::another_rtc::video::enumerate-cameras
        ::another_rtc::audio::capturer::new
        ::another_rtc::audio::capturer::attach
        ::another_rtc::audio::capturer::start
        ::another_rtc::audio::capturer::set-volume
        ::another_rtc::audio::capturer::reopen
        ::another_rtc::audio::capturer::destroy
        ::another_rtc::audio::player::new
        ::another_rtc::audio::player::attach
        ::another_rtc::audio::player::start
        ::another_rtc::audio::player::set-volume
        ::another_rtc::audio::player::reopen
        ::another_rtc::audio::player::destroy
        ::another_rtc::video::sender::new
        ::another_rtc::video::sender::attach
        ::another_rtc::video::sender::start
        ::another_rtc::video::sender::reopen
        ::another_rtc::video::sender::set-enabled
        ::another_rtc::video::sender::set-bitrate
        ::another_rtc::video::sender::request-keyframe
        ::another_rtc::video::sender::preview-stream
        ::another_rtc::video::sender::detach
        ::another_rtc::video::sender::destroy
        ::another_rtc::video::receiver::new
        ::another_rtc::video::receiver::attach
        ::another_rtc::video::receiver::start
        ::another_rtc::video::receiver::stream
        ::another_rtc::video::receiver::detach
        ::another_rtc::video::receiver::destroy
        ::another_rtc::video::stream::sweep
    }
}

proc mockrtc::install {} {
    variable COMMANDS
    variable Installed
    variable WasStub
    if {$Installed} { reset; return }
    foreach cmd $COMMANDS {
        if {[info commands $cmd] ne ""} { rename $cmd ${cmd}__real }
        # Over the lib/stubs stand-ins (a webrtc build has no another-rtc
        # extensions) some of these namespaces do not exist yet.
        namespace eval [namespace qualifiers $cmd] {}
        proc $cmd args [format {return [mockrtc::Dispatch %s {*}$args]} \
            [list $cmd]]
    }
    # A mock stands in for the real extension, so the rtc media backend's
    # capabilities must count it as present (lib/stubs marks a stub with
    # `stub 1`; media_rtc.tcl reads it).
    array unset WasStub
    foreach ns {rtc audio video} {
        set ns another_rtc::$ns
        if {[info exists ::${ns}::stub]} {
            set WasStub($ns) [set ::${ns}::stub]
            set ::${ns}::stub 0
        }
    }
    set Installed 1
    reset
}

proc mockrtc::uninstall {} {
    variable COMMANDS
    variable Installed
    variable WasStub
    if {!$Installed} return
    foreach cmd $COMMANDS {
        catch {rename $cmd ""}
        catch {rename ${cmd}__real $cmd}
    }
    foreach ns [array names WasStub] {
        set ::${ns}::stub $WasStub($ns)
    }
    array unset WasStub
    set Installed 0
    reset
}

proc mockrtc::reset {} {
    variable Log
    variable Cb
    variable Fail
    variable Seq
    variable TrackMid
    variable TrackDesc
    variable Buffered
    set Log {}
    set Fail {}
    set Buffered 1048576
    array unset Cb
    array unset TrackMid
    array unset TrackDesc
    array set Seq {pc 100 track 200 handle 300 vhandle 400 dc 500}
}

# The bytes handed to send-message on one data channel, in order; the
# suites read a sender's output back from here.
proc mockrtc::sent {dc} {
    variable Log
    set out {}
    foreach entry $Log {
        if {[lindex $entry 0] eq "::another_rtc::rtc::common::send-message"
                && [lindex $entry 1] eq $dc} {
            lappend out [lindex $entry 2]
        }
    }
    return $out
}

# A data channel the "peer" opened on $pc, delivered through on-data-channel
# as libdatachannel would; returns its id so the test can fire its events.
proc mockrtc::peerChannel {pc} {
    variable Seq
    variable Cb
    set dc [incr Seq(dc)]
    if {![info exists Cb($pc,data-channel)]} {
        error "mockrtc: pc $pc has no data-channel callback"
    }
    uplevel #0 [list {*}$Cb($pc,data-channel) $pc $dc]
    return $dc
}

# Fire a data channel's callback (open, closed, message BYTES,
# buffered-amount-low), as registered through ::another_rtc::rtc::common::on-<event>.
proc mockrtc::fireDc {dc event args} {
    variable Cb
    if {![info exists Cb($dc,$event)]} {
        error "mockrtc: dc $dc has no $event callback"
    }
    uplevel #0 [list {*}$Cb($dc,$event) $dc {*}$args]
}

# A track id with an arbitrary mid + description, independent of our own
# add-track (which always assigns "audio"/"video" literals) - simulates a
# real peer's own numbered mid scheme.
proc mockrtc::remoteTrack {mid desc} {
    variable Seq
    variable TrackMid
    variable TrackDesc
    set id [incr Seq(track)]
    set TrackMid($id) $mid
    set TrackDesc($id) $desc
    return $id
}

# Set what get-buffered-amount answers from now on (reset puts back a full
# buffer).
proc mockrtc::buffered {bytes} {
    variable Buffered
    set Buffered $bytes
}

proc mockrtc::log {} {
    variable Log
    return $Log
}

# Calls to one command, as recorded. Handy when the full log is noise.
proc mockrtc::calls {cmd} {
    variable Log
    set out {}
    foreach entry $Log {
        if {[lindex $entry 0] eq $cmd} { lappend out [lrange $entry 1 end] }
    }
    return $out
}

# Index of the first call to $cmd, or -1. Used to assert teardown ordering.
proc mockrtc::first {cmd} {
    variable Log
    return [lsearch -index 0 -exact $Log $cmd]
}

proc mockrtc::fail {cmd msg {pattern *}} {
    variable Fail
    lappend Fail [list $cmd $pattern $msg]
}

proc mockrtc::fire {pc event args} {
    variable Cb
    if {![info exists Cb($pc,$event)]} {
        error "mockrtc: pc $pc has no $event callback"
    }
    uplevel #0 [list {*}$Cb($pc,$event) $pc {*}$args]
}

proc mockrtc::Dispatch {cmd args} {
    variable Log
    variable Cb
    variable Fail
    variable Seq
    variable TrackMid

    lappend Log [linsert $args 0 $cmd]

    foreach rule $Fail {
        lassign $rule failCmd pattern msg
        if {$cmd eq $failCmd && [string match $pattern $args]} {
            error $msg
        }
    }

    # on-<event> $pc $command registers (or with "" clears) a callback;
    # the ::another_rtc::rtc::common ones are a data channel's, keyed by its id the
    # same way (ids come from separate ranges, so they never meet).
    if {[regexp {^::another_rtc::rtc::(?:pc|common)::on-(.*)$} $cmd -> event]} {
        lassign $args pc command
        if {$command eq ""} {
            unset -nocomplain Cb($pc,$event)
        } else {
            set Cb($pc,$event) $command
        }
        return
    }

    switch -- $cmd {
        ::another_rtc::rtc::pc::new         { return [incr Seq(pc)] }
        ::another_rtc::rtc::pc::create-data-channel { return [incr Seq(dc)] }
        ::another_rtc::rtc::common::is-open { return 0 }
        ::another_rtc::rtc::common::get-buffered-amount { variable Buffered; return $Buffered }
        ::another_rtc::rtc::dc::get-label   { return file }
        ::another_rtc::rtc::pc::add-track   {
            set id [incr Seq(track)]
            set desc [lindex $args 1]
            set TrackMid($id) [expr {[string match "video *" $desc] ? "video" : "audio"}]
            return $id
        }
        ::another_rtc::audio::capturer::new -
        ::another_rtc::audio::player::new   { return [incr Seq(handle)] }
        ::another_rtc::audio::enumerate-devices {
            # The shapes the real extensions answer with, so the media
            # backend's enumeration can be checked without a device on the
            # machine. (Inside the arm: a comment between switch patterns is
            # itself read as a pattern.)
            return [dict create \
                capture  [list [dict create name "Mock mic" id mic1 default 1]] \
                playback [list [dict create name "Mock out" id out1 default 1]]]
        }
        ::another_rtc::video::enumerate-cameras {
            return [list [dict create name "Mock cam" id cam1 facing 0]]
        }
        ::another_rtc::rtc::track::get-mid  {
            set id [lindex $args 0]
            return [expr {[info exists TrackMid($id)] ? $TrackMid($id) : ""}]
        }
        ::another_rtc::rtc::track::get-description {
            # Real shape: an m= line first ("m=" is not optional).
            set id [lindex $args 0]
            variable TrackDesc
            if {[info exists TrackDesc($id)]} { return $TrackDesc($id) }
            set m [expr {[info exists TrackMid($id)] ? $TrackMid($id) : "audio"}]
            return "m=$m 9 UDP/TLS/RTP/SAVPF 96"
        }
        ::another_rtc::video::sender::new -
        ::another_rtc::video::receiver::new { return [incr Seq(vhandle)] }
        ::another_rtc::video::sender::preview-stream -
        ::another_rtc::video::receiver::stream {
            set h [lindex $args 0]
            return [dict create name "/tmp/tv-mock$h.sock"]
        }
    }
    return
}
