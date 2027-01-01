# tacky::media with the peer connection on the other end of the JSON pipe: a
# browser page and its RTCPeerConnection. This is the seam anotherim-js speaks
# (its worker starts tacky with `-media remote`), kept as it was when the
# media layer arrived: four events out on the `calls` module, four reports
# back in through `calls` tackymethods, and the two strings libdatachannel
# would have taken -- an SDP and a "candidate:" line -- so jinglesdp stays the
# only Jingle<->SDP code and nothing is converted twice.
#
#   calls <MediaOpen>      -sid $sid -role offer|answer -video 0|1
#                          -ice_servers {{urls u username n credential c} ...}
#                          ?-sfu publisher|subscriber? ?-e2ee 1?
#     -> role offer:  build a pc, add the local media, make an offer and
#                     report it with `calls local_description`
#     -> role answer: build a pc, add the local media, wait for <MediaRemote>
#     -> -sfu (since 1.3.0): the pc is one leg of an SFU call. publisher:
#        add the local media send-only and nothing comes back; subscriber:
#        add no local media and receive every track the server's offers
#        bring (a recvonly line each, renegotiated as they come)
#     -> -e2ee 1 (since 1.3.0): the pc is of a call whose frames are
#        encrypted; its <MediaFrameTransform> comes before its first
#        <MediaRemote>, and a pc that has none by then must fail rather
#        than send or play in the clear
#   calls <MediaRemote>    -sid $sid -sdp $sdp -type offer|answer
#     -> apply it; for an offer, make the answer and report it. Mid-call
#        (since 1.2.0) an offer is the peer adding or removing a
#        video content and an answer the peer's reply to the page's own
#        new offer (calls.tcl, "Renegotiation"); the page renegotiates by
#        reporting a new offer with `calls local_description`
#   calls <MediaCandidate> -sid $sid -mid $mid -candidate "candidate:..."
#   calls <MediaClose>     -sid $sid
#   calls <MediaAddVideo>  -sid $sid   (since 1.3.0)
#     -> an SFU publisher opened without video: add the camera send-only
#        and report the new offer with `calls local_description` (the
#        camera turned on mid-call); a page that cannot (getUserMedia
#        refused) reports `calls media_failed` for the sid instead
#   calls <MediaAddScreen> -sid $sid ?-audio 1?  (since 1.3.0)
#     -> an SFU publisher: share a screen the user picks (getDisplayMedia)
#        as one more send-only video track, its msid track id `screen`,
#        and report the new offer (a MatrixRTC call's screen share).
#        -audio 1 (since 1.3.0-rc1): the screen's sound too, the picked
#        capture's audio track on one more send-only audio line, its msid
#        track id `screen_audio` (groupcall set_screen_share -audio 1)
#   calls <MediaRemoveScreen> -sid $sid   (since 1.3.0)
#     -> stop that track (and the screen's sound) and take its lines off
#        the pc, then report the new offer
#     -> both on a call's pc too (since 1.5.0), of a page opened with
#        -sfu-caps naming twoVideos: the screen beside the camera
#        (calls.tcl, "Two videos"). The track goes on a transceiver of its
#        own (addTransceiver, sendonly: addTrack would reuse the line that
#        brings the peer's screen), its line carries a=content:slides or a
#        track id `screen` in its msid, and an offer waits until the pc's
#        signalling is stable. An offer of the peer's that comes over the
#        page's own ends that one first, by an answer with its new lines
#        rejected and not by a rollback (docs/modules/calls.md). The peer's
#        screen is the line the <MediaRemote> offer marks a=content:slides,
#        its mid <ScreenShare>'s -mid
#
#   calls <MediaRestartIce> -sid $sid
#     -> (since 1.5.0) make a new offer under new ICE credentials
#        (createOffer iceRestart) and report it as ever. For an SFU call's
#        publisher, whose session was resumed after a loss of the network:
#        told once a resume; a page that does not know it makes none, and the
#        call joins the SFU anew when the pc does not come back by itself.
#        For a call's pc too (since 1.5-rc10), of a page opened with
#        -sfu-caps naming iceRestart, and only where the peer follows a
#        restart, for an offer nobody answers harms the call: the caller's, whose path broke
#        or whose peer restarted ICE; the peer's new credentials come as the
#        <MediaRemote> answer. An offer of the page's own that is on its way
#        then ends as rejected (<Renegotiated>), and the page makes it again
#        after the restart's answer. The callee's page is told nothing: the
#        peer's restart is a <MediaRemote> offer, answered as any other
#
#   calls local_description -sid $sid -sdp $sdp -type offer|answer
#   calls local_candidate  -sid $sid -candidate "candidate:..." -mid $mid
#   calls media_state      -sid $sid -state $s   ;# RTCPeerConnectionState
#   calls media_received   -sid $sid
#                          (since 1.5-rc10, optional) the peer's media came
#                          within the last second or two, said once a second
#                          while the pc is up in a call and does not say
#                          `connected`: such a call is not ended
#   calls media_failed     -sid $sid -reason $text
#   calls media_track      -sid $sid -track $id -kind audio|video -mid $mid
#                          (since 1.3.0) a track the pc receives: an SFU
#                          subscriber's, each one (the page's track id
#                          is what the participant's tile shows)
#   calls audio_level      -sid $sid -local $l -remote $l
#                          (since 1.3.0, optional) the pc's audio levels
#                          now, 0 to 1 linear, -1 unknown (tacky::media
#                          audioLevel), four a second at most
#
# The candidate channel (since 1.5.0). A pc created with `-candidate-channel
# 1` is of a call with a Delta Chat app (deltachatcall.tcl), whose offer and
# answer travel whole in two mails and are never renegotiated; <MediaOpen>
# then carries `-candidate_channel 1`, and the page, before its offer or
# answer, creates two negotiated data channels on the pc beside the media,
# as that app does: id 1 `iceTrickling`, on which each side sends every ICE
# candidate it finds after its description was reported as JSON
# (RTCIceCandidate.toJSON(), `null` for no more) and adds what it receives;
# and id 3 `mutedState`, on which each side sends {"audioEnabled": bool,
# "videoEnabled": bool} when either changes. The page still reports every
# candidate with `calls local_candidate`: those that come before the mail
# is written go into the description, the later ones are dropped here. A
# page that does not know the flag opens the pc as ever; the call then
# lives on the candidates in the two descriptions.
#
# The data channel (media.tcl's, over the page): a pc created with `-data 1` is a
# file transfer's. Its <MediaOpen> carries `-data 1` (and no -video); for
# `role offer` the page creates the channel (label `file`, protocol
# `xmpp-jingle`) before its offer, for `role answer` it takes the one that
# arrives. The bytes cross base64:
#
#   calls <MediaData>      -sid $sid -b64 $chunk   ;# sendData
#   calls <MediaDataClose> -sid $sid               ;# closeData
#
#   calls data_state       -sid $sid -state open|closed
#   calls data_message     -sid $sid -b64 $chunk
#   calls data_low         -sid $sid               ;# bufferedAmountLow, and once after open
#
# The self-view with no pc (tacky::media openPreview / closePreview, the
# `preview` capability: a group call's own tile, which outlives every leg).
# openPreview here needs `-emit`, as createPeer does, and takes `-room` and
# `-participant`; the preview's name stands where a pc's sid would:
#
#   calls <MediaPreviewOpen>  -preview $name ?-room ROOM -participant FULLJID?
#     -> show the camera under $name until <MediaPreviewClose>, on the one
#        camera every pc's sender uses (a clone of its track each), so a pc
#        closing does not stop it; the page's own choice of camera
#   calls <MediaPreviewClose> -preview $name ?-room ROOM -participant FULLJID?
#     -> stop showing it and let go of the camera once nothing holds it
#
# Nothing comes back: the page renders the self-view itself (videoChannel 0,
# so tacky gets no videoChannel for it) and shows a camera that will not
# open itself, as it does for a call's. `close` closes every preview.
#
# Frame E2EE (since 1.3.0), for a page opened with -frame-e2ee naming what it
# has: `cryptor` (LiveKit's frame E2EE in its own worker, livekit-client's
# e2ee worker or another in that format) and `transform` (the library's
# own cryptor in its wasm module, since 1.3.0: the page's transform calls
# tacky_wasm_frame_transform with the fn and ctx below for every frame).
# A key ring is a call's; it is opened with `-emit` (as a preview is) and
# every event about it carries `-ring`:
#
#   calls <MediaKeyRingOpen>  -ring R -key_derivation HKDF
#                             -ratchet_salt LKFrameEncryptionKey
#                             -ratchet_window N -failure_tolerance N -key_ring_size N
#     -> a per-participant key provider (not shared-key) with those
#        parameters, each key imported raw as HKDF material
#   calls <MediaFrameKey>      -ring R -participant ID -index N -key B64
#   calls <MediaFrameKeyIndex> -ring R -participant ID -index N
#     -> ID's frames are encrypted under N (the worker's setKey with that
#        index for ID: the current index follows)
#   calls <MediaFrameRatchet>  -ring R -participant ID -index N
#   calls <MediaSifTrailer>    -ring R -trailer B64
#   calls <MediaKeyRingClose>  -ring R
#   calls <MediaFrameCryptor>  -sid S -track T -mid M -direction send|recv
#                              -ring R -participant ID -enabled 0|1
#     -> the pc's sender (send: our audio or video, T our track) or the
#        receiver of the m-line M (recv) runs through the worker as ID's
#   calls <MediaFrameTransform> -sid S -fn ADDR -ctx ADDR
#     -> (transform) every frame of the pc through the library's own
#        frame transform, fn and ctx addresses in its wasm module
#
#   calls frame_state -sid S -track T -participant ID -state STATE
#     <- a cryptor's state changed (LiveKit's FrameCryptionState, camelCase:
#        new ok encryptionFailed decryptionFailed missingKey keyRatcheted
#        internalError); the pc is found by its sid here (frame_report)
#
# The `host` backend (media_host.tcl) is the general form of the same idea,
# with a richer verb set; this one exists because the browser client already
# works on these eight messages. The difference in shape is that a page
# answers an offer by itself -- `autoAnswer` -- and owns its devices, mute
# and camera outright, so this backend declares none of that and never asks.
#
# A pc here is one call. createPeer carries, beyond the ICE servers, what
# these events need and the API does not: `-sid` (the call the page knows
# the pc by), `-emit` (the client's `emit calls`, so the event carries the
# account) and `-video` (whether local video was asked for; a track added
# with -kind video says the same), and `-relay-only 1` (ice_relay_only:
# <MediaOpen> then carries `-relay_only 1`, for the page's pc to take
# iceTransportPolicy 'relay'). For a pc created with `-room` and
# `-participant`, every one of the four events for that pc then carries
# `-room ROOM -participant FULLJID` after the `-sid`, so the
# page files the pc under the room's call view and knows whose tile it is;
# a 1:1 call's events carry neither. The reports come back by sid alone,
# which is unique across calls and pairs.
#
#   ::tacky::media::remote::event H TYPE ?KEY VALUE ..?
#       one report from the page for the pc H: localDescription sdp S sdpType
#       T, iceCandidate candidate C mid M, connectionState state S, track
#       track T kind K mid M, or error reason R (fatal); a pc not held is
#       dropped
#   ::tacky::media::remote::frame_report SID TRACK PARTICIPANT STATE
#       a cryptor's state from the page, for the pc created with -sid SID;
#       one for no such pc is dropped, an unknown state throws
#   ::tacky::media::remote::ice_server_dict URL
#       -> {urls URL username U credential C}, an RTCIceServer from a
#          stun:/turn: URL with its userinfo moved out; {} for another scheme
#   ::tacky::media::remote::url_decode TEXT   -> TEXT with each %XX as a UTF-8 byte

