if 0 {
    tacky_otr - OTR v3 secret chats (XEP-0364, the OTR protocol version 3
    with the Socialist Millionaire Protocol). Reserved in the wire API at
    0.9.9-alpha6 (reserved.tcl); nothing is implemented here.

    The working implementation (otr.tcl over the tclotr C extension, the
    store's otr_key and otr_fingerprint, message.tcl's routing of a secret
    chat, the chat list's secret rows, test_otr*.tcl) left develop with
    de90b3d and lives on branch otr-v3-secret-chats (its tip, 5afec5f, also
    feat/otr-no-history). These are its public methods and events under the
    names it used; when it comes back, it replaces this file.

    What it will do: a secret chat is a chat of its own in the chat list
    (ChatEntry.kind `secret`), bound to the peer's FULL JID -- OTR is per
    resource, so one device of theirs and one of ours -- never the ordinary
    1:1 with the bare JID. Every stanza of it goes `type='chat'` with
    <no-copy/>, <no-store/>, <no-permanent-store/> (XEP-0334) and <private
    xmlns='urn:xmpp:carbons:2'/>: no server archive and no carbon keeps it.
    Its history is kept on this device only, under the full JID, with
    Message.encryption `otr`. The lock has three states, kept apart per
    fingerprint (OtrTrust): untrusted (unverified), smp (an SMP run
    succeeded) and manual (the user compared the fingerprint); smp ranks
    over manual over untrusted.

    Tacky API (every method answers the error
    "not implemented: otr <method> (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky otr start       -acc $acc -jid $fullJid          ;# open the chat, ?OTRv3? query
        tacky otr end         -acc $acc -jid $fullJid          ;# TLV 1; the entry stays, finished
        tacky otr forget      -acc $acc -jid $fullJid          ;# entry and local history removed
        tacky otr state       -acc $acc -jid $fullJid          ;# -> OtrStateReply
        tacky otr fingerprint -acc $acc                        ;# our own, 40 hex in five groups
        tacky otr verify      -acc $acc -jid $fullJid -value 0|1 ;# manual check -> OtrTrust
        tacky otr smp_start   -acc $acc -jid $fullJid -secret $s ?-question $q?
        tacky otr smp_answer  -acc $acc -jid $fullJid -secret $s
        tacky otr smp_abort   -acc $acc -jid $fullJid
        tacky otr resources   -acc $acc -jid $bareJid          ;# the peer's online full JIDs
        tacky otr pull        -acc $acc -event State -jid $fullJid

    Events (reserved; never emitted yet):
        otr <State>      -jid $fullJid -state plaintext|awaiting|encrypted|finished
                         -fingerprint $fp -emoji $sas -trust untrusted|smp|manual
        otr <SmpRequest> -jid $fullJid -question $q
        otr <SmpResult>  -jid $fullJid -result succeeded|failed|aborted
        otr <Ended>      -jid $fullJid -by peer|us
        otr <Error>      -jid $fullJid -text $text

    A stub sends nothing, stores nothing, emits nothing and advertises no
    disco feature. An OTR message that arrives meanwhile is the
    foreign-encryption notice (omemo.tcl), as before.
}

snit::type tacky_otr {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod start {args} {
        tacky_not_implemented "otr start" "OTR v3 secret chats"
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

    tackymethod smp_answer {args} {
        tacky_not_implemented "otr smp_answer" "OTR v3 secret chats"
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
