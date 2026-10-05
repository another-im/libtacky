# taco_bookmarks - manages XEP-0402 PEP Native Bookmarks.

# Stores bookmarks in SQLite, listens for PubSub notifications on
# urn:xmpp:bookmarks:1, and fires events via $client emit for change
# notification.

# tacky bookmarks get -acc $jid
# tacky bookmarks request -acc $jid
# tacky bookmarks item -acc $jid -jid $roomJid ?-name ...? ?-autojoin ...? ?-nick ...? ?-password ...?
# tacky bookmarks remove -acc $jid -jid $roomJid ?-leave 0|1?
#   -leave defaults to 1 (leaves the room first if currently joined, matching
#   the native GUI's "Leave Room" menu item, which is this call unadorned).
#   Pass -leave 0 to drop the bookmark without leaving a room you're in -
#   a plain unstar, as opposed to leaving-and-forgetting.
# tacky bookmarks nick -acc $jid -jid $roomJid -nick $nick
# tacky bookmarks leave -acc $jid -jid $roomJid
# tacky bookmarks autojoin -acc $jid -jid $roomJid
# tacky bookmarks default_nick -acc $jid ?-nick $newNick?
# tacky bookmarks set_nick_all -acc $jid -nick $nick
#
# A bookmark's <extensions/> from any client are kept whole on republish.
#
# tacky bookmarks notification_get -acc $jid -jid $roomJid ?-category C? ?-type T?
#     -> always | on-mention | never | unspecified
#     XEP-0492, carried inside the XEP-0402 extensions payload
#     (urn:xmpp:notification-settings:1). -category/-type name the
#     *reading client's* disco identity (XEP-0492): they default to
#     this client's own (client/<-client-form>, caps.tcl), so the answer
#     is the setting this client applies.
# tacky bookmarks notification_set -acc $jid -jid $roomJid -value $level ?-category C? ?-type T?
#     -value one of always | on-mention | never | unspecified
#     ("unspecified" removes the setting for that selector rather than
#     storing an explicit value). With no -category the setting is the
#     one every client applies; -category client -type phone (say) scopes
#     it to that kind of client. -type needs -category. Republishes the
#     bookmark like `item`; <advanced/> and every other child of <notify/>
#     are kept.
# tacky bookmarks compat -acc $jid
#     -> unknown | supported | unsupported: whether the server unifies these
#     bookmarks with XEP-0048's (urn:xmpp:bookmarks:1#compat on the
#     account), i.e. whether a client that reads only private XML storage
#     sees them.
#
# Events from our own node (any other device's changes) act as XEP-0402
# asks: an item whose autojoin turns on joins the room, one whose
# autojoin turns off leaves it, a retraction leaves it, and a purge or a
# deletion of the node drops every bookmark and leaves every room they kept.
# Our own changes come back as the same events after the local row already
# says so, and change nothing.
#
# tacky listen bookmarks <Changed> -acc $jid $command
#   -action clear | add | update | remove
#   -jid $roomJid  (present when action is add/update/remove)
#
# tacky listen bookmarks <RoomState> -acc $jid $command
#   -jid $roomJid
#   -state joined | joining | error | disconnected | idle
#   -reason $errorCondition  (empty unless state is error)

