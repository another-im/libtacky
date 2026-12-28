if 0 {
    tacky_omemo_devices - the devices we know, their keys and our sessions
    with them: the OMEMO module's part `devices`.

    A device's row (module omemo, device/JID/DEVICE) holds the key it was
    first seen with, the trust in it, a key it claims since, and when it was
    seen and heard. SetRow alone writes it, and the index of the rows by
    key; PutRow stores it as well. A session is the ratchet's, cached here
    and stored as it moves; what one commit holds is handed over as ops
    (RowOps, SessionOps, PendingOps).

    The checks it keeps: the first key pins the device, and another one is
    recorded beside it, never over it (KeyChanged, ClaimedKey), but where
    blind trust alone decides (MayAutoAccept); whether a key is pinned for
    another JID (KeyPinnedElsewhere); who may be encrypted to (Usable):
    blind trust ends at the first verification, and a guest counts as one
    only in the channel that says so (IsGuestIn).

    All of it is of the identity and outlives a connection.
}

tacky::type tacky_omemo_devices {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # {jid device profile} -> the session, as read from the store or made this
    # run: the store's row is the session, this its cache.
    variable Sessions {}
    # {jid device profile} -> 1: no row in the store either, as last read
    # (Session): a list's warm-up asks for every listed device. A session
    # row is only made from Sessions (SetSession takes the key out), or
    # moved by LoadDevices, or put back by a rollback, which empty it. At
    # most NO_SESSION_MAX, the oldest going first: an incoming message
    # names its sender's device, so any sender could grow it.
    variable NoSession {}
    # jid -> device -> its row (the device/ rows), read with the identity and
    # written through.
    variable Devs {}
    # pin -> bare JID -> device -> 1: the rows by their key (SetRow keeps it)
    variable PinnedAt {}

    # device -> {resource R at SECS}: our own other devices' last resource
    # (NoteResource, the resource/ rows), read with the device rows.
    variable OwnResources {}
    # {jid device} -> {resource R at SECS}: the same for a peer's devices
    # (the resource/<jid>/<dev> rows).
    variable PeerResources {}

    # {jid device} -> the trust the user chose for a device whose key was not
    # in yet (trust: untrusted alone), the pending/ rows as loaded
    # (LoadDevices); the device row's trust once its key comes (NewRowTrust).
    variable PendingTrust {}

    method FreeSessions {} {
        dict for {key sess} $Sessions { catch {tacky::omemo::ratchet session free $sess} }
        set Sessions {}
        set NoSession {}
    }

    # Sessions, each JID DEV P, or their rows deleted when they are gone. A
    # send to a room hands hundreds at once.
    method SessionOps {args} {
        if {[llength $args] % 3} { error "sessions to store are JID DEV P each, not: $args" }
        set m $::xmpp::client::omemo::MODULE
        lmap {jid dev p} $args {
            set sess [dict getdef $Sessions [list $jid $dev $p] ""]
            if {$sess eq ""} {
                ::tacky::core::storage::op_module_delete $accountId $m session/$p/$jid/$dev
            } else {
                ::tacky::core::storage::op_module_put $accountId $m session/$p/$jid/$dev \
                    [tacky::omemo::ratchet session to_bytes $sess]
            }
        }
    }

    # A device's row, or its deletion. One written takes the place of the
    # choice made before the device's key was in, whose row goes in the same
    # commit (NewRowTrust read it) and which leaves memory once that held.
    method RowOps {jid dev} {
        $omemo Changed
        set row [$self Row $jid $dev]
        set ops [list [$omemo StoreOp device/$jid/$dev $row 1]]
        if {$row ne "" && [dict exists $PendingTrust [list $jid $dev]]} {
            lappend ops [$omemo StoreOp pending/$jid/$dev ""]
        }
        return $ops
    }
    method RowsCommitted {rows} {
        foreach {jid dev} $rows {
            if {[$self Row $jid $dev] ne ""} { dict unset PendingTrust [list $jid $dev] }
        }
    }

    # The trust the user chose for a device whose key is not in yet
    # (untrusted), "" for none; STATE chosen, or taken back with "", unless
    # the store refuses.
    method PendingChoice {jid dev} { dict getdef $PendingTrust [list $jid $dev] "" }
    method ChoosePending {jid dev state} {
        set k [list $jid $dev]
        set saved $PendingTrust
        if {$state eq ""} { dict unset PendingTrust $k } else { dict set PendingTrust $k $state }
        if {[catch {$omemo Commit [$self PendingOps $jid $dev]} err opts]} {
            set PendingTrust $saved
            return -options $opts $err
        }
    }

    # The choice made before the device's key was in.
    method PendingOps {jid dev} {
        list [$omemo StoreOp pending/$jid/$dev [dict getdef $PendingTrust [list $jid $dev] ""] 1]
    }

    method ReadDevices {} {
        set Devs {}
        set PinnedAt {}
        $omemo Changed
        set NoSession {}
        # Rows an older build keyed by a wire spelling (with its case) are
        # merged under the prepared JID once: the row
        # there, or the older of the two when both exist, keeps the pin,
        # and the other's key is recorded as the device's new_key when it
        # differs, so the user sees the change rather than a second
        # identity. The session rows under the old spelling go with them.
        set moved {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE device/] {
            if {![regexp {^device/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set row [encoding convertfrom utf-8 $value]
            if {[catch {dict get $row trust}]} continue
            if {[catch {jid norm $jid} norm] || $norm eq $jid} {
                if {[dict exists $Devs $jid $dev]} {
                    set row [$omemo MergedRow [dict get $Devs $jid $dev] $row]
                }
                $self SetRow $jid $dev $row
                continue
            }
            lappend moved [list $jid $norm $dev]
            if {[dict exists $Devs $norm $dev]} {
                set row [$omemo MergedRow [dict get $Devs $norm $dev] $row]
            }
            $self SetRow $norm $dev $row
        }
        if {[llength $moved]} { $omemo MigrateSpellings $moved }
        set OwnResources {}
        set PeerResources {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE resource/] {
            if {[regexp {^resource/([0-9]+)$} $key -> dev]} {
                set jid ""
            } elseif {![regexp {^resource/(.+)/([0-9]+)$} $key -> jid dev]} {
                continue
            }
            set v [encoding convertfrom utf-8 $value]
            if {[catch {dict get $v resource}] || [catch {dict get $v at}]} continue
            if {$jid eq ""} {
                dict set OwnResources $dev $v
            } else {
                dict set PeerResources [list $jid $dev] $v
            }
        }
        set PendingTrust {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE pending/] {
            if {![regexp {^pending/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set state [encoding convertfrom utf-8 $value]
            if {$state ne "untrusted" || [dict exists $Devs $jid $dev]} continue
            dict set PendingTrust [list $jid $dev] $state
        }
    }

    # A device's row ("" for none), and a change of it, written through.
    method Row {jid dev} { dict getdef $Devs $jid $dev {} }
    method PutRow {jid dev row} {
        $self SetRow $jid $dev $row
        $omemo Commit [$self RowOps $jid $dev] [list $jid $dev]
    }

    # The row in memory alone, "" for gone: the one writer of Devs and of
    # its index PinnedAt. For a caller that commits the row together with
    # what goes with it, and sets the old one back when the store refuses.
    method SetRow {jid dev row} {
        set was [dict getdef $Devs $jid $dev key ""]
        if {$row ne ""} {
            dict set Devs $jid $dev $row
        } elseif {[dict exists $Devs $jid $dev]} {
            dict unset Devs $jid $dev
        }
        set key [dict getdef $row key ""]
        if {$key eq $was} return
        if {$was ne ""} {
            dict unset PinnedAt $was $jid $dev
            if {![dict size [dict get $PinnedAt $was $jid]]} { dict unset PinnedAt $was $jid }
            if {![dict size [dict get $PinnedAt $was]]} { dict unset PinnedAt $was }
        }
        if {$key ne ""} { dict set PinnedAt $key $jid $dev 1 }
    }

    # The bare JIDs with a device whose pin is $key, in the rows' order.
    method JidsOfKey {key} {
        set jids [dict keys [dict getdef $PinnedAt $key {}]]
        if {[llength $jids] < 2} { return $jids }
        lmap jid [dict keys $Devs] { if {$jid ni $jids} continue; set jid }
    }

    method RowsOf {jid} { dict getdef $Devs $jid {} }
    method KnownJids {} { dict keys $Devs }
    method AllRows {} { return $Devs }

    # The fingerprint a device is shown by: the hex of its pinned key; ours
    # for this device; "" while no key has been seen.
    method Fingerprint {jid dev} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[$omemo IdentityLoaded] && $jid eq $accountJid && $dev == $Device} { return [$omemo own_fingerprint] }
        dict getdef [$self Row $jid $dev] key ""
    }

    # Every device of $jid known here, a row's, or a listed one's or one with
    # a choice pending whose key is not in yet, as
    #   {device trust pending active fingerprint new_fingerprint proven listed
    #    first_seen last_active}
    # active: on a list as last fetched; listed: the profiles it is on now;
    # proven: those it showed it speaks; pending: the trust chosen for it
    # before its key came (NewRowTrust), "" for none.
    method Devices {jid} {
        set rows [$self RowsOf $jid]
        set listed {}
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach dev [$omemo ListOf $jid $p] { dict lappend listed $dev $p }
        }
        set pending {}
        dict for {k state} $PendingTrust {
            if {[lindex $k 0] eq $jid} { dict set pending [lindex $k 1] $state }
        }
        lmap dev [dict keys [dict merge $rows $listed $pending]] {
            set row [dict getdef $rows $dev {}]
            dict create device $dev trust [dict getdef $row trust undecided] \
                pending [expr {$row eq "" ? [dict getdef $pending $dev ""] : ""}] \
                active [dict exists $listed $dev] fingerprint [$self Fingerprint $jid $dev] \
                new_fingerprint [dict getdef $row new_key ""] proven [dict getdef $row proven {}] \
                listed [dict getdef $listed $dev {}] first_seen [dict getdef $row first_seen 0] \
                last_active [dict getdef $row last_active 0]
        }
    }

    # Stamp $now as the first sighting of each row of $jid without one, so no
    # device is judged by its age on data we do not have (PruneIdleOwn).
    method NoteSeen {jid now} {
        set ops {}
        set rows {}
        dict for {dev row} [$self RowsOf $jid] {
            if {[dict get $row first_seen]} continue
            $self SetRow $jid $dev [dict replace $row first_seen $now]
            lappend ops {*}[$self RowOps $jid $dev]
            lappend rows $jid $dev
        }
        if {[llength $ops]} { $omemo Commit $ops $rows }
    }

    # Blind Trust Before Verification in one predicate: once the user verified
    # a device of a peer, the rest are not trusted on sight. $blind: the
    # setting, when the caller read it already. $room: the room a send or
    # a status is for, "" for anything else (a chat, a sender's check).
    # $guest: IsGuestIn's answer for $jid there, which is the member's and
    # not a device's, when the caller asked already.
    method Usable {jid dev verified {blind ""} {room ""} {guest ""}} {
        switch -- [$self trustOf $jid $dev] {
            trusted { return 1 }
            untrusted - compromised { return 0 }
        }
        # A guest's device in the MUX room that marked them (IsGuestIn) is
        # always new and never verified: encrypted to there as it is,
        # whatever blind trust says, so a guest never holds a channel up
        # (the OM round's G2). Only there: in a chat with them, a sender's
        # check or another room their devices are weighed as anyone's.
        if {$room ne "" && ($guest eq "" ? [$self IsGuestIn $room $jid $verified] : $guest)} { return 1 }
        if {$blind eq ""} { set blind [$omemo blind_trust] }
        expr {$blind && !$verified}
    }

    # Whether $room, a MUX room or channel we are in, marked $jid a guest
    # (muc IsGuest). A JID with a device the user verified is no guest: the
    # mark does not speak for their other devices. $verified: AnyVerified,
    # when the caller read it already.
    method IsGuestIn {room jid {verified ""}} {
        set accountJid [$omemo AccountJid]
        if {$jid eq "" || $jid eq $accountJid || $room eq ""} { return 0 }
        if {[catch {$client muc IsGuest $room $jid} g] || !$g} { return 0 }
        if {$verified eq ""} { set verified [$self AnyVerified $jid] }
        expr {!$verified}
    }

    # Whether a new device of $jid goes unannounced (DeviceWaits): a guest
    # of a MUX channel we hold (muc IsGuestInSomeRoom) who is no roster
    # contact of ours, under any subscription, and has no device the user
    # verified. A big channel's guests come and go, each with a fresh
    # device; a contact's prompt is never silenced by a room's mark. Whom a
    # send reaches and a sender's trust do not read this (IsGuestIn).
    method QuietGuest {jid} {
        set accountJid [$omemo AccountJid]
        if {$jid eq "" || $jid eq $accountJid} { return 0 }
        if {[catch {jid norm [jid bare $jid]} bare]} { return 0 }
        if {[catch {$client muc IsGuestInSomeRoom $bare} g] || !$g} { return 0 }
        if {[catch {$client roster itemOf $bare} item] || $item ne ""} { return 0 }
        expr {![$self AnyVerified $bare]}
    }

    # Whether the user verified a device of $jid: one trusted blind does not
    # count.
    method AnyVerified {jid} {
        dict for {dev row} [$self RowsOf $jid] {
            if {[dict get $row trust] eq "trusted" && ![dict getdef $row blind 0]} { return 1 }
        }
        return 0
    }

    # The session with a device under $p, from memory or the store; "" for
    # none. One that does not load is none, and the next message heals it.
    method Session {jid dev {p legacy}} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key]} { return [dict get $Sessions $key] }
        if {![$omemo IdentityLoaded] || [dict exists $NoSession $key]} { return "" }
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE session/$p/$jid/$dev]
        if {$bytes eq ""} {
            dict set NoSession $key 1
            if {[dict size $NoSession] > $::xmpp::client::omemo::NO_SESSION_MAX} {
                dict for {old _} $NoSession break
                dict unset NoSession $old
            }
            return ""
        }
        if {[catch {tacky::omemo::ratchet session from_bytes $bytes} sess]} {
            jlog warn "OMEMO $p session with $jid/$dev does not load ($sess); taken as none"
            return ""
        }
        dict set Sessions $key $sess
        return $sess
    }

    # $sess as the session with a device under $p ("" for none), the one it
    # replaces freed; saving is the caller's.
    method SetSession {jid dev sess p} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key] && [dict get $Sessions $key] ne $sess} {
            tacky::omemo::ratchet session free [dict get $Sessions $key]
        }
        dict unset NoSession $key
        if {$sess eq "" || ![dict exists $Sessions $key]} { $omemo Changed }
        if {$sess eq ""} { dict unset Sessions $key } else { dict set Sessions $key $sess }
    }

    # A session from a device's bundle, in place of the one there is (how a
    # heal re-keys where there is none, or one under another identity); a
    # bundle the ratchet refuses raises and leaves the old one.
    method StartSession {jid dev bundle} {
        set p [dict get $bundle profile]
        set sess [tacky::omemo::ratchet session initiate [$omemo RatchetStore] {*}[BundleOpts $bundle] \
            {*}[popt $p]]
        $self SetSession $jid $dev $sess $p
        $omemo Commit [$self SessionOps $jid $dev $p]
        return $sess
    }

    # The session $sess with a device started over from its bundle in place,
    # the state it had kept as the ratchet's previous one (Rekey says why),
    # and saved: 1. 0, with nothing changed, when the bundle's identity is
    # not the session's; a bundle the ratchet refuses otherwise raises, as
    # for StartSession.
    method RestartSession {jid dev sess bundle} {
        set p [dict get $bundle profile]
        try {
            tacky::omemo::ratchet session restart $sess [$omemo RatchetStore] {*}[BundleOpts $bundle]
        } trap {TACKY tacky::omemo -7 IDENTITY} {} {
            return 0
        }
        $omemo Commit [$self SessionOps $jid $dev $p]
        return 1
    }

    # A bundle as the ratchet's initiate and restart take it: -identity,
    # -signed_prekey, and -prekey one of its one-time pre-keys taken at
    # random, not the first: every client taking the first would drain one
    # key and share the rest.
    proc BundleOpts {bundle} {
        set spk [dict create id [dict get $bundle signed_pre_key_id] \
            key [raw [dict get $bundle signed_pre_key]] \
            signature [dict get $bundle signature]]
        set opts [list -identity [raw [dict get $bundle identity_key]] -signed_prekey $spk]
        set pks [dict get $bundle prekeys]
        if {[llength $pks]} {
            binary scan [tacky::crypto::random 4] Iu r
            set pk [lindex $pks [expr {$r % [llength $pks]}]]
            lappend opts -prekey [dict create id [dict get $pk id] key [raw [dict get $pk key]]]
        }
        return $opts
    }

    # The session with ourselves under $p: this device is a recipient of every
    # message, so a note to oneself from an account with no other device is
    # sealed like any other. No one-time pre-key: nothing reads our own
    # messages back (our own sid is taken as an echo).
    method SelfSession {p} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set sess [$self Session $accountJid $Device $p]
        if {$sess ne ""} { return $sess }
        return [$self StartSession $accountJid $Device [dict replace [$omemo OwnBundle $p] prekeys {}]]
    }

    # The trust a device row made now for $jid/$dev starts with, chosen by
    # the user before its key was in (trust), "" for none: every path that
    # first records a device's key (SetBundle for a bundle, Unwrap for a key
    # exchange) makes its row with it, and the row's write retires the
    # pending/ row (Save). Only a refusal waits for a key: a key the user was
    # never shown is not one they verified.
    method NewRowTrust {jid dev} {
        dict getdef $PendingTrust [list $jid $dev] ""
    }

    # Whether identity key $key (pinOf) is pinned for a device of a bare
    # JID other than $jid. $key is one the ratchet read, never empty: a row
    # with no key yet is under none in the index.
    method KeyPinnedElsewhere {jid key} {
        foreach j [$self JidsOfKey $key] { if {$j ne $jid} { return 1 } }
        return 0
    }

    # The last resource of a device forgotten.
    method DropResource {jid dev} {
        set accountJid [$omemo AccountJid]
        if {$jid eq $accountJid && [dict exists $OwnResources $dev]} {
            dict unset OwnResources $dev
            catch {$omemo DeleteRows $::xmpp::client::omemo::MODULE [list resource/$dev]}
        } elseif {[dict exists $PeerResources [list $jid $dev]]} {
            dict unset PeerResources [list $jid $dev]
            catch {$omemo DeleteRows $::xmpp::client::omemo::MODULE [list resource/$jid/$dev]}
        }
    }

    # A message from $from (a full JID) under the OMEMO device $sid, sent at
    # $when (0 for now). Ours: a sent carbon, a copy from another resource,
    # the archive's. A peer's (since 1.3.10): a 1:1 message of theirs, live,
    # carbon-copied or archived, never a room's (its from is the room's). The
    # device's resource as last seen, so a host can tell which session is
    # which device and name a device by its client (presence caps). Display
    # only, never a trust input: any resource of an account may put any sid
    # in a header, so it is noted only once the message opened under that
    # device's session (DispatchDecrypt, decryptForwarded) and only for a
    # device on one of that account's lists (a peer's: or with a row here,
    # which an opened message makes), never one a stanza made up.
    # The newest sighting wins (an older archived copy moves nothing); the
    # row is written when the resource changes or the time by ACTIVE_STEP.
    method NoteResource {from sid when} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[catch {jid resource $from} res] || $res eq "" || ![isDeviceId $sid]} return
        if {[catch {jid norm [jid bare $from]} jid] || $jid eq ""} return
        set sid [expr {$sid + 0}]
        set own [expr {$jid eq $accountJid}]
        if {$own && $sid == $Device} return
        set listed 0
        foreach p {legacy v2} {
            if {$sid in [$omemo ListOf $jid $p]} { set listed 1 }
        }
        # A peer's device whose message opened has its row (last_active),
        # its list perhaps not read yet: the first message of a session
        # comes before it.
        if {!$own && [$self Row $jid $sid] ne ""} { set listed 1 }
        if {!$listed} return
        set now [tacky::clock seconds]
        if {$when <= 0 || $when > $now} { set when $now }
        set old [expr {$own ? [dict getdef $OwnResources $sid {}]
            : [dict getdef $PeerResources [list $jid $sid] {}]}]
        if {$old ne ""} {
            set at [dict get $old at]
            if {$when < $at} return
            if {[dict get $old resource] eq $res
                    && $when - $at < $::xmpp::client::omemo::ACTIVE_STEP} return
        }
        set v [dict create resource $res at $when]
        if {$own} {
            dict set OwnResources $sid $v
            set row resource/$sid
        } else {
            dict set PeerResources [list $jid $sid] $v
            set row resource/$jid/$sid
        }
        if {[catch {$omemo PutText $::xmpp::client::omemo::MODULE $row $v} err]} {
            jlog warn "OMEMO: device $sid's resource not stored: $err"
        }
    }

    # Our other device last seen sending from $resource, 0 for none.
    method deviceAt {resource} {
        set best 0
        set seen -1
        dict for {dev v} $OwnResources {
            if {[dict get $v resource] ne $resource || [dict get $v at] <= $seen} continue
            set best $dev
            set seen [dict get $v at]
        }
        return $best
    }

    # The resource fields of device $dev of $jid, our own by default
    # (trust_list, own_devices): this device's bound resource now, another's
    # as last seen.
    method ResourceOf {dev {jid ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$jid ne "" && $jid ne $accountJid} {
            set v [dict getdef $PeerResources [list $jid $dev] {}]
        } elseif {[$omemo IdentityLoaded] && $dev == $Device} {
            set res ""
            catch {set res [jid resource [$client cget -jid]]}
            return [list resource $res resource_seen [expr {$res eq "" ? 0 : [tacky::clock seconds]}]]
        } else {
            set v [dict getdef $OwnResources $dev {}]
        }
        if {$v eq ""} { return [list resource "" resource_seen 0] }
        list resource [dict get $v resource] resource_seen [dict get $v at]
    }

    # A device of $jid claims $key, not its pin, while blind trust still
    # decides for $jid (on, no device of $jid verified): taken, as
    # Conversations does. A device the user never looked at (undecided,
    # trusted blind, or compromised by an earlier change) is no more to be
    # believed under its old key than a new device id, which blind trust takes
    # on sight; stopping at the change left every reinstall of a peer's client
    # compromised for good. As accept_identity does, the old key's sessions
    # and bundles go and the device starts over undecided under $key. Refused
    # (0) once the user verified a device of $jid, and for a device the user
    # checked or refused; KeyChanged keeps those. 1 when taken.
    # AutoAcceptKey as Unwrap asks it: never for our own JID, whose devices'
    # keys come from our own device list and bundles only (a message from
    # "our own device" is whoever can put one
    # before us); $keep, the session Unwrap is reading under $p, is held out
    # of ForgetDevice's reach and put back.
    method MayAutoAccept {jid dev key {keep ""} {p ""}} {
        set accountJid [$omemo AccountJid]
        if {$jid eq $accountJid} { return 0 }
        if {$keep eq ""} { return [$self AutoAcceptKey $jid $dev $key] }
        dict unset Sessions [list $jid $dev $p]
        set taken [$self AutoAcceptKey $jid $dev $key]
        dict set Sessions [list $jid $dev $p] $keep
        return $taken
    }

    method AutoAcceptKey {jid dev key} {
        if {![$omemo blind_trust] || [$self AnyVerified $jid]} { return 0 }
        set row [$self Row $jid $dev]
        if {$row eq ""} { return 0 }
        set before [dict get $row trust]
        if {$before eq "untrusted" || ($before eq "trusted" && ![dict getdef $row blind 0])} { return 0 }
        foreach q {legacy v2} { $omemo ForgetDevice $jid $dev $q }
        $self PutRow $jid $dev [dict remove [dict replace $row key $key trust undecided new_key ""] key_v2 blind]
        $omemo NoteVerified $jid $dev undecided
        $omemo RetryDecisions $jid $dev
        jlog inform "OMEMO $jid/$dev: identity key changed; taken under blind trust"
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev -fingerprint $key
        if {$before ne "undecided"} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state undecided
        }
        $omemo EmitTrustList $jid
        return 1
    }

    # A device of $jid claims $key, not its pin. The key is never pinned here:
    # it is recorded as new_key for the user to accept, an undecided device
    # (which blind trust alone was encrypting to) becomes compromised, and a
    # trusted or untrusted one keeps the user's choice on its old key, so
    # whoever can send from the peer's JID or serve its bundle cannot undo
    # that choice. Whether the row changed.
    # $fromMessage: the claim came in a message (Unwrap), not from a bundle.
    # For our own JID such a claim is whoever can put a message before us
    # (a gateway's archive, a carbon the server forges): it is recorded as
    # new_key, but one of our own devices is never marked compromised by it;
    # our own devices' keys come from our own device list and bundles only.
    method KeyChanged {jid dev key {fromMessage 0}} {
        set accountJid [$omemo AccountJid]
        set row [$self Row $jid $dev]
        set trust [dict get $row trust]
        if {$trust eq "undecided" && !($fromMessage && $jid eq $accountJid)} { set trust compromised }
        set new [dict replace $row trust $trust new_key $key]
        if {$new eq $row} { return 0 }
        $omemo RetryDecisions $jid $dev
        jlog warn "OMEMO $jid/$dev: identity key changed; [expr {$trust eq [dict get $row trust]
            ? "still $trust, the new key recorded" : "now $trust"}]"
        $self PutRow $jid $dev $new
        return 1
    }

    # A device of $jid claims $key, not its pin, in a message a room said
    # $jid wrote (Unwrap's $relayed, invariant 6): the room's word, so no
    # trust moves and nothing is told; the key is recorded as new_key only
    # where the row holds none, so a key change a bundle or the peer's own
    # server brought is never written over. Whether the row changed.
    method ClaimedKey {jid dev key} {
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict getdef $row new_key ""] ne ""} { return 0 }
        jlog warn "OMEMO $jid/$dev: a room message claims another identity key than the pin;\
            not read, trust unchanged, the claimed key recorded"
        $self PutRow $jid $dev [dict replace $row new_key $key]
        $omemo RetryDecisions $jid $dev
        return 1
    }

    # Tell the host a device's key changed (KeyChanged): <FingerprintChanged>
    # with the key it claims, and <TrustChanged> when that made it
    # compromised.
    method OnIdentityChanged {jid dev} {
        set row [$self Row $jid $dev]
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev \
            -fingerprint [dict getdef $row new_key ""]
        if {[dict getdef $row trust ""] eq "compromised"} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state compromised
        }
        $omemo EmitTrustList $jid
    }

    # Whether a device of $peerJid (bare) on record here has an OMEMO 2
    # key: a chat known to be on OMEMO 2, kept across connections (rows),
    # while its lists are fetched again. message.tcl's SealedSignal holds a
    # signal for such a chat rather than send it in the clear.
    method onV2 {peerJid} {
        if {![$omemo IdentityLoaded]} { return 0 }
        dict for {d row} [$self RowsOf [jid bare $peerJid]] {
            if {[dict getdef $row key_v2 ""] ne ""} { return 1 }
        }
        return 0
    }

    # The trust in a device of a peer, "" for one never seen.
    method trustOf {peerJid dev} {
        if {![$omemo IdentityLoaded]} { return "" }
        dict getdef [$self Row [jid bare $peerJid] $dev] trust ""
    }

    # Whether the device whose pin is $fp, which sent a row, is one the user
    # does not trust now (Message.untrusted_sender): not Usable. Looked for
    # among $jid's devices when we hold any (a 1:1 peer, ourselves), else
    # everyone's (a room's row names an occupant). 0 for a key no device holds
    # any more.
    method senderUntrusted {jid fp} {
        if {![$omemo IdentityLoaded] || $fp eq ""} { return 0 }
        set jids [if {[dict exists $Devs $jid]} {list $jid} else {$self JidsOfKey $fp}]
        foreach j $jids {
            dict for {dev row} [$self RowsOf $j] {
                if {[dict getdef $row key ""] ne $fp} continue
                return [expr {![$self Usable $j $dev [$self AnyVerified $j]]}]
            }
        }
        return 0
    }

    # forget_inactive -jid J: forget every device of $jid no list names any
    # more (ForgetDevice), so it leaves trust_list; how many. The server's
    # lists leave them out already. A device listed again later is a new one.
    # A contact's rows are what says that he has OMEMO when his lists read
    # empty (PeerSupport), and his server chooses when they do: with the last
    # one gone the chat is switched on in words, so that only the user's own
    # switch turns it to the clear.
    method forget_inactive {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set jid [dict get $args -jid]
        if {![$omemo IdentityLoaded]} { return 0 }
        # Those no list ever named here leave room for others (not counted:
        # they stand in no trust_list).
        $omemo UnlistedForget $jid
        set n 0
        foreach row [$self Devices $jid] {
            set dev [dict get $row device]
            if {[dict get $row active]} continue
            if {$jid eq $accountJid && $dev == $Device} continue
            $omemo ForgetDevice $jid $dev
            if {[dict exists $PendingTrust [list $jid $dev]]} {
                dict unset PendingTrust [list $jid $dev]
                $omemo Commit [$self PendingOps $jid $dev]
            }
            catch {$omemo PutText $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" ""}
            incr n
        }
        if {$n && $jid ne $accountJid && [$omemo PeerSupport $jid] ne "yes"
                && [$omemo ExplicitChoice $jid] eq ""} {
            $omemo set_enabled -jid $jid -value 1
        }
        if {$n} { $omemo EmitTrustList $jid }
        return $n
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_devices { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
