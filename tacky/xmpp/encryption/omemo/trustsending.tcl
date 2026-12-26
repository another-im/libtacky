if 0 {
    tacky_omemo_trustsending - XEP-0450, automatic trust management: the
    OMEMO module's part `trustsending`.

    What the user decided about a device goes to our own devices and to the
    contacts it concerns as a trust message, sealed for devices whose keys
    are authenticated alone; one that comes from such a device is a decision
    here. What it keeps is in the store (module omemo_atm): `enabled`,
    `postponed` (from devices not authenticated yet), `bykey` (about keys no
    device holds yet), `seen` (messages read) and `at` (when the last word
    about a key was sent). The rows of devices, the verified marks and the
    user's own decisions are the module's, asked and written by its names.

    The checks it keeps: a trust message is sealed for authenticated devices
    alone (AtmEncrypt) and taken from one alone (AtmReceived, AtmAuthenticated:
    blind trust is none); exactly one in an envelope (AtmFind); a contact
    speaks for its own keys alone (AtmApply); this device's key is nobody's
    to decide, a compromised device nobody's to lift (AtmKeyDecision); an
    older word does not undo a newer one, and a time ahead counts as now
    (AtmInOrder, AtmWhen); a scanned code does not lift a refusal
    (apply_trust_uri, AtmNewRow).
}

