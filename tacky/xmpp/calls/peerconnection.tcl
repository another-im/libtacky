if 0 {
    tacky_calls_peerconnection - a call's peer connection: the seam to
    tacky::media. It is made and closed here, its tracks are attached here,
    and what the engine says comes in here (OnMediaEvent) and goes to the part
    it is for.

    An event may come before the command that caused it returns, a fatal error
    among them (media.tcl): after any command the call may be gone.

                             datachannel  webrtc        host (app)     remote (page)
    who offers mid-call      nobody       we ask        the app        the page
    autoAnswer, sdpSanitize  1, 1         0, 0          0, 0           1, 0
    renegotiate              0            1             opened with    1
    restartIce, iceRestart   0, 0         1, 1          opened with    opened with
    rtpReceived              -1           counts        -1             -1
    certificate              yes          yes           no             no
    twoVideos                no           opened with   no             opened with

    PC + media plumbing

    tacky::media events (async, delivered on the Tcl main thread)
}

tacky::type tacky_calls_peerconnection {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # sid -> why the description applied last was refused (remote).
    variable SdpErrors {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # Create a fresh pc and bind its events to this sid. Caller side then
    # adds tracks and attaches media; callee side drives
    # setRemoteDescription and attaches from the `track` events.
    # The pc is the call's only once createPeer took it: a backend that
    # refuses it (an ICE URL it cannot parse) raises, and the call is then
    # failed by its caller with no pc of its own to close.
    method CreatePc {sid iceServers} {
        set pc $calls/$sid
        # A second pc of a call (a direct start given up, then a proceed) has
        # a name of its own: what the first still has queued is not its.
        if {[$record get $sid direct_try]} { append pc "#[$record get $sid direct_try]" }
        # -sid, -emit and -video are for the remote backend, whose events
        # go out on this client's `calls` module under the call's sid; the
        # others ignore them (media.tcl, createPeer).
        # A group-call leg also names its room and participant, which the
        # page and the app use to share one capture between a room's legs.
        set group {}
        if {[$calls legs is $sid]} {
            set group [list -room [$record get $sid group] \
                -participant [$record get $sid peer]]
        }
        ::tacky::media createPeer $pc \
            -command [mymethod OnMediaEvent $sid] -ice-servers $iceServers \
            -relay-only [$record getdef $sid relay_only 0] \
            -sid $sid -emit [list $client emit calls] \
            -video [$record get $sid video_local] {*}$group \
            {*}[$record getdef $sid pc_opts {}] \
            {*}[expr {[$record get $sid sas_cert] ne ""
                ? [list -certificate [$record get $sid sas_cert]] : ""}]
        # The engine died as it made it, and the call with it.
        if {![$record has $sid]} {
            catch {::tacky::media closePeer $pc}
            return ""
        }
        $record set $sid pc $pc
        $calls AskTwoVideos $sid
        return $pc
    }

    # Attach the mic + speaker to a track. The persisted
    # audio_input_device / audio_output_device settings pin specific
    # endpoints; a backend that cannot open one falls back to its default
    # and says so with deviceFallback, so a stale setting - a device that
    # went away, or an id stored against another backend - can't brick
    # every call.
    method AttachMedia {sid track} {
        set backend [$client cget -owner]
        $record set $sid track $track
        # A call held or muted before its media came up starts silent.
        set inVol [expr {[$calls MaySend $sid audio] ? [$backend audio get_volume -kind capture] : 0.0}]
        set outVol [expr {[$calls MayHear $sid audio] ? [$backend audio get_volume -kind playback] : 0.0}]
        ::tacky::media attachAudio [$record get $sid pc] $track \
            -input         [$backend audio get_preferred_device -kind capture] \
            -output        [$backend audio get_preferred_device -kind playback] \
            -input-volume  $inVol \
            -output-volume $outVol
    }

    # Camera -> the peer, plus a self-view: the backend answers with a
    # preview videoChannel, which OnVideoChannel turns into <VideoPreview>.
    # The camera muted (or the call held) before it comes up stays off, and a
    # backend of this process, told so first, does not open it before it is
    # on; told after as well, for the hosts that take the attach first.
    method AttachVideoSender {sid track} {
        if {[$record get $sid vsend]} return
        if {[$record get $sid vsource] eq "lost"} { $record set $sid vsource camera }
        set camId [$calls VideoDeviceId $sid]
        $record set $sid vsend 1
        $record set $sid video_preview ""
        set off [expr {![$calls MaySend $sid video]}]
        if {$off && [$self can ownsPc]} {
            ::tacky::media setVideoEnabled [$record get $sid pc] -on 0
            if {![$record has $sid]} return
        }
        ::tacky::media attachVideoSender [$record get $sid pc] $track \
            -device-id $camId
        if {[$record has $sid] && ![$calls MaySend $sid video]} {
            ::tacky::media setVideoEnabled [$record get $sid pc] -on 0
        }
    }

    # The peer's camera -> a frame channel. The backend answers with an
    # incoming videoChannel, which OnVideoChannel turns into <VideoTrack>.
    method AttachVideoReceiver {sid track} {
        if {[$record get $sid vrecv]} return
        $record set $sid vtrack $track
        $record set $sid vrecv 1
        $record set $sid video_track ""
        ::tacky::media attachVideoReceiver [$record get $sid pc] $track
    }

    # Turn a backend video channel descriptor into calls-event -flag args.
    # A frame stream is named; a host-rendered channel just carries its id.
    method VideoEventArgs {ch} {
        set out {}
        foreach key {name id} {
            if {[dict exists $ch $key]} {
                lappend out -$key [dict get $ch $key]
            }
        }
        return $out
    }

    # Free media + pc for one call. The backend owns the ordering its own
    # handles need; all this decides is whether the video half was ever up,
    # since <VideoEnded> is owed only then. Whether the call still stands: a
    # host may end it inside that event, and then nothing is left to end: the
    # outcome is the host's.
    method TeardownMedia {sid} {
        if {![$record has $sid]} { return 0 }
        set call [$record get $sid]
        set hadVideo [expr {[dict get $call vsend] || [dict get $call vrecv]}]
        if {[dict get $call pc] ne -1} {
            ::tacky::media closePeer [dict get $call pc]
        }
        $calls record emptied $sid
        if {$hadVideo} {
            $client emit calls <VideoEnded> -sid $sid -mid $::tacky_calls::VIDEO_MID
        }
        $record has $sid
    }

    # One sink per call; $sid was bound at createPeer. A call torn down
    # while the backend still had events queued is gone from Calls, and the
    # check here is what every handler below relies on to assume it is not.
    method OnMediaEvent {sid ev} {
        if {![$record has $sid]} return
        # SDP is logged where it is sent.
        if {[dict get $ev type] ne "localDescription"} {
            jlog debug "media event (sid=$sid): [dict remove $ev pc]"
        }
        # A relay-only pc's (ice_relay_only): whatever its backend gathered
        # beside the relays never reaches the peer.
        set relay [$record getdef $sid relay_only 0]
        switch -- [dict get $ev type] {
            localDescription {
                set sdp [dict get $ev sdp]
                if {$relay} { set sdp [extdisco_relay_sdp $sdp] }
                $calls OnLocalDescription $sid $sdp [dict get $ev sdpType]
            }
            iceCandidate {
                set cand [dict get $ev candidate]
                if {$relay && [set cand [extdisco_relay_candidate $cand]] eq ""} {
                    jlog debug "call $sid: a candidate that is no relay's dropped (ice_relay_only)"
                    return
                }
                $calls OnLocalCandidate $sid $cand [dict get $ev mid]
            }
            connectionState { $calls OnPcState $sid [dict get $ev state] }
            gatheringState  { $calls OnGatheringState $sid [dict get $ev state] }
            track           { $calls OnTrack $sid $ev }
            videoChannel    { $calls OnVideoChannel $sid $ev }
            deviceFallback  { $calls OnDeviceFallback $sid $ev }
            deviceLost      { $calls OnDeviceLost $sid $ev }
            error           { $self OnMediaError $sid $ev }
        }
    }

    # Backend errors. Each op the module drives has its own report, since
    # the text and the consequence differ; anything else falls through to
    # the generic rule - fatal ends the call, advisory warns and it runs on.
    method OnMediaError {sid ev} {
        set op [dict get $ev op]
        set reason [dict get $ev reason]
        # An offer asked for that will not come.
        if {$op eq "setLocalDescription" && [$record get $sid offering]} {
            $record set $sid offering 0
            $calls RenegSettled $sid
        }
        switch -- $op {
            setRemoteDescription {
                # Advisory: the description was applied, but something
                # beside it was not (webrtc: an offered line it has no
                # track to send on). The call goes on, receiving there.
                if {[dict exists $ev fatal] && ![dict get $ev fatal]} {
                    $client emit calls <Warning> -sid $sid -reason $reason
                    return
                }
                # Recorded for the handler that issued it: with a backend
                # that reports synchronously it is still on the stack and
                # can answer the IQ accordingly.
                dict set SdpErrors $sid $reason
                if {[dict exists $ev sdpType]
                        && [dict get $ev sdpType] eq "answer"} {
                    # The peer's session-accept, the first answer of the
                    # call (no media yet, no renegotiation or ICE restart
                    # of ours under way): with it refused the call can
                    # never connect, so it fails now, and the peer hears
                    # why (an answer with no rtcp-mux for a backend that requires it
                    # would ring on forever).
                    # HandleSessionAccept does the same for a backend
                    # that reports while the accept is still on the stack.
                    set call [$record get $sid]
                    if {[dict get $call initiator] && [dict get $call answered_ts] eq ""
                            && [dict get $call reneg] eq ""
                            && [dict get $call restarting] == 0} {
                        if {[dict exists $call applying_accept]} return
                        dict unset SdpErrors $sid
                        $calls FailCall $sid "session-accept rejected: $reason" \
                            failed-application $reason
                        return
                    }
                    $client emit calls <Warning> -sid $sid \
                        -reason "session-accept rejected: $reason"
                    return
                }
                # The peer's renegotiation offer, reported after the call
                # that applied it returned: its contents are rejected and
                # the call goes on (OfferToHost takes a synchronous one).
                set reneg [$record get $sid reneg]
                if {$reneg ne "" && [dict get $reneg by] eq "peer"} {
                    dict unset SdpErrors $sid
                    $calls RenegOfferFailed $sid $reason
                    return
                }
                # An offer we cannot apply is fatal, and the
                # session-initiate is already acked — the peer thinks the
                # call is live, so terminate rather than leave it to
                # time out.
                $calls Finish $sid failed "remote offer rejected: $reason" -event Failed -say general-error
                return
            }
            addRemoteCandidate {
                # Stale, duplicate, wrong ufrag: skipped like an
                # unparsable one, since the others may still connect.
                jlog debug "transport-info: candidate rejected: $reason"
                return
            }
            attachAudio {
                # Advisory: one side found no device at all. The call
                # runs on with the other, and picking a device
                # (set_devices) opens it. A fatal one falls through.
                if {![dict getdef $ev fatal 0]} {
                    $client emit calls <Warning> -sid $sid -reason \
                        "[$self AudioSide $ev] device could not be opened: $reason"
                    return
                }
            }
            setAudioDevice {
                $client emit calls <Warning> -sid $sid \
                    -reason "[$self AudioSide $ev] device unavailable: $reason"
                return
            }
            setAudioVolume {
                $client emit calls <Warning> -sid $sid \
                    -reason "[$self AudioSide $ev] volume rejected: $reason"
                return
            }
            attachVideoSender {
                $record set $sid vsend 0
                # A screen that would not start (no portal, no PipeWire):
                # as one that ended.
                if {[$record get $sid vsource] eq "screen"} {
                    $calls ScreenLost $sid $reason
                    return
                }
                $client emit calls <Warning> -sid $sid \
                    -reason "video sender: $reason"
                return
            }
            setVideoDevice {
                if {[$record get $sid vsource] eq "screen"} {
                    $calls ScreenLost $sid $reason
                    return
                }
                if {[$self can ownsPc]} {
                    $calls CameraLost $sid $reason
                    return
                }
            }
            attachVideoReceiver {
                $record set $sid vrecv 0
                $record set $sid vtrack -1
                $client emit calls <Warning> -sid $sid \
                    -reason "video receiver: $reason"
                return
            }
        }
        if {[dict exists $ev fatal] && [dict get $ev fatal]} {
            # Once Jingle has started the peer thinks the call is live, so
            # it is told; before that there is no session to terminate.
            # A page's own word that the path is lost (Firefox after `failed`,
            # nothing heard after an ICE restart) is what ours would be.
            set say [expr {[string match "media path failed*" $reason] || [string match "the media did not come back*" $reason]
                ? "connectivity-error" : "general-error"}]
            $calls Finish $sid failed $reason -event Failed {*}[$calls ending IfSession $sid $say]
            return
        }
        $client emit calls <Warning> -sid $sid -reason $reason
    }

    method AudioSide {ev} {
        switch -- [dict getdef $ev kind ""] {
            capture { return input }
            camera  { return camera }
            default { return output }
        }
    }

    # Whether the engine there is can WORD: a capability by tacky::media's
    # name, or, where it is a matter of whose the pc is, by ours
    #   ownsPc       it lives in this process, and set_video drives it
    #   takesTracks  a track of ours joins it mid-call (not on the app's)
    #   pageReports  the page has it, and reports of it by sid
    # No backend's name is read anywhere else.
    method can {word} {
        set backend [::tacky::media backend]
        switch -- $word {
            ownsPc      { expr {$backend in {datachannel webrtc}} }
            takesTracks { expr {$backend ni {"" host}} }
            pageReports { expr {$backend eq "remote"} }
            default     { ::tacky::media capability $word }
        }
    }

    # COMMAND of tacky::media on the call's pc, its answer; "" for a call that
    # is gone (it may have gone inside the command before).
    method media {sid command args} {
        if {![$record has $sid]} { return "" }
        ::tacky::media $command [$record get $sid pc] {*}$args
    }

    # groupcall.tcl's name for it.
    method NativeBackend {} { $self can ownsPc }

    # The peer's description $sdp of $type (offer or answer) put on the call's
    # pc: `ok`, {error REASON}, or `gone` when the call ended meanwhile. The
    # reason of a backend that reports before it returns; one that reports
    # later has OnMediaError's report as the whole story, which nothing here
    # took and which is not the next description's: so the slot is emptied
    # first.
    method remote {sid type sdp} {
        dict unset SdpErrors $sid
        ::tacky::media setRemoteDescription [$record get $sid pc] -sdp $sdp -type $type
        if {![$record has $sid]} { return gone }
        set err [$self TakeSdpError $sid]
        if {$err ne ""} { return [list error $err] }
        return ok
    }

    method TakeSdpError {sid} {
        set err [dict getdef $SdpErrors $sid ""]
        dict unset SdpErrors $sid
        return $err
    }

    # The call is over.
    method forget {sid} { dict unset SdpErrors $sid }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_peerconnection { namespace path [list ::tacky_calls {*}[namespace path]] }
