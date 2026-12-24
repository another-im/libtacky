# tacky::media with the media half in the embedding app. Tacky keeps Jingle,
# call state and the SDP; the app drives its own peer connection - a browser's
# RTCPeerConnection, WebRTC.xcframework, Android's org.webrtc - on platforms
# where the WebRTC stack belongs to the host and cannot be linked in.
#
# Every command becomes one event for the app (backend sends it as
# `media <HostCommand>`, with `op` naming the verb); every answer comes back
# through `event` below (backend exposes it as `media host_event`). Nothing waits:
# commands are fire and forget, answers arrive whenever the app gets to them,
# and one for a pc that has gone is dropped.
#
# Handles: tacky names the pcs and the tracks it adds, and its own track
# handles double as their mids; the app names the tracks the peer adds and
# reports each with a `track` event.
#
# The app owns its devices - a browser has its own picker and its own volume -
# so this backend declares none and never asks. It does declare `videoChannel`,
# in the host form: the descriptor is the app's own track id.
#
# An app whose pcs renegotiate says so with `open -renegotiate 1`
# (tacky_type's -media-renegotiate), and the backend declares `renegotiate`:
# video added to or stopped in a running call is the app's own
# renegotiation, as the page's is (calls.tcl, "Renegotiation"):
#
#   <- {pc PC type localDescription sdpType offer sdp SDP}, unasked, once
#      the call is up: the app added a video track (or stopped one, its
#      m-section rejected) and set its new offer. Tacky sends the
#      content-add (content-remove) and answers with
#   -> {op setRemoteDescription pc PC sdpType answer sdp SDP}: the peer's
#      answer, or one with the new m-sections rejected (port 0) when the
#      peer refused them, failed or kept silent for 30 s
#   -> {op setRemoteDescription pc PC sdpType offer sdp SDP}, then
#      {op setLocalDescription pc PC sdpType answer sdp ""}: the peer's
#      content-add (content-remove). The answer the app sets comes back as
#      localDescription sdpType answer: a new m-section it kept is
#      accepted, one it rejected (port 0) refused; the peer's new video is
#      a `track` as any other
#
# An offer of the peer's the app cannot apply is answered
# {type error op setRemoteDescription sdpType offer} with no `fatal` (or
# fatal 1): its contents are rejected and the call goes on. fatal 0 there
# says the offer WAS applied (only something beside it was not), so the
# renegotiation would wait for an answer that never comes. The
# setLocalDescription that follows it then fails too; report that fatal 0
# (or not at all), since a fatal error there ends the call.
#
# One renegotiation at a time: when the app's offer crosses the peer's,
# the peer's offer still comes, and applying it rolls the app's back. Tacky
# never asks this app to add a track to a pc that is up or take one off
# (removeTrack): an SFU call keeps the camera and the screen it joined with.
#
# The self-view with no pc (tacky::media openPreview / closePreview, the
# `preview` capability) is two more commands, whose `pc` is the preview's
# name rather than a peer connection's:
#
#   {op openPreview  pc NAME deviceId ID ?room ROOM participant JID?}
#     -> show the camera under NAME, held for as long as the preview is
#        open: the one camera every pc's sender also uses (a clone of its
#        track per sender), so a pc closing does not stop it and it does
#        not freeze. deviceId is "" for the app's own choice. The channel
#        is NAME, {kind host id NAME}, and tacky reports it at once.
#        room and participant come only when the caller named them (a
#        group call names its room), as createPeer's do.
#     <- nothing on success; if no camera opens, host_event
#        {pc NAME type error op openPreview reason TEXT fatal 1}; if the
#        device asked for will not open and the default does,
#        {pc NAME type deviceFallback kind camera id ID reason TEXT}
#   {op closePreview pc NAME}
#     -> stop showing it and let go of the camera (it goes off once no
#        preview or sender holds it). A name not open is ignored.
#
# `close` ends every preview along with every pc.
#
# Frame E2EE (since 1.3.0), for an app opened with -frame-e2ee naming the
# modes its stack has, `transform`, `cryptor` or both (tacky::media's
# frameTransform and frameCryptor):
#
#   {op setFrameTransform pc PC fn ADDR ctx ADDR}
#     -> pass every encoded frame of PC's senders (before packetisation)
#        and receivers (after reassembly, before the decoder) through the C
#        function at fn, tacky-media's frame transform ABI 1.6
#        (tacky_media.h: int fn(void *ctx, int direction, const char
#        *track, tacky_media_frame *f)), on the media thread. ADDR is a
#        decimal string; fn "0" takes it off. The function returns 0 (use
#        out), 1 (pass in unchanged) or <0 (drop the frame). A
#        hook is taken off by setFrameTransform fn "0", by another
#        setFrameTransform for the pc, or by closePeer, whichever comes
#        first; ctx stays valid until the app has answered that it is off
#     <- {pc PC type frameTransformOff} once for each hook taken off, when
#        the media thread will call it no more (since 1.3.5). Tacky
#        releases the context only then: an app that never answers keeps
#        the call's cryptor, its keys included, in memory until the
#        process ends, and one that answers before its last call to fn
#        has returned lets that call read freed memory
#   {op openKeyRing ring R keyDerivation HKDF ratchetSalt LKFrameEncryptionKey
#        ratchetWindowSize N failureTolerance N keyRingSize N sharedKey 0}
#     -> a LiveKit key provider under R with those parameters (the salt as
#        UTF-8 bytes, 128-bit AES keys, no magic bytes); R is a call's, not
#        a pc's. HKDF and keyRingSize matter: LiveKit's native defaults
#        (PBKDF2, 16) do not decrypt a peer's frames
#   {op setFrameKey ring R participant ID index N key B64}
#     -> the 32 bytes of key material for ID at N (setKey:withIndex:
#        forParticipant:)
#   {op setFrameKeyIndex ring R participant ID index N}
#     -> ID's frames are encrypted under N: every sender cryptor of ID
#        takes N as its keyIndex
#   {op ratchetFrameKey ring R participant ID index N}
#   {op setSifTrailer ring R trailer B64}
#   {op closeKeyRing ring R}
#     -> forget R's keys; its cryptors stop
#   {op setFrameCryptor pc PC track T mid M direction send|recv ring R
#        participant ID enabled 0|1}
#     -> a frame cryptor on PC's sender of our track T (send) or receiver
#        of the peer's track T (recv), keyed by ID in R; enabled 0 passes
#        frames through. A second one for the same track replaces it
#     <- {pc PC type frameCryptorState track T participant ID state S}
#        on each state change, S one of new ok encryptionFailed
#        decryptionFailed missingKey keyRatcheted internalError
#
# Audio levels (since 1.3.0, optional): an app that measures them reports
# a pc's now and then, four a second at most being plenty, as
#
#   {pc PC type audioLevel local L remote L}
#     L 0 (silence) to 1 (full scale), linear as WebRTC's audioLevel (the
#     media-source's for local, the loudest inbound audio's for remote), -1
#     unknown; kept by tacky::media for its audioLevel (a group call's
#     speaking indicator), never passed to the pc's caller
#
#   ::tacky::media::host::event EV
#       one answer from the app, a dict with `pc`, `type` and that type's
#       keys, delivered to the pc's caller as it stands; no pc or type throws,
#       an unknown type or a missing key is a non-fatal `error` on the pc

