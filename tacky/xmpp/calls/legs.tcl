if 0 {
    tacky_calls_legs - the legs of a group call: the seam to groupcall.tcl,
    which owns them (LegOwner). A leg is a call to one participant: it takes no
    JMI (the room's presence is the ring), nobody is told of it as of a call,
    and it has no row. What is asked of the owner is asked here, each with what
    no owner means.

    What differs for a leg, by the method that asks `is` or reads the room
    (test_calls_group.tcl keeps the list true):
      accept                  the other calls are not left
      Finish                  no <finish/>, no row
      FailCall, HandleSessionTerminate   a failed seal is noted (NoteSealFailure)
      GiveBack, HandleJmiReject   no <reject/>, sent or heard
      OnLocalDescription      the session-initiate names the room, <muji/>
      ShipDescription         sealed whatever the chat's OMEMO mode
      WantsOmemo              sealed once both ends announced a device
      OpenFingerprints        in the clear only on the user's say; no record
                              of a sealed peer, nor a warning by one
      SasCertificate          no SAS commitment
      AskTwoVideos            always asked of the peer, and waited for a while
      ScreenRefused           the screen goes on in the camera's place
      OutlivesStream          ends with a stream that is not resumed
      CreatePc                the pc names the room and the participant, by
                              which the page and the app share one capture
      LegTold                 the owner hears which way a share can go

    Helpers
}

tacky::type tacky_calls_legs {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # sid -> {from initiate {stanza jingle} rest {stanza ...}}: a group-call
    # initiate groupcall holds (file header, "Group-call legs"), and what its
    # sender sent for the same sid since.
    variable HeldInitiates [dict create]

    # sid -> 1: a group-call leg that failed closed on its seal (FailCall
    # with security-error, or the participant's own security-error), until
    # groupcall takes it (TakeSealFailure) on that leg's <Failed>.
    variable SealFailed [dict create]

    # Whose the legs are (LegOwner): groupcall's command prefix, "" for none.
    variable Owner ""

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # groupcall.tcl, as it is made: the legs are its. None in the call tier,
    # nor in a build without group calls.
    method LegOwner {cmd} { set Owner $cmd }

    # Whether a call is a leg of a group call.
    method is {sid} { expr {[$record has $sid] && [$record get $sid group] ne ""} }

    # Whether the user lets a leg of $room's call go unencrypted; nobody to
    # ask, or no answer, is no.
    method LegMayClear {room sid} {
        expr {$Owner ne "" && ![catch {{*}$Owner AllowsClear $room $sid} ok] && $ok}
    }

    # One does: the call is said to be.
    method LegIsClear {room why} { catch {{*}$Owner MarkUnencrypted $room $why} }

    # The camera of a leg did not open.
    method LegCameraLost {sid} { if {$Owner ne ""} { {*}$Owner LegCameraLost $sid } }

    # An XEP-0482 answer to a chat the way group calls send theirs, sealed as
    # the chat is ($clear 1: as the invite came); 0 when nobody does, and the
    # caller writes it to the stream itself.
    method SendAsGroupCall {chat node clear} {
        if {$Owner eq ""} { return 0 }
        {*}$Owner SendToChat $chat $node chat "" $clear
        return 1
    }

    # The leg failed on its seal: before its <Failed>, in which groupcall
    # takes it (TakeSealFailure).
    method NoteSealFailure {sid} { dict set SealFailed $sid 1 }

    # What the sender of a held initiate says more of its session: 1 when it
    # waits with it (or was one too many, and refused).
    method HeldTakes {stanza sid from action} {
        if {![dict exists $HeldInitiates $sid] || ![jid valid $from]
                || [jid norm $from] ne [dict get $HeldInitiates $sid from]
                || $action eq "session-initiate"} { return 0 }
        if {[llength [dict get $HeldInitiates $sid rest]] >= $::tacky_calls::MAX_HELD_STANZAS} {
            $calls IqError $stanza resource-constraint
            return 1
        }
        dict with HeldInitiates $sid { lappend rest $stanza }
        return 1
    }

    # One leg of a group call, from us to a participant's real full JID. No
    # JMI: the peer announced itself in the room, so this goes straight to
    # the ICE servers, the media and the session-initiate. Returns the sid.
    method StartGroupSession {args} {
        array set opts {-room "" -peer "" -video 0 -device ""}
        array set opts $args
        if {![jid valid $opts(-room)] || ![jid valid $opts(-peer)]
                || [jid resource $opts(-peer)] eq ""} {
            error "StartGroupSession: -room must be a room and -peer a full JID"
        }
        if {[set why [$calls Blocked]] ne ""} { error "StartGroupSession: $why" }
        set sid [$calls NewSid]
        $calls record new $sid $opts(-peer) out proceeded \
            video_local [expr {$opts(-video) ? 1 : 0}] group [jid norm [jid bare $opts(-room)]]
        $self NoteLegDevice $sid $opts(-device)
        $calls LearnGateway $sid
        $calls ArmSetupTimer $sid
        $client extdisco fetch -command [list $calls StartOutgoingMedia $sid]
        return $sid
    }

    # What groupcall needs of a leg to settle crossing initiates.
    method LegState {sid} {
        if {![$record has $sid]} { return "" }
        dict create state [$record get $sid state]
    }

    # The account's live group calls left (groupcall LeaveAll: a Muji call's
    # farewell, a MatrixRTC or MUX voice call's <leave/> and LiveKit leave,
    # <Left> with REASON and <State> ended), before a one-to-one call is
    # answered or started. A client without groupcall (the call tier) has
    # none.
    method OneCall {reason} {
        if {$Owner eq ""} return
        if {[catch {{*}$Owner LeaveAll $reason} err]} {
            jlog warn "calls: the group calls were not left: $err"
        }
    }

    # Whether the group-call leg $sid, just failed, failed closed on its
    # seal (SealFailed): 1 once, 0 otherwise. groupcall asks it on the leg's
    # <Failed> and does not dial such a leg again (its header, "Sealed
    # legs").
    method TakeSealFailure {sid} {
        if {![dict exists $SealFailed $sid]} { return 0 }
        dict unset SealFailed $sid
        return 1
    }

    # A group-call leg's participant announced device $dev in its room
    # presence and we announced ours there (groupcall decided both, "" when
    # either did not): the leg is sealed, and the participant's keys are
    # fetched now, as NoteAnnouncedDevice does for a JMI announcement.
    method NoteLegDevice {sid dev} {
        set omemo [$calls tier sealer]
        if {$omemo eq "" || ![$record has $sid]} return
        if {![::tacky::xmpp::isint $dev] || $dev <= 0} return
        $record set $sid omemo_device $dev
        {*}$omemo prepareDevice [jid bare [$record get $sid peer]] $dev
    }

    # A session-initiate carrying <muji room/>, for a sid we do not hold:
    # groupcall says whether its sender is a participant of that room's
    # call with no leg to us yet. `opened`: a callee leg in `proceeded` now
    # exists, and the normal path takes it from there; `held`: the IQ waits
    # (ResumeHeld / RefuseHeld); anything else refuses it.
    # The call tier has no groupcall (the file header, "The call tier"): a
    # room's call is not answered there, and its initiate is refused.
    method OpenGroupLeg {stanza jingle sid from} {
        set room [xsearch $jingle muji -ns $::tacky_jingle::NS_MUJI -get @room]
        if {$room eq "" || ![jid valid $room] || $sid eq ""
                || [$record has $sid] || [dict exists $HeldInitiates $sid]
                || ![jid valid $from] || [jid resource $from] eq ""} { return "" }
        if {$Owner eq ""} {
            jlog inform "group-call initiate from $from (sid=$sid) refused: the call tier holds no group call"
            return ""
        }
        set hasVideo 0
        xsearch $jingle content -script content {
            set d [xsearch $content description \
                -ns $::tacky_jingle::NS_RTP -get node]
            if {$d ne "" && [xsearch $d -get @media] eq "video"} { set hasVideo 1 }
        }
        if {[catch {{*}$Owner AcceptSession \
                -room $room -peer $from -sid $sid -video $hasVideo} answer]} {
            jlog warn "group-call initiate from $from (sid=$sid): $answer"
            return ""
        }
        if {$answer eq "hold"} {
            dict set HeldInitiates $sid [dict create from [jid norm $from] \
                initiate [list $stanza $jingle] rest {}]
            return held
        }
        if {$answer eq ""} { return "" }
        $calls record new $sid $from in proceeded \
            video_local [expr {$answer ? 1 : 0}] group [jid norm [jid bare $room]]
        $record set $sid video_remote $hasVideo
        $calls LearnGateway $sid
        # Sealed when both of us announced a device in the room (the file
        # header, "Group-call legs"); the fingerprint is opened next.
        if {![catch {{*}$Owner PeerDevice -room $room -peer $from} dev]} {
            $self NoteLegDevice $sid $dev
        }
        # The call's mute and camera, as on a leg we dial.
        catch {{*}$Owner LegOpened -room $room -sid $sid}
        if {![$record has $sid]} { return "" }
        $calls ArmSetupTimer $sid
        return opened
    }

    # groupcall settled a held initiate: taken up again, as if it had just
    # arrived, then whatever its sender sent meanwhile.
    method ResumeHeld {sid} {
        if {![dict exists $HeldInitiates $sid]} return
        set held [dict get $HeldInitiates $sid]
        dict unset HeldInitiates $sid
        lassign [dict get $held initiate] stanza jingle
        $calls HandleSessionInitiate $stanza $jingle $sid [xsearch $stanza -get @from]
        foreach later [dict get $held rest] { $calls OnJingleIq $later }
    }

    # ... or refused: the initiate as an unknown sid, and the rest with it.
    method RefuseHeld {sid} {
        if {![dict exists $HeldInitiates $sid]} return
        set held [dict get $HeldInitiates $sid]
        dict unset HeldInitiates $sid
        $calls IqError [lindex [dict get $held initiate] 0] unknown-session
        foreach later [dict get $held rest] { $calls IqError $later unknown-session }
    }

    # A group call's leg knows how it shares now; $refused 1: its own share
    # beside the camera was not taken.
    method LegTold {sid {refused 0}} {
        if {![$self is $sid] || $Owner eq ""} return
        {*}$Owner LegShareWay $sid $refused
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_legs { namespace path [list ::tacky_calls {*}[namespace path]] }
