if 0 {
    tacky_omemo_roomplan - the rooms we are in, and whom a send there
    reaches: the OMEMO module's part `roomplan`.

    A send to a room is for every device of every member (PlanRoom): it
    waits for what the room is, for its member list, for their lists and
    keys, each time woken by omemo:<SessionReady> (WakeRoom), and leaves
    out, and names, a member no key is to be had for. A room that never
    says what it is ends the wait after CHANNEL_WAIT_MS (ChannelWait),
    counted from a join that is out.

    The checks it keeps: nothing is written to a room that has not said what
    it is, nor before it is known that no gateway serves it, nor in the
    clear in place of a send that cannot be sealed.

    `down` and `forget` at the connection's end; when an empty list was
    asked again lives on.
}

tacky::type tacky_omemo_roomplan {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    destructor {
        dict for {- w} $ChannelWaits { catch {tacky::clock after cancel [dict get $w timer]} }
        dict for {- ts} $ReAsks { foreach t $ts { catch {tacky::clock after cancel $t} } }
    }

    # Rooms we are in or joining, by room JID, as this connection knows them
    # (who reads them is muc's: MemberList):
    #   profile      the profile the last message went out under
    #   unreachable  {jid reason ...}: whom the last send left out, or who
    #                stopped it when it reached no one else
    #   sent         1 when that send went to the others, 0 when it was not
    #                sent (or left out no one)
    #   shown        the OmemoRoomStatus last emitted
    variable Rooms {}

    # MUX channel -> {since MS timer TOKEN}: the first of its sends that
    # waited for what it is or who reads it (ChannelWait).
    variable ChannelWaits {}
    # member JID -> when PlanRoom last asked again the device lists of a
    # room member who listed none (EMPTY_LIST_RECHECK_MS).
    variable EmptyListAsked {}

    # The rooms we are in.
    method OurRooms {} { dict keys $Rooms }
    method InRoom {room} { dict exists $Rooms $room }
    # What is kept of $room, {} for one we are not in (Rooms); KEY VALUE
    # noted there.
    method RoomHas {room} { dict getdef $Rooms $room {} }
    method RoomNotes {room key value} { dict set Rooms $room $key $value }

    # The room entry, created on first use.
    method RoomEntry {room} {
        if {![dict exists $Rooms $room]} {
            dict set Rooms $room [dict create profile "" unreachable {} sent 0 shown ""]
        }
        return [dict get $Rooms $room]
    }

    # A room's wait ran out (ChannelWait's timer): what waited fails now,
    # and the host hears of it.
    method WaitOver {room} {
        if {[$self WaitFromJoin $room [tacky::clock milliseconds]]} {
            dict set ChannelWaits $room timer [tacky::clock after $::xmpp::client::omemo::CHANNEL_WAIT_MS \
                [mymethod WaitOver $room]]
            return
        }
        $self WakeRoom $room
        $omemo TellRoomNow $room
    }

    method AskWhatItIs {room} {
        # Asked what it is: by the join that is out or made for the line
        # (muc AskRoom), else followed as a channel never joined is.
        # (muc knows itself whether there is a stream to ask on.)
        catch {$client muc AskRoom $room}
        if {[$omemo Online] && ([catch {$client muc is_joined -jid $room} joined] || !$joined)
                && ([catch {$client muc IsKnown $room} known] || !$known)} {
            catch {$client muc FollowChannel $room}
        }
        $self ReAskSoon $room
    }

    # While something waits to hear what $room is, the room is asked again
    # inside the wait (REASK_MS after its start), and at once when it lets
    # us in (OnMucJoined): an answer lost on the way, or a join that came
    # after the first question went unanswered, would otherwise be asked
    # again by muc only after the wait had failed what was written. The
    # chain ends with the wait (ChannelWaitDone).
    typevariable REASK_MS {5000 10000 20000}
    variable ReAsks {}
    method ReAskSoon {room} {
        if {[dict exists $ReAsks $room] || ![$omemo Online]} return
        dict set ReAsks $room [lmap ms $REASK_MS { tacky::clock after $ms [mymethod ReAsk $room] }]
    }
    method ReAsk {room} {
        if {![$omemo Online] || (![$omemo ModePending $room] && "unknown" ni [$omemo RoomReasons $room])} return
        catch {$client muc AskInfoAgain $room}
    }

    # A MUX channel learnt, or its mode changed: what waited to know goes
    # on (or fails), and the host hears of the switch.
    method OnMuxChannel {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || ![$omemo HaveExtension]} return
        if {[dict exists $ChannelWaits $room] && ([$omemo IsClear $room]
                || (![$omemo IsChannel $room] && ![$omemo ModePending $room]))} { $self ChannelWaitDone $room }
        $self WakeRoom $room
        if {[dict exists $Rooms $room]} { $omemo EmitRoomStatus $room }
    }

    # The rooms $jid is a member of (those a message to it is encrypted to):
    # none a gateway serves.
    method RoomsOf {jid} {
        if {[catch {$client muc RoomsOfMember $jid} rooms]} { return {} }
        set out {}
        foreach room $rooms {
            if {![$omemo IsGatewayRoom $room]} { lappend out $room }
        }
        return $out
    }

    # Whether $jid is a member of a room we know.
    method RoomPeer {jid} {
        expr {[llength [$self RoomsOf $jid]] > 0}
    }

    # The room's member list as muc keeps it: {list L members {jid affil ...}}.
    method MemberList {room} {
        if {[catch {$client muc MemberList $room} m]} {
            return [dict create list none members {}]
        }
        return $m
    }

    # none, pending, complete, partial or presence (MemberList).
    method RoomMemberList {room} {
        dict get [$self MemberList $room] list
    }

    # The members a message to $room is encrypted to, less our own account:
    # none in a room a gateway serves.
    method RoomMembers {room} {
        set accountJid [$omemo AccountJid]
        set out {}
        if {[$omemo IsGatewayRoom $room]} { return $out }
        dict for {m affil} [dict get [$self MemberList $room] members] {
            if {$m ne $accountJid && $m ne $room} { lappend out $m }
        }
        return [lsort $out]
    }

    # A member's lists (and through them its bundles), unless known.
    method WarmMember {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![$omemo ListKnown $jid $p]} {
                $omemo FetchDevicelist $jid $p
            }
        }
    }

    method OnMucJoining {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        $self RoomEntry $room
    }

    # Joined: muc asks the member list of a room that can use OMEMO.
    method OnMucJoined {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        $omemo EmitRoomStatus $room
        # Something waits to hear what the room is, and the room has us
        # now: asked at once (ReAsk).
        if {[dict exists $ReAsks $room]} { $self ReAsk $room }
        # What waited for the room's members is driven again from inside,
        # where its lists are asked (PlanRoom).
        if {[$self RoomMemberList $room] in {none pending}} { $self WakeRoom $room }
    }

    # Who else reads $room, for the last gate before a line is written
    # (message.tcl AloneGate): `alone` when its members are known and none
    # but us is among them, `others` when the list names somebody, and
    # `unknown` while the list is not in or was not shown to us from inside
    # (muc MemberList). Not known is not nobody.
    method RoomOthers {room} {
        set room [roomOf $room]
        if {$room eq "" || [$self RoomMemberList $room] in {none pending}} { return unknown }
        expr {[llength [$self RoomMembers $room]] ? "others" : "alone"}
    }

    # The room's members changed (muc MemberList): a new member's lists are
    # fetched, so a send finds them warm; the room's trust_list is its
    # members' and is told, since a member whose device list is known
    # already (a contact read for a 1:1, a room joined earlier) has no list
    # fetch to tell it, and a host that asked before the join holds the
    # empty list of a room with no members yet; a settled list wakes the
    # room's parked sends. The fetches and what is told wait for idle
    # (RoomChanged): a join brings one change per occupant's presence, and
    # each walked every member. A send woken meanwhile fetches the lists it
    # lacks itself (PlanRoom).
    method OnMucMembers {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        set m [$self MemberList $room]
        $omemo RoomChanged $room 1
        if {[dict get $m list] ni {none pending}} { $self WakeRoom $room }
    }

    # Nothing in flight that the room's next send waits on.
    method RoomSettled {room} {
        set accountJid [$omemo AccountJid]
        set jids [dict create $accountJid 1]
        foreach m [$self RoomMembers $room] {
            if {[$omemo BundlesComing $m]} { return 0 }
            dict set jids $m 1
        }
        if {[$omemo BundlesComing $accountJid]} { return 0 }
        expr {![$omemo ListsComing $jids]}
    }

    # Retry the room's parked sends (message.tcl OnOmemoSessionReady takes the
    # room's chat as the peer).
    method WakeRoom {room} {
        $client bus publish omemo:<SessionReady> -jid ${room}?join
    }

    # A member's (or our own) keys moved: wake each settled room it reads.
    method WakeRoomsOf {jid} {
        set accountJid [$omemo AccountJid]
        set rooms [expr {$jid eq $accountJid ? [dict keys $Rooms] : [$self RoomsOf $jid]}]
        foreach room $rooms {
            if {[$self RoomMemberList $room] in {none pending}} continue
            if {![$self RoomSettled $room]} continue
            $self WakeRoom $room
        }
    }

    # The plan of a room message under $ps, as PlanWith makes one for a chat,
    # or raise:
    #   TACKY_OMEMO_NOT_READY           the member list, a device list or a
    #                                   bundle is being fetched
    #   {TACKY_OMEMO_TERMINAL ROOM}     the room is not eligible
    #   {TACKY_OMEMO_TERMINAL MEMBERS}  no member but us can be encrypted
    #                                   to (<MembersUnreachable> says who)
    # A member with no device listed under $ps, or none that can be encrypted
    # to (untrusted, undecided past blind trust, held back by the downgrade
    # rule, no bundle to be had), is left out of the send and the others get
    # it; <MembersUnreachable> -sent 1 and the plan's `left_out` say who,
    # and the row keeps them (Message omemo_left_out). Trust still decides
    # whom a key goes to: nothing is sent to a device it would not be sent
    # to in a chat, and nothing goes in the clear. Only a room where no
    # member but us is reached fails. Each member's devices get
    # their own best profile, so a room of mixed members gets the double
    # envelope.
    method PlanRoom {room ps} {
        set accountJid [$omemo AccountJid]
        # A lobby whose mode is not known yet takes nothing: it waits to
        # hear, whatever is known of the room otherwise.
        $omemo ModeWait $room
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        $omemo RequireOwnListed
        set reasons [$omemo RoomReasons $room]
        # A MUX channel that has not said what it is yet (never joined
        # here, its disco#info to come) waits for it: it is encrypted
        # whatever it turns out to be.
        if {$reasons eq "unknown" && [$omemo IsChannel $room]} {
            # Not joined as XEP-0045 does (the native join alone): followed,
            # so it is asked what it is.
            if {[catch {$client muc is_joined -jid $room} joined] || !$joined} {
                catch {$client muc FollowChannel $room}
            }
            $self ChannelWait $room "the channel $room has not said who reads it yet"
        }
        if {[llength $reasons]} {
            if {[$omemo HeldEncrypted $room $reasons]} {
                # Not known this time what it is: it says at the join, and
                # is waited for as one never heard is (ModeWait).
                if {$reasons eq "unknown"} {
                    $self AskWhatItIs $room
                    $self ChannelWait $room "$room has not said what it is yet" \
                        "the room did not say what it is, and encryption is $::tacky_omemo::HELD_ON for this\
                         chat: switch it off to write there without" UNKNOWN
                }
                return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                    "$room can no longer be encrypted ([join $reasons {, }]): not sent.\
                     Switch encryption off for this chat to write there"
            }
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                "$room cannot use OMEMO ([join $reasons {, }])"
        }
        # An ordinary room followed alone (muc FollowedAlone): its list is
        # asked for a send, and the wait for it has an end as a channel's.
        if {[catch {$client muc FollowedAlone $room} alone]} { set alone 0 }
        # It has said what it is; a channel's wait goes on below.
        if {!$alone && ![$omemo IsChannel $room]} { $self ChannelWaitDone $room }
        # Never encrypted before the room's service has said whether it is a
        # gateway (RoomGateway, asked when the room described itself).
        if {[$omemo GatewayMemory $room] eq ""} {
            if {[$omemo IsChannel $room]} {
                $self ChannelWait $room "whether a gateway serves $room is not known yet"
            }
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "whether a gateway serves $room is not known yet"
        }
        $self RoomEntry $room
        # Those in a room know who wrote from outside it by the occupant id
        # it stamps, or not at all: with none the line would reach them and
        # be read by nobody. It goes once we are in.
        if {$alone && (([catch {$client muc TrustsOccupantId $room} ids]) || !$ids)} {
            $self ChannelWait $room "written from outside the room" \
                "the people there could not read it; join the room to write"
        }
        set list [$self RoomMemberList $room]
        if {$alone && [$client muc MembersStale $room]} { set list none }
        if {$list in {none pending}} {
            # Asked of a room we are in, and of one followed over MUC/Sub
            # alone (muc FetchMembers takes either).
            if {$list eq "none"} {
                if {![catch {$client muc is_joined -jid $room} joined] && $joined} {
                    catch {$client muc FetchMembers $room}
                } elseif {$alone || [$omemo IsChannel $room]} {
                    catch {$client muc FollowChannel $room}
                }
            }
            if {$alone} {
                $self ChannelWait $room "the member list of $room is not in yet" \
                    "the room did not say who reads it"
            }
            if {[$omemo IsChannel $room]} {
                $self ChannelWait $room "the member list of $room is not in yet"
            }
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "the member list of $room is not in yet"
        }
        $self ChannelWaitDone $room
        set members [$self RoomMembers $room]
        set unknown 0
        foreach jid [list $accountJid {*}$members] {
            foreach p $ps {
                if {![$omemo ListKnown $jid $p]} {
                    $omemo FetchDevicelist $jid $p
                    set unknown 1
                }
            }
        }
        if {$unknown} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $room's members are being fetched"
        }
        set left [dict create]
        set reach {}
        set refetched 0
        set now [tacky::clock milliseconds]
        foreach m $members {
            set any 0
            foreach p $ps {
                if {[llength [$omemo ListOf $m $p]]} { set any 1 }
            }
            # An empty list read earlier may be stale: a room's member is
            # seldom a roster contact, whose list changes would reach us
            # (+notify needs a subscription), and a member who signed in
            # after we read theirs (a fresh guest, a new install) is
            # listed now. Asked again once per EMPTY_LIST_RECHECK_MS before
            # they are left out; the send waits for the answer.
            if {!$any && $now - [dict getdef $EmptyListAsked $m -1000000000] >= $::xmpp::client::omemo::EMPTY_LIST_RECHECK_MS} {
                dict set EmptyListAsked $m $now
                foreach p $ps { $omemo FetchDevicelist $m $p }
                set refetched 1
                continue
            }
            if {$any} { lappend reach $m } else { dict set left $m no_devices }
        }
        if {$refetched} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $room's members without devices asked again"
        }
        # A room of us alone is planned for our own devices.
        if {[llength $reach] || ![llength $members]} {
            set r [$omemo Plan $reach $ps $room]
            if {[dict get $r status] eq "no_recipients"} {
                # As for a chat: a member reached by no device is asked once
                # more; the send waits for that, and leaves out whom it
                # still does not reach.
                set wait 0
                foreach m [dict get $r unreached] {
                    if {[$omemo RefetchForSend $m $ps]} { set wait 1 }
                    dict set left $m no_usable_device
                }
                if {$wait} {
                    return -code error -errorcode TACKY_OMEMO_NOT_READY \
                        "fetching keys for $room's members again"
                }
                set reach [lmap m $reach { if {[dict exists $left $m]} continue; set m }]
                if {[llength $reach]} { set r [$omemo Plan $reach $ps $room] }
            }
            switch -- [dict get $r status] {
                not_ready {
                    $omemo FetchMissing $r 0
                    jlog debug "OMEMO encrypt -> $room: not ready\
                        ([llength [dict get $r missing_bundles]] bundle(s) to fetch)"
                    return -code error -errorcode TACKY_OMEMO_NOT_READY \
                        "fetching keys for $room's members"
                }
                ok {
                    if {[llength $reach] || ![llength $members]} {
                        set used [lmap t [dict get $r targets] { lindex $t 2 }]
                        jlog debug "OMEMO encrypt -> $room: [llength $reach] of\
                            [llength $members] member(s), [llength [dict get $r targets]]\
                            device(s) ([join $used { }])"
                        # The room's list as this send saw it, before the
                        # send is told: a device that came in this burst
                        # waits for idle otherwise (RoomChanged).
                        $omemo FlushRoom $room
                        $self RoomSent $room [expr {"v2" in $used ? "v2" : "legacy"}] $left
                        dict set r left_out [lsort [dict keys $left]]
                        return $r
                    }
                }
            }
        }
        $self RoomLeftOut $room $left 0
        return -code error -errorcode {TACKY_OMEMO_TERMINAL MEMBERS} \
            "not sent to $room: no usable OMEMO device for [join [dict keys $left] {, }]"
    }

    # A MUX channel's sends wait for what it is and who reads it (its
    # disco#info, whether a gateway serves it, its member lists) for
    # CHANNEL_WAIT_MS at most from the first send that waited: then the
    # room is woken, and that send and every later one fail (`encrypt`,
    # TERMINAL ROOM) until the channel answers, rather than stay parked
    # with nothing said. Raises NOT_READY with $why while the time runs.
    #
    # The time runs on a live stream alone (since 1.5.0-rc1): offline
    # nothing can answer, so a send made then waits for the next stream and
    # the wait starts with it (OnDisconnect drops the waits); the bound on
    # a send that never gets out stays message.tcl's ParkedTooLong.
    method ChannelWait {room why {failed ""} {code ""}} {
        if {![$omemo Online] || [catch {$client conn state} state] || $state ne "connected"} {
            $self ChannelWaitDone $room
            return -code error -errorcode TACKY_OMEMO_NOT_READY "$why (offline)"
        }
        if {$failed eq ""} { set failed "the channel did not say who reads it" }
        set now [tacky::clock milliseconds]
        if {![dict exists $ChannelWaits $room]} {
            dict set ChannelWaits $room [dict create since $now first $now \
                timer [tacky::clock after $::xmpp::client::omemo::CHANNEL_WAIT_MS [mymethod WaitOver $room]]]
        }
        $self WaitFromJoin $room $now
        if {$now - [dict get $ChannelWaits $room since] >= $::xmpp::client::omemo::CHANNEL_WAIT_MS} {
            jlog warn "OMEMO $room: $why after [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS / 1000}] s; not sent"
            return -code error -errorcode [list TACKY_OMEMO_TERMINAL ROOM {*}$code] \
                "not sent to $room: $failed ($why)"
        }
        return -code error -errorcode TACKY_OMEMO_NOT_READY $why
    }

    # A room we mean to be in and are not (its service away, the join waiting
    # its turn) can not say anything of itself: the wait's time starts when we
    # are in, or CHANNEL_OUT_WAIT_MS after it began. 1 when it starts at $now.
    method WaitFromJoin {room now} {
        if {![dict exists $ChannelWaits $room]} { return 0 }
        if {[catch {$client muc OutForNow $room} out]} { set out 0 }
        set was [dict getdef $ChannelWaits $room out 0]
        dict set ChannelWaits $room out $out
        if {$now - [dict get $ChannelWaits $room first] >= $::xmpp::client::omemo::CHANNEL_OUT_WAIT_MS
                || (!$out && !$was)} { return 0 }
        dict set ChannelWaits $room since $now
        return 1
    }

    # The channel answered: the next wait starts afresh.
    method ChannelWaitDone {room} {
        if {[dict exists $ReAsks $room]} {
            foreach t [dict get $ReAsks $room] { catch {tacky::clock after cancel $t} }
            dict unset ReAsks $room
        }
        if {![dict exists $ChannelWaits $room]} return
        catch {tacky::clock after cancel [dict get $ChannelWaits $room timer]}
        dict unset ChannelWaits $room
    }

    # A send that went out: under which profile, and whom it left out.
    method RoomSent {room p {left {}}} {
        # A message of ours is written under OMEMO, which PlanRoom lets
        # happen in a room eligible now alone: the room was encrypted here
        # from this moment, whether its reflection comes or not, and
        # whatever becomes of the history (WasEncrypted). Nobody but us
        # causes this.
        $omemo NoteEncrypted $room
        dict set Rooms $room profile $p
        if {[dict size $left]} {
            $self RoomLeftOut $room $left 1
            return
        }
        dict set Rooms $room unreachable {}
        dict set Rooms $room sent 0
        # A send changes neither the members nor their keys: made anew and
        # compared only when something behind it changed.
        if {[$omemo shown $room -] ne ""
                && [dict getdef $Rooms $room facts ""] eq [$omemo RoomFacts $room]} return
        $omemo EmitRoomStatus $room
    }

    # Who a send left out ($sent 1: it went to the others) or who stopped it
    # ($sent 0: no one else was reached), told once per send.
    method RoomLeftOut {room left sent} {
        set list [$self UnreachableList $left]
        dict set Rooms $room unreachable $left
        dict set Rooms $room sent $sent
        jlog warn "OMEMO $room: [expr {$sent ? "sent, leaving out" : "not sent; no usable device for"}]\
            [join [lmap e $list {format %s:%s [dict get $e jid] [dict get $e reason]}] {, }]"
        $client emit omemo <MembersUnreachable> -jid $room -members $list -sent $sent
        $omemo EmitRoomStatus $room
    }

    method UnreachableList {left} {
        set out {}
        foreach m [lsort [dict keys $left]] {
            lappend out [dict create jid $m reason [dict get $left $m]]
        }
        return $out
    }
    # We left $room.
    method left {room} { dict unset Rooms $room }

    # The connection is gone: no channel's wait runs without a stream
    # (down); and later in the disconnect the rooms we were in (forget).
    method down {} { foreach room [dict keys $ChannelWaits] { $self ChannelWaitDone $room } }
    method forget {} { set Rooms {} }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_roomplan { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