package provide tacky::media::host 0.1

package require tacky::media

namespace eval ::tacky::media::host {
    variable Emit {}   ;# command prefix commands for the app go out on
    variable Mid {}    ;# pc -> track -> mid, as the app reported them

    # What the app may send, and what each one owes beyond `pc` and `type`.
    variable EVENTS {
        localDescription {sdp sdpType}
        iceCandidate     {candidate}
        gatheringState   {state}
        connectionState  {state}
        track            {track kind mid}
        deviceFallback   {kind id reason}
        error            {op reason}
        dataChannel      {state}
        dataMessage      {b64}
        dataLow          {}
        frameCryptorState {track participant state}
        audioLevel       {local remote}
        frameTransformOff {}
    }

    # Frame hooks the app was given and has not answered off yet (since
    # 1.3.5; the file header): Hooked pc -> 1 while one is set; Offs pc ->
    # how many were taken off, Acked pc -> how many the app said are off;
    # Waiting {targets script ...}: a script to run once Acked reaches the
    # targets ({pc n ...}), a frame E2EE's release (WhenUnhooked).
    variable Hooked {}
    variable Offs {}
    variable Acked {}
    variable Waiting {}

    # Whether the app has data channels: `open
    # -data-channel 1` says so; an app that never said is taken to have none,
    # and a transfer offers IBB alone.
    variable DataChannel 0

