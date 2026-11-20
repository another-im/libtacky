if 0 {
    tacky_spaces - XEP-0503 Server-side Spaces (version 0.3.0, 2026-05-03),
    since 1.2.0 (reserved in the wire API at 0.9.9-alpha6, a skeleton since
    1.1.6).

    A space is a pubsub node (pubsub#type urn:xmpp:spaces:0) on a pubsub
    service, the account's server's (pubsub.<domain>) by default, that
    groups rooms under one name and avatar, as a community does; its items
    are the rooms (XEP-0402 <conference/>s, item id the room's JID), other
    pubsub nodes (XEP-0330 <subscription/>s) and its avatar and banner
    (XEP-0084 <metadata/> under the item ids urn:xmpp:spaces:avatar:metadata:0
    and urn:xmpp:spaces:banner:metadata:0). Joining one is subscribing to its
    node; a space is public (access model open) or private (authorize). A
    room names its space in its disco#info, a urn:xmpp:spaces:0 form's
    `parent`, or muc#roomconfig_pubsub, as the node's xmpp: URI
    (xmpp:service?;node=NODE).

    A space's JID on the wire is SERVICE/NODE: the pubsub service's JID with
    the node as its resource (the methods take its xmpp: URI too).

    Tacky API:
        tacky spaces list -acc $acc        -> list of Space: the spaces the
            account is subscribed to or affiliated with on its server's
            service (XEP-0060 subscriptions and affiliations), each node's
            disco#info read (one whose pubsub#type is not urn:xmpp:spaces:0
            is no space and left out) and its items (the rooms, in the
            node's order; the avatar's and banner's URLs; the XEP-0330
            sub-nodes). Since 1.3.0 what the first list of a session read is
            kept and moved on by the space nodes' notifications (items
            published and retracted, the node purged, deleted or
            configured) and by the account's own changes, and later lists
            answer from it with nothing sent; a disconnect forgets that it
            is whole, so the next session's first list asks again.
        tacky spaces browse -acc $acc -jid $service -> list of Space (since
            1.3.0): the spaces on any pubsub service, its disco#items asked
            with XEP-0462's filter (included-types urn:xmpp:spaces:0) where
            the service advertises urn:xmpp:pubsub-filter:0, every node's
            disco#info read to tell the spaces apart (at most 200 nodes);
            `state` is ours where we belong to one of our server's
        tacky spaces create -acc $acc -name $name ?-private 0|1?
            -> the new space's JID: a node created with the configuration
            of node_config and pubsub#title $name, the account its owner,
            then subscribed to
        tacky spaces join -acc $acc -jid $space   -> the subscription's state
            (subscribed, or pending in a private space)
        tacky spaces leave -acc $acc -jid $space  -> "" (unsubscribed)
        tacky spaces delete -acc $acc -jid $space -> "" (the node deleted)
        tacky spaces add_room -acc $acc -jid $space -room $room ?-name $n?
            -> "" (the room published as a <conference/> item)
        tacky spaces remove_room -acc $acc -jid $space -room $room
            -> "" (its item retracted)

    Events:
        tacky listen spaces <Changed>   ;# -acc $acc, after each change made
                                        ;# through the methods above, and
                                        ;# (since 1.3.0) each notification
                                        ;# of a space node we subscribed to

    A refusal is the service's, in words. Nothing is advertised (a client
    takes part in spaces, it does not host them). A room's own disco#info
    naming its space (parent below) is muc.tcl's to keep: ChatEntry.space
    (muc SpaceOf). Since 1.3.0 that claim is checked (§5.5) against the
    space's items, the kept ones or, for a space not kept, its items asked
    once a session (at most 200 spaces), each time muc tells of the room's
    disco#info or space: `$client spaces Verified $room` (0 until checked),
    ChatEntry.space_verified, a change told on the bus as
    spaces:<Verified> -jid ROOM.

    The builders and parsers, pure procs over node dicts:

    ::tacky::spaces::node_config EXPOSURE -> {var value ..} of the node
                                   configuration a space needs (§3), EXPOSURE
                                   public or private
    ::tacky::spaces::items_request SERVICE -> the disco#items <iq/> listing a
                                   service's nodes (no XEP-0462 filter)
    ::tacky::spaces::filtered_items_request SERVICE -> the same with XEP-0462's
                                   <filter/> naming urn:xmpp:spaces:0 alone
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
    ::tacky::spaces::content_of ITEMS -> the same of a list of <item/>s
    ::tacky::spaces::image_url INFOS -> the first https url among INFO dicts
    ::tacky::spaces::room_item ROOM ?NAME? -> the <item/> publishing ROOM as a
                                   XEP-0402 <conference/>
    ::tacky::spaces::parent DISCOINFO -> the space a room's disco#info names
                                   ({service S node N}), its urn:xmpp:spaces:0
                                   form's `parent` first, then, in a room
                                   with the urn:xmpp:spaces:0 feature,
                                   muc#roomconfig_pubsub; "" for none. The
                                   room's claim (the module checks it)
    ::tacky::spaces::uri SERVICE NODE -> xmpp:SERVICE?;node=NODE
    ::tacky::spaces::parse_uri URI  -> {service S node N}, "" when URI names no
                                   pubsub node or its service is no bare JID
    ::tacky::spaces::ref JID        -> {service S node N} of a space's wire JID
                                   (SERVICE/NODE) or its xmpp: URI, an error
                                   for anything else
    ::tacky::spaces::wire_jid SERVICE NODE -> SERVICE/NODE
    ::tacky::spaces::parse_mine IQ  -> the nodes an XEP-0060 <subscriptions/>
                                   or <affiliations/> answer names, with the
                                   state: {{node N state S} ..}, S a
                                   subscription (subscribed, pending) or an
                                   affiliation (owner, publisher, member)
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
    variable NS_FILTER urn:xmpp:pubsub-filter:0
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
    set pubsub [lindex [xsearch $iq pubsub -ns $NS_PUBSUB] 0]
    set items [expr {$pubsub eq "" ? "" : [lindex [xsearch $pubsub items] 0]}]
    content_of [expr {$items eq "" ? {} : [xsearch $items item]}]
}

