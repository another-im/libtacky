if 0 {
    tacky_omemo_unwrap - one key read through the ratchet: the OMEMO
    module's part `unwrap`.

    Unwrap takes a parsed <encrypted/> and its sender's bare JID, finds the
    key for this device, moves the ratchet and answers with the payload's
    plaintext and what the message means: which trust its sender's device
    has, whether a session was made, whether a pre-key was spent. What moved
    (ratchet, session, row) is stored in ONE commit, or undone in memory
    when the store refuses. A peek moves nothing (PeekRefuses).

    The checks it keeps, in their order: a compromised device and one its
    owner's list does not name are refused before the ratchet; whose key
    exchange it is comes before any change of a pin (a key pinned for
    another JID, KeyPinnedElsewhere, needs an envelope that names its
    sender, EnvelopeNamesSender); another key than the pin is a key change,
    never taken but where blind trust alone decides; what is refused after
    the ratchet moved is undone. Changed here is nothing without the
    fifteen checks S34 to S47 and S115 to S117 run again.
}

tacky::type tacky_omemo_unwrap {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    # Unwrap's one commit, each item `ratchet`, `session JID DEV P` or
    # `device JID DEV`.
    method Save {args} {
        set ops {}
        set rows {}
        foreach what $args {
            lassign $what kind jid dev p
            switch -- $kind {
                ratchet { lappend ops {*}[$omemo KeyOps] }
                session { lappend ops {*}[$omemo SessionOps $jid $dev $p] }
                device  { lappend ops {*}[$omemo RowOps $jid $dev]; lappend rows $jid $dev }
                default { error "not a thing to store: $what" }
            }
        }
        $omemo Commit $ops $rows
    }

    # Whether what the SCE envelope $bytes holds waits for the sender's list
    # (unlistedWaits); not what does not parse, which is refused.
    proc EnvelopeWaits {bytes} {
        if {[catch {::tacky::xmpp::sce::parse $bytes} env]} { return 0 }
        foreach c [dict get $env children] {
            if {[dict get $c tag] eq "content" && [::xmpp::client::omemo::unlistedWaits [dict get $c children]]} { return 1 }
        }
        return 0
    }

    # Whether the SCE envelope $bytes carries a <from/> affix; 1 when it
    # does not parse (OpenEnvelope refuses it then).
    proc EnvelopeNamesSender {bytes} {
        if {[catch {::tacky::xmpp::sce::parse $bytes} env]} { return 1 }
        foreach c [dict get $env children] {
            if {[dict get $c tag] eq "from" && [dict get $c ns] in [list "" $::tacky::xmpp::sce::NS]} {
                return 1
            }
        }
        return 0
    }

    # Whether the SCE envelope $bytes is addressed to $room; 1 when it does not
    # parse (OpenEnvelope refuses it then).
    proc EnvelopeNamesRoom {bytes room} {
        if {[catch {::tacky::xmpp::sce::parse $bytes} env]} { return 1 }
        foreach c [dict get $env children] {
            if {[dict get $c tag] ne "to" || [dict get $c ns] ni [list "" $::tacky::xmpp::sce::NS]} continue
            return [expr {![catch {jid compared [jid bare [dict getdef $c attrs jid ""]]} to]
                && $to eq [jid compared $room]}]
        }
        return 0
    }

    # Unwrap's answer, D its dict, for a message under an identity key that is
    # pinned for another JID and that names no sender.
    method Unattributed {d jid dev p key} {
        jlog warn "OMEMO $p from $jid/$dev: under an identity key pinned for another JID, and it does not name its sender; refused"
        return [dict replace $d status unattributed sender_fingerprint $key plaintext "" key "" is_key_transport 0]
    }

    # What a read moved goes back (Unwrap): a key exchange's store and
    # session from $kept, a plain message's chain from $sessBefore, which is
    # all a plain message has ($kept is a key exchange's alone).
    method UndoMove {jid dev p kept sessBefore} {
        if {$kept ne ""} {
            lassign $kept storeBytes sessBytes
            $omemo RestoreStore $storeBytes
            $omemo SetSession $jid $dev [expr {$sessBytes eq "" ? ""
                : [tacky::omemo::ratchet session from_bytes $sessBytes]}] $p
        } else {
            $omemo SetSession $jid $dev [tacky::omemo::ratchet session from_bytes $sessBefore] $p
        }
    }

    # One <encrypted/> (encFromNode's dict) from $jid through the ratchet.
    # $when is when it was sent as we can vouch for it, 0 for now. Raises for
    # an element that is not one. Returns
    #   status              ok; not_for_us (no key for this device, or our
    #                       own); untrusted (under another key than the
    #                       pin); duplicate; no_session, crypto (both
    #                       heal; crypto also for a message too far ahead
    #                       of its chain or a key exchange on a pre-key we
    #                       do not hold, the ratchet's GAP and PREKEY,
    #                       and for a live key exchange past its JID's
    #                       budget, KexBudget);
    #                       payload (the key opened, the payload did
    #                       not: altered on the way, the session is fine);
    #                       unlisted (a key exchange from a device its
    #                       sender does not list, and not to be read as one,
    #                       below); no_key ($relayed: a key
    #                       exchange from a device we hold no row for);
    #                       elsewhere (a room's, written for another place)
    #   sender_device sender_fingerprint sender_trust
    #   refused             with crypto, the ratchet's word when it refused
    #                       before checking anything (gap, prekey), or
    #                       internal for a fault of its own, which is not
    #                       healed; budget for one past KexBudget; else
    #                       empty
    #   trust_changed       what trust_list shows changed
    #   key_changed         it came under another key than the pin
    #   is_key_transport    no payload; `key` the material it carried
    #   plaintext           the payload's bytes
    #   session_established a key exchange built the session
    #   session_new         where there was none under the profile
    #   bundle_changed      a one-time pre-key was spent and refilled
    #   heartbeat_due       53 read since we last sent the device a key
    #   unlisted            1 for a message read from a device its sender does
    #                       not list (strays.tcl), which nothing may take
    #                       for a device's: only words, marked
    #   early               1 where no list has named the device yet (its row's
    #                       `early`): a list may leave it out
    #   marked              1 where the row is to say that no list names the
    #                       device: an early one's; 2 for one seen before,
    #                       which acts
    #   waits               1 for an `unlisted` that is no refusal: what such a
    #                       message does waits for the list
    #   ack_due             a key exchange nothing sent since has answered (the
    #                       sender repeats it until it reads something of ours)
    # $relayed: a room named $jid as the sender (a room message, a room's
    # private message), so nothing in it is the word of $jid's server
    # (invariant 6): no key is pinned, taken or made a key change from it.
    # $live: read as it came, not from an archive (KexBudget).
    # $room: the room a room message came in, "" for any other.
    # $may: how a one-to-one message is read of a device its sender may not
    # list, {STRAY WAITS ACTS} (incoming.tcl UnlistedMay); "" for what is no
    # message.
    method Unwrap {jid enc when {relayed 0} {peek 0} {live 0} {room ""} {may ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set dev [dict get $enc sender_device]
        set p [dict get $enc profile]
        set popt [popt $p]
        if {![isDeviceId $dev]} {
            error "sender device $dev is no device id"
        }
        set d [dict create status ok sender_device $dev sender_fingerprint "" sender_trust "" \
            refused "" trust_changed 0 key_changed 0 is_key_transport 0 plaintext "" key "" \
            session_established 0 session_new 0 bundle_changed 0 heartbeat_due 0 ack_due 0 unlisted 0 early 0 marked 0 waits 0]
        set mine [$omemo OurKey $enc]
        if {$mine eq "" || ($jid eq $accountJid && $dev == $Device)} {
            return [dict set d status not_for_us]
        }
        if {[dict get $mine data] eq ""} { error "an empty <key/>" }
        lassign $may stray waits acts
        set row [$omemo Row $jid $dev]
        set rowBefore $row
        set pending ""
        dict set d sender_fingerprint [dict getdef $row key ""]
        # Trust does not decide what is read (invariant 5); another key than
        # the pin does (below).
        # XEP-0384 0.9.1 §5.6: whether the key is an OMEMOKeyExchange is read
        # from its contents, not from the kex/prekey attribute, which senders
        # on QXmpp <= 1.16.0 leave off a repeated exchange (and which nothing
        # stops a sender from setting wrongly the other way).
        set kex [expr {![catch {tacky::omemo::ratchet session prekey_identity \
            [dict get $mine data] {*}$popt}]}]
        set sess [$omemo Session $jid $dev $p]
        # A device kept as unlisted has neither row nor session, and gets
        # none here.
        if {$row eq "" && $sess eq "" && !$relayed && [$omemo UnlistedOf $jid $dev] ne ""} {
            return [$omemo UnlistedOpen $jid $enc [dict get $mine data] $kex $d $when $peek $live $stray]
        }
        if {$sess eq "" && !$kex} {
            return [dict replace $d status [expr {$peek ? "sealed" : "no_session"}] refused no_session]
        }
        # A plain message moves its session's chain: kept, so a move the store
        # could not take is undone, as a key exchange's is from `kept`.
        set sessBefore [expr {$kex ? "" : [tacky::omemo::ratchet session to_bytes $sess]}]
        # A key exchange from a device we have no row or session for would
        # make both under an id the sender chose: only a listed device may.
        # Before the list is in (the archive's messages above all) the device
        # is provisional, PROVISIONAL_MAX per JID, until the list comes.
        set provisional 0
        if {$kex && $sess eq "" && $row eq ""} {
            set listKey [list $jid $p]
            if {$relayed} {
                # The identity it brings is the room's word: never pinned,
                # and no pre-key spent on it. A device its owner's own list
                # names is read once its bundle is in (DoDecrypt asks for it).
                if {[$omemo ListKnown {*}$listKey] && $dev ni [$omemo ListOf {*}$listKey]} {
                    return [dict set d status unlisted]
                }
                return [dict set d status no_key]
            }
            if {[$omemo ListKnown {*}$listKey]} {
                if {$dev ni [$omemo ListOf {*}$listKey]} {
                    return [$omemo UnlistedOpen $jid $enc [dict get $mine data] $kex $d $when $peek $live $stray]
                }
            } elseif {[$omemo UnlistedEarly $jid] >= $::xmpp::client::omemo::PROVISIONAL_MAX} {
                return [dict set d status unlisted]
            } else {
                set provisional 1
            }
        }
        # Of a device no list has named yet, what would act waits for the list
        # (`unlisted`: held, or a row that waits); its words are read and
        # marked, which the list takes back where it names the device
        # (strays.tcl). Where the list of $p is in, whole, and leaves it out,
        # it is read as such a device from here on.
        set left 0
        if {$may ne "" && ($provisional || [dict getdef $row early ""] ne "")} {
            set says [if {!$provisional} { $omemo UnlistedSays $jid $dev $p }]
            set left [expr {$says eq "left"}]
            if {$says eq ""} {
                set d [dict replace $d early 1 marked 1]
                if {$waits && $acts && [dict getdef $enc has_payload [expr {[dict get $enc payload] ne ""}]]} {
                    return [dict replace $d status unlisted waits 1]
                }
            }
        }
        if {$peek} {
            set why [$self PeekRefuses $sess [dict get $mine data] $kex $popt]
            if {$why ne ""} { return [dict replace $d status sealed refused $why] }
        }
        # A key exchange may start the session over and spends a pre-key, and
        # its key is checked against the pin only once the ratchet read it:
        # what it moves is kept aside until then. The pre-key it spends is
        # held a while (SpentGrace), the hold set before the store is kept.
        set kept ""
        set mustStay {}
        if {$kex} {
            $omemo SpentGrace $live
            if {$live && ![$omemo Walking]} { set mustStay [$omemo SpentRoom] }
            set kept [list [tacky::omemo::ratchet store to_bytes [$omemo RatchetStore]] \
                [expr {$sess eq "" ? "" : [tacky::omemo::ratchet session to_bytes $sess]}]]
        }
        try {
            if {$sess eq ""} {
                set r [tacky::omemo::ratchet session accept [$omemo RatchetStore] [dict get $mine data] {*}$popt]
                set sess [dict get $r session]
                $omemo SetSession $jid $dev $sess $p
            } else {
                try {
                    set r [tacky::omemo::ratchet session decrypt_key $sess [$omemo RatchetStore] [dict get $mine data] $kex]
                } trap {TACKY tacky::omemo -7 IDENTITY} {} {
                    # The ratchet refused to restart the session under another
                    # identity and moved nothing. Under another key than the
                    # pin this is a key change (below); under the pin the
                    # session was the stale one, and the exchange starts a new
                    # one. Neither out of order: a key change decided on the
                    # newest message would read the older ones, still to
                    # come, under a key the device had left.
                    if {$peek} { return [dict replace $d status sealed refused identity] }
                    set key [pinOf $p \
                        [tacky::omemo::ratchet session prekey_identity [dict get $mine data] {*}$popt]]
                    if {$relayed && $row eq ""} { return [dict set d status no_key] }
                    if {$relayed && [dict get $row key] ne $key} {
                        set changed [$omemo ClaimedKey $jid $dev $key]
                        return [dict replace $d status untrusted sender_trust [$omemo trustOf $jid $dev] \
                            trust_changed $changed sender_fingerprint $key]
                    }
                    # Whose exchange it is comes before any change of the pin:
                    # 0.3 never says, OMEMO 2 may inside (below, once read).
                    set elsewhere [$omemo KeyPinnedElsewhere $jid $key]
                    if {$elsewhere && $p eq "legacy" && !$relayed} {
                        return [$self Unattributed $d $jid $dev $p $key]
                    }
                    if {!$elsewhere && $row ne "" && [dict get $row key] ne $key} {
                        if {![$omemo MayAutoAccept $jid $dev $key]} {
                            set changed [$omemo KeyChanged $jid $dev $key 1]
                            return [dict replace $d status untrusted sender_trust [$omemo trustOf $jid $dev] \
                                trust_changed $changed key_changed $changed sender_fingerprint $key]
                        }
                        set row [$omemo Row $jid $dev]
                        dict set d trust_changed 1
                    }
                    set r [tacky::omemo::ratchet session accept [$omemo RatchetStore] [dict get $mine data] {*}$popt]
                    set sess [dict get $r session]
                    $omemo SetSession $jid $dev $sess $p
                }
            }
        } trap {TACKY tacky::omemo} {err opts} {
            # Out of order nothing the ratchet refuses is its verdict: the
            # walk reads the message in its turn, after what came before it
            # (a key exchange that starts the session, the chain's earlier
            # keys), and says then.
            if {$peek} {
                return [dict replace $d status sealed \
                    refused [string tolower [lindex [dict get $opts -errorcode] 3]]]
            }
            switch -- [lindex [dict get $opts -errorcode] 3] {
                CRYPTO { return [dict set d status crypto] }
                STATE  {
                    # Read before: a key the ratchet has used, or a key
                    # exchange it accepted before and has left. Nothing is
                    # wrong with the session, and nothing is shown.
                    return [dict set d status duplicate]
                }
                GAP - PREKEY {
                    # A message more than 2000 ahead of its chain, or a key
                    # exchange on a pre-key we do not hold (spent, rotated
                    # out, or never ours): refused before any DH, MAC or
                    # signature, so it may be anyone's, and the identity a
                    # key exchange claims is no one's word and changes no
                    # trust. A real one is a session the sender has and we
                    # cannot follow: unreadable, and healed like a broken one
                    # (crypto), within the heal window, by a re-key that
                    # keeps the session there is (Rekey), so a forged one
                    # loses nothing that works. A real key change comes
                    # through an exchange the ratchet authenticated (above)
                    # or the device's next bundle.
                    set why [string tolower [lindex [dict get $opts -errorcode] 3]]
                    jlog inform "OMEMO $p from $jid/$dev: refused unchecked ($why), unreadable"
                    return [dict replace $d status crypto refused $why]
                }
                INTERNAL {
                    # The ratchet's own fault (a panic it caught), not the
                    # message's or the session's: unreadable, and nothing
                    # to heal.
                    jlog error "OMEMO $p from $jid/$dev: the ratchet failed: $err"
                    return [dict replace $d status crypto refused internal]
                }
            }
            return -options $opts $err
        }
        # A live key exchange that spent one of our pre-keys past its JID's
        # budget (KexBudget) is undone: nothing spent, no session replaced,
        # nothing to republish or answer; unreadable, and healed as such.
        if {$kex && $live && [dict getdef $r used_prekey 0] && ![$omemo KexBudget $jid]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            return [dict replace $d status crypto refused budget]
        }
        # One that, at the store's cap, pushed out a held pre-key a
        # published bundle may still offer (SpentRoom) is undone the same
        # way, and our bundles go up again soon: the room is the next
        # sender's once they have.
        if {$kex && [dict getdef $r used_prekey 0] && [$omemo SpentLost $mustStay]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            jlog warn "OMEMO $p from $jid/$dev: a key exchange while every spent pre-key held is still on our bundles; not taken for now"
            $omemo RepublishNow
            return [dict replace $d status crypto refused full]
        }
        set saves [list [list session $jid $dev $p]]
        set remote [tacky::omemo::ratchet session remote_identity $sess]
        set key [pinOf $p $remote]
        if {$peek && $row ne "" && [dict get $row key] ne $key} {
            # Another identity than the pin, out of order: not decided here
            # (above); what the exchange moved goes back, or the chain a
            # plain message moved.
            $self UndoMove $jid $dev $p $kept $sessBefore
            return [dict replace $d status sealed refused identity]
        }
        set material [dict get $r key_material]
        if {![dict getdef $enc has_payload [expr {[dict get $enc payload] ne ""}]]} {
            dict set d is_key_transport 1
            dict set d key $material
        } elseif {[catch {tacky::omemo::ratchet payload open $material [dict get $enc iv] \
                [dict get $enc payload] {*}$popt} pt]} {
            dict set d status payload
        } else {
            dict set d plaintext $pt
        }
        if {[dict get $d early] && $waits && $p eq "v2" && [dict get $d status] eq "ok" && ![dict get $d is_key_transport]
                && [EnvelopeWaits [dict get $d plaintext]]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            if {$kex && $live && [dict getdef $r used_prekey 0]} { $omemo KexUncounted $jid }
            return [dict replace $d status unlisted waits 1 plaintext ""]
        }
        # Whose it is, before anything of it is kept or a pin moves. XEP-0384's
        # <from/> affix is a SHOULD, and an envelope without it opens (sce
        # unwrap); but then nothing the ratchet vouches for names the sender,
        # and it could be another's sent on under this JID (an unknown
        # key-share). So where the identity key is pinned under another bare
        # JID, what does not name its sender is refused, and nothing it moved
        # stays: a key exchange that makes a session, or comes under another
        # key than the pin; and of OMEMO 2, whose envelope can name the
        # sender, any message. OMEMO 0.3 has no envelope: no such exchange of
        # it is taken, a key transport neither (audit 2026-12-07 E2). An
        # OMEMO 2 key transport carries nothing to read and is taken.
        # A payload that does not open names nobody.
        set makes [expr {$kex && ([lindex $kept 1] eq "" || $row eq "" || [dict get $row key] ne $key)}]
        set mute [expr {$p eq "legacy" || [dict get $d status] ne "ok" ||
            ![dict get $d is_key_transport] && ![EnvelopeNamesSender [dict get $d plaintext]]}]
        if {!$relayed && $mute && ($makes || $p eq "v2" && [dict get $d status] eq "ok")
                && [$omemo KeyPinnedElsewhere $jid $key]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            return [$self Unattributed $d $jid $dev $p $key]
        }
        # An OMEMO 2 envelope names the room it was written for. Only one that
        # names this room changes what is kept of its writer.
        if {$room ne "" && $p eq "v2" && ![dict get $d is_key_transport]
                && ([dict get $d status] eq "payload" || ![EnvelopeNamesRoom [dict get $d plaintext] $room])} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            if {$kex && $live && [dict getdef $r used_prekey 0]} { $omemo KexUncounted $jid }
            if {[dict get $d status] eq "ok"} { dict set d status elsewhere }
            return [dict replace $d sender_fingerprint "" plaintext "" key ""]
        }
        if {!$relayed && $row ne "" && [dict get $row key] ne $key
                && [$omemo MayAutoAccept $jid $dev $key $sess $p]} {
            # Taken under blind trust: the old key's sessions went with it,
            # and the one just read is the device's now (held out of
            # ForgetDevice's reach, which would free it and leave its dead handle
            # behind).
            $omemo SetSession $jid $dev $sess $p
            set row [$omemo Row $jid $dev]
            dict set d trust_changed 1
        }
        if {$relayed && $row ne "" && [dict get $row key] ne $key} {
            # The same on a room's word, which moves no trust (ClaimedKey).
            $self UndoMove $jid $dev $p $kept $sessBefore
            set changed [$omemo ClaimedKey $jid $dev $key]
            return [dict replace $d status untrusted sender_trust [$omemo trustOf $jid $dev] \
                trust_changed $changed sender_fingerprint $key]
        }
        if {$row ne "" && [dict get $row key] ne $key} {
            # Another identity under this device id: nothing of it stays, and
            # the key is recorded, never pinned (KeyChanged).
            $self UndoMove $jid $dev $p $kept $sessBefore
            set changed [$omemo KeyChanged $jid $dev $key 1]
            return [dict replace $d status untrusted sender_trust [$omemo trustOf $jid $dev] \
                trust_changed $changed key_changed $changed sender_fingerprint $key]
        }
        if {$row eq ""} {
            set pending [$omemo NewRowTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven [list $p] first_seen 0 last_active 0]
            if {$provisional} { dict set row early $p }
            dict set d trust_changed 1
        } elseif {$p ni [dict get $row proven]} {
            # On the trust list only where no list says so already.
            dict lappend row proven $p
            if {$dev ni [$omemo ListOf $jid $p]} { dict set d trust_changed 1 }
        }
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex [raw $remote]] }
        dict set d sender_fingerprint $key
        dict set d sender_trust [dict get $row trust]
        dict set d heartbeat_due [tacky::omemo::ratchet session wants_heartbeat $sess]
        if {$kex} {
            lappend saves ratchet
            dict set d session_established 1
            # A session where there was none under this profile (not a heal or
            # a restart).
            dict set d session_new [expr {[lindex $kept 1] eq ""}]
            # A new exchange wants answering whatever we sent before; a repeat
            # only when nothing went back since.
            if {[lindex $kept 1] eq "" || [dict get $r used_prekey]} {
                $omemo NotAnswered $jid $dev $p
            }
            dict set d ack_due [expr {![$omemo HasAnswered $jid $dev $p]}]
            if {[dict get $r used_prekey] && [tacky::omemo::ratchet store refill_prekeys [$omemo RatchetStore]]} {
                dict set d bundle_changed 1
            }
        }
        if {[dict get $d status] eq "ok"} { set row [$self Active $row $when] }
        if {$row ne [$omemo Row $jid $dev]} {
            $omemo SetRow $jid $dev $row
            lappend saves [list device $jid $dev]
        }
        # The ratchet moved in memory: if the store will not take it, memory
        # goes back to what the store holds, or the two part ways for good.
        # Raised as a storage failure, not a malformed message.
        if {[catch {$self Save {*}$saves} err]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            $omemo SetRow $jid $dev $rowBefore
            return -code error -errorcode {TACKY_OMEMO STORAGE} \
                "what the message moved could not be stored, and is undone: $err"
        }
        if {$rowBefore eq ""} { $omemo NewRowMade $jid $dev }
        # The device has been heard: a heal's run of resends starts over.
        $omemo HealsAnswered $jid $dev $p
        if {[dict get $d status] eq "ok"} {
            $omemo NoteHeard $jid $dev
            if {!$relayed} { $omemo AskIfUnlisted $jid $dev $p $when }
        }
        if {$provisional} {
            $omemo UnlistedNoted $jid $dev $p $when
            $omemo FetchDevicelist $jid $p
        } elseif {[dict get $d early]} {
            $omemo UnlistedNoted $jid $dev $p $when
        } elseif {$left} {
            $omemo UnlistedLeft $jid $dev
            # Nothing goes back to it.
            set d [dict replace $d unlisted 1 heartbeat_due 0 ack_due 0]
        } elseif {$may ne "" && [dict get $d status] eq "ok"
                && ![dict get $d is_key_transport]} {
            if {[$omemo UnlistedSeen $jid $dev $p $when]} { dict set d marked 2 }
        }
        return $d
    }

    # Whether the peek (DoDecrypt's $isMam 3: the catch-up's newest page,
    # read before the walk brings the older messages in order) may unwrap
    # $data, a key for us, now: "" to go on, else why the row stays sealed
    # for the walk. The ratchet's lookahead says what the unwrap would
    # derive and keep for the messages before this one, which the walk then
    # opens from the kept keys with no second derivation. It may not drop
    # kept keys (the ratchet keeps MAX_SKIPPED_KEYS, oldest first out, and
    # the oldest are the walk's next messages), and a key exchange with a
    # new base key is not taken over a session there is: the ratchet keeps
    # one previous state, and the walk still brings what the peer sent
    # under the state before it. What the lookahead refuses (a gap past
    # MAX_SKIP, a replayed exchange, no message at all) the unwrap would
    # refuse the same.
    method PeekRefuses {sess data kex popt} {
        if {[catch {
            if {$sess eq ""} {
                set ahead [tacky::omemo::ratchet session prekey_lookahead $data {*}$popt]
            } else {
                set ahead [tacky::omemo::ratchet session lookahead $sess $data $kex]
            }
        } err opts]} {
            if {[lindex [dict get $opts -errorcode] 0] ne "TACKY"} { return -options $opts $err }
            return [string tolower [lindex [dict get $opts -errorcode] 3]]
        }
        if {[dict get $ahead fresh] && $sess ne ""} { return restart }
        if {![dict get $ahead fits]} { return "[dict get $ahead derive] keys" }
        return ""
    }

    # $row after a message read from its device at $when (0, or ahead of now,
    # is now): last_active moves forward only, by ACTIVE_STEP at least; a row
    # with no first sighting has it now.
    method Active {row when} {
        set now [tacky::clock seconds]
        if {$when <= 0 || $when > $now} { set when $now }
        if {![dict get $row first_seen]} { dict set row first_seen $now }
        set last [dict get $row last_active]
        if {!$last || $when - $last >= $::xmpp::client::omemo::ACTIVE_STEP} { dict set row last_active $when }
        return $row
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_unwrap { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