    # Whether the app restarts ICE: `open -ice-restart 1` says its pc takes
    # new credentials both ways, following the peer's restart (iceRestart)
    # and setting an offer under new ones of its own (restartIce: the
    # setLocalDescription command carries `iceRestart 1`).
    variable IceRestart 0

    # Whether the app renegotiates a pc that is up: `open -renegotiate 1`
    # (the file header).
    variable Renegotiate 0

    # The frame E2EE modes the app's stack has (since 1.3.0): `open
    # -frame-e2ee {transform cryptor}` names them; an app that never said has
    # neither, and an encrypted call cannot run on it.
    variable FrameE2ee {}
    variable FRAME_MODES {transform cryptor}

    # What the app's pcs do for an SFU call (since 1.3.0): `open -sfu-caps
    # {multiReceive recvonlyOffer sendonly}` names the ones it has
    # (tacky::media's capabilities of those names); an app that never said
    # has none of them.
    variable SfuCaps {}
    variable SFU_CAPS {multiReceive recvonlyOffer sendonly}

    # A candidate with no mid means the audio m-line: the one a caller cannot
    # name for itself, and the only m-line a call is guaranteed to have.
    variable DEFAULT_MID audio
}

::tacky::media register host ::tacky::media::host::Op

proc ::tacky::media::host::Op {op args} {
    return [::tacky::media::host::$op {*}$args]
}

namespace eval ::tacky::media::host {
    namespace export Open Close Capabilities Codecs PayloadTypes CreatePeer ClosePeer \
        AddTrack SetLocalDescription SetRemoteDescription AddRemoteCandidate \
        AttachAudio SetAudioDevice SetAudioVolume AttachVideoSender \
        AttachVideoReceiver SetVideoEnabled SetVideoDevice \
        EnumerateAudioDevices EnumerateCameras \
        OpenDataChannel SendData CloseData OpenPreview ClosePreview \
        SetFrameTransform OpenKeyRing SetFrameKey SetFrameKeyIndex RatchetFrameKey \
        SetSifTrailer CloseKeyRing SetFrameCryptor SetCodecPreference
}

# The app's engine picks its own codecs (media.tcl: setCodecPreference).
proc ::tacky::media::host::SetCodecPreference {pc args} {}

# Lifecycle

# Reopening without -emit keeps the channel the app is already listening on:
# a backend swapped out and back is the same app.
proc ::tacky::media::host::Open {args} {
    variable Emit
    variable DataChannel
    variable IceRestart
    variable Renegotiate
    variable FrameE2ee
    variable FRAME_MODES
    variable SfuCaps
    variable SFU_CAPS
    if {[dict exists $args -emit]} {
        set Emit [dict get $args -emit]
    }
    if {[dict exists $args -data-channel]} {
        set DataChannel [expr {[dict get $args -data-channel] ? 1 : 0}]
    }
    if {[dict exists $args -ice-restart]} {
        set IceRestart [expr {[dict get $args -ice-restart] ? 1 : 0}]
    }
    if {[dict exists $args -renegotiate]} {
        set Renegotiate [expr {[dict get $args -renegotiate] ? 1 : 0}]
    }
    if {[dict exists $args -frame-e2ee]} {
        set modes [dict get $args -frame-e2ee]
        foreach mode $modes {
            if {$mode ni $FRAME_MODES} {
                error "host media backend: -frame-e2ee takes [join $FRAME_MODES { and }], not $mode"
            }
        }
        set FrameE2ee [lsort -unique $modes]
    }
    if {[dict exists $args -sfu-caps]} {
        set caps [dict get $args -sfu-caps]
        foreach cap $caps {
            if {$cap ni $SFU_CAPS} {
                error "host media backend: -sfu-caps takes [join $SFU_CAPS {, }], not $cap"
            }
        }
        set SfuCaps [lsort -unique $caps]
    }
    return
}