package provide tacky::media::remote 0.1

package require tacky::media

namespace eval ::tacky::media::remote {
    variable Peer   ;# pc -> dict: sid emit iceServers video opened
    array set Peer {}
    variable Preview ;# preview name -> dict: emit room participant
    array set Preview {}
    variable Ring    ;# key ring -> its emit
    array set Ring {}
    # The frame E2EE modes the page has, from `open -frame-e2ee`.
    variable FrameE2ee {}
    variable FRAME_MODES {transform cryptor}
    # What the page's pcs do for an SFU call, from `open -sfu-caps`
    # (since 1.3.0; media_host.tcl's SfuCaps).
    variable SfuCaps {}
    # twoVideos (since 1.5.0): a call's pc shares and shows a screen beside
    # the camera (calls.tcl, "Two videos").
    # iceRestart (since 1.5-rc10): a call's pc follows and makes ICE restarts
    # (<MediaRestartIce>). A page that does not say it is asked for none in a
    # call, and the peer is not told that it can (calls.tcl, RestartIce).
    variable SFU_CAPS {multiReceive recvonlyOffer sendonly twoVideos iceRestart}
}

::tacky::media register remote ::tacky::media::remote::Op

proc ::tacky::media::remote::Op {op args} {
    return [::tacky::media::remote::$op {*}$args]
}

