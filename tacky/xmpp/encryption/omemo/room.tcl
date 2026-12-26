if 0 {
    tacky_omemo_room - what a room is: the OMEMO module's part `room`.

    Whether a JID is a room (IsRoom); why it may not be encrypted
    (RoomReasons: not members-only, not non-anonymous, a gateway's, a clear
    channel, not heard yet); and whether it is (IsRoomEnabled): a MUX
    channel always, an eligible room unless switched off. muc says what a
    room said of itself, mux what a channel is; with no answer each
    question has its own.

    The checks it keeps: a room encrypted once is never written to in the
    clear because it changed, or says it did, or because the store cannot
    say (WasEncrypted, HoldIfEncrypted): the user alone switches it off; a
    room not heard yet waits (ModeWait) and is no eligible one; a gateway's
    room is kept as such (module omemo_muc).
}

tacky::type tacky_omemo_room {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo_muc).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # room -> whether a gateway serves it, as its omemo_muc row says
    # (IsGatewayRoom); written through by SetRoomMemory, dropped on a
    # rollback.
    variable GatewayOf {}

    # While archivepage.tcl files an archive page (its Memo): room JID ->
    # IsRoom's answer for PmRoom, once a page rather than once a result
    # (PmRoom asks for every 1:1 message from a full JID, a bookmark read
    # and a module_state read each); "" outside a page.
    variable RoomMemoOf ""

    # The room rows the burst wrote are gone with it.
    method RoomRowsRolledBack {} {
        set GatewayOf {}
        set EncryptedRooms {}
    }

    # Whether $jid names a room: a room chat (?join), a room this connection
    # is in or joining, a bookmarked one, or one muc remembers having said
    # what it is (PrivacyOf). A test's client may have no muc or bookmarks.
    method RoomMemo {on} {
        set RoomMemoOf [expr {$on ? [dict create {} 0] : ""}]
    }

    # IsRoom for PmRoom, memoized while a page is filed.
    method PmRoomIs {jid} {
        if {$RoomMemoOf ne "" && [dict exists $RoomMemoOf $jid]} {
            return [dict get $RoomMemoOf $jid]
        }
        set is [$self IsRoom $jid]
        if {$RoomMemoOf ne ""} { dict set RoomMemoOf $jid $is }
        return $is
    }

    method IsRoom {jid} {
        if {[string match {*\?join} $jid]} { return 1 }
        set room [roomOf $jid]
        if {$room eq "" || [jid resource $jid] ne ""} { return 0 }
        if {[$omemo InRoom $room]} { return 1 }
        if {![catch {$client muc IsKnown $room} known] && $known} { return 1 }
        # A MUX channel known from its room's node, never joined yet.
        if {[$self KnownChannel $room] || [$self IsClear $room]} { return 1 }
        if {![catch {$client bookmarks Row $room} bm] && $bm ne ""} { return 1 }
        # One followed over MUC/Sub alone: a private message to its occupant is
        # no contact's full JID, to be parked for OMEMO keys the room has none of.
        if {![catch {$client muc Subscribed $room} sub] && $sub} { return 1 }
        expr {![catch {$client muc PrivacyOf $room} p] && [dict get $p known]}
    }

    # A row of the group-chat memory (module omemo_muc), "" for none.
    method RoomMemory {key} {
        if {[catch {$omemo Text $::xmpp::client::omemo::MUC_MODULE $key} v]} {
            return ""
        }
        return $v
    }

    method SetRoomMemory {key value} {
        if {[$self RoomMemory $key] ne $value} {
            $omemo PutText $::xmpp::client::omemo::MUC_MODULE $key $value
        }
        # Also when the row held it already: the cache may not (a read that
        # failed before).
        if {[string match gateway/* $key]} {
            dict set GatewayOf [string range $key [string length gateway/] end] $value
        }
    }

    # The gateway/ row of $room ("" for none, else 0 or 1), read once: every
    # presence of every room asks it (OnMucPresence, RoomReasons). Its one
    # writer is SetRoomMemory, which keeps it; a rollback drops it. A read
    # that fails answers "" and is not remembered, or the room would stay
    # "not known yet" (PlanRoom) until a restart.
    method GatewayMemory {room} {
        if {[dict exists $GatewayOf $room]} { return [dict get $GatewayOf $room] }
        if {[catch {$omemo Text $::xmpp::client::omemo::MUC_MODULE gateway/$room} v]} {
            return ""
        }
        dict set GatewayOf $room $v
        return $v
    }

    # Why a room cannot use OMEMO, as words ({} when it can):
    #   unknown           it has not said what it is (not joined this
    #                     connection and never seen, or its disco#info
    #                     unanswered)
    #   not_members_only  anyone may join, so the readers are not known
    #   anonymous         it does not give us its occupants' real JIDs
    #   gateway           a gateway serves it (its service's disco names a
    #                     gateway identity, RoomGateway): the gateway relays
    #                     the text to its network and could not read it
    #                     encrypted, so OMEMO is impossible there, as in a
    #                     1:1 chat with a gateway's user
    #   clear_channel     a MUX channel made without encryption (mux
    #                     IsClearChannel, since 1.5.0-beta1): never encrypted
    #                     into, whatever was chosen or its privacy is
    # The room's privacy is the muc module's (RoomReasons: from its
    # disco#info this connection, else from what it last said, so a message
    # written to a private room before the join is encrypted and waits for
    # the join); this module reads it and adds whether a gateway serves it.
    method RoomReasons {room} {
        if {[catch {$client muc RoomReasons $room} reasons]} { set reasons {unknown} }
        if {[$self IsGatewayRoom $room]} { lappend reasons gateway }
        if {[$self IsClear $room]} { lappend reasons clear_channel }
        return $reasons
    }

    # Whether $room is a MUX channel other than a room's lobby (mux
    # SealedByOmemo; the OM round's ruling, 2026-11-28): an OMEMO room
    # that cannot be switched off, whose sends never go in the clear. An
    # error is no "no": a room mux cannot tell of is encrypted.
    method IsChannel {room} {
        # As the room it is: a bare JID on a gateway's domain may be a person's.
        if {![catch {$client ask of sealsAsChannel $room?join} c]} { return $c }
        $self NotOrdinary $room
    }

    # IsChannel where the question is whether a JID is a room at all
    # (IsRoom), or whose word is taken for a sender (ChannelItemSender,
    # muxvoice Vouch): an error makes no contact a room, and vouches for
    # nobody.
    method KnownChannel {jid} {
        $client ask of vouchesItems $jid
    }

    # A MUX channel in the clear (mux IsClearChannel).
    method IsClear {room} {
        $client ask of everClear $room
    }

    # A room's own address on a MUX service that has not said yet whether
    # its lobby is encrypted (mux ModePending, mux-0 §6.4 rule 1; since
    # 1.5.0-rc1): nothing with content goes there until it has, encrypted
    # or not.
    method ModePending {room} {
        if {![catch {$client ask of modeUnsaid $room?join} p]} { return $p }
        $self NotOrdinary $room
    }

    # What stands for a word about $room that nobody can give: a yes, it is
    # taken for a channel, one not heard yet; but a no for a room that itself
    # said it is an ordinary one, which hangs on nobody's word.
    method NotOrdinary {room} {
        expr {[catch {$client muc SaidOrdinary $room} said] || !$said}
    }

    # Whether nothing says yet what $room is, for the question whether its
    # lines go encrypted (since 1.5.0-rc1): it has never told this device
    # (muc Heard: no disco#info of this connection, nothing kept, no
    # refusal while it has us), no gateway is known to serve it, and the
    # user has not chosen for the chat. A fresh device knows a room by its
    # bookmark alone; what is written before the room's first answer waited
    # for the join and then went as the row was stamped, in the clear, and
    # its files had gone up so. Now such a room is pending as a MUX lobby
    # that has not said its mode is (mux ModePending asks here), and goes by
    # what it says: a members-only, non-anonymous room encrypted, any other
    # in the clear as before.
    #
    # The user's switch comes first: off, the room is written to in the
    # clear at once; on, it is under OMEMO by the chat's own rule and waits
    # for the room as before. A guest encrypts in no plain room, and a
    # build without the ratchet in none at all: nothing to wait for.
    method RoomUnheard {room} {
        if {![$omemo HaveExtension] || [catch {jid norm [roomOf $room]} room] || $room eq ""} { return 0 }
        if {[$omemo ExplicitChoice $room] ne "" || [$self GatewayMemory $room] eq "1"} { return 0 }
        if {![catch {$client anonymous} anon] && $anon} { return 0 }
        # A client without rooms has none to wait for; where muc cannot
        # say, the room is not taken as heard: an error is no permission
        # to write in the clear.
        if {[catch {$client has muc} m] || !$m} { return 0 }
        expr {[catch {$client muc Heard $room} heard] || !$heard}
    }

    # A room pending for that reason alone (the question onlyUnheard): one on no MUX
    # service, where the user's switch is a way out.
    method OnlyUnheard {room} {
        $client ask of onlyUnheard $room
    }

    # What says what $room is changed on our side (the user's switch, a
    # gateway learnt): whoever holds something back for it looks again.
    method TellHeard {room} { catch {$client bus publish omemo:<RoomHeard> -jid $room} }

    # mux:<ModeSettled>: the room is pending no more; the host hears what
    # the chat is now.
    method OnModeSettled {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || ![$omemo HaveExtension]} return
        $self TellRoomNow $room
    }

    # <RoomStatus> and <ChatState> of $room, whether anything in them
    # changed or not: a host that waits for a room to say what it is
    # (reasons `unknown`, chat_state mode_pending) hears that the wait is
    # over when the room has said, encrypted or in the clear, when the wait
    # ran out (the bound), and when the user switched.
    method TellRoomNow {room} {
        catch {$omemo EmitRoomStatus $room 1}
        catch {$omemo EmitChatState $room}
    }

    # Returns once $room's mode is known; while it is pending (ModePending)
    # raises as ChannelWait does: NOT_READY while the room is asked, and
    # {TERMINAL ROOM} once it has not said for CHANNEL_WAIT_MS of a live
    # stream. Every sender of content to a room passes here before anything
    # is built (PlanRoom; message.tcl's own gates for what would go in the
    # clear).
    #
    # Two more of a lobby's states end here (mux.tcl): one that names an
    # encryption this version does not know takes nothing at all ({TERMINAL
    # ROOM}), and one where the user must choose first (mux LobbyChoice
    # `required`, mux-0 §6.4 rule 4) waits for the choice, however long.
    method ModeWait {room} {
        set room [roomOf $room]
        if {$room eq ""} return
        if {[$client ask of sealedUnknown $room?join]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                "not sent to $room: it is encrypted in a way this version does not know"
        }
        # No answer, or none of the three, is taken as `required`: a lobby in
        # the clear takes no line the user has not chosen that for.
        if {[catch {$client ask of lobbyChoice $room?join} c] || $c ni {"" ask}} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "whether to go on encrypting in $room is the user's to choose first"
        }
        if {![$self ModePending $room]} return
        # Asked already by the join we are back with, which its one answer
        # ends: no bound that fails what waits (muc RejoinAsks).
        if {![catch {$client muc RejoinAsks $room} once] && $once} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "$room has not said yet whether it is as open as it was"
        }
        $omemo AskWhatItIs $room
        $omemo ChannelWait $room "whether $room is encrypted is not known yet" \
            "the room did not say whether it is encrypted" UNKNOWN
    }

    # Whether a gateway serves $room, as last known (RoomGateway).
    method IsGatewayRoom {room} {
        expr {[$self GatewayMemory $room] eq "1"}
    }

    # Whether OMEMO is on for a room: eligible, and not switched off. On by
    # default, as in Conversations: a members-only room whose members are all
    # known is the conversation its members expect to be private.
    method IsRoomEnabled {room} {
        if {![$omemo HaveExtension]} { return 0 }
        # A MUX channel is always encrypted, whatever was chosen or what it
        # says of itself (PlanRoom fails its sends closed when it cannot
        # be): no switch, never the clear.
        # (So is a lobby that has not said its mode yet, mux ModePending,
        # which mux SealedByOmemo answers 1 for: what is written waits for
        # the answer, PlanRoom ModeWait, and is judged again by it,
        # message.tcl lobby rejudge.)
        if {[$self IsChannel $room]} { return 1 }
        $self RoomRule $room
    }

    # IsRoomEnabled by the room's own rule alone, whatever mux says of its
    # address: what the room said of itself (this connection, else kept)
    # and the user's switch. message.tcl asks it for a lobby whose mode is
    # pending: a line the rule itself puts under OMEMO is not one written
    # so for the pending mode alone (lobby note).
    method RoomRule {room} {
        set reasons [$self RoomReasons $room]
        if {[llength $reasons]} {
            # A room that was encrypted here stays on whatever it, or its
            # service, says of itself now (WasEncrypted): its sends fail
            # (PlanRoom) until the user switches it off.
            # So does one the user switched on (HeldEncrypted).
            return [$self HeldEncrypted $room $reasons]
        }
        set v [$omemo ExplicitChoice $room]
        expr {$v eq "" ? 1 : $v}
    }

    # Whether $room was encrypted with OMEMO here: a message of ours was
    # written under OMEMO (RoomSent), or one that came was opened
    # while the room was one OMEMO is on in (members-only and
    # non-anonymous as it said then, or a MUX channel). Remembered with the
    # room (omemo_muc encrypted/$room), so a cleared history does not
    # forget it. A room of before this rule is judged by its history: our
    # own OMEMO rows count; rows that came count only while what the room
    # last said of itself (muc's kept features) is eligible, and are taken
    # into the room's memory at the moment it says otherwise (OnMucPrivacy).
    # A message that came into a room not eligible never counts: no
    # stranger in a public room holds it to OMEMO. Rows of another
    # encryption (a Matrix gateway room's Megolm) are not OMEMO's.
    # Since 1.5.0-rc1.
    #
    # Such a room is never written to in the clear by anybody's word but
    # the user's: not when its service starts to name itself a gateway,
    # nor when the room says it is no longer members-only or shows no
    # addresses any more. IsRoomEnabled stays on there, PlanRoom fails
    # what is written, and `set_enabled 0` is the one way to the clear.
    # A room never encrypted here goes as it says, as before.
    variable EncryptedRooms {}
    method WasEncrypted {room} {
        if {[dict exists $EncryptedRooms $room]} { return [dict get $EncryptedRooms $room] }
        set was [expr {[$self RoomMemory encrypted/$room] eq "1"}]
        if {!$was} {
            # A store that cannot say is no word that it never was.
            if {[catch {$client message messagestore wasEncrypted ${room}?join omemo 1} was]} { return 1 }
            if {!$was && ![catch {$client muc RoomReasons $room 1} kept] && ![llength $kept]} {
                if {[catch {$client message messagestore wasEncrypted ${room}?join omemo} was]} { return 1 }
            }
            if {$was} { catch {$self SetRoomMemory encrypted/$room 1} }
        }
        dict set EncryptedRooms $room $was
        return $was
    }

    # The room, eligible until now, says it is not any more: whatever was
    # encrypted in it here holds it (WasEncrypted), a message that came too.
    method HoldIfEncrypted {room} {
        if {[dict getdef $EncryptedRooms $room 0]} return
        if {[catch {$client message messagestore wasEncrypted ${room}?join omemo} was] || $was} {
            $self NoteEncrypted $room
        }
    }

    # Whether a room not eligible for $reasons is held to OMEMO all the
    # same: it was encrypted here (WasEncrypted), or the user switched
    # OMEMO on in it, which holds as in a chat with a contact (their word
    # is not undone by the room's). Never one the user switched off, nor a
    # MUX channel made in the clear, which is never encrypted into.
    method HeldEncrypted {room reasons} {
        if {"clear_channel" in $reasons} { return 0 }
        set v [$omemo ExplicitChoice $room]
        expr {$v ne "0" && ($v eq "1" || [$self WasEncrypted $room])}
    }

    # A message of ours was written to $room under OMEMO, or one was
    # opened while OMEMO is on there.
    method NoteEncrypted {room} {
        if {[dict getdef $EncryptedRooms $room 0]} return
        dict set EncryptedRooms $room 1
        catch {$self SetRoomMemory encrypted/$room 1}
    }

    # Whether $room's service is a gateway, asked of the service once a
    # session (roster IfGateway) whenever the room describes itself, and kept
    # with the room, so the next connection knows before the answer.
    #
    # Until the first answer a room's sends wait (PlanRoom: NOT_READY) and
    # are woken by it: a gateway's room then takes a message the default
    # alone marked `omemo` in the clear (DefaultPlaintext) and fails one the
    # user switched on; any other room sends it encrypted. A service that
    # does not answer is no gateway (roster IfGateway: an error or the iq's
    # timeout is no), so a send never waits past that timeout and is then
    # encrypted: never plaintext into a room that may be a private one, and
    # never OMEMO into a room known to be a gateway's.
    method RoomGateway {room} {
        if {[catch {
            $client roster IfGateway [jid domain $room] \
                [mymethod OnRoomGateway $room 1] [mymethod OnRoomGateway $room 0]
        } err]} {
            jlog debug "OMEMO $room: whether its service is a gateway not asked ($err); taken as no"
            $self OnRoomGateway $room 0
        }
    }

    method OnRoomGateway {room gateway} {
        set gateway [expr {$gateway ? 1 : 0}]
        set before [$self GatewayMemory $room]
        if {$before eq $gateway} return
        # Eligible until this word: what was encrypted here holds it.
        if {$gateway && ![llength [$self RoomReasons $room]]} { $self HoldIfEncrypted $room }
        set was [$self IsRoomEnabled $room]
        set unheard [$self OnlyUnheard $room]
        $self SetRoomMemory gateway/$room $gateway
        if {$unheard} { $self TellHeard $room }
        if {[$self IsRoomEnabled $room] != $was} {
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
        }
        # Sends parked for the answer, or on a room no longer eligible, go
        # on (or fail) now.
        $omemo WakeRoom $room
        $omemo EmitRoomStatus $room
    }

    # The room's disco#info: its status says what it is.
    method OnMucRoomInfo {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || ![dict getdef [dict get $args -info] fetched 0]} return
        $omemo EmitRoomStatus $room
        $self RoomGateway $room
    }

    # Whether the room's readers are known changed (muc RoomReasons, against
    # what it said the time before): a room that can use OMEMO now has the
    # occupants OnMucPresence skipped taken, and one that became eligible or
    # stopped being says so (<Enabled>); sends parked on a room no longer
    # eligible fail now. A gateway's room, as last known, is no room for
    # OMEMO whatever it says of itself.
    method OnMucPrivacy {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        set gateway [$self IsGatewayRoom $room]
        set was [expr {!$gateway && ![llength [dict get $args -was]]}]
        set now [expr {!$gateway && ![llength [dict get $args -reasons]]}]
        if {$was && !$now} { $self HoldIfEncrypted $room }
        if {$now && !$was} {
            if {![catch {$client muc occupants -jid $room} occs]} {
                foreach occ $occs {
                    catch {$omemo TakeOccupant $room [$client muc Shown $room $occ]}
                }
            }
        }
        if {$now != $was} {
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
            $omemo WakeRoom $room
        }
        $omemo EmitRoomStatus $room
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_room { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
