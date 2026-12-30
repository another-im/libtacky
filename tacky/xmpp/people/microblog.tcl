if 0 {
    tacky_microblog - XEP-0277 Microblogging over XMPP (0.6.5, Deferred) as
    the microblog profile of XEP-0472 Pubsub Social Feed (0.2.1), with
    XEP-0470 Pubsub Attachments (0.2.0). Reserved in the wire API at
    0.9.9-alpha6, the Atom procs below since 1.1.6, implemented since
    1.2.0 over the pubsub module's generic client (pubsub.tcl).

    A feed is any pubsub node holding Atom entries (RFC 4287): a person's
    urn:xmpp:microblog:0 PEP node, read by contacts through +notify (which
    is advertised, with urn:xmpp:pubsub-social-feed:1) and by anyone else
    through a subscription, or a node on a pubsub service, a community's
    feed (create_feed: the base profile, itemreply publisher). Every call
    takes -jid (the feed's service, our own PEP service by default) and
    -node (urn:xmpp:microblog:0 by default).

    A post's text is <title/>, a longer one <content/>; a reply names what
    it answers with <thr:in-reply-to/> (RFC 4685), a repost the original
    with <link rel='via'/>, media <link rel='enclosure'/>. Each new post of
    ours gets a comments node, urn:xmpp:microblog:0:comments/<id> on
    pubsub.<our domain> (access and publish model open, linked by <link
    rel='replies' title='comments'/>), and, once published, an attachments
    node urn:xmpp:pubsub-attachments:1/<its xmpp: URI> on the feed's
    service (publish model open, XEP-0470 §5.1); we follow both (pubsub
    kinds `comments` and `attachments`, kept with the post's URI), and the
    comments node of a post we comment on. Retracting a post deletes both.
    Our own microblog is published with publish-options (access model,
    persist_items, notify_retract, send_last_published_item never,
    max_items max) through pubsub publishItem's recovery, and after our
    first new post there its XEP-0277 §5 metadata item (id 0, a <feed/>)
    when the node lacks one (since 1.3.0); `feed` reads that item.
    The services hold the posts; since 1.3.0 the account's store keeps a
    copy of the feeds it reads as its own (our microblog, a contact's, one
    followed: StoreOk), at most MaxStored per feed, the oldest dropped,
    and MaxStoredBytes a post (a bigger one told, not kept), in
    the PEP item table (pep_items: the feed's service as publisher, its
    node, the item id; our own microblog's payload the <entry/>, as the
    backup reads it, any other feed's the whole <item/> with its publisher
    stamp). Filled from the notifications and from `posts` reads; `posts`
    and `posts_page` answer from it while the account is not connected,
    and <Post> is told for a post new to it or changed, never twice for the
    same item (a resent last item, a read of what a notification brought).
    A retract and an unsubscribe take a feed's copy away, and a purge or
    delete of the feed takes all of it, a read of its newest posts what
    it shows gone (since 1.3.0, each told <Retracted>).

    Who may send us a microblog event: our own account, a roster contact,
    or a feed we subscribed to (pubsub's -allowed and its kept
    subscriptions); a comments or attachments node only when we follow it.
    A post's author is the publisher's word unless the service stamps the
    item (MicroblogPost.verified); an attachment item is taken only when
    its id is its publisher's bare JID (XEP-0470 §4.1.1): as the service
    stamps it (`publisher`, which our attachments nodes ask for with
    pubsub#itemreply publisher), or, unstamped, from a service that says
    it checks that itself (urn:xmpp:pubsub-attachments:1 in its
    disco#info, §4.4-4.5); any other is dropped with a debug line (since
    1.2.10: before, an unstamped item was the publisher's word, and on
    Prosody another JID's item under our id was listed as ours, interop
    #29 wave 3).

    Tacky API (since 1.2.0; FEED is ?-jid S? ?-node N?):
        microblog publish -acc A FEED -title T ?-content C|-xhtml X? ?-id I?
            ?-reply_to URI? ?-via URI? ?-links L? ?-enclosures L?
            ?-categories L? ?-comments 0|1? ?-access M?
            ?-geoloc {LAT LON}?                          -> the item id
        microblog retract -acc A FEED -id I              -> ""
        microblog posts -acc A FEED ?-max M? ?-before I|-after I?
                                                         -> list of MicroblogPost
        microblog posts_page (the same)                  -> MicroblogPage
        microblog comments -acc A FEED -id I ?-max M? ?-before I?
        microblog comment -acc A FEED -id I -content T   -> the comment's id
        microblog retract_comment -acc A FEED -id I -comment C
        microblog subscribe / unsubscribe -acc A FEED    -> state / ""
        microblog react -acc A FEED -id I|-item I ?-reactions L? ?-noticed 0|1?
        microblog attachments -acc A FEED -id I|-item I  -> list of MicroblogAttachment
        microblog feed -acc A FEED                       -> MicroblogFeed
        microblog feeds -acc A ?-jid S?                  -> list of MicroblogFeed
        microblog create_feed -acc A ?-jid S? ?-node N? -title T
            ?-description D? ?-access M? ?-publish M?    -> the node

    Events:
        microblog <Post> -jid -node -post        microblog <Retracted> -jid -node -id
        microblog <Comment> -jid -node -id -comment
        microblog <CommentRetracted> -jid -node -id -comment
        microblog <Attachments> -jid -node -id -attachment

    The pure procs (tests/client/test_stubs_social.tcl reads the XEP's
    examples through them):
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
        microblog::xhtml_clean div       -> the <div/> with XEP-0071's
                                            recommended elements alone, or ""

    An entry dict: atom_id title title_type (text|xhtml) title_xhtml (the
    <div/> node when xhtml) content content_type content_xhtml (the same,
    since 1.3.0) author author_jid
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

# XEP-0071's recommended profile (§7): the only elements an XHTML post
# keeps, and per element the attributes, each checked by XhtmlAttr. What
# else the markup holds is unwrapped to its text, but for the elements
# whose text is no text (script, style) and any foreign namespace, which go
# whole. Bounded: MaxXhtmlElements elements, MaxXhtmlDepth deep (deeper is
# text), MaxXhtmlText characters of text.
namespace eval microblog {
    variable XHTML_KEEP {a {href} blockquote {} br {} cite {} em {} img {src alt}
        li {} ol {} p {} span {} strong {} ul {}}
    variable XHTML_DROP {script style head title object embed iframe template}
    variable MaxXhtmlElements 1000
    variable MaxXhtmlDepth 32
    variable MaxXhtmlText 32768
    variable MaxXhtmlInput 65536
}

# The sanitised copy of an XHTML <div/> (an Atom title or content's,
# XEP-0277 §2.3.1), a <div xmlns='http://www.w3.org/1999/xhtml'/> holding
# XEP-0071's recommended elements alone, or "" when nothing is left.
proc microblog::xhtml_clean {div} {
    variable NS_XHTML
    set budget [dict create elements 0 text 0]
    set pieces {}
    if {[dict getdef $div ns ""] eq $NS_XHTML} {
        set pieces [XhtmlInner $div 1 budget]
    }
    set out [XhtmlNode div {} $pieces]
    if {[string trim [text_of $out]] eq "" && ![llength [dict get $out children]]} { return "" }
    return $out
}

# The pieces ({text T} or {node N}) of an element's contents, cleaned.
proc microblog::XhtmlInner {n depth budgetVar} {
    upvar 1 $budgetVar budget
    set out [XhtmlText [dict get $n body] budget]
    foreach c [dict get $n children] {
        lappend out {*}[XhtmlPieces $c $depth budget]
        lappend out {*}[XhtmlText [dict get $c tail] budget]
    }
    return $out
}

proc microblog::XhtmlText {text budgetVar} {
    upvar 1 $budgetVar budget
    variable MaxXhtmlText
    if {$text eq ""} { return {} }
    set left [expr {$MaxXhtmlText - [dict get $budget text]}]
    if {$left <= 0} { return {} }
    set text [string range $text 0 $left-1]
    dict incr budget text [string length $text]
    list [list text $text]
}

# One element as pieces: itself, cleaned, when the profile keeps it and
# the bounds allow; else its contents; nothing for a dropped one.
proc microblog::XhtmlPieces {n depth budgetVar} {
    upvar 1 $budgetVar budget
    variable NS_XHTML
    variable XHTML_KEEP
    variable XHTML_DROP
    variable MaxXhtmlElements
    variable MaxXhtmlDepth
    set tag [string tolower [dict get $n tag]]
    if {[dict getdef $n ns ""] ne $NS_XHTML || $tag in $XHTML_DROP} { return {} }
    set inner [XhtmlInner $n [expr {$depth + 1}] budget]
    if {![dict exists $XHTML_KEEP $tag] || $depth > $MaxXhtmlDepth
            || [dict get $budget elements] >= $MaxXhtmlElements} {
        return $inner
    }
    dict incr budget elements
    set attrs {}
    dict for {k v} [dict getdef $n attrs {}] {
        set k [string tolower $k]
        if {$k in [dict get $XHTML_KEEP $tag] && [XhtmlAttr $k $v]} { dict set attrs $k $v }
    }
    list [list node [XhtmlNode $tag $attrs $inner]]
}

# An attribute's value is kept: a link to http(s), xmpp or mailto, a
# picture from http(s), alt text of at most 1024 characters.
proc microblog::XhtmlAttr {name value} {
    switch -- $name {
        href {
            expr {[string length $value] <= 2048
                && [regexp -nocase {^(https?://|xmpp:|mailto:)[^\s<>"]+$} $value]}
        }
        src {
            expr {[string length $value] <= 2048 && [regexp -nocase {^https?://[^\s<>"]+$} $value]}
        }
        alt { expr {[string length $value] <= 1024} }
        default { return 0 }
    }
}

# A post's link a host may be handed (links, enclosures, via): an http(s)
# URL or an xmpp: URI, at most 2048 characters; a javascript:, file: or
# data: one, which a host's link view could run or open, is none.
proc microblog::HostHref {href} {
    expr {$href ne "" && [string length $href] <= 2048
        && [regexp -nocase {^(https?://|xmpp:)[^\s<>"]+$} $href]}
}

proc microblog::XhtmlNode {tag attrs pieces} {
    variable NS_XHTML
    set body ""
    set children {}
    foreach p $pieces {
        lassign $p kind v
        if {$kind eq "text"} {
            if {[llength $children]} {
                set last [lindex $children end]
                dict append last tail $v
                lset children end $last
            } else {
                append body $v
            }
        } else {
            lappend children [dict replace $v tail ""]
        }
    }
    dict create tag $tag ns $NS_XHTML attrs $attrs children $children body $body tail ""
}

# The <div/> of markup a host hands publish's -xhtml: a <div/> in the XHTML
# namespace as it is, anything else (a fragment, an element of another
# name) put inside one; cleaned (xhtml_clean). An error for markup that
# does not parse, is too long, or leaves nothing.
proc microblog::xhtml_arg {markup} {
    variable NS_XHTML
    variable MaxXhtmlInput
    if {[string length $markup] > $MaxXhtmlInput} { error "-xhtml is over $MaxXhtmlInput characters" }
    set m [string trim $markup]
    set div ""
    if {![catch {::tacky::core::xml::parse $m} n] && [dict get $n tag] eq "div"
            && [dict getdef $n ns ""] eq $NS_XHTML} {
        set div $n
    } elseif {[catch {::tacky::core::xml::parse "<div xmlns='$NS_XHTML'>$m</div>"} div]} {
        error "-xhtml is not XHTML markup"
    }
    set clean [xhtml_clean $div]
    if {$clean eq ""} { error "-xhtml holds no text XEP-0071 keeps" }
    return $clean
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
                if {[dict get $e author_jid] ne ""} { j uri -body xmpp:[::tacky::XmppUriPath [dict get $e author_jid]] }
            }
        }
        if {[dict get $e title_type] eq "xhtml" && [dict get $e title_xhtml] ne ""} {
            j title -type xhtml { j #as-is [dict get $e title_xhtml] }
        } else {
            j title -type text -body [dict get $e title]
        }
        if {[dict get $e content_type] eq "xhtml" && [dict getdef $e content_xhtml ""] ne ""} {
            j content -type xhtml { j #as-is [dict get $e content_xhtml] }
        } elseif {[dict get $e content] ne ""} {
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
        content "" content_type text content_xhtml "" author "" author_jid "" published "" \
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
            dict set e ${key}_xhtml $div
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
            catch {dict set e author_jid [::tacky::LinkJid [::tacky::XmppUriPathJid [lindex [split [string range $uri 5 end] ?] 0]]]}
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
                if {[dict get $f author_jid] ne ""} { j uri -body xmpp:[::tacky::XmppUriPath [dict get $f author_jid]] }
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
        if {[string match xmpp:* $uri]} {
            catch {dict set f author_jid [::tacky::LinkJid [::tacky::XmppUriPathJid [string range $uri 5 end]]]}
        }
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
    set uri "xmpp:[::tacky::XmppUriPath $jid]?;node=[::tacky::UriEncode $node]"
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
    if {$node eq "" || [catch {::tacky::LinkJid [dict get $u jid]} jid]} { return "" }
    dict create jid $jid node $node item [dict getdef $p item ""]
}

tacky::type tacky_microblog {
    option -client -readonly yes

    typevariable NS urn:xmpp:microblog:0
    typevariable NS_FEED urn:xmpp:pubsub-social-feed:1
    typevariable NS_ATOM http://www.w3.org/2005/Atom
    typevariable NS_ATTACH urn:xmpp:pubsub-attachments:1
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    typevariable NS_DISCO_ITEMS http://jabber.org/protocol/disco#items
    # The pubsub#type values of a social feed (XEP-0472 §5, XEP-0277,
    # XEP-0501): what `feeds` lists.
    typevariable SOCIAL_TYPES {urn:xmpp:pubsub-social-feed:1 urn:xmpp:microblog:0
        urn:xmpp:pubsub-social-feed:gallery:1 urn:xmpp:pubsub-social-feed:stories:0}
    typevariable ACCESS_MODELS {open presence roster authorize whitelist}
    typevariable GALLERY urn:xmpp:pubsub-social-feed:gallery:1
    typevariable PUBLISH_MODELS {publishers subscribers open}
    typevariable DefaultMax 20
    typevariable MaxPage 200
    # The nodes of a service `feeds` asks about, at most.
    typevariable MaxFeeds 64
    # XEP-0470's reactions on one item by one JID, and one's length.
    typevariable MaxReactions 32
    typevariable MaxReactionBytes 64
    # A payload-less notification's items fetched, at most, per notification.
    typevariable MaxFetched 32
    # Posts kept in the store per feed, the newest, and the bytes of one
    # kept post at most: a bigger one is told but not kept (a stanza may be
    # 1 MiB, and 512 of those a feed).
    typevariable MaxStored 512
    typevariable MaxStoredBytes 65536

    variable client

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # A contact's microblog comes by +notify; one followed explicitly
        # (subscribe) by its subscription; ours from any of our devices.
        $client pubsub handler $NS -allowed [mymethod MayPublish] [mymethod OnFeedEvent]
        $client pubsub old $NS hand
        $client pubsub kind feed [mymethod OnFeedEvent]
        $client pubsub kind comments [mymethod OnCommentsEvent]
        $client pubsub kind attachments [mymethod OnAttachmentsEvent]
        $client caps addFeature $NS+notify
        $client caps addFeature $NS_FEED
    }

    destructor {
        catch {$client pubsub unhandler $NS}
        foreach k {feed comments attachments} { catch {$client pubsub kind $k ""} }
    }

    # -- helpers ---------------------------------------------------------------

    # The feed a call names: {service node}, our own microblog by default.
    method FeedOf {who args} {
        set service [string trim [dict getdef $args -jid ""]]
        if {$service eq ""} {
            set service [$client bare]
        } elseif {![jid valid $service] || [jid resource $service] ne ""} {
            error "microblog $who: not a bare JID: \"$service\""
        } else {
            set service [jid norm $service]
        }
        set node [dict getdef $args -node ""]
        if {$node eq ""} { set node $NS }
        list $service $node
    }

    proc Answer {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    proc Fail {onerror msg} {
        if {$onerror ne ""} {
            {*}$onerror $msg
        } else {
            jlog warn "microblog: $msg"
        }
    }

    proc Now {} { clock format [tacky::clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }

    proc NewId {} { binary encode hex [::tacky::crypto::random 12] }

    proc Seconds {stamp} {
        set us [ParseTimestamp $stamp]
        expr {$us eq "" ? 0 : $us / 1000000}
    }

    proc Absent {msg} {
        expr {[string match "*: item-not-found" $msg]}
    }

    # The comments service of our posts: pubsub.<our domain> (XEP-0277 §6).
    method CommentsService {} { return pubsub.[jid domain [$client bare]] }

    # XEP-0470 §5.1: the attachments node of an item.
    proc AttachmentsNode {service node id} {
        return $::tacky_microblog::NS_ATTACH/[microblog::item_uri $service $node $id]
    }

    # Whether $bare may send us its urn:xmpp:microblog:0 events: a roster
    # contact, or one whose microblog we subscribed to.
    method MayPublish {bare} {
        if {![catch {$client roster itemOf $bare} item] && $item ne ""} { return 1 }
        expr {[$client pubsub subscribed $bare $NS] ne "-"}
    }

    # A MicroblogPost of a pubsub <item/> of $node on $service, "" when it
    # holds no Atom entry.
    method PostView {service node item} {
        set entryNode [lindex [xsearch $item entry -ns $NS_ATOM] 0]
        if {$entryNode eq ""} { return "" }
        set e [microblog::parse_entry $entryNode]
        set id [xsearch $item -get @id]
        set publisher [xsearch $item -get @publisher]
        set links {}
        set enclosures {}
        foreach l [dict get $e links] {
            set href [dict getdef $l href ""]
            if {![microblog::HostHref $href]} continue
            switch -- [dict getdef $l rel ""] {
                alternate - related { lappend links $href }
                enclosure { lappend enclosures $href }
            }
        }
        # comments and reply_to are xmpp: item URIs, as the schema says: a
        # link of another scheme (a hostile post's http://) is none.
        set replyTo ""
        foreach r [dict get $e in_reply_to] {
            set href [dict getdef $r href ""]
            if {[microblog::parse_item_uri $href] ne ""} { set replyTo $href; break }
        }
        set comments [microblog::link $e replies comments]
        if {[microblog::parse_item_uri $comments] eq ""} { set comments "" }
        set place [expr {[dict get $e geoloc] eq "" ? "" : [geoloc_parse [dict get $e geoloc]]}]
        # The markup sanitised (XEP-0071's recommended profile): the
        # content's, else the title's.
        set xhtml ""
        foreach k {content_xhtml title_xhtml} {
            if {[dict get $e $k] eq ""} continue
            set clean [microblog::xhtml_clean [dict get $e $k]]
            if {$clean ne ""} { set xhtml [::tacky::core::xml::write $clean]; break }
        }
        set v [dict create id $id jid $service node $node \
            atom_id [dict get $e atom_id] title [dict get $e title] \
            content [dict get $e content] xhtml $xhtml \
            author [dict get $e author] author_jid [dict get $e author_jid] \
            publisher $publisher \
            verified [Verified [dict get $e author_jid] $publisher $service] \
            published [Seconds [dict get $e published]] \
            updated [Seconds [dict get $e updated]] \
            categories [dict get $e categories] links $links enclosures $enclosures \
            comments $comments \
            reply_to $replyTo via [expr {[microblog::HostHref [set via [microblog::link $e via]]] ? $via : ""}] \
            uri [microblog::item_uri $service $node $id]]
        if {$place ne ""} {
            dict set v lat [dict get $place lat]
            dict set v lon [dict get $place lon]
        }
        return $v
    }

    # The Atom author is the publisher's word: verified when the service
    # stamps the item with the same bare JID, or, on a service that names
    # no publisher, when it is the service itself (a person's PEP node).
    proc Verified {author publisher service} {
        if {$author eq "" || [catch {jid norm [jid bare $author]} a]} { return 0 }
        if {$publisher ne ""} {
            if {[catch {jid norm [jid bare $publisher]} p]} { return 0 }
            return [expr {$a eq $p}]
        }
        expr {$a eq [jid norm $service]}
    }

    # The items of an Items answer that hold an entry, as MicroblogPosts.
    method Views {service node page} {
        set out {}
        foreach i [dict get $page items] {
            set item [ItemNode [dict get $i id] [dict get $i publisher] [dict get $i payload]]
            set v [$self PostView $service $node $item]
            if {$v ne ""} { lappend out $v }
        }
        return $out
    }

    # An <item/> again from a PubsubItem view (pubsub Items answers those).
    proc ItemNode {id publisher payload} {
        set attrs [list -id $id]
        if {$publisher ne ""} { lappend attrs -publisher $publisher }
        j item {*}$attrs {
            if {$payload ne ""} { j #as-is [::tacky::core::xml::parse $payload] }
        }
    }

    proc ByPublished {order posts} {
        lsort -integer -$order -index 1 [lmap p $posts { list $p [dict get $p published] }]
    }

    proc Sorted {order posts} {
        lmap pair [ByPublished $order $posts] { lindex $pair 0 }
    }

    # The page arguments of posts and comments: {max M ?before B?}.
    proc Page {who args} {
        set max [dict getdef $args -max $::tacky_microblog::DefaultMax]
        if {![string is entier -strict $max] || $max < 1} {
            error "microblog $who: -max is not a positive number: \"$max\""
        }
        if {$max > $::tacky_microblog::MaxPage} { set max $::tacky_microblog::MaxPage }
        set page [dict create max $max]
        if {[dict getdef $args -before ""] ne "" && [dict getdef $args -after ""] ne ""} {
            error "microblog $who: -before and -after page two ways: give one"
        }
        foreach k {before after} {
            if {[dict getdef $args -$k ""] ne ""} { dict set page $k [dict get $args -$k] }
        }
        return $page
    }

    # -- the store (since 1.3.0) ------------------------------------------------

    # Whether $service's $node is a feed whose posts the store keeps: our
    # own, a contact's microblog, or one we follow.
    method StoreOk {service node} {
        if {$service eq [$client bare]} { return 1 }
        if {$node eq $NS && [$self MayPublish $service]} { return 1 }
        expr {[$client pubsub subscribed $service $node] ne "-"}
    }

    method Online {} { expr {![catch {$client conn state} st] && $st eq "connected"} }

    # The <item/>s of $service's $node posts that are new to the store or
    # changed are kept, and their MicroblogPosts answered, in the order
    # given; an item that is no post is left out, one over MaxStoredBytes
    # told and not kept (a copy kept before goes). The oldest past
    # MaxStored go.
    method Keep {service node items} {
        set store [$client store]
        set acc [$client account_id]
        set own [expr {$service eq [$client bare]}]
        set ops {}
        set out {}
        foreach item $items {
            set v [$self PostView $service $node $item]
            if {$v eq ""} continue
            set id [dict get $v id]
            set payload [StoredPayload $own $item]
            if {[catch {$store pep_item_text $acc $service $node $id} old]} { set old "" }
            if {$old eq $payload} continue
            set bytes [encoding convertto utf-8 $payload]
            if {[string length $bytes] > $MaxStoredBytes} {
                jlog debug "microblog: post $id of $node on $service over $MaxStoredBytes bytes, told but not kept"
                if {$old ne ""} { lappend ops [::tacky::core::storage::op_pep_remove $acc $service $node $id] }
                lappend out $v
                continue
            }
            lappend ops [::tacky::core::storage::op_pep_put $acc $service $node $id \
                $bytes [expr {[dict get $v published] * 1000}]]
            lappend out $v
        }
        if {[llength $ops]} {
            if {[catch {$store commit $ops} err]} {
                jlog warn "microblog: posts of $node on $service not kept: $err"
            } else {
                $self Bound $service $node
            }
        }
        return $out
    }

    proc StoredPayload {own item} {
        if {$own} {
            set entry [lindex [xsearch $item entry -ns $::microblog::NS_ATOM] 0]
            return [::tacky::core::xml::write $entry]
        }
        set attrs [list -id [xsearch $item -get @id]]
        set by [xsearch $item -get @publisher]
        if {$by ne ""} { lappend attrs -publisher $by }
        # In pubsub's namespace: a stored payload is parsed as a root.
        ::tacky::core::xml::write [j item -ns $::tacky_microblog::NS_PUBSUB {*}$attrs {
            j #as-is [lindex [xsearch $item entry -ns $::microblog::NS_ATOM] 0]
        }]
    }

    # The feed's kept posts past MaxStored go, the oldest: their ids asked
    # alone, no payload read.
    method Bound {service node} {
        set store [$client store]
        set acc [$client account_id]
        if {[catch {$store pep_item_ids $acc $service $node $MaxStored} rows]} return
        set ops {}
        foreach {id at} $rows {
            lappend ops [::tacky::core::storage::op_pep_remove $acc $service $node $id]
        }
        if {[llength $ops]} { catch {$store commit $ops} }
    }

    method Forget {service node id} {
        catch {[$client store] commit [list [::tacky::core::storage::op_pep_remove \
            [$client account_id] $service $node $id]]}
    }

    # Every kept post of a feed goes, each told as <Retracted>: the feed
    # was purged or deleted.
    method ForgetFeed {service node} {
        set store [$client store]
        set acc [$client account_id]
        if {[catch {$store pep_item_ids $acc $service $node} rows] || ![llength $rows]} return
        if {[catch {$store commit [list [::tacky::core::storage::op_pep_clear $acc $service $node]]}]} return
        foreach {id at} $rows {
            $client emit microblog <Retracted> -jid $service -node $node -id $id
        }
    }

    # The kept posts a read of the newest shows gone (a retraction while
    # we were away sends no event later): an answer
    # holding the whole feed (its RSM count no more than it holds, or,
    # without one, fewer posts than asked) shows every kept post it lacks
    # gone; any other holds every post published from its oldest on, so a
    # kept one in that range it lacks is. Each goes and is told as
    # <Retracted>. A page asked by before, after or ids says nothing of
    # what it does not hold. `published` is the publisher's word: an entry
    # stamped long ago widens the range, dropping kept copies of that
    # feed's posts that are still there (a read brings them back); the
    # store is a copy, the service the truth.
    method Reconcile {service node page max} {
        set store [$client store]
        set acc [$client account_id]
        if {[catch {$store pep_item_ids $acc $service $node} rows] || ![llength $rows]} return
        set present {}
        set oldest ""
        foreach i [dict get $page items] {
            dict set present [dict get $i id] 1
            set item [ItemNode [dict get $i id] [dict get $i publisher] [dict get $i payload]]
            set v [$self PostView $service $node $item]
            if {$v eq ""} continue
            set at [expr {[dict get $v published] * 1000}]
            if {$oldest eq "" || $at < $oldest} { set oldest $at }
        }
        set n [llength [dict get $page items]]
        set count [dict getdef $page count ""]
        set whole [expr {[::tacky::xmpp::isint $count] ? $count <= $n : $n < $max}]
        if {!$whole && $oldest eq ""} return
        set gone {}
        foreach {id at} $rows {
            if {[dict exists $present $id]} continue
            if {$whole || ($at ne "" && $at >= $oldest)} { lappend gone $id }
        }
        if {![llength $gone]} return
        if {[catch {$store commit [lmap id $gone {
                ::tacky::core::storage::op_pep_remove $acc $service $node $id
            }]}]} return
        foreach id $gone {
            $client emit microblog <Retracted> -jid $service -node $node -id $id
        }
    }

    # The kept posts of a feed, newest first.
    method StoredPosts {service node} {
        if {[catch {[$client store] pep_items_newest [$client account_id] $service $node} rows]} {
            return {}
        }
        set out {}
        foreach {id payload at} $rows {
            if {[catch {::tacky::core::xml::parse [encoding convertfrom utf-8 $payload]} n]} continue
            if {[dict get $n tag] eq "item"} {
                set item [dict replace $n attrs [dict merge [dict get $n attrs] [list id $id]]]
            } else {
                set item [j item -id $id { j #as-is $n }]
            }
            set v [$self PostView $service $node $item]
            if {$v ne ""} { lappend out $v }
        }
        return $out
    }

    # A page of the kept posts, newest first: at most max, the next ones
    # (older) after after's, or the ones just before before's (newer), so
    # a host walking with after = last meets every kept post once and
    # before = first steps back.
    # {posts first last count}.
    method StoredPage {service node page} {
        set all [Sorted decreasing [$self StoredPosts $service $node]]
        set ids [lmap p $all { dict get $p id }]
        set max [dict get $page max]
        if {[dict exists $page after]} {
            set i [lsearch -exact $ids [dict get $page after]]
            set list [expr {$i < 0 ? {} : [lrange $all $i+1 $i+$max]}]
        } elseif {[dict exists $page before]} {
            set i [lsearch -exact $ids [dict get $page before]]
            set list [expr {$i <= 0 ? {} : [lrange $all [expr {max(0, $i - $max)}] $i-1]}]
        } else {
            set list [lrange $all 0 $max-1]
        }
        set first [if {[llength $list]} {dict get [lindex $list 0] id}]
        set last [if {[llength $list]} {dict get [lindex $list end] id}]
        dict create posts $list first $first last $last count [llength $all]
    }

    # A read's items kept where the feed is one the store keeps, and the
    # new ones told; with $asked (the read's page arguments) a read of the
    # newest posts also drops the kept ones it shows gone (Reconcile).
    method KeepRead {service node page {asked ""}} {
        if {![$self StoreOk $service $node]} return
        if {$asked ne "" && ![dict exists $asked before] && ![dict exists $asked after]} {
            $self Reconcile $service $node $page [dict get $asked max]
        }
        set items [lmap i [dict get $page items] {
            ItemNode [dict get $i id] [dict get $i publisher] [dict get $i payload]
        }]
        foreach v [$self Keep $service $node $items] {
            $client emit microblog <Post> -jid $service -node $node -post $v
        }
    }

    # -- publishing ------------------------------------------------------------

    method publish {args} {
        lassign [$self FeedOf publish {*}$args] service node
        set title [dict getdef $args -title ""]
        if {[string trim $title] eq ""} { error "microblog publish: -title is required" }
        set access [dict getdef $args -access presence]
        if {$access ni $ACCESS_MODELS} {
            error "microblog publish: -access is one of [join $ACCESS_MODELS {, }], not \"$access\""
        }
        if {[dict exists $args -geoloc]} { GeolocArg [dict get $args -geoloc] }
        if {[dict getdef $args -xhtml ""] ne ""} {
            if {[dict getdef $args -content ""] ne ""} {
                error "microblog publish: -content and -xhtml are the one <content/>: give one"
            }
            if {[catch {microblog::xhtml_arg [dict get $args -xhtml]} div]} {
                error "microblog publish: $div"
            }
            # Checked here, built again where the entry is.
            dict set args -xhtml [::tacky::core::xml::write $div]
        }
        foreach k {-reply_to -via} {
            set u [dict getdef $args $k ""]
            if {$u ne "" && [microblog::parse_item_uri $u] eq ""} {
                error "microblog publish: $k is not an xmpp: item URI: \"$u\""
            }
        }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog publish \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set go [mymethod PublishChecked $service $node $args $command $onerror]
        set pics [lmap u [dict getdef $args -enclosures {}] { if {$u eq ""} continue; set u }]
        if {[llength $pics] || ($service eq [$client bare] && $node eq $NS)} {
            {*}$go
            return
        }
        # XEP-0472 §5.3: every item of a gallery carries a picture, an
        # enclosure; a text-only post is refused before it goes (since
        # 1.3.0). The node's disco#info is kept for the session.
        ::tacky::disco::ask $client $service \
            [list apply {{go onerror service node stanza} {
                set type [xsearch $stanza query x field @var pubsub#type value -get body]
                if {[xsearch $stanza -get @type] eq "result"
                        && [string trim $type] eq $::tacky_microblog::GALLERY} {
                    ::tacky_microblog::Fail $onerror \
                        "microblog publish: $node on $service is a gallery: a post there needs a picture (-enclosures)"
                    return
                }
                {*}$go
            }} $go $onerror $service $node] -node $node
    }

    method PublishChecked {service node args command onerror} {
        set id [dict getdef $args -id ""]
        if {$id eq ""} {
            $self PublishPrepared $service $node [NewId] $args "" "" $command $onerror
            return
        }
        # An edit: the post keeps its <published/> and its comments node.
        $client pubsub Items $service $node {} [list $id] \
            [mymethod OnEditFetched $service $node $id $args $command $onerror] \
            [list apply {{self service node id args command onerror msg} {
                $self PublishPrepared $service $node $id $args "" "" $command $onerror
            }} $self $service $node $id $args $command $onerror]
    }

    # XEP-0277 §6: a post's place as XEP-0080's <geoloc/> in the entry,
    # from -geoloc {LAT LON} (decimal degrees, WGS84); {} for
    # none, an error for anything else.
    proc GeolocArg {value} {
        if {![llength $value]} { return "" }
        if {[llength $value] != 2} { error "microblog publish: -geoloc is {latitude longitude}, not \"$value\"" }
        lassign $value lat lon
        if {[catch {::tacky_geoloc::CheckLocation [list -lat $lat -lon $lon]} loc]} {
            error "microblog publish: -geoloc: [regsub {^geoloc: } $loc {}]"
        }
        j geoloc -ns $::microblog::NS_GEOLOC {
            j lat -body [dict get $loc lat]
            j lon -body [dict get $loc lon]
        }
    }

    # The entry fields of -xhtml's checked markup: content_type xhtml and
    # its <div/>, with its text as content; none without.
    proc XhtmlContent {markup} {
        if {$markup eq ""} { return {} }
        set div [::tacky::core::xml::parse $markup]
        list content_type xhtml content_xhtml $div content [string trim [microblog::text_of $div]]
    }

    method OnEditFetched {service node id opts command onerror page} {
        set old [lindex [$self Views $service $node $page] 0]
        set published ""
        set comments ""
        if {$old ne "" && [dict get $old id] eq $id} {
            set comments [dict get $old comments]
            if {[dict get $old published]} {
                set published [clock format [dict get $old published] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            }
        }
        $self PublishPrepared $service $node $id $opts $published $comments $command $onerror
    }

    # The comments node, made unless the post has one or wants none, then
    # the post itself.
    method PublishPrepared {service node id opts published comments command onerror} {
        if {$comments ne "" || ![dict getdef $opts -comments 1]} {
            $self PublishEntry $service $node $id $opts $published $comments $command $onerror
            return
        }
        set cservice [$self CommentsService]
        set cnode [microblog::comments_node $id]
        set uri [microblog::item_uri $service $node $id]
        # itemreply publisher: the service stamps each comment with who
        # published it, so a comment's author can be verified (XEP-0472
        # §4.4); a service refusing it is asked again without.
        $self MakeNode $cservice $cnode [list pubsub#access_model open pubsub#publish_model open \
                pubsub#persist_items true pubsub#notify_retract true pubsub#itemreply publisher \
                pubsub#max_items max] \
            [list apply {{self cservice cnode uri service node id opts published command onerror made} {
                $self Follow $cservice $cnode [list comments $uri]
                $self PublishEntry $service $node $id $opts $published \
                    [microblog::item_uri $cservice $cnode ""] $command $onerror
            }} $self $cservice $cnode $uri $service $node $id $opts $published $command $onerror] \
            [list apply {{self service node id opts published command onerror msg} {
                jlog warn "microblog: no comments node for $id ($msg); publishing without one"
                $self PublishEntry $service $node $id $opts $published "" $command $onerror
            }} $self $service $node $id $opts $published $command $onerror] \
            {pubsub#max_items pubsub#itemreply}
    }

    # Create $node on $service with $config; a service refusing it is asked
    # again without the first of $optional's options it still has (by
    # default max_items=max), and a node already there is taken as made.
    method MakeNode {service node config then onerror {optional {pubsub#max_items}}} {
        $client pubsub Create $service $node $config $then \
            [mymethod OnMakeRefused $service $node $config $then $onerror $optional]
    }

    method OnMakeRefused {service node config then onerror optional msg} {
        if {[string match "*: conflict" $msg]} {
            {*}$then $node
            return
        }
        foreach k $optional {
            if {![dict exists $config $k]} continue
            dict unset config $k
            $client pubsub Create $service $node $config $then \
                [mymethod OnMakeRefused $service $node $config $then $onerror $optional]
            return
        }
        {*}$onerror $msg
    }

    # Subscribe to a node of ours to hear of it, unless we do already.
    method Follow {service node kind} {
        if {[$client pubsub subscribed $service $node] ne "-"} {
            $client pubsub Remember $service $node $kind
            return
        }
        $client pubsub Subscribe $service $node $kind "" \
            [list apply {{node msg} { jlog warn "microblog: not following $node: $msg" }} $node]
    }

    method PublishEntry {service node id opts published comments command onerror} {
        set me [$client bare]
        set now [Now]
        if {$published eq ""} { set published $now }
        set links [list [dict create rel alternate href [microblog::item_uri $service $node $id]]]
        foreach u [dict getdef $opts -links {}] {
            if {$u ne ""} { lappend links [dict create rel related href $u] }
        }
        foreach u [dict getdef $opts -enclosures {}] {
            if {$u ne ""} { lappend links [dict create rel enclosure href $u] }
        }
        if {$comments ne ""} {
            lappend links [dict create rel replies title comments href $comments]
        }
        set via [dict getdef $opts -via ""]
        if {$via ne ""} { lappend links [dict create rel via href $via] }
        set replies {}
        set to [dict getdef $opts -reply_to ""]
        if {$to ne ""} { lappend replies [dict create ref $to href $to] }
        set entry [dict create \
            atom_id "tag:[jid domain $me],[string range $published 0 9]:posts-$id" \
            title [dict get $opts -title] content [dict getdef $opts -content ""] \
            {*}[XhtmlContent [dict getdef $opts -xhtml ""]] \
            author [jid username $me] author_jid $me published $published updated $now \
            categories [dict getdef $opts -categories {}] links $links in_reply_to $replies \
            geoloc [GeolocArg [dict getdef $opts -geoloc {}]]]
        set pubOptions {}
        if {$service eq $me} {
            # XEP-0277 4.1: notify_retract true, so a retracted post goes
            # from the readers' views; send_last_published_item never (a
            # SHOULD), so a new subscriber is not handed one post alone.
            set pubOptions [list pubsub#access_model [dict getdef $opts -access presence] \
                pubsub#persist_items true pubsub#notify_retract true \
                pubsub#send_last_published_item never pubsub#max_items max]
        }
        set item [microblog::entry_node $entry]
        set done [mymethod OnPostPublished $service $node $id [dict getdef $opts -access presence] \
            [expr {$service ne $me && ![dict exists $opts -access]}] \
            [expr {[dict getdef $opts -id ""] ne ""}] $command]
        if {$service eq $me && $node eq $NS} {
            # XEP-0472 §5.2: the microblog's node says its type (issue
            # #199). A server that takes the post only without it gets it so.
            set onerror [list apply {{again msg} {
                jlog inform "microblog: not published with pubsub#type ($msg); again without"
                {*}$again
            }} [mymethod PublishPlain $service $node $id $item $pubOptions $done $onerror]]
            lappend pubOptions pubsub#type $NS
        }
        $client pubsub Publish $service $node $id $item $pubOptions $done $onerror
    }

    method PublishPlain {service node id item options command onerror} {
        $client pubsub Publish $service $node $id $item $options $command $onerror
    }

    # Published: its attachments node (XEP-0470 §5.1) is made where the
    # service does not make one itself (a service doing so refuses ours,
    # which is fine), and followed; the caller has the id at once. An edit
    # of a post whose node we follow already makes nothing. The node is as
    # open as the post's (XEP-0470 §4.1.1): on a community's feed, unless
    # the caller named -access, the feed's access model as its disco#info
    # meta-data says (XEP-0060 §5.4), else $access. The node holds one
    # item per JID (§4.1), so it asks max_items max: Prosody's default keeps
    # one, and our own reaction would go when a peer's came.
    # MakeNode asks again without it when that is refused, and takes a
    # conflict (the node is there) as made.
    method OnPostPublished {service node id access askFeed edit command given} {
        if {$given ne ""} { set id $given }
        if {!$edit && $service eq [$client bare] && $node eq $NS} { $self FeedMeta $access }
        set anode [AttachmentsNode $service $node $id]
        set uri [microblog::item_uri $service $node $id]
        if {$edit && [$client pubsub subscribed $service $anode] ne "-"} {
            # Known: an edit leaves its attachments node as it is.
        } elseif {$askFeed} {
            ::tacky::disco::ask $client $service \
                [mymethod OnFeedAccess $service $anode $uri $access] -node $node
        } else {
            $self MakeAttachments $service $anode $uri $access
        }
        Answer $command $id
    }

    method OnFeedAccess {service anode uri access stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            set a [xsearch $stanza query x field @var pubsub#access_model value -get body]
            if {$a in $ACCESS_MODELS} { set access $a }
        }
        $self MakeAttachments $service $anode $uri $access
    }

    # The node asks the service to stamp each item with its publisher
    # (pubsub#itemreply publisher), which is how a reader
    # tells an item's id is its publisher's (AttachmentView); a service
    # that refuses the field makes the node without it.
    method MakeAttachments {service anode uri access} {
        $self MakeNode $service $anode \
            [list pubsub#access_model $access pubsub#publish_model open \
                pubsub#persist_items true pubsub#max_items max \
                pubsub#itemreply publisher] \
            [list apply {{self service anode uri made} {
                $self Follow $service $anode [list attachments $uri]
            }} $self $service $anode $uri] \
            [list apply {{uri msg} {
                jlog inform "microblog: no attachments node for $uri ($msg)"
            }} $uri] {pubsub#itemreply pubsub#max_items}
    }

    # XEP-0277 §5: our microblog holds its metadata as item 0, a <feed/>
    # with its title, id, updated and author. Asked once after our first
    # new post (kept in the module store when done): written
    # when the node lacks it, left as it is when it holds one (another
    # client's, or ours from another device).
    method FeedMeta {access} {
        set store [$client store]
        set acc [$client account_id]
        if {![catch {$store module_get_text $acc microblog feed_meta} done] && $done eq "1"} return
        set me [$client bare]
        $client pubsub Items $me $NS {} [list 0] \
            [mymethod OnFeedMetaRead $access] \
            [list apply {{self access msg} {
                if {[::tacky_microblog::Absent $msg]} { $self OnFeedMetaRead $access {items {}} }
            }} $self $access]
    }

    method OnFeedMetaRead {access page} {
        foreach i [dict get $page items] {
            if {[dict get $i id] eq "0" && [dict get $i payload] ne ""} {
                $self FeedMetaDone
                return
            }
        }
        set me [$client bare]
        set now [Now]
        set name [jid username $me]
        set feed [microblog::feed_node [dict create title "$name's microblog" \
            atom_id "tag:[jid domain $me],[string range $now 0 3]:microblog" \
            updated $now author $name author_jid $me]]
        $client pubsub Publish $me $NS 0 $feed \
            [list pubsub#access_model $access pubsub#persist_items true pubsub#notify_retract true \
                pubsub#send_last_published_item never pubsub#max_items max] \
            [list apply {{self id} { $self FeedMetaDone }} $self] \
            [list apply {{msg} { jlog inform "microblog: the feed's metadata not published: $msg" }}]
    }

    method FeedMetaDone {} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] microblog feed_meta 1]]}
    }

    method retract {args} {
        lassign [$self FeedOf retract {*}$args] service node
        set id [dict getdef $args -id ""]
        if {$id eq ""} { error "microblog retract: -id is required" }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog retract \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client pubsub Items $service $node {} [list $id] \
            [mymethod OnRetractFetched $service $node $id $command $onerror] \
            [list apply {{self service node id command onerror msg} {
                $self OnRetractFetched $service $node $id $command $onerror {items {}}
            }} $self $service $node $id $command $onerror]
    }

    method OnRetractFetched {service node id command onerror page} {
        set old [lindex [$self Views $service $node $page] 0]
        set comments [if {$old ne ""} {dict get $old comments}]
        $client pubsub Retract $service $node $id true \
            [mymethod OnRetracted $service $node $id $comments $command] $onerror
    }

    # Retracted: the post's comments node (ours) and attachments node go.
    # The comments link is the item's word, which on a feed others publish
    # to is anyone's: only the node our posts' comments live on (that id's
    # on our comments service) is deleted, never another a link names (one
    # of our PEP nodes, say).
    method OnRetracted {service node id comments command value} {
        set targets [list [list $service [AttachmentsNode $service $node $id]]]
        set c [microblog::parse_item_uri $comments]
        if {$c ne "" && ![catch {jid norm [dict get $c jid]} cjid]
                && $cjid eq [$self CommentsService]
                && [dict get $c node] eq [microblog::comments_node $id]} {
            lappend targets [list $cjid [dict get $c node]]
        }
        foreach t $targets {
            lassign $t s n
            $client pubsub Remember $s $n -
            $client pubsub delete -jid $s -node $n -command {apply {{r} {}}} \
                -onerror [list apply {{n msg} { jlog inform "microblog: $n not deleted: $msg" }} $n]
        }
        Answer $command ""
    }

    # -- reading ---------------------------------------------------------------

    method posts {args} {
        lassign [$self FeedOf posts {*}$args] service node
        set page [Page posts {*}$args]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog posts \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {![$self Online]} {
            Answer $command [dict get [$self StoredPage $service $node $page] posts]
            return
        }
        $client pubsub Items $service $node $page {} \
            [list apply {{self service node asked command page} {
                $self KeepRead $service $node $page $asked
                set posts [::tacky_microblog::Sorted decreasing [$self Views $service $node $page]]
                ::tacky_microblog::Answer $command [lrange $posts 0 [expr {[dict get $asked max] - 1}]]
            }} $self $service $node $page $command] \
            [list apply {{command onerror msg} {
                if {[::tacky_microblog::Absent $msg]} {
                    ::tacky_microblog::Answer $command {}
                } else {
                    ::tacky_microblog::Fail $onerror $msg
                }
            }} $command $onerror]
    }

    # A page of posts with XEP-0059's <set/> echoed (since 1.3.0): always
    # asked as an RSM page (its <max/>, and <after/> or <before/> when
    # given), so the answer's first, last and count say where it stands.
    method posts_page {args} {
        lassign [$self FeedOf posts_page {*}$args] service node
        set page [Page posts_page {*}$args]
        dict set page rsm 1
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog posts_page \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {![$self Online]} {
            Answer $command [$self StoredPage $service $node $page]
            return
        }
        $client pubsub Items $service $node $page {} \
            [list apply {{self service node asked command page} {
                set max [dict get $asked max]
                $self KeepRead $service $node $page $asked
                set posts [::tacky_microblog::Sorted decreasing [$self Views $service $node $page]]
                # A service that does not page (no <set/>: Prosody 13) has
                # answered all it holds: all of it, as there is no next page.
                if {[dict get $page first] ne "" || [dict get $page last] ne ""} {
                    set posts [lrange $posts 0 [expr {$max - 1}]]
                }
                ::tacky_microblog::Answer $command [dict create \
                    posts $posts first [dict get $page first] \
                    last [dict get $page last] count [dict get $page count]]
            }} $self $service $node $page $command] \
            [list apply {{command onerror msg} {
                if {[::tacky_microblog::Absent $msg]} {
                    ::tacky_microblog::Answer $command {posts {} first {} last {} count {}}
                } else {
                    ::tacky_microblog::Fail $onerror $msg
                }
            }} $command $onerror]
    }

    # The post $id of $service's $node, and the comments node its link
    # names, to $then as `{*}$then POST CSERVICE CNODE`.
    method PostRef {who service node id then onerror} {
        $client pubsub Items $service $node {} [list $id] \
            [mymethod OnPostRef $who $service $node $id $then $onerror] $onerror
    }

    method OnPostRef {who service node id then onerror page} {
        set post ""
        foreach p [$self Views $service $node $page] {
            if {[dict get $p id] eq $id} { set post $p }
        }
        if {$post eq ""} {
            Fail $onerror "microblog $who: $service has no post $id on $node"
            return
        }
        set c [microblog::parse_item_uri [dict get $post comments]]
        if {$c eq "" || [catch {jid norm [dict get $c jid]} cjid]} {
            Fail $onerror "microblog $who: the post $id has no comments node"
            return
        }
        # The link is the post's word: one naming a node that is no
        # comments node (our OMEMO device list, a feed or space node we
        # own on a pubsub service) would have us publish, retract and
        # subscribe there. XEP-0277's comments nodes carry the prefix.
        if {![string match $::microblog::NS_COMMENTS_PREFIX* [dict get $c node]]} {
            Fail $onerror "microblog $who: the post $id names a node of ours as its comments node"
            return
        }
        {*}$then $post $cjid [dict get $c node]
    }

    method comments {args} {
        lassign [$self FeedOf comments {*}$args] service node
        set id [dict getdef $args -id ""]
        if {$id eq ""} { error "microblog comments: -id is required" }
        set page [Page comments {*}$args]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog comments \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self PostRef comments $service $node $id \
            [list apply {{self page command onerror post cservice cnode} {
                [$self cget -client] pubsub Items $cservice $cnode $page {} \
                    [list apply {{self cservice cnode command page} {
                        ::tacky_microblog::Answer $command \
                            [::tacky_microblog::Sorted increasing [$self Views $cservice $cnode $page]]
                    }} $self $cservice $cnode $command] \
                    [list apply {{command onerror msg} {
                        if {[::tacky_microblog::Absent $msg]} {
                            ::tacky_microblog::Answer $command {}
                        } else {
                            ::tacky_microblog::Fail $onerror $msg
                        }
                    }} $command $onerror]
            }} $self $page $command $onerror] $onerror
    }

    method comment {args} {
        lassign [$self FeedOf comment {*}$args] service node
        set id [dict getdef $args -id ""]
        set text [dict getdef $args -content ""]
        if {$id eq ""} { error "microblog comment: -id is required" }
        if {[string trim $text] eq ""} { error "microblog comment: -content is required" }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog comment \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self PostRef comment $service $node $id \
            [mymethod CommentOn $text $command $onerror] $onerror
    }

    method CommentOn {text command onerror post cservice cnode} {
        set me [$client bare]
        set now [Now]
        set cid [NewId]
        set entry [dict create atom_id "tag:[jid domain $me],[string range $now 0 9]:comments-$cid" \
            title $text author [jid username $me] author_jid $me published $now updated $now \
            in_reply_to [list [dict create ref [dict get $post atom_id] href [dict get $post uri]]]]
        if {[dict get $post atom_id] eq ""} {
            dict set entry in_reply_to [list [dict create ref [dict get $post uri] href [dict get $post uri]]]
        }
        $client pubsub Publish $cservice $cnode $cid [microblog::entry_node $entry] {} \
            [list apply {{self cservice cnode uri command given} {
                $self Follow $cservice $cnode [list comments $uri]
                ::tacky_microblog::Answer $command $given
            }} $self $cservice $cnode [dict get $post uri] $command] $onerror
    }

    method retract_comment {args} {
        lassign [$self FeedOf retract_comment {*}$args] service node
        set id [dict getdef $args -id ""]
        set cid [dict getdef $args -comment ""]
        if {$id eq "" || $cid eq ""} { error "microblog retract_comment: -id and -comment are required" }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog retract_comment \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self PostRef retract_comment $service $node $id \
            [list apply {{self cid command onerror post cservice cnode} {
                [$self cget -client] pubsub Retract $cservice $cnode $cid true $command $onerror
            }} $self $cid $command $onerror] $onerror
    }

    # -- following ---------------------------------------------------------------

    method subscribe {args} {
        lassign [$self FeedOf subscribe {*}$args] service node
        if {$service eq [$client bare] && $node eq $NS} {
            error "microblog subscribe: the account's own microblog comes unasked"
        }
        set command [dict getdef $args -command ""]
        $client pubsub Subscribe $service $node feed \
            [list apply {{command sub} { ::tacky_microblog::Answer $command [dict get $sub state] }} $command] \
            [dict getdef $args -onerror ""]
    }

    method unsubscribe {args} {
        lassign [$self FeedOf unsubscribe {*}$args] service node
        set command [dict getdef $args -command ""]
        $client pubsub Unsubscribe $service $node "" \
            [list apply {{self service node command value} {
                $self Unfollowed $service $node
                ::tacky_microblog::Answer $command $value
            }} $self $service $node $command] [dict getdef $args -onerror ""]
    }

    # A feed no longer followed: its copy goes, unless it is ours or a
    # contact's, which the store keeps by +notify.
    method Unfollowed {service node} {
        if {[$self StoreOk $service $node]} return
        catch {[$client store] commit [list [::tacky::core::storage::op_pep_clear \
            [$client account_id] $service $node]]}
    }

    # -- XEP-0470 attachments ------------------------------------------------------

    # XEP-0470 works on any pubsub item (its introduction): -item names one
    # of any node, a comment or a gallery's picture as well as a post, in
    # place of -id (the attachments node is the item URI's either way,
    # §4.1.1).
    proc ItemArg {who args} {
        set id [dict getdef $args -id ""]
        set item [dict getdef $args -item ""]
        if {$id ne "" && $item ne "" && $id ne $item} {
            error "microblog $who: -id and -item name two items: give one"
        }
        if {$id eq ""} { set id $item }
        if {$id eq ""} { error "microblog $who: -id or -item is required" }
        return $id
    }

    method react {args} {
        lassign [$self FeedOf react {*}$args] service node
        set id [ItemArg react {*}$args]
        set reactions {}
        if {[dict exists $args -reactions]} {
            foreach r [dict get $args -reactions] {
                if {$r eq "" || $r in $reactions} continue
                if {[string length [encoding convertto utf-8 $r]] > $MaxReactionBytes
                        || [regexp {[\x00-\x1f\x7f]} $r]} {
                    error "microblog react: not a reaction: \"$r\""
                }
                lappend reactions $r
            }
            if {[llength $reactions] > $MaxReactions} {
                error "microblog react: at most $MaxReactions reactions"
            }
        }
        set anode [AttachmentsNode $service $node $id]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog react \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        set me [$client bare]
        set change [dict create]
        if {[dict exists $args -reactions]} { dict set change reactions $reactions }
        if {[dict exists $args -noticed]} { dict set change noticed [expr {[dict get $args -noticed] ? 1 : 0}] }
        $client pubsub Items $service $anode {} [list $me] \
            [mymethod OnOwnAttachments $service $anode $change $command $onerror] \
            [list apply {{self service anode change command onerror msg} {
                $self OnOwnAttachments $service $anode $change $command $onerror {items {}}
            }} $self $service $anode $change $command $onerror]
    }

    # Our attachments item rebuilt: what we change set, every other child
    # (one this library does not know) kept as it was (§5.1).
    method OnOwnAttachments {service anode change command onerror page} {
        set me [$client bare]
        set old {}
        foreach i [dict get $page items] {
            if {[dict get $i id] ne $me || [dict get $i payload] eq ""} continue
            # Another JID's item under our id is not ours to carry on.
            set by [dict get $i publisher]
            if {$by ne "" && ([catch {jid norm [jid bare $by]} by] || $by ne $me)} continue
            set p [::tacky::core::xml::parse [dict get $i payload]]
            if {[dict get $p tag] eq "attachments"
                    && [dict getdef $p ns ""] eq $NS_ATTACH} { set old [dict get $p children] }
        }
        set now [Now]
        set children {}
        set noticed ""
        set reacted ""
        foreach c $old {
            switch -- [dict get $c tag] {
                noticed { set noticed $c }
                reactions { set reacted $c }
                default { lappend children $c }
            }
        }
        if {[dict exists $change noticed]} {
            set noticed [expr {[dict get $change noticed] ? [j noticed -timestamp $now] : ""}]
        }
        if {[dict exists $change reactions]} {
            set list [dict get $change reactions]
            set reacted [expr {[llength $list] ? [j reactions -timestamp $now {
                foreach r $list { j reaction -body $r }
            }] : ""}]
        }
        if {$noticed ne ""} { lappend children $noticed }
        if {$reacted ne ""} { lappend children $reacted }
        if {![llength $children]} {
            if {![llength $old]} {
                Answer $command ""
                return
            }
            # Prosody lets anyone publish on such a node and only its owner
            # retract (issue #198): there an item with nothing in it takes
            # the place of ours (XEP-0470 §4.1.1, re-publish to remove).
            $client pubsub Retract $service $anode $me true $command \
                [list apply {{again msg} {
                    jlog debug "microblog: our attachments not retracted ($msg); published empty"
                    {*}$again
                }} [mymethod PublishAttachments $service $anode {} $command $onerror]]
            return
        }
        $self PublishAttachments $service $anode $children $command $onerror
    }

    # Our item on $anode, with $children in it.
    method PublishAttachments {service anode children command onerror} {
        set payload [j attachments -ns $NS_ATTACH]
        dict set payload children $children
        $client pubsub Publish $service $anode [$client bare] $payload {} \
            [list apply {{command id} { ::tacky_microblog::Answer $command "" }} $command] \
            [list apply {{onerror msg} {
                if {[::tacky_microblog::Absent $msg]} {
                    set msg "$msg (the item takes no attachments: its publisher made no node for them)"
                }
                ::tacky_microblog::Fail $onerror $msg
            }} $onerror]
    }

    method attachments {args} {
        lassign [$self FeedOf attachments {*}$args] service node
        set id [ItemArg attachments {*}$args]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog attachments \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self Checks $service [mymethod FetchAttachments $service $node $id $command $onerror]
    }

    method FetchAttachments {service node id command onerror checks} {
        $client pubsub Items $service [AttachmentsNode $service $node $id] {} {} \
            [list apply {{command checks page} {
                set out {}
                foreach i [dict get $page items] {
                    set v [::tacky_microblog::AttachmentView [dict get $i id] \
                        [dict get $i publisher] [dict get $i payload] $checks]
                    if {$v ne ""} { lappend out $v }
                }
                ::tacky_microblog::Answer $command $out
            }} $command $checks] \
            [list apply {{command onerror msg} {
                if {[::tacky_microblog::Absent $msg]} {
                    ::tacky_microblog::Answer $command {}
                } else {
                    ::tacky_microblog::Fail $onerror $msg
                }
            }} $command $onerror]
    }

    # Whether $service checks an attachment item's id itself (XEP-0470
    # §4.4: urn:xmpp:pubsub-attachments:1 in its disco#info, a
    # fully-compliant service, which refuses an item under another JID's
    # id, §4.5): {*}$cmd 1|0. The answer is kept for the session (disco
    # ask), so the events after the first wait for nothing and keep their
    # order.
    method Checks {service cmd} {
        ::tacky::disco::ask $client $service [list apply {{cmd stanza} {
            set ok [expr {[xsearch $stanza -get @type] eq "result"
                && "urn:xmpp:pubsub-attachments:1" in [xsearch $stanza query feature -gather @var]}]
            {*}$cmd $ok
        }} $cmd]
    }

    # A MicroblogAttachment of one JID's item: "" for an item whose id is
    # no bare JID, or is not its publisher's (§4.1.1): one the service
    # stamps with another publisher, or an unstamped one from a service
    # that does not check ($checks 0, Checks), whose id is the publisher's
    # word alone. verified is then always 1.
    proc AttachmentView {id publisher payload {checks 0}} {
        if {$id eq "" || ![jid valid $id] || [jid resource $id] ne ""} { return "" }
        set who [jid norm $id]
        if {$publisher ne ""} {
            if {[catch {jid norm [jid bare $publisher]} p] || $p ne $who} {
                jlog debug "microblog: an attachments item under '$who' published by '$publisher'; dropped"
                return ""
            }
        } elseif {!$checks} {
            jlog debug "microblog: an attachments item under '$who' the service neither stamps nor checks; dropped"
            return ""
        }
        set verified 1
        set noticed 0
        set noticedAt 0
        set reactions {}
        if {$payload ne "" && ![catch {::tacky::core::xml::parse $payload} p]
                && [dict get $p tag] eq "attachments"
                && [dict getdef $p ns ""] eq $::tacky_microblog::NS_ATTACH} {
            foreach c [dict get $p children] {
                switch -- [dict get $c tag] {
                    noticed {
                        set noticed 1
                        set noticedAt [Seconds [xsearch $c -get @timestamp]]
                    }
                    reactions {
                        foreach r [xsearch $c reaction] {
                            set text [string trim [dict get $r body]]
                            # In UTF-8 bytes, as react checks it.
                            if {$text eq "" || $text in $reactions
                                    || [string length [encoding convertto utf-8 $text]] > $::tacky_microblog::MaxReactionBytes} continue
                            if {[llength $reactions] >= $::tacky_microblog::MaxReactions} break
                            lappend reactions $text
                        }
                    }
                }
            }
        }
        dict create jid $who noticed $noticed noticed_at $noticedAt \
            reactions $reactions verified $verified
    }

    # -- XEP-0472 feeds ------------------------------------------------------------

    # The node's meta-data, then its XEP-0277 §5 metadata item (id 0, a
    # <feed/>), whose title stands in for a pubsub#title the node lacks
    # (since 1.3.0); a node without one answers the meta-data alone.
    method feed {args} {
        lassign [$self FeedOf feed {*}$args] service node
        set command [dict getdef $args -command ""]
        $self FeedInfo $service $node [mymethod OnFeedMetaData $service $node $command] \
            [dict getdef $args -onerror ""]
    }

    method OnFeedMetaData {service node command info} {
        $client pubsub Items $service $node {} [list 0] \
            [list apply {{command info page} {
                ::tacky_microblog::Answer $command [::tacky_microblog::WithAtomFeed $info $page]
            }} $command $info] \
            [list apply {{command info msg} {
                ::tacky_microblog::Answer $command [::tacky_microblog::WithAtomFeed $info {items {}}]
            }} $command $info]
    }

    # A MicroblogFeed with the <feed/> of item 0 in $page: atom_id, author,
    # author_jid, updated, and its title where pubsub#title says none.
    proc WithAtomFeed {info page} {
        dict set info atom_id ""
        dict set info author ""
        dict set info author_jid ""
        dict set info updated 0
        foreach i [dict get $page items] {
            if {[dict get $i id] ne "0" || [dict get $i payload] eq ""} continue
            if {[catch {::tacky::core::xml::parse [dict get $i payload]} n]} continue
            if {[dict get $n tag] ne "feed" || [dict getdef $n ns ""] ne $::microblog::NS_ATOM} continue
            set f [microblog::parse_feed $n]
            if {[dict get $info title] eq ""} { dict set info title [dict get $f title] }
            foreach k {atom_id author} { dict set info $k [dict get $f $k] }
            set a [dict get $f author_jid]
            if {$a ne "" && [jid valid $a] && [jid resource $a] eq ""} {
                dict set info author_jid [jid norm $a]
            }
            dict set info updated [Seconds [dict get $f updated]]
        }
        return $info
    }

    method FeedInfo {service node command onerror} {
        $client iq request -type get -to $service \
            -payload [j query -ns $NS_DISCO_INFO -node $node] \
            -command [mymethod OnFeedInfo $service $node $command $onerror]
    }

    method OnFeedInfo {service node command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $onerror "Could not read $node on $service: [stanza_error_text $stanza]"
            return
        }
        set meta {}
        foreach x [xsearch $stanza query x -ns jabber:x:data] {
            set form [::tacky::forms::parse $x]
            set fields {}
            foreach f [dict get $form fields] { dict set fields [dict get $f var] [dict get $f value] }
            if {[lindex [dict getdef $fields FORM_TYPE {}] 0] eq "http://jabber.org/protocol/pubsub#meta-data"} {
                set meta $fields
            }
        }
        set one {apply {{meta var} { lindex [dict getdef $meta $var {}] 0 }}}
        set type [{*}$one $meta pubsub#type]
        Answer $command [dict create jid $service node $node \
            title [{*}$one $meta pubsub#title] description [{*}$one $meta pubsub#description] \
            type $type access_model [{*}$one $meta pubsub#access_model] \
            publish_model [{*}$one $meta pubsub#publish_model] \
            owners [dict getdef $meta pubsub#owner {}] \
            social [expr {$type in $SOCIAL_TYPES || $node eq $NS}]]
    }

    method feeds {args} {
        set service [string trim [dict getdef $args -jid ""]]
        if {$service eq ""} { set service [$self CommentsService] }
        if {![jid valid $service] || [jid resource $service] ne ""} {
            error "microblog feeds: not a bare JID: \"$service\""
        }
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client microblog feeds \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client iq request -type get -to $service -payload [j query -ns $NS_DISCO_ITEMS] \
            -command [mymethod OnFeedItems $service $command $onerror]
    }

    method OnFeedItems {service command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $onerror "Could not list the nodes of $service: [stanza_error_text $stanza]"
            return
        }
        set nodes {}
        foreach i [xsearch $stanza query item] {
            set n [xsearch $i -get @node]
            if {$n eq "" || $n in $nodes} continue
            # A comments or attachments node is a post's, not a feed.
            if {[string match urn:xmpp:microblog:0:comments/* $n]
                    || [string match $NS_ATTACH/* $n]} continue
            lappend nodes $n
            if {[llength $nodes] >= $MaxFeeds} break
        }
        if {![llength $nodes]} {
            Answer $command {}
            return
        }
        set state [dict create left [llength $nodes] out {}]
        set key ${selfns}::feeds[incr ${selfns}::FeedsSerial]
        set $key $state
        foreach n $nodes {
            $self FeedInfo $service $n [mymethod OnOneFeed $key $command] \
                [list apply {{self key command msg} { $self OnOneFeed $key $command "" }} $self $key $command]
        }
    }

    method OnOneFeed {key command feed} {
        upvar #0 $key st
        if {$feed ne "" && [dict get $feed social]} { dict lappend st out $feed }
        dict incr st left -1
        if {[dict get $st left] > 0} return
        set out [lsort -dictionary -index 1 [lmap f [dict get $st out] { list $f [dict get $f title] }]]
        unset st
        Answer $command [lmap pair $out { lindex $pair 0 }]
    }

    # A community's feed (XEP-0472 §5.1, the base profile): a node on a
    # pubsub service, pubsub.<our domain> by default. deliver_payloads false
    # (the profile's SHOULD, since 1.3.0): every notification is then an id
    # alone, which OnFeedEvent fetches. A service refusing the form is asked
    # again without max_items max, then without deliver_payloads.
    method create_feed {args} {
        set service [string trim [dict getdef $args -jid ""]]
        if {$service eq ""} { set service [$self CommentsService] }
        if {![jid valid $service] || [jid resource $service] ne ""} {
            error "microblog create_feed: not a bare JID: \"$service\""
        }
        set node [dict getdef $args -node ""]
        set title [dict getdef $args -title ""]
        if {[string trim $title] eq ""} { error "microblog create_feed: -title is required" }
        set access [dict getdef $args -access open]
        set publish [dict getdef $args -publish publishers]
        if {$access ni $ACCESS_MODELS} {
            error "microblog create_feed: -access is one of [join $ACCESS_MODELS {, }], not \"$access\""
        }
        if {$publish ni $PUBLISH_MODELS} {
            error "microblog create_feed: -publish is one of [join $PUBLISH_MODELS {, }], not \"$publish\""
        }
        set config [list pubsub#type $NS_FEED pubsub#title $title \
            pubsub#access_model $access pubsub#publish_model $publish \
            pubsub#persist_items true pubsub#notify_retract true \
            pubsub#send_last_published_item never pubsub#itemreply publisher \
            pubsub#deliver_payloads false pubsub#max_items max]
        set description [dict getdef $args -description ""]
        if {$description ne ""} { lappend config pubsub#description $description }
        set onerror [tacky_onerror $client microblog create_feed \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $self MakeNode $service $node $config \
            [list apply {{command made} { ::tacky_microblog::Answer $command $made }} \
                [dict getdef $args -command ""]] \
            [list apply {{onerror msg} { ::tacky_microblog::Fail $onerror $msg }} $onerror] \
            {pubsub#max_items pubsub#deliver_payloads}
    }

    # -- notifications ---------------------------------------------------------------

    # A feed's items: <Post> for each entry (fetched when the node sends
    # notifications without payloads, XEP-0472 §5.1), <Retracted> for each
    # retract.
    method OnFeedEvent {stanza} {
        set from [xsearch $stanza -get @from]
        set bare [if {[catch {jid norm [jid bare $from]} b]} {string cat $from} else {string cat $b}]
        # A feed purged or deleted (XEP-0060 §7.1.2 / §8.4.3): its kept
        # posts go, each told retracted; a deleted one followed is
        # followed no more.
        foreach what {purge delete} {
            set n [lindex [xsearch $stanza event $what] 0]
            if {$n eq ""} continue
            set node [xsearch $n -get @node]
            if {$node eq ""} continue
            $self ForgetFeed $bare $node
            if {$what eq "delete"} { $self Unfollowed $bare $node }
        }
        set items [lindex [xsearch $stanza event items] 0]
        if {$items eq ""} return
        set node [xsearch $items -get @node]
        set fetch {}
        foreach i [dict get $items children] {
            switch -- [dict get $i tag] {
                item {
                    set v [$self PostView $bare $node $i]
                    if {$v ne ""} {
                        # Told when new to the store or changed.
                        foreach v [$self Keep $bare $node [list $i]] {
                            $client emit microblog <Post> -jid $bare -node $node -post $v
                        }
                    } elseif {![llength [dict get $i children]] && [xsearch $i -get @id] ne ""
                            && [llength $fetch] < $MaxFetched} {
                        lappend fetch [xsearch $i -get @id]
                    }
                }
                retract {
                    set id [xsearch $i -get @id]
                    if {$id ne ""} {
                        $self Forget $bare $node $id
                        $client emit microblog <Retracted> -jid $bare -node $node -id $id
                    }
                }
            }
        }
        if {[llength $fetch]} {
            $client pubsub Items $bare $node {} $fetch \
                [list apply {{self bare node page} {
                    $self KeepRead $bare $node $page
                }} $self $bare $node] \
                [list apply {{node msg} { jlog inform "microblog: $node items not fetched: $msg" }} $node]
        }
    }

    # The post a comments or attachments subscription is about, from its
    # kept kind {comments URI} / {attachments URI}: {jid J node N item I}.
    method KindPost {from node} {
        set kind [$client pubsub subscribed $from $node]
        microblog::parse_item_uri [lindex $kind 1]
    }

    method OnCommentsEvent {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set items [lindex [xsearch $stanza event items] 0]
        if {$items eq ""} return
        set cnode [xsearch $items -get @node]
        set post [$self KindPost $from $cnode]
        if {$post eq ""} return
        set pjid [dict get $post jid]
        set pnode [dict get $post node]
        set pid [dict get $post item]
        foreach i [dict get $items children] {
            switch -- [dict get $i tag] {
                item {
                    set v [$self PostView $from $cnode $i]
                    if {$v ne ""} {
                        $client emit microblog <Comment> -jid $pjid -node $pnode -id $pid -comment $v
                    }
                }
                retract {
                    set cid [xsearch $i -get @id]
                    if {$cid ne ""} {
                        $client emit microblog <CommentRetracted> -jid $pjid -node $pnode -id $pid -comment $cid
                    }
                }
            }
        }
    }

    method OnAttachmentsEvent {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {![llength [xsearch $stanza event items]]} return
        $self Checks $from [mymethod AttachmentsEvent $from $stanza]
    }

    method AttachmentsEvent {from stanza checks} {
        set items [lindex [xsearch $stanza event items] 0]
        set anode [xsearch $items -get @node]
        set post [$self KindPost $from $anode]
        if {$post eq ""} return
        set pjid [dict get $post jid]
        set pnode [dict get $post node]
        set pid [dict get $post item]
        # A retraction is the item's publisher's or the node's owner's
        # (XEP-0060 §7.2.3.1): that JID's attachments are gone.
        foreach i [dict get $items children] {
            set id [xsearch $i -get @id]
            switch -- [dict get $i tag] {
                item {
                    set payload ""
                    foreach c [dict get $i children] { set payload [::tacky::core::xml::write $c]; break }
                    set v [AttachmentView $id [xsearch $i -get @publisher] $payload $checks]
                }
                retract { set v [AttachmentView $id "" "" 1] }
                default { continue }
            }
            if {$v ne ""} {
                $client emit microblog <Attachments> -jid $pjid -node $pnode -id $pid -attachment $v
            }
        }
    }
}
