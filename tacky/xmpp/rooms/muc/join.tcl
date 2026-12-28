if 0 {
    tacky_muc_joins - a join, from its asking to the room's answer, and the
    leave: the room module's part `joins`.

    `join` answers its caller once, whatever ends the join. The room is asked
    what it is before the presence goes; a join of our own making
    (JoinIfExists) waits for that answer and does not make a room that is not
    there. A room has JoinTimeoutMs on a live link to answer, is asked twice,
    and is then left. A refusal of the nick is tried once under the nick
    reserved for us there (XEP-0045 7.12).

    A room answers a join late, or answers the one before: the ids of our
    presences tell them apart, those of joins given up are kept (Abandon), and
    a room that has us by one of them is left.

    The face, beside join, JoinIfExists, JoinHidden and leave:
      OnSelfPresence, OnPresenceError   the room's answers
      EarlierStayOver, AbandonedJoinAnswered   those that come late
      IsJoining ROOM          the join's clock is on
      Unsent ROOM             nothing was written to the room yet
      HoldJoin, ResumeJoin    a CAPTCHA before the user holds the clock
      SetJoinClock CLOCK      live, offline or held
      ArmJoinTimer, CancelJoinTimer, SendJoinPresence ROOM
      FailJoin, AnswerJoin    its callers are answered
      JoinAlso, JoinsAsked    one more of them; the rooms that have any
      JoinBegin, JoinEnd, Abandon, TakeJoinBack   for the stay's own steps
      JoinCarried, JoinsForget, JoinsOver, WroteLive   another stream
      PasswordOf, StrayOf ROOM
}