proc ::tacky::media::host::Close {} {
    variable Mid
    variable Hooked
    variable Offs
    variable Acked
    variable Waiting
    Command close
    set Mid {}
    # The app may still be calling a hook as it closes and says nothing
    # more: what waits for its word is never released (the file header).
    set Hooked {}
    set Offs {}
    set Acked {}
    set Waiting {}
    return
}

# sharedCapture is a claim on the embedding app: it can attach the same
# camera and microphone to several pcs at once, which libwebrtc in an app
# does by adding one track to each pc. An app that cannot answers
# attachVideoSender with an `error` (fatal 0) and that pc goes without video.
# preview is a claim of the same kind: it shows that camera with no pc
# (openPreview above); an app that cannot answers with the fatal error, and
# the caller goes on without a self-view.
proc ::tacky::media::host::Capabilities {} {
    variable DataChannel
    variable IceRestart
    variable Renegotiate
    variable FrameE2ee
    variable SfuCaps
    return [dict create \
        frameTransform [expr {"transform" in $FrameE2ee}] \
        frameCryptor [expr {"cryptor" in $FrameE2ee}] \
        multiReceive [expr {"multiReceive" in $SfuCaps}] \
        recvonlyOffer [expr {"recvonlyOffer" in $SfuCaps}] \
        sendonly [expr {"sendonly" in $SfuCaps}] \
        audioDevices 0 audioVolume 0 cameras 0 videoDevice 0 videoChannel 1 \
        autoAnswer 0 sdpSanitize 0 trickleIce 1 sharedCapture 1 \
        audioCalls 1 videoCalls 1 preview 1 dataChannel $DataChannel \
        iceRestart $IceRestart restartIce $IceRestart renegotiate $Renegotiate]
}

# No opinion: what the app's stack decodes is the app's to know.
proc ::tacky::media::host::Codecs {} {
    return {audio {} video {}}
}

# The map every WebRTC stack an app embeds (libwebrtc in WebRTC.xcframework
# and org.webrtc, a browser's) sends and decodes, under libwebrtc's default
# ids. The app negotiates its own ids per session; these are what a Muji
# conference gets announced with when we start one.
proc ::tacky::media::host::PayloadTypes {} {
    return {audio {{id 111 name opus clockrate 48000 channels 2}}
            video {{id 96 name VP8 clockrate 90000}}}
}

# Peer connections

# A pc may name a room and participant (`-room` and `-participant`), so the
# app can file it under the room's call view; a 1:1 call's createPeer has
# neither key. A leg of an SFU call says which (`-sfu publisher` sends our
# tracks only, `-sfu subscriber` takes the server's offers of everyone
# else's and sends nothing; since 1.3.0); any other pc has no `sfu` key.
# A pc of a call whose frames are encrypted says `-e2ee 1` (since 1.3.0):
# the app must not let it carry media without the frame hook it is given.
proc ::tacky::media::host::CreatePeer {h args} {
    set opts [dict merge {-ice-servers {} -room "" -participant "" -data 0 -sfu "" -relay-only 0 -e2ee 0
        -candidate-channel 0} $args]
    set who {}
    # A call with a Delta Chat app: the app's pc speaks that app's two data
    # channels beside the media (media_remote.tcl, "The candidate channel").
    if {[dict get $opts -candidate-channel]} { lappend who -candidateChannel 1 }
    # ice_relay_only: the app's pc takes the ICE transport policy relay.
    if {[dict get $opts -relay-only]} { lappend who -relayOnly 1 }
    if {[dict get $opts -room] ne ""} {
        lappend who -room [dict get $opts -room] -participant [dict get $opts -participant]
    }
    if {[dict get $opts -data]} { lappend who -data 1 }
    if {[dict get $opts -sfu] in {publisher subscriber}} { lappend who -sfu [dict get $opts -sfu] }
    if {[dict get $opts -e2ee]} { lappend who -e2ee 1 }
    Command createPeer -pc $h -iceServers [dict get $opts -ice-servers] {*}$who
    return
}