proc ::tacky::spaces::content_of {items} {
    variable NS_BOOKMARK
    variable NS_SUBSCRIPTION
    variable AVATAR_ITEM
    variable BANNER_ITEM
    set rooms {}
    set nodes {}
    set avatar {}
    set banner {}
    foreach item $items {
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

# The https URL of an image's XEP-0084 <info/>s, "" for none.
proc ::tacky::spaces::image_url {infos} {
    foreach info $infos {
        set url [dict getdef $info url ""]
        if {[string match -nocase https://* $url]} { return $url }
    }
    return ""
}

# XEP-0462: the disco#items <iq/> asking SERVICE for its spaces' nodes alone.
proc ::tacky::spaces::filtered_items_request {service} {
    variable NS
    variable NS_ITEMS
    variable NS_FILTER
    j iq -type get -to $service {
        j query -ns $NS_ITEMS {
            j filter -ns $NS_FILTER {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body $NS_FILTER }
                    j field -type list-multi -var included-types { j value -body $NS }
                }
            }
        }
    }
}

proc ::tacky::spaces::room_item {room {name ""}} {
    variable NS_BOOKMARK
    set opts {}
    if {$name ne ""} { lappend opts -name $name }
    j item -id $room { j conference -ns $NS_BOOKMARK {*}$opts }
}

# muc#roomconfig_pubsub is XEP-0045's "associated node", which a room may
# name for anything: it stands for the space (XEP-0503's backward
# compatibility) only where the room says urn:xmpp:spaces:0.
proc ::tacky::spaces::parent {iq} {
    variable NS
    variable NS_INFO
    set query [lindex [xsearch $iq query -ns $NS_INFO] 0]
    if {$query eq ""} { return "" }
    set where [list $NS parent]
    if {$NS in [xsearch $query feature -gather @var]} {
        lappend where http://jabber.org/protocol/muc#roominfo muc#roomconfig_pubsub
    }
    foreach {formType var} $where {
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
    set service [dict get $u jid]
    if {[dict get $u action] ne "" || $node eq "" || $service eq ""
            || ![jid valid $service] || [jid resource $service] ne ""} {
        return ""
    }
    dict create service $service node $node
}

proc ::tacky::spaces::wire_jid {service node} {
    return $service/$node
}

proc ::tacky::spaces::ref {jid} {
    if {[string match -nocase xmpp:* $jid]} {
        set p [parse_uri $jid]
        if {$p eq ""} { error "spaces: \"$jid\" names no space" }
        return $p
    }
    if {![jid valid $jid] || [jid resource $jid] eq ""} {
        error "spaces: a space's JID is its service and node, SERVICE/NODE"
    }
    dict create service [jid norm [jid bare $jid]] node [jid resource $jid]
}

proc ::tacky::spaces::parse_mine {iq} {
    variable NS_PUBSUB
    set out {}
    set pubsub [lindex [xsearch $iq pubsub] 0]
    if {$pubsub eq ""} { return {} }
    foreach holder [concat [xsearch $pubsub subscriptions] [xsearch $pubsub affiliations]] {
        foreach e [concat [xsearch $holder subscription] [xsearch $holder affiliation]] {
            set a [dict get $e attrs]
            set node [dict getdef $a node ""]
            set state [dict getdef $a subscription [dict getdef $a affiliation ""]]
            if {$node eq "" || $state ni {subscribed pending owner publisher member}} continue
            lappend out [dict create node $node state $state]
        }
    }
    return $out
}

tacky::type tacky_spaces {
    option -client -readonly yes
    variable client

    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    # The most spaces `list` reads, and the most nodes `browse` asks of.
    typevariable MaxSpaces 200
    # The most spaces a session asks for their items to check a room's
    # claim (§5.5), beside the ones kept.
    typevariable MaxChecks 200

    # A `list` or `browse` under way: tag -> {left N spaces {node dict ..}
    # order {..} service S command C onerror E keep 0|1}.
    variable Lists -array {}
    variable ListSeq 0

    # The account's spaces (on its server's service) as last read, kept up
    # to date by the service's notifications: wire JID -> {service S node
    # N meta {title ..} items {ID ITEM ..} state S}, in list's order.
    # KeptDone once a `list` filled it this session: `list` then answers
    # from it with nothing sent.
    variable Kept {}
    variable KeptDone 0
    # §5.5: room -> the space it claims (muc SpaceOf), room -> 0|1 whether
    # that space lists it; space -> its rooms as asked this session (one
    # not kept), space -> the rooms waiting for that answer.
    variable Claims {}
    variable Verified {}
    variable Checked {}
    variable Checking {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {$client pubsub kind spaces [mymethod OnNotification]}
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self muc:<Space> [mymethod OnRoomSpace]
        $client bus subscribe $self muc:<RoomInfo> [mymethod OnRoomSpace]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub kind spaces ""}
        array unset Lists
    }

    method Service {} { return pubsub.[jid domain [$client cget -jid]] }
    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method Pubsub {service iqtype payload command onerror fallback} {
        $client iq request -type $iqtype -to $service \
            -payload $payload \
            -command [mymethod OnAnswer $command $onerror $fallback]
    }

    # An answer's result handed to $command, a refusal to $onerror in words.
    method OnAnswer {command onerror fallback stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            set text [dict get $err text]
            if {$text eq ""} { set text "$fallback ([dict get $err condition])" }
            $self Refuse $onerror $text
            return
        }
        if {$command ne ""} { {*}$command $stanza }
    }

    method Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text } else { jlog warn "spaces: $text" }
    }

    method Changed {} { $client emit spaces <Changed> -acc [$self Me] }

    # Notifications missed while away: the next list asks again, and each
    # room's claim is checked again.
    method OnDisconnect {args} {
        set KeptDone 0
        set Checked {}
        set Checking {}
    }

    # -- what is kept -----------------------------------------------------

    # Our subscription to a space's node, remembered with pubsub (kind
    # spaces), so its notifications reach OnNotification; "-" forgets it.
    method Remember {service node kind} {
        catch {$client pubsub Remember $service $node $kind}
    }

    method Keep {service node meta items state} {
        set jid [::tacky::spaces::wire_jid $service $node]
        dict set Kept $jid [dict create service $service node $node meta $meta \
            items $items state $state]
        $self Remember $service $node spaces
        $self Reverify $jid
    }

    method Unkeep {jid} {
        if {![dict exists $Kept $jid]} return
        dict unset Kept $jid
        $self Reverify $jid
    }

    # The Space a kept entry is.
    method SpaceOf {jid} {
        set k [dict get $Kept $jid]
        set content [::tacky::spaces::content_of [dict values [dict get $k items]]]
        set name [dict getdef [dict get $k meta] title ""]
        if {$name eq ""} { set name [dict get $k node] }
        dict create jid $jid name $name \
            rooms [lmap r [dict get $content rooms] {jid norm [dict get $r jid]}] \
            avatar [::tacky::spaces::image_url [dict get $content avatar]] \
            banner [::tacky::spaces::image_url [dict get $content banner]] \
            subnodes [lmap n [dict get $content nodes] {
                ::tacky::spaces::uri [dict get $n server] [dict get $n node]
            }] \
            state [dict get $k state]
    }

    # A notification of a space we subscribed to (pubsub's generic client,
    # which takes it only from the service and node we hold a subscription
    # to): its items published and retracted, the node purged, deleted or
    # configured, laid over what is kept and told as <Changed>.
    method OnNotification {stanza} {
        set from [jid norm [xsearch $stanza -get @from]]
        set event [lindex [xsearch $stanza event -ns ${NS_PUBSUB}#event] 0]
        if {$event eq ""} return
        set sub [lindex [dict get $event children] 0]
        set node [xsearch $sub -get @node]
        if {$node eq ""} return
        set jid [::tacky::spaces::wire_jid $from $node]
        if {![dict exists $Kept $jid]} {
            # Not read this session: the next list reads it.
            set KeptDone 0
            $self Changed
            return
        }
        switch -- [dict get $sub tag] {
            items {
                set items [dict get $Kept $jid items]
                foreach i [dict get $sub children] {
                    set id [xsearch $i -get @id]
                    if {$id eq ""} continue
                    switch -- [dict get $i tag] {
                        item {
                            # A notification without its payload says
                            # nothing of the item: asked again.
                            if {![llength [dict get $i children]]} { set KeptDone 0; continue }
                            dict set items $id $i
                        }
                        retract { dict unset items $id }
                    }
                }
                dict set Kept $jid items $items
            }
            purge { dict set Kept $jid items {} }
            delete {
                $self Unkeep $jid
                $self Changed
                return
            }
            configuration {
                set v [::tacky::spaces::FormValues $sub http://jabber.org/protocol/pubsub#node_config]
                if {[dict exists $v pubsub#title]} {
                    dict set Kept $jid meta title [lindex [dict get $v pubsub#title] 0]
                }
            }
            default return
        }
        $self Reverify $jid
        $self Changed
    }

    # -- list and browse ---------------------------------------------------

    method list {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces list $opts(-command) $opts(-onerror)]
        if {$KeptDone} {
            set out [lmap jid [dict keys $Kept] { $self SpaceOf $jid }]
            if {$opts(-command) ne ""} { {*}$opts(-command) $out }
            return
        }
        set service [$self Service]
        set tag [incr ListSeq]
        set Lists($tag) [dict create left 2 states {} service $service \
            command $opts(-command) onerror $opts(-onerror) failed 0 keep 1]
        $client iq request -type get -to $service \
            -payload [j pubsub -ns $NS_PUBSUB { j subscriptions }] \
            -command [mymethod OnMine $tag]
        $client iq request -type get -to $service \
            -payload [j pubsub -ns $NS_PUBSUB { j affiliations }] \
            -command [mymethod OnMine $tag]
    }

    method OnMine {tag stanza} {
        if {![info exists Lists($tag)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach m [::tacky::spaces::parse_mine $stanza] {
                set node [dict get $m node]
                if {![dict exists $Lists($tag) states $node]} {
                    dict set Lists($tag) states $node [dict get $m state]
                }
            }
        } else {
            dict incr Lists($tag) failed
            set err [stanza_error $stanza]
            dict set Lists($tag) error [expr {[dict get $err text] ne ""
                ? [dict get $err text] : "The service listed no spaces ([dict get $err condition])"}]
        }
        dict incr Lists($tag) left -1
        if {[dict get $Lists($tag) left] > 0} return
        if {[dict get $Lists($tag) failed] == 2} {
            set l $Lists($tag)
            unset Lists($tag)
            $self Refuse [dict get $l onerror] [dict get $l error]
            return
        }
        $self ReadNodes $tag [dict keys [dict get $Lists($tag) states]]
    }

    # Each of $nodes' disco#info and items asked, at most MaxSpaces.
    method ReadNodes {tag nodes} {
        set nodes [lrange $nodes 0 $MaxSpaces-1]
        dict set Lists($tag) order $nodes
        dict set Lists($tag) spaces {}
        dict set Lists($tag) left [expr {2 * [llength $nodes]}]
        if {![llength $nodes]} { $self ListDone $tag; return }
        set service [dict get $Lists($tag) service]
        foreach node $nodes {
            $client iq request -type get -to $service \
                -payload [j query -ns $NS_INFO -node $node] \
                -command [mymethod OnSpaceInfo $tag $node]
            $client iq request -type get -to $service \
                -payload [lindex [dict get [::tacky::spaces::content_request $service $node] children] 0] \
                -command [mymethod OnSpaceItems $tag $node]
        }
    }

    method OnSpaceInfo {tag node stanza} {
        if {![info exists Lists($tag)]} return
        set meta [expr {[xsearch $stanza -get @type] eq "result"
            ? [::tacky::spaces::parse_meta $stanza] : ""}]
        dict set Lists($tag) spaces $node meta $meta
        $self ListStep $tag
    }

    method OnSpaceItems {tag node stanza} {
        if {![info exists Lists($tag)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set holder [lindex [xsearch $stanza pubsub -ns $NS_PUBSUB] 0]
            set items {}
            if {$holder ne ""} {
                foreach i [xsearch [lindex [xsearch $holder items] 0] item] {
                    set id [xsearch $i -get @id]
                    if {$id ne ""} { dict set items $id $i }
                }
            }
            dict set Lists($tag) spaces $node items $items
        }
        $self ListStep $tag
    }

    method ListStep {tag} {
        dict incr Lists($tag) left -1
        if {[dict get $Lists($tag) left] <= 0} { $self ListDone $tag }
    }

    # $keep: 1 a `list`, whose answer replaces what is kept; 2 one space
    # joined, added to it; 0 a `browse`, which keeps nothing.
    method ListDone {tag} {
        set l $Lists($tag)
        unset Lists($tag)
        set service [dict get $l service]
        set keep [dict get $l keep]
        set before [dict keys $Kept]
        if {$keep == 1} { set Kept {} }
        set out {}
        foreach node [dict get $l order] {
            set sp [dict getdef [dict get $l spaces] $node {}]
            set meta [dict getdef $sp meta ""]
            if {$meta eq ""} continue
            set jid [::tacky::spaces::wire_jid $service $node]
            set state [dict getdef [dict get $l states] $node ""]
            # browse: our own word for a space we belong to.
            if {!$keep && $state eq "" && [dict exists $Kept $jid]} {
                set state [dict get $Kept $jid state]
            }
            set entry [dict create service $service node $node meta $meta \
                items [dict getdef $sp items {}] state $state]
            if {$keep} {
                dict set Kept $jid $entry
                $self Remember $service $node spaces
                lappend out [$self SpaceOf $jid]
            } else {
                set saved $Kept
                dict set Kept $jid $entry
                lappend out [$self SpaceOf $jid]
                set Kept $saved
            }
        }
        if {$keep} {
            foreach jid [lsort -unique [concat $before [dict keys $Kept]]] { $self Reverify $jid }
        }
        # A list whose two questions were both answered is the whole truth.
        if {$keep == 1 && [dict get $l failed] == 0} { set KeptDone 1 }
        if {[dict get $l command] ne ""} { {*}[dict get $l command] $out }
    }

    # Another service's spaces (or our own server's, all of them): its
    # nodes by disco#items, asked with XEP-0462's filter on pubsub#type
    # urn:xmpp:spaces:0 where the service advertises urn:xmpp:pubsub-filter:0,
    # else every node and each one's disco#info told apart (at most
    # MaxSpaces nodes either way).
    method browse {args} {
        array set opts {-command "" -onerror "" -jid ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces browse $opts(-command) $opts(-onerror)]
        set service $opts(-jid)
        if {[catch {jid norm $service} service] || ![jid valid $service]
                || [jid resource $service] ne "" || $service eq ""} {
            error "spaces browse: -jid is a pubsub service's JID"
        }
        set tag [incr ListSeq]
        set Lists($tag) [dict create left 0 states {} service $service \
            command $opts(-command) onerror $opts(-onerror) failed 0 keep 0]
        $client iq request -type get -to $service -payload [j query -ns $NS_INFO] \
            -command [mymethod OnServiceInfo $tag]
    }

    method OnServiceInfo {tag stanza} {
        if {![info exists Lists($tag)]} return
        set service [dict get $Lists($tag) service]
        set filter [expr {[xsearch $stanza -get @type] eq "result"
            && $::tacky::spaces::NS_FILTER in [xsearch $stanza query feature -gather @var]}]
        set req [expr {$filter ? [::tacky::spaces::filtered_items_request $service]
            : [::tacky::spaces::items_request $service]}]
        $client iq request -type get -to $service \
            -payload [lindex [dict get $req children] 0] \
            -command [mymethod OnServiceItems $tag]
    }

    method OnServiceItems {tag stanza} {
        if {![info exists Lists($tag)]} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set l $Lists($tag)
            unset Lists($tag)
            set err [stanza_error $stanza]
            $self Refuse [dict get $l onerror] [expr {[dict get $err text] ne ""
                ? [dict get $err text] : "The service listed no nodes ([dict get $err condition])"}]
            return
        }
        set service [dict get $Lists($tag) service]
        set nodes {}
        foreach it [::tacky::spaces::parse_items $stanza] {
            if {[catch {jid norm [dict get $it jid]} j] || $j ne $service} continue
            if {[dict get $it node] ni $nodes} { lappend nodes [dict get $it node] }
        }
        $self ReadNodes $tag $nodes
    }

    # -- §5.5: a room's claim checked against its space -------------------

    #   $client spaces Verified $room   -> 1 when the space the room's
    #       disco#info names lists it among its items, 0 otherwise (not yet
    #       checked, or not listed); a change is told on the bus as
    #       spaces:<Verified> -jid ROOM.
    method Verified {room} {
        if {[catch {jid norm $room} room]} { return 0 }
        dict getdef $Verified $room 0
    }

    # muc told of a room's disco#info, or of the space it names.
    method OnRoomSpace {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room]} return
        if {[catch {$client muc SpaceOf $room} space]} return
        if {$space eq ""} {
            dict unset Claims $room
            $self Decide $room 0
            return
        }
        dict set Claims $room $space
        if {[dict exists $Kept $space] || [dict exists $Checked $space]} {
            $self Decide $room [$self Names $space $room]
            return
        }
        if {[dict exists $Checking $space]} {
            if {$room ni [dict get $Checking $space]} { dict lappend Checking $space $room }
            return
        }
        if {[dict size $Checked] + [dict size $Checking] >= $MaxChecks} return
        if {[catch {::tacky::spaces::ref $space} r]} return
        # Only our own server's pubsub service is asked (FABLE-REVIEW M9):
        # the claim is the room owner's to write, and asking the service it
        # names would tell any JID they chose our full JID each time we
        # come online. A claim of another service's space stays unverified
        # unless that space is one we keep (above).
        if {[catch {jid norm [dict get $r service]} svc] || $svc ne [jid norm [$self Service]]} {
            $self Decide $room 0
            return
        }
        dict set Checking $space [list $room]
        $client iq request -type get -to [dict get $r service] \
            -payload [lindex [dict get [::tacky::spaces::content_request \
                [dict get $r service] [dict get $r node]] children] 0] \
            -command [mymethod OnChecked $space]
    }

    method OnChecked {space stanza} {
        if {![dict exists $Checking $space]} return
        set rooms [dict get $Checking $space]
        dict unset Checking $space
        set listed {}
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach r [dict get [::tacky::spaces::parse_content $stanza] rooms] {
                lappend listed [jid norm [dict get $r jid]]
            }
        }
        dict set Checked $space $listed
        foreach room $rooms {
            if {[dict getdef $Claims $room ""] eq $space} {
                $self Decide $room [expr {$room in $listed}]
            }
        }
    }

    # Whether space $space (kept, or asked this session) lists $room.
    method Names {space room} {
        if {[dict exists $Kept $space]} {
            return [expr {$room in [dict get [$self SpaceOf $space] rooms]}]
        }
        expr {$room in [dict getdef $Checked $space {}]}
    }

    # The rooms that claim $space, checked again against what is kept.
    method Reverify {space} {
        dict for {room claim} $Claims {
            if {$claim ne $space} continue
            if {![dict exists $Kept $space] && ![dict exists $Checked $space]} {
                # No longer kept: asked again on the room's next disco#info.
                $self Decide $room 0
                continue
            }
            $self Decide $room [$self Names $space $room]
        }
    }

    method Decide {room v} {
        if {[dict getdef $Verified $room 0] == $v} return
        if {$v} { dict set Verified $room 1 } else { dict unset Verified $room }
        $client bus publish spaces:<Verified> -jid $room
    }

    # -- create, join, leave, delete ---------------------------------------

    method create {args} {
        array set opts {-command "" -onerror "" -private 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces create $opts(-command) $opts(-onerror)]
        set name [string trim $opts(-name)]
        if {$name eq ""} { error "spaces create: -name is empty" }
        set exposure [expr {[string is true -strict $opts(-private)] ? "private" : "public"}]
        set service [$self Service]
        binary scan [::tacky::crypto::random 6] H* hex
        set node space-$hex
        set config [concat [::tacky::spaces::node_config $exposure] [list pubsub#title $name]]
        $self Pubsub $service set [j pubsub -ns $NS_PUBSUB {
            j create -node $node
            j configure {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/pubsub#node_config
                    }
                    foreach {var value} $config {
                        j field -var $var { j value -body $value }
                    }
                }
            }
        }] [mymethod OnCreated $service $node $name $opts(-command) $opts(-onerror)] \
            $opts(-onerror) "The service made no space"
    }

    method OnCreated {service node name command onerror stanza} {
        # The service may name the node itself (an instant node).
        set given [xsearch $stanza pubsub create -get @node]
        if {$given ne ""} { set node $given }
        $self Subscribe $service $node \
            [list apply {{self service node name command jid state} {
                $self Keep $service $node [dict create title $name] {} $state
                $self Changed
                if {$command ne ""} { {*}$command $jid }
            }} $self $service $node $name $command [::tacky::spaces::wire_jid $service $node]] $onerror
    }

    method Subscribe {service node command onerror} {
        set me [$self Me]
        $self Pubsub $service set [j pubsub -ns $NS_PUBSUB {
            j subscribe -node $node -jid $me
        }] [mymethod OnSubscribed $command] $onerror "The space did not take us in"
    }

    method OnSubscribed {command stanza} {
        set state [xsearch $stanza pubsub subscription -get @subscription]
        if {$state eq ""} { set state subscribed }
        if {$command ne ""} { {*}$command $state }
    }

    method join {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces join $opts(-command) $opts(-onerror)]
        set r [::tacky::spaces::ref $opts(-jid)]
        $self Subscribe [dict get $r service] [dict get $r node] \
            [mymethod Joined [dict get $r service] [dict get $r node] $opts(-command)] $opts(-onerror)
    }

    # Joined: a space of our own server's is read into what is kept (its
    # name and items) before <Changed>, so list has it with nothing asked.
    method Joined {service node command state} {
        set done [list apply {{self command state} {
            $self Changed
            if {$command ne ""} { {*}$command $state }
        }} $self $command $state]
        if {$service ne [$self Service] || !$KeptDone} {
            {*}$done
            return
        }
        set tag [incr ListSeq]
        set Lists($tag) [dict create left 0 states [dict create $node $state] \
            service $service command [list apply {{done out} { {*}$done }} $done] \
            onerror "" failed 0 keep 2]
        $self ReadNodes $tag [list $node]
    }

    method leave {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces leave $opts(-command) $opts(-onerror)]
        set r [::tacky::spaces::ref $opts(-jid)]
        set me [$self Me]
        set node [dict get $r node]
        set jid [::tacky::spaces::wire_jid [dict get $r service] $node]
        $self Pubsub [dict get $r service] set [j pubsub -ns $NS_PUBSUB {
            j unsubscribe -node $node -jid $me
        }] [mymethod Gone [dict get $r service] $node $opts(-command)] $opts(-onerror) \
            "The space did not let us go"
    }

    method delete {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces delete $opts(-command) $opts(-onerror)]
        set r [::tacky::spaces::ref $opts(-jid)]
        set node [dict get $r node]
        $self Pubsub [dict get $r service] set [j pubsub -ns $NS_OWNER {
            j delete -node $node
        }] [mymethod Gone [dict get $r service] $node $opts(-command)] $opts(-onerror) \
            "The space was not deleted"
    }

    # A space left or deleted: no longer kept, its notifications not taken.
    method Gone {service node command stanza} {
        catch {$client pubsub ForgetKind $service $node spaces}
        $self Unkeep [::tacky::spaces::wire_jid $service $node]
        $self Done $command $stanza
    }

    # A change the service took: <Changed>, and "" for the caller.
    method Done {command stanza} {
        $self Changed
        if {$command ne ""} { {*}$command "" }
    }

    # -- rooms -----------------------------------------------------------

    method add_room {args} {
        array set opts {-command "" -onerror "" -name ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces add_room $opts(-command) $opts(-onerror)]
        set r [::tacky::spaces::ref $opts(-jid)]
        set room [jid norm $opts(-room)]
        if {![jid valid $room] || [jid resource $room] ne "" || [jid username $room] eq ""} {
            error "spaces add_room: -room is a room's bare JID"
        }
        set node [dict get $r node]
        set item [::tacky::spaces::room_item $room $opts(-name)]
        $self Pubsub [dict get $r service] set [j pubsub -ns $NS_PUBSUB {
            j publish -node $node { j #as-is $item }
        }] [mymethod Published [::tacky::spaces::wire_jid [dict get $r service] $node] \
            $room $item $opts(-command)] $opts(-onerror) "The space did not take the room"
    }

    method remove_room {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client spaces remove_room \
                $opts(-command) $opts(-onerror)]
        set r [::tacky::spaces::ref $opts(-jid)]
        set room [jid norm $opts(-room)]
        set node [dict get $r node]
        $self Pubsub [dict get $r service] set [j pubsub -ns $NS_PUBSUB {
            j retract -node $node -notify true { j item -id $room }
        }] [mymethod Published [::tacky::spaces::wire_jid [dict get $r service] $node] \
            $room "" $opts(-command)] $opts(-onerror) "The space kept the room"
    }

    # The service took a room's item ($item, "" for its retraction): laid
    # over what is kept at once, whether or not its notification follows.
    method Published {jid room item command stanza} {
        if {[dict exists $Kept $jid]} {
            set items [dict get $Kept $jid items]
            if {$item eq ""} { dict unset items $room } else { dict set items $room $item }
            dict set Kept $jid items $items
            $self Reverify $jid
        }
        $self Done $command $stanza
    }
}
