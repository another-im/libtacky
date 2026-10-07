if 0 {
    tacky_spaces - XEP-0503 Server-side Spaces. Reserved in the wire API at
    0.9.9-alpha6; nothing is implemented.

    What it will do: a space is a pubsub node on the account's server
    (XEP-0503) that groups rooms under one name and avatar, as a community
    does; its items are the rooms. The spaces the account belongs to are
    listed from its server, joined and left there, and each chat-list row
    of a room inside one carries the space's JID (ChatEntry.space).

    Tacky API (every method answers the error
    "not implemented: spaces <method> (XEP-0503; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky spaces list -acc $acc                 -> list of Space
        tacky spaces create -acc $acc -name $name   -> the new space's JID
        tacky spaces join -acc $acc -jid $space
        tacky spaces leave -acc $acc -jid $space

    Events (reserved; never emitted yet):
        tacky listen spaces <Changed>   ;# -acc $acc

    A stub sends nothing and advertises no disco feature.
}

snit::type tacky_spaces {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod list {args} {
        tacky_not_implemented "spaces list" XEP-0503
    }

    tackymethod create {args} {
        tacky_not_implemented "spaces create" XEP-0503
    }

    tackymethod join {args} {
        tacky_not_implemented "spaces join" XEP-0503
    }

    tackymethod leave {args} {
        tacky_not_implemented "spaces leave" XEP-0503
    }
}