# The data channel (media.tcl's, over the app): three commands out, the bytes base64;
# the app answers with dataChannel / dataMessage / dataLow events.
proc ::tacky::media::host::OpenDataChannel {h args} {
    set opts [dict merge {-label file} $args]
    Command openDataChannel -pc $h -label [dict get $opts -label]
    return
}

proc ::tacky::media::host::SendData {h bytes} {
    Command sendData -pc $h -b64 [binary encode base64 $bytes]
    return
}

proc ::tacky::media::host::CloseData {h} {
    Command closeData -pc $h
    return
}

proc ::tacky::media::host::ClosePeer {h} {
    variable Mid
    dict unset Mid $h
    Unhook $h
    Command closePeer -pc $h
    return
}

proc ::tacky::media::host::AddTrack {h track args} {
    set opts [dict merge {-kind audio -direction sendrecv} $args]
    Command addTrack -pc $h -track $track \
        -kind [dict get $opts -kind] -direction [dict get $opts -direction]
    return
}

# -ice-restart 1 (restartIce): the offer is made under new ICE credentials.
# A track stays, `renegotiate` or not: an app that renegotiates stops its
# video by an offer of its own (the file header).
proc ::tacky::media::host::RemoveTrack {h track} {
    error "removeTrack: the host app's pcs do not take a track off"
}

proc ::tacky::media::host::RepublishTrack {h track} {
    error "republishTrack: the host app publishes no track of a pc anew"
}

proc ::tacky::media::host::SetLocalDescription {h args} {
    set opts [dict merge {-sdp "" -type "" -ice-restart 0} $args]
    set extra {}
    if {[dict get $opts -ice-restart]} { lappend extra -iceRestart 1 }
    Command setLocalDescription -pc $h \
        -sdp [dict get $opts -sdp] -sdpType [dict get $opts -type] {*}$extra
    return
}

proc ::tacky::media::host::SetRemoteDescription {h args} {
    set opts [dict merge {-sdp "" -type ""} $args]
    Command setRemoteDescription -pc $h \
        -sdp [dict get $opts -sdp] -sdpType [dict get $opts -type]
    return
}

proc ::tacky::media::host::AddRemoteCandidate {h args} {
    set opts [dict merge {-candidate "" -mid ""} $args]
    Command addRemoteCandidate -pc $h \
        -candidate [dict get $opts -candidate] -mid [dict get $opts -mid]
    return
}

# Media attachment

proc ::tacky::media::host::AttachAudio {h track args} {
    set opts [dict merge \
        {-input "" -output "" -input-volume 1.0 -output-volume 1.0} $args]
    Command attachAudio -pc $h -track $track \
        -input [dict get $opts -input] -output [dict get $opts -output] \
        -inputVolume [dict get $opts -input-volume] \
        -outputVolume [dict get $opts -output-volume]
    return
}

proc ::tacky::media::host::SetAudioDevice {h args} {
    set opts [dict merge {-kind "" -id ""} $args]
    Command setAudioDevice -pc $h \
        -kind [dict get $opts -kind] -id [dict get $opts -id]
    return
}

proc ::tacky::media::host::SetAudioVolume {h args} {
    set opts [dict merge {-kind "" -volume 1.0} $args]
    Command setAudioVolume -pc $h \
        -kind [dict get $opts -kind] -volume [dict get $opts -volume]
    return
}

# The channel goes out with the command rather than after it: it is the app's
# own track id, so there is nothing to wait for.
proc ::tacky::media::host::AttachVideoSender {h track args} {
    set opts [dict merge {-device-id ""} $args]
    Command attachVideoSender -pc $h -track $track \
        -deviceId [dict get $opts -device-id]
    Channel $h $track preview
    return
}

proc ::tacky::media::host::AttachVideoReceiver {h track args} {
    Command attachVideoReceiver -pc $h -track $track
    Channel $h $track incoming
    return
}

