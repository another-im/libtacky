if 0 {
    tacky_spaces - XEP-0503 Server-side Spaces (version 0.3.0, 2026-05-03).
    Reserved in the wire API at 0.9.9-alpha6, a skeleton since 1.1.6: the
    ::tacky::spaces builders and parsers below; no method is implemented.

    What it will do: a space is a pubsub node (pubsub#type urn:xmpp:spaces:0)
    on a pubsub service, the account's server's by default, that groups rooms
    under one name and avatar, as a community does; its items are the rooms
    (XEP-0402 <conference/>s, item id the room's JID), other pubsub nodes
    (XEP-0330 <subscription/>s) and its avatar and banner (XEP-0084
    <metadata/> under the item ids urn:xmpp:spaces:avatar:metadata:0 and
    urn:xmpp:spaces:banner:metadata:0). Joining one is subscribing to its
    node; a space is public (access model open) or private (authorize or
    whitelist). A room names its space in its disco#info, a urn:xmpp:spaces:0
    form's `parent`, or muc#roomconfig_pubsub, as the node's xmpp: URI
    (xmpp:service?;node=NODE). The spaces the account belongs to are
    listed from its server, joined and left there, and each chat-list row
    of a room inside one carries the space's JID (ChatEntry.space).

    Tacky API (every method answers the error
    "not implemented: spaces <method> (XEP-0503; reserved in the API at 0.9.9-alpha6)"
    through -onerror, or <MethodError> without one):
        tacky spaces list -acc $acc                 -> list of Space
        tacky spaces create -acc $acc -name $name   -> the new space's JID
        tacky spaces join -acc $acc -jid $space
        tacky spaces leave -acc $acc -jid $space
        tacky spaces delete -acc $acc -jid $space           (since 1.1.6)
        tacky spaces add_room -acc $acc -jid $space -room $room ?-name $n?
                                                            (since 1.1.6)
        tacky spaces remove_room -acc $acc -jid $space -room $room
                                                            (since 1.1.6)

    Events (reserved; never emitted yet):
        tacky listen spaces <Changed>   ;# -acc $acc

    A stub sends nothing and advertises no disco feature.

    The skeleton (since 1.1.6), pure procs over node dicts, called by nothing:

    ::tacky::spaces::node_config EXPOSURE -> {var value ..} of the node
                                   configuration a space needs (§3), EXPOSURE
                                   public or private
    ::tacky::spaces::items_request SERVICE -> the disco#items <iq/> listing a
                                   service's nodes (no XEP-0462 filter)
    ::tacky::spaces::parse_items IQ  -> {{jid J node N name M} ..}, the
                                   service's nodes (the caller asks each one's
                                   disco#info: not every node is a space)
    ::tacky::spaces::parse_meta IQ  -> {node N title T creator C owners {..}}
                                   from a node's disco#info, "" when its
                                   pubsub#type is not urn:xmpp:spaces:0
    ::tacky::spaces::content_request SERVICE NODE -> the pubsub <items/> <iq/>
    ::tacky::spaces::parse_content IQ -> {rooms {{jid J name M autojoin 0|1
                                   pinned 0|1} ..} nodes {{server S node N} ..}
                                   avatar {INFO ..} banner {INFO ..}}, INFO
                                   the XEP-0084 <info/> attributes as a dict;
                                   other items are ignored, as §4.4 says
    ::tacky::spaces::room_item ROOM ?NAME? -> the <item/> publishing ROOM as a
                                   XEP-0402 <conference/>
    ::tacky::spaces::parent DISCOINFO -> the space a room's disco#info names
                                   ({service S node N}), its urn:xmpp:spaces:0
                                   form's `parent` first, then
                                   muc#roomconfig_pubsub; "" for none
    ::tacky::spaces::uri SERVICE NODE -> xmpp:SERVICE?;node=NODE
    ::tacky::spaces::parse_uri URI  -> {service S node N}, "" when URI names no
                                   pubsub node

    State hook, empty until the implementation: the spaces the account is in.

    ::tacky::spaces::remember ACC SERVICE NODE    no-op
    ::tacky::spaces::forget ACC SERVICE NODE      no-op
}

namespace eval ::tacky {}
namespace eval ::tacky::spaces {
    variable NS urn:xmpp:spaces:0
    variable AVATAR_ITEM urn:xmpp:spaces:avatar:metadata:0
    variable BANNER_ITEM urn:xmpp:spaces:banner:metadata:0
    variable NS_PUBSUB http://jabber.org/protocol/pubsub
    variable NS_ITEMS http://jabber.org/protocol/disco#items
    variable NS_INFO http://jabber.org/protocol/disco#info
    variable NS_BOOKMARK urn:xmpp:bookmarks:1
    variable NS_PINNING urn:xmpp:bookmarks-pinning:0
    variable NS_SUBSCRIPTION urn:xmpp:pubsub:subscription:0
    variable NS_AVATAR urn:xmpp:avatar:metadata
}

proc ::tacky::spaces::node_config {exposure} {
    variable NS
    switch -- $exposure {
        public  { set access open }
        private { set access authorize }
        default { error "node_config: exposure is public or private, not \"$exposure\"" }
    }
    list pubsub#type $NS pubsub#notify_retract 1 pubsub#persist_items 1 \
        pubsub#purge_offline 0 pubsub#notify_sub 1 pubsub#notify_config 1 \
        pubsub#notify_delete 1 pubsub#publish_model publishers \
        pubsub#access_model $access
}

proc ::tacky::spaces::items_request {service} {
    variable NS_ITEMS
    j iq -type get -to $service { j query -ns $NS_ITEMS }
}

proc ::tacky::spaces::parse_items {iq} {
    set out {}
    # The spec's example puts the <item/>s straight in the <iq/>; a
    # disco#items answer has them in its <query/>. Both are read.
    set holder [lindex [xsearch $iq query] 0]
    if {$holder eq ""} { set holder $iq }
    foreach item [xsearch $holder item] {
        set a [dict get $item attrs]
        set node [dict getdef $a node ""]
        set jid [dict getdef $a jid ""]
        if {$node eq "" || $jid eq ""} continue
        lappend out [dict create jid $jid node $node name [dict getdef $a name ""]]
    }
    return $out
}

proc ::tacky::spaces::FormValues {query formType} {
    foreach x [xsearch $query x -ns jabber:x:data] {
        set form [::tacky::forms::parse $x]
        set values {}
        foreach f [dict get $form fields] {
            dict set values [dict get $f var] [dict get $f value]
        }
        if {[lindex [dict getdef $values FORM_TYPE {}] 0] eq $formType} {
            return $values
        }
    }
    return {}
}

proc ::tacky::spaces::parse_meta {iq} {
    variable NS
    variable NS_INFO
    set query [lindex [xsearch $iq query -ns $NS_INFO] 0]
    if {$query eq ""} { return "" }
    set v [FormValues $query http://jabber.org/protocol/pubsub#meta-data]
    if {[lindex [dict getdef $v pubsub#type {}] 0] ne $NS} { return "" }
    dict create node [dict getdef [dict get $query attrs] node ""] \
        title [lindex [dict getdef $v pubsub#title {}] 0] \
        creator [lindex [dict getdef $v pubsub#creator {}] 0] \
        owners [dict getdef $v pubsub#owner {}]
}

proc ::tacky::spaces::content_request {service node} {
    variable NS_PUBSUB
    j iq -type get -to $service { j pubsub -ns $NS_PUBSUB { j items -node $node } }
}

proc ::tacky::spaces::Image {item} {
    variable NS_AVATAR
    set out {}
    foreach md [xsearch $item metadata -ns $NS_AVATAR] {
        foreach info [xsearch $md info] { lappend out [dict get $info attrs] }
    }
    return $out
}

proc ::tacky::spaces::Pinned {conf} {
    variable NS_PINNING
    foreach ext [xsearch $conf extensions] {
        if {[llength [xsearch $ext pinned -ns $NS_PINNING]]} { return 1 }
    }
    return 0
}

proc ::tacky::spaces::parse_content {iq} {
    variable NS_PUBSUB
    variable NS_BOOKMARK
    variable NS_SUBSCRIPTION
    variable AVATAR_ITEM
    variable BANNER_ITEM
    set rooms {}
    set nodes {}
    set avatar {}
    set banner {}
    set pubsub [lindex [xsearch $iq pubsub -ns $NS_PUBSUB] 0]
    set items [expr {$pubsub eq "" ? "" : [lindex [xsearch $pubsub items] 0]}]
    foreach item [expr {$items eq "" ? {} : [xsearch $items item]}] {
        set id [dict getdef [dict get $item attrs] id ""]
        if {$id eq $AVATAR_ITEM} { set avatar [Image $item]; continue }
        if {$id eq $BANNER_ITEM} { set banner [Image $item]; continue }
        set conf [lindex [xsearch $item conference -ns $NS_BOOKMARK] 0]
        if {$conf ne ""} {
            if {![jid valid $id] || [jid resource $id] ne ""} continue
            set a [dict get $conf attrs]
            lappend rooms [dict create jid $id name [dict getdef $a name ""] \
                autojoin [expr {[dict getdef $a autojoin ""] in {true 1}}] \
                pinned [Pinned $conf]]
            continue
        }
        set sub [lindex [xsearch $item subscription -ns $NS_SUBSCRIPTION] 0]
        if {$sub ne ""} {
            set a [dict get $sub attrs]
            if {[dict getdef $a server ""] ne "" && [dict getdef $a node ""] ne ""} {
                lappend nodes [dict create server [dict get $a server] node [dict get $a node]]
            }
        }
    }
    dict create rooms $rooms nodes $nodes avatar $avatar banner $banner
}

proc ::tacky::spaces::room_item {room {name ""}} {
    variable NS_BOOKMARK
    set opts {}
    if {$name ne ""} { lappend opts -name $name }
    j item -id $room { j conference -ns $NS_BOOKMARK {*}$opts }
}

proc ::tacky::spaces::parent {iq} {
    variable NS
    variable NS_INFO
    set query [lindex [xsearch $iq query -ns $NS_INFO] 0]
    if {$query eq ""} { return "" }
    foreach {formType var} [list $NS parent \
            http://jabber.org/protocol/muc#roominfo muc#roomconfig_pubsub] {
        set v [lindex [dict getdef [FormValues $query $formType] $var {}] 0]
        if {$v ne ""} {
            set p [parse_uri $v]
            if {$p ne ""} { return $p }
        }
    }
    return ""
}

proc ::tacky::spaces::uri {service node} {
    return "xmpp:$service?;node=[::tacky::UriEncode $node]"
}

# xmpp:service?;node=NODE (XEP-0060 §12.22's form, an empty query type),
# read by roster.tcl's one RFC 5122 reader.
proc ::tacky::spaces::parse_uri {uri} {
    if {[catch {::tacky::XmppUri $uri} u]} { return "" }
    set node [dict getdef [dict get $u params] node ""]
    if {[dict get $u action] ne "" || $node eq "" || [dict get $u jid] eq ""} {
        return ""
    }
    dict create service [dict get $u jid] node $node
}

proc ::tacky::spaces::remember {acc service node} {}
proc ::tacky::spaces::forget {acc service node} {}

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

    # Since 1.1.6, reserved as the four above.
    tackymethod delete {args} {
        tacky_not_implemented "spaces delete" XEP-0503 1.1.6
    }

    tackymethod add_room {args} {
        tacky_not_implemented "spaces add_room" XEP-0503 1.1.6
    }

    tackymethod remove_room {args} {
        tacky_not_implemented "spaces remove_room" XEP-0503 1.1.6
    }
}
