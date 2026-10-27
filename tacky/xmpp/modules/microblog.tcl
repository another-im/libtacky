if 0 {
    tacky_microblog - XEP-0277 Microblogging over XMPP (0.6.5, Deferred).
    Reserved in the wire API at 0.9.9-alpha6 (reserved.tcl); a skeleton
    since 1.1.6: the namespaces, the Atom entry and feed builders and
    parsers, the xmpp: item URIs and the comments node's name, as pure
    procs below (namespace microblog); no protocol logic.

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
        tacky microblog retract_comment -acc $acc -jid $author -id $item -comment $commentId
                                                      (since 1.1.6; its error says
                                                      "reserved in the API at 1.1.6")
        tacky microblog subscribe -acc $acc -jid $whose
        tacky microblog unsubscribe -acc $acc -jid $whose

    Events (reserved; never emitted yet):
        tacky listen microblog <Post>      ;# -acc -jid -post
        tacky listen microblog <Retracted> ;# -acc -jid -id
        tacky listen microblog <Comment>   ;# -acc -jid -id -comment

    A stub sends nothing, registers no pubsub handler and advertises no
    disco feature.

    The skeleton's pure procs (nothing calls them yet; tests/client/
    test_stubs_social.tcl reads the XEP's examples through them):
        microblog::entry_node entry      -> <entry xmlns=Atom/> of an entry dict
        microblog::parse_entry node      -> the entry dict of an <entry/>
        microblog::feed_node feed        -> <feed/>: the node's metadata (item 0)
        microblog::parse_feed node       -> {title atom_id updated author author_jid start}
        microblog::item_node id entry    -> <item id/> holding the entry
        microblog::parse_items eventNode -> {{id I publisher P entry E} ...}
                                            of a pubsub#event's microblog items
        microblog::comments_node itemId  -> urn:xmpp:microblog:0:comments/<id>
        microblog::item_uri jid node id  -> xmpp:jid?;node=N;item=I (RFC 5122)
        microblog::parse_item_uri uri    -> {jid J node N item I} or ""
        microblog::link entry rel ?title?-> the first such link's href, or ""

    An entry dict: atom_id title title_type (text|xhtml) title_xhtml (the
    <div/> node when xhtml) content content_type author author_jid
    published updated (XEP-0082 strings, as written) categories links (each
    {rel href type title ref}, every <link/> in order: alternate, related,
    replies, via, enclosure) in_reply_to (each {ref href type}) generator
    ({uri version name} or "") geoloc (the XEP-0080 node or "").
}

namespace eval microblog {
    variable NS_NODE urn:xmpp:microblog:0
    variable NS_NOTIFY urn:xmpp:microblog:0+notify
    variable NS_COMMENTS_PREFIX urn:xmpp:microblog:0:comments/
    variable NS_ATOM http://www.w3.org/2005/Atom
    variable NS_THR http://purl.org/syndication/thread/1.0
    variable NS_XHTML http://www.w3.org/1999/xhtml
    variable NS_GEOLOC http://jabber.org/protocol/geoloc
    variable NS_PUBSUB_EVENT http://jabber.org/protocol/pubsub#event
}

# The text of a node and everything under it, in document order.
proc microblog::text_of {node} {
    set out [dict get $node body]
    foreach c [dict get $node children] {
        append out [text_of $c] [dict get $c tail]
    }
    return $out
}

