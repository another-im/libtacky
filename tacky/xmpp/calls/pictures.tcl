if 0 {
    tacky_calls_pictures - the video of a call: our camera, or the screen in
    its place, turned on and off (set_video); the tracks and pictures that
    come; the devices of a call, and what is done when one is lost.
}

tacky::type tacky_calls_pictures {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record
    variable VideoSeq

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
        foreach name {VideoSeq} {
            namespace eval $selfns [list upvar #0 [$calls info vars $name] $name]
        }
    }

    destructor { cancel_instance_timers $selfns }

    # The camera on or off on a live video call: set_mute's video half,
    # so the peer hears of it too (a <mute/> for the video content, once
    # the session exists). On an audio call whose media backend is this
    # process's own (datachannel, webrtc: not the page's or the app's,
    # which renegotiate by themselves) the camera on adds a video content
    # (since 1.2.0): a video track on the live pc and a new offer,
    # which "Renegotiation" below turns into a content-add; <Renegotiated>
    # tells how it ended. Off stays the mute, as Conversations does it, and
    # lets the camera go (holdmute.tcl).
    #
    # -source screen|camera (since 1.2.0, an in-process backend
    # declaring screenCapture): what the camera on sends, the screen the
    # user picks (the desktop portal) or the camera, on the same video
    # content; no -source keeps the one it has. -on 0 ends a share whatever
    # -source says (since 1.5.0; before, only with -source camera): the
    # screen is released (the portal session ends) and the camera left off,
    # and the next on without a -source is the camera. The content's
    # category is set_screen_share's to say, but for a share ended here with
    # no -source camera. A screen that ends by itself (the picker
    # cancelled, the share stopped from the system) mutes our video, says
    # <ScreenShare> for us with -enabled 0 and a <Warning>; the next camera
    # on is the camera. A share given up for a camera that does not open
    # ends the same way (CameraLost).
    method set_video {args} {
        array set opts {-sid "" -on 1 -source "" -parent_window ""}
        array set opts $args
        set sid $opts(-sid)
        set source $opts(-source)
        if {$source ni {"" camera screen}} { error "set_video: -source must be camera or screen" }
        if {$source eq "screen"} {
            if {![$calls can ownsPc]} {
                error "set_video: -source screen is for an in-process media backend; the host shares its own screen"
            }
            if {![$calls can screenCapture]} {
                error "set_video: this media backend captures no screen"
            }
        }
        if {![$record has $sid]} return
        # No media yet: the camera's word is kept for when it comes
        # (AttachVideoSender), as a group call's later leg needs (H2).
        if {[$record get $sid pc] eq -1} {
            $calls SetMuted $sid video [expr {$opts(-on) ? 0 : 1}]
            return
        }
        # The screen has a track of its own here ("Two videos"): the camera
        # is turned alone.
        if {[$record get $sid share] && $source eq "screen"} {
            if {!$opts(-on)} { $calls ScreenStop $sid }
            return
        }
        if {!$opts(-on)} { $record set $sid video_due "" }
        if {$source eq "screen" && $opts(-on)} { $self ScreenParent $sid $opts(-parent_window) }
        if {$opts(-on) && [$self NativeVideoOn $sid $source]} return
        if {!$opts(-on)} {
            # Off first, so the source switched to below starts muted: a
            # screen given up for the camera is released (its stream and
            # portal session closed), not kept muted until the next on.
            $calls SetMuted $sid video 1
            if {![$record has $sid]} return
            if {![$calls can ownsPc]} return
            if {$source ne "camera"} {
                if {[$record get $sid vsource] eq "screen"} { $self EndShare $sid }
                return
            }
            $self SwitchSource $sid camera
            return
        }
        if {[$calls can ownsPc]} {
            # The screen lost: the camera comes back unless the screen is asked for.
            if {$source eq "" && [$record get $sid vsource] eq "lost"} { set source camera }
            if {$source ne ""} { $self SwitchSource $sid $source }
            # A backend that said at once that nothing opened (CameraLost,
            # ScreenLost): the video stays off.
            if {![$record has $sid] || [$record get $sid vsource] eq "lost"} return
        }
        $calls SetMuted $sid video 0
        if {[$record has $sid]} { $self NativeCameraUp $sid }
        return
    }

    # The window the screen picker comes up over: the host's
    # handle for xdg-desktop-portal's ScreenCast.Start (`wayland:<xdg-foreign
    # handle>`, `x11:<XID in hex>`), told to the media backend before the
    # screen is asked for; "" leaves the picker unparented. A backend that
    # has no portal takes nothing.
    method ScreenParent {sid window} {
        if {[catch {$calls media $sid setScreenParent -window $window} err]} {
            jlog debug "the screen picker's parent window not set: $err"
        }
    }

    # The sender's source becomes $source; with no sender yet it is what
    # the one attached later sends (AttachVideoSender).
    method SwitchSource {sid source} {
        if {[$record get $sid vsource] eq $source} return
        $record set $sid vsource $source
        if {![$record get $sid vsend]} return
        $calls media $sid setVideoDevice -id [$self VideoDeviceId $sid]
        # A share given up with our video off: its self-view is over, and no
        # camera's comes in its place.
        if {[$record has $sid] && ![$calls MaySend $sid video]} { $self PreviewEnded $sid }
    }

    # Our self-view is over while the call goes on: the camera let go by a
    # backend of this process (our video off, the call held), or a share
    # ended with our video off. The host is told (<VideoPreviewEnded>, since
    # 1.5.0) and the next picture has a <VideoPreview> of its own. A shared
    # screen's stays: its capture goes on.
    method PreviewEnded {sid} {
        if {[$record get $sid video_preview] eq "" || ![$calls can ownsPc]
                || [$record get $sid vsource] eq "screen"} return
        $record set $sid video_preview ""
        $client emit calls <VideoPreviewEnded> -sid $sid
    }

    # Our share of the screen over, our video off: the sender goes back to
    # the camera, muted, which releases the screen, and a content marked a
    # screen is marked the camera's again.
    method EndShare {sid} {
        $calls SetMuted $sid video 1
        if {![$record has $sid]} return
        $self SwitchSource $sid camera
        if {![$record has $sid] || ![$record get $sid screen]} return
        if {![$record get $sid jingle] || ![llength [$calls ContentsOf $sid video]]} return
        $calls set_screen_share -sid $sid -enabled 0
    }

    # The device the call's sender opens: the screen, or the preferred camera.
    method VideoDeviceId {sid} {
        if {[$record get $sid vsource] eq "screen"} { return screen }
        set camId ""
        catch {set camId [[$client cget -owner] video get_preferred_camera]}
        return $camId
    }

    # Whether the call has a video content our camera may go on: any but one
    # that only brings the peer's picture (renegotiation OnlyBrings).
    method CameraContent {sid} {
        foreach {name -} [$calls ContentsOf $sid video] {
            if {![$record getdef $sid contents $name brings 0]} { return 1 }
        }
        return 0
    }

    # set_video -on 1 on a native backend's call with no video content for our
    # camera: one is added (1), or the call cannot take one and <Renegotiated> says so
    # (1); 0 for a call that has video already, or another backend.
    method NativeVideoOn {sid {source ""}} {
        if {![$calls can ownsPc] || ![$record get $sid jingle]} { return 0 }
        if {[$self CameraContent $sid]} { return 0 }
        # Our offer is on its way already (its localDescription to come): the
        # camera is turned as on a video there is, off since it was asked for.
        if {[$record get $sid vsend]} { return 0 }
        set why [$calls RenegBlocked $sid]
        # The screen's own exchange under way, an ICE restart, or a media path
        # that is broken: the camera right after it (RenegNext).
        if {$why eq "" && [$calls PathDown $sid]
                || $why ne "" && ([$calls TwoVideoPeer $sid] && [$calls RenegBusy $sid]
                || [$record get $sid restarting] && [$calls Established $sid])} {
            $record set $sid video_due [if {$source eq ""} {string cat camera} else {string cat $source}]
            return 1
        }
        if {$why ne ""} {
            jlog inform "call $sid: no video added: $why"
            $calls Renegotiated $sid -rejected 1 -reason $why
            return 1
        }
        set track $::tacky_calls::VIDEO_MID-[incr VideoSeq]
        $record set $sid video_muted 0
        $record set $sid vsource [if {$source eq ""} {string cat camera} else {string cat $source}]
        # Never on the line of the peer's screen, nor on one that only brings
        # its camera; said only for a host of two videos or a call with such a
        # line, any other has libwebrtc's way as before.
        $calls media $sid addTrack $track -kind video -direction sendrecv \
            {*}[if {[$calls can twoVideos] || [llength [$calls ContentsOf $sid video]]} { list -own-line 1 }]
        if {![$record has $sid]} { return 1 }
        $calls AttachVideoSender $sid $track
        if {![$record has $sid]} { return 1 }
        $record set $sid offering [$calls TwoVideoPeer $sid]
        $calls media $sid setLocalDescription -type offer
        return 1
    }

    # The camera of a video content the peer added, answered with it off
    # (PeerRenegotiationAnswer), comes up once we may send on it; that of a
    # call whose caller takes video and sends none, as we answer it.
    method NativeCameraUp {sid} {
        if {![$calls can ownsPc] || ![$calls can renegotiate]} return
        set call [$record get $sid]
        if {[dict get $call pc] eq -1} return
        if {[dict get $call vsend] || ![$self CameraContent $sid]} return
        if {![$calls MaySend $sid video]} return
        set track [dict get $call vtrack]
        if {$track eq -1} { set track $::tacky_calls::VIDEO_MID }
        $calls AttachVideoSender $sid $track
    }

    # Hot-swap mic / speaker for a live call. Empty id = system default.
    # A backend with nothing attached yet ignores it; one that refuses the
    # device answers with an error event, which OnMediaError turns into a
    # <Warning>.
    method set_devices {args} {
        array set opts {-sid "" -input __unset__ -output __unset__}
        array set opts $args
        if {![$record has $opts(-sid)]} return
        set pc [$record get $opts(-sid) pc]
        if {$pc eq -1} return
        if {![$calls can audioDevices]} return
        if {$opts(-input) ne "__unset__"} {
            $calls media $opts(-sid) setAudioDevice -kind capture -id $opts(-input)
        }
        if {$opts(-output) ne "__unset__"} {
            $calls media $opts(-sid) setAudioDevice -kind playback -id $opts(-output)
        }
        return
    }

    # Hook called by the global `video` module after the preferred
    # camera changes - hot-swap the camera on every live video call.
    method apply_preferred_camera {args} {
        array set opts {-id ""}
        array set opts $args
        if {![$calls can videoDevice]} return
        foreach sid [$record sids] {
            if {![$record get $sid vsend]} continue
            # A call sharing its screen keeps it.
            if {[$record get $sid vsource] ne "camera"} continue
            $calls media $sid setVideoDevice -id $opts(-id)
        }
        return
    }

    # Hook called by the global `audio` module after the preferred
    # device changes — hot-swap every live call on this client.
    method apply_preferred_device {args} {
        array set opts {-kind "" -id ""}
        array set opts $args
        set flag [expr {$opts(-kind) eq "capture" ? "-input" : "-output"}]
        foreach sid [$record sids] {
            $self set_devices -sid $sid $flag $opts(-id)
        }
        return
    }

    # Hook called by the global `audio` module after the volume changes —
    # hot-swap every live call on this client. Values in [0.0, 1.0]. A call
    # with no audio attached yet is a no-op in the backend; a value the
    # backend rejects surfaces as <Warning> and the call keeps running.
    method apply_volume {args} {
        array set opts {-kind "" -volume ""}
        array set opts $args
        if {![$calls can audioVolume]} return
        foreach sid [$record sids] {
            set pc [$record get $sid pc]
            if {$pc eq -1} continue
            # A side held or muted stays silent; it gets the new gain when
            # it comes back (ApplyLocalMedia reads the preference then).
            if {$opts(-kind) eq "capture" ? ![$calls MaySend $sid audio] : ![$calls MayHear $sid audio]} continue
            $calls media $sid setAudioVolume \
                -kind $opts(-kind) -volume $opts(-volume)
        }
        return
    }

    # The backend reports the media kind: a real peer's offer carries its
    # own BUNDLE mids, not our "audio"/"video" labels, so the mid is only
    # good for reporting.
    method OnTrack {sid ev} {
        set call [$record get $sid]
        set tr [dict get $ev track]
        if {[dict get $ev kind] eq "video"} {
            # The peer's screen beside its camera.
            if {[dict getdef $call contents [dict getdef $ev mid ""] screen ""] eq "peer"} {
                if {[dict get $call peer_screen_track] ne ""} return
                $record set $sid peer_screen_track $tr
                $calls media $sid attachVideoReceiver $tr
                return
            }
            if {[dict get $call vtrack] ne -1} return
            $calls AttachVideoReceiver $sid $tr
            # A camera muted on a backend that renegotiates waits for the
            # unmute (NativeCameraUp): a content the peer added mid-call is
            # answered with ours off (MuteUnsentVideo), and stays so.
            if {[dict get $call video_local] && !([dict get $call video_muted]
                    && [$calls can ownsPc] && [$calls can renegotiate])} {
                $calls AttachVideoSender $sid $tr
            }
            return
        }
        if {[dict get $call track] ne -1} return
        $calls AttachMedia $sid $tr
    }

    # A frame channel came up: <VideoTrack> for the peer's camera,
    # <VideoPreview> for our own self-view.
    method OnVideoChannel {sid ev} {
        set args [$calls VideoEventArgs [dict get $ev channel]]
        set track [dict getdef $ev track ""]
        if {$track ne "" && [dict get $ev direction] eq "preview"
                && $track eq [$record get $sid share_track]} {
            $record set $sid screen_preview [lindex $args 1]
            $client emit calls <VideoPreview> -sid $sid -direction preview {*}$args -source screen
            return
        }
        if {$track ne "" && [dict get $ev direction] ne "preview"
                && $track eq [$record get $sid peer_screen_track]} {
            $record set $sid peer_screen_view $args
            if {[$record get $sid peer_screen] ne ""} { $calls ShowPeerScreen $sid }
            return
        }
        # A screen of theirs that was over before its stream came: not the camera's.
        if {[dict get $ev direction] ne "preview"
                && [$record getdef $sid contents [dict getdef $ev mid ""] screen ""] eq "peer"} return
        # Said by the backend before our video went off: that stream is gone.
        if {[dict get $ev direction] eq "preview" && [$calls can ownsPc]
                && [$record get $sid vsource] ne "screen" && ![$calls MaySend $sid video]} return
        $record set $sid [expr {[dict get $ev direction] eq "preview" ? "video_preview" : "video_track"}] \
            [lindex $args 1]
        if {[dict get $ev direction] eq "preview"} {
            jlog debug "<VideoPreview> (sid=$sid) $args"
            $client emit calls <VideoPreview> -sid $sid \
                -direction preview {*}$args
            return
        }
        jlog debug "<VideoTrack> (sid=$sid) $args"
        $client emit calls <VideoTrack> -sid $sid -mid [dict get $ev mid] \
            -direction incoming {*}$args
    }

    # The backend could not open the device we asked for and used its
    # default. The call is fine; the user just isn't on the endpoint they
    # picked, so say so.
    method OnDeviceFallback {sid ev} {
        set what [expr {[dict get $ev kind] eq "playback" ? "output" : "input"}]
        if {[dict get $ev kind] eq "camera"} { set what camera }
        $client emit calls <Warning> -sid $sid \
            -reason "$what device unavailable, using default"
    }

    # The device a side had open stopped mid-call (a headset unplugged, a
    # resume from sleep) and a first restart did not bring it back: both
    # backends keep restarting it and say this once; a device picked again
    # (set_devices) moves the side at once. The user is told, as for a side
    # that never opened.
    method OnDeviceLost {sid ev} {
        if {[dict get $ev kind] eq "camera" && [dict get $ev id] eq "screen"} {
            if {[$record get $sid share]} {
                set why [dict get $ev reason]
                jlog inform "call $sid: screen share ended: $why"
                $client emit calls <Warning> -sid $sid -reason "screen sharing ended: $why"
                if {[$record has $sid]} { $calls ScreenStop $sid }
                return
            }
            $self ScreenLost $sid [dict get $ev reason]
            # The sender off the ended screen and the screen let go, as
            # EndShare does: left there, this call kept the next call's
            # capture open, and showed it once its video was unmuted. The
            # camera opens with that unmute, not here. (A screen that never
            # started, OnMediaError's, holds nothing.)
            if {[$record has $sid] && [$record get $sid vsource] eq "lost"} {
                $self SwitchSource $sid camera
            }
            return
        }
        $client emit calls <Warning> -sid $sid \
            -reason "[$calls AudioSide $ev] device lost: [dict get $ev reason]"
    }

    # The shared screen ended by itself (set_video -source screen): the
    # sender sends nothing now, so our video is muted (the peer told), the
    # category goes back to the camera's, and the host hears it as
    # <ScreenShare> for us, -enabled 0. The next camera on opens the camera.
    method ScreenLost {sid reason} {
        if {[$record get $sid vsource] ne "screen"} return
        $record set $sid vsource lost
        jlog inform "call $sid: screen share ended: $reason"
        $client emit calls <Warning> -sid $sid -reason "screen sharing ended: $reason"
        $self VideoLost $sid
        return
    }

    # A native backend switched to the camera (a share given up for it, or
    # the camera asked for again) and none opened: it sends nothing, the
    # screen released, so our video is off and said to be, as when the
    # screen ends by itself; the next camera on tries again. With our video
    # off already nobody asked for the camera: nothing to tell.
    method CameraLost {sid reason} {
        $record set $sid vsource lost
        jlog inform "call $sid: camera not opened, video off: $reason"
        if {[$record get $sid video_muted]} return
        $client emit calls <Warning> -sid $sid -reason $reason
        $self VideoLost $sid
        $calls LegCameraLost $sid
    }

    # Whether the call's sender is attached and not muted.
    method VideoOn {sid} {
        if {![$record has $sid]} { return 0 }
        expr {[$record get $sid vsend] && ![$record get $sid video_muted]}
    }

    # Nothing is sent on our video any more: muted, the peer told, and the
    # host hears that we share nothing.
    method VideoLost {sid} {
        if {[llength [$calls ContentsOf $sid video]] && [$record get $sid jingle]} {
            $calls SetMuted $sid video 1
        } else {
            $record set $sid video_muted 1
        }
        if {![$record has $sid]} return
        $self PreviewEnded $sid
        if {![$record has $sid]} return
        if {[$record get $sid screen]} {
            $calls set_screen_share -sid $sid -enabled 0
        } else {
            $client emit calls <ScreenShare> -sid $sid -jid [jid bare [$client cget -jid]] -enabled 0
        }
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_pictures { namespace path [list ::tacky_calls {*}[namespace path]] }
