# tacky_bookmarks - manages XEP-0402 PEP Native Bookmarks, and XEP-0048
# bookmarks in XEP-0049 private XML storage where the server has no
# PEP bookmarks to keep them in.

# Stores bookmarks in SQLite, listens for PubSub notifications on
# urn:xmpp:bookmarks:1, and fires events via $client emit for change
# notification.
#
# Where the list is kept is read off the account's disco#info, which
# pubsub.tcl asks for on every fresh session. An account last seen on PEP
# fetches from PEP at once; one last seen on private XML, or
# never seen, waits for the answer, so a server that has XEP-0402 now is
# never asked for private XML. An answer that moves the list elsewhere
# fetches it again from there, and a fetch from the store left behind is
# ignored when it lands.
#   pep     XEP-0402: the account announces urn:xmpp:bookmarks:1#compat or
#           #compat-pep, or XEP-0411's urn:xmpp:bookmarks-conversion:0 (a
#           server that converts is a XEP-0402 one), or has PEP with
#           publish-options. Private XML is never asked or written.
#   legacy  none of those (no PEP, or PEP that cannot keep a node private,
#           where XEP-0223 forbids storing): the XEP-0048 <storage
#           xmlns='storage:bookmarks'/> in XEP-0049 jabber:iq:private,
#           fetched on connect and written back whole on every change. A
#           conference's children other than <nick/> and <password/> are
#           kept as the row's extensions (where XEP-0402's compat mapping
#           puts them), and every other child of <storage/> -- <url/>
#           elements, another client's data -- verbatim, so a rewrite drops
#           nothing it was given. A change made before this session's fetch
#           has landed is laid over the fetched list, then written.
#           XEP-0049 pushes nothing: another device's change is seen at the
#           next connect (or `request`), and a rewrite from here replaces
#           what it wrote since our fetch -- the protocol has no way to merge.
# An answer that says neither (a timeout) keeps the store last chosen; a
# new account's is pep until its server has answered. The rows, events
# and every method are the same in both; `storage` says which is in use,
# and is chosen anew at every connect, so a server that gains or loses
# PEP bookmarks is followed (the list is fetched from the new store).

# tacky bookmarks get -acc $jid
# tacky bookmarks request -acc $jid
# tacky bookmarks item -acc $jid -jid $roomJid ?-name ...? ?-autojoin ...? ?-nick ...? ?-password ...?
# tacky bookmarks remove -acc $jid -jid $roomJid ?-leave 0|1?
#   -leave defaults to 1 (leaves the room first if in it or joining it, matching
#   the native GUI's "Leave Room" menu item, which is this call unadorned).
#   Pass -leave 0 to drop the bookmark without leaving a room you're in -
#   a plain unstar, as opposed to leaving-and-forgetting.
#   A MUX room's bookmarks, its channels' too, are removed by the mux module
#   when our membership of the room ends (mux <Left>), or only have their
#   autojoin turned off where all we have is the service saying it has no
#   such room, with no word from the lobby
#   (mux.tcl, "The end of a membership"): a service that lost its store
#   says so of every room.
# tacky bookmarks nick -acc $jid -jid $roomJid -nick $nick
# tacky bookmarks leave -acc $jid -jid $roomJid
# tacky bookmarks autojoin -acc $jid -jid $roomJid
# tacky bookmarks default_nick -acc $jid ?-nick $newNick?
# tacky bookmarks set_nick_all -acc $jid -nick $nick
#
# A bookmark's <extensions/> from any client are kept whole on republish.
#
# tacky bookmarks get_notification -acc $jid -jid $roomJid ?-category C? ?-type T?
#     -> always | on-mention | never | unspecified
#     XEP-0492, carried inside the XEP-0402 extensions payload
#     (urn:xmpp:notification-settings:1). -category/-type name the
#     *reading client's* disco identity (XEP-0492): they default to
#     this client's own (client/<-client-form>, caps.tcl), so the answer
#     is the setting this client applies.
# tacky bookmarks set_notification -acc $jid -jid $roomJid -value $level ?-category C? ?-type T?
#     -value one of always | on-mention | never | unspecified
#     ("unspecified" removes the setting for that selector rather than
#     storing an explicit value). With no -category the setting is the
#     one every client applies; -category client -type phone (say) scopes
#     it to that kind of client. -type needs -category. Republishes the
#     bookmark like `item`; <advanced/> and every other child of <notify/>
#     are kept. A scoped value on a bookmark with no
#     attribute-free setting also writes that one, with the same value
#     (XEP-0492 §3's fallback for every other client).
# tacky bookmarks pin -acc $jid -jid $roomJid -pinned 0|1
#     XEP-0469: adds or removes <pinned xmlns='urn:xmpp:bookmarks-pinning:0'/>
#     in the bookmark's extensions and republishes it; a room with no
#     bookmark is refused, a pin already as asked sends nothing. `get`
#     answers it as each row's `pinned`, and the row's `notification` is
#     get_notification's answer for this client's identity.
# tacky bookmarks set_listed -acc $jid -jid $roomJid -channels {JID ..}
#     The MUX room's other channels the chat list shows as rows of their
#     own, in order, for the room's (the lobby's) bookmark: since 1.4.0
#     the sync store's entry channels/<room> (the bookmark is not
#     rewritten; before, a <channels/> extension of
#     https://ns.another.im/chatlist-channels/0 in it), replaced whole; an
#     empty list removes it. A room with no bookmark is refused, a list
#     already as asked writes nothing. `get` answers it as each row's
#     `listed`.
# tacky bookmarks set_groups -acc $jid -jid $roomJid -groups {G ..}
#     The room's groups, as a contact's roster groups:
#     <folders xmlns='https://ns.another.im/folders/0'> with a <folder/>
#     each in the bookmark's extensions, replaced whole and republished;
#     an empty list removes it. `get` answers it as each row's `groups`
#     (the chat list's room row carries them). A gateway's room is told
#     to its gateway when it announces the namespace (roster TellFolders).
#     A room listed with no bookmark keeps
#     them in the account's private list instead (chatlist
#     setLooseGroups, folders-0 section 3); a room not listed at all is
#     refused; groups already as asked send nothing.
# tacky bookmarks compat -acc $jid
#     -> unknown | supported | unsupported: whether the server unifies these
#     bookmarks with XEP-0048's (urn:xmpp:bookmarks:1#compat on the
#     account), i.e. whether a client that reads only private XML storage
#     sees them.
# tacky bookmarks storage -acc $jid
#     -> pep | legacy | unknown: where the list is kept (above); unknown
#     until the account's server has answered once.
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
#   (any room's, bookmarked or not; `idle` for each one a <Disconnect>
#   took us out of, `account disable` among them)
#   -jid $roomJid
#   -state joined | joining | error | disconnected | idle
#   -reason $text            (the failure in words; empty unless state is error)
#   -error $errorCondition   (the stanza error condition; empty unless error)

