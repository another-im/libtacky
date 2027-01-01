if 0 {
    tacky_calls_holdmute - hold and mute (XEP-0167), ours told to the peer and
    the peer's told to the host; and what they, with the contents' directions,
    leave of our sending and hearing (ApplyLocalMedia).

    Hold and mute (XEP-0167 §7, session-info)
    set_hold puts the call on hold: we stop sending and stop listening,
    and the peer is told <hold/> (<unhold/> after). set_mute stops
    sending one medium, or both when -media is left out, and the peer is
    told <mute/> naming the contents of that medium (no name: all of
    them), <unmute/> after. Locally the mic and the speaker go to zero
    gain and the camera is let go, where the backend owns its devices: it
    closes unless another call or a preview holds it, our self-view ends
    (<VideoPreviewEnded>), and it opens again with the picture, a new
    <VideoPreview> with it. The host and remote backends' hosts mute their
    own tracks. The peer's
    own hold and mute arrive as <PeerState> and are in `list`.
    A mute may come before there is a session, while the call is proposed,
    rings or is being answered (since 1.5-rc10): the media starts silent, and
    the peer is told once the call is taken (mute_due, TellDue).
}

tacky::type tacky_calls_holdmute {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    method set_hold {args} {
        array set opts {-sid "" -on 1}
        array set opts $args
        set sid [$self SessionFor set_hold $opts(-sid)]
        set on [expr {$opts(-on) ? 1 : 0}]
        if {[$record get $sid held] == $on} return
        $record set $sid held $on
        $self ApplyLocalMedia $sid
        if {![$record has $sid]} return
        $self SendSessionInfo $sid [list [j [expr {$on ? "hold" : "unhold"}] -ns $::tacky_jingle::NS_RTP_INFO]]
        return
    }

    method set_mute {args} {
        array set opts {-sid "" -on 1 -media ""}
        array set opts $args
        set sid $opts(-sid)
        if {![$record has $sid]} { error "set_mute: no such call $sid" }
        if {$opts(-media) ni {"" audio video}} {
            error "set_mute: -media must be audio or video"
        }
        if {![$record get $sid jingle]} {
            $self MuteEarly $sid $opts(-media) [expr {$opts(-on) ? 1 : 0}]
            return
        }
        if {$opts(-media) ne "" && [llength [$self ContentsOf $sid $opts(-media)]] == 0} {
            error "set_mute: call $sid has no $opts(-media)"
        }
        set medias [expr {$opts(-media) eq "" ? {audio video} : [list $opts(-media)]}]
        # An unnamed mute would say the screen beside them is muted too.
        set named [expr {$opts(-media) ne "" || [$record get $sid share]}]
        foreach media $medias {
            $self SetMuted $sid $media [expr {$opts(-on) ? 1 : 0}] [expr {!$named}]
            if {![$record has $sid]} return
        }
        if {!$named} {
            # One unnamed <mute/> covers every content (XEP-0167 §7).
            $self SendSessionInfo $sid [list [j [expr {$opts(-on) ? "mute" : "unmute"}] \
                -ns $::tacky_jingle::NS_RTP_INFO -creator initiator]]
        }
        return
    }

    # A mute with no session yet: kept, and due to be told. No content says
    # yet what the call will carry.
    method MuteEarly {sid media on} {
        if {$media eq "video" && ![$record get $sid video_local] && ![$record get $sid video_remote]} {
            error "set_mute: call $sid has no video"
        }
        foreach m [if {$media eq ""} {list audio video} else {list $media}] {
            $self SetMuted $sid $m $on 1
            if {![$record has $sid]} return
            $record set $sid mute_due [lsort -unique [list {*}[$record get $sid mute_due] $m]]
        }
    }

    # The call is taken: the peer hears of the mutes set before there was a
    # session, those that still stand; $told 1 when it did already.
    method TellDue {sid {told 0}} {
        if {![$record has $sid]} return
        set due [$record get $sid mute_due]
        if {![llength $due]} return
        $record set $sid mute_due {}
        if {$told} return
        foreach media $due {
            if {[$record has $sid] && [$record get $sid ${media}_muted]} { $self TellMute $sid $media }
        }
    }

    # The call a hold is for: it must exist and have a session on
    # the wire to send session-info in.
    method SessionFor {verb sid} {
        if {![$record has $sid]} { error "$verb: no such call $sid" }
        if {![$record get $sid jingle]} { error "$verb: call $sid has no session yet" }
        return $sid
    }

    # Mute or unmute one medium: the flag, the backend, and -- unless the
    # caller sends one unnamed element for both -- a <mute/> or <unmute/>
    # per content of that medium.
    method SetMuted {sid media on {quiet 0}} {
        set key ${media}_muted
        if {[$record get $sid $key] == $on} return
        $record set $sid $key $on
        $self ApplyLocalMedia $sid
        if {![$record has $sid]} return
        if {$media eq "video" && !$on} { $calls NativeCameraUp $sid }
        if {$quiet} return
        $self TellMute $sid $media
    }

    # The peer told a medium's mute as it stands, a <mute/> or <unmute/>
    # per content of it; nothing while the session is not on the wire.
    method TellMute {sid media} {
        if {![$record has $sid] || ![$record get $sid jingle]} return
        set tag [expr {[$record get $sid ${media}_muted] ? "mute" : "unmute"}]
        set payload {}
        foreach {name creator} [$self ContentsOf $sid $media] {
            lappend payload [j $tag -ns $::tacky_jingle::NS_RTP_INFO -creator $creator -name $name]
        }
        if {[llength $payload]} { $self SendSessionInfo $sid $payload }
    }

    # A group-call leg's mute (groupcall set_mute): set_mute
    # of one medium, but also on a leg whose session is not on the wire
    # yet, whose media then starts silent (AttachMedia). 1 when the peer
    # could be told, 0 when the caller is to TellMute once it can.
    method MuteLeg {sid media on} {
        if {![$record has $sid]} { return 1 }
        $self SetMuted $sid $media [expr {$on ? 1 : 0}]
        if {![$record has $sid]} { return 1 }
        return [$record get $sid jingle]
    }

    # name creator ... of the session's contents of $media, not removed; a
    # screen beside the camera ("Two videos") is no such content.
    method ContentsOf {sid media} {
        set out {}
        dict for {name content} [$record get $sid contents] {
            if {[dict get $content media] ne $media || [dict get $content removed]
                    || [dict getdef $content screen ""] ne ""} continue
            lappend out $name [dict get $content creator]
        }
        return $out
    }

    method SendSessionInfo {sid payload {cb ""}} {
        set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
            foreach p $payload { j #as-is $p }
        }]
        set jingle [jingle_action $jingle session-info $sid]
        $calls SendJingle $sid $jingle $cb
    }

    # An empty session-info is a ping (XEP-0166 §7.2.9) and is answered.
    # XEP-0167's informational payloads (§7) are applied and answered: the
    # peer's hold and mute land on the call and go out as <PeerState>,
    # <active/> clears both, and <ringing/> is the peer's device alerting,
    # as XEP-0353's <ringing/> is. A mute naming a content the session
    # lacks is bad-request; any other payload is unsupported-info, and
    # nothing of a stanza carrying one is applied.
    method HandleSessionInfo {stanza jingle sid} {
        set kids [dict get $jingle children]
        if {[llength $kids] == 1 && [dict get [lindex $kids 0] ns] eq $::tacky_jingle::NS_GW_SAS
                && [dict get [lindex $kids 0] tag] eq "sas"} {
            $calls HandleGatewaySas $stanza [lindex $kids 0] $sid
            return
        }
        set changes {}
        foreach p [dict get $jingle children] {
            set tag [dict get $p tag]
            if {[dict get $p ns] ne $::tacky_jingle::NS_RTP_INFO
                    || $tag ni {active hold unhold mute unmute ringing}} {
                $calls IqError $stanza unsupported-info
                return
            }
            switch -- $tag {
                active  { lappend changes peer_held 0 peer_audio_muted 0 peer_video_muted 0 }
                hold    { lappend changes peer_held 1 }
                unhold  { lappend changes peer_held 0 }
                ringing { lappend changes ringing 1 }
                mute - unmute {
                    set on [expr {$tag eq "mute"}]
                    if {[xsearch $p -get @name] eq ""} {
                        lappend changes peer_audio_muted $on peer_video_muted $on
                        continue
                    }
                    set name [$calls KnownContent $sid $p]
                    if {$name eq ""} {
                        $calls IqError $stanza bad-request
                        return
                    }
                    # A screen beside the camera is not the camera.
                    if {[$record getdef $sid contents $name screen ""] ne ""} continue
                    set media [$record get $sid contents $name media]
                    if {$media in {audio video}} {
                        lappend changes peer_${media}_muted $on
                    }
                }
            }
        }
        $calls AckIq $stanza
        set before [$self PeerStateOf $sid]
        foreach {key value} $changes {
            if {$key eq "ringing"} {
                if {[$record get $sid initiator] && ![$record get $sid peer_ringing]} {
                    $record set $sid peer_ringing 1
                    $client emit calls <Ringing> -sid $sid
                }
                continue
            }
            $record set $sid $key $value
        }
        set after [$self PeerStateOf $sid]
        if {$after ne $before} {
            $client emit calls <PeerState> -sid $sid {*}$after
        }
    }

    method PeerStateOf {sid} {
        set call [$record get $sid]
        return [list -held [dict get $call peer_held] \
            -audio_muted [dict get $call peer_audio_muted] \
            -video_muted [dict get $call peer_video_muted]]
    }

    # Whether we (send) or the peer (recv) may send $media on this call
    # by its contents' senders: some content of that media names that
    # party and was not removed. A call with no content of the media yet
    # (before the descriptions) is not held back by this.
    method ContentAllows {sid media direction} {
        set contents [$record get $sid contents]
        set mine [expr {[$record get $sid initiator] ? "initiator" : "responder"}]
        set theirs [expr {$mine eq "initiator" ? "responder" : "initiator"}]
        set party [expr {$direction eq "send" ? $mine : $theirs}]
        set seen 0
        dict for {name content} $contents {
            if {[dict get $content media] ne $media || [dict getdef $content screen ""] ne ""} continue
            set seen 1
            if {[dict get $content removed]} continue
            if {[dict get $content senders] in [list both $party]} { return 1 }
        }
        return [expr {!$seen}]
    }

    # Bring the backend in line with what this call may send and hear
    # now: hold, mute and the contents' directions (content-modify,
    # content-remove). The
    # mic and the speaker go through their gain, since a pc cannot drop a
    # direction without renegotiating, and the camera through
    # setVideoEnabled, which lets it go while off; a backend whose host owns
    # its devices (no audioVolume) is left to the host.
    method ApplyLocalMedia {sid} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        set pc [dict get $call pc]
        if {$pc eq -1} return
        set audioSend [$self MaySend $sid audio]
        set audioHear [$self MayHear $sid audio]
        if {[dict get $call track] ne -1 && [$calls can audioVolume]} {
            set backend [$client cget -owner]
            $calls media $sid setAudioVolume -kind capture \
                -volume [expr {$audioSend ? [$backend audio get_volume -kind capture] : 0.0}]
            if {![$record has $sid]} return
            $calls media $sid setAudioVolume -kind playback \
                -volume [expr {$audioHear ? [$backend audio get_volume -kind playback] : 0.0}]
            if {![$record has $sid]} return
        }
        if {[dict get $call vsend]} {
            set on [$self MaySend $sid video]
            $calls media $sid setVideoEnabled -on $on
            if {![$record has $sid]} return
            if {!$on} { $calls PreviewEnded $sid }
            if {![$record has $sid]} return
        }
        $calls ApplyScreen $sid
    }

    # And our own hold and mute (set_hold, set_mute): held, we neither
    # send nor listen; muted, that medium is not sent.
    method MaySend {sid media} {
        set call [$record get $sid]
        if {[dict get $call held] || [dict get $call ${media}_muted]} { return 0 }
        return [$self ContentAllows $sid $media send]
    }

    method MayHear {sid media} {
        if {[$record get $sid held]} { return 0 }
        return [$self ContentAllows $sid $media recv]
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_holdmute { namespace path [list ::tacky_calls {*}[namespace path]] }
