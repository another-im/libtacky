if 0 {
    tacky_muc_selfping - whether a room still has us (XEP-0410): the room
    module's part `selfping`.

    A room can put us out without our hearing of it: a server restart, a
    stream it lost to us, a s2s link that dropped the unavailable
    presence. So a joined room is pinged at our own occupant JID after
    PingIdleMs with nothing from it, on a hint that it has lost us, and at
    once on a resumed stream (client.tcl's <Resumed>, fired instead of
    <Ready> on resume), which does not redo the join handshake. The answer
    settles it without a fresh <presence/>, which some servers would read as
    a nick change or a duplicate join (XEP-0410 3.1):
      a result, service-unavailable, feature-not-implemented
          joined (the last two: our other client does not do pings)
      item-not-found
          joined, the nick just changed (another client of ours)
      remote-server-not-found, remote-server-timeout (also our own IQ
      timeout)
          nothing learned: asked again after PingRetryMs
      not-acceptable, and any other error
          not joined: an involuntary <Left>, on which bookmarks rejoins
          an autojoin room; one we were leaving is left

    The pings of a resume wait until what the server replays behind
    <resumed/> is read (the stanzas of that read are dispatched before the
    loop is idle): a room that put us out while we were away says so there
    (Prosody replays the 307 at once), and a room we are out of is not pinged.

    The face:
      PingBegin ROOM, PingEnd ROOM   the room's entry is made, is gone
      Touch ROOM, HeardAt ROOM       it was heard from; when last, us
      HeardWas ROOM AT               the last word was no occupant's: undone
      SelfPing ROOM                  asked now
      PingOnHint ROOM WHY            asked, once in PingRetryMs
      HeardAsSubscriber, NoteOwnGroupchat   the two hints from outside
      FoundOut ROOM                  an answer says we are not in it
      PingIsOut ROOM, PingOwed ROOM GO
      EnsurePingTimer, CancelPingTimer, PingSoon

    The clocks (PingIdleMs, PingRetryMs, PingTickMs, ReflectWaitMs) are
    tacky_muc's, where the suites set them.
}

