if 0 {
    tacky_signal - Signal chats through a gateway, end to end on the
    device (https://ns.another.im/signal-e2e/0, docs/protocol/signal-e2e-0.md): a
    skeleton since 1.2.0.

    The user's word (2026-11-02): "Add Signal E2E". As matrix-e2e does for
    Matrix and mtproto-e2e for Telegram, a gateway G that is a Signal
    client for the account is a key-less courier: it holds the Signal
    service's credentials of each linked device (a password, nothing that
    reads a message) and relays what the service delivers and takes; the
    device holds the account's identity keys, its pre-keys and every
    session, and will run the Signal Protocol itself (X3DH and the Double
    Ratchet).

    What exists (WIP, the user's ruling of 2026-11-02: "keep signal e2e
    but make it wip and add only stubs"): the design, docs/protocol/
    signal-e2e-0.md, and this module's methods on the wire, reserved. The
    session layer is to come; no gateway exists, none is written here.

    Tacky API (every method answers the error
    "not implemented: signal <method> (https://ns.another.im/signal-e2e/0; reserved in
    the API at 1.2.0)" through -onerror, or <MethodError> without one):
        tacky signal status -acc $acc                -> SignalStatus
        tacky signal link -acc $acc -gateway $g      -> the sgnl://linkdevice
                                                        URI to show as a QR code
        tacky signal unlink -acc $acc
        tacky signal devices -acc $acc -jid $peer    -> list of SignalDevice
        tacky signal fingerprint -acc $acc -jid $peer -> SignalSafetyNumber
        tacky signal verify -acc $acc -jid $peer -verified 0|1

    Events (reserved; never emitted yet):
        tacky listen signal <State>              ;# -acc -state
        tacky listen signal <IdentityChanged>    ;# -acc -jid

    The skeleton sends nothing, stores nothing, emits nothing and
    advertises no disco feature (no https://ns.another.im/signal-e2e/0): a client of
    1.2.0 is a client without it on the wire. Its hooks are registered
    nowhere.
}

tacky::type tacky_signal {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    proc Reserved {method} {
        tacky_not_implemented "signal $method" https://ns.another.im/signal-e2e/0 1.2.0
    }

    tackymethod status {args}      { Reserved status }
    tackymethod link {args}        { Reserved link }
    tackymethod unlink {args}      { Reserved unlink }
    tackymethod devices {args}     { Reserved devices }
    tackymethod fingerprint {args} { Reserved fingerprint }
    tackymethod verify {args}      { Reserved verify }

    # The hooks the protocol will hang on, empty and registered nowhere: no
    # iq handler, no caps feature.

    # An iq from the gateway (signal-e2e-0.md, "Gateway to device"): an
    # <envelope/> opened by the session layer to come, its rows and
    # the session committed in one transaction before the result (so the
    # gateway acknowledges it to Signal's service only then), a
    # <provision/> while linking, <keys-low/>.
    method OnIq {stanza} {
        return
    }

    # `message send` to a chat of a Signal user (<service id>@G): the
    # content encoded and sealed for each of the peer's devices and our
    # own others (a SyncMessage), one <send/> per account.
    method Send {args} {
        return
    }

    # The module's rows in the account's store: the identity keys (ACI and
    # PNI), the ratchet stores, the sessions by service id and device, the
    # peers' identities and their trust. Will load at <Ready> and save in
    # the commit that stores what changed them.
    method Load {} {
        return
    }
}
