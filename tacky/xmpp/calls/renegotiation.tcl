if 0 {
    tacky_calls_renegotiation - a call that runs gains or loses a video: whose
    change is under way, what became of it, and what waited for it.

    content-add, content-accept, content-reject and
    content-remove (XEP-0166 7.2.1-7.2.6; since 1.2.0).

    A running call (one-to-one, or a group call's leg) gains or loses a
    video content (a camera, or a shared screen) the way a browser's
    peer connection does it: the host renegotiates. Its new local offer,
    reported as the first one was (local_description -type offer), is
    compared with the session: an
    m-section whose name the session lacks goes out in a content-add,
    one it had that the offer rejects (port zero) or leaves out in a
    content-remove. The peer's content-accept becomes the answer the host
    applies (<MediaRemote> -type answer: the peer's description with the
    accepted contents, in the offer's order); a content-reject, an error
    reply or RENEG_TIMEOUT_MS of silence an answer with those m-sections
    rejected, so the pc is stable again and the audio goes on. The peer's
    content-add is the mirror: an offer for the host (<MediaRemote> -type
    offer, the peer's description with the new contents after the ones
    it has), whose answer is a content-accept for each new m-section it
    kept and a content-reject for each it rejected. The peer's
    content-remove is an offer with that m-section rejected, whose answer
    says nothing to the peer. Each ends in <Renegotiated> -video_local
    -video_remote, with -rejected 1 -reason when our own offer was not
    taken.

    One renegotiation at a time (`reneg`: by us|peer, the names, and for
    ours the offer and its timer, for the peer's the description with the
    new contents). Of two content-adds that cross, each side rejects the
    other's; with a peer that takes two videos (since 1.5.0, "Two videos")
    the initiator's wins (XEP-0166 7.2.16): the
    initiator answers the other's with <tie-break/>, and the responder
    drops its own and takes the initiator's (YieldOwnAdd); a native
    backend's is offered again afterwards, the page and the app offer
    theirs again once their pc rolled it back. Our offer crossing the
    peer's is left unanswered for the same rollback. Only a call on a
    backend that renegotiates (`renegotiate`) does any of this, once its
    session stands (the accept sent or taken); a Matrix call or a session not
    yet accepted rejects a content-add. Since 1.3.0-rc9 a group call's
    leg renegotiates as a 1:1 call does: a participant turning their
    camera on in an audio Muji call (Dino's way, a content-add on each
    leg, as Conversations does in a one-to-one call) is seen, and
    groupcall set_video adds ours to every leg. The new contents ride
    the session's DTLS association (BUNDLE, and one certificate per pc): their fingerprint is the session's, verified --
    and OMEMO-opened where it came sealed -- when the session was set up,
    whatever the stanza carried; ours are sealed as the descriptions were
    (ShipDescription). Camera off is no renegotiation: set_mute -media
    video keeps the content (XEP-0167 7's mute), as Conversations does.
}

tacky::type tacky_calls_renegotiation {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    variable RenegSeq 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # content-remove (§7.2.6): the content's media stops both ways. A
    # session left with no content is void and is terminated.
    method HandleContentRemove {stanza jingle sid} {
        if {[$self DropHeldAdd $sid $stanza $jingle]} return
        set names {}
        foreach {- c} [jingle_contents $jingle] {
            set name [$calls KnownContent $sid $c]
            if {$name eq ""} {
                $calls IqError $stanza bad-request
                return
            }
            lappend names $name
        }
        $calls AckIq $stanza
        # Our own content-add the peer takes back before answering it.
        set reneg [$record get $sid reneg]
        if {$reneg ne "" && [dict get $reneg by] eq "us"
                && [llength [calls_lsubtract $names [dict get $reneg names]]] == 0} {
            $self RefuseOwnAdd $sid "the peer removed the content"
            return
        }
        foreach name $names {
            $record set $sid contents $name removed 1
        }
        if {[$calls TwoVideoPeer $sid]} {
            $record set $sid remote_jingle \
                [calls_jingle_without [$record get $sid remote_jingle] $names]
        }
        # A screen beside the camera: ours is let go now (the pc hears of it
        # in our own next offer), theirs is over.
        if {[$record get $sid share_name] in $names} {
            set names [calls_lsubtract $names [list [$record get $sid share_name]]]
            $calls ScreenStop $sid
            if {![$record has $sid]} return
        }
        if {[$record get $sid peer_screen] in $names} { $calls PeerScreenOver $sid }
        if {![$record has $sid]} return
        set left 0
        dict for {name content} [$record get $sid contents] {
            if {![dict get $content removed]} { incr left }
        }
        if {$left == 0} {
            $calls EndSession $sid success
            return
        }
        if {[llength $names]} { $self OfferRemoval $sid $names }
        $calls ApplyLocalMedia $sid
    }

    # The peer takes back contents of an add of its that is held here
    # (held_add): 1, and only what is left of the add is still to be answered.
    method DropHeldAdd {sid stanza jingle} {
        set held [$record get $sid held_add]
        if {$held eq ""} { return 0 }
        lassign $held add added
        set refs [$calls ContentRefs $jingle]
        set left [$calls ContentRefs $added]
        if {![llength $refs] || [llength [calls_lsubtract $refs $left]]} { return 0 }
        $calls AckIq $stanza
        set left [lmap ref [calls_lsubtract $left $refs] {lindex $ref 1}]
        if {[llength $left]} {
            $record set $sid held_add [lreplace $held 1 1 [calls_jingle_only $added $left]]
        } else {
            $record set $sid held_add ""
            $record untimer $sid held
            $calls AckIq $add
        }
        return 1
    }

    # The session stands: its pc is up with both descriptions on it.
    method Established {sid} {
        set call [$record get $sid]
        if {![dict get $call jingle] || [dict get $call pc] eq -1
                || [dict get $call remote_jingle] eq ""} { return 0 }
        if {[dict get $call initiator]} { return [dict get $call accepted] }
        return [dict get $call answered]
    }

    # Why the call cannot renegotiate now, "" when it can.
    method RenegBlocked {sid} {
        set call [$record get $sid]
        if {[dict get $call driver] ne ""} {
            return "a [$calls DriverLabel [dict get $call driver]] call does not renegotiate"
        }
        if {![$calls peerconnection can renegotiate]} { return "the media backend does not renegotiate" }
        if {![$self Established $sid]} { return "the session is not established" }
        if {[dict get $call restarting]} { return "an ICE restart is under way" }
        if {[$self RenegBusy $sid]} { return "a renegotiation is under way" }
        return ""
    }

    # An exchange not over: one on the wire, or an offer of ours its native
    # backend is still making.
    method RenegBusy {sid} {
        expr {[$record get $sid reneg] ne "" || [$record get $sid offering]}
    }

    # The media path that ran is broken (the pc is not `connected`). A line
    # the pc takes now never sends: libwebrtc (M154) asks whether its transport
    # may write only as it makes the line's channel, and does not tell it when
    # an established transport may again (DtlsSrtpTransport::OnWritableState).
    # So no content is added until the path is back (OnPcState), and a call
    # whose path stays away ends with what waits (RestartTimedOut, MediaDead).
    method PathDown {sid} {
        expr {[$record get $sid answered_ts] ne "" && ![$record get $sid media_up]}
    }

    method OurCreator {sid} {
        expr {[$record get $sid initiator] ? "initiator" : "responder"}
    }

    method TheirCreator {sid} {
        expr {[$record get $sid initiator] ? "responder" : "initiator"}
    }

    # The peer's description as an SDP the host can take, and the DTLS role
    # an answer of the peer's states (an offer's actpass is not one): the
    # caller has the peer's own, the callee the other side of its accept.
    method RemoteSdp {sid jingle answer} {
        set call [$record get $sid]
        set author [expr {[dict get $call initiator] ? 0 : 1}]
        set sdp [::jinglesdp::to_sdp $jingle -initiator $author]
        if {$answer} {
            set role [expr {[dict get $call our_setup] eq "passive" ? "active" : "passive"}]
            if {[dict get $call initiator]} {
                set t [calls_session_transport [dict get $call remote_jingle]]
                set role [xsearch $t fingerprint -get @setup]
                if {$role ni {active passive}} { set role active }
            }
            regsub -all -line {^a=setup:actpass} $sdp "a=setup:$role" sdp
        }
        return $sdp
    }

    method NextSdpVersion {sid} {
        set v [expr {[$record get $sid sdp_version] + 1}]
        $record set $sid sdp_version $v
        return $v
    }

    # {local remote}: whether the call has a video content we send on, and
    # one the peer does, by its contents' senders.
    method VideoSenders {sid} {
        set mine [$self OurCreator $sid]
        set theirs [$self TheirCreator $sid]
        set local 0
        set remote 0
        # A content still waiting for its answer does not count yet.
        set pending {}
        set reneg [$record get $sid reneg]
        if {$reneg ne ""} { set pending [dict get $reneg names] }
        dict for {name c} [$record get $sid contents] {
            if {[dict get $c media] ne "video" || [dict get $c removed]
                    || [dict getdef $c screen ""] ne ""} continue
            if {$name in $pending} continue
            if {[dict get $c senders] in [list both $mine]} { set local 1 }
            if {[dict get $c senders] in [list both $theirs]} { set remote 1 }
        }
        list $local $remote
    }

    # Where the call stands on video, once a renegotiation is over, or once
    # its session-accept left our video out (VideoLeftOut).
    method Renegotiated {sid args} {
        if {![$record has $sid]} return
        lassign [$self VideoSenders $sid] local remote
        set reneg [$record get $sid reneg]
        $record set $sid video_local $local
        $record set $sid video_remote $remote
        if {$local || $remote} { $record set $sid had_video 1 }
        if {$reneg eq ""} { $self SyncNativeVideo $sid $local $remote }
        $client emit calls <Renegotiated> -sid $sid -video_local $local \
            -video_remote $remote {*}$args
        $self RenegSettled $sid
    }

    # A native backend let go of what a renegotiation rejected or removed
    # (the camera of a sender, the stream of a receiver: the header's
    # renegotiate): the call's flags follow, so a later content attaches
    # afresh, and a call left with no video at all says <VideoEnded> as a
    # call's teardown does.
    method SyncNativeVideo {sid local remote} {
        if {![$calls peerconnection can ownsPc]} return
        set call [$record get $sid]
        set had [expr {[dict get $call vsend] || [dict get $call vrecv]}]
        if {!$local} { $record set $sid vsend 0 }
        if {!$remote} {
            $record set $sid vrecv 0
            $record set $sid vtrack -1
        }
        if {$had && !$local && !$remote} {
            $client emit calls <VideoEnded> -sid $sid -mid $::tacky_calls::VIDEO_MID
        }
    }

    # The host's new offer, the session standing. $prevSdp is the local
    # description it replaces.
    method LocalRenegotiation {sid sdp prevSdp} {
        set call [$record get $sid]
        lassign [calls_offer_changes [dict get $call contents] $sdp] added removed
        lassign [$calls ScreenInOffer $sid $sdp $added] sdp added dead
        # What the peer took off while this offer was made (removals) still has
        # a live line in it: nothing of ours to add.
        foreach name [dict get $call removals] {
            if {$name in $added} { lappend dead $name }
        }
        set added [calls_lsubtract $added $dead]
        # A share the page stopped and started again before its first offer was
        # here: the new line takes the place of the one before, which ScreenStop
        # knew no name for.
        if {[$record get $sid share_name] in $added} {
            dict for {name c} [dict get $call contents] {
                if {[dict getdef $c screen ""] eq "us" && ![dict get $c removed]
                        && $name ni [concat $added $removed]} { lappend removed $name }
            }
        }
        set reneg [dict get $call reneg]
        set theirs [expr {$reneg ne "" && [dict get $reneg by] eq "peer"}]
        if {![$calls peerconnection can ownsPc]
                && ($theirs || [dict get $call restarting])} {
            # The page or the app ends this offer as it is given the peer's, or
            # makes its own for the restart: an answer would find none of its to
            # answer. It offers again after the exchange, and an add held here is
            # taken then. One made after the restart's is what the pc has.
            if {[dict get $call restarting] != 3} { $record set $sid local_sdp $prevSdp }
            $record set $sid share_name ""
            $self Renegotiated $sid -rejected 1 -reason [$self RenegBlocked $sid]
            return
        }
        set refused {}
        set held [dict get $call held_add]
        if {$held ne "" && ![$calls peerconnection can ownsPc]} {
            # Theirs waits for the path (HoldForPath): ours after it.
            if {[llength $added]} {
                $record set $sid share_name ""
                lappend dead {*}$added
                set added {}
                set refused [list -rejected 1 -reason "the peer's own change came first"]
            }
        } elseif {$held ne ""} {
            # The initiator's content-add came while this offer was made.
            $record set $sid held_add ""
            $self YieldNative $sid $sdp [concat $added $dead]
            if {[$record has $sid]} { $self HandlePeerContentAdd {*}$held }
            return
        }
        set why [$self RenegBlocked $sid]
        if {$why ne ""} {
            if {$theirs} {
                # The backend applying the peer's offer rolls this one back,
                # and an answer would find no offer of its to answer.
                $record set $sid local_sdp $prevSdp
                $self Renegotiated $sid -rejected 1 -reason $why
                return
            }
            $self AnswerOwnOffer $sid $sdp $added -rejected 1 -reason $why
            return
        }
        if {[llength $removed]} {
            set refs {}
            foreach name $removed {
                $record set $sid contents $name removed 1
                lappend refs [list [$record get $sid contents $name creator] $name ""]
            }
            $record set $sid remote_jingle \
                [calls_jingle_without [$record get $sid remote_jingle] $removed]
            $calls SendContentAction $sid content-remove $refs
        }
        if {![llength $added]} {
            # Nothing for the peer to accept: a removal, or an offer that
            # changes nothing a content says.
            $self AnswerOwnOffer $sid $sdp $dead {*}$refused
            return
        }
        set jingle [::jinglesdp::from_sdp $sdp -creator [$self OurCreator $sid] \
            -initiator [dict get $call initiator]]
        set jingle [calls_jingle_only $jingle $added]
        # A name the session had and removed is a new content now.
        foreach name $added { $record unset $sid contents $name }
        $calls NoteContents $sid $jingle
        set share [$record get $sid share_name]
        if {$share in $added} { $record set $sid contents $share screen us }
        set jingle [jingle_action $jingle content-add $sid]
        set id [incr RenegSeq]
        $record set $sid reneg [dict create by us id $id names $added offer $sdp \
            prev $prevSdp lost 0 dropped {}]
        $record timer $sid reneg $::tacky_calls::RENEG_TIMEOUT_MS [mymethod OnRenegTimeout $sid]
        $calls ShipDescription $sid $jingle content $::tacky_calls::KEY_WAIT_STEPS \
            [mymethod OnContentAddAck $sid $id]
    }

    # The answer to the host's offer that the peer's description makes,
    # each m-section named in $reject (and any the description lacks)
    # rejected; then <Renegotiated> with $args.
    method AnswerOwnOffer {sid offer reject args} {
        set call [$record get $sid]
        set pc [dict get $call pc]
        if {$pc ne -1 && [dict get $call remote_jingle] ne ""} {
            if {[catch {$self RemoteSdp $sid [dict get $call remote_jingle] 1} base]} {
                jlog warn "call $sid: no answer for the host's offer: $base"
            } else {
                set answer [calls_sdp_answer $base $offer $reject [$self NextSdpVersion $sid]]
                if {[$calls peerconnection remote $sid answer $answer] eq "gone"} return
            }
        }
        $self Renegotiated $sid {*}$args
    }

    method OnContentAddAck {sid id stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        if {![$record has $sid]} return
        set reneg [$record get $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us" || [dict get $reneg id] ne $id} return
        if {[xsearch $stanza error tie-break -ns $::tacky_jingle::NS_JINGLE_ERRORS] ne ""
                && [$calls TwoVideoPeer $sid] && [$self AwaitTheirs $sid]} return
        set cond [lindex [xsearch $stanza error * -gather tag] 0]
        $self RefuseOwnAdd $sid "the peer refused the content-add ($cond)"
    }

    method OnRenegTimeout {sid} {
        if {![$record has $sid]} return
        set reneg [$record get $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} return
        $self RefuseOwnAdd $sid "no answer to the content-add" 1
    }

    # Our content-add was not taken: its contents go, the host gets an
    # answer with their m-sections rejected, and with $withdraw the peer a
    # content-remove for them (it never answered, so may yet hold them).
    method RefuseOwnAdd {sid reason {withdraw 0}} {
        set reneg [$record get $sid reneg]
        $record untimer $sid reneg
        $record set $sid reneg ""
        set names [dict get $reneg names]
        set share [$record get $sid share_name]
        # <Renegotiated> -rejected is the camera's; a share says its own end.
        set cams {}
        foreach name $names {
            if {[$record getdef $sid contents $name screen ""] eq ""} { lappend cams $name }
        }
        if {$withdraw} {
            set refs [lmap name $names {list [$self OurCreator $sid] $name ""}]
            $calls SendContentAction $sid content-remove $refs
        }
        foreach name $names { $record unset $sid contents $name }
        jlog inform "call $sid: video not added: $reason"
        if {$share ne "" && $share in $names} {
            # The capture goes before the pc is told.
            $calls ScreenRefused $sid $reason
            if {![$record has $sid]} return
        }
        # The offer answered here had all there was to offer.
        $record set $sid offer_due 0
        $self AnswerOwnOffer $sid [dict get $reneg offer] $names \
            {*}[expr {[llength $cams] ? [list -rejected 1 -reason $reason] : {}}]
        if {[$record has $sid] && $share ne "" && $share in $names} { $calls LegTold $sid 1 }
    }

    # The peer's content-accept of our content-add: the contents it names
    # (all or some of ours) join the session, and the host gets the answer.
    method HandleContentAccept {stanza jingle sid from} {
        set reneg [$record get $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} {
            $calls IqError $stanza out-of-order
            return
        }
        set contents {}
        set names {}
        set seen {}
        foreach {name c} [jingle_contents $jingle] {
            if {$name ni [dict get $reneg names] || $name in $seen} {
                $calls IqError $stanza bad-request
                return
            }
            lappend seen $name
            # Taken back since (ScreenStop), the content-remove on its way.
            if {$name in [dict get $reneg dropped]} continue
            lappend names $name
            lappend contents $c
        }
        if {![llength $seen]} {
            $calls IqError $stanza bad-request
            return
        }
        set call [$record get $sid]
        set contents [calls_on_session_transport $contents \
            [calls_session_transport [dict get $call remote_jingle]]]
        set merged [calls_jingle_with [dict get $call remote_jingle] $contents]
        if {[catch {$self RemoteSdp $sid $merged 1} base]} {
            jlog warn "content-accept from $from (sid=$sid) is malformed: $base"
            $calls IqError $stanza bad-request
            $self RefuseOwnAdd $sid "malformed content-accept" 1
            return
        }
        $calls AckIq $stanza
        $record untimer $sid reneg
        $record set $sid reneg ""
        set rejected [calls_lsubtract [dict get $reneg names] $names]
        foreach name $rejected { $record unset $sid contents $name }
        $record set $sid remote_jingle $merged
        set accepted [calls_jingle_only $merged $names]
        $calls NoteContents $sid $accepted
        set answer [calls_sdp_answer $base [dict get $reneg offer] $rejected \
            [$self NextSdpVersion $sid]]
        if {[$calls peerconnection remote $sid answer $answer] eq "gone"} return
        $calls NotePeerCategory $sid $accepted $from
        $record set $sid share_tries 0
        set share [$record get $sid share_name]
        set refused 0
        if {$share ne "" && $share in [dict get $reneg names]} {
            if {$share in $names && [$calls ScreenMay $sid]} {
                $record set $sid had_video 1
                $calls ApplyScreen $sid
            } else {
                set refused 1
                $calls ScreenRefused $sid "the peer took no second video"
            }
        }
        if {![$record has $sid]} return
        # Our camera turned off before the peer had its content to mute.
        if {[$calls peerconnection can ownsPc] && [$record get $sid video_muted]
                && [llength [calls_lsubtract $names [list $share]]]} {
            $calls TellMute $sid video
        }
        $self Renegotiated $sid
        if {$refused && [$record has $sid]} { $calls LegTold $sid 1 }
    }

    # The peer's content-reject: of our content-add, or out of order.
    method HandleContentReject {stanza jingle sid} {
        set reneg [$record get $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} {
            $calls IqError $stanza out-of-order
            return
        }
        $calls AckIq $stanza
        set why [lindex [xsearch $jingle reason * -gather tag] 0]
        if {$why eq ""} { set why "no reason" }
        $self RefuseOwnAdd $sid "the peer rejected the content ($why)"
    }

    # The peer's content-add: an offer for the host, or rejected outright.
    # $late: it waited for the path as long as it may (HoldForPath).
    method HandlePeerContentAdd {stanza jingle sid from {late 0}} {
        set contents {}
        set names {}
        foreach {name c} [jingle_contents $jingle] {
            if {$name eq "" || $name in $names} {
                $calls IqError $stanza bad-request
                return
            }
            # The party that adds a content creates it (XEP-0166 7.2.1).
            if {[xsearch $c -get @creator] eq ""} {
                dict set c attrs creator [$self TheirCreator $sid]
            }
            lappend names $name
            lappend contents $c
        }
        if {![llength $contents]} {
            $calls IqError $stanza bad-request
            return
        }
        set refs [$calls ContentRefs $jingle]
        # Crossing an action of ours (XEP-0166 7.2.16): the initiator's wins.
        # A peer that has not said it takes two videos gets what it always
        # got: a content-reject, either way round.
        set reneg [$record get $sid reneg]
        if {![$calls TwoVideoPeer $sid]} {
        } elseif {[$record get $sid offering] || ($reneg ne "" && [dict get $reneg by] eq "us")} {
            if {[$record get $sid initiator]} {
                $calls IqError $stanza tie-break
                return
            }
            if {[$record get $sid offering]} {
                # Our offer is being made: taken once it is there to drop.
                if {[$record get $sid held_add] ne ""} {
                    $calls IqError $stanza tie-break
                    return
                }
                $record set $sid held_add [list $stanza $jingle $sid $from]
                return
            }
            $self YieldOwnAdd $sid
            if {![$record has $sid]} return
        } elseif {[$record get $sid restarting] && [$self Established $sid]
                && ([$record get $sid initiator] || [$record get $sid held_add] ne "")} {
            # An ICE restart has the pc: to be tried again.
            $calls IqError $stanza tie-break
            return
        } elseif {$reneg ne "" || ([$record get $sid restarting] && [$self Established $sid])} {
            # Our pc is still on the peer's last change (a share stopped and
            # started again), or on the initiator's ICE restart, and an
            # initiator turned away does not try again: after it (RenegNext).
            if {[$record get $sid held_add] ne ""} {
                $calls IqError $stanza tie-break
                return
            }
            $record set $sid held_add [list $stanza $jingle $sid $from]
            return
        }
        set why [$self RenegBlocked $sid]
        if {$why eq "" && [$record get $sid held_add] ne ""} {
            # One at a time: its add before this one still waits here.
            if {[$calls TwoVideoPeer $sid]} {
                $calls IqError $stanza tie-break
                return
            }
            set why "another content-add of the peer's waits for the media path"
        } elseif {$why eq "" && !$late && [$self PathDown $sid]} {
            $record set $sid held_add [list $stanza $jingle $sid $from]
            $self HoldForPath $sid
            return
        }
        # A content of a name the session has, or one that is no audio or
        # video RTP description, is nothing a call takes.
        if {$why eq ""} {
            foreach c $contents name $names {
                set media [xsearch $c description -ns $::tacky_jingle::NS_RTP -get @media]
                if {$media ni {audio video}} {
                    set why "a content that is no audio or video"
                } elseif {[$record has $sid contents $name]
                        && ![$record get $sid contents $name removed]} {
                    set why "a content name the session has"
                } elseif {[$calls IsScreenContent $sid $c]
                        && ([$record get $sid peer_screen] ne "" || [incr screens] > 1)} {
                    set why "a second shared screen"
                }
            }
        }
        if {$why ne ""} {
            jlog inform "call $sid: the peer's content-add rejected: $why"
            $calls AckIq $stanza
            $calls SendContentAction $sid content-reject $refs failed-application
            return
        }
        # Taken with the path still down, a native pc's line would never send
        # (PathDown): it only brings the peer's picture, and our camera gets a
        # line of its own once the path is back (NativeVideoOn).
        set brings {}
        if {[$calls peerconnection can ownsPc] && [$self PathDown $sid]} {
            lassign [$self OnlyBrings $sid $contents] contents brings
        }
        set call [$record get $sid]
        set contents [calls_on_session_transport $contents \
            [calls_session_transport [dict get $call remote_jingle]]]
        set merged [calls_jingle_with [dict get $call remote_jingle] $contents]
        if {[catch {$self RemoteSdp $sid $merged 0} base]} {
            jlog warn "content-add from $from (sid=$sid) is malformed: $base"
            $calls IqError $stanza bad-request
            return
        }
        $calls AckIq $stanza
        set offer [calls_sdp_align $base [dict get $call local_sdp] {} [$self NextSdpVersion $sid]]
        set added [calls_jingle_only $merged $names]
        foreach name $names { $record unset $sid contents $name }
        $calls NoteContents $sid $added
        foreach name $brings { $record set $sid contents $name brings 1 }
        foreach c $contents {
            if {[$calls IsScreenContent $sid $c]} {
                $record set $sid contents [xsearch $c -get @name] screen peer
                $record set $sid peer_screen_track ""
                $record set $sid peer_screen_view {}
            }
        }
        $record set $sid reneg [dict create by peer kind add names $names \
            merged $merged added $added from $from]
        $self OfferToHost $sid $offer
    }

    # {CONTENTS NAMES}: the video the peer sends in a content-add, but for its
    # screen, with the peer its only sender, and which those are.
    method OnlyBrings {sid contents} {
        set theirs [$self TheirCreator $sid]
        set names {}
        set out [lmap c $contents {
            if {[xsearch $c description -ns $::tacky_jingle::NS_RTP -get @media] eq "video"
                    && ![$calls IsScreenContent $sid $c]
                    && [xsearch $c -get @senders] in [list "" both $theirs]} {
                dict set c attrs senders $theirs
                lappend names [xsearch $c -get @name]
            }
            set c
        }]
        list $out $names
    }

    # The peer's content-remove, applied: an offer for the host with those
    # m-sections rejected, when the call renegotiates at all.
    method OfferRemoval {sid names} {
        set call [$record get $sid]
        if {[$self RenegBlocked $sid] ne ""} {
            # Another exchange has the pc: after it (RenegNext).
            if {[$calls TwoVideoPeer $sid]} {
                $record set $sid removals [lsort -unique [concat [dict get $call removals] $names]]
            }
            return
        }
        set remote [calls_jingle_without [dict get $call remote_jingle] $names]
        if {[catch {$self RemoteSdp $sid $remote 0} base]} return
        $record set $sid remote_jingle $remote
        set offer [calls_sdp_align $base [dict get $call local_sdp] $names [$self NextSdpVersion $sid]]
        $record set $sid reneg [dict create by peer kind remove names $names]
        $self OfferToHost $sid $offer
    }

    method OfferToHost {sid offer} {
        lassign [$calls peerconnection remote $sid offer $offer] how err
        if {$how eq "gone"} return
        if {$how eq "error"} {
            if {[$record get $sid reneg] ne ""} { $self RenegOfferFailed $sid $err }
            return
        }
        # Failed already, reported as it was applied (OnMediaError).
        if {[$record get $sid reneg] eq ""} return
        if {![$calls peerconnection can autoAnswer]} {
            $calls peerconnection media $sid setLocalDescription -type answer
        }
    }

    # The host's answer to the peer's offer: a content-accept for each new
    # m-section it kept, a content-reject for each it rejected; a removal's
    # answer has nothing to tell the peer.
    method PeerRenegotiationAnswer {sid sdp} {
        set reneg [$record get $sid reneg]
        $record set $sid reneg ""
        # The peer's offer may have given the pc a track of ours or its own
        # (a content-add's new audio line starts with the microphone live
        # and the speaker at full volume): hold and mute apply to it as to
        # the others.
        $calls ApplyLocalMedia $sid
        if {![$record has $sid]} return
        if {[dict get $reneg kind] ne "add"} {
            $self Renegotiated $sid
            return
        }
        set theirs [$self TheirCreator $sid]
        set jingle [::jinglesdp::from_sdp $sdp -creator $theirs \
            -initiator [$record get $sid initiator]]
        set names [dict get $reneg names]
        set jingle [calls_jingle_only $jingle $names]
        set kept [lmap {name c} [jingle_contents $jingle] { set name }]
        set rejected [calls_lsubtract $names $kept]
        foreach name $rejected { $record unset $sid contents $name }
        # Taken back by the peer before this answer (HandleContentRemove).
        set gone {}
        dict for {name c} [$record get $sid contents] {
            if {[dict get $c removed] && [$calls TwoVideoPeer $sid]} { lappend gone $name }
        }
        $record set $sid remote_jingle \
            [calls_jingle_without [dict get $reneg merged] [concat $rejected $gone]]
        set kept [calls_lsubtract $kept $gone]
        set jingle [calls_jingle_only $jingle $kept]
        if {[llength $kept]} {
            $calls NoteContents $sid $jingle
            set jingle [jingle_action $jingle content-accept $sid]
            $calls ShipDescription $sid $jingle content $::tacky_calls::KEY_WAIT_STEPS \
                [mymethod OnContentAcceptAck $sid]
            if {![$record has $sid]} return
            $calls NotePeerCategory $sid \
                [calls_jingle_only [dict get $reneg added] $kept] [dict get $reneg from]
            $self MuteUnsentVideo $sid $kept
            foreach name $kept {
                if {[$record getdef $sid contents $name screen ""] ne "peer"} continue
                $record set $sid peer_screen $name
                $record set $sid had_video 1
                $calls ShowPeerScreen $sid
            }
        }
        if {[llength $rejected]} {
            $calls SendContentAction $sid content-reject \
                [lmap n $rejected {list $theirs $n ""}] decline
        }
        $self Renegotiated $sid
    }

    # A native backend answers the peer's video content sendrecv with no
    # camera on it (the user did not ask for one): the content is ours to
    # send on, muted, and the peer is told so (XEP-0167 7's <mute/>), as
    # Conversations answers; set_video -on 1 brings the camera up
    # (NativeCameraUp). The page and the app answer with their own camera.
    method MuteUnsentVideo {sid names} {
        if {![$calls peerconnection can ownsPc] || [$record get $sid vsend]} return
        set mine [$self OurCreator $sid]
        set payload {}
        foreach name $names {
            set c [$record get $sid contents $name]
            if {[dict get $c media] ne "video"} continue
            if {[dict get $c senders] ni [list both $mine]} continue
            lappend payload [j mute -ns $::tacky_jingle::NS_RTP_INFO -creator [dict get $c creator] -name $name]
        }
        if {![llength $payload]} return
        $record set $sid video_muted 1
        $calls SendSessionInfo $sid $payload
    }

    # The peer's renegotiation offer did not apply on the backend (one that
    # says so after the call returned, as webrtc does): its new contents
    # are rejected and the call goes on as it was.
    method RenegOfferFailed {sid reason} {
        set reneg [$record get $sid reneg]
        $record set $sid reneg ""
        jlog warn "call $sid: the peer's renegotiation did not apply: $reason"
        $self RenegSettled $sid
        if {[dict get $reneg kind] ne "add"} return
        foreach name [dict get $reneg names] { $record unset $sid contents $name }
        $record set $sid remote_jingle [calls_jingle_without \
            [$record get $sid remote_jingle] [dict get $reneg names]]
        $calls SendContentAction $sid content-reject \
            [lmap n [dict get $reneg names] {list [$self TheirCreator $sid] $n ""}] \
            failed-application
    }

    method OnContentAcceptAck {sid stanza} {
        if {[xsearch $stanza -get @type] eq "error" && [$record has $sid]} {
            $client emit calls <Warning> -sid $sid -reason "content-accept rejected"
        }
    }

    # Our content-add lost to the initiator's action, which is on its way:
    # the pc keeps our offer until that comes and rolls it back
    # (YieldOwnAdd). Nothing within TIE_WAIT_MS: offered again, or, on the
    # page and the app, refused. 0 once it lost too often.
    method AwaitTheirs {sid} {
        set reneg [$record get $sid reneg]
        if {[$record get $sid initiator]
                || [$record get $sid share_tries] >= $::tacky_calls::MAX_SHARE_TRIES} { return 0 }
        $record set $sid share_tries [expr {[$record get $sid share_tries] + 1}]
        $record timer $sid reneg $::tacky_calls::TIE_WAIT_MS [mymethod TheirsNeverCame $sid]
        dict set reneg lost 1
        $record set $sid reneg $reneg
        # The restart it lost to is here already.
        if {[dict size [$record get $sid restart_held]]} {
            $self YieldOwnAdd $sid
            $self RenegNext $sid
        }
        return 1
    }

    method TheirsNeverCame {sid} {
        if {![$record has $sid]} return
        set reneg [$record get $sid reneg]
        if {$reneg eq "" || [dict get $reneg by] ne "us"} return
        if {[$calls peerconnection can ownsPc]} {
            $self YieldOwnAdd $sid
            $self RenegNext $sid
        } else {
            $self RefuseOwnAdd $sid "the peer's own change came first"
        }
    }

    method YieldLost {sid} {
        set reneg [$record get $sid reneg]
        if {[$record get $sid offering] || $reneg eq "" || [dict get $reneg by] ne "us"
                || ![dict get $reneg lost]} { return 0 }
        $self YieldOwnAdd $sid
        return 1
    }

    # Our content-add dropped for the peer's action: its contents go. The
    # page's and the app's pc rolls the offer back as it is given the peer's.
    # A native one is answered with the lines rejected instead: libwebrtc's
    # rollback takes the picture of every line the pc receives on away for
    # good. Our screen moves to a line of the next offer first
    # (republishTrack), so its capture and the user's pick stay; our camera
    # is turned on again after the exchange.
    method YieldOwnAdd {sid} {
        set reneg [$record get $sid reneg]
        $record untimer $sid reneg
        $record set $sid reneg ""
        # Not turned away yet: a peer that took its own change back before ours
        # came has nothing for ours to lose to, and accepts what is dropped here.
        if {![dict get $reneg lost]} {
            $calls SendContentAction $sid content-remove \
                [lmap name [dict get $reneg names] {list [$self OurCreator $sid] $name ""}]
        }
        if {[$calls peerconnection can ownsPc]} {
            $self YieldNative $sid [dict get $reneg offer] [dict get $reneg names]
            return
        }
        $record set $sid local_sdp [dict get $reneg prev]
        foreach name [dict get $reneg names] { $record unset $sid contents $name }
        $record set $sid share_name ""
        $self Renegotiated $sid -rejected 1 -reason "the peer's own change came first"
    }

    # The offer $offer of a native pc, its lines $names new, given up.
    method YieldNative {sid offer names} {
        set call [$record get $sid]
        set share [dict get $call share_name]
        if {$share ne "" && $share in $names} {
            if {[catch {$calls peerconnection media $sid republishTrack [dict get $call share_track]} err]} {
                jlog warn "call $sid: the shared screen could not be offered again: $err"
                $calls ScreenStop $sid
            } else {
                $record set $sid share_name ""
                $record set $sid offer_due 1
            }
        }
        if {![$record has $sid]} return
        foreach name $names {
            if {$name eq $share} continue
            if {[dict get $call vsend] && ![dict get $call video_muted]} {
                $record set $sid video_due [expr {[dict get $call vsource] eq "screen" ? "screen" : "camera"}]
            }
        }
        foreach name $names { $record unset $sid contents $name }
        $self AnswerOwnOffer $sid $offer $names
    }

    # An exchange is over: what waited for it, once the event under way is
    # dealt with.
    method RenegSettled {sid} {
        if {![$record has $sid] || [$record timed $sid next]} return
        set call [$record get $sid]
        if {![dict get $call offer_due] && [dict get $call video_due] eq "" && ![dict get $call restart_due]
                && ![dict size [dict get $call restart_held]] && ![llength [dict get $call removals]]
                && [dict get $call held_add] eq ""
                && !([dict get $call share] && [dict get $call share_track] eq "")} return
        $record timer $sid next 0 [mymethod RenegNext $sid]
    }

    # The peer's content-add waits for the path, HELD_PATH_MS at most: a peer
    # whose own path broke later may wait for the answer with its ICE restart.
    # Then it is taken as it is: its picture comes, and ours goes on a line of
    # its own (OnlyBrings).
    method HoldForPath {sid} {
        if {[$record timed $sid held]} return
        $record timer $sid held $::tacky_calls::HELD_PATH_MS [mymethod HeldLong $sid]
    }

    method HeldLong {sid} {
        if {![$record has $sid] || [set held [$record get $sid held_add]] eq ""} return
        $record set $sid held_add [list {*}[lrange $held 0 3] 1]
        $self RenegNext $sid
    }

    # Our content-add the peer has not answered while the path broke: taken
    # back, for the ICE restart to go first, and offered again once the path is
    # up. 1 when the pc is free. The page and the app keep theirs.
    method YieldToRestart {sid} {
        set reneg [$record get $sid reneg]
        if {![$calls peerconnection can ownsPc] || ![$self PathDown $sid]
                || [$record get $sid offering] || $reneg eq "" || [dict get $reneg by] ne "us"} { return 0 }
        $self YieldOwnAdd $sid
        expr {[$record has $sid] && ![$self RenegBusy $sid]}
    }

    # Our screen on a line no offer that counts has yet: before an answer
    # that lacks the line (an ICE restart's) it moves to one of the next.
    method KeepShare {sid} {
        set track [$record get $sid share_track]
        if {![$calls peerconnection can ownsPc] || $track eq "" || [$record get $sid share_name] ne ""} return
        if {[catch {$calls peerconnection media $sid republishTrack $track} err]} {
            jlog warn "call $sid: the shared screen could not be offered again: $err"
            $calls ScreenStop $sid
            return
        }
        $record set $sid offer_due 1
    }

    method RenegNext {sid} {
        if {![$record has $sid]} return
        if {[$self RenegBlocked $sid] ne ""} return
        set down [$self PathDown $sid]
        if {[set held [$record get $sid held_add]] ne ""} {
            if {!$down || [lindex $held 4] eq "1"} {
                $record untimer $sid held
                $record set $sid held_add ""
                $self HandlePeerContentAdd {*}$held
                return
            }
            $self HoldForPath $sid
        }
        if {[dict size [set held [$record get $sid restart_held]]]} {
            $record set $sid restart_held {}
            $calls FollowIceRestart $sid $held
            return
        }
        if {[$record get $sid restart_due]} {
            $record set $sid restart_due 0
            $record untimer $sid restart
            $calls RestartIce $sid
            if {![$record has $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        if {[llength [set names [$record get $sid removals]]]} {
            $record set $sid removals {}
            $self OfferRemoval $sid $names
            if {![$record has $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        if {$down && [$calls peerconnection can ownsPc]} {
            # No line of ours is added; one we took off may leave the pc.
            if {[$record get $sid offer_due]
                    && (![$record get $sid share] || [$record get $sid share_name] ne "")} {
                $calls ScreenOffer $sid
            }
            return
        }
        if {[set source [$record get $sid video_due]] ne ""} {
            $record set $sid video_due ""
            # The peer's own camera may have brought the content meanwhile.
            $calls set_video -sid $sid -on 1 -source $source
            if {![$record has $sid] || [$self RenegBlocked $sid] ne ""} return
        }
        $calls ScreenOffer $sid
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_renegotiation { namespace path [list ::tacky_calls {*}[namespace path]] }
