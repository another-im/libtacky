if 0 {
    tacky_calls_tier - what a call asks that a locked phone's client (the
    call tier: no message module, no omemo, the account's store shut) answers
    another way than the full client. One question a method, the full tier's
    arm and the call tier's side by side; what the call tier is, and why each
    arm is as it is: calls.tcl's header, "The call tier".

    Not here, being their owners' to answer, who enrol or are not there: a
    group call's leg (legs.tcl), a file transfer's sid and pc.
}

tacky::type tacky_calls_tier {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    # Whether this is the full client: for its whole life (client.tcl -tier),
    # and told before the message module is made, the client's list of modules
    # being whole before the first of them.
    variable full

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set full [$client has message]
    }


    # Whether a JMI message from the full JID $from is a room occupant's: a
    # room the message module knows (joined, joining, bookmarked or
    # subscribed: message IsKnownRoom). The call tier knows no room, all of
    # that being in the store that is shut, and reads the muc#user <x/> the
    # room puts on an occupant's private message (XEP-0045 §7.5), as
    # message.tcl's PeerChat also does; a room that leaves it off is not
    # told from an account there. jinglefile.tcl asks it of a file offer.
    method room {from stanza} {
        if {!$full} {
            return [expr {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]] > 0}]
        }
        set bare [jid norm [jid bare $from]]
        expr {![catch {$client message IsKnownRoom $bare} room] && $room}
    }

    # Whether Jingle must not be spoken with $peer: a chat a driver knows
    # encrypted. The call tier has no driver: the hints the full client left
    # say whose calls are none of the stream's (client.tcl CallSealed).
    method sealedPeer {peer} {
        if {$full} { return [$calls DriverSeals $peer] }
        expr {![catch {$client CallSealed $peer} sealed] && $sealed}
    }

    # Whether $peer is a user of a gateway this account uses: one in its
    # roster as registered with (roster transportUser), or its Matrix gateway,
    # and $peer no OMEMO device of its own (a gateway's user has none). What a
    # domain says of itself does not count. The call tier goes by the hints.
    method ownGateway {peer} {
        if {!$full} { return [expr {![catch {$client CallOwnGateway $peer} own] && $own}] }
        set bare [jid norm [jid bare $peer]]
        if {[$client has omemo] && [$client omemo PeerSupport $bare] eq "yes"} { return 0 }
        if {[$client roster transportUser $bare]} { return 1 }
        expr {[$client has matrixgateway] && [$client matrixgateway GatewaysChat $bare] eq "1"}
    }

    # $record, a call that is over, as a row of $chat. The call tier has no
    # message store to write it to: the backend holds it until there is one
    # (tacky_type NoteCallRecord).
    method log {chat record} {
        set sid [dict get $record sid]
        if {$full} {
            if {[catch {$client message log_call -chat $chat -call $record} err]} {
                jlog warn "call $sid not logged: $err"
            }
            return
        }
        if {[catch {[$client cget -owner] NoteCallRecord \
                [$client AccountKey] $chat $record} err]} {
            jlog warn "call $sid not kept for the history: $err"
        }
    }

    # Whether the history holds a row of call $sid from $from; the call tier
    # cannot say, and says no.
    method logged {from sid} {
        expr {$full && ![catch {$client message CallLogged $from $sid} logged] && $logged}
    }

    # The history's rows are the message store's, shut in the call tier: an
    # error in words there, before anything is read.
    method history {} {
        if {$full} return
        error "history: the call history is in the account's store, which is not open"
    }

    # Whether this is the full client (elsewhere.tcl).
    method full {} { return $full }

    # A missed call $sid from $from, proposed by $msg at $at, of whom the
    # stranger rule tells nothing: in the call tier the hints may lack the
    # caller, and the unlock judges again, as for one just taken back.
    method strangerMissed {sid from msg at} {
        if {$full} return
        $calls Doubt $sid $from $msg $at
        $calls ForgetDoubt $sid
    }

    # A call this device had no part in, known over by its messages alone
    # (elsewhere.tcl FileObserved): its $row, stamped $at, in $chat. The call
    # tier has no history to file it in, and the promoted client's archive walk
    # reads the same messages; but nothing else tells its host that somebody
    # called, so there a missed one is told, unless a device of ours took it
    # ($taken).
    method observed {chat row at taken} {
        dict with row {}
        if {$full} {
            jlog inform "call $sid with $chat ($direction) on another device or before this one came: $state"
            if {[catch {$client message LogCall $chat $row $at} err]} {
                jlog warn "call $sid not logged: $err"
            }
        } elseif {$state eq "missed" && !$taken && ![$self sealedPeer $chat]} {
            $calls NoteMissed $sid $chat $video $reason $at
        }
    }

    # Whether an XEP-0482 invite, a row of the message store, rings.
    method invite {} { return $full }

    # Whether the call $msg proposes from $from is turned away: by the
    # message module's rule, in the call tier by the hints', whatever they
    # may lack (turned).
    method stranger {from msg} {
        if {$full} { return [tacky_stranger $client [jid bare $from] $msg 1 1] }
        # Where the hints cannot be read nobody rings, and the call leaves
        # its trace for the unlock (turned).
        if {[catch {$client CallStranger $from} blocked opts]} {
            if {[lrange [dict get $opts -errorcode] 0 1] eq "TCL LOOKUP"} { return 0 }
            jlog warn "call tier: whether $from is a stranger could not be told, not rung: $blocked"
            return 1
        }
        return [expr {$blocked eq "1"}]
    }

    # The call $stanza proposes was turned away: whether the host is told. In
    # the call tier once a call, though the archive's walk brings it again;
    # and where the hints may lack the caller it is kept (calls.tcl Doubt).
    method turned {sid from stanza} {
        if {$full} { return 1 }
        set age [$calls TrustedAge $stanza]
        $calls Doubt $sid $from $stanza \
            [expr {[tacky::clock microseconds] - ($age eq "" ? 0 : $age)}]
        $calls RefusedFirst [jid bare $from] $sid
    }

    # A later word on a call the call tier turned away (calls.tcl DoubtOver).
    method doubtOver {action sid from} {
        if {!$full} { $calls DoubtOver $action $sid $from }
    }

    # The wait for the roster a caller is judged by (callers.tcl Deferred),
    # $timed while its timer runs.
    #   start     whether it is waited for from the start. The full tier hears
    #             the roster on the bus and waits from each <Ready> (await);
    #             the call tier from its birth, with no timer, until the first
    #             caller its hints do not name (defer)
    #   defer     something waits: the call tier asks for the roster now
    #   await     a fresh stream: its roster fetch is on its way (roster.tcl
    #             OnReady; an anonymous account has none); the call tier asks
    #             again for what the last stream left waiting
    #   released  what waited was read
    method rosterWait {what {timed 0}} {
        if {$full} {
            switch -- $what {
                start {
                    $client bus subscribe $calls roster:<Changed> [list $calls OnRosterChanged]
                    $client bus subscribe $calls roster:<Unavailable> [list $calls ReleaseDeferred]
                    return 0
                }
                await {
                    if {[catch {$client anonymous} anon] || !$anon} { $calls RosterAwaited 1 }
                }
            }
            return
        }
        switch -- $what {
            start { return 1 }
            defer {
                if {$timed} return
                $calls RosterAwaited 1
                $client CallRosterAsk
            }
            await {
                $calls RosterAwaited 0
                if {$timed} { $client CallRosterAsk }
            }
            released { $client CallsDecided }
        }
    }

    # The stamp windows (clock.tcl) are the message module's, but in the
    # call tier our own to open and close.
    method clockEvents {} {
        if {$full} return
        foreach {event cmd} {
            <Ready>       {OpenStampWindow offline}
            <Resumed>     {OpenStampWindow resume}
            <Interrupted> OnStampDrop
            <Disconnect>  OnStampDrop
            <Message>     OnStampMessage
            <Presence>    NoteStampInbound
        } {
            $client bus subscribe $calls $event [list $calls {*}$cmd]
        }
    }

    # A fresh stream: the call tier measures the server's clock itself (the
    # message module does it at its own <Ready>).
    method fresh {} {
        if {!$full} { $calls LearnCallTierOffset }
    }

    # When $stanza was sent by a stamp to trust, on our clock, "" for none.
    method trustedStamp {chat stanza} {
        if {!$full} { return [$calls CallTierStamp $chat $stanza] }
        set ts [$client message stamps trusted $chat $stanza]
        if {$ts eq ""} { return "" }
        # Filed by the offset in force for the rows; judged by this
        # session's answer when it is in but waits for a run's end
        # (message.tcl VerdictOffset).
        set applied ""
        catch {set applied [$client message ServerOffset]}
        set verdict [$self knownOffset]
        if {![string is wide -strict $applied]} { set applied 0 }
        if {![string is wide -strict $verdict]} { set verdict 0 }
        expr {min($ts + $applied - $verdict, [tacky::clock microseconds])}
    }

    # Whether this session's own XEP-0202 answer is in, and the offset as
    # known, "" for none.
    method offsetFresh {} {
        if {!$full} { return [$calls CallTierFresh] }
        if {[catch {$client message ServerOffsetAnswered} fresh]} { return 0 }
        return $fresh
    }
    method knownOffset {} {
        if {!$full} { return [$calls CallTierOffset] }
        if {[catch {$client message VerdictOffset} off]} { return "" }
        return $off
    }

    # The omemo module, a command prefix; "" where there is none.
    method sealer {} {
        if {[$client has omemo]} { return [list $client omemo] }
        return ""
    }

    # Whether a DTLS fingerprint can be sealed, and the feature is claimed:
    # with an omemo module, and a ratchet behind it as omemo.tcl asks for its
    # own.
    method canSeal {} {
        expr {[$client has omemo] && [::xmpp::client::omemo::extension_present]}
    }

    # Why the store lets no call to $bare start unsealed, "" when it does not
    # mind: one that cannot be read, as the call tier's, which is shut, minds.
    method directBarred {bare} {
        if {!$full || [catch {
            [$client store] module_get_text [$client account_id] calls_sealed [list $bare]
        } sealed]} {
            return "whether calls with $bare were sealed before cannot be read"
        }
        if {$sealed ne ""} { return "calls with $bare were sealed before" }
        return ""
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_tier { namespace path [list ::tacky_calls {*}[namespace path]] }