tacky::type tacky_bookmarks {
    variable client
    variable mucStatus {}
    variable mucReason {}

    # Rooms re-entered after being put out: room -> when (clock
    # milliseconds). One attempt per RejoinSpacingMs bounds a server that
    # keeps removing us; a removal sooner than that is re-entered once the
    # spacing is up (RejoinLater: room -> its timer), never dropped: one
    # per stream would be used up by the fresh stream's own rejoin of the
    # old session's rooms, and a room restarted later in that session
    # (332) never re-entered.
    variable mucRejoined {}
    variable RejoinLater {}
    typevariable RejoinSpacingMs 60000

    # Autojoin rooms whose join failed for a reason that passes are joined
    # again after a wait that grows with each failure (JoinRetryMs, its last
    # step repeated) until the room takes us: room -> {n N timer T}. A
    # resumed stream keeps the timers (no <Disconnect>, no <Ready>), so a
    # PC whose session lives for days is not left out of a room for them;
    # a fresh stream's AutojoinAll starts over. Passing reasons:
    # ejabberd's CAPTCHA limiter (a resource-constraint "Too many CAPTCHA
    # requests" when an account's devices and subscribes ask more than
    # captcha_limit a minute), a CAPTCHA that failed or expired
    # (not-authorized), a room that did not answer. Not retried: what the room
    # decided (a ban, members only, a nick taken, a password it refused,
    # the room gone) -- JoinRetryFinal, of an error typed cancel or auth.
    variable JoinRetry {}
    typevariable JoinRetryMs {30000 60000 120000 300000 600000 1800000}
    typevariable JoinRetryFinal {forbidden registration-required conflict
        item-not-found gone jid-malformed not-acceptable not-allowed
        bad-request feature-not-implemented nick-not-accepted}
    # A service that is not there (JoinSoonFor) is most often one that is
    # starting after its server did, back within seconds: its rooms are tried
    # after JoinSoonMs first and by JoinRetryMs then. Every wait of either
    # kind is up to JoinSpread longer than its step, by chance, so the
    # clients of one server do not come all at once.
    typevariable JoinSoonMs {5000 15000}
    typevariable JoinSoonFor {remote-server-not-found remote-server-timeout
        service-unavailable recipient-unavailable internal-server-error}
    typevariable JoinSpread 0.5
    # room -> when its last join failed (monotonic enough: milliseconds). A
    # join asked out of turn (JoinSoon: the user writes into the room, or it
    # refused a line as from outside) goes at once, unless the last one
    # failed less than JoinAgainMs ago; the wait running goes on.
    variable JoinFailedAt {}
    typevariable JoinAgainMs 5000
    variable JoinSoonTimers {}
    # room -> when it last took us. A room that did and does not have us within
    # RejoinSpacingMs is joined out of turn (JoinSoon) no sooner than that
    # after: no answer of a room drives our joins faster.
    variable JoinedAt {}
    # room -> 1: autojoin in its bookmark, and not wanted for all that until
    # somebody joins it again: it put us out by a decision (a kick, a ban),
    # refused us for good, or the user left it (JoinOver, NotWanted). Nothing
    # joins it by itself meanwhile, no timer and no line that waits.
    variable Unwanted {}

    # A gateway's room (its service a gateway, XEP-0100: identity category
    # gateway, roster IfGateway) is no room on a MUC service: it is the
    # user's group on the other network, and the gateway answers for it by
    # the user's link there. Unlinked, or linked again and its groups not
    # loaded yet, it says item-not-found of a group the user is in. So an
    # autojoin of a gateway's room refused for good -- any
    # JoinRetryFinal condition -- is noted (GatewayFailed: room ->
    # condition), and one refused item-not-found or gone is joined again
    # after GatewayRetryMs (30 s, 2 min, 10 min; then no more until the
    # gateway is back); every noted room of a gateway is joined again at
    # once when the gateway comes back: its presence available after it
    # was not (presence <Changed>), or a registration with it completed
    # (search <Linked>). A room's own <destroy/> clears its autojoin
    # (OnMucDestroyed) and so is never joined again; a MUC service's rooms
    # keep JoinRetryFinal as it is.
    variable GatewayFailed {}
    # gateway domain -> 1 while its presence is available (GatewayPresence)
    variable GatewayOnline {}
    typevariable GatewayRetryMs {30000 120000 600000}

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
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self muc:<Joining> [mymethod OnMucJoining]
        $client bus subscribe $self muc:<Joined> [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Error> [mymethod OnMucError]
        $client bus subscribe $self muc:<Left> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucDestroyed]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
        $client bus subscribe $self presence:<Changed> [mymethod GatewayPresence]
        $client bus subscribe $self search:<Linked> [mymethod GatewayLinked]
        # The channels a room lists live in the sync store's open tier
        # (ChannelsStore); its first read of a session moves the bookmarks'
        # old lists in.
        $client bus subscribe $self sync:<Settled> [mymethod OnSyncSettled]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler urn:xmpp:bookmarks:1}
        dict for {jid t} $RejoinLater { tacky::clock after cancel $t }
        tacky::clock after cancel $DroppedToken
        $self CancelJoinRetries
    }

    # MongooseIM (to 6.13.0) tells the rooms of a stream it resumes that the
    # old one ended, and each puts us out behind <resumed/>. So the spacing
    # of the rejoins starts over with a resume, as with a fresh stream: on a
    # network that drops twice within a minute every room was left until the
    # minute was up. A resume is no answer of a room's, and one costs a room
    # one join at most.
    method OnResumed {args} { set mucRejoined {} }

    # PEP last time: fetched now. Otherwise once the account's disco#info
    # has said where the list is kept (OnOwnInfo).
    method OnReady {args} {
        # The store's watch is in before the session's read merges anything.
        $self ChannelsStore
        # A fresh stream under -autoreconnect follows no <Disconnect>: a room
        # rejoined once in the last session may be rejoined in this one.
        set mucRejoined {}
        $self CancelRejoins
        $self CancelJoinRetries
        set AwaitInfo 1
        set FetchedFrom ""
        # An anonymous account keeps no bookmarks.
        if {![catch {$client anonymous} anon] && $anon} {
            set AwaitInfo 0
            return
        }
        if {[$self Storage] eq "pep"} {
            set FetchedFrom pep
            $self RetryPending
            $self request
        }
    }

    # -- where the list is kept: XEP-0402 PEP or XEP-0048 private XML -----

    typevariable NS_PRIVATE jabber:iq:private
    typevariable NS_LEGACY storage:bookmarks
    # Any of these on the account makes it a XEP-0402 server.
    typevariable PEP_BOOKMARK_FEATURES {
        urn:xmpp:bookmarks:1#compat urn:xmpp:bookmarks:1#compat-pep
        urn:xmpp:bookmarks-conversion:0
    }

    # pep|legacy as last chosen (kept in the store across restarts), ""
    # before any server answered.
    variable Storage ""
    variable StorageLoaded 0
    # This session's disco#info answer is awaited, and the store the
    # session's fetch went to before it ("" for none yet).
    variable AwaitInfo 0
    variable FetchedFrom ""
    # Legacy: the private XML list was fetched this session; the children
    # of its <storage/> that are no conference of ours, written back as
    # they came; the rooms changed before the fetch landed, and the
    # answers waiting on the write that follows it.
    variable LegacyFetched 0
    variable LegacyKept {}
    variable LegacyTouched {}
    variable LegacyWaiting {}

    method Storage {} {
        if {!$StorageLoaded} {
            set StorageLoaded 1
            set stored [[$self S] module_get_text [$self A] bookmarks storage]
            if {$stored in {pep legacy}} { set Storage $stored }
        }
        return $Storage
    }

    method Legacy {} { expr {[$self Storage] eq "legacy"} }

    tackymethod storage {args} {
        set s [$self Storage]
        if {$s eq ""} { return unknown }
        return $s
    }

    # pep, legacy, or "" for an answer that says neither.
    proc ChooseStorage {pep features} {
        if {$pep eq "unknown"} { return "" }
        foreach f $PEP_BOOKMARK_FEATURES {
            if {$f in $features} { return pep }
        }
        if {$pep eq "supported"
                && "http://jabber.org/protocol/pubsub#publish-options" in $features} {
            return pep
        }
        return legacy
    }

    method OnOwnInfo {args} {
        set chosen [ChooseStorage [dict get $args -pep] [dict get $args -features]]
        if {$chosen ne "" && $chosen ne [$self Storage]} {
            if {$chosen eq "legacy"} {
                jlog inform "bookmarks: the server has no PEP bookmarks;\
                    keeping them in private XML storage (XEP-0048)"
            }
            set Storage $chosen
            [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] \
                bookmarks storage $chosen]]
        }
        if {!$AwaitInfo} return
        set AwaitInfo 0
        set now [expr {[$self Legacy] ? "legacy" : "pep"}]
        if {$FetchedFrom ne $now} {
            if {$now eq "pep"} { $self RetryPending }
            $self request
        }
    }

    # -- writes the server has not confirmed --------------------------------
    #
    # The local copy is the truth for a room until the server has answered
    # its write: a publish on a server that refuses publish-options is four
    # round trips (pubsub.tcl publishPrivate), and a disconnect, a timeout or
    # the app's end between them left the server without the bookmark, and
    # the next stream's fetch then dropped the local row too. So every write
    # is noted (module bookmarks, key pending: room -> {op publish|retract
    # seq N}, kept in the store, so a restart has it) until the server
    # answers it; the next stream sends it again before its fetch, and a
    # fetch lays the noted rooms over what it brings: a pending publish keeps
    # the local row, a pending retract keeps it gone. An answer settles only
    # the write it answers (its seq), so a newer write of the room stays
    # noted; a refusal settles it too (the server has said no, and the next
    # fetch is the truth), except one of type wait -- the iq's own timeout,
    # a server that asks to come back later -- and an undefined-condition,
    # which is what our own iq layer answers for a request it gave up on
    # (iq failAll: the account disabled or handed to another client), so
    # those are tried again.
    variable Pending {}
    variable PendingLoaded 0
    variable PendingSeq 0
    # One write of a room on PEP at a time. Busy: the write on the wire
    # (room -> seq), a publish chain or a retract; Next: the write waiting
    # behind it (room -> {op seq command onerror}), the latest asked, a
    # newer one superseding it (its caller hears ""). A publish chain is up
    # to four round trips (pubsub.tcl publishPrivate), and a retract of the
    # same room sent meanwhile could reach the server before the chain's
    # last publish, which would put the item back; a second
    # publish beside the first could land before the first's last step,
    # and a publish beside a retract before the retract, where the server
    # does not take one account's requests in order. A chain with a write
    # behind it goes no further than the step on the wire (Live), and the
    # write goes once that step has its answer, whatever the answer.
    variable Busy {}
    variable Next {}
    # The row a room had before the publish asked last (room -> {seq row},
    # row "" for a room that was new): what a refusal puts back (Restore).
    variable Prior {}

    method PendingAll {} {
        if {!$PendingLoaded} {
            set PendingLoaded 1
            set stored [[$self S] module_get_text [$self A] bookmarks pending]
            set Pending {}
            if {[catch {dict size $stored}]} { set stored {} }
            dict for {jid w} $stored {
                if {![jid valid $jid] || [catch {dict get $w op} op]
                        || $op ni {publish retract}} continue
                set seq [dict getdef $w seq 0]
                if {![string is entier -strict $seq]} { set seq 0 }
                if {$seq > $PendingSeq} { set PendingSeq $seq }
                dict set Pending [jid norm $jid] [dict create op $op seq $seq]
            }
        }
        return $Pending
    }

    method SavePending {} {
        [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] \
            bookmarks pending $Pending]]
    }

    # Note a write of $jid ($op publish or retract): its seq, for the answer.
    method MarkPending {jid op} {
        $self PendingAll
        set seq [incr PendingSeq]
        dict set Pending $jid [dict create op $op seq $seq]
        $self SavePending
        return $seq
    }

    # The server answered write $seq of $jid with $stanza.
    # 1 when that settled the room's noted write.
    method Settled {jid seq stanza} {
        if {[xsearch $stanza -get @type] eq "error"
                && ([xsearch $stanza error -get @type] eq "wait"
                    || [$self ErrorCondition $stanza] eq "undefined-condition")} { return 0 }
        $self PendingAll
        if {![dict exists $Pending $jid] || [dict get $Pending $jid seq] ne $seq} { return 0 }
        dict unset Pending $jid
        $self SavePending
        return 1
    }

    # A publish the server refused for good: the row goes back to what it
    # was before the write
    # asked here (`item`'s Prior), none for a room that was new, and the
    # host hears <Changed> beside the refusal its -onerror gets. Left in
    # place, the row would go out again with the next whole-list write of
    # private XML storage, refused again, or reach a later server that
    # takes it, a write the user had been told failed. Only the write the
    # refusal answers, and only when nothing newer of the room waits.
    method Restore {jid seq} {
        if {![dict exists $Prior $jid] || [dict get $Prior $jid seq] ne $seq} return
        set row [dict get $Prior $jid row]
        dict unset Prior $jid
        if {$row eq ""} {
            if {[$self Row $jid] eq ""} return
            $self Delete $jid
            $client emit bookmarks <Changed> -action remove -jid $jid
            return
        }
        $self Put $row
        $client emit bookmarks <Changed> -action update -jid $jid
    }

    # A fresh stream on PEP: every write still unanswered goes again, before
    # the fetch (OnResult keeps the rooms meanwhile). Private XML writes
    # them with its fetch's write-back (OnLegacyResult).
    method RetryPending {} {
        dict for {jid w} [$self PendingAll] {
            if {[dict get $w op] eq "retract"} {
                $self Retract $jid [$self MarkPending $jid retract] "" [list jlog warn]
                continue
            }
            set row [$self Row $jid]
            if {$row eq ""} {
                dict unset Pending $jid
                $self SavePending
                continue
            }
            array unset bm
            array set bm $row
            $self Publish bm "" [list jlog warn]
        }
    }

    # A write of $jid asked while another is on the wire: it waits for that
    # one's answer, and supersedes any write already waiting. A publish
    # keeps the row it was asked with ($row): the room's own events of the
    # writes before it may come back meanwhile, and are not what it says.
    method Queue {jid op seq command onerror {row ""}} {
        if {[dict exists $Next $jid]} {
            set old [dict get $Next $jid]
            dict unset Next $jid
            if {[dict get $old command] ne ""} { {*}[dict get $old command] "" }
        }
        dict set Next $jid [dict create op $op seq $seq command $command onerror $onerror \
            row $row]
    }

    # Whether publish $seq of $jid goes on with its chain: it is still the
    # room's write on the wire, and nothing waits behind it.
    method Live {jid seq} {
        expr {[dict exists $Busy $jid] && [dict get $Busy $jid] eq $seq
            && ![dict exists $Next $jid]}
    }

    # Write $seq of $jid has its answer: the write waiting behind it goes.
    method Done {jid seq} {
        if {![dict exists $Busy $jid] || [dict get $Busy $jid] ne $seq} return
        dict unset Busy $jid
        if {![dict exists $Next $jid]} return
        set w [dict get $Next $jid]
        dict unset Next $jid
        if {[dict get $w op] eq "retract"} {
            $self SendRetract $jid [dict get $w seq] [dict get $w command] [dict get $w onerror]
            return
        }
        $self SendPublish [dict get $w row] [dict get $w seq] [dict get $w command] \
            [dict get $w onerror]
    }

    # XEP-0402: a server that keeps XEP-0048 clients' bookmarks in step
    # with these announces #compat on the account.
    tackymethod compat {args} {
        return [$client pubsub ownFeature urn:xmpp:bookmarks:1#compat]
    }

    # Return full list of bookmarks from local store, with derived
    # room_state/room_reason/room_error per item.
    tackymethod get {args} {
        lmap row [$self Rows] { $self Shape $row }
    }

    # One room's item as `get` gives it, "" for none (chatlist.tcl): read by
    # its key, not found in the whole list.
    method itemOf {jid} {
        set row [$self Row $jid]
        if {$row eq "" || [dict get $row jid] ne $jid} { return "" }
        $self Shape $row
    }

    method Shape {row} {
        set jid [dict get $row jid]
        list jid $jid name [dict get $row name] \
            autojoin [dict get $row autojoin] nick [dict get $row nick] \
            password [dict get $row password] \
            pinned [PinnedIn [dict get $row extensions]] \
            listed [$self Listed $jid [dict get $row extensions]] \
            groups [FoldersIn [dict get $row extensions]] \
            notification [NotifyResolve [dict get $row extensions] {*}[$self OwnIdentity]] \
            {*}[$self StateOf $jid]
    }

    # {room_state S room_reason R room_error E} of a room, bookmarked or
    # not: its fields in `get` and in the chat list's row.
    method StateOf {jid} {
        list room_state [$self RoomState $jid] \
            room_reason [$self ResolveMucReason $jid] \
            room_error [$self ResolveMucError $jid]
    }

    # ---- the local copy: one PEP item per room under our own bookmarks node ----

    variable NODE urn:xmpp:bookmarks:1

    method S {} { $client store }
    method A {} { $client account_id }

    # Every bookmark as {jid name autojoin nick password extensions}, in
    # JID order.
    method Rows {} {
        set out {}
        foreach {id payload} [[$self S] pep_items [$self A] [$client bare] $NODE] {
            lappend out [BookmarkFromPayload $payload]
        }
        return $out
    }

    # One bookmark, or "".
    method Row {jid} {
        set payload [[$self S] pep_item [$self A] [$client bare] $NODE $jid]
        if {$payload eq ""} { return "" }
        return [BookmarkFromPayload $payload]
    }

    proc BookmarkFromPayload {bytes} {
        dict merge {jid "" name "" autojoin 0 nick "" password "" extensions ""} \
            [encoding convertfrom utf-8 $bytes]
    }

    method PutOp {bm} {
        ::tacky::core::storage::op_pep_put [$self A] [$client bare] $NODE [dict get $bm jid] \
            [encoding convertto utf-8 $bm]
    }
    method Put {bm} { [$self S] commit [list [$self PutOp $bm]] }
    method Delete {jid} {
        [$self S] commit [list [::tacky::core::storage::op_pep_remove [$self A] [$client bare] $NODE $jid]]
    }

    # Request all bookmarks from server
    method request {args} {
        if {[$self Legacy]} {
            $client iq request -type get \
                -payload [j query -ns $NS_PRIVATE { j storage -ns $NS_LEGACY }] \
                -command [mymethod OnLegacyResult [dict getdef $args -command ""] \
                    [tacky_onerror $client bookmarks request \
                            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
            return
        }
        $client iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1
            }] -command [mymethod OnResult [dict getdef $args -command ""] \
                [tacky_onerror $client bookmarks request \
                        [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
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

        # A new bookmark takes the default nick; one another device
        # published without a nick keeps none (a join falls back to the
        # default anyway), so republishing it adds nothing it lacked.
        if {$bm(nick) eq "" && !$existed} {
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
        if {$existed && [dict get $row autojoin] && !$bm(autojoin)} { $self NotWanted $bm(jid) }
        $self AutojoinOne $bm(jid) 0
        $self Publish bm [dict getdef $args -command ""] [tacky_onerror $client bookmarks item \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]] $row
    }

    # Publish one bookmark (the array named $bmVar) as its own item, with the
    # node's publish-options; the server's answer goes to $command (with "")
    # or $onerror, and a refusal with no $onerror raises (OnPublishResult).
    # XEP-0060 allows one item per publish, and without the options a server
    # may create the node open to anyone: pubsub publishPrivate refuses a
    # server without publish-options, and recovers a precondition-not-met
    # (a node configured otherwise, a server that will not take max) by
    # configuring the node, never by publishing bare.
    method Publish {bmVar {command ""} {onerror ""} {prior -}} {
        upvar 1 $bmVar bm
        set seq [$self MarkPending $bm(jid) publish]
        if {$prior ne "-"} {
            dict set Prior $bm(jid) [dict create seq $seq row $prior]
        } else {
            dict unset Prior $bm(jid)
        }
        if {[$self Legacy]} {
            $self WriteLegacy $bm(jid) [mymethod OnPublishResult $bm(jid) $command $onerror $seq]
            return
        }
        if {[dict exists $Busy $bm(jid)]} {
            $self Queue $bm(jid) publish $seq $command $onerror [array get bm]
            return
        }
        $self SendPublish [array get bm] $seq $command $onerror
    }

    method SendPublish {row seq command onerror} {
        array set bm $row
        dict set Busy $bm(jid) $seq
        $client pubsub publishPrivate urn:xmpp:bookmarks:1 [$self BookmarkItemNode bm] \
            {pubsub#persist_items true pubsub#max_items max
             pubsub#send_last_published_item never pubsub#access_model whitelist} \
            [mymethod OnPublishResult $bm(jid) $command $onerror $seq] \
            [mymethod Live $bm(jid) $seq]
    }

    # The publish/retract IQs above are otherwise fire-and-forget (no
    # -command means the default no-op in iq.tcl silently swallows an error
    # response), which let a failed retract go completely unnoticed: the
    # local row was already gone, so the only sign was the bookmark
    # reappearing from the next `bookmarks request` full refresh, as if the
    # removal had never happened. Raising here instead routes the failure
    # through the normal bgerror -> `error <Background>` path (see
    # tacky/xmpp/client/client.tcl's ::tacky_bg), which the frontend already surfaces.
    method OnPublishResult {jid command onerror seq stanza} {
        set settled 0
        if {$seq ne ""} { set settled [$self Settled $jid $seq $stanza] }
        # A chain cut short by a newer write of the room: that write is
        # the room's now, and says what became of it.
        set superseded [expr {[dict exists $Busy $jid] && [dict get $Busy $jid] eq $seq
            && [dict exists $Next $jid]}]
        $self Done $jid $seq
        if {$superseded || [xsearch $stanza -get @type] ne "error"} {
            if {[dict exists $Prior $jid] && [dict get $Prior $jid seq] eq $seq} {
                dict unset Prior $jid
            }
            if {$command ne ""} { {*}$command "" }
            return
        }
        if {$settled} { $self Restore $jid $seq }
        set msg "Could not save bookmark for $jid: [$self ErrorCondition $stanza]"
        if {$onerror ne ""} { {*}$onerror $msg; return }
        error $msg
    }

    # The server's answer goes to $command (with "") or $onerror, as
    # OnPublishResult's does; a refusal with no $onerror raises.
    method OnRetractResult {jid command onerror seq stanza} {
        $self Settled $jid $seq $stanza
        $self Done $jid $seq
        # item-not-found is the removal done: the item is not
        # there, because a publish chain the remove cut short never put it
        # on the server (Openfire) or another device removed it first.
        if {[xsearch $stanza -get @type] ne "error"
                || [$self ErrorCondition $stanza] eq "item-not-found"} {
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
    # A join of the library's own (autojoin: GATE 1) goes through
    # muc JoinIfExists, which does not join -- and so does not create -- a
    # room whose disco#info says it does not exist (a destroyed room whose
    # bookmark is left); one the host asked for (force_join, `item` turning
    # autojoin on) joins as `muc join` does.
    method Join {jid nick password {gate 0}} {
        if {$nick eq ""} {
            set nick [$self default_nick]
        }
        set how [expr {$gate ? "JoinIfExists" : "join"}]
        if {$password ne ""} {
            $client muc $how -jid $jid -nick $nick -password $password
        } else {
            $client muc $how -jid $jid -nick $nick
        }
    }

    # Get or set the default nickname for new bookmarks.
    # Falls back to JID username if unset.
    tackymethod default_nick {args} {
        if {[dict exists $args -nick]} {
            set newNick [dict get $args -nick]
            [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] \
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
        dict unset Unwanted $opts(-jid)
        dict set mucStatus $opts(-jid) joining
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
    }

    method OnMucJoined {args} {
        array set opts {-jid ""}
        array set opts $args
        $self ForgetJoinRetry $opts(-jid)
        dict unset JoinFailedAt $opts(-jid)
        dict set JoinedAt $opts(-jid) [tacky::clock milliseconds]
        dict set mucStatus $opts(-jid) joined
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
    }

    # A refusal in a room we are in (a nick change or a status the room
    # turned down) leaves us in it: only a join that failed is a failure.
    method OnMucError {args} {
        array set opts {-jid "" -error "" -stanza ""}
        array set opts $args
        if {[catch {$client muc is_joined -jid $opts(-jid)} in] == 0 && $in} return
        dict set mucStatus $opts(-jid) error
        dict set mucReason $opts(-jid) $opts(-error)
        $self EmitRoomState $opts(-jid)
        $self RetryJoinLater $opts(-jid) $opts(-error) $opts(-stanza)
    }

    # A failed join of an autojoin room, asked again later (JoinRetry) when
    # what refused it may pass: an error typed wait, or any condition but
    # the room's decisions (JoinRetryFinal; not-authorized too when it
    # refused the bookmark's password, or the room says it wants one: its
    # disco#info's muc_passwordprotected). Nor a join whose CAPTCHA was the
    # user's to answer (captcha HostAsked). A room not asked again by itself
    # is told as bookmarks:<JoinOver> (message.tcl fails what waited for it).
    method RetryJoinLater {jid condition stanza} {
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid]} return
        set row [$self Row $jid]
        if {$row eq "" || ![dict get $row autojoin]} return
        dict set JoinFailedAt $jid [tacky::clock milliseconds]
        # A join whose CAPTCHA went to the user (an image, no proof of work
        # we solve), unanswered or answered wrong: asked again, it would put
        # a fresh challenge before the user at every step of the wait. The
        # user's own join is the next.
        if {![catch {$client captcha HostAsked $jid} asked] && $asked} {
            jlog inform "$jid: the join failed ($condition) on a CAPTCHA the user was asked; not joined again"
            $self JoinOver $jid $condition $stanza
            return
        }
        set type ""
        if {$stanza ne ""} { set type [xsearch $stanza error -get @type] }
        if {$type ne "wait"} {
            if {$condition in $JoinRetryFinal} {
                # Unless the room is a gateway's (GatewayFailed).
                set over [mymethod JoinOver $jid $condition $stanza]
                if {$condition ni {item-not-found gone}} { {*}$over }
                if {[catch {$client roster IfGateway [jid domain $jid] \
                        [mymethod GatewayJoinFailed $jid $condition $stanza] \
                        [if {$condition in {item-not-found gone}} {string cat $over} else {list apply {{} {}}}]}]
                        && $condition in {item-not-found gone}} { {*}$over }
                return
            }
            if {$condition eq "not-authorized" && ([dict get $row password] ne ""
                    || [$self WantsPassword $jid])} {
                $self JoinOver $jid $condition $stanza
                return
            }
        }
        # A join out of turn (JoinSoon) failed too: the wait that runs stands.
        if {[dict getdef $JoinRetry $jid timer ""] ne ""} return
        set n [dict getdef $JoinRetry $jid n 0]
        set steps $JoinRetryMs
        if {$condition in $JoinSoonFor} { set steps [concat $JoinSoonMs $steps] }
        set wait [Spread [lindex $steps [expr {min($n, [llength $steps] - 1)}]]]
        jlog inform "$jid: the join failed ($condition); joining again in [expr {$wait / 1000}] s"
        dict set JoinRetry $jid [dict create n [expr {$n + 1}] \
            timer [tacky::clock after $wait [mymethod RetryJoinNow $jid]]]
    }

    # WAIT, and up to JoinSpread of it more.
    proc Spread {wait} {
        expr {$wait + int(rand() * $::tacky_bookmarks::JoinSpread * $wait)}
    }

    # No more joins of the autojoin room $jid by itself: what waited to be
    # sent there is told so, with the refusal's words.
    method JoinOver {jid condition {stanza ""}} {
        $self CancelRoom $jid
        dict set Unwanted $jid 1
        set text [if {$stanza ne ""} {dict get [stanza_error $stanza] text}]
        if {$text eq ""} { set text [$self JoinErrorText $condition] }
        $client bus publish bookmarks:<JoinOver> -jid $jid -condition $condition -text $text
    }

    # Every timer that would join room $jid by itself, stopped: the retry of a
    # failed join (its count stays), the rejoin after a removal, the join asked
    # out of turn. The one place that knows them all.
    method CancelRoom {jid} {
        foreach timers {JoinSoonTimers RejoinLater} {
            if {![dict exists [set $timers] $jid]} continue
            tacky::clock after cancel [dict get [set $timers] $jid]
            dict unset $timers $jid
        }
        if {[dict exists $JoinRetry $jid]} {
            tacky::clock after cancel [dict get $JoinRetry $jid timer]
            dict set JoinRetry $jid timer ""
        }
    }

    # The user does not want to be in $jid any more, or another device of
    # theirs does not (left, its bookmark removed, its autojoin switched off):
    # no timer joins it, and if we are out of it already, what waited for it
    # is told.
    method NotWanted {jid} {
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid]} return
        $self ForgetJoinRetry $jid
        if {[$self InOrJoining $jid]} return
        dict set Unwanted $jid 1
        $client bus publish bookmarks:<JoinOver> -jid $jid -condition not-in-room -text "You left this room"
    }

    # Whether we mean to be in $jid without being asked: its bookmark's
    # autojoin, and nothing since that ended the wish (Unwanted).
    method Wants {jid} {
        expr {[$self autojoin -jid $jid] in {1 true} && ![dict exists $Unwanted $jid]}
    }

    # Whether the autojoin room $jid is out for now: a join of it failed and
    # the next is waiting its turn, or a rejoin after a removal is.
    method JoinWaits {jid} {
        expr {[dict getdef $JoinRetry $jid timer ""] ne "" || [dict exists $RejoinLater $jid]}
    }

    # The autojoin room $jid is wanted now (the user writes to it, or it
    # refused a line as from outside): joined at once, unless we are in it or
    # joining; JoinAgainMs after its last join failed when that was sooner, so
    # a burst of lines asks once; RejoinSpacingMs after it last took us, as a
    # rejoin after a removal (JoinedAt).
    method JoinSoon {jid} {
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid] || ![$self Wants $jid]
                || [$self InOrJoining $jid]} return
        set since [expr {[tacky::clock milliseconds] - [dict getdef $JoinedAt $jid 0]}]
        if {$since < $RejoinSpacingMs} {
            if {![dict exists $RejoinLater $jid]} {
                dict set RejoinLater $jid [tacky::clock after [expr {$RejoinSpacingMs - $since}] \
                    [mymethod RejoinNow $jid]]
            }
            return
        }
        if {[dict exists $JoinFailedAt $jid]
                && [tacky::clock milliseconds] - [dict get $JoinFailedAt $jid] < $JoinAgainMs} {
            if {![dict exists $JoinSoonTimers $jid]} {
                dict set JoinSoonTimers $jid [tacky::clock after $JoinAgainMs [mymethod JoinSoonNow $jid]]
            }
            return
        }
        $self AutojoinOne $jid
    }

    method JoinSoonNow {jid} {
        dict unset JoinSoonTimers $jid
        $self AutojoinOne $jid
    }

    # A gateway's room refused for good (RetryJoinLater): noted for the
    # gateway's return, and joined again after GatewayRetryMs when it was
    # item-not-found or gone. Not when the bookmark has turned autojoin
    # off meanwhile, or the room took us in the meantime.
    method GatewayJoinFailed {jid condition {stanza ""}} {
        set row [$self Row $jid]
        if {$row eq "" || ![dict get $row autojoin] || [$self InOrJoining $jid]} return
        dict set GatewayFailed $jid $condition
        if {$condition ni {item-not-found gone}} {
            jlog inform "$jid: the gateway refused the join ($condition); joined again when the gateway is back"
            return
        }
        set n [dict getdef $JoinRetry $jid n 0]
        tacky::clock after cancel [dict getdef $JoinRetry $jid timer ""]
        if {$n >= [llength $GatewayRetryMs]} {
            dict set JoinRetry $jid [dict create n $n timer ""]
            jlog inform "$jid: the gateway still says $condition; joined again when the gateway is back"
            $self JoinOver $jid $condition $stanza
            return
        }
        set wait [lindex $GatewayRetryMs $n]
        jlog inform "$jid: the gateway said $condition (its groups loading, or the link gone); joining again in [expr {$wait / 1000}] s"
        dict set JoinRetry $jid [dict create n [expr {$n + 1}] \
            timer [tacky::clock after $wait [mymethod RetryJoinNow $jid]]]
    }

    # presence <Changed>: a gateway's presence available after it was not
    # (a link again, the gateway back from a restart) joins its rooms
    # noted in GatewayFailed at once. Every service's state is kept, so the
    # first word of a gateway that went away is seen as its return; a
    # disconnect (-action clear) forgets them all.
    method GatewayPresence {args} {
        if {![dict exists $args -jid]} {
            set GatewayOnline {}
            return
        }
        set gw [dict get $args -jid]
        if {[catch {jid norm [jid bare $gw]} gw] || [jid username $gw] ne ""} return
        set on [expr {![catch {$client presence is_online -jid $gw} on] && $on}]
        set was [dict exists $GatewayOnline $gw]
        if {!$on} {
            dict unset GatewayOnline $gw
            return
        }
        dict set GatewayOnline $gw 1
        if {!$was} { $self GatewayBack $gw "its presence is available" }
    }

    # search <Linked>: a registration with gateway -jid completed.
    method GatewayLinked {args} {
        set gw [dict getdef $args -jid ""]
        if {$gw eq "" || [catch {jid norm [jid bare $gw]} gw]} return
        $self GatewayBack $gw "registered with it"
    }

    # Every room of gateway GW noted as refused (GatewayFailed) joined
    # again now, each with its retries started over.
    method GatewayBack {gw why} {
        set rooms {}
        dict for {jid condition} $GatewayFailed {
            if {[jid domain $jid] eq $gw} { lappend rooms $jid }
        }
        if {![llength $rooms]} return
        jlog inform "gateway $gw: $why; joining its [llength $rooms] refused rooms again"
        foreach jid $rooms {
            $self ForgetJoinRetry $jid
            $self AutojoinOne $jid
        }
    }

    method WantsPassword {jid} {
        if {[catch {$client muc room_info -jid $jid} info]} { return 0 }
        dict getdef $info password_protected 0
    }

    # The wait is over: the room joined as the bookmark asks (AutojoinOne:
    # still autojoin, not in it or joining it already). The count stays
    # for the next failure's wait; <Joined> clears it.
    method RetryJoinNow {jid} {
        if {![dict exists $JoinRetry $jid]} return
        dict set JoinRetry $jid timer ""
        $self AutojoinOne $jid
    }

    method ForgetJoinRetry {jid} {
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid]} return
        dict unset GatewayFailed $jid
        $self CancelRoom $jid
        dict unset JoinRetry $jid
    }

    method CancelJoinRetries {} {
        dict for {jid r} $JoinRetry { tacky::clock after cancel [dict get $r timer] }
        set JoinRetry {}
        dict for {jid t} $JoinSoonTimers { tacky::clock after cancel $t }
        set JoinSoonTimers {}
        set JoinFailedAt {}
        set JoinedAt {}
        set Unwanted {}
        set GatewayFailed {}
    }


    method OnMucLeft {args} {
        array set opts {-jid "" -involuntary 0 -codes {}}
        array set opts $args
        dict set mucStatus $opts(-jid) left
        dict unset mucReason $opts(-jid)
        $self EmitRoomState $opts(-jid)
        # Left by us: no failed join of it is asked again.
        if {!$opts(-involuntary)} {
            $self ForgetJoinRetry $opts(-jid)
            dict set Unwanted $opts(-jid) 1
        }
        # A join that failed (-failed) is no removal.
        if {$opts(-involuntary) && ![dict getdef [array get opts] -failed 0]} {
            $self RejoinAfterRemoval $opts(-jid) $opts(-codes)
        }
    }

    # Re-enter a room the server put us out of, but only where being out is
    # a failure rather than a decision: a ban, a kick and a room turning
    # members-only are decisions to respect. AutojoinOne carries the rest of
    # the policy - it re-enters only an autojoin room we are not already in.
    method RejoinAfterRemoval {jid codes} {
        # 307 beside 333 is no kick: the room removed us over a technical
        # error, and XEP-0045 ("Service removes user because of error
        # response") recommends the client "ignore the 307 code if a 333
        # status code is present".
        if {333 in $codes} { set codes [lsearch -all -inline -not -exact $codes 307] }
        foreach code {301 307 321 322} {
            if {$code in $codes} {
                $self JoinOver $jid [expr {$code == 322 ? "registration-required" : "forbidden"}]
                return
            }
        }
        set now [tacky::clock milliseconds]
        if {[dict exists $mucRejoined $jid]
                && $now - [dict get $mucRejoined $jid] < $RejoinSpacingMs} {
            if {[dict exists $RejoinLater $jid]} return
            set wait [expr {$RejoinSpacingMs - ($now - [dict get $mucRejoined $jid])}]
            jlog inform "$jid: put out again within [expr {$RejoinSpacingMs / 1000}] s of re-entering; re-entering in [expr {$wait / 1000}] s"
            dict set RejoinLater $jid [tacky::clock after $wait [mymethod RejoinNow $jid]]
            return
        }
        dict set mucRejoined $jid $now
        $self AutojoinOne $jid
    }

    method RejoinNow {jid} {
        dict unset RejoinLater $jid
        dict set mucRejoined $jid [tacky::clock milliseconds]
        $self AutojoinOne $jid
    }

    method CancelRejoins {} {
        dict for {jid t} $RejoinLater { tacky::clock after cancel $t }
        set RejoinLater {}
    }

    # A MUX channel with no XEP-0045 face (muc refuses its join): no
    # XEP-0045 state of its own, an earlier refusal's error and its retry
    # dropped, so the row's state is its membership's again.
    method ForgetRoomState {jid} {
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid]} return
        $self ForgetJoinRetry $jid
        dict unset mucStatus $jid
        dict unset mucReason $jid
        $self EmitRoomState $jid
    }

    method EmitRoomState {jid} {
        $client emit bookmarks <RoomState> -jid $jid \
            -state [$self RoomState $jid] -reason [$self ResolveMucReason $jid] \
            -error [$self ResolveMucError $jid]
    }

    method OnDisconnect {args} {
        # Out of every room with the stream, and each that read otherwise
        # is told so (TellDropped): a host that went by the last
        # <RoomState> or row had it `joined` still after an `account
        # disable` (issue #144). On idle, once every module has heard the
        # <Disconnect>: muc, asked for the row, still had us in the room.
        dict for {jid -} $mucStatus {
            if {[$self RoomState $jid] ne "idle"} { dict set Dropped $jid 1 }
        }
        set mucStatus {}
        set mucReason {}
        if {[dict size $Dropped] && $DroppedToken eq ""} {
            set DroppedToken [tacky::clock after idle [mymethod TellDropped]]
        }
        set mucRejoined {}
        $self CancelRejoins
        $self CancelJoinRetries
        set AwaitInfo 0
        # The next session fetches private XML again before writing it;
        # changes made meanwhile wait for that fetch (WriteLegacy).
        set LegacyFetched 0
        # The stream's requests are answered by now or never will be, and
        # a chain of it goes no further (Live): a write waiting behind one
        # stays noted (RetryPending sends it on the next stream) and its
        # caller hears what a cut-off write says.
        set Busy {}
        set cut $Next
        set Next {}
        set gone [j iq -type error {
            j error -type cancel {
                j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        # One that raises (no -onerror) keeps neither the others nor the
        # rest of <Disconnect> from theirs.
        dict for {jid w} $cut {
            set on [expr {[dict get $w op] eq "retract" ? "OnRetractResult" : "OnPublishResult"}]
            if {[catch {$self $on $jid [dict get $w command] [dict get $w onerror] \
                    [dict get $w seq] $gone} err]} {
                tacky::clock after idle [list error $err]
            }
        }
    }

    # The rooms a <Disconnect> took us out of, not told yet, and the idle
    # call that tells them, each with the state it has by then.
    variable Dropped {}
    variable DroppedToken ""
    method TellDropped {} {
        set DroppedToken ""
        set rooms [dict keys $Dropped]
        set Dropped {}
        foreach jid $rooms { $self EmitRoomState $jid }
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

    # The stanza error condition the join failed with ("" unless the room
    # is in `error`), for a host that words the reason itself.
    method ResolveMucError {jid} {
        if {[dict exists $mucReason $jid]} {
            return [dict get $mucReason $jid]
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
            nick-not-accepted       { return "The server does not accept this nickname" }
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

    # Remove a bookmark, leaving the room first if in it or joining it unless
    # -leave 0 asks to just unstar it and stay.
    method remove {args} {
        array set opts {-leave 1}
        array set opts $args
        set jid [jid norm [jid bare $opts(-jid)]]
        set doLeave [expr {$opts(-leave) ni {0 false}}]
        if {$doLeave && [$self InOrJoining $jid]} {
            $client muc leave -jid $jid
        }
        # Left and unbookmarked, the room's people go too.
        if {$doLeave} { catch {$client muc ForgetPeople $jid} }

        $self Delete $jid
        $self NotWanted $jid
        $client emit bookmarks <Changed> -action remove -jid $jid
        set seq [$self MarkPending $jid retract]
        # A refusal reaches the caller's -onerror, else error <MethodError> (tacky_onerror).
        set onerror [tacky_onerror $client bookmarks remove \
            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]

        if {[$self Legacy]} {
            $self WriteLegacy $jid [mymethod OnRetractResult $jid \
                [dict getdef $args -command ""] $onerror $seq]
            return
        }
        $self Retract $jid $seq [dict getdef $args -command ""] $onerror
    }

    # Retract $jid on PEP once no other write of it is on the wire.
    method Retract {jid seq command onerror} {
        if {[dict exists $Busy $jid]} {
            $self Queue $jid retract $seq $command $onerror
            return
        }
        $self SendRetract $jid $seq $command $onerror
    }

    method SendRetract {jid seq command onerror} {
        dict set Busy $jid $seq
        $client iq request -type set \
            -command [mymethod OnRetractResult $jid $command $onerror $seq] -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j retract -node urn:xmpp:bookmarks:1 -notify true {
                    j item -id $jid
                }
            }]
    }

    # A tokened `request` hears $command with "" once the list is stored,
    # or $onerror with the refusal.
    method OnResult {command onerror stanza} {
        # Asked before the account said its list is in private XML: that
        # fetch has the list.
        if {[$self Legacy]} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        $self Fetched
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            $self NoteRefused $stanza
            if {$onerror ne ""} {
                {*}$onerror "Could not fetch bookmarks: [$self ErrorCondition $stanza]"
            }
            return
        }

        # One group: the old list goes and the new one lands together. A
        # room whose write the server has not answered keeps its local state
        # (PendingAll): the row, or its absence.
        set before [dict create]
        foreach row [$self Rows] { dict set before [dict get $row jid] $row }
        set fetched [dict create]
        xsearch $stanza pubsub items item -script itemNode {
            set jid [ItemJid $itemNode]
            if {$jid eq ""} continue
            dict set fetched $jid [$self ItemOp $jid $itemNode]
        }
        dict for {jid w} [$self PendingAll] {
            if {[dict get $w op] eq "retract"} {
                dict unset fetched $jid
            } elseif {[dict exists $before $jid]} {
                dict set fetched $jid [$self PutOp [dict get $before $jid]]
            }
        }
        set ops [list [::tacky::core::storage::op_pep_clear [$self A] [$client bare] $NODE]]
        lappend ops {*}[dict values $fetched]
        [$self S] commit $ops
        $self NoteFiled

        $client emit bookmarks <Changed> -action clear
        dict for {jid old} $before { $self FollowNick $jid $old }
        $self AutojoinAll
        if {$command ne ""} { {*}$command "" }
    }

    # The server answered the list's fetch, with the list, with none
    # (item-not-found: no node yet, a new account's) or with an error: an
    # internal bookmarks:<Fetched> on the bus, before what the answer
    # changes is told. The account's first archive walk waits for it
    # (message.tcl FirstWalk), not for a <Changed> an account with no
    # bookmarks never sees.
    method Fetched {} {
        $client bus publish bookmarks:<Fetched>
    }

    # Whether the account's list was ever read whole from the server, an
    # empty one included (module state bookmarks/filed): until then no row
    # here says nothing of a room (client.tcl CallInboxHints).
    method filed {} {
        expr {[[$self S] module_get_text [$self A] bookmarks filed] eq "1"}
    }

    method NoteFiled {} {
        if {[$self filed]} return
        [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] \
            bookmarks filed 1]]
    }

    # A fetch refused for good (no node yet, no such service, not allowed)
    # is a list read and empty; a wait-type error, a timeout, a dropped
    # request (iq.tcl's undefined-condition) or a server's own failure says
    # nothing of it.
    typevariable FINAL_ERRORS {
        item-not-found feature-not-implemented service-unavailable forbidden
        not-allowed not-authorized registration-required subscription-required
        not-acceptable bad-request
    }
    method NoteRefused {stanza} {
        if {[xsearch $stanza error -get @type] eq "wait"
                || [dict get [stanza_error $stanza] condition] ni $FINAL_ERRORS} return
        $self NoteFiled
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

        # Handle item publications. A room with a write of ours on the wire
        # (Busy) or waiting (Next) keeps its local row: that write is newer
        # than any event of the room that reaches us before its answer,
        # our own earlier writes' coming back included, and puts the server
        # right. Waiting only on Next, the echo of our earlier publish --
        # autojoin on -- landing while the next one (autojoin off, `leave`) is
        # on the wire would read as another device turning autojoin on, and
        # join the room the user had just left.
        xsearch $eventNode items item -script itemNode {
            set jid [ItemJid $itemNode]
            if {$jid eq "" || [$self Writing $jid]} continue

            set old [$self Row $jid]
            $self StoreItem $jid $itemNode
            if {$old ne ""} {
                $client emit bookmarks <Changed> -action update -jid $jid
                $self FollowNick $jid $old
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
            if {$jid eq "" || [$self Writing $jid]} continue
            if {[$self Row $jid] eq ""} continue

            $self Delete $jid
            $client emit bookmarks <Changed> -action remove -jid $jid
            $self LeaveIfJoined $jid
        }
    }

    # A write of ours of $jid is on the wire or waiting behind one.
    method Writing {jid} {
        expr {[dict exists $Busy $jid] || [dict exists $Next $jid]}
    }

    # Another device of ours changed our nick in a room through its
    # bookmark (`nick` here, Conversations' rename): in the room under the
    # bookmark's old nick, we take the new one too (XEP-0045 §7.6), so the
    # account's devices stay one name there. OLD is the row before the
    # change; our own change comes back with the row already saying so, and
    # a nick the service gave us instead (status 210) is left alone unless
    # the bookmark changes again. A room we are not in is joined under the
    # bookmark's nick when it is (Join).
    method FollowNick {jid old} {
        set row [$self Row $jid]
        if {$row eq ""} return
        set nick [dict get $row nick]
        if {$nick eq "" || $nick eq [dict get $old nick]} return
        if {[catch {$client muc is_joined -jid $jid} in] || !$in} return
        if {[$client muc my_nick -jid $jid] eq $nick} return
        $client muc nick -jid $jid -nick $nick
    }

    method LeaveIfJoined {jid} {
        if {[$self InOrJoining $jid]} {
            $client muc leave -jid $jid
        } else {
            $self NotWanted $jid
        }
    }

    # Every bookmark gone at once: the rows, then the rooms they kept us in.
    # A room with a write of ours on the wire or waiting keeps its row, as
    # an item event leaves it: that write reaches the server
    # after the purge and puts the bookmark back there.
    method DropAll {} {
        set gone {}
        set kept {}
        foreach row [$self Rows] {
            if {[$self Writing [dict get $row jid]]} {
                lappend kept [$self PutOp $row]
            } else {
                lappend gone [dict get $row jid]
            }
        }
        [$self S] commit [list [::tacky::core::storage::op_pep_clear [$self A] [$client bare] $NODE] {*}$kept]
        $client emit bookmarks <Changed> -action clear
        foreach jid $gone { $self LeaveIfJoined $jid }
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
                    # the row already is.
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
        NotifyPick [NotifyList $extNode] $category $type
    }

    # The settings of a raw `extensions` node, in its order: each
    # {LEVEL ?CATEGORY? ?TYPE?}.
    proc NotifyList {extNode} {
        set NS $NOTIFY_NS
        set out {}
        if {$extNode eq ""} { return $out }
        foreach notify [xsearch $extNode notify -ns $NS] {
            foreach setting [dict get $notify children] {
                # A child with no ns of its own is in <notify/>'s.
                if {[dict get $setting ns] ni [list $NS ""]} continue
                set tag [dict get $setting tag]
                if {$tag ni {always on-mention never}} continue
                set attrs [dict get $setting attrs]
                set cat [dict getdef $attrs identity-category ""]
                set type [dict getdef $attrs identity-type ""]
                lappend out [list $tag {*}[if {$type ne ""} {
                    list $cat $type
                } elseif {$cat ne ""} { list $cat }]]
            }
        }
        return $out
    }

    # The level of $settings (NotifyList) for (category, type).
    proc NotifyPick {settings category type} {
        set best 0
        set level unspecified
        foreach setting $settings {
            lassign $setting tag setCat setType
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
        return $level
    }

    # Is one of $settings (children of <notify/>) a setting every client
    # reads: one of the three with no selector, or an alpha1 one?
    proc HasUnscoped {settings} {
        set NS $NOTIFY_NS
        foreach setting $settings {
            if {[dict get $setting ns] ni [list $NS ""]
                    || [dict get $setting tag] ni {always on-mention never}} continue
            set attrs [dict get $setting attrs]
            if {![dict exists $attrs identity-category]} { return 1 }
            if {[IsLegacySelector [dict get $attrs identity-category] \
                    [dict getdef $attrs identity-type ""]]} { return 1 }
        }
        return 0
    }

    # Return a new `extensions` node with the (category, type) setting
    # replaced by $value, or removed if $value is "unspecified". Every
    # other setting, and every extension element from another client, is
    # preserved untouched (XEP-0402 4.2).
    proc NotifyMerge {extNode category type value} {
        set NS $NOTIFY_NS
        set otherExtChildren {}
        set otherSettings {}
        # What the setting we replace held (its <advanced/>), carried over
        # to the new one: XEP-0492 §3 MUST NOT delete or alter it.
        set kept {}
        # What an alpha1 conference/text setting held, which an unscoped
        # write replaces too: its <advanced/> goes over to the new one
        # when the setting it replaces had none of its own.
        set legacyKept {}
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
                        set setCat [if {[dict exists $attrs identity-category]} {dict get $attrs identity-category}]
                        set setType [if {[dict exists $attrs identity-type]} {dict get $attrs identity-type}]
                        if {$setCat eq $category && $setType eq $type} {
                            lappend kept {*}[dict get $setting children]
                            continue
                        }
                        if {$category eq "" && $type eq ""
                                && [IsLegacySelector $setCat $setType]} {
                            lappend legacyKept {*}[dict get $setting children]
                            continue
                        }
                        lappend otherSettings $setting
                    }
                } else {
                    lappend otherExtChildren $child
                }
            }
        }
        if {![llength $kept]} { set kept $legacyKept }
        set newSettings $otherSettings
        if {$value ne "unspecified"} {
            set attrs [dict create]
            if {$category ne ""} { dict set attrs identity-category $category }
            if {$type ne ""} { dict set attrs identity-type $type }
            lappend newSettings [dict create tag $value ns $NS attrs $attrs \
                body "" tail "" children $kept]
            # XEP-0492 §3 SHOULD: a scoped setting comes with a fallback
            # for every other client, the attribute-free one. Where the
            # bookmark has none (an alpha1 conference/text setting counts
            # as one, being read as it), the same value is written there.
            if {$category ne "" && ![HasUnscoped $otherSettings]} {
                lappend newSettings [dict create tag $value ns $NS attrs {} \
                    body "" tail "" children {}]
            }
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

    # What is known of the room's settings, for chatsync, which keeps it with
    # a level of the room's own: {listed 0|1 settings NotifyList}, or "" when
    # there is no bookmark here and the account's list was never read.
    method NotifySettings {jid} {
        set row [$self Row [jid norm [jid bare $jid]]]
        if {$row eq "" && ![$self filed]} { return "" }
        dict create listed [expr {$row ne ""}] \
            settings [expr {$row ne "" ? [NotifyList [dict get $row extensions]] : ""}]
    }

    # The level of such settings for this client.
    method NotifyLevel {settings} { NotifyPick $settings {*}[$self OwnIdentity] }

    tackymethod get_notification {args} {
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

    tackymethod set_notification {args} {
        set category [dict getdef $args -category ""]
        set type [dict getdef $args -type ""]
        if {$type ne "" && $category eq ""} {
            error "bookmarks set_notification: -type needs -category"
        }
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set value [dict get $args -value]
        if {$value ni {always on-mention never unspecified}} {
            error "bookmarks set_notification: -value must be\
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
            if {[$self Legacy]} continue
            array unset bm
            array set bm $row
            $self Publish bm
        }
        # Private XML is one document: one write carries every row.
        if {[llength $rows] && [$self Legacy]} {
            set jids [lmap row $rows { dict get $row jid }]
            $self WriteLegacy $jids [mymethod OnLegacyAllWritten \
                [lmap jid $jids { list $jid [$self MarkPending $jid publish] }]]
        }
    }

    # The write of every room ({jid seq} each) answered.
    method OnLegacyAllWritten {writes stanza} {
        foreach w $writes { $self Settled {*}$w $stanza }
        $self OnPublishResult "every room" "" "" "" $stanza
    }

    # -- XEP-0048 bookmarks in XEP-0049 private XML storage ---------------

    # The fetched <storage/>: its conferences become the rows (one group,
    # as a PEP fetch's), and the rest is kept for the next write. A room
    # changed here before the answer came keeps its local row (or stays
    # gone), and the whole list is written back with it.
    method OnLegacyResult {command onerror stanza} {
        if {![$self Legacy]} {
            if {$command ne ""} { {*}$command "" }
            return
        }
        $self Fetched
        if {[xsearch $stanza -get @type] eq "error"} {
            set condition [$self ErrorCondition $stanza]
            $self NoteRefused $stanza
            # item-not-found: nothing stored yet, an empty list.
            if {$condition ne "item-not-found"} {
                $self FailLegacyWaiting $stanza
                if {$onerror ne ""} {
                    {*}$onerror "Could not fetch bookmarks: $condition"
                }
                return
            }
            set stanza [j iq -type result]
        }
        set storage ""
        foreach q [xsearch $stanza query -ns $NS_PRIVATE] {
            foreach st [xsearch $q storage -ns $NS_LEGACY] { set storage $st }
        }
        set rows {}
        set kept {}
        if {$storage ne ""} {
            foreach child [dict get $storage children] {
                set row [LegacyRow $child]
                if {$row eq ""} {
                    lappend kept $child
                } else {
                    dict set rows [dict get $row jid] $row
                }
            }
        }
        # A write the server never answered (a disconnect, a restart) is
        # laid over the fetched list as a change made before it, and written.
        set unanswered {}
        dict for {jid w} [$self PendingAll] {
            if {![dict exists $LegacyTouched $jid]} {
                dict set LegacyTouched $jid 1
                lappend unanswered [list $jid [dict get $w seq]]
            }
        }
        if {[llength $unanswered]} {
            lappend LegacyWaiting [mymethod OnLegacyRetried $unanswered]
        }
        foreach jid [dict keys $LegacyTouched] {
            set local [$self Row $jid]
            if {$local eq ""} {
                dict unset rows $jid
            } else {
                dict set rows $jid $local
            }
        }
        set ops [list [::tacky::core::storage::op_pep_clear [$self A] [$client bare] $NODE]]
        foreach row [dict values $rows] { lappend ops [$self PutOp $row] }
        [$self S] commit $ops
        $self NoteFiled
        set LegacyKept $kept
        set LegacyFetched 1

        $client emit bookmarks <Changed> -action clear
        $self AutojoinAll
        if {[dict size $LegacyTouched]} {
            set LegacyTouched {}
            set waiting $LegacyWaiting
            set LegacyWaiting {}
            $self SendLegacy $waiting
        }
        if {$command ne ""} { {*}$command "" }
    }

    # One child of <storage/> as a row, or "" when it is none of ours to
    # read (a <url/>, another namespace, a conference with no usable jid):
    # that child is written back untouched. The conference's children
    # other than <nick/> and <password/> become the row's extensions.
    proc LegacyRow {el} {
        if {[dict get $el tag] ne "conference"
                || [dict get $el ns] ni [list "" $NS_LEGACY]} { return "" }
        set attrs [dict get $el attrs]
        set jid [dict getdef $attrs jid ""]
        if {![jid valid $jid] || [jid resource $jid] ne ""} { return "" }
        set row [dict create jid [jid norm $jid] name [dict getdef $attrs name ""] \
            autojoin [expr {[dict getdef $attrs autojoin ""] in {true 1} ? 1 : 0}] \
            nick "" password "" extensions ""]
        set others {}
        foreach c [dict get $el children] {
            if {[dict get $c tag] in {nick password}
                    && [dict get $c ns] in [list "" $NS_LEGACY]} {
                dict set row [dict get $c tag] [dict get $c body]
            } else {
                lappend others $c
            }
        }
        if {[llength $others]} {
            dict set row extensions [dict create tag extensions \
                ns urn:xmpp:bookmarks:1 attrs {} body "" tail "" children $others]
        }
        return $row
    }

    # The rooms $jids changed here: write the whole list, $command hearing
    # the answer. Before this session's fetch has landed the write waits
    # for it, so what the server kept is not written over.
    method WriteLegacy {jids command} {
        if {!$LegacyFetched} {
            foreach jid $jids { dict set LegacyTouched $jid 1 }
            lappend LegacyWaiting $command
            return
        }
        $self SendLegacy [list $command]
    }

    method OnLegacyRetried {writes stanza} {
        foreach w $writes { $self Settled {*}$w $stanza }
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog warn "bookmarks: rooms not saved: [$self ErrorCondition $stanza]"
        }
    }

    method SendLegacy {commands} {
        set rows [$self Rows]
        set kept $LegacyKept
        $client iq request -type set -payload [j query -ns $NS_PRIVATE {
            j storage -ns $NS_LEGACY {
                foreach row $rows {
                    set attrs [list -jid [dict get $row jid] \
                        -autojoin [expr {[dict get $row autojoin] ? "true" : "false"}]]
                    if {[dict get $row name] ne ""} {
                        lappend attrs -name [dict get $row name]
                    }
                    j conference {*}$attrs {
                        if {[dict get $row nick] ne ""} {
                            j nick -body [dict get $row nick]
                        }
                        if {[dict get $row password] ne ""} {
                            j password -body [dict get $row password]
                        }
                        set ext [dict get $row extensions]
                        if {$ext ne ""} {
                            foreach c [dict get $ext children] { j #as-is $c }
                        }
                    }
                }
                foreach c $kept { j #as-is $c }
            }
        }] -command [mymethod OnLegacyWritten $commands]
    }

    # Every change the write carried hears its answer; one that raises (a
    # refusal with no -onerror) does not keep the others from theirs.
    method OnLegacyWritten {commands stanza} {
        foreach command $commands {
            if {[catch {{*}$command $stanza} err]} {
                tacky::clock after idle [list error $err]
            }
        }
    }

    # The fetch failed: the writes waiting on it hear its refusal.
    method FailLegacyWaiting {stanza} {
        set waiting $LegacyWaiting
        set LegacyWaiting {}
        set LegacyTouched {}
        $self OnLegacyWritten $waiting $stanza
    }

    # Whether we are in $jid or a join of it is in flight: a room joining
    # already (a fresh stream's rejoin after <Left>, a join of the host's)
    # is neither joined a second time nor left behind by a removal. A room
    # we are leaving is neither: autojoin turned on before the room
    # answered the leave joins it again (muc `join` after a leave joins
    # for real).
    method InOrJoining {jid} {
        if {![catch {$client muc IsLeaving $jid} leaving] && $leaving} { return 0 }
        if {[$client muc is_joined -jid $jid]} { return 1 }
        expr {![catch {$client muc IsJoining $jid} joining] && $joining}
    }

    method AutojoinAll {} {
        foreach row [$self Rows] {
            if {![dict get $row autojoin]} continue
            if {[$self InOrJoining [dict get $row jid]]} continue
            if {[$self CaptchaWaits [dict get $row jid]]} continue
            if {[$self MuxHolds [dict get $row jid]]} continue
            $self Join [dict get $row jid] [dict get $row nick] [dict get $row password] 1
        }
    }

    # GATE 0 for the host's own `item` turning autojoin on: a room it is
    # making has no disco#info yet, and the join creates it. The library's
    # own (GATE 1) leaves a room whose CAPTCHA the user was asked
    # (CaptchaWaits); the host's joins it, for a new challenge.
    method AutojoinOne {jid {gate 1}} {
        set row [$self Row $jid]
        if {$row eq ""} return
        if {![dict get $row autojoin]} return
        if {[$self InOrJoining $jid]} return
        if {$gate && ([$self CaptchaWaits $jid] || [$self MuxHolds $jid])} return
        $self Join $jid [dict get $row nick] [dict get $row password] $gate
    }

    # Whether $jid is a channel of a MUX room being asked whether we are
    # still a member (mux Check): mux has it joined once the room has
    # answered, if we are.
    method MuxHolds {jid} {
        expr {[$client has mux] && [$client mux HoldsJoin $jid]}
    }

    # Whether room $jid's join CAPTCHA went to the user, on this stream or
    # an earlier one, and the room has not taken us since (captcha
    # HostAsked): joined again by itself, at every start or reconnect, the
    # room would ask a fresh one each time. The user's own join is the next.
    method CaptchaWaits {jid} {
        if {[catch {$client captcha HostAsked $jid} asked] || !$asked} { return 0 }
        jlog inform "$jid: its CAPTCHA was the user's to answer; not joined by itself"
        return 1
    }

    # A room destroyed (muc <Destroyed>: its <destroy/>, ours or another
    # owner's, or our destroy_room's answer) is not joined again: its
    # bookmark's autojoin is cleared, so no sign-in's autojoin turns the
    # destroy into a recreate. The bookmark itself is kept for the host to
    # remove or keep. We are out of the room as after a
    # <Left> (muc tells a destroy as <Destroyed> alone), so its state is
    # left and told as <RoomState>, the chat list's row with it: a room
    # destroyed in front of us does not read as joined.
    method OnMucDestroyed {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} jid]} return
        set row [$self Row $jid]
        if {$row ne "" && [dict get $row autojoin]} {
            jlog inform "$jid: destroyed; its bookmark's autojoin cleared"
            if {[catch {$self item -jid $jid -autojoin 0 -onerror [list jlog warn]} err]} {
                jlog warn "bookmarks: autojoin of destroyed $jid not cleared: $err"
            }
        }
        $self ForgetJoinRetry $jid
        dict set mucStatus $jid left
        dict unset mucReason $jid
        $self EmitRoomState $jid
    }


    # -- XEP-0469 Bookmark Pinning -------------------------------------------
    #
    # A room is pinned when its XEP-0402 bookmark's <extensions/> holds a
    # <pinned xmlns='urn:xmpp:bookmarks-pinning:0'/>, so every device of the
    # account (and any other client that reads XEP-0469) sees it pinned.
    # Pinning adds the element, unpinning removes it; every other extension
    # is kept (XEP-0402 4.2). A room with no bookmark is refused: a bookmark
    # is never made just to carry a pin. A pin already as asked sends
    # nothing. The chat list's own pins and their order (chatlist pin,
    # https://ns.another.im/chatpins/0) are a separate thing this leaves alone.
    typevariable PIN_NS urn:xmpp:bookmarks-pinning:0

    proc PinnedIn {extNode} {
        if {$extNode eq ""} { return 0 }
        expr {[llength [xsearch $extNode pinned -ns $PIN_NS]] > 0}
    }

    proc PinMerge {extNode pinned} {
        set children {}
        if {$extNode ne ""} {
            foreach child [dict get $extNode children] {
                if {[dict get $child tag] eq "pinned" && [dict get $child ns] eq $PIN_NS} continue
                lappend children $child
            }
        }
        if {$pinned} {
            lappend children [dict create tag pinned ns $PIN_NS attrs {} \
                body "" tail "" children {}]
        }
        return [dict create tag extensions ns urn:xmpp:bookmarks:1 attrs {} \
            body "" tail "" children $children]
    }

    tackymethod pin {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set pinned [string is true -strict [dict get $args -pinned]]
        set row [$self Row $jid]
        if {$row eq ""} {
            error "bookmarks pin: no bookmark for $jid"
        }
        set extNode [dict get $row extensions]
        if {[PinnedIn $extNode] == $pinned} return
        $self item -jid $jid -extensions [PinMerge $extNode $pinned]
        return
    }

    # -- Channels shown in the chat list (sync store channels/<room>)
    #
    # A MUX room is one row of the chat list, its lobby. The other channels
    # the user wants as rows of their own are kept for the room's bookmark
    # (the room's, which every member keeps), so every device of the
    # account lists the same ones; a voice channel has no bookmark of its
    # own to carry it. Since 1.4.0 the list is an entry of the sync
    # store's open tier (sync.tcl; docs/protocol/sync-0.md section 7.4),
    # in the order given, a tombstone for none:
    #   channels/<room>  ["jid",...]
    # Before, it was a <channels xmlns='https://ns.another.im/chatlist-channels/0'>
    # in the bookmark's <extensions/> (docs/protocol/chatlist-channels-0.md).
    # Each device moves what its bookmarks carry into the store once, at its
    # first session with the store's read in (OnSyncSettled), and from then
    # on neither reads nor writes that element; one already in a bookmark
    # stays there through every rewrite (every other extension is kept,
    # XEP-0402 4.2), for a device still to be updated to move.
    typevariable LISTED_NS https://ns.another.im/chatlist-channels/0

    # The channels an old <channels/> extension names: each valid bare
    # JID, in order, repeats left out.
    proc ListedIn {extNode} {
        if {$extNode eq ""} { return {} }
        set out {}
        foreach holder [xsearch $extNode channels -ns $LISTED_NS] {
            foreach j [xsearch $holder channel -gather @jid] {
                if {[catch {jid norm [jid bare $j]} n] || ![jid valid $n] || $n in $out} continue
                lappend out $n
            }
        }
        return $out
    }

    # The open tier, its watch set the first time (sync is installed after
    # this module); "" for a client without it.
    variable ChannelsWatched 0
    method ChannelsStore {} {
        if {![$client has sync] || [catch {$client sync tier open} T]} { return "" }
        if {!$ChannelsWatched} {
            set ChannelsWatched 1
            $T watch channels/ [mymethod ChannelsFromStore]
        }
        return $T
    }

    # The channels room $jid lists: the store's entry (none for a
    # tombstone); while this device has not moved the bookmarks' lists in,
    # the old extension of a room the store holds nothing for.
    method Listed {jid extNode} {
        set T [$self ChannelsStore]
        set e [expr {$T eq "" ? "" : [$T own_get channels/$jid]}]
        if {$e eq ""} {
            if {$T ne "" && [$client sync moved channels]} { return {} }
            return [ListedIn $extNode]
        }
        if {[dict get $e del]} { return {} }
        ChannelsOf [dict get $e value]
    }

    # The channels a store value names: each valid bare JID, in order,
    # repeats left out; {} for a value that is no list.
    proc ChannelsOf {value} {
        if {[catch {::tacky::core::json::parse $value} jids] || [catch {llength $jids}]} {
            return {}
        }
        set out {}
        foreach j $jids {
            if {[catch {jid norm [jid bare $j]} n] || ![jid valid $n] || $n in $out} continue
            lappend out $n
        }
        return $out
    }

    proc ChannelsJson {jids} {
        ::tacky::core::json::array {*}[lmap j $jids { ::tacky::core::json::string $j }]
    }

    # Another device's entry: the room's row said again (its `listed`).
    method ChannelsFromStore {key entry remote} {
        if {!$remote} return
        set jid [string range $key 9 end]
        if {[$self Row $jid] ne ""} {
            $client emit bookmarks <Changed> -action update -jid $jid
        }
    }

    tackymethod set_listed {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set jids {}
        foreach j [dict get $args -channels] {
            set n [jid norm [jid bare $j]]
            if {![jid valid $n] || [jid username $n] eq ""} {
                error "bookmarks set_listed: not a channel JID: $j"
            }
            if {$n ne $jid && $n ni $jids} { lappend jids $n }
        }
        set row [$self Row $jid]
        if {$row eq ""} {
            error "bookmarks set_listed: no bookmark for $jid"
        }
        if {[$self Listed $jid [dict get $row extensions]] eq $jids} return
        set T [$self ChannelsStore]
        if {$T eq ""} {
            error "bookmarks set_listed: no sync store to keep the list in"
        }
        # A store that refuses the write (TACKY SYNC FULL) fails the call:
        # the store is the only place the list is kept.
        if {[llength $jids]} {
            $T own_set channels/$jid [ChannelsJson $jids]
        } elseif {[$T own_get channels/$jid] ne ""} {
            $T own_delete channels/$jid
        } else {
            # Only the old extension listed them (not moved yet): an empty
            # list says none over it.
            $T own_set channels/$jid {[]}
        }
        $client emit bookmarks <Changed> -action update -jid $jid
        return
    }

    # The open tier's read is in: once per device, every room whose
    # bookmark carries the old <channels/> and that the store holds nothing
    # for (no entry, no tombstone) is written there at this moment (the
    # bookmark keeps no stamp of its own), so a list another device moved
    # or changed since is never overwritten by an older copy; then, unless
    # the store refused one (TACKY SYNC FULL), moved/channels. No room's
    # `listed` changes by it (Listed read the store's entry where there
    # was one, the element where not). A store kept local waits for a
    # session whose read is in, as the chat list's move does. There is no
    # old node to read.
    method OnSyncSettled {args} {
        if {[dict getdef $args -tier ""] ne "open" || [dict getdef $args -state ""] ne "ready"} return
        if {[$client sync moved channels]} return
        set T [$self ChannelsStore]
        if {$T eq ""} return
        set failed 0
        foreach row [$self Rows] {
            set jid [dict get $row jid]
            set old [ListedIn [dict get $row extensions]]
            if {![llength $old] || [$T own_get channels/$jid] ne ""} continue
            if {[catch {$T own_set channels/$jid [ChannelsJson $old]} err]} {
                jlog inform "bookmarks: channels/$jid not synced: $err"
                set failed 1
            }
        }
        # A list the store refused is still read from its element; the move
        # is tried again next session.
        if {$failed} return
        if {[catch {$client sync mark_moved open channels} err]} {
            jlog inform "bookmarks: the move of channels into the sync store waits for the next session: $err"
        }
    }

    # -- The room's groups (https://ns.another.im/folders/0)
    #
    # A room is put in groups as a contact is (RFC 6121 <group/>), so a
    # chat list's group (a Telegram folder through a gateway, a workspace's
    # `groups` rule) holds its rooms beside its people: <folders/> in the
    # bookmark's <extensions/>, one <folder/> with the group's name each;
    # every other extension is kept (XEP-0402 4.2). `get` answers them as
    # each row's `groups`, which the chat list's room row carries. A
    # gateway's room whose gateway announces the namespace is told of the
    # change as its contacts are (roster TellFolders), so the folders on
    # the other network follow; the gateway writes the same element when
    # the other network moves the room. docs/protocol/folders-0.md.
    typevariable FOLDERS_NS https://ns.another.im/folders/0

    proc FoldersIn {extNode} {
        if {$extNode eq ""} { return {} }
        set out {}
        foreach holder [xsearch $extNode folders -ns $FOLDERS_NS] {
            foreach g [xsearch $holder folder -gather body] {
                set g [string trim $g]
                if {$g eq "" || $g in $out} continue
                lappend out $g
                if {[llength $out] >= 64} break
            }
        }
        return [lsort $out]
    }

    proc FoldersMerge {extNode groups} {
        set children {}
        if {$extNode ne ""} {
            foreach child [dict get $extNode children] {
                if {[dict get $child tag] eq "folders" && [dict get $child ns] eq $FOLDERS_NS} continue
                lappend children $child
            }
        }
        if {[llength $groups]} {
            set kids [lmap g $groups { dict create tag folder ns $FOLDERS_NS \
                attrs {} body $g tail "" children {} }]
            lappend children [dict create tag folders ns $FOLDERS_NS attrs {} \
                body "" tail "" children $kids]
        }
        return [dict create tag extensions ns urn:xmpp:bookmarks:1 attrs {} \
            body "" tail "" children $children]
    }

    tackymethod set_groups {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set groups {}
        foreach g [dict get $args -groups] {
            set g [string trim $g]
            if {$g ne "" && $g ni $groups} { lappend groups $g }
        }
        set groups [lsort $groups]
        set row [$self Row $jid]
        if {$row eq ""} {
            # A room listed with no bookmark: the groups go
            # to the account's private list instead (chatlist
            # setLooseGroups, folders-0 section 3). Nothing at all: refused.
            if {[$client has chatlist]
                    && ![catch {$client chatlist EntryFor $jid?join} e] && $e ne ""} {
                return [$client chatlist setLooseGroups $jid $groups]
            }
            error "bookmarks set_groups: no bookmark for $jid"
        }
        set extNode [dict get $row extensions]
        if {[FoldersIn $extNode] eq $groups} return
        $self item -jid $jid -extensions [FoldersMerge $extNode $groups]
        if {[$client has roster]} { $client roster TellFolders $jid $groups }
        return
    }
}
