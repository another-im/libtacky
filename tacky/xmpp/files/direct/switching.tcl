# One transport after another: what is tried next when one fails, and either
# side's transport-replace, accept and reject. A failed data channel is never
# replaced by another one.
#
# A transport is a part of its own (datachannel, socks5, inband), asked by
# name (`way`, ../jinglefile.tcl) and by one face:
#
#   here                            this build and account have it
#   takes CONTENT                   the peer's <content/> names it, usably
#   take JINGLE FROM CONTENT SEAL   {ok FIELDS}, what the session keeps of the
#                                   peer's element, or {refused WHY}
#   offer SID initiate|replace      our element, sent when it is ready
#   answer SID accept|transport-accept   ours in answer to the peer's
#   accepted SID JINGLE FROM        the peer's answer to ours: go on
#   answered SID                    the peer has our session-accept
#   finish SID                      every byte is with the transport
#   drop SID                        let go
#
# and asks for the file by `feed` and `gone` (bytes.tcl).

tacky::type tacky_jinglefile_switching {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    method OnReplaceAck {sid stanza} {
        if {![$sessions holds $sid]} return
        if {[xsearch $stanza -get @type] ne "error"} return
        if {[$sessions get $sid initiator] || [$sessions get $sid state] ne "replacing"} return
        $sessions Fail $sid "the peer took no IBB in place of the data channel" unsupported-transports 0
    }

    # The account's connections now go through a proxy (account.tcl
    # RouteChanged): every session on a data channel ends
    # connectivity-error, as calls do, since its ICE over UDP would go on
    # around the proxy -- a send then goes by upload (the fallback), and
    # the sender of one we receive falls back as it does. An offer still
    # waiting for its accept has no pc and has given nothing away; it
    # stays, and its accept asks for IBB (ReplaceWithIbb).
    method EndDataChannels {why} {
        dict for {sid s} [$sessions all] {
            # A file already confirmed has nothing left to send.
            if {[dict get $s state] eq "done"} continue
            # A SOCKS5 transport set up without the proxy dials and listens
            # around it as ICE would; one set up through it stays.
            if {[dict get $s transport] eq "socks5"} {
                if {[dict get $s s5b_route] ne "" || [dict get $s state] eq "offered"} continue
            } elseif {[dict get $s transport] ne "datachannel"} continue
            if {[dict get $s direction] eq "recv" && ![dict get $s initiator]
                    && [dict get $s state] eq "offered"} continue
            $sessions Fail $sid $why connectivity-error [expr {[dict get $s direction] eq "send"}]
        }
    }

    method HandleTransportReject {stanza jingle sid from} {
        set s [$sessions get $sid]
        if {![dict get $s initiator] && [dict get $s state] eq "replacing"} {
            $sessions AckIq $stanza
            $sessions Fail $sid "the peer took no IBB in place of the data channel" unsupported-transports 0
            return
        }
        if {![dict get $s initiator] || [dict get $s state] ne "replacing"} {
            $sessions IqError $stanza out-of-order
            return
        }
        $sessions AckIq $stanza
        $self ReplaceRefused $sid "the peer rejected [$sessions TransportName [dict get $s transport]]"
    }

    method SendTransportVerdict {sid action transportNode} {
        set s [$sessions get $sid]
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action $action -sid $sid {
            j content -creator initiator -name [dict get $s content_name] {
                if {$transportNode ne ""} { j #as-is $transportNode }
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # The transport after the session's own in its order that both ends
    # can use, "" for none: what a failed one is replaced by.
    method NextTransport {sid} {
        set s [$sessions get $sid]
        set list [dict get $s transports]
        set i [lsearch -exact $list [dict get $s transport]]
        foreach t [lrange $list [expr {$i + 1}] end] {
            if {$t ne "datachannel" && [[$facade way $t] here]} { return $t }
        }
        return ""
    }

    # The iq answer to a transport-replace of ours (the initiator's, to
    # $transport). An error is the peer refusing it as a transport-reject
    # would (ReplaceRefused); a result says nothing yet, the
    # transport-accept or transport-reject is what decides.
    method OnOwnReplaceAnswer {sid transport stanza} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        if {[xsearch $stanza -get @type] ne "error" || ![dict get $s initiator]
                || [dict get $s state] ne "replacing" || [dict get $s transport] ne $transport} return
        set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
        $self ReplaceRefused $sid "the peer refused [$sessions TransportName $transport] ($cond)"
    }

    # Our transport-replace refused, by a transport-reject or an error:
    # the next transport of the session's order, as when the transport
    # itself failed; none left, the session fails and the sender uploads.
    # A peer that offers s5b and ibb and takes no SOCKS5 still gets IBB.
    method ReplaceRefused {sid why} {
        if {[$self NextTransport $sid] eq ""} {
            $sessions Fail $sid $why failed-transport 1
            return
        }
        # The replace is answered: no longer `replacing`, so
        # OnTransportFailed may replace again.
        $sessions set $sid state connecting
        $self OnTransportFailed $sid $why
    }

    # The transport of an offer's or a replace's $content that we take, the
    # first of our order: {TRANSPORT ok FIELDS}, FIELDS what the session keeps
    # of it; {TRANSPORT refused WHY} for one whose seal does not hold; {"" refused
    # ""} when there is none.
    method Pick {jingle from content seal} {
        foreach t {datachannel socks5 ibb} {
            set way [$facade way $t]
            if {[$way takes $content]} { return [list $t {*}[$way take $jingle $from $content $seal]] }
        }
        return {"" refused ""}
    }

    # What carried the bytes so far let go, whichever it was.
    method Disconnect {sid} {
        foreach t {datachannel socks5} { [$facade way $t] drop $sid }
    }

    # Our transport-replace, $node the transport it names.
    method ShipReplace {sid node} {
        set s [$sessions get $sid]
        set ours [dict get $s initiator]
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action transport-replace -sid $sid \
                -initiator [if {$ours} {$client cget -jid} else {dict get $s peer}] {
            j content -creator initiator -name [dict get $s content_name] {
                j #as-is $node
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [if {$ours} {mymethod OnOwnReplaceAnswer $sid [dict get $s transport]} else {mymethod OnReplaceAck $sid}]
    }

    # The initiator wants another transport: IBB is the one we take. As
    # the initiator, a responder's IBB in place of the data channel we
    # offered, before its accept (ReplaceWithIbb on its side): taken when
    # the peer speaks IBB and the file is small enough for it (the
    # session's `transports`), the session-accept that follows starting
    # the stream as for an IBB offer.
    method HandleTransportReplace {stanza jingle sid from} {
        set s [$sessions get $sid]
        if {[dict get $s initiator]} {
            # Crossing replaces (XEP-0166 §7.2.16): ours, in flight, is the
            # initiator's and wins; the responder's is refused tie-break,
            # and the responder takes ours (its own branch below, which
            # answers an initiator's replace whatever it asked meanwhile).
            if {[dict get $s state] eq "replacing"} {
                jlog inform "direct transfer $sid: the peer's transport-replace crossed ours; tie-break"
                $sessions IqError $stanza tie-break
                return
            }
            set content [lindex [xsearch $jingle content -gather node] 0]
            set ibb [xsearch $content transport -ns $::tacky_jinglefile::NS_IBB -get node]
            if {[dict get $s state] ne "offering" || [dict get $s direction] ne "send"
                    || [dict get $s transport] ne "datachannel"
                    || $ibb eq "" || [xsearch $ibb -get @sid] eq ""} {
                $sessions IqError $stanza out-of-order
                return
            }
            $sessions AckIq $stanza
            set way [$facade way ibb]
            if {"ibb" ni [dict get $s transports] || ![$way takes $content]} {
                $self SendTransportVerdict $sid transport-reject $ibb
                return
            }
            jlog inform "direct transfer $sid: the peer asks for IBB in place of the data channel"
            $self Disconnect $sid
            $sessions drop $sid pending_candidates
            $sessions set $sid transport ibb {*}[lindex [$way take $jingle $from $content 0] 1]
            $client file p2pTransport [dict get $s transfer_id] ibb
            $self SendTransportVerdict $sid transport-accept [$way IbbTransportNode $sid]
            return
        }
        $sessions AckIq $stanza
        # A request's session (we hold the file, senders=responder) is not
        # moved: the requester asks again instead.
        if {[dict get $s senders] ne "initiator"} {
            $self SendTransportVerdict $sid transport-reject ""
            return
        }
        set content [lindex [xsearch $jingle content -gather node] 0]
        set verdict refused
        if {[dict get $s state] ne "offered"} {
            lassign [$self Pick $jingle $from $content [dict get $s seal]] transport verdict fields
            if {$verdict ne "ok" && $transport ne ""} {
                $sessions Fail $sid $fields security-error 0
                return
            }
        }
        if {$verdict ne "ok"} {
            $self SendTransportVerdict $sid transport-reject \
                [xsearch $content transport -ns $::tacky_jinglefile::NS_IBB -get node]
            return
        }
        jlog inform "direct transfer $sid: the peer replaces its transport with [$sessions TransportName $transport]"
        $self Disconnect $sid
        $sessions drop $sid pending_candidates
        # The sender starts the bytes over on the new stream, from the
        # session's start (the <range/> offset its accept asked for, 0 for a
        # fresh transfer; OpenWire seeks there again), so the .part goes
        # back there too. Left as it was, the bytes the dead transport had
        # delivered would be counted twice and the file refused past its
        # size.
        if {[catch {$facade RestartPart $sid} err]} {
            $sessions Fail $sid "cannot rewrite: $err" failed-application 0
            return
        }
        $sessions set $sid transport $transport {*}$fields state connecting
        # A data channel anew (a libtacky up to 1.3.3 tried a second one).
        if {$transport eq "datachannel"} { $sessions set $sid replacing_dc 1 }
        $sessions ArmConnectTimer $sid
        if {$transport ne [dict get $s transport]} {
            $client file p2pTransport [dict get $s transfer_id] $transport
        }
        [$facade way $transport] answer $sid transport-accept
    }

    # The answers to our transport-replace, and to nothing else: one that
    # answers no replace of ours (§7.2.15, §7.2.16) is out of order.
    method HandleTransportAccept {stanza jingle sid from} {
        set s [$sessions get $sid]
        # Ours as the responder (ReplaceWithIbb): the accept, over IBB.
        if {![dict get $s initiator] && [dict get $s state] eq "replacing"
                && [dict get $s transport] eq "ibb"} {
            $sessions AckIq $stanza
            [$facade way ibb] TakeIbbBlockSize $sid $jingle
            $sessions set $sid state connecting
            $sessions ArmConnectTimer $sid
            $facade ShipAccept $sid [[$facade way ibb] IbbTransportNode $sid]
            return
        }
        if {![dict get $s initiator] || [dict get $s state] ne "replacing"} {
            $sessions IqError $stanza out-of-order
            return
        }
        $sessions AckIq $stanza
        $sessions set $sid state connecting
        $sessions ArmConnectTimer $sid
        [$facade way [dict get $s transport]] accepted $sid $jingle $from
    }

    # An offer accepted over a data channel we may no longer use: the
    # responder asks for IBB with a transport-replace, which XEP-0166 lets
    # either party send while the session is pending (§5.1, §7.2.15), and
    # sends its session-accept, over IBB, once the initiator's
    # transport-accept comes (HandleTransportAccept). A refusal, an error
    # (a sender that takes no replace from its responder) or no IBB here
    # ends the session unsupported-transports, the sender's cue for its
    # own fallback (an upload, for us).
    method ReplaceWithIbb {sid {why "no data channel through the proxy"}} {
        if {![[$facade way ibb] here]} {
            $sessions Fail $sid "$why, and no IBB in this build" unsupported-transports 0
            return
        }
        jlog inform "direct transfer $sid: $why; asking for IBB"
        set s [$sessions get $sid]
        $sessions set $sid transport ibb
        $sessions set $sid offer ""
        $sessions drop $sid pending_candidates
        $sessions set $sid ibb_sid [$sessions NewSid]
        $sessions set $sid ibb_block $::tacky_jinglefile::IBB_BLOCK
        $sessions set $sid state replacing
        $client file p2pTransport [dict get $s transfer_id] ibb
        [$facade way ibb] IbbStartReceiving $sid
        if {![$sessions holds $sid]} return
        $self ShipReplace $sid [[$facade way ibb] IbbTransportNode $sid]
    }

    # The transport died. As the initiator with IBB still to try and a file
    # small enough, transport-replace; else the session fails, and the
    # caller falls back to HTTP.
    method OnTransportFailed {sid why} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        if {[dict get $s state] in {complete done verifying}} return
        # The next transport of the session's order: SOCKS5 after the data
        # channel, IBB after either. A failed data channel is never
        # replaced by another one: a transport-replace naming the transport
        # the session already has crashes Conversations 2.21.2 and Monocles
        # 2.3.1 (IllegalStateException in WebRTCDataChannelTransport),
        # which then answer nothing, and with UDP blocked a second pc fails
        # as the first did. Up to 1.3.3 one such retry went first, and its
        # unanswered minute ended in the upload, SOCKS5 and IBB never tried
        # (interop#88 bug 14).
        set next [$self NextTransport $sid]
        if {[dict get $s initiator] && [dict get $s senders] eq "initiator" && $next ne ""
                && [dict get $s transport] in {datachannel socks5} && [dict get $s state] ne "replacing"} {
            jlog inform "direct transfer $sid: $why; trying $next"
            $self Disconnect $sid
            $facade shut $sid
            $sessions set $sid sent 0 transport $next state replacing
            $sessions ArmConnectTimer $sid
            $client file p2pTransport [dict get $s transfer_id] $next
            [$facade way $next] offer $sid replace
            return
        }
        $sessions Fail $sid $why connectivity-error [expr {[dict get $s direction] eq "send"}]
    }
}
namespace eval ::tacky_jinglefile_switching { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