# The Atom <entry/> of an entry dict (see the header). Empty fields are
# left out; the order is the XEP's examples'.
proc microblog::entry_node {entry} {
    variable NS_ATOM
    variable NS_THR
    set e [dict merge {atom_id "" title "" title_type text title_xhtml ""
        content "" content_type text author "" author_jid "" published ""
        updated "" categories {} links {} in_reply_to {} generator ""
        geoloc ""} $entry]
    j entry -ns $NS_ATOM {
        if {[dict get $e author] ne "" || [dict get $e author_jid] ne ""} {
            j author {
                if {[dict get $e author] ne ""} { j name -body [dict get $e author] }
                if {[dict get $e author_jid] ne ""} { j uri -body xmpp:[dict get $e author_jid] }
            }
        }
        if {[dict get $e title_type] eq "xhtml" && [dict get $e title_xhtml] ne ""} {
            j title -type xhtml { j #as-is [dict get $e title_xhtml] }
        } else {
            j title -type text -body [dict get $e title]
        }
        if {[dict get $e content] ne ""} {
            j content -type [dict get $e content_type] -body [dict get $e content]
        }
        foreach l [dict get $e links] {
            set attrs {}
            foreach k {rel title type href ref} {
                if {[dict getdef $l $k ""] ne ""} { lappend attrs -$k [dict get $l $k] }
            }
            j link {*}$attrs
        }
        foreach term [dict get $e categories] { j category -term $term }
        if {[dict get $e atom_id] ne ""} { j id -body [dict get $e atom_id] }
        if {[dict get $e published] ne ""} { j published -body [dict get $e published] }
        if {[dict get $e updated] ne ""} { j updated -body [dict get $e updated] }
        set g [dict get $e generator]
        if {$g ne ""} {
            set attrs {}
            foreach k {uri version} {
                if {[dict getdef $g $k ""] ne ""} { lappend attrs -$k [dict get $g $k] }
            }
            j generator {*}$attrs -body [dict getdef $g name ""]
        }
        foreach r [dict get $e in_reply_to] {
            set attrs {}
            foreach k {ref type href} {
                if {[dict getdef $r $k ""] ne ""} { lappend attrs -$k [dict get $r $k] }
            }
            j in-reply-to -ns $NS_THR {*}$attrs
        }
        if {[dict get $e geoloc] ne ""} { j #as-is [dict get $e geoloc] }
    }
}

# The entry dict of an Atom <entry/>. Whitespace around text is trimmed and
# a link's href loses the whitespace a pretty-printer put inside it (the
# XEP's own reply example breaks one over three lines).
proc microblog::parse_entry {node} {
    variable NS_ATOM
    variable NS_THR
    variable NS_XHTML
    variable NS_GEOLOC
    set atom {apply {{node tag} {
        lindex [xsearch $node $tag -ns http://www.w3.org/2005/Atom] 0
    }}}
    set e [dict create atom_id "" title "" title_type text title_xhtml "" \
        content "" content_type text author "" author_jid "" published "" \
        updated "" categories {} links {} in_reply_to {} generator "" geoloc ""]
    foreach {key tag} {atom_id id published published updated updated} {
        set n [{*}$atom $node $tag]
        if {$n ne ""} { dict set e $key [string trim [dict get $n body]] }
    }
    foreach {key tag} {title title content content} {
        set n [{*}$atom $node $tag]
        if {$n eq ""} continue
        set type [xsearch $n -get @type]
        if {$type eq ""} { set type text }
        dict set e ${key}_type $type
        set div [lindex [xsearch $n div -ns $NS_XHTML] 0]
        if {$type eq "xhtml" && $div ne ""} {
            if {$key eq "title"} { dict set e title_xhtml $div }
            dict set e $key [string trim [text_of $div]]
        } else {
            dict set e $key [string trim [text_of $n]]
        }
    }
    set a [{*}$atom $node author]
    if {$a ne ""} {
        dict set e author [string trim [xsearch $a name -get body]]
        set uri [string trim [xsearch $a uri -get body]]
        if {[string match xmpp:* $uri]} {
            dict set e author_jid [lindex [split [string range $uri 5 end] ?] 0]
        }
    }
    foreach l [xsearch $node link -ns $NS_ATOM] {
        set d {}
        foreach k {rel title type href ref} {
            set v [xsearch $l -get @$k]
            if {$k eq "href"} { set v [regsub -all {\s+} $v ""] }
            if {$v ne ""} { dict set d $k $v }
        }
        if {![dict exists $d rel]} { dict set d rel alternate }
        dict lappend e links $d
    }
    foreach c [xsearch $node category -ns $NS_ATOM] {
        set term [xsearch $c -get @term]
        if {$term ne ""} { dict lappend e categories $term }
    }
    set g [{*}$atom $node generator]
    if {$g ne ""} {
        set d [dict create name [string trim [dict get $g body]]]
        foreach k {uri version} {
            set v [xsearch $g -get @$k]
            if {$v ne ""} { dict set d $k $v }
        }
        dict set e generator $d
    }
    foreach r [xsearch $node in-reply-to -ns $NS_THR] {
        set d {}
        foreach k {ref type href} {
            set v [xsearch $r -get @$k]
            if {$k eq "href"} { set v [regsub -all {\s+} $v ""] }
            if {$v ne ""} { dict set d $k $v }
        }
        dict lappend e in_reply_to $d
    }
    set geo [lindex [xsearch $node geoloc -ns $NS_GEOLOC] 0]
    if {$geo ne ""} { dict set e geoloc $geo }
    return $e
}

# The href of the entry's first <link/> of relation $rel (and title $title
# when given), or "": the comments node is {replies comments}, a repost's
# original {via}, a story's media {enclosure}.
proc microblog::link {entry rel {title ""}} {
    foreach l [dict getdef $entry links {}] {
        if {[dict getdef $l rel ""] ne $rel} continue
        if {$title ne "" && [dict getdef $l title ""] ne $title} continue
        return [dict getdef $l href ""]
    }
    return ""
}

# <feed/>: the node's own metadata, published as item 0 (XEP-0277 §5). A
# feed dict: title atom_id updated author author_jid, and for a comments
# node start {href ref}: the post it is about.
proc microblog::feed_node {feed} {
    variable NS_ATOM
    set f [dict merge {title "" atom_id "" updated "" author "" author_jid ""
        start ""} $feed]
    j feed -ns $NS_ATOM {
        j title -body [dict get $f title]
        if {[dict get $f atom_id] ne ""} { j id -body [dict get $f atom_id] }
        if {[dict get $f updated] ne ""} { j updated -body [dict get $f updated] }
        if {[dict get $f author] ne "" || [dict get $f author_jid] ne ""} {
            j author {
                if {[dict get $f author] ne ""} { j name -body [dict get $f author] }
                if {[dict get $f author_jid] ne ""} { j uri -body xmpp:[dict get $f author_jid] }
            }
        }
        set s [dict get $f start]
        if {$s ne ""} {
            j link -rel start -href [dict get $s href] -ref [dict getdef $s ref ""]
        }
    }
}

proc microblog::parse_feed {node} {
    variable NS_ATOM
    set f [dict create title "" atom_id "" updated "" author "" author_jid "" start ""]
    foreach {key tag} {title title atom_id id updated updated} {
        set n [lindex [xsearch $node $tag -ns $NS_ATOM] 0]
        if {$n ne ""} { dict set f $key [string trim [text_of $n]] }
    }
    set a [lindex [xsearch $node author -ns $NS_ATOM] 0]
    if {$a ne ""} {
        dict set f author [string trim [xsearch $a name -get body]]
        set uri [string trim [xsearch $a uri -get body]]
        if {[string match xmpp:* $uri]} { dict set f author_jid [string range $uri 5 end] }
    }
    set s [lindex [xsearch $node link -ns $NS_ATOM @rel start] 0]
    if {$s ne ""} {
        dict set f start [dict create href [regsub -all {\s+} [xsearch $s -get @href] ""] \
            ref [xsearch $s -get @ref]]
    }
    return $f
}

# A pubsub <item id/> holding an entry dict's <entry/>.
proc microblog::item_node {id entry} {
    j item -id $id { j #as-is [microblog::entry_node $entry] }
}

# The microblog items of a pubsub#event (a <message/> or its <event/>):
# {id I publisher P entry E} each, publisher "" when the service named
# none. Items of any other node, and items with no <entry/>, are left out;
# whether the sender may publish to us is the caller's (pubsub.tcl's
# -contacts), never this proc's.
proc microblog::parse_items {node} {
    variable NS_NODE
    variable NS_ATOM
    variable NS_PUBSUB_EVENT
    if {[dict get $node tag] ne "event"} {
        set node [lindex [xsearch $node event -ns $NS_PUBSUB_EVENT] 0]
        if {$node eq ""} { return {} }
    }
    set out {}
    foreach items [xsearch $node items @node $NS_NODE] {
        foreach item [xsearch $items item] {
            set entry [lindex [xsearch $item entry -ns $NS_ATOM] 0]
            if {$entry eq ""} continue
            lappend out [dict create id [xsearch $item -get @id] \
                publisher [xsearch $item -get @publisher] \
                entry [parse_entry $entry]]
        }
    }
    return $out
}

# The comments node of a post: urn:xmpp:microblog:0:comments/<item id>.
proc microblog::comments_node {itemId} {
    variable NS_COMMENTS_PREFIX
    return $NS_COMMENTS_PREFIX$itemId
}

# xmpp:<jid>?;node=<node>;item=<id>, an item's URI (XEP-0060 §12.21's
# query type, RFC 5122), as the XEP's links write it.
proc microblog::item_uri {jid node id} {
    set uri "xmpp:$jid?;node=[::tacky::UriEncode $node]"
    if {$id ne ""} { append uri ";item=[::tacky::UriEncode $id]" }
    return $uri
}

# {jid J node N item I} of such a URI (whitespace inside it ignored), or ""
# for one that is not an xmpp: URI naming a node. Read by roster.tcl's one
# RFC 5122 reader (::tacky::XmppUri); the XEP's URIs have an empty query
# type, so node and item are its parameters.
proc microblog::parse_item_uri {uri} {
    set uri [regsub -all {\s+} $uri ""]
    if {[catch {::tacky::XmppUri $uri} u]} { return "" }
    set p [dict get $u params]
    set node [dict getdef $p node ""]
    if {[dict get $u jid] eq "" || $node eq ""} { return "" }
    dict create jid [dict get $u jid] node $node item [dict getdef $p item ""]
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

    # Since 1.1.6: retract one's own comment from a post's comments node
    # (a pubsub retract of that item, on the service the post's
    # <link rel='replies'/> names).
    tackymethod retract_comment {args} {
        tacky_not_implemented "microblog retract_comment" XEP-0277 1.1.6
    }

    tackymethod subscribe {args} {
        tacky_not_implemented "microblog subscribe" XEP-0277
    }

    tackymethod unsubscribe {args} {
        tacky_not_implemented "microblog unsubscribe" XEP-0277
    }

    # --- Hooks of the implementation to come (skeleton since 1.1.6) -------
    # Nothing calls these and nothing registers them: no pubsub handler is
    # installed for urn:xmpp:microblog:0 and no +notify is advertised, so a
    # client behaves as one without the module.

    # The pubsub handler for urn:xmpp:microblog:0 and its comments nodes
    # (registered with -contacts): each item through parse_items, filed by
    # StorePost and announced as <Post> or <Comment>; a retract as
    # <Retracted>.
    method OnEvent {from stanza} {}

    # File a post or comment (an entry dict, its node's owner and item id)
    # in the store's microblog table, which does not exist yet.
    method StorePost {jid node id entry} {}

    # Drop a retracted post or comment from the store.
    method ForgetPost {jid node id} {}
}
