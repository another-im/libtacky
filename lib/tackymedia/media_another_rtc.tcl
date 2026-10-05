# The another-rtc media backend: tacky::media over the another-rtc repository's three
# Tcl extensions, all in this process -- its libdatachannel binding (package
# tackymedia::datachannel::rtc, commands under ::tacky::media::datachannel::rtc),
# rtc-ma (tackymedia::datachannel::audio) and rtc-mv
# (tackymedia::datachannel::video). The stack was native/tacky-media/{tcl,rtc-ma,rtc-mv}
# in this repository, and this file media_datachannel.tcl, until 2026-10-05;
# another-rtc keeps the natives' package and command names, so only the adapter
# below was renamed (::tacky::media::another_rtc, package tackymedia::another_rtc).
# Everything below the API - the m-line the tracks are built from, which
# codecs we can decode, the rtc-ma/rtc-mv handles and the order they have to
# be freed in - belongs to this backend and to no caller.
#
# Handles: the caller names its pcs and the tracks it adds; a track the peer
# adds is reported under its libdatachannel track id. TrackId maps either to
# the id rtc-ma / rtc-mv want.

package provide tackymedia::another_rtc 0.1

package require tackymedia::datachannel::rtc
package require tackymedia::datachannel::audio
package require tackymedia::datachannel::video
package require tackymedia

namespace eval ::tacky::media::another_rtc {
    variable Pc          ;# handle -> libdatachannel pc id
    variable PcOf        ;# libdatachannel pc id -> handle
    variable TrackId     ;# handle,track -> libdatachannel track id
    variable Audio       ;# handle -> {track <id> capturer <h|""> player <h|"">
                         ;#   volume {capture <v> playback <v>}}
    variable Vsend       ;# handle -> rtc-mv sender handle
    variable Vrecv       ;# handle -> rtc-mv receiver handle
    variable FrameDir "" ;# where video frame streams listen
    variable Data        ;# handle -> 1 for a pc created with -data 1
    variable Dc          ;# handle -> libdatachannel data channel id
    variable DcOf        ;# data channel id -> handle
    variable LowPending  ;# handle -> the after token of a dataLow of ours
    array set Pc {}
    array set PcOf {}
    array set TrackId {}
    array set Audio {}
    array set Vsend {}
    array set Vrecv {}
    array set Data {}
    array set Dc {}
    array set DcOf {}
    array set LowPending {}

    # The SDP m-line labels this backend builds its tracks with. They double
    # as the mid a caller sees on its own tracks; a peer's tracks carry the
    # peer's own mids and are dispatched by media type instead.
    variable MID       audio
    variable VIDEO_MID video

    # Opus stereo @ 48 kHz, matching rtc-ma's fixed audio pipeline.
    variable PAYLOAD_TYPE   111
    variable AUDIO_CHANNELS 2

    # VP8 only, 90 kHz. rtx/NACK is deferred - rtc-mv recovers loss with a
    # keyframe request - so no apt/rtx payload is offered.
    variable VIDEO_PT    96
    variable VIDEO_CLOCK 90000
}

::tacky::media register another-rtc ::tacky::media::another_rtc::Op

proc ::tacky::media::another_rtc::Op {op args} {
    return [::tacky::media::another_rtc::$op {*}$args]
}

namespace eval ::tacky::media::another_rtc {
    namespace export Open Close Capabilities Codecs PayloadTypes CreatePeer ClosePeer \
        AddTrack SetLocalDescription SetRemoteDescription AddRemoteCandidate \
        AttachAudio SetAudioDevice SetAudioVolume AttachVideoSender \
        AttachVideoReceiver SetVideoEnabled SetVideoDevice \
        EnumerateAudioDevices EnumerateCameras \
        OpenDataChannel SendData CloseData
}

# ==========================================================================
# Lifecycle
# ==========================================================================

# The three extensions are loaded by `package require` above (another-rtc's
# _build/ext/{rtc,rtcma,rtcmv}), so there is nothing to load here; what may
# vary is which of them is real. lib/stubs stands in for one a build does not
# carry with procs that refuse, and marks the namespace with `stub 1` so the
# capabilities can say so up front rather than let a caller find out by
# throwing. The browser build has stubs for all three and runs on `remote`
# instead. Open takes -frame-dir, the directory video frame streams listen in.
proc ::tacky::media::another_rtc::Open {args} {
    variable FrameDir
    if {[dict exists $args -frame-dir]} {
        set FrameDir [dict get $args -frame-dir]
    }
    return
}

# In this build at all: another-rtc's libdatachannel binding is the real
# extension rather than the lib/stubs stand-in (`tacky::media backends` asks).
proc ::tacky::media::another_rtc::Compiled {} {
    return [Have rtc]
}

proc ::tacky::media::another_rtc::Have {ns} {
    return [expr {![info exists ::tacky::media::datachannel::${ns}::stub]
        || ![set ::tacky::media::datachannel::${ns}::stub]}]
}

