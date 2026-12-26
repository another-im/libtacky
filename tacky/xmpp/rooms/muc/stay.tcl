if 0 {
    tacky_muc_stay - what we are in a room, and how it ends: the room module's
    part `stay`.

    A room we have to do with has a record here from the moment it is
    joined (Begin) to the end of the stay or the join (Ends). Its state is
    moved in one place (Move) and read by six questions; what hangs on the
    link as well asks Standing. The other parts keep what they know of a
    room in tables of their own, made in Begin and dropped in Unmade.

    The face:
      Has, Here, In, Pending, Leaving ROOM   the questions (the sixth,
                              IsJoining, is the join's: its clock)
      Standing ROOM           {link state}
      Move ROOM STATE         the join and the leave, answered
      Again ROOM NICK, Begin ROOM NICK HIDDEN EXISTING   a join is made
      Ends ROOM WHY ...       every way out, by the table ENDS
      SelfLeft, EndLeftJoin   the commonest two
      CleanupRoom ROOM        the record goes, and all that hangs on it
      SerialOf, SerialIs      which join the record is of, for late answers
      NickIn, NickIs          our nick there
      Meant, MeantOrIn, TakesFromOutside, WaitsOutside, OutForNow,
      HeldForJoin, InRoomNow  a room we mean to be in, for what is written
      MarkedHidden, IsHidden, WasHidden   rooms the library joined for itself
      HiddenCaller, JoinResult, TakeJoinResult, EndJoinResult   and who asked
      PastStayOf, LastIdentity            who we were there last
      Stream, NextStream, Gap, StaysOver  the stream under all of it
}

tacky::type tacky_muc_stay {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> {state stream nick serial told}: what we are in it (the six
    # questions, "our being in a room"), our nick there, which join its entry
    # is of, and whether the host was told of occupants before we were in.
    variable Stays -array {}
    variable StreamSerial 0
    # Rooms ever joined hidden in this process (JoinHidden): room -> 1. Not
    # the room's state, so neither OnDisconnect nor a plain join clears it:
    # a group call's room the old session joined is never rejoined as a
    # room of the host's from the replay (OnFreshStream).
    variable HiddenEver -array {}
    # Tells one join of a room from the next, for answers still in flight.
    variable JoinSerial 0
    # Rooms joined hidden (JoinHidden): room -> 1. Kept past the room's
    # state until the events that report it gone are out, so they are
    # routed hidden too (ForgetHidden); a plain join of the room clears it.
    variable Hidden -array {}
    # roomJid -> the JoinHidden caller's command, answered with a dict.
    variable JoinResults -array {}
    # room -> 1 once its <Destroyed> was told, until our own destroy_room's
    # answer (which tells it for a room that sent no <destroy/> presence)
    # or a new join of the room.
    variable DestroyTold -array {}
    # room -> {nick password occupant-id} of a stay of ours this process saw end (we
    # left, were put out, or the client disconnected): a private message
    # to one of its occupants joins it again under that nick (PmGate),
    # though no bookmark or subscription names it. This silent rejoin is
    # the intended rule, not an oversight: a room takes a PM only from an
    # occupant, so the PM goes from inside the room or not at all.
    # Memory-only, started again past 1024 rooms.
    variable PastStay -array {}
    # The link went (conn <State> other than connected) and the stream
    # that came back has not said yet whether it resumed (<Resumed>) or is
    # fresh (<Ready>): the session's <State> connected reaches the host
    # before the modules' <Ready>, so a send the host makes on it would
    # find the rooms as the old session left them, a room marked joined
    # by a stream gone and its private message written ahead of the
    # rejoin. PmGate's and LineGate's asks in that gap wait in GateLater
    # ({room onOk onFail gate ?replay?} each) and are asked again once the
    # stream has settled the rooms (FlushGateLater).
    variable LinkGap 0
    # -- our being in a room: the state and the six questions -----------------
    #
    # A room we have to do with has an entry (Rooms), and in it
    #   state   asking       a join of our own making (JoinIfExists): the room
    #                        is asked what it is, nothing is written to it
    #           joining      the join's presence is out, or queued
    #           in           the room's own word that it has us
    #           leaving      it had us; our leave is out
    #           withdrawing  we left before it answered the join
    #   stream  the stream (StreamSerial) that `in` was reached on
    #   clock   while the join is to be answered: {} for one that has no time
    #           running (asking, or the session suspended), else {TIMER AT MS},
    #           armed AT on the running clock for MS (ArmJoinTimer)
    #   until   ms: how long a CAPTCHA before the user holds the clock, "" none
    # Move alone writes the state. Nothing but the six questions reads these
    # (and Move, the clock's own methods and Standing). A room with no entry
    # answers 0 to each; Has and Pending divide the entries between them.
    typevariable MOVES {
        {joining asking} {asking joining} {asking withdrawing} {joining withdrawing}
        {asking in} {joining in} {withdrawing leaving} {in leaving}
    }
    # -- how a stay or a join ends -------------------------------------------
    #
    # Ends is the way out of a room and ENDS its table: why, and what is done,
    # in this order. The orders are not one: which of the answers and events
    # comes first differs from end to end, and hosts have it so.
    typevariable ENDS {
        gone      {held callers drop <Gone> <Error>}
        made      {unmake takeback held callers drop <Gone> <Error>}
        timeout   {takeback <LeftFailed> mine hidden held callers drop <Error> unhide}
        refused   {hidden held callers uninvite <LeftFailed> forget <Error> unhide}
        requires  {hidden callers <LeftFailed> forget <Error> unhide roomstate}
        notroom   {takesent callers <LeftAny> drop features <Error>}
        removed   {snapshot leaves take callers drop <Left> unhide answer}
        left      {leaves take callers drop <Left> unhide answer}
        destroyed {take callers drop <Destroyed> unhide answer roomgone}
    }

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # The stream's number, one more with each that comes or goes: what was
    # asked, or reached, on another is told by it.
    method Stream {} { return $StreamSerial }

    method NextStream {} { incr StreamSerial }

    # Whether the link is back and the rooms are not settled yet; so from now
    # on, or no more.
    method Gap {{gap ""}} {
        if {$gap ne ""} { set LinkGap $gap }
        return $LinkGap
    }

    # A step that is none is made all the same, and told as a fault: a room is
    # never stuck for this check's sake. (joining to asking: within `join`,
    # before anything is written. asking to in: the room has us from before.)
    method Move {roomJid to} {
        set from [dict get $Stays($roomJid) state]
        if {[list $from $to] ni $MOVES} {
            catch {$client message messagestore Fault "muc Move" "$from to $to" {}}
        }
        dict set Stays($roomJid) state $to
        # The room has us from now on, on this stream.
        if {$to eq "in" || $from eq "withdrawing"} { dict set Stays($roomJid) stream $StreamSerial }
        jlog debug "$roomJid: $from, now $to"
    }

    # The room has had us, and has not said that it is over: in it, leaving
    # it, or in it as a stream that is gone left us.
    method Has {roomJid} {
        expr {[info exists Stays($roomJid)] && [dict get $Stays($roomJid) state] in {in leaving}}
    }

    # The same, on this stream: its self-presence came, after the presences
    # of those in it.
    method Here {roomJid} {
        expr {[$self Has $roomJid] && [dict get $Stays($roomJid) stream] == $StreamSerial}
    }

    # Here, and not on our way out.
    method In {roomJid} {
        expr {[$self Here $roomJid] && [dict get $Stays($roomJid) state] eq "in"}
    }

    # A join of ours that the room has not answered, one we have left since
    # among them.
    method Pending {roomJid} {
        expr {[info exists Stays($roomJid)]
            && [dict get $Stays($roomJid) state] in {asking joining withdrawing}}
    }

    # A leave of ours is out, from the room or from a join of it.
    method Leaving {roomJid} {
        expr {[info exists Stays($roomJid)] && [dict get $Stays($roomJid) state] in {leaving withdrawing}}
    }

    # The state itself, for the join's clock alone.
    method StateOf {roomJid} { dict get $Stays($roomJid) state }

    # {LINK STATE}, where the link and the room stand together, for what
    # hangs on both. LINK: `down` (no stream), `gap` (it is back and has not
    # said whether it kept the old session, LinkGap), `up`. STATE: `none`,
    # `pending`, `in`, `stale` (in it as a stream that is gone left us),
    # `leaving` (from the room or from a join of it). Two words: with no
    # stream or in the gap the state still decides (InRoomNow, AwayOpen).
    method Standing {roomJid} {
        if {[catch {$client conn connected_since} since] || $since == 0} {
            set link down
        } elseif {$LinkGap} {
            set link gap
        } else {
            set link up
        }
        if {![info exists Stays($roomJid)]} {
            set state none
        } elseif {[$self Leaving $roomJid]} {
            set state leaving
        } elseif {[$self Pending $roomJid]} {
            set state pending
        } elseif {[$self Here $roomJid]} {
            set state in
        } else {
            set state stale
        }
        list $link $state
    }

    # The steps (an event by its name):
    #   unmake      the first configuration of a room we made is cancelled, its end
    #               (XEP-0045 10.1.3)
    #   takeback    our join is taken back: a leave under -nick
    #   takesent    the same, if a join went out and no leave of ours did
    #   mine        no further if a listener has joined the room again
    #   snapshot    who was here stays listed while we get back in, unless we were
    #               put out for good
    #   leaves      others' leaves in their grace end untold
    #   hidden      a hidden join's caller is answered
    #   take        that caller is kept for `answer`
    #   held        the old session's messages for the room fail (not with -held 0)
    #   callers     the join's callers are answered, and what waited in the room
    #   uninvite    the bookmark an accepted invitation made goes back
    #   forget      the entry of a join that never got in goes (ForgetJoin)
    #   drop        the entry goes, and all that hangs on it (CleanupRoom)
    #   features    what was kept of the room goes: it is none
    #   unhide      the hidden mark goes: until here the events were the bus's alone
    #   answer      the caller `take` kept is answered
    #   roomstate   bookmarks forgets the failure it read in <Error>
    #   roomgone    mucsub hears of it, and what a followed room had here goes
    #   <LeftFailed> <Left> -failed 1, if the room had told of occupants
    #   <LeftAny>   <Left> in any case, -failed 1 if we were never in
    #   <Left>      <Left>, -involuntary 0 for `left` alone
    #   <Destroyed> told once (DestroyTold)
    # A listener of any of them may join the room again; the entry goes only
    # while it is the one this end is about. -text is what the join's callers
    # hear, -error and -stanza what <Gone> and <Error> say, -answer what
    # a hidden join's caller hears.
    method Ends {roomJid why args} {
        array set o {-nick "" -text "" -held 1 -answer "" -error "" -stanza "" -codes {} -altRoom "" -reason ""}
        array set o $args
        set serial [$self SerialOf $roomJid]
        set nick [if {[info exists Stays($roomJid)]} {dict get $Stays($roomJid) nick}]
        set had [$self Has $roomJid]
        foreach step [dict get $ENDS $why] {
            switch -- $step {
                unmake { $self CancelFirstConfig $roomJid }
                takeback { $muc TakeJoinBack $roomJid $o(-nick) }
                takesent {
                    if {![$muc Unsent $roomJid] && ![$self Leaving $roomJid]} {
                        $muc TakeJoinBack $roomJid $nick
                    }
                }
                mine { if {![$self SerialIs $roomJid $serial]} return }
                snapshot {
                    if {![info exists Hidden($roomJid)] && ![PutOutForGood $o(-codes)]} {
                        $muc SnapshotTake $roomJid
                    }
                }
                leaves { $muc LeavesDrop $roomJid }
                hidden { $self JoinResult $roomJid [dict create error $o(-answer)] }
                take { set waiting [$self TakeJoinResult $roomJid] }
                held { if {$o(-held)} { $muc FailHeldPms $roomJid $o(-text) } }
                callers { $muc FailJoin $roomJid $o(-text) }
                uninvite { $muc UndoAcceptedInvite $roomJid $o(-stanza) }
                forget { if {[$self SerialIs $roomJid $serial]} { $self ForgetJoin $roomJid } }
                drop { if {[$self SerialIs $roomJid $serial]} { $self CleanupRoom $roomJid } }
                features { $muc ForgetFeatures $roomJid }
                unhide { $self ForgetHidden $roomJid }
                answer { $self EndJoinResult $roomJid $waiting $o(-answer) }
                roomstate { catch {$client bookmarks ForgetRoomState $roomJid} }
                roomgone { $muc RoomGone $roomJid destroyed }
                <LeftFailed> { if {[$self SerialIs $roomJid $serial]} { $self TellFailedJoin $roomJid } }
                <LeftAny> {
                    $muc emit muc <Left> -jid $roomJid -nick $nick -involuntary 1 -codes {} \
                        {*}[if {!$had} {list -failed 1}]
                }
                <Left> {
                    $muc emit muc <Left> -jid $roomJid -nick $nick \
                        -involuntary [expr {$why ne "left"}] -codes $o(-codes)
                }
                <Destroyed> {
                    set DestroyTold($roomJid) 1
                    $muc emit muc <Destroyed> -jid $roomJid -altRoom $o(-altRoom) -reason $o(-reason)
                }
                <Gone> { $muc emit muc <Gone> -jid $roomJid -error $o(-error) }
                <Error> { $muc emit muc <Error> -jid $roomJid -error $o(-error) -stanza $o(-stanza) }
                default { error "muc Ends: no step $step ($why)" }
            }
        }
    }

    # Whether its <Destroyed> was told; noted.
    method DestroyTold {roomJid {told ""}} {
        switch -- $told {
            1 { set DestroyTold($roomJid) 1 }
            0 { unset -nocomplain DestroyTold($roomJid) }
        }
        info exists DestroyTold($roomJid)
    }

    # Which join the room's entry is of, "" for no entry.
    method SerialOf {roomJid} {
        if {![info exists Stays($roomJid)]} { return "" }
        dict get $Stays($roomJid) serial
    }

    method SerialIs {roomJid serial} {
        expr {[$self SerialOf $roomJid] eq $serial}
    }

    # Our nick in it.
    method NickIn {roomJid} { dict get $Stays($roomJid) nick }

    method NickIs {roomJid nick} { dict set Stays($roomJid) nick $nick }

    method CancelFirstConfig {roomJid} {
        $client iq request -type set -to $roomJid \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type cancel
            }]
    }

    method ForgetJoin {roomJid} {
        $muc Abandon $roomJid
        $self Unmade $roomJid
        $muc FollowedAgain $roomJid
    }

    # Put out by a moderator or for our affiliation, not by the stream or the
    # room's restart: nothing brings us back.
    proc PutOutForGood {codes} {
        expr {301 in $codes || 307 in $codes || 321 in $codes}
    }

    # -- a room we mean to be in, and are not (since 1.5.0) ------------------
    #
    # A room takes a groupchat from its occupants, and most refuse everybody
    # else's. What is written to a room we mean to be in while we are out
    # (its service away after a server restart, the join refused and waiting
    # its turn) therefore waits, however long that takes: message.tcl's
    # "Rooms we are out of" keeps it, muc and bookmarks say when.
    #
    # Two kinds of room take a message from outside, and nothing is held for
    # them (TakesFromOutside):
    #   MUC/Sub  a room the account is subscribed to (the mucsub module's
    #            list, as the room or its service told it)
    #   MUX      a room or a channel of one the account is a member of (mux's
    #            record of the room, and its mark `member`, which our join, the
    #            service's list or our affiliation set). Its service takes an
    #            owner's, admin's or member's line and refuses anyone else's
    #            not-acceptable
    # Any other, a gateway's rooms among them, says nothing by which it could be
    # known: held, which is safe either way.

    # Whether we mean to be in $roomJid without being asked: its bookmark's
    # autojoin, which bookmarks tries again by itself (Wants: not once we were
    # kicked, banned or refused for good, or the user left). Not a room that no
    # join of ours enters (`unjoinable`).
    method Meant {roomJid} {
        if {[$client ask of unjoinable $roomJid] ne ""} { return 0 }
        expr {![catch {$client bookmarks Wants $roomJid} wants] && $wants}
    }

    # Whether a room's not-acceptable says beyond doubt that the line itself
    # will not do, not that it came from outside: an encrypted MUX channel's,
    # to a body in the clear (mux-0 6.4). By its words: the type says nothing,
    # as ejabberd's "Only occupants are allowed to send messages to the
    # conference" and tacky::xmpp::mucservice's "You are not in this room: join
    # it first." (MUX, gateways) are of type modify like it.
    method RefusedAsItIs {roomJid stanza} {
        set serr [stanza_error $stanza]
        if {[dict get $serr condition] ne "not-acceptable"} { return 0 }
        expr {[llength [xsearch $stanza error not-encrypted]]
            || [string match -nocase "*end-to-end encrypted*" [dict get $serr text]]}
    }

    # A room we are in, joining, or mean to be in: its catch-up comes, or has
    # been (message.tcl PmReplay).
    method MeantOrIn {roomJid} {
        switch -- [lindex [$self Standing $roomJid] 1] {
            none { $self Meant $roomJid }
            leaving { return 0 }
            default { return 1 }
        }
    }

    method TakesFromOutside {roomJid} {
        if {[$muc Subscribed $roomJid]} { return 1 }
        $client ask of takesFromOutside $roomJid
    }

    # Whether what is sent to $roomJid now waits for us to be in it: a live
    # stream, and a join out, or a room we mean to be in and that takes nothing
    # from outside.
    method WaitsOutside {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return 0 }
        lassign [$self Standing $roomJid] link state
        if {$link eq "down" || $state in {in leaving} || [$self MarkedHidden $roomJid]} { return 0 }
        if {$state eq "pending"} { return 1 }
        expr {[$self Meant $roomJid] && ![$self TakesFromOutside $roomJid]}
    }

    # Whether a room we mean to be in does not have us on this live stream:
    # what only its occupants are told (its members, what it is) can not come
    # before the join, and a wait for it counts from there (omemo ChannelWait,
    # matrix NativeWait).
    method OutForNow {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return 0 }
        lassign [$self Standing $roomJid] link state
        if {$link eq "down" || $state in {in leaving}} { return 0 }
        $self Meant $roomJid
    }

    # A line or a private message for a room out for now, whose next join
    # bookmarks has waiting (JoinWaits): that join is asked for now, and
    # `hold` answered, for the row to wait with the message module; else "".
    method HeldForJoin {roomJid} {
        if {![$self Meant $roomJid]
                || [catch {$client bookmarks JoinWaits $roomJid} waits] || !$waits} { return "" }
        $client bookmarks JoinSoon $roomJid
        return hold
    }

    # A join over a room's entry: no end of it (Ends), the entry is replaced
    # in place (Begin), and some of what hangs on it goes on:
    #   over a pending join, the same nick   its callers wait on, answered
    #       with this one's; the occupants it heard of stay
    #   over a pending join, another nick    its callers are told, and the
    #       lines that waited fail with them; the occupants stay
    #   over a stay, stale or being left     <Left> first; nobody fails: the
    #       lines are asked again (join), a nick change's callers wait on
    method Again {roomJid nick} {
        # (the same: as we wrote both)
        if {[$self Pending $roomJid] && [dict get $Stays($roomJid) nick] ne $nick} {
            $muc FailJoin $roomJid "Superseded by a join as $nick"
        }
        # A stay still counted (joined: a leave of ours unanswered, a stream
        # gone) is over now: the host heard <Joined> for it and hears it
        # end before this join's.
        if {[$self Has $roomJid]} {
            $muc emit muc <Left> -jid $roomJid -nick [dict get $Stays($roomJid) nick] \
                -involuntary [expr {![$self Leaving $roomJid]}] -codes {}
        }
    }

    # A room's entry is made, or made anew over the one there was: of that
    # one the ids are kept for late answers (Abandon) and, of a join that is
    # pending, the occupants it has heard of and whether the host was told of
    # them. Nothing else stays: a show, a status, a nick asked for while the
    # join was out, a module's extension go with it.
    #
    # The occupants stay because the room sends them only ahead of taking us
    # in: should it take the join before, it reads this one, from an occupant,
    # as a nick change, which brings no roster. A stale stay's end drops them
    # (EarlierStayOver).
    method Begin {roomJid nick hidden existing} {
        set kept [dict create]
        set told 0
        if {[$self Pending $roomJid]} {
            set kept [$muc OccupantsOf $roomJid]
            set told [dict get $Stays($roomJid) told]
        }
        $muc Abandon $roomJid
        unset -nocomplain DestroyTold($roomJid)
        $muc CancelJoinTimer $roomJid
        if {$hidden} {
            set Hidden($roomJid) 1
            if {[array size HiddenEver] >= 1024} { array unset HiddenEver * }
            set HiddenEver($roomJid) 1
        } else {
            unset -nocomplain Hidden($roomJid)
        }
        $muc RecordBegin $roomJid $kept $hidden
        set Stays($roomJid) [dict create state joining stream "" nick $nick \
            serial [incr JoinSerial] told $told]
        $muc JoinBegin $roomJid $existing
        $muc PartsBegin $roomJid
    }

    # All that Begin made goes.
    method Unmade {roomJid} {
        unset -nocomplain Stays($roomJid)
        $muc JoinEnd $roomJid
        $muc PartsEnd $roomJid
    }

    # The mark alone, which outlives the room's entry until its last event
    # is out (IsHidden asks for both).
    method MarkedHidden {roomJid} { info exists Hidden($roomJid) }

    # Joined hidden once in this process.
    method WasHidden {roomJid} { info exists HiddenEver($roomJid) }

    method IsHidden {roomJid} {
        set roomJid [jid norm $roomJid]
        expr {[info exists Stays($roomJid)] && [info exists Hidden($roomJid)]}
    }

    # The caller of a hidden join, answered when it is over.
    method HiddenCaller {roomJid command} { set JoinResults($roomJid) $command }

    # The caller of a hidden join that ends with no word of the room's, to be
    # answered (EndJoinResult) once its last event is out.
    method TakeJoinResult {roomJid} {
        if {![info exists JoinResults($roomJid)]} { return "" }
        set cmd $JoinResults($roomJid)
        unset JoinResults($roomJid)
        return $cmd
    }

    # A room joined again meanwhile, by a listener of that event, is not to
    # be taken for ended.
    method EndJoinResult {roomJid cmd why} {
        if {$cmd eq ""} return
        if {[info exists Stays($roomJid)]} { set why superseded }
        {*}$cmd [dict create error $why]
    }

    # Answer a JoinHidden caller once.
    method JoinResult {roomJid result} {
        if {![info exists JoinResults($roomJid)]} return
        set cmd $JoinResults($roomJid)
        unset JoinResults($roomJid)
        {*}$cmd $result
    }

    # Whether this client is in $roomJid on the stream it has now (a room
    # marked joined from a stream gone is not): message.tcl's reading of a
    # private message's bounce (message.tcl OnMessage).
    method InRoomNow {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid]} { return 0 }
        $self In $roomJid
    }

    # Every room with a record.
    method Entered {} { array names Stays }

    # Whether $jid is a room this client is in, joining or leaving: the
    # message module files an occupant's stanzas it gets under room/nick.
    method IsKnown {jid} {
        info exists Stays([jid norm $jid])
    }

    # A leave of ours is out for the room: in it or joining it, we are on
    # our way out.
    method IsLeaving {jid} {
        set jid [jid norm $jid]
        $self Leaving $jid
    }

    # Whether the host was told of occupants of a room that has not taken us
    # in; noted.
    method Told {roomJid} { dict get $Stays($roomJid) told }

    method ToldOf {roomJid told} { dict set Stays($roomJid) told $told }

    method TellFailedJoin {roomJid} {
        if {[$self Pending $roomJid] && [dict get $Stays($roomJid) told]} { $self TellNeverIn $roomJid }
    }

    method TellNeverIn {roomJid} {
        $muc emit muc <Left> -jid $roomJid -nick [dict get $Stays($roomJid) nick] \
            -involuntary 1 -codes {} -failed 1
    }

    # A join we left that the room will not answer (it never had us, or the
    # presence never went out) ends as the room's echo of the leave would
    # have ended it: the join answered "Left the room", <Left>
    # -involuntary 0 (bookmarks' state leaves `joining`; nothing rejoins).
    method EndLeftJoin {roomJid} {
        $self SelfLeft $roomJid 0 {}
    }

    method SelfLeft {roomJid involuntary codes} {
        if {$involuntary} {
            $self Ends $roomJid removed -text "The room put us out" -answer removed -codes $codes
        } else {
            $self Ends $roomJid left -text "Left the room" -answer left -codes $codes
        }
    }

    # A hidden room we are out of, its last events told, is hidden no
    # more -- unless a listener joined it again meanwhile.
    method ForgetHidden {roomJid} {
        if {![info exists Stays($roomJid)]} { unset -nocomplain Hidden($roomJid) }
    }

    # The stream is gone (<Disconnect>), and with it every stay and join;
    # the callers of hidden joins are answered once every module has let go
    # of the stream.
    method StaysOver {} {
        foreach room [array names Stays] { $self Unmade $room }
        foreach room [array names JoinResults] {
            tacky::clock after idle [list apply {{self room cmd} {
                if {[catch {$self EndJoinResult $room $cmd disconnected} err]} {
                    jlog debug "muc: a hidden join's caller: $err"
                }
            }} $self $room $JoinResults($room)]
        }
        array unset JoinResults *
        array unset Hidden *
    }

    # Drops a room's state. A join still pending on it is answered first
    # (its callers named their reason already; this is the last resort,
    # so no path out of a room leaves a host's token unanswered).
    method CleanupRoom {roomJid} {
        $self NotePastStay $roomJid
        $muc FailJoin $roomJid "The join was given up"
        $muc Abandon $roomJid
        $muc CancelJoinTimer $roomJid
        $self Unmade $roomJid
        unset -nocomplain JoinResults($roomJid)
        $muc StayForgotten $roomJid
        $muc FollowedAgain $roomJid
    }

    # A stay of ours in $roomJid (joined, not hidden) is ending: its nick
    # and password kept (PastStay).
    method NotePastStay {roomJid} {
        if {![$self Has $roomJid]
                || [info exists Hidden($roomJid)]} return
        if {[array size PastStay] >= 1024} { array unset PastStay * }
        set PastStay($roomJid) [list [$self NickIn $roomJid] [$muc PasswordOf $roomJid] [$muc VouchedId $roomJid]]
    }

    # {nick password occupant-id} of the last one, "" for none.
    method PastStayOf {roomJid} {
        if {[info exists PastStay($roomJid)]} { return $PastStay($roomJid) }
    }

    # {nick occupant-id} we had in a room we are not in now, or, never in it in
    # this process, the nick we would join under and no id.
    method LastIdentity {roomJid} {
        if {[info exists PastStay($roomJid)]} {
            return [list [lindex $PastStay($roomJid) 0] [lindex $PastStay($roomJid) 2]]
        }
        set nick ""
        catch {set nick [dict get [$client bookmarks Row $roomJid] nick]}
        if {$nick eq ""} { catch {set nick [$client bookmarks default_nick]} }
        list $nick ""
    }
}

namespace eval ::tacky_muc_stay { namespace path [list ::tacky_muc {*}[namespace path]] }
