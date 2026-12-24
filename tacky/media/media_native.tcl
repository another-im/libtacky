# The native media backends: tacky::media over tacky::media::rtc
# (ext/media), libtacky's one binding of the media library's C ABI
# (tacky-media/include/tacky_media.h). The header is the contract of
# media.tcl in C, so each verb below is one command of the binding with the
# caller's options as they came, and the binding's events are already in the
# shape ::tacky::media::emit takes. What a backend does -- the m-lines, the
# device fallback, the data channel's pacing, the teardown order -- is the
# implementation's, in C or C++, and its own suites prove it.
#
# Two backends, the same verbs over the same binding, one per build:
#
#   datachannel  libtackymedia (libdatachannel, rtc-ma, rtc-mv), the
#                implementation the binding is linked against; registered
#                here
#   webrtc       libtackymedia_webrtc (libwebrtc), opened by path: Open's
#                -lib, which backend's loader passes (its -webrtc-lib, or the
#                library beside the executable); registered by that loader
#                (RegisterWebrtc) once it has found the library, since only
#                it knows where to look
#
# Until 2026-10-07 the another-rtc backend was assembled here in Tcl over three
# bindings of the engines and of libdatachannel (media_another_rtc.tcl over
# another_rtc::{rtc,audio,video}), and webrtc was a Tcl extension of its own;
# both are C now, behind the one header.
#
#   ::tacky::media::native::set-log-level SOURCE LEVEL ?COMMAND?
#       jlog's native log sources: SOURCE's lines at LEVEL (none fatal error
#       warning info debug verbose) or worse go to {*}COMMAND LINE; none, or
#       no COMMAND, stops them. The one sink runs at the most verbose level
#       any source asks for.

package provide tacky::media::native 0.1
package require tacky::media

namespace eval ::tacky::media::native {
    # The binding is in this build when its package loads (webrtc's
    # Compiled): the browser's build, or one with no native backend, has
    # none, and the backend then says so instead of failing at open.
    variable Binding [expr {![catch {package require tacky::media::rtc}]}]
    # And datachannel's implementation is linked into it (datachannel's
    # Compiled): a webrtc build's binding links none.
    variable Have [expr {$Binding && $::tacky::media::rtc::linked}]
    variable B ""           ;# the open backend's handle
    # Open's -sfu-caps names twoVideos: the host shows a peer's second video.
    variable TwoVideos 0
    # When set, every pc gathers ICE on this local address only (libjuice's
    # bind address): the loopback suites set 127.0.0.1, since on a host
    # whose IPv6 addresses do not reach themselves libjuice otherwise fails
    # a session within a few tens of ms now and then.
    variable BindAddress ""
    variable LogLevels      ;# jlog's source -> {level command}
    array set LogLevels {}
}

::tacky::media register datachannel ::tacky::media::native::Op

proc ::tacky::media::native::RegisterWebrtc {} {
    ::tacky::media register webrtc ::tacky::media::native::WebrtcOp
}

proc ::tacky::media::native::Op {op args} {
    return [$op {*}$args]
}

# webrtc is every verb of datachannel but this one.
proc ::tacky::media::native::WebrtcOp {op args} {
    variable Binding
    if {$op eq "Compiled"} { return $Binding }
    return [$op {*}$args]
}

# In this build at all (`tacky::media backends` asks).
proc ::tacky::media::native::Compiled {} {
    variable Have
    return $Have
}

# -frame-dir: where the video frame streams listen; -lib: the library that
# implements tacky_media.h, when it is not the one the binding was linked
# against (webrtc's, always). -sfu-caps: the one word of it that is read here
# is twoVideos (since 1.5.0), by which the host says that it shows the peer's
# shared screen beside its camera; the others are a page's or an app's to say.
proc ::tacky::media::native::Open {args} {
    variable B
    variable TwoVideos
    set TwoVideos [expr {"twoVideos" in [dict getdef $args -sfu-caps {}]}]
    dict unset args -sfu-caps
    set B [::tacky::media::rtc::open -command ::tacky::media::emit {*}$args]
    return
}

proc ::tacky::media::native::Close {} {
    variable B
    if {$B eq ""} return
    ::tacky::media::rtc::close $B
    set B ""
    return
}

