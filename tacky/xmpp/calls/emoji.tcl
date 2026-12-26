if 0 {
    tacky_calls_emoji - the short authentication string of a call: the seven
    emoji two people compare, its commitment ahead of the certificates, and a
    gateway's own in their place (calls.tcl's header, "The SAS" and "A gateway's
    SAS"). Ours are shown only once it is told that the peer is no gateway's user.
}

tacky::type tacky_calls_emoji {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record
    variable tier

    # domain -> the type of gateway its disco#info names it, "" for none
    # (calls.tcl's header, "A gateway's SAS").
    variable GatewayDomain [dict create]

    # Those asked in vain, asked anew at the next call.
    variable GatewayUntold [dict create]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
        set tier $calls.tier
    }

    destructor { cancel_instance_timers $selfns }

    # A DTLS certificate made now for call $sid, before its pc, so that its
    # fingerprint can be bound in the JMI first (the backend's
    # `certificate` capability; the native ones): 1 when it was, 0 when
    # this backend cannot, or the call is a group leg, a Matrix call or a
    # gateway's, which take no commitment.
    method SasCertificate {sid} {
        set call [$record get $sid]
        if {[$calls legs is $sid] || [dict get $call driver] ne ""} { return 0 }
        if {[dict get $call sas_cert] ne ""} { return 1 }
        if {[catch {$calls can certificate} has] || !$has} { return 0 }
        if {[catch {::tacky::media generateCertificate} cert]} {
            jlog warn "call $sid: no certificate made ahead, the SAS is the older one: $cert"
            return 0
        }
        $record set $sid sas_cert [dict get $cert pem]
        $record set $sid sas_cert_fp [calls_fp_normalise [dict get $cert fingerprint]]
        return 1
    }

    # The elements our JMI $action of call $sid carries for it: the
    # caller's propose its commitment, SHA-256 over a fresh nonce and the
    # fingerprint of the certificate made for the call; the callee's
    # proceed, when the propose carried one, its own nonce and the
    # fingerprint of its certificate, both fixed before it learns the
    # caller's nonce. None where no certificate could be made ahead.
    method SasJmiElements {action sid} {
        if {$action ni {propose proceed} || ![$record has $sid]} { return {} }
        if {$action eq "proceed" && [$record get $sid sas_peer_commit] eq ""} { return {} }
        if {![$self SasCertificate $sid]} { return {} }
        if {[$record get $sid sas_nonce] eq ""} {
            $record set $sid sas_nonce [calls_sas_nonce]
        }
        set call [$record get $sid]
        if {$action eq "propose"} {
            return [list [j commit -ns $::tacky_jingle::NS_SAS_COMMIT -hash sha-256 \
                -body [calls_sas_commitment [dict get $call sas_nonce] [dict get $call sas_cert_fp]]]]
        }
        return [list [j nonce -ns $::tacky_jingle::NS_SAS_COMMIT -body [dict get $call sas_nonce]] \
            [j fingerprint -ns $::tacky_jingle::NS_SAS_COMMIT -hash sha-256 -body [calls_fp_colons [dict get $call sas_cert_fp]]]]
    }

    # The callee: the commitment in the caller's propose, when well formed.
    method NoteSasCommit {sid child} {
        set c [xsearch $child commit -ns $::tacky_jingle::NS_SAS_COMMIT -get node]
        if {$c eq "" || [xsearch $c -get @hash] ne "sha-256"} return
        set h [string tolower [string trim [xsearch $c -get body]]]
        if {![regexp {^[0-9a-f]{64}$} $h]} return
        $record set $sid sas_peer_commit $h
    }

    # The caller: the callee's nonce and bound fingerprint in its proceed,
    # answering our commitment. From here the SAS is the committed one, and
    # the callee's description must carry exactly that fingerprint.
    method NoteSasNonce {sid child} {
        if {[$record get $sid sas_nonce] eq ""} return
        set n [string tolower [string trim [xsearch $child nonce -ns $::tacky_jingle::NS_SAS_COMMIT -get body]]]
        set f [xsearch $child fingerprint -ns $::tacky_jingle::NS_SAS_COMMIT -get node]
        if {![regexp {^[0-9a-f]{64}$} $n] || $f eq "" || [xsearch $f -get @hash] ne "sha-256"} return
        set fp [calls_fp_normalise [xsearch $f -get body]]
        if {[string length $fp] != 64} return
        $record set $sid sas_peer_nonce $n
        $record set $sid sas_peer_fp $fp
        $record set $sid sas_committed 1
    }

    # The binding checked against a description of the peer's, once its
    # fingerprints are in the clear (OpenFingerprints): the caller's revealed
    # nonce and its fingerprint against its commitment (the callee, at the
    # session-initiate), or the callee's fingerprint against the one its
    # proceed bound (the caller, at the session-accept). "" when all is well
    # or nothing was bound, else why the call fails closed.
    method CheckSasBinding {sid jingle} {
        set call [$record get $sid]
        set fps [lsort -unique [lmap fp [calls_fingerprints $jingle] { calls_fp_normalise $fp }]]
        if {[dict get $call initiator]} {
            if {[dict get $call sas_peer_fp] eq "" || ![llength $fps]} { return "" }
            if {$fps ne [list [dict get $call sas_peer_fp]]} {
                return "the peer's DTLS fingerprint is not the one its proceed bound"
            }
            return ""
        }
        if {[dict get $call sas_peer_commit] eq "" || [dict get $call sas_nonce] eq ""
                || [dict get $call sas_committed]} { return "" }
        set n [string tolower [string trim [xsearch $jingle reveal -ns $::tacky_jingle::NS_SAS_COMMIT -get body]]]
        if {$n eq ""} { return "the caller committed to a SAS nonce and did not reveal it" }
        if {![regexp {^[0-9a-f]{64}$} $n] || [llength $fps] != 1
                || [calls_sas_commitment $n [lindex $fps 0]] ne [dict get $call sas_peer_commit]} {
            return "the caller's SAS nonce and DTLS fingerprint do not match its commitment"
        }
        $record set $sid sas_peer_nonce $n
        $record set $sid sas_committed 1
        return ""
    }

    # Our own description's fingerprints against the certificate bound for
    # the call: a backend that did not use it would have us show a SAS over
    # a fingerprint the peer was never promised. "" or why.
    method CheckOwnBinding {sid fps} {
        set bound [$record get $sid sas_cert_fp]
        if {$bound eq "" || ![$record get $sid sas_committed]} { return "" }
        set mine [lsort -unique [lmap fp $fps { calls_fp_normalise $fp }]]
        if {$mine ne [list $bound]} { return "our DTLS fingerprint is not the one bound for the call" }
        return ""
    }

    # Once both fingerprints are known the SAS is fixed for the call, and
    # <Security> tells the hosts everything the badge and the emoji need in
    # one event. Emitted once: the second fingerprint arrives with the
    # OMEMO verdict already on the dict (OpenFingerprints sets it first),
    # a description is not renegotiated mid-call, and a later description
    # or transport-info naming a fingerprint other than the one on the
    # dict fails the call rather than moving the SAS.
    method UpdateSecurity {sid} {
        if {![$record has $sid]} return
        set call [$record get $sid]
        if {[dict get $call dtls_local] eq "" || [dict get $call dtls_remote] eq ""
                || [llength [dict get $call sas]] > 0} return
        if {[dict get $call sas_committed]} {
            set sas [calls_sas_committed [list [dict get $call sas_nonce] [dict get $call sas_peer_nonce]] \
                [dict get $call dtls_local_all] [dict get $call dtls_remote_all]]
        } else {
            set sas [calls_sas_from [dict get $call dtls_local_all] [dict get $call dtls_remote_all]]
        }
        $record set $sid sas $sas
        $self EmitSecurity $sid
    }

    method EmitSecurity {sid} {
        set call [$record get $sid]
        set fields {}
        foreach {k v} [$self SasFields $call] { lappend fields -$k $v }
        $client emit calls <Security> -sid $sid \
            -encryption [dict get $call encryption] \
            -device [dict get $call omemo_device] \
            -fingerprint [dict get $call omemo_fingerprint] \
            -trust [dict get $call omemo_trust] \
            {*}$fields -gateway [dict getdef $call gateway ""] \
            -dtls_local [dict get $call dtls_local] -dtls_remote [dict get $call dtls_remote] \
            -sas_committed [dict get $call sas_committed]
    }

    # The call's SAS as <Security> and `list` carry it: sas, sas_emoji,
    # sas_names. A gateway's (file header, "A gateway's SAS") once taken:
    # its emoji, no indices, no names.
    method SasFields {call} {
        set ext [dict getdef $call sas_gateway {}]
        if {[llength $ext]} {
            return [list sas {} sas_emoji $ext sas_names [lrepeat [llength $ext] ""]]
        }
        # A gateway's user whose network's emoji have not come: none. Ours
        # cover only the leg to the gateway, which nobody on the other
        # network can compare.
        # Nor while nobody has said whether the peer is one: emoji that match
        # on a call that is not end to end would say what is not so.
        if {[dict getdef $call gateway ""] ne "" || ![$self GatewayTold $call]} {
            return [list sas {} sas_emoji {} sas_names {}]
        }
        set sas [dict get $call sas]
        return [list sas $sas sas_emoji [calls_sas_emoji $sas] sas_names [calls_sas_names $sas]]
    }

    # A gateway's SAS in a session-info: acknowledged when well formed (1
    # to 8 <emoji/>, each 1 to 16 characters), taken once the peer's domain
    # is known to be a gateway, one this account uses (tier.tcl ownGateway),
    # never on a call OMEMO sealed, and only the first per call.
    method HandleGatewaySas {stanza sas sid} {
        set emoji [xsearch $sas emoji -gather body]
        if {[llength $emoji] < 1 || [llength $emoji] > 8} {
            $calls IqError $stanza bad-request
            return
        }
        foreach e $emoji {
            if {[string length $e] < 1 || [string length $e] > 16} {
                $calls IqError $stanza bad-request
                return
            }
        }
        $calls AckIq $stanza
        set domain [jid domain [$record get $sid peer]]
        if {[dict exists $GatewayDomain $domain]} {
            $self TakeGatewaySas $sid $emoji [expr {[dict get $GatewayDomain $domain] ne ""}]
            return
        }
        # Kept until the domain has said what it is (GatewayAsked).
        $record set $sid sas_offered $emoji
        $self LearnGateway $sid
    }

    method TakeGatewaySas {sid emoji gw} {
        if {![$record has $sid]} return
        if {!$gw} {
            jlog inform "call $sid: a gateway SAS from a peer that is not a gateway, ignored"
            return
        }
        set call [$record get $sid]
        if {[dict get $call encryption] eq "omemo" || ![$tier ownGateway [dict get $call peer]]} {
            jlog warn "call $sid: a gateway SAS from a gateway this account does not use, ignored"
            return
        }
        if {[llength [dict getdef $call sas_gateway {}]]} return
        jlog inform "call $sid: the gateway's SAS taken ([llength $emoji] emoji)"
        $record set $sid sas_gateway $emoji
        $self EmitSecurity $sid
    }

    # Whether it is known if the call's peer is a gateway's user. A driver's
    # call ends its media at the peer, whatever carried the words.
    method GatewayTold {call} {
        expr {[dict get $call driver] ne ""
            || [dict exists $GatewayDomain [jid domain [dict get $call peer]]]}
    }

    # Whether the call's peer is a gateway's user (its domain's disco#info
    # names an identity of category gateway), asked as the call is made, a
    # group call's leg too and in either tier, and kept per domain in
    # GatewayDomain: such a call shows no SAS of ours (SasFields), the
    # gateway's network's emoji in its place.
    method LearnGateway {sid} {
        set domain [jid domain [$record get $sid peer]]
        if {$domain eq ""} return
        if {[dict exists $GatewayDomain $domain]} {
            $self NoteGateway $sid [dict get $GatewayDomain $domain]
            return
        }
        if {[$record has $sid gateway_asked]} return
        $record set $sid gateway_asked 1
        if {[catch {::tacky::disco::ask $client $domain [mymethod GatewayAsked $sid $domain] \
                -fresh [dict exists $GatewayUntold $domain]} err]} {
            jlog debug "call $sid: $domain not asked whether it is a gateway: $err"
            if {[$record has $sid]} { $record unset $sid gateway_asked }
        }
    }

    method GatewayAsked {sid domain stanza} {
        if {[$record has $sid]} { $record unset $sid gateway_asked }
        if {[xsearch $stanza -get @type] ne "result"} {
            # A refusal is the domain's answer. A timeout is none, nor is
            # an error said in its name (its server cannot be reached: type
            # cancel too): the call goes on with no emoji, and the next one
            # asks again, whatever disco keeps.
            if {![calls_domain_refused $stanza]} {
                dict set GatewayUntold $domain 1
                return
            }
            set gw ""
        } else {
            set ids {}
            foreach i [xsearch $stanza query -ns http://jabber.org/protocol/disco#info identity -gather node] {
                lappend ids [dict create category [xsearch $i -get @category] type [xsearch $i -get @type]]
            }
            set gw [calls_gateway_type $ids]
        }
        dict set GatewayDomain $domain $gw
        dict unset GatewayUntold $domain
        $self NoteGateway $sid $gw
        if {[$record has $sid sas_offered]} {
            set emoji [$record get $sid sas_offered]
            $record unset $sid sas_offered
            $self TakeGatewaySas $sid $emoji [expr {$gw ne ""}]
        }
    }

    # The call's peer is a gateway of $gwtype, or, "", an account of its own:
    # a <Security> already out is told again, with the SAS there is to show.
    method NoteGateway {sid gwtype} {
        if {![$record has $sid]} return
        # A Matrix call's media ends at the Matrix user, not at the gateway.
        if {[$record get $sid driver] ne ""} return
        if {$gwtype ne ""} {
            if {[$record get $sid gateway] eq $gwtype} return
            jlog inform "call $sid: the peer is a $gwtype gateway's user"
            $record set $sid gateway $gwtype
        }
        if {[llength [$record get $sid sas]] > 0 || [llength [dict getdef [$record get $sid] sas_gateway {}]]} {
            $self EmitSecurity $sid
        }
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_emoji { namespace path [list ::tacky_calls {*}[namespace path]] }
