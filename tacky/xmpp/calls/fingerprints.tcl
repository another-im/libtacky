if 0 {
    tacky_calls_fingerprints - the DTLS fingerprints of a call and the OMEMO seal
    on them (calls.tcl's header, "OMEMO-verified DTLS"; the nodes themselves
    are jingleseal.tcl's): whether a call is sealed, sealing ours, opening
    theirs and judging what came of it.
}

tacky::type tacky_calls_fingerprints {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls
    variable record

    # bare -> 1: peers a 1:1 call was sealed with this session (NoteSealed).
    variable SealedPeers [dict create]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
        set record $calls.record
    }

    destructor { cancel_instance_timers $selfns }

    # Our device id for a JMI message to $peer, or "" when there is nothing
    # to announce: no ratchet, no identity yet, an identity not on our
    # published device list yet, or OMEMO switched off for this chat. An
    # announced device obliges the peer to seal for it (WantsOmemo), and
    # one the peer's fetch of our list does not name fails its call closed.
    method OwnOmemoDevice {peer} {
        # The call tier has no OMEMO (the file header, "The call tier"):
        # announcing nothing is what makes the peer send in the clear.
        set omemo [$calls tier sealer]
        if {$omemo eq "" || ![{*}$omemo usable [jid bare $peer]]} { return "" }
        set dev [{*}$omemo listed_device_id]
        return [expr {$dev == 0 ? "" : $dev}]
    }

    # Whether this call's descriptions are sealed: the peer announced a
    # device, and OMEMO is not switched off for the chat on our side. The
    # announcement outranks the chat's default (omemo usableAnnounced): a
    # peer whose device list the server withholds would otherwise make the
    # chat's default plaintext, and the call with it.
    method WantsOmemo {sid} {
        set omemo [$calls tier sealer]
        if {$omemo eq ""} { return 0 }
        set call [$record get $sid]
        # A group-call leg: both ends announced a device, which is all
        # (the file header, "Group-call legs").
        if {[$calls legs is $sid]} {
            return [expr {[dict get $call omemo_device] ne ""}]
        }
        return [expr {[dict get $call omemo_device] ne ""
                      && [{*}$omemo usableAnnounced [jid bare [dict get $call peer]]]}]
    }

    # Peers a 1:1 call of ours was sealed with (OpenFingerprints): kept in
    # the account's store where there is one (not on the call tier), and
    # for the session here.
    method NoteSealed {bare} {
        set bare [jid norm $bare]
        dict set SealedPeers $bare 1
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] calls_sealed [list $bare] 1]]
        }
    }

    # By this session alone.
    method sealedNow {bare} { dict exists $SealedPeers $bare }

    method SealedBefore {bare} {
        set bare [jid norm $bare]
        if {[dict exists $SealedPeers $bare]} { return 1 }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] calls_sealed [list $bare]]}
        return [expr {$v ne ""}]
    }

    # The <device/> a peer's JMI child carries, or "".
    method AnnouncedDevice {child} {
        set dev [xsearch $child device -ns $::tacky_jingle::NS_OMEMO_DTLS -get @id]
        if {![::tacky::xmpp::isint $dev] || $dev <= 0} { return "" }
        return $dev
    }

    # The peer announced a device: remember it and start fetching its keys
    # now, during the ringing, so the description finds them in the cache.
    # Without OMEMO (the call tier) there is nothing to seal for it, and
    # our <proceed/> announcing no device tells the peer not to seal either.
    method NoteAnnouncedDevice {sid child} {
        set omemo [$calls tier sealer]
        if {$omemo eq ""} return
        set dev [$self AnnouncedDevice $child]
        if {$dev eq ""} return
        $record set $sid omemo_device $dev
        set peer [jid bare [$record get $sid peer]]
        if {[{*}$omemo usableAnnounced $peer]} {
            {*}$omemo prepareDevice $peer $dev
        }
    }

    # Every DTLS fingerprint in a jingle node, sealed for $peer's device $dev,
    # the one in the call, and no other (the description goes to its full JID
    # and no other device reads it; #206): the plaintext <fingerprint
    # xmlns=dtls:0> becomes one in the draft's namespace with the same hash
    # and setup, holding an OMEMO <encrypted/> whose payload is the
    # fingerprint text. Raises TACKY_OMEMO_NOT_READY or
    # TACKY_OMEMO_TERMINAL as `omemo encryptFor` does.
    method SealFingerprints {jingle peer dev {anyMode 0}} {
        return [jingle_seal_fingerprints $client $jingle $peer \
            [list $client omemo encryptFor $dev $anyMode $peer]]
    }

    # Why a description of the peer's sealed by $devs, under the identity key
    # $key where it was opened, is not of the device in the call; "" when it is.
    # That device is the one its JMI message or presence named, or, where none
    # was (Dino's <propose/>), the one that sealed its first description; its
    # key is the one of the call's first seal, ours or theirs (omemo_key).
    method WrongSealer {sid devs {key ""}} {
        if {![$record has $sid]} { return "" }
        set dev [$record get $sid omemo_device]
        if {$dev eq ""} { return "" }
        foreach d $devs {
            if {$d != $dev} {
                return "the peer's DTLS fingerprint is sealed by its device $d, not by the one in the call ($dev)"
            }
        }
        set held [$record get $sid omemo_key]
        if {$key ne "" && $held ne "" && $key ne $held} {
            return "the identity key of the peer's device $dev is not the one the call began with"
        }
        return ""
    }

    # The inverse, on a session-initiate or session-accept from the peer. A
    # transport carrying the draft's <fingerprint/> and no plaintext one is
    # opened with the peer's OMEMO session and the plaintext is put back
    # where jinglesdp reads it, so the media backend verifies the DTLS
    # handshake against a value the server never saw. One carrying both is
    # taken as plaintext only from a peer that announced no device; from one
    # that did, the plaintext beside the seal is what a server rewriting the
    # stanza would add, and the call fails closed. Returns {ok $jingle} or
    # {failed $reason ?heal?} (jingle_open_transport); a verification lands
    # on the call dict and goes out as <Encryption>.
    method OpenFingerprints {sid jingle from} {
        set sealedAny [jingle_has_sealed_fingerprint $jingle]
        if {[jingle_has_doubled_fingerprint $jingle] && [$record has $sid]
                && [$self WantsOmemo $sid]} {
            return [list failed "a DTLS fingerprint came both plain and sealed"]
        }
        # The call tier (the file header): the OMEMO identity and sessions
        # that open a seal are in the store that is shut. A fingerprint that
        # came only sealed fails the call closed, as one that will not open
        # does; one beside its plaintext is read as the plaintext, as from
        # any peer we announced no device to.
        if {[$calls tier sealer] eq "" && [jingle_has_sealed_only_fingerprint $jingle]} {
            return [list failed "cannot open a sealed DTLS fingerprint without the message store"]
        }
        set opened [jingle_open_fingerprints $client $jingle [jid bare $from]]
        if {[lindex $opened 0] eq "failed"} { return $opened }
        lassign $opened - jingle verified
        set why [$self WrongSealer $sid [lindex $verified 0] [lindex $verified 1]]
        if {$why ne ""} { return [list failed $why] }
        # A peer that announced a device in JMI seals its fingerprint for
        # us, as we seal ours for it (ShipDescription): a description
        # carrying none sealed at all is one the server may have
        # rewritten, and the call fails closed rather than verify DTLS
        # against it, as one carrying both did above.
        if {$verified eq "" && !$sealedAny && [$record has $sid]
                && [$self WantsOmemo $sid]
                && ![$calls legs is $sid]} {
            if {[$record getdef $sid unlisted 0]} {
                return [list failed "the server did not answer for our own OMEMO device list, so the call could not be encrypted"]
            }
            return [list failed "the peer announced an OMEMO device but sent its DTLS fingerprint unsealed"]
        }
        # A group call's leg goes unencrypted only on the user's say (the
        # owner's ruling of 2026-11-30): its first fingerprint, plaintext
        # (the participant announced an OMEMO device and sent it unsealed,
        # Dino 0.5 with no session with ours; or one of us announced none),
        # fails the leg closed unless groupcall's -allow_clear let it, after
        # the host asked; then it is taken and said so: encryption `clear`
        # on the leg, a <Warning>, and the call marked unencrypted.
        if {$verified eq "" && [$record has $sid]
                && [$calls legs is $sid]
                && [dict getdef [$record get $sid] encryption ""] ni {omemo clear}
                && [llength [calls_fingerprints $jingle]]} {
            set group [$record get $sid group]
            set why [expr {[$self WantsOmemo $sid]
                ? "the peer announced an OMEMO device but sent its DTLS fingerprint unsealed"
                : "the leg cannot be encrypted: no OMEMO device of both of us in the call"}]
            if {![$calls LegMayClear $group $sid]} {
                return [list failed $why]
            }
            $record set $sid encryption clear
            $client emit calls <Encryption> -sid $sid -encryption clear \
                -device "" -fingerprint "" -trust ""
            $client emit calls <Warning> -sid $sid -reason "unencrypted: $why"
            $calls LegIsClear $group \
                "a participant's leg is unencrypted: their client cannot encrypt the call with ours"
        }
        # A peer that sealed a call with us before, now announcing no
        # device and sending in the clear: a server on the way can strip
        # the JMI <device/> and so the seal with it (the audit of
        # 2026-12-07, E5). The peer's client may simply have lost OMEMO,
        # so the call goes on, but not silently.
        if {$verified eq "" && !$sealedAny && [$record has $sid]
                && ![$calls legs is $sid]
                && [$record get $sid omemo_device] eq ""
                && [llength [calls_fingerprints $jingle]]
                && [$self SealedBefore [jid bare $from]]} {
            $client emit calls <Warning> -sid $sid -reason "unsealed: [jid bare $from] sealed its calls with us before and announced no OMEMO device this time (a server on the way may have removed it); compare the SAS"
        }
        if {$verified ne ""} {
            lassign $verified dev fp trust
            if {[$record has $sid] && ![$calls legs is $sid]} {
                $self NoteSealed [jid bare $from]
            }
            $record set $sid encryption omemo
            $record set $sid omemo_device $dev
            $record set $sid omemo_key $fp
            $record set $sid omemo_fingerprint $fp
            $record set $sid omemo_trust $trust
            $client emit calls <Encryption> -sid $sid -encryption omemo \
                -device $dev -fingerprint $fp -trust $trust
        }
        # The peer's half of the SAS, plaintext or just opened. One a
        # transport-info gave first (XEP-0320) is already on the dict and
        # may already stand in a <Security>: a description naming another
        # fails the call closed, as a transport-info naming another after
        # the description does (TakeTransportFingerprint), so no order of
        # the two gets the backend verifying DTLS against a value the SAS
        # the host shows was not computed from. The same one again is
        # nothing new.
        # What the peer bound for the SAS (the file header, "The SAS
        # commitment"), before its fingerprint counts.
        if {[$record has $sid]} {
            set why [$calls CheckSasBinding $sid $jingle]
            if {$why ne ""} { return [list failed $why] }
        }
        set peerFps [calls_fingerprints $jingle]
        if {[llength $peerFps] && [$record has $sid]} {
            set peerFp [lindex $peerFps 0]
            set known [$record get $sid dtls_remote]
            if {$known ne "" && [string toupper $peerFp] ne [string toupper $known]} {
                return [list failed "the peer's DTLS fingerprint in the description differs from the one its transport-info gave"]
            }
            set why [$self NoteRemoteFingerprints $sid $peerFps]
            if {$why ne ""} { return [list failed $why] }
            $record set $sid dtls_remote $peerFp
            $calls UpdateSecurity $sid
        }
        return [list ok $jingle]
    }

    # The peer's fingerprints $fps (a description's or a transport-info's,
    # in the clear) joined to the ones the call knows, for the SAS: one
    # not among them before the SAS is fixed counts, one after it would be
    # a key the seven on the screen do not cover, and is the reason the
    # call fails closed ("" when nothing is wrong).
    method NoteRemoteFingerprints {sid fps} {
        set all [$record get $sid dtls_remote_all]
        set seen [lmap fp $all { calls_fp_normalise $fp }]
        set grew 0
        foreach fp $fps {
            set n [calls_fp_normalise $fp]
            if {$n eq "" || $n in $seen} continue
            lappend seen $n
            lappend all $fp
            set grew 1
        }
        if {$grew && [llength [$record get $sid sas]] > 0} {
            return "a DTLS fingerprint came after the SAS was fixed"
        }
        $record set $sid dtls_remote_all $all
        return ""
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_fingerprints { namespace path [list ::tacky_calls {*}[namespace path]] }
