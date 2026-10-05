# Stand-in for the rtc / rtc-ma extensions: install swaps the real commands
# for recorders, so the media half of taco_calls can be driven without a peer
# connection or an audio device. Handles come from separate ranges (pc 101..,
# track 201.., rtcma 301..) so a mixed-up id shows up in a failing result.
package provide tacky::mockrtc 0.1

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
        ::tacky::media::datachannel::rtc::pc::new
        ::tacky::media::datachannel::rtc::pc::add-track
        ::tacky::media::datachannel::rtc::pc::set-local-description
        ::tacky::media::datachannel::rtc::pc::set-remote-description
        ::tacky::media::datachannel::rtc::pc::add-remote-candidate
        ::tacky::media::datachannel::rtc::pc::close
        ::tacky::media::datachannel::rtc::pc::delete
        ::tacky::media::datachannel::rtc::pc::on-local-description
        ::tacky::media::datachannel::rtc::pc::on-local-candidate
        ::tacky::media::datachannel::rtc::pc::on-gathering-state-change
        ::tacky::media::datachannel::rtc::pc::on-state-change
        ::tacky::media::datachannel::rtc::pc::on-track
        ::tacky::media::datachannel::rtc::pc::on-data-channel
        ::tacky::media::datachannel::rtc::pc::create-data-channel
        ::tacky::media::datachannel::rtc::common::on-open
        ::tacky::media::datachannel::rtc::common::on-closed
        ::tacky::media::datachannel::rtc::common::on-error
        ::tacky::media::datachannel::rtc::common::on-message
        ::tacky::media::datachannel::rtc::common::on-buffered-amount-low
        ::tacky::media::datachannel::rtc::common::set-buffered-amount-low-threshold
        ::tacky::media::datachannel::rtc::common::send-message
        ::tacky::media::datachannel::rtc::common::get-buffered-amount
        ::tacky::media::datachannel::rtc::common::close
        ::tacky::media::datachannel::rtc::common::is-open
        ::tacky::media::datachannel::rtc::dc::delete
        ::tacky::media::datachannel::rtc::dc::get-label
        ::tacky::media::datachannel::rtc::track::get-mid
        ::tacky::media::datachannel::rtc::track::get-description
        ::tacky::media::datachannel::rtc::track::request-keyframe
        ::tacky::media::datachannel::rtc::track::delete
        ::tacky::media::datachannel::audio::enumerate-devices
        ::tacky::media::datachannel::video::enumerate-cameras
        ::tacky::media::datachannel::audio::capturer::new
        ::tacky::media::datachannel::audio::capturer::attach
        ::tacky::media::datachannel::audio::capturer::start
        ::tacky::media::datachannel::audio::capturer::set-volume
        ::tacky::media::datachannel::audio::capturer::reopen
        ::tacky::media::datachannel::audio::capturer::destroy
        ::tacky::media::datachannel::audio::player::new
        ::tacky::media::datachannel::audio::player::attach
        ::tacky::media::datachannel::audio::player::start
        ::tacky::media::datachannel::audio::player::set-volume
        ::tacky::media::datachannel::audio::player::reopen
        ::tacky::media::datachannel::audio::player::destroy
        ::tacky::media::datachannel::video::sender::new
        ::tacky::media::datachannel::video::sender::attach
        ::tacky::media::datachannel::video::sender::start
        ::tacky::media::datachannel::video::sender::reopen
        ::tacky::media::datachannel::video::sender::set-enabled
        ::tacky::media::datachannel::video::sender::set-bitrate
        ::tacky::media::datachannel::video::sender::request-keyframe
        ::tacky::media::datachannel::video::sender::preview-stream
        ::tacky::media::datachannel::video::sender::detach
        ::tacky::media::datachannel::video::sender::destroy
        ::tacky::media::datachannel::video::receiver::new
        ::tacky::media::datachannel::video::receiver::attach
        ::tacky::media::datachannel::video::receiver::start
        ::tacky::media::datachannel::video::receiver::stream
        ::tacky::media::datachannel::video::receiver::detach
        ::tacky::media::datachannel::video::receiver::destroy
        ::tacky::media::datachannel::video::stream::sweep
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
        set ns tacky::media::datachannel::$ns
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
        if {[lindex $entry 0] eq "::tacky::media::datachannel::rtc::common::send-message"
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
# buffered-amount-low), as registered through ::tacky::media::datachannel::rtc::common::on-<event>.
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
    # the ::tacky::media::datachannel::rtc::common ones are a data channel's, keyed by its id the
    # same way (ids come from separate ranges, so they never meet).
    if {[regexp {^::tacky::media::datachannel::rtc::(?:pc|common)::on-(.*)$} $cmd -> event]} {
        lassign $args pc command
        if {$command eq ""} {
            unset -nocomplain Cb($pc,$event)
        } else {
            set Cb($pc,$event) $command
        }
        return
    }

    switch -- $cmd {
        ::tacky::media::datachannel::rtc::pc::new         { return [incr Seq(pc)] }
        ::tacky::media::datachannel::rtc::pc::create-data-channel { return [incr Seq(dc)] }
        ::tacky::media::datachannel::rtc::common::is-open { return 0 }
        ::tacky::media::datachannel::rtc::common::get-buffered-amount { variable Buffered; return $Buffered }
        ::tacky::media::datachannel::rtc::dc::get-label   { return file }
        ::tacky::media::datachannel::rtc::pc::add-track   {
            set id [incr Seq(track)]
            set desc [lindex $args 1]
            set TrackMid($id) [expr {[string match "video *" $desc] ? "video" : "audio"}]
            return $id
        }
        ::tacky::media::datachannel::audio::capturer::new -
        ::tacky::media::datachannel::audio::player::new   { return [incr Seq(handle)] }
        ::tacky::media::datachannel::audio::enumerate-devices {
            # The shapes the real extensions answer with, so the media
            # backend's enumeration can be checked without a device on the
            # machine. (Inside the arm: a comment between switch patterns is
            # itself read as a pattern.)
            return [dict create \
                capture  [list [dict create name "Mock mic" id mic1 default 1]] \
                playback [list [dict create name "Mock out" id out1 default 1]]]
        }
        ::tacky::media::datachannel::video::enumerate-cameras {
            return [list [dict create name "Mock cam" id cam1 facing 0]]
        }
        ::tacky::media::datachannel::rtc::track::get-mid  {
            set id [lindex $args 0]
            return [expr {[info exists TrackMid($id)] ? $TrackMid($id) : ""}]
        }
        ::tacky::media::datachannel::rtc::track::get-description {
            # Real shape: an m= line first ("m=" is not optional).
            set id [lindex $args 0]
            variable TrackDesc
            if {[info exists TrackDesc($id)]} { return $TrackDesc($id) }
            set m [expr {[info exists TrackMid($id)] ? $TrackMid($id) : "audio"}]
            return "m=$m 9 UDP/TLS/RTP/SAVPF 96"
        }
        ::tacky::media::datachannel::video::sender::new -
        ::tacky::media::datachannel::video::receiver::new { return [incr Seq(vhandle)] }
        ::tacky::media::datachannel::video::sender::preview-stream -
        ::tacky::media::datachannel::video::receiver::stream {
            set h [lindex $args 0]
            return [dict create name "/tmp/tv-mock$h.sock"]
        }
    }
    return
}