proc ::tacky::media::host::SetVideoEnabled {h args} {
    set opts [dict merge {-on 1} $args]
    Command setVideoEnabled -pc $h -on [dict get $opts -on]
    return
}

# A self-view no pc is sending, under $name in place of a pc. The channel is
# $name, so it goes out with the command as a sender's does.
proc ::tacky::media::host::OpenPreview {name args} {
    set opts [dict merge {-device-id "" -room "" -participant ""} $args]
    set who {}
    if {[dict get $opts -room] ne ""} {
        lappend who -room [dict get $opts -room] -participant [dict get $opts -participant]
    }
    Command openPreview -pc $name -deviceId [dict get $opts -device-id] {*}$who
    ::tacky::media::emit $name videoChannel track "" direction preview \
        mid "" channel [dict create kind host id $name]
    return
}

proc ::tacky::media::host::ClosePreview {name} {
    Command closePreview -pc $name
    return
}

proc ::tacky::media::host::SetVideoDevice {h args} {
    set opts [dict merge {-id ""} $args]
    Command setVideoDevice -pc $h -id [dict get $opts -id]
    return
}

# Frame E2EE (since 1.3.0). tacky::media has checked the arguments.

proc ::tacky::media::host::SetFrameTransform {h args} {
    variable Hooked
    Unhook $h
    if {[dict get $args -fn] ne "0"} { dict set Hooked $h 1 }
    Command setFrameTransform -pc $h -fn [dict get $args -fn] -ctx [dict get $args -ctx]
    return
}

# PC's hook, if one is set, taken off by the command about to go out: one
# more frameTransformOff owed.
proc ::tacky::media::host::Unhook {pc} {
    variable Hooked
    variable Offs
    if {![dict exists $Hooked $pc]} return
    dict unset Hooked $pc
    dict incr Offs $pc
    return
}

# SCRIPT at global level once the app has answered frameTransformOff for
# every hook of PCS taken off so far, and for the one each still has (since
# 1.3.5): a frame transform's context released only when no call into it
# can come. At once when nothing is owed.
proc ::tacky::media::host::WhenUnhooked {pcs script} {
    variable Hooked
    variable Offs
    variable Waiting
    set targets {}
    foreach pc [lsort -unique $pcs] {
        set n [expr {[dict getdef $Offs $pc 0] + [dict exists $Hooked $pc]}]
        if {$n > 0} { dict set targets $pc $n }
    }
    lappend Waiting $targets $script
    RunUnhooked
    return
}