tacky::type tacky_muc_selfping {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    variable PingTimer ""
    # room -> {out 0|1 next MS owed 0|1}, from its Begin on: a self-ping is
    # out, when the next one is due, one waits for our nick change.
    variable Pings -array {}
    # When each room was last heard from as an occupant hears it (Touch:
    # its presences, its groupchat, our reflection), in microseconds; kept
    # past the room's state, so a <Left> can say since when we may have
    # missed its traffic (HeardAt, message OnMucLeft).
    variable Heard -array {}
    variable ReflectChecks {}
    variable HintPinged {}
    # The self-pings of a resume, waiting for the replay behind <resumed/>.
    variable ResumePings ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        tacky::clock after cancel $PingTimer
        tacky::clock after cancel $ResumePings
        dict for {- t} $ReflectChecks { tacky::clock after cancel $t }
    }

    method PingAfterResume {} {
        set ResumePings ""
        foreach roomJid [array names Pings] {
            if {[$muc Has $roomJid] && ![$muc Leaving $roomJid]} {
                $self SelfPing $roomJid
            }
        }
    }

    # The room was heard from: the next ping waits a full PingIdleMs.
    method Touch {roomJid} {
        if {![info exists Pings($roomJid)]} return
        set Heard($roomJid) [tacky::clock microseconds]
        dict set Pings($roomJid) next \
            [expr {[tacky::clock milliseconds] + $::tacky_muc::PingIdleMs}]
    }

    # Since when we may have missed the room's traffic: the last time it
    # was heard as an occupant hears it (Touch), "" when never.
    method HeardAt {roomJid} {
        if {[info exists Heard($roomJid)]} { return $Heard($roomJid) }
        return ""
    }

    method HeardWas {roomJid at} {
        if {$at ne ""} { set Heard($roomJid) $at } else { unset -nocomplain Heard($roomJid) }
    }

    # A room we are in, not leaving it, its ping not out, on a live stream,
    # and not pinged on a hint within PingRetryMs: pinged now ($why for
    # the log).
    method PingOnHint {roomJid why} {
        if {![$muc Has $roomJid] || [$muc Leaving $roomJid]
                || [dict get $Pings($roomJid) out]} return
        if {[$muc MarkedHidden $roomJid]} return
        if {[catch {$client iq IsLive} live] || !$live} return
        set now [tacky::clock milliseconds]
        if {$now - [dict getdef $HintPinged $roomJid -$::tacky_muc::PingRetryMs] < $::tacky_muc::PingRetryMs} return
        dict set HintPinged $roomJid $now
        jlog inform "$roomJid: $why; asking the room whether we are in"
        $self SelfPing $roomJid
    }

    # mucsub.tcl: a message or the subject came from the room over MUC/Sub.
    # ejabberd sends a subscriber neither while any resource of its account
    # is an occupant (mod_muc_room get_users_and_subscribers_aux; its
    # subscribers node alone goes to every subscriber): a room we think we
    # are in that sends one has none of us.
    method HeardAsSubscriber {room} {
        if {[catch {jid norm [jid bare $room]} roomJid]} return
        $self PingOnHint $roomJid "a MUC/Sub message from a room we think we are in"
    }

    # client.tcl: a groupchat message of ours was written to $to. A room we
    # are in that sends nothing at all within ReflectWaitMs -- not the
    # reflection of it, nor anything else -- is pinged (one check per room
    # at a time).
    method NoteOwnGroupchat {to} {
        if {[catch {jid norm [jid bare $to]} roomJid]} return
        if {![$muc Has $roomJid]} return
        if {[dict exists $ReflectChecks $roomJid]} return
        dict set ReflectChecks $roomJid [tacky::clock after $::tacky_muc::ReflectWaitMs [mymethod CheckReflected \
            $roomJid [$muc SerialOf $roomJid] [tacky::clock microseconds]]]
    }

    method CheckReflected {roomJid serial since} {
        dict unset ReflectChecks $roomJid
        if {![$muc SerialIs $roomJid $serial]} return
        if {[$self HeardAt $roomJid] ne "" && [$self HeardAt $roomJid] >= $since} return
        $self PingOnHint $roomJid "nothing from the room in\
            [expr {$::tacky_muc::ReflectWaitMs / 1000}] s after our message to it"
    }

    # A room's entry is made; it is gone.
    method PingBegin {roomJid} { set Pings($roomJid) {out 0 next 0 owed 0} }

    method PingEnd {roomJid} {
        unset -nocomplain Pings($roomJid)
        if {![dict exists $ReflectChecks $roomJid]} return
        tacky::clock after cancel [dict get $ReflectChecks $roomJid]
        dict unset ReflectChecks $roomJid
    }

    # A resume: every room is asked, once what is replayed behind it is read.
    method PingSoon {} {
        tacky::clock after cancel $ResumePings
        set ResumePings [tacky::clock after idle [mymethod PingAfterResume]]
    }

    method PingIsOut {roomJid} { dict get $Pings($roomJid) out }

    # Our nick change is over: a ping that waited for it goes, or is
    # forgotten with a stay that ends ($go 0).
    method PingOwed {roomJid go} {
        if {!$go} {
            dict set Pings($roomJid) owed 0
        } elseif {[dict get $Pings($roomJid) owed]} {
            $self SelfPing $roomJid
        }
    }

    method EnsurePingTimer {} {
        if {$PingTimer ne ""} return
        set PingTimer [tacky::clock after $::tacky_muc::PingTickMs [mymethod PingTick]]
    }

    method CancelPingTimer {} {
        if {$PingTimer ne ""} {
            tacky::clock after cancel $PingTimer
            set PingTimer ""
        }
    }

    # Ping each joined room that is due and not already being pinged; keep
    # ticking while any room is joined. No ping while there is no stream
    # to answer it (the iq module not live: the link is down and the
    # session is bringing it back, which under -autoreconnect no
    # <Disconnect> says): one made now would wait in the session's queue
    # and go out when the link returned, one per room per retry, ahead of
    # the user's sends, and say nothing of the room -- a fresh session
    # settles the rooms itself (OnFreshStream) and a resumed one pings
    # them (OnResumed).
    method PingTick {} {
        set PingTimer ""
        set now [tacky::clock milliseconds]
        set any 0
        set live [$client iq IsLive]
        foreach roomJid [array names Pings] {
            if {[$muc Pending $roomJid]} continue
            set any 1
            if {!$live || [dict get $Pings($roomJid) out]} continue
            if {$now >= [dict get $Pings($roomJid) next]} {
                $self SelfPing $roomJid
            }
        }
        if {$any} { $self EnsurePingTimer }
    }

    # XEP-0410 3.1: no self-ping between a nick change and the room's answer
    # to it -- it would ask after a nick that is ours, or not, depending on
    # which the room reads first. The ping waits for the answer
    # (PingOwed), or, a change the room never answers, PingRetryMs.
    method SelfPing {roomJid} {
        if {[dict get $Pings($roomJid) out]} return
        set since [$muc NickAskedAt $roomJid]
        if {$since ne "" && [tacky::clock milliseconds] - $since < $::tacky_muc::PingRetryMs} {
            jlog debug "$roomJid: self-ping waits for our nick change"
            dict set Pings($roomJid) owed 1
            set due [expr {$since + $::tacky_muc::PingRetryMs}]
            if {[dict get $Pings($roomJid) next] > $due} {
                dict set Pings($roomJid) next $due
            }
            $self EnsurePingTimer
            return
        }
        dict set Pings($roomJid) owed 0
        dict set Pings($roomJid) out 1
        set nick [$muc NickIn $roomJid]
        $client iq request -type get -to ${roomJid}/${nick} \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [mymethod OnSelfPingResult $roomJid \
                [$muc SerialOf $roomJid]]
    }

    method OnSelfPingResult {roomJid serial stanza} {
        # The room may have been left (by us or a later <Left>), or left
        # and joined again, while the ping was in flight.
        if {![$muc SerialIs $roomJid $serial]} return
        dict set Pings($roomJid) out 0
        set type_ [xsearch $stanza -get @type]
        if {$type_ ne "error"} {
            $self StillIn $roomJid
            return
        }

        set condition [dict get [stanza_error $stanza] condition]
        switch -- $condition {
            service-unavailable -
            feature-not-implemented {
                # The room passed the ping on to another client of ours,
                # which does not answer pings: we are that occupant.
                $self StillIn $roomJid
            }
            item-not-found {
                # Still joined, the nick changed under us (another client
                # of ours renamed the shared occupant; its presence tells
                # the new one) -- or the room is gone, which answers the
                # same (a temporary room after a server restart). The
                # room's disco#info tells the two apart.
                jlog debug "$roomJid: self-ping answered item-not-found; asking the room"
                dict set Pings($roomJid) out 1
                $muc AskInfo $roomJid [mymethod OnSelfPingRoomCheck $roomJid $serial]
            }
            remote-server-not-found -
            remote-server-timeout {
                # A line was refused just before: gone, not a blip.
                if {[$client has message] && [$client message AsksRefused $roomJid]} {
                    jlog inform "$roomJid: refused a line and does not answer ($condition); we are out"
                    $self FoundOut $roomJid
                    return
                }
                # Transient; do not declare the room lost over a network
                # blip the server itself couldn't resolve. Ask again soon.
                dict set Pings($roomJid) next \
                    [expr {[tacky::clock milliseconds] + $::tacky_muc::PingRetryMs}]
                $self EnsurePingTimer
            }
            default {
                # not-acceptable (the room does not have us) and anything
                # else unexpected both mean the room does not consider us
                # present any more.
                jlog inform "$roomJid: self-ping answered $condition; we are out"
                $self FoundOut $roomJid
            }
        }
    }

    # We are not in the room, by an answer to something else than our leave:
    # put out, unless that leave is out. A room that had lost us already has
    # no echo for it, and one the user left is not joined again by itself.
    method FoundOut {roomJid} {
        $muc SelfLeft $roomJid [expr {![$muc Leaving $roomJid]}] {}
    }

    # The room's disco#info after a self-ping's item-not-found: the room
    # missing too (item-not-found, gone) means it is gone and we with it;
    # anything else, the room is there and has us under another nick.
    method OnSelfPingRoomCheck {roomJid serial stanza} {
        if {![$muc SerialIs $roomJid $serial]} return
        dict set Pings($roomJid) out 0
        if {[xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] in {item-not-found gone}} {
            jlog inform "$roomJid: the room is gone; we are out"
            $self FoundOut $roomJid
            return
        }
        $self StillIn $roomJid
    }

    # The room answered that it has us: heard from, and a line it refused
    # meanwhile was refused for itself (message RefusedStands).
    method StillIn {roomJid} {
        $self Touch $roomJid
        if {[$client has message]} { $client message RefusedStands $roomJid }
    }
}

namespace eval ::tacky_muc_selfping { namespace path [list ::tacky_muc {*}[namespace path]] }
