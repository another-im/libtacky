if 0 {
    tacky_otr - OTR v3 secret chats. The wire API (schema/tacky.schema.json,
    module otr, since 1.1.0) is settled ahead of the implementation, which
    lands on branch feat/otr-v3 in stages: every method still answers "not
    implemented" and no event is emitted yet. An OTR message that arrives
    meanwhile is the foreign-encryption notice (omemo.tcl), as before.
}

snit::type tacky_otr {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod start {args} {
        tacky_not_implemented "otr start" "OTR v3 secret chats"
    }

    tackymethod accept {args} {
        tacky_not_implemented "otr accept" "OTR v3 secret chats"
    }

    tackymethod decline {args} {
        tacky_not_implemented "otr decline" "OTR v3 secret chats"
    }

    tackymethod end {args} {
        tacky_not_implemented "otr end" "OTR v3 secret chats"
    }

    tackymethod forget {args} {
        tacky_not_implemented "otr forget" "OTR v3 secret chats"
    }

    tackymethod state {args} {
        tacky_not_implemented "otr state" "OTR v3 secret chats"
    }

    tackymethod fingerprint {args} {
        tacky_not_implemented "otr fingerprint" "OTR v3 secret chats"
    }

    tackymethod verify {args} {
        tacky_not_implemented "otr verify" "OTR v3 secret chats"
    }

    tackymethod smp_start {args} {
        tacky_not_implemented "otr smp_start" "OTR v3 secret chats"
    }

    tackymethod smp_respond {args} {
        tacky_not_implemented "otr smp_respond" "OTR v3 secret chats"
    }

    tackymethod smp_abort {args} {
        tacky_not_implemented "otr smp_abort" "OTR v3 secret chats"
    }

    tackymethod resources {args} {
        tacky_not_implemented "otr resources" "OTR v3 secret chats"
    }

    tackymethod pull {args} {
        tacky_not_implemented "otr pull" "OTR v3 secret chats"
    }
}
