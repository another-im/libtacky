if 0 {
    tacky_muc_gates - what is written to a room, and when it may go: the room
    module's part `gates`.

    Two gates, asked before a write: LineGate for a groupchat line, PmGate for
    a private message. Each says at once what to do, or keeps the asker's two
    commands and asks again when it can say. What waits, waits for one of three
    things: the stream to have settled the rooms (GateLater), a join (its
    callers, muc/join.tcl), or the room to have said what it is (InfoWaiters).
    Nothing waits for ever: each ends with its stay, its join or its stream.

    The face:
      PmGate ROOM OK FAIL, LineGate ROOM OK FAIL ?REPLAY?   go, wait, hold ..
      AskRoom ROOM                 nothing to write, but the room is to say
      AskWaitersAgain ROOM         it has said, or a join takes a stay's place
      WaitersPass, WaitersFail ROOM   they go unasked; they have none to go to
      WaitersIn, WaitersToGate, GapClosed, FailGateLater   the stream
      RoomAnswered ROOM            what AskRoom asked is heard
      PmProbe ROOM OK FAIL         a room asked whether it is there
}

tacky::type tacky_muc_gates {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    variable GateLater {}
    # room -> the lines waiting, though we are in it, for what it is
    # (LineGate, Rooms infoWait): asks as GateLater's.
    variable InfoWaiters -array {}
    variable GateLaterTimer ""
    variable AskWaits -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        tacky::clock after cancel $GateLaterTimer
    }

    # The lines that waited in the room go on as they are, unasked.
    method WaitersPass {roomJid} {
        if {![info exists InfoWaiters($roomJid)]} return
        set asks $InfoWaiters($roomJid)
        unset InfoWaiters($roomJid)
        foreach ask $asks { {*}[lindex $ask 1] }
    }

    # The lines that waited in the room (LineGate) have none to go to.
    method WaitersFail {roomJid text} {
        if {![info exists InfoWaiters($roomJid)]} return
        set asks $InfoWaiters($roomJid)
        unset InfoWaiters($roomJid)
        foreach ask $asks {
            if {[lindex $ask 2] ne ""} { {*}[lindex $ask 2] $text }
        }
    }

    # What AskRoom asked is heard: no fresh stream asks it again.
    method RoomAnswered {roomJid} { unset -nocomplain AskWaits($roomJid) }

    # The rooms that lines wait in for what they are.
    method WaitersIn {} { array names InfoWaiters }

    # A fresh stream: a line that waited in a room for what it is waits for the
    # room on this one.
    method WaitersToGate {} {
        foreach room [array names InfoWaiters] {
            lappend GateLater {*}$InfoWaiters($room)
            unset InfoWaiters($room)
        }
        # So does one that waited to hear what the room is (AskRoom).
        foreach room [array names AskWaits] {
            unset AskWaits($room)
            if {![$muc Heard $room]} { lappend GateLater [list $room {*}[AskNone] LineGate 0] }
        }
    }

    method AskWaitersAgain {roomJid} {
        if {![info exists InfoWaiters($roomJid)]} return
        set asks $InfoWaiters($roomJid)
        unset InfoWaiters($roomJid)
        $self GateAgain $asks
    }

    # A line waits to hear what the room is (omemo ModeWait): the room is
    # asked on this stream, as the line itself would have it asked. A join
    # that is out, or a stay of this stream, has asked; a stay of a stream
    # gone, or a bookmarked room we are not in, is joined as LineGate joins
    # it for a line. Any other room is omemo's to follow (FollowChannel).
    method AskRoom {roomJid} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""
                || [catch {$client conn connected_since} since] || $since == 0} return
        # Until it is heard a fresh stream asks again (OnFreshStream), as it
        # does for a line that waited in the room for its disco#info.
        set AskWaits($roomJid) 1
        if {[$muc IsKnown $roomJid]} {
            if {[$muc Pending $roomJid] || [$muc Leaving $roomJid] || [$muc Here $roomJid]} return
        }
        $self LineGate $roomJid {*}[AskNone]
    }

    proc AskNone {} { set none [list apply {args {}}]; list $none $none }

    # A room takes a private message from an occupant only: ejabberd
    # checks the room's allowpm against the role of the sending full JID
    # (mod_muc_room is_user_allowed_private_message), and a resource that
    # is not in the room -- only subscribed over MUC/Sub, or out of it
    # since a stream that was not resumed -- has role none and is refused
    # forbidden "You are not allowed to send private messages" however the
    # room is set, while another device of the account in the room sends
    # fine. So message.tcl asks here before a PM goes
    # (WriteOrFail), and is answered:
    #   go      in the room on this stream (a group call's hidden stay
    #           too), or no live stream (the session queues it, and a
    #           fresh stream holds it for the room: sm.tcl FreshReplay and
    #           HoldRoomPms, OnFreshStream)
    #   wait    a join is out, or one is started now -- the room
    #           bookmarked or subscribed to, joined under the bookmark's
    #           nick and password, else the subscription's, else under
    #           the nick of a stay of ours this process saw end
    #           (PastStay), never created (JoinIfExists) -- and $onOk is
    #           called once we are in, or $onFail with the join's
    #           refusal ("Disconnected" when the stream went first);
    #           or, for a JID we know nothing of, its disco#info is
    #           asked (PmProbe): a room (a conference identity) we are
    #           not in fails at once, before the wire, and anything else
    #           goes ($onOk: the server answers, and message.tcl matches
    #           its refusal to the row by our id)
    #   refuse  we are on our way out of the room
    #   hold    the room is out for now, bookmarks joins it again by itself
    #           (HeldForJoin): the caller keeps the message until we are in
    method PmGate {roomJid onOk onFail} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return go }
        if {[catch {$client conn connected_since} since] || $since == 0} { return go }
        # Connected again, the rooms not settled yet (LinkGap): asked again
        # once they are.
        if {[$muc Gap]} {
            lappend GateLater [list $roomJid $onOk $onFail PmGate]
            return wait
        }
        # A join answers its -command with its result: $onOk takes none.
        set ok [list apply {{cmd args} { {*}$cmd }} $onOk]
        if {[$muc IsKnown $roomJid]} {
            if {[$muc Leaving $roomJid]} { return refuse }
            if {[$muc Here $roomJid]} {
                return go
            }
            if {[$muc Pending $roomJid]} {
                $muc JoinAlso $roomJid $ok $onFail
                return wait
            }
            # Marked joined from a stream gone (LeaveStale not run yet):
            # joined again under the same nick, as `join` takes such a stay.
            set nick [$muc NickIn $roomJid]
            set password [$muc PasswordOf $roomJid]
        } else {
            set nick ""
            set password ""
            set bm ""
            catch {set bm [$client bookmarks Row $roomJid]}
            set sub [$muc Subscribed $roomJid]
            if {$bm eq "" && !$sub} {
                if {[$muc PastStayOf $roomJid] eq ""} {
                    return [$self PmProbe $roomJid $onOk $onFail]
                }
                lassign [$muc PastStayOf $roomJid] nick password
            }
            if {[$muc HeldForJoin $roomJid] ne ""} { return hold }
            if {$bm ne ""} {
                set nick [dict get $bm nick]
                set password [dict get $bm password]
            }
            if {$nick eq "" && $sub} { set nick [$muc SubscribedNick $roomJid] }
            if {$nick eq "" && [catch {$client bookmarks default_nick} nick]} { set nick "" }
            if {$nick eq ""} { return go }
        }
        jlog inform "$roomJid: joined to send a private message (this client is not in the room)"
        set pw [expr {$password ne "" ? [list -password $password] : {}}]
        $muc JoinIfExists -jid $roomJid -nick $nick {*}$pw \
            -command $ok -onerror $onFail
        return wait
    }

    # A groupchat line of ours (message PmHeld, since 1.3.0): a room takes
    # one only from an occupant, so a line goes once this client is in the
    # room, never while a join of the room is out -- before, a line typed
    # or retried then went at once and again from the fresh stream's hold
    # (interop #52's leftover). Answered:
    #   go      in the room on this stream and the room's disco#info in,
    #           or no live stream (the session queues it), or a room neither
    #           joined nor bookmarked here and never joined by this process, or
    #           one that takes a line from outside (TakesFromOutside: MUC/Sub,
    #           a MUX room we are a member of), unless $replay
    #   wait    a join is out, or one is made now -- under the nick of a
    #           stay marked joined from a stream gone, else the bookmark's (the
    #           account's default where it names none), else one's this
    #           process saw end (never created: JoinIfExists) -- and $onOk is called once
    #           we are in, $onFail with the join's refusal ("Disconnected"
    #           when the stream went first); or we are in, and what the
    #           room is is not known yet: a room never seen before
    #           (SeenBefore) whose disco#info, asked by the join, is still
    #           out, since it may be a MUX room that takes nothing in the
    #           clear (mux-0 6.4), or one whose configuration is on its
    #           way (SubmitOut) or has changed (ConfigChanged). iq's timeout bounds it, and an
    #           error or no answer lets the line go (since 1.5.0-rc1)
    #   refuse  we are on our way out of the room
    #   hold    as PmGate's
    #   absent  $replay (the old session's line, muc HeldSends) and no
    #           join of the room here: it is not written unjoined
    method LineGate {roomJid onOk onFail {replay 0}} {
        if {[catch {jid norm [jid bare $roomJid]} roomJid] || $roomJid eq ""} { return go }
        if {[catch {$client conn connected_since} since] || $since == 0} { return go }
        set ask [list $roomJid $onOk $onFail LineGate $replay]
        if {[$muc Gap]} {
            lappend GateLater $ask
            return wait
        }
        # Once we are in it is asked again: the room may be new to us.
        set ok [list apply {{self ask args} { $self GateAgain [list $ask] }} $self $ask]
        if {![$muc IsKnown $roomJid]} {
            # A MUX room or channel we are a member of takes our line from
            # outside, replay or not; so does a room we are subscribed to. One
            # that no join enters is written to as it is.
            if {[$client ask of takesFromOutside $roomJid]
                    || [$client ask of unjoinable $roomJid] ne ""} {
                # The line needs no join; we mean to be in all the same.
                if {[$muc Meant $roomJid]} { $client bookmarks JoinSoon $roomJid }
                return go
            }
            if {[$muc Subscribed $roomJid]} { return [expr {$replay ? "absent" : "go"}] }
            if {[$muc HeldForJoin $roomJid] ne ""} { return hold }
            # A bookmarked room we are not in: joined under the bookmark's
            # nick first, as PmGate does, and one this process was in before.
            set nick ""
            set pw ""
            set bm ""
            catch {set bm [$client bookmarks Row $roomJid]}
            if {$bm ne ""} {
                set nick [dict get $bm nick]
                set pw [dict get $bm password]
                if {$nick eq "" && [catch {$client bookmarks default_nick} nick]} { set nick "" }
            } elseif {!$replay && [$muc PastStayOf $roomJid] ne ""} {
                lassign [$muc PastStayOf $roomJid] nick pw
            }
            if {$nick eq ""} {
                return [expr {$replay ? "absent" : "go"}]
            }
            jlog inform "$roomJid: joined to send a line (this client is not in the room)"
            set pw [expr {$pw ne "" ? [list -password $pw] : {}}]
            $muc JoinIfExists -jid $roomJid -nick $nick {*}$pw \
                -command $ok -onerror $onFail
            return wait
        }
        if {[$muc Leaving $roomJid]} { return refuse }
        if {[$muc Here $roomJid]} {
            # Not where the user switched OMEMO off for the chat: their
            # word is before any rule, and the line goes at once.
            if {[$muc Restating $roomJid]
                    && ([catch {$client omemo ExplicitChoice $roomJid} chosen] || $chosen ne "0")} {
                lappend InfoWaiters($roomJid) $ask
                return wait
            }
            return go
        }
        if {[$muc Pending $roomJid]} {
            $muc JoinAlso $roomJid $ok $onFail
            return wait
        }
        set pw [$muc PasswordOf $roomJid]
        set pw [expr {$pw ne "" ? [list -password $pw] : {}}]
        $muc JoinIfExists -jid $roomJid -nick [$muc NickIn $roomJid] {*}$pw \
            -command $ok -onerror $onFail
        return wait
    }

    # The stream that came back said whether it resumed (OnResumed) or is
    # fresh (OnFreshStream): the gates asked in the gap are asked again at
    # idle, with StreamSerial telling the stays of this stream from those
    # of the one gone -- a room still marked joined by a stream gone is
    # joined again first, as for a send the host makes just after the
    # <Ready>.
    method GapClosed {} {
        $muc Gap 0
        if {![llength $GateLater] || $GateLaterTimer ne ""} return
        set GateLaterTimer [tacky::clock after idle [mymethod FlushGateLater]]
    }

    method FlushGateLater {} {
        set GateLaterTimer ""
        set asks $GateLater
        set GateLater {}
        $self GateAgain $asks
    }

    # Asks that waited, each through its gate again.
    method GateAgain {asks} {
        foreach ask $asks {
            lassign $ask roomJid onOk onFail gate
            if {$gate eq ""} { set gate PmGate }
            switch -- [$self $gate $roomJid $onOk $onFail {*}[lrange $ask 4 end]] {
                go { {*}$onOk }
                refuse { if {$onFail ne ""} { {*}$onFail "You left this room" } }
                absent { if {$onFail ne ""} { {*}$onFail "You are not in this room" } }
                hold { if {$onFail ne ""} { {*}$onFail "" } }
            }
        }
    }

    # The stream ended in the gap: its asks end as a join's do
    # ("Disconnected": the row stays pending for the next stream).
    method FailGateLater {} {
        tacky::clock after cancel $GateLaterTimer
        set GateLaterTimer ""
        set asks $GateLater
        set GateLater {}
        foreach ask $asks {
            if {[lindex $ask 2] ne ""} { catch {{*}[lindex $ask 2] "Disconnected"} }
        }
    }

    # PmGate's answer for a JID no room of ours names: its disco#info
    # (shared for the session, disco ask) says whether it is a room. One
    # is not ours to write to from outside: $onFail with "You are not in
    # this room" -- the room would refuse it (ejabberd not-acceptable "Only
    # occupants are allowed to send messages to the conference", forbidden
    # under allowpm; Prosody not-acceptable "You are not currently
    # connected to this chat"), and Prosody's refusal names no room
    # (no muc#user <x/>). Anything else -- not a room, no answer -- $onOk.
    method PmProbe {roomJid onOk onFail} {
        ::tacky::disco::ask $client $roomJid [mymethod PmProbed $roomJid $onOk $onFail]
        return wait
    }

    method PmProbed {roomJid onOk onFail stanza} {
        if {[dict get [InfoSays $stanza] conference] && ![$muc IsKnown $roomJid]} {
            jlog inform "$roomJid: a private message not sent (this client is not in the room)"
            {*}$onFail "You are not in this room"
            return
        }
        {*}$onOk
    }
}

namespace eval ::tacky_muc_gates { namespace path [list ::tacky_muc {*}[namespace path]] }