proc ::tacky::media::another_rtc::Close {} {
    variable Pc
    foreach h [array names Pc] { ClosePeer $h }
    return
}

proc ::tacky::media::another_rtc::Capabilities {} {
    set audio [Have audio]
    set video [Have video]
    return [dict create \
        audioDevices $audio audioVolume $audio \
        cameras $video videoDevice $video videoChannel $video \
        autoAnswer 1 sdpSanitize 1 trickleIce 1 dataChannel [Have rtc] \
        audioCalls [expr {[Have rtc] && $audio}] \
        videoCalls [expr {[Have rtc] && $video}]]
}

# rtc-ma decodes opus and rtc-mv VP8; anything else the peer offers would be
# accepted by libdatachannel's auto-generated answer and then arrive as noise.
proc ::tacky::media::another_rtc::Codecs {} {
    return {audio opus video vp8}
}

# The ids and codecs MediaDesc writes into our own m-lines: opus stereo at
# 48 kHz for rtc-ma and VP8 at 90 kHz for rtc-mv, each only when its
# extension is real (a stub sends nothing).
proc ::tacky::media::another_rtc::PayloadTypes {} {
    variable PAYLOAD_TYPE
    variable AUDIO_CHANNELS
    variable VIDEO_PT
    variable VIDEO_CLOCK
    set audio {}
    set video {}
    if {[Have rtc] && [Have audio]} {
        lappend audio [dict create id $PAYLOAD_TYPE name opus clockrate 48000 \
            channels $AUDIO_CHANNELS]
    }
    if {[Have rtc] && [Have video]} {
        lappend video [dict create id $VIDEO_PT name VP8 clockrate $VIDEO_CLOCK]
    }
    return [dict create audio $audio video $video]
}

# ==========================================================================
# Peer connections
# ==========================================================================

proc ::tacky::media::another_rtc::CreatePeer {h args} {
    variable Pc
    variable PcOf
    variable Data
    set opts [dict merge {-ice-servers {} -data 0} $args]
    # BindAddress, when set, pins every pc to one local address (libjuice's
    # bind address): the loopback suites use it so ICE gathers only
    # 127.0.0.1 -- on a host whose IPv6 addresses do not reach themselves,
    # libjuice otherwise fails the session within a few tens of ms now and
    # then. Empty, the default, binds everything as before.
    variable BindAddress
    set bind {}
    if {[info exists BindAddress] && $BindAddress ne ""} {
        set bind [list -bind-address $BindAddress]
    }
    set pc [::tacky::media::datachannel::rtc::pc::new -ice-servers [dict get $opts -ice-servers] {*}$bind]
    set Pc($h) $pc
    set PcOf($pc) $h
    ::tacky::media::datachannel::rtc::pc::on-local-description      $pc [namespace code [list OnLocalDescription]]
    ::tacky::media::datachannel::rtc::pc::on-local-candidate        $pc [namespace code [list OnLocalCandidate]]
    ::tacky::media::datachannel::rtc::pc::on-gathering-state-change $pc [namespace code [list OnGatheringState]]
    ::tacky::media::datachannel::rtc::pc::on-state-change           $pc [namespace code [list OnPcState]]
    ::tacky::media::datachannel::rtc::pc::on-track                  $pc [namespace code [list OnTrack]]
    # A data pc takes the peer's channel as it arrives (the responder's
    # side of JINGLE-FT.md §2); a call's pc has no use for one.
    if {[dict get $opts -data]} {
        set Data($h) 1
        ::tacky::media::datachannel::rtc::pc::on-data-channel $pc [namespace code [list OnDataChannel]]
    }
    return
}

# ==========================================================================
# The data channel (JINGLE-FT.md §2.1)
# ==========================================================================

# The initiator's channel. libdatachannel negotiates by itself once a
# channel exists on a pc in the stable state: the offer arrives on the
# localDescription event without a setLocalDescription call, which is why
# SetLocalDescription below is a no-op for a data pc whose channel this
# side opened (calling it would generate a second offer).
proc ::tacky::media::another_rtc::OpenDataChannel {h args} {
    variable Pc
    variable Dc
    set opts [dict merge {-label file} $args]
    if {![info exists Pc($h)]} { error "no such peer connection: $h" }
    if {[info exists Dc($h)]} return
    if {[catch {::tacky::media::datachannel::rtc::pc::create-data-channel $Pc($h) [dict get $opts -label]} dc]} {
        ::tacky::media::emit $h error op openDataChannel reason $dc fatal 1
        return
    }
    WireDc $h $dc
    return
}

# The peer's channel, on a data pc; whichever arrives is the channel.
proc ::tacky::media::another_rtc::OnDataChannel {pc dc} {
    variable PcOf
    variable Dc
    if {![info exists PcOf($pc)]} return
    set h $PcOf($pc)
    if {[info exists Dc($h)]} {
        # A second channel is not part of the contract; it is closed.
        catch {::tacky::media::datachannel::rtc::common::close $dc}
        catch {::tacky::media::datachannel::rtc::dc::delete $dc}
        return
    }
    WireDc $h $dc
    # A channel handed over by the peer may already be open: libdatachannel
    # reports the peer's channels on open, so the event is not always
    # going to come.
    if {![catch {::tacky::media::datachannel::rtc::common::is-open $dc} open] && $open} {
        OnDcOpen $dc
    }
    return
}

