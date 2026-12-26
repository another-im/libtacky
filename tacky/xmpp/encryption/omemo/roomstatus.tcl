if 0 {
    tacky_omemo_roomstatus - the trust lists and the rooms' status told to
    the host: the OMEMO module's part `roomstatus`.

    A <TrustList> is told of a JID, and of each room it is in; a room's
    <RoomStatus> says whether it is encrypted, for whom, and who needs the
    user (MemberKeys). A decision is told at once. What lists and bundles
    bring is looked at once at idle, and while more of it is on its way told
    at most every TRUST_TELL_MS (TellHeld); who a room's members are is
    never held.

    Counted is every change of what a status is made of (Changed), so that a
    send compares facts and does not make the status anew (RoomFacts).

    `down` and `forget` at the connection's end.
}

tacky::type tacky_omemo_roomstatus {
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
        tacky::clock after cancel $RoomsFlushToken
    }

    # Counted up at each change of what a room's status and a chat's
    # versions are made of here: a device's row, a list, a bundle that
    # could or could not be had, a session made or gone (RoomFacts).
    variable Facts 0

    # Rooms whose <TrustList> and <RoomStatus> wait for the idle flush
    # (RoomChanged): room -> 1 when its members' lists are warmed first; and
    # the flush's `after idle`.
    variable RoomsDirty {}
    variable RoomsFlushToken ""
    # The JIDs whose <TrustList> waits likewise, for bundles that came
    # (TakeBundle), when each of either kind was last told (clock-ms), and
    # whether RoomsFlushToken is the later look at what is held (HeldLook).
    variable JidsDirty {}
    variable TrustToldAt {}
    variable HeldLook 0

    # <TrustList> for $jid, and for each room it reads. $defer 1 (a list or
    # a bundle in, nothing decided) has each room's told once at idle
    # (RoomChanged): a room's list is every member's devices, and joining a
    # room of M members brings M lists, which told one by one were M lists
    # of up to M members each. A key or trust that changed is told at once.
    method EmitTrustList {jid {defer 0}} {
        dict unset JidsDirty $jid
        dict set TrustToldAt $jid [tacky::clock milliseconds]
        $client emit omemo <TrustList> -jid $jid -trustList [$omemo trust_list -jid $jid]
        # A trust decision or a list moves the versions a send would use.
        $omemo RefreshChatState $jid
        foreach room [$omemo RoomsOf $jid] {
            if {![$omemo InRoom $room]} continue
            if {$defer} {
                $self RoomChanged $room
            } else {
                $client emit omemo <TrustList> -jid $room -trustList [$omemo trust_list -jid $room]
                $self EmitRoomStatus $room
            }
        }
    }

    # $room's <TrustList> and status told at idle, once for a burst of
    # changes (muc's PeopleChanged does the same for its people); $warm 1
    # has its members' lists fetched first (OnMucMembers).
    method RoomChanged {room {warm 0}} {
        dict set RoomsDirty $room [expr {$warm || [dict getdef $RoomsDirty $room 0]}]
        $self FlushSoon
    }

    # $jid's <TrustList> is told with the next look, or once no more of it
    # is on its way (TellHeld); what was held for that is looked at now.
    method TellLater {jid} {
        dict set JidsDirty $jid 1
        $self FlushSoon
    }
    method TellNowWhatWaits {} {
        if {$HeldLook && ([dict size $JidsDirty] || [dict size $RoomsDirty])} { $self FlushSoon }
    }

    # What waits is looked at once at idle, or after $ms (what TellHeld
    # held); an idle look comes before a later one.
    method FlushSoon {{ms idle}} {
        if {$RoomsFlushToken ne ""} {
            if {$ms ne "idle" || !$HeldLook} return
            tacky::clock after cancel $RoomsFlushToken
        }
        set HeldLook [expr {$ms ne "idle"}]
        set RoomsFlushToken [tacky::clock after $ms [mymethod FlushRooms]]
    }

    method FlushRooms {} {
        set RoomsFlushToken ""
        set wait 0
        foreach jid [dict keys $JidsDirty] {
            set held [$self TellHeld $jid [$omemo BundlesComing $jid]]
            if {!$held} { $self FlushJid $jid } elseif {$held > $wait} { set wait $held }
        }
        foreach room [dict keys $RoomsDirty] {
            # Who its members are is told at once, as muc tells its people:
            # only what lists and bundles bring is held.
            set members [dict get $RoomsDirty $room]
            $self WarmRoom $room
            set held 0
            if {!$members} { set held [$self TellHeld $room [expr {![$omemo RoomSettled $room]}]] }
            if {!$held} { $self FlushRoom $room } elseif {$held > $wait} { set wait $held }
        }
        if {$wait} { $self FlushSoon $wait }
    }

    # How long (ms) the telling of $key's trust list is held: 0 when nothing
    # of it is on its way ($coming), or it was not told in TRUST_TELL_MS.
    method TellHeld {key coming} {
        if {!$coming || ![dict exists $TrustToldAt $key]} { return 0 }
        set gone [expr {[tacky::clock milliseconds] - [dict get $TrustToldAt $key]}]
        set every $::xmpp::client::omemo::TRUST_TELL_MS
        expr {$gone >= 0 && $gone < $every ? $every - $gone : 0}
    }

    # $jid's <TrustList>, if it waits.
    method FlushJid {jid} {
        if {![dict exists $JidsDirty $jid]} return
        dict unset JidsDirty $jid
        $self EmitTrustList $jid 1
    }

    # The lists of $room's members fetched, when it is marked for that.
    method WarmRoom {room} {
        if {![dict getdef $RoomsDirty $room 0]} return
        dict set RoomsDirty $room 0
        if {![$omemo InRoom $room] || ![$omemo IdentityLoaded] || [llength [$omemo RoomReasons $room]]} return
        foreach jid [$omemo RoomMembers $room] {
            if {[catch {$omemo WarmMember $jid} err]} { jlog warn "OMEMO $room: $jid's device lists not asked: $err" }
        }
    }

    # $room's <TrustList> and status, if they wait for the idle flush: told
    # now, and no longer at idle. A send calls it before it is told as sent
    # (PlanRoom), so the room's list never trails the devices a message went
    # to; what changes meanwhile marks the room again.
    method FlushRoom {room} {
        if {![dict exists $RoomsDirty $room]} return
        $self WarmRoom $room
        dict unset RoomsDirty $room
        # Left meanwhile: nothing to tell (OnMucLeft drops it too).
        if {![$omemo InRoom $room]} return
        if {[catch {
            $client emit omemo <TrustList> -jid $room -trustList [$omemo trust_list -jid $room]
            dict set TrustToldAt $room [tacky::clock milliseconds]
            $self EmitRoomStatus $room
        } err]} {
            jlog warn "OMEMO $room: its trust list and status not told: $err"
        }
    }

    method Changed {} { incr Facts }
    method FactsNow {} { return $Facts }

    # What $room's status (RoomStatus) and its chat's state (ChatState) are
    # made of, to be compared: equal, both are as they were told.
    method RoomFacts {room} {
        set st [$omemo RoomHas $room]
        if {[catch {$client muc GuestMarks $room} guests]} { set guests {} }
        list $Facts [$omemo RoomReasons $room] [$omemo MemberList $room] $guests \
            [$omemo blind_trust] [$omemo ExplicitChoice $room] [$omemo ModeOf $room?join] \
            [$omemo IsRoomEnabled $room] [$omemo ModePending $room] [$omemo IsChannel $room] \
            [$omemo OnlyUnheard $room] [dict getdef $st profile ""] \
            [dict getdef $st unreachable {}] [dict getdef $st sent 0]
    }

    # {jid eligible reasons enabled offered member_list members attention
    # profile unreachable unreachable_sent}. offered: whether there is a switch to show (the
    # room qualifies, or it is on and can be switched off). members: each
    # member's MemberKeys, those needing attention first, then by JID.
    method RoomStatus {room} {
        set reasons [$omemo RoomReasons $room]
        # A pending room (chat_state mode_pending) says `unknown` here too,
        # also where its features are kept and only its mode is not said.
        if {"unknown" ni $reasons && [$omemo ModePending $room]} { set reasons [linsert $reasons 0 unknown] }
        set st [$omemo RoomHas $room]
        set enabled [$omemo IsRoomEnabled $room]
        # A room that has only not said what it is yet is no channel: its
        # switch is there (OnlyUnheard).
        set channel [expr {[$omemo IsChannel $room] && ![$omemo OnlyUnheard $room]}]
        # Those needing attention first, each part by JID: RoomMembers comes
        # sorted, so a stable split is that order (a comparison per pair, a
        # Tcl lambda each, was most of a big room's status).
        set first {}
        set rest {}
        # The setting read once, not per member's device (Usable).
        set blind [$omemo blind_trust]
        foreach m [$omemo RoomMembers $room] {
            set k [$self MemberKeys $room $m $blind]
            if {[dict get $k attention]} { lappend first $k } else { lappend rest $k }
        }
        set attention [llength $first]
        set members [list {*}$first {*}$rest]
        return [dict create \
            jid         $room \
            eligible    [expr {![llength $reasons]}] \
            reasons     $reasons \
            enabled     $enabled \
            offered     [expr {!$channel && ($enabled || ![llength $reasons])}] \
            channel     $channel \
            member_list [$omemo RoomMemberList $room] \
            members     $members \
            attention   $attention \
            profile     [dict getdef $st profile ""] \
            unreachable [$omemo UnreachableList [dict getdef $st unreachable {}]] \
            unreachable_sent [expr {[dict size [dict getdef $st unreachable {}]]
                && [dict getdef $st sent 0]}]]
    }

    # A member's keys as a room message sees them: {jid keys trusted undecided
    # untrusted compromised attention reason}, counting devices still listed.
    # reason: why the last send left them out (or, reaching no one else,
    # failed), "" if it did not.
    # attention: it did, or no device of theirs would be encrypted
    # to, or an undecided one would hold a send up, or a key of theirs is
    # compromised.
    method MemberKeys {room member {blind ""}} {
        set verified [$omemo AnyVerified $member]
        set guest [$omemo IsGuestIn $room $member $verified]
        set k [dict create jid $member keys 0 trusted 0 undecided 0 \
            untrusted 0 compromised 0 guest $guest]
        set usable 0
        set held 0
        if {[$omemo IdentityLoaded]} {
            foreach row [$omemo Devices $member] {
                if {![dict get $row active] || [dict get $row fingerprint] eq ""} continue
                set trust [dict get $row trust]
                dict incr k keys
                dict incr k $trust
                if {[$omemo Usable $member [dict get $row device] $verified $blind $room $guest]} {
                    incr usable
                } elseif {$trust eq "undecided"} {
                    incr held
                }
            }
        }
        set reason [dict getdef [$omemo RoomHas $room] unreachable $member ""]
        dict set k attention [expr {$reason ne "" || !$usable || $held
            || [dict get $k compromised] > 0}]
        dict set k reason $reason
        return $k
    }

    # A muc person's `keys`: a member's MemberKeys where the room can use
    # OMEMO, {} otherwise and for us.
    method PersonKeys {room real} {
        set accountJid [$omemo AccountJid]
        set room [jid norm $room]
        if {$real eq "" || $real eq $accountJid || ![$omemo IdentityLoaded]} { return {} }
        if {![dict exists [dict get [$omemo MemberList $room] members] $real]} { return {} }
        if {[llength [$omemo RoomReasons $room]]} { return {} }
        return [$self MemberKeys $room $real]
    }

    # <RoomStatus> when it says something new; the room's people change with
    # it.
    # $always: told also when nothing in it changed (TellRoomNow).
    method EmitRoomStatus {room {always 0}} {
        # Its members' lists and trust are its versions too.
        $omemo RefreshChatState $room
        set facts [$self RoomFacts $room]
        set status [$self RoomStatus $room]
        if {[$omemo InRoom $room]} {
            $omemo RoomNotes $room facts $facts
            if {!$always && [dict get [$omemo RoomHas $room] shown] eq $status} return
            $omemo RoomNotes $room shown $status
        }
        $client emit omemo <RoomStatus> -jid $room -status $status
        catch {$client muc PeopleChanged $room}
    }

    # room_status -jid $room.
    method room_status {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} { return -code error "not a room JID: [dict get $args -jid]" }
        return [$self RoomStatus $room]
    }
    # We left $room; and what waits is of keys or of rooms that are gone
    # (at a connection's end `down` has told the JIDs that waited: none is
    # left to forget).
    method left {room} { dict unset RoomsDirty $room }
    method forget {} {
        set RoomsDirty {}
        set JidsDirty {}
    }

    # The connection is gone: what bundles brought is told of the lists they
    # came for, while those are here.
    method down {} {
        foreach jid [dict keys $JidsDirty] { $self FlushJid $jid }
        set TrustToldAt {}
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_roomstatus { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
