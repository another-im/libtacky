# tacky_chatlist - one flat list of chat entries (roster + bookmarks + chats).
#
# The list is the union of roster contacts, bookmarked rooms, rooms we are
# subscribed to (ejabberd's MUC/Sub: their messages come without a join),
# and any chat with message history. Each entry is keyed by its chat JID
# and carries a `source`:
#   roster     - a roster contact (bare JID)
#   bookmarks  - a bookmarked room (room@muc?join)
#   free       - has chat history, or is a subscribed room, but is in
#                neither roster nor bookmarks
#
# Every jid is a chat JID, opened verbatim: bare = 1:1, room@muc?join = group
# chat, room@muc/nick = MUC PM. The ?join suffix is the tell for group vs 1:1.
#
# Each entry also carries `unread`: how many of the other side's messages
# sit past our own read watermark (see message mark_own_read), and
# `unread_mentions`: how many of those named us. A chat with history carries
# its newest message as `last_message` (a `history` dict), and `last_activity`
# is that message's timestamp. Rendering a preview from it is the frontend's job.
# An OMEMO message this device cannot read (a run, a placeholder) is never
# the last_message; a chat that has nothing else carries none, and its
# last_activity is the newest of those, so it is listed all the same.
#
# `pinned` is the chat's 1-based place among the chats the user pinned to the
# top of the list, 0 for the rest; `pin`, `unpin` and `move` change it. The order lives
# in the account's `setting` bucket (key chatlist_pinned, a list of chat JIDs)
# with its stamp (chatlist_pinned_ts, microseconds; 0 for pins made before
# the sync), and goes to the account's other devices through a private PEP
# node of ours, https://ns.another.im/chatpins/0, a list pte_seal.tcl keeps in step (no
# XEP carries a pin for a 1:1 chat, and XEP-0469 pins bookmarks, rooms only):
#   <chats xmlns='https://ns.another.im/chatpins/0'><chat jid='J'/>...</chats>
# in pin order, first pinned first, sealed and stamped with the list's
# stamp, and read only when signed by this device or another of ours the
# user verified (pte_seal -signer verified). Each change here
# stamps the list past both the clock and the stamp it had, so it is newer
# than a list read from a device whose clock runs ahead; a newer list from
# another device replaces this one whole. That list may name a chat this
# device has no row for yet: it is kept, in its place, and the places count
# it, so a row's `pinned` may skip a number until that chat's row appears.
# Pins made before the sync have no stamp (0): the first read of the node
# stamps and publishes them when it holds no list, and a list there wins
# and replaces them. Closed chats are never synced. An entry of a list read
# whose jid is no chat JID is left out, a repeated one kept once.
#
# The chat list's tags (tags.tcl, the installation's) are synced on this
# account's node https://ns.another.im/tags/0 the same way; this module declares that
# list too, where there is a backend holding them.
#
# `marked_unread` (since 1.2.4) is 1 for a chat the user marked unread
# (`mark_unread`): a host draws it as an unread badge or dot though
# `unread` may be 0; `unread` stays the real count. The mark goes when the
# chat is read here (`message mark_own_read`, or `chats view` of a chat on
# screen, message:<ReadHere>), when our read point moves past the moment
# it was made (message:<OwnRead>: a message of ours, a XEP-0490 read point
# or a displayed marker from another of our devices, one that was read
# there after the mark), and by `mark_unread -on 0`. No XEP carries such a
# mark, so it lives in the account's settings (chatlist_unread, a dict of
# chat JID -> the microsecond it was made; chatlist_unread_ts the list's
# stamp) and goes to the account's other devices as the pins do, on a
# private node of ours, https://ns.another.im/chatunread/0 (docs/protocol/chatunread-0.md):
#   <chats xmlns='https://ns.another.im/chatunread/0'><chat jid='J' ts='T'/>...</chats>
# sealed, stamped, and a newer list replacing the marks whole. A secret
# chat's mark is this device's alone, as its pin is.
#
# `closed` is 1 for a chat the user closed (`close`): the row stays in the
# collection -- a contact is still a contact, a bookmark still a bookmark,
# and the history is kept -- but a front end leaves it out of its list of
# conversations until it is opened again (`reopen`) or a new message, ours
# or theirs, arrives in it (chats:<Updated>, which a backfilled older one
# never raises). The closed chats are the account's `setting` bucket's
# chatlist_closed, a list of chat JIDs: this device's alone, never synced.
#
# `kind` is muc for a groupchat and chat for the rest; `encrypted_possible`
# is 1 (the front ends' own groupchat rule decides the rest).
#
# `bot` and `channel` (since 1.2.0) tell a chat-list tag's People
# from its Bots and its Groups from its Channels (anotherim-js #84,
# tackygram #10). `bot` is 1 for a 1:1 chat whose contact is known to be
# a bot, an identity client/bot (caps.tcl `bot`: what their devices'
# caps resolved to, or a disco#info answer of theirs, kept in the
# store); `channel` is 1 for a room whose disco#info carries the
# https://ns.another.im/room/1 form with kind channel (muc.tcl KindOf, kept in the
# store). Both 0 on every other row, a room PM's and a secret chat's
# among them; a change of either re-emits the row (caps:<Bot>,
# muc:<Kind>).
#
# `name` is what names the row: a room's bookmark name (else, since 1.2.1,
# the name the room's disco#info identity gives), a MUC PM's nick,
# and for a person the roster name, else the nickname they publish
# (XEP-0172 over PEP), else the <nick/> their own latest 1:1 message or
# subscribe carried (XEP-0172 §4.2/§4.3, kept by nick.tcl, whose header has
# the rule: never a room's message, a PM, a relayed message or a copy of our
# own, never for a JID the roster names, the newest stanza's nick winning).
# "" when none says, and the host shows the address. A change of any of
# them re-emits the row as <Item>.
#
# `self` is 1 for the chat with one's own bare JID -- Saved messages: a
# front end labels it so and draws no presence for it, without comparing
# JIDs itself. It is a `free` entry like any chat that is
# in neither roster nor bookmarks, so it appears once it has a message;
# a front end opens it by the account's bare JID before that, as it opens
# any chat with no history yet.
#
# `muted` and `muted_until` are the chat's notification policy with its
# expiry applied (notify.tcl), `draft` and `draft_ts` its unsent text and
# the stamp it was typed at (chatsync.tcl); both are synced to the account's
# other devices over private PEP nodes (docs/protocol/mute-0.md,
# drafts-0.md), and a change to either re-emits the entry.
#
# `style` (since 1.3.0) is the chat's own style (chatsync.tcl styleFor,
# docs/protocol/chatstyle-0.md): wallpaper, accent, dim, blur and picture,
# synced over a private PEP node; absent when it has none (the account's
# default, `chats style` with no jid, then applies). A change of it, here
# or from another device, and its picture landing re-emit the row.
#
# `callable` is 1 when the peer can take the audio call the calls module
# places: one of its online resources resolved (XEP-0115) to caps holding
# every feature in tacky_caps::CALL_FEATURES. It is 0 for a room and a MUC
# PM, for a contact with nothing online, and while a resource's hash is
# still being resolved, so a front end that hides the call button on 0
# withholds it from a text-only client instead of letting
# a call ring out unanswered.
#
# `presence` is the peer's best resource's show for a 1:1 contact
# (available|chat|away|xa|dnd), "" while nothing is online and always "" for
# a room and a MUC PM (CHATLIST.md 4): the dot on the row's avatar. Presence
# flaps, so a presence change re-emits the entry only when `presence`,
# `idle_since` (the contact's XEP-0319 idle time, `presence idle`; 0 for
# none and for a room) or `callable` moved, never on a priority alone; a
# status line that moves the contact's one status comes as status
# <Changed> (`status` below).
#
# `status` is the contact's one status for a 1:1 chat (status.tcl `line`:
# their XEP-0107 mood's text, else the presence <status/> of the device
# they used last that has one), "" for none and always for a room; a
# change of it re-emits the entry (status <Changed>, said once per change).
#
# `notify` folds the notification policy into the one word a row draws a
# bell from: all (not muted), mentions (muted, a mention still alerts) or
# none (muted outright). `muted`/`muted_until` stay beside it for the
# clients that act on the policy rather than draw it. `quiet` (since 1.3.0)
# is 1 on a chat on every message whose alerts make no sound (notify.tcl).
#
# The module is the sole funnel: it consumes roster/bookmarks/chats/room-state,
# read-watermark and tail-message signals and normalizes them into three
# protocol-agnostic events over the flat collection:
#   chatlist <Item>   -jid $jid -item $entry   upsert (add/rename/activity/state)
#   chatlist <Remove> -jid $jid                delete
#   chatlist <Changed>                         reset (refetch via `get`)
# Sorting, filtering, and any windowing are the frontend's job.