proc ::tacky::media::another_rtc::WireDc {h dc} {
    variable Dc
    variable DcOf
    set Dc($h) $dc
    set DcOf($dc) $h
    ::tacky::media::datachannel::rtc::common::on-open    $dc [namespace code [list OnDcOpen]]
    ::tacky::media::datachannel::rtc::common::on-closed  $dc [namespace code [list OnDcClosed]]
    ::tacky::media::datachannel::rtc::common::on-error   $dc [namespace code [list OnDcError]]
    ::tacky::media::datachannel::rtc::common::on-message $dc [namespace code [list OnDcMessage]]
    catch {::tacky::media::datachannel::rtc::common::set-buffered-amount-low-threshold $dc $::tacky::media::DATA_LOW}
    ::tacky::media::datachannel::rtc::common::on-buffered-amount-low $dc [namespace code [list OnDcLow]]
    return
}

proc ::tacky::media::another_rtc::OnDcOpen {dc} {
    variable DcOf
    if {![info exists DcOf($dc)]} return
    set h $DcOf($dc)
    ::tacky::media::emit $h dataChannel state open
    # A sender that started waiting before the channel opened is released.
    if {[info exists DcOf($dc)]} { ::tacky::media::emit $h dataLow }
    return
}

proc ::tacky::media::another_rtc::OnDcClosed {dc} {
    variable DcOf
    if {![info exists DcOf($dc)]} return
    ::tacky::media::emit $DcOf($dc) dataChannel state closed
    return
}

proc ::tacky::media::another_rtc::OnDcError {dc err} {
    variable DcOf
    if {![info exists DcOf($dc)]} return
    ::tacky::media::emit $DcOf($dc) error op dataChannel reason $err fatal 1
    return
}

proc ::tacky::media::another_rtc::OnDcMessage {dc bytes} {
    variable DcOf
    if {![info exists DcOf($dc)]} return
    ::tacky::media::emit $DcOf($dc) dataMessage bytes $bytes
    return
}

proc ::tacky::media::another_rtc::OnDcLow {dc} {
    variable DcOf
    if {![info exists DcOf($dc)]} return
    ::tacky::media::emit $DcOf($dc) dataLow
    return
}

proc ::tacky::media::another_rtc::SendData {h bytes} {
    variable Dc
    variable LowPending
    if {![info exists Dc($h)]} { error "no data channel on $h" }
    # Binary: the byte count keeps libdatachannel off its string path.
    ::tacky::media::datachannel::rtc::common::send-message $Dc($h) $bytes [string length $bytes]
    # libdatachannel's buffered amount counts what it could not hand to
    # SCTP at once, and its low-water callback fires only when that
    # crosses the threshold downwards: a channel that never queues never
    # fires it. So a send that left the buffer low is followed by one
    # dataLow of our own, coalesced across the window a caller writes in
    # one go; a send that filled the buffer waits for the real callback.
    if {![info exists LowPending($h)]
            && ![catch {::tacky::media::datachannel::rtc::common::get-buffered-amount $Dc($h)} amount]
            && $amount <= $::tacky::media::DATA_LOW} {
        set LowPending($h) [after idle [namespace code [list MaybeLow $h]]]
    }
    return
}

proc ::tacky::media::another_rtc::MaybeLow {h} {
    variable Dc
    variable LowPending
    unset -nocomplain LowPending($h)
    if {![info exists Dc($h)]} return
    if {[catch {::tacky::media::datachannel::rtc::common::get-buffered-amount $Dc($h)} amount]} return
    if {$amount > $::tacky::media::DATA_LOW} return
    ::tacky::media::emit $h dataLow
    return
}

proc ::tacky::media::another_rtc::CloseData {h} {
    variable Dc
    if {![info exists Dc($h)]} return
    catch {::tacky::media::datachannel::rtc::common::close $Dc($h)}
    return
}

# The callbacks go first, then the channel, as ClosePeer does for tracks.
proc ::tacky::media::another_rtc::DropDc {h} {
    variable Dc
    variable DcOf
    variable LowPending
    if {[info exists LowPending($h)]} {
        catch {after cancel $LowPending($h)}
        unset LowPending($h)
    }
    if {![info exists Dc($h)]} return
    set dc $Dc($h)
    foreach cb {on-open on-closed on-error on-message on-buffered-amount-low} {
        catch {::tacky::media::datachannel::rtc::common::$cb $dc ""}
    }
    catch {::tacky::media::datachannel::rtc::common::close $dc}
    catch {::tacky::media::datachannel::rtc::dc::delete $dc}
    unset -nocomplain DcOf($dc)
    unset Dc($h)
    return
}

