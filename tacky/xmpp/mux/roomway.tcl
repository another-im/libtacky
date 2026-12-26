if 0 {
    tacky_mux_roomway - the ways into a MUX room that are not XEP-0045's: the
    mux module's part `roomway`, the handle rooms ask for by `roomWay`
    (client/ask.tcl, which has the rule of the verbs).

    An invitation to a MUX room or a channel of one carries a token, not a
    password (mux-0 5.3): the room's native join redeems it, and only then
    is the room, or the channel, joined as rooms are. The room is
    bookmarked without it. Whether an address is a MUX one its look does not
    say, so it is asked: each verb decides by the answer, and hands the
    matter back (PLAIN) where the room is an ordinary one.

    The face:
      accept ROOM JID PASSWORD RELAYED PLAIN REFUSED   an invitation taken;
                     RELAYED 1 when a room passed it on; {*}REFUSED TEXT
      invite ROOM INVITE SEND        an invitation of ours, the options of
                     direct_invite as a dict; {*}SEND {*}INVITE sends it
      byLink ROOM TOKEN NICK COMMAND ONERROR PLAIN     a link's token
      rejoin ROOM NICK               a guest's room on a new stream
}

tacky::type tacky_mux_roomway {
    option -client -readonly yes
    option -mux -readonly yes

    variable client
    variable mux

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set mux $options(-mux)
    }

    # What JID is, by its disco#info: {*}CMD STANZA.
    method AskInfo {jid cmd} {
        $client muc AskInfo $jid $cmd
    }

    # The MUX room JID belongs to (itself for a room) by what mux learnt,
    # "" for none known: never by the form of the address.
    method KnownRoomOf {jid} {
        set ch [$mux ChannelOf $jid]
        if {$ch ne ""} { return [dict get $ch room] }
        return ""
    }

    # An address that may be a MUX channel's, or a room's with a dot in it
    # (mux-0 §3): it is asked which.
    method Shaped {jid} {
        regexp {^[^.@/]+\.[^@/]+@[^@/]+$} $jid
    }

    # -- an invitation taken ----------------------------------------------------

    # Without a password a MUX room or channel (known, or an address that may
    # be a channel's: room.chan@service) is no XEP-0045 room to bookmark
    # blindly: a private room's channel answers a non-member "No such room",
    # and the bookmark would be dropped again at once. Its room's native join
    # first; then the channel. One a room relayed is asked too: a MUX room
    # made us a member with it, and its native join is what subscribes us.
    #
    # A password may be a MUX room's single-use invite token (the MUX design
    # §5.3): such a room (its disco#info asked first, unless it is known as
    # one) redeems it by mux's native join and is bookmarked without it; any
    # other keeps it as the room password.
    method accept {room jid password relayed plain refused} {
        if {$password eq "" && !$relayed && ![$self Shaped $room] && [$mux ChannelOf $room] eq ""} {
            return 0
        }
        if {$password ne "" && [$mux IsMuxRoom $room]} {
            $self AcceptAs $room $jid $password $plain $refused ""
        } else {
            $self AskInfo $room [mymethod AcceptAs $room $jid $password $plain $refused]
        }
        return 1
    }

    # The room is known ($stanza its disco#info answer, "" when known
    # already): a MUX room's token redeemed by the native join, the bookmark
    # then without a password; else it is an ordinary one. A refused native
    # join writes no bookmark, so the invite reads pending still.
    method AcceptAs {room jid password plain refused stanza} {
        if {$stanza ne ""} { catch {$mux LearnInfo $room $stanza} }
        # A MUX channel hides itself from whoever is not in its room yet
        # (its disco#info answers item-not-found), so an invitation to a
        # channel (the channel's JID and a token scoped to it) cannot be
        # told from one to a room by its info: joined as a room, it was
        # refused "No such room" and nothing ever reached the channel's
        # group. A channel's JID is mostly room.chan@service, but a room's
        # may have that form too (mux-0 §3), so the form only says whom to
        # ask: the token is shown to the room it would be a channel of
        # (preview, which answers strangers), then to the address itself.
        # The one that knows it is joined natively; where neither does, and
        # with no token to show, the address is joined as the XEP-0045 room
        # it reads as. Only on a service known as a MUX one, or that says so
        # now: a password is shown to no address but the invitation's own
        # where x.y and x may be strangers to each other.
        if {$password ne "" && $stanza ne "" && [xsearch $stanza -get @type] eq "error"
                && [regexp {^([^.@/]+)\.[^@/]+@([^@/]+)$} $room -> rlocal domain]} {
            if {![$mux OnMuxDomain $room]} {
                $self AskInfo $domain [mymethod AcceptOn $domain $room $jid $password $plain $refused $stanza]
                return
            }
            set r [jid norm $rlocal@$domain]
            jlog inform "muc: the invite to $room: its info was refused ([dict get [stanza_error $stanza] condition]); asking whether its token is the MUX room $r's or its own"
            $mux preview -room $r -token $password \
                -command [mymethod AcceptChannel $room $password $r $refused] \
                -onerror [mymethod AcceptDotted $room $jid $password $plain $refused]
            return
        }
        # An invitation to a MUX channel with requirements (no XEP-0045
        # face): the room's native join with the token and the channel
        # subscribed; the channel itself is joined only when this client
        # has what it requires (ChannelListed).
        if {[$mux NoMucFace $room]} {
            $self AcceptChannel $room $password [$mux RoomOf $room] $refused ""
            return
        }
        # A plain channel of a MUX room known as one: the room's native
        # join with the token first, then the channel as a room.
        set r [$self KnownRoomOf $room]
        if {$r ne "" && $r ne $room} {
            $self AcceptChannel $room $password $r $refused ""
            return
        }
        if {$r ne ""} {
            $self AcceptRoom $room $jid $password $refused
            return
        }
        {*}$plain
    }

    # What DOMAIN, the service of an invitation's room that hides itself
    # (STANZA its refusal), says it is: a MUX one, whose rooms the token is
    # asked of, or any other, whose room is joined with the password.
    method AcceptOn {domain room jid password plain refused stanza answer} {
        catch {$mux ServiceOf $domain $answer}
        if {[$mux OnMuxDomain $room]} {
            $self AcceptAs $room $jid $password $plain $refused $stanza
            return
        }
        {*}$plain
    }

    method AcceptRoom {room jid password refused} {
        $mux join -room $room -token $password \
            -subscriptions [if {$password eq ""} {list $room all}] \
            -command [list apply {{client mux jid r} {
                if {[$mux HoldsLeft $jid]} return
                $client bookmarks item -jid $jid -autojoin 1 -password ""
            }} $client $mux $jid] \
            -onerror $refused
    }

    # The invitation's token is not one of the room the address x.y would
    # be a channel of: a room x.y that hides itself knows it, else the
    # address is no MUX one's and the password a room's.
    method AcceptDotted {room jid password plain refused text} {
        jlog inform "muc: the invite to $room is no MUX channel's ($text); asking the room itself"
        $mux preview -room $room -token $password \
            -command [list apply {{self room jid password refused preview} {
                $self AcceptRoom $room $jid $password $refused
            }} $self $room $jid $password $refused] \
            -onerror [list apply {{plain room text} {
                jlog inform "muc: $room is no MUX room either ($text): joined as a room"
                {*}$plain
            }} $plain $room]
    }

    # A MUX channel's invitation the service recognised (its preview
    # answered): the room R joined natively with the token and the channel
    # subscribed, then the channel joined as its room's list says it is.
    method AcceptChannel {c password r refused preview} {
        jlog inform "muc: the invite to $c is to a channel of the MUX room $r: joining the room"
        # Without a token we may be a member already, made one by the
        # room's own invitation and subscribed to nothing: the lobby is
        # asked for as a join with a token gives it.
        set subs [list $c all]
        if {$password eq ""} { set subs [list $r all {*}$subs] }
        $mux join -room $r -token $password -subscriptions $subs \
            -command [mymethod RoomJoined $c $r] -onerror $refused
    }

    # The room R of channel C joined natively for an invitation to C: the
    # room bookmarked, then C as its room's list says it is: one with
    # requirements (an MLS or Megolm channel of a 1.3 beta) not at all, any
    # other as a room (its bookmark with autojoin).
    method RoomJoined {c r joined} {
        # (left again meanwhile: nothing joins behind the <leave/>)
        if {[$mux LeaveOut $r]} return
        catch {$client bookmarks item -jid $r -autojoin 1 -password ""}
        if {[catch {$mux channels -room $r \
                -command [mymethod ChannelListed $c] \
                -onerror [list apply {{self c args} { $self ChannelListed $c {} }} $self $c]} err]} {
            $self ChannelListed $c {}
        }
    }

    method ChannelListed {c items} {
        # A channel with no XEP-0045 face: nothing here can join it.
        if {[$mux NoMucFace $c]} {
            jlog inform "muc: the invite to $c: a channel with requirements this client lacks; not joined"
            return
        }
        if {[$mux HoldsLeft $c]} return
        catch {$client bookmarks item -jid $c -autojoin 1 -password ""}
    }

    # -- an invitation of ours --------------------------------------------------

    # Without a password, to a MUX room or channel (mux-0 §5.3): how depends
    # on what a stranger sees of it (InviteBySight). An address of a MUX
    # service not known yet says what it is first: x.y may be a channel of x
    # or a room of that name (mux-0 §3).
    method invite {room invite send} {
        if {[$self KnownRoomOf $room] ne ""} {
            $self InviteLearnt $room $invite $send ""
            return 1
        }
        if {![$mux OnMuxDomain $room]} { return 0 }
        $self AskInfo $room [mymethod InviteLearnt $room $invite $send]
        return 1
    }

    method InviteLearnt {room invite send stanza} {
        if {$stanza ne ""} { catch {$mux LearnInfo $room $stanza} }
        set r [$self KnownRoomOf $room]
        if {$r eq ""} {
            {*}$send {*}$invite
        } else {
            $self AskInfo $r [mymethod InviteBySight $r $r $invite $send]
        }
    }

    # An invitation without a password to a MUX room R or a channel of it,
    # once JID (R, then the channel) has said what it is. A room neither
    # public nor open hides itself from strangers: a client that asks its
    # disco#info before it joins (Gajim) reads item-not-found and drops a
    # direct invitation, token and all. So that one goes through the room
    # (XEP-0045 7.8.2), which makes the invitee a member before it relays
    # it, or, from a member who may not invite, files a request the
    # invitee's join confirms; a refusal is <InviteFailed>. Everything else
    # stays direct, with a token: a room strangers see, one that said
    # nothing, and a channel of its own privacy, which membership of the
    # room does not open and the token does.
    method InviteBySight {jid r invite send stanza} {
        set room [dict get $invite -jid]
        set info [::tacky::mux::room_info $jid $stanza]
        if {$info eq ""} {
            set direct 1
        } elseif {$jid eq $r} {
            set direct [expr {[dict get $info public] || [dict get $info join_model] in {"" open}}]
        } else {
            set direct [expr {[dict getdef $info channel privacy ""] ne "inherit"}]
        }
        if {$direct} {
            $self InviteByToken $r $invite $send
        } elseif {$jid ne $room} {
            $self AskInfo $room [mymethod InviteBySight $room $r $invite $send]
        } else {
            $client muc InviteByRoom $invite
        }
    }

    # The direct invitation with a single-use token of the room made for
    # it, scoped to the channel when it is one; the invitee's accept_invite
    # redeems it by the room's native join and then joins the channel.
    method InviteByToken {r invite send} {
        set room [dict get $invite -jid]
        set inv [list -room $r -uses 1]
        if {$r ne $room} { lappend inv -channel $room }
        $mux invite {*}$inv \
            -command [list apply {{send again invite} {
                dict set again -password [dict get $invite token]
                {*}$send {*}$again
            }} $send $invite] \
            -onerror [list apply {{send again room text} {
                # No token ours to make (a member a room does not let
                # invite): the invitation as it is, the room's to admit.
                jlog warn "muc direct_invite: no invite token for $room ($text); invited without one"
                {*}$send {*}$again
            }} $send $invite $room]
    }

    # -- a link, and a guest ----------------------------------------------------

    # The native join redeems the token and the room is then joined with no
    # password, so the token stays out of the bookmark. A link usually names a
    # room this device has not seen: its disco#info is asked first.
    method byLink {room token nick command onerror plain} {
        if {[$mux IsMuxRoom $room]} {
            $mux JoinByLink $room $token $nick $command $onerror
        } else {
            $self AskInfo $room [mymethod LinkLearnt $room $token $nick $command $onerror $plain]
        }
        return 1
    }

    method LinkLearnt {room token nick command onerror plain stanza} {
        catch {$mux LearnInfo $room $stanza}
        if {[$mux IsMuxRoom $room]} {
            $mux JoinByLink $room $token $nick $command $onerror
        } else {
            {*}$plain
        }
    }

    method rejoin {room nick} {
        set g [$mux GuestJoinOf $room]
        if {$g eq ""} { return 0 }
        jlog inform "$room: joining again as a guest (the session was not resumed)"
        $mux JoinByLink $room [dict get $g token] $nick "" ""
        return 1
    }
}