namespace eval ::tacky::media::remote {
    namespace export Open Close Capabilities Codecs PayloadTypes CreatePeer ClosePeer \
        AddTrack SetLocalDescription SetRemoteDescription AddRemoteCandidate \
        AttachAudio SetAudioDevice SetAudioVolume AttachVideoSender \
        AttachVideoReceiver SetVideoEnabled SetVideoDevice \
        EnumerateAudioDevices EnumerateCameras \
        OpenDataChannel SendData CloseData OpenPreview ClosePreview \
        SetFrameTransform OpenKeyRing SetFrameKey SetFrameKeyIndex RatchetFrameKey \
        SetSifTrailer CloseKeyRing SetFrameCryptor SetCodecPreference
}

# The page's engine picks its own codecs (media.tcl: setCodecPreference).
proc ::tacky::media::remote::SetCodecPreference {pc args} {}

# ==========================================================================
# Lifecycle
# ==========================================================================

proc ::tacky::media::remote::Open {args} {
    variable FrameE2ee
    variable FRAME_MODES
    variable SfuCaps
    variable SFU_CAPS
    if {[dict exists $args -sfu-caps]} {
        set caps [dict get $args -sfu-caps]
        foreach cap $caps {
            if {$cap ni $SFU_CAPS} {
                error "remote media backend: -sfu-caps takes [join $SFU_CAPS {, }], not $cap"
            }
        }
        set SfuCaps [lsort -unique $caps]
    }
    if {[dict exists $args -frame-e2ee]} {
        set modes [dict get $args -frame-e2ee]
        foreach mode $modes {
            if {$mode ni $FRAME_MODES} {
                error "remote media backend: -frame-e2ee takes [join $FRAME_MODES { and }], not $mode"
            }
        }
        set FrameE2ee [lsort -unique $modes]
    }
    return
}