tacky::type tacky_muc_joins {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> the join it was entered by: clock and until (the same), joinIds
    # (its presences' ids), stray (the nick a join given up left us in),
    # retried, existing (JoinIfExists), enter {password history}, wroteLive,
    # reservedTried.
    variable Joins -array {}
    # roomJid -> the {command onerror} pairs of a pending join, one per
    # `join` asked of the room while it was pending; answered together,
    # once, by AnswerJoin (never left unanswered: a host awaiting the
    # token would hang on it, since nothing times a request out).
    variable JoinCallbacks -array {}
    # The clock a pending join's wait runs on, as iq.tcl's requests' do
    # (`iq live`): live while a stream is up, when the room has
    # JoinTimeoutMs to answer; offline while the link is down and being
    # brought back (conn <State> waiting, offline, connecting and the
    # rest), when the join waits for a session, not for the room, as long
    # as a request does (iq -offline-timeout) -- a join asked then is only
    # in the session's queue, and one asked before went down with the
    # link, its answer (or its rewrite on a fresh stream, OnFreshStream)
    # still to come; held while the host has suspended the session (conn
    # suspend), when no clock runs. Every move re-arms each pending join
    # from scratch: the room gets its full time once the stream is back.
    variable JoinClock live
    # Numbers each join presence's id (Rooms joinIds): a refusal carrying
    # another id answers some other presence of ours, not the join. Counted
    # on from the clock: a client that takes over a stream (an unlock) hears
    # what the room answered the joins of the one before it, and counting
    # from 1 again took that for the answer to its own.
    variable JoinIdSeq 0
    # The ids of the joins given up on this stream without a leave of ours
    # (superseded, refused, the room's state dropped), by room: a room that
    # answers one of them late has us, and is left (AbandonedJoinAnswered).
    variable Abandoned -array {}
    # Set by JoinHidden for the `join` it makes, which takes it.
    variable JoiningHidden 0
    # Set by JoinIfExists for the `join` it makes, which takes it: the
    # presence waits for the room's disco#info, and a room that says it does
    # not exist is not joined.
    variable JoiningExisting 0
    # XEP-0045 §7.12: room -> our reserved nick there ("" for none), as the
    # room answered disco#info node x-roomuser-item this session, and the
    # rooms asked (ReservedAsked) so a session asks each room once.
    variable ReservedNick -array {}
    variable ReservedAsked -array {}
    # A MUC service whose rooms have no x-roomuser-item node (ejabberd
    # answers "Invalid node name", item-not-found, for a room that exists):
    # service -> 1, and its rooms are not asked again for the client's
    # life. A room's
    # refusal counts once the room is known to exist -- its disco#info
    # answered -- since a room that is not there refuses the node too:
    # ReservedRefused holds the refusals of this session until then.
    variable ReservedNoNode -array {}
    variable ReservedRefused -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
        set JoinIdSeq [tacky::clock microseconds]
    }

    # Another stream: what the rooms said of joins and nicks on the one before
    # holds no more.
    method JoinsForget {} {
        array unset Abandoned *
        array unset ReservedNick *
        array unset ReservedAsked *
        array unset ReservedRefused *
    }

    # The stream is gone: nothing is asked of a room any more. (The ids of
    # joins given up go here, after the callers were answered; they are the
    # gone stream's, and nothing reads them in between.)
    method JoinsOver {} {
        $self JoinsForget
        array unset JoinCallbacks *
    }

    # The rooms whose join has callers waiting.
    method JoinsAsked {} { array names JoinCallbacks }

    # One more waits for the join that is out.
    method JoinAlso {roomJid command onerror} {
        lappend JoinCallbacks($roomJid) [list $command $onerror]
    }

    # A join's record is made; it is gone.
    method JoinBegin {roomJid existing} {
        set Joins($roomJid) [dict create until "" joinIds {} retried 0 stray "" existing $existing]
    }

    method JoinEnd {roomJid} { unset -nocomplain Joins($roomJid) }

    # A pending join goes on to another stream: what it saw of a stay of ours,
    # and a challenge's time, were the old one's.
    method JoinCarried {roomJid} {
        dict set Joins($roomJid) stray ""
        dict set Joins($roomJid) until ""
    }

    # The join's presence went out on a stream that was up.
    method WroteLive {roomJid} { dict getdef $Joins($roomJid) wroteLive 0 }

    # The nick of a stay of ours a join given up left us in, "" for none.
    method StrayOf {roomJid} { dict get $Joins($roomJid) stray }

    # The password the join was made with.
    method PasswordOf {roomJid} { lindex [dict getdef $Joins($roomJid) enter {}] 0 }

    # The join's clock is on: its callers have had no answer. Not Pending:
    # the clock stops as they are answered, and the entry stands a while
    # longer (bookmarks' NotWanted, asked from inside a refusal, must hear 0).
    method IsJoining {roomJid} {
        set roomJid [jid norm $roomJid]
        expr {[info exists Joins($roomJid)] && [dict exists $Joins($roomJid) clock]}
    }

    # Nothing of the join has been written to the room. (True within `join`
    # too, from Begin to the presence: no answer comes in between.)
    method Unsent {roomJid} { expr {![llength [dict get $Joins($roomJid) joinIds]]} }

    method TakeJoinBack {roomJid nick} {
        $client write [j presence -to $roomJid/$nick -type unavailable -id ml[incr JoinIdSeq]]
        dict set Joins($roomJid) joinIds {}
    }

    # =====================================================================
    # Joining / Leaving
    # =====================================================================

    # join answers -command with {jid nick} once the room takes us in, and
    # -onerror with the refusal's text -- or after JoinTimeoutMs without an
    # answer, when the join is given up (an unavailable presence, in case
    # the room is only slow) and <Error> says remote-server-timeout. Every
    # join is answered exactly once, whatever ends it: the room destroyed,
    # the server putting us out, a leave we asked for, a disconnect, all
    # before the room's presence for us, each answer -onerror with its
    # reason. A join asked again while the first is pending joins it when
    # it asks for the same nick (the presence goes out again and both are
    # answered together); as another nick it supersedes the first, whose
    # -onerror says so.
    method join {args} {
        # Taken at once: a join made from inside this one, by an answer's or
        # an event's listener, is its own.
        lassign [list $JoiningHidden $JoiningExisting] hidden existing
        set JoiningHidden 0
        set JoiningExisting 0
        array set opts {-nick "" -password "" -history {} -command "" -onerror ""}
        array set opts $args
        # An anonymous account's nick (account add -nick)
        # is every join's when the host names none.
        if {$opts(-nick) eq "" && ![catch {$client cget -nick} n]} { set opts(-nick) $n }
        set opts(-onerror) [tacky_onerror $client muc join $opts(-command) $opts(-onerror)]
        set opts(-jid) [jid norm $opts(-jid)]
        set fromLost 0
        if {$opts(-history) eq "" && ([$self ArchiveRead $opts(-jid)]
                || [$self ArchivesNow $opts(-jid)] || [$self LostSince $opts(-jid)] ne "")} {
            set opts(-history) [$self ReadRoomHistory $opts(-jid)]
            set fromLost [dict exists $opts(-history) seconds]
        }
        set historyAttrs [$self HistoryAttrs $opts(-history)]
        # Not thrown: bookmarks joins every autojoin room in one loop, and
        # one bad row must not keep the others out.
        # Our nick is ours to write: held to PRECIS (::jid::NickWhy: after
        # resourceprep's mapping to nothing), as what we receive is not.
        if {$opts(-nick) eq "" || ![jid valid $opts(-jid)/$opts(-nick)]
                || [::jid::NickWhy $opts(-jid) $opts(-nick)] ne ""} {
            jlog warn "muc join: \"$opts(-nick)\" is no nick for $opts(-jid)"
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) "Invalid nickname"
            }
            $muc emit muc <Error> -jid $opts(-jid) -error jid-malformed -stanza ""
            return
        }

        # A room that is not entered as rooms are: refused as not implemented.
        set why [$client ask of unjoinable $opts(-jid)]
        if {$why ne ""} {
            jlog inform "muc join: $opts(-jid) is not joined as a room: [string map {\n { }} $why]"
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) $why }
            # feature-not-implemented, not not-acceptable: no nick helps.
            $muc emit muc <Error> -jid $opts(-jid) -error feature-not-implemented -stanza ""
            return
        }

        # A roster contact is no room (a `muc join` on a contact's bare JID by
        # mistake would make the contact a room for the session, its messages
        # filed under a full-JID chat): refused unless it is bookmarked as
        # one, or a room we are in or joining already. One not in the roster
        # is caught by its disco#info (OnRoomInfo, NotARoom).
        if {!$hidden && ![info exists Joins($opts(-jid))]
                && [$muc IsContactNotRoom $opts(-jid)]} {
            jlog warn "muc join: $opts(-jid) is a contact in the roster, not a room; not joined"
            if {$opts(-onerror) ne ""} {
                {*}$opts(-onerror) "This is a contact, not a group chat"
            }
            $muc emit muc <Error> -jid $opts(-jid) -error not-acceptable -stanza ""
            return
        }

        # A hidden join never takes over a room we are in or joining as
        # ourselves: it would drop the room's messages, and its leave
        # would take us out of the room.
        if {$hidden && [info exists Joins($opts(-jid))]
                && ![$muc MarkedHidden $opts(-jid)]} {
            error "muc JoinHidden: $opts(-jid) is a room we are in or joining"
        }

        # A room we are in already. Under the same nick there
        # is nothing to ask: a second join would make the room resend every
        # occupant (XEP-0045 7.2: a resynchronisation) and the host hear
        # <Joined> twice; the join is answered as done. Under another nick
        # it is a nick change, answered once the room has us under the new
        # one, or refused with the room's refusal of it. Only for a room we
        # joined on this stream: one still marked joined from a stream gone
        # (a fresh one's LeaveStale has not run yet) is not one we are in,
        # and is joined as any other.
        if {[$muc In $opts(-jid)]
                && ![$muc MarkedHidden $opts(-jid)]} {
            set cur [$muc NickIn $opts(-jid)]
            # (eq: under another form of it the room is asked, and says)
            if {$opts(-nick) eq $cur} {
                if {$opts(-command) ne ""} {
                    tacky::clock after 0 [list {*}$opts(-command) [dict create jid $opts(-jid) nick $cur]]
                }
                return
            }
            if {$opts(-command) ne "" || $opts(-onerror) ne ""} {
                lappend JoinCallbacks($opts(-jid)) [list $opts(-command) $opts(-onerror)]
            }
            $muc nick -jid $opts(-jid) -nick $opts(-nick)
            return
        }

        $muc Again $opts(-jid) $opts(-nick)
        # The caller of a hidden join this one takes the place of.
        set waiting [$muc TakeJoinResult $opts(-jid)]
        $muc Begin $opts(-jid) $opts(-nick) $hidden $existing

        if {$opts(-command) ne "" || $opts(-onerror) ne ""} {
            lappend JoinCallbacks($opts(-jid)) \
                [list $opts(-command) $opts(-onerror)]
        }
        # XEP-0045 §7.12: our reserved nick in the room is asked before we
        # enter it (once a session), beside the disco#info, so it costs the
        # join no round trip; a refusal of the join's nick is tried once
        # more under it (OnPresenceError). A hidden room is our own.
        if {!$hidden} { $self AskReservedNick $opts(-jid) }

        # The room's disco#info before the presence, so the answer is in
        # before the room's first message: what it vouches for (XEP-0421
        # occupant ids) decides how those are read. A room this join
        # creates answers item-not-found; it is asked again once in.
        $muc FetchRoomInfo $opts(-jid)

        dict set Joins($opts(-jid)) enter [list $opts(-password) $historyAttrs]
        if {$fromLost} { catch {$client message LostAsked $opts(-jid)?join} }
        if {$existing && [$muc InfoIsOut $opts(-jid)]} {
            # JoinIfExists: the presence goes out on the disco#info's
            # answer (OnRoomInfo), unless the room is not there.
            $muc Move $opts(-jid) asking
            $self ArmJoinTimer $opts(-jid)
        } else {
            $self ArmJoinTimer $opts(-jid)
            $self SendJoinPresence $opts(-jid)
        }
        $muc emit muc <Joining> -jid $opts(-jid)
        # Lines that waited in the stay this join replaced.
        $muc AskWaitersAgain $opts(-jid)
        $muc EndJoinResult $opts(-jid) $waiting superseded
    }

    # A join made by the library itself, not asked by the user: bookmarks'
    # autojoin at sign-in, its rejoin after a fresh stream or a removal, an
    # autojoin another device turned on. Its presence waits for the room's
    # disco#info (the one every join asks), and a room that answers
    # item-not-found or gone is not joined: a join presence to a room that
    # does not exist creates it, so a destroyed room with a bookmark left
    # behind would come back, empty and with the server's defaults, on every
    # sign-in. The join is answered as
    # failed, <Gone> and <Error> say why, and the bookmark is left as it is.
    # Any other answer (the room there, a timeout, a server that does not
    # answer disco#info) joins, and is taken back should the room be made
    # by it all the same (201: JoinMadeRoom). `join` itself, the user's,
    # still creates a room that is not there: that is how rooms are made.
    method JoinIfExists {args} {
        set JoiningExisting 1
        try {
            $self join {*}$args
        } finally {
            set JoiningExisting 0
        }
    }

    # JoinIfExists' room answered that it does not exist: no presence.
    method JoinGone {roomJid stanza} {
        set condition [dict get [stanza_error $stanza] condition]
        jlog inform "$roomJid: not joined, the room does not exist (disco#info $condition)"
        $muc Ends $roomJid gone -text "The room does not exist" -error $condition -stanza $stanza
    }

    # A join of the library's own (JoinIfExists) not taken yet, of a room
    # that goes with one the user is leaving by now (a MUX room's channel):
    # its presence behind the <leave/> would make us a member again. It ends
    # as one left; whoever knows of the leave joins the room anew should we
    # stay. 1 when it ended.
    method LeftBehind {roomJid} {
        if {![dict get $Joins($roomJid) existing] || ![$client ask of beingLeft $roomJid]} { return 0 }
        jlog inform "$roomJid: what it belongs to is being left; the join is not sent"
        $muc EndLeftJoin $roomJid
        return 1
    }

    # Whether anything says that a room we joined as existing was there
    # before our presence: its disco#info answered, or somebody (another
    # session of ours too) was in it. Openfire says 201 to whoever joins a
    # room not configured yet, and giving that up destroys it: the room our
    # other device had made a moment before (its bookmark came first).
    method RoomWasThere {roomJid} {
        expr {[dict get [$muc InfoOf $roomJid] fetched] || [dict size [$muc OccupantsOf $roomJid]] > 0}
    }

    # JoinIfExists' presence made the room (201): its disco#info did not
    # say that it was not there (no answer, a service still starting). The
    # room is given up as XEP-0045 10.1.3 has it, its first configuration
    # cancelled and we out of it, and told as one that does not exist.
    method JoinMadeRoom {roomJid nick stanza} {
        jlog inform "$roomJid: the join of a room thought to exist made it; given up"
        $muc Ends $roomJid made -nick $nick -text "The room does not exist" \
            -error item-not-found -stanza $stanza
    }

    # The join's presence, under the room's nick as Rooms has it, with the
    # password and <history/> the join asked (Rooms enter).
    method SendJoinPresence {roomJid} {
        set nick [$muc NickIn $roomJid]
        dict set Joins($roomJid) wroteLive \
            [expr {[catch {$client conn connected_since} since] == 0 && $since != 0}]
        lassign [dict get $Joins($roomJid) enter] password historyAttrs
        # Build <x xmlns='muc'> with optional children
        set mucChildren {}
        if {$password ne ""} {
            lappend mucChildren password $password
        }

        set id mj[incr JoinIdSeq]
        dict lappend Joins($roomJid) joinIds $id
        # What our presence carries (the header), but a module's extension:
        # those wait until we are in.
        set own [$muc OwnChildren $roomJid 0]
        $muc OwnWent $roomJid $own
        # An anonymous account says it is a guest, for a MUX channel joined
        # as a MUC room (mux-0.md 8.1); another room
        # ignores the element.
        set guest_ ""
        catch {set guest_ [$client GuestMark]}
        $client write [j presence -to $roomJid/$nick -id $id {
            foreach child_ $own { j #as-is $child_ }
            if {$guest_ ne ""} { j #as-is $guest_ }
            j x -ns http://jabber.org/protocol/muc {
                if {$mucChildren ne ""} {
                    foreach {ctag cval} $mucChildren {
                        j $ctag -body $cval
                    }
                }
                if {$historyAttrs ne ""} {
                    j history {*}$historyAttrs
                }
                set mav_ [$muc MavRequest $roomJid]
                if {$mav_ ne ""} { j #as-is $mav_ }
            }
        }]
    }

    # Ask the room for our reserved nick (XEP-0045 §7.12), once a session.
    method AskReservedNick {roomJid} {
        if {[info exists ReservedAsked($roomJid)]} return
        set ReservedAsked($roomJid) 1
        if {[info exists ReservedNoNode([jid domain $roomJid])]} {
            set ReservedNick($roomJid) ""
            return
        }
        $muc AskInfo $roomJid [mymethod OnReservedNickAnswer $roomJid [$muc Stream]] x-roomuser-item
    }

    # The room's answer: the name of its identity, "" for none or an error.
    # One of an earlier stream is not this session's.
    method OnReservedNickAnswer {roomJid serial stanza} {
        if {$serial != [$muc Stream]} return
        set nick ""
        if {[xsearch $stanza -get @type] eq "result"} {
            set nick [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
                identity -get @name]
            if {$nick ne "" && ![jid valid $roomJid/$nick]} { set nick "" }
        } elseif {[dict get [stanza_error $stanza] condition] in
                {item-not-found feature-not-implemented service-unavailable}} {
            set ReservedRefused($roomJid) 1
            $self ReservedNodeGone $roomJid
        }
        set ReservedNick($roomJid) $nick
    }

    # The room refused the x-roomuser-item node this session and is known
    # to exist (its disco#info answered): its service has no such node.
    # Called by both answers, whichever comes last.
    method ReservedNodeGone {roomJid} {
        if {![info exists ReservedRefused($roomJid)]} return
        if {![info exists Joins($roomJid)]
                || ![dict get [$muc InfoOf $roomJid] fetched]} return
        unset ReservedRefused($roomJid)
        set service [jid domain $roomJid]
        if {[info exists ReservedNoNode($service)]} return
        set ReservedNoNode($service) 1
        jlog debug "$service: its rooms have no reserved-nick node; not asked again"
    }

    # A join refused with its nick (conflict: someone else's, or not-acceptable:
    # a room that locks nicks down, §7.12) is tried once more under our
    # reserved nick there, when the room named one and it is another. 1 when
    # the join went again.
    method RetryUnderReservedNick {roomJid condition} {
        if {$condition ni {conflict not-acceptable}} { return 0 }
        set reserved [if {[info exists ReservedNick($roomJid)]} {string cat $ReservedNick($roomJid)}]
        # (the nick as it was sent and refused, to the letter)
        if {$reserved eq "" || [dict getdef $Joins($roomJid) reservedTried 0]
                || [$muc NickIn $roomJid] eq $reserved} { return 0 }
        if {[$self LeftBehind $roomJid]} { return 1 }
        jlog inform "$roomJid: the join's nick was refused ($condition);\
            entering under our reserved nick"
        dict set Joins($roomJid) reservedTried 1
        $muc NickIs $roomJid $reserved
        $self SendJoinPresence $roomJid
        return 1
    }

    # Whether the room's archive has been read here: the store holds a row
    # of the room under the room's own id (a MAM result's, a stanza-id).
    # Such a room's join asks for no history unless the host asks for some
    # (XEP-0313 §6.2: a client reading the archive requests none): the
    # catch-up fetches what the absence missed from the room's archive by
    # id (message.tcl DoMucCatchup), and the history the room replays
    # otherwise -- 20 messages by default, the same ones at every join, up
    # to 50 KB each in a room whose messages carry an OMEMO header for 139
    # devices -- is what the archive page brings again. A room not read yet keeps the history: its first join's
    # page stores it, and a room whose messages no archive holds is told
    # only this way.
    # The history a join of a room read from its archive asks for
    # (ArchiveRead): none while the room says it still keeps the archive
    # (ArchivesNow), which the catch-up then reads; else the span since
    # its newest stored row, less RoomHistoryMarginS for the two clocks
    # (XEP-0045 §7.2.13, `seconds`: counted on the room's own clock from
    # now, so ours only measures the absence). A room whose owner turned
    # archiving off, or whose archive was never said to be there, would
    # keep nothing of an absence with no history asked.
    method ReadRoomHistory {roomJid} {
        if {[$self ArchivesNow $roomJid]} { return {maxstanzas 0} }
        set newest ""
        catch {set newest [$client message messagestore maxTimestamp $roomJid?join]}
        # (With nothing stored the room's default has all that was missed, and
        # what is lost stays to be asked for by the join after it.)
        if {![string is wide -strict $newest]} { return {} }
        # What the store failed to keep lies above this (message LostStart).
        set lost [$self LostSince $roomJid]
        if {$lost ne "" && $lost < $newest} { set newest $lost }
        set gone [expr {max(([tacky::clock microseconds] - $newest) / 1000000, 0)}]
        return [list seconds [expr {$gone + $::tacky_muc::RoomHistoryMarginS}]]
    }

    # Above when the room has lines the store failed to keep, us, or "".
    method LostSince {roomJid} {
        set lost ""
        catch {set lost [lindex [$client message LostStart $roomJid?join] 2]}
        if {[string is wide -strict $lost]} { return $lost }
        return ""
    }

    # Whether the room says it keeps an archive (urn:xmpp:mam:2): its
    # disco#info of this connection, else what it said last time it
    # answered (KeptFeatures). 0 for a room that never said: its rows
    # kept from before urn:xmpp:mam:2 was among the remembered features
    # cannot tell.
    # A room that says so is joined with no history even before its
    # archive was read here: Prosody stamps a join's history to the
    # second and its archive to the microsecond, so the two together would
    # file the same rows twice at two precisions
    # (integration/test_tier_keep.tcl on Prosody).
    method ArchivesNow {roomJid} {
        set info [$muc InfoOf $roomJid]
        if {[dict get $info fetched]} { return [expr {"urn:xmpp:mam:2" in [dict get $info features]}] }
        expr {"urn:xmpp:mam:2" in [$muc KeptFeatures $roomJid]}
    }

    method ArchiveRead {roomJid} {
        if {[catch {$client message messagestore newestArchived $roomJid?join} newest]} {
            return 0
        }
        expr {$newest ne ""}
    }

    # -history's {maxstanzas maxchars seconds since} as <history/>
    # attributes. The keys become XML attribute names, so only these four
    # are accepted, each with a value of its kind.
    method HistoryAttrs {history} {
        if {[catch {dict size $history}]} {
            error "muc join: -history is not an object"
        }
        set attrs {}
        dict for {k v} $history {
            switch -- $k {
                maxstanzas - maxchars - seconds {
                    if {![string is entier -strict $v] || $v < 0} {
                        error "muc join: history $k must be a count, not \"$v\""
                    }
                    lappend attrs -$k [expr {entier($v)}]
                }
                since {
                    if {![regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$} $v]} {
                        error "muc join: history since must be an XEP-0082 date and time, not \"$v\""
                    }
                    lappend attrs -since $v
                }
                default {
                    error "muc join: history has no field \"$k\""
                }
            }
        }
        return $attrs
    }

    # The join's clock is off (IsJoining): it was answered, one way or another.
    method CancelJoinTimer {roomJid} {
        if {![info exists Joins($roomJid)] || ![dict exists $Joins($roomJid) clock]} return
        tacky::clock after cancel [lindex [dict get $Joins($roomJid) clock] 0]
        dict unset Joins($roomJid) clock
        dict set Joins($roomJid) until ""
    }

    # (Re)arm a pending join's timer from now, for what the join's clock
    # gives (JoinClock): JoinTimeoutMs live, iq's -offline-timeout offline,
    # no timer held; longer where a CAPTCHA holds it longer (HoldJoin). A
    # JoinIfExists join whose presence still waits for the room's disco#info (Unsent) has no
    # timer either: the clock covers the join once its presence is written
    # or queued (OnRoomInfo arms it then), and the disco#info is timed by
    # iq's own clock, whose timeout answer sends the presence.
    method ArmJoinTimer {roomJid} {
        if {[dict exists $Joins($roomJid) clock]} {
            tacky::clock after cancel [lindex [dict get $Joins($roomJid) clock] 0]
        }
        dict set Joins($roomJid) clock {}
        if {$JoinClock eq "held" || [$muc StateOf $roomJid] eq "asking"
                || [$muc StateOf $roomJid] eq "withdrawing" && [$self Unsent $roomJid]} return
        set ms $::tacky_muc::JoinTimeoutMs
        if {$JoinClock eq "offline"
                && [catch {$client iq cget -offline-timeout} ms]} {
            set ms 120000
        }
        set until [dict get $Joins($roomJid) until]
        if {$until ne ""} { set ms [expr {max($ms, $until - [tacky::clock milliseconds])}] }
        $self SetJoinTimer $roomJid $ms [$self Mono] $ms
    }

    # Due in $left, of the $ms it was armed for $at.
    method SetJoinTimer {roomJid left at ms} {
        dict set Joins($roomJid) clock [list \
            [tacky::clock after $left [mymethod JoinTimedOut $roomJid]] $at $ms]
    }

    method Mono {} {
        if {[catch {{*}$::tacky_muc::MonoCmd} now]} { return [tacky::clock milliseconds] }
        return $now
    }

    # The join's clock moves (JoinClock), and every pending join is armed
    # again on the new one.
    method SetJoinClock {clock} {
        if {$clock eq $JoinClock} return
        set JoinClock $clock
        foreach roomJid [array names Joins] {
            if {[$self IsJoining $roomJid]} { $self ArmJoinTimer $roomJid }
        }
    }

    # conn <State>: the link went (offline clock) or the host suspended
    # the session (held). A stream up again is live at its <Ready> or
    # <Resumed>, not at `connected`, which comes just before them.
    method OnConnState {args} {
        if {[dict getdef $args -state ""] ni {"" connected}} { $muc Gap 1 }
        switch -- [dict getdef $args -state ""] {
            suspended { $self SetJoinClock held }
            waiting - offline - connecting - authenticating - binding {
                $self SetJoinClock offline
            }
        }
    }

    # A XEP-0158 CAPTCHA from a room we are joining holds the join until
    # the user answers (captcha.tcl): its timer is put off to $ms (the
    # challenge's own lifetime) rather than giving the join up at
    # JoinTimeoutMs while the user is still reading the image.
    method HoldJoin {roomJid ms} {
        if {![$self IsJoining $roomJid]} return
        jlog debug "$roomJid: the join waits on a CAPTCHA"
        dict set Joins($roomJid) until [expr {[tacky::clock milliseconds] + $ms}]
        $self ArmJoinTimer $roomJid
    }

    # The challenge was answered or dropped: the join waits the usual
    # time for the room again.
    method ResumeJoin {roomJid} {
        if {![$self IsJoining $roomJid]} return
        dict set Joins($roomJid) until ""
        $self ArmJoinTimer $roomJid
    }

    # The room never answered the join: tell the caller and the listeners
    # (bookmarks shows "Room server unreachable"), and take the request
    # back, so a room that was only slow does not keep us as a ghost.
    method JoinTimedOut {roomJid} {
        # Due on the wall clock, not on the running one: the machine slept
        # (MonoCmd). What is left is waited out, the stream having had its
        # turn to hand over what came meanwhile.
        lassign [dict get $Joins($roomJid) clock] - at ms
        if {$at ne ""} {
            set ran [expr {[$self Mono] - $at}]
            if {$ran >= 0 && $ran < $ms - $::tacky_muc::JoinSleptSlackMs} {
                jlog debug "$roomJid: the join's wait is due on the wall clock\
                    after [expr {$ran / 1000}] s of running time (the machine\
                    slept); [expr {($ms - $ran) / 1000}] s left"
                $self SetJoinTimer $roomJid [expr {$ms - $ran}] $at $ms
                return
            }
        }
        $self CancelJoinTimer $roomJid
        if {![$muc Pending $roomJid]} return
        # Left before the room answered: a room that never had us does not
        # echo the leave (XEP-0045: it ignores an unavailable from a
        # non-occupant), so the join's wait is what ends it, as the echo
        # would have (EndLeftJoin), never with the join asked again (since
        # 1.2.10).
        if {[$muc Leaving $roomJid]} {
            jlog inform "$roomJid: left while joining, and no answer to either; done"
            $muc EndLeftJoin $roomJid
            return
        }
        # Asked once more before giving up: a room may drop a
        # join outright -- ejabberd's temporary room, its last occupant just
        # gone, loses one queued for it (the rigs, test_muc_server_joins) --
        # and a join presence repeated is at worst a resynchronisation.
        if {![dict get $Joins($roomJid) retried]} {
            if {[$self LeftBehind $roomJid]} return
            jlog inform "$roomJid: no answer to the join ($JoinClock clock); asking again"
            dict set Joins($roomJid) retried 1
            $self SendJoinPresence $roomJid
            $self ArmJoinTimer $roomJid
            return
        }
        jlog inform "$roomJid: no answer to the join ($JoinClock clock)"
        # The leave takes back whichever of our joins the room has.
        dict set Joins($roomJid) stray ""
        $muc Ends $roomJid timeout -nick [$muc NickIn $roomJid] -text "The room did not answer" \
            -error remote-server-timeout -answer remote-server-timeout
    }

    # Answer a pending join's -onerror, once.
    method FailJoin {roomJid text} {
        $self CancelJoinTimer $roomJid
        $self AnswerJoin $roomJid 1 $text
        $muc WaitersFail $roomJid $text
    }

    # Answer every callback of a pending join, once: -onerror with $value
    # as the text, or (`failed` 0) -command with it as the result. The
    # callbacks are taken off the room before any is called, so one that
    # joins or leaves the room again from inside its answer cannot be
    # answered twice.
    method AnswerJoin {roomJid failed value} {
        if {![info exists JoinCallbacks($roomJid)]} return
        set pairs $JoinCallbacks($roomJid)
        unset JoinCallbacks($roomJid)
        foreach pair $pairs {
            lassign $pair cmd onerror
            if {$failed} {
                if {$onerror ne ""} { {*}$onerror $value }
            } elseif {$cmd ne ""} {
                {*}$cmd $value
            }
        }
    }

    method leave {args} {
        array set opts {-status ""}
        array set opts $args
        set opts(-jid) [jid norm $opts(-jid)]

        if {![info exists Joins($opts(-jid))]} {
            # Out of it already, and not to go back by itself (bookmarks).
            catch {$client bookmarks NotWanted $opts(-jid)}
            return
        }
        set nick [$muc NickIn $opts(-jid)]
        # The room's unavailable echo is identical whether we left or were
        # put out, so record that we asked.
        if {![$muc Leaving $opts(-jid)]} {
            $muc Move $opts(-jid) [if {[$muc Has $opts(-jid)]} {string cat leaving} else {string cat withdrawing}]
        }
        # Inside the library only: what waits on the join (a proof of work
        # captcha.tcl solves for it) stops now, not at the room's echo.
        $client bus publish muc:<Leaving> -jid $opts(-jid)

        # The room's echo carries this id (Prosody 13, ejabberd 26.09): one
        # come late does not end a join asked since (OnUnavailable).
        set lid ml[incr JoinIdSeq]
        if {$opts(-status) ne ""} {
            $client write [j presence -to $opts(-jid)/$nick -type unavailable -id $lid {
                j status -body $opts(-status)
            }]
        } else {
            $client write [j presence -to $opts(-jid)/$nick -type unavailable -id $lid]
        }
    }

    # =====================================================================
    # Rooms of tacky's own (JoinHidden, CreateRoom, FindService)
    # =====================================================================

    method JoinHidden {args} {
        array set opts {-command ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        set before [if {[info exists Joins($room)]} {$muc SerialOf $room}]
        set JoiningHidden 1
        try {
            $self join {*}[dict remove $args -command]
        } on error {err} {
            jlog warn $err
            if {$opts(-command) ne ""} {
                {*}$opts(-command) [dict create error conflict]
            }
            return
        } finally {
            set JoiningHidden 0
        }
        # (refused before it was made, it leaves the one that is out alone)
        if {[info exists Joins($room)] && [$muc SerialOf $room] ne $before
                && $opts(-command) ne ""} {
            $muc HiddenCaller $room $opts(-command)
        } elseif {$opts(-command) ne ""} {
            {*}$opts(-command) [dict create error jid-malformed]
        }
    }

    method OnPresenceError {roomJid nick stanza} {
        set errorType [dict get [stanza_error $stanza] condition]

        # A refusal of an earlier nick, whose join a join under another
        # nick superseded (and answered), is not the pending join's: that
        # one stands, and its self-presence finds the room tracked. The
        # room answers from the nick as its server writes it (SameNick).
        if {$nick ne "" && [$muc Pending $roomJid]
                && ![SameNick $nick [$muc NickIn $roomJid]]} {
            jlog debug "$roomJid: a refusal of the superseded nick $nick dropped"
            return
        }

        # A refusal of some other presence of ours, not the join's (since
        # 1.2.8): the join presence has an id of its own, which the room's
        # refusal of it carries.
        set eid [xsearch $stanza -get @id]
        if {$eid ne "" && [$muc Pending $roomJid]
                && [llength [dict get $Joins($roomJid) joinIds]]
                && $eid ni [dict get $Joins($roomJid) joinIds]} {
            jlog debug "$roomJid: a refusal ($errorType) of a presence that is not the join's; the join stands"
            return
        }

        # Our nick refused as unreadable (since 1.3.8): the server's answer
        # to the join presence, or to a nick change, is bad-request or
        # jid-malformed. ejabberd's stringprep knows Unicode 3.2 alone, so
        # a nick with a later emoji ("🪚") makes the presence's `to`
        # undecodable and its c2s answers bad-request ("Bad value of
        # attribute 'to' ..."); Prosody says jid-malformed ("Nickname must
        # pass strict validation"). Told as nick-not-accepted, its text
        # nick_not_accepted, the server's answer still in -stanza; the
        # nick is never altered to get in.
        if {$errorType in {bad-request jid-malformed} && [info exists Joins($roomJid)]
                && ([$muc Pending $roomJid]
                    || ($nick ne "" && [SameNick $nick [$muc NickTo $roomJid]]))} {
            jlog inform "$roomJid: the server does not accept the nick \"$nick\"\
                ($errorType: [dict get [stanza_error $stanza] text])"
            set errorType nick-not-accepted
        }

        # A MUX channel with no XEP-0045 face (mux-0 7.1, an MLS channel of
        # a 1.3 beta) we did not know as one yet (a fresh device, its
        # bookmark's autojoin): the service refuses the join not-acceptable
        # with its <requires/>. Not a nick to retry nor a refusal the host
        # would read as one: the join is dropped and said as not
        # implemented.
        if {[$muc Pending $roomJid]
                && [$self RequiresRefusal $stanza]} {
            jlog inform "muc: $roomJid refused the join as a channel with requirements; not joined"
            $muc Ends $roomJid requires -text "A channel this client cannot join" \
                -answer $errorType -error feature-not-implemented
            return
        }

        # A room we think we are in answering a presence of ours
        # item-not-found may not have us: Prosody 13 says so to a
        # non-occupant ("You are not currently connected to this chat"),
        # ejabberd for a room that is not running. But one such answer is
        # not proof -- MongooseIM under load answers a presence of an
        # occupant so now and then, and dropping the room then sent a
        # call's invite to it as a chat message -- so the room is asked
        # with a self-ping first (XEP-0410), whose answer decides as it
        # does for an idle room's (OnSelfPingResult): not-acceptable, or
        # item-not-found from a room that is gone, puts us out (an
        # involuntary <Left>; bookmarks rejoins an autojoin room); a pong
        # keeps us in. A `join` waiting on a nick change fails with it
        # at once, its nick change settled.
        if {$errorType eq "item-not-found" && [$muc Has $roomJid]} {
            jlog inform "$roomJid: the room answered a presence of ours item-not-found; asking it with a self-ping"
            $self AnswerJoin $roomJid 1 "The room does not have us"
            if {[info exists Joins($roomJid)]} {
                $muc NickOver $roomJid
                $muc SelfPing $roomJid
            }
            $muc emit muc <Error> -jid $roomJid -error $errorType -stanza $stanza
            return
        }

        # Our nick change refused: a `join` under that nick fails with it.
        if {[$muc Has $roomJid]
                && $nick ne "" && [SameNick $nick [$muc NickTo $roomJid]]} {
            $muc NickOver $roomJid
            $muc NickSettled $roomJid
            set text [dict get [stanza_error $stanza] text]
            if {$errorType eq "nick-not-accepted"} { set text nick_not_accepted }
            if {$text eq "" && [catch {$client bookmarks JoinErrorText $errorType} text]} {
                set text "Could not change the nickname"
            }
            $self AnswerJoin $roomJid 1 $text
        }

        # A join still pending is refused (a refusal of a nick change or
        # of a status in a room we are in leaves the join alone).
        if {[$muc Pending $roomJid]
                && ![$muc MarkedHidden $roomJid]
                && [$self RetryUnderReservedNick $roomJid $errorType]} return
        if {[$muc Pending $roomJid]} {
            set text [dict get [stanza_error $stanza] text]
            # XEP-0488: a join whose password was an invite link's token.
            if {[::tacky::muctoken::expired $stanza]} { set text "The invite link has expired" }
            if {$errorType eq "nick-not-accepted"} { set text nick_not_accepted }
            if {$text eq "" && [catch {$client bookmarks JoinErrorText $errorType} text]} {
                set text "Could not join the room"
            }
            # The held PMs fail only on the answer to our join presence:
            # an error to another presence of ours (the old session's
            # status replayed on the fresh stream, refused item-not-found
            # by Prosody ahead of the rejoin) is no refusal of the rejoin
            # that follows.
            set sid [xsearch $stanza -get @id]
            $muc Ends $roomJid refused -text $text -answer $errorType \
                -held [expr {$sid ne "" && $sid in [dict get $Joins($roomJid) joinIds]}] \
                -error $errorType -stanza $stanza
            return
        }

        $muc emit muc <Error> -jid $roomJid -error $errorType -stanza $stanza
        $muc ForgetHidden $roomJid
    }

    # 1 when STANZA, a join's refusal, is a MUX channel's <requires/>. Not
    # where all it asks is OMEMO: that refuses the account, an anonymous
    # login, and not this client, and the service's words say so (MUX 0.4).
    method RequiresRefusal {stanza} {
        set err [lindex [xsearch $stanza error] 0]
        if {$err eq ""} { return 0 }
        foreach r [xsearch $err requires -ns https://ns.another.im/mux/0] {
            set asked [xsearch $r feature -gather @var]
            if {![llength $asked] || [lsearch -exact -not $asked urn:xmpp:omemo:2] >= 0} { return 1 }
        }
        return 0
    }

    method OnSelfPresence {roomJid nick stanza mucX codes} {
        # While a join is pending, a self-presence under another nick than
        # the join's is no answer to it: it belongs to an
        # earlier join or stay of ours -- a join given up, one superseded --
        # whose answers come late. A nick the room gave us says 210.
        # Prosody 13 and ejabberd 26.09 put the join presence's id on the
        # self-presence that answers it (XEP-0045 7.2's MAY; the rigs,
        # test_muc_server_joins): where there is an id, it is the judge, so
        # a late answer to an earlier join under the same nick is told apart.
        if {[$muc Pending $roomJid]} {
            set sid [xsearch $stanza -get @id]
            set ids [dict get $Joins($roomJid) joinIds]
            if {$sid ne "" && [llength $ids] ? $sid ni $ids
                    : (![SameNick $nick [$muc NickIn $roomJid]] && 210 ni $codes)} {
                jlog debug "$roomJid: a self-presence under $nick (id $sid) while joining as\
                    [$muc NickIn $roomJid]: an earlier join's, dropped"
                # The room has us under that nick: the join pending is
                # read as a nick change from it, and the room is left
                # should that fail (Abandon).
                if {$sid ne "" && $sid in [$self AbandonedIds $roomJid]} {
                    dict set Joins($roomJid) stray $nick
                }
                return
            }
        }
        if {201 in $codes && [$muc Pending $roomJid]
                && [dict get $Joins($roomJid) existing]} {
            if {![$self RoomWasThere $roomJid]} {
                $self JoinMadeRoom $roomJid $nick $stanza
                return
            }
            # Not of our making: no <RoomCreated>, nothing to configure here.
            set codes [lsearch -all -inline -not -exact $codes 201]
        }
        set occupant [$muc ParseItem $mucX $nick $stanza]
        $muc NoteGuestItem $roomJid $mucX
        $muc MavStanza $roomJid $stanza

        # Our own occupant-id is stable across nick changes, so capture it
        # once; a stray self-presence without one must not clobber it. It
        # vouches for nothing: only the room's disco#info does
        # (TrustsOccupantId), and OnRoomInfo takes the occupants' ids then.
        set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        if {$occId ne ""} {
            $muc OurIdIs $roomJid $occId
        }

        set joining [$muc Pending $roomJid]
        # Under our own nick, not on the word of a 110 alone (OwnStanding).
        # (eq: 110 stands here always, and is the word not taken alone)
        set ours [expr {$joining || $nick eq [$muc NickIn $roomJid]}]

        # Nick may have been rewritten by service (status 210)
        $muc NickIs $roomJid $nick
        $muc PutOccupant $roomJid $nick $occupant
        $muc LearnOccupant $roomJid $occupant
        $muc NoteOccupant $roomJid $occupant

        if {[$muc Pending $roomJid]} {
            # First self-presence = join complete
            if {[$muc Leaving $roomJid]} {
                # (left before it answered: <Joined> is told, and the echo of
                # our leave ends it)
                $muc Move $roomJid leaving
            } else {
                $muc Move $roomJid in
            }
            dict set Joins($roomJid) stray ""
            # Status 201: the service made the room for us, locked until
            # configured; recorded before the join's caller hears of it.
            $muc RoomLocked $roomJid [expr {201 in $codes}]
            $muc EnsurePingTimer
            $muc JoinResult $roomJid [dict create jid $roomJid nick $nick \
                created [expr {201 in $codes}]]
            if {![info exists Joins($roomJid)]} return

            $self CancelJoinTimer $roomJid
            $self AnswerJoin $roomJid 0 [dict create jid $roomJid nick $nick]
            $muc HeldSendsGo $roomJid

            $muc InviteCameIn $roomJid
            $muc emit muc <Joined> -jid $roomJid -nick $nick
            if {![info exists Joins($roomJid)]} return
            # What `status` or `nick` asked while we were joining.
            $muc OwnOwedNow $roomJid $nick
            # A private room has its members asked now we are in.
            $muc NoteRoomFeatures $roomJid

            # A room this join created had nothing to describe before.
            if {![dict get [$muc InfoOf $roomJid] fetched]} {
                $muc FetchRoomInfo $roomJid
            }

            # Fetch room avatar for bookmark display
            if {![$muc MarkedHidden $roomJid]} {
                $client avatar ensureVCard $roomJid
            }

            # Status 201 = room was just created, needs configuration
            if {201 in $codes} {
                $muc emit muc <RoomCreated> -jid $roomJid
            }
        }

        # A nick change of ours through, and a `join` under that nick
        # answered with it -- under another nick, should the room have
        # rewritten it (210).
        set nickTo [$muc NickTo $roomJid]
        if {$nickTo ne "" && ([SameNick $nickTo $nick] || 210 in $codes)} {
            $muc NickOver $roomJid
            $self AnswerJoin $roomJid 0 [dict create jid $roomJid nick $nick]
            $muc NickSettled $roomJid
        }

        if {![$muc MarkedHidden $roomJid]} {
            $client avatar OnVCardPresence [xsearch $stanza -get @from] $stanza
        }
        $muc emit muc <Presence> -jid $roomJid -nick $nick \
            -occupant [$muc WithCaps $roomJid $occupant]

        # The join's roster came before the room said what we are in it.
        $muc RetellCaps $roomJid $joining
        $muc PublishStanza $roomJid $nick 1 $stanza
        if {$ours} { $muc OwnStanding $roomJid [dict get $occupant affiliation] }
    }

    # We are gone from an earlier stay or join of ours, or have another nick
    # in it; the join that is pending stands.
    method EarlierStayOver {roomJid nick codes mucX} {
        # The stray stay renamed (303) goes on under its new nick;
        # out of it otherwise.
        # (`stray` is the nick as the server wrote it, as this one is)
        if {$nick eq [dict get $Joins($roomJid) stray]} {
            set renamed [if {303 in $codes} {xsearch $mucX item -get @nick}]
            dict set Joins($roomJid) stray $renamed
        }
        jlog debug "$roomJid: we left $nick (an earlier join's); the join as\
            [$muc NickIn $roomJid] stands"
        $muc DropOccupant $roomJid $nick
        # Out of that stay, not renamed in it: the occupants it showed
        # are no roster of ours, and the join's own come after.
        if {303 ni $codes} {
            set told [$muc Told $roomJid]
            $muc NoOccupants $roomJid
            $muc ToldOf $roomJid 0
            if {$told} { $muc TellNeverIn $roomJid }
        }
    }

    # We are out of this room: drop its state and say so. `involuntary` is 1
    # when the server put us out rather than us asking, and `codes` carries
    # the status codes behind it; bookmarks decides on re-entry from both.
    # A join that ends without <Joined>, after the room told some of its
    # occupants (<Presence>): <Left> -failed 1 says they are gone with it,
    # so a host that keeps a roster from the events drops them (since
    # 1.2.8). Not a removal: bookmarks does not rejoin on it.
    # A pending join given up: its ids kept for the room's late answer;
    # a room that has us under an earlier join's nick meanwhile (stray) is
    # left now, its join failed. Not while a leave of ours is out: that
    # leave takes back whatever join the room has.
    #
    # A stay ended by the room keeps them too: a join presence repeated
    # (JoinTimedOut's retry) can reach the room after it put us out, and
    # take us in again.
    method Abandon {roomJid} {
        if {![info exists Joins($roomJid)]} return
        set stray [dict getdef $Joins($roomJid) stray ""]
        if {$stray ne "" && [$muc Pending $roomJid] && ![$muc Leaving $roomJid]} {
            jlog inform "$roomJid: the room has us as $stray from a join given up; leaving"
            $client write [j presence -to $roomJid/$stray -type unavailable \
                -id ml[incr JoinIdSeq]]
            return
        }
        if {[$muc Leaving $roomJid]} return
        lappend Abandoned($roomJid) {*}[dict get $Joins($roomJid) joinIds]
        set Abandoned($roomJid) [lrange $Abandoned($roomJid) end-15 end]
    }

    method AbandonedIds {roomJid} {
        if {![info exists Abandoned($roomJid)]} { return {} }
        return $Abandoned($roomJid)
    }

    # A room we are not in answering a join of ours given up (its id, 110,
    # available): it has us, unknown to the host -- a ghost the room's
    # messages and its occupants' presences would keep reaching. Left.
    method AbandonedJoinAnswered {roomJid nick stanza} {
        if {[xsearch $stanza -get @type] ne ""} return
        set sid [xsearch $stanza -get @id]
        if {$sid eq "" || $sid ni [$self AbandonedIds $roomJid]} return
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq "" || 110 ni [$muc ParseStatusCodes $mucX]} return
        set Abandoned($roomJid) [lsearch -all -inline -not -exact $Abandoned($roomJid) $sid]
        jlog inform "$roomJid: the room took a join of ours given up (as $nick); leaving"
        $client write [j presence -to $roomJid/$nick -type unavailable -id ml[incr JoinIdSeq]]
    }
}

namespace eval ::tacky_muc_joins { namespace path [list ::tacky_muc {*}[namespace path]] }
