if 0 {
    tacky_microblog - XEP-0277 Microblogging over XMPP. Reserved in the wire
    API at 0.9.9-alpha6 (reserved.tcl); nothing is implemented. The XEP is
    Deferred (0.6.5).

    What it will do: a post is an Atom entry (RFC 4287) published on the
    account's own PEP node urn:xmpp:microblog:0, its text in <title/> (and
    <content/> for a longer one), its author, <published/> and <updated/>,
    a reply naming what it answers with <thr:in-reply-to/> (RFC 4685) and a
    repost the original with <link rel='via'/>. Contacts receive posts
    through urn:xmpp:microblog:0+notify, so the module will advertise that
    feature once it reads them; anyone else is followed with an explicit
    pubsub subscription. Each post links a comments node of its own,
    urn:xmpp:microblog:0:comments/<item id>, opened with access model open
    so readers who are not contacts can comment, and retracting the post
    deletes it. Paging goes over the pubsub service's RSM where it has it
    (XEP-0059, rsm.tcl), and max_items where it does not. The pubsub
    module's publishItem and handler are what the implementation will
    publish and listen through.

    Tacky API (every method answers the error
    "not implemented: microblog <method> (XEP-0277; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky microblog publish -acc $acc -title $text ?-content $text?
            ?-id $item? ?-reply_to $uri? ?-via $uri? ?-links $uris?
            ?-categories $terms? ?-comments 0|1? ?-access presence|open?
                                                      -> the item id
        tacky microblog retract -acc $acc -id $item
        tacky microblog posts -acc $acc ?-jid $whose? ?-max $n? ?-before $item?
                                                      -> list of MicroblogPost
        tacky microblog comments -acc $acc -jid $author -id $item ?-max $n? ?-before $item?
                                                      -> list of MicroblogPost
        tacky microblog comment -acc $acc -jid $author -id $item -content $text
                                                      -> the comment's item id
        tacky microblog subscribe -acc $acc -jid $whose
        tacky microblog unsubscribe -acc $acc -jid $whose

    Events (reserved; never emitted yet):
        tacky listen microblog <Post>      ;# -acc -jid -post
        tacky listen microblog <Retracted> ;# -acc -jid -id
        tacky listen microblog <Comment>   ;# -acc -jid -id -comment

    A stub sends nothing, registers no pubsub handler and advertises no
    disco feature.
}

snit::type tacky_microblog {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod publish {args} {
        tacky_not_implemented "microblog publish" XEP-0277
    }

    tackymethod retract {args} {
        tacky_not_implemented "microblog retract" XEP-0277
    }

    tackymethod posts {args} {
        tacky_not_implemented "microblog posts" XEP-0277
    }

    tackymethod comments {args} {
        tacky_not_implemented "microblog comments" XEP-0277
    }

    tackymethod comment {args} {
        tacky_not_implemented "microblog comment" XEP-0277
    }

    tackymethod subscribe {args} {
        tacky_not_implemented "microblog subscribe" XEP-0277
    }

    tackymethod unsubscribe {args} {
        tacky_not_implemented "microblog unsubscribe" XEP-0277
    }
}
