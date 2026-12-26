# XEP-0343: the file over a WebRTC data channel. The peer connection, its
# descriptions and candidates, the DTLS fingerprint sealed to the device, and
# the window of bytes.
#
# A data channel's DTLS fingerprint is sealed with OMEMO as a call's is
# (calls.tcl, "OMEMO-verified DTLS", whose procs do the work): the
# <fingerprint xmlns=dtls:0> inside the wrapped ice-udp transport becomes
# one in the draft's namespace holding an OMEMO <encrypted/> whose
# payload is the fingerprint text, so a server that swaps the
# fingerprint in the signalling cannot sit in the middle of the DTLS
# handshake. Where a call learns of the peer's device from JMI, a file
# session asks the device's caps: one advertising NS_DTLS_SEAL seals its
# own and is sealed for (SealWanted), whatever the chat's OMEMO switch,
# and under JET too (defence in depth: the bytes are end-to-end already,
# the session's metadata and the peer's addresses are not). A sealed
# fingerprint from anyone is opened. A seal that will not open, one
# from a device the user refused, a plain fingerprint (or none) from a
# device that advertises sealing, a fingerprint both plain and sealed
# from one, or seals by two devices, end the session security-error,
# and a send goes by upload. The seal is OMEMO 2 (its envelope's <body/>)
# to a device advertising JET-OMEMO 2 in a chat that writes OMEMO 2,
# else OMEMO 0.3 as a call's.

