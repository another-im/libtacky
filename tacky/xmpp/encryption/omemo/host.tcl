if 0 {
    tacky_omemo_host - what a host asks and sets for a chat: the OMEMO
    module's part `host`.

    Whether a chat is encrypted (IsEnabled: the user's word, else what the
    peer has shown, a room by its own rule), in which versions (the mode,
    ChatProfiles), the state told of it (ChatState, <ChatState>, <Enabled>)
    and a chat made ready before it is opened (prepare_chat).

    The check it keeps: nothing is sent in the clear by default to a peer
    that was ever seen with OMEMO, nor in a room that was encrypted
    (PeerSupport, DefaultPlaintext).
}

tacky::type tacky_omemo_host {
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

    # chat -> the OmemoChatState the host was last told, so a change it did
    # not ask about is told once (RefreshChatState).
    variable ChatShown {}

    # The chat's state told to the host when it is not $before any more.
    method TellChatChange {jid before} {
        set after [$self ChatState $jid]
        if {$after ne $before} {
            # The state first: a host that hears `enabled` knows why.
            # Told already when EmitTrustList's RefreshChatState saw it.
            if {[dict getdef $ChatShown $jid ""] ne $after} {
                dict set ChatShown $jid $after
                $client emit omemo <ChatState> -jid $jid -state $after
            }
            if {[dict get $after enabled] != [dict get $before enabled]} {
                $client emit omemo <Enabled> -jid $jid -value [dict get $after enabled]
            }
        }
    }

    # prepare_chat -jid J: fetch both of a peer's lists (and so its bundles)
    # so a later send finds them; -command gets the peer's devices once both
    # answered, -onerror which list could not be read when one a message to the
    # chat needs still is not known (UnknownLists). A caller with no -onerror
    # gets the devices as known; one with it fails {OMEMO NOT_READY} before our
    # own identity exists. A second call for the same peer waits for the
    # same fetches.
    method prepare_chat {args} {
        array set opts {-command {apply {args {}}} -onerror ""}
        array set opts $args
        set peerJid $opts(-jid)
        if {![$omemo IdentityLoaded] && [$omemo HaveExtension] && $opts(-onerror) ne ""} {
            # Nothing of a peer's lists is kept before our identity exists.
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set waiter [list $opts(-command) $opts(-onerror)]
        if {[dict exists $PrepareState $peerJid]} {
            dict with PrepareState $peerJid { lappend cbs $waiter }
            return
        }
        $self WatchChatState $peerJid
        dict set PrepareState $peerJid \
            [dict create pending [llength $::xmpp::client::omemo::PROFILES] cbs [list $waiter]]
        foreach p $::xmpp::client::omemo::PROFILES {
            $omemo FetchDevicelist $peerJid $p [mymethod AfterPrepareChat]
        }
    }
    # peerJid -> {pending N cbs {{C E} ...}}: the prepare_chat calls waiting,
    # each its -command and -onerror.
    variable PrepareState {}

    method AfterPrepareChat {peerJid p devices known {final 1}} {
        if {![dict exists $PrepareState $peerJid]} return
        set state [dict get $PrepareState $peerJid]
        dict incr state pending -1
        if {[dict get $state pending] > 0} {
            dict set PrepareState $peerJid $state
            return
        }
        $self AnswerPrepared $peerJid
    }

    # Answer every prepare_chat waiting for $peerJid with its devices as known
    # now. A dropped link answers them too (OnDisconnect): a fetch it cut
    # short is never answered, and a host's request must be.
    method AnswerPrepared {peerJid} {
        if {![dict exists $PrepareState $peerJid]} return
        set cbs [dict get $PrepareState $peerJid cbs]
        dict unset PrepareState $peerJid
        set devices [$omemo device_list -jid $peerJid]
        set unknown [expr {[$self PeerSupport $peerJid] eq "no" ? {} : [$omemo UnknownLists $peerJid]}]
        foreach waiter $cbs {
            lassign $waiter cb onerr
            set answer [list {*}$cb $devices]
            if {[llength $unknown] && $onerr ne ""} {
                set names [join [lmap p $unknown {
                    expr {$p eq "v2" ? "OMEMO 2 (v2)" : "OMEMO 0.3 (legacy)"}
                }] { and }]
                set answer [list answerError $onerr {OMEMO LIST_UNKNOWN} \
                    "the $names device list of $peerJid could not be read"]
            }
            if {[catch $answer err]} {
                jlog warn "OMEMO prepare_chat $peerJid: the answer failed: $err"
            }
        }
    }

    # Whether a message to $peerJid is encrypted (tacky_message asks at the
    # send). The user's choice (omemo.enabled.<jid>) wins. Without one the
    # chat follows the peer (PeerSupport): on when it has shown OMEMO, or
    # while its lists are still to come (the send waits); off when every list
    # is known and empty (a client without OMEMO, a gateway), so the message
    # goes in the clear rather than fail for good. Switched on by hand, a chat
    # whose peer has no device keeps failing closed.
    #
    # Without the ratchet, off: such a build cannot encrypt, and the default
    # would park every message for good. It also claims no OMEMO (the
    # constructor), and is_enabled saying off shows the loss. The stored
    # switch is left alone, so the default comes back with the ratchet.
    method IsEnabled {peerJid} {
        if {![$omemo HaveExtension]} { return 0 }
        # A guest: OMEMO in a MUX channel alone (always on there).
        if {![catch {$client anonymous} anon] && $anon} {
            return [expr {[$omemo IsRoom $peerJid] && [$omemo IsChannel [roomOf $peerJid]]}]
        }
        # A room: eligible, then on unless switched off.
        if {[$omemo IsRoom $peerJid]} {
            return [$omemo IsRoomEnabled [roomOf $peerJid]]
        }
        # A room's private message goes in the clear: its occupant has no
        # devices to look up by that address. A contact's full JID (a call's
        # JMI) is no room's. Nor is a full JID whose bare JID is no roster
        # contact of ours: a chat JID with a resource is a room's private
        # chat (message.tcl files nothing else so), and one of a room this
        # client has nothing of yet (an empty store, a room never joined)
        # would be taken for a contact's and fail "no devices on ...'s device
        # lists".
        if {[jid resource $peerJid] ne ""} {
            set bare [jid bare $peerJid]
            if {[$omemo IsRoom $bare]} { return 0 }
            if {[jid norm $bare] ne [$client bare]
                    && ![catch {$client roster itemOf $bare} item] && $item eq ""} { return 0 }
        }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return [expr {[$self PeerSupport $peerJid] ne "no"}]
    }

    # The user's own switch for a chat (a room by its bare JID): 1, 0, or "".
    method ExplicitChoice {jid} {
        set v [$omemo Setting omemo.enabled.$jid]
        if {$v eq ""} { return "" }
        return [expr {!![string is true -strict $v]}]
    }

    # What a 1:1 chat's peer has shown of OMEMO:
    #   yes      a device listed this connection, or one on record here: once a
    #            peer was seen with OMEMO, a server withholding its list later
    #            cannot turn the chat to plaintext (the send fails closed)
    #   no       every list known (fetched, or a settled error) and empty, and
    #            nothing on record
    #   unknown  a list still to come, or one read as absent and asked for
    #            once more before the first line (AskBeforeClear), or no
    #            identity yet
    # Our own account always speaks it. A domain-only JID (a component, a
    # bot, a gateway: `bot.example.org`) is no account and has no PEP for a
    # device list: no, at once, so its chat goes in the clear rather than
    # wait on a list a component may never answer for.
    method PeerSupport {peerJid} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded]} { return unknown }
        if {$peerJid eq $accountJid} { return yes }
        # (A device no list has named yet is no sign of it, strays.tcl.)
        set has [expr {[dict size [$omemo RowsOf $peerJid]] > [$omemo UnlistedEarly $peerJid]}]
        if {[string first @ $peerJid] < 0 && [jid resource $peerJid] eq "" && !$has} { return no }
        if {$has} { return yes }
        set unknown 0
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![$omemo ListKnown $peerJid $p]} {
                set unknown 1
                continue
            }
            if {[llength [$omemo ListOf $peerJid $p]]} { return yes }
        }
        return [expr {$unknown || [$omemo AskingFirst $peerJid] ? "unknown" : "no"}]
    }

    # Whether a message the default alone marked `omemo` may go in the clear:
    # no switch of the user's, and a peer with no OMEMO at all. tacky_message
    # asks for a send held while the peer's lists were to come.
    # A room: one a gateway turned out to serve while the send waited
    # (RoomGateway), never switched on by the user, where OMEMO is
    # impossible and the message goes as the room does.
    method DefaultPlaintext {chatJid} {
        if {![$omemo HaveExtension]} { return 0 }
        if {[$omemo IsRoom $chatJid]} {
            set room [roomOf $chatJid]
            if {[$omemo IsChannel $room] || [$omemo IsClear $room]} { return 0 }
            # Never a room that was encrypted here (WasEncrypted).
            return [expr {"gateway" in [$omemo RoomReasons $room]
                          && [$self ExplicitChoice $room] eq ""
                          && ![$omemo WasEncrypted $room]}]
        }
        if {[$self ExplicitChoice $chatJid] ne ""} { return 0 }
        return [expr {[$self PeerSupport $chatJid] eq "no"}]
    }

    # chat_state -jid J: OmemoChatState, what is_enabled answers and why, as
    # one word:
    #   explicit           on, switched on by the user
    #   default            on by default (the peer has OMEMO, or its lists are
    #                      still to come)
    #   off_by_user        off, switched off by the user
    #   peer_unsupported   off by default: the peer shows no OMEMO device
    #   room_not_eligible  a room that is not members-only and non-anonymous,
    #                      or that a gateway serves
    #   unavailable        this build has no OMEMO
    #   channel            on, always: a MUX channel (IsChannel), no switch
    # with its recipients' versions (ChatProfiles) and the peer's lists still
    # unknown (UnknownLists).
    method ChatState {jid} {
        set isRoom [$omemo IsRoom $jid]
        if {$isRoom} {
            set chat [roomOf $jid]
            set reasons [$omemo RoomReasons $chat]
            set supports [expr {$reasons eq "unknown" ? "unknown"
                : [llength $reasons] ? "no" : "yes"}]
        } else {
            set chat $jid
            set supports [$self PeerSupport $jid]
        }
        # A room that is pending (not heard yet, or its mode not said):
        # whatever is kept of it, the host is told one thing here and in
        # room_status (RoomStatus): not known.
        if {$isRoom && [$omemo ModePending $chat]} { set supports unknown }
        set explicit [expr {[$self ExplicitChoice $chat] ne ""}]
        set enabled [$self IsEnabled $chat]
        set out [dict create jid $chat]
        if {![$omemo HaveExtension]} {
            set reason unavailable
        } elseif {$isRoom && ([$omemo ModePending $chat]
                || ($enabled && !$explicit && "unknown" in $reasons))} {
            # Not known yet whether it is encrypted: what is written waits.
            # So does what is written to a room that is on (a channel, an
            # encrypted lobby kept from before, one encrypted here) and has
            # not said on this connection or before what it is: who reads
            # it is not known, room_status says `unknown`, and so does this.
            set reason mode_pending
            set supports unknown
        } elseif {$isRoom && [$omemo IsChannel $chat]} {
            set reason channel
        } elseif {$enabled && $isRoom && $supports eq "no"} {
            # On although the room is not eligible: it was encrypted here
            # or switched on by the user (HeldEncrypted), and only the
            # user turns it off.
            set reason room_was_encrypted
        } elseif {$enabled} {
            set reason [expr {$explicit ? "explicit" : "default"}]
        } elseif {$isRoom && $supports ne "yes"} {
            set reason room_not_eligible
        } elseif {$explicit} {
            set reason off_by_user
        } else {
            set reason peer_unsupported
        }
        dict set out enabled $enabled
        dict set out explicit $explicit
        dict set out peer_supports $supports
        dict set out reason $reason
        dict set out unknown_lists [expr {$isRoom || $supports eq "no" ? {} : [$omemo UnknownLists $chat]}]
        return [dict merge $out [$self ChatProfiles $jid]]
    }

    # Tell the host of $jid's chat at the next change or failed list read
    # (RefreshChatState), though it was told nothing of it yet: a send or
    # prepare_chat waits for the peer's lists.
    method WatchChatState {jid} {
        if {![dict exists $ChatShown $jid]} { dict set ChatShown $jid "" }
    }

    method chat_state {args} {
        set st [$self ChatState [dict get $args -jid]]
        dict set ChatShown [dict get $st jid] $st
        return $st
    }

    method EmitChatState {jid} {
        set st [$self ChatState $jid]
        dict set ChatShown [dict get $st jid] $st
        $client emit omemo <ChatState> -jid [dict get $st jid] -state $st
    }

    # <ChatState> again for a chat the host was told of, when it changed.
    method RefreshChatState {jid} {
        if {![dict exists $ChatShown $jid]} return
        if {[$self ChatState $jid] ne [dict get $ChatShown $jid]} {
            $self EmitChatState $jid
        }
    }

    # room -> {facts answer} of ChatProfiles, for the rooms we are in.
    variable ProfilesOf {}

    # The OMEMO versions of a chat's recipients (the peer's devices, or a
    # room's members'; not ours), as {profiles L legacy_jids L}:
    #   profiles     what a message would be written in now, best first: v2,
    #                legacy, both (the double envelope), or none; each usable
    #                device under the profile Plan would choose (DeviceProfile)
    #   legacy_jids  the recipients with a usable device on a 0.3 list and
    #                not their :2 one: who keeps a chat in 0.3 under auto,
    #                or is not reached under modern
    # From the lists as known; nothing is fetched.
    method ChatProfiles {jid} {
        set accountJid [$omemo AccountJid]
        set out [dict create profiles {} legacy_jids {}]
        if {![$omemo HaveExtension] || ![$omemo IdentityLoaded]} { return $out }
        set room ""
        set facts ""
        # The setting read once, not per device (Usable).
        set blind [$omemo blind_trust]
        if {[$omemo IsRoom $jid]} {
            set chat [roomOf $jid]
            set room $chat
            # A room's as last made while nothing it is made of changed. Not
            # in one that marks guests, who are judged by more than is kept.
            if {[catch {$client muc GuestMarks $room} guests] || $guests eq ""} {
                set facts [list [$omemo FactsNow] [$omemo MemberList $room] [$omemo IsGatewayRoom $room] \
                    $blind [$self ModeOf $chat]]
                lassign [dict getdef $ProfilesOf $room {}] had answer
                if {$had eq $facts} { return $answer }
            }
            set peers [$omemo RoomMembers $chat]
        } else {
            if {[catch {jid bare $jid} chat]} { set chat $jid }
            set peers [list $chat]
        }
        set ps [$self ModeProfiles $chat]
        set used {}
        set legacyJids {}
        foreach peer $peers {
            if {$peer eq $accountJid} continue
            set verified [$omemo AnyVerified $peer]
            set guest [expr {$room ne "" && [$omemo IsGuestIn $room $peer $verified]}]
            set v2 [$omemo ListOf $peer v2]
            set devs [lsort -unique [concat $v2 [$omemo ListOf $peer legacy]]]
            foreach dev $devs {
                if {![$omemo Usable $peer $dev $verified $blind $room $guest]} continue
                if {$dev ni $v2} { dict set legacyJids $peer 1 }
                set p [$omemo DeviceProfile $peer $dev $ps]
                if {$p ne "" && $p ni $used} { lappend used $p }
            }
        }
        dict set out profiles [lmap p $::xmpp::client::omemo::PROFILES {
            if {$p ni $used} continue; set p }]
        dict set out legacy_jids [lsort [dict keys $legacyJids]]
        if {$facts ne "" && [$omemo InRoom $room]} { dict set ProfilesOf $room [list $facts $out] }
        return $out
    }

    # Whether a message to $chatJid would now reach its recipients in an
    # OMEMO 2 envelope, the one place content beside the body (a link's
    # preview) can ride: "v2" among ChatProfiles' profiles, or for the chat
    # with oneself among those of our other usable devices. From the lists
    # as known, nothing fetched: lists not known yet answer 0, as does a
    # chat set to OMEMO 0.3 alone or one whose recipients speak only it.
    method CarriesContent {chatJid} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo HaveExtension] || ![$omemo IdentityLoaded]} { return 0 }
        if {![$omemo IsRoom $chatJid] && ![catch {jid norm [jid bare $chatJid]} bare]
                && $bare eq [jid norm $accountJid]} {
            set me $accountJid
            set ps [$self ModeProfiles $me]
            set verified [$omemo AnyVerified $me]
            set devs [lsort -unique [concat {*}[lmap p $ps {
                $omemo ListOf $me $p }]]]
            foreach dev $devs {
                if {$dev eq $Device || ![$omemo Usable $me $dev $verified]} continue
                if {[$omemo DeviceProfile $me $dev $ps] eq "v2"} { return 1 }
            }
            return 0
        }
        expr {"v2" in [dict get [$self ChatProfiles $chatJid] profiles]}
    }

    # Whether a message to $chatJid would now go out in an OMEMO 2 envelope
    # alone, with no 0.3 element beside it for any device: what an album's
    # announcement needs (message.tcl send_album), whose
    # thumbnails, hashes and references ride in the envelope and which a
    # reader of 0.3, having none, could not be given. Under mode modern
    # always (a device on a 0.3 list alone is left out, never written in
    # 0.3); under legacy never; under auto when the room's member list is
    # in and every list of the recipients' (the peer, or a room's members)
    # and of our own account is
    # known, and no usable device of theirs or of our other devices would be
    # written in 0.3 (DeviceProfile, Plan's rule), at least one of theirs in
    # :2. From the lists as known; nothing is fetched, so a chat whose lists
    # are still to come answers 0.
    method EnvelopeAlone {chatJid} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo HaveExtension] || ![$omemo IdentityLoaded]} { return 0 }
        set room [$omemo IsRoom $chatJid]
        if {$room} {
            set chat [roomOf $chatJid]
        } elseif {[catch {jid bare $chatJid} chat]} {
            return 0
        }
        set ps [$self ModeProfiles $chat]
        if {"v2" ni $ps} { return 0 }
        if {"legacy" ni $ps} { return 1 }
        # A room whose member list is not in yet is not known: PlanRoom
        # waits for it, and its members may be on 0.3.
        if {$room && [$omemo RoomMemberList $chat] in {none pending}} { return 0 }
        set peers [if {$room} {$omemo RoomMembers $chat} else {list $chat}]
        set peers [lsearch -all -inline -not -exact $peers $accountJid]
        # The chat with oneself: our other devices are its recipients.
        set selfChat [expr {!$room && ![llength $peers]}]
        set any 0
        foreach jid [linsert $peers end $accountJid] {
            set own [expr {$jid eq $accountJid}]
            foreach p $ps {
                if {![$omemo ListKnown $jid $p]} { return 0 }
            }
            set verified [$omemo AnyVerified $jid]
            set devs [lsort -unique [concat {*}[lmap p $ps { $omemo ListOf $jid $p }]]]
            foreach dev $devs {
                if {$own && $dev == $Device} continue
                if {![$omemo Usable $jid $dev $verified "" [if {$room} {string cat $chat}]]} continue
                set p [$omemo DeviceProfile $jid $dev $ps]
                if {$p eq "legacy"} { return 0 }
                if {$p eq "v2" && (!$own || $selfChat)} { set any 1 }
            }
        }
        return $any
    }

    # set_enabled -jid J -value 0|1. A room's switch is kept under its bare
    # JID; switching on one that is not eligible is refused with the reasons.
    method set_enabled {args} {
        set peerJid [dict get $args -jid]
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        if {[$omemo IsRoom $peerJid]} {
            set room [roomOf $peerJid]
            set reasons [$omemo RoomReasons $room]
            # A MUX channel is always encrypted: there is nothing to switch.
            # A room that has not said what it is yet, on no MUX service,
            # is none: switched off, it is written to in the clear at once.
            set unheard [$omemo OnlyUnheard $room]
            if {!$unheard && [$omemo IsChannel $room]} {
                if {!$v} {
                    return -code error -errorcode [list OMEMO CHANNEL_ENCRYPTED] \
                        "This channel is end-to-end encrypted ($room); OMEMO cannot be switched off"
                }
                return 1
            }
            if {$v && "clear_channel" in $reasons} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "This channel is not encrypted ($room); a channel's encryption is chosen when it is made"
            }
            if {$v && "gateway" in $reasons} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "OMEMO is not possible in $room: a gateway serves it, and could not\
                     read an encrypted message"
            }
            if {$v && [llength $reasons]} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "OMEMO needs a members-only, non-anonymous room; $room is not\
                     ([join $reasons {, }])"
            }
            $client setting set -key omemo.enabled.$room -value $v
            if {$unheard} {
                $omemo TellHeard $room
                # A line that waited in the room for its answer (muc LineGate).
                if {!$v} { catch {$client muc AskWaitersAgain $room} }
            }
            $client emit omemo <Enabled> -jid $room -value [$omemo IsRoomEnabled $room]
            $omemo EmitRoomStatus $room 1
            $self EmitChatState $room
            $omemo ChatChoiceChanged $room
            # The room's sends parked for keys fail (message OnOmemoSwitchedOff).
            if {!$v} { $client bus publish omemo:<SwitchedOff> -jid $room }
            return $v
        }
        # What waits for one more look at the contact's lists was not written
        # as encrypted: switched off, it goes in the clear, before the rest
        # that waits fails for it.
        if {!$v} { $omemo FirstAskOver $peerJid }
        $client setting set -key omemo.enabled.$peerJid -value $v
        $self EmitChatState $peerJid
        $client emit omemo <Enabled> -jid $peerJid -value [$self IsEnabled $peerJid]
        $omemo ChatChoiceChanged $peerJid
        if {!$v} { $client bus publish omemo:<SwitchedOff> -jid [jid bare $peerJid] }
        return $v
    }

    method is_enabled {args} {
        return [$self IsEnabled [dict get $args -jid]]
    }

    # pull -event <Ev> ?-jid J?: a pullable event again, with current state.
    method pull {args} {
        array set opts $args
        switch -- $opts(-event) {
            <TrustList>  { $omemo EmitTrustList $opts(-jid) }
            <BlindTrust> { $client emit omemo <BlindTrust> -value [$omemo blind_trust] }
            <Listed>     { $omemo TellListed }
            <NewDevice>  { $omemo PullNewDevice [if {[info exists opts(-jid)]} {string cat $opts(-jid)}] }
            <Enabled>    {
                $client emit omemo <Enabled> -jid $opts(-jid) -value [$self IsEnabled $opts(-jid)]
            }
            <ChatState>  { $self EmitChatState $opts(-jid) }
            <RoomStatus> {
                set room [roomOf $opts(-jid)]
                $client emit omemo <RoomStatus> -jid $room -status [$omemo RoomStatus $room]
            }
            default {
                return -code error "omemo pull: event $opts(-event) is not pullable"
            }
        }
    }

    # set_mode -jid J -mode auto|legacy|modern, mode -jid J: which profiles a
    # chat's messages go out under:
    #   auto    both, each device under the best it speaks, the default
    #   legacy  OMEMO 0.3 alone: a device on the :2 list alone is not reached
    #   modern  OMEMO 2 alone: a device on a 0.3 list alone is not reached (a
    #           peer or member with nothing else fails the send)
    # Kept per chat (omemo.mode.<jid>, a room under its bare JID). Reading is
    # never limited by it.
    method set_mode {args} {
        set mode [dict get $args -mode]
        if {![dict exists $::xmpp::client::omemo::MODES $mode]} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "-mode must be legacy, modern or auto, not \"$mode\""
        }
        set key [$self ModeKey [dict get $args -jid]]
        $client setting set -key omemo.mode.$key \
            -value [expr {$mode eq "auto" ? "" : $mode}]
        $self RefreshChatState $key
        $omemo ChatChoiceChanged $key
        return ""
    }
    method mode {args} {
        return [$self ModeOf [dict get $args -jid]]
    }

    # The chat a mode is kept for: a room's bare JID, else the bare JID.
    method ModeKey {jid} {
        if {[string match {*\?join} $jid]} { return [roomOf $jid] }
        if {[catch {jid norm [jid bare $jid]} bare]} { return $jid }
        return $bare
    }

    method ModeOf {jid} {
        set v [$omemo Setting omemo.mode.[$self ModeKey $jid]]
        if {![dict exists $::xmpp::client::omemo::MODES $v]} { return auto }
        return $v
    }

    # The profiles a message to $jid may go out under, best first.
    method ModeProfiles {jid} {
        dict get $::xmpp::client::omemo::MODES [$self ModeOf $jid]
    }
    # What the host was last told of $jid, "" when only watched, $none when
    # neither.
    method shown {jid none} { dict getdef $ChatShown $jid $none }

    # We left $room.
    method left {room} { dict unset ProfilesOf $room }

    # The connection is gone: who waits for lists is answered with what is
    # known. What the host was told lives on.
    method down {} {
        foreach peerJid [dict keys $PrepareState] { $self AnswerPrepared $peerJid }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_host { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
