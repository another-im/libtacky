if 0 {
    tacky_stories - XEP-0501 Pubsub Stories, over XEP-0472 Pubsub Social
    Feed (XEP-0501 0.2.0, XEP-0472 0.2.1, both Experimental). Reserved in
    the wire API at 0.9.9-alpha6 (reserved.tcl); a skeleton since 1.1.6:
    the namespaces, the story entry's builder and parser over microblog's
    Atom procs, and the stories node's configuration, as pure procs below
    (namespace stories); no protocol logic.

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
        tacky listen stories <Retracted>   ;# -acc $acc -jid $bare -id $itemId
                                           ;# (since 1.1.6: retracted or expired)

    A stub sends nothing and advertises no disco feature (no +notify).

    The skeleton's pure procs (nothing calls them yet):
        stories::entry_node story     -> the Atom <entry/> of a story dict
        stories::parse_entry node     -> a story dict, or "" for an entry
                                         without exactly one enclosure
                                         (XEP-0501 §4: "MUST have only one")
        stories::node_config ?expire? -> the publish-options fields
                                         {var value ...} of the node

    A story dict: url mime caption (the enclosure's title), atom_id title
    published updated (XEP-0082 strings) and expires (seconds, "" when the
    node's item_expire is what retracts it).
}

namespace eval stories {
    variable NS_NODE urn:xmpp:pubsub-social-feed:stories:0
    variable NS_NOTIFY urn:xmpp:pubsub-social-feed:stories:0+notify
    variable NS_FEED urn:xmpp:pubsub-social-feed:1
    # XEP-0501 §4: stories usually live a day.
    variable DefaultExpire 86400
}

# The Atom entry of a story: one <link rel='enclosure'/> (the media, its
# caption as the link's title), the entry's title the caption too.
proc stories::entry_node {story} {
    set s [dict merge {url "" mime "" caption "" atom_id "" title ""
        published "" updated ""} $story]
    set title [dict get $s title]
    if {$title eq ""} { set title [dict get $s caption] }
    set link [dict create rel enclosure href [dict get $s url]]
    if {[dict get $s mime] ne ""} { dict set link type [dict get $s mime] }
    if {[dict get $s caption] ne ""} { dict set link title [dict get $s caption] }
    microblog::entry_node [dict create atom_id [dict get $s atom_id] \
        title $title published [dict get $s published] \
        updated [dict get $s updated] links [list $link]]
}

proc stories::parse_entry {node} {
    set e [microblog::parse_entry $node]
    set enc [lmap l [dict get $e links] {
        if {[dict getdef $l rel ""] ne "enclosure"} continue
        set l
    }]
    if {[llength $enc] != 1} { return "" }
    set l [lindex $enc 0]
    dict create url [dict getdef $l href ""] mime [dict getdef $l type ""] \
        caption [dict getdef $l title ""] atom_id [dict get $e atom_id] \
        title [dict get $e title] published [dict get $e published] \
        updated [dict get $e updated] expires ""
}

# The stories node's publish-options (XEP-0501 §4): pubsub#type the stories
# namespace, access model presence, and item_expire.
proc stories::node_config {{expire ""}} {
    variable NS_NODE
    variable DefaultExpire
    if {$expire eq ""} { set expire $DefaultExpire }
    list pubsub#type $NS_NODE pubsub#access_model presence \
        pubsub#item_expire $expire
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

    # --- Hooks of the implementation to come (skeleton since 1.1.6) -------
    # Nothing calls or registers these: no pubsub handler for the stories
    # node and no +notify, so a client behaves as one without the module.

    # The pubsub handler for urn:xmpp:pubsub-social-feed:stories:0
    # (-contacts): each item through stories::parse_entry into <Published>,
    # a retract into <Retracted>.
    method OnEvent {from stanza} {}

    # File a story in the store (no table yet) and forget it at `expires`.
    method StoreStory {jid id story} {}

    # Drop a retracted or expired story.
    method ForgetStory {jid id} {}
}
