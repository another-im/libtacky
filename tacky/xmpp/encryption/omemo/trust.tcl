if 0 {
    tacky_omemo_trust - what the user trusts: the OMEMO module's part `trust`.

    A device is undecided until the user decides: trusted (verified: its key
    was compared), trusted blind (accepted), or untrusted. A key that
    changed is compromised, which the system alone says, and which ends by
    accepting the new key (accept_identity), never by a word about the old.
    Here are those verdicts and their order (TrustSet), the new-device
    prompt, trust_list and what is asked of them; who may be encrypted to
    under them is Usable's (omemo.tcl).

    The checks it keeps: trust is for the key the user was shown (SetTrust,
    accept_identity, ShownKey), never for one not in yet; a device of our
    own account is trusted only by comparing keys; a verification is of one
    key (Verified).
}

tacky::type tacky_omemo_trust {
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
        tacky::clock after cancel $PullHoldToken
    }

    # jid -> device -> 1: a device whose key came before any list named it,
    # told as <NewDevice> once one does (PromptListed): SettleProvisional may
    # forget it first. By JID, as a list is.
    variable Unannounced {}
    # The pulls of <NewDevice> held for the trust list's read (PullNewDevice):
    # the JIDs asked for, "" for everyone; the bound's timer.
    variable PullsHeld {}
    variable PullHoldToken ""

    # The devices of a list of $jid whose keys came in before it are told now.
    method PromptListed {jid devices} {
        if {![dict exists $Unannounced $jid]} return
        foreach dev [dict keys [dict get $Unannounced $jid]] {
            if {$dev ni $devices} continue
            if {![dict exists $Unannounced $jid $dev]} continue
            dict unset Unannounced $jid $dev
            if {[$self DeviceWaits $jid $dev]} { $self EmitNewDevice $jid $dev }
        }
        if {[dict exists $Unannounced $jid] && ![dict size [dict get $Unannounced $jid]]} {
            dict unset Unannounced $jid
        }
    }

    # Whether $jid/$dev waits for the user: its key in, undecided, not this
    # device, and blind trust not deciding for it.
    method DeviceWaits {jid dev} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || ($jid eq $accountJid && $dev == $Device)} { return 0 }
        if {[$omemo QuietGuest $jid]} { return 0 }
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row trust] ne "undecided"} { return 0 }
        expr {![$self blind_trust] || [$omemo AnyVerified $jid]}
    }

    method EmitNewDevice {jid dev} {
        set accountJid [$omemo AccountJid]
        set ps [concat [$omemo ListedProfiles $jid $dev] [dict getdef [$omemo Row $jid $dev] proven {}]]
        set ps [lsort -decreasing -unique [lmap p $ps {
            if {$p ni $::xmpp::client::omemo::PROFILES} continue
            set p
        }]]
        $client emit omemo <NewDevice> -jid $jid -device $dev -fingerprint [$omemo Fingerprint $jid $dev] \
            -profiles $ps -own [expr {$jid eq $accountJid}]
    }

    # pull -event <NewDevice>: told at once, or, while this session's read of
    # our trust decisions is still out (a start: the decisions our other devices
    # took while this one was away come with it), once that read is in or
    # after PULL_HOLD_MS, so a device decided elsewhere is not asked about
    # and then closed by the sync. A session that is not coming up holds
    # nothing: there is no read to wait for.
    method PullNewDevice {only} {
        if {![$omemo IdentityLoaded] || ![$omemo TrustSettling]} {
            $self PromptWaiting $only
            return
        }
        if {$only ni $PullsHeld} { lappend PullsHeld $only }
        if {$PullHoldToken eq ""} {
            set PullHoldToken [tacky::clock after $::xmpp::client::omemo::PULL_HOLD_MS [mymethod ReleasePulls]]
        }
    }

    # The held pulls told, the trust decisions' read being in (or the bound
    # up).
    method ReleasePulls {args} {
        tacky::clock after cancel $PullHoldToken
        set PullHoldToken ""
        set held $PullsHeld
        set PullsHeld {}
        if {"" in $held} { set held [list ""] }
        foreach only $held { $self PromptWaiting $only }
    }

    # <NewDevice> for every device still waiting (of $only, or of everyone):
    # listed, or of a JID whose lists are not in yet this connection, for a
    # host that asks at its start.
    method PromptWaiting {{only ""}} {
        foreach jid [if {$only eq ""} {$omemo KnownJids} else {list $only}] {
            set known 0
            foreach p $::xmpp::client::omemo::PROFILES {
                if {[$omemo ListKnown $jid $p]} { set known 1 }
            }
            foreach dev [dict keys [$omemo RowsOf $jid]] {
                if {![$self DeviceWaits $jid $dev]} continue
                if {$known && ![llength [$omemo ListedProfiles $jid $dev]]} continue
                $self EmitNewDevice $jid $dev
            }
        }
    }

    # trust_list -jid J: an OmemoTrust per device known for the peer
    # (Devices): {jid device trust pending active fingerprint new_fingerprint
    # label profiles downgrade first_seen last_active verified resource
    # resource_seen}, one of our own `compared` too (decisions.tcl OwnCompared) (ResourceOf; a peer's devices too since 1.3.10). pending is the trust
    # chosen for a device whose key is not in yet (untrusted), "" for none;
    # new_fingerprint is the key a device claims since its key changed
    # (KeyChanged), profiles what it speaks that we do (listed now, or
    # proven), label its :2 list's when it verifies, downgrade whether the
    # downgrade rule holds it back. For a
    # room, the rows of every member's devices, each naming its member in
    # `jid`.
    method trust_list {args} {
        if {![$omemo IdentityLoaded]} { return [list] }
        set jid [dict get $args -jid]
        if {[$omemo IsRoom $jid]} {
            set out [list]
            foreach m [$omemo RoomMembers [roomOf $jid]] {
                lappend out {*}[$self TrustRows $m]
            }
            return $out
        }
        $self TrustRows $jid
    }

    # trust_list's rows of one JID, no room's.
    method TrustRows {jid} {
        set megolm [$self MayBindMegolm $jid]
        set own [expr {[jid bare $jid] eq [$omemo AccountJid]}]
        lmap row [$omemo Devices $jid] {
            set extra [$omemo ResourceOf [dict get $row device] $jid]
            dict create {*}$extra jid $jid \
                device          [dict get $row device] \
                trust           [dict get $row trust] \
                pending         [dict get $row pending] \
                active          [dict get $row active] \
                fingerprint     [dict get $row fingerprint] \
                new_fingerprint [dict get $row new_fingerprint] \
                label           [$omemo device_label -jid $jid -device [dict get $row device]] \
                profiles        [lmap p $::xmpp::client::omemo::PROFILES {
                    if {$p ni [concat [dict get $row listed] [dict get $row proven]]} continue
                    set p
                }] \
                downgrade       [expr {"legacy" in [dict get $row listed]
                    && [$omemo Downgraded $jid [dict get $row device]]}] \
                first_seen      [dict get $row first_seen] \
                last_active     [dict get $row last_active] \
                verified        [expr {[dict get $row trust] eq "trusted"
                    && [$self Verified $jid [dict get $row device] [dict get $row fingerprint]]}] \
                megolm_device   [if {$megolm} {$self MegolmDeviceOf $jid [dict get $row device]}] \
                {*}[if {$own} {list compared [$omemo OwnCompared [dict get $row device]]}]
        }
    }

    # Whether a device of $jid can have one bound at all (matrix.tcl), asked
    # once for all of them.
    method MayBindMegolm {jid} {
        $client ask of bindsDevices $jid
    }

    # The Megolm device bound to OMEMO device $dev of $jid (megolm/0's
    # binding, matrix.tcl), "" for none.
    method MegolmDeviceOf {jid dev} {
        $client ask of boundDevice $jid $dev
    }

    # find_key -fingerprint F: the trust_list rows, of any JID, whose key is
    # F (case, spaces and colons ignored). A room's private message is read
    # with the occupant's real JID's sessions (RoomSender), so its sender_fp
    # is a key of that JID's list, which a host showing the room/nick chat
    # cannot name; this names it. Our own other devices are among them,
    # this device is not (trust_list leaves it out). A room's JID is never a key's owner: a
    # row pinned under one by an older version is left out.
    method find_key {args} {
        if {![$omemo IdentityLoaded]} { return [list] }
        set fp [string tolower [string map {" " "" ":" ""} [dict get $args -fingerprint]]]
        if {$fp eq ""} { return [list] }
        set out [list]
        foreach jid [$omemo JidsOfKey $fp] {
            if {[$omemo IsRoom $jid]} continue
            foreach row [$self trust_list -jid $jid] {
                if {[dict get $row fingerprint] eq $fp} { lappend out $row }
            }
        }
        return $out
    }

    # blind_trust: the setting omemo.blind_trust, on unless switched off.
    method blind_trust {args} {
        set v [$omemo Setting omemo.blind_trust]
        expr {$v eq "" || [string is true -strict $v]}
    }

    method set_blind_trust {args} {
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        $client setting set -key omemo.blind_trust -value $v
        $client emit omemo <BlindTrust> -value $v
        # Blind trust decides which undecided keys hold a room's send up.
        foreach room [$omemo OurRooms] { $omemo EmitRoomStatus $room }
        return $v
    }

    # trust -jid J -device D -state S ?-blind 1? ?-fingerprint F?: undecided, trusted and
    # untrusted move freely; compromised is the module's to set, and only
    # accept_identity leaves it. {OMEMO TRUST_TRANSITION} for a move not
    # allowed (this device's own trust included), {OMEMO TRUST_NO_DEVICE} for
    # a device never seen, {OMEMO TRUST_NO_KEY} for trusting a device whose
    # key is not in yet. F is the fingerprint the user was shown (issue
    # #154): while blind trust decides, an undecided device's key is replaced
    # without asking (AutoAcceptKey), and the word would go to a key never
    # seen. When the device's key is another by now, for whatever state S,
    # {OMEMO FINGERPRINT_MISMATCH} and nothing changes.
    # -blind 1, with trusted alone, is the new-device prompt's "trust blind":
    # trusted but not verified (the row's `blind`, nothing in omemo_verified),
    # so it does not end blind trust for the JID's other devices. It syncs to
    # our other devices as `blind` (RecordDecision), or as a verification
    # taken back when it was one.
    # A device of the account's own is trusted only through a comparison
    # (since 1.4.0, the owner's second ruling of 2026-12-12): -state
    # trusted, with -blind or without, is refused for one with
    # {OMEMO OWN_VERIFY} and nothing changes; verify start is the way.
    # untrusted and undecided stay (decline, a trust taken back). The
    # paths that compare a key or carry a comparison made elsewhere call
    # SetTrust, which the wire cannot reach: verify/0 (verify.tcl),
    # apply_trust_uri (a scanned code), the device link (link.tcl),
    # MegolmVerified; a synced decision or a trust message writes its row
    # itself (TryDecision, AtmKeyDecision).
    method trust {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set peerJid [dict get $args -jid]
        if {[dict get $args -state] eq "trusted" && $accountJid ne ""
                && ![catch {jid norm [jid bare $peerJid]} bare] && $bare eq $accountJid
                && !([$omemo IdentityLoaded] && [dict get $args -device] == $Device)} {
            return -code error -errorcode {OMEMO OWN_VERIFY} \
                "OWN_VERIFY: a device of this account is trusted only by comparing keys: use verify start -device [dict get $args -device]"
        }
        $self SetTrust {*}$args
    }

    # The -fingerprint of trust's and accept_identity's arguments, as a
    # row's key is written; "" when none was given.
    proc ShownKey {argv} {
        string tolower [regsub -all {[\s:]} [dict getdef $argv -fingerprint ""] ""]
    }

    # Their error for a device whose key is not the one shown.
    proc AnotherKey {jid dev verb} {
        return -level 2 -code error -errorcode {OMEMO FINGERPRINT_MISMATCH} \
            "$jid/$dev now $verb another key than the one shown"
    }

    # trust's work, for the callers that compared a key (above); the same
    # arguments and errors.
    method SetTrust {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set peerJid  [dict get $args -jid]
        set peerDev  [dict get $args -device]
        set newState [dict get $args -state]
        set blind    [string is true -strict [dict getdef $args -blind 0]]
        if {$newState ni {undecided trusted untrusted compromised}} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "unknown trust state: $newState"
        }
        if {$blind && $newState ne "trusted"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "-blind 1 goes with -state trusted alone"
        }
        if {$newState eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "compromised is system-set only"
        }
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                "no trust row for $peerJid/$peerDev"
        }
        if {[jid bare $peerJid] eq $accountJid && $peerDev == $Device} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "this device's own trust is not settable"
        }
        set shown [ShownKey $args]
        set row [$omemo Row $peerJid $peerDev]
        if {$row eq ""} {
            # Listed but its key not in yet (a device just logged in). A
            # refusal is kept with the device (pending/, trust_list's
            # `pending`) and becomes its trust when the key first comes, by
            # whatever path (NewRowTrust); its bundle is fetched meanwhile.
            # Trust is refused: the user would be trusting a key they were
            # never shown. undecided takes a refusal back.
            set ps [$omemo ListedProfiles $peerJid $peerDev]
            if {![llength $ps] && [$omemo PendingChoice $peerJid $peerDev] eq ""} {
                return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                    "no trust row for $peerJid/$peerDev"
            }
            if {$shown ne ""} { AnotherKey $peerJid $peerDev has }
            if {$newState eq "trusted"} {
                return -code error -errorcode {OMEMO TRUST_NO_KEY} \
                    "$peerJid/$peerDev: its key is not in yet, and an unseen key cannot be trusted"
            }
            set before [$omemo PendingChoice $peerJid $peerDev]
            set after [expr {$newState eq "untrusted" ? "untrusted" : ""}]
            if {$after ne $before} {
                $omemo ChoosePending $peerJid $peerDev $after
                $omemo EmitTrustList $peerJid
            }
            if {$after ne ""} {
                foreach p $ps { $omemo FetchBundle $peerJid $peerDev $p "" 1 }
            }
            return
        }
        set current [dict get $row trust]
        if {$current eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} "compromised is sticky"
        }
        if {$shown ne "" && $shown ne [dict get $row key]} { AnotherKey $peerJid $peerDev has }
        set new [dict remove [dict replace $row trust $newState] kept]
        if {$blind} { dict set new blind 1 } else { dict unset new blind }
        set moved [expr {[TrustLevel $new] ne [TrustLevel $row]}]
        # Our own device compared now, whose trust may have been a tap until
        # then: a new decision, and the host and the Matrix device bound to it
        # hear of it as of one.
        set again [expr {!$moved && [TrustLevel $new] eq "verified" && [jid bare $peerJid] eq $accountJid
            && ![$omemo OwnCompared $peerDev]}]
        set wasVerified [expr {[TrustLevel $row] eq "verified"}]
        $self TrustSet $peerJid $peerDev $row $new $newState $blind [expr {$moved || $again}] $wasVerified $again
    }

    # What follows from the user's word on a device, $row its row before and
    # $new the one it has now: the ORDER, written here alone. The row and
    # its verified mark, the entry for our other devices, the trust message
    # on the wire, then the host.
    method TrustSet {peerJid peerDev row new newState blind moved wasVerified {again 0}} {
        set current [dict get $row trust]
        $omemo PutRow $peerJid $peerDev $new
        $self NoteVerified $peerJid $peerDev [expr {$blind ? "blind" : $newState}]
        # The user's word syncs to our other devices. A blind trust that
        # takes back a verification (here, or the one the list holds) goes as
        # `undecided` marked blind (TakeBackBlind); any other as `blind`,
        # trusted there too but never verified. Blind trust the setting
        # gives on its own never comes through here and is never synced:
        # each device derives it itself.
        if {!$blind} {
            $omemo RecordDecision $peerJid $peerDev $newState $moved
        } elseif {$wasVerified || [$omemo DecidedTrusted $peerJid $peerDev]} {
            $omemo RecordDecision $peerJid $peerDev undecided $moved 1
        } elseif {$moved || ![$omemo DecidedTakeBack $peerJid $peerDev]} {
            # A take-back kept for this key already says trusted blind.
            $omemo RecordDecision $peerJid $peerDev blind $moved
        }
        # XEP-0450: and goes out as trust messages when auto trust is on.
        if {!$blind} { $omemo AtmDecided $peerJid $peerDev $newState }
        if {$current eq $newState && !$again} {
            if {$new ne $row} { $omemo EmitTrustList $peerJid }
            return
        }
        $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $newState
        $omemo EmitTrustList $peerJid
    }

    # Whether the user trusted this key themselves rather than blindly: the
    # fingerprint they trusted is kept, so a key changed since is not
    # verified.
    method Verified {jid dev fp} {
        if {$fp eq ""} { return 0 }
        if {[catch {$omemo Text $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev"} v]} {
            return 0
        }
        return [expr {$v eq $fp}]
    }

    # What this device holds of $jid's devices that a signature of theirs is
    # judged by: {DEVICE {TRUST FINGERPRINT} ...}, and under "" whether blind
    # trust is on and whether one is verified, which judge the undecided ones.
    method TrustsOf {jid} {
        if {![$omemo IdentityLoaded]} { return {} }
        set out [dict create "" [list [$self blind_trust] [$self HasVerified $jid]]]
        dict for {dev row} [$omemo RowsOf $jid] {
            dict set out $dev [list [dict getdef $row trust ""] [$omemo Fingerprint $jid $dev]]
        }
        return $out
    }

    # Whether trust_list has a `verified` row for $jid, without making the
    # list: the seal rule asks it for every signer of every sealed item, and
    # a list is a signature check a device (an account of forty devices spent
    # most of a sign-in there).
    method HasVerified {jid} {
        if {![$omemo IdentityLoaded]} { return 0 }
        dict for {dev row} [$omemo RowsOf $jid] {
            if {[dict getdef $row trust ""] eq "trusted"
                    && [$self Verified $jid $dev [$omemo Fingerprint $jid $dev]]} { return 1 }
        }
        return 0
    }

    # The user's own choice for a device: trusted keeps its key as verified,
    # anything else forgets it.
    method NoteVerified {jid dev state} {
        set fp [if {$state eq "trusted"} {$omemo Fingerprint $jid $dev}]
        catch {$omemo PutText $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" $fp}
    }

    # accept_identity -jid J -device D ?-fingerprint F?: the user checked the
    # new key. The device starts over pinned to the key it claims at once,
    # rather than at its next bundle, so no third key can slip in. F is the
    # fingerprint the user was shown: when the device claims another since,
    # {OMEMO FINGERPRINT_MISMATCH} and nothing changes. It starts over
    # undecided, or untrusted if it was: a new key does not undo a refusal.
    # A device of the account's own is refused with {OMEMO OWN_VERIFY}
    # (since 1.4.0): its new key is looked at in the verify window, whose
    # start re-pins it (AcceptOwnKey).
    method accept_identity {args} {
        set accountJid [$omemo AccountJid]
        set peerJid [dict get $args -jid]
        set peerDev [dict get $args -device]
        if {$accountJid ne "" && ![catch {jid norm [jid bare $peerJid]} bare] && $bare eq $accountJid} {
            return -code error -errorcode {OMEMO OWN_VERIFY} \
                "OWN_VERIFY: a new key of a device of this account is taken only by comparing it: use verify start -device $peerDev"
        }
        set row [$omemo Row $peerJid $peerDev]
        if {$row eq "" || [dict getdef $row new_key ""] eq ""} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "$peerJid/$peerDev has no new key to accept"
        }
        set newKey [dict get $row new_key]
        set shown [ShownKey $args]
        if {$shown ne "" && $shown ne $newKey} { AnotherKey $peerJid $peerDev claims }
        $self AcceptKey $peerJid $peerDev $newKey
        $omemo RecordDecision $peerJid $peerDev accepted
    }

    # The device's old key's sessions and bundles go under both profiles, and
    # it starts over pinned to $newKey, undecided or untrusted as it was; what
    # it proved to speak and when it was active stay. A device of our own
    # account too (here by verify start, AcceptOwnKey, or on a device of
    # ours whose `accepted` TryDecision applies): it is trusted again only
    # through a comparison.
    method AcceptKey {peerJid peerDev newKey} {
        set row [$omemo Row $peerJid $peerDev]
        set before [dict get $row trust]
        set trust [expr {$before eq "untrusted" ? "untrusted" : "undecided"}]
        foreach q {legacy v2} { $omemo ForgetDevice $peerJid $peerDev $q }
        $omemo PutRow $peerJid $peerDev [dict remove [dict replace $row key $newKey trust $trust new_key ""] key_v2 blind]
        $self NoteVerified $peerJid $peerDev $trust
        if {$trust ne $before} {
            $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $trust
        }
        $omemo EmitTrustList $peerJid
    }

    # verify start on our own device $dev whose key changed (compromised,
    # or a new key claimed): pressing Verify is the user's word that the
    # claimed key is the one to compare, so it is pinned now, the device
    # left undecided (untrusted stays) for the window to decide. 1 when a
    # key was pinned, 0 when none was claimed.
    method AcceptOwnKey {dev} {
        set accountJid [$omemo AccountJid]
        set row [$omemo Row $accountJid $dev]
        if {$row eq "" || [dict getdef $row new_key ""] eq ""} { return 0 }
        jlog inform "OMEMO $accountJid/$dev: the new key claimed pinned for a verification"
        $self AcceptKey $accountJid $dev [dict get $row new_key]
        return 1
    }
    # A new row's device that no list names yet: told of once one does.
    method unannounced {jid dev} { dict set Unannounced $jid $dev 1 }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_trust { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
