if 0 {
    tacky_omemo_roomsender - who wrote a room's message: the OMEMO module's
    part `roomsender`.

    OMEMO is between devices of real JIDs, and a room's message names a
    nick. The real JID is the room's word: the presence under the nick for a
    live message, the occupant-id paired with a JID before for an archived
    one, in a MUX channel the item the service puts beside a copy
    (RoomSender). One who writes without being in the room (MUC/Sub) is named
    by its list of subscribers, asked while the message waits (AskSender);
    in an archive, or the history a join replays, by the item beside the
    message where the room says the same of its nick. The pairs are kept (module
    omemo_muc, occ/ rows) until the room is left on purpose.

    The checks it keeps: an occupant-id counts only where the room says it
    stamps them; the first JID paired with one stays; an archived message is
    never whose nick it carries; an item beside a message counts in a
    channel, and elsewhere only together with the room's own word; never anything the sender wrote.
}

tacky::type tacky_omemo_roomsender {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo_muc, occ/ rows).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # room -> occupantId -> real bare JID, as the room's presences paired them:
    # how an archived message is attributed (RoomSender). A cache of the
    # store's occ/ rows.
    variable OccupantJids {}
    # room -> how many occupant-ids the store keeps for it, at most
    # MAX_ROOM_OCCUPANT_IDS.
    variable OccupantCount {}
    typevariable MAX_ROOM_OCCUPANT_IDS 2000

    # Every occupant-id kept for $room, from the store and the cache.
    method ForgetOccupants {room} {
        catch {
            set rows [$store module_prefix $accountId $::xmpp::client::omemo::MUC_MODULE occ/$room/]
            $omemo DeleteRows $::xmpp::client::omemo::MUC_MODULE [dict keys $rows]
        }
        dict unset OccupantJids $room
        dict unset OccupantCount $room
    }

    # An occupant as the room describes it: the occupant-id where the room
    # vouches for one, with the real JID its presence carried (who is a
    # member is muc's). Only in a room that can use OMEMO: any other (a big
    # public one, or one cycling fresh JIDs) would have us keep their
    # occupant-ids for good. A room not known yet is caught up when its
    # disco#info says it is eligible.
    method OnMucPresence {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $omemo RoomEntry $room
        if {[llength [$omemo RoomReasons $room]]} return
        $self TakeOccupant $room [dict get $args -occupant]
    }

    method TakeOccupant {room occ} {
        if {[dict getdef $occ jid ""] eq "" || [catch {jid norm [jid bare [dict get $occ jid]]} real]} {
            return
        }
        set occId [dict getdef $occ occupant_id ""]
        if {$occId ne ""} { $self LearnOccupant $room $occId $real }
    }

    # An occupant-id the room vouched for and the real JID its presence
    # carried, kept: archived messages are attributed by it (RoomSender). The
    # first JID stays: XEP-0421 gives each real JID its own id, so another JID
    # under the same id is the room contradicting itself.
    method LearnOccupant {room occId real} {
        if {[string length $occId] > 128} return
        set known [$self OccupantJid $room $occId]
        if {$known eq $real} return
        if {$known ne ""} {
            jlog warn "OMEMO $room: occupant-id $occId was $known and is now said to be $real;\
                keeping $known"
            return
        }
        if {![dict exists $OccupantCount $room]} {
            set n 0
            catch {
                set n [expr {[llength [$store module_prefix $accountId \
                    $::xmpp::client::omemo::MUC_MODULE occ/$room/]] / 2}]
            }
            dict set OccupantCount $room $n
        }
        if {[dict get $OccupantCount $room] >= $MAX_ROOM_OCCUPANT_IDS} {
            jlog debug "OMEMO $room: $MAX_ROOM_OCCUPANT_IDS occupant-ids kept already; $occId not kept"
            return
        }
        dict set OccupantJids $room $occId $real
        if {![catch {$omemo SetRoomMemory occ/$room/$occId $real}]} {
            dict incr OccupantCount $room
        }
    }

    # The rooms whose occupant-ids may be paired here: those we are in, and
    # those we kept pairs of.
    method OccupantRooms {} { lsort -unique [concat [$omemo OurRooms] [dict keys $OccupantJids]] }

    method OccupantJid {room occId} {
        if {![dict exists $OccupantJids $room $occId]} {
            set v [$omemo RoomMemory occ/$room/$occId]
            if {$v eq ""} { return "" }
            dict set OccupantJids $room $occId $v
        }
        return [dict get $OccupantJids $room $occId]
    }

    # Who wrote a room message: the real bare JID the room gives its occupant,
    # "" when it has not. Live, from the presence under that nick, but where
    # the room vouches for occupant-ids only if the message's id is the
    # presence's (another is a nick that changed hands, or history). Then, and
    # for the archive, by the occupant-id alone. Never by an archived
    # message's nick, nor by anything the occupant wrote (the envelope's
    # <from/>, which is checked against this); a MUX channel's own
    # muc#user <item/> last (ChannelItemSender).
    method RoomSender {room stanza isMam} {
        set accountJid [$omemo AccountJid]
        # One read again (KeyWait) is whose the room said when it came.
        if {[dict exists $stanza omemo_sender]} { return [dict get $stanza omemo_sender] }
        set from [xsearch $stanza -get @from]
        if {![jid valid $from]} { return "" }
        set nick [jid resource $from]
        set occId [$self VouchedId $room $stanza]
        if {!$isMam && $nick ne ""
                && ![catch {$client muc occupant -jid $room -nick $nick} occ]
                && $occ ne "" && [dict getdef $occ jid ""] ne ""} {
            set held [dict getdef $occ occupant_id ""]
            if {$occId eq "" || $held eq "" || $occId eq $held} {
                return [jid norm [jid bare [dict get $occ jid]]]
            }
        }
        if {$occId ne ""} {
            if {![catch {$client muc my_occupant_id -jid $room} mine] && $mine ne "" && $mine eq $occId} {
                return $accountJid
            }
            set known [$self OccupantJid $room $occId]
            if {$known ne ""} { return $known }
        }
        set j [$self ChannelItemSender $room $stanza]
        if {$j ne ""} { return $j }
        # One who writes without being in the room (MUC/Sub): said now, by
        # the room's list of its subscribers; else by the message's one item
        # where the room says the same of its nick, which may have been
        # another's then.
        if {![$self SaidBefore $stanza $isMam]} { return [$self SubscriberOf $room $nick] }
        set j [$self ArchivedItem $room $stanza]
        if {$j eq "" || [$self OtherOccupant $room $j $occId]
                || [$self NickHolder $room $nick $occId] ne $j} { return "" }
        return $j
    }

    # The occupant-id of a message, "" where the room vouches for none.
    method VouchedId {room stanza} {
        if {[catch {$client muc TrustsOccupantId $room} vouched] || !$vouched} { return "" }
        return [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
    }

    # Whether a message is not of now: an archive's, or one of the history a
    # join replays.
    method SaidBefore {stanza isMam} { expr {$isMam || [llength [xsearch $stanza delay -ns urn:xmpp:delay]] > 0} }

    # The real bare JID in the muc#user <item/> of an archived message, "" with
    # none, or more than one. ejabberd's archive puts it there; it counts
    # only together with the room's own word (NickHolder).
    method ArchivedItem {room stanza} {
        if {[llength [$omemo RoomReasons $room]]} { return "" }
        set items [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -gather @jid]
        if {[llength $items] != 1} { return "" }
        set j [lindex $items 0]
        if {$j eq "" || [catch {jid norm [jid bare $j]} j] || ![jid valid $j]} { return "" }
        return $j
    }

    # The real bare JID the room itself gives for $nick: its occupant's, by
    # the presence (none where that has another occupant-id than $occId), else
    # its subscriber's.
    method NickHolder {room nick occId} {
        if {[catch {$client muc occupant -jid $room -nick $nick} occ] || $occ eq ""} {
            return [$self SubscriberOf $room $nick]
        }
        set held [dict getdef $occ occupant_id ""]
        if {[dict getdef $occ jid ""] eq "" || ($occId ne "" && $held ne "" && $occId ne $held)} { return "" }
        return [jid norm [jid bare [dict get $occ jid]]]
    }

    # Whether the room gave $real another occupant-id than $occId: each real
    # JID has one of its own (XEP-0421).
    method OtherOccupant {room real occId} {
        if {$occId eq ""} { return 0 }
        if {$real eq [$omemo AccountJid]} {
            return [expr {![catch {$client muc my_occupant_id -jid $room} mine] && $mine ni [list "" $occId]}]
        }
        foreach {key j} [$store module_prefix $accountId $::xmpp::client::omemo::MUC_MODULE occ/$room/] {
            if {$j eq $real && $key ne "occ/$room/$occId"} { return 1 }
        }
        return 0
    }

    # A message whose sender the room has not named: what it waits by while
    # the room is asked who is subscribed to it, "" where it does not wait:
    # {jid said}, the occupant's address, and whom the item of one not of now
    # names (message.tcl KeyWaitNamed). Such a one waits only where it is
    # sealed for this device and the room's word may still bear the item out.
    method AskSender {room stanza encNode isMam} {
        set from [xsearch $stanza -get @from]
        set said ""
        if {[$self SaidBefore $stanza $isMam]} {
            set said [$self ArchivedItem $room $stanza]
            set nick [jid resource $from]
            if {$said eq "" || [catch {encFromNode $encNode [$omemo device_id]} enc] || ![$omemo KeyedForUs $enc]
                    || [$self OtherOccupant $room $said [$self VouchedId $room $stanza]]
                    || ![catch {$client muc occupant -jid $room -nick $nick} occ] && $occ ne ""
                    || [$self SubscriberOf $room $nick] ne ""} { return "" }
        }
        if {![$self AskRoom $room $from $stanza]} { return "" }
        return [list $from $said]
    }

    method AskRoom {room from stanza} {
        if {[llength [$omemo RoomReasons $room]] || [jid resource $from] eq ""
                || [catch {$client message KeyWaitRoom $from $stanza} ok] || !$ok} { return 0 }
        # A room followed alone was not asked for its members: before its
        # subscribers, so both are known when those are.
        if {[$omemo RoomMemberList $room] eq "none"} { catch {$client muc FetchMembers $room} }
        expr {![catch {$client muc AskSubscribers $room [jid resource $from] [mymethod SenderAsked $room $from]} asked] && $asked}
    }

    method SenderAsked {room from} {
        $client message KeyWaitNamed $from [$self SubscriberOf $room [jid resource $from]]
    }

    # The member of $room, or our own account, that its list of subscribers
    # has under $nick (muc SubscriberJid), "" for none.
    method SubscriberOf {room nick} {
        if {[catch {$client muc SubscriberJid $room $nick} j]
                || ($j ne [$omemo AccountJid] && $j ni [$omemo RoomMembers $room])} { return "" }
        return $j
    }

    # A MUX channel's archived or MUC/Sub copy of a message names its
    # sender's real JID in a muc#user <item jid/> the service puts there
    # (the OM round's IO-1; the service strips any the sender wrote, before
    # relaying and archiving: mux b211480): taken in a channel when no
    # occupant-id this client paired with a JID named someone. The
    # service's word as its member lists and presences are: not checked
    # against the member list as it is now, which at a catch-up is not in
    # yet, or no longer names someone who wrote while we were away and
    # left since (interop IO-3: a third-party member's message filed
    # unreadable). The pairing with the copy's occupant-id is kept, where
    # the room vouches for occupant ids, for the next copy and for a call
    # key's binding (muxvoice Vouch).
    method ChannelItemSender {room stanza} {
        set accountJid [$omemo AccountJid]
        if {![$omemo KnownChannel $room]} { return "" }
        set j [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -get @jid]
        if {$j eq "" || [catch {jid norm [jid bare $j]} j] || ![jid valid $j]} { return "" }
        set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        if {$occId ne "" && $j ne $accountJid
                && ![catch {$client muc TrustsOccupantId $room} vouched] && $vouched} {
            catch {$self LearnOccupant $room $occId $j}
        }
        return $j
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_roomsender { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