proc ::tacky::media::host::RunUnhooked {} {
    variable Acked
    variable Waiting
    set keep {}
    set run {}
    foreach {targets script} $Waiting {
        set owed 0
        dict for {pc n} $targets {
            if {[dict getdef $Acked $pc 0] < $n} { set owed 1; break }
        }
        if {$owed} { lappend keep $targets $script } else { lappend run $script }
    }
    set Waiting $keep
    foreach script $run { catch {uplevel #0 $script} }
    return
}

proc ::tacky::media::host::OpenKeyRing {ring args} {
    Command openKeyRing -ring $ring -keyDerivation HKDF \
        -ratchetSalt LKFrameEncryptionKey \
        -ratchetWindowSize [dict get $args -ratchet-window] \
        -failureTolerance [dict get $args -failure-tolerance] \
        -keyRingSize [dict get $args -key-ring-size] -sharedKey 0
    return
}

proc ::tacky::media::host::SetFrameKey {ring args} {
    Command setFrameKey -ring $ring -participant [dict get $args -participant] \
        -index [dict get $args -index] -key [binary encode base64 [dict get $args -key]]
    return
}

proc ::tacky::media::host::SetFrameKeyIndex {ring args} {
    Command setFrameKeyIndex -ring $ring -participant [dict get $args -participant] \
        -index [dict get $args -index]
    return
}

proc ::tacky::media::host::RatchetFrameKey {ring args} {
    Command ratchetFrameKey -ring $ring -participant [dict get $args -participant] \
        -index [dict get $args -index]
    return
}

proc ::tacky::media::host::SetSifTrailer {ring args} {
    Command setSifTrailer -ring $ring -trailer [binary encode base64 [dict get $args -trailer]]
    return
}

proc ::tacky::media::host::CloseKeyRing {ring} {
    Command closeKeyRing -ring $ring
    return
}

# The mid, when the caller has none, is the one the app reported with the
# peer's track, or our own track's handle (which doubles as its mid).
proc ::tacky::media::host::SetFrameCryptor {h track args} {
    variable Mid
    set mid [dict get $args -mid]
    if {$mid eq ""} {
        set mid $track
        if {[dict exists $Mid $h $track]} { set mid [dict get $Mid $h $track] }
    }
    Command setFrameCryptor -pc $h -track $track -mid $mid \
        -direction [dict get $args -direction] -ring [dict get $args -ring] \
        -participant [dict get $args -participant] -enabled [dict get $args -enabled]
    return
}

# Device enumeration

# No device capability is declared, so a caller that gets here has already
# been told what it will find.
proc ::tacky::media::host::EnumerateAudioDevices {args} {
    Answer $args [dict create capture {} playback {}]
    return
}

proc ::tacky::media::host::EnumerateCameras {args} {
    Answer $args {}
    return
}

proc ::tacky::media::host::Answer {opts value} {
    if {![dict exists $opts -command] || [dict get $opts -command] eq ""} {
        return
    }
    uplevel #0 [list {*}[dict get $opts -command] $value]
    return
}

# The app's half

# One answer from the app: `pc`, `type` and that type's own keys, which reach
# the pc's caller as they stand. An event with no pc or type is thrown back at
# the app; one that only the backend cannot place - an unknown type, a missing
# key - comes back as a non-fatal `error` on the pc.
proc ::tacky::media::host::event {ev} {
    variable EVENTS
    variable DEFAULT_MID
    variable Mid
    foreach key {pc type} {
        if {![dict exists $ev $key]} {
            error "host media event: no $key in $ev"
        }
    }
    set pc   [dict get $ev pc]
    set type [dict get $ev type]
    if {![dict exists $EVENTS $type]} {
        Reject $pc "unknown event type $type"
        return
    }
    set args [dict remove $ev pc type]
    if {$type eq "frameTransformOff"} {
        # Tacky's own bookkeeping, for no caller (the pc may be gone).
        variable Acked
        variable Offs
        if {[dict getdef $Acked $pc 0] < [dict getdef $Offs $pc 0]} { dict incr Acked $pc }
        RunUnhooked
        return
    }
    if {$type eq "iceCandidate"
            && (![dict exists $args mid] || [dict get $args mid] eq "")} {
        dict set args mid $DEFAULT_MID
    }
    foreach key [dict get $EVENTS $type] {
        if {![dict exists $args $key]} {
            Reject $pc "$type event has no $key"
            return
        }
    }
    if {$type eq "track"} {
        dict set Mid $pc [dict get $args track] [dict get $args mid]
    }
    if {$type eq "frameCryptorState"
            && [dict get $args state] ni $::tacky::media::FRAME_STATES} {
        Reject $pc "frameCryptorState state [dict get $args state] is not one of\
            [join $::tacky::media::FRAME_STATES {, }]"
        return
    }
    if {$type eq "dataMessage"} {
        if {[catch {binary decode base64 -strict [dict get $args b64]} bytes]} {
            Reject $pc "dataMessage b64 is not base64"
            return
        }
        ::tacky::media::emit $pc dataMessage bytes $bytes
        return
    }
    ::tacky::media::emit $pc $type {*}$args
    return
}

proc ::tacky::media::host::Reject {pc reason} {
    ::tacky::media::emit $pc error op hostEvent reason $reason fatal 0
    return
}

# Internals

proc ::tacky::media::host::Command {op args} {
    variable Emit
    if {$Emit eq ""} return
    uplevel #0 [list {*}$Emit -op $op {*}$args]
    return
}

proc ::tacky::media::host::Channel {pc track direction} {
    variable Mid
    set mid $track
    if {[dict exists $Mid $pc $track]} { set mid [dict get $Mid $pc $track] }
    ::tacky::media::emit $pc videoChannel track $track direction $direction \
        mid $mid channel [dict create kind host id $track]
    return
}