proc ::tacky::media::remote::Close {} {
    variable Peer
    variable Preview
    variable Ring
    foreach h [array names Peer] { ClosePeer $h }
    foreach name [array names Preview] { ClosePreview $name }
    foreach ring [array names Ring] { CloseKeyRing $ring }
    return
}

# The page owns its devices, its mute and its camera, renders its own video
# and answers an offer by itself. trickleIce because RTCPeerConnection does;
# sharedCapture because a browser hands the same getUserMedia tracks (or a
# second capture of the same device) to as many RTCPeerConnections as asked;
# preview because the page shows that camera with no pc (<MediaPreviewOpen>);
# renegotiate because the page adds or stops a call's video by a new offer
# of its own and answers the peer's (calls.tcl, "Renegotiation"); iceRestart and
# restartIce where the page said that it makes those offers under new ICE
# credentials too (<MediaRestartIce>).
proc ::tacky::media::remote::Capabilities {} {
    variable FrameE2ee
    variable SfuCaps
    return [dict create \
        multiReceive [expr {"multiReceive" in $SfuCaps}] \
        recvonlyOffer [expr {"recvonlyOffer" in $SfuCaps}] \
        sendonly [expr {"sendonly" in $SfuCaps}] \
        twoVideos [expr {"twoVideos" in $SfuCaps}] \
        audioDevices 0 audioVolume 0 cameras 0 videoDevice 0 videoChannel 0 \
        autoAnswer 1 sdpSanitize 0 trickleIce 1 sharedCapture 1 dataChannel 1 \
        audioCalls 1 videoCalls 1 preview 1 renegotiate 1 \
        iceRestart [expr {"iceRestart" in $SfuCaps}] restartIce [expr {"iceRestart" in $SfuCaps}] \
        frameTransform [expr {"transform" in $FrameE2ee}] \
        frameCryptor [expr {"cryptor" in $FrameE2ee}]]
}

# No opinion: a browser honours what it negotiates, and gets every codec.
proc ::tacky::media::remote::Codecs {} {
    return {audio {} video {}}
}

# What every browser sends and decodes, under Chrome's (libwebrtc's) default
# ids; the page negotiates its own per session (Firefox numbers them
# differently). The map a Muji conference is announced with.
proc ::tacky::media::remote::PayloadTypes {} {
    return {audio {{id 111 name opus clockrate 48000 channels 2}}
            video {{id 96 name VP8 clockrate 90000}}}
}

# ==========================================================================
# Peer connections
# ==========================================================================

proc ::tacky::media::remote::CreatePeer {h args} {
    variable Peer
    set opts [dict merge {-ice-servers {} -sid "" -emit "" -video 0
                          -room "" -participant "" -data 0 -sfu "" -relay-only 0 -e2ee 0
                          -candidate-channel 0} $args]
    if {[dict get $opts -sid] eq "" || [dict get $opts -emit] eq ""} {
        error "remote media backend: createPeer needs -sid and -emit"
    }
    set Peer($h) [dict create \
        sid         [dict get $opts -sid] \
        emit        [dict get $opts -emit] \
        iceServers  [dict get $opts -ice-servers] \
        video       [expr {[dict get $opts -video] ? 1 : 0}] \
        data        [expr {[dict get $opts -data] ? 1 : 0}] \
        room        [dict get $opts -room] \
        participant [dict get $opts -participant] \
        sfu         [expr {[dict get $opts -sfu] in {publisher subscriber} ? [dict get $opts -sfu] : ""}] \
        relay       [expr {[dict get $opts -relay-only] ? 1 : 0}] \
        e2ee        [expr {[dict get $opts -e2ee] ? 1 : 0}] \
        candch      [expr {[dict get $opts -candidate-channel] ? 1 : 0}] \
        opened      0 \
        pending     {}]
    return
}