proc ::tacky::media::native::Capabilities {} {
    variable B
    variable TwoVideos
    set caps [::tacky::media::rtc::capabilities $B]
    # Two of the peer's videos in one call, each a stream of its own: what
    # this can, and only where the host said that it shows both.
    if {!$TwoVideos} { return $caps }
    foreach flag {renegotiate multiReceive recvonlyOffer} {
        if {![dict getdef $caps $flag 0]} { return $caps }
    }
    return [dict replace $caps twoVideos 1]
}

proc ::tacky::media::native::Codecs {} {
    variable B
    return [::tacky::media::rtc::codecs $B]
}

proc ::tacky::media::native::PayloadTypes {} {
    variable B
    return [::tacky::media::rtc::payload-types $B]
}

# The options the header has; the rest (media_remote.tcl's) are another
# backend's and are ignored, as media.tcl says.
proc ::tacky::media::native::CreatePeer {h args} {
    variable B
    variable BindAddress
    set opts [dict filter $args key -ice-servers -data]
    # ice_relay_only: asked of the library only when on, which refuses it
    # below ABI 1.5 rather than gather every address.
    if {[dict exists $args -relay-only] && [dict get $args -relay-only]} {
        dict set opts -relay-only 1
    }
    if {$BindAddress ne ""} { dict set opts -bind-address $BindAddress }
    # A certificate the call bound in its signalling (calls.tcl, "The SAS
    # commitment"): the pc uses exactly it.
    if {[dict exists $args -certificate] && [dict get $args -certificate] ne ""} {
        dict set opts -certificate [dict get $args -certificate]
    }
    ::tacky::media::rtc::create-peer $B $h {*}$opts
    return
}

proc ::tacky::media::native::GenerateCertificate {} {
    variable B
    return [::tacky::media::rtc::generate-certificate $B]
}

proc ::tacky::media::native::OpenPreview {name args} {
    variable B
    ::tacky::media::rtc::open-preview $B $name {*}[dict filter $args key -device-id]
    return
}

proc ::tacky::media::native::EnumerateAudioDevices {args} {
    variable B
    uplevel #0 [list {*}[dict get $args -command] \
        [::tacky::media::rtc::enumerate-audio-devices $B]]
    return
}

proc ::tacky::media::native::EnumerateCameras {args} {
    variable B
    uplevel #0 [list {*}[dict get $args -command] \
        [::tacky::media::rtc::enumerate-cameras $B]]
    return
}

# The verbs whose arguments the binding takes as they come.
foreach {verb command} {
    ClosePeer             close-peer
    AddTrack              add-track
    SetRemoteDescription  set-remote-description
    AddRemoteCandidate    add-remote-candidate
    OpenDataChannel       open-data-channel
    SendData              send-data
    CloseData             close-data
    AttachAudio           attach-audio
    SetAudioDevice        set-audio-device
    SetAudioVolume        set-audio-volume
    AttachVideoSender     attach-video-sender
    AttachVideoReceiver   attach-video-receiver
    SetVideoEnabled       set-video-enabled
    SetVideoDevice        set-video-device
    ClosePreview          close-preview
} {
    proc ::tacky::media::native::$verb {args} [format {
        variable B
        ::tacky::media::rtc::%s $B {*}$args
        return
    } $command]
}
unset verb command

# -ice-restart 1 (restartIce: the library's optional tacky_media_restart_ice)
# puts the offer under new ICE credentials; the binding takes the rest.
proc ::tacky::media::native::SetLocalDescription {pc args} {
    variable B
    if {[dict exists $args -ice-restart]} {
        if {[dict get $args -ice-restart]} { ::tacky::media::rtc::restart-ice $B $pc }
        set args [dict remove $args -ice-restart]
    }
    ::tacky::media::rtc::set-local-description $B $pc {*}$args
    return
}

# ABI 1.6: the pair is another native library's (a frame cipher's binding
# hands it to Tcl as two integers); the binding passes it on.
# A pc's tracks stay for its life here, but the screen's own (ABI 1.10, the
# `screenTrack` capability: addTrack -source screen) and a video track on a
# line the pc made itself (a camera added and not wanted after all): those
# leave the pc, the capture let go, and the caller asks for the pc's next
# offer. Without
# the capability an SFU call's shared screen is muted and let go instead.
proc ::tacky::media::native::RemoveTrack {pc track} {
    variable B
    if {![::tacky::media capability screenTrack]} {
        error "removeTrack: the [::tacky::media backend] media backend keeps a pc's tracks"
    }
    ::tacky::media::rtc::remove-track $B $pc $track
    return
}