# Ordering matters: the rtc-ma / rtc-mv handles own the libdatachannel track's
# message callback and user pointer, so they go before the tracks are deleted.
# pc::delete does not free a track (rtcDeletePeerConnection leaves the capi's
# track map alone), so each is deleted after it, or every call would keep its
# Track objects and media-handler chains -- a video send track's NACK store of
# up to 512 packets among them -- for the life of the process. The callback scripts are dropped before close+delete so any event
# libdatachannel has already queued becomes a no-op at dispatch time instead
# of reaching a caller that has moved on.
proc ::tacky::media::another_rtc::ClosePeer {h} {
    variable Pc
    variable PcOf
    variable TrackId
    variable Vsend
    variable Vrecv
    variable Data
    if {![info exists Pc($h)]} return
    set pc $Pc($h)
    if {[info exists Vsend($h)]} {
        catch {::tacky::media::datachannel::video::sender::destroy $Vsend($h)}
        unset Vsend($h)
    }
    if {[info exists Vrecv($h)]} {
        catch {::tacky::media::datachannel::video::receiver::destroy $Vrecv($h)}
        unset Vrecv($h)
    }
    DropAudio $h
    DropDc $h
    catch {::tacky::media::datachannel::rtc::pc::on-local-description      $pc ""}
    catch {::tacky::media::datachannel::rtc::pc::on-local-candidate        $pc ""}
    catch {::tacky::media::datachannel::rtc::pc::on-gathering-state-change $pc ""}
    catch {::tacky::media::datachannel::rtc::pc::on-state-change           $pc ""}
    catch {::tacky::media::datachannel::rtc::pc::on-track                  $pc ""}
    if {[info exists Data($h)]} {
        catch {::tacky::media::datachannel::rtc::pc::on-data-channel       $pc ""}
    }
    catch {::tacky::media::datachannel::rtc::pc::close  $pc}
    catch {::tacky::media::datachannel::rtc::pc::delete $pc}
    set ids {}
    foreach key [array names TrackId $h,*] { lappend ids $TrackId($key) }
    foreach id [lsort -unique $ids] {
        catch {::tacky::media::datachannel::rtc::track::delete $id}
    }
    array unset TrackId $h,*
    unset -nocomplain Data($h)
    unset -nocomplain PcOf($pc)
    unset Pc($h)
    return
}

proc ::tacky::media::another_rtc::AddTrack {h track args} {
    variable Pc
    variable TrackId
    set opts [dict merge {-kind audio -direction sendrecv} $args]
    if {![info exists Pc($h)]} { error "no such peer connection: $h" }
    set kind [dict get $opts -kind]
    set desc [expr {$kind eq "video"
        ? [VideoMediaDesc [dict get $opts -direction]]
        : [AudioMediaDesc [dict get $opts -direction]]}]
    if {[catch {::tacky::media::datachannel::rtc::pc::add-track $Pc($h) $desc} id]} {
        ::tacky::media::emit $h error op addTrack reason $id fatal 1
        return
    }
    set TrackId($h,$track) $id
    return
}

# libdatachannel media-description fragment for one m-line: "<media> <port>
# <proto> <pt>\r\na=...\r\n..." - the bytes after the m= prefix. Every line
# this backend adds announces the SSRC its sender will use; see
# PreAddTracks for why that is not optional.
proc ::tacky::media::another_rtc::MediaDesc {kind mid direction pt codecLines} {
    return [join [list \
        "$kind 9 UDP/TLS/RTP/SAVPF $pt" \
        "a=mid:$mid" \
        "a=$direction" \
        {*}$codecLines \
        "a=ssrc:[NewSsrc] cname:tacky"] \
        \r\n]
}

# RFC 3550 wants it random; nothing but the peer's demuxer reads it.
proc ::tacky::media::another_rtc::NewSsrc {} {
    return [expr {int(rand() * 2147483646) + 1}]
}

# Opus, stereo @ 48 kHz. The payload type and channel count are fixed so a
# responder mirroring this via on-track gets matching codec config from
# the offer.
proc ::tacky::media::another_rtc::AudioMediaDesc {direction} {
    variable MID
    variable PAYLOAD_TYPE
    return [MediaDesc audio $MID $direction $PAYLOAD_TYPE [AudioCodecLines $PAYLOAD_TYPE]]
}

proc ::tacky::media::another_rtc::AudioCodecLines {pt} {
    variable AUDIO_CHANNELS
    return [list \
        "a=rtpmap:$pt opus/48000/$AUDIO_CHANNELS" \
        "a=fmtp:$pt minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1"]
}

# nack/pli/ccm feedback is advertised so libwebrtc peers send us PLIs, which
# rtc-mv turns into keyframes; rtc-mv needs no negotiated header extensions.
proc ::tacky::media::another_rtc::VideoMediaDesc {direction} {
    variable VIDEO_MID
    variable VIDEO_PT
    return [MediaDesc video $VIDEO_MID $direction $VIDEO_PT [VideoCodecLines $VIDEO_PT]]
}

