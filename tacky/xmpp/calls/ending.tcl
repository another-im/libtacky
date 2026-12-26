if 0 {
    tacky_calls_ending - how a call ends, and what is left of it.

    Every terminal path funnels through Finish, which names the outcome:
      ended        connected, then hung up by either side; has a duration
      missed       incoming, and nobody here answered (caller gave up, or
                   it rang out)
      unanswered   outgoing, and the peer never answered
      declined     incoming: we declined (reason other_device: another
                   device of ours did); outgoing: the peer declined
      busy         outgoing: the peer turned it away because it was in
                   another call (its <reject/> or session-terminate
                   named <busy/>; since 1.3.0, declined before)
      failed       media or negotiation failed, here or at the peer (a
                   terminate or finish naming one of FAULTS), or the
                   stream went away
      other_device another device of ours took, or ended, the call (one
                   it turned away is declined, reason other_device)
    <Ended> (or <Failed>) carries it, and the chat keeps a row of it
    through message log_call, so history reads "Outgoing call, 3 min" or
    "Missed call" the way Dino's does. A call that never rang here
    (a sid we only saw a sibling device act on) is still logged as
    other_device, since it was a call to this account.

    What ends a live call, and as what, by the stage it is at: ours that is
    proposed; theirs that rings here; under way (theirs taken here, or a
    session of either's that has not connected); connected. `-` ends nothing,
    `*` publishes <Missed> as well. Every cell, with what the peer is sent, is
    a case of test_calls_life.tcl.

                       proposed      ringing        under way      connected
      its time is up   unanswered    missed*        failed         -
      our hangup or    unanswered    declined       unanswered,    ended
        reject                                      theirs declined
      our other device:
        proceed,accept -             other_device   -              -
        reject         -             declined       -              -
      the peer's:
        reject         declined (1)  -              ours declined  -
                                                    (1)
        retract        -             missed*        missed (2)     -
        finish         -             -              unanswered,    ended
                                                    theirs missed
        terminate      declined      missed*        declined,      ended
                                                    theirs missed
          decline      declined      declined       declined       ended
          busy         busy          declined       busy,          ended
                                                    theirs declined
          a fault (3)  failed        failed         failed         failed
      our initiate     -             -              failed         -
        refused, or theirs unreadable
      the path fails   -             -              failed         failed
      the path closes  -             -              failed         ended
      a new stream     failed        rings on       failed         ended

      (1) busy for <busy/>; unanswered for a tie-break, and for <timeout/>: but
          failed once the call was taken
      (2) until its session-initiate comes, and not after
      (3) one of FAULTS; a <finish/> with one fails the call too

    Theirs taken here with no session yet is given back (GiveBack), not
    terminated. Not in the table: a call taken here that another device of ours
    took as well is other_device, not missed or failed; a driver's own ring
    that runs out is unanswered (OnSetupTimeout); a direct start is given up
    first, and is ended by the peer's session as a proposed call is (DropDirect).
    What the archive and our other devices say of a call is judged apart
    (ObserveArchive, ObserveSibling).
}

tacky::type tacky_calls_ending {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # Call $sid is over: OUTCOME, and REASON in words. In this order: the peer
    # told by a session-terminate, the media closed, the host told, the
    # <retract/> or <finish/>, the record dropped, the row.
    #   -event Failed   tell <Failed>, not <Ended>
    #   -say WORDS      the terminate's {REASON ?TEXT?}
    #   -silent 1       no terminate: the peer ended it, or was told otherwise
    #                   (with neither, one goes if a session is open here still)
    method Finish {sid outcome {reason ""} args} {
        if {![$record stands $sid]} return
        array set opts {-event Ended -say {} -silent 0}
        array set opts $args
        # Whatever the outcome, the media goes with the call, here, before
        # the host is told (since 1.3.0): a pc left open past its call kept
        # the microphone capturing and sending for minutes. And the peer is
        # told before the pc closes: closing it is a call into the media
        # engine on this thread (webrtc's Close waits on its own threads, the
        # audio device's stop among them), and the terminate written before it
        # is the stream's I/O thread's to send however long that takes.
        set call [$record get $sid]
        # Once: a host that ends the call inside <VideoEnded> comes here again.
        if {!$opts(-silent) && ![$record getdef $sid parted 0]} {
            if {![llength $opts(-say)] && [dict get $call pc] ne -1 && [dict get $call jingle]} {
                set opts(-say) [expr {$outcome eq "failed" ? "general-error" : "success"}]
            }
            if {[llength $opts(-say)]} {
                $calls SendTerminate $sid [dict get $call peer] {*}$opts(-say)
            }
        }
        $record set $sid parted 1
        if {![$calls TeardownMedia $sid]} return
        set call [$record get $sid]
        # Asked while there is a call to ask of.
        set leg [$calls legs is $sid]
        set now [tacky::clock microseconds]
        set answered [dict get $call answered_ts]
        set durationMs [expr {$answered eq "" ? 0 : ($now - $answered) / 1000}]
        set direction [expr {[dict get $call initiator] ? "out" : "in"}]
        set video [expr {[dict get $call video_local] || [dict get $call video_remote]
            || [dict get $call had_video] ? 1 : 0}]
        set row [dict create state $outcome direction $direction \
            duration_ms $durationMs video $video sid $sid reason $reason]
        # The record is there while the host hears of the end, `over` in it.
        $record set $sid over 1
        set args [list -sid $sid -outcome $outcome -direction $direction \
            -duration_ms $durationMs -video $video -peer [jid bare [dict get $call peer]] \
            -timestamp [dict getdef $call ended_ts $now]]
        if {$opts(-event) eq "Failed"} {
            $client emit calls <Failed> {*}$args -reason $reason
        } else {
            if {$reason eq "tie-break"} { lappend args -reason $reason }
            $client emit calls <Ended> {*}$args
        }
        # XEP-0353 §3.5: once a Jingle session existed, both parties say
        # it is over with <finish/>, so every device of both -- and the
        # archive -- knows the call ended, whoever tore it down. A call
        # another device of ours took is that device's to finish.
        if {[dict get $call direct] == 1} {
            # A direct start nobody took: to every device our <propose/>
            # reached the call was only ever proposed, so it is retracted.
            set bare [jid bare [dict get $call peer]]
            $calls SendJmi $bare $sid [$calls BuildJmiMessage $bare retract $sid 0]
        } elseif {[dict get $call jingle] && $outcome ne "other_device" && $reason ne "other_device"
                && !$leg
                && [jid resource [dict get $call peer]] ne ""} {
            set why [expr {$outcome eq "failed" ? "connectivity-error" : "success"}]
            $calls SendJmi [dict get $call peer] $sid [$calls BuildJmiMessage [dict get $call peer] finish $sid 0 0 $why]
        }
        $self Cleanup $sid
        $calls NoteSettled $sid
        # A group call's leg is one of many, and the call is groupcall's to
        # report: no row in the participant's chat.
        if {$leg} return
        # Nor for one dropped for the other of two that crossed.
        if {$reason eq "tie-break"} return
        set chat [jid bare [dict get $call peer]]
        $calls tier log $chat $row
    }

    # A call that is over as it comes and never rings here: its record made
    # and ended $outcome, told and filed as any other. A missed one is told as
    # <Missed> too, unless -told is 0: old history, a row and no news. -at is
    # when it ended, now for none.
    method Over {sid from video outcome reason args} {
        array set opts {-driver "" -told 1 -at ""}
        array set opts $args
        $record new $sid $from in ringing driver $opts(-driver)
        $record set $sid video_remote $video
        if {$opts(-at) ne ""} { $record set $sid ended_ts $opts(-at) }
        if {$opts(-told) && $outcome eq "missed"} { $self NoteMissed $sid $from $video $reason $opts(-at) }
        $self Finish $sid $outcome $reason
    }

    # What Finish is given where the peer hears $word if there is a session for
    # it to end, and nothing if not.
    method IfSession {sid word} {
        expr {[$record get $sid jingle] ? [list -say $word] : {-silent 1}}
    }

    # An answered call ended: by us, by the peer, or by the media path. One
    # that never connected is judged by who was waiting on whom.
    method Outcome {sid ifUnanswered} {
        set call [$record get $sid]
        if {[dict get $call answered_ts] ne ""} { return ended }
        return $ifUnanswered
    }

    # A ring nobody here answered: the caller gave up (retracted), it rang
    # out (timeout) or it was turned away because a call was up (busy, and
    # it never rang). On the bus for the notify module, which alerts the
    # user by the chat's mute policy as it would for a message; <Ended>
    # and the chat's row say the rest. In the call tier, which has no notify
    # module, the client tells of it (client.tcl CallMissed). AT is when it
    # was missed, now for none.
    method NoteMissed {sid from video reason {at ""}} {
        if {$at eq ""} { set at [tacky::clock microseconds] }
        $client bus publish calls:<Missed> -sid $sid -from [jid bare $from] \
            -video $video -reason $reason -timestamp $at
    }

    # A call of theirs we took and whose session has not come: there is none to
    # terminate. The calling device is told <reject/>, as Conversations (2.19,
    # rejectCallFromProceed) and Dino have it, and <finish/>, for Monal takes no
    # <reject/> after a <proceed/>, and the other two do not know <finish/>.
    # $finish is <success/> for a hang-up, though Monal (4b274bab) then says
    # "answered with other device": it reads <connectivity-error/> as "connection
    # failed" and every other reason as that, none as a decline; and libtacky
    # 1.4, which passes over the <reject/>, would tell a failed call.
    # 0 for any other call, and for one another device of ours took as well:
    # a <reject/> could end it there. Where that device's <proceed/> has not
    # reached us yet the <reject/> does go: Conversations and we heed it from
    # the device the caller went with alone, Dino from any of the account's.
    method GiveBack {sid reason finish} {
        set call [$record get $sid]
        if {[dict get $call initiator] || [dict get $call state] ne "proceeded" || [dict get $call jingle]
                || [dict get $call driver] ne "" || [$calls legs is $sid] || [dict exists $call invite]
                || [dict getdef $call sibling_proceeded 0]} { return 0 }
        set peer [dict get $call peer]
        set why [expr {$reason in {busy timeout} ? $reason : "decline"}]
        $calls SendJmi $peer $sid [$calls BuildJmiMessage $peer reject $sid 0 0 $why]
        $calls SendJmi $peer $sid [$calls BuildJmiMessage $peer finish $sid 0 0 $finish]
        return 1
    }

    # The user ends a session, or turns one away: the peer hears $reason.
    # Hung up before it connected: we gave up on a callee who had not picked
    # up, or turned away a caller we had already told to proceed.
    method EndSession {sid reason} {
        if {[$self GiveBack $sid $reason success]} {
            $self Finish $sid declined $reason -silent 1
            return
        }
        set ifUnanswered [expr {[$record get $sid initiator] ? "unanswered" : "declined"}]
        $self Finish $sid [$self Outcome $sid $ifUnanswered] $reason -say [list $reason]
    }

    # A call this side cannot continue: say so, drop the media, and tell the
    # peer with the reason that names the fault.
    # $seal 0: a security-error that is no seal failure for groupcall (a
    # sealed fingerprint our broken OMEMO session could not open, which the
    # decrypt sets healing): the leg is dialled again (TakeSealFailure).
    method FailCall {sid reason {jingleReason general-error} {text ""} {seal 1}} {
        if {$jingleReason eq "security-error" && $seal && [$calls legs is $sid]} {
            $calls NoteSealFailure $sid
        }
        $self Finish $sid failed $reason -event Failed -say [list $jingleReason $text]
    }

    method Cleanup {sid} {
        $calls peerconnection forget $sid
        if {![$record has $sid]} return
        $record untimer $sid two
        $record untimer $sid lost
        $record untimer $sid restart
        $calls CancelMediaWatch $sid
        $record drop $sid
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_ending { namespace path [list ::tacky_calls {*}[namespace path]] }