# The page creates the offerer's channel itself when it opens the pc in the
# offer role, so there is nothing to tell it here; the flag is what makes
# SetLocalDescription open it as an offerer.
proc ::tacky::media::remote::OpenDataChannel {h args} {
    variable Peer
    if {![info exists Peer($h)]} { error "no such peer connection: $h" }
    dict set Peer($h) data 1
    return
}

proc ::tacky::media::remote::SendData {h bytes} {
    variable Peer
    if {![info exists Peer($h)] || ![dict get $Peer($h) opened]} {
        error "no open data channel on $h"
    }
    Event $h <MediaData> -b64 [binary encode base64 $bytes]
    return
}

proc ::tacky::media::remote::CloseData {h} {
    variable Peer
    if {![info exists Peer($h)] || ![dict get $Peer($h) opened]} return
    Event $h <MediaDataClose>
    return
}

proc ::tacky::media::remote::ClosePeer {h} {
    variable Peer
    if {![info exists Peer($h)]} return
    if {[dict get $Peer($h) opened]} {
        Event $h <MediaClose>
    }
    unset Peer($h)
    return
}

# A video track is the one thing a track tells the page: whether to ask for
# the camera. The audio track is implied by there being a call at all.
proc ::tacky::media::remote::AddTrack {h track args} {
    variable Peer
    set opts [dict merge {-kind audio -direction sendrecv} $args]
    if {![info exists Peer($h)]} { error "no such peer connection: $h" }
    # A shared screen on an SFU publisher that is up: one more video track,
    # the page's to capture (<MediaAddScreen>).
    if {$track eq "screen" && [dict get $opts -kind] eq "video"} {
        if {![SharesScreen $h]} {
            error "addTrack: a screen goes on an SFU publisher that is up"
        }
        # -audio 1 (since 1.3.0-rc1): its sound too, on a line of its own.
        if {[dict getdef $opts -audio 0]} {
            Event $h <MediaAddScreen> -audio 1
        } else {
            Event $h <MediaAddScreen>
        }
        return
    }
    if {[dict get $opts -kind] eq "video"} {
        # An SFU publisher already open gets our camera added: the page
        # adds it and reports its new offer (<MediaAddVideo>).
        if {[dict get $Peer($h) opened] && ![dict get $Peer($h) video]
                && [dict get $Peer($h) sfu] eq "publisher"} {
            dict set Peer($h) video 1
            Event $h <MediaAddVideo>
            return
        }
        dict set Peer($h) video 1
    }
    return
}

# Whether the page is asked to share a screen on this pc: an SFU publisher
# that is up, or (since 1.5.0) a call's, of a page that said twoVideos.
proc ::tacky::media::remote::SharesScreen {h} {
    variable Peer
    variable SfuCaps
    if {![dict get $Peer($h) opened]} { return 0 }
    expr {[dict get $Peer($h) sfu] eq "publisher"
        || ([dict get $Peer($h) sfu] eq "" && ![dict get $Peer($h) data] && "twoVideos" in $SfuCaps)}
}

# The shared screen of an SFU publisher stopped (<MediaRemoveScreen>); no
# other track leaves a pc here.
proc ::tacky::media::remote::RemoveTrack {h track} {
    variable Peer
    if {![info exists Peer($h)]} { error "no such peer connection: $h" }
    # The camera asked of an SFU publisher that is up (<MediaAddVideo>) and
    # not added (the page said media_failed, or its offer has no camera):
    # forgotten, so the next addTrack asks the page again (since 1.5.0;
    # it asked once per pc, and a camera refused once could not be tried
    # again in that call). Nothing is told to the page: it added nothing.
    if {$track eq "video" && [dict get $Peer($h) opened] && [dict get $Peer($h) sfu] eq "publisher"} {
        dict set Peer($h) video 0
        return
    }
    if {$track ne "screen" || ![SharesScreen $h]} {
        error "removeTrack: only an SFU publisher's screen leaves a pc"
    }
    Event $h <MediaRemoveScreen>
    return
}

proc ::tacky::media::remote::RepublishTrack {h track} {
    error "republishTrack: the page publishes no track of a pc anew"
}

