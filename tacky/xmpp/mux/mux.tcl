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
            ?-guests? ?-encryption omemo|none? -> MuxCreated (<create/>); a
            meeting's (-template meeting) with its invite link (invite).
            Without -encryption the service decides: since its 0.4 a private
            group's lobby is encrypted, which shows every member's address
            to every member. With it (since 1.5.0-rc1) the policy is asked
            first: a service without encrypted lobbies refuses omemo, and a
            room made otherwise is the error "mode_mismatch\nROOM\nSAID"
        mux lobby_choice -room R -choice encrypt|clear|dismiss
                                            -> what is left to ask: "" or
            required (since 1.5.0-rc1, see <LobbyChoice>)
        mux create_channel -room R -slug S ?-name? ?-kind? ?-privacy?
            ?-hats? ?-category? ?-position? ?-requires {FEATURE ..}?
            ?-encryption omemo|none? ?-voice_*? ?-rotation_period_ms? ?-rotation_period_msgs?
                                            -> MuxCreated (<create-channel/>);
            with -encryption (since 1.5.0-beta1; none: a clear text channel)
            the new channel is asked what it is before the answer, and one
            made otherwise is an error, "mode_mismatch\nJID\nENCRYPTION"
        mux update_room -room R ?-name? ?-description? ?-public?
            ?-join_model? ?-invite_create? ?-guests?
                                            -> "" (<update/> to the room)
        mux update_channel -jid C ?-name? ?-position? ?-category?
            ?-privacy? ?-hats? ?-slug? ?-requires? ?-voice_*?
            ?-rotation_period_ms? ?-rotation_period_msgs?
                                            -> "" (<update/> to the channel)
        mux delete_channel -jid C ?-reason? -> "" (<destroy/> to a channel;
            its disco#info is asked first, and a room's JID is refused: the
            same <destroy/> there would end the whole room)
        mux destroy -room R ?-reason?       -> "" (<destroy/> to the room)
        mux join -room R ?-nick? ?-token? ?-subscriptions {CHANNEL LEVEL ..}?
                                            -> MuxJoined (<join/>); the
            room's space node notifications are taken from then on
        mux leave -room R                   -> "" (<leave/>); since 1.5.0
            the lobby and the room's channels are left and their bookmarks
            removed, on every join model, so the account stays out on all
            its devices; a room that no longer knows us ends the same way
            (see "The end of a membership")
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

    Events (tacky listen mux <Name>, each with -acc):
        <RoomChanged> -room R -gone 0|1   created, changed or destroyed through
                                          the methods, or its #room form read
                                          otherwise than before
        <Joined> -room R -nick N -occupant_id ID
        <Left> -room R -reason left|removed|banned|destroyed
                                          our membership ended (reason since
                                          1.5.0): through mux leave or mux
                                          destroy, or by somebody else's hand,
                                          heard live in the lobby or from the
                                          room (since 1.5.0-rc1) or found at
                                          the next connection, and confirmed
                                          by the service either way; the
                                          room's bookmarks are removed by
                                          then, or, where all we have is the
                                          service saying it has no such room,
                                          kept with autojoin off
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
        <ModeConflict> -room R -channel C -kept K -claimed K
                                          since 1.5.0-beta1 (a room's own
                                          lobby since 1.5.0-rc1, C the
                                          room, only when known as
                                          encrypted): the channel says
                                          it is clear and was known as
                                          encrypted, or the other way (K:
                                          clear or encrypted). It is taken as
                                          encrypted from then on, for good:
                                          the first mode is kept per JID, so
                                          a channel deleted and made again
                                          under the same JID in the clear
                                          stays encrypted here, and its sends
                                          fail rather than go in the clear
        <LobbyChoice> -room R -state S    since 1.5.0-rc1: a room this
                                          device knew as a plain MUC one, and
                                          encrypted in, is a MUX room whose
                                          lobby is not encrypted. ask: we go
                                          on encrypting, the host may ask the
                                          user once; required: OMEMO is not
                                          possible there, sends wait for the
                                          choice; "": settled (lobby_choice,
                                          or the chat's OMEMO switch)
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
                                          twice. Every device of a member's
                                          follows the node (since
                                          1.5.0-rc1, Follow), from when the
                                          service first says here that we are
                                          one; before, only the one that
                                          joined or created the room. With
                                          both lists empty: what changed is
                                          not known (we follow it from now
                                          on, or are back on a new connection
                                          and still a member): a host that
                                          has read `channels` reads it again

    Internal, for muc and chatlist:
        $client mux LearnInfo $jid $stanza  a disco#info answer of $jid (muc's
            room info): its #channel form's room and kind kept in the store
            (module state mux_channel), and its mode (mux_mode); a change of
            either is told as mux:<Channel> -jid J on the bus; a room that names another domain is not believed
        $client mux ChannelOf $jid          -> {room R kind K}, "" for none
        $client mux IsMuxRoom $room        -> 1 when $room is known as a MUX
            room handing out invite links
        $client mux GuestJoinOf $room      -> {token T} of an anonymous
            account's native join this process (kept for its rejoin), ""
        $client mux HoldsJoin $jid          -> 1 while $jid's room is asked,
            on a new connection, whether we are still a member: bookmarks
            joins it by itself only once the room has answered (AutojoinOne);
            1 too from our mux leave of the room to its answer
        $client mux JoinedRoom $room        -> {nick N occupant_id ID} of our
            native join this session, {} for none
        $client mux RoomOf $jid             -> the room a channel belongs to
        $client mux MustEncrypt $jid        -> 1 for a JID nothing with
            content goes to in the clear: a channel or a lobby kept as
            encrypted (its mode, ModeOf), also when its record went or now
            says otherwise, and an address that is pending
        $client mux ModePending $jid        -> 1 for an address on a MUX
            service, a room's or a channel's, that has not said its mode
            (since 1.5.0-rc1). Asked as room?join wherever $jid is known
            to be a room: a bare JID counts only where something here knows
            it as one, a gateway's people sharing its rooms' domain. It ends with, on the bus,
            mux:<ModeSettled> -jid J -encryption E (EncryptionOf's word; ""
            when the service turned out to be no MUX one). Also 1 for a
            room on any service that has never said what it is on this
            device (Unheard, RoomHeard)
        $client mux Unwritable $jid         -> 1 for a lobby that names an
            encryption not known here (since 1.5.0-rc1): nothing with
            content is sent there, encrypted or not
        $client mux SealedByOmemo $jid      -> MustEncrypt without Megolm's
            channels (since 1.5.0-beta1)
        $client mux IsOmemoChannel $jid     -> 1 for a known channel with no
            requirements, and for an encrypted lobby: an OMEMO channel
            (omemo keeps it encrypted, no switch; since the OM round,
            2026-11-28)
        $client mux IsClearChannel $jid     -> 1 for a known channel, not the
            lobby, kept as clear (https://ns.another.im/mux/clear/0): an
            ordinary XEP-0045 room, OMEMO and Megolm off in it
        $client mux EncryptionOf $jid       -> none, omemo or megolm, as
            kept; since 1.5.0-rc1 unknown (ModePending) and unsupported
            (Unwritable); "" for a JID on no MUX service
        $client mux LobbyChoice $jid        -> "", ask or required
            (<LobbyChoice>); MustEncrypt is 1 while it is required
        $client mux VoiceSealed $jid        -> 1 for a voice channel that
            carried the clear mark: never without frame encryption
        $client mux IsMegolmChannel $jid    -> 1 for a known channel, not the
            lobby, whose requirements name https://ns.another.im/megolm/0
            (since 1.3.0-rc8): a Megolm chat (the matrix module's), joined on
            its XEP-0045 face (NoMucFace is 0 for it)
        $client mux MegolmRotation $jid     -> {ms MS msgs N}, its room key's
            rotation periods (the item's <megolm/>), "" for another chat
        $client mux Unlisted $jid           -> 1 for a channel JID not known
            yet of a room whose channels, asked at our native join, are
            still to be answered (muxvoice Handles)
        $client mux KeepChannel $jid $ch    -> a channel's {room R kind K}
            kept (muxvoice, from a voice channel's disco#info)
        $client mux JoinByLink ROOM TOKEN NICK COMMAND ONERROR
                                             muc join_by_link for a known MUX
            room: the native join with the token, then muc join of the lobby
            without a password, so the token stays out of the bookmark

    Client-supplied identity is never taken: a reply is matched by the iq
    module to the entity asked, a space notification only from the room
    JID we joined, a presence's <permissions/> only from a channel whose
    room is known (and of the same domain) and only on our own presence.
    Advertised: https://ns.another.im/mux/clear/0 alone (a client joins MUX
    rooms, it serves none).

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
    ::tacky::mux::encryption REQUIRES ?KIND? -> none, megolm or omemo: what
                                           a channel says its messages are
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
    # A feed channel's bookmark (MUX's own, renamed from urn:xmpp:
    # pubsub-node-bookmark:0 in 1.3.5: no own name in the XSF's space).
    variable NS_NODE_BOOKMARK https://ns.another.im/mux/pubsub-node-bookmark/0
    variable NS_HATS urn:xmpp:hats:0
    variable NS_INFO http://jabber.org/protocol/disco#info
    variable NS_DATA jabber:x:data
    # An MLS text channel's requirement (https://ns.another.im/mls/1, 1.3
    # betas only: MLS is not in 1.3): refused in -requires (OffRequirements).
    variable NS_MLS https://ns.another.im/mls/1
    # A Megolm channel's (mux-megolm/0, 1.3 betas only; removed in 1.3.0,
    # megolm/0 replaces it): refused in -requires (OffRequirements).
    variable NS_MM https://ns.another.im/mux-megolm/0
    # Megolm as a channel mode (since 1.3.0-rc8, docs/protocol/megolm-0.md
    # §5.2): a channel whose <requires/> names it is a XEP-0045 room whose
    # members speak Megolm (the matrix module's); its item's <megolm/>
    # carries the room key's rotation periods.
    variable NS_MG https://ns.another.im/megolm/0
    # The clear channel's mark (since 1.5.0-beta1, mux-0 §6.3): a text
    # channel whose <requires/> names it, and nothing else, is not
    # end-to-end encrypted: a XEP-0045 room as the lobby is. A mode, not a
    # gate; fixed when the channel is made.
    variable NS_CLEAR https://ns.another.im/mux/clear/0
}

# What a channel of KIND requiring REQUIRES says its messages are:
# `none` (in the clear), `megolm` or `omemo`. Encrypted unless it says
# otherwise without a doubt: the clear mark counts on a text channel
# alone, and alone among the requirements (beside Megolm's, MLS's or one
# this client does not know, which may be an encryption mode, it is
# contradictory). What is claimed: the channel's mode as kept is
# `$client mux EncryptionOf`.
proc ::tacky::mux::encryption {requires {kind text}} {
    variable NS_MG
    variable NS_CLEAR
    if {$NS_MG in $requires} { return megolm }
    if {$kind eq "text" && [lsort -unique $requires] eq [list $NS_CLEAR]} { return none }
    return omemo
}

# What a lobby's `encryption` VALUES (its #channel form's field, the space
# item's attribute, <created/>'s and <joined/>'s, mux-0 §6.4) say: `none`
# for nothing or none, `omemo`, else `unsupported`: a word this client does
# not know is an encryption it does not know.
proc ::tacky::mux::lobby_encryption {values} {
    set v [lsort -unique [lmap w $values { if {$w eq ""} continue; set w }]]
    if {$v in {{} none}} { return none }
    if {$v eq "omemo"} { return omemo }
    return unsupported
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
    if {[::tacky::xmpp::isint $v]} { return [expr {$v}] }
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
        set c [Item $item $domain $room]
        if {$c ne ""} { lappend out $c }
    }
    set sorted [lsort -integer -index 1 [lmap c $out { list $c [dict get $c position] }]]
    # lsort is a merge sort: equal positions keep the node's order.
    lmap p $sorted { lindex $p 0 }
}

proc ::tacky::mux::Item {item domain room} {
    variable NS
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
    set said [dict getdef $ea kind [expr {$feed ne "" ? "feed" : "text"}]]
    set kind [expr {$said in {text voice feed} ? $said : "text"}]
    set ba [dict get $bm attrs]
    # What a client needs to join it (since 1.3.0-rc1, mux-0 7.1): the
    # feature vars of its <requires/>, beside <channel/> or inside it.
    set requires {}
    foreach r [concat [xsearch $bm extensions requires -ns $NS] [xsearch $bm extensions channel requires -ns $NS]] {
        foreach v [xsearch $r feature -gather @var] {
            if {$v ne "" && $v ni $requires} { lappend requires $v }
        }
    }
    # The clear mark on a kind we do not know is no text channel's.
    if {$said ne $kind} { set requires [WithoutClear $requires] }
    set out [dict create jid $jid name [dict getdef $ba name ""] kind $kind \
        encryption [expr {$jid eq $room ? [lobby_encryption [list [dict getdef $ea encryption ""]]] : [encryption $requires $kind]}] \
        position [Int [dict getdef $ea position 0]] category [dict getdef $ea category ""] \
        requires $requires \
        autojoin [Bool [dict getdef $ba autojoin 0]] \
        node [if {$feed ne ""} {dict getdef $ba node ""}]]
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

proc ::tacky::mux::WithoutClear {requires} {
    variable NS_CLEAR
    lmap v $requires { if {$v eq $NS_CLEAR} continue; set v }
}

# A rotation period V (a positive integer), else DEF.
proc ::tacky::mux::Period {v def} {
    if {[::tacky::xmpp::isint $v] && $v > 0} { return [expr {$v}] }
    return $def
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
            hat [if {$origin eq "default"} {dict getdef $a hat ""}]]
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

# URIS without the empty ones and repeats, in order.
proc ::tacky::mux::Uris {uris} {
    set out {}
    foreach u $uris {
        set u [string trim $u]
        if {$u ne "" && $u ni $out} { lappend out $u }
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
        hats [Uris [if {$inv ne ""} { xsearch $inv hat -gather @uri }]] \
        {*}[expr {[dict exists $ta counter] ? [list uses_left [Int [dict get $ta counter]]] : ""}]
}

proc ::tacky::mux::room_info {jid stanza} {
    variable NS
    variable NS_INFO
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
        dict set out channel [dict create kind [One $c kind text] room [One $c room] \
            privacy [One $c privacy] position [Int [One $c position]] \
            category [One $c category] \
            requires $requires encryption [expr {$isRoom || [catch {jid norm [One $c room]} r] == 0 && $r eq $jid
                ? [lobby_encryption [dict getdef $c encryption {}]]
                : [encryption $requires [One $c kind text]]}]]
    }
    return $out
}

tacky::type tacky_mux {
    option -client -readonly yes
    variable client

    typevariable NS https://ns.another.im/mux/0
    # Channels kept of one room, at most (LearnItem).
    typevariable LISTED_MAX 500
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
    # Rooms whose channel list, asked at our native join (ListJoined), is
    # not answered yet: room -> the join's number.
    variable Listing {}
    # An anonymous account's native joins this process (since
    # 1.3.0-rc1): room -> the token it joined with ("" for none), kept in
    # memory only, so that a guest the server gave a new JID after a lost
    # session joins again as it first did (muc.tcl LeaveStale; a
    # members-only room entered by link lets it back in).
    variable GuestJoins {}
    # channel JID -> {room R kind K}, as learnt (ChannelOf); "" when known
    # to be none.
    variable Channels -array {}
    # channel JID -> its mode as kept (since 1.5.0-beta1, ModeOf): clear,
    # encrypted or sealed; "" for none. Module state mux_mode, never
    # removed but with the account.
    variable Mode -array {}
    # The channels whose mode the store did not take: written again at the
    # next look at it (ModeOf), their record not deleted before.
    variable Unstored -array {}
    # channel JID -> the claim last told in a <ModeConflict>.
    variable ConflictTold {}
    # Lobby -> its question as kept (ChoiceKept), and the state last told.
    variable Choice -array {}
    variable ChoiceTold -array {}
    # Rooms whose subscription is still to be set once from the chat's own
    # notification level (WantLevel): room -> 1, or "" once the store has
    # been read; and those being asked on this stream.
    variable LevelWanted ""
    variable LevelAsked {}
    # The domains known as MUX services: domain -> 1, or 0 for one that
    # turned out to be none any more (OnMuxDomain). Read from the store once
    # (module state mux_domain since 1.5.0-rc1, and the domains of the
    # channels, modes and memberships kept); written by NoteDomain.
    variable MuxDomains {}
    variable MuxDomainsRead 0
    # Domains whose disco#info is asked on this stream because a room there
    # described itself as no MUX one (AskDomain): domain -> the rooms to be
    # told; "" once the domain answered.
    variable DomainAsked {}
    # Addresses of a MUX service that may be a channel of a room that ended,
    # or a room of their own (DropRoom): JID -> 1 while it is asked.
    variable Unsure {}
    # room -> its #room form's summary as last read (RoomChanged).
    variable RoomForms {}
    # room or channel -> the permissions version last told.
    variable PermVersion {}
    # Our room creates whose answer is still out, per service domain
    # (since 1.3.0-rc7): domain -> count. The service publishes the new
    # room's space node before it answers <created/>, so a headline from
    # a room of that service is its own traffic, not a stranger's
    # (ServiceTraffic).
    variable Creating {}
    # The rooms we are a member of, kept in the store (module state
    # mux_member, since 1.5.0): room -> member, or leaving once a mux leave
    # went out; "" for none. Read once each (MemberState).
    variable Members -array {}
    # Our own <leave/> or <destroy/> in flight: room -> the reason the lobby
    # gave meanwhile, "" for none yet. Its answer tells the end, unless a
    # Check told it first; then the room is no more in here.
    variable Ending {}
    # Rooms asked whether we are still a member (Check): room -> the
    # question's number; Held: the channels whose autojoin waits for it, or
    # for the answer to a leave of ours (LeaveOut).
    variable Checking {}
    variable Held {}
    # Rooms whose list the host was told to read on this session: here
    # (Settled), before a lock (KeptLists, KeptTaken until <Ready>).
    variable Settled {}
    variable KeptLists {}
    variable KeptTaken {}
    # What the lobby, or the room's headline (ToldEnd), said of an end of our
    # membership the service has not confirmed: room -> removed, banned,
    # destroyed or left (<Left>'s reason).
    variable Heard {}
    # Services that answered as MUX ones this process: domain -> 1
    # (IsMuxService).
    variable MuxServices {}
    # Whether this stream's bookmark list is in, and the rooms that ended
    # before it was, each with DropRoom's KEEP (OnBookmarks).
    variable BookmarksIn 0
    variable EndedEarly {}

    # The ways into a room that are not XEP-0045's (roomway.tcl).
    component roomway
    # Its rooms' own membership events (memberevents.tcl).
    component memberevents

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install memberevents using tacky_mux_memberevents $self.memberevents -client $client -mux $self
        install roomway using tacky_mux_roomway $self.roomway -client $client -mux $self
        catch {$client pubsub kind mux [mymethod OnSpaceEvent]}
        # We know clear channels: in our caps, so in the native <join/>'s
        # <c/>, for a service that tells sessions apart by it.
        catch {$client caps addFeature $::tacky::mux::NS_CLEAR}
        $client bus subscribe $self <Presence> [mymethod OnPresence]
        $client bus subscribe $self <Message> [mymethod OnMessage]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self muc:<OwnStanding> [mymethod OnOwnStanding]
        $client bus subscribe $self bookmarks:<Changed> [mymethod OnBookmarks]
        $client bus subscribe $self muc:<PrivacyChanged> [mymethod OnPrivacyChanged]
        $client bus subscribe $self omemo:<Enabled> [mymethod OnOmemoSwitched]
        $client bus subscribe $self omemo:<RoomHeard> [mymethod OnOmemoHeard]
        catch {[$client sync tier verified] watch mux-lobby/ [mymethod AnswerSynced]}
        # What the message module asks of a room's address (client/ask.tcl).
        $client ask answer mustSeal mux [mymethod MustEncrypt]
        $client ask answer modeKnown mux [mymethod ModeKnown]
        foreach {question method} {sealedWith AskSealedWith takesArchived AskTakesArchived knows ServiceTraffic
                roomServices roomServices partOf AskPartOf isRoom IsRoomHere ownOccupant OwnOccupantId
                ownNick OwnNickIn
                unjoinable AskUnjoinable takesFromOutside TakesFromOutside listsFromOutside IsOmemoChannel everClear IsClearChannel roomSeen AskRoomSeen holdsJoin HoldsJoin beingLeft HoldsLeft
                roomWay AskRoomWay tellsMembers AskRoomSeen marksGuests AskMarksGuests takesMention MentionCopy
                rowFields AskRowFields keepsNick OnMuxDomain mayBeOurs AskMayBeOurs
                sealsAsChannel SealedByOmemo vouchesItems SealedByOmemo modeUnsaid ModePending onlyUnheard OnlyUnheard
                sealedUnknown Unwritable lobbyChoice LobbyChoice} {
            $client ask answer $question mux [mymethod $method]
        }
        $client ask owns $::tacky::mux::NS mux [mymethod TakeElement]
        $client bus subscribe $self muc:roominfo [mymethod OnRoomInfoSaid]
        $client bus subscribe $self muc:<Heard> [mymethod OnOmemoHeard]
    }

    # A channel with no XEP-0045 face, and what of its requirements is missing.
    method AskUnjoinable {jid} {
        if {![$self NoMucFace $jid]} { return "" }
        join [list no_muc_face {*}[$self Missing $jid]] \n
    }
    # Any address may be a MUX room's: its look does not say, the verbs ask it.
    method AskRoomWay {jid} { return $roomway }
    # What a channel's row says of it, before its first message too, and for
    # one whose record went: the room it belongs to and its kind, by which a
    # host groups a room's channels under it, what a client needs to use it
    # (mux-0 7.1), as learnt, the heading its room lists it under, for a
    # workspace's category rules; whether it is encrypted, and what the user
    # is to choose where a clear lobby asks.
    method AskRowFields {chats online} {
        set out {}
        foreach chat $chats {
            if {![string match {*\?join} $chat]} continue
            set fields {}
            set c [$self ChannelOf [string range $chat 0 end-5]]
            if {$c ne ""} {
                dict set fields mux_room [dict get $c room]
                dict set fields mux_kind [dict get $c kind]
                dict set fields requires [dict getdef $c requires {}]
                dict set fields mux_category [dict getdef $c category ""]
            }
            if {![catch {$self EncryptionOf $chat} e] && $e ne ""} {
                dict set fields mux_encryption $e
                set choice [$self LobbyChoice $chat]
                if {$choice ne ""} { dict set fields mux_lobby_choice $choice }
            }
            if {$fields ne ""} { lappend out $chat $fields }
        }
        return $out
    }
    # An element of ours that another module met in a room's stanza.
    method TakeElement {node args} {
        if {[dict get $node tag] eq "event"} { return [$memberevents Notice $node {*}$args] }
    }
    method OnRoomInfoSaid {args} { $self LearnInfo [dict get $args -jid] [dict get $args -stanza] }
    # A guest's mark counts in a room or a channel of ours alone.
    method AskMarksGuests {jid} {
        expr {[$self IsMuxRoom $jid] || [$self IsOmemoChannel $jid] || [$self IsClearChannel $jid]}
    }
    method AskMayBeOurs {jid} { expr {[$self MemberRoomFor $jid] ne ""} }
    method AskRoomSeen {jid} { expr {[$self ChannelOf $jid] ne ""} }
    # InRoom's "may be" (-1) is a yes here, as its callers read it.
    method AskPartOf {room jid} { expr {[$self InRoom $room $jid] != 0} }
    method AskSealedWith {enc bare} { expr {$enc eq "matrix" && [$self IsMegolmChannel $bare]} }
    method AskTakesArchived {kind node {from ""} {quiet 0}} {
        expr {$kind eq "mention" && [$self ArchivedMention $from $node $quiet]}
    }
    # Our nick in a channel: the one we are in its room under.
    method OwnNickIn {roomJid} {
        if {[catch {dict get [$self ChannelOf $roomJid] room} room] || $room eq $roomJid} return
        set nick ""
        catch {set nick [dict getdef [$self JoinedRoom $room] nick ""]}
        if {$nick eq ""} { catch {set nick [$client muc my_nick -jid $room]} }
        return $nick
    }

    # Whether the address has said what it is, and the user what to do
    # where a clear lobby asks: what waited to hear may go.
    method ModeKnown {chat} {
        expr {![$self ModePending $chat] && [$self LobbyChoice $chat] ne "required"}
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub kind mux ""}
        catch {$client ask forget mux}
        catch {$roomway destroy}
        catch {$memberevents destroy}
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

    # A voice channel's options given in O (-voice_max, _video, _screen,
    # _stage, _e2ee; since 1.3.0, mux-voice-0 §3.1; _chat since 1.3.0-rc9,
    # §12) as #channelconfig
    # fields; those left empty are not sent. A voice channel's media is
    # always encrypted (since 1.5.0): -voice_e2ee none is an error.
    proc VoiceFields {o} {
        set out {}
        foreach {opt var bool} {-voice_max voice-max 0 -voice_video voice-video 1 -voice_screen voice-screen 1
                -voice_stage voice-stage 1 -voice_chat voice-chat 1 -voice_e2ee voice-e2ee 0} {
            set v [dict get $o $opt]
            if {$v eq ""} continue
            if {$opt eq "-voice_e2ee" && [string tolower [string trim $v]] eq "none"} {
                return -code error -errorcode {TACKY MUX MODE} \
                    "mux: a voice channel's media is always encrypted (-voice_e2ee none is gone since 1.5.0)"
            }
            if {$bool} { set v [BoolWord $v] }
            lappend out $var [list $v]
        }
        return $out
    }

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
        if {$NS ni $features} {
            if {[$self OnMuxDomain $jid]} { $self NoteDomain [jid domain $jid] 0 }
            return ""
        }
        $self NoteDomain [jid domain $jid]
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
            web [$O $v web] \
            encrypted_lobby [::tacky::mux::Bool [$O $v encrypted-lobby 0]] \
            create_by_presence [::tacky::mux::Bool [$O $v create-by-presence 0]]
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
        # The mode as kept, not as said.
        if {$info ne "" && [dict exists $info channel] && [set e [$self EncryptionOf $jid]] ne ""} {
            dict set info channel encryption $e
            if {$e ne "none"} {
                dict set info channel requires [::tacky::mux::WithoutClear [dict get $info channel requires]]
            }
        }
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
        set aff [if {$p ne ""} {dict get $p affiliation}]
        if {$aff in {none outcast}} { set aff "" }
        if {$aff ne ""} { $self NoteMember $jid }
        dict set info member [expr {$aff ne ""}]
        dict set info affiliation $aff
        dict set info hats [expr {$p eq "" ? {} : [dict get $p hats]}]
        if {$p ne ""} { $self TellPermissions $jid $jid $p 0 }
        $self Reply $command $info
    }

    # -- what a room's disco#info says (chat rows, RoomChanged) ----------------

    method LearnInfo {jid stanza} {
        if {[catch {jid norm [jid bare $jid]} jid]} return
        set info [::tacky::mux::room_info $jid $stanza]
        if {$info eq ""} {
            # A renamed channel's old JID names the new one (mux-0 §3).
            set to [xsearch $stanza error redirect -get body]
            if {[regexp {^xmpp:([^?;/]+)} $to -> new]} {
                $self Renamed $jid [::tacky::XmppUriPathJid $new]
            }
            return
        }
        set ch ""
        set said ""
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
                # What it requires (since 1.3.0-rc1): the gate of Supports.
                set req [dict getdef $c requires {}]
                if {[dict get $ch kind] ne [dict get $c kind]} {
                    set req [::tacky::mux::WithoutClear $req]
                } elseif {[dict get $ch kind] eq "voice"
                        && $::tacky::mux::NS_CLEAR in [dict get $info features]
                        && $::tacky::mux::NS_CLEAR ni $req} {
                    # The mark as a feature alone, on a voice channel: as
                    # contradictory as in its requirements (Pin).
                    lappend req $::tacky::mux::NS_CLEAR
                }
                if {[llength $req]} { dict set ch requires $req }
                if {$room eq $jid} { set said [dict get $c encryption] }
            }
        }
        $self KeepChannel $jid $ch $said
        # What the room says it is, for a room muc did not ask itself
        # (after KeepChannel, which reads what the room was before).
        catch {$client muc LearnFeatures $jid $stanza}
        if {$ch eq "" && $NS ni [dict get $info features]} { $self AskDomain $jid }
        if {[dict get $info is_room] && $ch ne "" && [dict get $ch room] eq $jid} {
            set sum [dict filter $info key name description join_model invite_create channels]
            set before [dict getdef $RoomForms $jid ""]
            dict set RoomForms $jid $sum
            if {$before ne "" && $before ne $sum} {
                $client emit mux <RoomChanged> -acc [$client bare] -room $jid -gone 0
            }
        }
    }

    # CH, a channel's or a lobby's record as just learnt ("" for none), kept.
    # SAID: what a lobby said of its encryption (lobby_encryption), "" where
    # it was not asked.
    method KeepChannel {jid ch {said ""}} {
        # Every writer passes here, so none escapes the pin; and a record
        # that goes leaves its channel's mode behind.
        set pending [$self Unsaid $jid]
        set mode [$self ModeOf $jid]
        if {$ch eq ""} {
            # Not while the record is all the store has to say it by.
            if {![info exists Mode($jid)] || [info exists Unstored($jid)]} return
        } else {
            set ch [$self Pin $jid $ch $said]
            $self NoteDomain [jid domain $jid]
        }
        set same [expr {[$self ChannelOf $jid] eq $ch}]
        if {$same && [$self ModeOf $jid] eq $mode} return
        if {!$same} { $self StoreRecord $jid $ch }
        $client bus publish mux:<Channel> -jid $jid
        if {$pending && ![$self Unsaid $jid]} { $self Settled $jid }
        $self TellChoice $jid
        $self SetLevel $jid
    }

    # JID said its mode, or that it has none: what waited for it goes on.
    method Settled {jid} {
        dict unset Waited $jid
        $client bus publish mux:<ModeSettled> -jid $jid -encryption [$self EncryptionOf $jid]
    }

    # The room JID as its own service just named it, in its answer to our
    # create or join: its record (which its disco#info completes) and what
    # it said of its lobby's encryption.
    method LearnRoom {jid said} {
        set ch [$self ChannelOf $jid]
        if {$ch eq "" || [dict get $ch room] ne $jid} { set ch [dict create room $jid kind text] }
        $self KeepChannel $jid $ch $said
    }

    # room -> channel JID -> 1, the channels kept of each, read from the
    # store once it is asked for (ChannelsKept).
    variable Kept {}
    variable KeptRead 0

    method StoreRecord {jid ch} {
        $self NoteKept $jid ""
        if {$ch ne ""} { $self NoteKept $jid [dict get $ch room] }
        set Channels($jid) $ch
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$ch eq ""
                ? [::tacky::core::storage::op_module_delete $acct mux_channel [list $jid]]
                : [::tacky::core::storage::op_module_put_text $acct mux_channel [list $jid] $ch]}]]
        }
    }

    method ChannelOf {jid} {
        if {[catch {jid norm $jid} jid]} { return "" }
        if {[info exists Channels($jid)]} { return $Channels($jid) }
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] mux_channel [list $jid]]}
        if {[catch {dict get $v room}]} { set v "" }
        set Channels($jid) $v
        # Held to its mode before anyone reads it.
        if {$v ne ""} { $self ModeOf $jid }
        return $Channels($jid)
    }

    # -- a channel's mode (mux-0 §6.3, since 1.5.0-beta1) ------------------------
    #
    # A text channel is OMEMO's, Megolm's, or in the clear, as it was made.
    # The first mode learnt for a channel's JID is kept (module state
    # mux_mode, a row of its own that outlives the channel's record): one
    # known as encrypted is never written to in the clear, whatever its
    # item, its disco#info or a new channel under the same JID says later,
    # and one known as clear that turns encrypted is encrypted from then
    # on. The host hears of either (<ModeConflict>). Only the channel's own
    # service is asked: its disco#info, its room's space node, the answer
    # to our own creation (LearnInfo, LearnItem, OnMade).
    #
    # A room's own address, its lobby, has a mode too (mux-0 §6.4, since
    # 1.5.0-rc1), in the same place: said by the `encryption` of its
    # disco#info, of its item in its space node, of <created/> and of
    # <joined/>. Known as clear, it may say omemo later and is encrypted
    # from then on, without a word to the host; known as encrypted, it never
    # goes back (<ModeConflict>). An address on a MUX service that has not
    # said its mode, room or channel, is pending (ModePending): nothing with
    # content goes there meanwhile.

    # clear; encrypted; sealed (encrypted, a voice channel that carried the
    # clear mark: VoiceSealed); unsupported (a lobby encrypted in a way this
    # client does not know: encrypted to a version before 1.5.0-rc1, as
    # any word it does not know); "" for a JID that has not said. A row that
    # cannot be read, or says nothing known, is encrypted.
    method ModeOf {jid} {
        if {[info exists Mode($jid)]} {
            if {[info exists Unstored($jid)]} { $self StoreMode $jid }
            return $Mode($jid)
        }
        if {[catch {[$client store] module_get_text [$client account_id] mux_mode [list $jid]} v]} {
            return encrypted
        }
        if {$v ni {"" clear encrypted sealed unsupported}} { set v encrypted }
        set Mode($jid) $v
        # A channel learnt before 1.5.0-beta1 has a record and no mode; one
        # that turned encrypted, its mode then not stored, a record that
        # says so.
        if {$v in {"" clear} && [set c [$self ChannelOf $jid]] ne "" && [dict get $c room] ne $jid} {
            # And the record as it is kept from here on.
            set kept [$self Pin $jid $c]
            if {$kept ne $c} { $self StoreRecord $jid $kept }
        }
        return $Mode($jid)
    }

    # What is to be kept of CH, a channel's record as just learnt: its mode
    # held to the first one, the clear mark dropped where that is not
    # clear. For a room's own JID (the lobby) by what it SAID, "" for
    # nothing (a record of before 1.5.0-rc1): PinLobby.
    method Pin {jid ch {said ""}} {
        if {[dict get $ch room] eq $jid} {
            $self PinLobby $jid $said
            return $ch
        }
        set clear $::tacky::mux::NS_CLEAR
        set req [dict getdef $ch requires {}]
        set mark [expr {$clear in $req}]
        set voice [expr {[dict get $ch kind] eq "voice"}]
        set was [$self ModeOf $jid]
        set claimed [expr {[::tacky::mux::encryption $req [dict get $ch kind]] eq "none" ? "clear" : "encrypted"}]
        set kept $was
        if {$kept eq ""} {
            # ModeOf took a record of before for us (Pin again), so this is
            # the first word on the channel; but a chat that was encrypted
            # before mux knew it for a channel stays so.
            set kept $claimed
            if {$claimed eq "clear" && [$self EncryptedBefore $jid]} { set kept encrypted }
        }
        set now [expr {$kept eq "clear" && $claimed eq "clear" ? "clear" : $kept eq "sealed" ? "sealed"
            : $kept eq "unsupported" && $claimed eq "clear" ? "unsupported" : "encrypted"}]
        # No voice channel goes without media encryption: one that carries
        # the mark, or was a clear channel, is held to that (muxvoice).
        if {$voice && ($mark || $was eq "clear")} {
            set now sealed
            if {$mark} { set claimed clear }
            if {$was eq ""} { set kept encrypted }
        }
        if {$now ne $was} {
            set Mode($jid) $now
            $self StoreMode $jid
        }
        $self Conflict [dict get $ch room] $jid [expr {$kept eq "clear" ? "clear" : "encrypted"}] $claimed
        if {$now eq "sealed" && $was ne "sealed"} { $client bus publish mux:<VoiceSealed> -jid $jid }
        if {$now ne "clear" && $mark} {
            set req [::tacky::mux::WithoutClear $req]
            if {[llength $req]} { dict set ch requires $req } else { dict unset ch requires }
        }
        return $ch
    }

    # The lobby JID's mode by what it SAID now: the first word is kept, a
    # clear one may turn encrypted, an encrypted one never clear.
    method PinLobby {jid said} {
        if {$said eq ""} return
        set was [$self ModeOf $jid]
        set claimed [dict get {none clear omemo encrypted unsupported unsupported} $said]
        # What was encrypted in a way not known here, and says omemo now, is
        # that; OMEMO's own is not given up for an unknown word.
        if {$was in {"" clear} || ($was eq "unsupported" && $claimed eq "encrypted")} {
            set now $claimed
        } else {
            set now $was
        }
        if {$now ne $was} {
            set Mode($jid) $now
            $self StoreMode $jid
        }
        # Not known as a MUX room before.
        if {$was eq "" && [$self ChannelOf $jid] eq ""} {
            if {$now eq "clear"} { $self NoteChoice $jid }
            $self WantLevel $jid
        }
        $self Conflict $jid $jid [expr {$now eq "clear" ? "clear" : "encrypted"}] \
            [expr {$claimed eq "clear" ? "clear" : "encrypted"}]
    }

    # JID, known as KEPT, claims CLAIMED (clear or encrypted): the host is
    # told of a contradiction once.
    method Conflict {room jid kept claimed} {
        if {$kept eq $claimed} {
            dict unset ConflictTold $jid
            return
        }
        if {[dict getdef $ConflictTold $jid ""] eq $claimed} return
        dict set ConflictTold $jid $claimed
        jlog warn "mux: $jid says it is $claimed, and was known as $kept: taken as encrypted"
        $client emit mux <ModeConflict> -acc [$client bare] -room $room \
            -channel $jid -kept $kept -claimed $claimed
    }

    # JID's mode into the store; one it does not take is tried again.
    method StoreMode {jid} {
        if {[catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] mux_mode [list $jid] $Mode($jid)]]
        } err]} {
            if {![info exists Unstored($jid)]} {
                jlog error "mux: $jid: its mode ($Mode($jid)) was not stored, tried again later: $err"
            }
            set Unstored($jid) 1
            return
        }
        unset -nocomplain Unstored($jid)
    }

    # The channel JID is NEW now, as its own service says: one known as
    # encrypted stays so under its new address.
    method Renamed {jid new} {
        if {[catch {jid norm $new} new] || ![jid valid $new] || $new eq $jid || [jid username $new] eq ""
                || [jid domain $new] ne [jid domain $jid] || [$self ModeOf $jid] ni {encrypted sealed unsupported}} return
        set known [$self ChannelOf $new]
        if {$known ne "" && [dict get $known room] eq $new} return
        set old [$self ChannelOf $jid]
        set room [if {$known ne ""} {dict get $known room} elseif {$old ne ""} {dict get $old room}]
        if {$room in [list "" $new]} { set room $jid }
        # As if the channel had said so: Pin keeps it, and tells the host
        # where NEW was clear.
        $self Pin $new [expr {[$self ModeOf $jid] eq "sealed"
            ? [dict create room $room kind voice requires [list $::tacky::mux::NS_CLEAR]]
            : [dict create room $room kind text]}]
        # Its record as Pin has it now (the clear mark gone).
        if {$known ne ""} { $self KeepChannel $new $known }
    }

    # Whether the chat of JID, not known as a channel yet, was an encrypted
    # one: OMEMO switched on by the user, a message that went or came
    # encrypted, or a Megolm chat. One still waiting to go out, or that
    # failed, says nothing.
    method EncryptedBefore {jid} {
        if {![catch {$client omemo ExplicitChoice $jid} v] && $v eq "1"} { return 1 }
        if {![catch {$client matrix IsMegolm $jid?join} v] && $v} { return 1 }
        # What omemo remembers of the room, which outlives its history: a
        # room we wrote in under OMEMO is not made a clear channel by its
        # service once the rows are gone.
        if {![catch {$client omemo WasEncrypted $jid} v] && $v} { return 1 }
        # A store that cannot say is no word that it never was.
        if {[catch {$client message messagestore wasEncrypted $jid?join} v]} { return 1 }
        return $v
    }

    # A chat's JID (room?join too) as this module keys it, "" for none.
    proc Keyed {jid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $jid ""]]} jid]} { return "" }
        return $jid
    }

    # Whether nothing may go to JID's chat in the clear: a channel or a
    # lobby kept as encrypted, whatever is known of it now, an address on a
    # MUX service that has not said what it is (ModePending), or a lobby
    # whose user has to choose first (LobbyChoice).
    method MustEncrypt {chat} {
        set jid [Keyed $chat]
        if {$jid eq "" || [jid username $jid] eq ""} { return 0 }
        set mode [$self ModeOf $jid]
        if {$mode eq "clear"} {
            return [expr {[$self LobbyChoice $jid] eq "required" || [$self ModePending $chat]}]
        }
        if {$mode ne ""} { return 1 }
        $self ModePending $chat
    }

    # Whether JID is a room's or a channel's address on a MUX service whose
    # mode is not known yet: which of the two, only its own service tells (a
    # dot in it says nothing, mux-0 §3). It ends with mux:<ModeSettled> -jid J
    # -encryption E (EncryptionOf; "" where the service turned out to be no
    # MUX one). A gateway's domain can hold rooms and people both: a bare JID
    # is taken for a room's only where something here says that it is one;
    # room?join says so itself.
    method ModePending {jid} {
        set room [string match {*\?join} $jid]
        set jid [Keyed $jid]
        expr {([$self Unsaid $jid] || [$self ListedOnly $jid] || [$self Restated $jid]) && ($room || [$self IsRoomHere $jid])}
    }

    # An address kept as a clear channel that has never said so itself: its
    # mode is from its room's listing or another's word alone (LearnItem),
    # and whoever fills a room's node could name any address of the service
    # a clear channel of that room. It is pending like a room never heard
    # (Unheard) until its own disco#info has said what it is; an encrypted
    # channel needs no such care, nothing goes there in the clear.
    method ListedOnly {jid} {
        if {$jid eq "" || [$self ModeOf $jid] ne "clear"} { return 0 }
        set ch [$self ChannelOf $jid]
        expr {$ch ne "" && [dict get $ch room] ne $jid && [$self Unheard $jid]
            && ([catch {$client muc PrivacyOf $jid} p] || ![dict get $p known])}
    }

    # A lobby in the clear goes by the room's privacy, as any room does, and
    # that may be changing (muc Restating; since 1.5.0-rc2).
    method Restated {jid} {
        expr {$jid ne "" && [$self ModeOf $jid] eq "clear" && ![$self IsClearChannel $jid]
            && ![catch {$client muc Restating $jid} r] && $r && [$self Unheard $jid]}
    }

    method Unsaid {jid} {
        expr {$jid ne "" && [jid username $jid] ne "" && [$self ModeOf $jid] eq ""
            && ([$self OnMuxDomain $jid] || [$self Unheard $jid])}
    }

    # A room that has never said what it is on this device, on a service not
    # known as a MUX one (since 1.5.0-rc1): a fresh device knows a room by
    # its bookmark alone, and the room may be an encrypted lobby, a private
    # room where OMEMO is on by default, or a public one. Pending like an
    # address of a MUX service that has not said, and for the same reason:
    # what is written before the room's first disco#info would go, and its
    # files go up, in the clear. It ends when the room says what it is, when
    # it refuses to while it has us (muc Heard), or when the user has
    # chosen for the chat, whose switch comes before any rule here (omemo
    # RoomUnheard); RoomHeard tells. An error asking is no "yes": the room
    # is then judged as it was before.
    method Unheard {jid} {
        if {[catch {$client omemo RoomUnheard $jid} u] || !$u} { return 0 }
        dict set Waited $jid 1
        return 1
    }
    # The addresses Unheard answered 1 for, until RoomHeard has told of
    # each: mux:<ModeSettled> comes once, and only where something waited.
    variable Waited {}

    # Pending for that alone: no mode kept, on no MUX service.
    method OnlyUnheard {jid} {
        set jid [Keyed $jid]
        expr {$jid ne "" && [jid username $jid] ne "" && [$self ModeOf $jid] eq ""
            && ![$self OnMuxDomain $jid] && [$self Unheard $jid]}
    }

    # What says what JID is changed (muc:<Heard>, omemo): where it is not
    # pending any more, what waited for it goes on. Told again for a room
    # that was not pending costs a look at the rows that wait, no more.
    method OnOmemoHeard {args} { $self RoomHeard [dict get $args -jid] }
    method RoomHeard {jid} {
        set jid [Keyed $jid]
        if {$jid eq "" || ![dict exists $Waited $jid] || [$self ModePending $jid?join]} return
        $client bus publish mux:<Channel> -jid $jid
        $self Settled $jid
    }

    # Learnt as a MUX room, a room of ours, one muc is in or remembers,
    # bookmarked, or followed over MUC/Sub.
    method IsRoomHere {jid} {
        if {[$self ChannelOf $jid] ne "" || [$self MemberState $jid] ne ""} { return 1 }
        foreach ask {{muc IsKnown} {muc Subscribed}} {
            if {![catch {$client {*}$ask $jid} is] && $is} { return 1 }
        }
        if {![catch {$client bookmarks Row $jid} row] && $row ne ""} { return 1 }
        expr {![catch {$client muc PrivacyOf $jid} p] && [dict get $p known]}
    }

    # A lobby encrypted in a way this client does not know: nothing with
    # content is written there, in OMEMO neither.
    method Unwritable {jid} {
        set jid [Keyed $jid]
        expr {$jid ne "" && [$self ModeOf $jid] eq "unsupported"}
    }

    # -- an unencrypted lobby we encrypted in (mux-0 §6.4 rule 4) -----------------
    #
    # A room this device knew as a plain MUC one and used OMEMO in answers as
    # a MUX room whose lobby is in the clear (some there encrypt, some do
    # not): we go on encrypting, and the host may ask the user once. Kept in
    # module state mux_lobby_choice: ask, until it was answered; encrypt (also
    # when dismissed) or clear.

    # What the host is to ask of JID: "" for nothing; ask; required: OMEMO is
    # not possible there any more, and what has content waits until the user
    # has chosen (MustEncrypt).
    method LobbyChoice {jid} {
        set jid [Keyed $jid]
        if {$jid eq "" || [set kept [$self ChoiceKept $jid]] ni {ask encrypt} || [$self ModeOf $jid] ne "clear"
                || ![catch {$client omemo ExplicitChoice $jid} v] && $v eq "0"} { return "" }
        if {[catch {$client omemo RoomReasons $jid} reasons]} { set reasons {} }
        if {[llength $reasons] && "unknown" ni $reasons} { return required }
        return [expr {$kept eq "ask" ? "ask" : ""}]
    }

    method ChoiceKept {jid} {
        if {![info exists Choice($jid)]} {
            set v ""
            catch {set v [[$client store] module_get_text [$client account_id] mux_lobby_choice $jid]}
            set Choice($jid) $v
            set ChoiceTold($jid) [expr {$v eq "ask" ? "ask" : ""}]
        }
        return $Choice($jid)
    }

    method KeepChoice {jid v} {
        if {[$self ChoiceKept $jid] eq $v} return
        set Choice($jid) $v
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] mux_lobby_choice $jid $v]]
    }

    # The lobby JID said for the first time that it is in the clear: a plain
    # MUC room until now, and one we encrypted in?
    method NoteChoice {jid} {
        if {[$self ChoiceKept $jid] ne "" || [$self IsGuest]} return
        # Answered on another device of ours before this one learnt of the
        # change (AnswerSynced). "Write unencrypted" is the switch, below.
        if {![catch {[$client sync tier verified] own_get mux-lobby/$jid} e] && $e ne "" && ![dict get $e del]} {
            $self KeepChoice $jid encrypt
            return
        }
        # Where OMEMO was off or already impossible, nothing is given up.
        if {[catch {$client omemo ExplicitChoice $jid} v] || $v eq "0"} return
        if {[catch {$client muc RoomReasons $jid 1} reasons] || [llength $reasons]} return
        if {$v ne "1"} {
            if {![catch {$client message messagestore wasEncrypted $jid?join} was] && !$was} return
        }
        $self KeepChoice $jid ask
    }

    # "Keep encrypting", said on another device of ours: an entry
    # mux-lobby/<room> of the sync store's verified tier. The OMEMO switch it
    # sets too cannot say it: it may have been on for years. "Write
    # unencrypted" is told by the switch going off, and a dismissal by
    # nothing: each device may ask then.
    method AnswerSynced {key entry remote} {
        set jid [string range $key [string length mux-lobby/] end]
        if {!$remote || [dict get $entry del] || ![jid valid $jid] || [$self ChoiceKept $jid] ne "ask"} return
        $self KeepChoice $jid encrypt
        $self TellChoice $jid
    }

    # The host hears of a change of LobbyChoice, and the chat's row with it.
    method TellChoice {jid} {
        if {[$self ChoiceKept $jid] eq ""} return
        set state [$self LobbyChoice $jid]
        if {$state eq $ChoiceTold($jid)} return
        set ChoiceTold($jid) $state
        $client bus publish mux:<Channel> -jid $jid
        $client emit mux <LobbyChoice> -acc [$client bare] -room $jid -state $state
    }

    method OnPrivacyChanged {args} { $self TellChoice [jid norm [dict get $args -jid]] }

    # The user's switch of the chat's encryption answers the question too.
    method OnOmemoSwitched {args} {
        set jid [Keyed [dict get $args -jid]]
        if {$jid eq "" || [$self ChoiceKept $jid] eq "" || [catch {$client omemo ExplicitChoice $jid} v]} return
        if {$v ne ""} { $self KeepChoice $jid [expr {$v eq "1" ? "encrypt" : "clear"}] }
        $self TellChoice $jid
    }

    # The user's answer: encrypt and clear set the chat's OMEMO switch;
    # dismiss goes on encrypting. Answers what is left to ask (LobbyChoice).
    method lobby_choice {args} {
        set o [$self Opts lobby_choice {} $args]
        set room [Bare lobby_choice room [dict get $o -room]]
        set choice [dict get $o -choice]
        if {$choice ni {encrypt clear dismiss}} { error "mux lobby_choice: -choice is encrypt, clear or dismiss" }
        if {[$self ChoiceKept $room] eq ""} { error "mux lobby_choice: there is nothing to choose in $room" }
        # Where OMEMO is not possible it cannot be switched on: the question
        # stays, and what is written waits. To be switched off, the room must
        # not be held to it any more.
        if {$choice eq "encrypt" && [$self LobbyChoice $room] ne "required"} {
            $client omemo set_enabled -jid $room?join -value 1
        }
        $self KeepChoice $room [expr {$choice eq "clear" ? "clear" : "encrypt"}]
        if {$choice eq "clear"} { $client omemo set_enabled -jid $room?join -value 0 }
        if {$choice eq "encrypt"} {
            if {[catch {[$client sync tier verified] own_set mux-lobby/$room {{"choice":"encrypt"}}} err]} {
                jlog inform "mux: the answer for $room stays on this device, not synced: $err"
            }
        }
        $self TellChoice $room
        $self Reply [dict get $o -command] [$self LobbyChoice $room]
    }

    # MustEncrypt less Megolm's channels: those omemo keeps encrypted.
    method SealedByOmemo {jid} {
        expr {[$self MustEncrypt $jid] && ![$self IsMegolmChannel $jid]}
    }

    # A channel of a room, known and kept as clear: an ordinary XEP-0045
    # room, never encrypted into.
    method IsClearChannel {jid} {
        set jid [Keyed $jid]
        if {$jid eq "" || [set c [$self ChannelOf $jid]] eq "" || [dict get $c room] eq $jid} { return 0 }
        expr {[$self ModeOf $jid] eq "clear"}
    }

    # A voice channel that carried the clear mark: never without frame
    # encryption (muxvoice), whatever the user allows.
    method VoiceSealed {jid} {
        set jid [Keyed $jid]
        expr {$jid ne "" && [$self ModeOf $jid] eq "sealed"}
    }

    # none (a lobby or a channel in the clear, also one whose record went),
    # omemo or megolm, as kept; unsupported (Unwritable); unknown while
    # JID has not said (ModePending); "" for a JID on no MUX service.
    method EncryptionOf {chat} {
        set jid [Keyed $chat]
        if {$jid eq ""} { return "" }
        switch -- [$self ModeOf $jid] {
            clear { return none }
            unsupported { return unsupported }
            "" { return [expr {[$self OnMuxDomain $jid] && [$self ModePending $chat] ? "unknown" : ""}] }
        }
        return [expr {[$self IsMegolmChannel $jid] ? "megolm" : "omemo"}]
    }

    # Whether JID's domain is a MUX service, as learnt now or before.
    method OnMuxDomain {jid} {
        if {!$MuxDomainsRead} {
            # The modes too: a restored store has them and no records.
            if {![catch {
                set store [$client store]; set acct [$client account_id]
                list [concat [$store module_prefix $acct mux_channel] [$store module_prefix $acct mux_mode] \
                    [$store module_prefix $acct mux_member]] [$store module_prefix $acct mux_domain]
            } rows]} {
                set MuxDomainsRead 1
                set known {}
                foreach {k v} [lindex $rows 0] { catch {dict set known [jid domain [lindex $k 0]] 1} }
                foreach {d v} [lindex $rows 1] { dict set known $d [expr {$v ne "0"}] }
                set MuxDomains [dict merge $known $MuxDomains]
            }
        }
        dict getdef $MuxDomains [jid domain $jid] 0
    }

    # DOMAIN is a MUX service (ON 0: it is none any more), kept: a room there
    # that has not said its mode takes nothing in the clear, at the next
    # start too.
    method NoteDomain {domain {on 1}} {
        if {$domain eq "" || [$self OnMuxDomain $domain] == $on} return
        dict set MuxDomains $domain $on
        if {!$on} { dict unset MuxServices $domain }
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] mux_domain $domain $on]]
        }
    }

    # JID, on a domain known as a MUX service, answered as a room that is
    # none of MUX: one its maker has not finished (mux-0 §4.3), or the
    # domain is a plain MUC service now. The domain says which, asked once a
    # connection; it is not taken off for less than its own word.
    method AskDomain {jid} {
        if {![$self Unsaid $jid]} return
        set domain [jid domain $jid]
        if {[dict exists $DomainAsked $domain]} {
            if {[dict get $DomainAsked $domain] ne ""} { dict lappend DomainAsked $domain $jid }
            return
        }
        dict set DomainAsked $domain [list $jid]
        $client iq request -type get -to $domain -payload [j query -ns $NS_INFO] \
            -command [mymethod OnDomainInfo $domain]
    }

    method OnDomainInfo {domain stanza} {
        set rooms [lsort -unique [dict getdef $DomainAsked $domain {}]]
        dict set DomainAsked $domain ""
        $self ServiceOf $domain $stanza
        if {[$self OnMuxDomain $domain]} return
        jlog inform "mux: $domain is no MUX service any more"
        foreach jid $rooms {
            $client bus publish mux:<Channel> -jid $jid
            $self Settled $jid
        }
    }

    # The room a room's or channel's JID belongs to, as learnt; the JID
    # itself when unknown.
    method RoomOf {jid} {
        set c [$self ChannelOf $jid]
        if {$c eq ""} {string cat $jid} else {dict get $c room}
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
        set out [lmap f $req { if {$f in $have || $f eq $::tacky::mux::NS_CLEAR} continue; set f }]
        return $out
    }

    # Whether this client may use the channel $jid (its requirements met).
    method Supports {jid} { expr {![llength [$self Missing $jid]]} }

    # Whether $jid is a channel with requirements, which has no XEP-0045
    # face (mux-0 7.1): muc never joins one. Megolm (megolm/0, since
    # 1.3.0-rc8) and the clear mark (since 1.5.0-beta1) are channel modes
    # with their face, not such requirements.
    method NoMucFace {jid} {
        set c [$self ChannelOf $jid]
        if {$c eq ""} { return 0 }
        foreach v [dict getdef $c requires {}] {
            if {$v ni [list $::tacky::mux::NS_MG $::tacky::mux::NS_CLEAR]} { return 1 }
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
    # (ChannelOf: its disco#info, the room's space node), or the room's own
    # JID when its lobby is encrypted (mux-0 §6.4), with no
    # requirements (an MLS or Megolm channel of a service not yet
    # migrated has no XEP-0045 face; a clear channel requires the clear
    # mark). Its chat is always encrypted (omemo IsRoomEnabled): no switch,
    # and never a send in the clear. SealedByOmemo is what omemo asks: this
    # one and every other JID that must not go in the clear.
    method IsOmemoChannel {jid} {
        if {[catch {jid norm [jid bare [regsub {\?join$} $jid ""]]} jid]} { return 0 }
        set c [$self ChannelOf $jid]
        if {$c eq ""} { return 0 }
        if {[dict get $c room] eq $jid} { return [expr {[$self ModeOf $jid] eq "encrypted"}] }
        expr {![llength [dict getdef $c requires {}]]}
    }

    # Whether $jid is a MUX room, or a channel of one, that takes our line
    # with no session of ours in it: we are a member of the room, as kept
    # (MemberState; NoteMember marks it on the service's word alone). Anyone
    # else's it refuses not-acceptable (the room host's rule: owner, admin
    # and member may post from outside). muc.tcl holds nothing for such a room.
    method TakesFromOutside {jid} {
        if {[$self IsGuest] || [catch {jid norm [jid bare $jid]} jid]} { return 0 }
        set c [$self ChannelOf $jid]
        expr {$c ne "" && [$self MemberState [dict get $c room]] eq "member"}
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
        # groupcall to route its verbs (muxvoice Handles). Another room's
        # channel, or another room, listed here is left out (LearnItem).
        # Each with its mode as kept, not as said.
        set items [lmap c $items {
            if {![$self LearnItem $room $c]} continue
            set e [$self EncryptionOf [dict get $c jid]]
            dict set c encryption $e
            if {$e ne "none"} { dict set c requires [::tacky::mux::WithoutClear [dict get $c requires]] }
            set c
        }]
        $self Reply $command $items
    }

    # What one item of the room's space node says of a channel, kept
    # (ChannelOf): a voice channel's kind, a channel's requirements (since
    # 1.3.0-rc1) and its heading (since 1.3.0-rc4), for a channel known
    # already (its row, ChatEntry mux_category: a workspace's category
    # rules follow a channel moved to another heading) or one these make
    # worth keeping. A JID known as another room's channel, or as another
    # room, is not ROOM's to claim (its own disco#info names its room, and
    # a room's node is its owner's to fill): 0, nothing kept; else 1.
    method LearnItem {room c} {
        set jid [dict get $c jid]
        if {[$self Foreign $room $jid]} { return 0 }
        set keep [$self ChannelOf $jid]
        # A channel first heard of here, said to be in the clear, and not
        # one of ROOM's by its address (mux-0 §3): another room's owner may
        # say it. Its own disco#info tells.
        if {$keep eq "" && $jid ne $room && [dict get $c encryption] eq "none"
                && [string first "[jid username $room]." [jid username $jid]] != 0} {
            jlog inform "mux: $room lists $jid as a clear channel, and it is not $room's by its address: not taken"
            return 0
        }
        # So many of one room and no more: each is a record and a mode in
        # the store, and the room's service can name as many as it likes.
        if {$keep eq "" && $jid ne $room && [llength [$self ChannelsKept $room]] >= $LISTED_MAX} {
            jlog inform "mux: $room lists more than $LISTED_MAX channels: $jid not taken"
            return 0
        }
        # Every channel is kept (since the OM round, 2026-11-28): a text
        # channel known from the node is an OMEMO channel before its first
        # join (IsOmemoChannel), so nothing written to it before goes in the
        # clear.
        if {$keep eq ""} { set keep [dict create room $room kind [dict get $c kind]] }
        if {[dict get $c kind] eq "voice"} { dict set keep kind voice }
        if {[llength [dict get $c requires]]} {
            dict set keep requires [dict get $c requires]
        } else {
            # Requirements the service dropped (its MLS and Megolm channels
            # migrated to OMEMO ones) go here too.
            set keep [dict remove $keep requires]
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
        $self KeepChannel $jid $keep [expr {$jid eq $room ? [dict get $c encryption] : ""}]
        return 1
    }

    # The channels kept of ROOM, its own address not among them. Counted from
    # the store once, then by StoreRecord.
    method ChannelsKept {room} {
        if {!$KeptRead && ![catch {[$client store] module_prefix [$client account_id] mux_channel} rows]} {
            set KeptRead 1
            foreach {k v} $rows {
                set v [encoding convertfrom utf-8 $v]
                if {![catch {list [lindex $k 0] [dict get $v room]} c]} { $self NoteKept {*}$c }
            }
        }
        dict keys [dict getdef $Kept $room {}]
    }

    # JID is a channel kept of ROOM, "" for of none any more.
    method NoteKept {jid room} {
        if {$room eq $jid} return
        if {$room ne ""} { dict set Kept $room $jid 1; return }
        dict for {was jids} $Kept {
            if {[dict exists $jids $jid]} { dict unset Kept $was $jid }
        }
    }

    # The channel JID is gone (its room took it off its list, or we are out
    # of the room): its record and its mode go with it where it was never
    # more than a line of that list. One we joined, wrote in or have a
    # message or a word of the user's for keeps its mode, so that nobody
    # brings it back in the clear.
    method DropListed {jid} {
        if {[$self Used $jid]} return
        $self StoreRecord $jid ""
        unset -nocomplain Mode($jid) Unstored($jid)
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] mux_mode [list $jid]]]
        }
        $client bus publish mux:<Channel> -jid $jid
    }

    # Whether the channel JID is or was more to this account than a line in
    # its room's list. What cannot be asked says yes.
    method Used {jid} {
        if {[catch {
            expr {[$client bookmarks Row $jid] ne "" || [$client muc is_joined -jid $jid]
                || [dict exists [$client muc Occupancies] $jid]
                || [$client message messagestore hasChat $jid?join]
                || [$client message messagestore cleared $jid?join]
                || [[$client store] module_get [$client account_id] muxvoice pin:$jid] ne ""
                || [$client omemo ExplicitChoice $jid] ne "" || [$self EncryptedBefore $jid]}
        } used]} { return 1 }
        return $used
    }

    # 1 when JID is known as another room's than ROOM (a channel of it, or
    # that room itself).
    method Foreign {room jid} {
        set known [$self ChannelOf $jid]
        expr {$known ne "" && [dict get $known room] ne $room}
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
                            || [jid domain $id] ne [jid domain $room]
                            || [$self Foreign $room $id]} continue
                    switch -- [dict get $i tag] {
                        item {
                            lappend changed $id
                            # Its heading and kind as published (a channel
                            # moved to another heading: since 1.3.0-rc4).
                            set c [::tacky::mux::Item $i [jid domain $room] $room]
                            if {$c ne "" && [dict get $c jid] eq $id} {
                                $self LearnItem $room $c
                            }
                        }
                        retract {
                            lappend removed $id
                            if {[$self ChannelOf $id] ne "" && $id ne $room} { $self DropListed $id }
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
            -template "" -creation_token "" -rules_accepted "" -guests "" -encryption ""} $args]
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
        set enc [dict get $o -encryption]
        if {$enc ni {"" omemo none}} {
            return -code error -errorcode {TACKY MUX MODE} "mux create: -encryption is omemo or none"
        }
        if {$enc eq ""} {
            $self SendCreate $service $slug $values "" [dict get $o -command] [dict get $o -onerror]
            return
        }
        # A service without encrypted lobbies drops the field without a word:
        # it is asked for only where the policy, read now, offers it.
        $self Ask get $service [j query -ns $NS_INFO] \
            [mymethod OnCreatePolicy $service $slug $values $enc [dict get $o -command] [dict get $o -onerror]] \
            [dict get $o -onerror] "The service did not answer"
    }

    method OnCreatePolicy {service slug values enc command onerror stanza} {
        set s [$self ServiceOf $service $stanza]
        if {$s eq ""} { $self Refuse $onerror "$service is no MUX service"; return }
        if {[dict exists $s policy] && [dict get $s policy encrypted_lobby]} {
            lappend values encryption [list [expr {$enc eq "omemo" ? "encrypted" : "none"}]]
        } elseif {$enc eq "omemo"} {
            $self Refuse $onerror "This service makes no encrypted rooms"
            return
        }
        $self SendCreate $service $slug $values $enc $command $onerror
    }

    # The room made: with ENC asked for, one the service made otherwise is an
    # error, as a channel's (OnMadeInfo). It exists, and is what it says.
    method OnRoomMade {enc command onerror made} {
        set room [dict get $made room]
        set said [dict get $made encryption]
        set kept [$self EncryptionOf $room]
        if {$enc ne "" && ($said ne $enc || $kept ne $enc)} {
            $self Refuse $onerror "mode_mismatch\n$room\n[expr {$said eq $enc ? $kept : $said}]"
            return
        }
        $self Reply $command $made
    }

    method SendCreate {service slug values enc command onerror} {
        set form [Submit ${NS}#roomconfig $values]
        set payload [j create -ns $NS {*}[expr {$slug ne "" ? [list -room $slug] : ""}] {
            j #as-is $form
        }]
        set domain [jid domain $service]
        dict incr Creating $domain
        $self Ask set $service $payload \
            [mymethod CreateEnded $domain [mymethod OnCreated $service "" [mymethod OnRoomMade $enc $command $onerror]]] \
            [mymethod CreateEnded $domain $onerror] "The service made no room" {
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

    # Whether $domain is the service of a room we are in, or of one whose
    # create is still out (strangers.tcl roomServices).
    method servesRoom {domain} {
        expr {$domain in [$self roomServices]}
    }

    # Those services (strangers.tcl roomServices).
    method roomServices {} {
        concat [dict keys $Creating] [lmap room [dict keys $Joined] { jid domain $room }]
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
        if {[$self MemberState $from] ne ""} { return 1 }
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
        set r [if {$c ne ""} {xsearch $c -get @room}]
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
                    position 0 category "" autojoin [expr {$j eq $r}] node ""]
            }
        }
        set out [dict create room $r channels $chans]
        if {$room eq ""} {
            set said [if {$c eq ""} {string cat unknown} else {
                ::tacky::mux::lobby_encryption [xsearch $c -gather @encryption]
            }]
            dict set out encryption $said
            dict set out channels [lmap ch $chans {
                if {[dict get $ch jid] eq $r} { dict set ch encryption $said }
                set ch
            }]
        }
        # A meeting's link (mux-0 §4.1): <invite uri expire/>, taken only
        # as a join link to the room just made.
        set inv [expr {$c eq "" || $room ne "" ? "" : [lindex [xsearch $c invite -ns $NS] 0]}]
        if {$inv ne ""} {
            set u [::tacky::muctoken::parse_uri [xsearch $inv -get @uri]]
            if {$u ne "" && ![catch {jid norm [dict get $u room]} ur] && $ur eq $r} {
                dict set out invite [dict create id "" token [dict get $u token] \
                    uri [::tacky::muctoken::uri $r [dict get $u token]] \
                    expire [::tacky::mux::stamp [xsearch $inv -get @expire]] \
                    delay 0 counter 0 uses 0 scope "" grant member hats {} label "" \
                    creator [$client bare] revoked 0]
            }
        }
        if {$room eq ""} {
            # The creator is the room's first member: its channel list
            # moves by notifications from now on, as after a join.
            if {$c ne "" && $r ne ""} {
                $self LearnRoom $r $said
                catch {$client pubsub Remember $r $NS_SPACES mux}
                $self NoteMember $r
            }
            $client emit mux <RoomChanged> -acc [$client bare] -room $r -gone 0
        } else {
            $self ChannelsChanged $room [lmap ch $chans { dict get $ch jid }] {}
        }
        $self Reply $command $out
    }

    method create_channel {args} {
        set o [$self Opts create_channel {-name "" -kind "" -privacy "" -hats {}
            -category "" -position "" -requires {} -encryption "" -voice_max "" -voice_video ""
            -voice_screen "" -voice_stage "" -voice_chat "" -voice_e2ee "" -rotation_period_ms ""
            -rotation_period_msgs ""} $args]
        set room [Bare create_channel room [dict get $o -room]]
        set slug [string trim [dict get $o -slug]]
        if {$slug eq ""} { error "mux create_channel: -slug is empty" }
        set values [list slug [list $slug]]
        foreach {opt var} {-name name -kind kind -privacy privacy -category category -position position} {
            if {[dict get $o $opt] ne ""} { lappend values $var [list [dict get $o $opt]] }
        }
        if {[llength [dict get $o -hats]]} { lappend values hats [dict get $o -hats] }
        lappend values {*}[VoiceFields $o]
        # What a client needs to join it (since 1.3.0-rc1, mux-0 7.1):
        # feature vars.
        set req [dict get $o -requires]
        OffRequirements create_channel $req
        set enc [AskedMode [dict get $o -encryption] $req [dict get $o -kind]]
        if {$enc eq "none"} { set req [list $::tacky::mux::NS_CLEAR] }
        if {[llength $req]} { lappend values requires $req }
        lappend values {*}[RotationFields $o]
        set form [Submit ${NS}#channelconfig $values]
        set words {
            conflict "That address is taken in this room or was used before"
            jid-malformed "A channel's address is letters a-z, digits, _ and -"
            forbidden "We may not manage this room's channels"
        }
        # A service of before clear channels refuses a requirement it does
        # not know as bad-request, with words of its own.
        set refused [dict get $o -onerror]
        if {$enc eq "none"} { set refused [mymethod ClearRefused $refused] }
        set next [dict get $o -command]
        if {$enc ne ""} { set next [mymethod OnMade $enc $next [dict get $o -onerror]] }
        $client iq request -type set -to $room -payload [j create-channel -ns $NS { j #as-is $form }] \
            -command [mymethod OnCreateAnswer [mymethod OnCreated $room $room $next] $refused $words]
    }

    method OnCreateAnswer {onok onerror words stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set text [$self Words $stanza "The room made no channel" $words]
            if {[lindex $onerror 1] eq "ClearRefused"} {
                {*}$onerror [dict get [stanza_error $stanza] condition] $text
                return
            }
            $self Refuse $onerror $text
            return
        }
        {*}$onok $stanza
    }

    method ClearRefused {onerror condition text} {
        $self Refuse $onerror [if {$condition eq "bad-request"} {string cat "This service makes no unencrypted channels"} else {string cat $text}]
    }

    # What create_channel's -encryption ENC and the rest of what it was
    # given ask for: none, omemo, or "" when nothing was said of it. The
    # clear mark in -requires asks for none. A text channel's alone, and
    # beside no other requirement; refused before anything is sent.
    proc AskedMode {enc req kind} {
        set marked [expr {$::tacky::mux::NS_CLEAR in $req}]
        set why ""
        if {$enc ni {"" omemo none}} {
            set why "-encryption is omemo or none"
        } elseif {$enc eq "omemo" && ($marked || $::tacky::mux::NS_MG in $req)} {
            set why "-requires names another mode than -encryption omemo"
        } elseif {$enc eq "none" || $marked} {
            set enc none
            if {$kind ni {"" text}} {
                set why "only a text channel goes without encryption"
            } elseif {[lsort -unique [concat $req [list $::tacky::mux::NS_CLEAR]]] ne [list $::tacky::mux::NS_CLEAR]} {
                set why "an unencrypted channel has no other requirement"
            }
        }
        if {$why ne ""} { return -code error -errorcode {TACKY MUX MODE} "mux create_channel: $why" }
        return $enc
    }

    # A channel made with a mode asked for: what the service made is read
    # from the channel itself before the caller hears (its disco#info). One
    # asked for as encrypted is kept so from here on, whatever it says.
    method OnMade {enc command onerror made} {
        set chans [dict get $made channels]
        if {![llength $chans]} { $self Refuse $onerror "mode_mismatch\n\nunknown"; return }
        set jid [dict get [lindex $chans 0] jid]
        if {$enc eq "omemo"} {
            $self KeepChannel $jid [dict create room [dict get $made room] kind [dict get [lindex $chans 0] kind]]
        }
        $client iq request -type get -to $jid -payload [j query -ns $NS_INFO] \
            -command [mymethod OnMadeInfo $enc $jid $made $command $onerror]
    }

    method OnMadeInfo {enc jid made command onerror stanza} {
        set info [::tacky::mux::room_info $jid $stanza]
        $self LearnInfo $jid $stanza
        set said unknown
        if {$info ne "" && [dict exists $info channel] && $NS in [dict get $info features]
                && ![dict get $info is_room]} {
            set said [dict get $info channel encryption]
        }
        set kept [$self EncryptionOf $jid]
        if {$said ne $enc || $kept ne $enc} {
            $self Refuse $onerror "mode_mismatch\n$jid\n[expr {$said eq $enc ? $kept : $said}]"
            return
        }
        dict set made channels [lreplace [dict get $made channels] 0 0 \
            [dict replace [lindex [dict get $made channels] 0] encryption $kept]]
        $self Reply $command $made
    }

    # A Megolm channel's room key rotation periods (megolm-0 5.2, mux-0's
    # megolm-rotation-period-ms and -msgs, since 1.3.0-rc11), those given.
    # The service judges them: out of its bounds, or on a channel that is
    # no Megolm one, bad-request; on an update not-acceptable (they are
    # chosen when the channel is made). Its text is the error's.
    proc RotationFields {o} {
        set out {}
        foreach {opt var} {-rotation_period_ms megolm-rotation-period-ms
                -rotation_period_msgs megolm-rotation-period-msgs} {
            set v [dict get $o $opt]
            if {$v eq ""} continue
            if {![string is entier -strict $v] || $v < 1} {
                error "mux: $opt is a positive whole number"
            }
            lappend out $var [list [expr {$v}]]
        }
        return $out
    }

    # MLS channels, and Megolm ones of the retired
    # https://ns.another.im/mux-megolm/0, are off (the OM round's ruling,
    # 2026-11-28): a -requires naming either is refused before anything is
    # sent. A Megolm channel is one requiring https://ns.another.im/megolm/0
    # (megolm-0 5.2, since 1.3.0-rc8), which is sent.
    proc OffRequirements {verb req} {
        foreach f $req {
            if {$f in [list $::tacky::mux::NS_MLS $::tacky::mux::NS_MM]} {
                return -code error -errorcode {TACKY MUX ENCRYPTION_OFF} \
                    "mux $verb: MLS and mux-megolm/0 channels are off; a channel is end-to-end encrypted with OMEMO or, requiring https://ns.another.im/megolm/0, with Megolm"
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
            [mymethod Changed room $room [dict get $o -command] ""] [dict get $o -onerror] \
            "The room kept its settings" {forbidden "We may not change this room's settings"}
    }

    method update_channel {args} {
        set o [$self Opts update_channel {-name "" -position "" -category "" -privacy ""
            -hats {} -slug "" -voice_max "" -voice_video "" -voice_screen ""
            -voice_stage "" -voice_chat "" -voice_e2ee "" -rotation_period_ms ""
            -rotation_period_msgs ""} $args]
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
        # the whole list; an empty list ends them.
        if {[dict exists $args -requires]} {
            set req [dict get $o -requires]
            OffRequirements update_channel $req
            # A mode is chosen when a channel is made (mux-0 §6.3).
            if {($::tacky::mux::NS_CLEAR in $req) != [$self IsClearChannel $jid]} {
                return -code error -errorcode {TACKY MUX MODE} \
                    "mux update_channel: a channel's encryption is chosen when it is made"
            }
            if {$::tacky::mux::NS_CLEAR in $req && [llength [lsort -unique $req]] > 1} {
                return -code error -errorcode {TACKY MUX MODE} \
                    "mux update_channel: an unencrypted channel has no other requirement"
            }
            lappend values requires [if {[llength $req]} {string cat $req} else {list ""}]
        }
        lappend values {*}[VoiceFields $o] {*}[RotationFields $o]
        if {![llength $values]} { error "mux update_channel: nothing to change" }
        set form [Submit ${NS}#channelconfig $values]
        $self Ask set $jid [j update -ns $NS { j #as-is $form }] \
            [mymethod Changed channel $jid [dict get $o -command] [dict get $o -slug]] [dict get $o -onerror] \
            "The channel kept its settings" {forbidden "We may not manage this room's channels"}
    }

    method Changed {what jid command slug stanza} {
        if {$what eq "room"} {
            $client emit mux <RoomChanged> -acc [$client bare] -room $jid -gone 0
        } else {
            set room [$self RoomOf $jid]
            # Renamed by us: its new address, before the room's list or the
            # new channel's disco#info says anything of it.
            if {$slug ne "" && $room ne $jid} {
                $self Renamed $jid [jid username $room].$slug@[jid domain $room]
            }
            $self ChannelsChanged $room [list $jid] {}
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
        $self KeepChannel $jid ""
        $self ChannelsChanged $room {} [list $jid]
        $self Reply $command ""
    }

    method DestroyNode {reason} {
        j destroy -ns $NS { if {$reason ne ""} { j reason -body $reason } }
    }

    # The wire's `destroy` (a type has its own on every instance: client.tcl
    # delegates {mux destroy} here).
    method DestroyRoom {args} {
        set o [$self Opts destroy {-reason ""} $args]
        set room [Bare destroy room [dict get $o -room]]
        if {![dict exists $Ending $room]} { dict set Ending $room "" }
        $self Ask set $room [$self DestroyNode [dict get $o -reason]] \
            [mymethod OnDestroyed $room [dict get $o -command]] \
            [mymethod OnDestroyRefused $room [dict get $o -onerror]] \
            "The room was not destroyed" {forbidden "Only the room's owners may destroy it"}
    }

    method OnDestroyed {room command stanza} {
        set open [dict exists $Ending $room]
        dict unset Ending $room
        $self NoteService $room
        $client emit mux <RoomChanged> -acc [$client bare] -room $room -gone 1
        if {$open} { $self Ended $room destroyed }
        $self Reply $command ""
    }

    method OnDestroyRefused {room onerror text} {
        set told [dict getdef $Ending $room ""]
        dict unset Ending $room
        if {$told ne ""} { $self HeardEnd $room $told }
        $self JoinHeld $room
        $self Refuse $onerror $text
    }

    method Forget {room} {
        catch {$client pubsub ForgetKind $room $NS_SPACES mux}
        dict unset Joined $room
        dict unset Listing $room
        dict unset GuestJoins $room
        dict unset RoomForms $room
        $self LevelDone $room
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
            -command [mymethod OnJoinAnswer $room [$self LeaveOut $room] [dict get $o -command] [dict get $o -onerror]]
    }

    # A join's answer: <joined/>, or a refusal told in words to -onerror
    # and, with its conditions, as <JoinRefused> (a knock filed being
    # registration-required with the service's <approval-required/>).
    # BEHIND 1: asked after a leave of ours (LeaveOut), which is over if the
    # room takes us in, whether or not its answer ever came.
    method OnJoinAnswer {room behind command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            if {$behind} { dict unset Ending $room }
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
        if {$j ne ""} {
            $self LearnRoom $room [::tacky::mux::lobby_encryption [xsearch $j -gather @encryption]]
        } else { set j [dict create tag joined ns $NS attrs {} body "" children {}] }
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
        # member is subscribed to the space node implicitly (§7). (Before
        # NoteMember: the join lists the channels itself.)
        catch {$client pubsub Remember $room $NS_SPACES mux}
        $self NoteMember $room
        $client emit mux <Joined> -acc [$client bare] -room $room -nick $nick -occupant_id $oid
        $self ListJoined $room
        $self TellPermissions $room $room $perms 1
        $self Reply $command [dict create room $room nick $nick occupant_id $oid \
            encryption [$self EncryptionOf $room] \
            permissions $perms subscriptions $subs archives $archives]
    }

    # The room's channels read at our native join, whoever asks for them
    # later: a member's client knows every channel of its room from the
    # join on (ChannelOf) -- a voice channel as one, so groupcall's verbs
    # on it go to muxvoice and not to a Muji call the channel refuses
    # (a voice channel is joined by no MUC join, and no disco#info of it
    # is read before its first call), and a text channel as an OMEMO
    # channel before its first join (IsOmemoChannel). Until 1.3.0-rc7 the
    # Megolm channels' listing did this at every join; 1.3.0-rc8 dropped
    # it with them, and a member who had not listed the room's channels
    # could not join its voice channels.
    method ListJoined {room} {
        set n [incr Seq]
        dict set Listing $room $n
        if {[catch {
            $client iq request -type get -to $room -payload [j pubsub -ns $NS_PUBSUB { j items -node $NS_SPACES }] \
                -command [mymethod OnJoinListed $room $n]
        } err]} {
            dict unset Listing $room
            jlog inform "mux: $room: its channels were not asked at the join: $err"
        }
    }

    method OnJoinListed {room n stanza} {
        if {[dict getdef $Listing $room ""] eq $n} { dict unset Listing $room }
        if {![dict exists $Joined $room]} return
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog inform "mux: $room: its channels were not read at the join: [stanza_error_text $stanza]"
            return
        }
        foreach c [::tacky::mux::channel_items $stanza $room] { $self LearnItem $room $c }
    }

    # 1 when JID is a channel's (room.channel@service, mux-0 §2) we do not
    # know yet, of a room joined natively whose channels (ListJoined) are
    # still to be answered: what it is, only its own disco#info says now.
    method Unlisted {jid} {
        if {![dict size $Listing] || [catch {jid norm $jid} jid]} { return 0 }
        if {![regexp {^([^.@/]+)\.[^.@/]+@([^@/]+)$} $jid -> rlocal domain]} { return 0 }
        if {![dict exists $Listing $rlocal@$domain]} { return 0 }
        expr {[$self ChannelOf $jid] eq ""}
    }

    method leave {args} {
        set o [$self Opts leave {} $args]
        set room [Bare leave room [dict get $o -room]]
        # Marked before the request goes out: an app ended before the answer
        # finds at its next start that the room no longer has us (Check),
        # before any bookmark joins it again.
        set was [$self MemberState $room]
        if {![$self IsGuest] && [$self IsMuxService $room]} { $self SetMember $room leaving }
        if {![dict exists $Ending $room]} { dict set Ending $room "" }
        $client iq request -type set -to $room -payload [j leave -ns $NS] \
            -command [mymethod OnLeaveAnswer $room $was [dict get $o -command] [dict get $o -onerror]]
    }

    method OnLeaveAnswer {room was command onerror stanza} {
        if {![dict exists $Ending $room]} {
            # Told already (CheckSettled, or another leave of ours).
            $self Reply $command ""
            return
        }
        set told [dict getdef $Ending $room ""]
        dict unset Ending $room
        set c [dict get [stanza_error $stanza] condition]
        if {[xsearch $stanza -get @type] eq "result"} { $self NoteService $room }
        if {[xsearch $stanza -get @type] eq "result" || $c in {item-not-found gone}} {
            $self Ended $room [expr {$c eq "gone" ? "destroyed" : "left"}]
            $self Reply $command ""
            return
        }
        # No answer: whether the room took it is found at the next
        # connection. A refusal: we are what we were.
        if {[xsearch $stanza error -get @type] ne "wait" && $c ne "undefined-condition"} {
            $self SetMember $room $was
        }
        if {$told ne ""} { $self HeardEnd $room $told }
        # The room is still marked as being left: an answer that settles
        # nothing, or a leave before this one that was never answered. The
        # room says what we are.
        if {$c ne "undefined-condition" && [$self MemberState $room] eq "leaving"} { $self Check $room }
        $self JoinHeld $room
        $self Refuse $onerror [$self Words $stanza "The room kept us" \
            {not-allowed "The room's only owner may not leave it"}]
    }

    # -- the end of a membership (since 1.5.0) ---------------------------------------
    #
    # However our membership of a room ends, the room is left behind the same
    # way (Ended): its lobby and channels left, their bookmarks removed (a
    # bookmark with autojoin would make us a member again in an open room, on
    # any of our devices), the room forgotten, <Left> told with the reason.
    # The channels' history stays. It ends by
    #   - our own mux leave or mux destroy (Ending holds back what the lobby
    #     says of it meanwhile, so it is told once);
    #   - the service's present answer to a question of ours, our
    #     <permissions/> in the room (Check): asked once at a new connection
    #     of every room we were a member of (MemberState, kept in the store;
    #     the service tells a member present in no channel nothing), and when
    #     the lobby says we are out: our own presence there with affiliation
    #     none or outcast, or its <destroy/> (OnOwnStanding, off muc's
    #     muc:<OwnStanding>, which is about our own occupant alone). The
    #     lobby's word ends nothing itself: a presence held in a queue
    #     (client state, stream management) may tell of a removal another
    #     device has rejoined after. It is kept as <Left>'s reason (Heard).
    # Affiliation none or outcast, <gone/>, and a hidden lobby whose
    # <subscriptions/> are forbidden to us prove the service knows the room,
    # and end it as above; so does the service's <no-such-room/> once the
    # lobby itself said we are out (Heard): two words of their own. Alone,
    # <no-such-room/> does not: it is a private room's answer to who is no
    # member, and also what a service with an empty, replaced or restored
    # store says of every room. So the
    # channels are left and <Left> told, but the bookmarks stay, autojoin
    # off (DropRoom's KEEP), for the room to be joined again if it comes
    # back; our own leave removes them on that answer too. An error of any
    # other kind, a rename (<redirect/>) or no answer changes nothing, and
    # the room is asked again at the next new connection. While a room is
    # asked, bookmarks does not join its channels by itself (HoldsJoin): in
    # an open room that join would be a new membership.

    # A guest's session is no membership (mux-0 8.1): nothing is kept of it.
    method IsGuest {} {
        expr {![catch {$client anonymous} anon] && $anon}
    }

    method MemberState {room} {
        if {![info exists Members($room)]} {
            set v ""
            catch {set v [[$client store] module_get_text [$client account_id] mux_member $room]}
            set Members($room) $v
        }
        return $Members($room)
    }

    method SetMember {room state} {
        if {[$self MemberState $room] eq $state} return
        set Members($room) $state
        set acct [$client account_id]
        [$client store] commit [list [expr {$state eq ""
            ? [::tacky::core::storage::op_module_delete $acct mux_member $room]
            : [::tacky::core::storage::op_module_put_text $acct mux_member $room $state]}]]
        if {$state eq "member" && [llength $EarlyCopies]} { $self EarlyMentions $room }
    }

    # The service said we are a member of the room $jid is, or belongs to.
    # An address with a dot we do not know may be a channel's (mux-0 §3): it
    # is not noted as a room before it said that it is one (its disco#info,
    # its answer to our join or create).
    method NoteMember {jid} {
        $self NoteService $jid
        if {[$self ChannelOf $jid] eq "" && [string first . [jid username $jid]] >= 0} return
        set room [$self RoomOf $jid]
        if {[$self IsGuest] || [dict exists $Ending $room]} return
        dict unset EndedEarly $room
        dict unset Heard $room
        $self SetMember $room member
        $self Follow $room
        $self SetLevel $room
    }

    # We are a member of ROOM, which subscribes us to its space node
    # implicitly (mux-0 §7): its notifications are taken from now on. 1 when
    # they were not before: then a list read earlier may have changed since
    # unheard, and the host is told to read it again, after the node is
    # ours, so that nothing falls between the two.
    method Follow {room} {
        if {[catch {$client pubsub subscribedKinds $room $NS_SPACES} kinds] || "mux" in $kinds} { return 0 }
        $client pubsub Remember $room $NS_SPACES mux
        # (kept only up to the pubsub module's bound)
        if {"mux" ni [$client pubsub subscribedKinds $room $NS_SPACES]} { return 0 }
        $self ChannelsChanged $room {} {}
        return 1
    }

    method NoteService {jid} {
        dict set MuxServices [jid domain $jid] 1
        $self NoteDomain [jid domain $jid]
    }

    # Whether ROOM's service is known as a MUX one: it answered as one, or
    # the room is known from it.
    method IsMuxService {room} {
        expr {[dict exists $MuxServices [jid domain $room]] || [$self ChannelOf $room] ne ""
            || [$self MemberState $room] ne ""}
    }

    # muc: the room or channel $jid itself said how we stand in it, in a
    # presence about our own occupant.
    method OnOwnStanding {args} {
        set jid [dict get $args -jid]
        set aff [dict get $args -affiliation]
        set c [$self ChannelOf $jid]
        if {$c eq ""} return
        set room [dict get $c room]
        if {[dict get $args -destroyed]} {
            if {$jid ne $room} return
            set reason destroyed
        } elseif {$aff in {owner admin member}} {
            $self NoteMember $room
            return
        } elseif {$aff in {none outcast}} {
            set reason [expr {$aff eq "outcast" ? "banned" : "removed"}]
        } else {
            return
        }
        if {[dict exists $Ending $room]} {
            if {$jid eq $room} { dict set Ending $room $reason }
            return
        }
        if {[$self MemberState $room] eq ""} return
        if {$jid eq $room} {
            $self HeardEnd $room $reason
        } elseif {![$client muc is_joined -jid $room]} {
            # A channel's word is the channel's; with no lobby to hear it
            # from, the room is asked.
            $self Check $room
        }
    }

    # The room's own headline that we are no member any more (mux-0 5.1,
    # since 1.5.0-rc1), for a device in none of its channels: heard as the
    # lobby's word is, so the room is asked first. Our own JID as the
    # <actor/>: another device of ours left. 1 when $stanza is one.
    method ToldEnd {stanza} {
        set x [lindex [xsearch $stanza x -ns http://jabber.org/protocol/muc#user] 0]
        if {$x eq "" || [$client IsCarbon] ne ""} { return 0 }
        set room [jid norm [xsearch $stanza -get @from]]
        if {[jid resource $room] ne "" || [$self MemberState $room] eq ""} { return 0 }
        set aff [xsearch $x item -get @affiliation]
        if {[xsearch $x destroy] ne ""} {
            set reason destroyed
        } elseif {$aff in {none outcast}} {
            set reason [expr {$aff eq "outcast" ? "banned" : "removed"}]
            set actor [xsearch $x item actor -get @jid]
            if {$aff eq "none" && [jid valid $actor]
                    && [jid norm [jid bare $actor]] eq [jid norm [$client bare]]} { set reason left }
        } else {
            return 0
        }
        if {[dict exists $Ending $room]} {
            dict set Ending $room $reason
        } else {
            $self HeardEnd $room $reason
        }
        return 1
    }

    # The lobby said our membership ended: the service is asked whether
    # that is so now.
    method HeardEnd {room reason} {
        if {[$self MemberState $room] eq ""} return
        dict set Heard $room $reason
        $self Check $room
    }

    # -- a mention's copy (mux-0 §8, since 1.5.0) ------------------------------------
    #
    # A member subscribed to a channel at `mentions` is sent, by XEP-0452's
    # notification, a copy of each message that names it, and nothing else
    # of the channel: it is filed and told as a message of the channel's is
    # (message OnSubscribedRoomMessage, which hears the channel itself first
    # and keeps to its encryption), at the time the service gave the copy.
    # From a channel of a room we are a member of alone. One this device has
    # not heard of is held while its room is asked for its channels,
    # MENTION_HELD_MAX of them and one question a room in MENTION_ASK_MS (a
    # copy that comes sooner waits for the next), and dropped when the room
    # does not list it. A question that failed is asked once more; what
    # still cannot be filed is told as <Mentioned>.
    typevariable MENTION_HELD_MAX 32
    typevariable MENTION_ASK_MS 60000
    # room JID -> {at MS asking N timer ID held {{jid notification own tries} ..}}:
    # when the room was last asked, the question out (0 for none), the next
    # one's timer, and what waits for it.
    variable MentionAsked {}

    # STANZA, of the bare JID $jid, is the notification N (mentionnotice.tcl's
    # parse): 1 when it is the MUX rooms' to say, 0 when not.
    method MentionCopy {jid stanza n} {
        set own [expr {"own" in [xsearch $stanza no-push -gather @kind]}]
        set c [$self ChannelOf $jid]
        if {$c ne ""} {
            if {[$self MemberState [dict get $c room]] ne "member"} { return 0 }
            $self FileMention $jid $n $own
            return 1
        }
        set room [$self MemberRoomFor $jid]
        if {$room eq ""} { return 0 }
        set a [dict getdef $MentionAsked $room {at "" asking 0 timer "" held {}}]
        # (an absence's worth comes from the archive at once)
        set max [expr {[dict exists $n archived] ? 8 * $MENTION_HELD_MAX : $MENTION_HELD_MAX}]
        if {[llength [dict get $a held]] >= $max} {
            jlog warn "mux: more than $max mentions wait for $room's channels: one from $jid not filed"
            if {![dict exists $n quiet]} { $client muc TellMention $jid $n }
            return 1
        }
        dict lappend a held [list $jid $n $own 0]
        dict set MentionAsked $room $a
        $self MentionNext $room
        return 1
    }

    # The same from the account's archive (message.tcl CatchupPage), where the
    # service has it kept (<store/>) for whoever was away: no server hands out
    # its offline store to a client that asks the archive first. 1 when it is
    # taken: held until the page is filed (FileArchived), then as the live one
    # is, by the stanza-id inside the same message. QUIET on a new device's
    # first reading: history, no news. A device reads the archive before it has
    # heard which rooms the account is in (a new one of every room, any of one
    # joined elsewhere meanwhile): a copy from what may be a channel of one is
    # kept beside, EARLY_MAX at most, and looked at again as each membership
    # is learnt (SetMember).
    variable ArchivedCopies {}
    variable EarlyCopies {}
    typevariable EARLY_MAX 256
    method ArchivedMention {jid stanza quiet} {
        set n [::tacky::mucmention::parse $stanza]
        if {$n eq "" || [jid norm [dict get $n room]] ne $jid} { return 0 }
        dict set n archived 1
        if {$quiet} { dict set n quiet 1 }
        set c [$self ChannelOf $jid]
        set room [if {$c ne ""} {dict get $c room} else {$self MemberRoomFor $jid}]
        if {$room eq "" || [$self MemberState $room] ne "member"} {
            if {[string first . [jid username $jid]] > 0 && ![$self IsGuest] && [llength $EarlyCopies] < $EARLY_MAX} {
                lappend EarlyCopies [list $jid $stanza $n]
            }
            return 0
        }
        $self FileSoon [list $jid $stanza $n]
        return 1
    }
    method FileSoon {copy} {
        if {![llength $ArchivedCopies]} { tacky::clock after 0 [list catch [mymethod FileArchived]] }
        lappend ArchivedCopies $copy
    }
    # ROOM is one of ours now: the copies kept beside that are of it.
    method EarlyMentions {room} {
        set keep {}
        foreach x $EarlyCopies {
            set jid [lindex $x 0]
            set c [$self ChannelOf $jid]
            set of [if {$c ne ""} {dict get $c room} else {$self MemberRoomFor $jid}]
            if {$of eq $room} { $self FileSoon $x } else { lappend keep $x }
        }
        set EarlyCopies $keep
    }
    method FileArchived {} {
        set all $ArchivedCopies
        set ArchivedCopies {}
        foreach x $all {
            if {[catch {$self MentionCopy {*}$x} err]} {
                jlog error "mux: an archived mention was not filed: $err\n$::errorInfo"
            }
        }
    }

    # The copy N filed under its channel. The service has judged that it
    # names us (by our occupant id, a hat, our role), which a channel we are
    # not in does not let us tell; not our own message's copy (OWN).
    method FileMention {jid n own} {
        set inner [dict get $n message]
        dict set inner mentions_us [expr {!$own}]
        dict set inner room_stamp [dict get $n stamp]
        if {[dict exists $n quiet]} { dict set inner room_quiet 1 }
        if {[dict exists $n archived]} { dict set inner room_archived 1 }
        $client message OnSubscribedRoomMessage $jid $inner
    }

    # The next question for the copies ROOM holds: now, or when the minute
    # since the last is over.
    method MentionNext {room} {
        set a [dict get $MentionAsked $room]
        if {[dict get $a asking] || [dict get $a timer] ne "" || ![llength [dict get $a held]]} return
        set wait 0
        if {[dict get $a at] ne ""} {
            set wait [expr {[dict get $a at] + $MENTION_ASK_MS - [tacky::clock milliseconds]}]
        }
        if {$wait > 0} {
            dict set MentionAsked $room timer \
                [tacky::clock after [expr {min($wait, $MENTION_ASK_MS)}] [list catch [mymethod MentionAsk $room]]]
            return
        }
        $self MentionAsk $room
    }

    method MentionAsk {room} {
        if {![dict exists $MentionAsked $room]} return
        set n [incr Seq]
        dict set MentionAsked $room timer ""
        dict set MentionAsked $room asking $n
        dict set MentionAsked $room at [tacky::clock milliseconds]
        $self channels -room $room -command [mymethod OnMentionListed $room $n 1] \
            -onerror [mymethod OnMentionListed $room $n 0]
    }

    # The room we are a member of whose channel $jid may be by its address
    # (InRoom -1), "" for none: the longest name, should several fit.
    method MemberRoomFor {jid} {
        if {[$self IsGuest] || [string first . [jid username $jid]] < 0
                || [catch {[$client store] module_prefix [$client account_id] mux_member} rows]} { return "" }
        set best ""
        foreach {room state} $rows {
            if {$state eq "member" && [$self InRoom $room $jid] == -1
                    && [string length $room] > [string length $best]} { set best $room }
        }
        return $best
    }

    # The room's list is in (LISTED 1: LearnItem kept its channels), or the
    # question failed.
    method OnMentionListed {room n listed answer} {
        if {![dict exists $MentionAsked $room] || [dict get $MentionAsked $room asking] != $n} return
        set held [dict get $MentionAsked $room held]
        dict set MentionAsked $room asking 0
        dict set MentionAsked $room held {}
        set again {}
        foreach h $held {
            lassign $h jid copy own tries
            set c [$self ChannelOf $jid]
            if {$c ne "" && [dict get $c room] eq $room && [$self MemberState $room] eq "member"} {
                $self FileMention $jid $copy $own
            } elseif {$listed} {
                jlog inform "mux: a mention from $jid, which is no channel $room lists: dropped"
            } elseif {$tries} {
                jlog inform "mux: a mention from $jid not filed: $room does not list its channels ($answer)"
                if {![dict exists $copy quiet]} { $client muc TellMention $jid $copy }
            } else {
                lappend again [list $jid $copy $own 1]
            }
        }
        # (filing may have brought more)
        dict set MentionAsked $room held [concat $again [dict get $MentionAsked $room held]]
        $self MentionNext $room
    }

    # A new session: what the last one's question left is asked for anew.
    method MentionsAgain {} {
        foreach room [dict keys $MentionAsked] {
            tacky::clock after cancel [dict get $MentionAsked $room timer]
            if {![llength [dict get $MentionAsked $room held]]} { dict unset MentionAsked $room; continue }
            $self MentionAsk $room
        }
    }

    # The rooms whose space node this session has been heard from since the
    # host was last told to read the list, for the session's next client
    # after a lock.
    method sessionNotes {} { dict keys [dict merge $KeptLists $Settled] }
    method sessionTake {rooms} { set KeptTaken $rooms }

    method OnReady {args} {
        set KeptLists {}
        foreach room $KeptTaken { dict set KeptLists $room 1 }
        set KeptTaken {}
        set Settled {}
        $self MentionsAgain
        set Checking {}
        set Held {}
        set DomainAsked {}
        set Unsure {}
        set LevelAsked {}
        set BookmarksIn 0
        set EndedEarly {}
        if {[$self IsGuest] || [catch {[$client store] module_prefix \
                [$client account_id] mux_member} rows]} return
        foreach {room state} $rows { $self Check $room }
    }

    # Ask ROOM whether we are still a member.
    method Check {room} {
        if {[dict exists $Checking $room]} return
        set n [incr Seq]
        dict set Checking $room $n
        $client iq request -type get -to $room -timeout 30000 \
            -payload [j permissions -ns $NS_PERM] -command [mymethod OnChecked $room $n]
    }

    method OnChecked {room n stanza} {
        if {[dict getdef $Checking $room ""] ne $n} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set p [::tacky::mux::permissions $stanza]
            if {$p ne ""} { $self NoteService $room }
            switch -- [if {$p ne ""} {dict get $p affiliation}] {
                owner - admin - member { $self CheckSettled $room member }
                none { $self CheckSettled $room removed }
                outcast { $self CheckSettled $room banned }
                default { $self CheckSettled $room "" }
            }
            return
        }
        if {[$self NoSuchRoom $stanza]} {
            $self CheckSettled $room unknown
            return
        }
        switch -- [dict get [stanza_error $stanza] condition] {
            gone { $self CheckSettled $room destroyed }
            item-not-found {
                # The lobby is hidden from us: from one who is banned from a
                # public room, or from a member by its overwrites. Our
                # subscriptions there are for members alone (forbidden).
                $client iq request -type get -to $room -timeout 30000 \
                    -payload [j subscriptions -ns $NS] -command [mymethod OnCheckedAgain $room $n]
            }
            default { $self CheckSettled $room "" }
        }
    }

    method OnCheckedAgain {room n stanza} {
        if {[dict getdef $Checking $room ""] ne $n} return
        if {[$self NoSuchRoom $stanza]} {
            $self CheckSettled $room unknown
        } elseif {[dict get [stanza_error $stanza] condition] eq "forbidden"} {
            $self CheckSettled $room removed
        } else {
            $self CheckSettled $room ""
        }
    }

    # The service's own word that it has no such room for us.
    method NoSuchRoom {stanza} {
        expr {[xsearch $stanza error no-such-room -ns $NS] ne ""}
    }

    # What a room's answer says of us: member, a reason our membership
    # ended, unknown (the service has no such room), or "" for nothing
    # definite.
    method CheckSettled {room said} {
        dict unset Checking $room
        set state [$self MemberState $room]
        set held [dict getdef $Held $room {}]
        dict unset Held $room
        if {$said eq "member"} {
            # The lobby's word was of a removal that is over: back in where
            # it put this device out.
            if {[dict exists $Heard $room]} {
                dict unset Heard $room
                foreach row [$client bookmarks Rows] {
                    set jid [dict get $row jid]
                    if {$jid ni $held && [$self InRoom $room $jid]} { lappend held $jid }
                }
            }
            # Back on a new connection: what the space node told meanwhile
            # was told to nobody (headlines are not kept for us).
            set told [$self Follow $room]
            $self NoteMember $room
            # A lock on the same session missed nothing: what came meanwhile
            # was sealed and is replayed (client.tcl SessionNotesTake).
            if {!$told && ![dict exists $KeptLists $room]} { $self ChannelsChanged $room {} {} }
            dict unset KeptLists $room
            dict set Settled $room 1
        } elseif {$said ne "" && $state ne ""} {
            # A leave of ours the last stream never answered is done by this.
            dict unset Ending $room
            set keep [expr {$said eq "unknown" && $state ne "leaving"
                && ![dict exists $Heard $room]}]
            if {$said in {removed unknown}} {
                set said [expr {$state eq "leaving" ? "left" : [dict getdef $Heard $room removed]}]
            }
            $self Ended $room $said $keep
        }
        if {[llength $held]} { dict set Held $room $held }
        $self JoinHeld $room
    }

    # Whether a leave of ours is out: unanswered on this stream, or marked
    # by one before and not settled by the room's answer (CheckSettled). The
    # service may have taken it, so a join of the lobby or a channel would be
    # a new membership in an open room: none is made by itself.
    method LeaveOut {room} {
        expr {[dict exists $Ending $room] || [$self MemberState $room] eq "leaving"}
    }

    # The joins held for ROOM go out, unless a leave of it is still out.
    method JoinHeld {room} {
        if {[$self LeaveOut $room]} return
        set held [dict getdef $Held $room {}]
        dict unset Held $room
        foreach jid $held { if {![dict exists $Unsure $jid]} { $client bookmarks AutojoinOne $jid } }
    }

    method HoldsJoin {jid} {
        if {[dict exists $Unsure $jid]} { return 1 }
        expr {[$self HeldBy [dict keys $Checking] $jid] || [$self HoldsLeft $jid]}
    }

    # 1 while the room $jid is, or belongs to, is being left (LeaveOut): the
    # join waits for the answer.
    method HoldsLeft {jid} {
        set marked [lmap {room state} [array get Members] { if {$state ne "leaving"} continue; set room }]
        $self HeldBy [concat [dict keys $Ending] $marked] $jid
    }

    method HeldBy {rooms jid} {
        foreach room $rooms {
            if {![$self InRoom $room $jid]} continue
            if {$jid ni [dict getdef $Held $room {}]} { dict lappend Held $room $jid }
            return 1
        }
        return 0
    }

    # Whether $jid is ROOM or one of its channels: 1 or 0 as learnt; -1 for
    # an address on ROOM's service that has not said, and by its shape
    # (room.chan@service) may be a channel of ROOM's or a room of its own
    # (mux-0 §3). Elsewhere team.x@d has nothing to do with team@d.
    method InRoom {room jid} {
        if {$jid eq $room} { return 1 }
        set c [$self ChannelOf $jid]
        if {$c ne ""} { return [expr {[dict get $c room] eq $room}] }
        expr {[jid domain $jid] eq [jid domain $room] && [$self IsMuxService $room]
            && [string first "[jid username $room]." [jid username $jid]] == 0 ? -1 : 0}
    }

    # The bookmarks first, the room's mark last: ended halfway, the next
    # start finds the mark and does it again. Each removal is kept until
    # the server has it (bookmarks.tcl PendingAll).
    method Ended {room reason {keep 0}} {
        $self DropRoom $room $keep
        if {!$keep} { foreach jid [$self ChannelsKept $room] { $self DropListed $jid } }
        if {!$BookmarksIn} { dict set EndedEarly $room $keep }
        dict unset Heard $room
        $self Forget $room
        $self SetMember $room ""
        $client emit mux <Left> -acc [$client bare] -room $room -reason $reason
    }

    # KEEP 1: the bookmarks stay, their autojoin turned off. An address that
    # may be a channel of ROOM's (InRoom -1) is asked what it is first.
    method DropRoom {room keep} {
        set rooms [lmap row [$client bookmarks Rows] { dict get $row jid }]
        foreach {jid nick} [$client muc Occupancies] { lappend rooms $jid }
        foreach jid [lsort -unique $rooms] {
            switch -- [$self InRoom $room $jid] {
                1 { $self DropChannel $jid $keep }
                -1 {
                    if {[dict exists $Unsure $jid]} continue
                    dict set Unsure $jid 1
                    $client iq request -type get -to $jid -timeout 30000 -payload [j query -ns $NS_INFO] \
                        -command [mymethod OnUnsure $room $jid $keep]
                }
            }
        }
    }

    method DropChannel {jid keep} {
        set row [$client bookmarks Row $jid]
        if {$row ne "" && !$keep} {
            $client bookmarks remove -jid $jid -onerror [list jlog warn]
        } elseif {$row ne "" && [dict get $row autojoin]} {
            $client bookmarks item -jid $jid -autojoin 0 -onerror [list jlog warn]
        }
        foreach {in nick} [$client muc Occupancies] {
            if {$in eq $jid && ![$client muc IsLeaving $jid]} { $client muc leave -jid $jid }
        }
    }

    # What JID is, which may have been a channel of ROOM's: a room of its own
    # stays (and is joined, if that waited); a channel, or an address hidden
    # from us now that we are out of ROOM, goes with it. No answer: nothing
    # changes, and nothing is joined on this connection.
    method OnUnsure {room jid keep stanza} {
        if {![dict exists $Unsure $jid]} return
        set ok [expr {[xsearch $stanza -get @type] eq "result"}]
        if {!$ok && ([xsearch $stanza error -get @type] eq "wait"
                || [dict get [stanza_error $stanza] condition] in {undefined-condition remote-server-timeout
                    remote-server-not-found service-unavailable internal-server-error})} return
        dict unset Unsure $jid
        $self LearnInfo $jid $stanza
        if {$ok && [$self InRoom $room $jid] != 1} {
            $client bookmarks AutojoinOne $jid
        } else {
            $self DropChannel $jid $keep
        }
    }

    # This stream's list is in: a bookmark another device added to a room
    # that ended before it came goes too, ahead of the autojoins.
    method OnBookmarks {args} {
        if {[dict getdef $args -action ""] ne "clear" || $BookmarksIn} return
        set BookmarksIn 1
        set rooms $EndedEarly
        set EndedEarly {}
        dict for {room keep} $rooms { $self DropRoom $room $keep }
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

    # -- the subscription of a converted room (mux-0 §8, since 1.5.0-rc1) ---------
    #
    # A room this device knew as a plain MUC one answers as a MUX room: our
    # subscription to its lobby is `none`, or `mentions` (MUX 0.4.0-rc2 on),
    # which nobody chose (origin default, no hat). It is set once, by the level that decides the chat's
    # alerts here; a choice (explicit) or a rule's level (hat) stays. Wanted
    # until the room answered, over a restart (module state mux_level).

    method LevelsWanted {} {
        if {$LevelWanted eq ""} {
            set LevelWanted [dict create]
            if {[catch {[$client store] module_prefix [$client account_id] mux_level} rows]} { return {} }
            foreach {room v} $rows { dict set LevelWanted $room 1 }
        }
        return $LevelWanted
    }

    # ROOM's first answer as a MUX one: known as a MUC before?
    method WantLevel {room} {
        if {[$self IsGuest] || [catch {$client muc KeptFeatures $room} kept] || $kept eq ""} return
        $self LevelsWanted
        dict set LevelWanted $room 1
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] mux_level $room 1]]
        }
    }

    method LevelDone {room} {
        if {![dict exists [$self LevelsWanted] $room]} return
        dict unset LevelWanted $room
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] mux_level $room]]
        }
    }

    # Members are answered alone: asked once the room says we are one (its
    # answer to our join or question, our own presence there), or we are in.
    method SetLevel {room} {
        if {![dict exists [$self LevelsWanted] $room] || [dict exists $LevelAsked $room]} return
        if {[$self MemberState $room] ne "member"
                && ([catch {$client muc is_joined -jid $room} in] || !$in)} return
        dict set LevelAsked $room 1
        $client iq request -type get -to $room -payload [j subscriptions -ns $NS] \
            -command [mymethod OnLevelNow $room]
    }

    method OnLevelNow {room stanza} {
        dict unset LevelAsked $room
        if {[xsearch $stanza -get @type] ne "result"} {
            # Not a member yet, or no answer: asked again when one is.
            if {[dict get [stanza_error $stanza] condition] eq "feature-not-implemented"} { $self LevelDone $room }
            return
        }
        set level none
        foreach s [::tacky::mux::subscriptions $stanza] {
            if {[dict get $s channel] ne $room} continue
            set has [dict get $s level]
            if {$has in {none mentions} && [dict get $s origin] eq "default" && [dict get $s hat] eq ""} {
                set level [$self AlertLevel $room]
                if {$level eq $has} { set level none }
            }
            break
        }
        if {$level eq "none"} { $self LevelDone $room; return }
        dict set LevelAsked $room 1
        jlog inform "mux: $room was a MUC room, and our subscription there is its default, $has: set to $level, as its alerts are"
        $client iq request -type set -to $room \
            -payload [j update-subscription -ns $NS { j subscribe -channel $room -level $level }] \
            -command [mymethod OnLevelSet $room]
    }

    method OnLevelSet {room stanza} {
        dict unset LevelAsked $room
        if {[xsearch $stanza -get @type] ne "result" && ([xsearch $stanza error -get @type] eq "wait"
                || [dict get [stanza_error $stanza] condition] eq "undefined-condition")} return
        $self LevelDone $room
    }

    # The level that decides the alerts of ROOM's chat here, as a
    # subscription's. The service reads no mention inside the encryption, so
    # in an encrypted lobby `mentions` would bring nothing: all.
    method AlertLevel {room} {
        set level [$client notify Standing $room?join]
        if {$level eq "quiet" || ($level eq "mentions" && [$self ModeOf $room] ne "clear")} { return all }
        return $level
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
        if {[$self ToldEnd $stanza]} return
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
        if {$p eq ""} { set p [dict create version "" allow {} until 0 affiliation "" hats {}] }
        if {[dict get $p affiliation] in {owner admin member}} { $self NoteMember $jid }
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
            set action [if {"complete" in [dict get $stage actions]} {
                string cat complete
            } else {
                dict get $stage default
            }]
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
            set hat [dict create uri $uri title [if {$title eq ""} {string cat $uri} else {string cat $title}] \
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
            grant [$O $v grant] hats [::tacky::mux::Uris [dict getdef $v hats {}]] \
            guests [::tacky::mux::Bool [$O $v guests 0]] \
            encryption [::tacky::mux::lobby_encryption [dict getdef $v encryption {}]] \
            expire [::tacky::mux::stamp [$O $v expire]]]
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
        # Left since the native join went out: no presence behind the <leave/>.
        if {[$self LeaveOut $room]} {
            $self Refuse $onerror "The room was left"
            return
        }
        set n [dict get $joined nick]
        if {$n eq ""} { set n $nick }
        $client muc join -jid $room -nick $n \
            -command [list apply {{cmd room r} { if {$cmd ne ""} { {*}$cmd $room } }} $command $room] \
            -onerror $onerror
    }
}

# The parts, once the type is there.
source [file join [file dirname [info script]] roomway.tcl]
source [file join [file dirname [info script]] memberevents.tcl]