# webrtc's optional tacky_media_republish_track; datachannel throws.
proc ::tacky::media::native::RepublishTrack {pc track} {
    variable B
    ::tacky::media::rtc::republish-track $B $pc $track
    return
}

proc ::tacky::media::native::SetFrameTransform {pc args} {
    variable B
    ::tacky::media::rtc::set-frame-transform $B $pc [dict get $args -fn] [dict get $args -ctx]
    return
}

proc ::tacky::media::native::SetScreenEnabled {pc args} {
    variable B
    ::tacky::media::rtc::set-screen-enabled $B $pc [dict get $args -on]
    return
}

proc ::tacky::media::native::SetScreenParent {pc args} {
    variable B
    ::tacky::media::rtc::set-screen-parent $B $pc [dict get $args -window]
    return
}

proc ::tacky::media::native::SetCodecPreference {pc args} {
    variable B
    ::tacky::media::rtc::set-codec-preference $B $pc {*}$args
    return
}

# tacky::media audioLevel: the pc's stats (ABI 1.6's audio levels; -1 from
# a backend that does not measure them).
proc ::tacky::media::native::AudioLevel {pc} {
    variable B
    set st [::tacky::media::rtc::stats $B $pc]
    dict create local [dict getdef $st audioLevelSent -1] remote [dict getdef $st audioLevelReceived -1]
}

# tacky::media rtpReceived: the binding's count, -1 where the library keeps
# none (libtackymedia).
proc ::tacky::media::native::RtpReceived {pc} {
    variable B
    return [dict get [::tacky::media::rtc::stats $B $pc] rtpPacketsReceived]
}

# tacky::media stats: the binding's dict of tacky_media_stats as it is.
proc ::tacky::media::native::Stats {pc} {
    variable B
    return [::tacky::media::rtc::stats $B $pc]
}

# The implementation's test hooks (the binding's test-camera, test-screen and
# test-streams), for the suites that count frames: refused by an
# implementation without them.
proc ::tacky::media::native::TestCamera {} {
    variable B
    return [::tacky::media::rtc::test-camera $B]
}
proc ::tacky::media::native::TestScreen {} {
    variable B
    return [::tacky::media::rtc::test-screen $B]
}
proc ::tacky::media::native::TestStreams {pc} {
    variable B
    return [::tacky::media::rtc::test-streams $B $pc]
}

# jlog's native log sources (tacky/xmpp/modules/jlog.tcl). An implementation
# has one sink and one level for all of its engines, its lines prefixed with
# the engine's name ("rtc: " libdatachannel, "rtcma: ", "rtcmv: ", and
# "datachannel: " the library's own, heard as libdatachannel's; "webrtc: "
# libtackymedia_webrtc's), so the sink runs at the most verbose level any
# source asks for and each line goes to its source's command when that
# source wants its level.
proc ::tacky::media::native::set-log-level {source level {command ""}} {
    variable LogLevels
    variable Binding
    if {!$Binding} { error "tacky::media::rtc is not available in this build" }
    if {$level eq "none" || $command eq ""} {
        unset -nocomplain LogLevels($source)
    } else {
        set LogLevels($source) [list $level $command]
    }
    set order {none fatal error warning info debug verbose}
    set most none
    foreach {src want} [array get LogLevels] {
        set l [lindex $want 0]
        if {[lsearch $order $l] > [lsearch $order $most]} { set most $l }
    }
    ::tacky::media::rtc::log-level $most [namespace code Log]
    return
}

proc ::tacky::media::native::Log {level line} {
    variable LogLevels
    switch -glob -- $line {
        "rtcma: *" { set source rtcma }
        "rtcmv: *" { set source rtcmv }
        "webrtc: *" { set source webrtc }
        default    { set source libdatachannel }
    }
    if {![info exists LogLevels($source)]} return
    lassign $LogLevels($source) want command
    set order {none fatal error warning info debug verbose}
    if {[lsearch $order $level] > [lsearch $order $want]} return
    # jlog's callback takes an id first, the engines' handle once; there is
    # none now. The implementation redacts its lines; an older one may not.
    {*}$command 0 $level [::tacky::media::redact $line]
}