# With no remote description this is the offer, and the page makes it: the
# pc is opened in the offer role and the description comes back as a report.
# An explicit answer is the page's already (autoAnswer), so nothing to do.
# Another offer of a call's pc is asked for only where the peer restarted ICE
# (FollowIceRestart), whose answer needs credentials of ours as new.
proc ::tacky::media::remote::SetLocalDescription {h args} {
    variable Peer
    set opts [dict merge {-sdp "" -type "" -ice-restart 0} $args]
    if {![info exists Peer($h)]} return
    if {[dict get $opts -type] eq "answer"} return
    if {[dict get $Peer($h) opened] && ([dict get $opts -ice-restart]
            || ([dict get $opts -type] eq "offer" && [dict get $Peer($h) sfu] eq "" && ![dict get $Peer($h) data]))} {
        Event $h <MediaRestartIce>
        return
    }
    OpenAs $h offer
    return
}

# An offer opens the pc in the answer role first, then crosses; the page
# answers it by itself. An answer crosses as it is.
proc ::tacky::media::remote::SetRemoteDescription {h args} {
    variable Peer
    set opts [dict merge {-sdp "" -type ""} $args]
    if {![info exists Peer($h)]} return
    set type [dict get $opts -type]
    if {$type eq "offer"} { OpenAs $h answer }
    if {![dict get $Peer($h) opened]} return
    Event $h <MediaRemote> -sdp [dict get $opts -sdp] -type $type
    return
}

proc ::tacky::media::remote::AddRemoteCandidate {h args} {
    variable Peer
    set opts [dict merge {-candidate "" -mid ""} $args]
    if {![info exists Peer($h)] || ![dict get $Peer($h) opened]} return
    Event $h <MediaCandidate> -mid [dict get $opts -mid] \
        -candidate [dict get $opts -candidate]
    return
}

# ==========================================================================
# The self-view with no pc
# ==========================================================================

# Opening a name already open says nothing new to the page. -device-id is a
# preference from a backend that owns devices; the page picks its own.
proc ::tacky::media::remote::OpenPreview {name args} {
    variable Preview
    set opts [dict merge {-device-id "" -emit "" -room "" -participant ""} $args]
    if {[dict get $opts -emit] eq ""} {
        error "remote media backend: openPreview needs -emit"
    }
    if {[info exists Preview($name)]} return
    set Preview($name) [dict create emit [dict get $opts -emit] \
        room [dict get $opts -room] participant [dict get $opts -participant]]
    PreviewEvent $name <MediaPreviewOpen>
    return
}

proc ::tacky::media::remote::ClosePreview {name} {
    variable Preview
    if {![info exists Preview($name)]} return
    PreviewEvent $name <MediaPreviewClose>
    unset Preview($name)
    return
}

proc ::tacky::media::remote::PreviewEvent {name event} {
    variable Preview
    set p $Preview($name)
    set who {}
    if {[dict get $p room] ne ""} {
        lappend who -room [dict get $p room] -participant [dict get $p participant]
    }
    uplevel #0 [list {*}[dict get $p emit] $event -preview $name {*}$who]
    return
}

# ==========================================================================
# Frame E2EE (since 1.3.0); tacky::media has checked the arguments
# ==========================================================================

proc ::tacky::media::remote::SetFrameTransform {h args} {
    variable Peer
    if {![info exists Peer($h)]} { error "no such peer connection: $h" }
    FrameEvent $h <MediaFrameTransform> -fn [dict get $args -fn] -ctx [dict get $args -ctx]
    return
}

# The page has no pc before <MediaOpen>: what is said of one earlier waits
# and follows that event, in order.
proc ::tacky::media::remote::FrameEvent {h event args} {
    variable Peer
    if {[dict get $Peer($h) opened]} {
        Event $h $event {*}$args
    } else {
        dict lappend Peer($h) pending [list $event {*}$args]
    }
    return
}

# A ring is the call's, not a pc's, so it brings its own -emit.
proc ::tacky::media::remote::OpenKeyRing {ring args} {
    variable Ring
    if {![dict exists $args -emit] || [dict get $args -emit] eq ""} {
        error "remote media backend: openKeyRing needs -emit"
    }
    set Ring($ring) [dict get $args -emit]
    RingEvent $ring <MediaKeyRingOpen> -key_derivation HKDF \
        -ratchet_salt LKFrameEncryptionKey \
        -ratchet_window [dict get $args -ratchet-window] \
        -failure_tolerance [dict get $args -failure-tolerance] \
        -key_ring_size [dict get $args -key-ring-size]
    return
}

