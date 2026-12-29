if 0 {
    tacky_muc_incoming - a room's message sorted to who it is for: the room
    module's part `incoming`.

    OnMessage is asked of every message before the message module and says
    whether it was a room's to take. What a room alone may say is taken from
    its bare address alone, and a line from a room we never joined is
    dropped. What is an occupant's line is opened and handed to the message
    module, with whose it is; an error to a line of ours says as well whether
    we are still in the room.

    The face:
      OnMessage STANZA             1 when it is taken
      OnRoomError ROOM STANZA ?FROMOCCUPANT?
      OnSubjectMessage, ThreadSubject, RoomAffiliationNotice   for a room we
                                   follow too
      IsOwn JID, Stranger FROM STANZA, StrangerFrom FROM STANZA
}

tacky::type tacky_muc_incoming {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # =====================================================================
    # Internal: Message handling
    # =====================================================================

    # Returns 1 if the stanza was claimed (MUC message), 0 otherwise. Where a
    # room may be behind it hangs on its type.
    #
    # What reaches us from outside a room's traffic -- a mediated invitation or
    # a decline the room relays, a voice request, an affiliation change while we
    # are out (XEP-0045 7.8, 8.6, 9.3), a direct invitation (XEP-0249) -- is a
    # normal message. One of any other type is not taken for one: it goes where
    # its type goes (a groupchat to its room, a headline or a chat to
    # message.tcl and the stranger rule there, an error nowhere). The
    # room-relayed ones come from the bare room JID: from room/nick they are an
    # occupant's word, not the room's.
    method OnMessage {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq ""} { return 0 }
        set valid [jid valid $from]
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} { return [expr {$valid && [$self TakeError $from $stanza]}] }
        # XEP-0452: a room telling us of a mention while we were out.
        if {$type_ in {"" normal} && [xsearch $stanza mentions -ns urn:xmpp:mmn:0] ne ""} {
            $muc OnMentionNotification $stanza
            return 1
        }
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        # XEP-0463: the room's versioned affiliations; the join's answer is the
        # room's own bookkeeping, nothing to show.
        if {$mucX ne "" && $valid && [jid resource $from] eq "" && [$muc IsKnown $from]
                && [xsearch $mucX mav -ns urn:xmpp:muc:affiliations:1] ne ""
                && [$muc MavStanza [jid norm $from] $stanza]} { return 1 }
        switch -- $type_ {
            groupchat {
                if {$valid} { $self TakeGroupchat [jid norm [jid bare $from]] [jid resource $from] $stanza $mucX }
                return 1
            }
            chat {
                if {[$self TakeDirectInvite $from $stanza]} { return 1 }
                return [expr {$valid && [jid resource $from] ne "" && [$self TakePrivate $from $stanza]}]
            }
            "" - normal {
                if {!$valid || [jid resource $from] ne ""} {
                    return [$self TakeDirectInvite $from $stanza]
                }
                if {$mucX ne "" && [$self TakeInvitation $from $stanza $mucX]} { return 1 }
                if {[$self TakeDirectInvite $from $stanza] || [$self TakeVoiceRequest $from $stanza]} { return 1 }
                return [expr {$mucX ne "" && [$self TakeAffiliation $from $stanza $mucX]}]
            }
        }
        return 0
    }

    # An error to an invitation or a subject of ours. Or from a room we are in: a failed
    # delivery, not a message. Claimed: falling through reaches message.tcl,
    # which files anything from a bare jid into a 1:1 chat - a phantom
    # conversation with the room, holding whatever body the error echoed back.
    method TakeError {from stanza} {
        if {[$muc InviteBounced $from $stanza]} { return 1 }
        # A refused subject may say as well that we are out (OnRoomError).
        set subject [$muc SubjectRefused $from $stanza]
        set room [jid norm [jid bare $from]]
        if {![$muc IsKnown $room]} { return $subject }
        $self OnRoomError $room $stanza [expr {[jid resource $from] ne ""}]
        return 1
    }

    # The room FROM relays an invitation to us, or a decline of one of ours.
    method TakeInvitation {from stanza mucX} {
        set inviteNodes [xsearch $mucX invite]
        if {[llength $inviteNodes] > 0} {
            # The sent carbon of an invitation of ours.
            if {[$self IsOwn $from]} { return 1 }
            # Only the room vouches: the inner @from is the room's word
            # when the room sent it, and anyone's when anyone did, so a
            # contact named there proves nothing by itself.
            if {[$muc RoomKnownOrAdmitted $from $stanza]} {
                $muc OnInvite $stanza $mucX 0
                return 1
            }
            # A room we do not know (members-only rooms invite this
            # way, a contact's invitation to a new room among them):
            # when it names a contact, the room is asked what it is, and
            # a conference's invitation comes as a request for the host
            # to accept or decline. Anything else meets the rule.
            set inviter [xsearch [lindex $inviteNodes 0] -get @from]
            set contact [$muc IsContact $inviter]
            if {!$contact && ![$muc NamesOccupant $from $inviter]} {
                $self Stranger $from $stanza
                return 1
            }
            # One more from a room whose request is still
            # pending (its row neither accepted nor declined) is that
            # request again, no new row and no new <Invite>.
            set room [jid norm $from]
            if {[$muc RequestPending $room]} {
                jlog debug "muc: invitation from $from merged into its pending request"
                return 1
            }
            # An inviter the room
            # names by its own occupant JID (room/nick), as a
            # semi-anonymous room relays a member's invitation (Prosody),
            # is asked of the room the same way and comes as a request,
            # as a stranger's contact request does: never joined unasked,
            # and the room's JID is never told as a stranger's
            # (<Blocked>), whatever it answers.
            $muc VetInvite $room $stanza $mucX $contact
            return 1
        }

        if {[xsearch $mucX decline] eq ""} { return 0 }
        if {[$self IsOwn $from]} { return 1 }
        # The room relays a decline to its inviter (XEP-0045 7.8.2),
        # so it comes from a room we are in or keep: from any other
        # bare JID, a contact's included, it is nobody's decline.
        if {[$client message IsKnownRoom [jid norm $from]]} {
            $muc OnDecline $stanza $mucX
        } else {
            $self Stranger $from $stanza
        }
        return 1
    }

    # XEP-0249 direct invitation: same <Invite> event as the mediated
    # one, since a frontend acts on either identically. A client
    # may send it as a chat.
    method TakeDirectInvite {from stanza} {
        set nodes [xsearch $stanza x -ns jabber:x:conference]
        if {![llength $nodes]} { return 0 }
        # The sent carbon of our own invitation (direct_invite from
        # another device, or this one) is no invitation to us.
        if {[$self IsOwn $from] || [$self Stranger $from $stanza]} { return 1 }
        $muc OnDirectInvite $stanza [lindex $nodes 0]
        return 1
    }

    # Voice request form (message with x:data, FORM_TYPE=muc#request)
    method TakeVoiceRequest {from stanza} {
        set xdata [lindex [xsearch $stanza x -ns jabber:x:data] 0]
        if {$xdata eq "" || [xsearch $xdata field @var FORM_TYPE value -get body]
                ne "http://jabber.org/protocol/muc#request"} { return 0 }
        # XEP-0045 8.6: the room hands a voice request to its
        # moderators, so only a room we are in sends one; anyone
        # else's is no request, a contact's included.
        if {[$muc IsKnown $from]} {
            $self OnVoiceRequest $stanza $xdata
        } else {
            $self Stranger $from $stanza
        }
        return 1
    }

    # The room FROM names somebody's new affiliation in a message of its own.
    method TakeAffiliation {from stanza mucX} {
        set room [jid norm $from]
        set codes [$muc ParseStatusCodes $mucX]
        # The room's own notice of an affiliation change, sent as a normal
        # message (see TakeGroupchat); Prosody 13 marks a ban's
        # with 301 (taken too). 101 is ours, below.
        if {[$muc Has $room] && [lsearch -not -exact -all -inline $codes 301] eq ""
                && [$self RoomAffiliationNotice $room $mucX $stanza]} { return 1 }
        # Status code 101: affiliation changed while not in room
        if {101 ni $codes} { return 0 }
        # Sent while we are out of the room, so a room we know
        # (bookmarked) vouches for itself where a joined one would.
        # A roster contact is a person, not a room: its status
        # 101 tells nothing of our affiliation anywhere, and the
        # message is the message module's.
        if {![$client message IsKnownRoom $room]} {
            if {[$self Stranger $from $stanza]} { return 1 }
            if {![catch {$client roster subscription -jid $room} sub]
                    && $sub in {to from both}} { return 0 }
        }
        set affil [xsearch $mucX item -get @affiliation]
        set target [xsearch $mucX item -get @jid]
        $muc NoteAffiliation $room $target $affil
        $muc emit muc <AffiliationChanged> -jid $room -target $target -affiliation $affil
        # Outcast while out of the room: banned from it.
        if {$affil eq "outcast" && [$self IsOwn $target]} {
            $muc RoomGone $room banned
        }
        return 1
    }

    # Private message (type=chat from occupant JID in a room we're in)
    method TakePrivate {from stanza} {
        set room [jid norm [jid bare $from]]
        if {![$muc Has $room]} { return 0 }
        # An OMEMO private message is omemo's (its OnMessage reads
        # it as the occupant's, through the sessions of the 1:1
        # chat), whatever body stands beside its ciphertext: every
        # OMEMO message carries XEP-0384's fallback body, so a body is not the
        # sign of a plaintext PM, and taking one here would file the fallback
        # text as the message and leave the ciphertext for the archive path.
        if {[$client omemo FindEncrypted $stanza] ne "" || ![HasBody $stanza]} { return 0 }
        $self OnPrivateMessage $room [jid resource $from] $stanza
        return 1
    }

    # A groupchat message of ROOM, from its occupant NICK or, "", its own.
    method TakeGroupchat {room nick stanza mucX} {
        # Drop groupchat from rooms we never requested to join
        if {![$muc IsKnown $room]} return
        $muc Touch $room
        # Subject change: has <subject>, no <body>
        set body [xsearch $stanza body -get body]
        if {$body eq "" && [llength [xsearch $stanza subject]]} {
            if {![$self ThreadSubject $room $stanza]} {
                $self OnSubjectMessage $room $nick [xsearch $stanza subject -get body]
            }
            return
        }
        if {$body ne "" || [$self IsLine $nick $stanza]} {
            $self OnGroupchatMessage $room $nick $stanza
            return
        }
        # The room's own word from here on: an occupant's is not.
        if {$mucX eq "" || $nick ne ""} return
        # An affiliation changed for someone not in the room: the room's
        # own message, from its bare JID, naming them (what Prosody sends
        # the occupants; XEP-0045 §9). Who reads a members-only room is
        # what it says (tacky_omemo).
        if {[$self RoomAffiliationNotice $room $mucX $stanza]} return
        # Config change notifications come as groupchat with muc#user
        # status codes.
        $muc ConfigChanged $room [$muc ParseStatusCodes $mucX]
    }

    # What makes a groupchat stanza with no body text a line all the same, by
    # element and namespace: it is for ingestLive and Classify, which handle it
    # or drop it. Of anybody's:
    typevariable LINES {
        {reactions urn:xmpp:reactions:0}                XEP-0444
        {retract urn:xmpp:message-retract:1}            {XEP-0424, a moderation's broadcast}
        {* http://jabber.org/protocol/chatstates}       XEP-0085
        {* urn:xmpp:call-invites:0}                     {XEP-0482, an invite or an answer (groupcall)}
    }
    # An occupant's alone (a poll's vote is a reaction):
    typevariable OCCUPANT_LINES {
        {file-sharing urn:xmpp:sfs:0}                   {XEP-0447: an album's announcement, anotherim-desktop's}
        {attach-to urn:xmpp:message-attaching:1}        {XEP-0367: its sources, or anything else of an earlier message}
        {ephemeral urn:xmpp:ephemeral:0}                {XEP-0466, a timer negotiated (ephemeral.tcl)}
        {x urn:xmpp:webxdc:0}                           {XEP-0491, an app's update (webxdc.tcl)}
        {data urn:xmpp:webxdc:0}                        {XEP-0491, its realtime data}
        {displayed urn:xmpp:chat-markers:0}             {XEP-0333, how far they read (markers.tcl RoomMarker)}
        {pin https://ns.another.im/pin/0}               {a shared pin (chats.tcl)}
        {event https://ns.another.im/mux/0}             {a room's membership event, from the member's occupant JID (membership OwnEvent says whose)}
    }
    method IsLine {nick stanza} {
        foreach {what -} $LINES {
            lassign $what tag ns
            if {[llength [xsearch $stanza $tag -ns $ns]]} { return 1 }
        }
        # The legacy moderation, a <moderated/> in an <apply-to/>.
        if {[llength [xsearch $stanza apply-to -ns urn:xmpp:fasten:0 \
                moderated -ns urn:xmpp:message-moderate:0]]} { return 1 }
        # An OMEMO message may carry no body beside its ciphertext.
        if {[$client omemo FindEncrypted $stanza] ne ""} { return 1 }
        if {$nick eq ""} { return 0 }
        foreach {what -} $OCCUPANT_LINES {
            lassign $what tag ns
            if {[llength [xsearch $stanza $tag -ns $ns]]} { return 1 }
        }
        # An occupant's empty <body/> is a message too (an empty one);
        # the room's own, with nothing to say, is not.
        HasBody $stanza
    }

    # The stranger rule (message.tcl StrangerBlocked) for
    # what this module claims outside a joined room -- invitations,
    # declines, voice requests, an affiliation change while out: 1, and
    # told once as message <Blocked>, when $from is a party the rule
    # drops. Our own copies (a carbon of an invitation we sent) pass.
    method Stranger {from stanza} {
        if {![$self StrangerFrom $from $stanza]} { return 0 }
        set bare [if {[jid valid $from]} {jid norm [jid bare $from]} else {string cat $from}]
        jlog debug "muc: $bare dropped by the stranger rule"
        $client emit message <Blocked> -from $bare -reason stranger
        return 1
    }

    # Whether $from is one of our own resources (or our bare JID).
    method IsOwn {from} {
        expr {[jid valid $from]
              && [jid matches-bare [jid norm [jid bare $from]] [$client cget -jid]]}
    }

    # The same verdict, untold.
    method StrangerFrom {from stanza} {
        if {![jid valid $from]} { return 1 }
        set bare [jid norm [jid bare $from]]
        if {[jid matches-bare $bare [$client cget -jid]]} { return 0 }
        tacky_stranger $client $bare $stanza
    }

    method OnSubjectMessage {roomJid nick subjectText} {
        $muc SubjectIs $roomJid $subjectText
        $muc emit muc <Subject> -jid $roomJid -nick $nick -subject $subjectText
    }

    # 1 when $mucX of the room's own message names someone's new
    # affiliation (<item jid=... affiliation=.../>), told as
    # <AffiliationChanged>.
    method RoomAffiliationNotice {roomJid mucX {stanza ""}} {
        set item [lindex [xsearch $mucX item] 0]
        if {$item eq ""} { return 0 }
        set target [xsearch $item -get @jid]
        set affil [xsearch $item -get @affiliation]
        if {$target eq "" || ![jid valid $target]
                || $affil ni {owner admin member none outcast}} { return 0 }
        set real [jid norm [jid bare $target]]
        set prior [$muc PriorClass $roomJid $real]
        $muc NoteAffiliation $roomJid $target $affil
        $muc AffiliationMembership $roomJid [xsearch $item -get @nick] $real $prior $affil \
            $stanza [xsearch $item actor -get @nick]
        $muc emit muc <AffiliationChanged> \
            -jid $roomJid -target [jid norm [jid bare $target]] -affiliation $affil
        return 1
    }

    # A room's message as it reads, itself when nothing seals it, "" for one
    # with nothing to show. Raises what an opener raised.
    method OpenRoomMessage {roomJid stanza} {
        # Sealed another way than OMEMO: by whoever can.
        set stanza [$client ask of openedIn $roomJid $stanza]
        if {$stanza eq ""} { return "" }
        # A carrier's message (message.tcl "Carriers").
        foreach mod [$client message carriers] {
            set stanza [$client $mod decryptRoom $roomJid $stanza]
            if {$stanza eq ""} { return "" }
        }
        # OMEMO (XEP-0384 §5.7): the message is read as its sender's, whom
        # the room names; what is taken in is the plaintext, or nothing.
        $client omemo decryptRoomMessage $roomJid $stanza
    }

    # Who $nick is, bare, where the room shows it; "" else.
    method RealBare {roomJid nick} {
        set real [$muc RealJid $roomJid $nick]
        if {$real ne ""} { jid norm [jid bare $real] }
    }

    method OnGroupchatMessage {roomJid nick stanza} {
        if {![$muc IsKnown $roomJid]} { return }
        # A hidden room's traffic is none of the store's.
        if {[$muc MarkedHidden $roomJid]} return
        # Opened, or nothing; one whose opener fails is filed unopened
        # (message Unopened).
        if {[catch {$self OpenRoomMessage $roomJid $stanza} opened opts]} {
            set opened [$client message Unopened $stanza $opened $opts [$self RealBare $roomJid $nick]]
        }
        set stanza $opened
        if {$stanza eq ""} return
        # Only an occupant-id the room vouches for is one (TrustsOccupantId);
        # message.tcl's resolveSender reads it the same way.
        set myOcc ""
        set occ ""
        if {[$muc TrustsOccupantId $roomJid]} {
            set myOcc [$muc OurIdIn $roomJid]
            set occ [$client message OccupantIdOf $stanza]
        }
        # Fail closed: with an occupant-id on the stanza but none captured for
        # ourselves, nick equality would let another occupant take our nick and
        # forge a first-person message.
        # Without one, by our nick -- unique among those present, so a live
        # message from it is ours; the history replayed on join (delayed)
        # may be whoever held the nick before us, and is ours only when it
        # names a send of ours (message NickIsOurs).
        # Between the two, a live message from an occupant whose real JID
        # the room shows is ours when that JID is: our other device under a
        # nick of its own, in a room that stamps no ids or before ours is
        # known (OwnByRealJid).
        # An id the room paired with our own JID is ours as well: the one
        # it gave us before it changed everybody's (SameOccupant).
        set byJid [$self OwnByRealJid $roomJid $nick $stanza]
        if {$occ ne "" && [$muc OccupantIsMe $roomJid $occ]} {
            set isOwn 1
        } elseif {$occ ne "" && $myOcc ne ""} {
            set isOwn [expr {$occ eq $myOcc}]
        } elseif {$byJid ne ""} {
            set isOwn $byJid
        } elseif {$occ ne ""} {
            set isOwn 0
        } else {
            set isOwn [expr {$nick eq [$muc NickIn $roomJid]
                && [$client message NickIsOurs ${roomJid}?join $stanza]}]
        }
        # A carrier's says itself that it is another's (message.tcl).
        if {[dict getdef $stanza carrier_author ""] ne ""} {
            $client message ingestLive ${roomJid}?join $stanza 0
            return
        }
        $client message ingestLive ${roomJid}?join $stanza $isOwn
        # One with an occupant id that could not be told ours yet (the
        # room's answer, or our id, not in): held until they are.
        if {!$isOwn && ($occ eq "" || $myOcc eq "")} {
            catch {$client message RoomCopyOwnOrHold ${roomJid}?join $stanza}
        }
    }

    # Whether a room's message from $nick is ours by the real JID the room
    # shows for the occupant under that nick now (its presence's <item
    # jid/>, the room's word, never the sender's): 1 when that JID's bare is
    # our account's, 0 when it is another's, "" when the room shows none
    # or the message is history -- a join's replay (<delay/>) or the
    # archive's, which may be from whoever held the nick before.
    method OwnByRealJid {roomJid nick stanza} {
        if {[dict getdef $stanza archived 0]
                || [llength [xsearch $stanza delay -ns urn:xmpp:delay]]} { return "" }
        set real [$muc RealJid $roomJid $nick]
        if {$real eq ""} { return "" }
        expr {[jid norm [jid bare $real]] eq [jid norm [jid bare [$client cget -jid]]]}
    }

    method OnPrivateMessage {roomJid nick stanza} {
        if {[$muc MarkedHidden $roomJid]} return
        # The person's chat, which may be under a nick they held before
        # (message pmchats).
        $client message ingestLive [$client message pmchats chatOf $roomJid $nick $stanza] $stanza
    }

    method OnVoiceRequest {stanza xdataNode} {
        set roomJid [jid norm [jid bare [xsearch $stanza -get @from]]]
        set reqJid [xsearch $xdataNode field @var muc#jid value -get body]
        set reqNick [xsearch $xdataNode field @var muc#roomnick value -get body]

        $muc emit muc <VoiceRequest> \
            -jid $roomJid -from $reqJid -nick $reqNick \
            -form [::tacky::forms::parse $xdataNode]
    }

    # A subject-only groupchat message that carries a XEP-0201 <thread/>
    # names that thread (message `threads` title, since 1.4.0), not the
    # room: 1 when it did, 0 for the room's own subject.
    method ThreadSubject {roomJid stanza} {
        set thread [string trim [xsearch $stanza thread -get body]]
        if {$thread eq ""} { return 0 }
        set ts [tacky::clock microseconds]
        catch {$client message LearnThreadTitle $roomJid?join $thread $ts \
            [xsearch $stanza subject -get body]}
        return 1
    }

    # The only part of a room's error worth acting on is a self-removal
    # notice (110 with role none): some servers report putting us out this
    # way instead of with the <presence type='unavailable'> XEP-0045 7.14
    # asks for. Unhandled, the room stays marked joined for the session, so
    # is_joined holds every rejoin path off it and its messages are lost.
    # $fromOccupant: the error came from room/nick. The servers that put us
    # out this way send it from the nick whose message they bounced, but a
    # service that relays an occupant's own errors to us lets that occupant
    # write the same notice; so in a room we are in, such a notice is
    # checked with a self-ping (XEP-0410), whose answer the room alone
    # gives, rather than taken at its word. A join not yet echoed has
    # nothing to ping and gives up.
    method OnRoomError {roomJid stanza {fromOccupant 0}} {
        $self FailRoomSend $roomJid $stanza $fromOccupant
        set mucX [lindex [xsearch $stanza x \
            -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        set codes [$muc ParseStatusCodes $mucX]
        if {110 ni $codes} return
        if {[xsearch $mucX item -get @role] ne "none"} return
        if {$fromOccupant && [$muc Has $roomJid] && ![$muc Leaving $roomJid]} {
            jlog inform "$roomJid: an error stanza from an occupant says we are out; asking the room"
            $muc SelfPing $roomJid
            return
        }
        jlog inform "$roomJid: removed by an error stanza\
            ([dict get [stanza_error $stanza] condition])"
        # A room may answer a leave we asked for this way; re-entering
        # would undo the request.
        $muc SelfLeft $roomJid \
            [expr {![$muc Leaving $roomJid]}] $codes
    }

    # A room's refusal of a message of ours (a gateway's room: a member barred
    # from writing; slow mode is message RoomSaysWait's; any room: not-acceptable,
    # forbidden for a visitor) comes back as an error with the message's
    # id: the row in the room's chat goes to failed with the condition and
    # the room's text, as a 1:1 bounce does (message MarkOutgoingFailed,
    # within its bounce window). An id that names no row of ours changes
    # nothing. An error while we are not (yet) in the room says that this
    # copy was not taken, not that none was: message.tcl judges it by what
    # is known of the row (RoomRefused), and so it does the one a room we
    # do not track answers (message.tcl OnMessage).
    # Only the room's bare JID refuses a message to the room: an error from
    # room/nick is that occupant's word (a service relaying an occupant's
    # own errors lets any of them write one, and every occupant saw our
    # message's id), and fails only our private message to that nick, the
    # room/nick chat's row with that id.
    method FailRoomSend {roomJid stanza {fromOccupant 0}} {
        set id [xsearch $stanza -get @id]
        if {$id eq ""} return
        # A private message of ours the room refused is failed whether we
        # are in the room or not (message PmBounced, by our id): it is no
        # replayed groupchat the room took a first copy of.
        set nick [if {$fromOccupant} {jid resource [xsearch $stanza -get @from]}]
        if {[$client has message]
                && ![catch {$client message PmBounced $roomJid $nick $stanza} took] && $took} return
        if {![$muc Has $roomJid]} {
            if {!$fromOccupant && [$client has message]} { $client message RoomRefused $roomJid $stanza }
            return
        }
        set chat $roomJid?join
        if {$fromOccupant} {
            set nick [jid resource [xsearch $stanza -get @from]]
            if {$nick eq ""} return
            set chat $roomJid/$nick
        }
        # Not now, says a room that takes one message at a time: it goes again.
        if {!$fromOccupant && [$client has message]
                && [$client message RoomSaysWait $roomJid $stanza]} return
        # A pin for everybody that the room refused: back to what stood.
        if {!$fromOccupant && [$client has chats]} { catch {$client chats SharedPinBounced $id $roomJid} }
        # A reaction of ours refused (XEP-0444 3.3: a room restricting
        # reactions answers not-acceptable): there is no row to fail, and
        # our set on the message goes back to what it was, told as message
        # <Reactions> (message RevertReaction, as a one-to-one bounce does).
        set serr [stanza_error $stanza]
        set condition [dict get $serr condition]
        if {$condition eq "unknown"} { set condition delivery }
        if {![catch {$client message RevertReaction $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        # A correction of ours refused (a gateway that cannot apply it, a
        # room that will not take it): the row back to what it said before
        # it (message RevertEdit), no row failed.
        if {![catch {$client message RevertEdit $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        # And a retraction (no voice any more): the message is there still.
        if {![catch {$client message RevertRetraction $chat $id $condition \
                [dict get $serr text]} reverted] && $reverted} return
        if {!$fromOccupant && [$client has message] && [$muc Meant $roomJid]} {
            # The server's word that the room's service is not there: our stay
            # went with it. Out, so the room is joined again (bookmarks), and
            # the line waits for that as one refused from outside (message
            # RoomRefused).
            if {$condition in {remote-server-not-found remote-server-timeout}
                    && [$client message MayHold $id]} {
                jlog inform "$roomJid: its service is not there ($condition); we are out"
                $muc FoundOut $roomJid
                $client message RoomRefused $roomJid $stanza
                return
            }
            # Not-acceptable is the line's fault or our place's: a service
            # started again under a stream of ours that lived on does not
            # have us, and says so in words of its own. The line is held and
            # the room asked at once, one ping for a burst of them; the
            # answer decides (OnSelfPingResult: message RefusedStands, or
            # OnRoomLeft when we are out).
            if {$condition eq "not-acceptable" && ![$muc RefusedAsItIs $roomJid $stanza]
                    && ![$muc Leaving $roomJid]
                    && [$client message RefusedInRoom $roomJid $id [dict get $serr text]]} {
                if {![$muc PingIsOut $roomJid]} {
                    jlog inform "$roomJid: a line of ours was refused; asking the room whether we are in"
                    $muc SelfPing $roomJid
                }
                return
            }
            # Refused after the last join it had: the line fails. Whether the room has
            # us after all is asked as on any hint, once in PingRetryMs.
            if {![$client message MayHold $id]} { $muc PingOnHint $roomJid "a line of ours was refused again" }
        }
        if {[catch {$client message MarkOutgoingFailed $chat $id \
                $condition 1 [dict get $serr text]} err]} {
            jlog debug "$roomJid: a refused send not marked: $err"
        }
    }
}

namespace eval ::tacky_muc_incoming { namespace path [list ::tacky_muc {*}[namespace path]] }
