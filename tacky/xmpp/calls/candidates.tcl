if 0 {
    tacky_calls_candidates - XEP-0176: the ways to reach each other. Ours go
    out one by one; theirs wait until the pc has the peer's description, or
    start its ICE anew. A DTLS fingerprint that comes this way (XEP-0320) too.
}

tacky::type tacky_calls_candidates {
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

    # Trickle a single ICE candidate to the peer. The API carries the SDP
    # attribute form ("candidate:foo bar baz..."); we strip the
    # "candidate:" prefix so jinglesdp::BuildCandidate sees the same
    # shape it parses out of SDP. An empty mid falls back to the bundle
    # group's audio MID.
    method OnLocalCandidate {sid cand mid} {
        set call [$record get $sid]
        set me [$client cget -jid]
        set isInitiator [dict get $call initiator]

        set value $cand
        if {[string match "candidate:*" $value]} {
            set value [string range $value 10 end]
        }
        if {$mid eq ""} { set mid $::tacky_calls::MID }

        set candNode [::jinglesdp::BuildCandidate $value]
        if {$candNode eq ""} return

        # A candidate for RTCP's own component (a backend that multiplexes
        # RTCP only where the peer does, rtcp_mux_policy negotiate): the
        # caller holds them until the peer's answer says whether it
        # multiplexes, and sends them only if it does not, so a peer that
        # does is never handed a component it has no use for.
        # ReleaseRtcpCandidates lets them go.
        if {$isInitiator && [xsearch $candNode -get @component] ne "1"} {
            switch -- [dict getdef $call remote_rtcp_mux ""] {
                "" {
                    set held [dict getdef $call held_rtcp {}]
                    lappend held [list $cand $mid]
                    $record set $sid held_rtcp $held
                    return
                }
                1 { return }
            }
        }

        # The content's credentials, or the first content's under BUNDLE
        # (one transport for all); none before our description exists.
        set ice [dict get $call local_ice]
        set cred {}
        if {[dict exists $ice $mid]} {
            set cred [dict get $ice $mid]
        } elseif {[dict size $ice]} {
            set cred [lindex [dict values $ice] 0]
        }
        set tOpts {}
        if {[llength $cred] == 2} {
            set tOpts [list -ufrag [lindex $cred 0] -pwd [lindex $cred 1]]
        }
        set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
            j content -creator initiator -name $mid {
                j transport -ns $::tacky_jingle::NS_ICE_UDP {*}$tOpts {
                    j #as-is $candNode
                }
            }
        }]
        set jingle [jingle_action $jingle transport-info $sid \
            [expr {$isInitiator ? "initiator" : "responder"}] $me]
        $calls SendJingle $sid $jingle
    }

    # Informational only — kept for visibility / future logging hooks. No
    # wire effect; the SDP ships from OnLocalDescription and candidates
    # trickle via OnLocalCandidate.
    method OnGatheringState {sid state} {
        # A Matrix peer is told when no more candidates come (the VoIP
        # module's end-of-candidates); Jingle has no word for it.
        if {$state eq "complete" && [$record has $sid] && [$record get $sid driver] ne ""} {
            catch {{*}[$calls DriverOf $sid] GatheringDone $sid}
        }
        return
    }

    # The candidates that arrived (and were buffered) before a remote
    # description was on this side's pc go to it in the order they came:
    # the callee's right after the offer is applied (StartIncomingMedia),
    # the caller's after the answer (HandleSessionAccept), since a callee
    # that trickles before our session-initiate reaches it, or before its
    # own accept, has nothing to wait for. A rejected one isn't fatal to a
    # description that just applied cleanly; OnMediaError logs and skips
    # it.
    method DrainRemoteCandidates {sid} {
        if {![$record has $sid pending_remote_candidates]} return
        foreach entry [$record get $sid pending_remote_candidates] {
            lassign $entry name full
            if {![$record has $sid contents $name]} {
                jlog debug "call $sid: a held candidate for content '$name', not the session's, dropped"
                continue
            }
            $calls media $sid addRemoteCandidate \
                -candidate $full -mid $name
            if {![$record has $sid]} return
        }
        $record unset $sid pending_remote_candidates
    }

    # The peer's answer is applied: whether it multiplexes RTCP (its SDP
    # has a=rtcp-mux, which jinglesdp writes for <rtcp-mux/> or a BUNDLE
    # group) decides what becomes of the RTCP candidates OnLocalCandidate
    # held, and of any still to come.
    method ReleaseRtcpCandidates {sid sdp} {
        if {![$record has $sid]} return
        set mux [regexp -line {^a=rtcp-mux\r?$} $sdp]
        $record set $sid remote_rtcp_mux $mux
        set held [dict getdef [$record get $sid] held_rtcp {}]
        $record unset $sid held_rtcp
        if {$mux} return
        foreach c $held {
            if {![$record has $sid]} return
            $self OnLocalCandidate $sid {*}$c
        }
    }

    # Trickled candidates (XEP-0176), and what else a transport-info may
    # carry: new credentials, which are an ICE restart (§5.4 -- the peer
    # generated a new ufrag and pwd), and a DTLS fingerprint (XEP-0320
    # lets one travel here rather than in the description).
    #
    # A restart is followed where the backend can renegotiate (the
    # iceRestart capability): the peer's last description with the new
    # credentials and candidates is applied, as the offer it is on the
    # callee's side and as the answer to a new offer of ours on the
    # caller's (FollowIceRestart), and our credentials go back in a
    # transport-info (OnLocalDescription).
    # A backend that cannot is told nothing, and the new generation's
    # candidates are not handed to an agent still on the old credentials;
    # the call is warned and lives or dies on the old path. A caller whose
    # backend can starts one itself when the path breaks (RestartIce).
    method HandleTransportInfo {stanza jingle sid from} {
        # Once the session is on the wire every content named has to be
        # one of its own, the creator too when given, as for content-modify
        # and content-remove: a candidate for a content never negotiated
        # has no m-section to go to, and is refused before anything is
        # applied. Before that (a Matrix peer's candidates ahead of its
        # offer) they are held, and DrainRemoteCandidates drops the ones
        # the session turns out not to have.
        foreach {name c} [jingle_contents $jingle] {
            if {![$record get $sid jingle]} break
            if {[$calls KnownContent $sid $c] eq ""} {
                jlog debug "transport-info from $from (sid=$sid): content '$name' is not the session's"
                $calls IqError $stanza bad-request
                return
            }
        }
        if {[calls_first_fingerprint $jingle] ne ""
                || [xsearch $jingle content transport fingerprint \
                        -ns $::tacky_jingle::NS_OMEMO_DTLS -get node] ne ""} {
            if {![$self TakeTransportFingerprint $stanza $jingle $sid $from]} return
            if {![$record has $sid]} return
        }
        set pc [$record get $sid pc]
        # A candidate has nowhere to go until a remote description is on
        # the pc: none at all while it is -1 (the JMI window, the extdisco
        # fetch), and on the caller's side none until the session-accept
        # is applied -- a pc holding only our offer rejects it. Both are
        # buffered in arrival order; DrainRemoteCandidates empties the
        # buffer once the description is applied.
        set hold [expr {$pc eq -1 || ([$record get $sid initiator]
                                      && ![$record get $sid accepted])}]
        set restart {}
        set remoteIce [$record get $sid remote_ice]
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [xsearch $content transport \
                -ns $::tacky_jingle::NS_ICE_UDP -get node]
            if {$transport eq ""} continue
            lassign [xsearch $transport -get {@ufrag @pwd}] ufrag pwd
            # A restart is new credentials, both of them. A transport that
            # repeats the peer's ufrag without its pwd is no restart: its
            # candidates go to the agent as ever. One naming another ufrag
            # without a pwd cannot be followed, and its candidates belong
            # to credentials the agent does not have.
            if {$ufrag ne "" && [dict exists $remoteIce $name]} {
                set known [dict get $remoteIce $name]
                if {$pwd ne "" && [list $ufrag $pwd] ne $known} {
                    dict set restart $name $transport
                    continue
                }
                if {$pwd eq "" && $ufrag ne [lindex $known 0]} {
                    jlog debug "transport-info: candidates under an unknown ufrag without a pwd skipped"
                    continue
                }
            }
            xsearch $transport candidate -script cand {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} {
                    jlog debug "transport-info: skipping unusable candidate"
                    continue
                }
                set full "candidate:$value"
                if {$hold} {
                    set buffered {}
                    if {[$record has $sid pending_remote_candidates]} {
                        set buffered [$record get $sid pending_remote_candidates]
                    }
                    if {[llength $buffered] >= $::tacky_calls::MAX_PENDING_CANDIDATES} {
                        jlog debug "transport-info: candidate buffer full"
                        continue
                    }
                    $record add $sid pending_remote_candidates [list $name $full]
                } else {
                    $calls media $sid addRemoteCandidate \
                        -candidate $full -mid $name
                }
            }
        }
        $calls AckIq $stanza
        if {[dict size $restart]} {
            $calls FollowIceRestart $sid $restart
        }
    }

    # A DTLS fingerprint in a transport-info (XEP-0320), sealed or not.
    # The first one known for the call is the peer's: it is opened as a
    # description's would be, counts for the SAS, and waits to go into the
    # description it was missing from. The same one again is nothing new;
    # a different one mid-call is a key swapped under the session and
    # fails it closed. Returns 0 when the stanza has been answered.
    method TakeTransportFingerprint {stanza jingle sid from} {
        # Only the contents that carry one: a content with no fingerprint
        # beside a sealed one is not a seal being stripped here.
        set kids {}
        foreach {- c} [jingle_contents $jingle] {
            if {[xsearch $c transport fingerprint -get node] ne ""} { lappend kids $c }
        }
        set only $jingle
        dict set only children $kids
        set known [$record get $sid dtls_remote]
        if {$known eq ""} {
            set opened [$calls OpenFingerprints $sid $only $from]
        } else {
            set opened [jingle_open_fingerprints $client $only [jid bare $from]]
            set why [if {[lindex $opened 0] eq "ok"} {$calls WrongSealer $sid [lindex $opened 2 0] [lindex $opened 2 1]}]
            if {$why ne ""} { set opened [list failed $why] }
        }
        if {[lindex $opened 0] eq "failed"} {
            $calls AckIq $stanza
            $calls FailCall $sid [lindex $opened 1] security-error "" \
                [expr {[lindex $opened 2] ne "heal"}]
            return 0
        }
        set plain [lindex $opened 1]
        set fp [calls_first_fingerprint $plain]
        if {$known ne "" && [string toupper $fp] ne [string toupper $known]} {
            $calls AckIq $stanza
            $calls FailCall $sid "the peer's DTLS fingerprint changed in a transport-info" security-error
            return 0
        }
        # Another content's: counted for the SAS while it
        # is not fixed, a key swapped under it once it is.
        if {$known ne ""} {
            set why [$calls NoteRemoteFingerprints $sid [calls_fingerprints $plain]]
            if {$why ne ""} {
                $calls AckIq $stanza
                $calls FailCall $sid "the peer's DTLS fingerprint changed in a transport-info: $why" security-error
                return 0
            }
        }
        if {$known eq ""} {
            set byName {}
            foreach c [dict get $plain children] {
                set node [xsearch $c transport fingerprint -ns $::tacky_jingle::NS_DTLS -get node]
                if {$node ne ""} { dict set byName [xsearch $c -get @name] $node }
            }
            $record set $sid pending_fingerprints $byName
        }
        return 1
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_candidates { namespace path [list ::tacky_calls {*}[namespace path]] }