proc ::tacky::media::remote::SetFrameKey {ring args} {
    RingEvent $ring <MediaFrameKey> -participant [dict get $args -participant] \
        -index [dict get $args -index] -key [binary encode base64 [dict get $args -key]]
    return
}

proc ::tacky::media::remote::SetFrameKeyIndex {ring args} {
    RingEvent $ring <MediaFrameKeyIndex> -participant [dict get $args -participant] \
        -index [dict get $args -index]
    return
}

proc ::tacky::media::remote::RatchetFrameKey {ring args} {
    RingEvent $ring <MediaFrameRatchet> -participant [dict get $args -participant] \
        -index [dict get $args -index]
    return
}

proc ::tacky::media::remote::SetSifTrailer {ring args} {
    RingEvent $ring <MediaSifTrailer> -trailer [binary encode base64 [dict get $args -trailer]]
    return
}

proc ::tacky::media::remote::CloseKeyRing {ring} {
    variable Ring
    if {![info exists Ring($ring)]} return
    RingEvent $ring <MediaKeyRingClose>
    unset Ring($ring)
    return
}

proc ::tacky::media::remote::SetFrameCryptor {h track args} {
    variable Peer
    if {![info exists Peer($h)]} { error "no such peer connection: $h" }
    set mid [dict get $args -mid]
    if {$mid eq ""} { set mid $track }
    FrameEvent $h <MediaFrameCryptor> -track $track -mid $mid \
        -direction [dict get $args -direction] -ring [dict get $args -ring] \
        -participant [dict get $args -participant] -enabled [dict get $args -enabled]
    return
}

proc ::tacky::media::remote::RingEvent {ring event args} {
    variable Ring
    if {![info exists Ring($ring)]} { error "no such key ring: $ring" }
    uplevel #0 [list {*}$Ring($ring) $event -ring $ring {*}$args]
    return
}

# The page names a pc by its sid, and every pc here was created with one, so
# the backend finds it itself: a cryptor runs on any pc on the page, a call's
# or another module's.
proc ::tacky::media::remote::frame_report {sid track participant state} {
    variable Peer
    if {$state ni $::tacky::media::FRAME_STATES} {
        error "frame_state: -state $state is not one of [join $::tacky::media::FRAME_STATES {, }]"
    }
    foreach h [array names Peer] {
        if {[dict get $Peer($h) sid] eq $sid} {
            ::tacky::media::emit $h frameCryptorState track $track \
                participant $participant state $state
            return
        }
    }
    return
}

# ==========================================================================
# Media attachment and devices: the page's own business, so no-ops
# ==========================================================================

proc ::tacky::media::remote::AttachAudio {h track args} { return }
proc ::tacky::media::remote::SetAudioDevice {h args} { return }
proc ::tacky::media::remote::SetAudioVolume {h args} { return }
proc ::tacky::media::remote::AttachVideoSender {h track args} { return }
proc ::tacky::media::remote::AttachVideoReceiver {h track args} { return }
proc ::tacky::media::remote::SetVideoEnabled {h args} { return }
proc ::tacky::media::remote::SetVideoDevice {h args} { return }

# No device capability is declared, so a caller that gets here has already
# been told what it will find.
proc ::tacky::media::remote::EnumerateAudioDevices {args} {
    Answer $args [dict create capture {} playback {}]
    return
}

proc ::tacky::media::remote::EnumerateCameras {args} {
    Answer $args {}
    return
}

proc ::tacky::media::remote::Answer {opts value} {
    if {![dict exists $opts -command] || [dict get $opts -command] eq ""} {
        return
    }
    uplevel #0 [list {*}[dict get $opts -command] $value]
    return
}

# ==========================================================================
# The page's half
# ==========================================================================

