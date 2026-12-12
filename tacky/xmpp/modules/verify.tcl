# tacky_verify - interactive verification of another device of the account
# (https://ns.another.im/verify/0, docs/protocol/verify-0.md). One per
# account. A stub while the module is written: the methods exist, none
# does anything yet.
#
# Tacky API (verify):
#   start -device D            -> VerifySession
#   confirm -sid S             -> VerifySession
#   cancel -sid S ?-reason R?  -> VerifySession
#   scan -sid S -uri U         -> VerifySession
#   sessions                   -> list of VerifySession
#   undecided                  -> list of OmemoTrust rows with `online`
#   <Session> ...              a session changed
#   <Undecided> -devices LIST  undecided own devices seen online

tacky::type tacky_verify {
    option -client -readonly yes

    variable client

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    tackymethod start {args} { error "NOT_READY: not written yet" }
    tackymethod confirm {args} { error "NO_SESSION: not written yet" }
    tackymethod cancel {args} { error "NO_SESSION: not written yet" }
    tackymethod scan {args} { error "NO_SESSION: not written yet" }
    tackymethod sessions {args} { return {} }
    tackymethod undecided {args} { return {} }

    method EmitSession {s} {
        $client emit verify <Session> -sid [dict get $s sid] -device [dict get $s device] \
            -label [dict get $s label] -resource [dict get $s resource] -role [dict get $s role] \
            -state [dict get $s state] -emoji [dict get $s emoji] -names [dict get $s names] \
            -fingerprint [dict get $s fingerprint] -own_fingerprint [dict get $s own_fingerprint] \
            -own_device [dict get $s own_device] -uri [dict get $s uri] \
            -confirmed [dict get $s confirmed] -peer_confirmed [dict get $s peer_confirmed] \
            -mutual [dict get $s mutual] -reason [dict get $s reason] -by [dict get $s by]
    }

    method EmitUndecided {rows} {
        $client emit verify <Undecided> -devices $rows
    }
}
