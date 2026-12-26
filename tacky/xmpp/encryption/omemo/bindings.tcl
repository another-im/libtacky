if 0 {
    tacky_omemo_bindings - what others bind to this device's identity: the
    OMEMO module's part `bindings`.

    A signature as this device and the check of another's (pte, sync,
    verify), a MUX voice key and a Megolm device bound to an OMEMO device,
    and the user's word on one carried over to the other: a bare tap never
    trusts a device of our own (MegolmVerified).
}

tacky::type tacky_omemo_bindings {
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

    # {jid device} -> when a call key's binding last had that device's
    # bundles asked (VoiceVouch), at most once a minute.
    variable VoiceAsked {}

    # Sign $bytes as this device (XEP-0384's Sig(IK, data)), for chatsync.
    method sign {bytes} { tacky::omemo::ratchet store sign [$omemo RatchetStore] $bytes }

    # Whether $sig is $jid/$dev's signature over $bytes under the key we hold
    # for it (ours for this device): ok, bad, or unknown with no key held.
    method verify {jid dev bytes sig} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$jid eq $accountJid && $dev == $Device} {
            set key [$omemo IdentityKey legacy]
        } else {
            set key [dict getdef [$omemo Row $jid $dev] key ""]
            if {$key eq ""} { return unknown }
            set key [binary decode hex $key]
        }
        if {[catch {tacky::omemo::ratchet verify $key $bytes $sig} ok] || !$ok} { return bad }
        return ok
    }

    # A MUX voice call's binding of our call key to this device's identity
    # (muxvoice, mux-voice-omemo-0): {jid J device D sig SIG}, $bytes signed
    # as `sign` does (XEdDSA under the 0.3 form of the identity, the form
    # every device's row keeps); "" without an identity.
    # megolm/0's binding of a Megolm device to an OMEMO device
    # (matrix.tcl, megolm-0 §8.3). This device's identity key as its rows
    # keep it (32 bytes), "" without one; a peer device's, "" when we hold
    # no key of it; and the user's word on a bound device carried over: a
    # Megolm verification verifies the OMEMO device (an own one only by a
    # SAS or the cross-signing chain), a block untrusts it.
    method MegolmIdentity {} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded] || $accountJid eq ""} { return "" }
        $omemo IdentityKey legacy
    }
    method MegolmIdentityOf {jid dev} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded]} { return "" }
        if {$jid eq $accountJid && $dev == $Device} { return [$omemo IdentityKey legacy] }
        set key [dict getdef [$omemo Row $jid $dev] key ""]
        if {$key eq ""} { return "" }
        binary decode hex $key
    }
    # COMPARED 0 (a bare tap, matrix trust's `manual`) never trusts a
    # device of the account's own: only a comparison does (OWN_VERIFY,
    # since 1.4.0; pte_seal OwnDeviceVerified).
    method MegolmVerified {jid dev compared} {
        set accountJid [$omemo AccountJid]
        if {!$compared && ([catch {jid norm [jid bare $jid]} b] || $b eq $accountJid)} return
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row trust] eq "compromised"} return
        if {[TrustLevel $row] eq "verified"} return
        $omemo SetTrust -jid $jid -device $dev -state trusted
    }
    method MegolmBlocked {jid dev} {
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row trust] in {untrusted compromised}} return
        $omemo SetTrust -jid $jid -device $dev -state untrusted
    }
    # The user took back what was decided of the device on the Megolm side:
    # its refusal here too, and, unless they verify it (VERIFIES 1), its
    # verification. Blind trust, no decision of theirs, stays.
    method MegolmUndecided {jid dev verifies} {
        set row [$omemo Row $jid $dev]
        if {$row eq ""} return
        if {[dict get $row trust] eq "untrusted" || (!$verifies && [TrustLevel $row] eq "verified")} {
            $omemo SetTrust -jid $jid -device $dev -state undecided
        }
    }
    # A chat turned to Megolm has one mode (megolm-0 §5.1): its OMEMO
    # switch off, where it has one.
    method MegolmTookOver {jid} {
        if {[$omemo IsRoom $jid] && [$omemo IsChannel [roomOf $jid]]} return
        catch {$omemo set_enabled -jid $jid -value 0}
    }

    # This device's id for a call key's binding, "" without an identity.
    method VoiceDevice {} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || $accountJid eq ""} { return "" }
        return $Device
    }

    method VoiceSign {bytes} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || $accountJid eq ""} { return "" }
        if {[catch {$self sign $bytes} sig]} { return "" }
        dict create jid $accountJid device $Device sig $sig
    }

    # What $jid/$dev's signature over a call key ($bytes) is worth:
    # {verify ok|bad|unknown trust T verified 0|1}, T the device's trust
    # (trusted, undecided, untrusted, compromised; "" for a device we hold
    # no key of) and verified 1 for a device the user checked (trusted, not
    # by blind trust). A device whose key we lack has its bundles asked
    # ($then, with no arguments, hears when one came); with no $bytes only
    # its key is wanted, and nothing waits for it (WarmKey).
    method VoiceVouch {jid dev bytes sig {then ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded]} {
            return [dict create verify unknown trust "" verified 0]
        }
        set v [$self verify $jid $dev $bytes $sig]
        if {$v eq "unknown"} {
            set now [tacky::clock milliseconds]
            if {$jid ne $accountJid && $now - [dict getdef $VoiceAsked [list $jid $dev] -60000] >= 60000} {
                dict set VoiceAsked [list $jid $dev] $now
                if {$bytes eq ""} {
                    $omemo WarmKey $jid $dev $then
                    return [dict create verify unknown trust "" verified 0]
                }
                foreach p {v2 legacy} {
                    catch {$omemo FetchBundle $jid $dev $p \
                        [list apply {{then args} { if {$then ne ""} { catch {{*}$then} } }} $then]}
                }
            }
            return [dict create verify unknown trust "" verified 0]
        }
        set row [$omemo Row $jid $dev]
        set trust [dict getdef $row trust ""]
        if {$jid eq $accountJid && $dev == $Device} { set trust trusted }
        set verified [expr {$v eq "ok" && $trust eq "trusted" && ![dict getdef $row blind 0]}]
        dict create verify $v trust $trust verified $verified
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_bindings { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