proc ::tacky::media::another_rtc::VideoCodecLines {pt} {
    variable VIDEO_CLOCK
    return [list \
        "a=rtpmap:$pt VP8/$VIDEO_CLOCK" \
        "a=rtcp-fb:$pt nack" \
        "a=rtcp-fb:$pt nack pli" \
        "a=rtcp-fb:$pt ccm fir" \
        "a=rtcp-fb:$pt goog-remb"]
}

# Answer a multi-line offer with tracks of our own, before it is applied.
#
# libdatachannel hands an incoming packet to the one track when a connection
# has a single m-line, and otherwise to the track whose SSRC a description
# announced - by nothing else. Its own answer reciprocates the peer's m-line
# with the SSRCs cleared, and rtc-ma and rtc-mv used to send with an SSRC
# they made up, so between two of these backends an audio+video call carried
# nothing on either track, while an audio-only call never noticed
# (test_calls_video_rtc.tcl found it). Hence every m-line we add announces
# its SSRC (MediaDesc) and the senders send with it; and for an offer with
# more than one audio/video line, each line we can decode gets a track of
# ours first - the peer's line cut to the one codec we decode, direction
# mirrored, an SSRC of ours - so libdatachannel keeps it (a track already
# there for a mid is left alone) and the answer announces it. It fires no
# track event for a track it did not create, so SetRemoteDescription
# reports those itself, under the libdatachannel id as for a peer's track.
#
# A single-line offer is left to libdatachannel: both sides then have one
# line and the shortcut applies, which is also what every peer verified
# against so far has seen.
proc ::tacky::media::another_rtc::PreAddTracks {h sdp} {
    variable Pc
    variable TrackId
    set sections [OfferSections $sdp]
    if {[llength $sections] < 2} { return {} }
    set added {}
    foreach sec $sections {
        lassign $sec kind mid direction pt codecLines
        if {$pt eq "" || [HaveMid $h $mid]} continue
        if {$kind eq "audio" && ![Have audio]} continue
        if {$kind eq "video" && ![Have video]} continue
        set desc [MediaDesc $kind $mid [Reciprocal $direction] $pt $codecLines]
        if {[catch {::tacky::media::datachannel::rtc::pc::add-track $Pc($h) $desc} id]} {
            ::tacky::media::emit $h error op setRemoteDescription \
                reason "track for $mid: $id" fatal 0
            continue
        }
        set TrackId($h,$id) $id
        lappend added [list $id $kind $mid]
    }
    return $added
}

# The audio and video m-sections of an SDP, each as {kind mid direction pt
# codecLines}: pt is the peer's payload type for the one codec this backend
# decodes in that kind ("" if it offers none) and codecLines the a= lines
# about that payload type, verbatim.
proc ::tacky::media::another_rtc::OfferSections {sdp} {
    set out {}
    set cur {}
    foreach line [split [string map [list "\r\n" "\n" "\r" "\n"] $sdp] "\n"] {
        if {[string match "m=*" $line]} {
            if {[llength $cur]} { lappend out [FinishSection $cur] }
            set cur {}
            if {[regexp {^m=(audio|video) } $line -> kind]} {
                set cur [list $kind]
            }
            continue
        }
        if {[llength $cur]} { lappend cur $line }
    }
    if {[llength $cur]} { lappend out [FinishSection $cur] }
    return $out
}

proc ::tacky::media::another_rtc::FinishSection {lines} {
    set kind [lindex $lines 0]
    set mid ""
    set direction sendrecv
    set pt ""
    set codec [expr {$kind eq "audio" ? {opus/48000} : {VP8/90000}}]
    foreach line [lrange $lines 1 end] {
        if {[regexp {^a=mid:(.+)$} $line -> m]} { set mid [string trim $m] }
        if {[regexp {^a=(sendrecv|sendonly|recvonly|inactive)$} $line -> d]} {
            set direction $d
        }
        if {$pt eq "" && [regexp -nocase "^a=rtpmap:(\\d+) $codec" $line -> p]} {
            set pt $p
        }
    }
    set codecLines {}
    if {$pt ne ""} {
        foreach line [lrange $lines 1 end] {
            if {[regexp "^a=(rtpmap|fmtp|rtcp-fb):$pt\\M" $line]} {
                lappend codecLines $line
            }
        }
    }
    return [list $kind $mid $direction $pt $codecLines]
}

proc ::tacky::media::another_rtc::Reciprocal {direction} {
    switch -- $direction {
        sendonly { return recvonly }
        recvonly { return sendonly }
        default  { return $direction }
    }
}

# Is there already a track on this pc for the peer's mid? Ours are named
# by the caller and a peer's by libdatachannel, so ask the tracks.
proc ::tacky::media::another_rtc::HaveMid {h mid} {
    variable TrackId
    foreach key [array names TrackId $h,*] {
        if {![catch {::tacky::media::datachannel::rtc::track::get-mid $TrackId($key)} m] && $m eq $mid} {
            return 1
        }
    }
    return 0
}

