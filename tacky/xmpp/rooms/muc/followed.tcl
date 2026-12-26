if 0 {
    tacky_muc_followed - a room we follow over ejabberd's MUC/Sub
    (urn:xmpp:mucsub:0) and are not in: the room module's part `followed`.

    The mucsub module hands its events here (OnSubscribed*): a presence, a
    subject, a change of its configuration. A host hears of them as of a room
    we are in; the room's live traffic takes over while we are. Such a room is
    asked what it is once a session, and its messages wait for the answer.

    Who is in it and who belongs stand beside the rooms' own (muc.tcl
    SubRooms), as whoever reads the one reads the other.

    The face:
      OnSubscribedPresence, OnSubscribedSubject, OnSubscribedConfig ROOM STANZA
      NoteSubscribedOccupantId ROOM ID   ours there
      Subscribed, SubscribedNick ROOM, SubscribedRooms   mucsub's word
      SubRoom ROOM               its record is made, and it is asked
      FollowedAnew ROOM          asked again; FollowedAsked, FollowedInfo,
                                 FollowedAffil: whether it is out, what it said
      HoldForSubRoomInfo ROOM CMD   until it has said
      RoomGone ROOM REASON       banned, kicked, destroyed
      FollowedOver               the stream went
}

tacky::type tacky_muc_followed {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> 1 while the disco#info SubRoom asked of it is unanswered, and
    # room -> the commands held for its answer (HoldForSubRoomInfo).
    variable SubInfoPending -array {}
    variable SubHeld -array {}
    # room -> {asked info affiliation}: whether it was asked this session what
    # it is, what it answered (ParseRoomInfo), our affiliation there. Made with
    # its entry of SubRooms (SubBegin), and gone with it.
    variable Followed -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # Its question what it is, is out; what it answered; it is asked anew.
    method FollowedAsked {roomJid} { info exists SubInfoPending($roomJid) }

    method FollowedInfo {roomJid} { dict get $Followed($roomJid) info }

    method FollowedAnew {roomJid} {
        dict set Followed($roomJid) asked 0
        $self SubRoom $roomJid
    }

    method FollowedAffil {roomJid} { dict getdef $Followed($roomJid) affiliation none }

    # Whether we are subscribed to $roomJid: the mucsub module's word, 0
    # when there is no such module.
    method Subscribed {roomJid} {
        if {[catch {$muc Mucsub subscribed -jid $roomJid} yes]} { return 0 }
        string is true -strict $yes
    }

    # The nick we subscribed to $roomJid with, or "".
    method SubscribedNick {roomJid} {
        if {[catch {$muc Mucsub nick -jid $roomJid} nick]} { return "" }
        return $nick
    }

    # The bare JIDs of the rooms we are subscribed to.
    method SubscribedRooms {} {
        if {[catch {$muc Mucsub rooms} rooms]} { return {} }
        return $rooms
    }

    # We are out of $roomJid: `destroyed`, `banned` or `kicked`. The mucsub
    # module hears of it when we are subscribed, and decides what becomes of
    # the subscription; what a destroyed room or a ban leaves of the room's
    # subscribed state is dropped here.
    method RoomGone {roomJid reason} {
        if {$reason eq "destroyed"} { $muc ForgetPeople $roomJid }
        if {$reason ne "kicked"} {
            unset -nocomplain Followed($roomJid)
            $muc SubEnd $roomJid
        }
        if {![$self Subscribed $roomJid]} return
        if {[catch {$muc Mucsub OnRoomGone $roomJid $reason} err]} {
            jlog warn "muc: mucsub OnRoomGone $roomJid $reason: $err"
        }
    }

    # 1 when an event's inner stanza comes from $room or an occupant of it.
    method FromSubscribed {room stanza} {
        set from [xsearch $stanza -get @from]
        if {[jid valid $from] && [jid norm [jid bare $from]] eq $room} { return 1 }
        jlog debug "muc: a mucsub event of $room from \"$from\" dropped"
        return 0
    }

    # The room's SubRooms entry, made on its first event, and its disco#info,
    # asked once a session as a join asks it: whether the room vouches for
    # occupant ids (TrustsOccupantId) and stanza-ids (message.tcl, through
    # <RoomInfo>).
    method SubRoom {room} {
        if {![info exists Followed($room)]} {
            $muc SubBegin $room
            set Followed($room) [dict create asked 0 affiliation "" \
                info [dict create fetched 0 features {} name "" form {}]]
        }
        if {[dict get $Followed($room) asked]} return
        dict set Followed($room) asked 1
        set SubInfoPending($room) 1
        $muc AskInfo $room [mymethod OnSubRoomInfo $room]
    }

    method OnSubRoomInfo {room stanza} {
        unset -nocomplain SubInfoPending($room)
        try {
            if {![info exists Followed($room)]} return
            set info [$muc ParseRoomInfo $room $stanza]
            if {$info eq ""} return
            dict set Followed($room) info $info
            set changed [expr {![$muc IsKnown $room] && [$muc HeardAnew $room]}]
            $muc LearnKind $room $info
            $muc LearnName $room $info
            $client bus publish muc:roominfo -jid $room -stanza $stanza
            # XEP-0463: a room followed alone is remembered as one that
            # versions its affiliations (MavFollowed), its next join asked.
            if {![$muc IsKnown $room]} {
                $muc MavFeature $room [expr {"urn:xmpp:muc:affiliations:1" in [dict get $info features]}]
            }
            # A joined room's own answer has been told already.
            if {[$muc HasSaid $room]} return
            $muc emit muc <RoomInfo> -jid $room -info [$muc RoomInfoOf $room]
            $muc NoteRoomFeatures $room
            # What waited for the room's word goes by it (InfoSettled).
            if {$changed} {
                $muc TellHeard $room
                $muc AskWaitersAgain $room
                if {[$client has message]} { $client message RoomSaid $room }
            }
        } finally {
            $self ReleaseSubHeld $room
        }
    }

    # The stream went (<Disconnect>).
    method FollowedOver {} {
        # A subscribed room's subject outlives the stream (the service tells
        # it again only on a change); who is in it and what it does are
        # asked again.
        # What waited for a room's answer goes now, read by what is known.
        foreach room [array names SubHeld] { $self ReleaseSubHeld $room }
        array unset SubInfoPending *
        foreach room [array names Followed] {
            $muc SubFresh $room
            dict set Followed($room) asked 0
            dict set Followed($room) info [dict create fetched 0 features {} name "" form {}]
        }
    }

    # A subscribed room's message that came before the room's disco#info
    # answered waits for it: until then the room vouches for no occupant
    # id (TrustsOccupantId), and the first message after a subscription
    # would be filed with none, so its author's correction, reaction or
    # retraction under the id the next one carried would match nobody.
    # $cmd runs once the answer is in, whatever it says (or the
    # stream is gone); 1 when held, 0 when there is nothing to wait for.
    method HoldForSubRoomInfo {room cmd} {
        if {![info exists SubInfoPending($room)]} { return 0 }
        if {[info exists SubHeld($room)] && [llength $SubHeld($room)] >= $::tacky_muc::SUB_HELD_MAX} {
            return 0
        }
        lappend SubHeld($room) $cmd
        return 1
    }

    method ReleaseSubHeld {room} {
        if {![info exists SubHeld($room)]} return
        set held $SubHeld($room)
        unset SubHeld($room)
        foreach cmd $held {
            if {[catch {uplevel #0 $cmd} err]} {
                jlog warn "muc: a held message of $room: $err"
            }
        }
    }

    # Our occupant id in a subscribed room, off the echo of a send of ours
    # (message.tcl knows the send by its origin-id): what tells our own
    # messages from the room's other ones afterwards, where it vouches for
    # occupant ids (my_occupant_id).
    method NoteSubscribedOccupantId {room occ} {
        if {$occ eq "" || ![$muc Follows $room]} return
        $muc SubOurIdIs $room $occ
    }

    # The subject node: the room's subject, kept and told as a live
    # change is (<Subject>).
    method OnSubscribedSubject {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        if {[llength [xsearch $stanza subject]] == 0} return
        $self SubRoom $room
        if {[$muc ThreadSubject $room $stanza]} return
        set text [xsearch $stanza subject -get body]
        $muc OnSubjectMessage $room [jid resource [xsearch $stanza -get @from]] $text
    }

    # The config node: the room's status codes (XEP-0045 10.2.1), told as
    # <ConfigChanged>, and what the room is asked again. ejabberd sends the
    # room's <destroy/> presence on this node too (not on presence, which
    # a subscription by default leaves out), and it ends the room here as
    # it does there.
    method OnSubscribedConfig {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        $self SubRoom $room
        if {[$self SubscribedDestroy $room $mucX]} return
        $muc ConfigChanged $room [$muc ParseStatusCodes $mucX]
    }

    # A <destroy/> in an event's muc#user <x/>: the room is gone, told once
    # (<Destroyed>) though it may come on more than one node, and the
    # subscription ends with it (RoomGone). 1 when there was one.
    method SubscribedDestroy {room mucX} {
        set destroy [lindex [xsearch $mucX destroy] 0]
        if {$destroy eq ""} { return 0 }
        if {[$muc DestroyTold $room] && ![$self Subscribed $room]} { return 1 }
        set altRoom [xsearch $destroy -get @jid]
        set destroyReason [xsearch $destroy reason -get body]
        $muc DestroyTold $room 1
        $muc emit muc <Destroyed> -jid $room -altRoom $altRoom -reason $destroyReason
        $self RoomGone $room destroyed
        return 1
    }

    # The presence and affiliations nodes: an occupant's presence (from
    # room/nick), someone's affiliation (from the room), the room's end
    # (<destroy/>), or our own removal -- the item naming our JID, or status
    # 110 -- banned (301, or outcast) or kicked (307). Our nick alone does
    # not make it ours: unjoined, we do not hold the nick in the room.
    method OnSubscribedPresence {room stanza} {
        if {[catch {jid norm [jid bare $room]} room]} return
        if {![$self FromSubscribed $room $stanza]} return
        $muc MavFollowed $room $stanza
        set isPresence [expr {[dict get $stanza tag] eq "presence"}]
        if {$isPresence && [$muc Has $room]} {
            # Come as a subscriber's, not an occupant's (HeardAsSubscriber):
            # the room is not heard from as one hears it in the room.
            set heard [$muc HeardAt $room]
            $muc OnPresence $stanza
            $muc HeardWas $room $heard
            return
        }
        set mucX [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$mucX eq ""} return
        $self SubRoom $room
        set nick [jid resource [xsearch $stanza -get @from]]
        set codes [$muc ParseStatusCodes $mucX]
        set item [lindex [xsearch $mucX item] 0]
        set itemJid [if {$item ne ""} {xsearch $item -get @jid}]
        set affil [if {$item ne ""} {xsearch $item -get @affiliation}]
        set actor [xsearch $mucX item actor -get @nick]
        set reason [xsearch $mucX item reason -get body]

        if {[$self SubscribedDestroy $room $mucX]} return

        # Ours by 110, or by the item's JID: a ban or an affiliation is the
        # bare JID's, but a kick is one occupant's, and another device of
        # ours joined to the room as itself is put out alone, an occupant
        # like any other -- the subscription is ours under the bare JID.
        set own [expr {$itemJid ne "" && [$muc IsOwn $itemJid]}]
        if {$own && 307 in $codes && 301 ni $codes && $affil ne "outcast"
                && [jid resource $itemJid] ne ""} {
            set own 0
        }
        if {110 in $codes || $own} {
            if {301 in $codes || $affil eq "outcast"} {
                $muc emit muc <Banned> -jid $room -nick $nick -actor $actor -reason $reason
                $self RoomGone $room banned
            } elseif {307 in $codes && !(333 in $codes)} {
                $muc emit muc <Kicked> -jid $room -nick $nick -actor $actor -reason $reason
                $self RoomGone $room kicked
            } elseif {$affil in {owner admin member none}
                    && $affil ne [dict get $Followed($room) affiliation]} {
                dict set Followed($room) affiliation $affil
                $muc emit muc <AffiliationChanged> -jid $room \
                    -target [jid norm [jid bare [$client cget -jid]]] -affiliation $affil
            }
            return
        }

        # From the room itself: an affiliation of someone not in it.
        if {$nick eq ""} {
            $muc RoomAffiliationNotice $room $mucX $stanza
            return
        }
        if {!$isPresence} return

        set occupant [$muc ParseItem $mucX $nick $stanza]
        if {[xsearch $stanza -get @type] eq "unavailable"} {
            # In place: no local holds the occupants (OnOccupantPresence).
            $muc SubDrop $room $nick
            if {307 in $codes && !(333 in $codes)} {
                $muc emit muc <Kicked> -jid $room -nick $nick -actor $actor -reason $reason
            }
            if {301 in $codes} {
                $muc emit muc <Banned> -jid $room -nick $nick -actor $actor -reason $reason
            }
            $muc UnavailableMembership $room $nick $occupant $codes $mucX $stanza
            $muc NoteUnavailable $room $occupant
            $muc emit muc <Unavailable> -jid $room -nick $nick -reason $reason \
                -codes $codes -occupant [$muc Shown $room $occupant]
            return
        }
        set occs [$muc SubOccupants $room]
        set known [dict exists $occs $nick]
        if {!$known && [dict size $occs] >= $::tacky_muc::MaxOccupants} return
        set was [if {$known} {dict get $occs $nick affiliation}]
        set occs {}
        if {$was ne ""} {
            $muc AffiliationMembership $room $nick [$muc OccupantRealJid $occupant] \
                [MemberClass $was] $affil $stanza $actor
        }
        $muc SubPut $room $nick $occupant
        $muc NoteOccupant $room $occupant
        $muc emit muc <Presence> -jid $room -nick $nick \
            -occupant [$muc WithCaps $room $occupant]
    }
}

namespace eval ::tacky_muc_followed { namespace path [list ::tacky_muc {*}[namespace path]] }