tacky::type tacky_omemo_trustsending {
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

    destructor {
        foreach t $AtmTimers { tacky::clock after cancel $t }
    }

    # -- XEP-0450 Automatic Trust Management over XEP-0434 trust messages -----
    #
    # Spoken per account and on by default since 1.4.0-rc2 (set_auto_trust;
    # the omemo_atm module's `enabled` row). Keys are OMEMO 2's: a device's
    # Ed25519 identity as its :2 bundle published it (the row's key_v2, our
    # own from the ratchet), so a device known under 0.3 alone takes no part.
    # A key is authenticated when the user verified its device (trusted, not
    # blind: Verified) or an authenticated trust message said so; our own
    # device always is.
    #
    # Sending (AtmDecided, on every trust the user sets by hand, a scanned
    # Trust Message URI's included, never a blind trust): a trust message
    # (trustmessages.tcl, usage urn:xmpp:atm:1, encryption urn:xmpp:omemo:2) in an
    # OMEMO 2 SCE envelope keyed for the recipient's and our own devices
    # whose keys are authenticated alone (AtmEncrypt), a <store/> hint and
    # no body. Authenticating a contact's key
    # tells our own devices that key, and the contact our own authenticated
    # keys; authenticating one of our devices tells our devices every key we
    # have authenticated and distrusted, and each contact with a device we
    # authenticated that device's key (§4.2.1.1); a distrust
    # goes to our own devices, and one of an own device's key to those
    # contacts as well (§4.3.1, since 1.4.0-rc2).
    # A send whose keys are not fetched yet is tried again (ATM_RETRY_MS, at
    # most ATM_TRIES times).
    #
    # Receiving (AtmReceived, from DispatchDecrypt: a live 1:1 OMEMO 2
    # message whose envelope holds a <trust-message/>, exactly one: one with
    # more is refused whole; one with no body ends there): ignored with auto trust off, or when not ATM's or not OMEMO 2's;
    # from a device whose key is not authenticated it is kept (postponed, at
    # most ATM_MAX_POSTPONED) and acted on once that key is; from one of our
    # devices every owner counts, from a contact's only that contact's own
    # keys (§5.2). A trust makes the device trusted and verified, a distrust
    # untrusted (a compromised device stays so; our own device is never
    # touched); a key no device holds yet is kept (bykey, at most
    # ATM_MAX_BYKEY) and applied when a device with it first comes
    # (NewRowMade). A trust message older than what was decided about the
    # key since -- by the user, here or on another device of ours, or by a
    # newer trust message -- is not applied (AtmInOrder, by the envelope's
    # <time/>, which ours write to the millisecond). Each JID whose devices
    # changed is told as <TrustSynced>
    # beside <TrustChanged> and <TrustList>. A trust message we send goes to
    # the peer's authenticated devices alone (AtmEncrypt), never to a
    # blind-trusted one. A trust message the archive kept (sent
    # while we were away: by our own other devices, by a contact) is read by
    # the catch-up (decryptForwarded) with the same rules, its time its
    # envelope's or the archive's stamp (AtmWhenArchived); each stanza is
    # applied once, live, carbon or archived (AtmOnce).
    #
    # trust_uri and apply_trust_uri are XEP-0434 §8's Trust Message URI for a
    # QR code: the keys of a JID we have authenticated (ours, this device's
    # first, for our own) and distrusted, and the user's scan of one applied
    # as their own decisions (trust, with what that sends).

    variable AtmTimers {}

    method AtmText {key} {
        if {[catch {$omemo Text $::xmpp::client::omemo::ATM_MODULE $key} v]} { return "" }
        return $v
    }
    method AtmPut {key value} {
        catch {$omemo PutText $::xmpp::client::omemo::ATM_MODULE $key $value}
    }

    # On unless the user turned it off (since 1.4.0-rc2): an account whose
    # store has no `enabled` row -- a new one, or one that never touched the
    # switch -- is on; only the row set_auto_trust wrote as 0 keeps it off.
    method AtmEnabled {} { expr {[$self AtmText enabled] ne "0"} }

    method AtmOn {} { expr {[$omemo IdentityLoaded] && [$self AtmEnabled]} }

    method set_auto_trust {args} {
        set on [string is true -strict [dict get $args -enabled]]
        $self AtmPut enabled [expr {$on ? 1 : 0}]
        $self AtmAdvertise
        if {$on} { $self AtmReplayAll }
        return ""
    }

    # urn:xmpp:tm:1 and urn:xmpp:atm:1 in our disco#info (and
    # so our caps ver) exactly while the account's auto trust is on, so a
    # peer's client can tell we read and send trust messages.
    # $start: the module's own start, where off has nothing to take back.
    method AtmAdvertise {{start 0}} {
        set on [$self AtmEnabled]
        if {!$on && $start} return
        set how [expr {$on ? "addFeature" : "removeFeature"}]
        foreach ns [list $::tacky::tm::NS $::tacky::atm::NS] {
            catch {$client caps $how $ns}
        }
    }

    method auto_trust {args} {
        $self AtmEnabled
    }

    # A device's OMEMO 2 key, raw (32 bytes), "" when it published none.
    method AtmKey {jid dev} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded]} { return "" }
        if {$jid eq $accountJid && $dev == $Device} {
            return [$omemo IdentityKey v2]
        }
        set hex [dict getdef [$omemo Row $jid $dev] key_v2 ""]
        if {$hex eq "" || [catch {binary decode hex $hex} k]} { return "" }
        return $k
    }

    method AtmAuthenticated {jid dev} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$jid eq $accountJid && $dev == $Device} { return 1 }
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row trust] ne "trusted" || [dict getdef $row blind 0]} { return 0 }
        return [$omemo Verified $jid $dev [dict get $row key]]
    }

    # {jid J trust {K ..} distrust {K ..}}: the keys of $jid's devices we
    # authenticated and distrusted, this device's first for our own.
    method AtmOwner {jid} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set trust {}
        set distrust {}
        if {$jid eq $accountJid} {
            set k [$self AtmKey $jid $Device]
            if {$k ne ""} { lappend trust $k }
        }
        foreach dev [lsort -integer [dict keys [$omemo RowsOf $jid]]] {
            if {$jid eq $accountJid && $dev == $Device} continue
            set k [$self AtmKey $jid $dev]
            if {$k eq ""} continue
            if {[$self AtmAuthenticated $jid $dev]} {
                lappend trust $k
            } elseif {[dict get [$omemo Row $jid $dev] trust] in {untrusted compromised}} {
                lappend distrust $k
            }
        }
        dict create jid $jid trust $trust distrust $distrust
    }

    proc AtmHasKeys {owner} {
        expr {[llength [dict get $owner trust]] || [llength [dict get $owner distrust]]}
    }

    # The user set $jid/$dev to $state by hand.
    method AtmDecided {jid dev state} {
        set accountJid [$omemo AccountJid]
        if {$state eq "trusted"} { $self AtmReplay $jid $dev }
        if {![$self AtmOn] || $state ni {trusted untrusted}} return
        set k [$self AtmKey $jid $dev]
        if {$k eq ""} return
        set kind [expr {$state eq "trusted" ? "trust" : "distrust"}]
        set owner [dict create jid $jid trust {} distrust {}]
        dict set owner $kind [list $k]
        if {$state eq "trusted" && $jid eq $accountJid} {
            # Our new device learns everything we decided; our others learn it.
            set owners {}
            foreach j [lsort -unique [linsert [$omemo KnownJids] 0 $accountJid]] {
                set o [$self AtmOwner $j]
                if {[AtmHasKeys $o]} { lappend owners $o }
                if {[llength $owners] >= $::xmpp::client::omemo::ATM_MAX_OWNERS} break
            }
            $self AtmSend $accountJid $owners
            $self AtmTellContacts $owner
            return
        }
        $self AtmSend $accountJid [list $owner]
        # XEP-0450 §4.3.1 (its Example 6): a refused device of our own is
        # told to the contacts as its authentication is.
        if {$jid eq $accountJid} { $self AtmTellContacts $owner }
        if {$state eq "trusted"} {
            set own [$self AtmOwner $accountJid]
            dict set own distrust {}
            $self AtmSend $jid [list $own]
        }
    }

    # XEP-0450 §4.2.1.1 and §4.3.1 (Examples 3 and 6): each contact with a
    # device whose key we authenticated learns what the user decided about
    # a device of our own ($owner, our JID's), keyed for those devices
    # alone (AtmEncrypt); a contact with none gets nothing. Only on the
    # user's decision, never at a start.
    method AtmTellContacts {owner} {
        set accountJid [$omemo AccountJid]
        foreach j [lsort [$omemo KnownJids]] {
            if {$j eq $accountJid} continue
            set any 0
            foreach d [dict keys [$omemo RowsOf $j]] {
                if {[$self AtmAuthenticated $j $d]} { set any 1; break }
            }
            if {$any} { $self AtmSend $j [list $owner] }
        }
    }

    # encrypt_content for a trust message: keyed for authenticated devices
    # alone (XEP-0450 4: "to each own endpoint with an already authenticated
    # key", "to the endpoint whose key has been authenticated", "to each
    # other endpoint with an already authenticated key"), so a device we did
    # not authenticate -- a planted one among them -- never reads which keys
    # we trust and refuse. Raises {TACKY_OMEMO_TERMINAL ATM} when none is left.
    method AtmEncrypt {to content} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set peer [jid bare $to]
        $omemo RequireV2 [$omemo ModeProfiles $peer] $peer
        set r [$omemo PlanWith $peer v2]
        set keep {}
        foreach t [dict get $r targets] {
            lassign $t jid dev
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self AtmAuthenticated $jid $dev]} { lappend keep $t }
        }
        if {![llength $keep]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ATM} \
                "no authenticated device to send a trust message to"
        }
        dict set r targets $keep
        # Its <time/> to the millisecond: a receiver orders trust messages and
        # its own decisions by it (AtmInOrder).
        return [$omemo Envelope $r $content $peer ms]
    }

    # One trust message to $to (a bare JID), sealed under OMEMO 2.
    method AtmSend {to owners {tries 0}} {
        if {![llength $owners]} return
        if {[catch {::tacky::atm::message $owners} tm]} {
            jlog warn "ATM: no trust message for $to: $tm"
            return
        }
        if {[catch {$self AtmEncrypt $to [list $tm]} enc opts]} {
            set ec [dict getdef $opts -errorcode ""]
            if {[lindex $ec 0] eq "TACKY_OMEMO_NOT_READY" && $tries < $::xmpp::client::omemo::ATM_TRIES} {
                set t ""
                set t [tacky::clock after $::xmpp::client::omemo::ATM_RETRY_MS [list catch [list $self AtmResend $to $owners [expr {$tries + 1}]]]]
                lappend AtmTimers $t
                return
            }
            jlog inform "ATM: no trust message to $to: $enc"
            return
        }
        $client write [j message -to $to -type chat {
            j #as-is $enc
            j encryption -ns $::xmpp::client::omemo::NS_EME -namespace [ns v2]
            j store -ns $::xmpp::client::omemo::NS_HINTS
        }]
        jlog debug "ATM: trust message to $to ([llength $owners] key owner(s))"
    }

    method AtmResend {to owners tries} {
        set AtmTimers [lrange $AtmTimers 1 end]
        $self AtmSend $to $owners $tries
    }

    # The <trust-message/> of a :2 envelope's other content, {} for none.
    method AtmFind {content} {
        set tms [lmap c $content {
            if {[dict get $c tag] ne "trust-message" || [dict get $c ns] ne $::tacky::tm::NS} continue
            set c
        }]
        if {![llength $tms]} { return {} }
        # XEP-0434 §4: a message carries exactly one. Two or more are
        # refused all together, none applied.
        if {[llength $tms] > 1} {
            jlog debug "ATM: [llength $tms] trust messages in one envelope, none applied"
            return {}
        }
        if {[catch {::tacky::tm::parse [lindex $tms 0]} parsed]} {
            jlog debug "ATM: a malformed trust message: $parsed"
            return {}
        }
        return $parsed
    }

    # When a trust message was sent, {US EXACT}: its envelope's <time/> (in
    # microseconds; EXACT 1 when the stamp had a fraction, 0 for whole
    # seconds), else its trusted <delay/> (whole seconds), else now. A
    # <time/> more than ATM_AHEAD past now is the sender's word only: it
    # counts as now, so a trust message stamped far ahead (the envelope
    # takes a day, SCE_AHEAD) cannot make every later one about that key
    # read as older (AtmInOrder).
    method AtmWhen {r peerJid stanza} {
        set env [dict getdef $r envelope {}]
        set us [dict getdef $env time_us ""]
        if {[string is wide -strict $us]} {
            set now [tacky::clock microseconds]
            if {$us > $now + $::xmpp::client::omemo::ATM_AHEAD * 1000000} { return [list $now 1] }
            return [list $us [dict getdef $env time_exact 0]]
        }
        set sent [$omemo SentAt $peerJid $stanza]
        if {$sent > 0} { return [list [expr {$sent * 1000000}] 0] }
        return [list [tacky::clock microseconds] 1]
    }

    # When an archived trust message was sent, as AtmWhen: its envelope's
    # <time/>, else the archive's stamp $ts (microseconds, our server's
    # word), else now.
    method AtmWhenArchived {r ts} {
        set env [dict getdef $r envelope {}]
        set us [dict getdef $env time_us ""]
        set now [tacky::clock microseconds]
        if {[string is wide -strict $us]} {
            if {$us > $now + $::xmpp::client::omemo::ATM_AHEAD * 1000000} { return [list $now 1] }
            return [list $us [dict getdef $env time_exact 0]]
        }
        if {[string is wide -strict $ts] && $ts > 0 && $ts <= $now} { return [list $ts 0] }
        return [list $now 1]
    }

    # 1 the first time the trust message in $stanza is seen, 0 after: live,
    # as a carbon or from the archive (the catch-up's peek and its walk
    # both read the newest page), each copy is known by the keys SignalKeys
    # gives it (our server's stanza-id, else the sender's origin-id and
    # device), kept in the omemo_atm row `seen` (at most ATM_MAX_SEEN). A
    # stanza with no key at all is read each time; the order check
    # (AtmInOrder) still keeps a copy from undoing a newer decision.
    method AtmOnce {stanza peerJid} {
        lassign [$omemo SignalKeys $stanza $peerJid] keys o
        set keys [concat $keys $o]
        if {![llength $keys]} { return 1 }
        set seen [$self AtmText seen]
        if {[catch {dict size $seen}]} { set seen {} }
        set first 1
        foreach k $keys {
            if {[dict exists $seen $k]} { set first 0 }
        }
        set now [tacky::clock microseconds]
        foreach k $keys {
            dict unset seen $k
            dict set seen $k $now
        }
        while {[dict size $seen] > $::xmpp::client::omemo::ATM_MAX_SEEN} {
            set seen [dict remove $seen [lindex [dict keys $seen] 0]]
        }
        $self AtmPut seen $seen
        return $first
    }

    # Whether a trust message of time $at ({US EXACT}, AtmWhen) saying
    # $state of $jid's key $pin (on device $dev, "" for none yet) is newer
    # than what was decided about that key here: the user's own decision
    # (Decisions, by hand here or synced from another device of ours, about
    # that very key) and the last trust message applied to it (AtmText at).
    # An older one is not applied: our own other device echoing what we
    # decided before (a carbon, a copy held for its sender's key) never
    # undoes what the user decided since. XEP-0450 sets no
    # order; the envelope's <time/> is the sender's clock, to the
    # millisecond from us. A whole-second stamp counts as its second's start
    # for a trust and its end for a distrust, so in doubt a refusal stands.
    method AtmInOrder {jid dev pin state at} {
        lassign $at us exact
        if {![string is wide -strict $us]} { return 1 }
        set floor 0
        if {$dev ne ""} {
            set kept [$omemo DecisionOf $jid $dev]
            # A blind trust is no floor for a trust: a verification may
            # always follow it.
            # The decision counts from when it was taken here (`at`,
            # PutDecision), never later than now: its stamp may run up to a
            # day ahead (the sync store's clock), and a trust message sent
            # since must still count.
            if {$kept ne "" && [dict get $kept fp] eq $pin
                    && !($state eq "trusted" && [dict get $kept state] eq "blind")} {
                set floor [dict getdef $kept at [dict get $kept ts]]
                set now [tacky::clock microseconds]
                if {$floor > $now} { set floor $now }
            }
        }
        set last [$self AtmText at]
        if {![catch {dict size $last}] && [dict exists $last [list $jid $pin]]} {
            set t [dict get $last [list $jid $pin]]
            if {[string is wide -strict $t] && $t > $floor} { set floor $t }
        }
        if {$state ne "trusted"} {
            incr us [expr {$exact eq "1" ? 999 : 999999}]
        }
        return [expr {$us > $floor}]
    }

    # The time of the trust message applied to $jid's key $pin, kept.
    method AtmNoteAt {jid pin at} {
        set us [lindex $at 0]
        if {![string is wide -strict $us]} return
        set last [$self AtmText at]
        if {[catch {dict size $last}]} { set last {} }
        set k [list $jid $pin]
        if {[dict exists $last $k] && [dict get $last $k] >= $us} return
        dict unset last $k
        dict set last $k $us
        while {[dict size $last] > $::xmpp::client::omemo::ATM_MAX_BYKEY} {
            set last [dict remove $last [lindex [dict keys $last] 0]]
        }
        $self AtmPut at $last
    }

    # A trust message from $from's device $dev (a parsed one), sent at $at
    # (AtmWhen).
    method AtmReceived {from dev parsed {at ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$at eq ""} { set at [list [tacky::clock microseconds] 1] }
        if {![$self AtmOn] || ![::tacky::atm::is_atm $parsed]} return
        if {[dict get $parsed encryption] ne [ns v2]} return
        set from [jid bare $from]
        if {$from eq $accountJid && $dev == $Device} return
        if {![$self AtmAuthenticated $from $dev]} {
            $self AtmPostpone $from $dev $parsed $at
            return
        }
        $self AtmApply $from $dev $parsed $at
    }

    method AtmApply {from dev parsed {at ""}} {
        set accountJid [$omemo AccountJid]
        set own [expr {$from eq $accountJid}]
        set changed {}
        foreach o [dict get $parsed owners] {
            if {[catch {jid norm [jid bare [dict get $o jid]]} j]} continue
            # §5.2: a contact speaks for its own keys alone.
            if {!$own && $j ne $from} continue
            foreach k [dict get $o trust] { $self AtmKeyDecision $j $k trusted changed $at }
            foreach k [dict get $o distrust] { $self AtmKeyDecision $j $k untrusted changed $at }
        }
        dict for {j devs} $changed {
            $client emit omemo <TrustSynced> -jid $j -device_ids $devs
            $omemo EmitTrustList $j
        }
    }

    # Key $k of $jid to $state, the device holding it found by its pin; one
    # no device holds yet waits for it (bykey). $changedVar: jid -> devices.
    # $at: when the trust message was sent (AtmWhen), "" for no order.
    method AtmKeyDecision {jid k state changedVar {at ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        upvar 1 $changedVar changed
        if {[string length $k] != 32 || [catch {pinOf v2 $k} pin]} return
        if {$jid eq $accountJid && $pin eq [$omemo Fingerprint $accountJid $Device]} return
        set dev ""
        dict for {d row} [$omemo RowsOf $jid] {
            if {[dict get $row key] eq $pin} { set dev $d; break }
        }
        if {![$self AtmInOrder $jid $dev $pin $state $at]} {
            jlog inform "ATM: [expr {$dev eq "" ? "a key of $jid" : "$jid/$dev"}]: an older trust\
                message ($state) than what was decided since, not applied"
            return
        }
        if {$dev eq ""} {
            $self AtmByKey $jid $pin [list $state {*}$at]
            return
        }
        set row [$omemo Row $jid $dev]
        set before [dict get $row trust]
        if {$before eq "compromised"} return
        $self AtmNoteAt $jid $pin $at
        if {$state eq "trusted" && [$self AtmAuthenticated $jid $dev]} return
        if {$state eq "untrusted" && $before eq "untrusted"} return
        set new [dict replace $row trust $state]
        dict unset new blind
        $omemo PutRow $jid $dev $new
        $omemo NoteVerified $jid $dev $state
        dict lappend changed $jid $dev
        if {$before ne $state} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
        }
        jlog inform "ATM: $jid/$dev $state by a trust message"
        if {$state eq "trusted"} { $self AtmReplay $jid $dev }
    }

    # A device of $jid with pin $pin first came: what a trust message said
    # of its key before.
    method AtmNewRow {jid dev} {
        set by [$self AtmText bykey]
        if {$by eq "" || [catch {dict size $by}]} return
        set pin [dict getdef [$omemo Row $jid $dev] key ""]
        set k [list $jid $pin]
        if {$pin eq "" || ![dict exists $by $k]} return
        # {STATE ?US EXACT?}: what was said and when (none for an older
        # record, or from a scanned URI).
        set at [lassign [dict get $by $k] state]
        dict unset by $k
        $self AtmPut bykey $by
        # One with no time (a scanned URI's) does not lift a refusal the
        # user made for the device before its key came (issue #90).
        if {$state eq "trusted" && ![llength $at]
                && [dict get [$omemo Row $jid $dev] trust] eq "untrusted"} return
        set changed {}
        set key [$self AtmKey $jid $dev]
        if {$key eq ""} {
            # Known under 0.3 alone so far: its pin is enough here.
            set row [$omemo Row $jid $dev]
            if {[dict get $row trust] eq "compromised"} return
            if {![$self AtmInOrder $jid $dev $pin $state $at]} return
            $self AtmNoteAt $jid $pin $at
            $omemo PutRow $jid $dev [dict remove [dict replace $row trust $state] blind]
            $omemo NoteVerified $jid $dev $state
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
            dict lappend changed $jid $dev
        } else {
            $self AtmKeyDecision $jid $key $state changed $at
        }
        dict for {j devs} $changed {
            $client emit omemo <TrustSynced> -jid $j -device_ids $devs
            $omemo EmitTrustList $j
        }
    }

    method AtmPostpone {from dev parsed {at ""}} {
        set kept [$self AtmText postponed]
        if {[catch {llength $kept}]} { set kept {} }
        set xml [::tacky::core::xml::write [::tacky::tm::element [dict get $parsed usage] \
            [dict get $parsed encryption] [dict get $parsed owners]]]
        lappend kept [list $from $dev $xml {*}$at]
        if {[llength $kept] > $::xmpp::client::omemo::ATM_MAX_POSTPONED} {
            set kept [lrange $kept end-[expr {$::xmpp::client::omemo::ATM_MAX_POSTPONED - 1}] end]
        }
        $self AtmPut postponed $kept
        jlog debug "ATM: a trust message from $from/$dev kept until its key is authenticated"
    }

    # $jid/$dev was authenticated: what it said before is acted on now.
    method AtmReplay {jid dev} {
        set kept [$self AtmText postponed]
        if {$kept eq "" || [catch {llength $kept}]} return
        set now {}
        set rest {}
        foreach e $kept {
            lassign $e f d xml
            if {$f eq $jid && $d == $dev} { lappend now [list $xml [lrange $e 3 4]] } else { lappend rest $e }
        }
        if {![llength $now]} return
        $self AtmPut postponed $rest
        if {![$self AtmOn]} return
        foreach e $now {
            lassign $e xml at
            if {[catch {::tacky::tm::parse [::tacky::core::xml::parse $xml]} parsed]} continue
            $self AtmApply $jid $dev $parsed $at
        }
    }

    # Auto trust turned on: what waits from devices authenticated meanwhile.
    method AtmReplayAll {} {
        set kept [$self AtmText postponed]
        if {$kept eq "" || [catch {llength $kept}]} return
        foreach e $kept {
            lassign $e f d
            if {[$self AtmAuthenticated $f $d]} { $self AtmReplay $f $d }
        }
    }

    method trust_uri {args} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set jid [dict getdef $args -jid ""]
        set jid [if {$jid eq ""} {string cat $accountJid} else {jid norm [jid bare $jid]}]
        set owner [$self AtmOwner $jid]
        if {![AtmHasKeys $owner]} {
            return -code error -errorcode {OMEMO NO_DEVICES} \
                "no OMEMO 2 key of $jid is authenticated or distrusted here"
        }
        return [::tacky::tm::uri $owner [ns v2]]
    }

    # A Trust Message URI read, nothing applied: {jid J trust {PIN ..}
    # distrust {PIN ..}}, each key as the pin a device row holds (a key that
    # is no OMEMO 2 identity left out). The errors are apply_trust_uri's.
    # verify scan reads it first, to change nothing when the code does not
    # carry the key of the device it verifies (issue #90).
    method TrustUriPins {uri} {
        if {[catch {::tacky::tm::parse_uri $uri} u]} {
            return -code error -errorcode {OMEMO BAD_URI} "not a trust message URI: $u"
        }
        if {[dict get $u encryption] ne [ns v2]} {
            return -code error -errorcode {OMEMO BAD_URI} \
                "the URI's keys are [dict get $u encryption]'s, and only OMEMO 2's are read"
        }
        set owner [dict get $u owner]
        if {[catch {jid norm [jid bare [dict get $owner jid]]} jid]} {
            return -code error -errorcode {OMEMO BAD_URI} "the URI names no JID"
        }
        set out [dict create jid $jid trust {} distrust {}]
        foreach kind {trust distrust} {
            foreach k [dict get $owner $kind] {
                if {[string length $k] != 32 || [catch {pinOf v2 $k} pin]} continue
                dict lappend out $kind $pin
            }
        }
        return $out
    }

    # What a key no device holds yet is to become when its device comes
    # (AtmNewRow), at most ATM_MAX_BYKEY of them, the oldest dropped.
    method AtmByKey {jid pin value} {
        set by [$self AtmText bykey]
        if {[catch {dict size $by}]} { set by {} }
        dict set by [list $jid $pin] $value
        while {[dict size $by] > $::xmpp::client::omemo::ATM_MAX_BYKEY} {
            set by [dict remove $by [lindex [dict keys $by] 0]]
        }
        $self AtmPut bykey $by
    }

    # The user's own refusal (untrusted, Decline) is not lifted by a URI:
    # its trust lists keys the user did not compare one by one, so a device
    # they declined stays declined until they take that back themselves
    # (issue #90). A distrust still applies.
    method apply_trust_uri {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set u [$self TrustUriPins [dict get $args -uri]]
        set jid [dict get $u jid]
        set out {}
        foreach {kind state} {trust trusted distrust untrusted} {
            foreach pin [dict get $u $kind] {
                set dev ""
                dict for {d row} [$omemo RowsOf $jid] {
                    if {[dict get $row key] eq $pin} { set dev $d; break }
                }
                if {$dev eq ""} {
                    # A key not seen yet: applied when its device comes.
                    $self AtmByKey $jid $pin $state
                    continue
                }
                if {$jid eq $accountJid && $dev == $Device} continue
                set row [$omemo Row $jid $dev]
                set before [dict get $row trust]
                if {$before eq "compromised"} continue
                if {$state eq "trusted" && $before eq "untrusted"} {
                    jlog inform "omemo: $jid/$dev declined here, a trust message URI does not trust it"
                    continue
                }
                if {$state eq "trusted" && [$self AtmAuthenticated $jid $dev]} continue
                if {$state eq "untrusted" && $before eq "untrusted"} continue
                $omemo SetTrust -jid $jid -device $dev -state $state
                lappend out $dev
            }
        }
        return $out
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_trustsending { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
