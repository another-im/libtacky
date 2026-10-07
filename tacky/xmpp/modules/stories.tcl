if 0 {
    tacky_stories - XEP-0501 Pubsub Stories, over XEP-0472 Pubsub Social
    Feed. Reserved in the wire API at 0.9.9-alpha6 (reserved.tcl); nothing is implemented.

    What it will do: a story is an item on the account's own PEP stories
    node (XEP-0501): an Atom entry (XEP-0472) whose enclosure is the media
    uploaded with XEP-0363, a caption, a publication time and an expiry,
    after which the item is retracted. Contacts subscribed to the node
    (+notify) receive the stories as they are published; viewed state is
    this account's, kept in its store and synced to its other devices.

    Tacky API (every method answers the error
    "not implemented: stories <method> (XEP-0501; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky stories publish -acc $acc -path $file ?-caption $text? ?-expires $seconds?
        tacky stories delete -acc $acc -id $itemId
        tacky stories list -acc $acc ?-jid $bare?         -> list of Story
        tacky stories mark_viewed -acc $acc -jid $bare -id $itemId

    Events (reserved; never emitted yet):
        tacky listen stories <Published>   ;# -acc $acc -jid $bare -story $Story

    A stub sends nothing and advertises no disco feature (no +notify).
}

snit::type tacky_stories {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod publish {args} {
        tacky_not_implemented "stories publish" XEP-0501
    }

    tackymethod delete {args} {
        tacky_not_implemented "stories delete" XEP-0501
    }

    tackymethod list {args} {
        tacky_not_implemented "stories list" XEP-0501
    }

    tackymethod mark_viewed {args} {
        tacky_not_implemented "stories mark_viewed" XEP-0501
    }
}