# An empty type lets libdatachannel infer offer or answer from its signaling
# state; the generated SDP comes back on the localDescription event.
proc ::tacky::media::another_rtc::SetLocalDescription {h args} {
    variable Pc
    variable Data
    variable Dc
    set opts [dict merge {-sdp "" -type ""} $args]
    if {![info exists Pc($h)]} return
    # The offer of a data pc whose channel this side opened is already on
    # its way (OpenDataChannel); a second call would make a second one.
    if {[info exists Data($h)] && [info exists Dc($h)]
            && [dict get $opts -type] ne "answer"} return
    if {[catch {::tacky::media::datachannel::rtc::pc::set-local-description $Pc($h) \
            [dict get $opts -type]} err]} {
        ::tacky::media::emit $h error op setLocalDescription reason $err fatal 1
    }
    return
}

proc ::tacky::media::another_rtc::SetRemoteDescription {h args} {
    variable Pc
    set opts [dict merge {-sdp "" -type ""} $args]
    if {![info exists Pc($h)]} return
    set added {}
    if {[dict get $opts -type] eq "offer"} {
        set added [PreAddTracks $h [dict get $opts -sdp]]
    }
    if {[catch {::tacky::media::datachannel::rtc::pc::set-remote-description $Pc($h) \
            [dict get $opts -sdp] [dict get $opts -type]} err]} {
        # The type goes back with it: rejecting an offer and rejecting an
        # answer mean very different things to a caller.
        ::tacky::media::emit $h error op setRemoteDescription reason $err \
            fatal 1 sdpType [dict get $opts -type]
        return
    }
    # The tracks PreAddTracks stood in for the peer's: libdatachannel does
    # not announce a track it did not create, so they are reported here,
    # the way OnTrack reports one it did.
    foreach a $added {
        if {![info exists Pc($h)]} break
        lassign $a id kind mid
        ::tacky::media::emit $h track track $id kind $kind mid $mid
    }
    return
}

# A candidate libdatachannel rejects - stale, duplicate, wrong ufrag - is not
# fatal: the others may still connect, so this reports fatal 0.
proc ::tacky::media::another_rtc::AddRemoteCandidate {h args} {
    variable Pc
    set opts [dict merge {-candidate "" -mid ""} $args]
    if {![info exists Pc($h)]} return
    if {[catch {::tacky::media::datachannel::rtc::pc::add-remote-candidate $Pc($h) \
            [dict get $opts -candidate] [dict get $opts -mid]} err]} {
        ::tacky::media::emit $h error op addRemoteCandidate reason $err fatal 0
    }
    return
}

# ==========================================================================
# libdatachannel callbacks
# ==========================================================================

proc ::tacky::media::another_rtc::OnLocalDescription {pc sdp sdpType} {
    variable PcOf
    if {![info exists PcOf($pc)]} return
    ::tacky::media::emit $PcOf($pc) localDescription sdp $sdp sdpType $sdpType
    return
}

# libdatachannel gives the SDP attribute form ("candidate:..."), which is what
# the API carries. An empty mid means the bundle group's audio m-line.
proc ::tacky::media::another_rtc::OnLocalCandidate {pc cand mid} {
    variable PcOf
    variable MID
    if {![info exists PcOf($pc)]} return
    if {$mid eq ""} { set mid $MID }
    ::tacky::media::emit $PcOf($pc) iceCandidate candidate $cand mid $mid
    return
}

proc ::tacky::media::another_rtc::OnGatheringState {pc state} {
    variable PcOf
    if {![info exists PcOf($pc)]} return
    ::tacky::media::emit $PcOf($pc) gatheringState state $state
    return
}

proc ::tacky::media::another_rtc::OnPcState {pc state} {
    variable PcOf
    if {![info exists PcOf($pc)]} return
    ::tacky::media::emit $PcOf($pc) connectionState state $state
    return
}

# Dispatch by media type, not mid: a real peer's own offer uses its own BUNDLE
# mids, not the labels AddTrack writes. The description match needs the "m="
# prefix - get-description returns the whole line.
proc ::tacky::media::another_rtc::OnTrack {pc tr} {
    variable PcOf
    variable TrackId
    variable VIDEO_MID
    if {![info exists PcOf($pc)]} return
    set h $PcOf($pc)
    set mid ""
    catch {set mid [::tacky::media::datachannel::rtc::track::get-mid $tr]}
    set isVideo 0
    if {![catch {::tacky::media::datachannel::rtc::track::get-description $tr} desc]} {
        set isVideo [string match "m=video *" $desc]
    }
    if {!$isVideo} { set isVideo [expr {$mid eq $VIDEO_MID}] }
    set TrackId($h,$tr) $tr
    ::tacky::media::emit $h track track $tr \
        kind [expr {$isVideo ? "video" : "audio"}] mid $mid
    return
}