snit::type taco_bookmarks {
    variable client
    variable mucStatus {}
    variable mucReason {}

    # Rooms already re-entered after being put out, this stream. One attempt
    # per stream bounds a server that keeps removing us.
    variable mucRejoined {}

    # Fields `item` accepts from a caller. jid is excluded: it is the key and
    # is canonicalized separately, so a caller's raw ?join form must not
    # overwrite it.
    variable item_fields {name autojoin nick password extensions}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler urn:xmpp:bookmarks:1 -own-only \
            [mymethod OnNotification]
        $client caps addFeature urn:xmpp:bookmarks:1+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self muc:<Joining> [mymethod OnMucJoining]
        $client bus subscribe $self muc:<Joined> [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Error> [mymethod OnMucError]
        $client bus subscribe $self muc:<Left> [mymethod OnMucLeft]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler urn:xmpp:bookmarks:1}
    }

    method OnReady {args} {
        $self request
    }

    # XEP-0402: a server that keeps XEP-0048 clients' bookmarks in step
    # with these announces #compat on the account.
    tackymethod compat {args} {
        return [$client pubsub ownFeature urn:xmpp:bookmarks:1#compat]
    }

    # Return full list of bookmarks from local store, with derived
    # room_state/room_reason per item.
    tackymethod get {args} {
        set results {}
        foreach row [$self Rows] {
            set jid [dict get $row jid]
            lappend results [list jid $jid name [dict get $row name] \
                autojoin [dict get $row autojoin] nick [dict get $row nick] \
                password [dict get $row password] \
                room_state [$self RoomState $jid] \
                room_reason [$self ResolveMucReason $jid]]
        }
        return $results
    }

    # ---- the local copy: one PEP item per room under our own bookmarks node ----

    variable NODE urn:xmpp:bookmarks:1

    method S {} { $client store }
    method A {} { $client account_id }
    method Own {} { jid norm [jid bare [$client cget -jid]] }

    # Every bookmark as {jid name autojoin nick password extensions}, in
    # JID order.
    method Rows {} {
        set out {}
        foreach {id payload} [[$self S] pep_items [$self A] [$self Own] $NODE] {
            lappend out [BookmarkFromPayload $payload]
        }
        return $out
    }

    # One bookmark, or "".
    method Row {jid} {
        set payload [[$self S] pep_item [$self A] [$self Own] $NODE $jid]
        if {$payload eq ""} { return "" }
        return [BookmarkFromPayload $payload]
    }

    proc BookmarkFromPayload {bytes} {
        dict merge {jid "" name "" autojoin 0 nick "" password "" extensions ""} \
            [encoding convertfrom utf-8 $bytes]
    }

    method PutOp {bm} {
        ::tacky::storage::op_pep_put [$self A] [$self Own] $NODE [dict get $bm jid] \
            [encoding convertto utf-8 $bm]
    }
    method Put {bm} { [$self S] commit [list [$self PutOp $bm]] }
    method Delete {jid} {
        [$self S] commit [list [::tacky::storage::op_pep_remove [$self A] [$self Own] $NODE $jid]]
    }

    # Request all bookmarks from server
    method request {args} {
        $client iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1
            }] -command [mymethod OnResult [dict getdef $args -command ""] \
                [dict getdef $args -onerror ""]]
    }

    # Add or update a bookmark
    # Omitted options are preserved from the DB if the bookmark exists.
    # If -nick is omitted for a new bookmark, defaults to default_nick.
    method item {args} {
        # Load existing bookmark or defaults
        array set bm {name "" autojoin 0 nick "" password "" extensions ""}
        # jid bare canonicalizes chat-JID input (drops a ?join suffix);
        # bookmarks are keyed by bare room JID
        set bm(jid) [jid norm [jid bare [dict get $args -jid]]]
        set existed 0
        set row [$self Row $bm(jid)]
        if {$row ne ""} {
            array set bm $row
            set existed 1
        }

        # Apply caller overrides
        foreach {k v} $args {
            set field [string range $k 1 end]
            if {$field in $item_fields} {
                set bm($field) $v
            }
        }

        if {$bm(nick) eq ""} {
            set bm(nick) [$self default_nick]
        }

        # Optimistic local update
        set bm(autojoin) [expr {$bm(autojoin) in {true 1} ? 1 : 0}]
        $self Put [dict create jid $bm(jid) name $bm(name) autojoin $bm(autojoin) \
            nick $bm(nick) password $bm(password) extensions $bm(extensions)]
        if {$existed} {
            $client emit bookmarks <Changed> -action update -jid $bm(jid)
        } else {
            $client emit bookmarks <Changed> -action add -jid $bm(jid)
        }
        $self AutojoinOne $bm(jid)
        $self Publish bm [dict getdef $args -command ""] [dict getdef $args -onerror ""]
    }

    # Publish one bookmark (the array named $bmVar) as its own item, with the
    # node's publish-options; the server's answer goes to $command (with "")
    # or $onerror, and a refusal with no $onerror raises (OnPublishResult).
    # XEP-0060 allows one item per publish, and without the options a server
    # may create the node open to anyone: pubsub publishPrivate refuses a
    # server without publish-options, and recovers a precondition-not-met
    # (a node configured otherwise, a server that will not take max) by
    # configuring the node, never by publishing bare.
    method Publish {bmVar {command ""} {onerror ""}} {
        upvar 1 $bmVar bm
        $client pubsub publishPrivate urn:xmpp:bookmarks:1 [$self BookmarkItemNode bm] \
            {pubsub#persist_items true pubsub#max_items max
             pubsub#send_last_published_item never pubsub#access_model whitelist} \
            [mymethod OnPublishResult $bm(jid) $command $onerror]
    }

    # The publish/retract IQs above are otherwise fire-and-forget (no
    # -command means the default no-op in iq.tcl silently swallows an error
    # response), which let a failed retract go completely unnoticed: the
    # local row was already gone, so the only sign was the bookmark
    # reappearing from the next `bookmarks request` full refresh, as if the
    # removal had never happened. Raising here instead routes the failure
    # through the normal bgerror -> `error <Background>` path (see
    # taco.tcl's ::taco_bg), which the frontend already surfaces.
    method OnPublishResult {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        set msg "Could not save bookmark for $jid: [$self ErrorCondition $stanza]"
        if {$onerror ne ""} { {*}$onerror $msg; return }
        error $msg
    }

    # The server's answer goes to $command (with "") or $onerror, as
    # OnPublishResult's does; a refusal with no $onerror raises.
    method OnRetractResult {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        set msg "Could not remove bookmark for $jid: [$self ErrorCondition $stanza]"
        if {$onerror ne ""} { {*}$onerror $msg; return }
        error $msg
    }

    method ErrorCondition {stanza} {
        set condition [xsearch $stanza error * -get tag]
        if {$condition eq ""} { return unknown }
        return $condition
    }

    # Change nickname in a room and update the bookmark.
    method nick {args} {
        array set opts $args
        set opts(-jid) [jid norm [jid bare $opts(-jid)]]
        $self item -jid $opts(-jid) -nick $opts(-nick)
        $client muc nick -jid $opts(-jid) -nick $opts(-nick)
    }

    # Leave a room and disable autojoin.
    method leave {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        $self item -jid $jid -autojoin 0
        $client muc leave -jid $jid
    }

    # Re-send a join request using the bookmark's stored nick/password,
    # without touching the autojoin flag.  Used to re-attempt a room that
    # was dropped (e.g. an IRC gateway disconnect) without auto-retrying.
    tackymethod force_join {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set nick ""
        set password ""
        set row [$self Row $jid]
        if {$row ne ""} {
            set nick [dict get $row nick]
            set password [dict get $row password]
        }
        $self Join $jid $nick $password
    }

    # Join with a bookmark row's nick/password; an empty nick falls back to
    # the account default, an empty password means the room is unlocked.
    method Join {jid nick password} {
        if {$nick eq ""} {
            set nick [$self default_nick]
        }
        if {$password ne ""} {
            $client muc join -jid $jid -nick $nick -password $password
        } else {
            $client muc join -jid $jid -nick $nick
        }
    }

    # Get or set the default nickname for new bookmarks.
    # Falls back to JID username if unset.
    tackymethod default_nick {args} {
        if {[dict exists $args -nick]} {
            set newNick [dict get $args -nick]
            [$self S] commit [list [::tacky::storage::op_module_put_text [$self A] \
                bookmarks default_nick $newNick]]
            return $newNick
        }
        set stored [[$self S] module_get_text [$self A] bookmarks default_nick]
        if {$stored ne ""} {
            return $stored
        }
        return [jid username [$client cget -jid]]
    }

    # Query autojoin state for a single JID
    tackymethod autojoin {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set row [$self Row $jid]
        if {$row eq ""} { return 0 }
        return [dict get $row autojoin]
    }

    # --- Room join-state tracking (muc status folded with membership) ---

    method OnMucJoining {args} {
        array set opts {-jid ""}
        array set opts $args
        dict set mucStatus $opts(-jid) joining
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
    }

    method OnMucJoined {args} {
        array set opts {-jid ""}
        array set opts $args
        dict set mucStatus $opts(-jid) joined
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
    }

    method OnMucError {args} {
        array set opts {-jid "" -error ""}
        array set opts $args
        dict set mucStatus $opts(-jid) error
        dict set mucReason $opts(-jid) $opts(-error)
        $self EmitRoomState $opts(-jid)
    }


    method OnMucLeft {args} {
        array set opts {-jid "" -involuntary 0 -codes {}}
        array set opts $args
        dict set mucStatus $opts(-jid) left
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
        if {$opts(-involuntary)} {
            $self RejoinAfterRemoval $opts(-jid) $opts(-codes)
        }
    }

    # Re-enter a room the server put us out of, but only where being out is
    # a failure rather than a decision: a ban, a kick and a room turning
    # members-only are decisions to respect. AutojoinOne carries the rest of
    # the policy - it re-enters only an autojoin room we are not already in.
    method RejoinAfterRemoval {jid codes} {
        foreach code {301 307 321 322} {
            if {$code in $codes} return
        }
        if {[dict exists $mucRejoined $jid]} return
        dict set mucRejoined $jid 1
        $self AutojoinOne $jid
    }

    method EmitRoomState {jid} {
        $client emit bookmarks <RoomState> -jid $jid \
            -state [$self RoomState $jid] -reason [$self ResolveMucReason $jid]
    }

    method OnDisconnect {args} {
        set mucStatus {}
        set mucReason {}
        set mucRejoined {}
    }

    method ResolveMucStatus {jid} {
        if {[dict exists $mucStatus $jid]} {
            return [dict get $mucStatus $jid]
        }
        return ""
    }

    method ResolveMucReason {jid} {
        if {[dict exists $mucReason $jid]} {
            return [$self JoinErrorText [dict get $mucReason $jid]]
        }
        return ""
    }

    # Ready join-failure copy for a raw stanza error condition, so the GUI
    # displays it without interpreting the condition itself.
    method JoinErrorText {condition} {
        switch -- $condition {
            not-authorized          { return "Password required or incorrect" }
            forbidden               { return "You are banned from this room" }
            registration-required   { return "Membership required to join" }
            conflict                { return "Nickname already in use" }
            service-unavailable     { return "Room is full" }
            item-not-found          { return "Room does not exist" }
            remote-server-not-found -
            remote-server-timeout   { return "Room server unreachable" }
            jid-malformed           { return "Invalid nickname" }
            gone                    { return "Room no longer exists" }
            default                 { return "Could not join room" }
        }
    }

    # Derived room state for the UI, folding raw join status together with
    # membership (autojoin).  A room we joined and dropped out of reads as
    # "disconnected" only if we're still a member; the initial unattempted
    # state is plain "idle".
    #   joined | joining | error | disconnected | idle
    method RoomState {jid} {
        switch -- [$self ResolveMucStatus $jid] {
            joined  { return joined }
            joining { return joining }
            error   { return error }
            left {
                if {[$self autojoin -jid $jid] in {1 true}} {
                    return disconnected
                }
                return idle
            }
            default { return idle }
        }
    }

    # Remove a bookmark, leaving the room first if currently joined unless
    # -leave 0 asks to just unstar it and stay.
    method remove {args} {
        array set opts {-leave 1}
        array set opts $args
        set jid [jid norm [jid bare $opts(-jid)]]
        set doLeave [expr {$opts(-leave) ni {0 false}}]
        if {$doLeave && [$client muc is_joined -jid $jid]} {
            $client muc leave -jid $jid
        }

        $self Delete $jid
        $client emit bookmarks <Changed> -action remove -jid $jid

        $client iq request -type set \
            -command [mymethod OnRetractResult $jid [dict getdef $args -command ""] \
                [dict getdef $args -onerror ""]] -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j retract -node urn:xmpp:bookmarks:1 -notify true {
                    j item -id $jid
                }
            }]
    }

    # A tokened `request` hears $command with "" once the list is stored,
    # or $onerror with the refusal.
    method OnResult {command onerror stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror "Could not fetch bookmarks: [$self ErrorCondition $stanza]"
            }
            return
        }

        # One group: the old list goes and the new one lands together.
        set ops [list [::tacky::storage::op_pep_clear [$self A] [$self Own] $NODE]]
        xsearch $stanza pubsub items item -script itemNode {
            set jid [ItemJid $itemNode]
            if {$jid eq ""} continue
            lappend ops [$self ItemOp $jid $itemNode]
        }
        [$self S] commit $ops

        $client emit bookmarks <Changed> -action clear
        $self AutojoinAll
        if {$command ne ""} { {*}$command "" }
    }

    # The room JID an <item/> or <retract/> id names, "" when it names none:
    # one bad id must not abandon the rest of a result or an event.
    proc ItemJid {node} {
        set id [xsearch $node -get @id]
        if {![jid valid $id]} { return "" }
        return [jid norm $id]
    }

    method OnNotification {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]

        # The node emptied or gone (XEP-0060 purge, delete): every bookmark with it.
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self DropAll
            return
        }

        # Handle item publications
        xsearch $eventNode items item -script itemNode {
            set jid [ItemJid $itemNode]
            if {$jid eq ""} continue

            set old [$self Row $jid]
            $self StoreItem $jid $itemNode
            if {$old ne ""} {
                $client emit bookmarks <Changed> -action update -jid $jid
                # Another device turned autojoin on or off (XEP-0402: join, or
                # leave, at once). Our own change comes back with the row
                # already saying so, and is no toggle.
                set now [$self Row $jid]
                if {[dict get $old autojoin] && ![dict get $now autojoin]} {
                    $self LeaveIfJoined $jid
                } elseif {![dict get $old autojoin] && [dict get $now autojoin]} {
                    $self AutojoinOne $jid
                }
            } else {
                $client emit bookmarks <Changed> -action add -jid $jid
                $self AutojoinOne $jid
            }
        }

        # Handle retractions: another device dropped the bookmark, and the
        # room goes with it (XEP-0402). Our own `remove` deleted the row first,
        # and its echo leaves nothing -- `remove -leave 0` stays.
        xsearch $eventNode items retract -script retractNode {
            set jid [ItemJid $retractNode]
            if {$jid eq ""} continue
            if {[$self Row $jid] eq ""} continue

            $self Delete $jid
            $client emit bookmarks <Changed> -action remove -jid $jid
            $self LeaveIfJoined $jid
        }
    }

    method LeaveIfJoined {jid} {
        if {[$client muc is_joined -jid $jid]} {
            $client muc leave -jid $jid
        }
    }

    # Every bookmark gone at once: the rows, then the rooms they kept us in.
    method DropAll {} {
        set rows [$self Rows]
        [$self S] commit [list [::tacky::storage::op_pep_clear [$self A] [$self Own] $NODE]]
        $client emit bookmarks <Changed> -action clear
        foreach row $rows { $self LeaveIfJoined [dict get $row jid] }
    }

    # Build a standalone <item><conference>...</conference></item> node.
    # bmVar is the name of an array with keys: jid, name, autojoin, nick,
    # password, extensions.
    # Must be called outside a j context; insert with j #as-is.
    method BookmarkItemNode {bmVar} {
        upvar 1 $bmVar bm
        set autojoinVal [expr {$bm(autojoin) in {true 1} ? "true" : "false"}]
        set confAttrs [list -ns urn:xmpp:bookmarks:1 -autojoin $autojoinVal]
        if {$bm(name) ne ""} {
            lappend confAttrs -name $bm(name)
        }
        j item -id $bm(jid) {
            j conference {*}$confAttrs {
                if {$bm(nick) ne ""} {
                    j nick -body $bm(nick)
                }
                if {$bm(password) ne ""} {
                    j password -body $bm(password)
                }
                if {$bm(extensions) ne ""} {
                    # XEP-0402 4.2: extensions from other clients MUST be
                    # preserved on republish. We never look inside one, so it
                    # is kept as the node it arrived as -- a Tcl value, which
                    # the row already is. It used to be kept as XML text,
                    # which meant serialising it to store it and parsing it
                    # back to send it, for a blob neither step ever read.
                    j #as-is $bm(extensions)
                }
            }
        }
    }

    # XEP-0492 Chat Notification Settings. A setting is one of
    # <always/>|<on-mention/>|<never/>, qualified by
    # urn:xmpp:notification-settings:1, wrapped in a <notify/> of that
    # namespace inside the bookmark's <extensions/>, each optionally
    # scoped by an identity-category/identity-type selector pair. The
    # most specific match wins: exact category+type beats category-only
    # beats no selector (an account-wide default) beats no match, which
    # mirrors how disco identities themselves narrow.
    typevariable NOTIFY_NS urn:xmpp:notification-settings:1

    # 0.9.9-alpha1 read the selectors as the room's identity, so its
    # notificationSet without -category stored conference/text. No client
    # has that identity (it is a MUC service's), so such a setting can
    # only be one of ours meant for every client: it is read as the
    # unscoped setting, below a real unscoped one, and an unscoped set
    # replaces it. Otherwise rooms muted under alpha1 came back unmuted.
    proc IsLegacySelector {category type} {
        expr {$category eq "conference" && $type eq "text"}
    }

    # Resolve the level for (category, type) out of a raw `extensions`
    # node (a bookmark row's `extensions` field, "" if it has none).
    proc NotifyResolve {extNode category type} {
        set NS $NOTIFY_NS
        set best 0
        set level unspecified
        if {$extNode eq ""} { return $level }
        foreach notify [xsearch $extNode notify -ns $NS] {
            foreach setting [dict get $notify children] {
                # A child with no ns of its own is in <notify/>'s.
                if {[dict get $setting ns] ni [list $NS ""]} continue
                set tag [dict get $setting tag]
                if {$tag ni {always on-mention never}} continue
                set attrs [dict get $setting attrs]
                set setCat [expr {
                    [dict exists $attrs identity-category]
                        ? [dict get $attrs identity-category] : ""
                }]
                set setType [expr {
                    [dict exists $attrs identity-type]
                        ? [dict get $attrs identity-type] : ""
                }]
                set specificity 0
                if {$setCat eq ""} {
                    set specificity 2
                } elseif {$setCat eq $category} {
                    if {$setType eq ""} {
                        set specificity 3
                    } elseif {$setType eq $type} {
                        set specificity 4
                    }
                } elseif {[IsLegacySelector $setCat $setType]} {
                    set specificity 1
                }
                if {$specificity > $best} {
                    set best $specificity
                    set level $tag
                }
            }
        }
        return $level
    }

    # Return a new `extensions` node with the (category, type) setting
    # replaced by $value, or removed if $value is "unspecified". Every
    # other setting, and every extension element from another client, is
    # preserved untouched (XEP-0402 4.2).
    proc NotifyMerge {extNode category type value} {
        set NS $NOTIFY_NS
        set otherExtChildren {}
        set otherSettings {}
        if {$extNode ne ""} {
            foreach child [dict get $extNode children] {
                if {[dict get $child tag] eq "notify" && [dict get $child ns] eq $NS} {
                    foreach setting [dict get $child children] {
                        # Only the three settings are ours to replace:
                        # <advanced/> and anything else a client put in
                        # <notify/> stays as it was (XEP-0492 MUST NOT
                        # delete or alter what it does not support).
                        if {[dict get $setting ns] ni [list $NS ""]
                                || [dict get $setting tag] ni {always on-mention never}} {
                            lappend otherSettings $setting
                            continue
                        }
                        set attrs [dict get $setting attrs]
                        set setCat [expr {
                            [dict exists $attrs identity-category]
                                ? [dict get $attrs identity-category] : ""
                        }]
                        set setType [expr {
                            [dict exists $attrs identity-type]
                                ? [dict get $attrs identity-type] : ""
                        }]
                        if {$setCat eq $category && $setType eq $type} continue
                        if {$category eq "" && $type eq ""
                                && [IsLegacySelector $setCat $setType]} continue
                        lappend otherSettings $setting
                    }
                } else {
                    lappend otherExtChildren $child
                }
            }
        }
        set newSettings $otherSettings
        if {$value ne "unspecified"} {
            set attrs [dict create]
            if {$category ne ""} { dict set attrs identity-category $category }
            if {$type ne ""} { dict set attrs identity-type $type }
            lappend newSettings [dict create tag $value ns $NS attrs $attrs \
                body "" tail "" children {}]
        }
        set children $otherExtChildren
        if {[llength $newSettings] > 0} {
            set notifyNode [dict create tag notify ns $NS attrs {} \
                body "" tail "" children $newSettings]
            lappend children $notifyNode
        }
        return [dict create tag extensions ns urn:xmpp:bookmarks:1 attrs {} \
            body "" tail "" children $children]
    }

    # The reading client's identity (XEP-0492: the selectors are the
    # *reading client's* disco identity, not the room's): caps.tcl's
    # client/<form>.
    method OwnIdentity {} {
        set form [$client cget -client-form]
        if {$form eq ""} { set form pc }
        return [list client $form]
    }

    tackymethod notification_get {args} {
        lassign [$self OwnIdentity] category type
        if {[dict exists $args -category]} {
            set category [dict get $args -category]
            set type [dict getdef $args -type ""]
        }
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set row [$self Row $jid]
        set extNode [expr {$row ne "" ? [dict get $row extensions] : ""}]
        return [NotifyResolve $extNode $category $type]
    }

    tackymethod notification_set {args} {
        set category [dict getdef $args -category ""]
        set type [dict getdef $args -type ""]
        if {$type ne "" && $category eq ""} {
            error "bookmarks notification_set: -type needs -category"
        }
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set value [dict get $args -value]
        if {$value ni {always on-mention never unspecified}} {
            error "bookmarks notification_set: -value must be\
                always, on-mention, never or unspecified"
        }
        set row [$self Row $jid]
        set extNode [expr {$row ne "" ? [dict get $row extensions] : ""}]
        set newExt [NotifyMerge $extNode $category $type $value]
        $self item -jid $jid -extensions $newExt
    }

    # Store one <item/> from the server, committed on its own.
    method StoreItem {jid itemNode} {
        [$self S] commit [list [$self ItemOp $jid $itemNode]]
    }

    # The storage op that stores one <item/> from the server.
    method ItemOp {jid itemNode} {
        set confNodes [xsearch $itemNode conference -ns urn:xmpp:bookmarks:1]
        if {[llength $confNodes] == 0} {
            set confNodes [xsearch $itemNode conference]
        }
        if {[llength $confNodes] == 0} {
            # No conference element — store bare entry
            return [$self PutOp [dict create jid $jid]]
        }

        set confNode [lindex $confNodes 0]
        set name [xsearch $confNode -get @name]
        set autojoinRaw [xsearch $confNode -get @autojoin]
        set autojoin [expr {$autojoinRaw in {true 1} ? 1 : 0}]
        set nick [xsearch $confNode nick -get body]
        set password [xsearch $confNode password -get body]

        # Preserve unknown extensions
        set extNodes [xsearch $confNode extensions]
        set extensions ""
        if {[llength $extNodes] > 0} {
            set extensions [lindex $extNodes 0]
        }

        return [$self PutOp [dict create jid $jid name $name autojoin $autojoin \
            nick $nick password $password extensions $extensions]]
    }

    # Update nickname on all bookmarks and optionally in joined rooms.
    tackymethod set_nick_all {args} {
        set newNick [dict get $args -nick]
        $self default_nick -nick $newNick

        set rows [lmap row [$self Rows] { dict set row nick $newNick }]
        if {[llength $rows]} {
            [$self S] commit [lmap row $rows { $self PutOp $row }]
        }

        foreach row $rows {
            set jid [dict get $row jid]
            $client emit bookmarks <Changed> -action update -jid $jid
            if {[$client muc is_joined -jid $jid]} {
                $client muc nick -jid $jid -nick $newNick
            }
            array unset bm
            array set bm $row
            $self Publish bm
        }
    }

    method AutojoinAll {} {
        foreach row [$self Rows] {
            if {![dict get $row autojoin]} continue
            if {[$client muc is_joined -jid [dict get $row jid]]} continue
            $self Join [dict get $row jid] [dict get $row nick] [dict get $row password]
        }
    }

    method AutojoinOne {jid} {
        set row [$self Row $jid]
        if {$row eq ""} return
        if {![dict get $row autojoin]} return
        if {[$client muc is_joined -jid $jid]} return
        $self Join $jid [dict get $row nick] [dict get $row password]
    }


    # -- reserved: XEP-0469 Bookmark Pinning (0.9.9-alpha6) ---------------
    #
    # Reserved in the wire API, not implemented (reserved.tcl): answers
    # "not implemented: bookmarks pin (XEP-0469; ...)", sends nothing and
    # advertises nothing. What it will do: set or clear the
    # <pinned xmlns='urn:xmpp:bookmarks-pinning:0'/> extension of the
    # room's XEP-0402 bookmark, so the room is pinned on every device of
    # the account; Bookmark.pinned will carry it.
    tackymethod pin {args} {
        taco_not_implemented "bookmarks pin" XEP-0469
    }
}