# One report from the page for a pc: `localDescription sdp S sdpType T`,
# `iceCandidate candidate C mid M`, `connectionState state S`, `track track T
# kind K mid M`, or `error reason R` (fatal: the page could not do its half,
# and the call ends). The caller (tacky_calls) has already matched the sid to
# a pc and dropped a report for a call with none; a pc this backend does not
# hold is stale -- a page answering for a call already torn down -- and is
# dropped quietly. A candidate with no mid means the audio m-line, the one a
# call is guaranteed to have.
proc ::tacky::media::remote::event {h type args} {
    variable Peer
    if {![info exists Peer($h)]} return
    switch -- $type {
        localDescription {
            ::tacky::media::emit $h localDescription {*}$args
        }
        iceCandidate {
            set mid audio
            if {[dict exists $args mid] && [dict get $args mid] ne ""} {
                set mid [dict get $args mid]
            }
            ::tacky::media::emit $h iceCandidate \
                candidate [dict get $args candidate] mid $mid
        }
        connectionState {
            ::tacky::media::emit $h connectionState state [dict get $args state]
        }
        track {
            # A 1:1 call's page renders the peer's tracks itself and need
            # not say; an SFU subscriber's reports each (calls media_track,
            # since 1.3.0), so its owner knows whose it is and the page's
            # track id names their tile.
            set mid ""
            if {[dict exists $args mid]} { set mid [dict get $args mid] }
            ::tacky::media::emit $h track track [dict get $args track] \
                kind [dict get $args kind] mid $mid
        }
        audioLevel {
            ::tacky::media::emit $h audioLevel local [dict get $args local] \
                remote [dict get $args remote]
        }
        error {
            ::tacky::media::emit $h error op page \
                reason [dict get $args reason] fatal 1
        }
        dataState {
            ::tacky::media::emit $h dataChannel state [dict get $args state]
        }
        dataMessage {
            ::tacky::media::emit $h dataMessage \
                bytes [binary decode base64 [dict get $args b64]]
        }
        dataLow {
            ::tacky::media::emit $h dataLow
        }
        default { error "remote media backend: unknown report $type" }
    }
    return
}

# ==========================================================================
# Internals
# ==========================================================================

# The page is asked for a pc once, in the role the first description decides.
proc ::tacky::media::remote::OpenAs {h role} {
    variable Peer
    if {[dict get $Peer($h) opened]} return
    dict set Peer($h) opened 1
    set servers [lmap url [dict get $Peer($h) iceServers] {ice_server_dict $url}]
    # ice_relay_only: the page's pc takes iceTransportPolicy 'relay'.
    set relay {}
    if {[dict get $Peer($h) relay]} { set relay {-relay_only 1} }
    if {[dict get $Peer($h) data]} {
        Event $h <MediaOpen> -role $role -data 1 -ice_servers $servers {*}$relay
    } else {
        set sfu {}
        if {[dict get $Peer($h) sfu] ne ""} { set sfu [list -sfu [dict get $Peer($h) sfu]] }
        if {[dict get $Peer($h) e2ee]} { lappend sfu -e2ee 1 }
        # A call with a Delta Chat app: the page speaks its two data
        # channels beside the media (the header, "The candidate channel").
        if {[dict get $Peer($h) candch]} { lappend sfu -candidate_channel 1 }
        Event $h <MediaOpen> -role $role -video [dict get $Peer($h) video] \
            -ice_servers $servers {*}$sfu {*}$relay
    }
    set pending [dict get $Peer($h) pending]
    dict set Peer($h) pending {}
    foreach ev $pending { Event $h {*}$ev }
    return
}

proc ::tacky::media::remote::Event {h name args} {
    variable Peer
    set peer $Peer($h)
    set who {}
    if {[dict get $peer room] ne ""} {
        lappend who -room [dict get $peer room] -participant [dict get $peer participant]
    }
    uplevel #0 [list {*}[dict get $peer emit] $name -sid [dict get $peer sid] {*}$who {*}$args]
    return
}

# One XEP-0215 service, from the libdatachannel URL extdisco renders it as
# (`turn:user:pass@host:port?transport=udp`) into the shape RTCPeerConnection
# takes: an `RTCIceServer` with the credentials beside the URL rather than in
# it -- a browser rejects userinfo in a TURN URL outright. The URL stays the
# internal form because the in-process backends take it as it is, and one
# shape inside means one place to test. An unrecognised scheme yields {}.
proc ::tacky::media::remote::ice_server_dict {url} {
    if {![regexp {^(stuns?|turns?):(?:([^:@/?]*)(?::([^@/?]*))?@)?([^@]+)$} \
            $url -> scheme user pass rest]} {
        return {}
    }
    return [dict create urls "$scheme:$rest" \
        username [url_decode $user] credential [url_decode $pass]]
}

# The inverse of extdisco's UrlEncode: every %XX is one byte of UTF-8. A
# hand-rolled loop rather than the `subst` idiom, which would evaluate a
# password containing brackets.
proc ::tacky::media::remote::url_decode {s} {
    set bytes ""
    foreach piece [regexp -all -inline {%[0-9A-Fa-f]{2}|[^%]+|%} $s] {
        if {[string length $piece] == 3 && [string index $piece 0] eq "%"} {
            append bytes [binary format H2 [string range $piece 1 2]]
        } else {
            append bytes [encoding convertto utf-8 $piece]
        }
    }
    return [encoding convertfrom utf-8 $bytes]
}