tacky::type tacky_jinglefile_datachannel {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    typevariable NS_ICE     urn:xmpp:jingle:transports:ice-udp:1
    typevariable NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    typevariable SEAL_WAIT_STEPS   20

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # -- the face of a transport (switching.tcl) --------------------------------

    method here {} { $facade HaveDataChannel }

    method takes {content} {
        set wrapped [xsearch $content transport -ns $::tacky_jinglefile::NS_DC -get node]
        expr {$wrapped ne "" && [$self here] && [::jinglesdp::unwrap_transport $wrapped] ne ""}
    }

    # A sealed DTLS fingerprint is opened now: one that will not open, or a
    # plain one where $seal says the device seals, is no transport to answer.
    method take {jingle from content seal} {
        set opened [$self OpenSealed [xsearch $jingle -get @sid] $jingle $from $seal]
        if {[lindex $opened 0] ne "ok"} { return [list refused [lindex $opened 1]] }
        lassign $opened - jingle verified
        lassign $verified dev - trust
        list ok [list seal [expr {$seal || $verified ne ""}] dtls_device $dev dtls_trust $trust offer $jingle]
    }

    method offer {sid how} { $client extdisco fetch -command [mymethod StartOffer $sid] }

    # The data channel the offer came with may be gone since: the account's
    # connections went through a proxy (account.tcl RouteChanged), which ICE
    # over UDP would go around. IBB is asked for in its place.
    method answer {sid how} {
        if {![$self here]} {
            $facade ReplaceWithIbb $sid
            return
        }
        $client extdisco fetch -command [mymethod StartAnswer $sid]
    }

    method accepted {sid jingle from} {
        set pc [$sessions get $sid pc]
        if {$pc eq ""} {
            $sessions Fail $sid "session-accept before our offer" failed-transport 1
            return
        }
        set opened [$self OpenSealed $sid $jingle $from [$sessions get $sid seal]]
        if {[lindex $opened 0] ne "ok"} {
            $sessions Fail $sid [lindex $opened 1] security-error 1
            return
        }
        if {[catch {::jinglesdp::to_sdp [lindex $opened 1] -initiator 0} sdp]} {
            $sessions Fail $sid "malformed session-accept: $sdp" failed-application 1
            return
        }
        $sessions set $sid state connecting
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type answer
        $self DrainCandidates $sid
    }

    method answered {sid} {}
    method finish {sid} {}

    method drop {sid} {
        if {![$sessions holds $sid]} return
        set pc [$sessions get $sid pc]
        if {$pc ne ""} { catch {::tacky::media closePeer $pc} }
        $sessions set $sid pc ""
        $sessions set $sid channel_open 0
    }

    # -- the peer connection ------------------------------------------------------

    # The initiator's pc: the channel is opened before the offer, and the
    # offer arrives as a localDescription event (OnMediaEvent).
    method StartOffer {sid iceServers} {
        if {![$sessions holds $sid]} return
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} {
            $self NoRelayToOffer $sid
            return
        }
        if {[catch {$self CreatePc $sid $iceServers} err]} {
            $sessions Fail $sid "media: $err" failed-transport 1
            return
        }
        set pc [$sessions get $sid pc]
        ::tacky::media openDataChannel $pc -label file
        if {![$sessions holds $sid]} return
        ::tacky::media setLocalDescription $pc -type offer
    }

    # ice_relay_only (extdisco.tcl): a data channel goes over TURN alone,
    # its pc relay-only. None listed: "-", for the caller to go another way;
    # else the servers the pc takes.
    method RelayServers {sid iceServers} {
        $sessions set $sid relay_only 0
        if {![$client extdisco relayOnly]} { return $iceServers }
        set turn [extdisco_turn_only $iceServers]
        if {[llength $turn] == 0} { return - }
        $sessions set $sid relay_only 1
        return $turn
    }

    # A relay-only data channel with no TURN service to go over, as the
    # initiator. Nothing sent yet (the first offer): the session starts on
    # the next transport of its order, SOCKS5 or IBB; none left, the file
    # goes by upload. A replace on the way: the next transport by
    # transport-replace, as when a data channel fails (OnTransportFailed).
    method NoRelayToOffer {sid} {
        set s [$sessions get $sid]
        set why "ice_relay_only and no TURN service for a data channel"
        if {[dict get $s state] ne "offering"} {
            $facade OnTransportFailed $sid $why
            return
        }
        set next [$facade NextTransport $sid]
        if {$next eq ""} {
            $sessions Fail $sid $why "" [expr {[dict get $s direction] eq "send"}]
            return
        }
        jlog inform "direct transfer $sid: $why; offering $next"
        $sessions set $sid transport $next
        $client file p2pTransport [dict get $s transfer_id] $next
        [$facade way $next] offer $sid initiate
    }

    # The responder's pc: the offer applied, the answer generated (by the
    # backend for `autoAnswer`, else asked for), candidates drained.
    method StartAnswer {sid iceServers} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        # -initiator names the author of the content map (jinglesdp): the
        # offer is the initiator's, and an answer read by the initiator the
        # responder's (-initiator 0 at the session-accept and the
        # transport-accept). A data-channel m-line carries no direction, so
        # the flag changed nothing here while it was inverted.
        if {[catch {::jinglesdp::to_sdp [dict get $s offer] -initiator 1} sdp]} {
            $sessions Fail $sid "malformed session-initiate: $sdp" failed-application 0
            return
        }
        # ice_relay_only with no TURN service: an offer we receive asks for
        # IBB in its place, as through a proxy (ReplaceWithIbb); any other
        # answer (a retry, a file asked for again) fails, the sender's cue
        # for its own fallback.
        if {[set iceServers [$self RelayServers $sid $iceServers]] eq "-"} {
            set why "ice_relay_only and no TURN service for a data channel"
            if {[dict get $s direction] eq "recv" && [dict get $s state] eq "connecting"
                    && ![dict get $s replacing_dc]} {
                $facade ReplaceWithIbb $sid $why
            } else {
                $sessions Fail $sid $why failed-transport 0
            }
            return
        }
        if {[catch {$self CreatePc $sid $iceServers} err]} {
            $sessions Fail $sid "media: $err" failed-transport 0
            return
        }
        set pc [$sessions get $sid pc]
        ::tacky::media setRemoteDescription $pc -sdp $sdp -type offer
        if {![$sessions holds $sid]} return
        if {![::tacky::media capability autoAnswer]} {
            ::tacky::media setLocalDescription $pc -type answer
            if {![$sessions holds $sid]} return
        }
        $self DrainCandidates $sid
    }

    # Candidates, inside the wrapper (or bare, from a peer that trickles
    # them so); buffered until the pc exists.
    method HandleTransportInfo {stanza jingle sid from} {
        $sessions AckIq $stanza
        if {[$sessions get $sid transport] eq "socks5"} {
            $facade HandleS5bInfo $sid $jingle
            return
        }
        set pc [$sessions get $sid pc]
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [::jinglesdp::unwrap_transport \
                [lindex [xsearch $content transport -gather node] 0]]
            if {$transport eq ""} continue
            xsearch $transport candidate -script cand {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} continue
                set full "candidate:$value"
                if {$pc eq "" || [$sessions get $sid state] eq "offered"} {
                    set buffered [$sessions getor $sid pending_candidates {}]
                    if {[llength $buffered] >= $::tacky_jinglefile::MAX_PENDING_CANDIDATES} continue
                    $sessions set $sid pending_candidates [list {*}$buffered [list $name $full]]
                } else {
                    ::tacky::media addRemoteCandidate $pc -candidate $full -mid $name
                }
            }
        }
    }

    method DrainCandidates {sid} {
        if {![$sessions holds $sid]} return
        set pc [$sessions get $sid pc]
        foreach entry [$sessions getor $sid pending_candidates {}] {
            lassign $entry name full
            ::tacky::media addRemoteCandidate $pc -candidate $full -mid $name
        }
        $sessions drop $sid pending_candidates
    }

    # Call $cont with $transportNode appended, its fingerprint sealed first
    # when the session seals and it is a data channel's. Keys still being
    # fetched hold it a step (SEAL_WAIT_STEPS of them); a seal that cannot
    # be made ends the session security-error.
    method WithSealed {sid transportNode cont {tries ""}} {
        if {![$sessions holds $sid]} return
        if {$tries eq ""} { set tries $SEAL_WAIT_STEPS }
        if {![$sessions get $sid seal] || [dict get $transportNode ns] ne $::tacky_jinglefile::NS_DC} {
            {*}$cont $transportNode
            return
        }
        if {[catch {$self SealTransport $sid $transportNode} sealed opts]} {
            if {[dict get $opts -errorcode] eq "TACKY_OMEMO_NOT_READY" && $tries > 0} {
                tacky::clock after $::tacky_jinglefile::SEAL_WAIT_STEP_MS \
                    [mymethod WithSealed $sid $transportNode $cont [expr {$tries - 1}]]
                return
            }
            set s [$sessions get $sid]
            $sessions Fail $sid "cannot seal the DTLS fingerprint for [dict get $s peer]: $sealed" \
                security-error [expr {[dict get $s direction] eq "send"}]
            return
        }
        {*}$cont $sealed
    }

    # A webrtc-datachannel transport with the ice-udp transport inside it
    # sealed for the peer (jingleseal.tcl jingle_seal_transport). Raises as
    # omemo encrypt does.
    method SealTransport {sid wrapped} {
        set peer [jid bare [$sessions get $sid peer]]
        if {[$self SealProfile [$sessions get $sid peer]] eq "v2"} {
            set cmd [list apply {{client peer text} {
                $client omemo encrypt_content $peer \
                    [list [j body -ns jabber:client -body $text]]
            }} $client $peer]
        } else {
            set cmd [list $client omemo encrypt $peer]
        }
        set kids {}
        foreach k [dict get $wrapped children] {
            if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $NS_ICE} {
                set k [jingle_seal_transport $client $k $peer $cmd]
            }
            lappend kids $k
        }
        dict set wrapped children $kids
        return $wrapped
    }

    # The OMEMO profile a seal for $full goes under: v2 to a device that
    # advertises JET-OMEMO 2 (it speaks OMEMO 2) in a chat that writes it,
    # else legacy.
    method SealProfile {full} {
        if {[$facade HaveJet2] && $::tacky_jinglefile::NS_JET_OMEMO2 in [$facade PeerFeatures $full]
                && ![catch {$client omemo ChatProfiles [jid bare $full]} cp]
                && "v2" in [dict get $cp profiles]} {
            return v2
        }
        return legacy
    }

    # A jingle from $from with the sealed fingerprints of its data-channel
    # transports opened (jingleseal.tcl jingle_open_transport): {ok JINGLE
    # VERIFIED}, VERIFIED {device fingerprint trust} of the sealing device or
    # "" when nothing was sealed, or {failed WHY}. $seal: the session seals,
    # so a plain fingerprint fails it.
    method OpenSealed {sid jingle from seal} {
        set peer [jid bare $from]
        set verified ""
        set sealedAny 0
        set unsealed 0
        set contents {}
        foreach content [dict get $jingle children] {
            if {[dict get $content tag] eq "content"} {
                set ckids {}
                foreach w [dict get $content children] {
                    if {[dict get $w tag] eq "transport" && [dict get $w ns] eq $::tacky_jinglefile::NS_DC} {
                        set wkids {}
                        foreach k [dict get $w children] {
                            if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $NS_ICE} {
                                set sealedHere [expr {[xsearch $k fingerprint -ns $NS_OMEMO_DTLS -get node] ne ""}]
                                set plainHere [expr {[xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] ne ""}]
                                if {$sealedHere} { set sealedAny 1 }
                                if {$sealedHere && $plainHere && $seal} {
                                    return [list failed "a DTLS fingerprint came both plain and sealed"]
                                }
                                if {$sealedHere && !$plainHere && ![$facade HaveSeal]} {
                                    return [list failed "a sealed DTLS fingerprint, and no OMEMO here to open it"]
                                }
                                set r [jingle_open_transport $client $k $peer]
                                if {[lindex $r 0] eq "failed"} { return $r }
                                lassign $r - k v
                                if {$v eq ""} {
                                    incr unsealed
                                } elseif {$verified ne "" && [lindex $v 0] != [lindex $verified 0]} {
                                    return [list failed "fingerprints sealed by two devices"]
                                } else {
                                    set verified $v
                                }
                            }
                            lappend wkids $k
                        }
                        dict set w children $wkids
                    }
                    lappend ckids $w
                }
                dict set content children $ckids
            }
            lappend contents $content
        }
        if {$verified ne "" && $unsealed} {
            return [list failed "a sealed fingerprint beside a transport not sealed"]
        }
        if {$seal && $verified eq ""} {
            return [list failed "the device advertises sealed DTLS but sent its fingerprint unsealed"]
        }
        dict set jingle children $contents
        if {$verified ne "" && [$sessions holds $sid]} {
            $sessions set $sid seal 1
            $sessions set $sid dtls_device [lindex $verified 0]
            $sessions set $sid dtls_trust [lindex $verified 2]
        }
        if {$verified ne ""} {
            jlog debug "direct transfer $sid: DTLS fingerprint sealed by $peer's device [lindex $verified 0] ([lindex $verified 2])"
        }
        return [list ok $jingle $verified]
    }

    method CreatePc {sid iceServers} {
        set pc $facade/$sid
        # -sid and -emit are for the remote backend, whose events go out on
        # the calls module under this sid.
        ::tacky::media createPeer $pc -command [mymethod OnMediaEvent $sid] \
            -ice-servers $iceServers -data 1 \
            -relay-only [$sessions getor $sid relay_only 0] \
            -sid $sid -emit [list $client emit calls]
        $sessions set $sid pc $pc
        return $pc
    }

    method OnMediaEvent {sid ev} {
        if {![$sessions holds $sid]} return
        set type [dict get $ev type]
        if {$type ni {localDescription dataMessage dataLow}} {
            jlog debug "direct transfer $sid media event: [dict remove $ev pc]"
        }
        # A relay-only pc's (ice_relay_only): whatever its backend gathered
        # beside the relays never reaches the peer.
        set relay [$sessions getor $sid relay_only 0]
        switch -- $type {
            localDescription {
                set sdp [dict get $ev sdp]
                if {$relay} { set sdp [extdisco_relay_sdp $sdp] }
                $self OnLocalDescription $sid $sdp [dict get $ev sdpType]
            }
            iceCandidate {
                set cand [dict get $ev candidate]
                if {$relay && [set cand [extdisco_relay_candidate $cand]] eq ""} return
                $self OnLocalCandidate $sid $cand [dict get $ev mid]
            }
            connectionState { $self OnPcState $sid [dict get $ev state] }
            dataChannel {
                if {[dict get $ev state] eq "open"} {
                    $self OnChannelOpen $sid
                } else {
                    $self OnChannelClosed $sid
                }
            }
            dataMessage { $facade OnBytes $sid [dict get $ev bytes] }
            dataLow     { $self OnLow $sid }
            error {
                if {[dict get $ev fatal]} {
                    $facade OnTransportFailed $sid "media: [dict get $ev reason]"
                } else {
                    jlog inform "direct transfer $sid media warning: [dict get $ev reason]"
                }
            }
        }
    }

    # The offer or the answer: the content named by the SDP's mid, its
    # wrapped transport, shipped as the initiate or the accept.
    method OnLocalDescription {sid sdp sdpType} {
        set s [$sessions get $sid]
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator \
                -initiator [dict get $s initiator]} jingle]} {
            $sessions Fail $sid "cannot read our own SDP: $jingle" failed-transport 1
            return
        }
        set content ""
        foreach c [xsearch $jingle content -gather node] {
            if {[llength [xsearch $c transport -ns $::tacky_jinglefile::NS_DC]] > 0} { set content $c; break }
        }
        if {$content eq ""} {
            $sessions Fail $sid "our SDP carries no data channel" failed-transport 1
            return
        }
        set transport [xsearch $content transport -ns $::tacky_jinglefile::NS_DC -get node]
        # The answer of a second data pc (the responder's, to a peer's
        # replaced data channel) is a transport-accept under the content
        # name the session already has,
        # never a new accept; it goes out with its DTLS fingerprint sealed
        # when the session seals (WithSealed). We never offer a second one.
        if {[dict get $s replacing_dc]} {
            $sessions set $sid replacing_dc 0
            if {$sdpType eq "answer"} {
                $self WithSealed $sid $transport [list $facade SendTransportVerdict $sid transport-accept]
            }
            return
        }
        if {$sdpType eq "offer"} {
            $sessions set $sid content_name [xsearch $content -get @name]
            $self WithSealed $sid $transport [list $facade ShipInitiate $sid]
        } elseif {$sdpType eq "answer"} {
            # The responder answers under the initiator's content name.
            $self WithSealed $sid $transport [list $facade ShipAccept $sid]
        }
    }

    method OnLocalCandidate {sid cand mid} {
        set s [$sessions get $sid]
        set value $cand
        if {[string match "candidate:*" $value]} { set value [string range $value 10 end] }
        set candNode [::jinglesdp::BuildCandidate $value]
        if {$candNode eq ""} return
        set cname [dict get $s content_name]
        if {$cname eq ""} { set cname $mid }
        set inner [j transport -ns $NS_ICE { j #as-is $candNode }]
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action transport-info -sid $sid {
            j content -creator initiator -name $cname {
                j #as-is [::jinglesdp::wrap_transport $inner]
            }
        }]
        if {[dict get $s initiator]} {
            dict set jingle attrs initiator [$client cget -jid]
        } else {
            dict set jingle attrs responder [$client cget -jid]
        }
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # A transport that ends while this side is `flushing` (every byte handed
    # over, the checksum out, the receipt awaited) is not a failure: the
    # receiver closes its pc right after its `received` and its terminate,
    # and the DTLS close reaches us directly while those two stanzas take
    # the server's road, so the close is usually seen first. The receiver's
    # word decides (success, or a cancel that ends the row without an
    # upload); the grace timer SentEverything arms is the floor.
    method OnPcState {sid state} {
        if {$state in {failed closed} && [$facade AllSent $sid]} {
            $facade SentEverything $sid
            return
        }
        switch -- $state {
            failed {
                if {[$sessions get $sid state] eq "flushing"} {
                    jlog debug "direct transfer $sid: peer connection failed while flushing; waiting for the receipt"
                    return
                }
                $facade OnTransportFailed $sid "ICE failed"
            }
            closed {
                if {[$sessions get $sid state] ni {complete done flushing verifying}} {
                    $facade OnTransportFailed $sid "peer connection closed"
                }
            }
        }
    }

    method OnChannelOpen {sid} {
        set s [$sessions get $sid]
        if {[dict get $s channel_open]} return
        $sessions set $sid channel_open 1
        $sessions set $sid state active
        $sessions ArmStallTimer $sid
        # The side that holds the file sends: the initiator of an offer, the
        # responder to a request (senders=responder).
        if {[dict get $s direction] eq "send"} {
            if {[catch {$facade OpenWire $sid} err]} {
                $sessions Fail $sid "cannot read the file: $err" failed-application 1
                return
            }
            $sessions set $sid window 0
            $self Pump $sid
        }
    }

    method OnChannelClosed {sid} {
        set s [$sessions get $sid]
        if {[dict get $s state] in {complete done flushing verifying}} return
        if {[$facade AllSent $sid]} {
            $facade SentEverything $sid
            return
        }
        # A closed channel with bytes still to hand over is a failure.
        $facade OnTransportFailed $sid "data channel closed"
    }

    # The send buffer drained below the mark: another window may go.
    method OnLow {sid} {
        if {[$sessions get $sid direction] ne "send"} return
        $sessions set $sid window 0
        $self Pump $sid
    }

    # Hand the backend up to a window of chunks, then wait for dataLow.
    method Pump {sid} {
        if {![$sessions holds $sid]} return
        set pc [$sessions get $sid pc]
        while {[$sessions getor $sid window 0] < $::tacky::media::DATA_WINDOW} {
            set chunk [$facade feed $sid $::tacky::media::DATA_CHUNK]
            if {![string length $chunk]} return
            if {[catch {::tacky::media sendData $pc $chunk} err]} {
                $sessions Fail $sid "send: $err" connectivity-error 1
                return
            }
            if {![$sessions holds $sid]} return
            set n [string length $chunk]
            $sessions set $sid window [expr {[$sessions get $sid window] + $n}]
            if {[$facade gone $sid $n] || ![$sessions holds $sid]} return
        }
    }

    # The pc a page's report is for (calls.tcl RemotePc), "" when none.
    method RemotePc {sid} {
        if {![$sessions holds $sid]} { return "" }
        return [$sessions get $sid pc]
    }
}
namespace eval ::tacky_jinglefile_datachannel { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
