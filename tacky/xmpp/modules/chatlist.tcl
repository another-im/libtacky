# tacky_chatlist - one flat list of chat entries (roster + bookmarks + chats).
#
# The list is the union of roster contacts, bookmarked rooms, rooms we are
# subscribed to (ejabberd's MUC/Sub: their messages come without a join),
# rooms we are in, and any chat with message history. Each entry is keyed
# by its chat JID and carries a `source`:
#   roster     - a roster contact (bare JID)
#   bookmarks  - a bookmarked room (room@muc?join)
#   free       - has chat history, or is a subscribed room or one we are
#                in, but is in neither roster nor bookmarks
#
# A room we are in (our self-presence came, muc <Joined>; never a hidden
# one, a group call's) is a row though nothing else names it, since 1.3.4:
# an anonymous account keeps no bookmarks, and a MUX room refuses a guest
# its archive and a subscription, so a guest's lobby had no row until its
# first message (anotherim-js#202). The stay is the row's for as long as
# it lasts (`Present`): a leave of ours (muc `leave`, or a <Left> not
# involuntary), a removal the room gave a status code for (a kick, a ban,
# members-only, a shutdown), a destroy or a join that failed ends it, and
# the row goes (<Remove>) unless something else lists the room. A stream
# that went is no leave when the room is joined again by itself: an
# anonymous account's rooms are (muc LeaveStale and GuestRooms, then
# GuestRejoin), so they keep their rows through it; a registered
# account's room with no bookmark is not, and its row goes with the
# stream.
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
# top of the list, 0 for the rest; `pin`, `unpin` and `move` change it. The
# order lives in the account's `setting` bucket (key chatlist_pinned, a list
# of chat JIDs, this device's working copy) and goes to the account's other
# devices through the sync store's open tier (sync.tcl; no XEP carries a pin
# for a 1:1 chat, and XEP-0469 pins bookmarks, rooms only), one entry per
# pinned chat (docs/protocol/sync-0.md section 7.4):
#   chatpin/<chat>  {"weight":N}
# the order ascending weight, ties by key. A pin goes after the highest
# weight there (+1024, or the clock's microseconds where more), an unpin is a tombstone, and a move writes the moved
# chat alone, midway between its new neighbours, while there is room
# between them, else every pin again 1024 apart; so two devices pinning at
# once both keep their pins. Another device's entry places its chat among
# the pins here by weight; a pin here the store has no entry for (one the
# store refused) keeps its place, after the pin before it. A pinned chat
# this device has no row for yet is kept, in its place, and the places
# count it, so a row's `pinned` may skip a number until that chat's row
# appears. Closed chats are never synced. An entry whose chat is no chat
# JID is left out.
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
# chat JID -> the microsecond it was made) and goes to the account's other
# devices as the pins do, an entry per marked chat, a tombstone for a mark
# taken away:
#   unread/<chat>   {"ts":MICROSECONDS}
# A secret chat's pin and mark are this device's alone.
#
# Before 1.4.0 the pins, the marks and the private groups (below) went
# whole, sealed, on nodes of their own (https://ns.another.im/chatpins/0,
# chatunread/0, folders/0's private list), a newer list replacing the
# other. Each device reads them once, at its first session with the sync
# store's open tier read (sync:<Settled>), to move them into the store
# (docs/protocol/sync-0.md section 7.5, OnSyncSettled): never again after,
# never written, deleted once moved, and again when a 1.3 device puts one
# back (sync.tcl OldRun). The
# list stamps (chatlist_pinned_ts, chatlist_unread_ts, chatlist_folders_ts)
# are what that one read compares with.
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
# from its Bots and its Groups from its Channels. `bot` is 1 for a 1:1
# chat whose contact is known to be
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
# expiry applied (notify.tcl), synced to the account's other devices over a
# private PEP node (docs/protocol/mute-0.md); a change re-emits the entry.
# A chat's draft and style are the host's since 1.3.0 (the sync store).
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
        # A mute changes the row (docs/protocol/mute-0.md); it carries -jid.
        $client bus subscribe $self notify:<Settings> [mymethod OnChatUpdated]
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
        # A room we are in is a row while we are (the header).
        $client bus subscribe $self muc:<Joined> [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Leaving> [mymethod OnMucLeaving]
        $client bus subscribe $self muc:<Left> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Error> [mymethod OnMucError]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucDestroyed]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        # The sync store's open tier carries the pins, marks and groups;
        # its first read of a session moves the old nodes' lists in.
        $client bus subscribe $self sync:<Settled> [mymethod OnSyncSettled]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $self DeclareOld
    }

    # The old nodes, read once under their old rules for the move
    # (sync-0.md section 7.5), never written; each retired once its list is
    # in the store (MoveFinish). A name declared already is left.
    method DeclareOld {} {
        catch {$client pte_seal sync chatpins -node $NS_PINS -legacy 1 -what "pinned chats" \
            -list "a pinned chats list" -signer verified -stamp [mymethod pinsTs] \
            -apply [mymethod ApplyPinsItem] -settled [mymethod OldRead chatpin]}
        catch {$client pte_seal sync chatunread -node $NS_UNREAD -legacy 1 -what "chats marked unread" \
            -list "a list of chats marked unread" -signer verified -stamp [mymethod marksTs] \
            -apply [mymethod ApplyMarksItem] -settled [mymethod OldRead unread]}
        # The groups of rooms with no bookmark, since
        # 1.3.0: docs/protocol/folders-0.md section 3.
        catch {$client pte_seal sync chatfolders -node $NS_FOLDERS -legacy 1 \
            -what "groups of rooms with no bookmark" -list "a list of rooms' groups" \
            -signer verified -stamp [mymethod foldersTs] -apply [mymethod ApplyFoldersItem] \
            -settled [mymethod OldRead folders]}
    }

    typevariable NS_PINS https://ns.another.im/chatpins/0
    typevariable NS_UNREAD https://ns.another.im/chatunread/0
    typevariable NS_FOLDERS https://ns.another.im/folders/0
    # bare JID -> the presence states anybody may hold for its row, to
    # tell a presence change that moved one from the many that did not:
    # each state {callable {show idle_since} {otr_capable}} (a caps answer that moves an offer re-emits
    # the row though the show and callable stay). An <Item> said makes it
    # that one state (Said); a row built and handed elsewhere -- a `chatlist
    # get` answer, which a host may read for its tray or its unread count
    # and not apply to its rows, a pin's or a tag's check -- only adds its
    # state (Built). A presence change is skipped only while one state is
    # held and it is the change's; else a change coalesced under a flood
    # (presencemod Changed) and built into a row read meanwhile would never
    # be said, and the host's row stay offline while `presence get` said
    # online.
    variable Told -array {}
    # Normalised room bare JID -> 1: the rooms we were taken into (muc
    # <Joined>) and are still in, or are to be joined again by themselves
    # after the stream that went (the header). Memory only.
    variable Present {}
    # The state of a row with no presence: not callable, no dot, no offer.
    typevariable NoPresence {0 {{} 0} 0}

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # -- the whole list -------------------------------------------------

    # The rows read the installation's settings once for the list
    # (tacky_setting_memo): matrix, mtproto and otr ask per row whether
    # they are on.
    tackymethod get {args} {
        tacky_setting_memo { $self List }
    }

    # The row's `notify` word for a policy (notify get): `all` unmuted,
    # `mentions` a room muted with mentions through, `none` muted outright.
    # A 1:1 chat has no mention to let through (notify ownLevel), so its
    # mute is `none` whatever its kept mentions flag says: a host reading
    # `mentions` there would let its pushes through as a room's.
    proc NotifyWord {chatJid policy} {
        if {![dict get $policy muted]} { return all }
        if {[string match {*\?join} $chatJid] && [dict get $policy mentions]} { return mentions }
        return none
    }

    # What most chats have nothing of, read once for the whole list rather
    # than asked of every module for every row (issue #126: of 200 chats'
    # 49 ms, 35 went to some sixty questions a row, a statement each for
    # many, and nearly all answered "none"):
    #   online  bare JID -> 1: a device available (presence)
    #   status  bare JID -> 1: `status line` may say something
    #   names   bare JID -> {name source}: nick Names
    #   notify  chat JID -> 1: a notification policy was set
    #   matrix  gateway domain or bare JID -> 1 (matrix Holds)
    #   mtproto gateway domain -> 1 (mtproto Domains)
    # MakeEntry asks the module itself for a chat that is in one, and has
    # the module's answer for "none" for one that is not. Nothing is kept
    # past the call, so nothing has to be told that it changed; a single
    # row (EntryFor) is made without.
    method Facts {} {
        set out {}
        foreach {fact jids} [list online [$client presence OnlineJids] status [$client status Holders]] {
            set d {}
            foreach jid $jids { dict set d $jid 1 }
            dict set out $fact $d
        }
        dict set out names [$client nick Names]
        dict set out notify [$client notify SetChats]
        dict set out matrix [expr {[$client has matrix] ? [$client matrix Holds] : ""}]
        dict set out mtproto [expr {[$client has mtproto] ? [$client mtproto Domains] : ""}]
        return $out
    }

    # One row of `get` (List): MakeEntry's, appended to the list named. A
    # chat with no row (MakeEntry's "") is left out, and so is one whose row
    # could not be made, with a warning: one chat's fault is not the whole
    # list's. On the owner's phone every `get` failed for nine days over one
    # chat (2026-12-02 to 12-11, the case MakeEntry now leaves out), the
    # list empty after each reload of the page but for what events brought.
    method Row {listVar makeArgs} {
        upvar 1 $listVar entries
        if {[catch {$self MakeEntry {*}$makeArgs} entry]} {
            jlog warn "chatlist: a chat's row could not be made, left out of the list: $entry"
            return
        }
        if {$entry ne ""} { lappend entries $entry }
    }

    method List {} {
        set tails [$client message messagestore lastMessages]
        set darks [$client message messagestore lastUnreadables]
        set tallies [$client message messagestore unreadTallies]
        set pins [$self Pins]
        set closed [$self Closed]
        set marks [$self Marks]
        # Without them each row asks for itself: never the whole list's fault.
        if {[catch {$self Facts} facts]} {
            jlog warn "chatlist: made row by row: $facts"
            set facts ""
        }

        set entries {}
        set seen {}
        # A store may hold rows under an empty chat JID (an unreadable run
        # and a hole a catch-up filed with no chat): no chat to list, and
        # MakeEntry's `jid resource ""` failed the whole `get` with
        # "Invalid JID: ".
        dict set seen "" 1

        foreach item [$client roster get] {
            set bare [dict get $item jid]
            $self Row entries [list $bare roster $item \
                [$self Lookup $tails $bare] [$self Tally $tallies $bare] $pins $closed \
                [$self Lookup $darks $bare] $marks $facts]
            dict set seen $bare 1
        }
        foreach item [$client bookmarks get] {
            set chatJid [dict get $item jid]?join
            $self Row entries [list $chatJid bookmarks $item \
                [$self Lookup $tails $chatJid] [$self Tally $tallies $chatJid] $pins $closed \
                [$self Lookup $darks $chatJid] $marks $facts]
            dict set seen $chatJid 1
        }
        dict for {chatJid tail} $tails {
            if {[dict exists $seen $chatJid]} continue
            $self Row entries [list $chatJid free {} $tail \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks $facts]
            dict set seen $chatJid 1
        }
        # A chat whose every message is one this device cannot read.
        dict for {chatJid dark} $darks {
            if {[dict exists $seen $chatJid]} continue
            $self Row entries [list $chatJid free {} "" \
                [$self Tally $tallies $chatJid] $pins $closed $dark $marks $facts]
            dict set seen $chatJid 1
        }
        foreach room [$client muc SubscribedRooms] {
            set chatJid $room?join
            if {[dict exists $seen $chatJid]} continue
            $self Row entries [list $chatJid free {} "" \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        # A room we are in that nothing above lists (the header).
        foreach room [$self PresentRooms] {
            set chatJid $room?join
            if {[dict exists $seen $chatJid]} continue
            $self Row entries [list $chatJid free {} "" \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        # A secret chat is a row with or without history (otr.tcl,
        # mtproto.tcl).
        foreach chatJid [$self SecretChats] {
            if {[dict exists $seen $chatJid]} continue
            $self Row entries [list $chatJid secret {} "" \
                [$self Tally $tallies $chatJid] $pins $closed "" $marks]
            dict set seen $chatJid 1
        }
        return $entries
    }

    # -- pinning --------------------------------------------------------

    # pin -jid J: to the foot of the pinned run, or left where it is when it
    # is already pinned. A change goes into the sync store (PinsChangedHere),
    # and every row whose place moved is re-emitted: an unpin moves the
    # places of everything behind it, and the frontend sorts on the place,
    # not on membership. A pin or unpin that changes nothing writes nothing;
    # a secret chat's pin is kept here alone.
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
    # first is the first, any place after the foot the foot. Written and
    # re-emitted as a pin is; a move to the place it has is neither. A
    # secret chat's pin stays on this device wherever it moves, and keeps
    # its place there through another device's changes (PlaceKept).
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
            $self PinsChangedHere $pins $chatJid
        }
        return $pins
    }

    # The pins here become $pins; the store follows for the synced ones: a
    # chat no longer pinned a tombstone, each chat with no weight yet (and
    # $moved, a chat moved) a weight between its neighbours (PinWeights).
    method PinsChangedHere {pins {moved ""}} {
        set before [$self Pins]
        $self SetPins $pins
        set T [$self Store]
        if {$T eq ""} return
        set now [$self Synced $pins]
        foreach chatJid [$self Synced $before] {
            if {$chatJid ni $now} { $self Own $T delete chatpin/$chatJid }
        }
        dict for {chatJid w} [$self PinWeights $T $now $moved] {
            $self Own $T set chatpin/$chatJid [::tacky::core::json::object weight $w]
        }
    }

    # The pins the store carries: every one but a secret chat's.
    method Synced {pins} {
        lmap jid $pins { if {[$self Secret $jid]} continue; string cat $jid }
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

    # The old pins list's stamp (the one read of chatpins/0), 0 for none.
    # A list stamp kept in setting $key, 0 for none; one too far ahead
    # (kept before 1.4.0 bounded them) is 1, and saved so (pte_seal
    # healed).
    method StampSetting {key} {
        if {[catch {$client setting get -key $key} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        set h [::xmpp::client::pte_seal::healed $ts]
        if {$h != $ts} { catch {$client setting set -key $key -value $h} }
        return $h
    }

    method pinsTs {} { $self StampSetting chatlist_pinned_ts }

    # A chat's weight in the store, "" for none (no entry, a tombstone, a
    # value that is no {"weight":N}).
    proc WeightOf {entry} {
        if {$entry eq "" || [dict get $entry del]
                || [catch {::tacky::core::json::parse [dict get $entry value]} v]
                || [catch {dict get $v weight} w] || ![string is entier -strict $w]} {
            return ""
        }
        return $w
    }

    # Whether {w1 c1} sorts before {w2 c2}: ascending weight, ties by key.
    proc Before {w1 c1 w2 c2} {
        expr {$w1 < $w2 || ($w1 == $w2 && [string compare $c1 $c2] < 0)}
    }

    # chat -> the weight to write for each chat of $order (the synced pins,
    # in order) whose weight is missing or $moved: midway between the
    # weights of its neighbours, after the highest weight the store holds
    # (+STEP) at the foot, or the clock's microseconds where they are more
    # (pins made on two devices that did not hear each other then stand in
    # the order they were made, not one of each in turn), STEP before the
    # first at the head. When the
    # weights held are out of order or no room is left between two, every
    # chat of $order is numbered again, STEP apart.
    typevariable STEP 1024
    # The clock a pin at the foot is weighed by, microseconds: ten pins made
    # in a row run ahead of it by hundredths of a second, not by ten.
    typevariable PinClock {tacky::clock microseconds}
    method PinWeights {T order moved} {
        set have {}
        set top ""
        foreach {key entry} [$T own_list chatpin/] {
            set w [WeightOf $entry]
            if {$w eq ""} continue
            if {$top eq "" || $w > $top} { set top $w }
            set c [string range $key 8 end]
            if {$c in $order && $c ne $moved} { dict set have $c $w }
        }
        set now [{*}$PinClock]
        set ok 1
        set prev ""
        foreach c $order {
            if {![dict exists $have $c]} continue
            set w [dict get $have $c]
            if {$prev ne "" && ![Before {*}$prev $w $c]} { set ok 0; break }
            set prev [list $w $c]
        }
        set out {}
        if {$ok} {
            set n [llength $order]
            for {set i 0} {$i < $n} {incr i} {
                set c [lindex $order $i]
                if {[dict exists $have $c]} continue
                set lo ""
                for {set k [expr {$i - 1}]} {$k >= 0} {incr k -1} {
                    set p [lindex $order $k]
                    if {[dict exists $have $p]} { set lo [dict get $have $p]; break }
                }
                set hi ""
                for {set k [expr {$i + 1}]} {$k < $n} {incr k} {
                    set p [lindex $order $k]
                    if {[dict exists $have $p]} { set hi [dict get $have $p]; break }
                }
                if {$hi eq ""} {
                    set base [expr {$lo eq "" ? ($top eq "" ? 0 : $top) : ($top eq "" || $lo > $top ? $lo : $top)}]
                    set w [expr {max($base + $STEP, $now)}]
                } elseif {$lo eq ""} {
                    set w [expr {$hi - $STEP}]
                } elseif {$hi - $lo >= 2} {
                    set w [expr {$lo + ($hi - $lo) / 2}]
                } else {
                    set ok 0
                    break
                }
                dict set have $c $w
                dict set out $c $w
                if {$top eq "" || $w > $top} { set top $w }
            }
        }
        if {!$ok} {
            set out {}
            set i 0
            foreach c $order { dict set out $c [expr {[incr i] * $STEP}] }
        }
        return $out
    }

    # The store's pins applied here: its live entries in their order, each
    # pin here the store holds nothing of (a secret chat's, one the store
    # refused) kept after the pin before it (PlaceKept); a tombstone's chat
    # unpinned. The rows whose place moved are re-emitted.
    method PinsFromStore {} {
        set T [$self Store]
        if {$T eq ""} return
        set rows {}
        set known {}
        foreach {key entry} [$T own_list chatpin/ -deleted 1] {
            set c [string range $key 8 end]
            if {![::tacky_chatsync::IsChatJid $c] || [$self Secret $c]} continue
            dict set known $c 1
            set w [WeightOf $entry]
            if {$w ne ""} { lappend rows [list $w $c] }
        }
        # Ascending weight, ties by key (lsort is stable).
        set order [lmap r [lsort -integer -index 0 [lsort -index 1 $rows]] { lindex $r 1 }]
        set pins [$self PlaceKept [$self Pins] $order \
            [list apply {{self known c} { expr {[$self Secret $c] || ![dict exists $known $c]} }} $self $known]]
        if {$pins ne [$self Pins]} { $self SetPins $pins }
    }

    # $new with each chat of $old that {*}$keep CHAT says stays and $new
    # lacks put back right after the pin before it in $old that the result
    # holds (one put back already counted), at the head when none is, so a
    # place the user moved it to survives.
    method PlaceKept {old new keep} {
        for {set i 0} {$i < [llength $old]} {incr i} {
            set jid [lindex $old $i]
            if {$jid in $new || ![{*}$keep $jid]} continue
            set at 0
            for {set k [expr {$i - 1}]} {$k >= 0} {incr k -1} {
                set before [lsearch -exact $new [lindex $old $k]]
                if {$before >= 0} { set at [expr {$before + 1}]; break }
            }
            set new [linsert $new $at $jid]
        }
        return $new
    }

    # The old node's list (the move's one read): its chat JIDs in order, one
    # that is no chat JID left out, a repeated one kept once; an error for
    # XML that is no such list.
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
        $self applyOldPins $ts $jids
    }

    # The old node's list, stamped $ts, replaces the pins here whole when
    # it is newer, as it did in 1.3.10; this device's secret chats keep
    # their pins and places (PlaceKept). 1 when applied, 0 for one not
    # newer.
    method applyOldPins {ts jids} {
        if {![string is entier -strict $ts] || $ts <= [$self pinsTs]} { return 0 }
        $self SetPins [$self PlaceKept [$self Pins] $jids [mymethod Secret]] $ts
        return 1
    }

    # The pins kept (and, for the old node's list, its stamp), then every
    # chat whose place moved told: one still pinned only when it has a row
    # (a pin made on another device whose chat is not here has nothing to
    # say), one that left the run whatever it is (its row, or its <Remove>).
    method SetPins {pins {ts ""}} {
        set before [$self Pins]
        $client setting set -key chatlist_pinned -value $pins
        if {$ts ne ""} { $client setting set -key chatlist_pinned_ts -value $ts }
        set touched {}
        foreach chatJid [concat $before $pins] {
            if {[dict exists $touched $chatJid]} continue
            dict set touched $chatJid 1
            if {[lsearch -exact $before $chatJid] == [lsearch -exact $pins $chatJid]} continue
            if {$chatJid in $pins} {
                $self EmitIfChat $chatJid
            } else {
                $self EmitEntry $chatJid
            }
        }
    }

    # -- marked unread --------------------------------------------------

    # mark_unread -jid J -on 1|0: the chat marked unread, or the mark taken
    # away. A mark needs a row, as a pin does; one already there keeps its
    # moment, and taking away one that is not there changes nothing. A
    # change goes into the sync store unless it is a secret chat's (kept
    # here, as its pin is); the row is re-emitted with its marked_unread.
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

    # The marks here become $marks; the store follows for every chat but a
    # secret one: a mark that came or moved an entry, one that went a
    # tombstone.
    method MarksChangedHere {marks} {
        set before [$self Marks]
        $self SetMarks $marks $before
        set T [$self Store]
        if {$T eq ""} return
        set was [$self SyncedMarks $before]
        set now [$self SyncedMarks $marks]
        dict for {jid at} $was {
            if {![dict exists $now $jid]} { $self Own $T delete unread/$jid }
        }
        dict for {jid at} $now {
            if {![dict exists $was $jid] || [dict get $was $jid] ne $at} {
                $self Own $T set unread/$jid [::tacky::core::json::object ts $at]
            }
        }
    }

    # The marks the store carries: every one but a secret chat's.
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

    # The old marks list's stamp (the one read of chatunread/0), 0 for none.
    method marksTs {} { $self StampSetting chatlist_unread_ts }

    # The marks kept (and, for the old node's list, its stamp), then every
    # chat whose mark came or went re-emitted (one with no row here says
    # nothing).
    method SetMarks {marks before {ts ""}} {
        $client setting set -key chatlist_unread -value $marks
        if {$ts ne ""} { $client setting set -key chatlist_unread_ts -value $ts }
        foreach chatJid [lsort -unique [concat [dict keys $before] [dict keys $marks]]] {
            if {[dict exists $before $chatJid] != [dict exists $marks $chatJid]} {
                $self EmitIfChat $chatJid
            }
        }
    }

    # Another device's entry for a chat's mark: a mark, at the moment it
    # carries (0 for one that is no count of microseconds), or, for a
    # tombstone, none. A key whose chat is no chat JID, and a secret chat
    # here, are left alone.
    method MarkFromStore {chatJid entry} {
        if {![::tacky_chatsync::IsChatJid $chatJid] || [$self Secret $chatJid]} return
        set marks [$self Marks]
        if {[dict get $entry del]} {
            if {![dict exists $marks $chatJid]} return
            set before $marks
            dict unset marks $chatJid
        } else {
            if {[catch {::tacky::core::json::parse [dict get $entry value]} v]
                    || [catch {dict get $v ts} at] || ![string is entier -strict $at] || $at < 0} {
                set at 0
            }
            if {[dict exists $marks $chatJid] && [dict get $marks $chatJid] eq $at} return
            set before $marks
            dict set marks $chatJid $at
        }
        $self SetMarks $marks $before
    }

    # The old node's list (the move's one read): its chats and the moment
    # each was marked (0 for a ts that is no count of microseconds), one
    # that is no chat JID left out, a repeated one kept once; an error for
    # XML that is no such list.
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
        $self applyOldMarks $ts $marks
    }

    # The old node's list, stamped $ts, replaces the marks here whole when
    # it is newer, as in 1.3.10; this device's secret chats keep theirs.
    # 1 when applied, 0 for one not newer.
    method applyOldMarks {ts marks} {
        if {![string is entier -strict $ts] || $ts <= [$self marksTs]} { return 0 }
        set before [$self Marks]
        dict for {jid at} $before {
            if {[$self Secret $jid]} { dict set marks $jid $at }
        }
        $self SetMarks $marks $before $ts
        return 1
    }

    # -- the groups of rooms with no bookmark ----------------------------
    #
    # A room's groups live in its bookmark (bookmarks set_groups). A room
    # this account has no bookmark for (a MUC/Sub room, a MUX channel
    # listed with no bookmark) keeps them in the account's settings
    # (chatlist_folders: room bare JID -> its groups, sorted) and in the
    # sync store's open tier, an entry per room, a tombstone for a room
    # whose groups went:
    #   folders/<room>  ["name",...]
    # docs/protocol/folders-0.md section 3. The room's row carries them as
    # `groups`, as a bookmarked room's does.

    # Room bare JID -> its groups; {} for none or a store that cannot be read.
    method Folders {} {
        if {[catch {$client setting get -key chatlist_folders} f] || [catch {dict size $f}]} {
            return {}
        }
        return $f
    }

    # The old groups list's stamp (the one read of folders/0), 0 for none.
    method foldersTs {} { $self StampSetting chatlist_folders_ts }

    # The groups the private list gives room $bare, {} for none.
    method LooseGroups {bare} {
        set f [$self Folders]
        set k [string tolower $bare]
        dict getdef $f $k {}
    }

    # setLooseGroups ROOM GROUPS (bookmarks set_groups for a room with no
    # bookmark): the room's groups replaced, written to the sync store and
    # its row said again. A room with no row here is refused; groups
    # already as asked change nothing.
    method setLooseGroups {bare groups} {
        set k [string tolower [jid norm [jid bare $bare]]]
        if {[$self EntryFor $k?join] eq ""} {
            error "no such chat: $k"
        }
        set want [lsort -unique [lmap g $groups { set g [string trim $g]; if {$g eq ""} continue; set g }]]
        if {[$self LooseGroups $k] eq $want} return
        set f [$self Folders]
        if {[llength $want]} { dict set f $k $want } else { dict unset f $k }
        $self SetFolders $f
        set T [$self Store]
        if {$T eq ""} return
        if {[llength $want]} {
            $self Own $T set folders/$k [GroupsJson $want]
        } else {
            $self Own $T delete folders/$k
        }
        return
    }

    proc GroupsJson {groups} {
        ::tacky::core::json::array {*}[lmap g $groups { ::tacky::core::json::string $g }]
    }

    # The groups kept (and, for the old node's list, its stamp), then every
    # room whose groups changed re-emitted.
    method SetFolders {f {ts ""}} {
        set before [$self Folders]
        $client setting set -key chatlist_folders -value $f
        if {$ts ne ""} { $client setting set -key chatlist_folders_ts -value $ts }
        foreach k [lsort -unique [concat [dict keys $before] [dict keys $f]]] {
            set was [dict getdef $before $k {}]
            set now [dict getdef $f $k {}]
            if {$was ne $now} { $self EmitIfChat $k?join }
        }
    }

    # The normalised room of a key or an old list's jid, "" for one that
    # is no room's bare JID.
    proc RoomOf {room} {
        if {[catch {jid norm $room} room] || ![jid valid $room] || [jid resource $room] ne ""
                || [jid username $room] eq ""} {
            return ""
        }
        string tolower $room
    }

    # A room's groups as kept: trimmed, non-empty, repeats left out, at
    # most 64 (as a bookmark's), sorted.
    proc CleanGroups {names} {
        set groups {}
        foreach g $names {
            set g [string trim $g]
            if {$g eq "" || $g in $groups} continue
            lappend groups $g
            if {[llength $groups] >= 64} break
        }
        lsort $groups
    }

    # Another device's entry for a room's groups (a tombstone: none). A
    # key that is no room's bare JID, or a value that is no list of
    # strings, is left alone.
    method FoldersFromStore {room entry} {
        set k [RoomOf $room]
        if {$k eq ""} return
        set groups {}
        if {![dict get $entry del]} {
            if {[catch {::tacky::core::json::parse [dict get $entry value]} names]
                    || [catch {llength $names}]} return
            set groups [CleanGroups $names]
        }
        if {[$self LooseGroups $k] eq $groups} return
        set f [$self Folders]
        if {[llength $groups]} { dict set f $k $groups } else { dict unset f $k }
        $self SetFolders $f
    }

    # The old node's list (the move's one read): each room's groups
    # (CleanGroups), an entry that is no room's bare JID left out, a
    # repeated one kept once. An error for XML that is no such list.
    method ApplyFoldersItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $NS_FOLDERS} {
            error "not a list of $NS_FOLDERS"
        }
        set f {}
        xsearch $node chat -script chatNode {
            set room [RoomOf [xsearch $chatNode -get @jid]]
            if {$room eq "" || [dict exists $f $room]} continue
            set groups [CleanGroups [xsearch $chatNode folder -gather body]]
            if {[llength $groups]} { dict set f $room $groups }
        }
        if {![string is entier -strict $ts] || $ts <= [$self foldersTs]} { return 0 }
        $self SetFolders $f $ts
        return 1
    }

    # -- the sync store (sync.tcl's open tier) ---------------------------

    # The open tier, its watch set the first time (sync is installed after
    # this module); "" for a client without it.
    variable Watching 0
    method Store {} {
        if {![$client has sync] || [catch {$client sync tier open} T]} { return "" }
        if {!$Watching} {
            set Watching 1
            foreach prefix {chatpin/ unread/ folders/} {
                $T watch $prefix [mymethod FromStore]
            }
        }
        return $T
    }

    # A write to the store; one it refuses (TACKY SYNC FULL, a key or value
    # it cannot carry) is logged and the change kept here.
    method Own {T verb key args} {
        if {[catch {$T own_$verb $key {*}$args} err]} {
            jlog inform "chatlist: $key not synced: $err"
        }
    }

    # Another device's change, merged from the node: applied here under the
    # type's rules. This device's own writes (remote 0) are what it holds.
    method FromStore {key entry remote} {
        if {!$remote} return
        lassign [split $key /] type
        set rest [string range $key [string length $type/] end]
        switch -- $type {
            chatpin { $self PinsFromStore }
            unread  { $self MarkFromStore $rest $entry }
            folders { $self FoldersFromStore $rest $entry }
        }
    }

    method OnReady {args} {
        # The watch is in before the session's read merges anything.
        $self Store
        # A want of the session before is dead with it.
        set Moving {}
        set OldDone {}
    }

    # -- the move of the old lists (sync-0.md section 7.5) ---------------

    # type -> 1 while its move is under way this session; type -> 1 once
    # its old node's read was answered this session.
    variable Moving {}
    variable OldDone {}
    typevariable LEGACY {chatpin chatpins unread chatunread folders chatfolders}

    # The open tier's read is in: each type not moved yet is moved, once
    # per device. A device that held the list before (a copy or a stamp
    # here), or on an account whose store has no moved/<type> yet, reads
    # the old node once first; a fresh device on a moved account does not
    # (its node is stale by then). A store kept local (no OMEMO identity
    # yet) waits for a session whose read is in: a fresh device's first
    # session settles so before its identity is made, and moving then
    # would skip the old node; a local store is seen by no other device.
    method OnSyncSettled {args} {
        if {[dict getdef $args -tier ""] ne "open" || [dict getdef $args -state ""] ne "ready"} return
        if {[$self Store] eq ""} return
        dict for {type list} $LEGACY {
            if {[$client sync moved $type]} {
                $client pte_seal retire $list
                continue
            }
            if {[dict exists $Moving $type]} continue
            dict set Moving $type 1
            if {([$self HeldBefore $type] || ![$client sync was_moved open $type])
                    && ![dict exists $OldDone $type]} {
                $client pte_seal want $list
            } else {
                $self MoveFinish $type
            }
        }
    }

    # The old node's read was answered (-settled: a read that failed is
    # none, and the move waits for the next session's read). It
    # may come before the store's read when a want was made with no session
    # up (read at the next <Ready>): the move then waits for OnSyncSettled.
    method OldRead {type} {
        dict set OldDone $type 1
        if {[dict exists $Moving $type]} { $self MoveFinish $type }
    }

    method HeldBefore {type} {
        switch -- $type {
            chatpin { expr {[$self pinsTs] > 0 || [llength [$self Synced [$self Pins]]]} }
            unread  { expr {[$self marksTs] > 0 || [dict size [$self SyncedMarks [$self Marks]]]} }
            folders { expr {[$self foldersTs] > 0 || [dict size [$self Folders]]} }
        }
    }

    # The old node read (or skipped): every element here goes into the
    # store at its own stamp (the list's where it has none), puts only;
    # then every entry of the type the store holds is applied here (the
    # newer ones won); then moved/<type>, and the old node is dropped. A
    # marker the store refuses leaves the move to the next session.
    method MoveFinish {type} {
        if {![dict exists $Moving $type] || [$client sync moved $type]} return
        set T [$self Store]
        if {$T eq ""} return
        switch -- $type {
            chatpin {
                set ts [expr {max([$self pinsTs], 1)}]
                set i 0
                foreach c [$self Synced [$self Pins]] {
                    $self Own $T set chatpin/$c [::tacky::core::json::object weight [expr {[incr i] * $STEP}]] $ts
                }
                $self PinsFromStore
                set list chatpins
            }
            unread {
                set lts [expr {max([$self marksTs], 1)}]
                dict for {c at} [$self SyncedMarks [$self Marks]] {
                    $self Own $T set unread/$c [::tacky::core::json::object ts $at] \
                        [expr {[string is entier -strict $at] && $at > 0 ? $at : $lts}]
                }
                foreach {key entry} [$T own_list unread/ -deleted 1] {
                    $self MarkFromStore [string range $key 7 end] $entry
                }
                set list chatunread
            }
            folders {
                set ts [expr {max([$self foldersTs], 1)}]
                dict for {room groups} [$self Folders] {
                    $self Own $T set folders/$room [GroupsJson $groups] $ts
                }
                foreach {key entry} [$T own_list folders/ -deleted 1] {
                    $self FoldersFromStore [string range $key 8 end] $entry
                }
                set list chatfolders
            }
        }
        if {[catch {$client sync mark_moved open $type} err]} {
            jlog inform "chatlist: the move of $type into the sync store waits for the next session: $err"
            dict unset Moving $type
            return
        }
        dict unset Moving $type
        $client pte_seal retire $list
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
    # the contact's name in a 1:1), else the stored from_jid -- a 1:1 peer
    # with no name by its local part (AuthorShownName).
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
            if {[$self Unheld $chatJid]} { return "" }
            set tail [$client message messagestore lastMessage $chatJid]
            set tally [$client message messagestore unreadTally $chatJid]
            return [$self MakeEntry $chatJid secret {} $tail $tally [$self Pins] [$self Closed] \
                "" [$self Marks]]
        }
        set bare [regsub {\?join$} $chatJid {}]
        set isRoom [expr {$bare ne $chatJid}]
        set tail [$client message messagestore lastMessage $chatJid]
        set dark [expr {$tail eq "" ? [$client message messagestore lastUnreadable $chatJid] : ""}]
        if {$isRoom} {
            set source bookmarks
            set base [$self BookmarkEntry $bare]
        } else {
            set source roster
            set base [$self RosterEntry $bare]
        }
        if {$base eq ""} {
            # A MUC/Sub room is a row with no bookmark and no history, as
            # `get` (List) lists it: without it here, any event on it (a
            # presence, the bookmarks' sync) would say <Remove> for the row
            # its maker had just been given. So is a room we are in.
            if {$tail eq "" && $dark eq "" && !($isRoom
                    && ([$client muc Subscribed $bare] || [$self IsPresent $bare]))} {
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
    # a front end lists it by its last_activity, though
    # it carries no last_message to preview. facts is Facts' for `get`, ""
    # for a row made alone.
    method MakeEntry {chatJid source base tail tally pins closed {dark ""} {marks {}} {facts ""}} {
        if {[$self Secret $chatJid]} {
            # No row for a secret chat's address with no chat here, in `get`
            # as in EntryFor: its messages in the store made `get` ask
            # mtproto.tcl for the state of a chat it does not hold, which
            # failed the whole list ("key ... not known in dictionary").
            if {[$self Unheld $chatJid]} { return "" }
            return [$self MakeSecretEntry $chatJid $tail $tally $pins $closed $marks]
        }
        set unread [dict get $tally unread]
        set mentions [dict get $tally mentions]
        set entry $base
        dict set entry jid $chatJid
        dict set entry source $source
        # A room with no bookmark (a MUC/Sub one): its
        # groups from the account's private list (folders-0 section 3).
        # And our state there and nick, which a bookmarked room's row has
        # from its bookmark's item: a host could not see that we were inside
        # (issue #144). The nick is the one we have in the room, else the
        # one we are subscribed with, "" for neither.
        if {$source eq "free" && [string match {*\?join} $chatJid]} {
            set room [regsub {\?join$} $chatJid {}]
            dict set entry groups [$self LooseGroups $room]
            set entry [dict merge $entry [$client bookmarks StateOf $room]]
            if {[catch {$client muc my_nick -jid $room} nick]} { set nick "" }
            dict set entry nick $nick
        }
        dict set entry groupchat [expr {[string match {*\?join} $chatJid] ? 1 : 0}]
        set isRoomEntry [dict get $entry groupchat]
        # kind: muc for a groupchat, chat otherwise.
        set kind [expr {$isRoomEntry ? "muc" : "chat"}]
        set encPossible 1
        dict set entry kind $kind
        dict set entry encrypted_possible $encPossible
        dict set entry self [expr {!$isRoomEntry &&
            $chatJid eq [$client bare]}]
        # XEP-0503: the space the room's disco#info names (muc SpaceOf).
        if {$isRoomEntry && ![catch {$client muc SpaceOf [regsub {\?join$} $chatJid {}]} sp]
                && $sp ne ""} {
            dict set entry space $sp
            # §5.5: whether the space lists the room.
            dict set entry space_verified [expr {![catch {$client spaces Verified \
                [regsub {\?join$} $chatJid {}]} v] && $v eq "1"}]
        }
        # A MUX channel (mux ChannelOf): the room it belongs to and its
        # kind, so a host groups a room's channels under it.
        if {$isRoomEntry && ![catch {$client mux ChannelOf [regsub {\?join$} $chatJid {}]} m2]
                && $m2 ne ""} {
            dict set entry mux_room [dict get $m2 room]
            dict set entry mux_kind [dict get $m2 kind]
            # What a client needs to use it (mux-0 7.1), as learnt.
            dict set entry requires [dict getdef $m2 requires {}]
            # The heading its room lists it under, for
            # a workspace's category rules; "" for none or not known.
            dict set entry mux_category [dict getdef $m2 category ""]
        }
        # The module that carries the chat its own way (message.tcl
        # "Carriers": a Delta Chat mail chat's is chatmail), as the store
        # has it, so with the module on, off or no stream at all.
        if {![catch {$client message CarriedBy $chatJid} carrier] && $carrier ne ""} {
            dict set entry carrier $carrier
        }
        # none (a lobby or a channel in the clear), omemo or megolm, unknown
        # or unsupported: before the first message, and for a channel whose
        # record went.
        if {$isRoomEntry && ![catch {$client mux EncryptionOf $chatJid} e] && $e ne ""} {
            dict set entry mux_encryption $e
            set ask [$client mux LobbyChoice $chatJid]
            if {$ask ne ""} { dict set entry mux_lobby_choice $ask }
        }
        # A broadcast channel: the kind its https://ns.another.im/room/1 form names
        # (muc KindOf), kept across restarts; since 1.4.0 `threaded` for the
        # kind `forum`, a room whose topics are XEP-0201 threads.
        set roomKind ""
        if {$isRoomEntry && [catch {$client muc KindOf [regsub {\?join$} $chatJid {}]} roomKind]} {
            set roomKind ""
        }
        dict set entry channel [expr {$roomKind eq "channel"}]
        dict set entry threaded [expr {$roomKind eq "forum"}]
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
        dict set entry unread_again [dict getdef $tally again 0]
        dict set entry pinned [expr {[lsearch -exact $pins $chatJid] + 1}]
        dict set entry closed [expr {$chatJid in $closed}]
        dict set entry marked_unread [dict exists $marks $chatJid]
        # A call goes to a bare JID and one of its devices answers: a room
        # has no device, and a MUC PM has a nick where the device would be.
        set direct [expr {![dict get $entry groupchat] && [jid resource $chatJid] eq ""}]
        # What Facts knows there is nothing of is not asked for.
        set online 1
        set stated 1
        set matrixy [$client has matrix]
        set mtprotoy 1
        if {$facts ne "" && $direct} {
            set key [jid norm $chatJid]
            set online [dict exists $facts online $key]
            set stated [dict exists $facts status $key]
            set matrixy [expr {[dict exists $facts matrix $key]
                || [dict exists $facts matrix [jid domain $key]]}]
            set mtprotoy [expr {$online || [dict exists $facts mtproto [jid domain $key]]}]
        }
        dict set entry callable [expr {$direct && ($online || $matrixy) ? [$self Callable $chatJid] : 0}]
        # A gateway's user whose caps or gateway carry MTProto secret chats
        # (mtproto.tcl Capable): a front end offers to start one.
        dict set entry mtproto_capable [expr {$direct && $mtprotoy && [string first @ $chatJid] >= 0
            && ![catch {$client mtproto Capable $chatJid} c] && $c}]
        # A Matrix chat (matrix.tcl): whether it is encrypted and its
        # members' devices' trust in one word; absent on any other.
        if {$matrixy && ![catch {$client matrix entryOf $chatJid} mx] && $mx ne ""} {
            dict set entry matrix $mx
        }
        # Whether the contact announced OTR: a device online with
        # urn:xmpp:otr:0 in its caps (otr.tcl capable), or a message of
        # theirs that carried OTR's whitespace tag (otr.tcl tagged).
        set contact [expr {$direct && [string first @ $chatJid] >= 0}]
        dict set entry otr_capable [expr {$contact && $online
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
        dict set entry presence [expr {$direct && $online ? [$self ShowOf $chatJid] : ""}]
        dict set entry idle_since [expr {$direct && $online ? [$client presence idle -jid $chatJid] : 0}]
        # The contact's one status (status.tcl: their mood, else the
        # presence status of the device they used last that has one), ""
        # for none and for a room; a change re-emits the row (OnStatus).
        set line ""
        if {$direct && $stated} { catch {set line [$client status line $chatJid]} }
        dict set entry status $line
        if {$direct} { $self Built $chatJid [$self StateOf $entry] }
        # The mute policy (notify.tcl, expiry applied), synced across the
        # account's devices (docs/protocol/mute-0.md): muted 0|1, muted_until
        # "" | never | RFC 3339.
        if {$facts eq "" || [dict exists $facts notify $chatJid]} {
            set policy [$client notify Policy $chatJid]
        } else {
            # A room's bookmark is $base, its XEP-0492 level in it.
            set policy [$client notify Unset $chatJid [dict getdef $base notification unspecified]]
        }
        dict set entry muted [dict get $policy muted]
        dict set entry muted_until [dict get $policy until]
        dict set entry notify [NotifyWord $chatJid $policy]
        dict set entry quiet [dict getdef $policy quiet 0]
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
        # can show the address beside a name nobody vouched for; '' for a
        # room's, a PM's or no name.
        set source ""
        if {!$isRoomEntry && !$pm} {
            if {[dict get $entry name] ne ""} {
                set source roster
            } elseif {$facts ne ""} {
                lassign [dict getdef $facts names [jid norm [jid bare $chatJid]] {}] name source
                dict set entry name $name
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
    # device's alone: its pin and mark are kept out of the sync store
    # (Synced, SyncedMarks) and through another device's changes
    # (PlaceKept), and `otr
    # forget` drops pin and close with the row.

    method Secret {chatJid} {
        expr {[$client privateChat $chatJid] ne ""}
    }

    # An address mtproto.tcl claims (Claims) with no chat held here: a
    # secret chat another device owns, one whose row is gone while its
    # messages stay, and version 0's <peer>@D/e2e-<C>, whose chats are not
    # carried over (cleanup.tcl) though their messages are kept. No row.
    method Unheld {chatJid} {
        expr {[$client privateChat $chatJid] eq "mtproto" && ![$client mtproto isChat $chatJid]}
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
    # user compared the key).
    method MakeSecretEntry {chatJid tail tally pins closed {marks {}}} {
        set private [$client privateChat $chatJid]
        set since 0
        set peer [jid norm [jid bare $chatJid]]
        # A gateway's secret chat is a bare JID of its own: its contact is
        # the module's (mtproto.tcl PeerOf).
        if {$private eq "mtproto" && ![catch {$client mtproto PeerOf $chatJid} p] && $p ne ""} {
            set peer $p
        }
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
            # newest and not at the foot of the list, where neither the one who
            # started it nor the one asked would find it.
            dict set entry last_activity $since
        }
        dict set entry unread [dict get $tally unread]
        dict set entry unread_mentions [dict get $tally mentions]
        dict set entry unread_again [dict getdef $tally again 0]
        dict set entry pinned [expr {[lsearch -exact $pins $chatJid] + 1}]
        dict set entry closed [expr {$chatJid in $closed}]
        dict set entry marked_unread [dict exists $marks $chatJid]
        dict set entry callable 0
        dict set entry bot 0
        dict set entry channel 0
        dict set entry threaded 0
        dict set entry presence [$self ShowOf $peer]
        dict set entry idle_since [$client presence idle -jid $peer]
        set policy [$client notify Policy $chatJid]
        dict set entry muted [dict get $policy muted]
        dict set entry muted_until [dict get $policy until]
        dict set entry notify [NotifyWord $chatJid $policy]
        dict set entry quiet [dict getdef $policy quiet 0]
        if {![dict exists $entry name]} { dict set entry name "" }
        if {[dict get $entry name] eq ""
                && ![catch {$client nick Name $peer} published] && $published ne ""} {
            dict set entry name $published
        }
        if {![dict exists $entry autojoin]} { dict set entry autojoin 0 }
        dict set entry invited 0
        return $entry
    }

    # The chat $from is $to from now on (message.tcl MovePmChat: a room's
    # private chat following its occupant to a new nick; its rows have
    # moved already). Its pin keeps its place (a pin $to had goes), its
    # unread mark and its closing go with it, and the host is told
    # chatlist <Moved> -from F -to T before the rows: <Remove> for $from,
    # <Item> for $to, so it carries what it keeps per chat (a draft, the
    # open chat) over first.
    method moveChat {from to} {
        if {$from eq $to} return
        $client emit chatlist <Moved> -from $from -to $to
        set pins [$self Pins]
        if {$from in $pins} {
            set pins [lsearch -all -inline -not -exact $pins $to]
            set at [lsearch -exact $pins $from]
            $self PinsChangedHere [lreplace $pins $at $at $to]
        }
        set marks [$self Marks]
        if {[dict exists $marks $from]} {
            set ts [dict get $marks $from]
            dict unset marks $from
            if {![dict exists $marks $to] || [dict get $marks $to] < $ts} {
                dict set marks $to $ts
            }
            $self MarksChangedHere $marks
        }
        set closed [$self Closed]
        if {$from in $closed} {
            set closed [lsearch -all -inline -not -exact $closed $from]
            if {$to ni $closed} { lappend closed $to }
            $client setting set -key chatlist_closed -value $closed
        }
        $self EmitEntry $from
        $self EmitEntry $to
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
        return [if {$show ne "offline"} {string cat $show}]
    }

    # -- source lookups -------------------------------------------------

    # By the roster table's key: this runs on every presence change that
    # moved a row's dot, and a walk of the whole roster here made a login
    # flood cost stanzas times contacts.
    method RosterEntry {bare} {
        set item [$client roster itemOf $bare]
        if {$item eq "" || [dict get $item jid] ne $bare} { return "" }
        return $item
    }

    method BookmarkEntry {bare} { $client bookmarks itemOf $bare }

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
    # caption came after it is a mark on the row the list shows.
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
            [list [dict get $entry otr_capable]]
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
    # features, or it is a Matrix chat that can be (matrix.tcl Callable, which
    # reads the caps too: an encrypted chat's calls are not Jingle's).
    method Callable {bare} {
        if {[$client has matrix] && ![catch {$client matrix IsMatrix $bare} m] && $m == 1} {
            return [expr {![catch {$client matrix Callable $bare} m] && $m == 1}]
        }
        $client caps callable $bare
    }

    # The secret chats a contact's devices online announce, as a row's
    # otr_capable says them.
    method OffersOf {bare} {
        if {[string first @ $bare] < 0} { return {0} }
        list [expr {![catch {$client otr capable $bare} c] && $c}]
    }

    # -- rooms we are in ------------------------------------------------

    # The rooms we are in or are to be in again (Present), with any room
    # muc counts us in whose <Joined> this module has not heard yet (the
    # join's answer goes to its caller first): normalised bare JIDs.
    method PresentRooms {} {
        set rooms [dict keys $Present]
        if {![catch {$client muc rooms} joined]} { lappend rooms {*}$joined }
        lsort -unique $rooms
    }

    # Whether room $bare is a row for our being in it: in Present, or
    # joined and not hidden (a group call's room is no chat of the list's).
    method IsPresent {bare} {
        if {[catch {jid norm $bare} bare]} { return 0 }
        if {[dict exists $Present $bare]} { return 1 }
        expr {![catch {$client muc is_joined -jid $bare} in] && $in
            && ![catch {$client muc IsHidden $bare} hidden] && !$hidden}
    }

    # The row was told by bookmarks' <RoomState> for the same join (it
    # hears muc <Joined> first and IsPresent reads muc's state).
    method OnMucJoined {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room]} return
        dict set Present $room 1
    }

    # A leave of ours asked (bus only, ahead of the room's echo): the stay
    # ends here, so the echo's <RoomState> already finds the row gone.
    method OnMucLeaving {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room]} return
        dict unset Present $room
    }

    # Out of the room: the stay ends unless the room is to be joined again
    # by itself -- an anonymous account's, put out by no decision of the
    # room's (a stream gone: muc LeaveStale, GuestRejoin).
    method OnMucLeft {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room] || ![dict exists $Present $room]} return
        set codes [dict getdef $args -codes {}]
        if {[dict getdef $args -involuntary 0] && ![dict getdef $args -failed 0]
                && ![llength $codes] && ![catch {$client anonymous} a] && $a} return
        $self Absent $room
    }

    # A join that failed (a guest's rejoin refused, the room gone): not in
    # it. A refusal in a room we are in (a nick change) changes nothing.
    method OnMucError {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room] || ![dict exists $Present $room]} return
        if {![catch {$client muc is_joined -jid $room} in] && $in} return
        $self Absent $room
    }

    method OnMucDestroyed {args} {
        set room [dict getdef $args -jid ""]
        if {$room eq "" || [catch {jid norm $room} room] || ![dict exists $Present $room]} return
        $self Absent $room
    }

    # The stream went with no resume: an anonymous account's rooms are
    # joined again at the next stream (muc GuestRooms) and keep their rows;
    # a registered account's room is joined again only by its bookmark,
    # which lists it anyway, so every stay ends here.
    method OnDisconnect {args} {
        if {![catch {$client anonymous} a] && $a} return
        foreach room [dict keys $Present] { $self Absent $room }
    }

    # The stay in $room ended: its row goes, unless the room is listed for
    # anything else (a bookmark, history, a subscription), whose row the
    # event that ended the stay has told already (bookmarks <RoomState>).
    method Absent {room} {
        dict unset Present $room
        if {[$self EntryFor $room?join] eq ""} {
            $client emit chatlist <Remove> -jid $room?join
        }
    }

    method EmitIfChat {chatJid} {
        set entry [$self EntryFor $chatJid]
        if {$entry ne ""} {
            $self Said $chatJid $entry
            $client emit chatlist <Item> -jid $chatJid -item $entry
        }
    }

    method EmitEntry {chatJid} {
        set entry [$self EntryFor $chatJid]
        if {$entry eq ""} {
            $client emit chatlist <Remove> -jid $chatJid
        } else {
            $self Said $chatJid $entry
            $client emit chatlist <Item> -jid $chatJid -item $entry
        }
    }
}