# ==========================================================================
# Audio
# ==========================================================================

# rtc-ma puts both ends on one track id: the player owns the message-callback
# / RTP recv side, the capturer only ever calls rtcSendMessage. A device id
# this backend cannot open - a preference stored against another backend, a
# mic that went away - falls back to the default rather than failing the call.
# A side not even the default opens (no speaker plugged in, no mic) is left
# empty and reported as advisory, and the call goes on with the other;
# setAudioDevice opens it later, so the user can pick a device that works.
# Only a broken track, an attach that fails, is fatal.
proc ::tacky::media::another_rtc::AttachAudio {h track args} {
    variable TrackId
    variable Audio
    set opts [dict merge \
        {-input "" -output "" -input-volume 1.0 -output-volume 1.0} $args]
    if {![info exists TrackId($h,$track)]} {
        ::tacky::media::emit $h error op attachAudio \
            reason "no such track: $track" fatal 1
        return
    }
    if {[info exists Audio($h)]} return
    set Audio($h) [dict create track $TrackId($h,$track) \
        capturer "" player "" volume [dict create \
            capture [dict get $opts -input-volume] \
            playback [dict get $opts -output-volume]]]

    set unopened {}
    foreach {which kind opt} {capturer capture -input player playback -output} {
        try {
            OpenSide $h $which $kind [dict get $opts $opt]
        } trap {TACKY MEDIA ATTACH} err {
            DropAudio $h
            ::tacky::media::emit $h error op attachAudio reason $err fatal 1
            return
        } on error err {
            lappend unopened $kind $err
        }
    }
    foreach {kind err} $unopened {
        ::tacky::media::emit $h error op attachAudio \
            kind $kind reason $err fatal 0
    }
    return
}

# Open, attach, start and level one side of Audio($h), at the volume last
# asked for that kind. A failed attach throws with errorcode
# {TACKY MEDIA ATTACH}: the track is broken, not the device.
proc ::tacky::media::another_rtc::OpenSide {h which kind id} {
    variable Audio
    set dev [OpenDevice $h $which $kind $id]
    if {[catch {::tacky::media::datachannel::audio::${which}::attach $dev \
            [dict get $Audio($h) track]} err]} {
        catch {::tacky::media::datachannel::audio::${which}::destroy $dev}
        return -code error -errorcode {TACKY MEDIA ATTACH} \
            "$which attach failed: $err"
    }
    if {[catch {::tacky::media::datachannel::audio::${which}::start $dev} err]} {
        catch {::tacky::media::datachannel::audio::${which}::destroy $dev}
        return -code error "$which start failed: $err"
    }
    catch {::tacky::media::datachannel::audio::${which}::set-volume $dev \
        [dict get $Audio($h) volume $kind]}
    dict set Audio($h) $which $dev
    return
}

# Throws when not even the default device opens.
proc ::tacky::media::another_rtc::OpenDevice {h which kind id} {
    if {![catch {::tacky::media::datachannel::audio::${which}::new -device-id $id} handle]} {
        return $handle
    }
    if {$id eq ""} { return -code error $handle }
    set reason $handle
    set handle [::tacky::media::datachannel::audio::${which}::new]
    ::tacky::media::emit $h deviceFallback kind $kind id $id reason $reason
    return $handle
}

proc ::tacky::media::another_rtc::DropAudio {h} {
    variable Audio
    if {![info exists Audio($h)]} return
    foreach which {capturer player} {
        set dev [dict get $Audio($h) $which]
        if {$dev ne ""} {
            catch {::tacky::media::datachannel::audio::${which}::destroy $dev}
        }
    }
    unset Audio($h)
}

# A side left empty at attach is opened here; one already open is
# reopened on the new device, and keeps its old one when that fails.
proc ::tacky::media::another_rtc::SetAudioDevice {h args} {
    variable Audio
    set opts [dict merge {-kind "" -id ""} $args]
    if {![info exists Audio($h)]} return
    set kind [dict get $opts -kind]
    set which [expr {$kind eq "capture" ? "capturer" : "player"}]
    set dev [dict get $Audio($h) $which]
    if {$dev eq ""} {
        set rc [catch {OpenSide $h $which $kind [dict get $opts -id]} err]
    } else {
        set rc [catch {::tacky::media::datachannel::audio::${which}::reopen $dev \
            -device-id [dict get $opts -id]} err]
    }
    if {$rc} {
        ::tacky::media::emit $h error op setAudioDevice \
            reason $err fatal 0 kind $kind
    }
    return
}

