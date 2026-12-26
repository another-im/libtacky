if 0 {
    tacky_calls_callers - who calls: a caller judged, and what waits until he can
    be, for the roster of the session to come in; and the calls a locked phone
    turned away while it may not have known the caller (Doubted).

    Where a caller is judged (judge: a room's occupant first, then a
    stranger), and what else stands before the ring there, in its order. The
    order shows: a peer sees which refusal answers, a host which event comes.
      HandleJmiPropose   our own; over here (Settled); in the clear in a
                         sealed chat; a call we hold, but a tie-break;
                         JUDGE; then, too old to ring, logged already
      ObserveArchive     held or over here; logged already; answered here
                         before; over there: JUDGE and its row; else it goes
                         through HandleJmiPropose
      FileObserved       JUDGE; logged already
      OnInviteRing       in the clear in a sealed chat; JUDGE (a chat's bare
                         JID, so no occupant); a call is up
      Rejudge            the stranger's rule again, then HandleJmiPropose
}

tacky::type tacky_calls_callers {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # From a fresh <Ready> until that session's roster fetch lands (roster
    # <Changed> -action clear, or <Unavailable>), or ROSTER_WAIT_MS: the
    # catch-up's archive pages (ObserveArchive) and the JMI messages of
    # calls this device does not hold (OnMessage), kept in the order they
    # came, {archive results more} | {message stanza}. The catch-up's
    # first page comes before the roster's answer, and the stranger rule
    # (HandleJmiPropose) read on the roster stored at the last session
    # turned away a contact added while this device was off the stream
    # (a call from them rang nowhere and logged nothing). In the call tier
    # from its start, with no timer, until the first caller its hints do
    # not name (Defer).
    variable RosterPending 0
    variable Deferred {}
    variable DeferTimer ""

    # {bare sid} -> 1: the calls the call tier refused, each told as
    # message <Blocked> once though the archive's walk brings it again.
    variable Refused [dict create]

    # sid -> {msg from at}: those of them refused while the hints may have
    # lacked the caller, for Rejudge; `at` is when the ring began.
    variable Doubted [dict create]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
        set RosterPending [$calls tier rosterWait start]
    }

    destructor { cancel_instance_timers $selfns }

    # What $from, who proposes a call by $stanza, may not be: `occupant` of a
    # room, no account; `stranger`, whose calls are not wanted; or "".
    method judge {from stanza} {
        if {[jid resource $from] ne "" && [$calls FromRoomOccupant $from $stanza]} { return occupant }
        if {[$calls tier stranger $from $stanza]} { return stranger }
        return ""
    }

    # Whether a JMI message's propose would be turned away as a stranger's
    # on the roster as stored: only that waits for the session's fetch,
    # and what comes after it waits behind it (Deferred), so that a
    # retract or another device's answer is read after its propose.
    method NeedsRoster {msg} {
        if {[xsearch $msg propose -ns $::tacky_jingle::NS_JMI -get node] eq ""} { return 0 }
        set from [xsearch $msg -get @from]
        if {![jid valid $from] || [jid matches-bare $from [$client cget -jid]]} { return 0 }
        $calls tier stranger $from $msg
    }

    # The call tier turned $from's call away, its propose $msg, rung since
    # $at: where the hints may lack the caller it is kept for the unlock to
    # judge and for a later answer to name them (Rejudge).
    method Doubt {sid from msg at} {
        if {[$client CallersSure] || [dict exists $Doubted $sid]} return
        if {[dict size $Doubted] >= $::tacky_calls::REFUSED_MAX} {
            dict unset Doubted [lindex [dict keys $Doubted] 0]
        }
        dict set Doubted $sid [dict create msg $msg from $from at $at]
        $client CallUnsure [jid bare $from] $sid [$calls ProposeHasVideo \
            [xsearch $msg propose -ns $::tacky_jingle::NS_JMI -get node]] $at
    }

    # The call turned away rang since $at, by the archive.
    method DoubtedSince {sid at} {
        if {[dict exists $Doubted $sid]} { dict set Doubted $sid at $at }
    }
    method ForgetDoubt {sid} { dict unset Doubted $sid }

    # Whether the call tier turns $bare's call $sid away for the first time.
    method RefusedFirst {bare sid} {
        if {[dict exists $Refused [list $bare $sid]]} { return 0 }
        if {[dict size $Refused] >= $::tacky_calls::REFUSED_MAX} {
            dict unset Refused [lindex [dict keys $Refused] 0]
        }
        dict set Refused [list $bare $sid] 1
        return 1
    }

    # A later word on a call turned away: given up by its caller, it rings
    # no more and stays a missed call; answered or turned away by a device
    # of ours, it was none.
    method DoubtOver {action sid from} {
        if {![jid valid $from]} return
        set own [jid matches-bare $from [$client cget -jid]]
        if {$own && $action in {proceed accept reject}} {
            dict unset Doubted $sid
            $client CallUnsureDrop $sid
        } elseif {$action in {retract finish} && [dict exists $Doubted $sid]
                && [jid matches-bare $from [dict get $Doubted $sid from]]} {
            dict unset Doubted $sid
        }
    }

    # The hints name someone they did not (the roster's late answer, a page
    # of the walk, our other device writing to them): a call of theirs
    # turned away before that rings for what is left of its ring.
    method Rejudge {} {
        set ringMs [$calls RingMs]
        dict for {sid d} $Doubted {
            dict with d {}
            set left [expr {$ringMs - ([tacky::clock microseconds] - $at) / 1000}]
            if {$left <= 0} { dict unset Doubted $sid; continue }
            if {[$calls tier stranger $from $msg]} continue
            dict unset Doubted $sid
            $client CallUnsureDrop $sid
            jlog inform "call $sid from [jid bare $from]: turned away before the caller was known, rings"
            $calls HandleJmiPropose $msg $sid $from
            if {[$record has $sid] && [$record get $sid state] eq "ringing"} {
                $calls ArmRingTimer $sid $left
            }
        }
    }

    # Whether a call waits to be judged (Deferred), and the call tier's
    # <CatchupDone> with it (client.tcl CallInboxWalkDone).
    method undecided {} { expr {[llength $Deferred] > 0} }

    method DropWaiting {} {
        if {$DeferTimer ne ""} { tacky::clock after cancel $DeferTimer }
        set DeferTimer ""
        set RosterPending 0
        set Deferred {}
        set Doubted [dict create]
    }

    # Whether a JMI message, or a page of the archive's, waits for the roster:
    # one that needs it, and all that comes behind one that does.
    method DeferMessage {stanza} {
        if {!$RosterPending || !([llength $Deferred] || [$self NeedsRoster $stanza])} { return 0 }
        $self Defer [list message $stanza]
        return 1
    }
    method DeferPage {results more {whole 0}} {
        if {!$RosterPending || !([llength $Deferred] || [$self PageNeedsRoster $results])} { return 0 }
        $self Defer [list archive $results $more $whole]
        return 1
    }

    # ITEM waits for the roster (Deferred); the call tier asks for it now.
    method Defer {item} {
        lappend Deferred $item
        $calls tier rosterWait defer [expr {$DeferTimer ne ""}]
    }

    # The roster is waited for from here, with $timed no longer than
    # ROSTER_WAIT_MS.
    method RosterAwaited {timed} {
        set RosterPending 1
        if {!$timed} return
        if {$DeferTimer ne ""} { tacky::clock after cancel $DeferTimer }
        set DeferTimer [tacky::clock after $::tacky_calls::ROSTER_WAIT_MS [mymethod ReleaseDeferred]]
    }

    method PageNeedsRoster {results} {
        # Read once: a page has fifty of them.
        set ns $::tacky_jingle::NS_JMI
        foreach node $results {
            set fwd [lindex [xsearch $node forwarded -ns urn:xmpp:forward:0] 0]
            if {$fwd eq ""} continue
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq "" || [xsearch $msg -get @type] in {groupchat error}} continue
            if {[xsearch $msg propose -ns $ns -get node] eq ""} continue
            set msg [$client ingressAddresses $msg]
            if {$msg ne "" && [$self NeedsRoster $msg]} { return 1 }
        }
        return 0
    }

    # A fresh stream's roster fetch is on its way.
    method AwaitRoster {} { $calls tier rosterWait await [expr {$DeferTimer ne ""}] }

    method OnRosterChanged {args} {
        if {[dict getdef $args -action ""] eq "clear"} { $self ReleaseDeferred }
    }

    # The roster is in (or will not come this session): what waited is
    # read now, in its order.
    method ReleaseDeferred {args} {
        if {$DeferTimer ne ""} {
            tacky::clock after cancel $DeferTimer
            set DeferTimer ""
        }
        if {!$RosterPending} return
        set RosterPending 0
        set deferred $Deferred
        set Deferred {}
        foreach d $deferred {
            set rest [lassign $d kind]
            if {[catch {
                switch -- $kind {
                    archive { $calls ObserveArchive {*}$rest }
                    message { $calls OnMessage {*}$rest }
                }
            } err]} {
                jlog warn "calls: a JMI message held for the roster not read: $err"
            }
        }
        $calls tier rosterWait released
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_callers { namespace path [list ::tacky_calls {*}[namespace path]] }
