if 0 {
    tacky_mux - the client of a MUX service (https://ns.another.im/mux/0,
    the MUX design; the service's docs/protocol mux-0, mux-perm-0 and
    mux-policy-0), since 1.3.0-rc1.

    A MUX room (room@service) is a world with members, hats and channels;
    its JID is also its first text channel (the lobby), its other channels
    are JIDs of their own on the same service. Every text channel is a
    complete XEP-0045 room, and its chat is the muc module's: this module
    is the native side alone (disco, forms, IQs and the room's space node),
    nothing of a channel's messages or occupants.

    Tacky API (every method takes -acc and answers through -command, a
    refusal through -onerror in words: the service's <text/>, else a
    sentence per condition):
        mux services                       -> list of MuxService: the
            account's server's disco#items, each item's disco#info read (at
            most 50), those advertising https://ns.another.im/mux/0; the
            policy form (https://ns.another.im/mux/policy/0) and whether we
            may create (the per-requester #create feature)
        mux service -jid J                 -> MuxService: one service's
            disco#info, of any server (since 1.3.0-rc1); refused when it
            does not advertise https://ns.another.im/mux/0
        mux rooms -service J               -> its public rooms (disco#items
            node https://ns.another.im/mux/0#rooms); an item of another
            domain is left out
        mux room -jid R                    -> MuxRoom: a room's or a
            channel's disco#info (#room, #channel and muc#roominfo forms),
            learnt for the chat row too (LearnInfo); for a room's JID our
            own <permissions/> there as well: member, affiliation, hats
        mux channels -room R               -> list of MuxChannel: the room's
            space node items (XEP-0503 urn:xmpp:spaces:0 on the room JID)
        mux create -service J -name N ?-slug? ?-description? ?-public?
            ?-join_model? ?-template? ?-creation_token? ?-rules_accepted?
            ?-guests?                        -> MuxCreated (<create/>); a
            meeting's (-template meeting) with its invite link (invite)
        mux create_channel -room R -slug S ?-name? ?-kind? ?-privacy?
            ?-hats? ?-category? ?-position? ?-requires {FEATURE ..}?
                                            -> MuxCreated (<create-channel/>)
        mux update_room -room R ?-name? ?-description? ?-public?
            ?-join_model? ?-invite_create? ?-guests?
                                            -> "" (<update/> to the room)
        mux update_channel -jid C ?-name? ?-position? ?-category?
            ?-privacy? ?-hats? ?-slug? ?-requires? ?-history_from_members?
                                            -> "" (<update/> to the channel)
        mux delete_channel -jid C ?-reason? -> "" (<destroy/> to a channel;
            its disco#info is asked first, and a room's JID is refused: the
            same <destroy/> there would end the whole room)
        mux destroy -room R ?-reason?       -> "" (<destroy/> to the room)
        mux join -room R ?-nick? ?-token? ?-subscriptions {CHANNEL LEVEL ..}?
                                            -> MuxJoined (<join/>); the
            room's space node notifications are taken from then on
        mux leave -room R                   -> "" (<leave/>)
        mux set_subscription -room R -channel C -level L
                                            -> list of MuxSubscription; L
            `default` (since 1.3.0-rc4) drops our own choice in C and hands
            it back to the room's default rules (mux-0 8.2)
        mux subscriptions -room R           -> list of MuxSubscription, ours
            in the room (since 1.3.0-rc4); each says its origin (explicit:
            ours; default: the service's, `hat` the rule's hat when a rule
            set it)
        mux default_subscriptions -room R   -> MuxDefaultSubscriptions: the
            room's rules of default subscriptions (since 1.3.0-rc4)
        mux set_default_subscriptions -room R -rules {RULE ..} ?-version V?
                                            -> MuxDefaultSubscriptions: the
            list replaced (manage-channels or manage-room), RULE a dict
            {hat URI ?category C? level L}; a stale -version is refused
        mux participants -room R ?-after? ?-max? ?-online? ?-hat? ?-query?
            ?-since?                         -> MuxParticipants
        mux summary -room R ?-since {CHANNEL ID ..}?
                                            -> list of MuxChannelSummary
        mux set_nick -room R -nick N        -> ""
        mux permissions -jid J              -> MuxPermissions (the set,
            our affiliation and the hats we wear)
        mux catalogue -room R               -> list of MuxPermission
        mux overwrites -channel C           -> MuxOverwrites
        mux set_overwrites -channel C -version V -overwrites {OW ..}
                                            -> MuxOverwrites
        mux hats -room R                    -> list of MuxHat (XEP-0317 list)
        mux create_hat -room R -title T ?-uri? ?-hue? ?-permissions?
            ?-position? ?-mentionable? ?-hoist? -> the hat's URI (the
            room's result form's hats#uri, else the one asked for); giving,
            taking and destroying hats are muc's assign_hat, unassign_hat
            and destroy_hat on the room's JID
        mux invite -room R ?-channel? ?-expire? ?-uses? ?-grant? ?-hats?
            ?-label?                         -> MuxInvite (XEP-0488 <request/>)
        mux invites -room R                 -> list of MuxInvite
        mux revoke_invite -room R -id ID|-token T -> ""
        mux preview -room R -token T        -> MuxPreview
        mux megolm_invite -channel C -user MXID
        mux megolm_remove -channel C -user MXID ?-reason?
                                            -> "" (since 1.3.0-rc7: a Megolm
            channel's Matrix guests, <invite/> and <remove/> under
            https://ns.another.im/mux-megolm/0 to the channel)
        mux megolm_members -channel C       -> list of MuxMegolmMember

    Events (tacky listen mux <Name>, each with -acc):
        <RoomChanged> -room R -gone 0|1   created, changed or destroyed through
                                          the methods, or its #room form read
                                          otherwise than before
        <Joined> -room R -nick N -occupant_id ID
        <Left> -room R
        <JoinRefused> -room R -condition C -app A -text T
                                          a mux join refused: the stanza
                                          error's condition, its application
                                          condition (approval-required for a
                                          knock filed, expired-token, ...; ""
                                          for none) and the words -onerror
                                          got
        <SubscriptionsChanged> -room R -subscriptions {MuxSubscription ..}
                                          since 1.3.0-rc4: the room's default
                                          rules moved some of our
                                          subscriptions (a headline from the
                                          room's JID, taken only from a room
                                          we know as a MUX room); a row that
                                          went has level none
        <PermissionsChanged> -room R -channel C -version V -allow {..} -until US
                                          from a join's answer, a permissions
                                          answer, or our own presence (110) in
                                          a known MUX channel carrying
                                          <permissions xmlns='https://ns.another.im/mux/perm/0'/>
                                          (which the MUX service does not
                                          send yet: an admin's change is
                                          learnt at the next permissions)
        <ChannelsChanged> -room R -changed {JID ..} -removed {JID ..}
                                          the room's space node told of an item
                                          published or retracted (a headline
                                          from the room's bare JID, which the
                                          pubsub module takes only from a node
                                          we hold: Remember on join and on
                                          create), or a channel we made or
                                          removed -- told by the method and
                                          again by the service's headline,
                                          so a host may see one change
                                          twice. Only a device that joined
                                          or created the room here follows
                                          the node; another device (or a
                                          member by the MUC face alone)
                                          reads `channels` again

    Internal, for muc and chatlist:
        $client mux LearnInfo $jid $stanza  a disco#info answer of $jid (muc's
            room info): its #channel form's room and kind kept in the store
            (module state mux_channel), told as mux:<Channel> -jid J on the
            bus; a room that names another domain is not believed
        $client mux ChannelOf $jid          -> {room R kind K}, "" for none
        $client mux IsMuxRoom $room        -> 1 when $room is known as a MUX
            room handing out invite links
        $client mux GuestJoinOf $room      -> {token T} of an anonymous
            account's native join this process (kept for its rejoin), ""
        $client mux JoinedRoom $room        -> {nick N occupant_id ID} of our
            native join this session, {} for none
        $client mux RoomOf $jid             -> the room a channel belongs to
        $client mux IsOmemoChannel $jid     -> 1 for a known channel that is
            not the lobby and has no requirements: an OMEMO channel (omemo
            keeps it encrypted, no switch; since the OM round, 2026-11-28)
        $client mux IsMegolmChannel $jid    -> 1 for a known channel, not the
            lobby, whose requirements name https://ns.another.im/megolm/0
            (since 1.3.0-rc8): a Megolm chat (the matrix module's), joined on
            its XEP-0045 face (NoMucFace is 0 for it)
        $client mux MegolmRotation $jid     -> {ms MS msgs N}, its room key's
            rotation periods (the item's <megolm/>), "" for another chat
        $client mux KeepChannel $jid $ch    -> a channel's {room R kind K}
            kept (muxvoice, from a voice channel's disco#info)
        $client mux MegolmOf M / MegolmRooms / MegolmInviter FROM /
            TakeMegolmInvite FROM / IsMegolm C / MegolmJidOf C /
            MegolmJoinChannel C / MegolmGatewayKnown
                                             a Megolm channel's Matrix room
            (since 1.3.0-rc7, the section "Megolm channels" below): chatlist's
            row of M?join, muc's invite and join of one, matrix's caps
        $client mux JoinByLink ROOM TOKEN NICK COMMAND ONERROR
                                             muc join_by_link for a known MUX
            room: the native join with the token, then muc join of the lobby
            without a password, so the token stays out of the bookmark

    Client-supplied identity is never taken: a reply is matched by the iq
    module to the entity asked, a space notification only from the room
    JID we joined, a presence's <permissions/> only from a channel whose
    room is known (and of the same domain) and only on our own presence.
    Nothing is advertised (a client joins MUX rooms, it serves none).

    The parsers, pure procs over node dicts:
    ::tacky::mux::form_values X        -> {var {value ..} ..} of a <x/> form
    ::tacky::mux::forms QUERY          -> {FORM_TYPE {var {value ..} ..} ..}
                                           of a disco#info <query/>
    ::tacky::mux::stamp S              -> microseconds of a XEP-0082 time, 0
                                           for none or nonsense
    ::tacky::mux::permissions NODE     -> {version V allow {..} until US} of
                                           a <permissions/> (or a node holding
                                           one), "" for none
    ::tacky::mux::channel_items PUBSUB ROOM -> the MuxChannel dicts of a
                                           space node's <items/> (or an iq
                                           holding one), ids of ROOM's domain
    ::tacky::mux::invite TOKEN         -> a MuxInvite dict of a XEP-0488
                                           <token/> with MUX's <invite/>
    ::tacky::mux::room_info JID STANZA -> the MuxRoom dict of a disco#info
                                           answer, "" for an error
    ::tacky::mux::subscriptions NODE   -> the MuxSubscription dicts of a
                                           <subscriptions/> (or a node holding
                                           one): channel level origin hat
    ::tacky::mux::default_rules NODE   -> the MuxDefaultSubscriptions dict of
                                           a <default-subscriptions/> (or a
                                           node holding one), "" for none
}

namespace eval ::tacky {}
namespace eval ::tacky::mux {
    variable NS https://ns.another.im/mux/0
    variable NS_PERM https://ns.another.im/mux/perm/0
    variable NS_POLICY https://ns.another.im/mux/policy/0
    variable NS_TOKEN urn:xmpp:muc-token-invite:0
    variable NS_SPACES urn:xmpp:spaces:0
    variable NS_BOOKMARK urn:xmpp:bookmarks:1
    variable NS_NODE_BOOKMARK urn:xmpp:pubsub-node-bookmark:0
    variable NS_HATS urn:xmpp:hats:0
    variable NS_INFO http://jabber.org/protocol/disco#info
    variable NS_DATA jabber:x:data
    # An MLS text channel's requirement (https://ns.another.im/mls/1).
    variable NS_MLS https://ns.another.im/mls/1
    # A Megolm channel's (since 1.3.0-rc7): a Matrix room on the account's
    # own gateway, the MUX component's docs/protocol/mux-megolm-0.md.
    variable NS_MM https://ns.another.im/mux-megolm/0
    # Megolm as a channel mode (since 1.3.0-rc8, docs/protocol/megolm-0.md
    # §5.2): a channel whose <requires/> names it is a XEP-0045 room whose
    # members speak Megolm (the matrix module's); its item's <megolm/>
    # carries the room key's rotation periods.
    variable NS_MG https://ns.another.im/megolm/0
}

proc ::tacky::mux::form_values {x} {
    set out {}
    foreach f [dict get [::tacky::forms::parse $x] fields] {
        if {[dict get $f var] eq ""} continue
        dict set out [dict get $f var] [dict get $f value]
    }
    return $out
}

proc ::tacky::mux::forms {query} {
    variable NS_DATA
    set out {}
    foreach x [xsearch $query x -ns $NS_DATA] {
        set v [form_values $x]
        set type [lindex [dict getdef $v FORM_TYPE {}] 0]
        if {$type eq "" || [dict exists $out $type]} continue
        dict set out $type $v
    }
    return $out
}

proc ::tacky::mux::One {values var {default ""}} {
    set v [dict getdef $values $var {}]
    if {![llength $v]} { return $default }
    return [lindex $v 0]
}

proc ::tacky::mux::Int {v {default 0}} {
    set v [string trim $v]
    if {[string is entier -strict $v]} { return [expr {$v}] }
    return $default
}

proc ::tacky::mux::Bool {v} {
    expr {[string trim $v] in {1 true}}
}

proc ::tacky::mux::stamp {s} {
    set s [string trim $s]
    if {$s eq "" || [catch {ParseTimestamp $s} us] || ![string is entier -strict $us]} {
        return 0
    }
    return $us
}

proc ::tacky::mux::permissions {node} {
    variable NS_PERM
    variable NS_HATS
    if {[dict get $node tag] ne "permissions" || [dict get $node ns] ne $NS_PERM} {
        set node [lindex [xsearch $node permissions -ns $NS_PERM] 0]
        if {$node eq ""} { return "" }
    }
    set a [dict get $node attrs]
    set aff [dict getdef $a affiliation ""]
    if {$aff ni {owner admin member none outcast}} { set aff "" }
    set hats {}
    foreach h [xsearch $node hat -ns $NS_HATS] {
        set ha [dict get $h attrs]
        if {[dict getdef $ha uri ""] eq ""} continue
        lappend hats [dict create uri [dict get $ha uri] title [dict getdef $ha title [dict get $ha uri]]]
    }
    dict create version [dict getdef $a version ""] \
        allow [lsort -unique [regexp -all -inline {[a-z0-9-]+} [dict getdef $a allow ""]]] \
        until [stamp [dict getdef $a until ""]] affiliation $aff hats $hats
}

# A channel's item of the space node: id the channel's JID, a XEP-0402
# <conference/> (a feed: a <pubsub-node/> bookmark) whose <extensions/>
# carry MUX's <channel/>. Items of another domain, and items that are no
# channel (the space's avatar), are left out.
proc ::tacky::mux::channel_items {node room} {
    variable NS
    variable NS_BOOKMARK
    variable NS_NODE_BOOKMARK
    set holder [lindex [xsearch $node pubsub items] 0]
    if {$holder eq "" && [dict get $node tag] eq "items"} { set holder $node }
    if {$holder eq ""} { return {} }
    set domain [jid domain $room]
    set out {}
    foreach item [xsearch $holder item] {
        set c [Item $item $domain]
        if {$c ne ""} { lappend out $c }
    }
    set sorted [lsort -integer -index 1 [lmap c $out { list $c [dict get $c position] }]]
    # lsort is a merge sort: equal positions keep the node's order.
    lmap p $sorted { lindex $p 0 }
}

proc ::tacky::mux::Item {item domain} {
    variable NS
    variable NS_MLS
    variable NS_MM
    variable NS_MG
    variable NS_BOOKMARK
    variable NS_NODE_BOOKMARK
    set id [xsearch $item -get @id]
    if {[catch {jid norm $id} jid] || ![jid valid $jid] || [jid resource $jid] ne ""
            || [jid username $jid] eq "" || [jid domain $jid] ne $domain} {
        return ""
    }
    set conf [lindex [xsearch $item conference -ns $NS_BOOKMARK] 0]
    set feed [lindex [xsearch $item pubsub-node -ns $NS_NODE_BOOKMARK] 0]
    set bm [expr {$conf ne "" ? $conf : $feed}]
    if {$bm eq ""} { return "" }
    set ext [lindex [xsearch $bm extensions channel -ns $NS] 0]
    set ea [expr {$ext eq "" ? {} : [dict get $ext attrs]}]
    set kind [dict getdef $ea kind [expr {$feed ne "" ? "feed" : "text"}]]
    if {$kind ni {text voice feed}} { set kind text }
    set ba [dict get $bm attrs]
    # What a client needs to join it (since 1.3.0-rc1, mux-0 7.1): the
    # feature vars of its <requires/>, beside <channel/> or inside it.
    set requires {}
    foreach r [concat [xsearch $bm extensions requires -ns $NS] [xsearch $bm extensions channel requires -ns $NS]] {
        foreach v [xsearch $r feature -gather @var] {
            if {$v ne "" && $v ni $requires} { lappend requires $v }
        }
    }
    # A Megolm channel's Matrix room (since 1.3.0-rc7): its <megolm/>
    # beside <channel/> or inside it, read only when <requires/> names it.
    set mm [lindex [concat [xsearch $bm extensions megolm -ns $NS_MM] \
        [xsearch $bm extensions channel megolm -ns $NS_MM]] 0]
    set facts [MegolmFacts [expr {$NS_MM in $requires}] \
        [expr {$mm eq "" ? {} : [dict get $mm attrs]}] jid room alias]
    set out [dict create jid $jid name [dict getdef $ba name ""] kind $kind \
        position [Int [dict getdef $ea position 0]] category [dict getdef $ea category ""] \
        mls [expr {$NS_MLS in $requires}] requires $requires \
        autojoin [Bool [dict getdef $ba autojoin 0]] \
        node [expr {$feed ne "" ? [dict getdef $ba node ""] : ""}] {*}$facts]
    # A Megolm channel's rotation periods (since 1.3.0-rc8): its
    # <megolm xmlns='…megolm/0'/>, megolm-0 7's defaults when it says none.
    if {$NS_MG in $requires} {
        set mg [lindex [concat [xsearch $bm extensions megolm -ns $NS_MG] \
            [xsearch $bm extensions channel megolm -ns $NS_MG]] 0]
        set ma [expr {$mg eq "" ? {} : [dict get $mg attrs]}]
        dict set out rotation_period_ms [Period [dict getdef $ma rotation_period_ms ""] 604800000]
        dict set out rotation_period_msgs [Period [dict getdef $ma rotation_period_msgs ""] 100]
    }
    return $out
}

# A rotation period V (a positive integer), else DEF.
proc ::tacky::mux::Period {v def} {
    if {[string is entier -strict $v] && $v > 0} { return [expr {$v}] }
    return $def
}

# A Megolm channel's facts (MuxChannel megolm, matrix_jid, matrix_room,
# matrix_alias) from the values A holds under the names JV, RV and AV:
# the room's JID at the gateway (a bare JID whose local part is a room's,
# #alias%server or !id%server), its room id (!id:server) and its alias
# (#alias:server); a value of another shape is "". Not a Megolm channel
# (ON 0): every fact empty.
proc ::tacky::mux::MegolmFacts {on a jv rv av} {
    set out [dict create megolm [expr {$on ? 1 : 0}] matrix_jid "" matrix_room "" matrix_alias ""]
    if {!$on} { return $out }
    set j [string trim [dict getdef $a $jv ""]]
    if {![catch {jid norm $j} j] && [jid valid $j] && [jid resource $j] eq ""
            && [regexp {^[#!][^%]+%[^%]+$} [jid username $j]]} {
        dict set out matrix_jid $j
    }
    set r [string trim [dict getdef $a $rv ""]]
    if {[regexp {^![^:\s]+:[^\s]+$} $r]} { dict set out matrix_room $r }
    set al [string trim [dict getdef $a $av ""]]
    if {[regexp {^#[^:\s]+:[^\s]+$} $al]} { dict set out matrix_alias $al }
    return $out
}

# The <subscription/> rows of a <subscriptions/> (mux-0 8, 8.2): a
# channel's level, its origin (explicit: the member's own, default: the
# service's; "" from a service before default subscriptions) and the hat
# of the rule that set a default ("" for none).
proc ::tacky::mux::subscriptions {node} {
    variable NS
    if {[dict get $node tag] ne "subscriptions"} {
        set node [lindex [xsearch $node subscriptions] 0]
        if {$node eq ""} { return {} }
    }
    set out {}
    foreach s [xsearch $node subscription] {
        set a [dict get $s attrs]
        if {[catch {jid norm [dict getdef $a channel ""]} c] || ![jid valid $c]} continue
        set origin [dict getdef $a origin ""]
        if {$origin ni {explicit default}} { set origin "" }
        lappend out [dict create channel $c level [dict getdef $a level none] origin $origin \
            hat [expr {$origin eq "default" ? [dict getdef $a hat ""] : ""}]]
    }
    return $out
}

# A room's rules of default subscriptions (mux-0 8.2): {version V rules
# {{hat H category C level L} ..}}, "" when NODE holds none.
proc ::tacky::mux::default_rules {node} {
    variable NS
    if {[dict get $node tag] ne "default-subscriptions"} {
        set node [lindex [xsearch $node default-subscriptions -ns $NS] 0]
        if {$node eq ""} { return "" }
    }
    set rules {}
    foreach r [xsearch $node rule] {
        set a [dict get $r attrs]
        set hat [dict getdef $a hat ""]
        set level [dict getdef $a level ""]
        if {$hat eq "" || $level ni {all mentions none}} continue
        lappend rules [dict create hat $hat category [dict getdef $a category ""] level $level]
    }
    return [dict create version [xsearch $node -get @version] rules $rules]
}

# The features a channel's <requires/> (in an error, an item) names.
proc ::tacky::mux::requires_of {node} {
    variable NS
    set out {}
    foreach r [xsearch $node requires -ns $NS] {
        foreach v [xsearch $r feature -gather @var] {
            if {$v ne "" && $v ni $out} { lappend out $v }
        }
    }
    return $out
}

proc ::tacky::mux::invite {token} {
    variable NS
    variable NS_TOKEN
    if {[dict get $token tag] ne "token"} {
        set token [lindex [xsearch $token token -ns $NS_TOKEN] 0]
        if {$token eq ""} { return "" }
    }
    set ta [dict get $token attrs]
    set text [string trim [dict get $token body]]
    set inv [lindex [xsearch $token invite -ns $NS] 0]
    set ia [expr {$inv eq "" ? {} : [dict get $inv attrs]}]
    dict create id [dict getdef $ia id ""] token $text uri [dict getdef $ia uri ""] \
        expire [stamp [dict getdef $ia expire ""]] \
        delay [Int [dict getdef $ta delay 0]] counter [Int [dict getdef $ta counter 0]] \
        uses [Int [dict getdef $ia uses 0]] scope [dict getdef $ia scope ""] \
        grant [dict getdef $ia grant ""] label [dict getdef $ia label ""] \
        creator [dict getdef $ta creator ""] revoked [Bool [dict getdef $ia revoked 0]] \
        {*}[expr {[dict exists $ta counter] ? [list uses_left [Int [dict get $ta counter]]] : ""}]
}

proc ::tacky::mux::room_info {jid stanza} {
    variable NS
    variable NS_INFO
    variable NS_MLS
    variable NS_MM
    variable NS_TOKEN
    if {[xsearch $stanza -get @type] ne "result"} { return "" }
    set query [lindex [xsearch $stanza query -ns $NS_INFO] 0]
    if {$query eq ""} { return "" }
    set features [lsort -unique [xsearch $query feature -gather @var]]
    set forms [forms $query]
    set room [dict getdef $forms ${NS}#room {}]
    set ri [dict getdef $forms http://jabber.org/protocol/muc#roominfo {}]
    set isRoom [dict exists $forms ${NS}#room]
    set name ""
    set pubsubName ""
    foreach i [xsearch $query identity] {
        set a [dict get $i attrs]
        set cat [dict getdef $a category ""]
        if {$cat eq "conference" && $name eq ""} { set name [dict getdef $a name ""] }
        if {$cat eq "pubsub" && $pubsubName eq ""} { set pubsubName [dict getdef $a name ""] }
    }
    if {$isRoom && $pubsubName ne ""} { set name $pubsubName }
    set out [dict create jid $jid name $name \
        description [One $ri muc#roominfo_description] is_room $isRoom \
        join_model [One $room join-model] members [Int [One $room members]] \
        online [Int [One $room online]] \
        invite_create [One $room invite-create] channels [Int [One $room channels]] \
        guests [Bool [One $room guests 0]] public [expr {"muc_public" in $features}] \
        token_invite [expr {$NS_TOKEN in $features}] features $features]
    if {[dict exists $forms ${NS}#channel]} {
        set c [dict get $forms ${NS}#channel]
        set requires [lsort -unique [dict getdef $c requires {}]]
        set mm [MegolmFacts [expr {$NS_MM in $requires}] \
            [dict create jid [One $c megolm#jid] room [One $c megolm#room] alias [One $c megolm#alias]] \
            jid room alias]
        dict set out channel [dict create kind [One $c kind text] room [One $c room] \
            privacy [One $c privacy] position [Int [One $c position]] \
            category [One $c category] \
            mls [expr {$NS_MLS in $requires || $NS_MLS in $features}] \
            requires $requires {*}$mm]
    }
    return $out
}

tacky::type tacky_mux {
    option -client -readonly yes
    variable client

    typevariable NS https://ns.another.im/mux/0
    typevariable NS_PERM https://ns.another.im/mux/perm/0
    typevariable NS_POLICY https://ns.another.im/mux/policy/0
    typevariable NS_TOKEN urn:xmpp:muc-token-invite:0
    typevariable NS_SPACES urn:xmpp:spaces:0
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_NICK http://jabber.org/protocol/nick
    typevariable NS_RSM http://jabber.org/protocol/rsm
    typevariable NS_HATS urn:xmpp:hats:0
    typevariable NS_MAM urn:xmpp:mam:2
    typevariable NS_OCCUPANT urn:xmpp:occupant-id:0
    typevariable NS_MUC_USER http://jabber.org/protocol/muc#user
    typevariable NS_DATA jabber:x:data
    typevariable NS_MM https://ns.another.im/mux-megolm/0
    typevariable LEVELS {all mentions none presence}
    # The most disco#items of the server whose disco#info services asks.
    typevariable MaxServices 50

    # Words for a refusal without the service's <text/>, per condition;
    # a method's own table first (Words).
    typevariable Conditions {
        conflict "The address is taken or was used before"
        jid-malformed "That is not a valid address"
        bad-request "The service refused a value"
        not-allowed "The service does not allow that"
        not-authorized "Not authorized"
        forbidden "We may not do that in this room"
        item-not-found "No such room or channel"
        gone "The room or channel was removed"
        redirect "The room or channel has moved"
        resource-constraint "Too many requests; try again later"
        policy-violation "The service's rules must be accepted first"
        registration-required "The room needs approval to join"
        not-acceptable "The room did not accept that"
        feature-not-implemented "The service does not support that"
        service-unavailable "The service does not support that"
        remote-server-timeout "The service did not answer"
    }

    # A join's refusals in words, per condition.
    typevariable JoinWords {
        registration-required "The request to join was sent; the room's admins have to approve it"
        not-authorized "The room takes new members by invitation only"
        forbidden "We are banned from this room"
        conflict "Another member has that nick"
        item-not-found "No such room"
        gone "The room was destroyed"
        redirect "The room has moved"
        bad-request "That is a channel; a room is joined at the room's JID"
    }

    # services in flight: tag -> {left N items {..} found {jid dict ..} ..}
    variable Services -array {}
    variable Seq 0
    # Rooms joined natively this session: room -> {nick N occupant_id ID}.
    variable Joined {}
    # An anonymous account's native joins this process (since
    # 1.3.0-rc1): room -> the token it joined with ("" for none), kept in
    # memory only, so that a guest the server gave a new JID after a lost
    # session joins again as it first did (muc.tcl LeaveStale; a
    # members-only room entered by link lets it back in).
    variable GuestJoins {}
    # channel JID -> {room R kind K}, as learnt (ChannelOf); "" when known
    # to be none.
    variable Channels -array {}
    # room -> its #room form's summary as last read (RoomChanged).
    variable RoomForms {}
    # room or channel -> the permissions version last told.
    variable PermVersion {}
    # Megolm channels (since 1.3.0-rc7): the Matrix room's JID M -> {channel
    # C room R after ID}, kept in the store (module mux_megolm, key M),
    # loaded on first use ("" before); M -> joining|waiting|joined this
    # session; M -> 1 while a catch-up runs.
    variable Megolm ""
    variable MegolmState {}
    variable MegolmWalks {}
    variable MegolmReadyTimer ""
    # MUX rooms a Megolm channel of was listed while our gateway was not
    # known (or another): read again when one is (MegolmGatewayKnown).
    variable MegolmUnusable {}
    # MUX rooms whose <permissions/> we asked this stream for our standing,
    # a Megolm channel of theirs listed while we did not know it
    # (MegolmAskStanding): room -> 1.
    variable MegolmAsked {}
    # Our room creates whose answer is still out, per service domain
    # (since 1.3.0-rc7): domain -> count. The service publishes the new
    # room's space node before it answers <created/>, so a headline from
    # a room of that service is its own traffic, not a stranger's
    # (ServiceTraffic).
    variable Creating {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {$client pubsub kind mux [mymethod OnSpaceEvent]}
        $client bus subscribe $self <Presence> [mymethod OnPresence]
        $client bus subscribe $self <Message> [mymethod OnMessage]
        $client bus subscribe $self <Ready> [mymethod MegolmOnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub kind mux ""}
        if {$MegolmReadyTimer ne ""} { catch {tacky::clock after cancel $MegolmReadyTimer} }
    }

    # -- requests ------------------------------------------------------------

    # An IQ to $to whose result goes to $onok, a refusal to $onerror in
    # words ($words: the method's own {condition text ..}).
    method Ask {iqtype to payload onok onerror fallback {words {}}} {
        $client iq request -type $iqtype -to $to -payload $payload \
            -command [mymethod Answer $onok $onerror $fallback $words]
    }

    method Answer {onok onerror fallback words stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Refuse $onerror [$self Words $stanza $fallback $words]
            return
        }
        {*}$onok $stanza
    }

    method Words {stanza fallback words} {
        set err [stanza_error $stanza]
        set c [dict get $err condition]
        # A channel whose requirements this client lacks (mux-0 7.1, since
        # 1.3.0-rc1): the word `missing_features`, then each feature the
        # service's <requires/> names, a line each.
        if {$c eq "not-acceptable"} {
            set missing [::tacky::mux::requires_of [lindex [xsearch $stanza error] 0]]
            if {[llength $missing]} { return [join [list missing_features {*}$missing] \n] }
        }
        if {$c eq "not-authorized" && [xsearch $stanza error expired-token -ns $NS_TOKEN] ne ""} {
            return "The invite link has expired"
        }
        # A knock filed: the method's own words, whatever the service says,
        # so a host tells a request sent from a refusal by one sentence.
        if {$c eq "registration-required" && [xsearch $stanza error approval-required -ns $NS] ne ""
                && [dict exists $words $c]} {
            return [dict get $words $c]
        }
        if {[dict get $err text] ne ""} { return [dict get $err text] }
        if {[dict exists $words $c]} { return [dict get $words $c] }
        if {[dict exists $Conditions $c]} { return [dict get $Conditions $c] }
        return "$fallback ($c)"
    }

    method Refuse {onerror text} {
        if {$onerror ne ""} { {*}$onerror $text } else { jlog warn "mux: $text" }
    }

    method Reply {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    # Options of a method: the defaults, the caller's words, -onerror the
    # one tacky_onerror gives.
    method Opts {method defaults argv} {
        set o [dict merge [dict create -command "" -onerror ""] $defaults $argv]
        dict set o -onerror [tacky_onerror $client mux $method \
            [dict get $o -command] [dict get $o -onerror]]
        return $o
    }

    # A bare JID argument, an error naming the method otherwise.
    proc Bare {method what v {needLocal 1}} {
        if {[catch {jid norm $v} j] || ![jid valid $j] || [jid resource $j] ne ""
                || ($needLocal && [jid username $j] eq "")} {
            error "mux $method: -$what is a [expr {$needLocal ? "room's or channel's" : "service's"}] bare JID"
        }
        return $j
    }

    proc Submit {formType values} {
        j x -ns jabber:x:data -type submit {
            j field -var FORM_TYPE -type hidden { j value -body $formType }
            foreach {var vals} $values {
                j field -var $var { foreach v $vals { j value -body $v } }
            }
        }
    }

    proc BoolWord {v} { expr {[string is true -strict $v] ? 1 : 0} }

    # -- discovery -----------------------------------------------------------

    method services {args} {
        set o [$self Opts services {} $args]
        set domain [jid domain [$client bare]]
        set tag [incr Seq]
        set Services($tag) [dict create left 0 order {} found {} \
            command [dict get $o -command]]
        $self Ask get $domain [j query -ns $NS_ITEMS] [mymethod OnServerItems $tag] \
            [dict get $o -onerror] "The server listed no services"
    }

    method OnServerItems {tag stanza} {
        set order {}
        foreach it [xsearch $stanza query item] {
            set j [xsearch $it -get @jid]
            if {[xsearch $it -get @node] ne "" || [catch {jid norm $j} j]
                    || ![jid valid $j] || $j in $order} continue
            lappend order $j
        }
        set order [lrange $order 0 $MaxServices-1]
        dict set Services($tag) order $order
        dict set Services($tag) left [llength $order]
        if {![llength $order]} { $self ServicesDone $tag; return }
        foreach j $order {
            $client iq request -type get -to $j -payload [j query -ns $NS_INFO] \
                -command [mymethod OnServiceInfo $tag $j]
        }
    }

    method OnServiceInfo {tag jid stanza} {
        if {![info exists Services($tag)]} return
        set s [$self ServiceOf $jid $stanza]
        if {$s ne ""} { dict set Services($tag) found $jid $s }
        dict incr Services($tag) left -1
        if {[dict get $Services($tag) left] <= 0} { $self ServicesDone $tag }
    }

    # A disco#info answer of JID as a MuxService, "" unless it is a result
    # advertising https://ns.another.im/mux/0.
    method ServiceOf {jid stanza} {
        set query [lindex [xsearch $stanza query -ns $NS_INFO] 0]
        if {[xsearch $stanza -get @type] ne "result" || $query eq ""} { return "" }
        set features [xsearch $query feature -gather @var]
        if {$NS ni $features} { return "" }
        set name ""
        foreach i [xsearch $query identity] {
            if {[xsearch $i -get @category] eq "conference"} {
                set name [xsearch $i -get @name]
                break
            }
        }
        set s [dict create jid $jid name $name may_create [expr {"${NS}#create" in $features}]]
        set forms [::tacky::mux::forms $query]
        if {[dict exists $forms $NS_POLICY]} {
            dict set s policy [$self Policy [dict get $forms $NS_POLICY]]
        }
        return $s
    }

    # One MUX service, of any server (since 1.3.0-rc1): its disco#info as
    # `services` reads each, for the policy of a room's service elsewhere.
    method service {args} {
        set o [$self Opts service {-jid ""} $args]
        set jid [Bare service jid [dict get $o -jid] 0]
        if {[jid username $jid] ne ""} { error "mux service: -jid is a service's bare JID" }
        $self Ask get $jid [j query -ns $NS_INFO] [mymethod OnService $jid [dict get $o -command] [dict get $o -onerror]] \
            [dict get $o -onerror] "The service did not answer"
    }

    method OnService {jid command onerror stanza} {
        set s [$self ServiceOf $jid $stanza]
        if {$s eq ""} { $self Refuse $onerror "$jid is no MUX service"; return }
        $self Reply $command $s
    }

    method Policy {v} {
        set I ::tacky::mux::Int
        set O ::tacky::mux::One
        dict create create [dict getdef $v create {}] \
            local_domains [dict getdef $v local-domains {}] \
            max_rooms_per_user [$I [$O $v max-rooms-per-user]] \
            create_challenge [$O $v create-challenge none] \
            slug_max_length [$I [$O $v slug-max-length]] \
            invite_max_lifetime [$I [$O $v invite-max-lifetime]] \
            invite_max_uses [$I [$O $v invite-max-uses]] \
            rules_url [$O $v rules-url] anonymous_users [$O $v anonymous-users] \
            web [$O $v web]
    }

    method ServicesDone {tag} {
        set s $Services($tag)
        unset Services($tag)
        set out {}
        foreach j [dict get $s order] {
            if {[dict exists $s found $j]} { lappend out [dict get $s found $j] }
        }
        $self Reply [dict get $s command] $out
    }

    method rooms {args} {
        set o [$self Opts rooms {} $args]
        set service [Bare rooms service [dict get $o -service] 0]
        $self Ask get $service [j query -ns $NS_ITEMS -node ${NS}#rooms] \
            [mymethod OnRooms $service [dict get $o -command]] [dict get $o -onerror] \
            "The service listed no rooms"
    }

    method OnRooms {service command stanza} {
        set out {}
        foreach it [xsearch $stanza query item] {
            set a [dict get $it attrs]
            if {[catch {jid norm [dict getdef $a jid ""]} j] || ![jid valid $j]
                    || [jid resource $j] ne "" || [jid domain $j] ne [jid domain $service]} continue
            lappend out [dict create jid $j name [dict getdef $a name ""]]
        }
        $self Reply $command $out
    }

    method room {args} {
        set o [$self Opts room {} $args]
        set jid [Bare room jid [dict get $o -jid]]
        $self Ask get $jid [j query -ns $NS_INFO] [mymethod OnRoom $jid [dict get $o -command]] \
            [dict get $o -onerror] "The room did not describe itself"
    }

    method OnRoom {jid command stanza} {
        set info [::tacky::mux::room_info $jid $stanza]
        $self LearnInfo $jid $stanza
        if {$info eq "" || ![dict get $info is_room]} {
            $self Reply $command $info
            return
        }
        # Our own standing in the room is not in its disco#info (the same
        # for everyone): our <permissions/> there carry it.
        $client iq request -type get -to $jid -payload [j permissions -ns $NS_PERM] \
            -command [mymethod OnRoomStanding $jid $info $command]
    }

    method OnRoomStanding {jid info command stanza} {
        set p ""
        if {[xsearch $stanza -get @type] eq "result"} { set p [::tacky::mux::permissions $stanza] }
        set aff [expr {$p eq "" ? "" : [dict get $p affiliation]}]
        if {$aff in {none outcast}} { set aff "" }
        dict set info member [expr {$aff ne ""}]
        dict set info affiliation $aff
        dict set info hats [expr {$p eq "" ? {} : [dict get $p hats]}]
        if {$p ne ""} { $self TellPermissions $jid $jid $p 0 }
        # Our standing as the room says it: its Megolm channels follow.
        if {$p ne ""} { $self MegolmStanding $jid [dict get $info member] }
        $self Reply $command $info
    }

    # -- what a room's disco#info says (chat rows, RoomChanged) ----------------

    method LearnInfo {jid stanza} {
        if {[catch {jid norm [jid bare $jid]} jid]} return
        set info [::tacky::mux::room_info $jid $stanza]
        if {$info eq ""} return
        set ch ""
        if {[dict exists $info channel] && $NS in [dict get $info features]} {
            set c [dict get $info channel]
            set room [dict get $c room]
            # The room is the channel's own service's: another domain's
            # claim is not believed.
            if {![catch {jid norm $room} room] && [jid valid $room] && [jid resource $room] eq ""
                    && [jid username $room] ne "" && [jid domain $room] eq [jid domain $jid]} {
                set ch [dict create room $room kind [dict get $c kind]]
                if {[dict get $ch kind] ni {text voice feed}} { dict set ch kind text }
                # The heading it is listed under (since 1.3.0-rc4):
                # ChatEntry mux_category, for a workspace's category rules.
                if {[dict get $c category] ne ""} { dict set ch category [dict get $c category] }
                # What it requires (since 1.3.0-rc1): ChatEntry mux_mls
                # for an MLS text channel, and the gate of Supports.
                set req [dict getdef $c requires {}]
                if {[llength $req]} { dict set ch requires $req }
                if {[dict getdef $c mls 0]} { dict set ch mls 1 }
                # A Megolm channel's Matrix room (since 1.3.0-rc7).
                if {[dict getdef $c megolm 0]} {
                    set ch [dict merge $ch [dict filter $c key megolm matrix_*]]
                }
            }
        }
        $self KeepChannel $jid $ch
        if {[dict get $info is_room] && $ch ne "" && [dict get $ch room] eq $jid} {
            set sum [dict filter $info key name description join_model invite_create channels]
            set before [dict getdef $RoomForms $jid ""]
            dict set RoomForms $jid $sum
            if {$before ne "" && $before ne $sum} {
                $client emit mux <RoomChanged> -acc [$client bare] -room $jid -gone 0
            }
        }
    }

    method KeepChannel {jid ch} {
        if {[$self ChannelOf $jid] eq $ch} return
        set Channels($jid) $ch
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$ch eq ""
                ? [::tacky::core::storage::op_module_delete $acct mux_channel [list $jid]]
                : [::tacky::core::storage::op_module_put_text $acct mux_channel [list $jid] $ch]}]]
        }
        $client bus publish mux:<Channel> -jid $jid
    }

    method ChannelOf {jid} {
        if {[catch {jid norm $jid} jid]} { return "" }
        if {[info exists Channels($jid)]} { return $Channels($jid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] mux_channel [list $jid]]}
        if {[catch {dict get $v room}]} { set v "" }
        set Channels($jid) $v
        return $v
    }

    # The room a room's or channel's JID belongs to, as learnt; the JID
    # itself when unknown.
    method RoomOf {jid} {
        set c [$self ChannelOf $jid]
        expr {$c eq "" ? $jid : [dict get $c room]}
    }

    # Our native join of ROOM this session: {nick N occupant_id ID}, {}
    # for none (muxvoice: our occupant id in a voice channel's room).
    # An anonymous account's native join of ROOM this process: {token T},
    # or "" when it made none (GuestJoins).
    method GuestJoinOf {room} {
        if {[catch {jid norm $room} room] || ![dict exists $GuestJoins $room]} { return "" }
        return [dict create token [dict get $GuestJoins $room]]
    }

    method JoinedRoom {room} {
        if {[catch {jid norm $room} room]} { return {} }
        dict getdef $Joined $room {}
    }

    # Our occupant id in the room a room's or channel's JID belongs to, as
    # the room's native join this session said it (one for all its
    # channels, the MUX design §3.2), "" when not joined natively.
    # message.tcl's MyOccupantIdFor asks it for a channel whose own
    # self-presence has not said it.
    method OwnOccupantId {jid} {
        if {[catch {jid norm [jid bare $jid]} jid]} { return "" }
        set room [$self RoomOf $jid]
        if {![dict exists $Joined $room]} { return "" }
        dict getdef [dict get $Joined $room] occupant_id ""
    }

    # The features a channel requires (as learnt: its disco#info, the
    # room's channel node) that this client does not advertise; {} for a
    # channel it may use, or one whose requirements are unknown.
    method Missing {jid} {
        set c [$self ChannelOf $jid]
        if {$c eq ""} { return {} }
        set req [dict getdef $c requires {}]
        if {![llength $req]} { return {} }
        if {[catch {dict get [$client caps own] features} have]} { set have {} }
        set out [lmap f $req { if {$f in $have} continue; set f }]
        # A Megolm channel whose Matrix room is not on this account's own
        # gateway (or names none) is not ours to use either (since
        # 1.3.0-rc7): its feature is named as missing.
        if {[dict getdef $c megolm 0] && $NS_MM ni $out
                && ![$self MegolmUsable [dict getdef $c matrix_jid ""]]} {
            lappend out $NS_MM
        }
        return $out
    }

    # Whether this client may use the channel $jid (its requirements met).
    method Supports {jid} { expr {![llength [$self Missing $jid]]} }

    # Whether $jid is a channel with requirements, which has no XEP-0045
    # face (mux-0 7.1): muc never joins one. Megolm (megolm/0, since
    # 1.3.0-rc8) is a channel mode with its face, not such a requirement.
    method NoMucFace {jid} {
        set c [$self ChannelOf $jid]
        if {$c eq ""} { return 0 }
        foreach v [dict getdef $c requires {}] {
            if {$v ne $::tacky::mux::NS_MG} { return 1 }
        }
        return 0
    }

    # Whether $jid is a MUX channel in Megolm mode (since 1.3.0-rc8,
    # megolm-0 5.2): a channel of a room, not its lobby, whose requirements
    # name https://ns.another.im/megolm/0. Its chat is Megolm, never the
    # user's choice (megolm-0 5.1); its MUC face is joined as any room's.
    method IsMegolmChannel {jid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $jid ""]]} jid]} { return 0 }
        set c [$self ChannelOf $jid]
        if {$c eq "" || [dict get $c room] eq $jid} { return 0 }
        expr {$::tacky::mux::NS_MG in [dict getdef $c requires {}]}
    }

    # A Megolm channel's rotation periods: {ms MS msgs N} (its item's, or
    # megolm-0 7's defaults), "" for another chat.
    method MegolmRotation {jid} {
        if {![$self IsMegolmChannel $jid]} { return "" }
        set c [$self ChannelOf [jid norm [jid bare [regsub {\?join$} $jid ""]]]]
        dict create ms [dict getdef $c rotation_period_ms 604800000] msgs [dict getdef $c rotation_period_msgs 100]
    }

    # Whether $jid is a MUX channel that is an OMEMO channel (the OM
    # round's ruling, 2026-11-28): a channel of a room as learnt
    # (ChannelOf: its disco#info, the room's space node), not the room's
    # own JID (the lobby, semi-anonymous and in the clear), with no
    # requirements (an MLS or Megolm channel of a service not yet
    # migrated has no XEP-0045 face). Its chat is always encrypted
    # (omemo IsRoomEnabled): no switch, and never a send in the clear.
    method IsOmemoChannel {jid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $jid ""]]} jid]} { return 0 }
        set c [$self ChannelOf $jid]
        if {$c eq "" || [dict get $c room] eq $jid} { return 0 }
        expr {![llength [dict getdef $c requires {}]]}
    }

    method IsMuxRoom {room} {
        if {[catch {jid norm $room} room]} { return 0 }
        set c [$self ChannelOf $room]
        expr {$c ne "" && [dict get $c room] eq $room}
    }

    # -- channels and the space node --------------------------------------------

    method channels {args} {
        set o [$self Opts channels {} $args]
        set room [Bare channels room [dict get $o -room]]
        $self Ask get $room [j pubsub -ns $NS_PUBSUB { j items -node $NS_SPACES }] \
            [mymethod OnChannels $room [dict get $o -command]] [dict get $o -onerror] \
            "The room listed no channels" {not-allowed "Only members see this room's channels"}
    }

    method OnChannels {room command stanza} {
        set items [::tacky::mux::channel_items $stanza $room]
        # A voice channel is joined by no MUC join, so no disco#info of it
        # passes LearnInfo: its kind is learnt from the room's own list
        # (its items are of the room's domain, channel_items), for
        # groupcall to route its verbs (muxvoice Handles).
        foreach c $items {
            $self LearnItem $room $c
        }
        $self MegolmListed $room $items
        $self Reply $command $items
    }

    # What one item of the room's space node says of a channel, kept
    # (ChannelOf): a voice channel's kind, a channel's requirements (since
    # 1.3.0-rc1) and its heading (since 1.3.0-rc4), for a channel known
    # already (its row, ChatEntry mux_category: a workspace's category
    # rules follow a channel moved to another heading) or one these make
    # worth keeping.
    method LearnItem {room c} {
        set jid [dict get $c jid]
        set keep [$self ChannelOf $jid]
        if {$keep ne "" && [dict get $keep room] ne $room} { set keep "" }
        # Every channel is kept (since the OM round, 2026-11-28): a text
        # channel known from the node is an OMEMO channel before its first
        # join (IsOmemoChannel), so nothing written to it before goes in the
        # clear.
        if {$keep eq ""} { set keep [dict create room $room kind [dict get $c kind]] }
        if {[dict get $c kind] eq "voice"} { dict set keep kind voice }
        if {[llength [dict get $c requires]]} {
            dict set keep requires [dict get $c requires]
            if {[dict get $c mls]} { dict set keep mls 1 } else { dict unset keep mls }
        } else {
            # Requirements the service dropped (its MLS and Megolm channels
            # migrated to OMEMO ones) go here too.
            set keep [dict remove $keep requires mls]
        }
        # A Megolm channel's Matrix room, as the room's own node names it
        # (since 1.3.0-rc7; Missing and the Megolm joins read it).
        if {[dict getdef $c megolm 0]} {
            set keep [dict merge $keep [dict filter $c key megolm matrix_*]]
        } else {
            set keep [dict remove $keep megolm matrix_jid matrix_room matrix_alias]
        }
        # A Megolm channel's rotation periods (since 1.3.0-rc8, MegolmRotation).
        if {[dict exists $c rotation_period_ms]} {
            set keep [dict merge $keep [dict filter $c key rotation_period_*]]
        } else {
            set keep [dict remove $keep rotation_period_ms rotation_period_msgs]
        }
        if {[dict get $c category] ne ""} {
            dict set keep category [dict get $c category]
        } else {
            dict unset keep category
        }
        $self KeepChannel $jid $keep
    }

    # A notification of a room's space node (the pubsub module's generic
    # client hands it over only from the room JID we Remembered).
    method OnSpaceEvent {stanza} {
        set room [jid norm [xsearch $stanza -get @from]]
        set changed {}
        set removed {}
        foreach ev [xsearch $stanza event -ns ${NS_PUBSUB}#event] {
            foreach sub [dict get $ev children] {
                if {[xsearch $sub -get @node] ne $NS_SPACES} continue
                foreach i [dict get $sub children] {
                    set id [xsearch $i -get @id]
                    if {[catch {jid norm $id} id] || ![jid valid $id]
                            || [jid domain $id] ne [jid domain $room]} continue
                    switch -- [dict get $i tag] {
                        item {
                            lappend changed $id
                            # Its heading and kind as published (a channel
                            # moved to another heading: since 1.3.0-rc4).
                            set c [::tacky::mux::Item $i [jid domain $room]]
                            if {$c ne "" && [dict get $c jid] eq $id} {
                                $self LearnItem $room $c
                                $self MegolmListed $room [list $c] 0
                            }
                        }
                        retract {
                            lappend removed $id
                            $self MegolmGone $id
                        }
                    }
                }
            }
        }
        $self ChannelsChanged $room $changed $removed
    }

    method ChannelsChanged {room changed removed} {
        set changed [lsort -unique $changed]
        set removed [lsort -unique $removed]
        $client emit mux <ChannelsChanged> -acc [$client bare] -room $room \
            -changed $changed -removed $removed
    }

    # -- creating and changing ---------------------------------------------------

    method create {args} {
        set o [$self Opts create {-slug "" -description "" -public "" -join_model ""
            -template "" -creation_token "" -rules_accepted "" -guests ""} $args]
        set service [Bare create service [dict get $o -service] 0]
        set name [string trim [dict get $o -name]]
        if {$name eq ""} { error "mux create: -name is empty" }
        set values [list name [list $name]]
        foreach {opt var} {-description description -join_model join-model -template template
                -creation_token creation-token} {
            if {[dict get $o $opt] ne ""} { lappend values $var [list [dict get $o $opt]] }
        }
        foreach {opt var} {-public public -rules_accepted rules-accepted -guests guests} {
            if {[dict get $o $opt] ne ""} { lappend values $var [list [BoolWord [dict get $o $opt]]] }
        }
        set slug [string trim [dict get $o -slug]]
        set form [Submit ${NS}#roomconfig $values]
        set payload [j create -ns $NS {*}[expr {$slug ne "" ? [list -room $slug] : ""}] {
            j #as-is $form
        }]
        set domain [jid domain $service]
        dict incr Creating $domain
        $self Ask set $service $payload \
            [mymethod CreateEnded $domain [mymethod OnCreated $service "" [dict get $o -command]]] \
            [mymethod CreateEnded $domain [dict get $o -onerror]] "The service made no room" {
                conflict "That address is taken or was used before"
                jid-malformed "A room's address is letters a-z, digits, _ and -"
                not-allowed "This service does not let us create rooms"
                not-authorized "The creation token is wrong"
                resource-constraint "We have as many rooms as this service allows"
                policy-violation "The service's rules must be accepted first"
            }
    }

    # A create's answer, result or refusal: no longer in flight, then
    # $next with the answer ("" for none).
    method CreateEnded {domain next args} {
        if {[dict exists $Creating $domain]} {
            dict incr Creating $domain -1
            if {[dict get $Creating $domain] <= 0} { dict unset Creating $domain }
        }
        if {$next eq ""} {
            if {[llength $args]} { jlog warn "mux: [lindex $args 0]" }
            return
        }
        {*}$next {*}$args
    }

    # Whether a headline from the bare JID $from is a MUX service's own
    # traffic for us (message.tcl IsStranger, since 1.3.0-rc7): a space
    # node item, a voice channel's #participants retraction after we left
    # it. So it is from a room or channel we know (ChannelOf, a native
    # join), from a room of a service we are in a room of, or from a room
    # of a service whose answer to our create is still out (the new
    # room's space node arrives before <created/>). Headlines only: a
    # chat from such a JID is judged as anyone's.
    method ServiceTraffic {from stanza} {
        if {[xsearch $stanza -get @type] ne "headline"} { return 0 }
        if {[catch {jid norm [jid bare $from]} from] || [jid username $from] eq ""} { return 0 }
        set domain [jid domain $from]
        if {[dict exists $Creating $domain]} { return 1 }
        if {[dict exists $Joined $from] || [$self ChannelOf $from] ne ""} { return 1 }
        foreach room [dict keys $Joined] {
            if {[jid domain $room] eq $domain} { return 1 }
        }
        return 0
    }

    method OnCreated {to room command stanza} {
        set c [lindex [xsearch $stanza created -ns $NS] 0]
        set r [expr {$c eq "" ? "" : [xsearch $c -get @room]}]
        if {[catch {jid norm $r} r] || ![jid valid $r] || [jid domain $r] ne [jid domain $to]} {
            set r $room
        }
        set chans {}
        if {$c ne ""} {
            foreach ch [xsearch $c channel] {
                set a [dict get $ch attrs]
                if {[catch {jid norm [dict getdef $a jid ""]} j] || ![jid valid $j]
                        || [jid domain $j] ne [jid domain $to]} continue
                set kind [dict getdef $a kind text]
                if {$kind ni {text voice feed}} { set kind text }
                lappend chans [dict create jid $j name [dict getdef $a name ""] kind $kind \
                    position 0 category "" mls 0 autojoin [expr {$j eq $r}] node ""]
            }
        }
        set out [dict create room $r channels $chans]
        # A meeting's link (mux-0 §4.1): <invite uri expire/>, taken only
        # as a join link to the room just made.
        set inv [expr {$c eq "" || $room ne "" ? "" : [lindex [xsearch $c invite -ns $NS] 0]}]
        if {$inv ne ""} {
            set u [::tacky::muctoken::parse_uri [xsearch $inv -get @uri]]
            if {$u ne "" && ![catch {jid norm [dict get $u room]} ur] && $ur eq $r} {
                dict set out invite [dict create id "" token [dict get $u token] \
                    uri [::tacky::muctoken::uri $r [dict get $u token]] \
                    expire [::tacky::mux::stamp [xsearch $inv -get @expire]] \
                    delay 0 counter 0 uses 0 scope "" grant member label "" \
                    creator [$client bare] revoked 0]
            }
        }
        if {$room eq ""} {
            # The creator is the room's first member: its channel list
            # moves by notifications from now on, as after a join; and its
            # Megolm channels' rooms are hers to join from the answer on,
            # as after a native join (MG-DV: the creator's device kept the
            # mirror's invite as a row and never joined her own channel).
            if {$c ne ""} {
                catch {$client pubsub Remember $r $NS_SPACES mux}
                if {![catch {jid valid $r} ok] && $ok} { $self MegolmStanding $r 1 }
            }
            $client emit mux <RoomChanged> -acc [$client bare] -room $r -gone 0
        } else {
            $self ChannelsChanged $room [lmap ch $chans { dict get $ch jid }] {}
        }
        $self Reply $command $out
    }

    method create_channel {args} {
        set o [$self Opts create_channel {-name "" -kind "" -privacy "" -hats {}
            -category "" -position "" -requires {}} $args]
        set room [Bare create_channel room [dict get $o -room]]
        set slug [string trim [dict get $o -slug]]
        if {$slug eq ""} { error "mux create_channel: -slug is empty" }
        set values [list slug [list $slug]]
        foreach {opt var} {-name name -kind kind -privacy privacy -category category -position position} {
            if {[dict get $o $opt] ne ""} { lappend values $var [list [dict get $o $opt]] }
        }
        if {[llength [dict get $o -hats]]} { lappend values hats [dict get $o -hats] }
        # What a client needs to join it (since 1.3.0-rc1, mux-0 7.1):
        # feature vars, https://ns.another.im/mls/1 for an MLS text
        # channel (refused on a public channel).
        OffRequirements create_channel [dict get $o -requires]
        if {[llength [dict get $o -requires]]} { lappend values requires [dict get $o -requires] }
        set form [Submit ${NS}#channelconfig $values]
        $self Ask set $room [j create-channel -ns $NS { j #as-is $form }] \
            [mymethod OnCreated $room $room [dict get $o -command]] [dict get $o -onerror] \
            "The room made no channel" {
                conflict "That address is taken in this room or was used before"
                jid-malformed "A channel's address is letters a-z, digits, _ and -"
                forbidden "We may not manage this room's channels"
            }
    }

    # MLS and Megolm channels are off (the OM round's ruling, 2026-11-28:
    # every channel but the lobby is an OMEMO one): a -requires naming
    # either is refused before anything is sent. The modules stay, for a
    # channel a service has not migrated yet.
    proc OffRequirements {verb req} {
        foreach f $req {
            if {$f in [list $::tacky::mux::NS_MLS $::tacky::mux::NS_MM]} {
                return -code error -errorcode {TACKY MUX ENCRYPTION_OFF} \
                    "mux $verb: MLS and Megolm channels are off; a channel is end-to-end encrypted with OMEMO"
            }
        }
    }

    method update_room {args} {
        set o [$self Opts update_room {-name "" -description "" -public "" -join_model ""
            -invite_create "" -guests ""} $args]
        set room [Bare update_room room [dict get $o -room]]
        set values {}
        foreach {opt var} {-name name -description description -join_model join-model
                -invite_create invite-create} {
            if {[dict exists $args $opt]} { lappend values $var [list [dict get $o $opt]] }
        }
        foreach {opt var} {-public public -guests guests} {
            if {[dict get $o $opt] ne ""} { lappend values $var [list [BoolWord [dict get $o $opt]]] }
        }
        if {![llength $values]} { error "mux update_room: nothing to change" }
        set form [Submit ${NS}#roomconfig $values]
        $self Ask set $room [j update -ns $NS { j #as-is $form }] \
            [mymethod Changed room $room [dict get $o -command]] [dict get $o -onerror] \
            "The room kept its settings" {forbidden "We may not change this room's settings"}
    }

    method update_channel {args} {
        set o [$self Opts update_channel {-name "" -position "" -category "" -privacy ""
            -hats {} -slug "" -history_from_members ""} $args]
        set jid [Bare update_channel jid [dict get $o -jid]]
        set values {}
        foreach {opt var} {-name channel-name -position position -category category
                -privacy privacy -slug slug} {
            if {[dict exists $args $opt]} { lappend values $var [list [dict get $o $opt]] }
        }
        if {[dict exists $args -hats]} {
            # The service takes the hats only with the privacy they are for.
            if {![dict exists $args -privacy]} { lappend values privacy hats }
            lappend values hats [dict get $o -hats]
        }
        # What a client needs (an owner's change-config, since 1.3.0-rc1):
        # the whole list; a channel given requirements puts every
        # XEP-0045 occupant out (MLS turned on), an empty list ends them.
        if {[dict exists $args -requires]} {
            set req [dict get $o -requires]
            OffRequirements update_channel $req
            lappend values requires [expr {[llength $req] ? $req : [list ""]}]
        }
        # Whether members' verified devices may hand each other the
        # channel's history (an MLS channel's, mls-1.md §10).
        if {[dict get $o -history_from_members] ne ""} {
            lappend values history-from-members [list [BoolWord [dict get $o -history_from_members]]]
        }
        if {![llength $values]} { error "mux update_channel: nothing to change" }
        set form [Submit ${NS}#channelconfig $values]
        $self Ask set $jid [j update -ns $NS { j #as-is $form }] \
            [mymethod Changed channel $jid [dict get $o -command]] [dict get $o -onerror] \
            "The channel kept its settings" {forbidden "We may not manage this room's channels"}
    }

    method Changed {what jid command stanza} {
        if {$what eq "room"} {
            $client emit mux <RoomChanged> -acc [$client bare] -room $jid -gone 0
        } else {
            $self ChannelsChanged [$self RoomOf $jid] [list $jid] {}
        }
        $self Reply $command ""
    }

    # A channel's removal asks its disco#info first: the same <destroy/> to
    # a room's JID ends the room.
    method delete_channel {args} {
        set o [$self Opts delete_channel {-reason ""} $args]
        set jid [Bare delete_channel jid [dict get $o -jid]]
        $self Ask get $jid [j query -ns $NS_INFO] \
            [mymethod OnDeleteInfo $jid [dict get $o -reason] [dict get $o -command] [dict get $o -onerror]] \
            [dict get $o -onerror] "The channel did not describe itself"
    }

    method OnDeleteInfo {jid reason command onerror stanza} {
        set info [::tacky::mux::room_info $jid $stanza]
        if {$info eq "" || ![dict exists $info channel] || [dict get $info is_room]
                || [dict get $info channel room] eq $jid} {
            $self Refuse $onerror [expr {$info ne "" && [dict get $info is_room]
                ? "That is the room itself; mux destroy removes the room"
                : "That is no channel of a MUX room"}]
            return
        }
        set room [dict get $info channel room]
        $self Ask set $jid [$self DestroyNode $reason] \
            [mymethod OnChannelGone $room $jid $command] $onerror "The channel was not removed" \
            {forbidden "We may not manage this room's channels"}
    }

    method OnChannelGone {room jid command stanza} {
        $self MegolmGone $jid
        $self KeepChannel $jid ""
        $self ChannelsChanged $room {} [list $jid]
        $self Reply $command ""
    }

    method DestroyNode {reason} {
        j destroy -ns $NS { if {$reason ne ""} { j reason -body $reason } }
    }

    # The wire's `destroy` (a type has its own on every instance: client.tcl
    # delegates {mux destroy} here, as mix's own).
    method DestroyRoom {args} {
        set o [$self Opts destroy {-reason ""} $args]
        set room [Bare destroy room [dict get $o -room]]
        $self Ask set $room [$self DestroyNode [dict get $o -reason]] \
            [mymethod OnDestroyed $room [dict get $o -command]] [dict get $o -onerror] \
            "The room was not destroyed" {forbidden "Only the room's owners may destroy it"}
    }

    method OnDestroyed {room command stanza} {
        $self Forget $room
        $client emit mux <RoomChanged> -acc [$client bare] -room $room -gone 1
        $client emit mux <Left> -acc [$client bare] -room $room
        $self Reply $command ""
    }

    method Forget {room} {
        catch {$client pubsub ForgetKind $room $NS_SPACES mux}
        $self MegolmRoomLeft $room
        dict unset Joined $room
        dict unset GuestJoins $room
        dict unset RoomForms $room
    }

    # -- membership ----------------------------------------------------------------

    method join {args} {
        set o [$self Opts join {-nick "" -token "" -subscriptions {}} $args]
        set room [Bare join room [dict get $o -room]]
        set token [string trim [dict get $o -token]]
        set u [::tacky::muctoken::parse_uri $token]
        if {$u ne ""} {
            if {[catch {jid norm [dict get $u room]} r] || $r ne $room} {
                error "mux join: the link names another room"
            }
            set token [dict get $u token]
        }
        set subs {}
        foreach {ch level} [dict get $o -subscriptions] {
            if {$level ni $LEVELS} { error "mux join: a level is all, mentions, none or presence" }
            set ch [Bare join subscriptions $ch]
            # A channel whose requirements this client lacks is not
            # subscribed to (since 1.3.0-rc1): the service would refuse it.
            if {$level ne "none" && [llength [$self Missing $ch]]} continue
            # An MLS channel's levels are all and none (mls-1 §6.1: the
            # service cannot read mentions).
            if {$level eq "mentions" && [dict getdef [$self ChannelOf $ch] mls 0]} { set level all }
            lappend subs $ch $level
        }
        if {![catch {$client anonymous} anon] && $anon} {
            dict set GuestJoins $room $token
        }
        set nick [string trim [dict get $o -nick]]
        # An anonymous account's nick (account add -nick, since 1.3.0-rc1)
        # when the host names none: the JID's local part is the server's
        # random one there.
        if {$nick eq "" && ![catch {$client cget -nick} n]} { set nick [string trim $n] }
        # Our entity capabilities (XEP-0115), which the service reads to
        # refuse a channel whose requirements we lack (mux-0 7.1, since
        # 1.3.0-rc1).
        set caps ""
        catch {
            set own [$client caps own]
            if {[dict get $own ver] ne ""} {
                set caps [j c -ns http://jabber.org/protocol/caps -hash [dict get $own hash] \
                    -node [dict get $own node] -ver [dict get $own ver]]
            }
        }
        set payload [j join -ns $NS {
            if {$nick ne ""} { j nick -ns $NS_NICK -body $nick }
            if {$token ne ""} { j token -body $token }
            foreach {ch level} $subs { j subscribe -channel $ch -level $level }
            # An anonymous account joins as a guest (mux-0.md 8.1).
            if {![catch {$client GuestMark} g] && $g ne ""} { j #as-is $g }
            if {$caps ne ""} { j #as-is $caps }
        }]
        $client iq request -type set -to $room -payload $payload \
            -command [mymethod OnJoinAnswer $room [dict get $o -command] [dict get $o -onerror]]
    }

    # A join's answer: <joined/>, or a refusal told in words to -onerror
    # and, with its conditions, as <JoinRefused> (a knock filed being
    # registration-required with the service's <approval-required/>).
    method OnJoinAnswer {room command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            $self OnJoined $room $command $stanza
            return
        }
        set text [$self Words $stanza "The room did not take us in" $JoinWords]
        set app ""
        foreach c [xsearch $stanza error *] {
            if {[dict get $c ns] ni {"" urn:ietf:params:xml:ns:xmpp-stanzas}} {
                set app [dict get $c tag]
                break
            }
        }
        $client emit mux <JoinRefused> -acc [$client bare] -room $room \
            -condition [dict get [stanza_error $stanza] condition] -app $app -text $text
        $self Refuse $onerror $text
    }

    method OnJoined {room command stanza} {
        set j [lindex [xsearch $stanza joined -ns $NS] 0]
        if {$j eq ""} { set j [dict create tag joined ns $NS attrs {} body "" children {}] }
        set nick [xsearch $j nick -ns $NS_NICK -get body]
        set oid [xsearch $j occupant-id -ns $NS_OCCUPANT -get @id]
        set perms [::tacky::mux::permissions $j]
        if {$perms eq ""} { set perms [dict create version "" allow {} until 0 affiliation "" hats {}] }
        set subs [::tacky::mux::subscriptions $j]
        set archives {}
        foreach m [xsearch $j metadata -ns $NS_MAM] {
            if {[catch {jid norm [xsearch $m -get @channel]} c] || ![jid valid $c]} continue
            lappend archives [dict create channel $c \
                start_id [xsearch $m start -get @id] start [::tacky::mux::stamp [xsearch $m start -get @timestamp]] \
                end_id [xsearch $m end -get @id] end [::tacky::mux::stamp [xsearch $m end -get @timestamp]]]
        }
        dict set Joined $room [dict create nick $nick occupant_id $oid]
        # The room's channel list moves by notifications from now on: a
        # member is subscribed to the space node implicitly (§7).
        catch {$client pubsub Remember $room $NS_SPACES mux}
        $client emit mux <Joined> -acc [$client bare] -room $room -nick $nick -occupant_id $oid
        $self MegolmRoomJoined $room
        $self TellPermissions $room $room $perms 1
        $self Reply $command [dict create room $room nick $nick occupant_id $oid \
            permissions $perms subscriptions $subs archives $archives]
    }

    method leave {args} {
        set o [$self Opts leave {} $args]
        set room [Bare leave room [dict get $o -room]]
        $self Ask set $room [j leave -ns $NS] [mymethod OnLeft $room [dict get $o -command]] \
            [dict get $o -onerror] "The room kept us" \
            {not-allowed "The room's only owner may not leave it"}
    }

    method OnLeft {room command stanza} {
        $self Forget $room
        $client emit mux <Left> -acc [$client bare] -room $room
        $self Reply $command ""
    }

    method set_subscription {args} {
        set o [$self Opts set_subscription {} $args]
        set room [Bare set_subscription room [dict get $o -room]]
        set ch [Bare set_subscription channel [dict get $o -channel]]
        set level [dict get $o -level]
        if {$level ni $LEVELS && $level ne "default"} {
            error "mux set_subscription: -level is all, mentions, none, presence or default"
        }
        $self Ask set $room [j update-subscription -ns $NS { j subscribe -channel $ch -level $level }] \
            [mymethod OnSubscriptions [dict get $o -command]] [dict get $o -onerror] \
            "The room kept the subscription" {item-not-found "No such channel in this room"}
    }

    method OnSubscriptions {command stanza} {
        $self Reply $command [::tacky::mux::subscriptions $stanza]
    }

    # -- default subscriptions (mux-0 8.2, since 1.3.0-rc4) ------------------------

    method subscriptions {args} {
        set o [$self Opts subscriptions {} $args]
        set room [Bare subscriptions room [dict get $o -room]]
        $self Ask get $room [j subscriptions -ns $NS] [mymethod OnSubscriptions [dict get $o -command]] \
            [dict get $o -onerror] "The room listed no subscriptions" \
            {forbidden "We are not a member of this room"}
    }

    method default_subscriptions {args} {
        set o [$self Opts default_subscriptions {} $args]
        set room [Bare default_subscriptions room [dict get $o -room]]
        $self Ask get $room [j default-subscriptions -ns $NS] [mymethod OnDefaultRules [dict get $o -command]] \
            [dict get $o -onerror] "The room listed no default notifications" \
            {forbidden "We are not a member of this room"}
    }

    method set_default_subscriptions {args} {
        set o [$self Opts set_default_subscriptions {-version ""} $args]
        set room [Bare set_default_subscriptions room [dict get $o -room]]
        set rules {}
        foreach r [dict get $o -rules] {
            if {[catch {dict size $r}] || ![dict exists $r hat] || ![dict exists $r level]} {
                error "mux set_default_subscriptions: a rule is a dict with hat, level and an optional category"
            }
            if {[dict get $r level] ni {all mentions none}} {
                error "mux set_default_subscriptions: a rule's level is all, mentions or none"
            }
            if {[string trim [dict get $r hat]] eq ""} {
                error "mux set_default_subscriptions: a rule names a hat"
            }
            lappend rules [dict create hat [string trim [dict get $r hat]] \
                category [string trim [dict getdef $r category ""]] level [dict get $r level]]
        }
        set attrs {}
        if {[dict get $o -version] ne ""} { lappend attrs -version [dict get $o -version] }
        $self Ask set $room [j default-subscriptions -ns $NS {*}$attrs {
            foreach r $rules {
                set a [list -hat [dict get $r hat] -level [dict get $r level]]
                if {[dict get $r category] ne ""} { lappend a -category [dict get $r category] }
                j rule {*}$a
            }
        }] [mymethod OnDefaultRules [dict get $o -command]] [dict get $o -onerror] \
            "The room kept its default notifications" \
            {forbidden "We may not change this room's default notifications"
             conflict "The default notifications changed meanwhile; read them again"
             item-not-found "No such hat in this room"
             not-acceptable "Guests get no notifications"}
    }

    method OnDefaultRules {command stanza} {
        set d [::tacky::mux::default_rules $stanza]
        if {$d eq ""} { set d [dict create version "" rules {}] }
        $self Reply $command $d
    }

    # A headline from a MUX room we know, carrying <subscriptions/>: the
    # room's default rules moved some of ours (mux-0 8.2).
    method OnMessage {stanza} {
        if {[xsearch $stanza -get @type] ne "headline"} return
        set node [lindex [xsearch $stanza subscriptions -ns $NS] 0]
        if {$node eq ""} return
        set from [xsearch $stanza -get @from]
        if {[catch {jid norm $from} room] || ![jid valid $room] || [jid resource $room] ne ""} return
        if {![dict exists $Joined $room] && ![$self IsMuxRoom $room]} return
        if {[catch {$client IsCarbon} c] == 0 && $c ne ""} return
        set subs {}
        foreach s [::tacky::mux::subscriptions $node] {
            # A channel of the room's own domain only.
            if {[jid domain [dict get $s channel]] eq [jid domain $room]} { lappend subs $s }
        }
        if {![llength $subs]} return
        $client emit mux <SubscriptionsChanged> -acc [$client bare] -room $room -subscriptions $subs
    }

    method participants {args} {
        set o [$self Opts participants {-after "" -max "" -online "" -hat "" -query "" -since ""} $args]
        set room [Bare participants room [dict get $o -room]]
        set attrs {}
        if {[dict get $o -online] ne "" && [string is true -strict [dict get $o -online]]} {
            lappend attrs -online 1
        }
        foreach k {-hat -query -since} {
            if {[dict get $o $k] ne ""} { lappend attrs $k [dict get $o $k] }
        }
        set max [dict get $o -max]
        if {$max ne "" && (![string is entier -strict $max] || $max <= 0)} {
            error "mux participants: -max is a positive number"
        }
        set after [dict get $o -after]
        set payload [j participants -ns $NS {*}$attrs {
            if {$max ne "" || $after ne ""} {
                j set -ns $NS_RSM {
                    if {$max ne ""} { j max -body $max }
                    if {$after ne ""} { j after -body $after }
                }
            }
        }]
        $self Ask get $room $payload [mymethod OnParticipants [dict get $o -command]] \
            [dict get $o -onerror] "The room listed no members" \
            {forbidden "Only members see this room's members"}
    }

    method OnParticipants {command stanza} {
        set p [lindex [xsearch $stanza participants -ns $NS] 0]
        set out {}
        set version ""
        set page {}
        if {$p ne ""} {
            set version [xsearch $p -get @version]
            foreach e [xsearch $p participant] {
                set a [dict get $e attrs]
                set oid [dict getdef $a occupant-id ""]
                if {$oid eq ""} continue
                set row [dict create occupant_id $oid nick [dict getdef $a nick ""] \
                    affiliation [dict getdef $a affiliation ""] \
                    online [::tacky::mux::Bool [dict getdef $a online 0]] \
                    hats [lmap h [xsearch $e hat -ns $NS_HATS] {
                        set ha [dict get $h attrs]
                        if {[dict getdef $ha uri ""] eq ""} continue
                        set hat [dict create uri [dict get $ha uri] title [dict getdef $ha title [dict get $ha uri]]]
                        set hue [::tacky::hats::Hue [dict getdef $ha hue ""]]
                        if {$hue ne ""} { dict set hat hue $hue }
                        set hat
                    }]]
                if {![catch {jid norm [dict getdef $a jid ""]} jj] && [jid valid $jj]} {
                    dict set row jid [jid bare $jj]
                }
                lappend out $row
            }
            set page [::tacky::rsm::parse $p]
        }
        set count [dict getdef $page count ""]
        $self Reply $command [dict create version $version participants $out \
            first [dict getdef $page first ""] last [dict getdef $page last ""] \
            count [expr {$count eq "" ? -1 : $count}]]
    }

    method summary {args} {
        set o [$self Opts summary {-since {}} $args]
        set room [Bare summary room [dict get $o -room]]
        set since {}
        foreach {ch id} [dict get $o -since] { lappend since [Bare summary since $ch] $id }
        $self Ask get $room [j summary -ns $NS {
            foreach {ch id} $since {
                if {$id ne ""} { j channel -jid $ch -since $id } else { j channel -jid $ch }
            }
        }] [mymethod OnSummary [dict get $o -command]] [dict get $o -onerror] \
            "The room gave no summary" {forbidden "Only members get a summary"}
    }

    method OnSummary {command stanza} {
        set out {}
        foreach c [xsearch $stanza summary channel] {
            set a [dict get $c attrs]
            if {[catch {jid norm [dict getdef $a jid ""]} j] || ![jid valid $j]} continue
            lappend out [dict create channel $j last [dict getdef $a last ""] \
                unread [::tacky::mux::Int [dict getdef $a unread 0]] \
                mentions [::tacky::mux::Int [dict getdef $a mentions 0]]]
        }
        $self Reply $command $out
    }

    method set_nick {args} {
        set o [$self Opts set_nick {} $args]
        set room [Bare set_nick room [dict get $o -room]]
        set nick [string trim [dict get $o -nick]]
        if {$nick eq ""} { error "mux set_nick: -nick is empty" }
        $self Ask set $room [j nick -ns $NS_NICK -body $nick] \
            [mymethod OnNick $room $nick [dict get $o -command]] [dict get $o -onerror] \
            "The room kept our nick" {
                forbidden "We are no member of this room"
                not-allowed "This room does not let us change our nick"
                not-acceptable "That nick is empty, too long or has control characters"
                conflict "Another member has that nick"
            }
    }

    method OnNick {room nick command stanza} {
        if {[dict exists $Joined $room]} { dict set Joined $room nick $nick }
        $self Reply $command ""
    }

    # -- permissions, overwrites, hats ---------------------------------------------

    method permissions {args} {
        set o [$self Opts permissions {} $args]
        set jid [Bare permissions jid [dict get $o -jid]]
        $self Ask get $jid [j permissions -ns $NS_PERM] \
            [mymethod OnPermissions $jid [dict get $o -command]] [dict get $o -onerror] \
            "The room told no permissions"
    }

    method OnPermissions {jid command stanza} {
        set p [::tacky::mux::permissions $stanza]
        # The room's own permissions name our affiliation there: its
        # Megolm channels follow our standing, as OnRoomStanding's.
        if {$p ne "" && [$self RoomOf $jid] eq $jid} {
            $self MegolmStanding $jid [expr {[dict get $p affiliation] ni {"" none outcast}}]
        }
        if {$p eq ""} { set p [dict create version "" allow {} until 0 affiliation "" hats {}] }
        $self TellPermissions [$self RoomOf $jid] $jid $p 0
        $self Reply $command $p
    }

    # <PermissionsChanged> for $channel when its version moved ($always:
    # told regardless, a join's).
    method TellPermissions {room channel perms always} {
        set v [dict get $perms version]
        if {!$always && $v ne "" && [dict getdef $PermVersion $channel ""] eq $v} return
        dict set PermVersion $channel $v
        $client emit mux <PermissionsChanged> -acc [$client bare] -room $room -channel $channel \
            -version $v -allow [dict get $perms allow] -until [dict get $perms until]
    }

    # Our own presence in a channel (status 110), from a channel learnt as a
    # MUX one: its <permissions/> are ours there.
    method OnPresence {stanza} {
        if {[xsearch $stanza -get @type] in {unavailable error}} return
        # The cheap tests first: most presences are a contact's, with no
        # muc#user 110 and no <permissions/>, and need no store read.
        set x [lindex [xsearch $stanza x -ns $NS_MUC_USER] 0]
        if {$x eq "" || 110 ni [xsearch $x status -gather @code]} return
        set p [::tacky::mux::permissions $stanza]
        if {$p eq ""} return
        set from [xsearch $stanza -get @from]
        if {[catch {jid norm [jid bare $from]} ch] || ![jid valid $ch]} return
        set c [$self ChannelOf $ch]
        if {$c eq ""} return
        $self TellPermissions [dict get $c room] $ch $p 0
    }

    method catalogue {args} {
        set o [$self Opts catalogue {} $args]
        set room [Bare catalogue room [dict get $o -room]]
        $self Ask get $room [j catalogue -ns $NS_PERM] [mymethod OnCatalogue [dict get $o -command]] \
            [dict get $o -onerror] "The room listed no permissions"
    }

    method OnCatalogue {command stanza} {
        set out {}
        foreach p [xsearch $stanza catalogue permission] {
            set a [dict get $p attrs]
            set id [dict getdef $a id ""]
            if {![regexp {^[a-z0-9-]{1,64}$} $id]} continue
            set label ""
            foreach l [xsearch $p label] {
                set lang [::tacky::hats::Lang [dict get $l attrs]]
                if {$label eq "" || $lang eq "en"} { set label [dict get $l body] }
                if {$lang eq "en"} break
            }
            lappend out [dict create id $id scope [dict getdef $a scope ""] \
                kinds [regexp -all -inline {[a-z]+} [dict getdef $a kinds ""]] label $label]
        }
        $self Reply $command $out
    }

    method overwrites {args} {
        set o [$self Opts overwrites {} $args]
        set ch [Bare overwrites channel [dict get $o -channel]]
        $self Ask get $ch [j overwrites -ns $NS_PERM] [mymethod OnOverwrites [dict get $o -command]] \
            [dict get $o -onerror] "The channel listed no overwrites" \
            {forbidden "We may not see this channel's overwrites"}
    }

    method set_overwrites {args} {
        set o [$self Opts set_overwrites {} $args]
        set ch [Bare set_overwrites channel [dict get $o -channel]]
        set version [dict get $o -version]
        set rows {}
        foreach ow [dict get $o -overwrites] {
            set hat [dict getdef $ow hat ""]
            set who [dict getdef $ow jid ""]
            if {($hat eq "") == ($who eq "")} {
                error "mux set_overwrites: each overwrite names a hat or a jid, not both"
            }
            set attrs [expr {$hat ne "" ? [list -hat $hat] : [list -jid [Bare set_overwrites jid $who 0]]}]
            lappend attrs -allow [join [dict getdef $ow allow {}] " "] \
                -deny [join [dict getdef $ow deny {}] " "]
            set until [dict getdef $ow until 0]
            if {$until ne "" && $until != 0} {
                if {![string is entier -strict $until]} { error "mux set_overwrites: until is microseconds" }
                # The service reads whole seconds (XEP-0082 without a
                # fraction); the expiry is rounded down to one.
                lappend attrs -until [FormatTimestampISO [expr {$until / 1000000 * 1000000}]]
            }
            lappend rows $attrs
        }
        $self Ask set $ch [j overwrites -ns $NS_PERM -version $version {
            foreach r $rows { j overwrite {*}$r }
        }] [mymethod OnOverwrites [dict get $o -command]] [dict get $o -onerror] \
            "The channel kept its overwrites" {
                conflict "The overwrites changed meanwhile; read them again"
                bad-request "An overwrite names an unknown permission, or allows and denies one"
                forbidden "We may not set that overwrite"
            }
    }

    method OnOverwrites {command stanza} {
        set node [lindex [xsearch $stanza overwrites -ns $NS_PERM] 0]
        set out {}
        set version ""
        if {$node ne ""} {
            set version [xsearch $node -get @version]
            foreach e [xsearch $node overwrite] {
                set a [dict get $e attrs]
                set row [dict create hat [dict getdef $a hat ""] jid "" \
                    allow [regexp -all -inline {[a-z0-9-]+} [dict getdef $a allow ""]] \
                    deny [regexp -all -inline {[a-z0-9-]+} [dict getdef $a deny ""]] \
                    until [::tacky::mux::stamp [dict getdef $a until ""]]]
                if {![catch {jid norm [dict getdef $a jid ""]} jj] && [jid valid $jj]} {
                    dict set row jid $jj
                }
                if {[dict get $row hat] eq "" && [dict get $row jid] eq ""} continue
                lappend out $row
            }
        }
        $self Reply $command [dict create version $version overwrites $out]
    }

    method hats {args} {
        set o [$self Opts hats {} $args]
        set room [Bare hats room [dict get $o -room]]
        $self Command $room list {} [dict get $o -command] [dict get $o -onerror]
    }

    method create_hat {args} {
        set o [$self Opts create_hat {-uri "" -hue "" -permissions {} -position ""
            -mentionable "" -hoist ""} $args]
        set room [Bare create_hat room [dict get $o -room]]
        set title [string trim [dict get $o -title]]
        if {$title eq ""} { error "mux create_hat: -title is empty" }
        set values [list hats#title $title mux#hat_permissions [dict get $o -permissions]]
        if {[dict get $o -uri] ne ""} { lappend values hats#uri [dict get $o -uri] }
        if {[dict get $o -hue] ne ""} {
            set hue [::tacky::hats::Hue [dict get $o -hue]]
            if {$hue eq ""} { error "mux create_hat: -hue is a hue angle, 0 to 360" }
            lappend values hats#hue $hue
        }
        if {[dict get $o -position] ne ""} { lappend values mux#hat_position [dict get $o -position] }
        foreach {opt var} {-mentionable mux#hat_mentionable -hoist mux#hat_hoist} {
            if {[dict get $o $opt] ne ""} { lappend values $var [BoolWord [dict get $o $opt]] }
        }
        $self Command $room create $values [dict get $o -command] [dict get $o -onerror]
    }

    # A XEP-0317 command at the room, through the adhoc module: executed
    # bare, its form filled with $values and completed.
    method Command {room name values command onerror} {
        $client adhoc execute -jid $room -node [::tacky::hats::node $name] -action execute \
            -command [mymethod OnStage $room $name $values 0 $command $onerror] \
            -onerror [mymethod Refuse $onerror]
    }

    method OnStage {room name values submitted command onerror stage} {
        set status [dict get $stage status]
        set form [dict get $stage form]
        if {$status eq "executing" && $name eq "list" && $form ne ""
                && [dict get $form type] eq "result"} {
            set status completed
        }
        if {$status eq "executing" && !$submitted} {
            set action [expr {"complete" in [dict get $stage actions] ? "complete" : [dict get $stage default]}]
            set ex [list -jid $room -node [::tacky::hats::node $name] \
                -sessionid [dict get $stage sessionid] -action $action]
            if {$form ne ""} {
                lappend ex -form [::tacky::hats::fill $form $values]
            } else {
                lappend ex -values $values
            }
            $client adhoc execute {*}$ex \
                -command [mymethod OnStage $room $name $values 1 $command $onerror] \
                -onerror [mymethod Refuse $onerror]
            return
        }
        if {$status ne "completed"} {
            $self Refuse $onerror "The room did not complete the hats command ($status)"
            return
        }
        foreach n [dict get $stage notes] {
            if {[dict get $n type] eq "error"} {
                $self Refuse $onerror [dict get $n text]
                return
            }
        }
        if {$name eq "list"} {
            $self Reply $command [$self HatRows $form]
        } elseif {$name eq "create"} {
            $self Reply $command [$self CreatedHat $form $values [dict get $stage notes]]
        } else {
            $self Reply $command [join [lmap n [dict get $stage notes] {dict get $n text}] "\n"]
        }
    }

    # The URI of a hat create made: the room's result form's hats#uri (the
    # service's answer), else the one we asked for, else one a note names.
    method CreatedHat {form values notes} {
        if {$form ne ""} {
            foreach f [dict getdef $form fields {}] {
                if {[dict get $f var] eq "hats#uri" && [lindex [dict get $f value] 0] ne ""} {
                    return [lindex [dict get $f value] 0]
                }
            }
        }
        if {[dict exists $values hats#uri] && [dict get $values hats#uri] ne ""} {
            return [dict get $values hats#uri]
        }
        foreach n $notes {
            if {[regexp {[a-z][a-z0-9+.-]*://\S+} [dict get $n text] uri]} { return $uri }
        }
        return ""
    }

    method HatRows {form} {
        set out {}
        if {$form eq ""} { return {} }
        foreach row [dict getdef $form items {}] {
            set r {}
            foreach f $row { dict set r [dict get $f var] [dict get $f value] }
            set uri [lindex [dict getdef $r hats#uri {}] 0]
            if {$uri eq ""} continue
            set title [lindex [dict getdef $r hats#title {}] 0]
            set hat [dict create uri $uri title [expr {$title eq "" ? $uri : $title}] \
                position [::tacky::mux::Int [lindex [dict getdef $r mux#hat_position {}] 0]] \
                permissions [concat {*}[lmap p [dict getdef $r mux#hat_permissions {}] {
                    regexp -all -inline {[a-z0-9-]+} $p }]]]
            set hue [::tacky::hats::Hue [lindex [dict getdef $r hats#hue {}] 0]]
            if {$hue ne ""} { dict set hat hue $hue }
            lappend out $hat
        }
        return $out
    }

    # -- invites ---------------------------------------------------------------------

    method invite {args} {
        set o [$self Opts invite {-channel "" -expire "" -uses "" -grant "" -hats {} -label ""} $args]
        set room [Bare invite room [dict get $o -room]]
        set attrs {}
        foreach {opt a} {-expire delay -uses counter} {
            set v [dict get $o $opt]
            if {$v eq ""} continue
            if {![string is entier -strict $v] || $v < 0} { error "mux invite: $opt is a number" }
            lappend attrs -$a $v
        }
        set ext {}
        if {[dict get $o -channel] ne ""} { lappend ext -scope [Bare invite channel [dict get $o -channel]] }
        if {[dict get $o -grant] ne ""} {
            if {[dict get $o -grant] ni {member admin}} { error "mux invite: -grant is member or admin" }
            lappend ext -grant [dict get $o -grant]
        }
        if {[dict get $o -label] ne ""} { lappend ext -label [dict get $o -label] }
        set hats [dict get $o -hats]
        $self Ask set $room [j request -ns $NS_TOKEN {*}$attrs {
            if {[llength $ext] || [llength $hats]} {
                j invite -ns $NS {*}$ext { foreach h $hats { j hat -uri $h } }
            }
        }] [mymethod OnInvite $room [dict get $o -command] [dict get $o -onerror]] \
            [dict get $o -onerror] "The room made no invite" \
            {forbidden "We may not invite to this room"}
    }

    method OnInvite {room command onerror stanza} {
        set inv [::tacky::mux::invite $stanza]
        if {$inv eq "" || [dict get $inv token] eq ""} {
            $self Refuse $onerror "The room answered without a token"
            return
        }
        if {[dict get $inv uri] eq ""} {
            dict set inv uri [::tacky::muctoken::uri $room [dict get $inv token]]
        }
        $self Reply $command $inv
    }

    method invites {args} {
        set o [$self Opts invites {} $args]
        set room [Bare invites room [dict get $o -room]]
        $self Ask get $room [j tokens -ns $NS_TOKEN] [mymethod OnInvites [dict get $o -command]] \
            [dict get $o -onerror] "The room listed no invites"
    }

    method OnInvites {command stanza} {
        set out {}
        foreach t [xsearch $stanza tokens token] {
            set inv [::tacky::mux::invite $t]
            if {$inv ne "" && ([dict get $inv id] ne "" || [dict get $inv token] ne "")} { lappend out $inv }
        }
        $self Reply $command $out
    }

    method revoke_invite {args} {
        set o [$self Opts revoke_invite {-id "" -token ""} $args]
        set room [Bare revoke_invite room [dict get $o -room]]
        set id [string trim [dict get $o -id]]
        set token [string trim [dict get $o -token]]
        set u [::tacky::muctoken::parse_uri $token]
        if {$u ne ""} { set token [dict get $u token] }
        if {($id eq "") == ($token eq "")} { error "mux revoke_invite: one of -id and -token" }
        # XEP-0488's <revoke>TOKEN</revoke>, or MUX's by id (mux-0 §10).
        set payload [expr {$id ne ""
            ? [j revoke -ns $NS_TOKEN { j invite -ns $NS -id $id }]
            : [j revoke -ns $NS_TOKEN -body $token]}]
        $self Ask set $room $payload \
            [list apply {{self command stanza} { $self Reply $command "" }} $self [dict get $o -command]] \
            [dict get $o -onerror] "The room kept the invite" \
            {item-not-found "No such invite" forbidden "We may not revoke that invite"}
    }

    method preview {args} {
        set o [$self Opts preview {} $args]
        set room [Bare preview room [dict get $o -room]]
        set token [string trim [dict get $o -token]]
        set u [::tacky::muctoken::parse_uri $token]
        if {$u ne ""} { set token [dict get $u token] }
        if {$token eq ""} { error "mux preview: -token is empty" }
        $self Ask get $room [j preview -ns $NS { j token -body $token }] \
            [mymethod OnPreview [dict get $o -command]] [dict get $o -onerror] \
            "The room showed no card" {not-authorized "The invite link is not valid"}
    }

    method OnPreview {command stanza} {
        set v {}
        foreach x [xsearch $stanza preview x -ns $NS_DATA] {
            set f [::tacky::mux::form_values $x]
            if {[lindex [dict getdef $f FORM_TYPE {}] 0] eq "${NS}#room-info"} { set v $f; break }
        }
        set O ::tacky::mux::One
        set I ::tacky::mux::Int
        $self Reply $command [dict create name [$O $v name] description [$O $v description] \
            avatar [$O $v avatar] members [$I [$O $v members]] online [$I [$O $v online]] \
            inviter [$O $v inviter] scope [$O $v scope] \
            guests [::tacky::mux::Bool [$O $v guests 0]] \
            expire [::tacky::mux::stamp [$O $v expire]]]
    }

    # -- Megolm channels (https://ns.another.im/mux-megolm/0, since 1.3.0-rc7) --
    #
    # A Megolm channel C of a MUX room R is a Matrix room on the account's
    # own gateway (the MUX component's mux-megolm-0.md; the MG design): its
    # live traffic is the matrix module's, at the room's JID M on the
    # gateway, joined as a XEP-0045 room; C keeps its place in R's channel
    # list, the Matrix guests' iqs and the archive of M's ciphertext.
    #
    # Trust. M comes only from R's own space node (an item of R's domain,
    # channel_items) or C's own disco#info (LearnInfo), never from M; it
    # must be a room JID at the gateway the matrix module chose, of the
    # Matrix server it registered us at (MegolmUsable), or the channel is
    # unsupported (Missing names the feature). M is joined only for a room
    # we are a member of (MegolmMember: R's own word, by its join, our
    # create or its <permissions/>), and a mediated invite is taken up
    # without a prompt only from an M such a room listed. The archive of C
    # is read only from C, each result only when its message is from an
    # occupant of M, and handed to the message module's own archive path,
    # where the matrix module opens it with the checks of every archived
    # event (decryptForwarded); a replay of an event already shown is the
    # same row (its event id).

    method MegolmLoad {} {
        if {$Megolm ne ""} return
        set Megolm [dict create]
        catch {
            foreach {k v} [[$client store] module_prefix [$client account_id] mux_megolm ""] {
                set v [encoding convertfrom utf-8 $v]
                if {[catch {dict get $v channel}] || [catch {dict get $v room}]} continue
                dict set Megolm $k $v
            }
        }
    }

    method MegolmSave {m} {
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {[dict exists $Megolm $m]
                ? [::tacky::core::storage::op_module_put_text $acct mux_megolm $m [dict get $Megolm $m]]
                : [::tacky::core::storage::op_module_delete $acct mux_megolm $m]}]]
        }
    }

    # {room R channel C} of the Matrix room M of a Megolm channel we are in,
    # "" for none (chatlist: the row of M?join under its MUX room).
    method MegolmOf {m} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $m {}]]} m]} { return "" }
        $self MegolmLoad
        if {![dict exists $Megolm $m]} { return "" }
        dict filter [dict get $Megolm $m] key room channel
    }

    # The Matrix rooms of the Megolm channels we are in (chatlist's rows).
    method MegolmRooms {} {
        $self MegolmLoad
        dict keys $Megolm
    }

    # The Matrix room M of a Megolm channel C as learnt, "" for none.
    method MegolmJidOf {c} {
        set ch [$self ChannelOf $c]
        if {$ch eq "" || ![dict getdef $ch megolm 0]} { return "" }
        dict getdef $ch matrix_jid ""
    }

    # A host's join of the Megolm channel C (muc join, an accepted
    # invite): its Matrix room joined, when we are a member of its room.
    method MegolmJoinChannel {c} {
        set c [jid norm $c]
        set ch [$self ChannelOf $c]
        if {$ch eq "" || ![dict getdef $ch megolm 0]} { error "$c is no Megolm channel" }
        set room [dict get $ch room]
        set m [dict getdef $ch matrix_jid ""]
        if {![$self MegolmUsable $m]} { error "its room '$m' is not on our own gateway" }
        if {![$self MegolmMember $room]} { error "we are no member of $room" }
        $self MegolmWant $room $c $m
    }

    method IsMegolm {c} {
        set ch [$self ChannelOf $c]
        expr {$ch ne "" && [dict getdef $ch megolm 0]}
    }

    # Whether M is a room on this account's own gateway: a room's JID there
    # (#alias%server or !id%server) whose server is the one the gateway
    # registered us at.
    method MegolmUsable {m} {
        if {$m eq "" || ![$client has matrix] || [catch {jid norm $m} m]} { return 0 }
        if {[catch {$client matrix OwnGateway} gw] || $gw eq ""} { return 0 }
        if {[jid domain $m] ne $gw || [jid resource $m] ne ""} { return 0 }
        if {![regexp {^[#!][^%]+%([^%]+)$} [jid username $m] -> server]} { return 0 }
        expr {[string tolower $server] eq [string tolower [$self MatrixServer]]}
    }

    # The Matrix server name of our own Matrix user: the registered MXID's,
    # else our XMPP domain (the gateway serves its own domain's users).
    method MatrixServer {} {
        set mx ""
        catch {set mx [$client matrix OwnMxid]}
        if {[regexp {^@[^:]+:(.+)$} $mx -> server]} { return $server }
        jid domain [$client bare]
    }

    # Whether we are a member of the MUX room R: its native join this
    # session, or one kept from before (mux_member, set by the join and by
    # our standing read, dropped by a leave, the room's end or a standing
    # that says we are none).
    method MegolmMember {room} {
        if {[dict exists $Joined $room]} { return 1 }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] mux_member $room]}
        expr {$v eq "1"}
    }

    method MegolmMark {room on} {
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$on
                ? [::tacky::core::storage::op_module_put_text $acct mux_member $room 1]
                : [::tacky::core::storage::op_module_delete $acct mux_member $room]}]]
        }
    }

    # The native join answered: we are a member; the room's channels are
    # read for its Megolm channels.
    method MegolmRoomJoined {room} {
        $self MegolmMark $room 1
        if {[catch {$self channels -room $room -command [list apply {{args} {}}] \
                -onerror [list apply {{room e} { jlog inform "mux: $room: its channels were not read: $e" }} $room]} err]} {
            jlog inform "mux: $room: its channels were not asked: $err"
        }
    }

    method MegolmStanding {room member} {
        if {$member} {
            if {![$self MegolmMember $room]} {
                $self MegolmMark $room 1
                catch {$self channels -room $room -command [list apply {{args} {}}] \
                    -onerror [list apply {{e} {}}]}
            }
            return
        }
        $self MegolmRoomLeft $room
    }

    # Out of the MUX room R (our leave, its end, a standing of none): out of
    # each of its Megolm channels' rooms too.
    method MegolmRoomLeft {room} {
        $self MegolmMark $room 0
        $self MegolmLoad
        dict for {m v} $Megolm {
            if {[dict get $v room] eq $room} { $self MegolmLeave $m }
        }
    }

    # Channels R's own list (or one of its notifications, ALL 0) names:
    # each Megolm one we may use is joined; with ALL, a channel we were in
    # that the list no longer names is left.
    method MegolmListed {room items {all 1}} {
        if {![$self MegolmMember $room]} {
            # Membership is the account's: a device that did not join R
            # itself (a second device) asks R what it is there.
            foreach c $items {
                if {![dict getdef $c megolm 0]} continue
                if {[$self MegolmUsable [dict getdef $c matrix_jid ""]]} {
                    $self MegolmAskStanding $room
                    break
                }
                dict set MegolmUnusable $room 1
            }
            return
        }
        set named {}
        foreach c $items {
            if {![dict getdef $c megolm 0]} continue
            lappend named [dict get $c jid]
            set m [dict getdef $c matrix_jid ""]
            if {![$self MegolmUsable $m]} {
                jlog inform "mux: [dict get $c jid] is a Megolm channel whose room '$m' is not on our own gateway: not joined"
                # Read again once the gateway is known (MegolmGatewayKnown).
                dict set MegolmUnusable $room 1
                continue
            }
            $self MegolmWant $room [dict get $c jid] $m
        }
        if {!$all} return
        $self MegolmLoad
        dict for {m v} $Megolm {
            if {[dict get $v room] eq $room && [dict get $v channel] ni $named} { $self MegolmLeave $m }
        }
    }

    # Our standing in the MUX room R as R's own <permissions/> say it, asked
    # once a stream: an affiliation makes us its member (MegolmStanding: its
    # channels read again, their rooms joined), none or outcast keeps us
    # out; an error or no answer says nothing.
    method MegolmAskStanding {room} {
        if {[dict exists $MegolmAsked $room]} return
        dict set MegolmAsked $room 1
        if {[catch {$client iq request -type get -to $room -payload [j permissions -ns $NS_PERM] \
                -command [mymethod OnMegolmStanding $room]} err]} {
            jlog inform "mux: $room: our standing was not asked: $err"
        }
    }

    method OnMegolmStanding {room stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set p [::tacky::mux::permissions $stanza]
        if {$p eq ""} return
        $self TellPermissions $room $room $p 0
        $self MegolmStanding $room [expr {[dict get $p affiliation] ni {"" none outcast}}]
    }

    method MegolmWant {room c m} {
        $self MegolmLoad
        set v [dict getdef $Megolm $m ""]
        if {$v ne "" && ([dict get $v channel] ne $c || [dict get $v room] ne $room)} {
            # Another channel's room: the first holder keeps it.
            jlog warn "mux: $c names $m, which is [dict get $v channel]'s: not joined"
            return
        }
        if {$v eq ""} {
            dict set Megolm $m [dict create channel $c room $room after ""]
            $self MegolmSave $m
            catch {$client chatlist EmitIfChat ${m}?join}
        }
        $self MegolmJoin $m exists
    }

    # The nick we take in M: our Matrix user id without its @, as the
    # gateway names its occupants.
    method MegolmNick {} {
        set mx ""
        catch {set mx [$client matrix OwnMxid]}
        if {[regexp {^@(.+)$} $mx -> n]} { return $n }
        set me [$client bare]
        return [jid username $me]:[jid domain $me]
    }

    # Join M ($how exists: the room must be there, a listing's; invite: the
    # gateway invited us to it). One joined or being joined is left alone.
    method MegolmJoin {m how} {
        set st [dict getdef $MegolmState $m ""]
        if {$st in {joining joined} && ![catch {$client muc is_joined -jid $m} in] && $in} return
        if {$st eq "joining"} return
        dict set MegolmState $m joining
        set verb [expr {$how eq "invite" ? "join" : "JoinIfExists"}]
        if {[catch {$client muc $verb -jid $m -nick [$self MegolmNick] \
                -command [mymethod MegolmJoined $m] -onerror [mymethod MegolmRefused $m]} err]} {
            dict set MegolmState $m waiting
            jlog warn "mux: $m: not joined: $err"
        }
    }

    method MegolmJoined {m args} {
        $self MegolmLoad
        if {![dict exists $Megolm $m]} return
        dict set MegolmState $m joined
        $self MegolmDropInvites $m
        $self MegolmCatchUp $m
    }

    # The gateway's invites to M kept as rows before the channel was ours
    # to join (it came before the listing, or before we were the room's
    # member): M joined, they are no request any more and go, as one taken
    # up at once never was a row (TakeMegolmInvite). Under the room's JID
    # or its id JID, in M's own chat.
    method MegolmDropInvites {m} {
        set rooms [list $m]
        set mr [dict getdef [$self ChannelOf [dict get $Megolm $m channel]] matrix_room ""]
        if {[regexp {^(![^:]+):(.+)$} $mr -> id server]
                && ![catch {jid norm $id%$server@[jid domain $m]} rj]} { lappend rooms $rj }
        set store [list $client message messagestore]
        foreach r $rooms {
            if {[catch {{*}$store invitesToRoom $r room} invs]} continue
            set by [dict create]
            foreach inv $invs {
                lassign $inv chat ts
                if {[catch {{*}$store rowAt $chat $ts} row] || $row eq ""} continue
                dict lappend by $chat [dict get $row id]
            }
            dict for {chat ids} $by {
                if {[catch {$client message delete -chat $chat -ids $ids} err]} {
                    jlog inform "mux: the invite rows to $m in $chat stay: $err"
                }
            }
        }
    }

    # Refused (not invited yet, the race with the room's mirror): the
    # gateway's invite joins it again (TakeMegolmInvite).
    method MegolmRefused {m text} {
        if {[dict exists $MegolmState $m]} { dict set MegolmState $m waiting }
        jlog inform "mux: $m: the join was refused ($text); waiting for the invite"
    }

    # A mediated invite from FROM, the room's bare JID (muc.tcl, before its
    # own handling): 1 when it is a Megolm channel's room of a MUX room we
    # are a member of, joined now; 0 to leave it to muc.
    method TakeMegolmInvite {from} {
        set m [$self MegolmInviter $from]
        if {$m eq ""} { return 0 }
        set v [dict get $Megolm $m]
        if {![$self MegolmMember [dict get $v room]] || ![$self MegolmUsable $m]} { return 0 }
        jlog inform "mux: the invite to $m, [dict get $v channel]'s room, taken up"
        if {[dict getdef $MegolmState $m ""] ne "joined"} { dict unset MegolmState $m }
        $self MegolmJoin $m invite
        return 1
    }

    # The Megolm channel's room M whose invite FROM is (its bare JID, or
    # the room's id JID !id%server@gateway, which the gateway invites from
    # when the inviter is not in the room), "" for none of ours.
    method MegolmInviter {from} {
        if {[catch {jid norm [jid bare $from]} from]} { return "" }
        $self MegolmLoad
        if {[dict exists $Megolm $from]} { return $from }
        dict for {k v} $Megolm {
            set mr [dict getdef [$self ChannelOf [dict get $v channel]] matrix_room ""]
            if {$mr eq "" || ![regexp {^(![^:]+):(.+)$} $mr -> id server]} continue
            if {![catch {jid norm $id%$server@[jid domain $k]} rj] && $rj eq $from} { return $k }
        }
        return ""
    }

    # The channel C gone from its room's list (retracted, removed): out of
    # its room M.
    method MegolmGone {c} {
        $self MegolmLoad
        dict for {m v} $Megolm {
            if {[dict get $v channel] eq $c} { $self MegolmLeave $m }
        }
    }

    method MegolmLeave {m} {
        $self MegolmLoad
        if {![dict exists $Megolm $m]} return
        dict unset Megolm $m
        dict unset MegolmState $m
        dict unset MegolmWalks $m
        $self MegolmSave $m
        catch {$client muc leave -jid $m}
        catch {$client chatlist EmitIfChat ${m}?join}
    }

    # A fresh stream: every Megolm channel's room joined again (muc leaves a
    # room no bookmark names), after muc's own turn on the <Ready>.
    method MegolmOnReady {args} {
        set MegolmState {}
        set MegolmWalks {}
        set MegolmAsked {}
        if {$MegolmReadyTimer ne ""} { catch {tacky::clock after cancel $MegolmReadyTimer} }
        set MegolmReadyTimer [tacky::clock after 0 [mymethod MegolmRejoin]]
    }

    # The matrix module's caps moved (a gateway found, registered with):
    # the rooms whose Megolm channels could not be used are read again.
    method MegolmGatewayKnown {} {
        set rooms [dict keys $MegolmUnusable]
        set MegolmUnusable {}
        foreach room $rooms {
            # A room whose standing we do not know is read too: its
            # listing asks it (MegolmListed).
            catch {$self channels -room $room -command [list apply {{args} {}}] -onerror [list apply {{e} {}}]}
        }
    }

    method MegolmRejoin {} {
        set MegolmReadyTimer ""
        $self MegolmLoad
        dict for {m v} $Megolm {
            if {![$self MegolmMember [dict get $v room]] || ![$self MegolmUsable $m]} continue
            $self MegolmJoin $m exists
        }
        # The MUX rooms of Megolm channels we keep but are not in, our
        # standing there not known to this device: asked again.
        set kept {}
        catch {set kept [[$client store] module_prefix [$client account_id] mux_channel ""]}
        set rooms {}
        foreach {k v} $kept {
            set v [encoding convertfrom utf-8 $v]
            if {[catch {dict get $v room} room] || ![dict getdef $v megolm 0]} continue
            if {[$self MegolmUsable [dict getdef $v matrix_jid ""]]} { dict set rooms $room 1 }
        }
        foreach room [dict keys $rooms] {
            if {![$self MegolmMember $room]} { $self MegolmAskStanding $room }
        }
    }

    # -- the catch-up from C's archive ---------------------------------------

    method MegolmCatchUp {m} {
        if {[dict exists $MegolmWalks $m]} return
        dict set MegolmWalks $m 1
        $self MegolmPage $m
    }

    method MegolmPage {m} {
        set v [dict getdef $Megolm $m ""]
        if {$v eq ""} { dict unset MegolmWalks $m; return }
        set q [list -to [dict get $v channel] -max 50 -command [mymethod OnMegolmPage $m]]
        if {[dict get $v after] ne ""} { lappend q -after [dict get $v after] }
        if {[catch {$client mam query {*}$q} err]} {
            jlog warn "mux: [dict get $v channel]: its archive was not asked: $err"
            dict unset MegolmWalks $m
        }
    }

    method OnMegolmPage {m result} {
        set v [dict getdef $Megolm $m ""]
        if {$v eq "" || ![dict exists $MegolmWalks $m]} return
        set c [dict get $v channel]
        if {[dict getdef $result error ""] ne ""} {
            jlog warn "mux: $c: the archive answered [dict getdef $result error_condition [dict get $result error]]"
            dict unset MegolmWalks $m
            return
        }
        set kept {}
        foreach r [dict get $result messages] {
            if {[$self MegolmResultOk $m $r]} {
                lappend kept [MegolmEventId $r]
            } else {
                jlog warn "mux: $c's archive holds a result that is no event of $m's; dropped"
            }
        }
        if {[llength $kept]} {
            dict set result messages $kept
            if {[catch {
                lassign [$client message IngestMamBatch ${m}?join $result] parsed toStore
                if {[llength $toStore]} {
                    set stored [$client message messagestore store $toStore]
                    if {[llength [dict get $stored inserted]]} { catch {$client message EmitTail ${m}?join} }
                }
            } err]} {
                jlog warn "mux: $c: an archive page was not filed: $err"
            }
        }
        set last [dict getdef $result last ""]
        if {$last ne "" && [dict exists $Megolm $m]} {
            dict set Megolm $m after $last
            $self MegolmSave $m
        }
        if {![dict getdef $result complete 1] && $last ne ""} {
            $self MegolmPage $m
            return
        }
        dict unset MegolmWalks $m
    }

    # A result of C's archive is M's: a groupchat from an occupant of M
    # (M/nick) carrying a Matrix event; anything else (another room's,
    # another sender's, the service's own) is no business of M's chat.
    method MegolmResultOk {m r} {
        set msg [lindex [xsearch $r forwarded message] 0]
        if {$msg eq "" || [xsearch $msg -get @type] ne "groupchat"} { return 0 }
        set from [xsearch $msg -get @from]
        if {[catch {jid norm [jid bare $from]} fb] || $fb ne $m || [jid resource $from] eq ""} { return 0 }
        expr {[llength [xsearch $msg event -ns https://ns.another.im/matrix-e2e/0]] == 1}
    }

    # The result R with its message's origin-id the Matrix event's id, as
    # the live copy's row has it (matrix.tcl WithEventId: the event id
    # names a gateway's event alone), so that the archive's copy of an
    # event shown live is that row's duplicate before anything is opened.
    # The id is the same <event/>'s the matrix module opens; another event
    # at an index it saw under another id is a replay it drops.
    proc MegolmEventId {r} {
        set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0] 0]
        set msg [lindex [xsearch $fwd message] 0]
        set evid [xsearch $msg event -ns https://ns.another.im/matrix-e2e/0 -get @id]
        if {$evid eq ""} { return $r }
        set kids [lmap c [dict get $msg children] {
            if {[dict get $c tag] eq "origin-id" && [dict getdef $c ns ""] eq "urn:xmpp:sid:0"} continue
            set c
        }]
        lappend kids [dict create tag origin-id attrs [dict create id $evid] children {} body "" tail {} ns urn:xmpp:sid:0]
        dict set msg children $kids
        dict set fwd children [lmap c [dict get $fwd children] {
            expr {[dict get $c tag] eq "message" ? $msg : $c}
        }]
        dict set r children [lmap c [dict get $r children] {
            expr {[dict get $c tag] eq "forwarded" ? $fwd : $c}
        }]
        return $r
    }

    # -- the Matrix guests' verbs ----------------------------------------------

    proc Mxid {method v} {
        set v [string trim $v]
        if {![regexp {^@[^:\s]+:[^\s]+$} $v]} { error "mux $method: -user is a Matrix user id (@user:server)" }
        return $v
    }

    method megolm_invite {args} {
        set o [$self Opts megolm_invite {} $args]
        set c [Bare megolm_invite channel [dict get $o -channel]]
        set u [Mxid megolm_invite [dict get $o -user]]
        $self Ask set $c [j invite -ns $NS_MM -user $u] \
            [list apply {{self command stanza} { $self Reply $command "" }} $self [dict get $o -command]] \
            [dict get $o -onerror] "The channel did not invite them" \
            {forbidden "We may not invite to this channel" not-acceptable "That is no Megolm channel"
             item-not-found "No such channel or Matrix user"}
    }

    method megolm_remove {args} {
        set o [$self Opts megolm_remove {-reason ""} $args]
        set c [Bare megolm_remove channel [dict get $o -channel]]
        set u [Mxid megolm_remove [dict get $o -user]]
        set reason [string trim [dict get $o -reason]]
        $self Ask set $c [j remove -ns $NS_MM -user $u {*}[expr {$reason ne "" ? [list -reason $reason] : ""}]] \
            [list apply {{self command stanza} { $self Reply $command "" }} $self [dict get $o -command]] \
            [dict get $o -onerror] "The channel kept them" \
            {forbidden "We may not remove anyone from this channel" not-acceptable "That is no Megolm channel"
             item-not-found "No such Matrix guest in this channel"}
    }

    method megolm_members {args} {
        set o [$self Opts megolm_members {} $args]
        set c [Bare megolm_members channel [dict get $o -channel]]
        $self Ask get $c [j members -ns $NS_MM] [mymethod OnMegolmMembers [dict get $o -command]] \
            [dict get $o -onerror] "The channel listed no Matrix members" \
            {forbidden "Only members see this channel's Matrix members" not-acceptable "That is no Megolm channel"}
    }

    method OnMegolmMembers {command stanza} {
        set out {}
        foreach e [xsearch $stanza members member] {
            set a [dict get $e attrs]
            set u [string trim [dict getdef $a user ""]]
            if {![regexp {^@[^:\s]+:[^\s]+$} $u]} continue
            set ms [dict getdef $a membership ""]
            if {$ms ni {join invite}} continue
            lappend out [dict create user $u membership $ms local [::tacky::mux::Bool [dict getdef $a local 0]]]
        }
        $self Reply $command $out
    }

    # -- join by link (muc join_by_link) ---------------------------------------------

    # A link to a room known as a MUX one: the native join redeems the
    # token, then the lobby's MUC join goes without a password (the token
    # is not kept in the bookmark, the design §5.3).
    method JoinByLink {room token nick command onerror} {
        $self join -room $room -token $token -nick $nick \
            -command [mymethod LinkJoined $room $nick $command $onerror] -onerror $onerror
    }

    method LinkJoined {room nick command onerror joined} {
        set n [dict get $joined nick]
        if {$n eq ""} { set n $nick }
        $client muc join -jid $room -nick $n \
            -command [list apply {{cmd room r} { if {$cmd ne ""} { {*}$cmd $room } }} $command $room] \
            -onerror $onerror
    }
}
