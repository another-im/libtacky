if 0 {
    tacky_omemo_identity - this device's identity: the OMEMO module's part
    `identity`.

    The ratchet store (the identity key, the signed pre-key, the one-time
    ones) and the device id, set and let go together: no store is "" and
    device 0. Loaded at the start, or made once our own lists were read, so
    that the id is on none (EnsureAccount). The signed pre-key is renewed
    weekly and the one before forgotten a day after (Maintain).

    What a call changed is written in ONE commit (Commit), handed over as
    ops by whoever holds it; a caller that must undo puts the store back
    from its bytes (RestoreStore). So the store's handle is asked for at
    each use (RatchetStore) and never kept: an undo or a rollback puts
    another in its place.
}

tacky::type tacky_omemo_identity {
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

    destructor {
        tacky::clock after cancel $SpkForgetToken
    }

    # The ratchet store (our identity and pre-keys) and our device id; "" and
    # 0 until the identity is loaded (at construction) or, for a new account,
    # made after <Ready> once our lists answered, so its id is free on them
    # (AwaitOwnListsForNewDevice).
    variable Keys ""
    variable Device 0
    # When the signed pre-key was last rotated (the `own` row).
    variable Rotated 0

    # The timer that forgets the signed pre-key before the current one
    # (armed at a connect, Maintain).
    variable SpkForgetToken ""

    # What a call changed is written in one commit: whoever holds the state
    # hands it as ops (KeyOps, SessionOps, RowOps, PendingOps), made from
    # what is in memory at that moment. ROWS, {jid device ...}: the devices
    # whose rows are among them (RowsCommitted).
    # `commit`, not `submit`: no message ack gates these rows.
    method Commit {ops {rows {}}} {
        $store commit $ops
        if {[llength $rows]} { $omemo RowsCommitted $rows }
    }

    # The op that writes a row of the module's, or deletes it for "".
    method StoreOp {key value {text 0}} {
        set m $::xmpp::client::omemo::MODULE
        if {$value eq ""} {
            return [::tacky::core::storage::op_module_delete $accountId $m $key]
        } elseif {$text} {
            return [::tacky::core::storage::op_module_put_text $accountId $m $key $value]
        }
        return [::tacky::core::storage::op_module_put $accountId $m $key $value]
    }

    # The ratchet store, and with $own our device id and the rotation time.
    method KeyOps {{own 0}} {
        set ops [list [$self StoreOp ratchet [tacky::omemo::ratchet store to_bytes $Keys]]]
        if {$own} { lappend ops [$self StoreOp own [dict create device $Device rotated $Rotated] 1] }
        return $ops
    }

    # The identity from the store, and the rows of others' devices with it. No
    # `ratchet` row is no identity (a new account, a backup import, a store of
    # the old C OMEMO, whose rows EnsureAccount drops). A row that does not
    # load raises: a new identity made over a corrupt one would show every
    # peer a changed key.
    method LoadAccount {} {
        set accountJid [$omemo AccountJid]
        if {$Keys ne "" || $accountJid eq ""} { return [expr {$Keys ne ""}] }
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE ratchet]
        if {$bytes eq ""} { return 0 }
        set own [$store module_get_text $accountId $::xmpp::client::omemo::MODULE own]
        set Keys [tacky::omemo::ratchet store from_bytes $bytes]
        set Device [dict get $own device]
        set Rotated [dict get $own rotated]
        $omemo LoadDevices
        return 1
    }

    # The identity read from the store again, after a Conversations backup's
    # import (conversations-import.tcl) wrote the module's rows with the account
    # offline: the ratchet and the sessions cached go, and LoadAccount reads
    # the ratchet, our device id and the device rows the import wrote, so
    # the next connect publishes that device as an identity of ours.
    method reloadIdentity {} {
        $omemo CloseKeys
        if {[$self LoadAccount]} {
            $self AnnounceIdentity
        }
    }

    # A new identity for an account that has none. The device/ and pending/
    # rows (which a backup import carries) stay, so what the user decided
    # about others binds the new identity too; every other row of the module
    # belonged to an identity that is gone. The new id is none of $taken, the ids our lists
    # hold: a device publishing under another's id overwrites its bundle.
    method EnsureAccount {{taken {}}} {
        if {[$self LoadAccount]} return
        for {set draw 1} {1} {incr draw} {
            set dev [drawDeviceId]
            if {$dev ni $taken} break
            jlog inform "OMEMO new device id $dev is already on our device list; drawing again"
            if {$draw >= $::xmpp::client::omemo::NEW_DEVICE_DRAWS} {
                error "OMEMO: no free device id in $draw draws"
            }
        }
        set gone {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE] {
            if {![string match device/* $key] && ![string match pending/* $key]} { lappend gone $key }
        }
        $omemo DeleteRows $::xmpp::client::omemo::MODULE $gone
        $omemo emptied
        set Keys [tacky::omemo::ratchet store new]
        set Device $dev
        set Rotated [tacky::clock seconds]
        $self Commit [$self KeyOps 1]
        # A new identity is made once our lists answered, after the account
        # walk began (a first connection; a renewal inside a walk): the
        # walk's hold (OnCatchupStarted) found no store, and each key
        # exchange leaves the holding to the walk (SpentGrace). The new
        # store holds now, once its rows are written, or a second sender on
        # a pre-key the first spent reads as crypto until the walk settles
        # (issue #97).
        if {[$omemo Walking]} { $omemo HoldSpentPrekeys 1 }
        $omemo LoadDevices
    }

    # An identity made since the start: device_id answered 0 until now, and a
    # new account's lists can answer after <CatchupDone>. Told once its
    # bundles are written (PublishFirstBundles): what others publish at the
    # word goes behind them.
    method AnnounceIdentity {} {
        $client emit omemo <IdentityReady> -device $Device -fingerprint [$self own_fingerprint]
    }

    # At each connect, before our bundle is compared with the server's: rotate
    # the signed pre-key once it is SPK_ROTATE_SECONDS old, and refill the
    # one-time pre-keys. A stamp ahead of the clock counts from now, or a
    # clock set back would hold rotation for as long as the step.
    method Maintain {} {
        set now [tacky::clock seconds]
        set changed 0
        if {$Rotated > $now} {
            jlog inform "OMEMO signed pre-key stamp is ahead of the clock; its age counts from now"
            set Rotated $now
            set changed 1
        }
        if {$now - $Rotated >= $::xmpp::client::omemo::SPK_ROTATE_SECONDS} {
            tacky::omemo::ratchet store rotate_signed_prekey $Keys
            set Rotated $now
            set changed 1
        } elseif {$now - $Rotated >= $::xmpp::client::omemo::SPK_FORGET_SECONDS} {
            tacky::clock after cancel $SpkForgetToken
            set SpkForgetToken [tacky::clock after $::xmpp::client::omemo::SPK_FORGET_DELAY_MS \
                [mymethod ForgetPreviousSpk [$omemo Generation]]]
        }
        if {[tacky::omemo::ratchet store refill_prekeys $Keys]} { set changed 1 }
        if {$changed} { $self Commit [$self KeyOps 1] }
    }

    # Forget the signed pre-key before the current one (armed by Maintain);
    # nothing to forget is nothing to save.
    method ForgetPreviousSpk {gen} {
        set SpkForgetToken ""
        if {$gen != [$omemo Generation] || $Keys eq ""} return
        if {[tacky::omemo::ratchet store forget_previous_signed_prekey $Keys]} {
            jlog inform "OMEMO: the signed pre-key before the current one is forgotten"
            $self Commit [$self KeyOps]
        }
    }

    # This device's id, 0 without an identity: it and the store are set
    # and let go together (LoadAccount, CloseKeys), so no part asks both.
    method DeviceId {} { return $Device }
    # The ratchet's store, for one call into it: never kept, since an undo
    # and a rollback put another in its place.
    method RatchetStore {} { return $Keys }
    # This device's identity key in profile $p's encoding, raw.
    method IdentityKey {p} { tacky::omemo::ratchet store identity $Keys {*}[popt $p] }

    # Whether the identity is loaded: before that no device's trust is known.
    # No store exists without the native extension, so this answers for
    # HaveExtension too.
    method IdentityLoaded {} { expr {$Keys ne ""} }

    method own_fingerprint {args} {
        if {$Keys eq ""} { return {} }
        return [binary encode hex [tacky::omemo::ratchet store identity $Keys]]
    }

    # 0 until the identity exists (XEP-0384's ids start at 1).
    method device_id {args} {
        if {$Keys eq ""} { return 0 }
        return $Device
    }

    # Our device id once our 0.3 list on the server names it (a call's sealed
    # elements are 0.3), 0 before. A device a peer is told of (a call's JMI
    # <device/>) must be one it can find, and a fresh identity's list goes out
    # some round trips after it exists (the bundle first: ListHeld).
    method listed_device_id {} {
        set accountJid [$omemo AccountJid]
        if {$Keys eq "" || "legacy" ni [$omemo ListedProfiles $accountJid $Device]} {
            return 0
        }
        return $Device
    }
    # The ratchet store as BYTES, read before a message moved it: what it
    # moved is undone (UndoMove).
    method RestoreStore {bytes} {
        tacky::omemo::ratchet store free $Keys
        set Keys [tacky::omemo::ratchet store from_bytes $bytes]
    }

    # A burst was rolled back: the identity as the store has it.
    method rolledBack {} {
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE ratchet]
        if {$bytes eq ""} return
        set own [$store module_get_text $accountId $::xmpp::client::omemo::MODULE own]
        set keys [tacky::omemo::ratchet store from_bytes $bytes]
        catch {tacky::omemo::ratchet store free $Keys}
        set Keys $keys
        set Device [dict get $own device]
        set Rotated [dict get $own rotated]
    }

    # The keys let go, after the sessions made with them (CloseKeys).
    method closed {} {
        if {$Keys ne ""} { catch {tacky::omemo::ratchet store free $Keys} }
        set Keys ""
        set Device 0
    }

    # The connection is gone: its timer with it.
    method still {} {
        tacky::clock after cancel $SpkForgetToken
        set SpkForgetToken ""
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_identity { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