tacky::type tacky_chatlist {
    option -client -readonly yes

    variable client

    constructor args {
        $self configurelist $args
        set client $options(-client)

        $client bus subscribe $self roster:<Changed> [mymethod OnRosterChanged]
        # A published or a carried nickname names a row the roster leaves
        # unnamed: nick <Changed> for either re-emits the row as <Item>.
        $client bus subscribe $self nick:<Changed> [mymethod OnNickChanged]
        $client bus subscribe $self bookmarks:<Changed> [mymethod OnBookmarkChanged]
        $client bus subscribe $self bookmarks:<RoomState> [mymethod OnRoomState]
        # A new message, either way, brings a closed chat back.
        $client bus subscribe $self chats:<Updated> [mymethod OnNewMessage]
        # A mute or a draft changes the row (docs/protocol/mute-0.md,
        # drafts-0.md); both carry -jid.
        $client bus subscribe $self notify:<Settings> [mymethod OnChatUpdated]
        $client bus subscribe $self chats:<Draft> [mymethod OnChatUpdated]
        $client bus subscribe $self message:<OwnRead> [mymethod OnOwnRead]
        # The user read the chat here, whether or not the read point moved:
        # a chat marked unread is so no more.
        $client bus subscribe $self message:<ReadHere> [mymethod OnReadHere]
        # chats:<Updated> covers a new tail; these cover changes to the
        # existing one.
        $client bus subscribe $self message:<Edited> [mymethod OnTailChanged]
        $client bus subscribe $self message:<Retracted> [mymethod OnTailChanged]
        $client bus subscribe $self message:<Status> [mymethod OnTailChanged]
        $client bus subscribe $self message:<Confirmed> [mymethod OnTailConfirmed]
        # Rows deleted here (message delete): the preview and the tallies
        # are the store's again, whichever rows went.
        $client bus subscribe $self message:<Deleted> [mymethod OnChatUpdated]
        # A disappearing message deleted at its end (ephemeral, with
        # preserve_history off) may have been the preview or counted
        # unread; a row taken off its chat (a run moved, a placeholder
        # gone) matters when it was the tail.
        $client bus subscribe $self message:<Expired> [mymethod OnChatUpdated]
        $client bus subscribe $self message:<Removed> [mymethod OnRowGone]
        # A message this device cannot read is stored past the store's
        # announcement chats:<Updated> hears (a run, messagestore
        # absorbUnreadable), and a run that lands in a chat with nothing
        # readable is what dates its row (MakeEntry's dark).
        $client bus subscribe $self message:<Tail> [mymethod OnTail]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresenceChanged]
        $client bus subscribe $self status:<Changed> [mymethod OnStatus]
        # An archive catch-up adds rows below a chat's newest, which
        # chats:<Updated> skips as backfill, yet they move the unread tally:
        # one re-emit per chat the walk brought anything for
        # (CHAOS-FINDINGS.md §3).
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchupDone]
        # A room subscribed to or unsubscribed from (MUC/Sub): bus only,
        # -jid the room's bare JID.
        $client bus subscribe $self mucsub:<Changed> [mymethod OnRoomState]
        $client bus subscribe $self muc:<Space> [mymethod OnRoomState]
        # Whether the room's space lists it (spaces Verified).
        $client bus subscribe $self spaces:<Verified> [mymethod OnRoomState]
        # A room's https://ns.another.im/room/1 kind (`channel`), a contact's bot
        # identity (`bot`): learnt, kept and told by muc and caps.
        $client bus subscribe $self muc:<Kind> [mymethod OnRoomState]
        # A MUX channel's room and kind, learnt by mux (ChannelOf).
        $client bus subscribe $self mux:<Channel> [mymethod OnRoomState]
        # The name a room's disco#info gives, which names a room whose
        # bookmark names none (muc NameOf).
        $client bus subscribe $self muc:<Name> [mymethod OnRoomState]
        $client bus subscribe $self caps:<Bot> [mymethod OnBot]
        # A MIX channel joined, left or renamed (mix.tcl): the list anew.
        $client bus subscribe $self mix:<Changed> [mymethod OnMixChanged]
        $client pte_seal sync chatpins -node $NS_PINS -what "pinned chats" \
            -list "a pinned chats list" -signer verified -stamp [mymethod pinsTs] \
            -snapshot [mymethod PinsItem] -apply [mymethod ApplyPinsItem] \
            -ahead [mymethod PinsAhead]
        $client pte_seal sync chatunread -node $NS_UNREAD -what "chats marked unread" \
            -list "a list of chats marked unread" -signer verified -stamp [mymethod marksTs] \
            -snapshot [mymethod MarksItem] -apply [mymethod ApplyMarksItem]
        # The groups of rooms with no bookmark (an MLS channel's), since
        # 1.3.0: docs/protocol/folders-0.md section 3.
        $client pte_seal sync chatfolders -node $NS_FOLDERS -what "groups of rooms with no bookmark" \
            -list "a list of rooms' groups" -signer verified -stamp [mymethod foldersTs] \
            -snapshot [mymethod FoldersItem] -apply [mymethod ApplyFoldersItem]
        set backend [$client cget -owner]
        if {[info commands $backend] ne "" && ![catch {$backend tags ts}]} {
            set TagsList [$client pte_seal sync tags -node https://ns.another.im/tags/0 \
                -what tags -list "a tags list" -signer verified -stamp [list $backend tags ts] \
                -snapshot [list $backend tags snapshot] -apply [list $backend tags applyRemote] \
                -merge 1 -older 1]
            $backend tags attach $TagsList
            set Backend $backend
        }
    }

    typevariable NS_PINS https://ns.another.im/chatpins/0
    typevariable NS_UNREAD https://ns.another.im/chatunread/0
    typevariable NS_FOLDERS https://ns.another.im/folders/0
    # The backend whose tags this account syncs, and the list doing it; ""
    # without one (a bare test client).
    variable Backend ""
    variable TagsList ""

    # bare JID -> the presence states anybody may hold for its row, to
    # tell a presence change that moved one from the many that did not:
    # each state {callable {show idle_since} {otr_capable
    # mtproto_direct_capable}} (a caps answer that moves an offer re-emits
    # the row though the show and callable stay). An <Item> said makes it
    # that one state (Said); a row built and handed elsewhere -- a `chatlist
    # get` answer, which a host may read for its tray or its unread count
    # and not apply to its rows, a pin's or a tag's check -- only adds its
    # state (Built). A presence change is skipped only while one state is
    # held and it is the change's; before, a build overwrote the state, so
    # a change coalesced under a flood (presencemod Changed) and built into
    # a row read meanwhile was never said, and the host's row stayed
    # offline while `presence get` said online.
    variable Told -array {}
    # chat JID -> whether its row was one of the list's (Live) when last
    # built or said: one that stops being is told to the workspaces
    # (tags.tcl chatGone), which sweep the empty ones (since 1.3.0-rc7).
    variable Lived -array {}
    # The state of a row with no presence: not callable, no dot, no offer.
    typevariable NoPresence {0 {{} 0} {0 0}}

    destructor {
        catch {$Backend tags detach $TagsList}
        catch {$client bus unsubscribe $self}
    }

    # -- the whole list -------------------------------------------------

    # The rows read the installation's settings once for the list
    # (tacky_setting_memo): matrix, mtproto and otr ask per row whether
    # they are on.
    tackymethod get {args} {
        tacky_setting_memo { $self List }
    }

    method List {} {
        set tails [$client message messagestore lastMessages]
        set darks [$client message messagestore lastUnreadables]
        set tallies [$client message messagestore unreadTallies]
        set pins [$self Pins]
        set closed [$self Closed]
        set marks [$self Marks]

        set entries {}
        set seen {}

        foreach item [$client roster get] {
            set bare [dict get $item jid]
            lappend entries [$self MakeEntry $bare roster $item \
                [$self Lookup $tails $bare] [$self Tally $tallies $bare] $pins $closed \
                [$self Lookup $darks $bare] $marks]
            dict set seen $bare 1
        }
        foreach item [$client bookmarks get] {
            set chatJid [dict get $item jid]?join
            lappend entries [$self MakeEntry $chatJid bookmarks $item \
                [$self Lookup $tails $chatJid] [$self Tally $tallies $chatJid] $pins $closed \
                [$self Lookup $darks $chatJid] $marks]
            dict set seen $chatJid 1
        }
        dict for {chatJid tail} $tails {
            if {[dict exists $seen $chatJid]} continue
            lappend entries [$self MakeEntry $chatJid free {} $tail \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        # A chat whose every message is one this device cannot read.
        dict for {chatJid dark} $darks {
            if {[dict exists $seen $chatJid]} continue
            lappend entries [$self MakeEntry $chatJid free {} "" \
                [$self Tally $tallies $chatJid] $pins $closed $dark $marks]
            dict set seen $chatJid 1
        }
        # XEP-0369 channels (mix.tcl): the roster keeps them, `roster get`
        # leaves them out, and each is a group chat of kind mix.
        foreach base [$self MixChannels] {
            set chatJid [dict get $base jid]?join
            if {[dict exists $seen $chatJid]} continue
            lappend entries [$self MakeEntry $chatJid mix $base \
                [$self Lookup $tails $chatJid] [$self Tally $tallies $chatJid] $pins $closed \
                [$self Lookup $darks $chatJid] $marks]
            dict set seen $chatJid 1
        }
        # A MUX channel with MLS (mlschannel.tcl): no XEP-0045 join, no
        # bookmark needed; a group chat as a room's.
        if {[$client has mls] && ![catch {$client mls Channels} mlsChannels]} {
            foreach c $mlsChannels {
                set chatJid $c?join
                if {[dict exists $seen $chatJid]} continue
                lappend entries [$self MakeEntry $chatJid free {} \
                    [$self Lookup $tails $chatJid] [$self Tally $tallies $chatJid] $pins $closed \
                    [$self Lookup $darks $chatJid] $marks]
                dict set seen $chatJid 1
            }
        }
        # A MUX Megolm channel's Matrix room (mux.tcl, since 1.3.0-rc7): a
        # row from the channel's listing on, before any message and with
        # no bookmark.
        if {[$client has mux] && ![catch {$client mux MegolmRooms} mms]} {
            foreach m $mms {
                set chatJid $m?join
                if {[dict exists $seen $chatJid]} continue
                lappend entries [$self MakeEntry $chatJid free {} \
                    [$self Lookup $tails $chatJid] [$self Tally $tallies $chatJid] $pins $closed \
                    [$self Lookup $darks $chatJid] $marks]
                dict set seen $chatJid 1
            }
        }
        foreach room [$client muc SubscribedRooms] {
            set chatJid $room?join
            if {[dict exists $seen $chatJid]} continue
            lappend entries [$self MakeEntry $chatJid free {} "" \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        # A secret chat is a row with or without history (otr.tcl,
        # mtproto.tcl).
        foreach chatJid [$self SecretChats] {
            if {[dict exists $seen $chatJid]} continue
            lappend entries [$self MakeEntry $chatJid secret {} "" \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        if {$Backend ne ""} {
            set ctx [$self LiveCtx]
            foreach entry $entries { $self NoteLive [dict get $entry jid] $entry $ctx }
        }
        return $entries
    }

    # -- live chats (the workspaces' sweep, since 1.3.0-rc7) -------------

    # Whether a row is a chat of the list for the workspaces (tags.tcl
    # Sweep): not closed; a room only while we are in it, on our way in,
    # set to join (autojoin), invited, a member (MIX, an MLS channel) or
    # subscribed (MUC/Sub). A room left, its bookmark kept or its history
    # only, is not; any other row is. $ctx: LiveCtx's answer, read once for
    # many rows ("" reads it when a row needs it).
    method Live {entry {ctx ""}} {
        if {[dict exists $entry closed] && [dict get $entry closed] == 1} { return 0 }
        if {![dict exists $entry groupchat] || [dict get $entry groupchat] != 1} { return 1 }
        foreach key {autojoin invited} {
            if {[dict exists $entry $key] && [dict get $entry $key] == 1} { return 1 }
        }
        if {[dict exists $entry kind] && [dict get $entry kind] eq "mix"} { return 1 }
        regsub {\?join$} [dict get $entry jid] {} room
        if {![catch {$client muc IsKnown $room} known] && $known
                && ![catch {$client muc IsLeaving $room} leaving] && !$leaving} {
            return 1
        }
        if {$ctx eq ""} { set ctx [$self LiveCtx] }
        expr {$room in [dict get $ctx subs] || $room in [dict get $ctx mls]}
    }

    # {subs ROOMS mls CHANNELS}: the rooms subscribed to and the MLS
    # channels we are a member of, for Live.
    method LiveCtx {} {
        if {[catch {$client muc SubscribedRooms} subs]} { set subs {} }
        if {![$client has mls] || [catch {$client mls Channels} cs]} { set cs {} }
        return [dict create subs $subs mls $cs]
    }

    # The row of $chatJid built or said ("" for none): a chat of the list
    # that is no longer one is told to the workspaces.
    method NoteLive {chatJid entry {ctx ""}} {
        if {$Backend eq ""} return
        set now [expr {$entry ne "" && [$self Live $entry $ctx]}]
        if {[info exists Lived($chatJid)] && $Lived($chatJid) && !$now} {
            catch {$Backend tags chatGone [jid bare [$client cget -jid]] $chatJid}
        }
        set Lived($chatJid) $now
    }

    # -- pinning --------------------------------------------------------

    # pin -jid J: to the foot of the pinned run, or left where it is when it
    # is already pinned. Every pinned entry is re-emitted rather than the one
    # touched: an unpin moves the places of everything behind it, and the
    # frontend sorts on the place, not on membership. A change is stamped
    # and published (pte_seal); a pin or unpin that changes nothing is
    # neither, and one that changes only where a secret chat's pin sits (the
    # synced list the same) is kept here, unstamped and unpublished: a newer
    # stamp on the same list would win over another device's change this
    # one has not seen yet.
    tackymethod pin {args} {
        set chatJid [$self PinArg $args]
        if {[$self EntryFor $chatJid] eq ""} {
            error "no such chat: $chatJid"
        }
        set pins [$self Pins]
        if {$chatJid ni $pins} {
            lappend pins $chatJid
            $self PinsChangedHere $pins
        }
        return $pins
    }

    tackymethod unpin {args} {
        set chatJid [$self PinArg $args]
        set pins [$self Pins]
        set at [lsearch -exact $pins $chatJid]
        if {$at >= 0} {
            $self PinsChangedHere [lreplace $pins $at $at]
        }
        return [$self Pins]
    }

    # move -jid J -place N: the pinned chat J to place N of the pin list
    # (1-based, the numbering `pinned` reports, a chat pinned elsewhere that
    # has no row here counted), the others shifting; a place before the
    # first is the first, any place after the foot the foot. Stamped,
    # re-emitted and published as a pin is; a move to the place it has is
    # neither. A secret chat's pin stays on this device wherever it moves
    # (PinsItem), and keeps its place there through another device's list
    # (applyRemotePins).
    tackymethod move {args} {
        set chatJid [$self PinArg $args move]
        if {![dict exists $args -place]
                || ![string is entier -strict [dict get $args -place]]} {
            error "chatlist move needs -place, an integer"
        }
        if {[$self EntryFor $chatJid] eq ""} {
            error "no such chat: $chatJid"
        }
        set pins [$self Pins]
        set at [lsearch -exact $pins $chatJid]
        if {$at < 0} {
            error "not pinned: $chatJid"
        }
        set to [expr {[dict get $args -place] - 1}]
        if {$to < 0} { set to 0 }
        if {$to > [llength $pins] - 1} { set to [expr {[llength $pins] - 1}] }
        if {$to != $at} {
            set pins [linsert [lreplace $pins $at $at] $to $chatJid]
            $self PinsChangedHere $pins
        }
        return $pins
    }

    method PinsChangedHere {pins} {
        if {[$self Synced $pins] eq [$self Synced [$self Pins]]} {
            $self SetPins $pins [$self pinsTs] EmitEntry
            return
        }
        $self SetPins $pins [$self FreshPinsTs] EmitEntry
        catch {$client pte_seal publish chatpins}
    }

    # The pins the node carries: every one but a secret chat's.
    method Synced {pins} {
        lmap jid $pins { expr {[$self Secret $jid] ? [continue] : $jid} }
    }

    method PinArg {opts {verb pin/unpin}} {
        if {![dict exists $opts -jid] || [dict get $opts -jid] eq ""} {
            error "chatlist $verb needs -jid"
        }
        return [dict get $opts -jid]
    }

    # The pinned chat JIDs, first pinned first. Read from the store on every
    # call rather than cached: a locked store answers with an error here, and a
    # cache filled while it was locked would hold "nothing pinned" for good.
    method Pins {} {
        if {[catch {$client setting get -key chatlist_pinned} pins]} {
            return {}
        }
        return $pins
    }

    # The pins' stamp, 0 for none (pins made before the sync) or a store
    # that cannot be read.
    method pinsTs {} {
        if {[catch {$client setting get -key chatlist_pinned_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        return $ts
    }

    # A stamp for a change made here: past the clock and past the stamp the
    # list has, even one from a device whose clock runs ahead.
    method FreshPinsTs {} {
        set now [tacky::clock microseconds]
        set ts [$self pinsTs]
        return [expr {$now > $ts ? $now : $ts + 1}]
    }

    # {ts jids}: the pins and their stamp.
    method pinsSnapshot {} {
        return [list [$self pinsTs] [$self Pins]]
    }

    # {ts xml}: what goes to the node.
    method PinsItem {} {
        lassign [$self pinsSnapshot] ts jids
        # A secret chat's pin stays on this device (otr.tcl).
        set jids [$self Synced $jids]
        list $ts [::tacky::core::xml::write [j chats -ns $NS_PINS {
            foreach jid $jids { j chat -jid $jid }
        }]]
    }

    # A newer list from the node: its chat JIDs in order, one that is no
    # chat JID left out, a repeated one kept once; an error for XML that is
    # no such list.
    method ApplyPinsItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $NS_PINS} {
            error "not a list of $NS_PINS"
        }
        set jids {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            if {![::tacky_chatsync::IsChatJid $jid] || $jid in $jids} continue
            lappend jids $jid
        }
        $self applyRemotePins $ts $jids
    }

    # Whether the pins go up after the node's read: when newer than what it
    # showed; unstamped ones only to a node that showed no list, stamped then.
    method PinsAhead {nodeTs} {
        set ts [$self pinsTs]
        if {$ts == 0} {
            if {$nodeTs > 0 || ![llength [$self Pins]]} { return 0 }
            if {[catch {$self stampPins} ts]} {
                jlog inform "chatlist: the pinned chats could not be stamped: $ts"
                return 0
            }
        }
        expr {$ts > $nodeTs}
    }

    # Pins made before the sync stamped now, so they can go up; the stamp.
    method stampPins {} {
        set ts [$self FreshPinsTs]
        $client setting set -key chatlist_pinned_ts -value $ts
        return $ts
    }

    # A list another device published, stamped $ts: it replaces the pins
    # here whole when it is newer, and nothing is published back. Every
    # chat it moves that has a row is re-emitted; a chat it names that has
    # none is kept for when it does. 1 when applied, 0 for one not newer.
    # Another device's list never names a secret chat: ours keep their
    # pins, each right after the pin before it here that the list still
    # holds (a secret one already placed counted), at the head when none
    # is, so a place the user moved it to survives.
    method applyRemotePins {ts jids} {
        if {![string is entier -strict $ts] || $ts <= [$self pinsTs]} { return 0 }
        set old [$self Pins]
        for {set i 0} {$i < [llength $old]} {incr i} {
            set jid [lindex $old $i]
            if {![$self Secret $jid] || $jid in $jids} continue
            set at 0
            for {set k [expr {$i - 1}]} {$k >= 0} {incr k -1} {
                set before [lsearch -exact $jids [lindex $old $k]]
                if {$before >= 0} { set at [expr {$before + 1}]; break }
            }
            set jids [linsert $jids $at $jid]
        }
        $self SetPins $jids $ts EmitIfChat
        return 1
    }

    # The pins and their stamp kept, then every chat in the old order or
    # the new told: one still pinned only when it has a row (a pin made on
    # another device whose chat is not here has nothing to say), one that
    # left the run through $left.
    method SetPins {pins ts left} {
        set before [$self Pins]
        $client setting set -key chatlist_pinned -value $pins
        $client setting set -key chatlist_pinned_ts -value $ts
        # Both the old and the new order: a chat that left the run has to be
        # told it did, and the ones behind it that they moved up.
        set touched {}
        foreach chatJid [concat $before $pins] {
            if {$chatJid in $touched} continue
            lappend touched $chatJid
            if {$chatJid in $pins} {
                $self EmitIfChat $chatJid
            } else {
                $self $left $chatJid
            }
        }
    }

    # -- marked unread --------------------------------------------------

    # mark_unread -jid J -on 1|0: the chat marked unread, or the mark taken
    # away. A mark needs a row, as a pin does; one already there keeps its
    # moment, and taking away one that is not there changes nothing. A
    # change is stamped past the clock and the list's stamp and published
    # (pte_seal), unless it is only a secret chat's (kept here, as its pin
    # is); the row is re-emitted with its marked_unread.
    tackymethod mark_unread {args} {
        set chatJid [$self ChatArg mark_unread $args]
        if {![dict exists $args -on] || ![string is boolean -strict [dict get $args -on]]} {
            error "chatlist mark_unread needs -on, a boolean"
        }
        if {![dict get $args -on]} {
            $self Unmark $chatJid
            return ""
        }
        if {[$self EntryFor $chatJid] eq ""} {
            error "no such chat: $chatJid"
        }
        set marks [$self Marks]
        if {![dict exists $marks $chatJid]} {
            dict set marks $chatJid [tacky::clock microseconds]
            $self MarksChangedHere $marks
        }
        return ""
    }

    # The mark on chatJid taken away; 1 when there was one.
    method Unmark {chatJid} {
        set marks [$self Marks]
        if {![dict exists $marks $chatJid]} { return 0 }
        dict unset marks $chatJid
        $self MarksChangedHere $marks
        return 1
    }

    method MarksChangedHere {marks} {
        set before [$self Marks]
        if {[$self SyncedMarks $marks] eq [$self SyncedMarks $before]} {
            $self SetMarks $marks [$self marksTs] $before
            return
        }
        set now [tacky::clock microseconds]
        set ts [$self marksTs]
        $self SetMarks $marks [expr {$now > $ts ? $now : $ts + 1}] $before
        catch {$client pte_seal publish chatunread}
    }

    # The marks the node carries: every one but a secret chat's.
    method SyncedMarks {marks} {
        dict filter $marks script {jid ts} { expr {![$self Secret $jid]} }
    }

    # The marks, chat JID -> the microsecond each was made, read from the
    # store on every call as the pins are; {} for none or a store that
    # cannot be read.
    method Marks {} {
        if {[catch {$client setting get -key chatlist_unread} marks]
                || [catch {dict size $marks}]} {
            return {}
        }
        return $marks
    }

    # The list's stamp, 0 for none.
    method marksTs {} {
        if {[catch {$client setting get -key chatlist_unread_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        return $ts
    }

    # The marks and their stamp kept, then every chat whose mark came or
    # went re-emitted (one with no row here says nothing).
    method SetMarks {marks ts before} {
        $client setting set -key chatlist_unread -value $marks
        $client setting set -key chatlist_unread_ts -value $ts
        foreach chatJid [lsort -unique [concat [dict keys $before] [dict keys $marks]]] {
            if {[dict exists $before $chatJid] != [dict exists $marks $chatJid]} {
                $self EmitIfChat $chatJid
            }
        }
    }

    # {ts xml}: what goes to the node, the marks in the order they were made.
    method MarksItem {} {
        set ts [$self marksTs]
        set marks [$self SyncedMarks [$self Marks]]
        list $ts [::tacky::core::xml::write [j chats -ns $NS_UNREAD {
            dict for {jid at} $marks { j chat -jid $jid -ts $at }
        }]]
    }

    # A newer list from the node: its chats and the moment each was marked
    # (0 for a ts that is no count of microseconds), one that is no chat JID
    # left out, a repeated one kept once; an error for XML that is no such
    # list.
    method ApplyMarksItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $NS_UNREAD} {
            error "not a list of $NS_UNREAD"
        }
        set marks {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            if {![::tacky_chatsync::IsChatJid $jid] || [dict exists $marks $jid]} continue
            set at [xsearch $chatNode -get @ts]
            if {![string is entier -strict $at] || $at < 0} { set at 0 }
            dict set marks $jid $at
        }
        $self applyRemoteMarks $ts $marks
    }

    # Another device's list, stamped $ts: it replaces the marks here whole
    # when it is newer; this device's secret chats keep theirs (another
    # device's list names none of ours). Nothing is published back. 1 when
    # applied, 0 for one not newer.
    method applyRemoteMarks {ts marks} {
        if {![string is entier -strict $ts] || $ts <= [$self marksTs]} { return 0 }
        set before [$self Marks]
        dict for {jid at} $before {
            if {[$self Secret $jid]} { dict set marks $jid $at }
        }
        $self SetMarks $marks $ts $before
        return 1
    }

    # -- the groups of rooms with no bookmark ----------------------------
    #
    # A room's groups live in its bookmark (bookmarks set_groups). A room
    # this account has no bookmark for -- an MLS channel of a MUX room,
    # which is joined by its group and never bookmarked -- keeps them in
    # the account's settings (chatlist_folders: room bare JID -> its
    # groups, sorted; chatlist_folders_ts the list's stamp) and on a
    # private node of ours, https://ns.another.im/folders/0, sealed and
    # stamped as the pins are, a newer list replacing it whole:
    #   <chats xmlns='https://ns.another.im/folders/0'>
    #     <chat jid='R'><folder>G</folder>...</chat>...</chats>
    # docs/protocol/folders-0.md section 3. The room's row carries them as
    # `groups`, as a bookmarked room's does.

    # Room bare JID -> its groups; {} for none or a store that cannot be read.
    method Folders {} {
        if {[catch {$client setting get -key chatlist_folders} f] || [catch {dict size $f}]} {
            return {}
        }
        return $f
    }

    method foldersTs {} {
        if {[catch {$client setting get -key chatlist_folders_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        return $ts
    }

    # The groups the private list gives room $bare, {} for none.
    method LooseGroups {bare} {
        set f [$self Folders]
        set k [string tolower $bare]
        expr {[dict exists $f $k] ? [dict get $f $k] : {}}
    }

    # setLooseGroups ROOM GROUPS (bookmarks set_groups for a room with no
    # bookmark): the room's groups replaced, published to our other
    # devices and its row said again. A room with no row here is refused;
    # groups already as asked change nothing.
    method setLooseGroups {bare groups} {
        set k [string tolower [jid norm [jid bare $bare]]]
        if {[$self EntryFor $k?join] eq ""} {
            error "no such chat: $k"
        }
        set want [lsort -unique [lmap g $groups { set g [string trim $g]; if {$g eq ""} continue; set g }]]
        if {[$self LooseGroups $k] eq $want} return
        set f [$self Folders]
        if {[llength $want]} { dict set f $k $want } else { dict unset f $k }
        set now [tacky::clock microseconds]
        set ts [$self foldersTs]
        $self SetFolders $f [expr {$now > $ts ? $now : $ts + 1}]
        catch {$client pte_seal publish chatfolders}
        return
    }

    method SetFolders {f ts} {
        set before [$self Folders]
        $client setting set -key chatlist_folders -value $f
        $client setting set -key chatlist_folders_ts -value $ts
        foreach k [lsort -unique [concat [dict keys $before] [dict keys $f]]] {
            set was [expr {[dict exists $before $k] ? [dict get $before $k] : {}}]
            set now [expr {[dict exists $f $k] ? [dict get $f $k] : {}}]
            if {$was ne $now} { $self EmitIfChat $k?join }
        }
    }

    # {ts xml}: the list for the node.
    method FoldersItem {} {
        set ts [$self foldersTs]
        set f [$self Folders]
        list $ts [::tacky::core::xml::write [j chats -ns $NS_FOLDERS {
            dict for {room groups} $f {
                j chat -jid $room { foreach g $groups { j folder -body $g } }
            }
        }]]
    }

    # A newer list from the node: each room's trimmed, non-empty groups,
    # repeats left out, at most 64 a room (as a bookmark's); an entry that
    # is no room's bare JID left out, a repeated one kept once. An error
    # for XML that is no such list.
    method ApplyFoldersItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $NS_FOLDERS} {
            error "not a list of $NS_FOLDERS"
        }
        set f {}
        xsearch $node chat -script chatNode {
            set room [xsearch $chatNode -get @jid]
            if {[catch {jid norm $room} room] || ![jid valid $room] || [jid resource $room] ne ""
                    || [jid username $room] eq ""} continue
            set room [string tolower $room]
            if {[dict exists $f $room]} continue
            set groups {}
            foreach g [xsearch $chatNode folder -gather body] {
                set g [string trim $g]
                if {$g eq "" || $g in $groups} continue
                lappend groups $g
                if {[llength $groups] >= 64} break
            }
            if {[llength $groups]} { dict set f $room [lsort $groups] }
        }
        $self applyRemoteFolders $ts $f
    }

    # Another device's list, stamped $ts: it replaces ours whole when it is
    # newer. Nothing is published back. 1 when applied, 0 for one not newer.
    method applyRemoteFolders {ts f} {
        if {![string is entier -strict $ts] || $ts <= [$self foldersTs]} { return 0 }
        $self SetFolders $f $ts
        return 1
    }

    # -- closing --------------------------------------------------------

    # close -jid J: the chat leaves the list of conversations, its history,
    # its roster item or bookmark, its pin and its mute all kept; the row is
    # re-emitted with closed 1. A chat the list has no row for is refused,
    # as a pin is.
    tackymethod close {args} {
        set chatJid [$self ChatArg close $args]
        if {[$self EntryFor $chatJid] eq ""} {
            error "no such chat: $chatJid"
        }
        set closed [$self Closed]
        if {$chatJid ni $closed} {
            lappend closed $chatJid
            $client setting set -key chatlist_closed -value $closed
            $self EmitEntry $chatJid
        }
        return ""
    }

    # reopen -jid J: back in the list, as the user opened it again. A chat
    # that was not closed is left alone, and nothing is emitted for it.
    tackymethod reopen {args} {
        set chatJid [$self ChatArg reopen $args]
        if {[$self Unclose $chatJid]} {
            $self EmitEntry $chatJid
        }
        return ""
    }

    # Drop chatJid from the closed chats; 1 when it was there.
    method Unclose {chatJid} {
        set closed [$self Closed]
        set at [lsearch -exact $closed $chatJid]
        if {$at < 0} { return 0 }
        $client setting set -key chatlist_closed -value [lreplace $closed $at $at]
        return 1
    }

    method ChatArg {verb opts} {
        if {![dict exists $opts -jid] || [dict get $opts -jid] eq ""} {
            error "chatlist $verb needs -jid"
        }
        return [dict get $opts -jid]
    }

    # The closed chat JIDs, read from the store each time as the pins are.
    # The sender's name as the author module words it (the nick in a room,
    # the contact's name in a 1:1), else the stored from_jid -- since 1.2.17
    # a 1:1 peer with no name by its local part (AuthorShownName).
    method AuthorName {chatJid fromJid} {
        if {$fromJid eq ""} { return "" }
        if {[catch {$client author get -chat $chatJid} names]} { set names {} }
        return [AuthorShownName $names $fromJid [jid bare [$client cget -jid]]]
    }

    method Closed {} {
        if {[catch {$client setting get -key chatlist_closed} closed]} {
            return {}
        }
        return $closed
    }

    # -- single-entry resolution (event path) ---------------------------

    # The unified entry for one chat JID, or "" if it belongs to no source
    # and has no chat history, readable or not.
    # The source is looked up first, and the unread tally, the pins and
    # the closed chats only for a chat that has a row: a presence from a
    # stranger costs the tail's lookup and no more.
    method EntryFor {chatJid} {
        if {[$self Secret $chatJid]} {
            # An MTProto secret chat another device owns has no row here.
            if {[$client privateChat $chatJid] eq "mtproto" && ![$client mtproto isChat $chatJid]} {
                return ""
            }
            set tail [$client message messagestore lastMessage $chatJid]
            set tally [$client message messagestore unreadTally $chatJid]
            return [$self MakeEntry $chatJid secret {} $tail $tally [$self Pins] [$self Closed] \
                "" [$self Marks]]
        }
        set bare [regsub {\?join$} $chatJid {}]
        set isRoom [expr {$bare ne $chatJid}]
        set tail [$client message messagestore lastMessage $chatJid]
        set dark [expr {$tail eq "" ? [$client message messagestore lastUnreadable $chatJid] : ""}]
        if {$isRoom && [$self IsMix $bare]} {
            set source mix
            set base [$self MixBase $bare]
        } elseif {$isRoom} {
            set source bookmarks
            set base [$self BookmarkEntry $bare]
        } else {
            set source roster
            set base [$self RosterEntry $bare]
        }
        if {$base eq ""} {
            # An MLS channel we are a member of is a row with no bookmark and
            # no history, as `get` (List) lists it: without it here, any
            # event on the channel (a ChannelStatus's <Changed> answered,
            # a presence, the bookmarks' sync) said <Remove> for the row its
            # maker had just been given, and the app had no way in until a
            # restart read the whole list again (lane FX-B, 2026-11-27).
            if {$tail eq "" && $dark eq "" && !($isRoom && ([$client muc Subscribed $bare]
                    || [$self IsMlsChannel $bare] || [$self IsMegolmRoom $bare]))} {
                return ""
            }
            set source free
            set base {}
        }
        set tally [$client message messagestore unreadTally $chatJid]
        return [$self MakeEntry $chatJid $source $base $tail $tally \
            [$self Pins] [$self Closed] $dark [$self Marks]]
    }

    # tail is the chat's newest message dict, or "" for a chat with no history;
    # pins is the pinned order and closed the closed chats, handed in so
    # `get` reads each once for the list. dark is the stamp of the chat's
    # newest message this device cannot read (messagestore lastUnreadable),
    # which dates a chat with no readable tail: such a chat has history, and
    # a front end lists it by its last_activity (anotherim-js #26), though
    # it carries no last_message to preview.
    method MakeEntry {chatJid source base tail tally pins closed {dark ""} {marks {}}} {
        if {[$self Secret $chatJid]} {
            return [$self MakeSecretEntry $chatJid $tail $tally $pins $closed $marks]
        }
        set unread [dict get $tally unread]
        set mentions [dict get $tally mentions]
        set entry $base
        dict set entry jid $chatJid
        dict set entry source $source
        # A room with no bookmark (an MLS channel's, a MUC/Sub one): its
        # groups from the account's private list (folders-0 section 3).
        if {$source eq "free" && [string match {*\?join} $chatJid]} {
            dict set entry groups [$self LooseGroups [regsub {\?join$} $chatJid {}]]
        }
        dict set entry groupchat [expr {[string match {*\?join} $chatJid] ? 1 : 0}]
        set isRoomEntry [dict get $entry groupchat]
        # kind: muc for a groupchat, mix for a XEP-0369 channel's, chat
        # otherwise.
        set kind [expr {$isRoomEntry ? "muc" : "chat"}]
        if {$isRoomEntry && [$self IsMix [regsub {\?join$} $chatJid {}]]} { set kind mix }
        set encPossible 1
        dict set entry kind $kind
        dict set entry encrypted_possible $encPossible
        dict set entry self [expr {!$isRoomEntry &&
            $chatJid eq [jid norm [jid bare [$client cget -jid]]]}]
        # XEP-0503: the space the room's disco#info names (muc SpaceOf).
        if {$isRoomEntry && ![catch {$client muc SpaceOf [regsub {\?join$} $chatJid {}]} sp]
                && $sp ne ""} {
            dict set entry space $sp
            # §5.5, since 1.3.0: whether the space lists the room.
            dict set entry space_verified [expr {![catch {$client spaces Verified \
                [regsub {\?join$} $chatJid {}]} v] && $v eq "1"}]
        }
        # A MUX channel (mux ChannelOf): the room it belongs to and its
        # kind, so a host groups a room's channels under it.
        if {$isRoomEntry && ![catch {$client mux ChannelOf [regsub {\?join$} $chatJid {}]} m2]
                && $m2 ne ""} {
            dict set entry mux_room [dict get $m2 room]
            dict set entry mux_kind [dict get $m2 kind]
            # An MLS text channel (mlschannel.tcl, since 1.3.0-rc1).
            dict set entry mux_mls [expr {[dict getdef $m2 mls 0] == 1}]
            # What a client needs to use it (mux-0 7.1), as learnt.
            dict set entry requires [dict getdef $m2 requires {}]
            # The heading its room lists it under (since 1.3.0-rc4), for
            # a workspace's category rules; "" for none or not known.
            dict set entry mux_category [dict getdef $m2 category ""]
        }
        # A MUX Megolm channel's Matrix room (mux MegolmOf, since
        # 1.3.0-rc7): the row of M?join lives under its MUX room, naming
        # the channel; its heading the channel's.
        if {$isRoomEntry && ![dict exists $entry mux_room]
                && ![catch {$client mux MegolmOf [regsub {\?join$} $chatJid {}]} mg] && $mg ne ""} {
            dict set entry mux_room [dict get $mg room]
            dict set entry mux_channel [dict get $mg channel]
            dict set entry mux_megolm 1
            dict set entry mux_kind text
            set mc ""
            catch {set mc [$client mux ChannelOf [dict get $mg channel]]}
            dict set entry mux_category [expr {$mc eq "" ? "" : [dict getdef $mc category ""]}]
        }
        # A broadcast channel: the kind its https://ns.another.im/room/1 form names
        # (muc KindOf), kept across restarts.
        dict set entry channel [expr {$isRoomEntry
            && ![catch {$client muc KindOf [regsub {\?join$} $chatJid {}]} rk]
            && $rk eq "channel"}]
        if {$tail ne ""} {
            # XEP-0245: a /me action's last line is "* <name> <rest>", the
            # name the author module gives the sender, as on a notification.
            if {[dict getdef $tail me 0]} {
                set content [dict get $tail content]
                set text [dict getdef $content body [dict getdef $content caption ""]]
                dict set tail me_text [styling::me_text $text \
                    [$self AuthorName $chatJid [dict getdef $tail from_jid ""]]]
            }
            dict set entry last_message $tail
            dict set entry last_activity [dict get $tail timestamp]
        } elseif {$dark ne ""} {
            dict set entry last_activity $dark
        } else {
            dict set entry last_activity 0
        }
        dict set entry unread $unread
        dict set entry unread_mentions $mentions
        dict set entry pinned [expr {[lsearch -exact $pins $chatJid] + 1}]
        dict set entry closed [expr {$chatJid in $closed}]
        dict set entry marked_unread [dict exists $marks $chatJid]
        # A call goes to a bare JID and one of its devices answers: a room
        # has no device, and a MUC PM has a nick where the device would be.
        set direct [expr {![dict get $entry groupchat] && [jid resource $chatJid] eq ""}]
        dict set entry callable [expr {$direct ? [$self Callable $chatJid] : 0}]
        # A gateway's user whose caps or gateway carry MTProto secret chats
        # (mtproto.tcl Capable): a front end offers to start one.
        dict set entry mtproto_capable [expr {$direct && [string first @ $chatJid] >= 0
            && ![catch {$client mtproto Capable $chatJid} c] && $c}]
        # An ordinary contact with a device online that speaks the direct
        # mode (mtproto.tcl DirectCapable): "Telegram-style secret chat".
        dict set entry mtproto_direct_capable [expr {$direct && [string first @ $chatJid] >= 0
            && ![catch {$client mtproto DirectCapable $chatJid} c] && $c}]
        # A Matrix chat (matrix.tcl): whether it is encrypted and its
        # members' devices' trust in one word; absent on any other.
        if {[$client has matrix] && ![catch {$client matrix entryOf $chatJid} mx] && $mx ne ""} {
            dict set entry matrix $mx
        }
        # Whether the contact announced OTR v3: a device online with
        # https://ns.another.im/otr/0 in its caps (otr.tcl capable), or a message of
        # theirs that carried OTR's whitespace tag (otr.tcl tagged).
        set contact [expr {$direct && [string first @ $chatJid] >= 0}]
        dict set entry otr_capable [expr {$contact
            && ![catch {$client otr capable $chatJid} c] && $c}]
        dict set entry otr_tagged [expr {$contact
            && ![catch {$client otr tagged $chatJid} c] && $c}]
        # A contact known to be a bot (caps.tcl bot: a client/bot identity
        # their devices or their disco#info gave, kept in the store).
        dict set entry bot [expr {$contact
            && ![catch {$client caps bot $chatJid} c] && $c}]
        # The show of the best resource, for the same bare JIDs a call
        # would reach; a room's occupants and a PM's nick have no dot.
        # Beside it the contact's XEP-0319 idle time, which a front end
        # may colour the dot by over the show; 0 for none.
        dict set entry presence [expr {$direct ? [$self ShowOf $chatJid] : ""}]
        dict set entry idle_since [expr {$direct ? [$client presence idle -jid $chatJid] : 0}]
        # The contact's one status (status.tcl: their mood, else the
        # presence status of the device they used last that has one), ""
        # for none and for a room; a change re-emits the row (OnStatus).
        set line ""
        if {$direct} { catch {set line [$client status line $chatJid]} }
        dict set entry status $line
        if {$direct} { $self Built $chatJid [$self StateOf $entry] }
        # The mute policy (notify.tcl, expiry applied) and the draft
        # (chatsync.tcl), both synced across the account's devices
        # (docs/protocol/mute-0.md, drafts-0.md): muted 0|1, muted_until
        # "" | never | RFC 3339, draft the text ("" for none), draft_ts its
        # microsecond stamp (0).
        set policy [$client notify get -chat $chatJid]
        dict set entry muted [dict get $policy muted]
        dict set entry muted_until [dict get $policy until]
        dict set entry notify [expr {![dict get $policy muted] ? "all"
            : [dict get $policy mentions] ? "mentions" : "none"}]
        dict set entry quiet [dict getdef $policy quiet 0]
        # The draft is chatsync's, which is built after this module: its
        # constructor applies the mute mirror, and each notify <Settings>
        # that raises rebuilds the row here before the client has the
        # component (an error logged per muted chat at every start). A row
        # built that early has no draft yet; chats <Draft> brings it.
        if {[catch {$client chatsync draftFor $chatJid} draft]} { set draft "" }
        dict set entry draft [expr {$draft eq "" ? "" : [dict get $draft text]}]
        dict set entry draft_ts [expr {$draft eq "" ? 0 : [dict get $draft ts]}]
        # The chat's own style (chatsync styleFor, chatstyle-0.md), absent
        # for none: the account's default is `chats style` with no -jid.
        if {![catch {$client chatsync styleFor $chatJid} style] && $style ne ""} {
            dict set entry style $style
        }
        if {![dict exists $entry name]} { dict set entry name "" }
        # A room whose bookmark names none (one accept_invite or a host's
        # bookmarks join wrote, another client's) is named as its disco#info
        # names itself (muc NameOf, kept across restarts).
        if {$isRoomEntry && [dict get $entry name] eq ""
                && ![catch {$client muc NameOf [regsub {\?join$} $chatJid {}]} rn]} {
            dict set entry name $rn
        }
        # A MUC PM (room@muc/nick, the only chat JID with a resource): its
        # room's chat JID, the nick, and the room's bookmark name ("" for a
        # room without one), so a front end can say whose and where; the
        # row's name is the nick when nothing else names it.
        set pm [expr {!$isRoomEntry && [string first / $chatJid] >= 0}]
        dict set entry pm $pm
        if {$pm} {
            set roomBare [jid bare $chatJid]
            set nick [jid resource $chatJid]
            set bm [$self BookmarkEntry $roomBare]
            dict set entry room $roomBare?join
            dict set entry nick $nick
            set roomName [if {$bm ne ""} {dict getdef $bm name ""}]
            if {$roomName eq "" && [catch {$client muc NameOf $roomBare} roomName]} { set roomName "" }
            dict set entry room_name $roomName
            if {[dict get $entry name] eq ""} { dict set entry name $nick }
        }
        # A person's row is named as the author module names its messages
        # (author.tcl): the roster name, else the nickname they publish
        # (XEP-0172, nick.tcl), else the nick their own latest 1:1 message
        # or subscribe carried (nick.tcl's header: never a room's, a PM's or
        # a relayed one, never for a JID the roster names), so the list and
        # the roster read as the replies and the notices do; "" (the host
        # shows the address) only when none says.
        # name_source says which: `roster`, `pep` or `carried`, so a host
        # can show the address beside a name nobody vouched for (AUDIT
        # 2026-10-25 #20); '' for a room's, a PM's or no name.
        set source ""
        if {!$isRoomEntry && !$pm} {
            if {[dict get $entry name] ne ""} {
                set source roster
            } elseif {![catch {$client nick Name $chatJid} published] && $published ne ""} {
                dict set entry name $published
                set source [expr {[$client nick get -jid $chatJid] ne "" ? "pep" : "carried"}]
            }
        }
        dict set entry name_source $source
        if {![dict exists $entry autojoin]} { dict set entry autojoin 0 }
        # A room we are not in, listed because an invite to it is waiting.
        dict set entry invited [expr {$isRoomEntry && ![dict get $entry autojoin]
            && [$client message messagestore pendingInvite $chatJid]}]
        return $entry
    }

    # -- secret chats (otr.tcl, mtproto.tcl) ----------------------------
    #
    # A secret chat is a row of its own beside the contact's, keyed by the
    # peer's full JID: kind `secret`, the contact's name and presence (peer
    # the bare JID, resource the device), its own last message, unread count,
    # mute, draft, pin and closed state, the OTR state and trust the lock is
    # drawn from, and whether the peer's key changed unseen. It is this
    # device's alone: its pin is kept out of the synced list (PinsItem) and
    # kept through another device's list (applyRemotePins), and `otr
    # forget` drops pin and close with the row.

    method Secret {chatJid} {
        expr {[$client privateChat $chatJid] ne ""}
    }

    method SecretChats {} {
        set jids {}
        catch {set jids [$client otr chats]}
        if {![catch {$client mtproto chats_local} more]} { lappend jids {*}$more }
        return $jids
    }

    # An MTProto secret chat (mtproto.tcl) is a row of the same shape: kind
    # `mtproto`, source `mtproto`, `peer` the contact (a gateway's user, its
    # name, avatar and presence), `mtproto_state`, `mtproto_owner` (this
    # device's resource; the chats other devices own have no row),
    # `mtproto_ttl`, the chat's self-destruct timer, `mtproto_verified` (the
    # user compared the key), and for a direct chat between two XMPP
    # devices (https://ns.another.im/mtproto-direct/0) `mtproto_direct` and
    # `mtproto_device`, the peer device's resource.
    method MakeSecretEntry {chatJid tail tally pins closed {marks {}}} {
        set private [$client privateChat $chatJid]
        set since 0
        set peer [jid norm [jid bare $chatJid]]
        set entry [$self RosterEntry $peer]
        dict set entry jid $chatJid
        dict set entry source [expr {$private eq "mtproto" ? "mtproto" : "secret"}]
        dict set entry kind [expr {$private eq "mtproto" ? "mtproto" : "secret"}]
        dict set entry groupchat 0
        dict set entry encrypted_possible 1
        dict set entry self 0
        dict set entry pm 0
        dict set entry peer $peer
        dict set entry resource [jid resource $chatJid]
        if {$private eq "mtproto"} {
            set st [$client mtproto entryState $chatJid]
            dict set entry mtproto_state [dict get $st state]
            dict set entry mtproto_owner [dict get $st owner]
            dict set entry mtproto_ttl [dict get $st ttl]
            dict set entry mtproto_direct [dict get $st direct]
            dict set entry mtproto_device [dict get $st device]
            dict set entry mtproto_verified [dict get $st verified]
        } else {
            set otr [$client otr entryState $chatJid]
            dict set entry otr_state [dict get $otr state]
            dict set entry otr_trust [dict get $otr trust]
            dict set entry otr_fingerprint_changed [dict get $otr fingerprint_changed]
            set since [dict getdef $otr since 0]
        }
        if {$tail ne ""} {
            dict set entry last_message $tail
            dict set entry last_activity [dict get $tail timestamp]
        } else {
            # An OTR chat with nothing said yet is dated by when it was
            # started, accepted or asked for, so it is listed among the
            # newest and not at the foot of the list, where neither the
            # one who started it nor the one asked found it (the user,
            # 2026-11-11).
            dict set entry last_activity $since
        }
        dict set entry unread [dict get $tally unread]
        dict set entry unread_mentions [dict get $tally mentions]
        dict set entry pinned [expr {[lsearch -exact $pins $chatJid] + 1}]
        dict set entry closed [expr {$chatJid in $closed}]
        dict set entry marked_unread [dict exists $marks $chatJid]
        dict set entry callable 0
        dict set entry bot 0
        dict set entry channel 0
        dict set entry presence [$self ShowOf $peer]
        dict set entry idle_since [$client presence idle -jid $peer]
        set policy [$client notify get -chat $chatJid]
        dict set entry muted [dict get $policy muted]
        dict set entry muted_until [dict get $policy until]
        dict set entry notify [expr {![dict get $policy muted] ? "all"
            : [dict get $policy mentions] ? "mentions" : "none"}]
        dict set entry quiet [dict getdef $policy quiet 0]
        if {[catch {$client chatsync draftFor $chatJid} draft]} { set draft "" }
        dict set entry draft [expr {$draft eq "" ? "" : [dict get $draft text]}]
        dict set entry draft_ts [expr {$draft eq "" ? 0 : [dict get $draft ts]}]
        # The chat's own style (chatsync styleFor, chatstyle-0.md), absent
        # for none: the account's default is `chats style` with no -jid.
        if {![catch {$client chatsync styleFor $chatJid} style] && $style ne ""} {
            dict set entry style $style
        }
        if {![dict exists $entry name]} { dict set entry name "" }
        if {[dict get $entry name] eq ""
                && ![catch {$client nick Name $peer} published] && $published ne ""} {
            dict set entry name $published
        }
        if {![dict exists $entry autojoin]} { dict set entry autojoin 0 }
        dict set entry invited 0
        return $entry
    }

    # The pins, the marks and the closed chats forget a secret chat `otr
    # forget` wiped.
    method forgetChat {chatJid} {
        set pins [$self Pins]
        set at [lsearch -exact $pins $chatJid]
        if {$at >= 0} {
            $client setting set -key chatlist_pinned -value [lreplace $pins $at $at]
        }
        set marks [$self Marks]
        if {[dict exists $marks $chatJid]} {
            dict unset marks $chatJid
            $client setting set -key chatlist_unread -value $marks
        }
        $self Unclose $chatJid
    }

    # The show a row carries for a bare JID: the presence module's best
    # resource, with its offline shape read as "" (no dot, not a fourth
    # colour).
    method ShowOf {bare} {
        set show [dict get [$client presence get -jid $bare] show]
        return [expr {$show eq "offline" ? "" : $show}]
    }

    # -- source lookups -------------------------------------------------

    # By the roster table's key: this runs on every presence change that
    # moved a row's dot, and a walk of the whole roster here made a login
    # flood cost stanzas times contacts.
    method RosterEntry {bare} {
        # A MIX channel's roster item is no contact (its chat is ?join).
        if {[$self IsMix $bare]} { return "" }
        set item [$client roster itemOf $bare]
        if {$item eq "" || [dict get $item jid] ne $bare} { return "" }
        return $item
    }

    # -- MIX channels (mix.tcl) ------------------------------------------

    method IsMix {bare} {
        expr {[$client has mix] && ![catch {$client mix IsChannel $bare} c] && $c}
    }

    # A channel's base: its JID and the name its information node gives.
    method MixBase {bare} {
        set e [$client mix Entry [jid norm $bare]]
        dict create jid [dict get $e jid] name [dict get $e name]
    }

    method MixChannels {} {
        if {![$client has mix] || [catch {$client mix list} list]} { return {} }
        lmap e $list { dict create jid [dict get $e jid] name [dict get $e name] }
    }

    method OnMixChanged {args} {
        $client emit chatlist <Changed>
    }

    method BookmarkEntry {bare} {
        foreach item [$client bookmarks get] {
            if {[dict get $item jid] eq $bare} { return $item }
        }
        return ""
    }

    # A per-chat map's value for one chat, "" when it has no entry.
    method Lookup {map key} {
        if {[dict exists $map $key]} { return [dict get $map $key] }
        return ""
    }

    method Tally {tallies chatJid} {
        if {[dict exists $tallies $chatJid]} {
            return [dict get $tallies $chatJid]
        }
        return {unread 0 mentions 0}
    }

    # -- event funnel ---------------------------------------------------

    method OnRosterChanged {args} {
        array set opts {-action "" -jid ""}
        array set opts $args
        if {$opts(-action) eq "clear" || $opts(-jid) eq ""} {
            $client emit chatlist <Changed>
            return
        }
        $self EmitEntry $opts(-jid)
    }

    method OnNickChanged {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        # Only a row the list has: a nickname heard from anyone else is no
        # chat to add, nor one to remove.
        set bare [jid bare $opts(-jid)]
        set entry [$self EntryFor $bare]
        if {$entry ne ""} {
            $self Said $bare $entry
            $client emit chatlist <Item> -jid $bare -item $entry
        }
    }

    method OnBookmarkChanged {args} {
        array set opts {-action "" -jid ""}
        array set opts $args
        if {$opts(-action) eq "clear" || $opts(-jid) eq ""} {
            $client emit chatlist <Changed>
            return
        }
        $self EmitEntry $opts(-jid)?join
    }

    method OnRoomState {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        $self EmitEntry $opts(-jid)?join
    }


    # A genuinely new message in the chat (chats.tcl skips backfill): a
    # closed chat comes back with it.
    method OnNewMessage {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        $self Unclose $opts(-jid)
        $self EmitEntry $opts(-jid)
    }

    method OnChatUpdated {args} {
        array set opts {-jid ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        $self EmitEntry $opts(-jid)
    }

    # A read point past the moment the chat was marked unread takes the
    # mark away (a message of ours, or a read on another device of ours
    # after the mark); one short of it is a device catching up on what was
    # read before, and leaves it. Unmark re-emits the row.
    method OnOwnRead {args} {
        array set opts {-jid "" -timestamp ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        set marks [$self Marks]
        if {[dict exists $marks $opts(-jid)] && [string is entier -strict $opts(-timestamp)]
                && $opts(-timestamp) > [dict get $marks $opts(-jid)]
                && [$self Unmark $opts(-jid)]} {
            return
        }
        $self EmitEntry $opts(-jid)
    }

    method OnReadHere {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid ne ""} { $self Unmark $jid }
    }

    # -jid "" is the account run's close, after its per-chat ones.
    method OnCatchupDone {args} {
        array set opts {-jid "" -count 0}
        array set opts $args
        if {$opts(-jid) eq "" || !$opts(-count)} return
        $self EmitIfChat $opts(-jid)
    }

    # Only a change to the tail row is a chat-list change.
    method OnTailChanged {args} {
        array set opts {-jid "" -timestamp "" -message ""}
        array set opts $args
        if {$opts(-timestamp) eq "" && $opts(-message) ne ""} {
            set opts(-timestamp) [dict get $opts(-message) timestamp]
        }
        $self EmitIfTail $opts(-jid) $opts(-timestamp)
    }

    # A new tail this device cannot read: only a chat that has nothing
    # readable takes its row's date from it, but the event says no more
    # than the stamp, and a run or a placeholder is seldom the tail.
    method OnTail {args} {
        array set opts {-jid "" -timestamp ""}
        array set opts $args
        if {$opts(-jid) eq "" || $opts(-timestamp) eq ""} return
        set row [$client message messagestore rowAt $opts(-jid) $opts(-timestamp)]
        if {$row eq "" || [dict getdef $row unreadable ""] eq ""} return
        $self EmitEntry $opts(-jid)
    }

    # A confirmation may relocate the row: test where it landed.
    method OnTailConfirmed {args} {
        array set opts {-jid "" -newtimestamp ""}
        array set opts $args
        $self EmitIfTail $opts(-jid) $opts(-newtimestamp)
    }

    # The newest row is the tail, or a caption folded into the tail
    # (XEP-0367, messagestore foldCaption): a mark on the picture whose
    # caption came after it is a mark on the row the list shows
    # (libtacky #14).
    # The row at -timestamp is gone, so EmitIfTail cannot ask whether it
    # was the tail: it was when nothing in the chat is newer.
    method OnRowGone {args} {
        array set opts {-jid "" -timestamp ""}
        array set opts $args
        if {$opts(-jid) eq "" || $opts(-timestamp) eq ""} return
        set max [$client message max_timestamp -chat $opts(-jid)]
        if {$max ne "" && $max > $opts(-timestamp)} return
        $self EmitEntry $opts(-jid)
    }
    method EmitIfTail {chatJid ts} {
        if {$chatJid eq "" || $ts eq ""} return
        set max [$client message max_timestamp -chat $chatJid]
        if {$ts ne $max} {
            if {$max eq ""} return
            set facts [$client message messagestore rowFacts $chatJid $max]
            if {$facts eq "" || [dict get $facts attached_ts] ne $ts} return
        }
        $self EmitEntry $chatJid
    }

    # Every show change on every resource comes through here, so only a
    # chat whose callable or presence moved is re-emitted: a status line
    # or a priority change alone says nothing a row draws. A JID that is
    # no chat is not emitted at all, and never as a <Remove>: to presence a
    # room's occupants are resources of the room's bare JID, which is no
    # chat.
    method OnPresenceChanged {args} {
        array set opts {-action "" -jid ""}
        array set opts $args
        if {$opts(-action) eq "clear"} {
            # Every resource went with the session; only the chats that
            # were callable, had a dot or offered a secret chat in a state
            # anybody may hold have anything new to say.
            set were {}
            foreach {bare states} [array get Told] {
                foreach st $states {
                    if {$st ne $NoPresence} { lappend were $bare; break }
                }
            }
            array unset Told *
            foreach bare [lsort $were] { $self EmitIfChat $bare }
            return
        }
        if {$opts(-jid) eq ""} return
        set bare $opts(-jid)
        set told [expr {[info exists Told($bare)] ? $Told($bare) : [list $NoPresence]}]
        set now [list [$self Callable $bare] \
            [list [$self ShowOf $bare] [$client presence idle -jid $bare]] \
            [$self OffersOf $bare]]
        if {$told eq [list $now]} return
        # Kept for a JID that turns out to be no chat as well, so a
        # stranger's next presence with the same show is not looked up
        # again; a chat's <Item> (Said) writes its own.
        set Told($bare) [list $now]
        $self EmitIfChat $bare
    }

    # A direct row's presence state, as Told keeps it.
    method StateOf {entry} {
        list [dict get $entry callable] \
            [list [dict get $entry presence] [dict get $entry idle_since]] \
            [list [dict get $entry otr_capable] [dict get $entry mtproto_direct_capable]]
    }

    # A row built: whoever it was handed to may hold its state from now on.
    method Built {chatJid state} {
        if {![info exists Told($chatJid)]} {
            set Told($chatJid) [list $state]
        } elseif {$state ni $Told($chatJid)} {
            lappend Told($chatJid) $state
        }
    }

    # A row said as <Item>: the host holds its state and no other.
    method Said {chatJid entry} {
        if {[dict get $entry source] in {secret mtproto} || [dict get $entry groupchat]
                || [jid resource $chatJid] ne ""} return
        set Told($chatJid) [list [$self StateOf $entry]]
    }

    # A contact turned out a bot, or a person after all (caps.tcl): their
    # chat, when they have one, is said again; a stranger with none is not.
    method OnBot {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid ne ""} { $self EmitIfChat $jid }
    }

    # A contact's one status moved (status.tcl, said once per change): the
    # row carries it, so the chat with them is said again.
    method OnStatus {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid ne ""} { $self EmitIfChat $jid }
    }

    # Whether a 1:1 chat can be rung: the peer's caps carry the Jingle call
    # features, or it is a Matrix chat whose gateway carries calls
    # (matrix.tcl callable, matrixcall.tcl).
    method Callable {bare} {
        if {[$client caps callable $bare]} { return 1 }
        expr {[$client has matrix] && ![catch {$client matrix Callable $bare} m] && $m == 1}
    }

    # The secret chats a contact's devices online announce, as a row's
    # otr_capable and mtproto_direct_capable say them.
    method OffersOf {bare} {
        if {[string first @ $bare] < 0} { return {0 0} }
        list [expr {![catch {$client otr capable $bare} c] && $c}] \
            [expr {![catch {$client mtproto DirectCapable $bare} c] && $c}]
    }

    # Whether $bare is an MLS channel this device is a member of (mls
    # Channels: its group known, not off), as List takes them.
    method IsMlsChannel {bare} {
        if {![$client has mls] || [catch {$client mls Channels} cs]} { return 0 }
        expr {[jid norm $bare] in $cs}
    }

    # Whether $bare is a MUX Megolm channel's Matrix room (mux MegolmOf).
    method IsMegolmRoom {bare} {
        expr {[$client has mux] && ![catch {$client mux MegolmOf $bare} mg] && $mg ne ""}
    }

    method EmitIfChat {chatJid} {
        set entry [$self EntryFor $chatJid]
        if {$entry ne ""} {
            $self Said $chatJid $entry
            $self NoteLive $chatJid $entry
            $client emit chatlist <Item> -jid $chatJid -item $entry
        }
    }

    method EmitEntry {chatJid} {
        set entry [$self EntryFor $chatJid]
        $self NoteLive $chatJid $entry
        if {$entry eq ""} {
            $client emit chatlist <Remove> -jid $chatJid
        } else {
            $self Said $chatJid $entry
            $client emit chatlist <Item> -jid $chatJid -item $entry
        }
    }
}
