if 0 {
    taco_autotrust - XEP-0450 (`autotrust`, the user's name for it: "atm rename to autotrust") Automatic Trust Management over XEP-0434 Trust
    Messages. Reserved in the wire API at 0.9.9-alpha6 (reserved.tcl); nothing is
    implemented, and omemo.tcl's manual trust is unchanged.

    What it will do: when the user authenticates a device of a contact (or
    of their own) by hand, this device sends a XEP-0434 trust message
    (urn:xmpp:tm:1, payload urn:xmpp:atm:1) over OMEMO to the user's other
    devices and to that contact, naming the device keys it now trusts or
    distrusts; trust messages received from an authenticated sender are
    applied to omemo's trust store, and ones from a sender not yet
    authenticated are held until it is. With it disabled, trust stays
    per-device and manual (blind trust before verification, as today).

    Tacky API (every method answers the error
    "not implemented: autotrust <method> (XEP-0450; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky autotrust set_enabled -acc $acc -enabled 0|1
        tacky autotrust enabled -acc $acc               -> bool

    Events (reserved; never emitted yet):
        tacky listen autotrust <TrustSynced>  ;# -acc $acc -jid $bare -device_ids $ids

    A stub sends nothing and advertises no disco feature.
}

snit::type taco_autotrust {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod set_enabled {args} {
        taco_not_implemented "autotrust set_enabled" XEP-0450
    }

    tackymethod enabled {args} {
        taco_not_implemented "autotrust enabled" XEP-0450
    }
}