# rtc-ma applies the change atomically on the mixer factor, with no clicks.
# An out-of-range or NaN value is rejected there and reported as advisory.
proc ::tacky::media::another_rtc::SetAudioVolume {h args} {
    variable Audio
    set opts [dict merge {-kind "" -volume 1.0} $args]
    if {![info exists Audio($h)]} return
    set kind [dict get $opts -kind]
    set which [expr {$kind eq "capture" ? "capturer" : "player"}]
    # Kept for a side not open yet, which OpenSide levels when it opens.
    dict set Audio($h) volume $kind [dict get $opts -volume]
    set dev [dict get $Audio($h) $which]
    if {$dev eq ""} return
    if {[catch {::tacky::media::datachannel::audio::${which}::set-volume $dev \
            [dict get $opts -volume]} err]} {
        ::tacky::media::emit $h error op setAudioVolume \
            reason $err fatal 0 kind [dict get $opts -kind]
    }
    return
}

# ==========================================================================
# Video
# ==========================================================================

# Camera -> VP8 -> RTP, with the local camera also going to a preview stream
# so a GUI can show a self-view.
proc ::tacky::media::another_rtc::AttachVideoSender {h track args} {
    variable TrackId
    variable Vsend
    variable VIDEO_MID
    variable FrameDir
    set opts [dict merge {-device-id ""} $args]
    if {[info exists Vsend($h)]} return
    if {![info exists TrackId($h,$track)]} {
        ::tacky::media::emit $h error op attachVideoSender \
            reason "no such track: $track" fatal 0
        return
    }
    set snd [::tacky::media::datachannel::video::sender::new -device-id [dict get $opts -device-id] -preview 1 \
        -stream-dir $FrameDir]
    if {[catch {::tacky::media::datachannel::video::sender::attach $snd $TrackId($h,$track)} err]} {
        catch {::tacky::media::datachannel::video::sender::destroy $snd}
        ::tacky::media::emit $h error op attachVideoSender reason $err fatal 0
        return
    }
    ::tacky::media::datachannel::video::sender::start $snd
    set Vsend($h) $snd
    if {![catch {::tacky::media::datachannel::video::sender::preview-stream $snd} pv]} {
        ::tacky::media::emit $h videoChannel track $track direction preview \
            mid $VIDEO_MID channel [StreamDescriptor $pv]
    }
    return
}

# RTP -> VP8 -> I420 into a named frame stream the frontend connects to.
proc ::tacky::media::another_rtc::AttachVideoReceiver {h track args} {
    variable TrackId
    variable Vrecv
    variable VIDEO_MID
    variable FrameDir
    if {[info exists Vrecv($h)]} return
    if {![info exists TrackId($h,$track)]} {
        ::tacky::media::emit $h error op attachVideoReceiver \
            reason "no such track: $track" fatal 0
        return
    }
    set rcv [::tacky::media::datachannel::video::receiver::new -stream-dir $FrameDir]
    if {[catch {::tacky::media::datachannel::video::receiver::attach $rcv $TrackId($h,$track)} err]} {
        catch {::tacky::media::datachannel::video::receiver::destroy $rcv}
        ::tacky::media::emit $h error op attachVideoReceiver reason $err fatal 0
        return
    }
    ::tacky::media::datachannel::video::receiver::start $rcv
    set Vrecv($h) $rcv
    ::tacky::media::emit $h videoChannel track $track direction incoming \
        mid $VIDEO_MID channel [StreamDescriptor [::tacky::media::datachannel::video::receiver::stream $rcv]]
    return
}

proc ::tacky::media::another_rtc::StreamDescriptor {st} {
    return [dict create kind stream name [dict get $st name]]
}

proc ::tacky::media::another_rtc::SetVideoEnabled {h args} {
    variable Vsend
    set opts [dict merge {-on 1} $args]
    if {![info exists Vsend($h)]} return
    catch {::tacky::media::datachannel::video::sender::set-enabled $Vsend($h) \
        [expr {[dict get $opts -on] ? 1 : 0}]}
    return
}

proc ::tacky::media::another_rtc::SetVideoDevice {h args} {
    variable Vsend
    set opts [dict merge {-id ""} $args]
    if {![info exists Vsend($h)]} return
    if {[catch {::tacky::media::datachannel::video::sender::reopen $Vsend($h) \
            -device-id [dict get $opts -id]} err]} {
        ::tacky::media::emit $h deviceFallback \
            kind camera id [dict get $opts -id] reason $err
    }
    return
}

# ==========================================================================
# Enumeration
# ==========================================================================

proc ::tacky::media::another_rtc::EnumerateAudioDevices {args} {
    set opts [dict merge {-command ""} $args]
    uplevel #0 [list {*}[dict get $opts -command] [::tacky::media::datachannel::audio::enumerate-devices]]
    return
}

proc ::tacky::media::another_rtc::EnumerateCameras {args} {
    set opts [dict merge {-command ""} $args]
    uplevel #0 [list {*}[dict get $opts -command] [::tacky::media::datachannel::video::enumerate-cameras]]
    return
}

# Which libdatachannel pc backs a handle. For tests and for logging - no
# caller outside this file may use the id for anything else.
proc ::tacky::media::another_rtc::pc-id {h} {
    variable Pc
    if {![info exists Pc($h)]} { return -1 }
    return $Pc($h)
}
