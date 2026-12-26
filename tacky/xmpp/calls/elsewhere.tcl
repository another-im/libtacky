if 0 {
    tacky_calls_elsewhere - what the archive and our other devices say of a call:
    a <propose/> that waited in the archive rings or is over, a call that another
    device of ours had gets its row. A live call's words are judged apart
    (ending.tcl's table); one that is held here and has its end in the archive is
    ended by the same handlers.
}

tacky::type tacky_calls_elsewhere {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # sid -> list of {outcome O reason R at US from F}: how the archive says
    # a call we never saw ended (another device of ours took or declined it,
    # or the caller gave up), for its propose found in a page read after
    # this one (ObserveArchive). A list, since the sid alone is anyone's to
    # write: an end counts only from our own account or the propose's
    # sender (ArchivedEnd; the audit of 2026-12-07, F2).
    variable ArchivedEnds [dict create]

    # sid -> {msg from age child at}: an archived propose a forward walk's
    # page left open, waiting for the next page (ObserveArchive's $more),
    # and the timer that rings them if it does not come.
    variable HeldProposes [dict create]
    variable HeldTimer ""

    # The account's calls on this device's history. A call another device
    # of ours made, took or turned
    # away, or one that came while this device was off the stream, never
    # reached Finish here: its row is filed from its JMI messages, which
    # carry the <store/> hint (§5) and so are in the account's archive and
    # carbon-copied (XEP-0280) to every device online. Fed by OnMessage
    # with a sibling's own messages and the peer's to a sibling's full JID,
    # stamped now, and by ObserveArchive with every archived one, whatever
    # its age, stamped by the archive; in any order (a newest-first page
    # brings a call's end before its propose). A sid this device holds or
    # finished (Calls, Settled), a ringing propose ObserveArchive holds for
    # its next page (HeldProposes), or one the chat's history has a row of
    # (CallLogged: this device's own, before a restart) gets no second row.
    #
    # The row, once the propose and the call's end are both known:
    #   outgoing (our propose): the peer's <reject/> declined (unanswered
    #     for <timeout/>; none at all for <tie-break/>), our <retract/> unanswered, a
    #     <finish/> after the peer's <proceed/> ended with the span between
    #     them (failed for a fault, FAULTS); without one, ended too, its
    #     length unknown (0): only a session both sides had is finished, and
    #     one with no proceed was started directly ("The direct start");
    #   incoming (the peer's propose): our other device's <proceed/>,
    #     <accept/> other_device, its <reject/> declined with reason
    #     other_device, as the ring here ends live;
    #     this device's own <reject/> declined, its <proceed/> and a
    #     <finish/> ended; a <finish/> with no proceed other_device (a
    #     session started directly with that device); the caller's
    #     <retract/> missed (one to a sibling's full JID is that sibling's).
    # The stranger and room rules hold for an incoming row as for a ring.
    # Nothing rings, alerts or is told on the bus: the row is history. The
    # call tier has none to file it in and tells of a missed one instead
    # (tier.tcl observed), once the caller's <retract/> is read. In the
    # archive's order what answered the call comes before it. A propose with
    # neither an answer nor an end is not told: a caller whose link died
    # leaves one, and so does a call another device of ours is on, taken in a
    # session started directly, which no <proceed/> or <accept/> names on any
    # server.
    variable Observed [dict create]
    # sid -> the stamp of its end: a call the call tier takes for missed and
    # tells of once the archive is read up to there (TellMissed), since the
    # caller's <retract/> may be known before the propose is read and what
    # answered the call after it: a walk begun again from its cursor's stamp.
    variable MissedOpen [dict create]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # The archive's end of call $sid proposed by $from: the first one
    # written from our own account (another device's answer) or by the
    # propose's sender (its retract or finish); "" for none. A retract or
    # finish from anyone else names a sid only, and ends nothing. A retract
    # counts where nothing else does, whichever was read first; but another
    # device's answer stamped after it only crossed it, and the call was missed.
    method ArchivedEnd {sid from myJid} {
        if {![dict exists $ArchivedEnds $sid]} { return "" }
        set missed ""
        set others {}
        foreach end [dict get $ArchivedEnds $sid] {
            set own [jid matches-bare [dict get $end from] $myJid]
            if {!$own && ![jid matches-bare [dict get $end from] $from]} continue
            if {[dict get $end outcome] ne "missed"} {
                lappend others [expr {$own && [dict get $end outcome] ne "self"}] $end
            } elseif {$missed eq "" || [dict get $end stamp] < [dict get $missed stamp]} {
                set missed $end
            }
        }
        foreach {answer end} $others {
            if {!$answer || $missed eq "" || [dict get $end stamp] <= [dict get $missed stamp]} { return $end }
        }
        return $missed
    }

    # The archive's JMI messages (XEP-0353 §5, the <store/> hint every one
    # carries): the account walk's pages (accountwalk.tcl OnPeek, OnCatchup) and
    # the call tier's (client.tcl OnCallInboxWalk), their <result/> nodes as
    # they came. A device that was not on the stream when a call came -- its
    # app killed, a push the only word of it, a session the server could not
    # resume -- never had the propose live: the server routed it to the
    # account's devices online then. The push rang the phone all the same,
    # and only this tells it what became of the call.
    #
    # Only a propose younger than a ring counts; anything older is history
    # this device never rang for. Such a propose
    #   - that the archive also shows over -- another device of ours took
    #     it (<proceed/>, <accept/>) or declined it (<reject/>), the
    #     caller's <finish/> after a session, the caller's <retract/> to us
    #     -- ends here at once: <Ended> -sid with other_device, or missed
    #     with calls:<Missed> for a retract, and its row, never a ring;
    #   - that nothing shows over rings as a live one would, for what is
    #     left of the caller's ring.
    # Its end may come in a page read before or after the propose's
    # (ArchivedEnds), and a call ringing here is ended by the archive's word
    # as by the live one (OnMessage). A call this device finished (Settled)
    # or holds is never rung again. The stranger and room rules are the
    # live propose's (HandleJmiPropose).
    #
    # $more is 1 for a forward walk's page that is not its last: a propose
    # nothing in it ends is held (HeldProposes) until the next page, whose
    # ends are read first, or HELD_PROPOSE_MS, then rings for what is left
    # of the ring, so a propose at a page's foot with our other device's
    # proceed at the next page's head does not flash the call screen and a
    # <ringing/> to the caller.
    #
    # $whole is 1 at the true end of the call tier's walk (WalkOver).
    method ObserveArchive {results {more 0} {whole 0}} {
        if {[$calls DeferPage $results $more $whole]} return
        set myJid [$client cget -jid]
        if {$myJid eq ""} return
        set myBare [jid bare $myJid]
        set now [tacky::clock microseconds]
        set ringMs [$calls RingMs]
        set horizon [expr {$ringMs * 1000}]
        set reach [$calls StaleLimitUs]
        dict for {s ends} $ArchivedEnds {
            set ends [lmap end $ends { if {$now - [dict get $end at] > $horizon} continue; set end }]
            if {[llength $ends]} { dict set ArchivedEnds $s $ends } else { dict unset ArchivedEnds $s }
        }
        set ns $::tacky_jingle::NS_JMI
        set proposes {}
        set history {}
        foreach node $results {
            set fwd [lindex [xsearch $node forwarded -ns urn:xmpp:forward:0] 0]
            if {$fwd eq ""} continue
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq "" || [xsearch $msg -get @type] in {groupchat error}} continue
            # A catch-up's page is mostly not calls: the JMI child first,
            # before the stamp and the addresses are read.
            set jmi ""
            foreach action {propose proceed accept reject retract finish} {
                set child [xsearch $msg $action -ns $ns -get node]
                if {$child ne ""} { set jmi [list $action $child]; break }
            }
            if {$jmi eq ""} continue
            # The archive's stamp, on the server's clock, against now on
            # ours: moved by the offset as known (FromServerClock). Read as
            # written, with none: a propose then skipped for its age has
            # rung through the flush already when it was live.
            set stamp [$calls FromServerClock \
                [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]]
            if {$stamp eq ""} continue
            set age [expr {max(0, $now - $stamp)}]
            set msg [$client ingressAddresses $msg]
            if {$msg eq ""} continue
            set from [xsearch $msg -get @from]
            set to [xsearch $msg -get @to]
            if {![jid valid $from]} continue
            # Whatever its age, the account's call history (ObserveSibling),
            # read once this page's rings and ends are settled below.
            lassign $jmi action child
            lappend history [list $action $child $from $to [expr {min($stamp, $now)}] $msg]
            # As a propose in the flush is judged (StaleLimitUs): the ring,
            # plus the skew until this session's offset is in. A server that
            # keeps no propose offline (the ejabberd rig, no mod_offline)
            # hands it to this path alone, and with the device's clock fast
            # and no offset yet the call was skipped without a word.
            if {$age > $reach} continue
            set own [jid matches-bare $from $myJid]
            foreach action {propose proceed accept reject retract finish} {
                set child [xsearch $msg $action -ns $ns -get node]
                if {$child eq ""} continue
                set sid [xsearch $child -get @id]
                if {$sid eq ""} break
                if {$action eq "propose"} {
                    if {!$own} { lappend proposes [list $sid $msg $from $age $child] }
                    break
                }
                # A call held here: the archive's word is the live one's.
                if {[$record has $sid]} {
                    # Live, a <finish/> does not end a ring; here it says that
                    # the session was had, by another device of ours.
                    if {$action eq "finish" && [$calls PeerMatches $sid $from]} { $calls openings AnswerUnsaid $sid }
                    if {$action eq "finish" && [$record get $sid state] eq "ringing"
                            && [$calls PeerMatches $sid $from]} {
                        $calls Finish $sid other_device
                        break
                    }
                    $calls OnMessage $msg
                    break
                }
                $calls tier doubtOver $action $sid $from
                set end ""
                if {$own && $action in {proceed accept reject}
                        && [jid norm $from] eq [jid norm $myJid]} {
                    # This device's own answer, from before a restart or
                    # a call tier's rebuild (this module never saw it):
                    # the call is ours, not another device's, and its row,
                    # if any, is written.
                    set end [list self ""]
                } elseif {$own && $action eq "reject"} {
                    # Another device of ours turned it away: declined
                    # there, reason other_device, or for a call that
                    # crossed it.
                    set end [list declined [expr {[xsearch $child tie-break -get node] eq ""
                        ? "other_device" : "tie-break"}]]
                } elseif {$own && $action in {proceed accept}} {
                    set end [list other_device ""]
                } elseif {!$own && $action eq "finish"} {
                    set end [list other_device ""]
                } elseif {!$own && $action eq "retract"
                        && ([jid resource $to] eq "" || [jid norm $to] eq [jid norm $myJid])} {
                    # To our bare JID, or to us: the caller gave up. One
                    # to a sibling's full JID is that device's (OnMessage).
                    set end [list missed retracted]
                }
                if {$end ne ""} {
                    lassign $end outcome reason
                    dict lappend ArchivedEnds $sid [dict create outcome $outcome \
                        reason $reason at $now from $from stamp [expr {min($stamp, $now)}]]
                }
                break
            }
        }
        # The proposes an earlier page held (L1) are judged now, with
        # this page's ends in ArchivedEnds, aged by the wait.
        if {$HeldTimer ne ""} {
            tacky::clock after cancel $HeldTimer
            set HeldTimer ""
        }
        # How far the archive is read: this page's last stamp, the call tier's
        # walk going forward only (client.tcl CallInboxWalkPage); the full
        # tier's pages, some newest first, do not ask.
        set upto ""
        if {[llength $results]} {
            catch {set upto [$calls FromServerClock [ParseTimestamp \
                [xsearch [lindex $results end] forwarded -ns urn:xmpp:forward:0 \
                    delay -ns urn:xmpp:delay -get @stamp]]]}
        }
        set full [$calls tier full]
        set aged {}
        set held {}
        dict for {sid h} $HeldProposes {
            lassign $h msg from age child at
            set age [expr {$age + max(0, $now - $at)}]
            if {$age > $reach} { lappend aged $sid; continue }
            lappend held [list $sid $msg $from $age $child]
        }
        set HeldProposes [dict create]
        foreach p [concat $held $proposes] {
            lassign $p sid msg from age child
            if {[$record has $sid] || [$record settled $sid]} continue
            # A call the history holds a row of already: the call tier's
            # (its ledger, written at the promotion) or this device's
            # before a restart. Never rung or logged again.
            if {[$calls tier logged $from $sid]} {
                $calls NoteSettled $sid
                continue
            }
            set end [$self ArchivedEnd $sid $from $myJid]
            if {$end ne "" && [dict get $end outcome] eq "self"} {
                jlog inform "call $sid from [jid bare $from]: answered here before, not ringing"
                dict unset ArchivedEnds $sid
                $calls NoteSettled $sid
                continue
            }
            # Taken back past what is read (MissedOpen): held till then.
            if {!$full && !$whole && $end ne "" && [dict get $end outcome] eq "missed"
                    && ($upto eq "" || [dict get $end stamp] > $upto)} {
                dict set HeldProposes $sid [list $msg $from $age $child $now]
                continue
            }
            if {$end ne ""} {
                set judged [$calls callers judge $from $msg]
                if {$judged eq "occupant"} continue
                set bare [jid bare $from]
                if {$judged eq "stranger"} {
                    if {[dict get $end outcome] eq "missed"} {
                        $calls Doubt $sid $from $msg [expr {$now - $age}]
                        $calls ForgetDoubt $sid
                    }
                    continue
                }
                dict unset ArchivedEnds $sid
                set video [$calls ProposeHasVideo $child]
                jlog inform "call $sid from $bare: over in the archive ([dict get $end outcome]), not ringing"
                $calls ending Over $sid $from $video [dict get $end outcome] [dict get $end reason] \
                    -at [dict get $end stamp]
                continue
            }
            # A forward walk's page with more to come: the end may sit at
            # the top of the next page. The ring
            # waits for that page, or HELD_PROPOSE_MS, whichever first.
            if {$more} {
                dict set HeldProposes $sid [list $msg $from $age $child $now]
                continue
            }
            jlog inform "call $sid from [jid bare $from]: a propose [expr {$age / 1000000}] s old in the archive rings"
            $calls HandleJmiPropose $msg $sid $from
            $calls DoubtedSince $sid [expr {$now - $age}]
            if {[$record has $sid] && [$record get $sid state] eq "ringing"} {
                # The ring left; the skew forgiven above is forgiven here
                # too, or a propose let in by it would ring out at once.
                if {$reach > $horizon} { set age [expr {max(0, $age - $::tacky_calls::StaleSkewAllowanceUs)}] }
                $calls ArmRingTimer $sid [expr {max(0, $ringMs - $age / 1000)}]
            }
        }
        if {[dict size $HeldProposes]} {
            set HeldTimer [tacky::clock after $::tacky_calls::HELD_PROPOSE_MS [mymethod ObserveArchive {} 0]]
        }
        foreach h $history {
            lassign $h action child from to at msg
            $self ObserveSibling $action $child $from $to $at $msg
        }
        foreach sid $aged { if {!$full && [dict exists $Observed $sid]} { $self FileObserved $sid } }
        if {!$full} { $self TellMissed $upto $whole }
    }

    method ObserveSibling {action child from to at {msg ""}} {
        set sid [xsearch $child -get @id]
        if {$sid eq "" || ![jid valid $from]} return
        if {$to ne "" && ![jid valid $to]} return
        if {[$record has $sid]} return
        set myJid [$client cget -jid]
        if {$myJid eq ""} return
        set own [jid matches-bare $from $myJid]
        if {$own && ($to eq "" || [jid matches-bare $to $myJid]) && $action ne "accept"} return
        if {[dict exists $Observed $sid]} {
            set e [dict get $Observed $sid]
        } else {
            set e [dict create peer "" dir "" video 0 proposed "" answered "" \
                proceeds {} end "" filed 0 msg "" answered_by "" retracted "" others {}]
        }
        if {[dict get $e filed]} return
        set peer [if {$own} {string cat $to} else {string cat $from}]
        if {$peer ne "" && ![jid matches-bare $peer $myJid]} {
            # One call, one peer: a message naming another is not this
            # call's (a sid reused, or forged).
            if {[dict get $e peer] ne "" && ![jid matches-bare $peer [dict get $e peer]]} return
            dict set e peer [jid norm [jid bare $peer]]
        }
        # Another device's answer the archive stamped after the caller's
        # <retract/> only crossed it (ArchivedEnd), whichever is read first.
        # Of one that came live the archive's time is not known: as read.
        if {$own && $msg ne "" && $action in {proceed accept reject} && [jid norm $from] ne [jid norm $myJid]} {
            if {[dict get $e retracted] ne "" && $at > [dict get $e retracted]} return
            dict set e others [jid norm $from] $at
        }
        set ns $::tacky_jingle::NS_JMI
        # Dropped for the other of two calls that crossed, by our device's
        # word or by the peer's of our call: no row. A caller's <retract/>
        # of its own call is no such word, or it could ring with no trace.
        if {[xsearch $child tie-break -get node] ne "" && ($action eq "reject"
                || ($action eq "retract" && $own))} {
            dict set e filed 1
        }
        switch -- $action {
            propose {
                dict set e dir [expr {$own ? "out" : "in"}]
                dict set e video [$calls ProposeHasVideo $child]
                dict set e proposed $at
                if {$msg ne ""} { dict set e msg $msg }
                if {$msg eq "" && !$own} {
                    dict set e msg [j message -from $from -to $to -type chat]
                }
            }
            proceed - accept {
                if {$own} {
                    dict set e dir in
                    dict set e proceeds [jid norm $from] $at
                } elseif {[dict get $e answered] eq ""} {
                    dict set e dir out
                    dict set e answered $at
                    dict set e answered_by [jid norm $from]
                }
            }
            reject {
                if {$own} {
                    dict set e dir in
                    # This device's own (before a restart) plain, another
                    # device's declined there (reason other_device).
                    set why [expr {[jid norm $from] eq [jid norm $myJid] ? "" : "other_device"}]
                    dict set e end [list declined $why $at]
                } else {
                    dict set e dir out
                    set why [lindex [xsearch $child reason * -get tag] 0]
                    if {$why eq "timeout"} {
                        dict set e end [list unanswered timeout $at]
                    } elseif {$why eq "busy"} {
                        dict set e end [list busy busy $at]
                    } else {
                        dict set e end [list declined "" $at]
                    }
                }
            }
            retract {
                if {$own} {
                    # Our caller's word to a second resource of the peer that
                    # proceeded late (HandleJmiProceed): the call went on.
                    # So too the word to one that rang after a direct start
                    # was taken, which no <proceed/> names (answered_by "").
                    set by [dict getdef $e answered_by ""]
                    if {[jid resource $to] ne "" && [jid norm $to] ne $by} return
                    dict set e dir out
                    if {[dict get $e end] eq ""} {
                        dict set e end [list unanswered "" $at]
                    }
                } else {
                    dict set e dir in
                    # To a sibling's full JID: that sibling lost the race to
                    # another of ours, which took the call with its proceed
                    # or a session started directly. The call went on.
                    set proceeds [dict get $e proceeds]
                    if {[jid resource $to] ne "" && ([dict size $proceeds] > 1
                            || [jid norm $to] ne [jid norm $myJid])} return
                    if {$msg ne ""} {
                        dict set e retracted $at
                        dict for {res when} [dict get $e others] {
                            if {$when <= $at} continue
                            dict unset e proceeds $res
                            if {[dict get $e end] eq [list declined other_device $when]} { dict set e end "" }
                        }
                    }
                    if {[dict get $e end] eq ""} {
                        dict set e end [list missed retracted $at]
                    }
                }
            }
            finish {
                set why [lindex [xsearch $child reason * -get tag] 0]
                if {[dict get $e end] eq "" || [lindex [dict get $e end] 0] eq "missed"} {
                    dict set e end [list [expr {$why in $::tacky_calls::FAULTS ? "failed" : "finished"}] $why $at]
                }
            }
        }
        if {![dict exists $Observed $sid] && [dict size $Observed] >= $::tacky_calls::OBSERVED_MAX} {
            dict unset Observed [lindex [dict keys $Observed] 0]
        }
        dict set Observed $sid $e
        if {![dict get $e filed]} { $self FileObserved $sid }
    }

    # The row of an observed call, once there is one to file
    # (ObserveSibling).
    method FileObserved {sid {read 0}} {
        set e [dict get $Observed $sid]
        if {[dict get $e proposed] eq "" || [dict get $e peer] eq ""} return
        if {[$record settled $sid] || [dict exists $HeldProposes $sid]
                || [$record has $sid]} return
        set myJid [jid norm [$client cget -jid]]
        set dir [dict get $e dir]
        set end [dict get $e end]
        set proceeds [dict get $e proceeds]
        set outcome ""
        set reason ""
        set at ""
        set duration 0
        if {$dir eq "out"} {
            if {$end eq ""} return
            lassign $end outcome reason at
            if {$outcome in {finished failed}} {
                set answered [dict get $e answered]
                if {$outcome eq "finished"} {
                    set outcome ended
                }
                if {$answered ne ""} {
                    set duration [expr {max(0, ($at - $answered) / 1000)}]
                }
            }
        } else {
            # Another device of ours took it: as the ring here ends live.
            set taker ""
            dict for {res when} $proceeds {
                if {$res ne $myJid} { set taker $when; break }
            }
            if {$taker ne "" && ![dict exists $proceeds $myJid]} {
                set outcome other_device
                set at $taker
            } elseif {$end ne ""} {
                lassign $end outcome reason at
                if {$outcome in {finished failed}} {
                    if {[dict exists $proceeds $myJid]} {
                        if {$outcome eq "finished"} { set outcome ended }
                        set duration [expr {max(0, ($at - [dict get $proceeds $myJid]) / 1000)}]
                    } else {
                        # Finished, so someone took it, and nobody's proceed:
                        # another device of ours, in a session the caller
                        # started directly ("The direct start").
                        set outcome other_device
                        set reason ""
                    }
                }
            } else {
                return
            }
            # $read: the archive was read up to its end (TellMissed).
            if {!$read && $outcome eq "missed" && ![$calls tier full]} {
                dict set MissedOpen $sid $at
                return
            }
            set msg [dict get $e msg]
            set from [xsearch $msg -get @from]
            if {[jid valid $from] && [set judged [$calls callers judge $from $msg]] ne ""} {
                dict set Observed $sid filed 1
                if {$judged eq "stranger" && $outcome eq "missed" && ![dict size $proceeds]} {
                    $calls tier strangerMissed $sid $from $msg [dict get $e proposed]
                }
                return
            }
        }
        dict set Observed $sid filed 1
        set chat [dict get $e peer]
        if {[$calls tier logged $chat $sid]} return
        set row [dict create state $outcome direction $dir duration_ms $duration \
            video [dict get $e video] sid $sid reason $reason]
        $calls tier observed $chat $row $at [dict size $proceeds]
    }

    # The missed calls of MissedOpen whose end is at UPTO or before, how far
    # the archive is read, or all at its true end (WHOLE): told, unless an
    # answer came with it. The rest wait for the next page or walk.
    method TellMissed {upto whole} {
        dict for {sid at} $MissedOpen {
            if {!$whole && ($upto eq "" || $at > $upto)} continue
            dict unset MissedOpen $sid
            if {![dict exists $Observed $sid]} {
                jlog warn "call $sid, missed, is not told: too many calls came since (OBSERVED_MAX)"
            } elseif {![dict get $Observed $sid filed]} {
                $self FileObserved $sid 1
            }
        }
    }

    # Whether the call $sid is held here or over here, or another device's
    # answer to it was seen (ObserveSibling), for the calls the call tier could not judge
    # (client.tcl CallInboxCalls).
    method Observes {sid} {
        expr {[$record has $sid] || [$record settled $sid]
            || ([dict exists $Observed $sid] && [dict size [dict get $Observed $sid proceeds]])}
    }

    # The call tier's walk is over: a propose held for its next page
    # (HeldProposes) is judged now, behind what waits for the roster.
    # $whole: it reached the archive's end, or there is none.
    method WalkOver {{whole 1}} {
        if {![dict size $HeldProposes] && ![dict size $MissedOpen] && ![$calls undecided]} return
        $self ObserveArchive {} 0 $whole
    }

    # What waits is judged here no more (client.tcl CallsLeftUndecided).
    method DropDeferred {} {
        $calls DropWaiting
        if {$HeldTimer ne ""} { tacky::clock after cancel $HeldTimer }
        set HeldTimer ""
        set HeldProposes [dict create]
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_elsewhere { namespace path [list ::tacky_calls {*}[namespace path]] }
