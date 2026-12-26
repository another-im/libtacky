if 0 {
    tacky_muc_streams - what the end and the return of a stream do to the
    rooms: the room module's part `streams`.

    <Disconnect> ends every stay and join. A fresh stream (<Ready>) is a new
    session that no room knows: the stays of the old one end as put out, the
    joins that were out are written again, and what was written to the rooms
    waits for them to have us (OnFreshStream has the whole rule). A resumed
    one (<Resumed>) has the rooms as they were.

    The face:
      OnDisconnect, OnFreshStream, OnResumed   the bus
      HeldSendsGo ROOM        the room has us: the old session's messages go
      FailHeldPms ROOM TEXT   it will not: they fail
      TakeHeldPm ROOM OID     one is sent again by itself
      ReplayPm ROOM NODE      one through its gate
}

tacky::type tacky_muc_streams {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # The leave of the rooms a fresh stream found us in (OnFreshStream).
    variable StaleTimer ""
    # The old session's room joins a fresh stream held back, as judged
    # (OnFreshStream), waiting for the turn after the <Ready>; the stream
    # they were judged for (StreamSerial, moved by every fresh stream and
    # every disconnect).
    variable RejoinTimer ""
    # The old session's room messages a fresh stream held back, by room,
    # waiting for the room's self-presence (OnFreshStream), and the timers
    # that write them anyway after HeldSendMs.
    variable HeldSends -array {}
    variable HeldSendTimers {}
    # An anonymous account's rooms at a <Disconnect>: room -> {nick
    # password}, joined again at the next fresh stream (GuestRejoin).
    variable GuestRooms {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        tacky::clock after cancel $StaleTimer
        tacky::clock after cancel $RejoinTimer
        dict for {- t} $HeldSendTimers { tacky::clock after cancel $t }
    }

    method OnDisconnect {args} {
        $muc NextStream
        $muc AbsentFlush
        # An anonymous account has no bookmarks to come back by: the rooms
        # it is in are kept to join again at the next fresh stream
        # (GuestRejoin).
        if {![catch {$client anonymous} a] && $a} {
            foreach room [$muc Entered] {
                if {[$muc Pending $room] || [$muc Leaving $room]
                        || [$muc MarkedHidden $room]} continue
                dict set GuestRooms $room [list [$muc NickIn $room] [$muc PasswordOf $room]]
            }
        }
        tacky::clock after cancel $RejoinTimer
        set RejoinTimer ""
        $muc CancelPingTimer
        foreach room [concat [$muc JoinsAsked] [$muc WaitersIn]] {
            $muc FailJoin $room "Disconnected"
        }
        $muc FailGateLater
        foreach room [$muc Entered] {
            if {![$muc MarkedHidden $room]} { $muc SnapshotTake $room }
            $muc NotePastStay $room
            $muc LeavesDrop $room
            $muc CancelJoinTimer $room
        }
        $muc AskAbsentAgain
        $muc ForgetSubscribers
        $muc StaysOver
        $muc JoinsOver
        $muc ServiceForget
        $muc FollowedOver
    }

    # A fresh stream (<Ready>; a resumed one is <Resumed>) is a new session,
    # and the server took the old one's rooms away with it: under
    # -autoreconnect no <Disconnect> came between to say so. A room still
    # marked joined is one we are no longer in -- its occupants frozen at the
    # drop, those who came since never seen, and bookmarks not re-entering it
    # since it reads joined -- so it is left as a room that put us out is:
    # <Left>, involuntary, on which bookmarks rejoins an autojoin room. Once
    # the <Ready> is through, so the modules that drop their own room state
    # on it (groupcall) have done so, quietly, before they hear <Left>. A
    # join still pending was asked on this stream or times out as any other.
    #
    # The old session's room joins the fresh stream held back rather than
    # replaying them (sm.tcl FreshReplay: a join repeated raw was a second
    # join beside the one bookmarks makes, and the room replayed its history
    # for it, without the history rule of `join`) are judged here, against
    # the rooms as the old session left them, and done in the turn after
    # the <Ready>, the initial presence out:
    #   a join still pending here under the same nick: our own, its answer
    #       still awaited; written again as it was (its <history/> chose
    #       by the same rule) -- unless the user left the room meanwhile
    #       (`leave` while the link was down: its presence went to the
    #       pending queue, where FreshReplay does not see it take the
    #       join back), then dropped
    #   a room we are in or joining under another nick here, a room joined
    #       hidden in this process (a group call's), an autojoin bookmark
    #       (bookmarks joins it this session): dropped
    #   any other room: joined through `join`, so the history rule applies
    #       and the room is tracked -- unless a join of this session got to
    #       it first
    #
    # The old session's room messages the fresh stream held back with the
    # joins (a room takes a message from an occupant only, and a server may
    # bind the fresh session a resource no occupant has: MongooseIM's Bind 2
    # does, and refused the replay with not-acceptable) wait in HeldSends
    # for the room's self-presence on this session and are written then; a
    # room this session is not to join again (no autojoin bookmark, no join
    # of the old session's to redo) gets its messages at once.
    method OnFreshStream {args} {
        $muc NextStream
        $muc OwnFresh
        $muc WaitersToGate
        # The sends held since <State> connected are asked again at idle,
        # as one the host makes just after this <Ready> is (GapClosed).
        $muc GapClosed
        if {[dict size $GuestRooms]} {
            set again $GuestRooms
            set GuestRooms {}
            tacky::clock after idle [list apply {{self again} {
                dict for {room v} $again { $self GuestRejoin $room {*}$v }
            }} $self $again]
        }
        $muc AskInvitingAgain 1
        $muc JoinsForget
        $muc AskAbsentAgain
        $muc ForgetSubscribers
        # What a pending join heard of the room was the old session's (the
        # occupants shown it, a stay of ours it saw, that it was there:
        # RoomWasThere): the join's answer on this one brings its own.
        foreach roomJid [$muc Entered] {
            if {[$muc Has $roomJid]} continue
            $muc TellFailedJoin $roomJid
            $muc NoOccupants $roomJid
            $muc InfoUnheard $roomJid
            $muc ToldOf $roomJid 0
            $muc JoinCarried $roomJid
        }
        $muc SetJoinClock live
        tacky::clock after cancel $RejoinTimer
        set RejoinTimer ""
        set actions {}
        set sends {}
        if {![catch {$client conn TakeRejoins} held]} {
            foreach node $held {
                if {[dict get $node tag] eq "message"} {
                    lappend sends $node
                    continue
                }
                set action [$self JudgeRejoin $node]
                if {$action ne ""} { lappend actions $action }
            }
        }
        foreach node $sends {
            # A private message (room@service/nick) is its room's too: held
            # for the room's self-presence as its groupchat is, or, for a
            # room this session is not joining again, sent once we are in
            # it (PmGate), never at once as from outside the room.
            set to [xsearch $node -get @to]
            set room [jid norm [jid bare $to]]
            set pm [expr {[jid resource $to] ne ""}]
            set back [expr {[info exists HeldSends($room)]
                || ![catch {$client bookmarks autojoin -jid $room} auto] && $auto in {1 true}}]
            # A join of the old session's redone here (resend, join) brings
            # its self-presence; a send action an earlier message of the
            # same room got is none, and the next one goes the same way.
            foreach action $actions {
                if {[lindex $action 0] in {resend join} && [lindex $action 1] eq $room} {
                    set back 1
                }
            }
            if {$back} {
                lappend HeldSends($room) $node
                tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
                dict set HeldSendTimers $room [tacky::clock after $::tacky_muc::HeldSendMs [mymethod FlushHeldSends $room]]
            } elseif {$pm} {
                lappend actions [list pm $room $node]
            } else {
                lappend actions [list send $room $node]
            }
        }
        # A join pending here that went out on the old stream and that no
        # held join covers was acked there (out of the queue FreshReplay
        # hands back): the room's answer went to the dead session, so its
        # presence is written again on this one, as the join asked it. One
        # written while no stream was up is in the session's pending queue
        # and goes out on this stream by itself.
        foreach roomJid [$muc Entered] {
            if {[$muc Has $roomJid] || [$muc Leaving $roomJid]
                    || ![$muc WroteLive $roomJid]
                    || ![$muc IsJoining $roomJid]} continue
            set covered 0
            foreach action $actions {
                if {[lindex $action 0] eq "resend" && [lindex $action 1] eq $roomJid} {
                    set covered 1
                }
            }
            if {!$covered} {
                lappend actions [list rewrite $roomJid [$muc SerialOf $roomJid]]
            }
        }
        if {[llength $actions]} {
            set RejoinTimer [tacky::clock after idle [mymethod Rejoin [$muc Stream] $actions]]
        }
        # A room asked what it is on the old session, whose answer went with
        # it: asked again now, not when the request's clock runs out. A join
        # that waits for it (JoinIfExists) stood still for that minute, as
        # every autojoin room did after a server's clean restart (put out
        # with 332, asked at once into the closing stream).
        foreach roomJid [$muc Entered] {
            if {[$muc Has $roomJid] || [$muc Leaving $roomJid]
                    || ![$muc InfoIsOut $roomJid]} continue
            $muc AskInfoOver $roomJid
        }
        set stale {}
        foreach roomJid [$muc Entered] {
            if {[$muc Has $roomJid]} {
                lappend stale $roomJid [$muc SerialOf $roomJid]
            }
        }
        if {$stale eq ""} return
        tacky::clock after cancel $StaleTimer
        set StaleTimer [tacky::clock after idle [mymethod LeaveStale $stale]]
    }

    # What to do with one held join (OnFreshStream): {resend room serial
    # node}, {join room nick password}, or "" to drop it.
    method JudgeRejoin {node} {
        set to [xsearch $node -get @to]
        set room [jid norm [jid bare $to]]
        set nick [jid resource $to]
        if {$room eq "" || $nick eq ""} { return "" }
        if {[$muc IsKnown $room]} {
            if {[$muc Leaving $room]} {
                jlog debug "$room: the old session's join dropped (the room was left)"
                return ""
            }
            # (eq: both as we wrote them)
            if {[$muc Pending $room] && [$muc NickIn $room] eq $nick} {
                jlog debug "$room: the old session's join is still awaited; sent again"
                return [list resend $room [$muc SerialOf $room] $node]
            }
            jlog debug "$room: the old session's join dropped (the room is ours already)"
            return ""
        }
        if {[$muc WasHidden $room]} {
            jlog debug "$room: the old session's hidden join dropped"
            return ""
        }
        if {![catch {$client bookmarks autojoin -jid $room} auto] && $auto in {1 true}} {
            jlog debug "$room: the old session's join dropped (bookmarks joins the room)"
            return ""
        }
        set x [lindex [xsearch $node x -ns http://jabber.org/protocol/muc] 0]
        set password [if {$x eq ""} {} else {xsearch $x password -get body}]
        return [list join $room $nick $password]
    }

    method Rejoin {serial actions} {
        set RejoinTimer ""
        if {$serial != [$muc Stream]} return
        foreach action $actions {
            switch -- [lindex $action 0] {
                resend {
                    lassign $action - room joinSerial node
                    if {[$muc Pending $room] && ![$muc Leaving $room]
                            && [$muc SerialIs $room $joinSerial] && ![$muc LeftBehind $room]} {
                        $client write $node
                    }
                }
                send {
                    lassign $action - room node
                    $client write $node
                }
                pm {
                    lassign $action - room node
                    $self ReplayPm $room $node
                }
                rewrite {
                    lassign $action - room joinSerial
                    if {[$muc Pending $room] && ![$muc Leaving $room]
                            && [$muc SerialIs $room $joinSerial] && ![$muc LeftBehind $room]} {
                        jlog debug "$room: a join acked on the old stream written again"
                        $muc ArmJoinTimer $room
                        $muc SendJoinPresence $room
                    }
                }
                join {
                    # A join the library makes for the old session's, not
                    # one the user asks now: it waits for the room's
                    # disco#info and is not made when the room is gone
                    # (JoinIfExists). The old session's join can outlive the
                    # room -- it was still unacked when that session ended,
                    # after a destroy of ours -- and a plain join would make
                    # the destroyed room again on the server.
                    lassign $action - room nick password
                    if {[$muc IsKnown $room]} continue
                    jlog inform "$room: joined again for the old session's join"
                    if {$password ne ""} {
                        $muc JoinIfExists -jid $room -nick $nick -password $password
                    } else {
                        $muc JoinIfExists -jid $room -nick $nick
                    }
                }
            }
        }
    }

    # The old session's message held for the room, through the message
    # module's gate (message PmReplay): a private message's (PmGate) or a
    # groupchat line's (LineGate, as a replay: never written to a room
    # that does not have us). Written once we are in the room, or its row
    # failed not-in-room when we cannot be. A private one with no row of
    # its own (a chat state) is written once we are in, or as it is; such
    # a groupchat one once we are in, else dropped.
    method ReplayPm {room node} {
        if {[$client has message]
                && ![catch {$client message PmReplay $node} took] && $took} return
        # A reaction, a correction or a retraction (no row): made again once
        # the room's catch-up has not shown it.
        if {[$client has message] && [$client message OpReplay $node]} return
        # One of no row (a marker) to a room out for now waits on, for the
        # next self-presence.
        if {[$client has message] && [$muc WaitsOutside $room]} {
            $client message HoldRoomOp $room [xsearch $node -get @id] $node
            return
        }
        set w [list $client write $node]
        set go [list apply {{w args} { {*}$w }} $w]
        if {[jid resource [xsearch $node -get @to]] eq ""} {
            if {[$muc LineGate $room $go {} 1] eq "go"} { {*}$w }
            return
        }
        if {[$muc PmGate $room $w $go] ni {wait hold}} {
            {*}$w
        }
    }

    # The room has us.
    method HeldSendsGo {roomJid} {
        if {[info exists HeldSends($roomJid)]} { $self FlushHeldSends $roomJid }
    }

    # The room's held messages written (OnFreshStream): at its
    # self-presence on this session, or when HeldSendMs passed without
    # one. Each goes through its gate either way (ReplayPm): at the
    # self-presence it is written at once, after the lapse it waits for
    # the join or fails with it, never written to a room that does not
    # have us -- a private message (PmGate) and, since 1.3.0, a groupchat
    # line (LineGate) alike.
    method FlushHeldSends {room} {
        tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
        dict unset HeldSendTimers $room
        if {![info exists HeldSends($room)]} return
        set nodes $HeldSends($room)
        unset HeldSends($room)
        foreach node $nodes {
            $self ReplayPm $room $node
        }
    }

    # The room will not have us (its join refused, given up unanswered, or
    # the room gone: not a stay of ours ending, which bookmarks rejoins):
    # the old session's messages held for its self-presence -- private
    # messages and, since 1.3.0, groupchat lines -- fail now, not-in-room
    # with the refusal's words (message PmDropped), and leave the queue.
    method FailHeldPms {room text} {
        if {![info exists HeldSends($room)]} return
        set nodes $HeldSends($room)
        unset HeldSends($room)
        tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
        dict unset HeldSendTimers $room
        # A room asked again by itself (bookmarks' autojoin) has not said its
        # last word: all of it waits with the message module, until <JoinOver>.
        set keep [$muc Meant $room]
        if {!$keep} {
            jlog inform "$room: [llength $nodes] message(s) of the old session not sent: $text"
        }
        if {![$client has message]} return
        foreach node $nodes {
            if {[catch {$client message PmDropped $node $text} took]} {
                jlog warn "$room: a held message not failed: $took"
            } elseif {$keep && !$took} {
                $client message HoldRoomOp $room [xsearch $node -get @id] $node
            } elseif {!$took} {
                $client message ChangeFailed [xsearch $node -get @id] not-in-room $text
            }
        }
    }

    # A send of $oid made again (message PmHeld: a retry, RetryPending)
    # takes the place of the old session's copy held for the room, a
    # private message's or a groupchat line's: one write per id, whichever
    # path gets to the room first.
    method TakeHeldPm {room oid} {
        if {$oid eq "" || [catch {jid norm [jid bare $room]} room]
                || ![info exists HeldSends($room)]} return
        set keep {}
        foreach node $HeldSends($room) {
            if {[xsearch $node -get @id] eq $oid} continue
            lappend keep $node
        }
        if {[llength $keep]} {
            set HeldSends($room) $keep
        } else {
            unset HeldSends($room)
            tacky::clock after cancel [dict getdef $HeldSendTimers $room ""]
            dict unset HeldSendTimers $room
        }
    }

    method LeaveStale {stale} {
        set StaleTimer ""
        set guest [expr {![catch {$client anonymous} a] && $a}]
        set again {}
        foreach {roomJid serial} $stale {
            if {[$muc SerialIs $roomJid $serial] && [$muc Has $roomJid]} {
                # Left by us while the link was down: over, as we asked.
                set left [$muc Leaving $roomJid]
                if {$guest && !$left} {
                    lappend again $roomJid [$muc NickIn $roomJid] [$muc PasswordOf $roomJid]
                }
                $muc SelfLeft $roomJid [expr {!$left}] {}
            }
        }
        # An anonymous account has no bookmarks to rejoin by: the rooms it
        # was in join again here, a MUX room as it was first joined (the
        # native join with the link's token, then the lobby), since a
        # server that could not resume the guest gave it a new JID (since
        # 1.3.0-rc1).
        foreach {roomJid nick password} $again { $self GuestRejoin $roomJid $nick $password }
    }

    method GuestRejoin {roomJid nick password} {
        if {[$muc IsKnown $roomJid]} return
        # (one that cannot say loses nothing by a plain join)
        if {![catch {
            set way [$client ask of roomWay $roomJid]
            expr {$way ne "" && [{*}$way rejoin $roomJid $nick]}
        } took] && $took} return
        set pw [expr {$password ne "" ? [list -password $password] : {}}]
        $muc join -jid $roomJid -nick $nick {*}$pw
    }

    # The stream is back, and is the one there was (<Resumed>, instead of
    # <Ready>): the rooms have us as they had.
    method OnResumed {args} {
        $muc SetJoinClock live
        $muc GapClosed
        # Our presence changed while the link was down.
        $muc OwnAgain
        $muc AskInvitingAgain 0
        # A nick change written while the link was down has only now
        # reached the room: the self-ping's wait for its answer starts now.
        $muc NicksWrittenNow
        $muc PingSoon
    }
}

namespace eval ::tacky_muc_streams { namespace path [list ::tacky_muc {*}[namespace path]] }
